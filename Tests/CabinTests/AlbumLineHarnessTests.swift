import XCTest
import SwiftUI
import AppKit
import Combine
@testable import Cabin

/// The real floating player's album line in an offscreen window. Clicks go to that window only
/// (`NSWindow.sendEvent`), never through the system. `CABIN_PLAYER=mag` widens the playing song
/// the way pointing at it does.
@MainActor
final class AlbumLineHarnessTests: XCTestCase {
    struct Host: View {
        @ObservedObject var float: FloatState
        let g: FloatGeometry
        var body: some View {
            let m: CGFloat = float.small ? 1 : 0
            FloatStage(m: m, h: 0, g: g, canExpand: true,
                       disc: AnyView(Color.clear), title: AnyView(Color.clear), artist: AnyView(Color.clear),
                       time: AnyView(Color.clear), line: AnyView(AlbumLine(width: g.columnWidth, float: float)),
                       ring: AnyView(Color.clear), prev: AnyView(Color.clear), play: AnyView(Color.clear),
                       next: AnyView(Color.clear), utilities: AnyView(Color.clear), expand: AnyView(Color.clear),
                       onExpand: { float.small = false }, onHover: { float.hovering = $0 })
                .animation(Motion.fluid, value: m)
                .frame(width: g.width, height: FloatGeometry.fullHeight)
        }
    }

    private var window: NSWindow!
    private var player: PlayerEngine!
    private var float: FloatState!
    private var jumps: AnyCancellable?
    private var firstJump: Int?
    private let g = FloatGeometry(width: 700)
    private let lengths: [CGFloat] = [200, 140, 260, 200, 180, 320, 200, 240]

    override func setUp() async throws {
        setenv("CABIN_PLAYER", "mag", 1)
        player = PlayerEngine()
        float = FloatState()
        let album = UUID()
        player.queue = lengths.enumerated().map { i, d in
            Track(title: "T\(i)", artist: "A", streamURL: URL(fileURLWithPath: "/nonexistent/\(i).mp3"),
                  albumID: album, trackIndex: i, duration: Double(d))
        }
        player.index = 3
        player.duration = Double(lengths[3])
        jumps = player.$index.dropFirst().sink { [weak self] i in self?.firstJump = self?.firstJump ?? i }
        let host = NSHostingView(rootView: Host(float: float, g: g)
            .environmentObject(player).environmentObject(player.clock))
        window = NSWindow(contentRect: NSRect(x: -4000, y: -4000, width: g.width, height: FloatGeometry.fullHeight),
                          styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = host
        window.orderFrontRegardless()
        pump(0.6)
    }

    override func tearDown() async throws {
        unsetenv("CABIN_PLAYER")
        window.orderOut(nil); window = nil; jumps = nil
    }

    private func pump(_ s: TimeInterval) {
        let end = Date().addingTimeInterval(s)
        while Date() < end {
            RunLoop.main.run(until: Date().addingTimeInterval(1.0 / 60))
            window.displayIfNeeded()
        }
    }

    /// A click at `x` along the line (the line sits 60 pt in, 39 pt down in the full capsule).
    private func click(_ x: CGFloat) {
        let at = NSPoint(x: 60 + x, y: FloatGeometry.fullHeight - 45.5)
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            window.sendEvent(NSEvent.mouseEvent(with: type, location: at, modifierFlags: [],
                                                timestamp: ProcessInfo.processInfo.systemUptime,
                                                windowNumber: window.windowNumber, context: nil, eventNumber: 0,
                                                clickCount: 1, pressure: type == .leftMouseUp ? 0 : 1)!)
            pump(0.03)
        }
    }

    private func widened(_ current: Int) -> (x: CGFloat, w: CGFloat) {
        AlbumPieces.layout(lengths, current: current, width: g.columnWidth, mg: 1)[current]
    }

    private func assertSeeks(to f: Double, on current: Int, file: StaticString = #filePath, line: UInt = #line) {
        let c = widened(current)
        click(c.x + c.w * f)
        XCTAssertNil(firstJump, "a click inside the widened song played song \(firstJump ?? -1)", file: file, line: line)
        XCTAssertEqual(player.currentTime / player.duration, f, accuracy: 0.02, file: file, line: line)
    }

    /// The widened song: near its start, middle and end each seek where they're drawn.
    func testClicksOnTheWidenedSongSeekWhereDrawn() {
        assertSeeks(to: 0.9, on: 3)
        assertSeeks(to: 0.5, on: 3)
        assertSeeks(to: 0.1, on: 3)
    }

    /// Minimise then expand the bar, then click.
    func testAfterMinimiseAndExpand() {
        float.small = true; pump(0.8)
        float.small = false; pump(0.8)
        assertSeeks(to: 0.85, on: 3)
        assertSeeks(to: 0.5, on: 3)
    }
}
