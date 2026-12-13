#include <metal_stdlib>
#include <SwiftUI/SwiftUI_Metal.h>
using namespace metal;

// Only the tab artwork goes through this pass. The track, backdrop, material,
// highlights and touch feedback stay native glass; no screenshots or replicas.
[[ stitchable ]] half4 laaTabRefraction(float2 position, SwiftUI::Layer layer,
                                        float2 center, float2 extent, float lift, half4 backing) {
    float2 p = position - center;
    float radius = min(extent.x, extent.y) * 0.5;
    float halfSpine = max(0.0, extent.x * 0.5 - radius);
    float2 radial = p - float2(clamp(p.x, -halfSpine, halfSpine), 0);
    float lengthToSpine = length(radial);
    float depth = radius - lengthToSpine;
    half4 original = layer.sample(position);
    if (depth <= 0.0) return original;

    // A gently magnifying crown and a steep rolled edge. Map the source back
    // towards the rim there so both neighbouring glyphs bend during a crossing.
    float2 normal = radial / max(0.001, lengthToSpine);
    float bevel = 1.0 - smoothstep(0.0, radius * 0.34, depth);
    float2 source = position + lift * mix(-0.135 * p, normal * 3.8, bevel);
    half4 body = layer.sample(source);
    if (bevel <= 0.0) return body;

    // Dispersion is local to the bevel. Preserve premultiplied coverage even
    // where only one wavelength meets the alpha edge of a glyph.
    float2 spread = normal * (lift * bevel * 1.85);
    half4 red = layer.sample(source + spread);
    half4 blue = layer.sample(source - spread);
    half3 coverage = half3(red.a, body.a, blue.a);
    half alpha = max(coverage.r, max(coverage.g, coverage.b));
    half3 rgb = half3(red.r, body.g, blue.b) + (alpha - coverage) * backing.rgb;
    return mix(original, half4(rgb, alpha), half(smoothstep(0.0, 1.0, depth)));
}
