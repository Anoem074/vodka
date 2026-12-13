#include "wave_bench.hpp"
#include <windows.h>
#include <wrl/client.h>
#include <algorithm>
#include <chrono>
#include <cmath>
#include <cstdint>
#include <cstring>
#include <fstream>
#include <iomanip>
#include <iostream>
#include <stdexcept>
#include <vector>

using Microsoft::WRL::ComPtr;
using Clock = std::chrono::steady_clock;

static void wave_check(HRESULT hr, const char* what) {
    if (FAILED(hr)) throw std::runtime_error(std::string(what) + " failed (HRESULT " + std::to_string((uint32_t)hr) + ")");
}
static double wave_ms(Clock::duration d) { return std::chrono::duration<double, std::milli>(d).count(); }
static std::vector<std::uint8_t> read_blob(const std::wstring& path) {
    std::ifstream file(path, std::ios::binary | std::ios::ate);
    if (!file) throw std::runtime_error("cannot open compiled wave shader");
    const auto size = file.tellg();
    if (size <= 0) throw std::runtime_error("compiled wave shader is empty");
    std::vector<std::uint8_t> bytes(static_cast<size_t>(size));
    file.seekg(0);
    file.read(reinterpret_cast<char*>(bytes.data()), size);
    if (!file) throw std::runtime_error("cannot read compiled wave shader");
    return bytes;
}

static ComPtr<ID3D12RootSignature> wave_root(ID3D12Device* device) {
    D3D12_ROOT_PARAMETER params[2]{};
    params[0].ParameterType = D3D12_ROOT_PARAMETER_TYPE_UAV;
    params[0].Descriptor.ShaderRegister = 0;
    params[0].Descriptor.RegisterSpace = 0;
    params[0].ShaderVisibility = D3D12_SHADER_VISIBILITY_ALL;
    params[1].ParameterType = D3D12_ROOT_PARAMETER_TYPE_32BIT_CONSTANTS;
    params[1].Constants.ShaderRegister = 0;
    params[1].Constants.RegisterSpace = 0;
    params[1].Constants.Num32BitValues = 4;
    params[1].ShaderVisibility = D3D12_SHADER_VISIBILITY_ALL;
    D3D12_ROOT_SIGNATURE_DESC desc{};
    desc.NumParameters = 2;
    desc.pParameters = params;
    desc.Flags = D3D12_ROOT_SIGNATURE_FLAG_NONE;
    ComPtr<ID3DBlob> blob, errors;
    wave_check(D3D12SerializeRootSignature(&desc, D3D_ROOT_SIGNATURE_VERSION_1,
                                           &blob, &errors), "SerializeRootSignature");
    ComPtr<ID3D12RootSignature> root;
    wave_check(device->CreateRootSignature(0, blob->GetBufferPointer(), blob->GetBufferSize(),
                                           IID_PPV_ARGS(&root)), "CreateRootSignature");
    return root;
}

static D3D12_HEAP_PROPERTIES heap_props(D3D12_HEAP_TYPE type) {
    D3D12_HEAP_PROPERTIES p{};
    p.Type = type;
    return p;
}
static D3D12_RESOURCE_DESC buffer_desc(UINT64 bytes, D3D12_RESOURCE_FLAGS flags) {
    D3D12_RESOURCE_DESC d{};
    d.Dimension = D3D12_RESOURCE_DIMENSION_BUFFER;
    d.Width = bytes;
    d.Height = 1;
    d.DepthOrArraySize = 1;
    d.MipLevels = 1;
    d.SampleDesc.Count = 1;
    d.Layout = D3D12_TEXTURE_LAYOUT_ROW_MAJOR;
    d.Flags = flags;
    return d;
}

static void validate_wave_output(ID3D12Resource* readback, UINT waveSize) {
    constexpr UINT count = 262144, seed = 7;
    const float scale = 1.25f, bias = 0.07f;
    void* mapped = nullptr;
    D3D12_RANGE readRange{0, UINT64(count) * 16};
    wave_check(readback->Map(0, &readRange, &mapped), "Map wave readback");
    const auto* actual = static_cast<const float*>(mapped);
    UINT checked = 0;
    for (UINT i = 0; i < count; ++i) {
        float values[32]{};
        const UINT groupBase = (i / waveSize) * waveSize;
        const UINT groupCount = (std::min)(waveSize, count - groupBase);
        for (UINT lane = 0; lane < groupCount; ++lane) {
            const UINT j = groupBase + lane;
            float v[4] = {j * 0.00013f + seed, lane * 0.0031f,
                          (j ^ seed) * 0.00071f, 1.0f};
            for (UINT k = 0; k < 12; ++k) {
                const float old[4] = {v[0], v[1], v[2], v[3]};
                float next[4];
                for (UINT c = 0; c < 4; ++c) {
                    const float rotated = old[(c + 1) & 3];
                    const float coefficient[4] = {0.91f, 1.03f, 0.97f, 1.01f};
                    next[c] = rotated * coefficient[c] + (old[c] * 0.37f + bias);
                }
                std::memcpy(v, next, sizeof(v));
                if (((j + k + seed) & 7) < 3) {
                    const float x = v[0], y = v[1];
                    v[0] = y + x * 0.13f;
                    v[1] = x + y * 0.13f;
                }
            }
            values[lane] = v[0] + v[1] + v[2];
        }
        float sum = 0.0f;
        for (UINT lane = 0; lane < groupCount; ++lane) sum += values[lane];
        const UINT lane = i - groupBase;
        float v[4] = {i * 0.00013f + seed, lane * 0.0031f,
                      (i ^ seed) * 0.00071f, 1.0f};
        for (UINT k = 0; k < 12; ++k) {
            const float old[4] = {v[0], v[1], v[2], v[3]};
            float next[4];
            for (UINT c = 0; c < 4; ++c) {
                const float rotated = old[(c + 1) & 3];
                const float coefficient[4] = {0.91f, 1.03f, 0.97f, 1.01f};
                next[c] = rotated * coefficient[c] + (old[c] * 0.37f + bias);
            }
            std::memcpy(v, next, sizeof(v));
            if (((i + k + seed) & 7) < 3) {
                const float x = v[0], y = v[1];
                v[0] = y + x * 0.13f;
                v[1] = x + y * 0.13f;
            }
        }
        const float expected[4] = {v[0] * scale + sum * 0.00001f,
                                   v[1] * scale + sum * 0.00001f,
                                   v[2] * scale + sum * 0.00001f,
                                   v[3] * scale + sum * 0.00001f};
        for (UINT c = 0; c < 4; ++c) {
            const float got = actual[i * 4 + c];
            const float tolerance = (std::max)(0.002f, std::abs(expected[c]) * 0.001f);
            if (!std::isfinite(got) || std::abs(got - expected[c]) > tolerance) {
                readback->Unmap(0, nullptr);
                throw std::runtime_error("wave" + std::to_string(waveSize) +
                    " output mismatch at element " + std::to_string(i) +
                    " component " + std::to_string(c) + ": got " + std::to_string(got) +
                    ", expected " + std::to_string(expected[c]));
            }
        }
        ++checked;
    }
    readback->Unmap(0, nullptr);
    std::wcout << L"wave" << waveSize << L"Correctness=PASS checkedFloat4=" << checked << L"\n";
}

static void run_variant(ID3D12Device* device, ID3D12CommandQueue* queue,
                        ID3D12RootSignature* root, const std::vector<std::uint8_t>& shader,
                        UINT waveSize) {
    D3D12_COMPUTE_PIPELINE_STATE_DESC pd{};
    pd.pRootSignature = root;
    pd.CS = {shader.data(), shader.size()};
    auto psoStart = Clock::now();
    ComPtr<ID3D12PipelineState> pso;
    wave_check(device->CreateComputePipelineState(&pd, IID_PPV_ARGS(&pso)), "CreateComputePipelineState");
    const double firstPsoMs = wave_ms(Clock::now() - psoStart);
    std::vector<double> warmPsoMs;
    for (UINT i = 0; i < 8; ++i) {
        const auto start = Clock::now();
        ComPtr<ID3D12PipelineState> warm;
        wave_check(device->CreateComputePipelineState(&pd, IID_PPV_ARGS(&warm)), "Create warm compute PSO");
        warmPsoMs.push_back(wave_ms(Clock::now() - start));
    }
    std::sort(warmPsoMs.begin(), warmPsoMs.end());
    const double warmPsoMedianMs = (warmPsoMs[3] + warmPsoMs[4]) / 2.0;
    constexpr UINT count = 262144, repeats = 9, dispatches = 10;
    constexpr UINT64 outputBytes = UINT64(count) * 16;
    const auto defaultHeap = heap_props(D3D12_HEAP_TYPE_DEFAULT);
    const auto readHeap = heap_props(D3D12_HEAP_TYPE_READBACK);
    auto outputDesc = buffer_desc(outputBytes, D3D12_RESOURCE_FLAG_ALLOW_UNORDERED_ACCESS);
    auto copyDesc = buffer_desc(outputBytes, D3D12_RESOURCE_FLAG_NONE);
    ComPtr<ID3D12Resource> output, outputReadback, timestampReadback;
    wave_check(device->CreateCommittedResource(&defaultHeap, D3D12_HEAP_FLAG_NONE, &outputDesc,
        D3D12_RESOURCE_STATE_UNORDERED_ACCESS, nullptr, IID_PPV_ARGS(&output)), "Create wave output");
    wave_check(device->CreateCommittedResource(&readHeap, D3D12_HEAP_FLAG_NONE, &copyDesc,
        D3D12_RESOURCE_STATE_COPY_DEST, nullptr, IID_PPV_ARGS(&outputReadback)), "Create output readback");
    auto queryDesc = buffer_desc(UINT64(repeats) * 16, D3D12_RESOURCE_FLAG_NONE);
    wave_check(device->CreateCommittedResource(&readHeap, D3D12_HEAP_FLAG_NONE, &queryDesc,
        D3D12_RESOURCE_STATE_COPY_DEST, nullptr, IID_PPV_ARGS(&timestampReadback)), "Create timestamp readback");
    D3D12_QUERY_HEAP_DESC qd{};
    qd.Type = D3D12_QUERY_HEAP_TYPE_TIMESTAMP;
    qd.Count = repeats * 2;
    ComPtr<ID3D12QueryHeap> queries;
    wave_check(device->CreateQueryHeap(&qd, IID_PPV_ARGS(&queries)), "Create timestamp query heap");
    // The supplied queue is direct; timestamp frequency is queried from it.
    UINT64 frequency = 0;
    wave_check(queue->GetTimestampFrequency(&frequency), "GetTimestampFrequency");
    if (!frequency) throw std::runtime_error("D3D12 timestamp frequency is zero");
    ComPtr<ID3D12CommandAllocator> allocator;
    wave_check(device->CreateCommandAllocator(D3D12_COMMAND_LIST_TYPE_DIRECT, IID_PPV_ARGS(&allocator)), "Create wave allocator");
    ComPtr<ID3D12GraphicsCommandList> list;
    wave_check(device->CreateCommandList(0, D3D12_COMMAND_LIST_TYPE_DIRECT, allocator.Get(), pso.Get(), IID_PPV_ARGS(&list)), "Create wave list");
    list->SetComputeRootSignature(root);
    list->SetComputeRootUnorderedAccessView(0, output->GetGPUVirtualAddress());
    UINT values[4] = {count, 7, 0, 0};
    const float scale = 1.25f, bias = 0.07f;
    std::memcpy(&values[2], &scale, sizeof(float));
    std::memcpy(&values[3], &bias, sizeof(float));
    list->SetComputeRoot32BitConstants(1, 4, values, 0);
    std::vector<double> gpuMs;
    gpuMs.reserve(repeats);
    ComPtr<ID3D12Fence> fence;
    wave_check(device->CreateFence(0, D3D12_FENCE_FLAG_NONE, IID_PPV_ARGS(&fence)), "Create wave fence");
    HANDLE eventHandle = CreateEventW(nullptr, FALSE, FALSE, nullptr);
    if (!eventHandle) throw std::runtime_error("CreateEvent for wave test failed");
    UINT64 fenceValue = 0;
    auto waitGpu = [&] {
        const UINT64 target = ++fenceValue;
        wave_check(queue->Signal(fence.Get(), target), "Signal wave fence");
        if (fence->GetCompletedValue() < target) {
            wave_check(fence->SetEventOnCompletion(target, eventHandle), "SetEventOnCompletion wave");
            if (WaitForSingleObject(eventHandle, INFINITE) != WAIT_OBJECT_0) throw std::runtime_error("wave fence wait failed");
        }
    };
    ID3D12CommandList* lists[] = {list.Get()};
    for (UINT r = 0; r < repeats; ++r) {
        if (r) {
            wave_check(allocator->Reset(), "Reset wave allocator");
            wave_check(list->Reset(allocator.Get(), pso.Get()), "Reset wave list");
            list->SetComputeRootSignature(root);
            list->SetComputeRootUnorderedAccessView(0, output->GetGPUVirtualAddress());
            list->SetComputeRoot32BitConstants(1, 4, values, 0);
        }
        list->EndQuery(queries.Get(), D3D12_QUERY_TYPE_TIMESTAMP, r * 2);
        for (UINT d = 0; d < dispatches; ++d) list->Dispatch(count / 128, 1, 1);
        list->EndQuery(queries.Get(), D3D12_QUERY_TYPE_TIMESTAMP, r * 2 + 1);
        list->ResolveQueryData(queries.Get(), D3D12_QUERY_TYPE_TIMESTAMP, r * 2, 2,
                               timestampReadback.Get(), UINT64(r) * 16);
        if (r + 1 == repeats) {
            D3D12_RESOURCE_BARRIER barrier{};
            barrier.Type = D3D12_RESOURCE_BARRIER_TYPE_TRANSITION;
            barrier.Transition.pResource = output.Get();
            barrier.Transition.Subresource = D3D12_RESOURCE_BARRIER_ALL_SUBRESOURCES;
            barrier.Transition.StateBefore = D3D12_RESOURCE_STATE_UNORDERED_ACCESS;
            barrier.Transition.StateAfter = D3D12_RESOURCE_STATE_COPY_SOURCE;
            list->ResourceBarrier(1, &barrier);
            list->CopyBufferRegion(outputReadback.Get(), 0, output.Get(), 0, outputBytes);
        }
        wave_check(list->Close(), "Close wave list");
        queue->ExecuteCommandLists(1, lists);
        waitGpu();
    }
    CloseHandle(eventHandle);
    UINT64* timestamps = nullptr;
    D3D12_RANGE queryRange{0, UINT64(repeats) * 16};
    wave_check(timestampReadback->Map(0, &queryRange, reinterpret_cast<void**>(&timestamps)), "Map wave timestamps");
    for (UINT r = 0; r < repeats; ++r) {
        gpuMs.push_back(double(timestamps[r * 2 + 1] - timestamps[r * 2]) * 1000.0 / double(frequency) / dispatches);
    }
    timestampReadback->Unmap(0, nullptr);
    validate_wave_output(outputReadback.Get(), waveSize);
    std::sort(gpuMs.begin(), gpuMs.end());
    std::wcout << std::fixed << std::setprecision(4)
               << L"wave" << waveSize << L" firstPsoCpuMs=" << firstPsoMs
               << L" warmPsoCpuMsMedian=" << warmPsoMedianMs
               << L" dispatchGpuMsMedian=" << gpuMs[gpuMs.size() / 2]
               << L" dispatchesPerSample=" << dispatches
               << L" timestamps=GPU timestamp queries; workload=synthetic\n";
    pso.Reset();
}

int run_wave_bench(ID3D12Device* device, ID3D12CommandQueue* queue,
                   const std::wstring& wave16Path, const std::wstring& wave32Path) {
    try {
        D3D12_FEATURE_DATA_D3D12_OPTIONS1 options{};
        wave_check(device->CheckFeatureSupport(D3D12_FEATURE_D3D12_OPTIONS1, &options, sizeof(options)), "Check wave support");
        if (!options.WaveOps || options.WaveLaneCountMin > 16 || options.WaveLaneCountMax < 32) {
            throw std::runtime_error("adapter does not report WaveOps with supported lane range covering 16 and 32");
        }
        std::wcout << L"waveCapabilities=WaveOps minLanes=" << options.WaveLaneCountMin
                   << L" maxLanes=" << options.WaveLaneCountMax << L"\n";
        auto wave16 = read_blob(wave16Path);
        auto wave32 = read_blob(wave32Path);
        auto root = wave_root(device);
        run_variant(device, queue, root.Get(), wave16, 16);
        run_variant(device, queue, root.Get(), wave32, 32);
        return 0;
    } catch (const std::exception& e) {
        std::cerr << "wave benchmark failed: " << e.what() << "\n";
        return 1;
    }
}
