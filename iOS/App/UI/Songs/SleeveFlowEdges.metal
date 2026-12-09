#include <metal_stdlib>
#include <SwiftUI/SwiftUI_Metal.h>
using namespace metal;

// The blur at the edges of the riffle (SleeveFlowEdges in SongsSleeveFlow.swift), drawn as a layer effect over a copy
// of the stacked sleeves that reach those edges, with the page's colour behind them.
//
// Each band blurs more toward the screen's edge. The blur takes a few samples on a spiral turned by a random angle for
// each pixel, so the leftover noise reads as grain rather than as rings. A little grain is added on top, which breaks
// up the steps that a smooth gradient shows on an 8-bit screen, and a faint tint of the page keeps the status bar
// readable. The copy fades in over the inner part of each band, where its light blur meets the sharp sleeves under it.
//
// Arguments, in order:
//   size            the layer's size, in points
//   bands           the depth of the top, bottom, leading and trailing bands, in points, 0 for none
//   radius          the blur radius at the screen's edge, in points
//   scale           pixels per point, for grain of one pixel
//   tint, amount    the page's colour, and how much of it covers the very edge at the start and at the end
//   grain           the grain's strength at the very edge

namespace edges {
    /// A value from 0 to 1 that changes from one pixel to the next without a pattern.
    inline float hash(float2 p) {
        float3 q = fract(float3(p.xyx) * 0.1031);
        q += dot(q, q.yzx + 33.33);
        return fract((q.x + q.y) * q.z);
    }
}

[[ stitchable ]] half4 sleeveEdges(float2 position, SwiftUI::Layer layer, float2 size, float4 bands, float radius,
                                   float scale, half4 tint, float2 amount, float grain) {
    // How deep into a band, from 0 at its inner end to 1 at the screen's edge, for the bands at the start (top or
    // leading) and at the end (bottom or trailing).
    float start = 0, end = 0;
    if (bands.x > 0) start = max(start, 1 - position.y / bands.x);
    if (bands.y > 0) end = max(end, 1 - (size.y - position.y) / bands.y);
    if (bands.z > 0) start = max(start, 1 - position.x / bands.z);
    if (bands.w > 0) end = max(end, 1 - (size.x - position.x) / bands.w);
    float t = saturate(max(start, end));
    if (t <= 0) return half4(0);

    float2 pixel = floor(position * scale);
    float r = radius * smoothstep(0.0, 1.0, t);
    const int taps = 12;
    float turn = edges::hash(pixel) * 6.2831853;
    half4 sum = half4(0);
    for (int i = 0; i < taps; i++) {
        float d = r * sqrt((float(i) + 0.5) / float(taps));
        float a = turn + float(i) * 2.3999632;
        // Held inside the layer, so the edge of the screen repeats its last pixels instead of fading to nothing.
        float2 p = clamp(position + d * float2(cos(a), sin(a)), float2(0.5), size - 0.5);
        sum += layer.sample(p);
    }
    half4 c = sum / half(taps);

    half k = half((start >= end ? amount.x : amount.y) * t * t);
    c = c * (1.0h - k) + tint * k;
    half g = half((edges::hash(pixel + 71.0) - 0.5) * grain * t);
    c.rgb = max(c.rgb + g * c.a, half3(0));
    return c * half(smoothstep(0.0, 0.45, t));
}
