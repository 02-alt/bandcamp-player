#if os(iOS)
import SwiftUI

// The proximity bloom behind the "Received" moment (Cabin's proximity-bloom skill): Ambient Wave,
// Apple's NameDrop wave lit with the arriving album's own ambient background, from all four screen
// edges at AW2 "Calm" strength (ProximityBloom.metal), and the Island "Drop": a black liquid drop
// that swells out of the Dynamic Island, falls and pinches off as the hero cover blooms out round it.
// All on one 1.2 s clock; timings follow Apple's NameDrop clip.

/// The bloom's clock. The content that arrives (the Received covers) follows `BloomArrival`, a
/// critically damped spring on this clock.
enum BloomValues {
    static let duration: Double = 1.2
    static let reducedDuration: Double = 0.45
}

/// Content arriving from the bloom origin (the skill's Arrival pattern): a critically damped spring,
/// `x = 1 − (1 + ωu)·e^(−ωu)` (surface-morph's, ω 9.2), released at `start`. It leaves at zero speed,
/// never overshoots and is continuous at every t, so nothing pops when the bloom ends.
enum BloomArrival {
    static let omega = 9.2

    static func x(_ t: Double, start: Double, omega: Double = omega) -> Double {
        let u = max(0, t - start)
        return 1 - (1 + omega * u) * exp(-omega * u)
    }

    /// 0 → 1 between `a` and `b`, eased (for fades on the same clock).
    static func ramp(_ t: Double, _ a: Double, _ b: Double) -> Double {
        let u = min(1, max(0, (t - a) / (b - a)))
        return u * u * (3 - 2 * u)
    }
}

/// Ambient Wave at the skill's AW2 "Calm" strength, from all four screen edges (shader mode 1).
/// The other strengths/origins live in the skill (AW1 2.5/320/0.16/4.6, AW3 8/210/0.46/5.4).
enum AmbientWave {
    static let amplitude = 5.0      // lens push at the front, pt (Apple's ripple: 14)
    static let band = 260.0         // width of the soft front, pt
    static let peak = 0.30          // light at the front (screen-blended ambient)
    static let omega = 5.0          // the front's spring
    static let edges: Float = 1     // shader mode: all four edges inward
    /// Only the lens samples off-pixel.
    static var maxSampleOffset: CGFloat { amplitude * 0.9 + 2 }

    static func shader(size: CGSize, island: CGPoint, time: Double, ambient: Image) -> Shader {
        ShaderLibrary.default.proximityBloomAmbient(
            .float2(size), .float2(island), .float(time),
            .float(amplitude), .float(band), .float(peak), .float(omega), .float(edges),
            .float2(CGPoint(x: size.width / 2, y: size.height / 2)),      // `land`: unused from the edges
            .float2(CGPoint(x: IslandDrop.pill.width / 2, y: IslandDrop.pill.height / 2)),
            .image(ambient))
    }

    /// Build the shader once, with real arguments (including the ambient image), before the first
    /// bloom, or the first frames can stutter.
    static func precompile(size: CGSize, island: CGPoint, ambient: Image) async {
        _ = try? await shader(size: size, island: island, time: 0, ambient: ambient).compile(as: .layerEffect)
    }
}

extension View {
    /// Ambient Wave over this layer (the backdrop only; keep the arriving content live above it).
    /// `ambient` must be the ambient background pre-rendered at this layer's size; the layer should
    /// show that same image from `BloomValues.duration` on, when the shader switches off.
    func ambientWave(time: Double, island: CGPoint, ambient: Image, isEnabled: Bool = true) -> some View {
        let active = isEnabled && time > 0 && time < BloomValues.duration
        let off = AmbientWave.maxSampleOffset
        return visualEffect { content, proxy in
            content.layerEffect(
                AmbientWave.shader(size: proxy.size, island: island, time: time, ambient: ambient),
                maxSampleOffset: CGSize(width: off, height: off),
                isEnabled: active)
        }
    }
}

/// The Island "Drop": the Dynamic Island's pill and a black drop, through a "gooey" filter (blur,
/// then an alpha threshold), so they read as one liquid while close and pinch apart as the drop
/// leaves. The drop swells out of the pill (0.04–0.17 s), then falls on the hero's own clock toward
/// where the cover lands, smaller than the cover so the cover shows past it, and clears by 0.36 s.
/// Monochrome (pure black, like the hardware). Drawn only while `time < IslandDrop.end`, over the top
/// of the screen only: it's the one filtered layer, so keep it small.
struct IslandDrop: View {
    /// The hardware Island's pill, about 126 × 37 pt on iPhone 15/16/17.
    static let pill = CGSize(width: 126, height: 37)
    static let end = 0.36
    /// The hero's clock with the drop: ~95% home at 0.6 s (0.17 + 4.74 / 11), the heavy tap.
    static let heroStart = 0.17
    static let heroOmega = 11.0
    /// The cover's first frame: just inside the pill's lower edge, at 12%.
    static func heroOrigin(island: CGPoint) -> CGPoint { CGPoint(x: island.x, y: island.y + pill.height / 2 - 6) }
    static let heroScale: CGFloat = 0.12

    var time: Double
    var island: CGPoint
    /// Where the hero cover rests (from layout, before any effect).
    var cover: CGRect

    var body: some View {
        let x = BloomArrival.x(time, start: Self.heroStart, omega: Self.heroOmega)
        let swell = BloomArrival.ramp(time, 0.02, 0.2) * (1 - BloomArrival.x(time, start: 0.28, omega: 14))
        let start = Self.heroOrigin(island: island)
        let c = CGPoint(x: start.x + (cover.midX - start.x) * x, y: start.y + (cover.midY - start.y) * x)
        let d = cover.width * (0.10 + 0.42 * x) * BloomArrival.ramp(time, 0.04, 0.17)
        let blob = CGRect(x: c.x - d / 2, y: c.y - d / 2, width: d, height: d)
        let p = Self.pill
        let pillRect = CGRect(x: island.x - p.width / 2 - 6 * swell, y: island.y - p.height / 2,
                              width: p.width + 12 * swell, height: p.height + 14 * swell)
        let corner = max(8, blob.width * 0.5 * (1 - x))
        let blobPath = Path(roundedRect: blob, cornerRadius: corner)
        let rimPath = Path(roundedRect: blob.insetBy(dx: 0.5, dy: 0.5), cornerRadius: max(0, corner - 0.5))
        let pillPath = Path(roundedRect: pillRect, cornerRadius: pillRect.height / 2)
        Canvas { ctx, _ in
            // Unfiltered copy for the rim (the filters below apply to everything drawn after them).
            var rim = ctx
            ctx.addFilter(.alphaThreshold(min: 0.5, color: .black))
            ctx.addFilter(.blur(radius: 7))
            ctx.drawLayer { l in
                l.fill(pillPath, with: .color(.black))
                l.fill(blobPath, with: .color(.black))
            }
            // A faint rim light, lit from the top, so the black drop reads against dark Cabin (on a
            // dark wall it was only the Island's neck). On the drop only, never round the Island.
            rim.clip(to: pillPath, options: .inverse)
            rim.stroke(rimPath, with: .linearGradient(
                Gradient(colors: [.white.opacity(0.32), .white.opacity(0.06)]),
                startPoint: CGPoint(x: blob.midX, y: blob.minY), endPoint: CGPoint(x: blob.midX, y: blob.maxY)),
                lineWidth: 1)
        }
        .frame(height: cover.maxY + 20)
        .frame(maxHeight: .infinity, alignment: .top)
        // Fade the whole canvas, not the drop (thresholding a fading shape only shrinks it); the
        // hardware Island stays black underneath, so the canvas's own pill copy fading is invisible.
        .opacity(1 - BloomArrival.ramp(time, 0.22, Self.end))
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}
#endif
