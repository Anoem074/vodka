//! Compiles D3D12 Memory Allocator and the layer's two C functions over it (`d3d12ma/`), for
//! `src/texheap.rs`. Only a Windows target has D3D12.

use std::path::{Path, PathBuf};

fn main() {
    pipeline_mapping_compatibility();
    println!("cargo:rerun-if-changed=d3d12ma");
    if std::env::var("CARGO_CFG_TARGET_OS").as_deref() != Ok("windows") {
        return;
    }
    let mut build = cc::Build::new();
    build
        .cpp(true)
        .std("c++17")
        // Avoid MSVC 17.10+ constexpr std::mutex ABI break (0xc0000005 in MSVCP140.dll!_Mtx_lock
        // on machines with Visual C++ Redistributable < 14.40).
        .define("_DISABLE_CONSTEXPR_MUTEX_CONSTRUCTOR", None)
        .include("d3d12ma")
        .file("d3d12ma/D3D12MemAlloc.cpp")
        .file("d3d12ma/shim.cpp")
        .warnings(false);
    // The shim catches what its counts throw (`d3d12ma/shim.cpp`); without
    // `/EHsc` MSVC catches it but runs no destructor on the way, so a lock
    // taken by a guard stays taken. GCC and Clang unwind by default.
    // (LarpCity PR #5691.)
    if build.get_compiler().is_like_msvc() {
        build.flag("/EHsc");
    }
    build.compile("larp_d3d12ma");
    // Keep MSVC's SEH in plain C, separate from the C++ shim's /EHsc.
    if std::env::var("CARGO_CFG_TARGET_ENV").as_deref() == Ok("msvc")
        && std::env::var("CARGO_CFG_TARGET_ARCH").as_deref() == Ok("x86_64")
    {
        cc::Build::new()
            .file("d3d12ma/seh_guard.c")
            .compile("larp_seh_guard");
    }
    // MinGW needs libuuid.a for D3D12MA's IID_IUnknown (PR #356).
    if std::env::var("CARGO_CFG_TARGET_ENV").as_deref() == Ok("gnu") {
        println!("cargo:rustc-link-lib=uuid");
    }
}

/// A portable, source-based identity for title-pipeline to host-PSO mappings.
/// The executable contains a per-build timestamp, so hashing the PE makes an
/// otherwise compatible release discard its warm manifest on every update.
/// These inputs cover shader translation and construction of the host PSO
/// descriptions; runtime adapter, D3D12 module, settings and environment
/// identities remain part of the manifest key in `pipeline/manifest.rs`.
fn pipeline_mapping_compatibility() {
    let crate_root = PathBuf::from(std::env::var_os("CARGO_MANIFEST_DIR").expect("manifest dir"));
    let workspace = crate_root
        .parent()
        .and_then(Path::parent)
        .expect("workspace root");
    let mut files = vec![
        crate_root.join("src/pipeline.rs"),
        crate_root.join("src/shader_cache.rs"),
        crate_root.join("src/shader_replace.rs"),
        crate_root.join("src/root.rs"),
        crate_root.join("src/rootsize.rs"),
        crate_root.join("src/sampler.rs"),
        crate_root.join("src/descriptor/host.rs"),
        crate_root.join("src/host.rs"),
        crate_root.join("src/indirect.rs"),
    ];
    collect_mapping_sources(&crate_root.join("src/pipeline"), &mut files);
    collect_mapping_sources(&workspace.join("crates/larp-shader/src"), &mut files);
    files.sort();
    files.dedup();

    let mut hash = blake3::Hasher::new();
    hash.update(b"VODKA-PIPELINE-MAPPING-SOURCES-v1\0");
    for path in files {
        println!("cargo:rerun-if-changed={}", path.display());
        let relative = path
            .strip_prefix(workspace)
            .expect("mapping source inside workspace");
        let name = relative.to_string_lossy().replace('\\', "/");
        let bytes =
            std::fs::read(&path).unwrap_or_else(|e| panic!("reading {}: {e}", path.display()));
        hash.update(&(name.len() as u64).to_le_bytes());
        hash.update(name.as_bytes());
        hash.update(&(bytes.len() as u64).to_le_bytes());
        hash.update(&bytes);
    }
    println!(
        "cargo:rustc-env=LARP_PIPELINE_MAP_COMPAT={}",
        hash.finalize().to_hex()
    );
}

fn collect_mapping_sources(root: &Path, files: &mut Vec<PathBuf>) {
    let mut entries = std::fs::read_dir(root)
        .unwrap_or_else(|e| panic!("reading {}: {e}", root.display()))
        .map(|entry| {
            entry
                .unwrap_or_else(|e| panic!("reading source entry: {e}"))
                .path()
        })
        .collect::<Vec<_>>();
    entries.sort();
    for path in entries {
        if path.is_dir() {
            collect_mapping_sources(&path, files);
        } else if path.extension().is_some_and(|ext| ext == "rs")
            && path.file_name().is_none_or(|name| name != "manifest.rs")
        {
            files.push(path);
        }
    }
}
