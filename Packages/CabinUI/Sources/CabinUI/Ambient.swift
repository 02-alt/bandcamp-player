import SwiftUI
import CoreImage
#if os(macOS)
import AppKit
#else
import UIKit
#endif

/// Carries an (immutable) `CGImage` across an actor boundary so colour extraction can run off
/// the main thread. `CGImage` is immutable and safe to read concurrently.
public struct CGImageBox: @unchecked Sendable {
    public let image: CGImage
    public init(_ i: CGImage) { image = i }
}

/// Pulls representative colours out of cover art: one muted ambient tint for the background glow,
/// the cover's main colour for white mode's wall, and a small palette for the bespoke skins.
public enum AmbientColor {
    // One reused GPU context — extraction only runs on track changes, but building a
    // CIContext per call is wasteful.
    private static let ctx = CIContext(options: [.workingColorSpace: NSNull()])

    /// A single representative colour, kept muted/legible so it reads as a soft wash behind the
    /// glass rather than a loud fill.
    public static func extract(from cg: CGImage) -> Color? {
        let ci = CIImage(cgImage: cg)
        let extent = ci.extent
        guard extent.width > 0, extent.height > 0 else { return nil }

        guard let avg = CIFilter(name: "CIAreaAverage", parameters: [
            kCIInputImageKey: ci,
            kCIInputExtentKey: CIVector(cgRect: extent)
        ])?.outputImage else { return nil }

        var px = [UInt8](repeating: 0, count: 4)
        ctx.render(avg, toBitmap: &px, rowBytes: 4,
                   bounds: CGRect(x: 0, y: 0, width: 1, height: 1),
                   format: .RGBA8, colorSpace: nil)

        let (r, g, b) = legible(Double(px[0]) / 255, Double(px[1]) / 255, Double(px[2]) / 255)
        return Color(.sRGB, red: r, green: g, blue: b, opacity: 1)
    }

    /// The colour a cover *is*: the hue covering most of it, as it looks there (an olive sleeve with a
    /// red drawing is olive, not yellow or pink), and how colourful that is. Nil for black-and-white.
    public static func main(from cg: CGImage) -> (color: Color, chroma: Double)? {
        let n = 32
        var buf = [UInt8](repeating: 0, count: n * n * 4)
        guard let srgb = CGColorSpace(name: CGColorSpace.sRGB),
              let c = CGContext(data: &buf, width: n, height: n, bitsPerComponent: 8, bytesPerRow: n * 4,
                                space: srgb, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        c.interpolationQuality = .medium
        c.draw(cg, in: CGRect(x: 0, y: 0, width: n, height: n))
        let bins = 24
        var area = [Double](repeating: 0, count: bins)   // mostly area; a vivid detail only counts a little more
        var weight = [Double](repeating: 0, count: bins)
        var sum = [(r: Double, g: Double, b: Double)](repeating: (0, 0, 0), count: bins)
        for i in stride(from: 0, to: buf.count, by: 4) {
            let r = Double(buf[i]) / 255, g = Double(buf[i + 1]) / 255, b = Double(buf[i + 2]) / 255
            let hi = max(r, g, b), chroma = hi - min(r, g, b)
            guard chroma > 0.08 else { continue }
            let h = hi == r ? ((g - b) / chroma + 6).truncatingRemainder(dividingBy: 6) : hi == g ? (b - r) / chroma + 2 : (r - g) / chroma + 4
            let bin = min(bins - 1, Int(h / 6 * Double(bins)))
            area[bin] += pow(chroma, 0.4)
            weight[bin] += chroma
            sum[bin].r += r * chroma; sum[bin].g += g * chroma; sum[bin].b += b * chroma
        }
        func near(_ i: Int) -> [Int] { [(i + bins - 1) % bins, i, (i + 1) % bins] }
        guard let best = (0..<bins).max(by: { a, b in near(a).reduce(0) { $0 + area[$1] } < near(b).reduce(0) { $0 + area[$1] } })
        else { return nil }
        let total = near(best).reduce(0) { $0 + weight[$1] }
        guard total / Double(n * n) > 0.012 else { return nil }
        let (r, g, b) = near(best).reduce((0.0, 0.0, 0.0)) { ($0.0 + sum[$1].r, $0.1 + sum[$1].g, $0.2 + sum[$1].b) }
        let c3 = (r / total, g / total, b / total)
        return (Color(.sRGB, red: c3.0, green: c3.1, blue: c3.2, opacity: 1), max(c3.0, c3.1, c3.2) - min(c3.0, c3.1, c3.2))
    }

    /// A small palette of the cover's most representative colours (darkest → brightest), for the
    /// bespoke per-album backgrounds. Downscales the art and picks vivid, hue-distinct swatches.
    public static func palette(from cg: CGImage, count: Int = 3) -> [Color] {
        let n = 24
        var buf = [UInt8](repeating: 0, count: n * n * 4)
        let cs = CGColorSpaceCreateDeviceRGB()
        guard let c = CGContext(data: &buf, width: n, height: n, bitsPerComponent: 8,
                                bytesPerRow: n * 4, space: cs,
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return [] }
        c.draw(cg, in: CGRect(x: 0, y: 0, width: n, height: n))

        struct Swatch { let h, s, v: CGFloat }
        var swatches: [Swatch] = []
        for i in stride(from: 0, to: buf.count, by: 4) {
            guard let hsv = hsv(CGFloat(buf[i]) / 255, CGFloat(buf[i+1]) / 255, CGFloat(buf[i+2]) / 255)
            else { continue }
            swatches.append(Swatch(h: hsv.h, s: hsv.s, v: hsv.v))
        }
        // Prefer vivid pixels (saturation × brightness); dedupe by hue so the ramp has variety.
        let ranked = swatches.sorted { ($0.s * $0.v) > ($1.s * $1.v) }
        var picked: [Swatch] = []
        for sw in ranked {
            if picked.allSatisfy({ abs($0.h - sw.h) > 0.06 || abs($0.v - sw.v) > 0.2 }) {
                picked.append(sw)
            }
            if picked.count >= count { break }
        }
        if picked.isEmpty { return [] }
        // Boost so muted covers still read; order darkest → brightest for the ramp.
        return picked
            .map { sw -> (Color, CGFloat) in
                let s = min(1, max(0.45, sw.s * 1.4))
                let v = min(0.9, max(0.35, sw.v * 1.1))
                guard let rgb = rgb(h: sw.h, s: s, v: v) else {
                    return (Color(hue: Double(sw.h), saturation: Double(s), brightness: Double(v)), v)
                }
                return (Color(.sRGB, red: rgb.r, green: rgb.g, blue: rgb.b, opacity: 1), v)
            }
            .sorted { $0.1 < $1.1 }
            .map(\.0)
    }

    /// Boost the saturation and pin the brightness into a mid band so even a near-black
    /// or near-white cover produces a colour that shows on the (usually dark) background.
    private static func legible(_ r: Double, _ g: Double, _ b: Double) -> (Double, Double, Double) {
        guard let c = hsv(CGFloat(r), CGFloat(g), CGFloat(b)) else { return (r, g, b) }
        let s = min(1, max(0.4, c.s * 1.35))
        let v = min(0.72, max(0.5, c.v))
        guard let out = rgb(h: c.h, s: s, v: v) else { return (r, g, b) }
        return (out.r, out.g, out.b)
    }

    // MARK: Platform colour conversions

    /// Hue/saturation/brightness of an sRGB colour, read in device RGB (as the Mac app always has).
    private static func hsv(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat) -> (h: CGFloat, s: CGFloat, v: CGFloat)? {
        var h: CGFloat = 0, s: CGFloat = 0, v: CGFloat = 0, a: CGFloat = 0
        #if os(macOS)
        guard let col = NSColor(srgbRed: r, green: g, blue: b, alpha: 1).usingColorSpace(.deviceRGB) else { return nil }
        col.getHue(&h, saturation: &s, brightness: &v, alpha: &a)
        #else
        UIColor(red: r, green: g, blue: b, alpha: 1).getHue(&h, saturation: &s, brightness: &v, alpha: &a)
        #endif
        return (h, s, v)
    }

    /// RGB components of an HSB colour.
    private static func rgb(h: CGFloat, s: CGFloat, v: CGFloat) -> (r: Double, g: Double, b: Double)? {
        #if os(macOS)
        guard let ns = NSColor(hue: h, saturation: s, brightness: v, alpha: 1).usingColorSpace(.deviceRGB) else { return nil }
        return (Double(ns.redComponent), Double(ns.greenComponent), Double(ns.blueComponent))
        #else
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        guard UIColor(hue: h, saturation: s, brightness: v, alpha: 1).getRed(&r, green: &g, blue: &b, alpha: &a) else { return nil }
        return (Double(r), Double(g), Double(b))
        #endif
    }
}

/// White mode's page: a soft grey wall, brightest at the top, washed with the playing cover's main
/// colour (`WallTint`): the colour covering most of the sleeve, as it looks there. Olive stays
/// olive; the old hue-only blend lightened it to yellow and turned a red detail pink. A black-and-white
/// cover has no main colour, so the wall stays grey.
public struct LitWall: View {
    let tint: WallTint?
    public init(tint: WallTint?) { self.tint = tint }
    public var body: some View {
        ZStack {
            LinearGradient(colors: [Color(white: 0.955), Color(white: 0.925), Color(white: 0.895)], startPoint: .top, endPoint: .bottom)
            if let tint {
                LinearGradient(colors: [tint.color.opacity(tint.strength * 0.45), tint.color.opacity(tint.strength)],
                               startPoint: .top, endPoint: .bottom)
            }
        }
        .allowsHitTesting(false)
    }
}

/// The cover colour white mode paints its wall with, and how strongly: dull colours get more, vivid
/// ones less, so every album reads about as present.
public struct WallTint: Sendable, Equatable {
    public let color: Color
    public let strength: Double

    public init(color: Color, strength: Double) { self.color = color; self.strength = strength }

    public init?(cover cg: CGImage) {
        guard let m = AmbientColor.main(from: cg) else { return nil }
        color = m.color
        strength = min(0.36, max(0.17, 0.11 / max(0.01, m.chroma)))
    }
}

/// Everything the ambient background takes from one cover, extracted together off the main thread:
/// the muted glow colour (dark mode), the main colour for white mode's wall, and the small palette
/// the bespoke album skins tint with.
public struct CoverWash: Sendable, Equatable {
    public var glow: Color?
    public var wall: WallTint?
    public var skin: [Color]

    public init(glow: Color?, wall: WallTint?, skin: [Color] = []) {
        self.glow = glow; self.wall = wall; self.skin = skin
    }

    /// Reads a cover. Pure pixel work: call it off the main actor.
    public init(cover cg: CGImage) {
        glow = AmbientColor.extract(from: cg)
        wall = WallTint(cover: cg)
        skin = AmbientColor.palette(from: cg)
    }

    /// `init(cover:)` on a background task.
    public static func read(_ cg: CGImage) async -> CoverWash {
        let box = CGImageBox(cg)
        return await Task.detached(priority: .userInitiated) { CoverWash(cover: box.image) }.value
    }
}

/// The ONE ambient background every screen sits on, so the same album looks the same everywhere:
/// an album's bespoke skin when it has one; else, in white mode, the grey wall washed with the
/// cover's main colour (`LitWall`); else, in dark mode, the near-black page with two cover-coloured
/// glows, a faint blurred copy of the cover for texture and a dark veil over it all. With no cover
/// (nothing playing) it is the plain wall or the page with two neutral glows.
///
/// The app supplies the cover view (its own artwork loader) and the skin (its own album themes).
public struct AmbientBackground<Cover: View, Skin: View>: View {
    let palette: Palette
    let wash: CoverWash?
    /// False on screens that want one flat page (the Recap): no tint, glows or skin.
    let themed: Bool
    /// Whether `skin` should replace the background (the album has a bespoke one).
    let showsSkin: Bool
    @ViewBuilder var cover: () -> Cover
    @ViewBuilder var skin: () -> Skin

    public init(palette: Palette, wash: CoverWash?, themed: Bool = true, showsSkin: Bool = false,
                @ViewBuilder cover: @escaping () -> Cover, @ViewBuilder skin: @escaping () -> Skin) {
        self.palette = palette; self.wash = wash; self.themed = themed; self.showsSkin = showsSkin
        self.cover = cover; self.skin = skin
    }

    public var body: some View {
        let p = palette
        let glow = themed ? wash?.glow : nil
        Group {
            if themed && showsSkin {
                ZStack {
                    skin()
                    p.page.opacity(0.22)   // the same light scrim on every screen
                }
            } else if p.scheme == .light {
                LitWall(tint: themed ? wash?.wall : nil)
            } else {
                ZStack {
                    p.page
                    if themed {
                        // Glows as overlays on a flexible Color.clear so their fixed sizes never drive
                        // the container's minimum size.
                        Color.clear
                            .overlay {
                                Circle().fill(glow?.opacity(0.50) ?? p.blob1).frame(width: 720, height: 720)
                                    .blur(radius: 140).offset(x: -180, y: -220)
                            }
                            .overlay {
                                Circle().fill(glow?.opacity(0.34) ?? p.blob2).frame(width: 640, height: 640)
                                    .blur(radius: 140).offset(x: 220, y: 260)
                            }
                        if glow != nil {
                            GeometryReader { g in
                                let side = max(g.size.width, g.size.height)
                                cover()
                                    .frame(width: side, height: side)
                                    .position(x: g.size.width / 2, y: g.size.height / 2)
                                    .blur(radius: 130)
                                    .opacity(0.22)
                            }
                        }
                        Color.black.opacity(0.42)
                    }
                }
                .clipped()
            }
        }
        .ignoresSafeArea()
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

extension AmbientBackground where Skin == EmptyView {
    public init(palette: Palette, wash: CoverWash?, themed: Bool = true, @ViewBuilder cover: @escaping () -> Cover) {
        self.init(palette: palette, wash: wash, themed: themed, showsSkin: false, cover: cover, skin: { EmptyView() })
    }
}
