//
//  ProximityBloom.metal
//  The "Received" moment's bloom (Ambient Wave, from Cabin's proximity-bloom skill), for SwiftUI's
//  `.layerEffect`: Apple's NameDrop wave, quieter, lit with the arriving album's own ambient
//  background (Now Playing's) instead of white. Cabin runs it from all four screen edges (mode 1)
//  at the skill's AW2 "Calm" strength; the Island's liquid drop and the covers are SwiftUI above it.
//
//  Phases, all driven by one `time` value in seconds (0 → 1.2):
//    0.05–0.90  light   a soft rim of the ambient's light at the screen edges
//    0.12–1.05  front   the ambient washes in from the edges behind a soft lens (critically damped)
//
//  Every term reaches exactly 0 by 1.12 s and the reveal is 1 everywhere, so the output equals the
//  ambient image: swap the layer to that image at 1.2 s and switch the shader off with no step.
//

#include <metal_stdlib>
#include <SwiftUI/SwiftUI_Metal.h>
using namespace metal;

// mode: 0 top (a point at the Island) · 1 all four edges inward · 2 a glow laps the border, then washes inward ·
//       3 from `land` (where the arriving cover will sit) · 4 out of the Island pill (`pill` = half-size)
// amplitude: lens push (pt) · band: front width (pt) · peak: light at the front (0–1) · omega: front spring
[[ stitchable ]] half4 proximityBloomAmbient(float2 position, SwiftUI::Layer layer,
    float2 size, float2 origin, float time,
    float amplitude, float band, float peak, float omega,
    float mode, float2 land, float2 pill, texture2d<half> ambient)
{
    constexpr sampler smp(coord::normalized, address::clamp_to_edge, filter::linear);
    float2 lo = float2(0.5), hi = size - 0.5;

    float edge = min(min(position.x, size.x - position.x), min(position.y, size.y - position.y));
    bool island = mode > 3.5;
    bool radial = mode < 0.5 || (mode > 2.5 && !island);
    float2 src = mode > 2.5 && !island ? land : origin;
    float d, dmax;
    float2 dir;
    if (island) {
        // 4: out of the Island's pill itself. Distance to a capsule centred on `origin` with half-size
        // `pill`, so the front starts as the pill's own outline and flows out of its edges.
        float2 v = position - origin;
        float r = pill.y;
        float2 qd = abs(v) - (pill - r);
        float sd = length(max(qd, 0.0)) + min(max(qd.x, qd.y), 0.0) - r;
        d = max(sd, 0.0);
        float2 n = max(qd, 0.0);
        dir = length(n) > 0.001 ? normalize(n) * sign(v) : float2(0, 1);
        dmax = length(max(origin, size - origin));
    } else if (radial) {
        float2 v = position - src;
        d = length(v);
        dir = d > 0.001 ? v / d : float2(0, 1);
        dmax = length(max(src, size - src));
    } else {
        // Smooth minimum of the four edge distances (k = 48 pt): a hard min() creases along the
        // diagonals from the corners, which reads as lines. The lens direction is the matching blend
        // of the inward normals (it fades to 0 where opposite edges cancel, so there's no seam).
        float k = 48.0;
        float4 e = float4(position.x, size.x - position.x, position.y, size.y - position.y);
        float4 wt = exp(-e / k);
        float S = wt.x + wt.y + wt.z + wt.w;
        d = -k * log(S);
        dmax = 0.5 * min(size.x, size.y);
        dir = float2(wt.x - wt.y, wt.z - wt.w) / S;
    }

    // Front position: critically damped (x = 1 - (1 + wu) e^(-wu)), so it eases out with no overshoot.
    bool lap = mode > 1.5 && mode < 2.5;
    float start = lap ? 0.38 : 0.12;
    float w = lap ? omega * 1.35 : omega;
    float u = max(time - start, 0.0);
    float x = 1.0 - (1.0 + w * u) * exp(-w * u);
    float R = x * (dmax + band) * 1.15;

    float m = 1.0 - smoothstep(R - band, R, d);                 // 1 behind the front: the ambient
    float c0 = R - 0.5 * band, sigma = 0.45 * band;
    float s = (d - c0) / sigma;
    float g = exp(-s * s);                                       // the front's light profile
    float off = 1.0 - smoothstep(0.95, 1.12, time);              // everything is exactly 0 from 1.12 s
    float env = smoothstep(0.0, 0.15, u) * off;
    float lens = amplitude * env * (1.0 - x) * 1.4 * s * g;      // single lobe: push ahead, pull behind
    float2 q = clamp(position + dir * lens, lo, hi);

    // Light from the source before the front gets going (Apple's bloom, softened and tinted).
    float bell = smoothstep(0.05, 0.3, time) * (1.0 - smoothstep(0.45, 0.9, time));
    float srcGlow;
    if (island)          srcGlow = exp(-d / 26.0);                // a rim of light round the pill
    else if (mode < 0.5) srcGlow = exp(-length(position - origin) / (0.16 * size.y));
    else if (mode > 2.5) srcGlow = exp(-length(position - land) / 110.0);
    else if (!lap)       srcGlow = exp(-max(d, 0.0) / 34.0);
    else {
        // A rim of light running round the border from the top centre, both ways, meeting at the bottom.
        float hw = 0.5 * size.x;
        float p = edge == position.y ? abs(position.x - hw)
                : edge == size.y - position.y ? hw + size.y + (hw - abs(position.x - hw))
                : hw + position.y;
        float pn = p / (size.x + size.y);
        float ut = max(time - 0.04, 0.0);
        float head = 1.1 * (1.0 - (1.0 + 9.0 * ut) * exp(-9.0 * ut));
        float litLap = 1.0 - smoothstep(head - 0.12, head, pn);
        srcGlow = exp(-edge / 16.0) * litLap * 1.6;
        bell = smoothstep(0.02, 0.12, time) * (1.0 - smoothstep(0.45, 0.95, time));
    }

    half4 c = layer.sample(q);
    half4 a = ambient.sample(smp, q / size);
    // Premultiplied throughout, so a transparent part of the layer stays transparent ahead of the front.
    half alpha = mix(c.a, 1.0h, half(m));
    half3 base = mix(c.rgb, a.rgb, half(m));
    half3 tint = min(a.rgb * 2.4h + 0.04h, half3(1.0h));         // the ambient, bloomed
    half k = half(peak * (g * env * (1.0 - 0.5 * x) + 0.7 * srcGlow * bell * off));
    base += (alpha - base) * tint * k;                           // screen: light, never a white fill
    return half4(base, alpha);
}
