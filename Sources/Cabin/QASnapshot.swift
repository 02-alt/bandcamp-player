import AppKit
import SwiftUI

/// QA hook: `CABIN_SNAPSHOT=<dir>` renders Cabin's window (and an attached sheet) to PNGs
/// offscreen, for screenshots while the screen is locked or without screen-recording access.
/// Write a name into `<dir>/request` to get `<dir>/<name>.png` (+ `<name>-sheet.png`), or
/// `<name>@<w>x<h>` to resize the window first; write `dismiss` to close an open sheet. Polled twice a second; does nothing without the variable.
@MainActor
enum QASnapshot {
    static func startIfRequested() {
        guard let dir = ProcessInfo.processInfo.environment["CABIN_SNAPSHOT"].map({ URL(fileURLWithPath: $0) }) else { return }
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let request = dir.appendingPathComponent("request")
        Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { _ in
            MainActor.assumeIsolated {
                guard let raw = try? String(contentsOf: request, encoding: .utf8) else { return }
                try? FileManager.default.removeItem(at: request)
                let name = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                if name == "dismiss" { NotificationCenter.default.post(name: .cabinQADismissSheet, object: nil); return }
                guard let window = NSApp.windows.first(where: { $0.isVisible && $0.sheetParent == nil && $0.contentView != nil && $0.frame.width > 400 }) else { return }
                // "<name>@<w>x<h>" resizes the window first (to fit a whole screen in one shot).
                let parts = name.split(separator: "@", maxSplits: 1).map(String.init)
                let file = parts[0]
                var delay = 0.0
                if parts.count == 2 {
                    let wh = parts[1].split(separator: "x").compactMap { Double($0) }
                    if wh.count == 2 { window.setContentSize(NSSize(width: wh[0], height: wh[1])); delay = 0.8 }
                }
                DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
                    write(window, to: dir.appendingPathComponent("\(file).png"))
                    if let sheet = window.attachedSheet { write(sheet, to: dir.appendingPathComponent("\(file)-sheet.png")) }
                }
            }
        }
    }

    private static func write(_ window: NSWindow, to url: URL) {
        guard let view = window.contentView?.superview ?? window.contentView,
              let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
        view.cacheDisplay(in: view.bounds, to: rep)
        try? rep.representation(using: .png, properties: [:])?.write(to: url)
    }
}

extension Notification.Name {
    /// QA: close an open sheet (see `QASnapshot`).
    static let cabinQADismissSheet = Notification.Name("cabin.qa.dismissSheet")
}
