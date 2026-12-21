import XCTest
import CoreGraphics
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
}
