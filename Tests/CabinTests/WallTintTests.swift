import XCTest
import AppKit
import SwiftUI
@testable import Cabin

final class WallTintTests: XCTestCase {
    /// A 64×64 cover filled with `base`, with an optional block of `detail` covering `share` of it.
    private func cover(_ base: (Double, Double, Double), detail: (Double, Double, Double)? = nil, share: Double = 0.2) -> CGImage {
        let n = 64
        let c = CGContext(data: nil, width: n, height: n, bitsPerComponent: 8, bytesPerRow: 0,
                          space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        c.setFillColor(red: base.0, green: base.1, blue: base.2, alpha: 1)
        c.fill(CGRect(x: 0, y: 0, width: n, height: n))
        if let d = detail {
            c.setFillColor(red: d.0, green: d.1, blue: d.2, alpha: 1)
            c.fill(CGRect(x: 0, y: 0, width: Double(n), height: Double(n) * share))
        }
        return c.makeImage()!
    }

    private func rgb(_ c: Color) -> (Double, Double, Double) {
        let n = NSColor(c).usingColorSpace(.sRGB)!
        return (n.redComponent, n.greenComponent, n.blueComponent)
    }

    /// The Silver Mt. Zion case: an olive sleeve with a red drawing reads as olive — dark and muted,
    /// not the pale yellow or pink the old hue-only blend gave.
    func testOliveSleeveWithRedDrawingStaysOlive() throws {
        let t = try XCTUnwrap(WallTint(cover: cover((0.45, 0.45, 0.30), detail: (0.75, 0.12, 0.12))))
        let (r, g, b) = rgb(t.color)
        XCTAssertEqual(r, 0.45, accuracy: 0.03)
        XCTAssertEqual(g, 0.45, accuracy: 0.03)
        XCTAssertEqual(b, 0.30, accuracy: 0.03)
    }

    func testBlackAndWhiteCoverLeavesTheWallGrey() {
        XCTAssertNil(WallTint(cover: cover((0.1, 0.1, 0.1), detail: (0.9, 0.9, 0.9), share: 0.5)))
    }

    func testVividCoversGetALighterWashThanDullOnes() throws {
        let vivid = try XCTUnwrap(WallTint(cover: cover((0.55, 0.2, 0.85))))
        let dull = try XCTUnwrap(WallTint(cover: cover((0.45, 0.45, 0.30))))
        XCTAssertLessThan(vivid.strength, dull.strength)
    }
}
