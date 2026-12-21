import SwiftUI

/// Apple-Music-style ambient background: several copies of the cover at different scales,
/// each slowly spun/orbited, then heavily blurred and oversaturated — the fluid, morphing
/// wash Apple produces in a Metal shader, approximated natively. When `active` is false it
/// falls back to a single static blurred cover.
///
/// The cover is supplied as a builder so it can be instantiated for each layer; the same view
/// backs both the Now Playing screen and the album page.
struct AmbientBackdrop<Cover: View>: View {
    /// Whether to run the animated multi-copy effect (vs. the static single-cover fallback).
    var active: Bool
    /// The page color painted underneath and used for the legibility wash.
    var page: Color
    /// How strongly the page tints over the animated copies (higher = calmer, more readable).
    var wash: Double = 0.55
    @ViewBuilder var cover: () -> Cover
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        GeometryReader { geo in
            // Base tile ≈ 1.5× the longest edge so the largest rotated copy always covers the
            // frame (a square's diagonal is ~1.41× its side); orbit radii scale with it too.
            let base = max(geo.size.width, geo.size.height) * 1.5
            ZStack {
                page
                if active {
                    TimelineView(.animation(minimumInterval: 1.0 / 30.0)) { ctx in
                        let t = ctx.date.timeIntervalSinceReferenceDate
                        ZStack {
                            // Large copies spin in place; small copies also orbit — the Apple
                            // Music Web recipe (4 copies at ~125/80/50/25%).
                            copy(base, scale: 1.25, spin:  t * 6,  orbit: .zero)
                            copy(base, scale: 0.80, spin: -t * 5,  orbit: .zero)
                            copy(base, scale: 0.50, spin:  t * 8,  orbit: orbit(t, base: base, r: 0.12, speed: 0.15))
                            copy(base, scale: 0.25, spin: -t * 10, orbit: orbit(t, base: base, r: 0.18, speed: 0.22))
                        }
                        .blur(radius: 80)
                        .saturation(scheme == .light ? 1.4 : 1.6)
                        // In light mode, lift the copies toward white so dark artwork regions don't
                        // drag the wash into a muddy grey — Apple keeps its light background airy.
                        .brightness(scheme == .light ? 0.14 : 0)
                        .overlay(page.opacity(scheme == .light ? 0.80 : wash))
                    }
                } else {
                    // Static fallback: a single blurred cover.
                    cover()
                        .scaledToFill()
                        .frame(width: geo.size.width, height: geo.size.height)
                        .blur(radius: 80)
                        .opacity(0.35)
                        .overlay(page.opacity(0.78))
                }
            }
            .frame(width: geo.size.width, height: geo.size.height)
        }
    }

    /// One blurred, oversaturated cover copy in the ambient stack, sized off `base`.
    @ViewBuilder private func copy(_ base: Double, scale: Double, spin: Double, orbit: CGSize) -> some View {
        let side = base * scale
        cover()
            .scaledToFill()
            .frame(width: side, height: side)
            .clipped()
            .rotationEffect(.degrees(spin))
            .offset(orbit)
    }

    /// A slow circular orbit path; radius `r` is a fraction of `base`.
    private func orbit(_ t: TimeInterval, base: Double, r: Double, speed: Double) -> CGSize {
        let radius = base * r
        return CGSize(width: sin(t * speed) * radius, height: cos(t * speed) * radius)
    }
}
