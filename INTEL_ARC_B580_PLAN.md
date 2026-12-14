# Intel Arc Battlemage compatibility and performance initiative

## Objective and target

Deliver a stable, correct D3D12 rendering path and useful XeSS integration for Intel Arc B580 (Battlemage / Xe2, 12 GB) on Windows 11, paired with Ryzen 7 5800X, 32 GB DDR4-3600, Resizable BAR, and a 1080p 180 Hz display. Preserve the existing AMD and NVIDIA paths. Optimize measured native rendering, loading, and frame pacing before judging generated FPS. No benchmark outcome is assumed.

This is a repository-wide initiative. The local Arc B580 has now exercised Intel's official XeSS 3.0.2 D3D12 samples and a repeatable synthetic D3D12 microbench. Those results validate API execution on this adapter, not game rendering, XMX counters, or game performance. Each remaining item below states its evidence, implementation criteria, and validation.

## Environment and acceptance evidence

- The Windows machine reports an Intel Arc B580 (`8086:e20b`), driver `32.0.101.9261`, and a Ryzen 7 5800X (8 cores / 16 threads). DXGI reports 12,118 MiB dedicated GPU memory. The Windows CIM `AdapterRAM` field under-reports this card and must not be used for VRAM budgeting.
- An ignored, opt-in B580 D3D12 contract test passed on this machine: feature level 12_0, Shader Model 6.6, WaveOps, wave lanes 16–32, discrete architecture, and Enhanced Barriers. The test is explicitly ignored in ordinary CI because it requires the named adapter and driver.
- Intel's official XeSS 3.0.2 SDK archive matched the repository-pinned archive SHA-256 and its SR, FG, XeLL DLLs and license matched their component hashes. The verified runtime was installed beside the debug app at `target/debug/xess`; DLL Authenticode signatures were checked. File versions are SR 2.0.2.68, FG 1.3.1.78 and XeLL 1.3.2.10. The Intel XeSS Inspector v2.5.1 executable's signature was valid.
- Intel's official SR sample was built and run on PCI ID `8086:e20b` with all seven SDK quality settings: Ultra Performance, Performance, Balanced, Quality, Ultra Quality, Ultra Quality Plus and AA. The live Inspector showed a running XeSS-SR context on the B580 and reported about 0.19 ms XeSS CPU time and 0.58 ms XeSS GPU time in the simple sample at the time of capture. Those timings are a momentary synthetic sample only; they are not game benchmarks and do not prove which execution units ran the network.
- The official FG sample was built and run on the B580 with 2x, 3x and 4x output multipliers. Each run reported at least 52 steady-state successful frame-generation presents after the expected initial `WARNING_TOO_FEW_FRAMES` warm-up result, and instrumented local sample copies logged successful XeSS-FG and XeLL context-destroy calls. A separate 12-frame run exited with code 0; the longer 60/240-frame runs logged correct steady-state statuses and teardown but returned code 1, which remains unexplained. XeSS Inspector showed the live FG context, XeLL Low Latency ON, valid frame history and ordered markers. Inspector did not expose a direct XMX-utilization counter in the views available here, so XMX execution is not claimed as measured.
- `scripts/d3d12-microbench` built and ran against the B580. One run measured 10,000 empty submissions at 105 ns/submission CPU time, 100,000 RTV descriptor writes at 100 ns/write, 8,192 barriers with 1.07 ms recording and 0.62 ms submit-plus-fence time, and 512 MiB of default-to-readback copies at 10,596 MiB/s end-to-end. These are isolated synthetic API/transfer measurements, not VODKA/game FPS or pure VRAM bandwidth. The test read a 11,349 MiB current DXGI local-memory budget with 64 MiB in use at the time; this varies with WDDM and other processes.
- Synthetic B580 D3D12 tests passed for command-list ring lifetimes, shared conversion heaps, guest-queue wait masks, and byte-exact GPU detiling. The detiling test could not enable the Windows D3D12 debug layer because the Graphics Tools/SDK layer is absent; the CPU/GPU output comparison still passed with that optional validation omitted.
- Intel Graphics Software later confirmed Resizable BAR enabled. A user-provided launcher log now records one capped gameplay run; its game-file provenance is not independently verified, it lacks actual internal-resolution/GPU-time evidence, and it ends with a device removal. It is not a matched performance benchmark or visual-correctness result.

## DXGI device-hung investigation (2026-12-13)

- The latest supplied `launcher.log` reports repeated `DXGI_ERROR_DEVICE_HUNG` (`0x887A0006`), followed by launcher-level `DXGI_ERROR_DEVICE_REMOVED` (`0x887A0005`). The host records graphics-queue submissions with batches of 32 command lists, multiple outstanding submissions, and pipeline activity including mesh/vertex, pixel and compute PSOs. One removal snapshot reports 12 submissions outstanding, 257 lists sent ahead, 12 submission workers not finished, and thousands of released objects. These facts identify the failure window, not the invalid GPU command or a specific lifetime error.
- The earliest removal snapshot explicitly said no GPU diagnostics were requested. A later run enabled DRED before device creation; its 18:40:26 removal report says 13 submissions were ahead of 257 lists, reports no page-fault address, and records the stopped list at command 124/273 (`Dispatch`). Commands 120–128 around that position include compute `ExecuteIndirect` and `Dispatch` operations with pipeline hashes `6d7fe7745ab9c6d8`, `3592426e3e9142d8`, `741447eb077ae6d3`, `f22a76fcb967ee59`, and `117143a278e9a631`. This narrows the failure window to a compute-heavy list but does not prove which command or shader caused removal. No D3D12 debug-layer messages were reported; do not infer the culprit from hashes alone.
- At least one failure run had XeSS SR Quality and XeSS FG 2x active while the native output was requested at 1920×1080; host async compute was also enabled. The log shows FG's generated-present stats and sub-millisecond XeLL waits before some failures, while VRAM usage was far below the reported WDDM budget. That narrows a useful controlled comparison, but does not exonerate or implicate FG, XeLL, async compute, or the renderer.
- The repeated descriptor warning is a real B580 capacity limitation: the runtime creates a 1,000,000-entry shader-visible view heap and clamps title indices beyond slot 606,782 to a null descriptor. An ignored hardware probe on PCI ID `8086:e20b` found 1,000,000 succeeds while 1,245,184, 1,638,402, 1,750,000 and 2,097,152 are rejected. The 1,638,402 threshold is required to fit the logged 1,245,184 title slots plus the host's null/single/staged regions. Larger-heap probing therefore cannot preserve those slots on this driver; the existing safe clamp remains necessary. The warning can explain missing resources, but it does not prove the device hang.
- Comparison with `origin/main` shows commit `4251f81` itself adds only a swap-chain dimensions log, benchmark/report scripts, and synthetic shader tests; it does not change production shader lowering, descriptor heaps, queue scheduling, barriers, or resource ownership. The earlier Intel commit `a1a3c78` changes XeSS-FG setup/cleanup, low-budget headroom, adapter reporting, driver-cache scanning and detile paths, but does not touch the queue/descriptor implementation implicated by the log. No regression from `4251f81` is supported by this evidence.
- The synthetic translated DXBC/XDAT arithmetic/branch compute workload was dispatched on the physical B580 with `LARP_D3D12_DRED=1`; GPU readback matched the CPU reference exactly (`[4.75, 2.0]`), and the latest two-dispatch timestamp was 3.906 µs in this single run. The test now has a 30-second bounded fence wait and reports the device removal reason rather than spinning forever. This test exercises translation, compute PSO creation, a direct-queue dispatch, UAV/readback transitions and shutdown; it does not reproduce the title's multi-queue, descriptor-indexed, mesh/graphics workload.
- The existing ignored physical-device contract and sparse-copy/unmap queue-ordering regression tests were run on the B580 and passed (SM 6.6, WaveOps lanes 16–32, enhanced barriers; copy fence wait and unmap ordering). They validate individual host contracts, but do not stress title-scale concurrent graphics/compute submission or mesh PSOs.
- Five repetitions of the existing synthetic D3D12 wave/microbenchmark passed on the B580. Wave16 and wave32 both matched CPU references; reported median single-dispatch GPU times were 0.0068 ms and 0.0074 ms, respectively. Across these runs, empty submission CPU cost was 67–86 ns/list, descriptor writes 82–94 ns/write, barrier recording 0.84–1.00 ms per 8,192 transitions, submit/fence 0.30–0.39 ms, and 512 MiB copy end-to-end throughput 10,665–10,697 MiB/s. These are isolated synthetic measurements, not VODKA or game FPS and not evidence for selecting a wave size.
- A separate B580 capacity probe and the translated compute workload both passed with the diagnostic environment set. No Windows Graphics Tools / D3D12 debug layer was enabled. Preserve the shader cache. Remaining blocker: obtain a fresh failure capture with launcher GPU crash diagnostics enabled (DRED), plus a controlled queue/FG on/off comparison using the same authorized workload. Until DRED identifies the breadcrumb/faulting resource, do not disable async compute or weaken descriptor/resource correctness as a supposed fix.

## Source and documentation audit

### Adapter support and D3D12 host

- `crates/larp-gpu/src/host.rs` selects DXGI high-performance adapters where DXGI 1.6 is available, filters software/WARP, prefers discrete GPUs, and runs a vendor-neutral `checked_device` gate. That gate currently requires feature level 12_0, Shader Model 6.6, and Enhanced Barriers. NVIDIA preparation is vendor-gated; Intel is not excluded.
- The host reports the selected adapter name/vendor/device/VRAM, queries wave-lane limits and uses the actual host device for optional D3D12 capabilities. These are sound foundations for Arc; a B580 should not require a vendor-only allowlist.
- `crates/larp-gpu/src/device.rs` answers the emulated console's D3D12.X feature contract. Its fixed console options are intentionally separate from the host GPU's actual feature queries. Keep this contract intact; do not make a host B580 capability appear to be a console capability.
- The adapter filter tests now explicitly cover Intel hardware acceptance and discrete preference without changing selection logic.

### Intel XeSS SDK/runtime status

- VODKA does not statically link a XeSS SDK. `crates/larp-gpu/src/xess.rs` dynamically loads `libxess.dll` and resolves the D3D12 SR APIs, then reports the loaded runtime version. `crates/larp-gpu/src/xefg.rs` dynamically loads `libxess_fg.dll` and `libxell.dll` and models the API structures/exports documented by XeSS SDK 3.0. Therefore the exact runtime version is not a compile-time VODKA version; it is detected at launch.
- At audit time, Intel's official `intel/xess` repository presents XeSS 3 as the SDK and its Releases page lists 3.0.2 as Latest. VODKA targets the XeSS 3 runtime package; archive and component hashes were checked against the manifest. The FG header confirms VODKA's `u32::MAX` initialization value is `XEFG_SWAPCHAIN_USE_MAX_SUPPORTED_INTERPOLATED_FRAMES`. Intel's D3D12 sample successfully initialized, rendered, presented, and destroyed SR, FG and XeLL contexts on the B580. VODKA's in-game proxy-swapchain path still needs a game build and game workload.
- The launcher's runtime installer pins Intel's official `v3.0.2` archive and hashes `libxess.dll`, `libxess_fg.dll`, `libxell.dll`, and `LICENSE.txt`. Signer validation allows the official XeLL component's Microsoft Windows Hardware Compatibility Publisher signature while requiring the Intel signer for the other components. The app dynamically reports SR and FG versions at run time. The SDK sample and Inspector confirmed a live B580 SR/FG context; this still does not expose a direct XMX counter.
- Intel's official XeSS 3 page lists Battlemage among XMX-capable Arc platforms, with XeSS-SR, XeSS-FG, and XeLL on DirectX 12. It lists cross-vendor SR at Shader Model 6.4 / DP4a. The FG guide lists Battlemage and driver 32.0.101.7029 or later. The installed B580 driver is 32.0.101.9261. SR/FG execution was observed in Inspector, but its available views did not show an XMX busy/utilization counter. A GPU hardware-counter capture is still required to claim actual XMX activity.
- Current FG setup calls XeLL sleep and marker APIs, links its context to XeSS FG, queries the supported interpolation count and clamps the selected multiplier. The code supports 2x–4x choices. This audit found that a reported interpolation maximum of zero was raised to one, causing an invalid generated-frame request instead of a safe fallback. VODKA now treats zero as unsupported, checks the XeLL mode, properties, and multiplier setup results, and destroys partially initialized contexts in setup failure paths. Focused tests pass; the Intel sample path was also validated on B580, while VODKA's game proxy-swapchain path remains untested.
- Intel documents XeLL as required for XeSS-FG, requires a flip-model chain and recommends the monitor be connected to the rendering GPU. Its guide warns against simultaneous latency-reduction systems/frame limiters and requires VSync interval 1 when XeLL latency reduction is enabled with VSync. These are runtime behavior items for the physical display path.

### Shader translation and rendering

- Translation has explicit NVIDIA- and AMD-gated behavior (including NVIDIA float forms/user-data layout and AMD-specific workarounds). Intel currently follows the generic path and is not mistaken for either vendor. Vendor-specific workarounds must remain evidence-gated.
- The translation pipeline lowers console shader code to host DXIL. Host wave widths are queried; replacement HLSL includes wave32/wave64-sensitive work and D3D12 ray tracing. Required shaders have build-time compilation and pipeline validation paths. Do not mask failures with an incorrect fallback.
- The source and cache keys already include translation settings such as wave width, vendor-dependent code shape and shader contents. `shader_cache.rs`, `pipeline/manifest.rs`, `drivercache.rs`, and `apps/larp/build.rs` provide persistent application/driver cache paths and shader precompilation. Audit behavior and timing before adding another cache layer.
- Pipeline compilation already uses background workers and RAM-aware limits. On a 16-logical-thread, 32 GiB machine, the default cap is eight workers (and may be lower when free RAM is constrained); an AMD-specific compiler safeguard does not apply to the Ryzen CPU because it gates on GPU vendor. Preserve these safeguards until B580 cold/warm compile traces show a reason to tune them.
- Correctness still needs rendered-frame comparison/capture on Intel for textures, lighting, shadows, reflections, geometry, and post-processing. Source review and DXIL validation cannot establish visual correctness on a particular driver.

### Memory and submission

- `cardmem.rs` reads the real card budget and already leaves a 512 MiB reserve below its 10 GiB budget threshold when Ray Reconstruction or another frame-generation path is active. XeSS FG was omitted from that predicate even though it has its own swap chain and resources. Correct this using `xefg::presents()` and retain the existing budget policy.
- Texture streaming, resource placement, residency, and eviction already respond to the reported card budget. Do not tune a fixed 12 GB allowance: WDDM's usable budget varies by system and workload.
- Queue, barrier, descriptor, submission-ahead, and synchronization code is complex and shared by all vendors. No queue/barrier rewrite is justified without a B580 capture identifying a CPU submission bottleneck, GPU wait, or correctness defect.

### Launcher and diagnostics

- Launcher hardware detection already recognizes PCI vendor `0x8086`, labels Intel GPU names, offers XeSS runtime installation guidance, clamps XeSS FG multipliers on non-Intel GPUs, and hides NVIDIA-only settings from non-NVIDIA cards. Existing settings expose upscaler mode and frame generator. The “best performance” action used to choose FSR on every non-NVIDIA card; the implementation now selects XeSS Performance with FG off on Intel to prioritize rendered FPS, while preserving DLSS on NVIDIA and FSR elsewhere. This is a feature recommendation, not a measured performance preset.
- Launcher does not currently provide a distinct Intel Arc preset or XeLL-only toggle. A preset should be based on a reproducible B580 profile, not assumptions from the component list. XeLL-only control needs a separate lifecycle/pacing audit because the current XeLL integration is coupled to XeSS FG.
- Existing optional diagnostics include GPU timing/capture support, shader cache and pipeline reporting, memory budget summaries, device-removed diagnostics, and XeSS FG present/wait counters. Audit these before creating overlapping instrumentation. User-facing diagnostics must distinguish rendered frames from generated frames and label estimates as estimates.

## Work plan, ordered by evidence and risk

### Phase 1 — safe compatibility fixes (implemented and validated)

1. **XeSS FG memory reserve:** include active XeSS FG in the existing low-budget reserve predicate; add a pure unit test covering all reserve-trigger sources and no-feature case. Required allocations and FG remain enabled; only optional card-memory copies are constrained by the existing policy. Implemented; focused unit test passed.
2. **Intel adapter regression guard:** explicitly test that vendor `0x8086` is accepted as hardware and that a discrete Intel adapter wins over UMA while preserving DXGI order among discrete candidates. No Intel-only selection branch was added. Implemented; host tests passed, including adapter acceptance and hybrid preference. The ignored B580 D3D12 contract test also passed on this machine.
3. **Intel launcher recommendation:** use XeSS Performance with FG off from the explicit best-performance action, keeping the native rendered path primary. Implemented; launcher tests and production frontend build passed.
4. **Maintain changelog:** record user-visible behavior and validation status under Unreleased. Implemented.
5. **Build validation:** Rust 1.98.1 MSVC is available. `larp-gpu` tests, `larp` all-target checking, and the `vodka` binary build pass. Launcher tests and frontend production build also pass; the Tauri release launcher executable builds at `launcher/src-tauri/target/release/larp-launcher.exe`. The repository-wide `cargo fmt --check` reports extensive pre-existing formatting differences across unrelated files; no workspace-wide formatting was applied.
6. **Synthetic D3D12 acceptance:** command-list and conversion-ring lifetimes, queue wait masks, and byte-exact detiling passed on the B580. The Windows debug layer was unavailable, so detiling was compared against the CPU reference without debug-layer validation.

### Phase 2 — XeSS contract and compatibility

1. Compare VODKA's FFI structs, calling conventions, required exports, initialization flags, resource states, multiplier semantics, and context lifetime against Intel XeSS 3.0.2 headers/guides. The FG frame-count sentinel and package hashes were confirmed; the B580 ran all SDK SR quality enums and 2x/3x/4x sample output multipliers. Rerun the local matrix with `scripts/validate-xess-arc.ps1`. Keep runtime probing and safe pass-through behavior for missing/refused runtimes.
2. The SDK SR quality enum variants initialized and dispatched at their sample render/output dimensions. Confirm VODKA's title-specific render sizes and quality mapping under a legally obtained game build. Preserve the title's own TAAU path when XeSS refuses or cannot record a dispatch.
3. SR and FG were live in Intel XeSS Inspector on the B580. Obtain a supported Intel GPU hardware-counter capture to verify XMX activity explicitly; adapter selection and runtime success alone are not proof of unit utilization.
4. Sample FG 2x/3x/4x requests all produced steady-state successful statuses. Inspector showed XeLL Low Latency ON, valid frames and marker history. The local harness records each present and both context-destroy outcomes; longer sample processes sometimes return exit code 1 despite those logs, a test-sample issue still to diagnose. VODKA's game-specific proxy-swapchain resources, VSync, missing-DLL fallback, and runtime-reported multiplier must still be checked in-game.
5. Consider a XeLL-only feature only after mapping the game's sleep/marker hooks, limiter, Reflex path, VSync, and input-to-present latency. Do not run competing latency reducers.

### Phase 3 — shader and visual correctness audit

1. Inventory source translation, HLSL replacement, DXC profiles/flags, DXIL validation, pipeline creation, and cache keys. Identify all vendor gates and document why each exists.
2. Test wave operation and wave-width assumptions against the B580's queried D3D12 limits; preserve correctness for all reported wave widths. Do not add `WaveSize` variants until the shader semantics and driver support are verified.
3. Use legal test assets and deterministic captures to compare required render outputs (textures/materials, geometry, lighting, shadows, reflections, post-processing) between a reference adapter and B580. Fix only reproducible output/validation defects.
4. Measure cache cold/warm startup, PSO creation, DXC compilation, and shader stutter before optimizing precompilation or parallelism. The XeSS sample builds exercised sample shaders on this driver but did not isolate DXIL compile, PSO, or persistent-cache timings. Keep shader failures fatal when the shader is required.

### Phase 4 — D3D12, CPU, and memory profiling

1. The synthetic D3D12 microbench records empty-list submission, descriptor creation, transition-barrier recording and default-to-readback copy throughput. These numbers characterize basic API/transfer overhead only. Collect a VODKA/game run with CPU/GPU frame-time attribution, queue waits, pipeline misses, descriptor work, barrier validation, and GPU utilization. Separate Ryzen 7 5800X CPU-bound scenes from GPU-bound scenes; log the existing worker count and cache state to explain compile-related CPU spikes.
2. Use D3D12 debug layer/DRED and captures for device removal, barrier/state faults, resource residency, and memory pressure; inspect WDDM budget rather than physical VRAM capacity. Windows Graphics Tools is absent and elevation was unavailable. Install it from elevated PowerShell with `Add-WindowsCapability -Online -Name "Tools.Graphics.DirectX~~~~0.0.1.0"`, or Settings → System → Optional features → Add an optional feature → Graphics Tools.
3. Change command submission, barriers, async compute, descriptor heaps, allocation, or texture streaming only when a trace demonstrates wasted work or harmful synchronization. Require AMD/NVIDIA regression coverage for shared paths.
4. Measure copy traffic/allocation behavior before reducing mirrors; title-required resources and fallback paths must stay intact.

### Phase 5 — launcher, presets, and benchmark procedure

1. Keep generic Intel detection as the basis; verify the detected adapter is the same LUID the renderer selects on hybrid/multi-GPU machines.
2. The game now logs XeSS-FG's actual `max_supported_interpolations` and maximum total multiplier when a context is created; the launcher parses that capability and disables choices above the runtime ceiling, with localized help text. Missing-runtime guidance and runtime package hash checking remain in place.
3. Add Intel Arc Quality/Balanced/Performance presets only after collecting and documenting B580 measurements; preserve editable custom settings.
4. Extend diagnostics only where current logs lack actionable measured values. The host reports rendered-present 1% and 0.1% lows separately from XeSS FG generated/displayed counts. The 0.1% estimate remains weak on a short sample and needs a longer raw capture. Existing GPU timing, VRAM, shader compile/cache, and error counters remain available; use synchronization-heavy GPU timing cautiously. Intel XeSS Inspector provided actual SR GPU/CPU timings, FG frame validity, and XeLL state/markers on the synthetic sample.
5. Publish a reproducible procedure with driver/runtime versions, game/build/scene, display/VSync/VRR settings, resolution, upscaler mode, FG multiplier, cache state, warmup, sample duration, repeat count, and raw frametime logs. Never turn unmeasured estimates into benchmark results.

## Validation strategy

- For every code change: focused unit/regression test, then relevant crate/app compile; run broader workspace checks at milestones. Record failures separately from unavailable tests.
- For shader changes: DXC compile plus DXIL validation and host PSO creation where supported; then image comparison and representative game capture on B580.
- For D3D12 changes: validation layer/DRED/capture where practical, plus AMD/NVIDIA regressions on shared behavior.
- For runtime integration: use officially obtained Intel DLLs, report their detected version, exercise absent/unsupported/runtime-error paths, and use XeSS Inspector on B580.
- The physical B580 passed the D3D12 feature contract and executed the official XeSS sample matrix. A legal game workload and GPU hardware-counter capture are still needed to verify VODKA's visual correctness, actual XMX activity, in-game performance, frame pacing, and long-session stability. Windows Graphics Tools requires an administrator install on this host. Resizable BAR is verified enabled.

## Phases 6–11 execution update

The game workload is still unavailable, so no game FPS or visual-correctness result is claimed. These synthetic tests were run on the physical Intel Arc B580 selected by PCI ID `8086:e20b`, using the Windows SDK `dxc.exe` file/product version 1.8.2502.11, Windows SDK 10.0.26100.0, a Ryzen 7 5800X (16 logical processors), and 31.93 GiB reported system memory.

### Phase 6 — Intel shader execution and correctness

- Added `scripts/d3d12-microbench/wave_workload.hlsl`, DXC compilation for SM 6.6 `[WaveSize(16)]` and `[WaveSize(32)]`, and a D3D12 test that queries WaveOps/lane support, creates real compute PSOs, dispatches on the B580, uses GPU timestamp queries, and compares all 262,144 output vectors in each variant against a CPU reference.
- Both variants passed their output checks in five runs. Median GPU time per dispatch was 0.0068 ms (wave16) and 0.0074 ms (wave32) for this synthetic shader. First PSO creation and repeated PSO creation are recorded separately. The apparent wave16 advantage is small and workload-specific; no VODKA shader wave-size override was introduced.
- The workload and DXIL compile tests exercise scalar/vector math, divergent branches, a wave reduction and UAV stores. No PIX/Intel GPA register-pressure, occupancy, execution-unit or memory-counter capture was available, and no title-derived DXIL was supplied. Thus it cannot justify translator math rewrites or an Arc-only shader path.

### Phase 7 — shader compilation and cache loading

- Added `scripts/shader-compile-bench.ps1`: generated legal HLSL, SM 6.6 DXIL compilation at 4/6/8/10/12/16 concurrent DXC processes, two repetitions, CSV/JSON output and sampled process memory. On this host the two-run mean throughput was 61.74, 83.54, 98.99, 105.79, 103.58 and 104.07 shaders/s respectively. Ten workers led this standalone DXC process workload; 8–16 were close.
- These DXC runs do not measure VODKA's shader translation workers, D3D12 PSO driver cache, cold game startup, or cache hit rate. They therefore do not change VODKA's existing memory-aware runtime worker policy (which may reduce the default pool below the Ryzen's 12-worker nominal setting). The script labels later repetitions as warm OS file-cache runs and does not mislabel them as persistent shader-cache hits.
- Added `scripts/replacement-compile-bench.ps1` to exercise the exact repository replacement HLSL set and build flags: all 108 replacement sources plus the one NVIDIA `-Od` variant (109 variants). On the Ryzen 7 5800X, measured one-run times for 4/6/8/10/12/16 DXC workers were 31.97/23.39/19.41/17.00/16.21/15.42 seconds. Endpoints were repeated: 4 workers took 31.21 seconds (peak aggregate DXC working set 558 MiB; private bytes 515 MiB); 16 took 15.09 seconds (working set 1,634 MiB; private bytes 1,456 MiB). This is about 2.07x faster for the replacement-shader build, not a game-loading or frame-rate result.
- Based on that exact-source result and measured memory headroom, raised `apps/larp/build.rs`'s DXC parallel ceiling from 4 to 16, still capped by Cargo's `NUM_JOBS`. Shader outputs, compiler flags, profiles, validation and failure handling are unchanged. Lower Cargo job limits remain respected.
- Launcher shader preparation already reports scan/dedup/translation/pipeline timings, workers, cache hits/misses, skipped shaders and progress. Its existing tests cover interrupted, cold/warm and partial runs. Estimated time remaining is not exposed because the workload size and throughput are not stable enough to support a trustworthy ETA.

### Phase 8 — native D3D12 synthetic measurements

- Extended the existing synthetic D3D12 harness with repeated PSO creation and wave dispatch measurements. Across the final five repeated full harness runs, medians were 74.58 ns per empty command-list submission, 76.711 ns per RTV descriptor write, 0.839 ms to record 8,192 transitions, 0.314 ms submission-plus-fence round trip for that barrier list, and 10,707.086 MiB/s for 512 MiB of default-to-readback copies end-to-end.
- Those numbers are isolated synthetic CPU/driver/API tests. In particular, the copy measurement includes queue/fence wall time and is not pure VRAM bandwidth. The game still needs CPU/GPU frame-time attribution, queue idle and residency data before changing synchronization, barriers, descriptors, streaming or async compute.
- Implemented one safe non-NVIDIA optimization: the NVIDIA DXCache scanner now starts only when the selected D3D12 host vendor is NVIDIA. Intel/AMD/no-host paths no longer launch a periodic process address-space walker that only recognizes NVIDIA cache paths. A regression test covers Intel, AMD, NVIDIA and no-device selection; the NVIDIA behavior remains enabled.
- Intel Graphics Software later confirmed Resizable BAR enabled. GPU hardware counters/XMX utilization were not exposed by the available diagnostics. Do not infer XMX use from the GPU name, DXGI memory budget or XeSS Inspector context status.

### Phase 9 — compatibility follow-ups

- The official XeSS sample matrix and VODKA runtime negotiation work from phases 1–5 remain as recorded above. The long-sample exit code 1 after successful FG presents and context teardown remains unresolved; a shorter run exits 0. VODKA's game proxy-swapchain and in-game resources still need a game run.
- Standalone XeLL remains unavailable through the current VODKA pacing hooks and is not enabled speculatively. Missing runtime and unsupported FG count have safe runtime behavior and launcher guidance; game-startup fallback still needs a game build/run.
- Install the optional D3D12 validation layer from elevated PowerShell with `Add-WindowsCapability -Online -Name "Tools.Graphics.DirectX~~~~0.0.1.0"`, or Settings → System → Optional features → Add an optional feature → Graphics Tools. This was not installed because the task disallows administrator-level system changes without approval.

### Phase 10 — game benchmark readiness

- VODKA already logs rendered-present percentile lows and frame-time consistency, with XeSS-FG generated-frame counters separate. `LARP_GPU_TIMING`, `LARP_CARD_TIMES`, pipeline/shader cache counts and VRAM budget diagnostics are available for opt-in captures. The D3D12 synthetic reports now preserve raw repeated runs outside source control.
- No automated in-game before/after data was generated because the game is still installing. When available, use the same legal workload/scene, driver/runtime, display/VSync/VRR, 1080p native output, cold/warm cache state, warmup and timed duration across baseline and candidate builds. Record rendered FPS separately from generated/displayed FPS; include 1%/0.1% lows, CPU/GPU time, VRAM and crash logs. Do not claim game results from the synthetic benchmarks.

### Phase 11 — release builds

- Built optimized `vodka.exe` with the repository's existing release profile (fat LTO, line-table debug symbols) after the NVIDIA cache-scan gate, verified `vodka 0.1.0` startup/version output, built the production Tauri frontend and launcher, and ran all 55 launcher tests. No Rust profile or LTO changes are adopted without comparative release measurements.
- This working tree already contains broader uncommitted B580 changes from earlier phases. Use the built renderer and launcher for local validation only; the repository's packaging script intentionally rejects dirty checkouts unless `-AllowDirty` is passed, and no installer/package is created here.

## Official Intel references checked

- [XeSS SDK repository and supported technologies](https://github.com/intel/xess)
- [XeSS SDK releases](https://github.com/intel/xess/releases) (3.0.2 is listed as Latest as of this audit)
- [Intel XeSS 3 developer page and hardware support matrix](https://www.intel.com/content/www/us/en/developer/topic-technology/gamedev/xess.html)
- [Intel XeSS Inspector guide](https://www.intel.com/content/www/us/en/developer/articles/technical/intel-xess-inspector.html)
- [XeSS Frame Generation developer guide](https://github.com/intel/xess/blob/main/doc/xess_fg_developer_guide_english.md)
- [Xe Low Latency developer guide](https://github.com/intel/xess/blob/main/doc/xell_developer_guide_english.md)
- [Microsoft Graphics Tools / D3D12 debug-layer installation](https://learn.microsoft.com/en-us/windows/ai/directml/dml-debug-layer)

## Unresolved items

- The 2026-12-13 launcher log records a real Arc B580 device removal (`0x887A0005`) after the relay waited 30 seconds; 5 of 315,033 submissions remained unfinished. The run did not have D3D12 debug-layer messages, and the logged device reason does not identify the cause. The launcher’s crash advice was incorrectly labeling this as GPU memory pressure despite card use around 1.94 GiB against an 11.35 GiB budget; DXGI reset codes are now separated from explicit out-of-VRAM errors. A controlled repeat with D3D12/DRED diagnostics and driver version is still required before changing queue or memory behavior.
- The same run used a 60 FPS cap and reported 1920×1080 output, but title-owned TAAU internal resolution was not measured. XeSS runtime reporting showed 2.0.2, and Frame Generation timing stayed at 0.0 ms; the run therefore does not validate XeSS 3.0.2 Frame Generation or native internal 1080p.
- Cold shader preparation reported 0 cached / 25,753 newly translated shaders. During gameplay, pipeline creation coincided with 442–514 ms preparation hitches and thousands of pipelines being made. The run populated shader and pipeline caches, but no warm-cache repeat is available to measure the improvement.

## Phase status

| Phase | Status | Evidence / remaining gate |
| --- | --- | --- |
| 1. Safe compatibility fixes | Implemented and validated | XeSS FG VRAM headroom, Intel adapter regression tests, Intel best-performance selection, and changelog. Rust and launcher checks pass. |
| 2. XeSS SR / FG / XeLL | Official sample matrix passed; VODKA/game path partial | All SR quality settings and 2x/3x/4x sample multipliers ran on B580; Inspector confirmed SR, FG, XeLL and valid frames. Explicit XMX counter and VODKA in-game resource-path checks remain. |
| 3. Shader and visual correctness | Source audit complete; measured shader optimization pending | Generic Intel path and caches reviewed. Sample shader workload ran; DXIL/PSO/cache timing, game image comparisons, and wave16/32 shader variants were not measured. No unsubstantiated shader edits were made. |
| 4. D3D12 / CPU / VRAM profiling | Synthetic API benchmark and GPU tests passed; workload tuning pending | Added runnable D3D12 command/descriptor/barrier/copy microbench. The B580 D3D12 contract and GPU detile output comparison passed. Need repeated benchmark runs, debug layer, and game CPU/GPU traces; Resizable BAR is verified enabled. |
| 5. Launcher / diagnostics / benchmark | Runtime-reported XeSS multiplier gating implemented; game presets pending | Launcher consumes the actual XeSS-FG maximum from renderer logs and disables unsupported multiplier options. Tauri release executable builds. No measured game profile exists to justify Arc performance presets. |
| 6. Intel shader execution | Synthetic B580 wave-size harness implemented and run | Wave16/32 compiled, dispatched, and passed CPU output checks; wave16 was faster in this synthetic case only. No Arc-specific translator changes justified. |
| 7. Compilation and caching | Replacement shader build parallelism optimized and measured | Exact 109-variant replacement build was 2.07x faster at 16 vs 4 DXC workers on the target CPU; build ceiling is now 16 and follows Cargo job limits. Title shader cache/PSO hit rates remain unmeasured. |
| 8. D3D12 performance | Repeated synthetic API and GPU wave tests implemented and run | Five B580 samples include submission, descriptors, barriers, copies, PSO and GPU timestamps. Game CPU/GPU bottlenecks and game CPU/GPU timings remain unmeasured. |
| 9. Remaining compatibility | Partially resolved; external diagnostics and game path pending | Safe runtime fallback work is retained. Long FG sample exit code, XMX counter, standalone XeLL and in-game path remain open. |
| 10. Automated game performance | One capped gameplay log analyzed; matched validation pending | Renderer present percentiles are available in the log, but output is capped at 60 FPS, GPU time is zero/unavailable, internal TAAU dimensions are unknown, and no before/after pair exists. |
| 11. Production builds | Renderer and launcher built from final source | Fat-LTO renderer release and Tauri release build succeed; renderer version command passes. No profile setting change or installer package created. |

- VODKA's in-game SR/FG path, direct XMX utilization, full visual correctness, long-session stability, and user-perceived latency remain unverified. Intel Graphics Software later confirmed Resizable BAR enabled.
- XeLL standalone latency mode is not exposed and should remain unresolved until pacing/limiter/Reflex interactions are proven safe.
- One 60 FPS-capped run reports present-based 1%/0.1% low estimates and pipeline-related preparation hitches, but it does not measure uncapped performance, internal render resolution, GPU frame time, cold/warm comparison, or a matched baseline. Intel-specific shader/queue tuning and Arc presets remain measurement-dependent. The synthetic D3D12 timing data is not a game-performance result.

## Phases 12–19 execution update

The legal game workload remains unavailable because installation is still in progress. These phases do not claim game FPS or visual correctness, and avoid long GPU/CPU benchmarks that could compete with that installation.

### Phase 12 — Translator optimization

- Reviewed `larp_shader::emit::translate` through container parsing, native program extraction, post-FX edits, spill building, rule substitutions, IR construction, structural/resource analysis and DXIL emission. The generic lowerer already has constant/identity folding, dead-code and branch-fact cleanup, load simplification and wave-interval passes; its generated DXIL is covered by existing instruction-level fixtures and assertions.
- The existing legal synthetic tests exercise lowering helpers from generated GFX10 instruction words, but do not constitute a representative corpus through full `DXBC`/`XDAT` parsing, and do not provide title-like register pressure, end-to-end translation timing or a reliable CPU reference for all console operations. No translator rewrite or Intel-only wave16/32 variant was justified. The real B580 wave16/32 compute test from phase 6 is an isolated HLSL shader and remains workload-specific.
- Remaining gate: construct and validate representative full synthetic containers for the accepted native format, then compare DXIL and output references before timing translation on the target CPU and the resulting PSOs on the B580. Keep the existing fallback and required shader errors intact.

### Phase 13 — Runtime shader cache

- Reviewed the live content table and per-shader `OnceLock`, disk cache key (translator build/settings, wave mode, diagnostics mode, applicable rules, and container bytes), atomic disk writes, and shared in-flight PSO map. These already avoid repeated translation for a shader object, collapse equal shader contents and share equivalent pipeline creation.
- The cache's on-disk `get_or_convert` lookup is content-addressed but concurrent cold misses may independently convert the same key. No runtime trace demonstrates this happens often enough to justify synchronization or a cache-lock behavior change; the title corpus is not yet available. Cache-hit/miss and pipeline timings remain in the renderer logs.
- Remaining gate: measure actual duplicate cold requests, warm/cold translation and PSO reuse, compile worker contention, and memory use with a representative container corpus and later the game. Do not equate repeated OS-file-cache DXC numbers with VODKA disk-cache hits.

### Phase 14 — CPU execution

- No changes to the emulated console contract or guest translation were made. Current targeted evidence is the earlier exact replacement-HLSL build sweep; it supported the already-landed 16-worker build ceiling and did not measure runtime guest-to-host CPU costs.
- Remaining gate: collect a game scene's CPU submission, shader/PSO wait, copy, frame-wait, and worker traces, then profile the specific hot path in release mode. The 5800X worker count, lock, allocation, and batching choices stay unchanged absent that evidence.

### Phase 15 — Intel GPU rendering features

- No ray-tracing, resource-binding, memory-access or required rendering feature is disabled or given an Arc-only shortcut. Existing B580 D3D12 contract, synthetic wave, detile and API tests are recorded in phases 6–8.
- Remaining gate: legal representative workloads and supported Intel GPU performance counters (occupancy/register pressure/memory throughput/XMX) for any Xe2-specific optimization. The installed tools on this host did not expose a direct XMX counter; GPU identity or XeSS initialization is not proof of XMX use.

### Phase 16 — XeSS stability

- Existing XeSS SDK 3.0.2 sample tests exercised all listed SR quality modes and FG output multipliers 2x/3x/4x on the physical B580; XeSS Inspector showed SR, FG, XeLL low latency, valid frames and marker history. This does not validate VODKA's title swapchain/resources. The longer sample's exit code 1 after successful output/teardown remains open; repeated long stability runs were deferred while the game installation is ongoing.
- Standalone XeLL remains off until its interaction with the game's present pacing, limiter and Reflex hooks is proven. Resizable BAR is verified enabled; no direct XMX utilization counter was available. No BIOS change, reboot or administrator-level install was performed.

### Phase 17 — Release profile

- Kept the portable existing release profile (fat LTO). Its alternative ThinLTO/codegen-unit/Zen 3 or PGO configurations lack controlled release-mode comparisons on a representative workload, so none were adopted. The replacement HLSL build sweep measures DXC build work only, not renderer codegen or gameplay.

### Phase 18 — Benchmark capture

- Added opt-in `LARP_FRAME_CSV` output in the present meter. If unset, there is no CSV file I/O. If set, it records monotonic elapsed microseconds, each interval between returned rendered presents, and interval FPS; buffered writes flush every 120 rows. Write errors disable the capture and warn without changing rendering.
- Added `scripts/game-benchmark.ps1`: it starts the requested VODKA command, waits for the user to reach a repeatable scene, applies a configurable warmup, captures a fixed-duration sample, then waits for normal game closure before computing average rendered FPS, 1%/0.1% lows, median/p99/max frametime and saving raw sample/session CSV plus stdout/stderr logs and JSON metadata. It estimates sample bounds against the CSV file-creation timestamp to avoid confusing long startup/shader preparation time with capture elapsed time. It reports conservative CPU-preparation, GPU-wait, PSO-wait and memory-log indicators only when matching hitch/runtime fields exist. A prior `*-sample.csv` can be passed for a same-scene comparison.
- The present CSV does not count generated/displayed frames or measure CPU/GPU timings. Those values must come from the renderer's existing logs and supported external Intel/PresentMon diagnostics; per-frame GPU timing can impose synchronization and should not be enabled for an uninstrumented performance run. The runner is prepared but has not been used on the game.

### Phase 19 — Local release and rollback

- The pre-CSV release renderer and launcher were copied to `target/intel-arc-b580/rollback/` before rebuilding. These are rollback executables from the prior B580 phase build. A separate clean baseline was later built from unmodified `HEAD` in the detached worktree recorded below.
- Built a matching portable renderer and production launcher with VODKA's release packager, which verified both build IDs and all 164 replacement-shader files; the package zip and SHA-256 manifest are under `dist/`. The zip intentionally leaves optional XeSS binaries to the signed runtime installer.
- The release-folder network download stalled at a zero-byte partial archive, so it was stopped. The already-installed official XeSS 3.0.2 DLLs were rechecked against the packager's pinned SHA-256 hashes and Authenticode publishers, then copied with Intel's license to `dist/vodka-win64/xess/`. SR and FG DLLs are signed by Intel; XeLL is signed by Microsoft WHCP. The package folder's DLL hashes and signatures were checked again after the copy.
- Smoke-tested the staged renderer with `--version`; the staged renderer and launcher carry the same `VODKA_BUILD_ID`. The package contains its launcher, renderer, replacement shaders, licenses, README and verified runtime installer. No game files or proprietary assets are copied.

### First gameplay comparison procedure

1. Allow installation to finish. Launch the same legal game executable and load the same repeatable scene on the B580; set 1920×1080 output, native rendering, XeSS off and frame generation off for the first native baseline. Keep the 180 Hz display mode, VSync/VRR and all in-game settings fixed across runs.
2. Record driver/runtime versions, game build, scene/save location, graphics settings, resolution, VSync/VRR, and whether shader/pipeline caches are cold or warm. For cold runs, clear only VODKA's documented shader cache through the launcher; do not clear driver caches unless that is the explicit comparison variable.
3. From PowerShell, invoke the local runner with the renderer executable and normal VODKA arguments, e.g. `scripts/game-benchmark.ps1 -Executable target/release/vodka.exe -Arguments @('run','<legal-game.exe>','--execute') -WarmupSeconds 30 -DurationSeconds 120 -Label native1080p`. It prompts when the scene is ready and then marks the warmup and timed window.
4. Repeat the same run at least three times after warmup. Let the script finish its capture, then close VODKA normally when prompted. Keep each generated `*-sample.csv`, `*-summary.json`, stdout and stderr together.
5. Compare a later run with `-BaselineCsv <prior>-sample.csv`; use identical workload/cache conditions. The CSV's average and lows are rendered-present rates only. Report generated/displayed FPS separately from XeSS or supported PresentMon data, never by multiplying rendered FPS by the FG factor.
6. To identify bottlenecks, correlate frametime spikes with renderer CPU-preparation/GPU-wait and PSO/shader/cache logs, DXGI VRAM budget and supported GPU utilization diagnostics. Use an uninstrumented repeat for final FPS because synchronized profiling can alter pacing. Then separately enable XeSS Quality/Balanced/Performance and supported FG counts and retain native rendered FPS alongside generated/displayed results.

## Current validation for phases 12–19

- `cargo check -p larp-gpu` passed after adding optional CSV instrumentation.
- `cargo test -p larp-gpu --lib host::present_percentile_tests::rendered_present_low_percentiles_average_the_slowest_intervals` passed (1 test).
- The benchmark PowerShell script parses without syntax errors. It has not been run against the game or used to claim a performance result.
- VODKA's release packager completed successfully with `-AllowDirty -SkipInstaller`; renderer and production launcher builds passed, and the portable zip's own verification and SHA-256 generation completed. NSIS installer creation was skipped.
- The final staged folder is `dist/vodka-win64/`; the package archive and digest are `dist/vodka-win64.zip` and `dist/SHA256SUMS.txt`. Phase-11 rollback copies are in `target/intel-arc-b580/rollback/`. The release folder contains signed XeSS runtime files in `xess/`.

| Phase | Status | Evidence / remaining gate |
| --- | --- | --- |
| 12. Translator optimization | Audited, no speculative translator edits | Existing lowerer optimizations and fixtures reviewed; representative full synthetic DXBC/XDAT corpus, CPU output references and controlled translation/PSO timing remain needed. |
| 13. Runtime shader caching | Existing dedup/caches verified; no tuning justified | Per-shader `OnceLock`, content dedup, disk cache keys and shared in-flight PSO map exist; title duplicate-request and cold/warm measurements remain. |
| 14. CPU compatibility path | Existing diagnostics retained; game profile pending | No guest-contract changes without a measured 5800X hot path; runtime guest-to-host CPU frame attribution still needs gameplay. |
| 15. Intel GPU features | No unsafe feature downgrades | B580 D3D12/wave/detile/API validation from prior phases remains the synthetic evidence; Xe2 counters and representative rendering remain unavailable. |
| 16. XeSS stability | SDK/runtime verified and staged; long-run issue open | Official 3.0.2 DLL hashes/signers verified; SR/FG sample modes and XeLL shown by Inspector previously. A 60-frame FG rerun reproduced process exit code 1; its exit path remains unknown. XMX counter and VODKA game integration remain open; Resizable BAR is enabled. |
| 17. Release profile | Portable profile retained | No ThinLTO/codegen/PGO alternative adopted without a controlled representative workload. |
| 18. Benchmark automation | Implemented, syntax-checked, awaiting game | Optional rendered-present CSV plus warmup/duration/sample summary runner; no gameplay result yet and displayed FPS remains an external diagnostic. |
| 19. Local release | Portable package built; rollback preserved | Matching renderer/launcher IDs, 164 shaders and XeSS runtime files checked. A clean `HEAD` release baseline was built separately in the detached worktree; NSIS installer skipped. |

## Phases 20–27 final pre-game execution update

The game installation is still in progress. This update adds targeted engineering work and records prior B580 measurements without rerunning the large SDK matrix, wave sweep, D3D12 microbench or release packaging. No game FPS, image-quality or game-stutter result is claimed.

### Phase 20 — compatibility-layer performance

- VODKA does not translate whole guest CPU instruction streams: the x86-64 PE32+ title code is loaded and executed natively in-process. Guest platform imports route through HLE/host implementations. Only unsupported console or AMD-specific instructions take the exception/emulation slow path; recognized CLZERO sites already have a generated native thunk fast path and counters.
- Optimizing CPU translation or instruction dispatch broadly would target the wrong hot path. The relevant evidence must come from a legal title workload and per-frame attribution for HLE calls, exception slow paths, memory mappings and waits. No CPU semantic changes were made.

### Phase 21 — VODKA resource paths

- Existing physical B580 validation exercises VODKA's GPU detile/format conversion against a byte-exact CPU reference and checks command-list/resource lifetime, conversion heap reuse, queue ordering and descriptor slot reuse. The targeted pipeline cache test also verifies concurrent conversion of the same key returns complete shared output.
- The standalone D3D12 microbench from phases 6–8 separately measures command submission, descriptors, barriers and copy/readback. It is not a substitute for title texture uploads, guest resource binding, streaming/residency or VODKA's own queue timing. No code change to barriers, async compute, residency, copies, streaming or AS builds is justified by available title-free evidence. DirectStorage does not have a supported VODKA path identified in this audit.
- A VODKA-owned, full resource-binding/dispatch/readback benchmark still needs a representative generated shader with a reference image/output and the actual host command recording path. The current translated shader probe confirms pipeline creation only and must not be interpreted as a complete rendering test.

### Phase 22 — full synthetic translation and driver PSO

- Added a legal locally generated DXBC/XDAT/XBCH/FSSM synthetic compute container fixture that passes through the public VODKA translator. It checks compute-stage classification, DXIL bitcode emission and deterministic repeated translation.
- Added a hardware-gated test that checks the D3D12 device LUID resolves to Intel `8086:e20b`, translates the same fixture, creates its compute PSO twice and logs translation/PSO wall times. On one debug-build run: 2,508-byte DXIL, translation 4.189 ms, first PSO 0.183 ms, repeated PSO 0.068 ms. These are one-run debug timings with process/driver cache state, not stable performance estimates. There was no dispatch, reference output, DXIL validation layer run, or shader execution time; no FPS gain is inferred.
- No lowering rewrite was warranted: this minimal compute fixture is valid for pipeline acceptance but does not characterize title shader operations or correctness. Wave size and floating-point semantics remain unchanged.

### Phase 23 — Intel hardware and driver

- Intel Graphics Software reports the live Arc B580 12 GB, Resizable BAR supported and enabled, PCIe 4.0, Ryzen 7 5800X and Intel driver `32.0.101.9261 WHQL`. This is a read-only status check; no BIOS/registry/driver setting was changed.
- Intel's current public B580 specification lists Battlemage/Xe2, device ID E20B and XMX engines. That establishes hardware capability, not actual per-frame XMX utilization. Available Inspector views showed active XeSS SR/FG but no XMX busy counter. No unsupported utilization claim is made.
- Intel's current official 9261 release notes were checked; they do not document a general B580 D3D12 workaround applicable to VODKA. Intel GPA is at end of life; the archived 2025.1 notes state advanced profiling on B-series needs administrator privileges. Since this task avoids admin-level installs, hardware counters remain blocked. No speculative driver workaround was added.

### Phase 24 — XeSS / XeLL stability

- Re-ran the existing local XeSS-FG sample at 60 input frames and 2x output on the B580; the process again exited with code 1. Earlier 2x/3x/4x instrumented captures show steady-state successful statuses and successful FG and XeLL context-destroy calls. The render thread has a `std::runtime_error` catch that returns 1, but the sample main thread discards the render-thread exit value and `Win32Application::Run` returns the `WM_QUIT` message value. Therefore the observed process exit code 1 cannot be attributed to that catch from current evidence. The exact process exit path remains unknown.
- Further instrumentation could not be rebuilt from the existing CMake cache: it points at a temporary extracted XeSS 3.0.2 SDK sample source directory that has since been removed. The checked-in validation script supports a fresh official SDK source path, but no SDK sample source was available locally to run the diagnostic rebuild. The abnormal process status is a sample-level unresolved issue; it does not negate logged generation statuses, and it is not evidence that VODKA's path fails.
- Standalone XeLL remains off. The game's sleep/marker hooks, presentation pacing, VSync/limiter/Reflex interactions and input-to-present latency cannot be verified without a game workload. VODKA's game proxy chain resize/lifetime and missing runtime fallback also await that workload.

### Phase 25 — focused stability checks

- `cargo test -p larp-pipeline` passed all 6 tests, including concurrent same-input conversion, failed-conversion retry and cache-key separation. The new synthetic translation test and physical B580 PSO test each passed. The launcher XeSS capability tests passed 2/2. The deterministic benchmark metric fixtures passed.
- Existing D3D12 lifetime, detile parity, descriptor/cache, queue ordering and device-removal tests were reviewed; no duplicate stress suite was added. A sustained VRAM-pressure, long-running GPU dispatch, exhaustive descriptor exhaustion or repeated VODKA XeSS resize/init/shutdown soak still needs the actual workload/runtime validation harness.

### Phase 26 — benchmark and baseline readiness

- `scripts/game-benchmark.ps1` computes statistics over raw rendered-present intervals, not generated display frames. A deterministic 100-sample fixture with 98 intervals of 10 ms and 2 of 20 ms validates 98.039 average FPS, 50 FPS 1%/0.1% lows, 10 ms median and 20 ms p99/max. Same-input comparison returns 0% deltas. Session hitch averages are explicitly session-wide because the renderer log does not provide timestamps synchronized to the sample window.
- `HEAD` exactly matches `origin/main` at `ad61e45734ef790fe2de3f16e425eb566e48fc2d` (v0.7.0 release). Created and attached a detached clean worktree at `C:/Users/noteb/.codex/worktrees/codex-intel-arc-baseline/vodka`; it is separate from the modified tree and contains no game assets. The clean release build completed successfully in 4m 07s, and its executable reports vodka 0.1.0. The baseline executable SHA-256 is D7E0C09397B8E7DA01FC41059CEEF422F2F0768F1C322960C287AA49656EC462. The prior rollback binaries remain at `target/intel-arc-b580/rollback/`.
- Compare baseline and candidate in the same scene, settings, driver, runtime, warmup/cache state and capture duration. Run at least three repeats per state; compare rendered average/1%/0.1% lows and frametimes. Keep generated/displayed FPS a separate measurement.

### Phase 27 — first launch

- The existing portable candidate folder is `dist/vodka-win64/`. Earlier packaging verified matching launcher/renderer build IDs and 164 replacement-shader files; the official XeSS 3.0.2 SR/FG DLLs and XeLL DLL are staged in `xess/` with their license and hashes/signatures verified. The renderer detects XeSS runtime version at launch, and the launcher gates FG choices by runtime-reported support.
- First launch: wait for the game's installation to finish; launch `dist/vodka-win64/vodka-launcher.exe`; select the legal installed game executable and let shader preparation finish. Begin at 1920×1080 with XeSS and frame generation off for the native baseline. Keep the 180 Hz display mode and VSync/VRR/settings fixed. Capture through `scripts/game-benchmark.ps1` and save its raw sample, JSON and logs. Then test XeSS Quality, Balanced and Performance individually; record rendered presents separately from displayed/generated output. Enable only runtime-supported FG multipliers after baseline, and do not combine XeLL with an unrelated limiter/latency reducer.
- A new release package was not built: the only phase-20–27 production behavior change is none; this update adds test coverage and test/benchmark tooling, while the staged production package is from the earlier verified source build. Rebuild/package after any further production renderer or launcher code change.

### Phase status and unresolved work

| Phase | Result | Remaining gate |
| --- | --- | --- |
| 20. CPU compatibility | Native guest execution and HLE/exception split confirmed | Profile a legal game workload before optimizing CPU paths |
| 21. GPU resources | Existing VODKA detile/lifetime/queue/descriptor tests and earlier B580 microbench evidence reviewed | Actual title streaming/residency/dispatch attribution; debug layer and representative data |
| 22. Translation | Synthetic DXBC/XDAT translates deterministically and creates a D3D12 PSO on B580 | Execute a representative translated shader and compare readback/reference; measure release cold/warm caches |
| 23. Driver/diagnostics | Resizable BAR confirmed enabled; driver and public Intel docs checked | XMX/GPU counters blocked by unavailable non-admin tooling |
| 24. XeSS/XeLL | SDK sample generation states and teardown observed; process code 1 reproduced | Exception text/sample source unavailable; VODKA game chain and standalone XeLL remain untested |
| 25. Stability | Focused CPU, launcher, benchmark and hardware PSO tests pass | Sustained GPU/VRAM/resize and repeated runtime soak need an available workload |
| 26. Benchmarks | Statistics validated and clean upstream worktree created | Clean baseline release build passes and reports vodka 0.1.0; paired game data still requires the installed game |
| 27. Launch | Portable build and runtimes previously verified | Game install and first-launch/game capture pending |

Intel references: [Arc B580 specifications](https://www.intel.com/content/www/us/en/products/sku/241598/intel-arc-b580-graphics/specifications.html), [current Intel Arc Windows driver page](https://www.intel.com/content/www/us/en/download/785597/934965/intel-arc-graphics-windows.html), [Intel GPA lifecycle](https://www.intel.com/content/www/us/en/developer/tools/graphics-performance-analyzers/overview.html), [GPA 2025.1 archived notes](https://cdrdv2-public.intel.com/857578/gpa-2025-1-archive-full-release-notes.pdf#page=7), [XeSS SDK 3.0.2 releases](https://github.com/intel/xess/releases), [XeSS-FG guide](https://github.com/intel/xess/blob/main/doc/xess_fg_developer_guide_english.md), and [XeLL guide](https://github.com/intel/xess/blob/main/doc/xell_developer_guide_english.md).

## Phase 28 — final pre-game validation update (2026-12-13)

This phase adds no game workload or proprietary assets. The game is not available for a matched scene capture, so all physical-device timings below are synthetic and single-sample where indicated.

- Extended the public translator synthetic DXBC/XDAT fixture into a legal one-thread compute shader with scalar branching, f32 addition and a root-UAV buffer store. The host test asserts the active D3D12 adapter is Intel `8086:e20b`, dispatches both taken and skipped branch paths on the physical Arc B580, transitions/copies both UAV results to a readback heap, and checks bit-exact equality with the CPU reference. One timestamp query measured the pair at 4.115 μs in this test run. This value is not a stable benchmark or game frame time.
- The probe's output requires a root UAV and directly executes a branch and arithmetic operation. It does not yet execute translated texture sampling or game descriptor-table resources. Prior wave16/wave32 synthetic execution tests cover supported wave variants; they are not added to this one dispatch fixture. A complete representative texture/rendering shader requires an independently validated binding fixture and remains open.
- Added a one-time swap-chain creation log containing output dimensions. Benchmark summaries parse this and the first VODKA-managed upscaler dispatch to report observed output size and internal dispatch size. If the title keeps its own TAAU path (`upscaler=off`), VODKA cannot infer its internal render dimensions from current diagnostics; the report explicitly leaves them unknown. For a requested 1920×1080 XeSS scale-1 mode, the current 16-pixel alignment produces a 1920×1072 input rectangle, so the existing path is not a verified exact native 1920×1080 input. No alignment relaxation is made without full image/resource validation.
- Added p95 frame time, 16.67/33.33 ms interval counts, and frame-time coefficient of variation to the present-interval metrics. Added matched repeated-run comparison with a deterministic 95% bootstrap interval over run pairs, minimum three pairs, parity fields (scene, settings fingerprint, runtime version, cache condition), per-run regression flags and explicit rendered-present semantics. The synthetic fixture exercises reporting only; its output is not evidence of game gains.
- Instrumentation review: the CSV writer is opt-in, buffered and periodically flushed; the benchmark run enables it. `LARP_GPU_TIMING` adds GPU timestamp collection and disables submit-ahead, so timing-enabled runs must not be used as uninstrumented performance comparisons. CSV/timestamp/logging overhead has not been measured inside the absent game workload.
- Actual Intel checks available here: translator DXIL PSO creation and the new translated branch/arithmetic/UAV dispatch/readback. No translated texture-sampling run, title frame-time attribution, title cache cold/warm pair, XeSS game dispatch, FG presentation validation or direct XMX-utilization counter is claimed.
- Clean upstream release baseline, rollback builds and staged candidate were preserved. To make comparison parity reviewable, use the same scene/settings/runtime/cache manifest and at least three baseline/candidate run pairs with `scripts/compare-game-benchmarks.ps1`. The clean baseline uses upstream `main`; the candidate uses the Intel branch. Changing branch versions cannot by itself establish exact game/runtime parity.

### Remaining gameplay validation gates

1. Capture the target title at output 1920×1080 and record the actual title-owned TAAU input resolution. Confirm visual correctness in a repeatable scene before claiming native rendering.
2. Compare clean upstream and candidate in that same scene with matched settings/runtime and cache state. Use three or more independent run pairs and keep rendered FPS separate from generated/displayed FPS.
3. Attribute CPU and GPU frame time with VODKA's existing hitch diagnostics and external PresentMon/ETW where installed. Treat `LARP_GPU_TIMING` as a diagnostic run because it changes submission behavior; quantify instrumentation overhead only with paired runs.
4. Execute translated texture sampling and representative graphics shaders with validated resource bindings. The arithmetic/branch/UAV probe does not establish full shader or image correctness.
5. If Intel GPA/Inspector exposes no XMX busy counter without administrator-only features, retain XMX as hardware capability plus XeSS successful-execution evidence, not measured utilization. Rebuild the XeSS sample from the official SDK source only if that source is available; the process-exit-1 investigation remains unresolved.

Acceptance for the user target (stable native 1080p 60 FPS with correct graphics) remains pending gameplay; no synthetic probe or renderer present metric establishes it.

## Phase 29 — world-load device-hung triage

### Crash evidence

- Re-read the latest `C:\Users\noteb\AppData\Roaming\app.skuza.vodka\logs\launcher.log` (last write 2026-12-13 19:07 local time). The affected run selected the physical Intel Arc B580 (`8086:E20B`, 12,118 MiB reported VRAM), wave lanes 16–32 and the asynchronous compute queue. World loading built many mesh/vertex/pixel PSOs, including individual builds taking multiple seconds. The failure surfaced as `DXGI_ERROR_DEVICE_HUNG` (`0x887A0006`), followed by the launcher message for device removed (`0x887A0005`).
- The first capture had DRED disabled. In the later capture, DRED was enabled before device creation. Its removal report records 13 submissions ahead of 257 lists, no page-fault address, and a stopped command list at 124/273 on a `Dispatch`; nearby completed commands include compute `ExecuteIndirect` and `Dispatch` with pipeline hashes `6d7fe7745ab9c6d8`, `3592426e3e9142d8`, `741447eb077ae6d3`, `f22a76fcb967ee59`, and `117143a278e9a631`. Thus the breadcrumb evidence points to a compute-heavy command-list window, but does not identify the faulting shader, operation, resource, or allocation. No D3D12 debug-layer messages were reported. Do not infer a specific mesh dispatch, RayQuery, typed atomic, barrier, descriptor access, resource lifetime or XeSS operation as the cause.
- XeSS SR/FG and host async compute are present in the affected capture; this is correlation, not evidence that either caused the hang. The descriptor warning is for 1,245,184 title slots past the 606,782 title limit; indices clamp to the null slot in the 1,000,000-entry host heap. That is a credible missing-resource/rendering issue, but no logged fault links it to device removal. The PSO time spikes establish a shader-loading/stutter concern, not the hang's cause.

### Intel source comparison and production changes

- Compared VODKA HEAD `cbd36ab` and the crash executable's `4251f81` build against LarpCity `v1.3.1-arc-rc.4` and `that-ambuj/larp-intel-arc`. The relevant Intel-specific forks add per-host-list command allocators and split very long translated command lists into ordered smaller host lists. LarpCity reports that this addresses command-memory pressure on Arc under a prior driver; the exact driver-specific report is a lead, not proof for this B580's current `32.0.101.9261` driver. See [LarpCity Arc releases](https://github.com/larpcity/larp/releases/), [B580 issue #2246](https://github.com/larpcity/larp/issues/2246), and [the Intel Arc fork](https://github.com/that-ambuj/larp-intel-arc). The issue's early placed-buffer use-after-free hypothesis was later weakened; VODKA does not retain every allocator/list forever or add an unbounded-memory workaround.
- Implemented Intel-only per-list allocator leases. The existing fence/lease lifecycle still prohibits resetting a command allocator while any list recorded from it may be in flight. `LARP_ALLOCATOR_PER_LIST` can override the default for controlled diagnosis. AMD/NVIDIA retain the existing per-thread allocator policy by default.
- Implemented Intel-only host-list splitting at 256 weighted work units (draw/dispatch 4, mesh dispatch 8 by default, other upstream-covered title commands 1). The old part remains ahead of the fresh part; descriptor/draw state is flushed and replayed and open queries move across the split. `LARP_LIST_CUT=0` disables the cap, and `LARP_LIST_CUT_MESH` changes the mesh weight. AMD/NVIDIA defaults remain unchanged. The change adapts the GPL-3.0-or-later approach to VODKA's existing query, state, list and allocator architecture.
- A separate real D3D12 readback test found the GPU detile path returned zeros for an Intel B580 BC1 64-KiB D-swizzled case. VODKA now declines GPU detile for this specific Intel swizzle and uses the existing CPU detile/upload fallback; AMD/NVIDIA keep their previous path. This is a conservative correctness fallback, not a graphics-quality reduction. Its hardware rerun has not passed: a later device probe returned `DXGI_ERROR_DEVICE_REMOVED`/reset (`0x887A0007`), so the regression is not marked physically revalidated after the change.
- No changes were made to shader semantics, RayQuery or atomics, enhanced-barrier translation, descriptor clamping, async-compute defaults, XeSS Frame Generation or quality settings. There is no evidence in the crash log to justify those changes.

### Validation and remaining work

- `cargo test -p larp-gpu --lib`: 571 passed, 0 failed, 23 ignored after the list/allocator changes and CPU-fallback selection test.
- On the B580 (`8086:E20B`, driver `32.0.101.9261`), a synthetic test forced the production list split, submitted both command-list parts in order, and verified all 512 bytes read back against a CPU reference: passed. A separate allocator stress submitted 256 production allocator-leased copy lists and matched readback to a CPU reference: passed. These validate the targeted D3D12 mechanisms only; they do not prove the game hang is fixed or establish FPS.
- The first B580 GPU-detile run failed at BC1 `SW_64KB_D` with zero output. The new implementation uses the existing CPU fallback for Intel, and a unit test checks Intel-only selection. Physical post-change GPU validation is pending because a later D3D12 device creation returned reset; do not describe the detile correction as hardware-revalidated yet.
- The `0x887A0006` game root cause is not confirmed. A DRED-enabled capture now exists but lacks a page-fault address and does not identify a faulty shader/resource. The next safe gameplay capture should preserve the existing shader cache and use the same route/settings; test FG and host async compute one at a time against that capture. The game itself was not executed in this investigation.
- Native game rendering, XeSS FG contribution, actual 1080p internal render size, frame pacing and the 60 FPS target remain unvalidated. Keep mesh shader/RayQuery/typed-atomic/barrier investigations open until DRED or a graphics debug-layer report identifies a concrete failing command.

## Phase 30 — follow-up to the latest B580 world-load crash (2026-12-13)

### Latest capture comparison

- The latest `launcher.log` reports build `69ad669783df-20261213190846`. DRED records 13 submissions ahead of 292 lists and no page-fault address. It stopped at operation 124/179, `Dispatch`; the removal reason remains `0x887A0006` (`DXGI_ERROR_DEVICE_HUNG`), while the launcher surfaces the resulting device-removed status as `0x887A0005`.
- The stopped dispatch is still associated with nearby compute pipeline hashes `6d7fe7745ab9c6d8`, `3592426e3e9142d8`, `741447eb077ae6d3`, `f22a76fcb967ee59`, and `117143a278e9a631`. The same stop index and hash neighborhood appeared in the previous DRED capture (124/273), so changing the list split altered list totals but did not change the observed failure location. The captured hash maps to a persisted shader record, but neither DRED nor the log identifies its resource bindings or proves the shader is defective.
- Intel allocator leasing and list splitting were active (`LARP_ALLOCATOR_PER_LIST`; `LARP_LIST_CUT limit=256 mesh_units=8`). Actual split events were logged. XeSS runtime loading failed in this run; XeSS Frame Generation was configured but not running, so FG is not implicated by this capture. Async compute was enabled, but remains only a correlation to test in a future controlled game run.
- Startup logged a warm-manifest identity mismatch and zero entries loaded from that manifest; the cache was not deleted, and the loader still found 80,138 on-disk PSO blobs. This explains a warm-manifest miss/rebuild, not the device hang. Keep the existing caches intact.

### Intel-specific fix and validation

- Compared current VODKA with the latest `that-ambuj/larp-intel-arc` source and LarpCity Arc release notes. The concrete gap relevant to the logged mesh-heavy command recording was an Intel Arc mesh-rest transition: replace a bound mesh-shader pipeline with a clipped-away no-op vertex pipeline before non-mesh GPU commands or list close. VODKA now enables this behavior on Intel adapters by default (`LARP_MESH_REST=off` can be used for controlled diagnosis); AMD/NVIDIA defaults remain unchanged. The transition invalidates cached host graphics pipeline/root-signature state so later mesh draws are rebound correctly.
- A physical B580 synthetic test compiled a legal generated mesh shader, created and dispatched a mesh PSO, recorded the production mesh-rest path, then performed a GPU copy, fence wait and CPU readback check. It passed on `8086:E20B`, driver `32.0.101.9261`. This confirms the API sequence and output for the workaround, not a reproduction of the crash or proof of the world-load fix.
- Fixed the GPU detile acceptance test's adapter selection: it previously called `D3D12CreateDevice(None)` and attempted an unsupported `ID3D12Device` to `IDXGIDevice` cast, failing before exercising a device. It now selects the B580 through VODKA's existing DXGI adapter selector. The physical detile parity test passed; the known Intel `SW_64KB_D` path exercised the existing CPU detile fallback and remains an intentional, correctness-preserving fallback.
- Full `cargo test --locked --lib -p larp-gpu`: 573 passed, 0 failed, 24 ignored. The ignored tests include hardware acceptance tests and optional benchmarks. The separate mesh-rest hardware acceptance test passed when explicitly run.
- No changes were justified for RayQuery, typed atomics, shader semantics, enhanced-barrier translation, descriptor clamping, async-compute policy, or XeSS: the latest DRED has no faulting resource or operation evidence tying them to the stopped dispatch. Preserve these as unresolved investigation targets rather than applying speculative behavior changes.

### Root-cause status and gates

- Confirmed: the launcher/driver reports `0x887A0006`; prior allocator/list safeguards were active; the latest capture stops at the same compute command neighborhood; XeSS FG was inactive; Intel mesh-rest transition now works in a targeted physical synthetic D3D12 sequence; and the detile hardware acceptance harness now successfully tests the intended adapter.
- Not confirmed: that a mesh-bound transition caused the game hang, that the new mesh-rest fix prevents the world-load crash, the precise shader/resource fault behind dispatch `741447eb077ae6d3`, or whether host async compute contributes. No actual game binary was run for this code change.
- Next game validation should use the existing trusted/licensed launch path and preserved caches, collect a fresh DRED capture, and compare the same world-load route. If still failing, toggle async compute and mesh rest one at a time in controlled runs; do not disable TDR or hide the failure. Preserve logs, cache manifests and any DRED data.
- Native 1080p image correctness, sustainable 60 FPS, game frame pacing, XeSS runtime/FG behavior, and XMX utilization remain unverified. Synthetic results are API correctness evidence only, not title FPS or frame-time results.

## Phase 31 — Intel driver access violation follow-up (2026-12-14)

### Crash evidence

- The latest matching `launcher.log` run reports `VODKA-BUILD-ID:5b48b144461f-20261213194312`, confirming commit `5b48b14`; the current portable `vodka.exe` and launcher were also verified against that ID. A later crash record (PID 20776) repeats the same Intel driver stack, but has no corresponding startup/build-ID entry in the available launcher log, so that individual process cannot be independently tied to a build from these files alone.
- In the matching run (PID 9520), the latest fault is a CPU `0xC0000005` access violation at `igd12um64xe2.dll+0xf2adf`; the recorded operation is a read from unmapped addresses `0x0`, `0x20`, and `0x28` across repeated faults. The saved stack is: `igd12um64xe2.dll+0xf2adf`, `igd12um64xe2.dll+0x12d0beb`, then `vodka.exe+0x36ebb4`, `+0x403476`, `+0x363205`, `+0x2c114c`, `+0x2be606`, `+0x2be209`, `+0x2be1f9`, `+0x419289`, `+0x419269`, `+0x4190f7`, `+0xb6a07b`, `KERNEL32.DLL+0x2dda7`, and `ntdll.dll+0xc9c6c`. The available crash text gives no function names for these optimized offsets. The instruction fault is in Intel's D3D12 user-mode driver, called from VODKA; this does not establish whether the driver received invalid host state or has an internal defect. It is not a guest instruction/HLE fault.
- The earlier `0x887A0006` DRED event is in another process (PID 3044, earlier timestamp), ending at compute `Dispatch` 124/273. No DXGI device-removed status appears in the PID 9520 access-violation record or in its launcher session before the CPU exception. Thus device removal did not precede this AV in that run; the earlier hang remains a separate prior failure. The later PID 20776 crash record also contains the AV stack, with no preceding device-removal entry in that process's crash record.
- This run logged the 5b mesh-rest workaround as enabled at 20:29:04, then logged several host-list splits at 20:29:05 and the Intel-driver AV at 20:29:06. The game had completed pipeline preparation, presented frames, and reached frame 325 / intro prestream after 19 seconds before the exception. This is further execution progress than the earlier DRED stop report, but the close timing makes mesh rest/list splitting a regression hypothesis worth a controlled A/B, not proof either caused or fixed the crash. The physical synthetic mesh-rest sequence passes; it does not cover this title's indirect dispatches/resources.
- The title settings show `frame_generator=xess`, but leave its multiplier unset. The same run says DLSS is unavailable on Intel, `libxess.dll` did not load, and no DLSS/FSR/XeSS runtime was used. The portable and game runtime paths checked for `sl.interposer.dll` and `MFGUnlocker.dll` contain neither. Built-in MFG-Unlocker was not loaded for this session; the launcher hint to disable it was generic and incorrect here.
- The crash snapshot reports approximately 1.05 GiB game physical memory used of 3.75 GiB and 2.824 GiB tile heap used of 3.977 GiB. VODKA reports 3.404 GiB GPU use against an 11.349 GiB budget. These figures do not support host RAM or B580 VRAM exhaustion as the cause. They also cannot rule out a stale/freed GPU resource or invalid descriptor.

### Evidence-backed change and validation

- Fixed the launcher diagnosis for access violations whose faulting module is `igd12um64xe2.dll`: it now names the Intel D3D12 driver and faulting module offset, states that the triggering command/resource remains unknown, and no longer suggests NVIDIA MFG-Unlocker or pagefile changes for this signature. Added a unit regression asserting that behavior.
- The change is diagnostic only; it does not suppress the AV or alter GPU command execution. Full crash root cause, driver-internal symbols, precise resource lifetime, and whether mesh rest/list splitting is causal remain unresolved. The crash capture has no function names and no symbolizer was available, so the call stack remains module-relative offsets.
- After the change, physical B580 synthetic mesh-rest, command-list split, allocator lease, and detile parity tests all passed. For an actual root-cause decision, collect a controlled same-scene A/B with only `LARP_MESH_REST=off` changed, retain DRED and caches, and compare the same world-load point. Do not infer the result from the different exception code alone.

## Phase 32 — graphics root binding during Intel mesh rest

- DbgHelp resolved the crash addresses using the `a2b2fd8` executable and its matching PDB. The original `5b48b14` PDB was superseded and the two executables have different PDB GUIDs, but their complete executable `.text` sections match byte for byte at the same RVA (SHA-256 `3739aac5e70078aaef84dad74bbaf20bd83302be8e4e91aa0f60c8ede7e51509`). The stack runs through `list::thin::Recording::run_slice`, `list::execute_indirect`, `draw::State::prepare_with` and `draw::State::bind`. The return address at RVA `0x36ebb4` follows a call through graphics command-list vtable slot 36, `SetGraphicsRoot32BitConstants`. The CPU fault occurs before the indirect submission call.
- The Intel fork's bind mode installs both its rest PSO and an empty graphics root. VODKA could take this transition while `State::bind` was preparing the graphics stage's resources, after binding the game's root but before writing its arguments. The invalidation ran only at the next bind, so the current write could address the wrong root. The fix binds only the rest PSO and preserves graphics root arguments. Intel mesh work binds the actual mesh PSO after resource preparation, including when a helper has replaced the earlier mesh PSO. Command-list splitting still replays state and keeps allocator leases and command ordering as before. This change touches neither title PSO descriptions nor shader translation or cache identity inputs.
- On the physical B580, the synthetic mesh test passed with both `LARP_MESH_REST=bind` and `LARP_MESH_REST=off`, in separate processes with the same generated mesh shader, root signature with constants, intervening copy and indirect mesh dispatch. Both finished with exact copy readback and no device removal. The GPU library suite passed 573 tests with 24 ignored. The test does not replicate the full world-load resource and indirect command stream.
- The current portable folder already contained the official XeSS 3.0.2 SR, FG and XeLL DLLs and license. All four hashes match the pinned official SDK and all three DLL signatures validate. A later `5b48b14` log shows XeSS FG initialized at 2× and subsequently hit the same access violation, which also occurred in the earlier run where XeSS failed to load.
