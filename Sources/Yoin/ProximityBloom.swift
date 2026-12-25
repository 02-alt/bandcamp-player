#if os(iOS)
import SwiftUI
import CabinCore

// The proximity bloom (Sky style) behind the "Received" moment: one `.layerEffect`
// (ProximityBloom.metal) plus SwiftUI tracks for the card, all from one 1.2 s timeline.
// Timings follow Apple's NameDrop clip; the ring is the damped sine from WWDC24 10151.

/// Every animated value in the bloom, sampled from `BloomValues.timeline` at a time.
struct BloomValues: Sendable {
    var time: Double = 0            // shader clock, seconds (0 → 1.2)
    var wallpaperBlur: Double = 0   // what was on screen before
    var cardOpacity: Double = 0
    var cardBlur: Double = 24
    var cardScale: Double = 0.6     // grows from the bloom origin
    var glowOverlay: Double = 0     // Reduce Motion only

    static let duration: Double = 1.2
    static let reducedDuration: Double = 0.45

    @KeyframesBuilder<BloomValues>
    static var keyframes: some Keyframes<BloomValues> {
        KeyframeTrack(\.time) { LinearKeyframe(duration, duration: duration) }
        KeyframeTrack(\.wallpaperBlur) {
            LinearKeyframe(0, duration: 0.65)   // after the ring launches, so it stays visible
            CubicKeyframe(14, duration: 0.2)
        }
        KeyframeTrack(\.cardOpacity) {
            LinearKeyframe(0, duration: 0.75)
            CubicKeyframe(1, duration: 0.2)
        }
        KeyframeTrack(\.cardBlur) {
            LinearKeyframe(24, duration: 0.75)
            CubicKeyframe(0, duration: 0.45)
        }
        KeyframeTrack(\.cardScale) {
            LinearKeyframe(0.6, duration: 0.75)
            SpringKeyframe(1, duration: 0.45, spring: .init(duration: 0.5, bounce: 0.15))
        }
    }

    /// Reduce Motion: no distortion, ring or scale. A short sky glow fade and a card cross-fade.
    @KeyframesBuilder<BloomValues>
    static var reducedKeyframes: some Keyframes<BloomValues> {
        KeyframeTrack(\.cardScale) { MoveKeyframe(1) }
        KeyframeTrack(\.cardBlur) { MoveKeyframe(0) }
        KeyframeTrack(\.glowOverlay) {
            CubicKeyframe(0.55, duration: 0.15)
            CubicKeyframe(0, duration: 0.3)
        }
        KeyframeTrack(\.cardOpacity) {
            LinearKeyframe(0, duration: 0.1)
            CubicKeyframe(1, duration: 0.3)
        }
        KeyframeTrack(\.wallpaperBlur) { CubicKeyframe(14, duration: 0.3) }
    }

    // Computed: KeyframeTimeline isn't Sendable, so it can't be a static let in Swift 6.
    static var timeline: KeyframeTimeline<BloomValues> {
        KeyframeTimeline(initialValue: BloomValues()) { keyframes }
    }
    static var reducedTimeline: KeyframeTimeline<BloomValues> {
        KeyframeTimeline(initialValue: BloomValues()) { reducedKeyframes }
    }
}

struct ProximityBloomParameters: Sendable {
    var amplitude: Double = 14
    var frequency: Double = 15
    var decay: Double = 7
    var speed: Double = 1500
    var glow: Double = 0.8
    static let standard = ProximityBloomParameters()
}

/// The bloom's light, from one of Cabin's set skies (CabinCore `SetBackdrop`): `core` is the
/// horizon colour at the light source (Night drive's amber light), then `mid`, then `outer`.
struct SkyPalette: Sendable {
    var core: Color
    var mid: Color
    var outer: Color

    init(core: Color, mid: Color, outer: Color) {
        self.core = core; self.mid = mid; self.outer = outer
    }

    init(_ backdrop: SetBackdrop) {
        let sky = backdrop.sky.isEmpty ? SetBackdrop.standard.sky : backdrop.sky
        func near(_ at: Double) -> Color {
            (sky.min { abs($0.at - at) < abs($1.at - at) } ?? sky[0]).color.swiftUI
        }
        let glow = backdrop == .nightDrive ? backdrop.glows.first?.color.swiftUI : nil
        core = glow ?? sky[sky.count - 1].color.swiftUI
        mid = near(0.88)
        outer = near(0.74)
    }

    static let dusk = SkyPalette(.dusk)
}

extension View {
    /// The Sky bloom at `time` seconds. `origin` defaults to the top centre; on a Dynamic Island
    /// iPhone pass y ≈ 30 pt so the light comes out of the Island.
    func proximityBloom(time: Double, origin: CGPoint? = nil, sky: SkyPalette = .dusk,
                        parameters p: ProximityBloomParameters = .standard,
                        isEnabled: Bool = true) -> some View {
        let active = isEnabled && time > 0 && time < BloomValues.duration
        let maxOffset = p.amplitude * 1.2 + 20
        return visualEffect { content, proxy in
            let o = origin ?? CGPoint(x: proxy.size.width / 2, y: 0)
            return content.layerEffect(
                ShaderLibrary.default.proximityBloomSky(
                    .float2(proxy.size), .float2(o), .float(time),
                    .float(p.amplitude), .float(p.frequency), .float(p.decay), .float(p.speed), .float(p.glow),
                    .color(sky.core), .color(sky.mid), .color(sky.outer)),
                maxSampleOffset: CGSize(width: maxOffset, height: maxOffset),
                isEnabled: active)
        }
    }
}

enum ProximityBloom {
    /// Build the shader once before the first bloom, or the first frames can stutter.
    static func precompile(size: CGSize, sky: SkyPalette = .dusk) async {
        let p = ProximityBloomParameters.standard
        _ = try? await ShaderLibrary.default.proximityBloomSky(
            .float2(size), .float2(CGPoint(x: size.width / 2, y: 0)), .float(0),
            .float(p.amplitude), .float(p.frequency), .float(p.decay), .float(p.speed), .float(p.glow),
            .color(sky.core), .color(sky.mid), .color(sky.outer)
        ).compile(as: .layerEffect)
    }
}

/// Reduce Motion stand-in: a sky-coloured light from the top that only fades (no movement).
struct ProximityBloomReducedGlow: View {
    var sky: SkyPalette = .dusk
    var opacity: Double

    var body: some View {
        RadialGradient(colors: [sky.core, sky.mid.opacity(0.6), .clear], center: .top, startRadius: 0, endRadius: 520)
            .blendMode(.plusLighter)
            .opacity(opacity)
            .allowsHitTesting(false)
    }
}
#endif
