#include <metal_stdlib>
using namespace metal;

// Five overlapping color fields, using the dark player palette and HyperBackground motion.
[[ stitchable ]] half4 echoCoverFlow(float2 position, half4 source, float4 bounds,
                                    float time, float level, float beat,
                                    half4 base, half4 accent, half4 light, half4 dark) {
    float2 uv = (position - bounds.xy) / max(bounds.zw, float2(1.0));
    uv.y = 1.0 - uv.y;
    float energy = smoothstep(0.04f, 0.82f, level);
    float kick = smoothstep(0.03f, 0.62f, beat);
    float motion = saturate(0.42f * energy + 0.82f * kick);
    float2 p = (uv - 0.5) / (1.0 + 0.024 * energy + 0.105 * kick) + 0.5;
    float wave = sin(6.283185 * dot(uv, float2(1.7, 2.3)) - time * 0.8);
    p += motion * (0.0062 * float2(wave, -0.75 * wave)
                   + 0.006 * float2(sin(time * 1.9), cos(time * 1.6)));
    float2 radial = uv - 0.5;
    p += kick * 0.0085 * radial / max(length(radial), 0.0001f)
         * sin(34.56 * length(radial) - time * 1.1);

    const float3 points[] = {
        float3(0.52, 0.48, 0.90), float3(0.14, 0.32, 0.72), float3(0.92, 0.28, 0.76),
        float3(0.24, 0.88, 0.78), float3(0.86, 0.86, 0.82)
    };
    float3 a = float3(accent.rgb), b = float3(light.rgb), muted = float3(base.rgb);
    float3 colors[] = { muted, mix(muted, a, 0.65f), mix(muted, b, 0.74f),
                        float3(dark.rgb), mix((a + b) * 0.5, muted, 0.24f) };
    float offset = 0.1 + 0.022 * energy + 0.108 * kick;
    float3 sum = 0;
    float weights = 0;
    for (int i = 0; i < 5; ++i) {
        float2 center = points[i].xy;
        center.x += sin(time + center.y) * offset;
        center.y += cos(time + center.x) * offset;
        float2 push = center - 0.5;
        center += 0.118 * kick * push / max(length(push), 0.0001f);
        float radius = points[i].z * (1.0 + 0.045 * energy + 0.22 * kick);
        float2 delta = (p - center) / radius;
        float w = 1.0 / (1.0 + 9.3 * dot(delta, delta));
        sum += colors[i] * w * w;
        weights += w * w;
    }
    float3 rgb = sum / max(weights, 0.00001f);
    float pulse = 0.68 * energy + 0.32 * kick;
    float luma = dot(rgb, float3(0.299, 0.587, 0.114));
    rgb = mix(float3(luma), rgb, 1.16f + 0.06f * pulse);
    rgb = (rgb - 0.5) * (1.26 + 0.06 * pulse) + 0.5 + 0.018 * pulse;
    rgb *= mix(0.68f, 1.10f, smoothstep(0.1f, 0.92f, uv.y));
    float grain = fract(52.9829189 * fract(dot(position, float2(0.06711056, 0.00583715))));
    return half4(half3(saturate(rgb + (grain - 0.5) * (5.0 / 255.0))), 1.0h) * source.a;
}
