import AppKit
import QuartzCore

/// QA hook: `CABIN_FLIGHTBENCH=<trips>` waits for launch to settle, then opens and closes an album page
/// that many times (a different album each trip), timing every frame of each move on the main thread.
/// Writes a summary to /tmp/cabin-flightbench.txt, then quits. No mouse/keyboard events are posted.
/// Pair with `CABIN_SCREEN=grid` / `CABIN_CRATE=stack` to pick where the covers leave from.
@MainActor
final class QAFlightBench: NSObject {
    private static var shared: QAFlightBench?

    static func startIfRequested(_ state: AppState) {
        let env = ProcessInfo.processInfo.environment
        let zoomTrips = env["CABIN_ZOOMBENCH"].flatMap(Int.init)
        let playlistTrips = env["CABIN_PLAYLISTBENCH"].flatMap(Int.init)
        guard let trips = env["CABIN_FLIGHTBENCH"].flatMap(Int.init) ?? zoomTrips ?? playlistTrips else { return }
        let bench = QAFlightBench(state: state)
        bench.zoomMode = zoomTrips != nil
        bench.playlistMode = playlistTrips != nil
        shared = bench
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(env["CABIN_FLIGHTBENCH_DELAY"].flatMap(Double.init) ?? 9))
            await bench.run(trips)
        }
    }

    private let state: AppState
    private var link: CADisplayLink?
    /// When each frame's callback ran, and where the cover was.
    private var frames: [(at: CFTimeInterval, t: Double)] = []
    private var period = 1.0 / 60
    private var stalls: [String] = []
    /// `CABIN_ZOOMBENCH=<trips>`: times the Library's Grid ⇄ Crate zoom instead of the album morph.
    private var zoomMode = false
    /// `CABIN_PLAYLISTBENCH=<rounds>`: opens every playlist in turn (with `CABIN_SCREEN=playlists`),
    /// timing the frames for a second after each open. The first round is cold (covers undecoded).
    private var playlistMode = false

    private init(state: AppState) { self.state = state }

    @objc private func tick(_ l: CADisplayLink) {
        period = l.targetTimestamp - l.timestamp
        frames.append((CACurrentMediaTime(), zoomMode ? state.zoom.t : state.albumDriver.t))
    }

    private func run(_ trips: Int) async {
        guard let window = NSApp.windows.filter({ $0.isVisible }).max(by: { $0.frame.width < $1.frame.width }),
              let root = window.contentView else { return }
        window.orderFrontRegardless()   // a hidden window isn't drawn (but don't take the focus)
        let l = root.displayLink(target: self, selector: #selector(tick(_:)))
        l.add(to: .main, forMode: .common)
        link = l
        var opens: [Trip] = [], closes: [Trip] = []
        if zoomMode {
            for _ in 0..<trips {
                let toGrid = state.screen == .crate
                let trip = await timeZoom { self.state.zoomLibrary(toGrid: toGrid) }
                if toGrid { opens.append(trip) } else { closes.append(trip) }
                try? await Task.sleep(for: .seconds(0.8))
            }
        }
        if playlistMode {
            var out = ""
            for round in 0..<trips {
                let tabs = ProcessInfo.processInfo.environment["CABIN_PLAYLISTBENCH_TABS"] != nil
                for pl in tabs ? [] : state.playlists {
                    frames = []
                    let start = CACurrentMediaTime()
                    state.selectedPlaylistID = pl.id
                    try? await Task.sleep(for: .seconds(1.2))
                    let f = frames
                    let gaps = f.count > 1 ? (1..<f.count).map { (f[$0].at - f[$0 - 1].at) * 1000 } : []
                    let firstFrame = ((f.first?.at ?? start) - start) * 1000
                    out += String(format: "r%d %-24@ n=%3d first=%4.0fms late=%3d max=%4.0fms sum-late=%4.0fms | %@\n", round,
                                  String(pl.name.prefix(24)) as NSString, pl.tracks.count + pl.albumRefs.count, firstFrame,
                                  gaps.filter { $0 > period * 1500 }.count, gaps.max() ?? 0,
                                  gaps.filter { $0 > period * 1500 }.reduce(0, +), worst(f, start))
                    state.selectedPlaylistID = nil
                    try? await Task.sleep(for: .seconds(0.8))
                }
                // CABIN_PLAYLISTBENCH_TABS=1: switch Library ⇄ Playlists instead.
                for screen in tabs ? [AppState.Screen.playlists, .grid, .playlists, .crate] : [] {
                    frames = []
                    let start = CACurrentMediaTime()
                    state.goTo(screen)
                    try? await Task.sleep(for: .seconds(1.2))
                    let f = frames
                    let gaps = f.count > 1 ? (1..<f.count).map { (f[$0].at - f[$0 - 1].at) * 1000 } : []
                    out += String(format: "r%d →%-10@ first=%4.0fms late=%3d max=%4.0fms | %@\n", round, "\(screen)" as NSString,
                                  ((f.first?.at ?? start) - start) * 1000, gaps.filter { $0 > period * 1500 }.count,
                                  gaps.max() ?? 0, worst(f, start))
                }
            }
            l.invalidate()
            let size = "\(Int(window.frame.width))x\(Int(window.frame.height)) \(Int((1 / period).rounded()))Hz"
            try? ("PLAYLISTBENCH \(size)\n" + out).write(toFile: "/tmp/cabin-flightbench.txt", atomically: true, encoding: .utf8)
            try? await Task.sleep(for: .milliseconds(200))
            NSApp.terminate(nil)
            return
        }
        for n in 0..<(zoomMode ? 0 : trips) {
            if state.screen == .crate {
                state.front = min(n, max(0, state.visibleAlbums.count - 1))
                try? await Task.sleep(for: .seconds(1.2))
            }
            let cells = GridCoverSource.shared.visible().sorted { ($0.value.minY, $0.value.minX) < ($1.value.minY, $1.value.minX) }
            let id = state.screen == .crate ? state.current.id : cells.isEmpty ? nil : cells[n % cells.count].key
            guard let id else { continue }
            opens.append(await time { self.state.openedAlbumID = id })
            try? await Task.sleep(for: .seconds(0.6))
            closes.append(await time { self.state.detail.pop() })
            try? await Task.sleep(for: .seconds(0.5))
        }
        l.invalidate()
        let size = "\(Int(window.frame.width))x\(Int(window.frame.height)) \(Int((1 / period).rounded()))Hz"
        let out = (zoomMode ? "ZOOMBENCH \(size)\n" + summary("→grid ", opens) + summary("→crate", closes)
                   : "FLIGHTBENCH \(size)\n" + summary("open ", opens) + summary("close", closes))
            + (ProcessInfo.processInfo.environment["CABIN_FLIGHTBENCH_STALLS"] == nil ? "" : stalls.joined(separator: "\n") + "\n")
        try? out.write(toFile: "/tmp/cabin-flightbench.txt", atomically: true, encoding: .utf8)
        print(out)
        try? await Task.sleep(for: .milliseconds(200))
        NSApp.terminate(nil)
    }

    private struct Trip {
        /// The click to the first frame the cover moved, ms.
        var setOff: Double
        /// Frame intervals while it flew, ms.
        var moving: [Double]
        /// The same for the half second after it landed.
        var after: [Double]
    }

    private func time(_ go: () -> Void) async -> Trip {
        frames = []
        let start = CACurrentMediaTime()
        go()
        try? await Task.sleep(for: .seconds(1.5))
        stalls.append((state.albumFlight?.album.title ?? state.current.title).prefix(18) + " | " + worst(frames, start))
        let f = frames, from = state.albumDriver.goal == 1 ? 0.0 : 1.0
        let first = f.firstIndex { $0.t != from } ?? f.count
        let last = f.lastIndex { $0.t != 1 - from } ?? 0
        guard first < last else { return Trip(setOff: -1, moving: [], after: []) }
        func gaps(_ a: Int, _ b: Int) -> [Double] { a + 1 > b ? [] : (a + 1...b).map { (f[$0].at - f[$0 - 1].at) * 1000 } }
        return Trip(setOff: (f[first].at - start) * 1000, moving: gaps(first, last),
                    after: gaps(last, f.lastIndex { $0.at < f[last].at + 0.5 } ?? last))
    }

    /// One zoom: the driver runs 0 → 1 whichever way it goes.
    private func timeZoom(_ go: () -> Void) async -> Trip {
        frames = []
        let start = CACurrentMediaTime()
        go()
        try? await Task.sleep(for: .seconds(1.8))
        stalls.append((state.screen == .grid ? "→grid  | " : "→crate | ") + worst(frames, start))
        let f = frames
        let first = f.firstIndex { $0.t != 0 } ?? f.count
        let last = f.lastIndex { $0.t != 1 } ?? 0
        guard first < last else { return Trip(setOff: -1, moving: [], after: []) }
        func gaps(_ a: Int, _ b: Int) -> [Double] { a + 1 > b ? [] : (a + 1...b).map { (f[$0].at - f[$0 - 1].at) * 1000 } }
        return Trip(setOff: (f[first].at - start) * 1000, moving: gaps(first, last),
                    after: gaps(last, f.lastIndex { $0.at < f[last].at + 0.6 } ?? last))
    }

    /// The longest gaps of one trip: ms since the click, cover progress, length.
    private func worst(_ f: [(at: CFTimeInterval, t: Double)], _ start: CFTimeInterval) -> String {
        guard f.count > 2 else { return "" }
        return (1..<f.count).map { ($0, (f[$0].at - f[$0 - 1].at) * 1000) }.filter { $0.1 > period * 1600 }
            .map { String(format: "%.0f@%.2f:%.0f", (f[$0.0 - 1].at - start) * 1000, f[$0.0 - 1].t, $0.1) }.joined(separator: " ")
    }

    private func summary(_ name: String, _ trips: [Trip]) -> String {
        let flown = trips.filter { $0.setOff >= 0 }
        let m = flown.flatMap(\.moving).sorted(), after = flown.flatMap(\.after)
        guard !m.isEmpty else { return "\(name) no flights (\(trips.count) tried)\n" }
        let due = period * 1000, offs = flown.map(\.setOff).sorted()
        func pct(_ p: Double) -> Double { m[min(m.count - 1, Int(Double(m.count) * p))] }
        return String(format: "%@ n=%d setoff med=%.0f max=%.0fms | fps=%.0f p50=%.1f p95=%.1f max=%.0fms late=%.0f%% | landing max=%.0fms late=%d\n",
                      name, flown.count, offs[offs.count / 2], offs.last!, 1000 * Double(m.count) / m.reduce(0, +),
                      pct(0.5), pct(0.95), m.last!, 100 * Double(m.filter { $0 > due * 1.5 }.count) / Double(m.count),
                      after.max() ?? 0, after.filter { $0 > due * 1.5 }.count)
    }
}
