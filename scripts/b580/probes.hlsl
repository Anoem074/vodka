// Standalone offline fixtures. Each entry point uses separate resources.
RWTexture2D<uint> bins : register(u0);
RWStructuredBuffer<uint> results : register(u1);
RaytracingAccelerationStructure scene : register(t0);

// Clear bins to zero. One group must produce four bins of 16. Returned
// previous values in each bin must be a permutation of [0,15].
[numthreads(64, 1, 1)]
void Typed(uint lane : SV_GroupIndex) {
    uint old;
    InterlockedAdd(bins[uint2(lane % 4, 0)], 1u, old);
    results[lane] = old;
}

// Opaque triangle (-1,-1,1),(1,-1,1),(0,1,1). Expected hit mask 1,0,0.
[numthreads(3, 1, 1)]
void InlineRay(uint lane : SV_GroupIndex) {
    RayDesc ray;
    ray.Origin = float3(lane == 1 ? 2 : 0, 0, 0);
    ray.Direction = float3(0, 0, 1);
    ray.TMin = 0.001;
    ray.TMax = lane == 2 ? 0.5 : 2;
    RayQuery<RAY_FLAG_FORCE_OPAQUE> q;
    q.TraceRayInline(scene, RAY_FLAG_NONE, 255, ray);
    while (q.Proceed()) {}
    results[lane] = q.CommittedStatus() == COMMITTED_TRIANGLE_HIT;
}

struct Vertex { float4 pos : SV_Position; };
// Two groups, one triangle emitted. The second group emits nothing.
[outputtopology("triangle")]
[numthreads(32, 1, 1)]
void Mesh(uint3 group : SV_GroupID, uint lane : SV_GroupIndex,
          out vertices Vertex verts[3], out indices uint3 tris[1]) {
    SetMeshOutputCounts(group.x == 0 ? 3 : 0, group.x == 0 ? 1 : 0);
    if (group.x != 0) return;
    if (lane < 3) verts[lane].pos = float4(lane == 1, lane == 2, 0, 1);
    if (lane == 0) tris[0] = uint3(0, 1, 2);
}

// Synthetic indirect argument producer. Transition u1 to INDIRECT_ARGUMENT
// before consuming the padded record at byte 4. Guards must remain unchanged.
[numthreads(1, 1, 1)]
void Arguments() {
    results[1] = 2;
    results[2] = 1;
    results[3] = 1;
}

groupshared uint partial[64];
#ifdef LANES
[WaveSize(LANES)]
#endif
[numthreads(64, 1, 1)]
void Reduce(uint lane : SV_GroupIndex, uint3 group : SV_GroupID) {
    partial[lane] = lane + 1;
    GroupMemoryBarrierWithGroupSync();
    uint sum = WaveActiveSum(partial[63 - lane]);
    if (WaveIsFirstLane()) InterlockedAdd(results[group.x], sum);
    // Each zeroed output must become 2080 regardless of wave width.
}
