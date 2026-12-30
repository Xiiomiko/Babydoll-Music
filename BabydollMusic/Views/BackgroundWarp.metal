//
//  BackgroundWarp.metal
//  BabydollMusic-iOS
//
//  Inspired by Apple WWDC26 Session 322 ("Compose advanced graphics effects with SwiftUI").
//  Performs smooth two-stage domain warping on the blurred album cover art so every album
//  keeps 100% of its authentic colors with organic, flowing Apple Music-style motion.
//

#include <metal_stdlib>
#include <SwiftUI/SwiftUI_Metal.h>

using namespace metal;

static inline float bmHash21(float2 p) {
    p = fract(p * float2(123.34, 456.21));
    p += dot(p, p + 45.32);
    return fract(p.x * p.y);
}

static inline float bmValueNoise(float2 p) {
    float2 i = floor(p);
    float2 f = fract(p);
    // Quintic smoothstep for silky C2 continuity (no grid creases)
    float2 u = f * f * f * (f * (f * 6.0 - 15.0) + 10.0);

    float a = bmHash21(i + float2(0.0, 0.0));
    float b = bmHash21(i + float2(1.0, 0.0));
    float c = bmHash21(i + float2(0.0, 1.0));
    float d = bmHash21(i + float2(1.0, 1.0));

    return mix(mix(a, b, u.x), mix(c, d, u.x), u.y);
}

static inline float2 bmSmoothNoise2(float2 uv, float time) {
    float n1 = bmValueNoise(uv + float2(time * 0.14, time * 0.09));
    float n2 = bmValueNoise(uv + float2(5.2 - time * 0.11, 1.3 + time * 0.13));
    return float2(n1, n2);
}

/// Stitchable domain-warping layer effect for iOS 17+.
/// - `size`: layer size in points
/// - `time`: continuous elapsed phase
/// - `warpAmount`: displacement strength in points (e.g. 0...180)
/// - `frequency`: noise scale (e.g. 1.2...2.8)
[[stitchable]] half4 backgroundWarp(
    float2 position,
    SwiftUI::Layer layer,
    float2 size,
    float time,
    float warpAmount,
    float frequency
) {
    if (size.x < 1.0 || size.y < 1.0 || warpAmount < 0.5) {
        return layer.sample(position);
    }

    float aspect = size.x / max(size.y, 1.0);
    float2 uv = (position / size) * float2(aspect, 1.0) * max(0.5, frequency);

    // Two-stage domain warp: first sample bends coordinates, second sample drives fluid flow
    float2 q = bmSmoothNoise2(uv, time);
    float2 r = bmSmoothNoise2(uv + q * 1.35 + float2(1.7, 9.2), time * 0.72);

    float2 offset = (r - 0.5) * warpAmount;
    float2 samplePos = clamp(position + offset, float2(1.0, 1.0), size - float2(1.0, 1.0));

    return layer.sample(samplePos);
}
