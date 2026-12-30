import XCTest
@testable import Cabin

/// The long-album line (more than 25 songs): Dock magnification and the model's pointer logic.
final class DockLineTests: XCTestCase {
    private let width: CGFloat = 193
    /// 64 songs of 70…290 s, the playing one 4th.
    private let lengths: [CGFloat] = (0..<64).map { CGFloat(70 + ($0 * 37) % 221) }

    /// Slots tile the line with no holes, whatever the magnification or lock.
    func testSlotsTileTheLine() {
        for (hov, lock) in [(0.0, 0.0), (1.0, 0.0), (1.0, 1.0), (0.4, 0.7)] as [(CGFloat, CGFloat)] {
            let p = DockLine.pieces(lengths, current: 3, width: width, fx: 120, ax: 100, hov: hov, lock: lock)
            XCTAssertEqual(p.first!.X0, 0, accuracy: 0.001)
            XCTAssertEqual(p.last!.X1, width, accuracy: 0.001)
            for i in 1..<p.count { XCTAssertEqual(p[i].X0, p[i - 1].X1, accuracy: 0.001) }
        }
    }

    /// Magnified, the song under the pointer is about 20 pt (from ~3 pt); the focus stays pinned.
    func testMagnifiesAroundThePointer() {
        let fx: CGFloat = 120
        let flat = DockLine.pieces(lengths, current: 3, width: width, fx: fx, ax: fx, hov: 0, lock: 0)
        let mag = DockLine.pieces(lengths, current: 3, width: width, fx: fx, ax: fx, hov: 1, lock: 0)
        let i = flat.firstIndex { fx >= $0.X0 && fx <= $0.X1 }!
        XCTAssertLessThan(flat[i].X1 - flat[i].X0, 5)
        XCTAssertGreaterThan(mag[i].X1 - mag[i].X0, 14)
        XCTAssertLessThan(mag[i].X1 - mag[i].X0, 26)
        XCTAssertTrue(fx >= mag[i].X0 && fx <= mag[i].X1, "the song under the pointer stays under it")
    }

    /// Locked, the playing song holds about 58 % of the line.
    func testLockHoldsThePlayingSongWide() {
        let fx = DockLine.baseSpan(lengths, 3, width: width).mid
        let p = DockLine.pieces(lengths, current: 3, width: width, fx: fx, ax: 40, hov: 1, lock: 1)
        XCTAssertEqual((p[3].X1 - p[3].X0) / width, 0.58, accuracy: 0.05)
    }

    @MainActor private func model() -> DockLineModel {
        let m = DockLineModel()
        m.sync(.init(lengths: lengths, current: 3, width: width, labelW: 40, reduceMotion: true))
        return m
    }

    /// At rest the line is the playing song alone; pointing grows it with the playing song held
    /// under the pointer at the same point of the song, so a click seeks where it did at rest.
    @MainActor func testFirstTouchHoldsThePlayingSongUnderThePointer() {
        let m = model()
        let rest = m.layout(lengths, current: 3, width: width, labelW: 40)
        XCTAssertEqual(rest.pieces[3].w, width - 40)
        XCTAssertEqual(rest.label, 1)
        for x in [10, 76, 140] as [CGFloat] {
            m.leave()
            m.pointer(x)
            XCTAssertTrue(m.locked)
            let lay = m.layout(lengths, current: 3, width: width, labelW: 40)
            XCTAssertEqual(lay.label, 0, accuracy: 0.001)
            let seek = m.seekPoint(lay, current: 3)!
            XCTAssertEqual(seek.fraction, x / (width - 40), accuracy: 0.01)
            XCTAssertEqual(m.press(at: x), .seek(0))
            m.endDrag(at: x, inside: true)
        }
    }

    /// Off the playing song, the lock lets go; what's named is what a click plays.
    @MainActor func testOtherSongsArePlayedByWhatsUnderThePointer() {
        let m = model()
        m.pointer(60)
        m.pointer(185)
        XCTAssertFalse(m.locked)
        let i = m.hover!
        XCTAssertGreaterThan(i, 3)
        XCTAssertEqual(m.target(at: 185), i)
        XCTAssertEqual(m.press(at: 185), .play(i))
        m.endDrag(at: 400, inside: false)
        XCTAssertNil(m.hover)
        XCTAssertEqual(m.layout(lengths, current: 3, width: width, labelW: 40).label, 1)
    }

    /// Coming in over the "4 of 64" label magnifies the album there; it doesn't hold the song.
    @MainActor func testEnteringOverTheLabelMagnifiesThere() {
        let m = model()
        m.pointer(width - 1)
        XCTAssertFalse(m.locked)
        let mid = DockLine.baseSpan(lengths, 20, width: width).mid
        m.pointer(mid)
        XCTAssertEqual(m.hover, 20)
        let p = m.layout(lengths, current: 3, width: width, labelW: 40).pieces[20]
        XCTAssertGreaterThan(p.X1 - p.X0, 12)
    }

    /// With springs (not Reduce Motion): after letting go of the playing song, a fast pointer
    /// lands on the song it points at, not back on the playing one.
    @MainActor func testFastPointerAfterTheHoldLetsGo() {
        let m = DockLineModel()
        m.sync(.init(lengths: lengths, current: 3, width: width, labelW: 40, reduceMotion: false))
        defer { m.stop() }
        func run(_ s: Double) { for _ in 0..<Int(s * 120) { m.advance(1 / 120) } }
        m.pointer(20); run(1)
        XCTAssertTrue(m.locked)
        let mid = DockLine.baseSpan(lengths, 40, width: width).mid
        m.pointer(185); run(0.05); m.pointer(mid); run(1.5)
        XCTAssertFalse(m.locked)
        XCTAssertEqual(m.hover, 40)
    }
}
