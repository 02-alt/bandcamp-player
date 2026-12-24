import SwiftUI
import AppKit
import CoreImage
import CabinCore

/// Pulls a single representative colour out of cover art, used to tint the app's
/// ambient background glow to whatever's playing. Kept deliberately muted/legible so
/// it reads as a soft wash behind the glass rather than a loud fill.
/// Carries an (immutable) `CGImage` across an actor boundary so colour extraction can run off
/// the main thread. `CGImage` is immutable and safe to read concurrently.
struct CGImageBox: @unchecked Sendable { let image: CGImage; init(_ i: CGImage) { image = i } }

enum AmbientColor {
    // One reused GPU context — extraction only runs on track changes, but building a
    // CIContext per call is wasteful.
    private static let ctx = CIContext(options: [.workingColorSpace: NSNull()])

    static func extract(from cg: CGImage) -> Color? {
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
    static func main(from cg: CGImage) -> (color: Color, chroma: Double)? {
        let n = 32
        var buf = [UInt8](repeating: 0, count: n * n * 4)
        guard let c = CGContext(data: &buf, width: n, height: n, bitsPerComponent: 8, bytesPerRow: n * 4,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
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
        let best = (0..<bins).max { a, b in near(a).reduce(0) { $0 + area[$1] } < near(b).reduce(0) { $0 + area[$1] } }!
        let total = near(best).reduce(0) { $0 + weight[$1] }
        guard total / Double(n * n) > 0.012 else { return nil }
        let (r, g, b) = near(best).reduce((0.0, 0.0, 0.0)) { ($0.0 + sum[$1].r, $0.1 + sum[$1].g, $0.2 + sum[$1].b) }
        let c3 = (r / total, g / total, b / total)
        return (Color(.sRGB, red: c3.0, green: c3.1, blue: c3.2, opacity: 1), max(c3.0, c3.1, c3.2) - min(c3.0, c3.1, c3.2))
    }

    /// A small palette of the cover's most representative colours (darkest → brightest), for the
    /// bespoke grain-gradient background. Downscales the art and picks vivid, hue-distinct swatches.
    static func palette(from cg: CGImage, count: Int = 3) -> [Color] {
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
            guard let col = NSColor(srgbRed: CGFloat(buf[i]) / 255, green: CGFloat(buf[i+1]) / 255,
                                    blue: CGFloat(buf[i+2]) / 255, alpha: 1).usingColorSpace(.deviceRGB)
            else { continue }
            var h: CGFloat = 0, s: CGFloat = 0, v: CGFloat = 0, a: CGFloat = 0
            col.getHue(&h, saturation: &s, brightness: &v, alpha: &a)
            swatches.append(Swatch(h: h, s: s, v: v))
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
                guard let ns = NSColor(hue: sw.h, saturation: s, brightness: v, alpha: 1).usingColorSpace(.deviceRGB) else {
                    return (Color(hue: Double(sw.h), saturation: Double(s), brightness: Double(v)), v)
                }
                return (Color(.sRGB, red: Double(ns.redComponent), green: Double(ns.greenComponent),
                              blue: Double(ns.blueComponent), opacity: 1), v)
            }
            .sorted { $0.1 < $1.1 }
            .map(\.0)
    }

    /// Boost the saturation and pin the brightness into a mid band so even a near-black
    /// or near-white cover produces a colour that shows on the (usually dark) background.
    private static func legible(_ r: Double, _ g: Double, _ b: Double) -> (Double, Double, Double) {
        guard let c = NSColor(srgbRed: r, green: g, blue: b, alpha: 1).usingColorSpace(.deviceRGB) else {
            return (r, g, b)
        }
        var h: CGFloat = 0, s: CGFloat = 0, v: CGFloat = 0, a: CGFloat = 0
        c.getHue(&h, saturation: &s, brightness: &v, alpha: &a)
        s = min(1, max(0.4, s * 1.35))
        v = min(0.72, max(0.5, v))
        guard let out = NSColor(hue: h, saturation: s, brightness: v, alpha: 1).usingColorSpace(.deviceRGB) else {
            return (r, g, b)
        }
        return (Double(out.redComponent), Double(out.greenComponent), Double(out.blueComponent))
    }
}

/// The ONE ambient background, shared by the main window and Now Playing so they
/// always match: the playing album's bespoke skin when it has one, else the page with the
/// cover-tinted glow (two soft blobs + a faint wash), else neutral blobs. Each screen used to
/// build its own (different glow strengths, a blurred-cover layer, different skin scrims), so
/// the same album looked different on every screen.
struct AmbientBackground: View {
    @EnvironmentObject var state: AppState
    @AppStorage("ambientTheming") private var ambientTheming = true
    /// The album whose skin / colour drives the background (the now-playing one).
    var album: Album?
    var palette: Palette
    /// False on screens that want one flat page (the Recap): no tint, blobs or skin.
    var themed: Bool = true
    /// The glow colour; defaults to the now-playing cover's. First Listen passes its own album's
    /// (same extraction), since its album may not be the one playing yet.
    var tint: Color? = nil

    var body: some View {
        let p = palette
        let on = ambientTheming && themed
        let ambient = on ? (tint ?? state.ambient) : nil
        if on && AlbumTheme.hasBackground(album) {
            ZStack {
                AlbumTheme.background(for: album, colors: state.ambientPalette)
                p.page.opacity(0.22)   // the same light scrim on every screen
            }
            .ignoresSafeArea()
        } else if p.scheme == .light, themed {
            LitWall(tint: ambient == nil ? nil : state.wallTint).ignoresSafeArea()
        } else {
            // The "deep" look (from the original fullscreen cover mode): near-black page, two cover-coloured
            // glows, a faint blurred copy of the cover for texture, then a dark veil over it all —
            // the colour reads as a soft glow in the middle with darker, vignetted edges.
            ZStack {
                p.page
                // Glows as overlays on a flexible Color.clear so their fixed sizes never drive the
                // container's minimum size (which center-clipped the header at small heights).
                if themed {
                    Color.clear
                        .overlay {
                            Circle().fill(ambient?.opacity(0.50) ?? p.blob1).frame(width: 720, height: 720)
                                .blur(radius: 140).offset(x: -180, y: -220)
                        }
                        .overlay {
                            Circle().fill(ambient?.opacity(0.34) ?? p.blob2).frame(width: 640, height: 640)
                                .blur(radius: 140).offset(x: 220, y: 260)
                        }
                }
                if ambient != nil, let album {
                    GeometryReader { g in
                        let side = max(g.size.width, g.size.height)
                        AlbumArt(album: album, corner: 0)
                            .frame(width: side, height: side)
                            .position(x: g.size.width / 2, y: g.size.height / 2)
                            .blur(radius: 130)
                            .opacity(0.22)
                    }
                    .allowsHitTesting(false)
                }
                if themed { Color.black.opacity(0.42) }
            }
            .ignoresSafeArea()
        }
    }
}

/// White mode's page: a soft grey wall, brightest at the top, washed with the playing cover's main
/// colour (`AppState.wallTint`): the colour covering most of the sleeve, as it looks there. Olive stays
/// olive; the old hue-only blend lightened it to yellow and turned a red detail pink. A black-and-white
/// cover has no main colour, so the wall stays grey.
private struct LitWall: View {
    let tint: WallTint?
    var body: some View {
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
struct WallTint {
    let color: Color
    let strength: Double

    init?(cover cg: CGImage) {
        guard let m = AmbientColor.main(from: cg) else { return nil }
        color = m.color
        strength = min(0.36, max(0.17, 0.11 / max(0.01, m.chroma)))
    }
}
