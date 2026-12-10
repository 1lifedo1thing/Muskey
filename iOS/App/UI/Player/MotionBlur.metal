#include <metal_stdlib>
#include <SwiftUI/SwiftUI_Metal.h>
using namespace metal;

// A blur along the x axis only, the way something that moves fast sideways smears on a photo. SwiftUI's blur
// spreads in every direction, which reads as out of focus rather than as speed. The title and the record use it while
// they fly off after a skip and while the next song's come in (FlightEffect in Flight.swift).
//
// `length` is how far the smear reaches on each side, in points. The taps are weighted as a triangle, heavier near
// the pixel, so the smear fades out at its ends instead of stopping at a hard edge, and the layer's bilinear sampling
// fills the gaps between taps. The view is padded by the longest smear before this runs, so the smear has space to
// spread past the edges of the view.
[[ stitchable ]] half4 motionBlur(float2 position, SwiftUI::Layer layer, float length) {
    if (length < 0.5) return layer.sample(position);
    // About one tap for every 1.5 points, which hides the steps between taps even on thin text strokes, up to a
    // limit that keeps a full screen of record cheap enough on the GPU.
    const int taps = clamp(int(ceil(length / 1.5)), 2, 40);
    const float step = length / float(taps);
    // The sum is kept in full floats: in halves, the many small taps would round away and leave bands.
    float4 sum = float4(layer.sample(position)) * float(taps + 1);
    float total = float(taps + 1);
    for (int i = 1; i <= taps; i++) {
        const float weight = float(taps + 1 - i);
        const float dx = step * float(i);
        sum += (float4(layer.sample(position + float2(dx, 0))) + float4(layer.sample(position - float2(dx, 0)))) * weight;
        total += 2.0 * weight;
    }
    return half4(sum / total);
}
