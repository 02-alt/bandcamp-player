import XCTest
import CoreGraphics
import SwiftUI
@testable import CabinUI

final class CabinUITests: XCTestCase {
    func testAlbumPiecesFillTheLine() {
        let pieces = AlbumPieces.layout([60, 120, 180], current: 1, width: 300, mg: 0)
        XCTAssertEqual(pieces.count, 3)
        XCTAssertEqual(pieces[0].x, 0)
        // Two 2 pt gaps; the widths share what's left in proportion to song length.
        XCTAssertEqual(pieces.map(\.w).reduce(0, +), 296, accuracy: 0.001)
        XCTAssertEqual(pieces[2].x + pieces[2].w, 300, accuracy: 0.001)
    }

    func testMagnifiedPieceTakesSixtyPercent() {
        let pieces = AlbumPieces.layout([60, 120, 180], current: 0, width: 302, mg: 1)
        XCTAssertEqual(pieces[0].w, 298 * 0.6, accuracy: 0.001)
    }

    func testMonthNames() {
        XCTAssertEqual(Recap.monthName(13), "—")
        XCTAssertEqual(ReceiptMonth(year: 2026, month: 10).id, 202610)
    }

    func testRealListen() {
        let e = PlayEvent(albumID: nil, albumTitle: "A", artist: "B", trackTitle: "C", date: Date(), seconds: 20, duration: 30)
        XCTAssertTrue(e.isRealListen)
        XCTAssertFalse(PlayEvent(albumID: nil, albumTitle: "A", artist: "B", trackTitle: "C", date: Date(), seconds: 10, duration: 300).isRealListen)
    }

    func testGreyCoverHasNoWallTint() throws {
        let ctx = try XCTUnwrap(CGContext(data: nil, width: 8, height: 8, bitsPerComponent: 8, bytesPerRow: 32,
                                          space: CGColorSpaceCreateDeviceRGB(),
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        ctx.setFillColor(gray: 0.5, alpha: 1)
        ctx.fill(CGRect(x: 0, y: 0, width: 8, height: 8))
        let img = try XCTUnwrap(ctx.makeImage())
        XCTAssertNil(WallTint(cover: img))
        XCTAssertNil(AmbientColor.main(from: img))
    }

    // MARK: White mode's wall (ported from the Mac's WallTintTests)

    private func cover(_ base: (Double, Double, Double), detail: (Double, Double, Double)? = nil, share: Double = 0.2) throws -> CGImage {
        let n = 64
        let c = try XCTUnwrap(CGContext(data: nil, width: n, height: n, bitsPerComponent: 8, bytesPerRow: 0,
                                        space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        c.setFillColor(red: base.0, green: base.1, blue: base.2, alpha: 1)
        c.fill(CGRect(x: 0, y: 0, width: n, height: n))
        if let d = detail {
            c.setFillColor(red: d.0, green: d.1, blue: d.2, alpha: 1)
            c.fill(CGRect(x: 0, y: 0, width: Double(n), height: Double(n) * share))
        }
        return try XCTUnwrap(c.makeImage())
    }

    /// An olive sleeve with a red drawing reads as olive, not pale yellow or pink.
    func testOliveSleeveWithRedDrawingStaysOlive() throws {
        let t = try XCTUnwrap(WallTint(cover: cover((0.45, 0.45, 0.30), detail: (0.75, 0.12, 0.12))))
        let c = try XCTUnwrap(t.color.resolve(in: EnvironmentValues()))
        XCTAssertEqual(Double(c.red), 0.45, accuracy: 0.03)
        XCTAssertEqual(Double(c.green), 0.45, accuracy: 0.03)
        XCTAssertEqual(Double(c.blue), 0.30, accuracy: 0.03)
    }

    func testBlackAndWhiteCoverLeavesTheWallGrey() throws {
        XCTAssertNil(WallTint(cover: try cover((0.1, 0.1, 0.1), detail: (0.9, 0.9, 0.9), share: 0.5)))
        XCTAssertNil(CoverWash(cover: try cover((0.5, 0.5, 0.5))).wall)
    }

    func testVividCoversGetALighterWashThanDullOnes() throws {
        let vivid = try XCTUnwrap(WallTint(cover: cover((0.55, 0.2, 0.85))))
        let dull = try XCTUnwrap(WallTint(cover: cover((0.45, 0.45, 0.30))))
        XCTAssertLessThan(vivid.strength, dull.strength)
    }

    // MARK: Cover grid

    func testCoverGridTilesFillTheRow() {
        for width in [320.0, 600, 980, 1366] {
            let t = CoverGrid.tile(for: width)
            let used = CGFloat(t.count) * t.side + CGFloat(t.count - 1) * t.spacing
            XCTAssertLessThanOrEqual(used, width)
            XCTAssertGreaterThan(used, width - 1, "width \(width)")
        }
    }

    func testCoverGridGetsRoomierWithWidth() {
        XCTAssertLessThan(CoverGrid.metrics(for: 360).spacing, CoverGrid.metrics(for: 1000).spacing)
        XCTAssertGreaterThanOrEqual(CoverGrid.tile(for: 1000).count, 4)
    }
}
