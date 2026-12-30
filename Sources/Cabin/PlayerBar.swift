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
/// Three states, the size changes driven by a `Motion.fluid` spring so a change can turn round mid-way:
///   • idle — nothing loaded yet (on launch): one fixed state, like Apple Music's logo bar — a quiet
///     Cabin mark where the disc goes, no song text, ◀ ▶ dimmed. Play picks up where you left off.
///   • full — disc + song + album line · ◀ ▶︎ ▶ on the window's centre line · favourite, volume, AirPlay, Up Next
///   • small — shrinks when you scroll down a page (Apple's minimise-on-scroll, never on a timer);
///     grows back on scroll up or a click. Always small in a window too narrow for the full one.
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

    var body: some View {
        let g = FloatGeometry(width: width)
        let m: CGFloat = small ? 1 : 0
        let h: CGFloat = float.hovering && small ? 1 : 0
        FloatStage(m: m, h: h, g: g, canExpand: !forcedSmall,
                   disc: AnyView(disc), title: AnyView(titleView), artist: AnyView(artistView),
                   time: AnyView(PlayerTime()), line: AnyView(AlbumLine(width: g.columnWidth, float: float)),
                   ring: AnyView(ProgressRing()), prev: AnyView(prevButton), play: AnyView(playButton),
                   next: AnyView(nextButton), utilities: AnyView(utilities), expand: AnyView(expandButton),
                   onExpand: { expand() }, onHover: { float.hovering = $0 })
            .id(reduceMotion ? "\(m)" : "stage")          // Reduce Motion: nothing travels; the states cross-fade
            .transition(.opacity)
            .animation(reduceMotion ? .easeOut(duration: 0.2) : Motion.fluid, value: m)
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
                if !on { float.small = false }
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

    private var expandButton: some View {
        Button { expand() } label: {
            Image(systemName: "chevron.up").font(.system(size: 12, weight: .semibold)).foregroundStyle(p.text)
                .frame(width: 32, height: 32).contentShape(Circle())
        }.buttonStyle(.well).tip("Show full player")
    }

    private func expand() { float.small = false; float.scrollRun = 0 }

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
@MainActor final class FloatState: ObservableObject {
    @Published var small = false
    @Published var hovering = false
    static let forceIdle = ProcessInfo.processInfo.environment["CABIN_PLAYER"] == "idle"
    /// A seek drag is in progress — the player doesn't shrink under it.
    var dragging = false
    /// Off on screens that don't scroll vertically (the crate).
    var shrinksOnScroll = true
    var scrollRun: CGFloat = 0
    private var monitor: Any?

    func install() {
        guard monitor == nil else { return }
        // QA hook for captures: CABIN_PLAYER=small | hover | tip (a song name) | mag (magnifier).
        switch ProcessInfo.processInfo.environment["CABIN_PLAYER"] {
        case "small": small = true
        case "hover": small = true; hovering = true
        default: break
        }
        // Scrolling a page down shrinks the player, scrolling up brings it back (Apple's
        // minimise-on-scroll). Not while the pointer is on the player or mid-drag.
        monitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] e in
            self?.scrolled(e); return e
        }
    }
    func uninstall() { monitor.map(NSEvent.removeMonitor); monitor = nil }

    private func scrolled(_ e: NSEvent) {
        guard shrinksOnScroll, !hovering, !dragging, !(e.window is NSPanel),
              abs(e.scrollingDeltaY) > abs(e.scrollingDeltaX) else { return }
        let dy = e.scrollingDeltaY * (e.hasPreciseScrollingDeltas ? 1 : 8)
        if dy < 0 {                         // moving down the page
            scrollRun = max(0, scrollRun) - dy
            if scrollRun > 24, !small { small = true }
        } else if dy > 0 {
            scrollRun = min(0, scrollRun) - dy
            if scrollRun < -8, small { small = false }
        }
    }
}

/// Fixed geometry of the capsule, in points (Cabin Design Guidelines ▸ Floating player).
struct FloatGeometry {
    static let fullHeight: CGFloat = 56, smallHeight: CGFloat = 44, smallWidth: CGFloat = 288
    static let minFull: CGFloat = 620
    static let utilitiesWidth: CGFloat = 224
    let width: CGFloat

    /// The left column (disc + song) mirrors the right one so play sits on the centre line.
    var side: CGFloat { (width - 8 - 12 - 116 - 2 * 20) / 2 }
    var columnX: CGFloat { 60 }
    var columnWidth: CGFloat { side - 52 }
    var smallX: CGFloat { (width - Self.smallWidth) / 2 }
    var smallY: CGFloat { Self.fullHeight - Self.smallHeight }
}

private extension View {
    @ViewBuilder func compositingGroup(_ on: Bool) -> some View {
        if on { compositingGroup() } else { self }
    }
}

@inline(__always) private func mix(_ a: CGFloat, _ b: CGFloat, _ t: CGFloat) -> CGFloat { a + (b - a) * t }
/// 0 → 1 between `e0` and `e1` (either order), eased at both ends.
@inline(__always) private func smoothstep(_ e0: CGFloat, _ e1: CGFloat, _ x: CGFloat) -> CGFloat {
    let t = min(1, max(0, (x - e0) / (e1 - e0))); return t * t * (3 - 2 * t)
}

/// Fading *into* the glass, not just fading: opacity, a little blur and scale together.
private struct Materialize: ViewModifier {
    let v: CGFloat
    /// Flatten the content first so the fade and blur run on one layer, not on each of its parts.
    /// The album line needs it: blurring its many pieces one by one cost 10 ms a frame in the
    /// window server mid-morph (84 of 720 frames late at 144 Hz → 2).
    var flatten = false
    func body(content: Content) -> some View {
        content.compositingGroup(flatten).opacity(v).blur(radius: (1 - v) * 5).scaleEffect(0.9 + 0.1 * v)
            .allowsHitTesting(v > 0.5)
            .accessibilityHidden(v < 0.5)
    }
}

/// Places every part of the player from two spring values: `m` small, `h` pointer on the small
/// player. SwiftUI interpolates them, so the whole capsule morphs as one.
struct FloatStage: View, Animatable {
    var m: CGFloat, h: CGFloat
    let g: FloatGeometry
    let canExpand: Bool
    let disc, title, artist, time, line: AnyView
    let ring, prev, play, next, utilities, expand: AnyView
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
        let lift = -2 * h
        let fullOnly = smoothstep(0.45, 0.05, m), column = smoothstep(0.4, 0.05, m)
        let smallOnly = smoothstep(0.55, 0.9, m)
        // Shared parts travel.
        let disc = mix(40, 28, m), discX = mix(8, sx + 8, m), discY = mix(8, sy + 8, m) + lift
        let play = mix(36, 32, m), playX = mix(W / 2 - 18, sx + 214, m), playY = mix(10, sy + 6, m) + lift
        let nextX = mix(W / 2 + 26, sx + 250, m), nextY = mix(12, sy + 6, m) + lift, nextR = nextX + 32
        let titleX = discX + disc + mix(12, 14, m), titleY = mix(8, sy + 14, m) + lift
        // The glass hugs what's inside: 8 pt before the disc, just past the last visible button.
        let gh = mix(FloatGeometry.fullHeight, FloatGeometry.smallHeight, m)
        let gx = discX - 8, gy = FloatGeometry.fullHeight - gh + lift
        let right = mix(W, nextR + 6, smoothstep(0, 0.6, m)) + 36 * h * (canExpand ? 1 : 0)
        let gw = right - gx
        let morphing = m > 0.002 && m < 0.998

        ZStack(alignment: .topLeading) {
            glass
                .frame(width: gw, height: gh).offset(x: gx, y: gy)
                .onTapGesture { if m > 0.5 { onExpand() } }
            Group {
                ring.modifier(Materialize(v: smallOnly)).frame(width: 36, height: 36)
                    .offset(x: discX + disc / 2 - 18, y: discY + disc / 2 - 18)
                self.disc.scaleEffect(disc / 48).frame(width: disc, height: disc).offset(x: discX, y: discY)
                    .allowsHitTesting(m < 0.5)
                title.frame(width: max(0, mix(g.columnWidth, 152, m)), height: 16, alignment: .leading)
                    .offset(x: titleX, y: titleY)
                    .allowsHitTesting(m < 0.5)
                // Leaves room for the time on its right (up to "88:88 / 88:88").
                artist.frame(width: max(0, g.columnWidth - 80), height: 13, alignment: .leading)
                    .modifier(Materialize(v: column)).offset(x: titleX, y: 26)
                time.frame(width: 120, height: 13, alignment: .trailing).modifier(Materialize(v: column))
                    .offset(x: titleX + g.columnWidth - 120, y: 26)
                line.frame(width: g.columnWidth, height: 13, alignment: .leading).modifier(Materialize(v: column, flatten: true))
                    .offset(x: titleX, y: 39)
                prev.modifier(Materialize(v: fullOnly)).frame(width: 32, height: 32)
                    .offset(x: playX - 8 - 32, y: playY + (play - 32) / 2)
                self.play.frame(width: play, height: play).offset(x: playX, y: playY)
                next.frame(width: 32, height: 32).offset(x: nextX, y: nextY)
                utilities.frame(width: FloatGeometry.utilitiesWidth, height: 32, alignment: .trailing)
                    .modifier(Materialize(v: fullOnly))
                    .offset(x: mix(W - 12 - FloatGeometry.utilitiesWidth, nextR + 20, m), y: mix(12, sy + 6, m) + lift)
                if canExpand {
                    expand.modifier(Materialize(v: h * smallOnly)).frame(width: 32, height: 32)
                        .offset(x: nextR + 4 + 18 * (1 - h), y: nextY)
                }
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
        // The expand button only shows under the pointer; VoiceOver and keyboard users get it here.
        .accessibilityActions {
            if m > 0.5 && canExpand { Button("Show full player", action: onExpand) }
        }
    }

    /// Regular glass alone let busy covers show straight through the controls. A frosted,
    /// page-tinted layer under it keeps them legible over anything (HIG: legibility first) while
    /// the glass keeps its edge light and press response. Reduce Transparency: a solid capsule.
    @ViewBuilder private var glass: some View {
        let lit = Capsule().fill(.white.opacity(0.07 * h))
        if reduceTransparency {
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
struct AlbumLine: View {
    let width: CGFloat
    @ObservedObject var float: FloatState
    @EnvironmentObject var player: PlayerEngine
    @EnvironmentObject var clock: PlaybackClock
    @Environment(\.palette) private var p
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// The song under the pointer — exactly the one a click there would play (or the playing one).
    @State private var hoverPiece: Int?
    /// The playing song is widened, and `magX` is the pointer along the line while it is.
    @State private var mag = false
    @State private var magX: CGFloat?
    /// `mag` as it is on screen this frame — mid-spring too — so clicks and hover read the line
    /// where it's drawn, not where it's heading.
    @State private var drawn = DrawnMag()
    /// What the press under way does, decided where it went down (at `pressStart`). A press
    /// SwiftUI cancels never ends, so a new start point means a new press, never a stale decision.
    @State private var press: AlbumHit?
    @State private var pressStart: CGFloat?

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
                        piece(i: i, current: run.current, thick: mix(3, 5, mg), state: pieceState(i, current: run.current))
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
                }
                // One hit area for the whole line (the song buttons under it stay for VoiceOver).
                // A press on the playing song — widened or not, and while the spring is still
                // moving — clicks or drags to a point in it; a press on another song plays it.
                Color.clear.contentShape(Rectangle())
                    .frame(width: width, height: 13)
                    .gesture(DragGesture(minimumDistance: 0)
                        .onChanged { v in
                            let now = drawnPieces(lengths, current: run.current)
                            if press == nil || pressStart != v.startLocation.x {
                                press = AlbumPieces.hit(v.startLocation.x, pieces: now, current: run.current,
                                                        slack: mix(1, 8, drawn.mg))
                                pressStart = v.startLocation.x
                            }
                            guard case .seek = press else { return }
                            float.dragging = true
                            if !float.small { mag = true }
                            let c = now[run.current]
                            let x = min(c.x + c.w, max(c.x, v.location.x))
                            magX = x
                            player.seek(fraction: Double((x - c.x) / max(1, c.w)))
                        }
                        .onEnded { v in
                            // Like a button: plays only if released on the same song.
                            if case .play(let i) = press,
                               AlbumPieces.hit(v.location.x, pieces: drawnPieces(lengths, current: run.current),
                                               current: run.current, slack: mix(1, 8, drawn.mg)) == .play(i) {
                                player.jump(to: run.offset + i)
                            }
                            press = nil; pressStart = nil
                            float.dragging = false
                        })
                    .accessibilityHidden(true)
                // Keyboard and VoiceOver seek here (and in Controls ▸ Skip Ahead / Back).
                Color.clear.frame(width: 1, height: 1)
                    .accessibilityElement()
                    .accessibilityLabel("Playback position")
                    .accessibilityValue(PlayerControls.timeString(clock.time))
                    .accessibilityAdjustableAction { direction in
                        player.skip(by: direction == .increment ? 5 : -5)
                    }
            }
            .modifier(DrawnMagProbe(mg: mg, box: drawn))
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
            .animation(reduceMotion ? nil : Motion.hover, value: hoverPiece)
            .onAppear {
                switch ProcessInfo.processInfo.environment["CABIN_PLAYER"] {
                case "tip": hoverPiece = min(2, run.tracks.count - 1)
                case let v? where v.hasPrefix("tip"): hoverPiece = Int(v.dropFirst(3)).map { min($0, run.tracks.count - 1) }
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
                // Read through the line as drawn: coming back to a song still shrinking from
                // widened finds it where it's seen, not where it's heading.
                let now = drawnPieces(lengths, current: run.current), here = now[run.current]
                // The same map a click reads, so what's lit (and named) is what a click plays.
                hoverPiece = AlbumPieces.target(pt.x, pieces: now, current: run.current, slack: mix(1, 8, drawn.mg))
                // Widen on reaching the playing song; stay widened while the pointer is on it
                // (with a little slack at its ends so the edges don't flicker).
                let slack: CGFloat = mag ? 8 : 1
                if pt.x >= here.x - slack, pt.x <= here.x + here.w + slack, !float.small {
                    mag = true
                    magX = min(cur.x + cur.w, max(cur.x, pt.x))
                } else { mag = false; magX = nil }
            }
        }
    }

    /// The pieces where they are on screen this frame.
    private func drawnPieces(_ lengths: [CGFloat], current: Int) -> [(x: CGFloat, w: CGFloat)] {
        AlbumPieces.layout(lengths, current: current, width: width, mg: drawn.mg)
    }

    /// Another song under the pointer is lit; held down, it's pressed. The playing song keeps its
    /// own magnifier.
    private func pieceState(_ i: Int, current: Int) -> PieceState {
        guard i != current else { return .rest }
        if case .play(let j) = press, j == i { return .pressed }
        return hoverPiece == i ? .hover : .rest
    }

    private func piece(i: Int, current: Int, thick: CGFloat, state: PieceState) -> some View {
        // Hover: the piece brightens and lifts (a 1 pt soft rim each side); pressed: a step back
        // from that, so a click visibly lands. Only opacities animate, over a quick macOS-like
        // ease (none with Reduce Motion) — never the geometry, which the magnifier's spring and the
        // click map own.
        let ease: Animation? = reduceMotion ? nil : .easeInOut(duration: 0.14)
        let rim: Double = state == .hover ? 1 : state == .pressed ? 0.55 : 0
        let lift: Double = state == .hover ? (i < current ? 0 : 0.34) : state == .pressed ? (i < current ? 0 : 0.16) : 0
        return ZStack {
            Capsule().fill(p.text.opacity(0.3)).frame(height: thick + 2)
                .animation(ease) { $0.opacity(rim) }
            Capsule().fill(i < current ? p.text : p.text.opacity(0.16))
                .overlay(Capsule().fill(p.text).animation(ease) { $0.opacity(lift) })
                .overlay(alignment: .leading) {
                    if i == current {
                        GeometryReader { g in Capsule().fill(p.text).frame(width: g.size.width * clock.progress) }
                    }
                }
                .frame(height: thick)
        }
        .frame(maxHeight: .infinity)
    }
}

/// Holds the album line's magnification as last drawn. Not observed: written while drawing, read
/// on hover and click. Locked, since SwiftUI may evaluate geometry effects off the main thread.
final class DrawnMag: @unchecked Sendable {
    private let lock = NSLock()
    private var value: CGFloat = 0
    var mg: CGFloat {
        get { lock.withLock { value } }
        set { lock.withLock { value = newValue } }
    }
}

/// Reports the in-between values of the magnify spring to `box`, frame by frame. The pieces move
/// by the same spring and `AlbumPieces.layout` is linear in `mg`, so laying them out at `box.mg`
/// gives exactly the geometry on screen.
///
/// A geometry effect (identity transform), not a plain modifier: SwiftUI never calls the `body` of
/// a modifier that only returns its content, so the old probe never ran and `box` stayed at 0 —
/// every click and hover was read through the line at rest while it was drawn widened.
/// `effectValue` runs for every frame drawn, mid-spring included.
private struct DrawnMagProbe: GeometryEffect {
    var mg: CGFloat
    let box: DrawnMag
    nonisolated var animatableData: CGFloat {
        get { mg }
        set { mg = newValue }
    }
    nonisolated func effectValue(size: CGSize) -> ProjectionTransform {
        box.mg = mg
        return ProjectionTransform()
    }
}

/// How a song's piece on the album line is drawn.
enum PieceState: Equatable { case rest, hover, pressed }

/// What a press on the album line lands on.
enum AlbumHit: Equatable {
    /// A point in the playing song, 0…1.
    case seek(Double)
    /// Another song, by its index in the line.
    case play(Int)
    case none
}

/// Where each song's piece sits along the album line (2 pt apart, widths by song length).
/// Magnified (`mg` 1), the playing song takes 60 % of the line and the others share the rest.
enum AlbumPieces {
    /// What `x` lands on, read through `pieces` (the geometry drawn): the playing song, and
    /// `slack` pt past its ends, seeks in it; another song's piece, or the gap beside it, plays it.
    static func hit(_ x: CGFloat, pieces: [(x: CGFloat, w: CGFloat)], current: Int, slack: CGFloat) -> AlbumHit {
        guard pieces.indices.contains(current) else { return .none }
        let cur = pieces[current]
        if x >= cur.x - slack, x <= cur.x + cur.w + slack {
            return .seek(Double(min(1, max(0, (x - cur.x) / max(1, cur.w)))))
        }
        if let i = pieces.firstIndex(where: { x >= $0.x - 1 && x <= $0.x + $0.w + 1 }) { return .play(i) }
        return .none
    }

    /// The song under the pointer at `x`: the one a click there would play, the playing one where a
    /// click seeks, nil off the line. Hover reads this, clicks read `hit`, so they never disagree.
    static func target(_ x: CGFloat, pieces: [(x: CGFloat, w: CGFloat)], current: Int, slack: CGFloat) -> Int? {
        switch hit(x, pieces: pieces, current: current, slack: slack) {
        case .seek: return current
        case .play(let i): return i
        case .none: return nil
        }
    }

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
