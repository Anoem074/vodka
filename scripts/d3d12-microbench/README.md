# Synthetic D3D12 microbench

Build from a Visual Studio 2022 developer PowerShell with CMake installed:

```powershell
cmake -S scripts/d3d12-microbench -B target/intel-arc-validation/microbench -G "Visual Studio 17 2022" -A x64
cmake --build target/intel-arc-validation/microbench --config Release
target/intel-arc-validation/microbench/Release/vodka_d3d12_arc_microbench.exe
```

The executable selects PCI ID `8086:e20b` and reports CPU time for 10,000 empty command-list submissions, 100,000 CPU descriptor writes, resource-barrier recording and queue/fence round trip, and 512 MiB of default-heap to readback-heap copies. It also reports the current DXGI local-memory budget and usage.

## Shader compiler and wave-size workloads

Run the generated DXC compilation sweep on a Windows machine with DXC:

```powershell
pwsh -NoProfile -File scripts/shader-compile-bench.ps1
```

The default sweep compiles 48 generated SM 6.6 compute shaders at each of wave sizes 16 and 32, testing 4/6/8/10/12/16 concurrent DXC processes twice. DXIL validation stays enabled. Results go under `target/intel-arc-validation/shader-compile-bench/` as CSV and JSON. Repetition 1 is labelled process-cold; later runs only benefit from the OS file cache, not a persistent shader cache. This measures DXC, not VODKA's console-shader translation or game loading.

To measure the actual repository shader-build corpus (without modifying its outputs or invoking a game), run:

```powershell
pwsh -NoProfile -File scripts/replacement-compile-bench.ps1
```

This compiles every `shaders/replace/*.hlsl` source, plus the same special `-Od` variant as `apps/larp/build.rs`, with the exact SM 6.6 stage profiles and DXC flags used by that build. It sweeps the same 4/6/8/10/12/16 worker counts twice, samples aggregate DXC working set/private bytes every 40 ms, and writes under `target/intel-arc-validation/replacement-compile-bench/`. It does not measure title-shader translation, PSO cache behavior or in-game shader loading.

Build the D3D12 executable, then run the wave tests:

```powershell
pwsh -NoProfile -File scripts/d3d12-microbench/run-wave-bench.ps1
```

The script compiles `[WaveSize(16)]` and `[WaveSize(32)]` variants, checks the adapter's reported WaveOps and lane limits, measures first and repeated D3D12 compute PSO creation, then dispatches both shaders on PCI ID `8086:e20b`. GPU timestamps isolate dispatch time from CPU submission/fence waits. A CPU reference checks every output vector for both variants. Five repeated runs write `results.json` and `raw-runs.txt` under `target/intel-arc-validation/wave-bench/`. The workload exercises wave reductions, divergent branches, vector math and UAV writes; it does not represent a VODKA shader or game scene. No wave-size preference is applied to VODKA based on this synthetic workload alone.

These are synthetic API and transfer checks. They do not model VODKA or game FPS, shader execution, texture residency, Resizable BAR, or WDDM behavior under a game workload. The copy number is an end-to-end queue/fence throughput measurement, not a pure VRAM bandwidth result. Compare repeated runs under the same driver, power state, desktop load, and display configuration; do not compare this result directly with game FPS.

On this machine, Windows Graphics Tools is not installed. With administrator rights, install it using:

```powershell
Add-WindowsCapability -Online -Name "Tools.Graphics.DirectX~~~~0.0.1.0"
```

Windows Settings also exposes it under **System → Optional features → Add an optional feature → Graphics Tools**. This optional component supplies the Direct3D 12 debug layer; current D3D12 reference comparisons ran without debug-message validation.
