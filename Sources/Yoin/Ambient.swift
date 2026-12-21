import SwiftUI
import CoreGraphics
#if canImport(UIKit)
import UIKit
#endif

/// Carries an (immutable) `CGImage` across an actor boundary so colour extraction can run off
/// the main thread. `CGImage` is immutable and safe to read concurrently.
struct CGImageBox: @unchecked Sendable { let image: CGImage; init(_ i: CGImage) { image = i } }

/// Pulls a small palette out of cover art (iOS port of the macOS `AmbientColor`). Used to tint
/// the bespoke per-album backgrounds (e.g. the liquid-chrome skin) to the cover's own colours.
enum AmbientColor {
    /// A small palette of the cover's most representative colours (darkest → brightest).
    /// Downscales the art to 24×24 and picks vivid, hue-distinct swatches.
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
            #if canImport(UIKit)
            let col = UIColor(red: CGFloat(buf[i]) / 255, green: CGFloat(buf[i+1]) / 255,
                              blue: CGFloat(buf[i+2]) / 255, alpha: 1)
            var h: CGFloat = 0, s: CGFloat = 0, v: CGFloat = 0, a: CGFloat = 0
            col.getHue(&h, saturation: &s, brightness: &v, alpha: &a)
            swatches.append(Swatch(h: h, s: s, v: v))
            #endif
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
                return (Color(hue: Double(sw.h), saturation: Double(s), brightness: Double(v)), v)
            }
            .sorted { $0.1 < $1.1 }
            .map(\.0)
    }
}
