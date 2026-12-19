import AppKit
import QuartzCore

/// QA hook: with `CABIN_ACTIVITY_BENCH=1`, the `CABIN_ACTIVITY` demo records how late each display
/// frame ran while the overlay animates, writes a summary to /tmp/cabin-framemeter.txt, then quits.
/// Main-thread stalls (SwiftUI body/layout, image decode) show up as late frames.
@MainActor
final class QAFrameMeter: NSObject {
    static let enabled = ProcessInfo.processInfo.environment["CABIN_ACTIVITY_BENCH"] == "1"
    private static var current: QAFrameMeter?

    private var link: CADisplayLink?
    private var last: CFTimeInterval = 0
    private var intervals: [Double] = []
    private var periods: [Double] = []
    private let label: String

    private init(label: String) { self.label = label }

    static func start(_ label: String) {
        guard enabled, current == nil,
              let view = NSApp.windows.filter({ $0.isVisible }).max(by: { $0.frame.width < $1.frame.width })?.contentView
        else { return }
        let m = QAFrameMeter(label: label)
        let l = view.displayLink(target: m, selector: #selector(tick(_:)))
        l.add(to: .main, forMode: .common)
        m.link = l
        current = m
    }

    static func stop(quit: Bool = true) {
        guard let m = current else { return }
        current = nil
        m.link?.invalidate()
        let iv = m.intervals, sorted = iv.sorted()
        guard !sorted.isEmpty else { return }
        let period = m.periods.sorted()[m.periods.count / 2]
        func pct(_ p: Double) -> Double { sorted[min(sorted.count - 1, Int(Double(sorted.count) * p))] * 1000 }
        let total = iv.reduce(0, +)
        let out = String(format: "FRAMEMETER %@ refresh=%.0fHz frames=%d fps=%.1f delivered=%.1f%% p50=%.1fms p95=%.1fms p99=%.1fms max=%.1fms late(>1.5x)=%d late>50ms=%d",
                         m.label, 1 / period, iv.count, Double(iv.count) / total, 100 * Double(iv.count) / (total / period),
                         pct(0.5), pct(0.95), pct(0.99), (sorted.last ?? 0) * 1000,
                         iv.filter { $0 > period * 1.5 }.count, iv.filter { $0 > 0.05 }.count)
        print(out)
        try? (out + "\n").write(toFile: "/tmp/cabin-framemeter.txt", atomically: true, encoding: .utf8)
        if quit { DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { NSApp.terminate(nil) } }
    }

    @objc private func tick(_ l: CADisplayLink) {
        let now = CACurrentMediaTime()
        if last != 0 { intervals.append(now - last); periods.append(l.targetTimestamp - l.timestamp) }
        last = now
    }
}
