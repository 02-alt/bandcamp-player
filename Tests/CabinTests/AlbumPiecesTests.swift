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

    /// Unmagnified, a press maps through the pieces at rest: the playing song seeks, others play.
    func testHitAtRest() {
        let p = AlbumPieces.layout(lengths, current: 2, width: 200, mg: 0)
        let cur = p[2]
        XCTAssertEqual(seek(AlbumPieces.hit(cur.x + cur.w * 0.25, pieces: p, current: 2, slack: 1)) ?? -1, 0.25, accuracy: 0.0001)
        XCTAssertEqual(AlbumPieces.hit(p[0].x + p[0].w / 2, pieces: p, current: 2, slack: 1), .play(0))
        XCTAssertEqual(AlbumPieces.hit(p[3].x + p[3].w / 2, pieces: p, current: 2, slack: 1), .play(3))
        XCTAssertEqual(AlbumPieces.hit(-5, pieces: p, current: 2, slack: 1), .none)
    }

    /// Magnified, the whole widened song seeks — including where the next song sits at rest
    /// (the bug: those clicks used to play another song) — and its ends get 8 pt of slack.
    func testHitWhileMagnified() {
        let rest = AlbumPieces.layout(lengths, current: 2, width: 200, mg: 0)
        let wide = AlbumPieces.layout(lengths, current: 2, width: 200, mg: 1)
        let cur = wide[2]
        let underNext = rest[3].x + 4                 // the next song at rest, inside the widened one
        XCTAssertTrue(underNext < cur.x + cur.w)
        guard case .seek(let f) = AlbumPieces.hit(underNext, pieces: wide, current: 2, slack: 8) else {
            return XCTFail("a press inside the widened song must seek")
        }
        XCTAssertEqual(f, Double((underNext - cur.x) / cur.w), accuracy: 0.0001)
        XCTAssertEqual(AlbumPieces.hit(cur.x - 6, pieces: wide, current: 2, slack: 8), .seek(0))
        XCTAssertEqual(AlbumPieces.hit(cur.x + cur.w + 6, pieces: wide, current: 2, slack: 8), .seek(1))
        // Clearly on another song still plays it.
        XCTAssertEqual(AlbumPieces.hit(wide[0].x + wide[0].w / 2, pieces: wide, current: 2, slack: 8), .play(0))
        XCTAssertEqual(AlbumPieces.hit(wide[3].x + wide[3].w - 1, pieces: wide, current: 2, slack: 8), .play(3))
    }

    /// Mid-spring, the line drawn is the layout at the in-between `mg`: a press there maps to it.
    func testHitMidSpring() {
        let mid = AlbumPieces.layout(lengths, current: 2, width: 200, mg: 0.5)
        let cur = mid[2]
        XCTAssertEqual(seek(AlbumPieces.hit(cur.x + cur.w / 2, pieces: mid, current: 2, slack: 4.5)) ?? -1, 0.5, accuracy: 0.0001)
    }

    /// What hover lights is exactly what a click plays — at rest, widened and mid-spring, at
    /// every point along the line (gaps and the playing song's slack included).
    func testHoverTargetMatchesClick() {
        for (mg, slack) in [(0, 1), (0.4, 3.8), (1, 8)] as [(CGFloat, CGFloat)] {
            let p = AlbumPieces.layout(lengths, current: 2, width: 200, mg: mg)
            for x in stride(from: -4 as CGFloat, through: 204, by: 0.25) {
                let target = AlbumPieces.target(x, pieces: p, current: 2, slack: slack)
                switch AlbumPieces.hit(x, pieces: p, current: 2, slack: slack) {
                case .play(let i): XCTAssertEqual(target, i, "x=\(x) mg=\(mg)")
                case .seek: XCTAssertEqual(target, 2, "x=\(x) mg=\(mg)")
                case .none: XCTAssertNil(target, "x=\(x) mg=\(mg)")
                }
            }
        }
        // A song's own middle lights that song, never a neighbour.
        let rest = AlbumPieces.layout(lengths, current: 2, width: 200, mg: 0)
        for i in [0, 1, 3] { XCTAssertEqual(AlbumPieces.target(rest[i].x + rest[i].w / 2, pieces: rest, current: 2, slack: 1), i) }
    }

    private func seek(_ h: AlbumHit) -> Double? { if case .seek(let f) = h { return f }; return nil }
}
