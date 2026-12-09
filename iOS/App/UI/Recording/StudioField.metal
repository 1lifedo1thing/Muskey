#include <metal_stdlib>
#include <SwiftUI/SwiftUI_Metal.h>
using namespace metal;

// The recording screen's field of dots, drawn as a colour effect over a plain rectangle (StudioField.swift).
//
// Each column of dots lights from the middle row outwards by its value. The values are the microphone's 16 bands (or
// the output's while playing) on springs tied to their neighbours, lowest pitch in the middle and highest at both
// ends, so a sound lifts the middle first and the ripple runs sideways. While paused, a sine line runs through the
// grid in place of the columns, and it swells with the level. The dots that are off stay faintly visible.
//
// On top of that: the top row turns full red while the input clips, and the tuner shows one column turned on at the
// note's offset in cents across the width, from −50 at the left edge to +50 at the right, with the middle column a
// little brighter as the mark to aim for.
//
// Arguments, in order:
//   bounds                  the view's bounding rect (x, y, width, height), in points
//   scale                   pixels per point
//   pitch, radius, inset    the grid, in points
//   idle                    0 while the columns show, 1 while the sine line shows
//   phase, level            the sine's phase, and the level that swells it, 0 to 1
//   clip                    1 while the input clips
//   tuner                   the tuner's column from 0 (left) to 1 (right), or below 0 without a tuner
//   lit, light, red, tune   the columns' colour, the line's and the faint dots' colour, the clip colour, the tuner's
//   values, count           one value per column on its spring, left to right

namespace field {
    /// Premultiplied colour `top` over `bottom`.
    inline half4 over(half4 top, half4 bottom) { return top + bottom * (1.0h - top.a); }
}

[[ stitchable ]] half4 studioField(float2 position, half4 color, float4 bounds, float scale, float pitch, float radius,
                                   float inset, float idle, float phase, float level, float clip, float tuner,
                                   half4 lit, half4 light, half4 red, half4 tune, device const float *values, int count) {
    float2 p = position - bounds.xy;
    float2 area = bounds.zw - 2.0 * inset;
    float cols = floor(area.x / pitch);
    float rows = floor(area.y / pitch);
    if (cols < 1.0 || rows < 1.0) return half4(0.0h);
    float2 origin = inset + (area - float2(cols, rows) * pitch) * 0.5;
    float2 q = p - origin;
    float2 cell = floor(q / pitch);
    if (cell.x < 0.0 || cell.y < 0.0 || cell.x >= cols || cell.y >= rows) return half4(0.0h);
    float2 centre = (cell + 0.5) * pitch;
    float edge = 0.6 / scale;
    float coverage = 1.0 - smoothstep(radius - edge, radius + edge, length(q - centre));
    if (coverage <= 0.0) return half4(0.0h);

    half4 out = light * 0.09h;

    if (tuner >= 0.0) {
        float target = round(tuner * (cols - 1.0));
        float middle = round((cols - 1.0) * 0.5);
        if (cell.x == middle) out = light * 0.22h;
        float away = abs(cell.x - target);
        float on = away < 0.5 ? 1.0 : away < 1.5 ? 0.18 : 0.0;
        return field::over(tune * half(on), out) * half(coverage);
    }

    // The column's value, read between the two nearest values so any column count works.
    float t = (cell.x + 0.5) / cols;
    float at = t * float(count) - 0.5;
    int i = clamp(int(floor(at)), 0, max(count - 1, 0));
    int j = min(i + 1, max(count - 1, 0));
    float value = count > 0 ? mix(values[i], values[j], clamp(at - floor(at), 0.0, 1.0)) : 0.0;

    float mid = (rows - 1.0) * 0.5;
    float reach = max(value, 0.0) * rows * 0.5;
    float on = clamp(reach - abs(cell.y - mid) + 0.5, 0.0, 1.0) * (1.0 - idle);

    // The sine: one dot per column, on the row it passes through, and partly on the next.
    float swell = mix(0.55, 1.0, clamp(level * 1.6, 0.0, 1.0));
    float y = mid + rows * 0.36 * swell * sin(t * 2.0 * M_PI_F * 1.25 - phase) * sin(t * M_PI_F);
    float line = clamp(1.0 - abs(cell.y - y), 0.0, 1.0) * idle * 0.85;

    out = field::over(light * half(line), out);
    if (on > 0.02) out = field::over(lit * half(0.12 + 0.88 * on), out);
    if (clip > 0.5 && cell.y < 0.5) out = red;
    return out * half(coverage);
}
