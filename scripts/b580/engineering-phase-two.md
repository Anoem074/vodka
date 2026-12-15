# B580 second engineering review
15 December 2026 · codex/b580-research-next · baseline 18d8767

## Decision

Keep these changes isolated pending world-entry stability and physical validation. The offline evidence establishes smaller emitted expressions and fewer CPU operations in specific paths. It provides no gameplay FPS, Xe2 register counts or proof that the inherited access violation is resolved. No guest binary, physical GPU, shared shader cache or installed runtime was exercised.

## Completed changes and limits

|Commit and source|Demonstrated result|Remaining uncertainty|
|---|---|---|
|2c94043 · crates/larp-shader/src/emit/rayquery.rs, ordered_coordinates|Six self-comparisons and six ANDs became three pair comparisons and three ANDs per coordinate guard. Both query paths use it. The interval comparison is unchanged.|Driver optimization may already remove equivalent work. Pairing changes operand live ranges.|
|2c94043 · query_fields, site_ray and trace_args|The committed field path reuses its geometry index for diagnostics. Five getters and one packing shift replace six getters and one shift. The raw sample keeps the original bits. Fixed arrays replace temporary vectors for ray bits, floats, fields and trace arguments.|This reduces translator work. The driver may already discard unused diagnostic values.|
|a234830 · crates/larp-shader/src/emit/meshcounts.rs, clamped_counts|Two constant counts need zero compare/select instructions instead of four. Equal dynamic SSA inputs with equal limits need two. Distinct dynamic inputs or limits retain four.|Frequency of these cases in real shaders is unknown. The change applies where a count plan succeeds.|
|e033981 · crates/larp-hle/src/modules/waits.rs and crates/larp-gpu/src/framewaits.rs|Disabled timing skips image-base lookup and offset calculation. Consecutive timed calls at the same site reuse a thread-local counter reference. Reporting clears sums and never recycles keys. Sleep still executes exactly once.|Only the diagnostic path saves the table scan. No change to requested wait duration or scheduling.|
|6bfc63f · crates/larp-hle/src/modules/placement.rs and scripts/b580/locality.rs|Extracted the existing core selection for synthetic topology tests and modeled fallback shard concentration.|Placement policy and production hashes are unchanged.|

The [LLVM ordered comparison](https://llvm.org/docs/LangRef.html#fcmp-instruction) checks both operands for NaN. The local bitcode writer marks both inputs to ORD for strict handling. The offline evaluator read the serialized records for all 64 coordinate NaN masks with each interval gate, including signed zeros, infinities and subnormals. It also checked the candidate and committed getter opcodes, raw geometry position and shift by eight. The mesh fixture checks unsigned boundaries through u32::MAX. No global wave-size, fast-math, RT, mesh visibility or barrier policy changed. These shared translation paths also require non-Intel regression coverage.

## Remaining work in priority order

|Priority|Evidence and potential impact|Next decision and acceptance gate|Effort / risk|
|---|---|---|---|
|0 · Stability|The branch descends from 5b48b14. The other session owns the access violation. Earlier DRED data does not establish a shader cause.|Obtain a stable reference build before attributing any crash or timing difference. Stop on removal, new validation failures or corrupt output.|Medium / high|
|1 · RayQuery correctness|ray_committed reads hit attributes after checking status but before selecting miss outputs. Both reviewed Larp variants guard committed reads on Intel.|Compare a guarded variant with reference hit, miss, rejected candidate, degenerate ray and empty-scene outputs. Check control flow, PHI predecessors, diagnostics and driver messages. Preserve miss registers. No guard port in this phase.|High / high|
|2 · Xe2 cost|IR reduction is measured. Real register pressure, spills and pass coverage are unknown.|Rank shader hashes by total timestamp duration and frequency. For the highest-cost ray and mesh passes compare native instruction count, GRF allocation, spill traffic, occupancy, branch divergence, SLM pressure and elapsed time. Reject visual changes or slower p99.|Medium / medium|
|3 · Recording and HLE|Guest Sleep bookkeeping is cheaper. Worker tail time and cache contention have no live measurements.|Correlate CPU ready time, guest stacks, waits and last recording-worker completion with GPU queue gaps. Compare 5–8 actual workers with the same async policy. Keep thread affinity fixed.|Medium / low for observation|
|4 · Translation retries|lower.rs fill_phis and fill_round can return one Stop::Retry, causing another lowering pass. Multiple independently failing joins could repeat work.|Count attempts and elapsed translation time per hash before batching. Require equivalent accepted and rejected shaders, lane-mask widening and late-liveness results.|High / medium|
|5 · Mesh export overhead|lower.rs mesh_pre_cull writes default indices for every promised primitive, including lanes beyond the first pass. meshexact.rs defaults to Live, with fallback on missing plans.|Measure declared versus emitted counts, fallback frequency and primitive coverage. Test zero, partial, full and multi-pass groups. Keep initial culls unless all promised slots are demonstrably overwritten.|High / high|

For ray traversal, distinguish distance from triangle-only attributes. The [DXR specification](https://microsoft.github.io/DirectX-Specs/d3d/Raytracing.html#rayquery-committedrayt) initializes CommittedRayT to TMax. Its use alone does not establish a miss-path defect. A guarded path may introduce divergence. Measure with mixed hit rates before selecting a default.

## CPU scheduling and locality

apps/larp/src/run.rs calls spawn_main in crates/larp-loader/src/windows.rs. Native guest code, HLE calls, translation workers and driver submission need separate stack attribution. The Sleep hook's return-address capture remains intact. Inspect repeated Sleep(0) caller sites and resource-pool waits separately from frame pacing. Never infer CPU work from aggregate blocked time.

The synthetic 5800X model uses eight physical cores with two logical processors each and one 32 MiB L3 domain. Title mode requires 14 physical core entries and declines the direct mapping. The default fast mode sees no narrower domain when all processors are allowed and equivalent. The model found no spare class for background placement. Verify actual process restrictions and effective masks in a future capture. In apps/larp/src/subrender.rs, added recording workers also affect the title's own async contexts. Record these separately from host D3D12 async compute.

The locality model repeats 256 distinct synthetic addresses eight times. The 256-slot thread-local track cache precedes 64 fallback shards. Values are lookup counts over 2,048 accesses, not timings or lock stalls.

|Byte stride|Fallback accesses|Shards used|Peak per shard|Peak with experimental page XOR|
|---:|---:|---:|---:|---:|
|64|872|64|18|25|
|256|970|16|72|18|
|1024|634|4|169|18|
|4096|1544|1|1544|32|

The alternative leaves TLS misses unchanged. At 4,160-byte stride over 64 records it collapses 64 shards into one. Keep the existing mapping until a representative stride histogram, TLS miss count and lock-delay sample support a change. The replay checks source fragments to detect drift and does not model concurrent writers or OS scheduling.

## Implementation comparison

- [Upstream VODKA 0585b408](https://github.com/skuza-oss/vodka/tree/0585b4086b34ce767e0e2e16274ddab240ceba9a/crates/larp-shader/src/emit) retains coordinate self-comparisons, the extra geometry getter and independent mesh clamps. Its release includes other changes outside this review. Keep the comparison scoped to the inspected functions.
- [LarpCity ffe8b6fa](https://github.com/larpcity/larp/tree/ffe8b6fa7fa4c13d2424850adddc8f6af6de1661/crates/larp-shader/src/emit) includes [Intel-specific guards and LDS work](https://github.com/larpcity/larp/commit/daa8e617b) and [batched PHI retries](https://github.com/larpcity/larp/commit/613317237). It uses mesh cut weight 8. Guard changes and retry batching have different correctness requirements. Evaluate independently.
- [Intel fork 1c3d3075](https://github.com/that-ambuj/larp-intel-arc/tree/1c3d307517ec310cb102771722bfed89825497c2/crates/larp-shader/src/emit) uses a separate ordered-ray implementation and committed guards. The Intel mesh cut weight is 32. More frequent cuts trade command-memory pressure for replay and allocator overhead. The previously referenced MaxiMaster3557/cnf-larp-arc-b580 returned HTTP 404. No conclusions were drawn from that repository.

## Offline validation and next hardware gate

23 selected software checks passed. The test build reported an existing unused arithmetic_program helper warning. The locality executable was built from the new fixture in private temporary storage. Reproduction filters for the isolated Cargo environment follow.

~~~powershell
cargo test --frozen -p larp-shader --lib -- paired_ray_coordinates ray_start_clamps mesh_count_clamp ray_field_reads round_rpi_handles move_and_select_modifiers modifiers_follow_sdwa --test-threads=1
cargo test --frozen -p larp-gpu --lib -- sleep_attribution background_cap_leaves queue_tracks_each_shared_shader --test-threads=1
cargo test --frozen -p larp-hle --lib -- modules::placement::tests:: --test-threads=1
rustc --edition 2024 --test scripts/b580/locality.rs -o ../tmp/locality.exe
& ../tmp/locality.exe --nocapture --test-threads=1
~~~

Both shader sources participate in translator identity. Expect fresh translation and warm manifest preparation on a later launch. Preserve existing caches and warm each build separately. Run synthetic dispatch and readback before authorized gameplay. Check output parity, signed zeros, NaN handling, candidate and committed fields, mesh indices, query timing and descriptor validation. Use the existing [paired native plan](native.json) with fixed actual 1920×1080 input/output, FG disabled, identical RT, and matched scene conditions. Compare 18d8767 with each isolated change and then the combined build. Record p50, p99, p99.9, deadline misses and confidence across repeated routes. The target is 16.67 ms per rendered frame. No measured distance to that target is available yet.
