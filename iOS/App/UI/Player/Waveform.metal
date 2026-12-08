#include <metal_stdlib>
#include <SwiftUI/SwiftUI_Metal.h>
using namespace metal;

// The dock's waveform, drawn one pixel at a time so its columns can be as thin as the screen allows. Each column
// stands for the same moment of the song while a close-up slides (the Swift side sends the levels of the columns and
// the offset of the first one), so the columns move with the song instead of changing in place.
//
// The colours follow the web remote: the part played in ink, the rest faded, the loop in honey with a band behind it,
// and the part of the loop that the playhead went through in full honey. A loop that was started and has no end yet
// is marked from its start to the playhead, as the Mac's waveform marks it. On top of that, the playhead leaves a
// glow behind it like the phosphor of an old screen. While the song plays, the light around the playhead follows how
// loud the song is heard, and on each beat the light flares and the columns next to the playhead swell and brighten,
// then settle as the beat fades (never with Reduce Motion). Columns further away stay still.
//
// Arguments, in order:
//   size              the view's size in points
//   levels, count     rows × columns levels from 0 to 1, row after row; below 0 is past the end of the song
//   grid              columns, rows, pitch of a column in points, x of the first column in points
//   marks             x of the playhead, x of the loop's start, x of its end, 0 no loop, 1 loop, 2 loop without an end
//   motion            loudness heard from 0 to 1, the beat's pulse from 0 to 1, 1 when things may move, 1 in dark mode
//   style             0 phosphor, 1 LED matrix, 2 segments
//   scale             pixels per point
//   ink, muted, honey the app's colours

namespace wave {
    /// Premultiplied colour `top` over `bottom`.
    inline half4 over(half4 top, half4 bottom) { return top + bottom * (1.0h - top.a); }

    inline half4 paint(half3 rgb, float alpha) { return half4(rgb * half(alpha), half(alpha)); }

    /// Coverage of a rounded rectangle of half size `extent` and corner `radius` at `q` from its centre, in pixels
    /// of `scale`.
    inline float roundedBox(float2 q, float2 extent, float radius, float scale) {
        float2 d = abs(q) - (extent - radius);
        float distance = length(max(d, 0.0)) + min(max(d.x, d.y), 0.0) - radius;
        return saturate(0.5 - distance * scale);
    }
}

[[ stitchable ]] half4 waveBars(float2 p, half4 color, float2 size, device const float *levels, int count,
                                float4 grid, float4 marks, float4 motion, float style, float scale,
                                half4 ink, half4 muted, half4 honey) {
    float columns = grid.x, rows = max(1.0, grid.y), pitch = grid.z, offset = grid.w;
    float head = marks.x, loopA = marks.y, loopB = marks.z, loopKind = marks.w;
    float moving = motion.z > 0.5 ? 1.0 : 0.0, dark = motion.w;
    float loudness = motion.x * moving, pulse = saturate(motion.y) * moving;
    float px = 1.0 / scale;
    bool looped = loopKind > 0.5;

    half4 out = half4(0.0h);
    // The loop's band behind the columns, fainter while the loop has no end yet.
    if (looped && p.x >= loopA && p.x <= loopB) out = wave::paint(honey.rgb, loopKind > 1.5 ? 0.12 : 0.16);
    // A soft light around the playhead, brighter while the song is loud, that flares and widens on each beat.
    float fromHead = abs(p.x - head);
    float bloom = exp(-fromHead / (5.0 + 3.0 * pulse)) * (dark > 0.5 ? 0.2 : 0.13) * (1.0 + 0.6 * loudness + 1.5 * pulse);
    out = wave::over(wave::paint(honey.rgb, bloom), out);

    float gap = rows > 1.5 ? 4.0 : 0.0;
    float rowHeight = (size.y - gap * (rows - 1.0)) / rows;
    float row = floor(p.y / (rowHeight + gap));
    if (row < 0.0 || row >= rows) return out;
    float y = p.y - row * (rowHeight + gap);
    if (y > rowHeight) return out;
    float k = floor((p.x - offset) / pitch);
    if (k < 0.0 || k >= columns) return out;
    int index = int(row) * int(columns) + int(k);
    if (index < 0 || index >= count) return out;
    float level = levels[index];
    if (level < 0.0) return out;

    float x = p.x - offset - k * pitch;
    float middle = offset + (k + 0.5) * pitch;
    bool played = middle < head;
    bool inLoop = looped && middle >= loopA && middle <= loopB;
    bool silent = level <= 0.001;
    // The glow that the playhead leaves on the columns it passed, fading over about 30 points.
    float trail = played ? exp(-(head - middle) / 26.0) : 0.0;
    // How much a beat moves this column: the most at the playhead, fading over about 20 points behind it and a few
    // ahead of it. The whole group rises and falls together with the beat, so nothing travels along the columns.
    float kick = pulse * (played ? exp(-(head - middle) / 18.0) : exp(-(middle - head) / 4.0));
    half3 base = inLoop ? honey.rgb : played ? ink.rgb : muted.rgb;
    float alpha = silent ? 0.18 : inLoop ? (played ? 1.0 : 0.55) : played ? 0.85 : (looped ? 0.18 : 0.3);
    float fromMiddle = y - rowHeight * 0.5;
    float reach = silent ? 0.75 : max(1.0, level * rowHeight * 0.5 * (1.0 + 0.35 * kick));

    float coverage = 0.0;
    float halo = 0.0;
    bool cap = false;
    if (style < 0.5) {
        // Phosphor: hairline columns a pixel apart, with faint scan lines.
        float width = pitch - px;
        float inside = x < width ? 1.0 : 0.0;
        coverage = inside * saturate((reach - abs(fromMiddle)) * scale + 0.5);
        coverage *= fmod(floor(p.y * scale), 3.0) < 1.0 ? 0.8 : 1.0;
        halo = inside * trail * exp(-max(0.0, abs(fromMiddle) - reach) * 0.8) * 0.3;
    } else if (style < 1.5) {
        // LED matrix: square dots on a grid that stays faintly visible where nothing is lit.
        float dot = pitch - 2.0 * px;
        float i = round(fromMiddle / pitch);
        float within = fromMiddle - i * pitch;
        float lit = silent ? 0.0 : floor(reach / pitch + 0.35);
        float edge = floor((rowHeight * 0.5 - dot * 0.5) / pitch);
        if (abs(i) > edge) return out;
        float shape = wave::roundedBox(float2(x - pitch * 0.5, within), float2(dot * 0.5), 0.6 * px * 2.0, scale);
        if (abs(i) <= lit) {
            coverage = shape;
            cap = abs(i) == lit && lit > 0.0 && trail > 0.3 && !inLoop;
        } else {
            // The dots that are off.
            out = wave::over(wave::paint(muted.rgb, 0.06 * shape), out);
        }
        halo = trail * exp(-max(0.0, abs(fromMiddle) - lit * pitch) * 0.7) * 0.2 * (1.0 - shape);
    } else {
        // Segments: columns cut into short steps, like the lights of a level meter, the top step in honey near the
        // playhead.
        float width = pitch - px;
        float step = pitch;
        float j = floor(abs(fromMiddle) / step);
        float tops = max(0.0, floor((reach + step * 0.5) / step) - 1.0);
        bool inStep = fmod(abs(fromMiddle), step) < step - px;
        float inside = x < width && inStep && (silent ? abs(fromMiddle) < 0.75 : j <= tops) ? 1.0 : 0.0;
        coverage = inside;
        cap = !silent && j == tops && tops > 0.0 && trail > 0.25 && !inLoop;
        halo = (x < width ? 1.0 : 0.0) * trail * exp(-max(0.0, abs(fromMiddle) - (tops + 1.0) * step) * 0.8) * 0.25;
    }

    // A beat tints the columns next to the playhead towards honey and lights them up, with their glow.
    half3 shade = cap ? honey.rgb : mix(base, honey.rgb, half(inLoop ? 0.0 : min(1.0, trail * 0.3 + kick * 0.5)));
    float a = saturate(alpha * coverage + (trail * 0.15 + kick * 0.3) * coverage);
    halo *= 1.0 + 1.5 * kick;
    half4 column = wave::paint(shade, a);
    return wave::over(column, wave::over(wave::paint(honey.rgb, halo * (dark > 0.5 ? 1.0 : 0.7)), out));
}
