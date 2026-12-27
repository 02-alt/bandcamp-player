import AppKit
import SwiftUI
import CabinCore

/// Owns the floating mini-player panel (TIDAL-style). A borderless, transparent,
/// always-on-top NSPanel hosting `MiniPlayerView`, draggable anywhere on screen.
@MainActor
final class MiniPlayerController {
    static let shared = MiniPlayerController()

    private var panel: NSPanel?
    private var positioned = false
    private weak var player: PlayerEngine?
    private weak var state: AppState?
    private weak var mainWindow: NSWindow?

    private let side: CGFloat = 360

    /// Wire up the live engine/state (call once from the app's onAppear).
    func configure(player: PlayerEngine, state: AppState) {
        self.player = player
        self.state = state
    }

    var isOpen: Bool { panel?.isVisible ?? false }

    func toggle() { isOpen ? hide() : show() }

    /// Enter mini-player mode: hide the main app window and show the floating panel.
    /// Deferred to the next runloop tick so we never order a window out from inside the
    /// click event that triggered this (the button lives in the window we're hiding).
    func show() {
        guard let player, let state else { return }
        if panel == nil { build(player: player, state: state) }
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            // Show the panel first so a visible window always exists, then hide the main
            // window — otherwise "last window closed" briefly holds and the app quits.
            self.positionIfNeeded()
            self.panel?.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            if let main = NSApp.windows.first(where: { !($0 is KeyablePanel) && $0.canBecomeMain && $0.isVisible }) {
                self.mainWindow = main
                main.orderOut(nil)
            }
        }
    }

    /// Leave mini-player mode: hide the panel and bring the main window back.
    func hide() {
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.panel?.orderOut(nil)
            self.restoreMainWindow()
        }
    }

    private func restoreMainWindow() {
        let main = mainWindow ?? NSApp.windows.first(where: { !($0 is KeyablePanel) && $0.canBecomeMain })
        main?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    // MARK: - Panel

    private func build(player: PlayerEngine, state: AppState) {
        let expand: () -> Void = { [weak self] in self?.expand() }
        let size = CGSize(width: side, height: side)
        let root = MiniPlayerView(onExpand: expand)
            .environmentObject(player).environmentObject(player.clock).environmentObject(state)

        let hosting = NSHostingView(rootView: root)
        // The controller owns the panel's size (incl. the animated collapse/expand). Letting the
        // hosting view also size the window from its content made the two fight: SwiftUI resized
        // the panel to the content's min size mid-animation, which re-laid out the content, … until
        // AppKit aborted ("more Update Constraints in Window passes than there are views").
        hosting.sizingOptions = []
        hosting.frame = NSRect(origin: .zero, size: size)
        hosting.autoresizingMask = [.width, .height]   // relayout when the panel resizes
        hosting.wantsLayer = true   // needed to draw in a transparent window

        let panel = KeyablePanel(
            contentRect: hosting.frame,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered, defer: true
        )
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.level = .floating
        panel.isFloatingPanel = true
        panel.hidesOnDeactivate = false
        panel.isMovableByWindowBackground = true
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.contentView = hosting
        self.panel = panel
    }

    private func positionIfNeeded() {
        guard let panel, !positioned, let screen = NSScreen.main else { return }
        let v = screen.visibleFrame
        panel.setFrameOrigin(NSPoint(x: v.maxX - panel.frame.width - 24, y: v.minY + 24))
        positioned = true
    }

    /// Expand arrow → leave mini-player mode and return to the full app window.
    private func expand() {
        hide()
    }
}

/// A borderless panel that can still become key, so the transport controls stay clickable.
private final class KeyablePanel: NSPanel {
    override var canBecomeKey: Bool { true }
}

/// Transparent view that moves its window when dragged. `isMovableByWindowBackground` doesn't work
/// with SwiftUI content (the hosting view claims every click), so the mini players layer this just
/// above their card/cover surface and below their controls: empty areas drag the panel, buttons and
/// sliders keep their clicks.
struct WindowDragHandle: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView { DragView() }
    func updateNSView(_ v: NSView, context: Context) {}

    final class DragView: NSView {
        override var mouseDownCanMoveWindow: Bool { true }
        override func mouseDown(with event: NSEvent) { window?.performDrag(with: event) }
    }
}
