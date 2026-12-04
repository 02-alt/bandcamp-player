import AppKit
import QuartzCore

/// QA hook: `CABIN_SCROLLBENCH=<seconds>` (default 12) waits for launch to settle, then scrolls the
/// biggest vertical scroll view in the main window up and down at trackpad-fling speed, driven by
/// the display link, and records how late each frame's callback ran. Writes a summary to stdout and
/// /tmp/cabin-scrollbench.txt, then quits. No mouse/keyboard events are posted.
/// Pair with `CABIN_SCREEN=grid` (or another screen) to pick what gets scrolled.
@MainActor
final class QAScrollBench: NSObject {
    private static var shared: QAScrollBench?

    static func startIfRequested() {
        guard let v = ProcessInfo.processInfo.environment["CABIN_SCROLLBENCH"] else { return }
        let bench = QAScrollBench(duration: Double(v) ?? 12)
        shared = bench
        let delay = Double(ProcessInfo.processInfo.environment["CABIN_SCROLLBENCH_DELAY"] ?? "") ?? 8
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { bench.begin() }
    }

    private let duration: Double
    private let speed: CGFloat = Double(ProcessInfo.processInfo.environment["CABIN_SCROLLBENCH_SPEED"] ?? "").map { CGFloat($0) } ?? 1600
    private var link: CADisplayLink?
    private weak var scroll: NSScrollView?
    private var start: CFTimeInterval = 0
    private var last: CFTimeInterval = 0
    private var intervals: [Double] = []
    private var periods: [Double] = []
    private var y: CGFloat = 0
    private var dir: CGFloat = 1
    private var savedFrame: NSRect?
    private var info = ""
    private weak var window: NSWindow?

    private init(duration: Double) { self.duration = duration }

    private func begin() {
        guard let window = NSApp.mainWindow ?? NSApp.windows.filter({ $0.isVisible }).max(by: { $0.frame.width < $1.frame.width }),
              let root = window.contentView,
              let sv = Self.biggestScrollView(in: root) else {
            finish("no scrollable view found"); return
        }
        // Put the window under the (unmoved) cursor so hover tracking runs as it does for a real
        // user scrolling with the pointer over the grid. The saved frame is restored on finish.
        if ProcessInfo.processInfo.environment["CABIN_SCROLLBENCH_UNDER_CURSOR"] != nil {
            let mouse = NSEvent.mouseLocation
            if let screen = NSScreen.screens.first(where: { $0.frame.contains(mouse) }) {
                savedFrame = window.frame
                window.setFrame(screen.visibleFrame, display: true)
            }
            NSApp.activate(ignoringOtherApps: true)
            window.makeKeyAndOrderFront(nil)
        }
        self.window = window
        scroll = sv
        info = String(format: "win=%d frame=%.0fx%.0f mouse=%.0f,%.0f doc=%.0f ", window.windowNumber,
                      window.frame.width, window.frame.height, NSEvent.mouseLocation.x, NSEvent.mouseLocation.y,
                      sv.documentView?.frame.height ?? 0)
        try? info.write(toFile: "/tmp/cabin-scrollbench-info.txt", atomically: true, encoding: .utf8)
        y = sv.contentView.bounds.origin.y
        let l = root.displayLink(target: self, selector: #selector(tick(_:)))
        l.add(to: .main, forMode: .common)
        link = l
    }

    @objc private func tick(_ l: CADisplayLink) {
        let now = CACurrentMediaTime()
        guard let sv = scroll, let doc = sv.documentView else { finish("scroll view went away"); return }
        if start == 0 { start = now; last = now; return }
        let dt = now - last
        last = now
        intervals.append(dt)
        periods.append(l.targetTimestamp - l.timestamp)

        let maxY = max(0, doc.frame.height - sv.contentView.bounds.height)
        y += dir * speed * CGFloat(min(dt, 0.05))
        if y >= maxY { y = maxY; dir = -1 } else if y <= 0 { y = 0; dir = 1 }
        sv.contentView.scroll(to: NSPoint(x: sv.contentView.bounds.origin.x, y: y))
        sv.reflectScrolledClipView(sv.contentView)

        if now - start >= duration { finish(nil) }
    }

    private func finish(_ error: String?) {
        link?.invalidate(); link = nil
        if let savedFrame { window?.setFrame(savedFrame, display: false) }
        var out = "SCROLLBENCH " + info
        if let error {
            out += "error: \(error)"
        } else {
            let sorted = intervals.sorted()
            let period = periods.sorted()[periods.count / 2]
            func pct(_ p: Double) -> Double { sorted[min(sorted.count - 1, Int(Double(sorted.count) * p))] * 1000 }
            let late = intervals.filter { $0 > period * 1.5 }
            // Frames that should have been shown in the elapsed time vs frames actually delivered.
            let expected = intervals.reduce(0, +) / period
            out += String(format: "refresh=%.0fHz frames=%d expected=%.0f delivered=%.1f%% fps=%.1f "
                          + "p50=%.1fms p95=%.1fms p99=%.1fms max=%.1fms late(>1.5x)=%d (%.1f%%) late>50ms=%d",
                          1 / period, intervals.count, expected, 100 * Double(intervals.count) / expected,
                          Double(intervals.count) / intervals.reduce(0, +),
                          pct(0.5), pct(0.95), pct(0.99), (sorted.last ?? 0) * 1000,
                          late.count, 100 * Double(late.count) / Double(max(1, intervals.count)),
                          intervals.filter { $0 > 0.05 }.count)
        }
        print(out)
        try? (out + "\n").write(toFile: "/tmp/cabin-scrollbench.txt", atomically: true, encoding: .utf8)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { NSApp.terminate(nil) }
    }

    /// The largest scroll view that actually scrolls vertically (skips the horizontal chip rows).
    private static func biggestScrollView(in view: NSView) -> NSScrollView? {
        var best: NSScrollView?
        var bestArea: CGFloat = 0
        func walk(_ v: NSView) {
            if let sv = v as? NSScrollView, let doc = sv.documentView,
               doc.frame.height > sv.contentView.bounds.height + 200 {
                let area = sv.bounds.width * sv.bounds.height
                if area > bestArea { best = sv; bestArea = area }
            }
            v.subviews.forEach(walk)
        }
        walk(view)
        return best
    }
}
