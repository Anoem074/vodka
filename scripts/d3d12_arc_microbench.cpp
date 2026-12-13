// Synthetic D3D12 microbenchmarks for a local hardware adapter.
// These numbers characterize API/driver paths, not VODKA or game FPS.
#include <windows.h>
#include <d3d12.h>
#include <dxgi1_6.h>
#include <wrl/client.h>
#include <chrono>
#include <cstdint>
#include <iomanip>
#include <iostream>
#include <stdexcept>
#include <string>
#include <vector>
#include "d3d12-microbench/wave_bench.hpp"

using Microsoft::WRL::ComPtr;
using Clock = std::chrono::steady_clock;

static void check(HRESULT hr, const char* what) {
    if (FAILED(hr)) throw std::runtime_error(std::string(what) + " failed (HRESULT " + std::to_string((uint32_t)hr) + ")");
}
static double ms(Clock::duration d) { return std::chrono::duration<double, std::milli>(d).count(); }

int wmain(int argc, wchar_t** argv) try {
    ComPtr<IDXGIFactory6> factory;
    check(CreateDXGIFactory2(0, IID_PPV_ARGS(&factory)), "CreateDXGIFactory2");
    ComPtr<IDXGIAdapter1> adapter;
    DXGI_ADAPTER_DESC1 desc{};
    for (UINT i = 0; factory->EnumAdapterByGpuPreference(i, DXGI_GPU_PREFERENCE_HIGH_PERFORMANCE, IID_PPV_ARGS(&adapter)) != DXGI_ERROR_NOT_FOUND; ++i) {
        check(adapter->GetDesc1(&desc), "GetDesc1");
        if (desc.VendorId == 0x8086 && desc.DeviceId == 0xe20b && !(desc.Flags & DXGI_ADAPTER_FLAG_SOFTWARE)) break;
        adapter.Reset();
    }
    if (!adapter) throw std::runtime_error("Intel Arc B580 (8086:e20b) was not found");

    ComPtr<ID3D12Device> device;
    check(D3D12CreateDevice(adapter.Get(), D3D_FEATURE_LEVEL_12_0, IID_PPV_ARGS(&device)), "D3D12CreateDevice");
    D3D12_COMMAND_QUEUE_DESC qd{};
    qd.Type = D3D12_COMMAND_LIST_TYPE_DIRECT;
    ComPtr<ID3D12CommandQueue> queue;
    check(device->CreateCommandQueue(&qd, IID_PPV_ARGS(&queue)), "CreateCommandQueue");
    ComPtr<ID3D12Fence> fence;
    check(device->CreateFence(0, D3D12_FENCE_FLAG_NONE, IID_PPV_ARGS(&fence)), "CreateFence");
    HANDLE eventHandle = CreateEventW(nullptr, FALSE, FALSE, nullptr);
    if (!eventHandle) throw std::runtime_error("CreateEvent failed");
    UINT64 fenceValue = 0;
    auto waitGpu = [&] {
        const UINT64 target = ++fenceValue;
        check(queue->Signal(fence.Get(), target), "Queue::Signal");
        if (fence->GetCompletedValue() < target) {
            check(fence->SetEventOnCompletion(target, eventHandle), "SetEventOnCompletion");
            if (WaitForSingleObject(eventHandle, INFINITE) != WAIT_OBJECT_0) throw std::runtime_error("GPU fence wait failed");
        }
    };

    ComPtr<ID3D12CommandAllocator> allocator;
    check(device->CreateCommandAllocator(D3D12_COMMAND_LIST_TYPE_DIRECT, IID_PPV_ARGS(&allocator)), "CreateCommandAllocator");
    ComPtr<ID3D12GraphicsCommandList> list;
    check(device->CreateCommandList(0, D3D12_COMMAND_LIST_TYPE_DIRECT, allocator.Get(), nullptr, IID_PPV_ARGS(&list)), "CreateCommandList");
    check(list->Close(), "Close empty command list");

    constexpr UINT submitCount = 10000;
    ID3D12CommandList* lists[] = { list.Get() };
    auto submitStart = Clock::now();
    for (UINT i = 0; i < submitCount; ++i) queue->ExecuteCommandLists(1, lists);
    const double submitCpuMs = ms(Clock::now() - submitStart);
    waitGpu();

    // Measure CPU descriptor writes and barrier recording separately from queue completion.
    constexpr UINT descriptorCount = 100000;
    D3D12_HEAP_PROPERTIES defaultHeap{};
    defaultHeap.Type = D3D12_HEAP_TYPE_DEFAULT;
    D3D12_RESOURCE_DESC colorDesc{};
    colorDesc.Dimension = D3D12_RESOURCE_DIMENSION_TEXTURE2D;
    colorDesc.Width = 256; colorDesc.Height = 256; colorDesc.DepthOrArraySize = 1; colorDesc.MipLevels = 1;
    colorDesc.Format = DXGI_FORMAT_R8G8B8A8_UNORM; colorDesc.SampleDesc.Count = 1;
    colorDesc.Layout = D3D12_TEXTURE_LAYOUT_UNKNOWN; colorDesc.Flags = D3D12_RESOURCE_FLAG_ALLOW_RENDER_TARGET;
    ComPtr<ID3D12Resource> color;
    check(device->CreateCommittedResource(&defaultHeap, D3D12_HEAP_FLAG_NONE, &colorDesc, D3D12_RESOURCE_STATE_COMMON, nullptr, IID_PPV_ARGS(&color)), "Create RTV resource");
    D3D12_DESCRIPTOR_HEAP_DESC hd{};
    hd.Type = D3D12_DESCRIPTOR_HEAP_TYPE_RTV; hd.NumDescriptors = descriptorCount;
    ComPtr<ID3D12DescriptorHeap> heap;
    check(device->CreateDescriptorHeap(&hd, IID_PPV_ARGS(&heap)), "Create RTV heap");
    const UINT stride = device->GetDescriptorHandleIncrementSize(D3D12_DESCRIPTOR_HEAP_TYPE_RTV);
    auto handle = heap->GetCPUDescriptorHandleForHeapStart();
    auto descriptorStart = Clock::now();
    for (UINT i = 0; i < descriptorCount; ++i) {
        device->CreateRenderTargetView(color.Get(), nullptr, handle);
        handle.ptr += stride;
    }
    const double descriptorCpuMs = ms(Clock::now() - descriptorStart);

    check(allocator->Reset(), "Reset command allocator");
    check(list->Reset(allocator.Get(), nullptr), "Reset command list for barriers");
    constexpr UINT barrierPairs = 4096;
    std::vector<D3D12_RESOURCE_BARRIER> barriers;
    barriers.reserve(barrierPairs * 2);
    for (UINT i = 0; i < barrierPairs; ++i) {
        D3D12_RESOURCE_BARRIER toCopy{};
        toCopy.Type = D3D12_RESOURCE_BARRIER_TYPE_TRANSITION;
        toCopy.Transition.pResource = color.Get();
        toCopy.Transition.Subresource = D3D12_RESOURCE_BARRIER_ALL_SUBRESOURCES;
        toCopy.Transition.StateBefore = D3D12_RESOURCE_STATE_COMMON;
        // Alternate valid states; each pair leaves the texture in COMMON.
        toCopy.Transition.StateAfter = D3D12_RESOURCE_STATE_COPY_DEST;
        D3D12_RESOURCE_BARRIER back = toCopy;
        back.Transition.StateBefore = D3D12_RESOURCE_STATE_COPY_DEST;
        back.Transition.StateAfter = D3D12_RESOURCE_STATE_COMMON;
        barriers.push_back(toCopy); barriers.push_back(back);
    }
    auto barrierRecordStart = Clock::now();
    list->ResourceBarrier((UINT)barriers.size(), barriers.data());
    const double barrierRecordMs = ms(Clock::now() - barrierRecordStart);
    check(list->Close(), "Close barrier list");
    auto barrierSubmitStart = Clock::now();
    queue->ExecuteCommandLists(1, lists);
    waitGpu();
    const double barrierRoundTripMs = ms(Clock::now() - barrierSubmitStart);

    constexpr UINT64 copyBytes = 64ull * 1024 * 1024;
    constexpr UINT copyIterations = 8;
    D3D12_RESOURCE_DESC bufferDesc{};
    bufferDesc.Dimension = D3D12_RESOURCE_DIMENSION_BUFFER;
    bufferDesc.Width = copyBytes; bufferDesc.Height = 1; bufferDesc.DepthOrArraySize = 1; bufferDesc.MipLevels = 1;
    bufferDesc.SampleDesc.Count = 1; bufferDesc.Layout = D3D12_TEXTURE_LAYOUT_ROW_MAJOR;
    ComPtr<ID3D12Resource> source, readback;
    check(device->CreateCommittedResource(&defaultHeap, D3D12_HEAP_FLAG_NONE, &bufferDesc, D3D12_RESOURCE_STATE_COPY_SOURCE, nullptr, IID_PPV_ARGS(&source)), "Create copy source");
    D3D12_HEAP_PROPERTIES readHeap{}; readHeap.Type = D3D12_HEAP_TYPE_READBACK;
    check(device->CreateCommittedResource(&readHeap, D3D12_HEAP_FLAG_NONE, &bufferDesc, D3D12_RESOURCE_STATE_COPY_DEST, nullptr, IID_PPV_ARGS(&readback)), "Create readback target");
    check(allocator->Reset(), "Reset command allocator for copies");
    check(list->Reset(allocator.Get(), nullptr), "Reset command list for copies");
    for (UINT i = 0; i < copyIterations; ++i) list->CopyBufferRegion(readback.Get(), 0, source.Get(), 0, copyBytes);
    check(list->Close(), "Close copy list");
    auto copyStart = Clock::now();
    queue->ExecuteCommandLists(1, lists);
    waitGpu();
    const double copyRoundTripMs = ms(Clock::now() - copyStart);
    const double copyMiBs = (double(copyBytes) * copyIterations / (1024.0 * 1024.0)) / (copyRoundTripMs / 1000.0);

    ComPtr<IDXGIAdapter3> adapter3;
    check(adapter.As(&adapter3), "Query IDXGIAdapter3");
    DXGI_QUERY_VIDEO_MEMORY_INFO memory{};
    check(adapter3->QueryVideoMemoryInfo(0, DXGI_MEMORY_SEGMENT_GROUP_LOCAL, &memory), "QueryVideoMemoryInfo local");

    std::wcout << std::fixed << std::setprecision(3)
               << L"adapter=" << desc.Description << L" vendor=0x" << std::hex << desc.VendorId << L" device=0x" << desc.DeviceId << std::dec << L" dedicatedMiB=" << (desc.DedicatedVideoMemory >> 20) << L"\n"
               << L"localBudgetMiB=" << (memory.Budget >> 20) << L" localUsageMiB=" << (memory.CurrentUsage >> 20) << L"\n"
               << L"emptySubmitCount=" << submitCount << L" cpuMs=" << submitCpuMs << L" nsPerSubmit=" << (submitCpuMs * 1.0e6 / submitCount) << L"\n"
               << L"descriptorWrites=" << descriptorCount << L" cpuMs=" << descriptorCpuMs << L" nsPerWrite=" << (descriptorCpuMs * 1.0e6 / descriptorCount) << L"\n"
               << L"barrierCount=" << barriers.size() << L" recordCpuMs=" << barrierRecordMs << L" submitAndFenceMs=" << barrierRoundTripMs << L"\n"
               << L"copyBytesPerIteration=" << copyBytes << L" iterations=" << copyIterations << L" submittedMiB=" << (copyBytes * copyIterations / (1024 * 1024)) << L" endToEndMiBPerSecond=" << copyMiBs << L" wallMs=" << copyRoundTripMs << L"\n"
               << L"note=synthetic measurements; CPU submission, descriptor creation, barriers, and copy throughput are not representative game FPS; WDDM budget is not physical VRAM and this tool does not verify Resizable BAR\n";
    if (argc != 1) {
        if (argc != 4 || std::wstring(argv[1]) != L"--wave-shaders") {
            throw std::runtime_error("usage: vodka_d3d12_arc_microbench.exe [--wave-shaders <wave16.dxil> <wave32.dxil>]");
        }
        if (run_wave_bench(device.Get(), queue.Get(), argv[2], argv[3]) != 0) return 1;
    }
    CloseHandle(eventHandle);
    return 0;
} catch (const std::exception& e) {
    std::cerr << "FAIL: " << e.what() << "\n";
    return 1;
}
