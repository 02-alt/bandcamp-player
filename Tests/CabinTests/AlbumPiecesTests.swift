import XCTest
@testable import Cabin

final class AlbumPiecesTests: XCTestCase {
    private let lengths: [CGFloat] = [200, 100, 300, 400]

    /// Pieces fill the line exactly: widths plus the 2 pt gaps add up to the line's width.
    func testPiecesFillTheLine() {
        for mg in [0.0, 0.5, 1.0] as [CGFloat] {
            let p = AlbumPieces.layout(lengths, current: 2, width: 200, mg: mg)
            XCTAssertEqual(p.last!.x + p.last!.w, 200, accuracy: 0.001)
            for i in 1..<p.count { XCTAssertEqual(p[i].x, p[i - 1].x + p[i - 1].w + 2, accuracy: 0.001) }
        }
    }

    /// At rest each piece is as long as its song; magnified, the playing one takes 60 %.
    func testWidthsFollowLengthsThenMagnify() {
        let avail: CGFloat = 200 - 2 * 3
        let rest = AlbumPieces.layout(lengths, current: 2, width: 200, mg: 0)
        XCTAssertEqual(rest[3].w / rest[1].w, 4, accuracy: 0.001)
        let wide = AlbumPieces.layout(lengths, current: 2, width: 200, mg: 1)
        XCTAssertEqual(wide[2].w, avail * 0.6, accuracy: 0.001)
        XCTAssertEqual(wide[3].w / wide[1].w, 4, accuracy: 0.001)   // the others keep their proportions
    }

    /// A single song spans the whole line.
    func testSingleSong() {
        let p = AlbumPieces.layout([180], current: 0, width: 150, mg: 1)
        XCTAssertEqual(p[0].x, 0); XCTAssertEqual(p[0].w, 150, accuracy: 0.001)
    }
}
