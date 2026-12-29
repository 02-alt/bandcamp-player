import SwiftUI
import AppKit
import AVKit
import CabinCore

/// AirPlay / audio-output picker, wrapping AppKit's `AVRoutePickerView`. It routes the system's
/// AVPlayer audio (the normal streaming/local path) to AirPlay devices. Note: DJ varispeed mode
/// uses a separate AVAudioEngine that renders to the default device and won't follow this route.
struct AirPlayButton: NSViewRepresentable {
    var color: NSColor
    var activeColor: NSColor

    func makeNSView(context: Context) -> AVRoutePickerView {
        let v = AVRoutePickerView()
        v.isRoutePickerButtonBordered = false
        v.setRoutePickerButtonColor(color, for: .normal)
        v.setRoutePickerButtonColor(activeColor, for: .activeHighlighted)
        return v
    }

    func updateNSView(_ v: AVRoutePickerView, context: Context) {
        v.setRoutePickerButtonColor(color, for: .normal)
        v.setRoutePickerButtonColor(activeColor, for: .activeHighlighted)
    }
}

/// The floating player: one Liquid Glass capsule over the albums, detached from the window edges.
///
/// Three states, the size changes driven by one `Motion.minimize` spring so a change can turn round mid-way:
///   • idle — nothing loaded yet (on launch): one fixed state, like Apple Music's logo bar — a quiet
///     Cabin mark where the disc goes, no song text, ◀ ▶ dimmed. Play picks up where you left off.
///   • full — disc + song + album line · ◀ ▶︎ ▶ on the window's centre line · favourite, volume, AirPlay, Up Next
///   • small — shrinks once a page has scrolled down a little (Apple's minimise-on-scroll, never on a
///     timer); full again on a scroll up, at the page's top, on a new page or a click on it. Always
///     small in a window too narrow for the full one. See `FloatState` (when) and `FloatStage` (how).
/// Seeking: point at the playing song on the album line and it widens in place (`AlbumLine`).
/// Spacing and motion rules: Cabin Design Guidelines ▸ Organisms ▸ Floating player.
struct PlayerBar: View {
    /// Re-render on live window resizes (this view reads the raw size) — see AppState.window.
    @EnvironmentObject private var windowMetrics: WindowMetrics
    @EnvironmentObject var state: AppState
    @EnvironmentObject var player: PlayerEngine
    @Environment(\.palette) private var p
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @StateObject private var float = FloatState()
    @State private var titleHover = false

    private var np: NowPlayingSubject { state.nowPlaying(player.current) }
    private var album: Album { np.album }
    private var coverImage: NSImage? {
        if let d = player.current?.artworkData { return ArtworkCache.image(data: d) }
        return album.artwork
    }

    /// The capsule spans the three middle cover columns of the grid below it (666 pt in a 1180 pt window).
    private var width: CGFloat {
        let content = max(0, state.windowWidth - 2 * Space.page)
        let t = CoverGrid.tile(for: content)
        return min(content, max(FloatGeometry.minFull, min(760, t.side * 3 + t.spacing * 2)))
    }
    /// Too narrow for the full capsule: stay small.
    private var forcedSmall: Bool { state.windowWidth - 2 * Space.page < FloatGeometry.minFull }
    private var small: Bool { float.small || forcedSmall }
    /// Nothing loaded: the bar shows the Cabin mark, not the browsed album (QA: CABIN_PLAYER=idle keeps it).
    private var idling: Bool { (player.current == nil && !player.isLoading) || FloatState.forceIdle }
    /// Only pages that scroll vertically shrink the player — not the crate, whose covers move sideways.
    private var scrollPage: Bool { state.screen != .crate || state.anyDetailOpen }
    private struct PageKey: Equatable { let screen: AppState.Screen; let detail: UUID? }

    var body: some View {
        let g = FloatGeometry(width: width)
        let m: CGFloat = small ? 1 : 0
        let h: CGFloat = float.hovering && small ? 1 : 0
        FloatStage(m: m, h: h, g: g, canExpand: !forcedSmall,
                   disc: AnyView(disc), title: AnyView(titleView), smallTitle: AnyView(titleView), artist: AnyView(artistView),
                   time: AnyView(PlayerTime()), line: AnyView(AlbumLine(width: g.columnWidth, float: float)),
                   ring: AnyView(ProgressRing()), prev: AnyView(prevButton), play: AnyView(playButton),
                   next: AnyView(nextButton), utilities: AnyView(utilities),
                   onExpand: { expand() }, onHover: { float.hovering = $0 })
            .id(reduceMotion ? "\(m)" : "stage")          // Reduce Motion: nothing travels; the states cross-fade
            .transition(.opacity)
            .animation(reduceMotion ? .easeOut(duration: 0.2) : Motion.minimize, value: m)
            .animation(Motion.hover, value: h)
            .frame(width: g.width, height: FloatGeometry.fullHeight)
            .frame(maxWidth: .infinity)
            // Floats 24 pt above the window edge, the page margin. The bar keeps one height in every
            // state, so the content behind never jumps while it morphs.
            .padding(.top, Space.s2).padding(.bottom, Space.page)
            .onAppear { float.install() }
            .onDisappear { float.uninstall() }
            .onChange(of: scrollPage, initial: true) { _, on in
                float.shrinksOnScroll = on
                if !on { float.expand() }
            }
            // A new page opens at its top, so the player is full again (as a pushed view on iOS).
            .onChange(of: PageKey(screen: state.screen, detail: state.detail.entries.last?.id)) { _, _ in
                float.pageChanged()
            }
            .background(GeometryReader { geo in
                Color.clear
                    .onAppear { state.playerBarHeight = geo.size.height }
                    .onChange(of: geo.size.height) { _, h in state.playerBarHeight = h }
            })
    }

    // MARK: Parts

    private var disc: some View {
        ZStack {
            if idling {
                // Nothing loaded: a quiet Cabin mark holds the disc's place (like Apple Music's logo).
                Circle().fill(p.text.opacity(0.06)).frame(width: 40, height: 40)
                    .overlay(CabinMark())
                    .accessibilityHidden(true)
                    .transition(.opacity)
            } else {
                Button {
                    withAnimation(.spring(response: 0.42, dampingFraction: 0.86)) { player.expanded = true }
                } label: {
                    Vinyl(cover: album.cover, artwork: coverImage, artworkURL: np.coverURL, spinning: player.isPlaying)
                }
                .buttonStyle(.soft).tip("Open now playing")
                .transition(.opacity)
            }
        }
        .frame(width: 48, height: 48)
        .animation(.easeOut(duration: 0.25), value: idling)
    }

    @ViewBuilder private var titleView: some View {
        if idling { Color.clear } else { titleButton }
    }

    private var titleButton: some View {
        Button { openNowPlayingAlbum() } label: {
            Text(np.title).font(.uiBody.weight(.semibold)).foregroundStyle(p.text).lineLimit(1)
                .underline(titleHover, color: p.text.opacity(0.5))
                .frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
        }
        .onHover { titleHover = $0 }
        .buttonStyle(.soft(hover: 1.0, press: Press.large, brighten: 0)).help(np.title)
        .appContextMenu {
            player.current.map { nowPlayingTrackMenuItems(for: $0, state: state, player: player, includeEffects: true) } ?? []
        }
    }

    @ViewBuilder private var artistView: some View {
        if idling { Color.clear } else { artistLine }
    }

    private var artistLine: some View {
        HStack(spacing: Space.s1) {
            if state.radioActive {
                Image(systemName: "dot.radiowaves.left.and.right").font(.system(size: 8, weight: .bold))
                    .foregroundStyle(p.accent)
            }
            Text(state.radioActive ? "\(np.artist) · \(state.currentRadioLabel ?? "Radio")" : np.artist)
                .font(.uiSubheadline).foregroundStyle(p.muted).lineLimit(1)
        }
        .help(np.artist)
    }

    /// ◀ ▶︎ ▶ are bare glyphs (no disc behind play): the transport reads as one quiet group on the
    /// glass and play stands out by size alone. Pointing shows a soft round well (`WellButtonStyle`).
    private func transportButton(_ symbol: String, size: CGFloat, frame: CGFloat, enabled: Bool,
                                 tip: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: size))
                .foregroundStyle(enabled ? p.text : p.muted2)
                .contentTransition(.symbolEffect(.replace))
                .frame(width: frame, height: frame).contentShape(Circle())
        }
        .buttonStyle(.well).disabled(!enabled).tip(tip)
    }

    private var prevButton: some View {
        transportButton("backward.fill", size: 17, frame: 32, enabled: player.current != nil && !idling, tip: "Previous track") { player.prev() }
    }

    private var nextButton: some View {
        transportButton("forward.fill", size: 17, frame: 32, enabled: player.hasNext && !idling, tip: "Next track") { player.next() }
    }

    @ViewBuilder private var playButton: some View {
        if player.isLoading {
            ButtonSpinner().frame(width: 36, height: 36)
                .accessibilityElement().accessibilityLabel("Loading")
        } else {
            transportButton(player.isPlaying ? "pause.fill" : "play.fill", size: 22, frame: 36, enabled: true,
                            tip: playTip) { playOrToggle() }
        }
    }

    private var utilities: some View {
        HStack(spacing: Space.s2) {
            Button { if let t = player.current { state.toggleLikedSong(t) } } label: {
                let liked = player.current.map { state.isLiked($0) } ?? false
                Image(systemName: liked ? "heart.fill" : "heart").font(.system(size: 14))
                    .foregroundStyle(liked ? p.text : p.muted)
                    .contentTransition(.symbolEffect(.replace))
                    .bounceOnLike(liked, item: player.current?.id)
                    .frame(width: 32, height: 32).contentShape(Circle())
            }.buttonStyle(.well).disabled(player.current == nil).tip("Favourite song")
                .accessibilityValue((player.current.map { state.isLiked($0) } ?? false) ? "On" : "Off")
            VolumeControl()
            AirPlayButton(color: NSColor(p.muted), activeColor: NSColor(p.text))
                .frame(width: 18, height: 18).frame(width: 32, height: 32)
                .modifier(HoverWell())
                .help("AirPlay / output device").accessibilityLabel("AirPlay and output device")
            Button { withAnimation(.easeInOut(duration: 0.2)) { state.queueOpen.toggle() } } label: {
                Image(systemName: "list.bullet").font(.uiBody).foregroundStyle(state.queueOpen ? p.text : p.muted)
                    .frame(width: 32, height: 32).contentShape(Circle())
            }.buttonStyle(.well(on: state.queueOpen)).tip("Up Next")
                .accessibilityValue(state.queueOpen ? "Shown" : "Hidden")
        }
        .fixedSize()
    }

    private func expand() { float.expand() }

    private func openNowPlayingAlbum() {
        withAnimation(.easeInOut(duration: 0.2)) {
            state.openedAlbumID = (state.nowPlayingAlbum ?? state.current).id
        }
    }

    private func playOrToggle() {
        // Nothing loaded yet: pick up where you left off.
        if player.current == nil { state.playFromIdle(on: player) } else { player.toggle() }
    }

    private var playTip: String {
        if player.isPlaying { return "Pause" }
        if idling, let r = PlayerEngine.savedResume, !r.title.isEmpty { return "Resume “\(r.title)”" }
        return idling ? "Resume" : "Play"
    }
}

/// Cabin's mark: five record grooves cut into a C, one per stripe of the app icon, outermost
/// red to innermost indigo (the icon's top-to-bottom order). Built for the player's 40 pt idle
/// circle and snapped to whole pixels so every groove stays crisp: at 2× a 2.5 pt pitch and
/// 1.5 pt stroke (5 px / 3 px), at 1× a 2 px pitch and 1 px stroke on half-pixel radii. Nudged
/// 1 pt right because the open C carries its weight on the left.
/// QA hook: CABIN_MARKDUMP=<dir> writes the idle disc (40 pt well + mark) on the bar's dark glass
/// tone at 1× and 2× (mark-1x.png, mark-2x.png), each scale drawing its own groove geometry.
@MainActor enum CabinMarkDump {
    static func runIfRequested() {
        guard let dir = ProcessInfo.processInfo.environment["CABIN_MARKDUMP"] else { return }
        let p = Palette(scheme: .dark)
        for s in [1.0, 2.0] {
            let view = ZStack {
                Color(white: 0.16)
                Circle().fill(p.text.opacity(0.06)).frame(width: 40, height: 40).overlay(CabinMark())
            }
            .frame(width: 56, height: 56)
            .environment(\.palette, p)
            .environment(\.displayScale, s)
            let r = ImageRenderer(content: view)
            r.scale = s
            guard let cg = r.cgImage else { continue }
            let rep = NSBitmapImageRep(cgImage: cg)
            try? rep.representation(using: .png, properties: [:])?
                .write(to: URL(fileURLWithPath: dir).appendingPathComponent("mark-\(Int(s))x.png"))
        }
    }
}

struct CabinMark: View {
    @Environment(\.displayScale) private var scale
    @Environment(\.palette) private var p

    /// Grooves, innermost first.
    static let grooves = 5

    /// The app icon's five grooves as a C, all in the bar's secondary-glyph grey (`p.muted`, like
    /// the transport's other quiet glyphs) — one tone reads as a clean mark from across the room.
    var body: some View {
        ZStack {
            ForEach(0..<Self.grooves, id: \.self) { ring in
                Groove(ring: ring, retina: scale >= 2)
                    .stroke(p.muted, style: StrokeStyle(lineWidth: scale >= 2 ? 1.5 : 1, lineCap: .round))
            }
        }
        .frame(width: 28, height: 28)
        .offset(x: 1)
    }

    /// One groove: an arc open to the right (a 108° mouth, so even the inner C reads), ring 0
    /// innermost. Radii in a 28 pt frame: 3, 5.5, 8, 10.5, 13 pt (2×) or 4.5 … 12.5 pt (1×).
    struct Groove: Shape {
        let ring: Int
        var retina = true
        func path(in rect: CGRect) -> Path {
            let unit = min(rect.width, rect.height) / 28
            let mouth = Angle.degrees(54)
            var path = Path()
            path.addArc(center: CGPoint(x: rect.midX, y: rect.midY), radius: (retina ? 3 + 2.5 * CGFloat(ring) : 4.5 + 2 * CGFloat(ring)) * unit,
                        startAngle: mouth, endAngle: -mouth, clockwise: false)
            return path
        }
    }
}

/// What the floating player is doing, and the scroll watcher that shrinks it.
///
/// Apple's minimise-on-scroll (iOS 26 `tabBarMinimizeBehavior(.onScrollDown)`, which macOS doesn't
/// have) follows the *page*, not the input: it reads how far the page itself moved. So a page that
/// can't scroll, the rubber band past either end, a side panel and the crate never shrink it; it
/// comes back on a scroll up or as soon as the page is at its top, and a new page starts full.
@MainActor final class FloatState: ObservableObject {
    @Published var small = false
    @Published var hovering = false
    static let forceIdle = ProcessInfo.processInfo.environment["CABIN_PLAYER"] == "idle"
    /// A seek drag is in progress — the player doesn't shrink under it.
    var dragging = false
    /// Off on screens that don't scroll vertically (the crate).
    var shrinksOnScroll = true

    /// Page travel (pt) that shrinks the player going down / brings it back going up, and the
    /// band at the top where it's always full. Down needs a deliberate scroll; up answers quickly.
    static let shrinkAfter: CGFloat = 40, growAfter: CGFloat = 20, topBand: CGFloat = 8

    /// The page being watched (the vertical scroll view the pointer last scrolled).
    private weak var page: NSScrollView?
    private var lastY: CGFloat = 0
    /// Travel in the current direction: + down, − up. Turning round starts it again.
    private var run: CGFloat = 0
    /// Last wheel event or live-scroll step: only the user's own scrolling shrinks the player
    /// (a page that scrolls itself — restoring a position, following the playing song — doesn't).
    private var userScrolledAt = Date.distantPast
    private var monitor: Any?
    private var liveObserver: NSObjectProtocol?
    private var boundsObserver: NSObjectProtocol?

    func install() {
        guard monitor == nil else { return }
        // QA hook for captures: CABIN_PLAYER=small | hover | tip (a song name) | mag (magnifier).
        switch ProcessInfo.processInfo.environment["CABIN_PLAYER"] {
        case "small": small = true
        case "hover": small = true; hovering = true
        default: break
        }
        // The wheel says which page is being scrolled (the one under the pointer)…
        monitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] e in
            self?.wheel(e); return e
        }
        // …and live scrolling (trackpad + momentum, scroller drags) keeps it marked as the user's.
        liveObserver = NotificationCenter.default.addObserver(forName: NSScrollView.didLiveScrollNotification,
                                                              object: nil, queue: .main) { [weak self] n in
            let sv = n.object as? NSScrollView
            MainActor.assumeIsolated {
                guard let self, let sv, Self.isPage(sv) else { return }
                self.track(sv); self.userScrolledAt = Date()
            }
        }
    }

    func uninstall() {
        monitor.map(NSEvent.removeMonitor); monitor = nil
        liveObserver.map(NotificationCenter.default.removeObserver); liveObserver = nil
        track(nil)
    }

    /// Full again, with a fresh count (a click on the small player, a new page).
    func expand() { small = false; run = 0 }

    /// A different page is showing: it starts at its top, so the player starts full.
    func pageChanged() { track(nil); expand() }

    private func wheel(_ e: NSEvent) {
        guard let w = e.window, !(w is NSPanel), abs(e.scrollingDeltaY) >= abs(e.scrollingDeltaX),
              let hit = w.contentView?.hitTest(w.contentView!.convert(e.locationInWindow, from: nil)) else { return }
        var sv = hit.enclosingScrollView
        while let s = sv, !Self.isPage(s) { sv = s.superview?.enclosingScrollView }
        guard let sv else { return }
        track(sv)
        userScrolledAt = Date()
    }

    /// A page: scrolls vertically and spans at least half the window (not the Up Next panel or a
    /// horizontal shelf inside a page).
    private static func isPage(_ sv: NSScrollView) -> Bool {
        guard let w = sv.window, !(w is NSPanel), let doc = sv.documentView,
              let content = w.contentView else { return false }
        return doc.frame.height > sv.contentView.bounds.height + 1 && sv.frame.width >= content.bounds.width / 2
    }

    private func track(_ sv: NSScrollView?) {
        guard sv !== page || (sv == nil && boundsObserver != nil) else { return }
        boundsObserver.map(NotificationCenter.default.removeObserver); boundsObserver = nil
        page = sv; run = 0
        guard let sv else { return }
        lastY = Self.offset(sv)
        sv.contentView.postsBoundsChangedNotifications = true
        boundsObserver = NotificationCenter.default.addObserver(forName: NSView.boundsDidChangeNotification,
                                                                object: sv.contentView, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.pageMoved() }
        }
    }

    /// How far down the page is, clamped to its real range so the rubber band at either end
    /// (which moves the page and springs back) never counts as scrolling.
    private static func offset(_ sv: NSScrollView) -> CGFloat {
        let clip = sv.contentView, inset = sv.contentInsets
        let docH = sv.documentView?.frame.height ?? 0
        let maxY = max(0, docH - clip.bounds.height + inset.top + inset.bottom)
        return min(maxY, max(0, clip.bounds.minY + inset.top))
    }

    private func pageMoved() {
        guard let sv = page else { return }
        let y = Self.offset(sv), dy = y - lastY
        lastY = y
        if y <= Self.topBand { if small { small = false }; run = 0; return }   // at the top: always full
        guard dy != 0 else { return }
        run = dy > 0 ? max(0, run) + dy : min(0, run) + dy
        if run <= -Self.growAfter, small { small = false }
        guard run >= Self.shrinkAfter, !small, shrinksOnScroll, !hovering, !dragging,
              Date().timeIntervalSince(userScrolledAt) < 0.5 else { return }
        small = true
    }
}

/// Fixed geometry of the capsule, in points (Cabin Design Guidelines ▸ Floating player).
struct FloatGeometry {
    static let fullHeight: CGFloat = 56, smallHeight: CGFloat = 44, smallWidth: CGFloat = 288
    static let smallTitleWidth: CGFloat = 152
    static let minFull: CGFloat = 620
    /// The spring that drives the shrink (`Motion.minimize`), for the frame renders.
    static let spring = Spring.smooth
    static let utilitiesWidth: CGFloat = 224
    let width: CGFloat

    /// The left column (disc + song) mirrors the right one so play sits on the centre line.
    var side: CGFloat { (width - 8 - 12 - 116 - 2 * 20) / 2 }
    var columnX: CGFloat { 60 }
    var columnWidth: CGFloat { side - 52 }
    var smallX: CGFloat { (width - Self.smallWidth) / 2 }
    var smallY: CGFloat { Self.fullHeight - Self.smallHeight }
}

@inline(__always) private func mix(_ a: CGFloat, _ b: CGFloat, _ t: CGFloat) -> CGFloat { a + (b - a) * t }
/// 0 → 1 between `e0` and `e1` (either order), eased at both ends.
/// 0 → 1 between `e0` and `e1`, straight — the spring already eases the value it's given.
@inline(__always) private func ramp(_ e0: CGFloat, _ e1: CGFloat, _ x: CGFloat) -> CGFloat {
    min(1, max(0, (x - e0) / (e1 - e0)))
}

/// A part that only one of the two forms has: it rides along with the glass and cross-fades —
/// opacity only, as the system's own placement changes do (no blur or scale of its own).
private struct Materialize: ViewModifier {
    let v: CGFloat
    func body(content: Content) -> some View {
        content.opacity(v)
            .allowsHitTesting(v > 0.5)
            .accessibilityHidden(v < 0.5)
    }
}

/// Places every part of the player from two spring values: `m` small, `h` pointer on the small
/// player. SwiftUI interpolates them, so the whole capsule morphs as one.
///
/// Built like iOS 26's tab-bar accessory changing placement: one spring, and every position is a
/// straight mix of the two layouts on that one value — the glass shrinks evenly from both ends
/// (its centre stays put) and the shared parts (disc, title, play, next) travel with it. Parts only
/// one form has stay pinned to the glass and cross-fade, overlapping a little.
/// The title is laid out at both widths and cross-faded, so it never re-truncates mid-morph.
struct FloatStage: View, Animatable {
    var m: CGFloat, h: CGFloat
    let g: FloatGeometry
    let canExpand: Bool
    let disc, title, smallTitle, artist, time, line: AnyView
    let ring, prev, play, next, utilities: AnyView
    let onExpand: () -> Void
    let onHover: (Bool) -> Void
    @Environment(\.palette) private var p
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    nonisolated var animatableData: AnimatablePair<CGFloat, CGFloat> {
        get { AnimatablePair(m, h) }
        set { m = newValue.first; h = newValue.second }
    }

    var body: some View {
        let W = g.width, sx = g.smallX, sy = g.smallY
        // Cross-fade: the full form's own parts are gone by 35 % (before the shrinking glass crowds
        // them), the small form's arrive from 30 %. The title hands over across the middle.
        let fullOnly = 1 - ramp(0, 0.35, m), smallOnly = ramp(0.3, 0.8, m)
        let titleOut = 1 - ramp(0.2, 0.6, m), titleIn = ramp(0.2, 0.6, m)
        // The glass: both ends and the height move on `m` alike, toward the centred small capsule.
        let gx = mix(0, sx, m), right = mix(W, sx + FloatGeometry.smallWidth, m)
        let gh = mix(FloatGeometry.fullHeight, FloatGeometry.smallHeight, m)
        let gy = FloatGeometry.fullHeight - gh, gw = right - gx
        // Shared parts travel.
        let disc = mix(40, 28, m), discX = gx + 8, discY = mix(8, sy + 8, m)
        let play = mix(36, 32, m), playX = mix(W / 2 - 18, sx + 214, m), playY = mix(10, sy + 6, m)
        let nextX = mix(W / 2 + 26, sx + 250, m), nextY = mix(12, sy + 6, m)
        let titleX = discX + disc + mix(12, 14, m), titleY = mix(8, sy + 14, m)
        let titleW = max(0, mix(g.columnWidth, FloatGeometry.smallTitleWidth, m))
        let morphing = m > 0.002 && m < 0.998

        ZStack(alignment: .topLeading) {
            glass
                .frame(width: gw, height: gh).offset(x: gx, y: gy)
                .onTapGesture { if m > 0.5 && canExpand { onExpand() } }
            Group {
                ring.modifier(Materialize(v: smallOnly)).frame(width: 36, height: 36)
                    .offset(x: discX + disc / 2 - 18, y: discY + disc / 2 - 18)
                self.disc.scaleEffect(disc / 48).frame(width: disc, height: disc).offset(x: discX, y: discY)
                    .allowsHitTesting(m < 0.5)
                titleLayer(title, laidOut: g.columnWidth, visible: titleW, opacity: titleOut)
                    .offset(x: titleX, y: titleY)
                titleLayer(smallTitle, laidOut: FloatGeometry.smallTitleWidth, visible: titleW, opacity: titleIn)
                    .allowsHitTesting(false)
                    .offset(x: titleX, y: titleY)
                // Leaves room for the time on its right (up to "88:88 / 88:88").
                artist.frame(width: max(0, g.columnWidth - 80), height: 13, alignment: .leading)
                    .modifier(Materialize(v: fullOnly)).offset(x: titleX, y: titleY + 18)
                time.frame(width: 120, height: 13, alignment: .trailing).modifier(Materialize(v: fullOnly))
                    .offset(x: titleX + g.columnWidth - 120, y: titleY + 18)
                line.frame(width: g.columnWidth, height: 13, alignment: .leading).modifier(Materialize(v: fullOnly))
                    .offset(x: titleX, y: titleY + 31)
                prev.modifier(Materialize(v: fullOnly)).frame(width: 32, height: 32)
                    .offset(x: playX - 8 - 32, y: playY + (play - 32) / 2)
                self.play.frame(width: play, height: play).offset(x: playX, y: playY)
                next.frame(width: 32, height: 32).offset(x: nextX, y: nextY)
                // Pinned to the glass's right end, so they leave with it instead of sliding across.
                utilities.frame(width: FloatGeometry.utilitiesWidth, height: 32, alignment: .trailing)
                    .modifier(Materialize(v: fullOnly))
                    .offset(x: right - 12 - FloatGeometry.utilitiesWidth, y: mix(12, sy + 6, m))
            }
            // Mid-morph nothing may poke outside the glass.
            .mask(alignment: .topLeading) {
                if morphing { Capsule().frame(width: gw, height: gh).offset(x: gx, y: gy) }
                else { Rectangle().frame(width: W + 400, height: 400).offset(x: -200, y: -300) }
            }
        }
        .frame(width: W, height: FloatGeometry.fullHeight, alignment: .topLeading)
        .onContinuousHover { phase in
            switch phase {
            case .active(let pt): onHover(CGRect(x: gx, y: gy, width: gw, height: gh).contains(pt))
            case .ended: onHover(false)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(m > 0.5 ? "Player, small" : "Player")
        // Clicking the small capsule brings the full one back; VoiceOver and keyboard users get it here.
        .accessibilityActions {
            if m > 0.5 && canExpand { Button("Show full player", action: onExpand) }
        }
    }

    /// The title laid out at one form's width and shown through the travelling width, its end
    /// softened rather than cut while the two cross-fade.
    private func titleLayer(_ v: AnyView, laidOut: CGFloat, visible: CGFloat, opacity: CGFloat) -> some View {
        v.frame(width: laidOut, height: 16, alignment: .leading)
            .frame(width: visible, height: 16, alignment: .leading)
            .mask(LinearGradient(stops: [.init(color: .black, location: 0),
                                         .init(color: .black, location: max(0, 1 - 12 / max(visible, 12))),
                                         .init(color: .black.opacity(ramp(laidOut - 12, laidOut, visible)), location: 1)],
                                 startPoint: .leading, endPoint: .trailing))
            .opacity(opacity)
            .allowsHitTesting(opacity > 0.5)
            .accessibilityHidden(opacity < 0.5)
    }

    /// Regular glass alone let busy covers show straight through the controls. A frosted,
    /// page-tinted layer under it keeps them legible over anything (HIG: legibility first) while
    /// the glass keeps its edge light and press response. Reduce Transparency: a solid capsule.
    /// Offscreen renders (FloatMorphFrames) can't draw materials: they get the solid capsule.
    static var solidForRenders = false

    @ViewBuilder private var glass: some View {
        let lit = Capsule().fill(.white.opacity(0.07 * h))
        if reduceTransparency || Self.solidForRenders {
            Capsule().fill(p.page).overlay(Capsule().strokeBorder(p.edgeSoft, lineWidth: 1)).overlay(lit)
        } else if #available(macOS 26.0, *) {
            Color.clear.glassEffect(.regular.interactive(), in: Capsule())
                .background(Capsule().fill(.thickMaterial))
                .background(Capsule().fill(p.page.opacity(p.scheme == .dark ? 0.55 : 0.5)))
                .overlay(lit)
        } else {
            Capsule().fill(.thickMaterial).overlay(lit)
        }
    }
}

/// A song's name and length (or just a time), floating just above the capsule.
private struct SongTip: View {
    let text: String, time: String?
    @Environment(\.palette) private var p
    var body: some View {
        HStack(spacing: 6) {
            Text(text).lineLimit(1).monospacedDigit()
            if let time { Text(time).monospacedDigit().opacity(0.65) }
        }
        .font(.system(size: 11.5, weight: .medium))
        .foregroundStyle(p.accentInk)
        .padding(.horizontal, 9).padding(.vertical, 5)
        .background(Capsule().fill(p.accent))
        .fixedSize()
    }
}

/// Elapsed / total time, beside the artist.
private struct PlayerTime: View {
    @EnvironmentObject var player: PlayerEngine
    @EnvironmentObject var clock: PlaybackClock
    @Environment(\.palette) private var p
    var body: some View {
        if player.current != nil {
            Text("\(PlayerControls.timeString(clock.time)) / \(PlayerControls.timeString(clock.duration))")
                .font(.system(size: 10.5).monospacedDigit()).foregroundStyle(p.muted).lineLimit(1)
        }
    }
}

/// The song's progress round the disc of the small player.
private struct ProgressRing: View {
    @EnvironmentObject var clock: PlaybackClock
    @Environment(\.palette) private var p
    var body: some View {
        ZStack {
            Circle().stroke(p.text.opacity(0.16), lineWidth: 2)
            Circle().trim(from: 0, to: clock.progress).stroke(p.text, style: StrokeStyle(lineWidth: 2, lineCap: .round))
                .rotationEffect(.degrees(-90))
        }
        .padding(1).accessibilityHidden(true)
    }
}

/// The album line: one piece per song at its real length. Pointing names each song; clicking
/// another song plays it. Pointing at the playing song widens it in place, like the Dock — it takes
/// 60 % of the line, the others squeeze, the line thickens 3 → 5 pt with a playhead — and a click or
/// drag on it jumps there, with the time shown above the player.
private struct AlbumLine: View {
    let width: CGFloat
    @ObservedObject var float: FloatState
    @EnvironmentObject var player: PlayerEngine
    @EnvironmentObject var clock: PlaybackClock
    @Environment(\.palette) private var p
    @State private var hoverPiece: Int?
    /// The playing song is widened, and `magX` is the pointer along the line while it is.
    @State private var mag = false
    @State private var magX: CGFloat?

    /// The run of queued songs from the playing one's album (the whole queue when it has no album).
    private var run: (tracks: [Track], current: Int, offset: Int)? {
        guard let cur = player.current else { return nil }
        let queue = player.queue, i = player.index
        guard let id = cur.albumID else { return ([cur], 0, i) }
        var lo = i, hi = i
        while lo > 0, queue[lo - 1].albumID == id { lo -= 1 }
        while hi + 1 < queue.count, queue[hi + 1].albumID == id { hi += 1 }
        return (Array(queue[lo...hi]), i - lo, lo)
    }

    var body: some View {
        if let run {
            let known = run.tracks.compactMap(\.duration).filter { $0 > 0 }
            // Songs without a known length take the average; with none known, all pieces are equal.
            let fallback = known.isEmpty ? 1 : known.reduce(0, +) / Double(known.count)
            let lengths = run.tracks.enumerated().map { i, t in
                CGFloat(i == run.current && clock.duration > 0 && !known.isEmpty ? clock.duration : (t.duration ?? fallback))
            }
            let mg: CGFloat = mag ? 1 : 0
            let pieces = AlbumPieces.layout(lengths, current: run.current, width: width, mg: mg)
            let cur = pieces[run.current]
            let curLength = clock.duration > 0 ? clock.duration : Double(lengths[run.current])
            ZStack(alignment: .topLeading) {
                ForEach(Array(run.tracks.enumerated()), id: \.offset) { i, t in
                    let f = pieces[i]
                    Button { if i != run.current { player.jump(to: run.offset + i) } } label: {
                        piece(i: i, current: run.current, thick: mix(3, 5, mg))
                            .frame(width: max(0, f.w), height: 13).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Song \(i + 1), \(t.title)\(i == run.current ? ", playing" : "")")
                    .offset(x: f.x)
                }
                if mag {
                    Circle().fill(p.text).frame(width: 9, height: 9)
                        .shadow(color: .black.opacity(0.25), radius: 1.5, y: 1)
                        .offset(x: cur.x + cur.w * clock.progress - 4.5, y: 2)
                        .transition(.scale(scale: 0.4).combined(with: .opacity))
                        .allowsHitTesting(false)
                    if let x = magX {
                        Capsule().fill(p.text.opacity(0.9)).frame(width: 1.5, height: 13)
                            .offset(x: x - 0.75).allowsHitTesting(false)
                    }
                    // Click or drag anywhere on the widened song to jump there.
                    Color.clear.contentShape(Rectangle())
                        .frame(width: cur.w + 16, height: 13)
                        .offset(x: cur.x - 8)
                        .gesture(DragGesture(minimumDistance: 0)
                            .onChanged { v in
                                float.dragging = true
                                let x = min(cur.x + cur.w, max(cur.x, v.location.x + cur.x - 8))
                                magX = x
                                player.seek(fraction: Double((x - cur.x) / max(1, cur.w)))
                            }
                            .onEnded { _ in float.dragging = false })
                        .accessibilityHidden(true)
                }
                // Keyboard and VoiceOver seek here (and in Controls ▸ Skip Ahead / Back).
                Color.clear.frame(width: 1, height: 1)
                    .accessibilityElement()
                    .accessibilityLabel("Playback position")
                    .accessibilityValue(PlayerControls.timeString(clock.time))
                    .accessibilityAdjustableAction { direction in
                        player.skip(by: direction == .increment ? 5 : -5)
                    }
            }
            .frame(width: width, height: 13, alignment: .topLeading)
            .animation(.spring(response: 0.32, dampingFraction: 1), value: mag)
            // Over the player: the time under the pointer on the widened song, else the name of
            // the song pointed at (instant, not a delayed tooltip).
            .overlay(alignment: .topLeading) {
                if mag, let x = magX {
                    SongTip(text: PlayerControls.timeString(Double((x - cur.x) / max(1, cur.w)) * curLength), time: nil)
                        .alignmentGuide(.leading) { d in d.width / 2 - x }
                        .offset(y: -67)
                        .allowsHitTesting(false)
                } else if let i = hoverPiece, run.tracks.indices.contains(i) {
                    let f = pieces[i]
                    SongTip(text: "\(i + 1). \(run.tracks[i].title)", time: PlayerControls.timeString(Double(lengths[i])))
                        .alignmentGuide(.leading) { d in d.width / 2 - (f.x + f.w / 2) }
                        .offset(y: -67)
                        .transition(.opacity)
                        .allowsHitTesting(false)
                        .id(i)
                }
            }
            .animation(Motion.hover, value: hoverPiece)
            .onAppear {
                switch ProcessInfo.processInfo.environment["CABIN_PLAYER"] {
                case "tip": hoverPiece = min(2, run.tracks.count - 1)
                case "mag":
                    mag = true
                    let wide = AlbumPieces.layout(lengths, current: run.current, width: width, mg: 1)[run.current]
                    magX = wide.x + wide.w * 0.7
                default: break
                }
            }
            .onContinuousHover { phase in
                guard !float.dragging else { return }
                guard case .active(let pt) = phase else { hoverPiece = nil; mag = false; magX = nil; return }
                hoverPiece = pieces.firstIndex { pt.x >= $0.x - 1 && pt.x <= $0.x + $0.w + 1 }
                // Widen on reaching the playing song; stay widened while the pointer is on it
                // (with a little slack at its ends so the edges don't flicker).
                let slack: CGFloat = mag ? 8 : 1
                if pt.x >= cur.x - slack, pt.x <= cur.x + cur.w + slack, !float.small {
                    mag = true
                    magX = min(cur.x + cur.w, max(cur.x, pt.x))
                } else { mag = false; magX = nil }
            }
        }
    }

    private func piece(i: Int, current: Int, thick: CGFloat) -> some View {
        Capsule().fill(i < current ? p.text : p.text.opacity(0.16))
            .overlay(alignment: .leading) {
                if i == current {
                    GeometryReader { g in Capsule().fill(p.text).frame(width: g.size.width * clock.progress) }
                }
            }
            .frame(height: thick).frame(maxHeight: .infinity)
    }
}

/// Where each song's piece sits along the album line (2 pt apart, widths by song length).
/// Magnified (`mg` 1), the playing song takes 60 % of the line and the others share the rest.
enum AlbumPieces {
    static func layout(_ lengths: [CGFloat], current: Int, width: CGFloat, mg: CGFloat) -> [(x: CGFloat, w: CGFloat)] {
        let gap: CGFloat = 2
        let avail = max(1, width - gap * CGFloat(lengths.count - 1))
        let total = max(1, lengths.reduce(0, +))
        let curW = lengths.count == 1 ? avail : mix(lengths[current] / total * avail, avail * 0.6, mg)
        let others = max(1, total - lengths[current]), rest = avail - curW
        var x: CGFloat = 0
        return lengths.enumerated().map { i, d in
            let w = i == current ? curW : d / others * rest
            defer { x += w + gap }
            return (x, w)
        }
    }
}

/// Spinning record with the album label in the middle. Spins only while playing, freezing at its
/// current angle on pause and resuming seamlessly.
///
/// Only the label turns — the grooves, gradient and spindle hole look identical at any angle — and
/// it turns on a Core Animation layer (`SpinningLabel`). The old 60 fps `TimelineView` rebuilt the
/// disc and laid out the whole window every frame for as long as music played (~20% CPU at idle,
/// and it made window resizing stutter).
private struct Vinyl: View {
    let cover: LinearGradient
    let artwork: NSImage?
    let artworkURL: URL?
    let spinning: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.displayScale) private var displayScale
    /// The label art fetched from `artworkURL` when no decoded `artwork` was handed in.
    @State private var remoteArt: NSImage?

    var body: some View {
        disc
            .overlay {
                SpinningLabel(image: labelImage, spinning: spinning && !reduceMotion)
                    .frame(width: 26, height: 26)
            }
            .overlay(Circle().fill(Color(white: 0.05)).frame(width: 6, height: 6))
            .frame(width: 48, height: 48)
            // The shadow sits on a static circle behind the disc, so it's never re-blurred.
            .background(Circle().fill(Color.black).shadow(color: .black.opacity(0.5), radius: 8, y: 4))
            .task(id: artworkURL) { await loadRemoteArt() }
    }

    /// The label (cover gradient + art, circle-clipped) rasterised once for the spinning layer.
    /// Re-rendered only when the cover changes — `body` doesn't run while the disc spins.
    @MainActor private var labelImage: CGImage? {
        let r = ImageRenderer(content: label)
        r.scale = displayScale
        return r.cgImage
    }

    private var label: some View {
        Circle().fill(cover)
            .overlay {
                if let art = artwork ?? remoteArt {
                    Image(nsImage: art).resizable().scaledToFill()
                }
            }
            .frame(width: 26, height: 26)
            .clipShape(Circle())
    }

    private var disc: some View {
        Circle()
            .fill(RadialGradient(colors: [Color(white: 0.10), Color(white: 0.04)],
                                 center: .center, startRadius: 2, endRadius: 24))
            .overlay(
                ForEach(0..<6) { i in
                    Circle().strokeBorder(Color.white.opacity(0.05), lineWidth: 1)
                        .padding(CGFloat(i) * 4 + 3)
                }
            )
    }

    private func loadRemoteArt() async {
        guard artwork == nil, let url = artworkURL else { remoteArt = nil; return }
        if let hit = ArtworkCache.remote(url) { remoteArt = hit; return }
        guard let (data, _) = try? await URLSession.shared.data(from: url) else { return }
        guard let img = await Task.detached(priority: .userInitiated, operation: {
            ArtworkCache.decode(data, maxPixel: 1600)
        }).value else { return }
        ArtworkCache.store(img, for: url)
        remoteArt = img
    }
}

/// A circular image turned by a repeating Core Animation rotation (4 s per revolution, clockwise).
/// Pausing banks the current angle so the next spin resumes from it.
private struct SpinningLabel: NSViewRepresentable {
    var image: CGImage?
    var spinning: Bool

    func makeNSView(context: Context) -> LabelView { LabelView() }
    func updateNSView(_ v: LabelView, context: Context) { v.update(image: image, spinning: spinning) }

    final class LabelView: NSView {
        private static let period: CFTimeInterval = 4
        private let label = CALayer()
        private var spinning = false
        private var angle: CGFloat = 0                 // radians banked before the current spin
        private var spinStart: CFTimeInterval = 0

        override init(frame: NSRect) {
            super.init(frame: frame)
            wantsLayer = true
            label.contentsGravity = .resizeAspectFill
            label.masksToBounds = true
            layer?.addSublayer(label)
        }
        required init?(coder: NSCoder) { fatalError() }

        override func layout() {
            super.layout()
            CATransaction.begin(); CATransaction.setDisableActions(true)
            label.bounds = bounds
            label.position = CGPoint(x: bounds.midX, y: bounds.midY)
            label.cornerRadius = bounds.width / 2
            CATransaction.commit()
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if window != nil, spinning, label.animation(forKey: "spin") == nil { startSpin() }
        }

        func update(image: CGImage?, spinning: Bool) {
            CATransaction.begin(); CATransaction.setDisableActions(true)
            label.contents = image
            CATransaction.commit()
            guard spinning != self.spinning else { return }
            self.spinning = spinning
            if spinning { startSpin() } else { stopSpin() }
        }

        private func startSpin() {
            spinStart = CACurrentMediaTime()
            let a = CABasicAnimation(keyPath: "transform.rotation.z")
            a.fromValue = angle
            a.toValue = angle - 2 * .pi                // negative = clockwise (y-up layer space)
            a.duration = Self.period
            a.repeatCount = .infinity
            label.add(a, forKey: "spin")
        }

        private func stopSpin() {
            let turns = (CACurrentMediaTime() - spinStart) / Self.period
            angle -= CGFloat(turns.truncatingRemainder(dividingBy: 1)) * 2 * .pi
            CATransaction.begin(); CATransaction.setDisableActions(true)
            label.transform = CATransform3DMakeRotation(angle, 0, 0, 1)
            label.removeAnimation(forKey: "spin")
            CATransaction.commit()
        }
    }
}

/// Speaker icon (level-aware) + a thin draggable volume bar.
private struct VolumeControl: View {
    @EnvironmentObject var player: PlayerEngine
    @Environment(\.palette) private var p
    @State private var sliderHover = false

    private var icon: String {
        if player.volume <= 0.001 { return "speaker.slash.fill" }
        if player.volume < 0.34 { return "speaker.wave.1.fill" }
        if player.volume < 0.67 { return "speaker.wave.2.fill" }
        return "speaker.wave.3.fill"
    }

    var body: some View {
        HStack(spacing: Space.s2) {
            Button {
                player.volume = player.volume > 0 ? 0 : 0.8
            } label: {
                Image(systemName: icon).font(.uiBody).foregroundStyle(p.muted)
                    .contentTransition(.symbolEffect(.replace))
                    .frame(width: 18, height: 18)
                    .frame(width: 28, height: 28).contentShape(Circle())
                    .padding(.horizontal, -5)          // the well overhangs; the row keeps its spacing
            }.buttonStyle(.well)
                .tip(player.volume <= 0.001 ? "Unmute" : "Mute")

            GeometryReader { geo in
                let bar: CGFloat = sliderHover ? 6 : 4
                ZStack(alignment: .leading) {
                    Capsule().fill(p.text.opacity(sliderHover ? 0.2 : 0.14)).frame(height: bar)
                    Capsule().fill(p.text).frame(width: geo.size.width * player.volume, height: bar)
                }
                .animation(Motion.hover, value: sliderHover)
                .frame(maxHeight: .infinity)
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 0).onChanged { v in
                        player.volume = min(1, max(0, v.location.x / geo.size.width))
                    }
                )
            }
            .frame(width: 72, height: 20)
            .onHover { sliderHover = $0 }
            .accessibilityElement()
            .accessibilityLabel("Volume")
            .accessibilityValue("\(Int(player.volume * 100)) percent")
            .accessibilityAdjustableAction { direction in
                switch direction {
                case .increment: player.volume = min(1, player.volume + 0.05)
                case .decrement: player.volume = max(0, player.volume - 0.05)
                @unknown default: break
                }
            }
            .onScrollWheel { dx, dy, precise, _ in
                let raw = abs(dx) >= abs(dy) ? dx : -dy
                player.volume = PlayerControls.scrollNudge(base: player.volume, raw: raw, precise: precise, divisor: PlayerControls.volumeDivisor)
            }
        }
    }
}

/// A small spinner for inside a prominent (light-filled) button while playback is loading. The
/// system spinner takes its colour from the appearance, not `tint` — light grey in dark mode,
/// invisible on the white button — so it's drawn in the opposite scheme to read as the button's ink.
struct ButtonSpinner: View {
    @Environment(\.palette) private var p
    var body: some View {
        ProgressView().progressViewStyle(.circular).controlSize(.small)
            .environment(\.colorScheme, p.scheme == .dark ? .light : .dark)
            .accessibilityLabel("Loading")
    }
}

// MARK: - Hover well

/// The player's icon buttons are bare glyphs on the glass. Pointing at one fills a soft round well
/// behind it (the TIDAL / Music pattern), pressing deepens it and sinks the glyph a touch.
/// `on` keeps a faint well for a toggle that's switched on (Up Next open). Disabled: no well.
struct WellButtonStyle: ButtonStyle {
    var on = false
    /// QA: CABIN_PLAYER=wells draws every well as if pointed at (no synthetic hover needed).
    static let qaShowAll = ProcessInfo.processInfo.environment["CABIN_PLAYER"] == "wells"
    func makeBody(configuration: Configuration) -> some View { WellBody(configuration: configuration, on: on) }

    private struct WellBody: View {
        let configuration: Configuration
        let on: Bool
        @Environment(\.palette) private var p
        @Environment(\.isEnabled) private var enabled
        @State private var hovering = false

        private var fill: Double {
            guard enabled else { return 0 }
            if configuration.isPressed { return 0.16 }
            if hovering || WellButtonStyle.qaShowAll { return 0.09 }
            return on ? 0.07 : 0
        }

        var body: some View {
            configuration.label
                .background(Circle().fill(p.text.opacity(fill)))
                .scaleEffect(configuration.isPressed ? Press.small : 1)
                .animation(configuration.isPressed ? Motion.pressIn : Motion.pressOut, value: configuration.isPressed)
                .animation(Motion.hover, value: hovering)
                .animation(Motion.hover, value: on)
                .onHover { hovering = $0 }
                .modifier(LinkCursor())
        }
    }
}

extension ButtonStyle where Self == WellButtonStyle {
    static var well: WellButtonStyle { .init() }
    static func well(on: Bool) -> WellButtonStyle { .init(on: on) }
}

/// The same well for a control that isn't a SwiftUI Button (the system AirPlay picker).
private struct HoverWell: ViewModifier {
    @Environment(\.palette) private var p
    @State private var hovering = false
    func body(content: Content) -> some View {
        content
            .background(Circle().fill(p.text.opacity(hovering || WellButtonStyle.qaShowAll ? 0.09 : 0)))
            .animation(Motion.hover, value: hovering)
            .onHover { hovering = $0 }
    }
}
