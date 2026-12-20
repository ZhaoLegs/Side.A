#include <metal_stdlib>
#include <SwiftUI/SwiftUI_Metal.h>
using namespace metal;

// Case-local coordinates: +Y down, +Z toward the viewer. All lengths in mm.
namespace jewel {
    float3 rotate(float3 v, float2 pitchYaw) {
        float2 c = cos(pitchYaw), s = sin(pitchYaw);
        v.xz = float2(c.y * v.x + s.y * v.z, -s.y * v.x + c.y * v.z);
        v.yz = float2(c.x * v.y - s.x * v.z, s.x * v.y + c.x * v.z);
        return v;
    }

    float band(float d, float width) {
        float u = d / width;
        return exp2(-u * u);
    }

    // Fixed studio lights in the disc's local frame. Undo pitch before yaw.
    float3 local(float3 v, float2 tilt) {
        float2 c = cos(tilt), s = sin(tilt);
        v.yz = float2(c.x * v.y + s.x * v.z, -s.x * v.y + c.x * v.z);
        v.xz = float2(c.y * v.x - s.y * v.z, s.y * v.x + c.y * v.z);
        return v;
    }

    float2 projected(float3 direction, float2 tilt, float2 runout) {
        float3 ray = local(direction, tilt);
        return ray.xy - runout * ray.z;
    }

    // Angular distance to one diameter. A given ray has the same colour
    // at every radius, so both highlights converge on the spindle.
    float3 diffraction(float2 radial, float2 light, float trackMask) {
        float strength = length(light);
        float2 axis = light / max(strength, 1e-5f);
        float sine = dot(radial, float2(-axis.y, axis.x));
        float distance = abs(sine);
        float energy = smoothstep(0.01f, 0.12f, strength);
        float fan = 1.0f - smoothstep(0.438f, 0.748f, distance);
        float line = band(distance, 0.117f);
        // Needle white/warm-gold radials plus soft cyan/magenta diffraction fans.
        float3 white = float3(0.355f, 0.340f, 0.318f) * fan + 0.185f * line;
        float phase = smoothstep(0.05f, 0.355f, strength);
        float3 upper = mix(float3(0.420f, 0.720f, 0.560f), float3(0.780f, 0.560f, 0.430f), phase);
        float3 lower = mix(float3(0.620f, 0.470f, 0.760f), float3(0.380f, 0.560f, 0.740f), phase);
        float3 peaks = sine < 0.0f ? upper : lower;
        float3 d = (distance - peaks) / 0.132f;
        float3 spectrum = exp2(-d * d);
        float edge = band(distance - 0.54f, 0.135f);
        return energy * (white + trackMask * edge * (0.295f * spectrum - 0.070f));
    }

    float3 silver(float3 reflection, float2 sensorTilt) {
        float u = reflection.x * 0.86f + reflection.y * 0.51f;
        float v = reflection.y * 0.86f - reflection.x * 0.51f;
        float sky = smoothstep(-0.26f, 0.28f, v);
        float3 room = float3(0.455f, 0.445f, 0.428f) + 0.040f * sky;
        float window = 0.32f * band(u + 0.175f, 0.026f) + 0.195f * band(u + 0.138f, 0.007f)
                     + 0.45f * band(u - 0.33f, 0.08f);
        float wall = reflection.y + 0.24f * reflection.x;
        window += 0.30f * band(wall + 0.31f, 0.048f) + 0.16f * band(wall - 0.32f, 0.075f);
        // Ignore sensor noise at rest. Case yaw and spindle rotation must not reveal the window.
        float reveal = smoothstep(0.006f, 0.060f, length(sensorTilt));
        return room + 0.43f * window * reveal * smoothstep(-0.6f, 0.79f, reflection.z);
    }
}

// Ray intersection with a recessed annular cylinder. A glancing ray can hit
// the polished outer wall even when it misses the flat recording surface.
[[ stitchable ]] half4 sideaDisc(float2 position, half4 source, float2 size,
                                 float4 camera, float3 disc, float4 pose) {
    float2 p = (position - size * 0.5f) / camera.x;
    float2 slope = (p - float2(camera.y, 0)) / max(camera.z, 0.001f);
    float2 q = p + float2(camera.w, 0) + slope * disc.z;
    float r = length(q);
    float aa = clamp(fwidth(r), 0.10f, 1.0f);
    float radius = disc.x;
    float bore = 0.208f * radius;
    float3 view = normalize(float3(-slope, 1));
    if (r > radius + aa) {
        float a = dot(slope, slope);
        float b = dot(q, slope);
        float delta = b * b - a * (dot(q, q) - radius * radius);
        if (b >= 0 || delta < 0) return half4(0);
        float depth = (-b - sqrt(delta)) / max(a, 1e-6f);
        if (depth > disc.y) return half4(0);
        float3 n = float3(normalize(q + slope * depth), 0);
        float edge = 0.38f + 0.46f * abs(dot(n, view)) + 0.16f * jewel::band(depth, 0.24f);
        return half4(half3(edge), 1);
    }
    if (r < bore - aa) return half4(0);
    float2 radial = q / max(r, 0.01f);
    float bevel = smoothstep(radius - 0.55f, radius, r) - smoothstep(-bore - 0.5f, -bore, -r);
    // Keep the groove radius in case space. Slight spindle runout rocks
    // the normal while the disc turns under the fixed light sources.
    float2 spindle = float2(cos(pose.w), sin(pose.w));
    float2 tilt = float2(0, pose.x) + 0.77f * pose.yz;
    float2 runout = 0.012f * spindle;
    float3 n = jewel::rotate(normalize(float3(runout, 1)), tilt);
    float3 v = jewel::rotate(view, float2(0, pose.x));
    float3 reflection = reflect(-v, n);
    float hub = r / radius;
    float3 foil = jewel::silver(reflection, pose.yz);
    float foilMask = smoothstep(0.265f, 0.33f, hub) * (1 - smoothstep(0.964f, 0.97f, hub));
    if (foilMask > 0) {
        // Only the hub sightline steers the fan. Keep the per-pixel view
        // for the reflected surroundings, bevel and parallax.
        float3 eye = normalize(float3(camera.y + camera.w, 0, camera.z + disc.z));
        float3 lamp = float3(0.25f, -0.105f, 0.9626f);
        float2 light = jewel::projected(jewel::rotate(eye, float2(0, pose.x)) + lamp, tilt, runout);
        foil += foilMask * jewel::diffraction(radial, light, smoothstep(0.35f, 0.395f, hub));
        foil += 0.035f * jewel::band(hub - 0.942f, 0.009f) + 0.06f * jewel::band(hub - 0.954f, 0.0028f);
    }
    // Only the neutral return continues across the mirror band.
    foil *= 1.0f - 0.18f * jewel::band(hub - 0.297f, 0.017f)
                 - 0.10f * jewel::band(hub - 0.365f, 0.009f)
                 - 0.28f * jewel::band(hub - 0.968f, 0.004f);
    foil += 0.13f * jewel::band(hub - 0.28f, 0.006f)
          + 0.08f * jewel::band(hub - 0.345f, 0.014f)
          + 0.21f * jewel::band(hub - 0.986f, 0.005f);
    float edge = 0.61f + 0.24f * dot(radial, float2(-0.61f, -0.79f));
    foil = mix(foil, float3(edge), abs(bevel));
    // Roll off bright reflections before they can clip behind the track list.
    float3 high = max(foil - 0.89f, 0.0f);
    foil -= high * high / (high + 0.11f);
    float alpha = mix(0.48f, 1.0f, smoothstep(0.266f, 0.317f, hub))
                * smoothstep(bore - aa, bore + aa, r) * (1 - smoothstep(radius - aa, radius + aa, r));
    return half4(half3(saturate(foil) * alpha), half(alpha)) * source.a;
}

// A polished bevel has a different surface normal to the window. Highlights
// catch opposite rails in turn as the case passes the light.
[[ stitchable ]] half4 sideaAcrylic(float2 position, half4 source, float2 size, float scale, float2 tilt) {
    float2 p = (position - size * 0.5f) / scale;
    float2 edges = (size * 0.5f / scale) - abs(p);
    float d = min(edges.x, edges.y);
    float2 perpendicular = edges.x < edges.y ? float2(sign(p.x), 0) : float2(0, sign(p.y));
    // Outer chamfer and the return lip face opposite directions.
    float bevel = 1.0f - smoothstep(0.0f, 0.68f, d) - 0.42f * jewel::band(d - 1.14f, 0.18f);
    float3 n = jewel::rotate(normalize(float3(perpendicular * bevel, 1.0f - abs(bevel) * 0.85f)), tilt);
    float3 v = normalize(float3(-p, 305));
    float3 r = reflect(-v, n);
    float grazing = powr(saturate(1.0f - abs(dot(n, v))), 5.0f);
    float strip = jewel::band(r.x + 0.32f * r.y - 0.45f, 0.065f);
    float key = jewel::band(r.y - 0.22f * r.x + 0.28f, 0.035f);
    float edgeLight = 0.5f + 0.5f * dot(r, float3(-0.53f, -0.8f, 0.28f));
    float rail = 0.42f * jewel::band(d - 0.29f, 0.22f) + 0.19f * jewel::band(d - 1.14f, 0.17f);
    half shine = half(saturate(0.17f * grazing + 0.047f * strip + 0.029f * key + rail * (0.25f + 1.2f * edgeLight)));
    half shadow = half(0.38f * jewel::band(d - 0.72f, 0.17f));
    return half4(half3(0.965h, 0.984h, 1.0h) * shine, shine + shadow * (1 - shine)) * source.a;
}

// Gaussian over the quantized shadow, using bilinear taps to cover every pixel.
// The font's RGB always comes straight from the centre, including the playing row.
[[ stitchable ]] half4 sleeveBacking(float2 p, SwiftUI::Layer layer, float pixel) {
    half4 ink = layer.sample(p);
    // Only the narrow contour needs filtering. Leave empty space and the solid
    // interior out of the wider kernel, especially during a scroll.
    if (ink.a == 0) return ink;
    if (ink.a >= 0.04h) return half4(ink.rgb, 1);
    // Radius 11 px, sigma 5.6 px. Split the central pixel between the two halves.
    constexpr float offsets[] = { -10.417, -8.433, -6.448, -4.464, -2.480, -0.663,
                                    0.663,  2.480,  4.464,  6.448,  8.433, 10.417 };
    constexpr float weights[] = { 0.02584, 0.04713, 0.07576, 0.10728, 0.13388, 0.11011,
                                  0.11011, 0.13388, 0.10728, 0.07576, 0.04713, 0.02584 };
    float coverage = 0;
    for (int j = 0; j < 12; ++j) {
        float row = 0;
        for (int i = 0; i < 12; ++i) {
            float2 q = p + pixel * float2(offsets[i], offsets[j]);
            row += weights[i] * min(float(layer.sample(q).a), 0.06f);
        }
        coverage += weights[j] * row;
    }
    half backing = half(smoothstep(0.011f, 0.016f, coverage));
    return half4(ink.rgb, max(ink.a, backing));
}
