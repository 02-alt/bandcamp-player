//
//  ProximityBloom.metal
//  The "Received" moment's bloom (Sky style), for SwiftUI's `.layerEffect`: light tinted with a
//  set sky rises from the Dynamic Island while a damped ring travels out.
//
//  Phases, all driven by one `time` value in seconds (0 → 1.2):
//    0.00–0.55  prime   the top of the screen pinches toward `origin`, the top edge brightens
//    0.30–1.10  bloom   sky-tinted light rises from `origin` (screen-blended)
//    0.60–1.20  ring    a damped, distance-delayed ripple ring
//
//  The ring term is the damped sine from Apple's WWDC24 session 10151,
//  "Create custom visual effects with SwiftUI" (Ripple sample, ~22:55):
//      amplitude * sin(frequency * t) * exp(-decay * t),  t = time - distance / speed
//  Everything else is written from scratch.
//

#include <metal_stdlib>
#include <SwiftUI/SwiftUI_Metal.h>
using namespace metal;

/// Set sky. Like Apple's, but the light is tinted with a set's sky: `core` (its horizon colour) at
/// the source, fading through `mid` to `outer`, like a sunrise rising from the top edge.
/// Screen-blended, so dark content picks up colour without turning muddy.
[[ stitchable ]]
half4 proximityBloomSky(float2 position, SwiftUI::Layer layer,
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
    float tau = time - 0.6 - r / speed;
    float wave = tau > 0.0 ? amplitude * sin(frequency * tau) * exp(-decay * tau) : 0.0;

    float2 q = clamp(position + n * pinch + n * wave, lo, hi);
    half4 c = layer.sample(q);

    // The sky front rises from the top: its colour runs core → mid → outer out to the front.
    float env   = smoothstep(0.3, 0.6, time) * (1.0 - smoothstep(0.7, 1.1, time));
    float front = mix(40.0, h * 0.75, smoothstep(0.3, 0.9, time));
    float s     = clamp(r / front, 0.0, 1.0);
    half3 sky   = s < 0.5 ? mix(core.rgb, mid.rgb, half(s * 2.0)) : mix(mid.rgb, outer.rgb, half(s * 2.0 - 1.0));
    float wash  = glow * env * (1.0 - smoothstep(0.75, 1.0, s)) * mix(1.0, 0.45, s);

    // The prime edge glow and the ring take the horizon and mid colours.
    float edge  = prime * 0.5 * exp(-position.y / 22.0) * exp(-abs(d.x) / (size.x * 0.3));
    float ringL = 0.55 * max(wave, 0.0) / max(amplitude, 0.001);
    half3 add   = sky * half(wash) + core.rgb * half(edge) + mid.rgb * half(ringL) * 1.6h;

    c.rgb = 1.0h - (1.0h - c.rgb) * (1.0h - clamp(add, 0.0h, 1.0h) * c.a);   // screen
    return c;
}
