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

// Two interleaved screens leave a few pinpoints in the shadows and small
// diamond-shaped gaps between the printed dots in the highlights.
static float sleeveScreen(float2 grid, float2 origin, float pitch,
                          float pixel, SwiftUI::Layer art, bool secondary) {
    float2 center = floor(grid - origin + 0.5f) + origin;
    float2 q = center * pitch;
    float2 dx = float2(pitch * 0.19f, 0);
    float2 dy = dx.yx;
    half3 rgb = (art.sample(q + dx).rgb + art.sample(q - dx).rgb
               + art.sample(q + dy).rgb + art.sample(q - dy).rgb) * 0.25h;
    float level = dot(float3(rgb), float3(0.2126f, 0.7152f, 0.0722f));
    float tone = smoothstep(0.075f, 0.965f, level);
    float radius = secondary ? 0.402f * smoothstep(0.055f, 0.91f, tone)
                             : mix(0.079f, 0.421f, sqrt(tone));
    float aa = 0.72f * pixel / pitch;
    return smoothstep(-aa, aa, radius - distance(grid, center)) * saturate(radius / aa);
}

// Keep the detail title hue in the gaps, leaving full dots at the original colour.
static inline half3 sleeveHalftoneColor(half3 ink, half coverage, half gapBrightness) {
    return ink * mix(gapBrightness, 1.0h, coverage);
}

[[ stitchable ]] half4 sleeveHalftone(float2 p, SwiftUI::Layer art, half4 ink,
                                     float gapBrightness, float pitch, float pixel, float amount, float4 tile) {
    // A stationary page uses the entire layer. On the zoom plane keep the
    // neighbouring covers untouched and crossfade just the selected artwork.
    if (tile.z > tile.x && (any(p < tile.xy) || any(p >= tile.zw))) {
        return art.sample(p);
    }
    float2 g = p / pitch;
    float a = sleeveScreen(g, float2(0.25), pitch, pixel, art, false);
    float b = sleeveScreen(g, float2(0.75), pitch, pixel, art, true);
    half4 printed = half4(sleeveHalftoneColor(ink.rgb, half(max(a, b)), half(gapBrightness)), 1);
    return amount >= 1.0f ? printed : mix(art.sample(p), printed, half(amount));
}
