RWByteAddressBuffer Output : register(u0);
cbuffer Parameters : register(b0) {
    uint Count;
    uint Seed;
    float Scale;
    float Bias;
}

#ifndef WAVE_SIZE
#define WAVE_SIZE 32
#endif

[WaveSize(WAVE_SIZE)]
[numthreads(128, 1, 1)]
void main(uint3 dispatchId : SV_DispatchThreadID) {
    const uint i = dispatchId.x;
    const uint lane = WaveGetLaneIndex();
    if (i >= Count) return;

    float4 v = float4(i * 0.00013 + Seed, lane * 0.0031,
                      (i ^ Seed) * 0.00071, 1.0);
    [unroll]
    for (uint k = 0; k < 12; ++k) {
        v = mad(v.yzwx, float4(0.91, 1.03, 0.97, 1.01), v * 0.37 + Bias);
        if (((i + k + Seed) & 7) < 3) v.xy = v.yx + v.xy * 0.13;
    }
    const float sum = WaveActiveSum(v.x + v.y + v.z);
    Output.Store4(i * 16, asuint(v * Scale + sum * 0.00001));
}
