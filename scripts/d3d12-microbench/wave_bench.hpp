#pragma once
#include <d3d12.h>
#include <string>

int run_wave_bench(ID3D12Device* device, ID3D12CommandQueue* queue,
                   const std::wstring& wave16Path, const std::wstring& wave32Path);
