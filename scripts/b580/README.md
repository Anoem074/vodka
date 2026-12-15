# B580 validation handoff

Based on 5b48b14. No game, driver, runtime, release or persistent cache changes are required for software validation. This branch inherits the unresolved access violation. It does not attempt to diagnose or fix it. Keep hardware runs gated on the other investigation releasing the adapter.

## Software checks

From the repository root in an isolated build environment, run the following separately.

- `cargo test --frozen -p larp-gpu --test mapping`
- `cargo test --frozen -p larp-gpu --lib -- pipeline::manifest:: pipeline::make::tests:: xefg::tests:: xess::tests:: upload_plan_packs barriers::copy_source_layout_tests:: guarded_dispatch_layout split_records_fit series_s_native_requires_checked_pools --test-threads=1`
- `./scripts/test-xess-exit.ps1`, `./scripts/b580/test-offline.ps1` and `./scripts/b580/test-plan.ps1`.

The new mapping inputs change the warm manifest identity once. Preserve all shader entries and driver blobs. Confirm the second identical launch reuses the regenerated mapping. Changing the CSV filename, DRED or recording policy should no longer affect it. Raw source bytes still conservatively invalidate on unrelated edits inside a covered file. Use verify mode before relying on skips across a changed translation build.

Intel [3.0.2 SR declarations](https://github.com/intel/xess/blob/v3.0.2/inc/xess/xess.h) define Ultra Quality Plus as 105. A preset must pass SDK bounds checks. Record queried limits, actual dynamic input sizes and skipped dispatches. A size outside the initialized range fails the dispatch. No automatic live SR backend switch is attempted. FG disable is best effort. Failure to disable does not imply the swap chain stopped generating. Unknown status samples contribute no pictures. XeLL markers placed together at tag time do not measure actual guest simulation duration.

[The official finite-frame sample](https://github.com/intel/xess/blob/v3.0.2/samples/basic_sample_frame_generation/Win32Application.cpp) sets m_exit at the frame limit. Its message loop can return the low byte of a non-quit message's wParam. In a later disposable SDK sample copy, inspect FG_EXIT, PROCESS_EXIT and teardown markers. If quit=0, return=1, threadKnown=1, thread=0 and PROCESS_EXIT=1 coincide, the message return explains that run. Preserve nonzero results as failures. No such hardware observation has yet been made.

## Native AA experiments

`./scripts/b580/native-plan.ps1` emits paired configuration data only. Apply native.json settings to an isolated profile after approval. Keep the driver, resolution, RT, graphics settings, route, save, clocks and sync policy fixed. Confirm the effective worker count and async queue type. Series S restricts native mode to DLSS in dlss.rs::native_allowed. Default TAAU can upscale 720p. Reject any trial without confirmed 1920 × 1080 internal and output dimensions, fixed scale, XeSS AA and zero generated frames. Record this as native-resolution AA. Do not mix with SR or FG trials.

After stable repeated world entry, use game-benchmark.ps1 separately with the listed 30 s warmup and 120 s sample. Keep first traversal separate. Alternate order within each comparison. Archive raw CSV, cache skips, driver blob acceptance, memory usage/budget and crash counts. Compare paired median throughput, slowest 1% and 0.1% mean intervals, p99 and frames over 16.67 ms. Report each route independently. A failed trial stays in the stability record.

## Profiling and physical checks still required

- On the 5800X, 16 logical threads imply two ordinary in-world pipeline workers and a third requested lane by default. Compare recording workers 5–8 using phase tail latency, ready time and GPU queue gaps. Inspect track_cell and shadow_view collision and shard-wait samples before changing local caches. draw.rs already has dirty masks, table scratch reuse and split replay. Count repeated identical binds within one recording generation before attempting elimination. Preserve replay after resets and descriptor mutation.
- [LarpCity upload reads](https://github.com/larpcity/larp/commit/fad4e5d24306783bba45d2ed35ddf21f9d0e7a25) separate aligned streaming loads from normal readback. Here the unsent path reuses its plan and retains the mapping lock. Measure lock hold time by pitch, bytes and source before enabling special instructions. Prove mapping and suballocation lifetime before unlocking. No SIMD or affinity default changed.
- The ignored battlemage_indirect_readback test reuses the isolated clamp fixture. It reads generated records without executing the generated workload. Run only on an available physical adapter. The barrier test exercises layout resolution in software. Verify actual UAV producer, indirect argument transition and queue waits in a hardware capture.
- probes.hlsl documents expected outputs. Offline DXIL checks cannot establish GPU correctness. A future dispatch harness must bind R32_UINT bins, use a known opaque triangle acceleration structure, check mesh pipeline statistics and preserve argument guards. Use separate resources for indirect arguments and reduction results. Compare 16/32 reductions with CPU sums, GPU timestamps, GRF spills, SLM pressure and active threads. Only consider per-shader changes after proving lane independence and image parity. No global wave, RT, barrier or quality changes.

## Software validation record

On 14 December 2026 the isolated Windows build passed 55 selected library tests, the separate Series S native guard test and the mapping integration test. The exit-trace and 90-pair configuration checks passed. Windows SDK 10.0.26100.0 DXC validated six shader variants offline. No runtime, physical readback, sample termination, gameplay or performance result is implied.
