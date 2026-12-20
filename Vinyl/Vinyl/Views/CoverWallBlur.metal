#include <metal_stdlib>
#include <SwiftUI/SwiftUI_Metal.h>
using namespace metal;

// The blur grows smoothly towards the bottom of the wall.
// Clamp at the artwork edges so the glass never samples a transparent border.
[[ stitchable ]] half4 coverWallGaussian(float2 position, SwiftUI::Layer layer,
                                        float2 size, float2 axis, float bottom, float radius) {
    float amount = smoothstep(bottom - 420.0f, bottom - 95.0f, position.y);
    half4 color = layer.sample(position);
    if (amount == 0.0f) return color;

    const int taps = 10;
    float2 step = axis * (radius * amount / taps);
    half total = 1.0h;
    for (int i = 1; i <= taps; ++i) {
        float x = float(i) * (3.0f / taps); // sample out to three standard deviations
        half weight = half(exp(-0.5f * x * x));
        float2 delta = step * float(i);
        color += weight * (layer.sample(max(position - delta, 0.5f)) +
                           layer.sample(min(position + delta, size - 0.5f)));
        total += 2.0h * weight;
    }
    return color / total;
}
