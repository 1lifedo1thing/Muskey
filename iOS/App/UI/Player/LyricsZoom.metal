#include <metal_stdlib>
#include <SwiftUI/SwiftUI_Metal.h>
using namespace metal;

// The zoom blur of the lyrics while they zoom between the disc and the full screen: each pixel averages the layer along
// the line through the centre of the zoom, so the words streak outwards from it like a camera that zooms during the
// exposure. The streak is longer the further a pixel is from the centre, so the line under the zoom stays sharp.
//
// The samples are spread on both sides of the pixel, which keeps each word where it is instead of pulling it towards the
// centre, and each pixel starts them at a slightly different place, which turns the steps between them into fine grain
// instead of copies of the words. Lines of lyrics are much wider than they are tall, so the streaks are shorter across
// than up and down; at full length across, every line smeared sideways and read as a swipe instead of a zoom. A streak
// is never longer than 12 points: the title and the buttons far under the centre turned into rows of vertical bars,
// like a barcode, instead of a blur.
//
// Arguments, in order:
//   center    the centre of the zoom, in the layer's points
//   strength  the length of a streak, as a share of its distance to the centre (0 draws the layer unchanged)
[[ stitchable ]] half4 lyricsZoomBlur(float2 position, SwiftUI::Layer layer, float2 center, float strength) {
    if (strength <= 0.0) return layer.sample(position);
    const int samples = 20;
    float2 reach = (position - center) * strength * float2(0.55, 1.0);
    float length = metal::length(reach);
    if (length > 12.0) reach *= 12.0 / length;
    // A cheap hash of the pixel, from 0 to 1.
    float jitter = fract(sin(dot(position, float2(12.9898, 78.233))) * 43758.5453);
    half4 sum = half4(0.0h);
    for (int i = 0; i < samples; i++) {
        float t = (float(i) + jitter) / float(samples) - 0.5;
        sum += layer.sample(position + reach * t);
    }
    return sum / half(samples);
}
