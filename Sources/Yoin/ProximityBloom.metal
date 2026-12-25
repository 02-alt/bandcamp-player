//
//  ProximityBloom.metal
//  The "Received" moment's bloom (Sky Grain style), for SwiftUI's `.layerEffect`: light tinted
//  with a set sky rises from the Dynamic Island, with a brief film grain. No ring, trace or trail.
//
//  Phases, all driven by one `time` value in seconds (0 → 1.2):
//    0.00–0.55  prime   the top of the screen pinches toward `origin`, the top edge brightens
//    0.30–1.10  bloom   sky-tinted light rises from `origin` (screen-blended)
//    0.30–1.10  grain   24 fps brightness grain, weighted toward the washed area
//
//  Written from scratch (Cabin's proximity-bloom skill). Every term reaches zero by about 1.15 s,
//  so switching the shader off at 1.2 s never pops.
//

#include <metal_stdlib>
#include <SwiftUI/SwiftUI_Metal.h>
using namespace metal;

static float pbHash(float2 p) {
    p = fract(p * float2(123.34, 456.21));
    p += dot(p, p + 45.32);
    return fract(p.x * p.y);
}

/// Sky Grain. Sky's soft set-gradient wash (`core` at the source → `mid` → `outer`, screen blend)
/// plus film grain: 24 fps, brightness-modulating (keeps the sky's hue), weighted toward the washed
/// area, gone by ~1.1 s. Deliberately no ripple ring, ring highlight, trace or trail.
/// (amplitude/frequency/decay/speed are accepted for a uniform signature but unused.)
/// Cost: one layer sample per pixel + one hash.
[[ stitchable ]]
half4 proximityBloomSkyGrain(float2 position, SwiftUI::Layer layer,
                             float2 size, float2 origin, float time,
                             float amplitude, float frequency, float decay,
                             float speed, float glow,
                             half4 core, half4 mid, half4 outer)
{
    float2 d = position - origin;
    float r = length(d);
    float2 n = r > 0.0 ? d / r : float2(0.0, 1.0);
    float h = max(size.y, 1.0);
    float2 lo = float2(0.5), hi = size - 0.5;

    float prime = smoothstep(0.0, 0.45, time) * (1.0 - smoothstep(0.55, 0.75, time));
    float pinch = prime * 14.0 * exp(-r / (h * 0.18));
    // No ripple ring here: its displacement edge plus the ring highlight read as a white wobble line
    // travelling down the screen. Only the soft pinch, the sky wash and grain remain.
    float2 q = clamp(position + n * pinch, lo, hi);
    half4 c = layer.sample(q);

    float env   = smoothstep(0.3, 0.6, time) * (1.0 - smoothstep(0.7, 1.1, time));
    float front = mix(40.0, h * 0.75, smoothstep(0.3, 0.9, time));
    float s     = clamp(r / front, 0.0, 1.0);
    half3 sky   = s < 0.5 ? mix(core.rgb, mid.rgb, half(s * 2.0)) : mix(mid.rgb, outer.rgb, half(s * 2.0 - 1.0));
    float wash  = glow * env * (1.0 - smoothstep(0.75, 1.0, s)) * mix(1.0, 0.45, s);

    float edge  = prime * 0.5 * exp(-position.y / 22.0) * exp(-abs(d.x) / (size.x * 0.3));
    half3 add   = sky * half(wash) + core.rgb * half(edge);
    c.rgb = 1.0h - (1.0h - c.rgb) * (1.0h - clamp(add, 0.0h, 1.0h) * c.a);   // screen

    float grainAmt = 0.08 * smoothstep(0.3, 0.55, time) * (1.0 - smoothstep(0.85, 1.1, time))
                   * (0.35 + 0.65 * min(wash / max(glow, 0.001), 1.0));
    float g = pbHash(floor(position * 1.5) + floor(time * 24.0) * 17.0) - 0.5;
    c.rgb *= half(1.0 + g * grainAmt * 2.0);
    return c;
}
