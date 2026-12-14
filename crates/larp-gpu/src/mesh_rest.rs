//! On Intel Windows drivers, do not leave a mesh pipeline bound while the
//! same command list records compute, copies, barriers or closes. The
//! Intel Arc fork documents a B580 `DXGI_ERROR_DEVICE_HUNG` for that command
//! sequence. A minimal, clipped-away vertex pipeline replaces the mesh PSO
//! before non-mesh work. Other vendors keep the existing command stream.

use std::sync::OnceLock;

use windows::Win32::Graphics::Direct3D::Fxc::D3DCompile;
use windows::Win32::Graphics::Direct3D::ID3DBlob;
use windows::Win32::Graphics::Direct3D12::*;
use windows::Win32::Graphics::Dxgi::Common::DXGI_SAMPLE_DESC;
use windows::core::s;

#[derive(Clone, Copy, PartialEq, Eq, Debug)]
enum Mode {
    Off,
    Bind,
}

fn mode_for(vendor: u32, configured: Option<&str>) -> Mode {
    match configured.map(str::trim) {
        Some("off" | "0" | "false" | "no") => Mode::Off,
        Some("bind" | "1" | "on" | "yes") => Mode::Bind,
        _ if vendor == 0x8086 => Mode::Bind,
        _ => Mode::Off,
    }
}

fn mode() -> Mode {
    static MODE: OnceLock<Mode> = OnceLock::new();
    *MODE.get_or_init(|| {
        let configured = std::env::var("LARP_MESH_REST").ok();
        let mode = mode_for(crate::host::host_vendor_id(), configured.as_deref());
        if mode != Mode::Off {
            tracing::info!(?mode, "Intel mesh rest pipeline enabled (LARP_MESH_REST)");
        }
        mode
    })
}

pub(crate) fn enabled() -> bool {
    mode() != Mode::Off
}

const SOURCE: &str = r#"
[RootSignature("")]
float4 vs(uint id : SV_VertexID) : SV_Position { return float4(2, 2, 2, 1); }
"#;

pub(crate) struct Rest {
    pso: ID3D12PipelineState,
}

unsafe impl Send for Rest {}
unsafe impl Sync for Rest {}

fn rest() -> Option<&'static Rest> {
    static REST: OnceLock<Option<Rest>> = OnceLock::new();
    REST.get_or_init(|| {
        let result = crate::host::host()
            .ok_or_else(windows::core::Error::empty)
            .and_then(|host| make(&host.device));
        match result {
            Ok(rest) => Some(rest),
            Err(error) => {
                tracing::warn!(%error, "could not create Intel mesh rest pipeline; keeping existing pipeline behavior");
                None
            }
        }
    })
    .as_ref()
}

fn make(device: &ID3D12Device) -> windows::core::Result<Rest> {
    let mut code: Option<ID3DBlob> = None;
    // SAFETY: the source and entry-point names live through compilation;
    // the returned blob remains alive through root-signature and PSO creation.
    unsafe {
        D3DCompile(
            SOURCE.as_ptr().cast(),
            SOURCE.len(),
            s!("vodka_mesh_rest"),
            None,
            None,
            s!("vs"),
            s!("vs_5_1"),
            0,
            0,
            &mut code,
            None,
        )?;
        let code = code.ok_or_else(windows::core::Error::empty)?;
        let bytes =
            std::slice::from_raw_parts(code.GetBufferPointer().cast::<u8>(), code.GetBufferSize());
        let root: ID3D12RootSignature = device.CreateRootSignature(0, bytes)?;
        let desc = D3D12_GRAPHICS_PIPELINE_STATE_DESC {
            pRootSignature: std::mem::transmute_copy(&root),
            VS: D3D12_SHADER_BYTECODE {
                pShaderBytecode: code.GetBufferPointer(),
                BytecodeLength: code.GetBufferSize(),
            },
            SampleMask: u32::MAX,
            RasterizerState: D3D12_RASTERIZER_DESC {
                FillMode: D3D12_FILL_MODE_SOLID,
                CullMode: D3D12_CULL_MODE_NONE,
                DepthClipEnable: true.into(),
                ..Default::default()
            },
            PrimitiveTopologyType: D3D12_PRIMITIVE_TOPOLOGY_TYPE_POINT,
            NumRenderTargets: 0,
            SampleDesc: DXGI_SAMPLE_DESC {
                Count: 1,
                Quality: 0,
            },
            ..Default::default()
        };
        let pso = device.CreateGraphicsPipelineState(&desc)?;
        Ok(Rest { pso })
    }
}

pub(crate) fn record(list: &ID3D12GraphicsCommandList) -> bool {
    if mode() == Mode::Off {
        return false;
    }
    let Some(rest) = rest() else { return false };
    // Changing the PSO does not change the root signature. Keep the title's
    // graphics root and its arguments intact, including during resource prep.
    // SAFETY: the list is open and the cached PSO is live. We never draw with it.
    unsafe { list.SetPipelineState(&rest.pso) };
    true
}

#[cfg(test)]
mod tests {
    use super::{Mode, mode_for};

    #[test]
    fn default_is_intel_only_and_override_is_explicit() {
        assert_eq!(mode_for(0x8086, None), Mode::Bind);
        assert_eq!(mode_for(0x1002, None), Mode::Off);
        assert_eq!(mode_for(0x10de, None), Mode::Off);
        assert_eq!(mode_for(0x8086, Some("off")), Mode::Off);
        assert_eq!(mode_for(0x10de, Some("on")), Mode::Bind);
    }

    #[test]
    fn the_vertex_shader_is_clipped_away() {
        assert!(super::SOURCE.contains("float4(2, 2, 2, 1)"));
        assert!(super::SOURCE.contains("RootSignature(\"\")"));
    }
}

#[cfg(all(test, windows))]
#[test]
#[ignore = "requires an Intel Arc B580 D3D12 device; records the mesh-rest to copy transition and checks readback"]
fn arc_mesh_rest_then_copy_readback_matches_cpu() -> windows::core::Result<()> {
    use std::path::PathBuf;
    use std::process::Command;
    use windows::Win32::Foundation::{CloseHandle, HANDLE, WAIT_OBJECT_0};
    use windows::Win32::Graphics::Direct3D12::*;
    use windows::Win32::Graphics::Dxgi::Common::DXGI_SAMPLE_DESC;
    use windows::Win32::System::Threading::{CreateEventW, WaitForSingleObject};
    use windows::core::Interface;

    const BYTES: u64 = 512;
    let host = crate::host::host().expect("host D3D12 device");
    assert_eq!(
        crate::host::host_vendor_id(),
        0x8086,
        "run only on Intel Arc"
    );
    let with_rest = enabled();
    let device = &host.device;

    // Compile a tiny, legal synthetic mesh shader. This test never loads a
    // title shader or game executable.
    let dxc = std::env::var_os("VODKA_DXC")
        .map(PathBuf::from)
        .or_else(|| {
            let root = PathBuf::from(std::env::var_os("ProgramFiles(x86)")?)
                .join("Windows Kits")
                .join("10")
                .join("bin");
            let mut versions: Vec<_> = std::fs::read_dir(root)
                .ok()?
                .filter_map(Result::ok)
                .map(|entry| entry.path())
                .collect();
            versions.sort_by(|a, b| b.cmp(a));
            versions
                .into_iter()
                .map(|version| version.join("x64").join("dxc.exe"))
                .find(|path| path.is_file())
        })
        .expect("set VODKA_DXC or install Windows SDK DXC");
    let stem = format!("vodka-arc-mesh-rest-{}", std::process::id());
    let dir = std::env::temp_dir();
    let source_path = dir.join(format!("{stem}.hlsl"));
    let dxil_path = dir.join(format!("{stem}.dxil"));
    std::fs::write(
        &source_path,
        r#"
cbuffer Params : register(b0) { uint value; }
struct VertexOut { float4 position : SV_Position; };
[RootSignature("RootConstants(num32BitConstants=1,b0)")]
[outputtopology("triangle")]
[numthreads(1, 1, 1)]
void main(out vertices VertexOut vertices_out[3], out indices uint3 triangles[1]) {
    SetMeshOutputCounts(3, 1);
    vertices_out[0].position = float4(2 + value, 2, 2, 1);
    vertices_out[1].position = float4(3, 2, 2, 1);
    vertices_out[2].position = float4(2, 3, 2, 1);
    triangles[0] = uint3(0, 1, 2);
}
"#,
    )
    .expect("write synthetic mesh shader source");
    let compiled = Command::new(dxc)
        .args(["-T", "ms_6_5", "-E", "main", "-Fo"])
        .arg(&dxil_path)
        .arg(&source_path)
        .output()
        .expect("run Windows SDK DXC");
    assert!(
        compiled.status.success(),
        "DXC failed: {}",
        String::from_utf8_lossy(&compiled.stderr)
    );
    let mesh_dxil = std::fs::read(&dxil_path).expect("read compiled synthetic mesh shader");
    let _ = std::fs::remove_file(source_path);
    let _ = std::fs::remove_file(dxil_path);

    #[repr(C, align(8))]
    struct Sub<T>(D3D12_PIPELINE_STATE_SUBOBJECT_TYPE, T);
    #[repr(C)]
    struct MeshStream {
        root: Sub<*mut std::ffi::c_void>,
        ms: Sub<D3D12_SHADER_BYTECODE>,
        blend: Sub<D3D12_BLEND_DESC>,
        sample_mask: Sub<u32>,
        rasterizer: Sub<D3D12_RASTERIZER_DESC>,
        depth: Sub<D3D12_DEPTH_STENCIL_DESC>,
        topology: Sub<D3D12_PRIMITIVE_TOPOLOGY_TYPE>,
        formats: Sub<D3D12_RT_FORMAT_ARRAY>,
        samples: Sub<DXGI_SAMPLE_DESC>,
    }
    let mesh_root: ID3D12RootSignature = unsafe { device.CreateRootSignature(0, &mesh_dxil)? };
    let mut stream = MeshStream {
        root: Sub(
            D3D12_PIPELINE_STATE_SUBOBJECT_TYPE_ROOT_SIGNATURE,
            mesh_root.as_raw(),
        ),
        ms: Sub(
            D3D12_PIPELINE_STATE_SUBOBJECT_TYPE_MS,
            D3D12_SHADER_BYTECODE {
                pShaderBytecode: mesh_dxil.as_ptr().cast(),
                BytecodeLength: mesh_dxil.len(),
            },
        ),
        blend: Sub(
            D3D12_PIPELINE_STATE_SUBOBJECT_TYPE_BLEND,
            D3D12_BLEND_DESC {
                AlphaToCoverageEnable: false.into(),
                IndependentBlendEnable: false.into(),
                RenderTarget: [D3D12_RENDER_TARGET_BLEND_DESC {
                    BlendEnable: false.into(),
                    LogicOpEnable: false.into(),
                    SrcBlend: D3D12_BLEND_ONE,
                    DestBlend: D3D12_BLEND_ZERO,
                    BlendOp: D3D12_BLEND_OP_ADD,
                    SrcBlendAlpha: D3D12_BLEND_ONE,
                    DestBlendAlpha: D3D12_BLEND_ZERO,
                    BlendOpAlpha: D3D12_BLEND_OP_ADD,
                    LogicOp: D3D12_LOGIC_OP_NOOP,
                    RenderTargetWriteMask: D3D12_COLOR_WRITE_ENABLE_ALL.0 as u8,
                }; 8],
            },
        ),
        sample_mask: Sub(D3D12_PIPELINE_STATE_SUBOBJECT_TYPE_SAMPLE_MASK, u32::MAX),
        rasterizer: Sub(
            D3D12_PIPELINE_STATE_SUBOBJECT_TYPE_RASTERIZER,
            D3D12_RASTERIZER_DESC {
                FillMode: D3D12_FILL_MODE_SOLID,
                CullMode: D3D12_CULL_MODE_NONE,
                DepthClipEnable: true.into(),
                ..Default::default()
            },
        ),
        depth: Sub(
            D3D12_PIPELINE_STATE_SUBOBJECT_TYPE_DEPTH_STENCIL,
            D3D12_DEPTH_STENCIL_DESC {
                DepthEnable: false.into(),
                DepthWriteMask: D3D12_DEPTH_WRITE_MASK_ALL,
                DepthFunc: D3D12_COMPARISON_FUNC_LESS,
                StencilEnable: false.into(),
                StencilReadMask: u8::MAX,
                StencilWriteMask: u8::MAX,
                FrontFace: D3D12_DEPTH_STENCILOP_DESC {
                    StencilFailOp: D3D12_STENCIL_OP_KEEP,
                    StencilDepthFailOp: D3D12_STENCIL_OP_KEEP,
                    StencilPassOp: D3D12_STENCIL_OP_KEEP,
                    StencilFunc: D3D12_COMPARISON_FUNC_ALWAYS,
                },
                BackFace: D3D12_DEPTH_STENCILOP_DESC {
                    StencilFailOp: D3D12_STENCIL_OP_KEEP,
                    StencilDepthFailOp: D3D12_STENCIL_OP_KEEP,
                    StencilPassOp: D3D12_STENCIL_OP_KEEP,
                    StencilFunc: D3D12_COMPARISON_FUNC_ALWAYS,
                },
            },
        ),
        topology: Sub(
            D3D12_PIPELINE_STATE_SUBOBJECT_TYPE_PRIMITIVE_TOPOLOGY,
            D3D12_PRIMITIVE_TOPOLOGY_TYPE_TRIANGLE,
        ),
        formats: Sub(
            D3D12_PIPELINE_STATE_SUBOBJECT_TYPE_RENDER_TARGET_FORMATS,
            D3D12_RT_FORMAT_ARRAY::default(),
        ),
        samples: Sub(
            D3D12_PIPELINE_STATE_SUBOBJECT_TYPE_SAMPLE_DESC,
            DXGI_SAMPLE_DESC {
                Count: 1,
                Quality: 0,
            },
        ),
    };
    let stream_desc = D3D12_PIPELINE_STATE_STREAM_DESC {
        SizeInBytes: std::mem::size_of::<MeshStream>(),
        pPipelineStateSubobjectStream: std::ptr::from_mut(&mut stream).cast(),
    };
    let device2: ID3D12Device2 = device.cast().expect("ID3D12Device2 for mesh PSO");
    // SAFETY: stream subobjects point to live synthetic shader and D3D12 objects.
    let mesh_pso: ID3D12PipelineState = unsafe {
        device2
            .CreatePipelineState(&stream_desc)
            .expect("create synthetic mesh PSO")
    };

    let desc = D3D12_RESOURCE_DESC {
        Dimension: D3D12_RESOURCE_DIMENSION_BUFFER,
        Width: BYTES,
        Height: 1,
        DepthOrArraySize: 1,
        MipLevels: 1,
        SampleDesc: DXGI_SAMPLE_DESC {
            Count: 1,
            Quality: 0,
        },
        Layout: D3D12_TEXTURE_LAYOUT_ROW_MAJOR,
        ..Default::default()
    };
    let make_buffer = |heap_type, state| -> ID3D12Resource {
        let properties = D3D12_HEAP_PROPERTIES {
            Type: heap_type,
            ..Default::default()
        };
        let mut resource = None;
        // SAFETY: the descriptions and output slot are valid for a buffer.
        unsafe {
            device
                .CreateCommittedResource(
                    &properties,
                    D3D12_HEAP_FLAG_NONE,
                    &desc,
                    state,
                    None,
                    &mut resource,
                )
                .expect("create synthetic buffer");
        }
        resource.expect("created synthetic buffer")
    };
    let upload = make_buffer(D3D12_HEAP_TYPE_UPLOAD, D3D12_RESOURCE_STATE_GENERIC_READ);
    let arguments = make_buffer(D3D12_HEAP_TYPE_UPLOAD, D3D12_RESOURCE_STATE_GENERIC_READ);
    let readback = make_buffer(D3D12_HEAP_TYPE_READBACK, D3D12_RESOURCE_STATE_COPY_DEST);
    let expected: Vec<u8> = (0..BYTES as usize)
        .map(|i| (i * 29 + (i >> 2) + 17) as u8)
        .collect();
    let mut mapped = std::ptr::null_mut();
    // SAFETY: the upload buffer is persistently mapped only while initializing.
    unsafe {
        upload.Map(0, None, Some(&mut mapped))?;
        std::ptr::copy_nonoverlapping(expected.as_ptr(), mapped.cast::<u8>(), expected.len());
        upload.Unmap(0, None);
        arguments.Map(0, None, Some(&mut mapped))?;
        std::ptr::copy_nonoverlapping([1u32, 1, 1].as_ptr(), mapped.cast::<u32>(), 3);
        arguments.Unmap(0, None);
    }
    let argument_type = D3D12_INDIRECT_ARGUMENT_DESC {
        Type: D3D12_INDIRECT_ARGUMENT_TYPE_DISPATCH_MESH,
        ..Default::default()
    };
    let signature_desc = D3D12_COMMAND_SIGNATURE_DESC {
        ByteStride: 12,
        NumArgumentDescs: 1,
        pArgumentDescs: &argument_type,
        NodeMask: 0,
    };
    let mut signature: Option<ID3D12CommandSignature> = None;
    // SAFETY: the signature only reads one mesh dispatch argument.
    unsafe {
        device.CreateCommandSignature(&signature_desc, None::<&ID3D12RootSignature>, &mut signature)?;
    }
    let signature = signature.expect("mesh indirect signature");

    let list = host
        .new_closed_list_for(false)
        .expect("closed direct host list");
    list.reset();
    // SAFETY: the list is open and the mesh root and pipeline are live.
    unsafe {
        list.list.SetGraphicsRootSignature(&mesh_root);
        list.list.SetGraphicsRoot32BitConstant(0, 0, 0);
        list.list.SetPipelineState(&mesh_pso);
    }
    list.mesh_bound();
    list.note_mesh_gpu_work();
    // SAFETY: the synthetic mesh shader emits one clipped triangle in one group.
    unsafe { list.list7.DispatchMesh(1, 1, 1) };
    list.note_gpu_work(); // records the rest PSO before the following non-mesh copy
    assert_eq!(
        list.rests(),
        u64::from(with_rest),
        "only the enabled case should transition to the rest pipeline"
    );
    // SAFETY: upload/readback buffers and the full copy range are valid.
    unsafe { list.list.CopyBufferRegion(&readback, 0, &upload, 0, BYTES) };
    // Update the graphics root argument after an internal copy and before
    // resuming mesh work, without resetting the root signature.
    unsafe {
        let value = 1u32;
        list.list.SetGraphicsRoot32BitConstants(0, 1, std::ptr::from_ref(&value).cast(), 0);
        list.list.SetPipelineState(&mesh_pso);
        list.mesh_bound();
        list.note_mesh_gpu_work();
        list.list.ExecuteIndirect(&signature, 1, &arguments, 0, None::<&ID3D12Resource>, 0);
    }
    list.close();

    // SAFETY: a direct queue can execute the closed direct list.
    let queue: ID3D12CommandQueue = unsafe {
        device.CreateCommandQueue(&D3D12_COMMAND_QUEUE_DESC {
            Type: D3D12_COMMAND_LIST_TYPE_DIRECT,
            ..Default::default()
        })?
    };
    // SAFETY: a monotonically increasing fence value and private event.
    let fence: ID3D12Fence = unsafe { device.CreateFence(0, D3D12_FENCE_FLAG_NONE)? };
    let event: HANDLE = unsafe { CreateEventW(None, false, false, None)? };
    let command_list: ID3D12CommandList = list.list.cast()?;
    let submitted = [Some(command_list)];
    // SAFETY: the list is closed and its resources and allocator lease stay alive through the fence.
    unsafe {
        queue.ExecuteCommandLists(&submitted);
        queue.Signal(&fence, 1)?;
        fence.SetEventOnCompletion(1, event)?;
        assert_eq!(WaitForSingleObject(event, 10_000), WAIT_OBJECT_0);
        device.GetDeviceRemovedReason()?;
    }
    let _ = unsafe { CloseHandle(event) };

    let mut actual = vec![0u8; expected.len()];
    let mut read = std::ptr::null_mut();
    // SAFETY: the queue fence completed and the complete readback range is mapped for reading.
    unsafe {
        readback.Map(
            0,
            Some(&D3D12_RANGE {
                Begin: 0,
                End: actual.len(),
            }),
            Some(&mut read),
        )?;
        std::ptr::copy_nonoverlapping(read.cast::<u8>(), actual.as_mut_ptr(), actual.len());
        readback.Unmap(0, Some(&D3D12_RANGE { Begin: 0, End: 0 }));
    }
    assert_eq!(actual, expected);
    eprintln!("mesh-rest enabled={with_rest}: direct mesh, copy, root constants, indirect mesh and readback passed");
    Ok(())
}
