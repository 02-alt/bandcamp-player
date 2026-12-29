import SwiftUI
import AppKit
import QuartzCore
import CabinCore

/// The queued run of songs from the playing one's album (the whole queue when it has no album).
struct AlbumRun {
    let tracks: [Track]
    let current: Int
    /// Queue position of `tracks[0]`.
    let offset: Int

    @MainActor static func of(_ player: PlayerEngine) -> AlbumRun? {
        guard let cur = player.current else { return nil }
        let queue = player.queue, i = player.index
        guard let id = cur.albumID else { return AlbumRun(tracks: [cur], current: 0, offset: i) }
        var lo = i, hi = i
        while lo > 0, queue[lo - 1].albumID == id { lo -= 1 }
        while hi + 1 < queue.count, queue[hi + 1].albumID == id { hi += 1 }
        return AlbumRun(tracks: Array(queue[lo...hi]), current: i - lo, offset: lo)
    }

    /// Each song's length for the line. Songs without a known length take the average; with none
    /// known, all are equal. The playing song uses the player's duration once it's known.
    func lengths(playingDuration: Double) -> [CGFloat] {
        let known = tracks.compactMap(\.duration).filter { $0 > 0 }
        let fallback = known.isEmpty ? 1 : known.reduce(0, +) / Double(known.count)
        return tracks.enumerated().map { i, t in
            CGFloat(i == current && playingDuration > 0 && !known.isEmpty ? playingDuration : (t.duration ?? fallback))
        }
    }
}

/// The player bar's album line for whatever is playing. Albums of up to `LongAlbumLine.limit`
/// songs get the line as it always was (`AlbumLine`); longer ones, where each song would be a
/// hairline, get `LongAlbumLine`.
struct PlayerAlbumLine: View {
    let width: CGFloat
    @ObservedObject var float: FloatState
    @EnvironmentObject var player: PlayerEngine

    var body: some View {
        if let run = AlbumRun.of(player), run.tracks.count > LongAlbumLine.limit {
            LongAlbumLine(width: width, run: run, float: float)
        } else {
            AlbumLine(width: width, float: float)
        }
    }
}

/// The album line for albums of more than 25 songs.
///
/// At rest it's one calm progress line for the playing song, with "4 of 64" at its end. Pointing at
/// it grows it into the whole album with Dock-style magnification: songs near the pointer widen
/// (up to about 20 pt) and the one under the pointer is named above the player. The playing song
/// stays wide under the pointer, so a click or drag on it seeks straight away; a click on another
/// song plays it. When the pointer leaves, it folds back into the single line.
///
/// Drawn in one `Canvas` (one layer, whatever the song count) from `DockLineModel`, whose springs
/// are the ones the rest of the bar uses (0.32 s critically damped widen, `Motion.fluid` grow).
/// Hover and clicks read the model's values, so they always see the line exactly as it's drawn.
struct LongAlbumLine: View {
    static let limit = 25

    let width: CGFloat
    let run: AlbumRun
    @ObservedObject var float: FloatState
    @EnvironmentObject var player: PlayerEngine
    @EnvironmentObject var clock: PlaybackClock
    @Environment(\.palette) private var p
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @StateObject private var m = DockLineModel()
    /// What the press under way does, decided where it went down (at `pressStart`).
    @State private var press: AlbumHit?
    @State private var pressStart: CGFloat?

    /// The hit area reaches a little past the line (like the mockup's), so following the line
    /// with the pointer doesn't fall off it.
    private static let padX: CGFloat = 4, padTop: CGFloat = 5, hitHeight: CGFloat = 22

    var body: some View {
        let lengths = run.lengths(playingDuration: clock.duration)
        let n = run.tracks.count, cur = run.current
        let labelW = Self.labelWidth(n)
        let lay = m.layout(lengths, current: cur, width: width, labelW: labelW)
        let progress = CGFloat(clock.progress)
        let curLength = clock.duration > 0 ? clock.duration : Double(lengths[cur])
        let seek = m.seekPoint(lay, current: cur)

        ZStack(alignment: .topLeading) {
            if m.atRest {
                // At rest, two plain capsules: a clock tick only moves the fill's edge (a Canvas
                // would be redrawn whole on every tick).
                ZStack(alignment: .leading) {
                    Capsule().fill(p.text.opacity(0.16)).frame(width: width - labelW, height: 3)
                    Capsule().fill(p.text).frame(width: (width - labelW) * progress, height: 3)
                }
                .frame(height: 13)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            } else {
                canvas(lay, current: cur, progress: progress, seekX: seek?.x)
            }
            Text("\(cur + 1) of \(n)")
                .font(.system(size: 10).monospacedDigit()).foregroundStyle(p.muted).lineLimit(1)
                .frame(width: labelW, height: 13, alignment: .trailing)
                .offset(x: width - labelW)
                .opacity(lay.label)
                .accessibilityHidden(true)
            Color.clear.contentShape(Rectangle())
                .frame(width: width + 2 * Self.padX, height: Self.hitHeight)
                .offset(x: -Self.padX, y: -Self.padTop)
                .onContinuousHover { phase in
                    guard !m.dragging else { return }
                    switch phase {
                    case .active(let pt) where !float.small: m.pointer(pt.x - Self.padX)
                    default: m.leave()
                    }
                }
                .gesture(DragGesture(minimumDistance: 0)
                    .onChanged { v in
                        let start = v.startLocation.x - Self.padX
                        if press == nil || pressStart != start {
                            press = m.press(at: start)
                            pressStart = start
                        }
                        guard case .seek = press, let f = m.drag(to: v.location.x - Self.padX) else { return }
                        float.dragging = true
                        player.seek(fraction: Double(f))
                    }
                    .onEnded { v in
                        let x = v.location.x - Self.padX
                        // Like a button: plays only if released on the same song.
                        if case .play(let i) = press, m.target(at: x) == i { player.jump(to: run.offset + i) }
                        press = nil; pressStart = nil
                        float.dragging = false
                        m.endDrag(at: x, inside: v.location.y >= 0 && v.location.y <= Self.hitHeight
                                  && x >= -Self.padX && x <= width + Self.padX)
                    })
                .accessibilityHidden(true)
            LongLineAccessibility(titles: run.tracks.map(\.title), current: cur, offset: run.offset, width: width)
                .equatable()
        }
        .frame(width: width, height: 13, alignment: .topLeading)
        // Over the player: the time under the pointer on the playing song, else the name of the
        // song pointed at.
        // (Centred on a point by a zero-width frame: the tip is fixed-size, so it overflows it evenly.)
        .overlay(alignment: .topLeading) {
            if let seek {
                SongTip(text: PlayerControls.timeString(Double(seek.fraction) * curLength), time: nil)
                    .frame(width: 0).offset(x: seek.x, y: -67)
                    .allowsHitTesting(false)
            } else if let i = m.hover, lay.pieces.indices.contains(i) {
                let f = lay.pieces[i]
                SongTip(text: "\(i + 1). \(run.tracks[i].title)", time: PlayerControls.timeString(Double(lengths[i])))
                    .frame(width: 0).offset(x: f.x + f.w / 2, y: -67)
                    .transition(.opacity)
                    .allowsHitTesting(false)
                    .id(i)
            }
        }
        .animation(reduceMotion ? nil : Motion.hover, value: m.hover)
        .onChange(of: DockLineModel.Inputs(lengths: lengths, current: cur, width: width, labelW: labelW,
                                           reduceMotion: reduceMotion), initial: true) { _, new in
            m.sync(new)
        }
        .onChange(of: float.small) { _, small in if small { m.leave() } }
        .onDisappear { m.stop() }
        .task { await qaHook(lengths: lengths, current: cur, labelW: labelW) }
    }

    /// Room for "n of n" at the line's end (its widest form, so the line doesn't shift as songs
    /// change), and 8 pt between it and the line.
    private static func labelWidth(_ n: Int) -> CGFloat {
        let font = NSFont.monospacedDigitSystemFont(ofSize: 10, weight: .regular)
        let w = ("\(n) of \(n)" as NSString).size(withAttributes: [.font: font]).width
        return max(40, ceil(w) + 8)
    }

    private func canvas(_ lay: DockLineModel.Drawn, current cur: Int, progress: CGFloat, seekX: CGFloat?) -> some View {
        let text = p.text
        let lit = m.hover, pressed: Int? = { if case .play(let i) = press { return i }; return nil }()
        let headScale = m.headVisible
        // The canvas reaches past the line so the playhead and rims aren't clipped at its ends.
        let pad: CGFloat = 6
        return Canvas { ctx, _ in
            ctx.translateBy(x: pad, y: 0)
            let th = lay.thick, top = (13 - th) / 2
            for (i, pc) in lay.pieces.enumerated() where pc.w > 0.25 && pc.o > 0.01 {
                var c = ctx
                c.opacity = pc.o
                let rect = CGRect(x: pc.x, y: top, width: pc.w, height: th)
                // Another song under the pointer brightens (a soft rim on played ones); held down,
                // it steps back a little, so a click visibly lands.
                let state: PieceState = i == cur ? .rest : pressed == i ? .pressed : lit == i ? .hover : .rest
                if state != .rest {
                    let rim = state == .hover ? 0.3 : 0.3 * 0.55
                    c.fill(Capsule().path(in: rect.insetBy(dx: 0, dy: -1)), with: .color(text.opacity(rim)))
                }
                c.fill(Capsule().path(in: rect), with: .color(i < cur ? text : text.opacity(0.16)))
                if state != .rest, i > cur {
                    c.fill(Capsule().path(in: rect), with: .color(text.opacity(state == .hover ? 0.34 : 0.16)))
                }
                if i == cur, progress > 0 {
                    c.fill(Capsule().path(in: CGRect(x: pc.x, y: top, width: pc.w * progress, height: th)),
                           with: .color(text))
                }
            }
            if lay.pieces.indices.contains(cur), headScale > 0.01 {
                let cp = lay.pieces[cur], s = 9 * (0.4 + 0.6 * headScale)
                let r = CGRect(x: cp.x + cp.w * progress - s / 2, y: 6.5 - s / 2, width: s, height: s)
                ctx.drawLayer { l in
                    l.opacity = headScale
                    l.addFilter(.shadow(color: .black.opacity(0.25), radius: 1.5, x: 0, y: 1))
                    l.fill(Circle().path(in: r), with: .color(text))
                }
            }
            if let x = seekX {
                ctx.fill(Capsule().path(in: CGRect(x: x - 0.75, y: 0, width: 1.5, height: 13)), with: .color(text.opacity(0.9)))
            }
        }
        .frame(width: width + 2 * pad, height: 13)
        .offset(x: -pad)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    /// QA hooks for captures: CABIN_PLAYER=mag (pointing at the playing song), tip<N> (pointing at
    /// song N+1; plain `tip` is song 3).
    private func qaHook(lengths: [CGFloat], current: Int, labelW: CGFloat) async {
        guard let v = ProcessInfo.processInfo.environment["CABIN_PLAYER"], v == "mag" || v.hasPrefix("tip") else { return }
        try? await Task.sleep(for: .milliseconds(300))
        if v == "mag" {
            m.pointer((width - labelW) * 0.7)
        } else {
            // In over the label (so the playing song isn't held), then onto song N.
            let i = min(Int(v.dropFirst(3)) ?? 2, lengths.count - 1)
            m.pointer(width - 1)
            try? await Task.sleep(for: .milliseconds(600))
            m.pointer(DockLine.baseSpan(lengths, i, width: width).mid)
        }
    }
}

/// VoiceOver for the long line: the songs as buttons (laid out at their real lengths), and the
/// adjustable playback position that the short line has too. Its own equatable view, so the
/// line's per-frame redraws don't rebuild it.
private struct LongLineAccessibility: View, Equatable {
    let titles: [String]
    let current: Int
    let offset: Int
    let width: CGFloat
    @EnvironmentObject var player: PlayerEngine
    @EnvironmentObject var clock: PlaybackClock

    nonisolated static func == (a: Self, b: Self) -> Bool {
        a.titles == b.titles && a.current == b.current && a.offset == b.offset && a.width == b.width
    }

    var body: some View {
        ZStack(alignment: .topLeading) {
            Color.clear.frame(width: width, height: 13)
                .accessibilityElement(children: .contain)
                .accessibilityLabel("Album, song \(current + 1) of \(titles.count)")
                .accessibilityChildren {
                    HStack(spacing: 0) {
                        ForEach(Array(titles.enumerated()), id: \.offset) { i, title in
                            Button("Song \(i + 1), \(title)\(i == current ? ", playing" : "")") {
                                if i != current { player.jump(to: offset + i) }
                            }
                            .frame(width: width / CGFloat(max(1, titles.count)), height: 13)
                        }
                    }
                }
            // Keyboard and VoiceOver seek here (and in Controls ▸ Skip Ahead / Back).
            PlaybackPositionElement()
        }
        .allowsHitTesting(false)
    }
}

private struct PlaybackPositionElement: View {
    @EnvironmentObject var player: PlayerEngine
    @EnvironmentObject var clock: PlaybackClock
    var body: some View {
        Color.clear.frame(width: 1, height: 1)
            .accessibilityElement()
            .accessibilityLabel("Playback position")
            .accessibilityValue(PlayerControls.timeString(clock.time))
            .accessibilityAdjustableAction { direction in
                player.skip(by: direction == .increment ? 5 : -5)
            }
    }
}

// MARK: - Model

/// The long line's state: where the pointer is, and the springs that grow, magnify and lock it.
/// Steps its springs on the display link only while one is moving, and publishes once a frame
/// then; at rest it costs nothing.
@MainActor final class DockLineModel: NSObject, ObservableObject {
    struct Inputs: Equatable {
        var lengths: [CGFloat], current: Int, width: CGFloat, labelW: CGFloat, reduceMotion: Bool
    }

    /// One piece as drawn: the capsule (`x`, `w`), the slot it owns for the pointer (`X0`…`X1`,
    /// gaps included), and its opacity (songs other than the playing one fade in as it grows).
    struct Piece { var x, w, X0, X1, o: CGFloat }
    struct Drawn {
        var pieces: [Piece]
        /// Line thickness: 3 pt, 5 pt while the playing song is held wide for seeking.
        var thick: CGFloat
        /// Opacity of the "4 of 64" label.
        var label: CGFloat
        static let empty = Drawn(pieces: [], thick: 3, label: 1)
    }

    /// A critically damped spring, as SwiftUI's `.spring(response:, dampingFraction: 1)`.
    struct Spring {
        var v: CGFloat, t: CGFloat, vel: CGFloat = 0
        let response: CGFloat, eps: CGFloat
        init(_ v: CGFloat, response: CGFloat, eps: CGFloat = 0.0005) { self.v = v; t = v; self.response = response; self.eps = eps }
        mutating func set(_ x: CGFloat) { v = x; t = x; vel = 0 }
        mutating func snap() { v = t; vel = 0 }
        var moving: Bool { v != t || vel != 0 }
        mutating func step(_ dt: CGFloat) {
            guard moving else { return }
            let w = 2 * .pi / response, k = w * w, c = 2 * w
            let n = max(1, Int((dt / 0.004).rounded(.up))), h = dt / CGFloat(n)
            for _ in 0..<n { vel += (-k * (v - t) - c * vel) * h; v += vel * h }
            if abs(v - t) < eps, abs(vel) < eps * 10 { snap() }
        }
    }

    /// Grown from the single line into the whole album (`Motion.fluid`).
    private var ex = Spring(0, response: 0.4)
    /// Dock magnification around the pointer.
    private var hov = Spring(0, response: 0.32)
    /// The playing song held wide for seeking.
    private var lock = Spring(0, response: 0.32)
    /// The playhead dot (shown while seeking).
    private var head = Spring(0, response: 0.32)
    /// The magnifier's focus on the album at rest (`fx`) and where on screen it's pinned (`ax`).
    /// Quick, so it follows the pointer, but smooths the hand-over when the lock lets go.
    private var fx = Spring(0, response: 0.09, eps: 0.01), ax = Spring(0, response: 0.09, eps: 0.01)

    /// The song under the pointer (the one a click plays, or the playing one).
    private(set) var hover: Int?
    private(set) var px: CGFloat?
    private(set) var locked = false
    private(set) var expanded = false
    private(set) var dragging = false
    private var input = Inputs(lengths: [], current: 0, width: 0, labelW: 40, reduceMotion: false)
    private var link: CADisplayLink?
    private var last: CFTimeInterval = 0

    var headVisible: CGFloat { head.v }
    /// Folded into the single line, and not moving.
    var atRest: Bool { ex.v == 0 && !ex.moving }

    func sync(_ new: Inputs) {
        let old = input
        input = new
        if old.lengths.count != new.lengths.count || old.width != new.width {
            if expanded { leave() }
        } else if old.current != new.current, locked, !dragging {
            // Another song started under a held pointer: let go of the old one.
            locked = false; lock.t = 0
            if let px { fx.t = clamp(px); ax.t = clamp(px) }
            retarget()
        }
        objectWillChange.send()
    }

    // MARK: Layout

    func layout(_ ls: [CGFloat], current c: Int, width L: CGFloat, labelW: CGFloat) -> Drawn {
        guard ls.indices.contains(c) else { return .empty }
        let e = ex.v, Lc = L - labelW
        // At rest: only the playing song, across the line up to its label.
        guard e > 0 else {
            return Drawn(pieces: ls.indices.map { i in
                i < c ? Piece(x: 0, w: 0, X0: 0, X1: 0, o: 0)
                    : i == c ? Piece(x: 0, w: Lc, X0: 0, X1: Lc, o: 1)
                    : Piece(x: Lc, w: 0, X0: Lc, X1: Lc, o: 0)
            }, thick: 3, label: 1)
        }
        let d = DockLine.pieces(ls, current: c, width: L, fx: fx.v, ax: ax.v, hov: hov.v, lock: lock.v)
        let eo = smoothstep(e * 1.6)
        let pieces = d.enumerated().map { i, q in
            let cx: CGFloat = i <= c ? 0 : Lc, cw: CGFloat = i == c ? Lc : 0
            return Piece(x: mix(cx, q.x, e), w: mix(cw, q.w, e), X0: mix(cx, q.X0, e), X1: mix(cx + cw, q.X1, e),
                         o: mix(i == c ? 1 : 0, 1, eo))
        }
        return Drawn(pieces: pieces, thick: mix(3, 5, lock.v * e), label: 1 - smoothstep(e * 2.2))
    }

    private var drawn: Drawn { layout(input.lengths, current: input.current, width: input.width, labelW: input.labelW) }

    /// The song a pointer at `x` is on, as drawn now.
    func target(at x: CGFloat) -> Int? {
        drawn.pieces.firstIndex { x >= $0.X0 && x <= $0.X1 }
    }

    /// While seeking: the pointer's place on the playing song (`x`, clamped to it) and how far
    /// into the song that is.
    func seekPoint(_ lay: Drawn, current c: Int) -> (x: CGFloat, fraction: CGFloat)? {
        guard locked, let px, lay.pieces.indices.contains(c) else { return nil }
        let cp = lay.pieces[c]
        let x = min(cp.x + cp.w, max(cp.x, px))
        return (x, (x - cp.x) / max(1, cp.w))
    }

    // MARK: Pointer

    func pointer(_ x: CGFloat) {
        guard !input.lengths.isEmpty else { return }
        px = x
        if !expanded { expand(at: x) }
        retarget()
        kick()
    }

    func leave() {
        px = nil; hover = nil
        hov.t = 0; locked = false; lock.t = 0; head.t = 0
        expanded = false; ex.t = 0
        kick()
    }

    /// What a press at `x` does: on the playing song (held wide) it seeks, on another song it
    /// plays that one (on release).
    func press(at x: CGFloat) -> AlbumHit {
        pointer(x)
        if !locked, hover == input.current { hold() }
        if locked { dragging = true; head.t = 1; kick(); return .seek(0) }
        if let h = hover { return .play(h) }
        return .none
    }

    /// Seeks to `x` on the playing song; returns how far into the song that is.
    func drag(to x: CGFloat) -> CGFloat? {
        guard dragging else { return nil }
        px = x
        objectWillChange.send()
        return seekPoint(drawn, current: input.current)?.fraction
    }

    func endDrag(at x: CGFloat, inside: Bool) {
        dragging = false
        if inside { pointer(x) } else { leave() }
    }

    /// First touch: the single line grows into the album with the playing song held wide under
    /// the pointer, at the same point of the song — so the time under the pointer doesn't move
    /// while it grows, and a click seeks where it would have at rest. The magnified shape is set
    /// at once (the grow spring alone blends it in), so that point stays put all the way.
    /// Coming in over the "4 of 64" label (past the song), it's the album that grows under the
    /// pointer instead, magnified there.
    private func expand(at x: CGFloat) {
        expanded = true; ex.t = 1
        hov.set(1)
        let ls = input.lengths, c = input.current, L = input.width, Lc = L - input.labelW
        let ax = clamp(x)
        guard x <= Lc else {
            locked = false; lock.set(0); fx.set(ax); self.ax.set(ax)
            return
        }
        locked = true; lock.set(1)
        let frac = max(0, x / max(1, Lc))
        // The focus on the album at rest that puts `frac` of the playing song under the pointer:
        // further into the song puts more of it left of the pointer (monotonic), so bisect.
        let span = DockLine.baseSpan(ls, c, width: L)
        var lo = span.a, hi = span.b
        for _ in 0..<24 {
            let mid = (lo + hi) / 2
            let cp = DockLine.pieces(ls, current: c, width: L, fx: mid, ax: ax, hov: 1, lock: 1)[c]
            if (ax - cp.x) / max(1, cp.w) < frac { lo = mid } else { hi = mid }
        }
        fx.set((lo + hi) / 2); self.ax.set(ax)
    }

    private func hold() {
        locked = true; lock.t = 1; fx.t = fx.v; ax.t = ax.v
    }

    /// Re-reads the pointer against the line as drawn: which song it's on, whether the playing
    /// song is held, where the magnifier points. Runs on every pointer move and, while the line
    /// moves under a still pointer, every frame.
    private func retarget() {
        guard let px, !dragging else { return }
        hov.t = 1
        let ls = input.lengths, c = input.current, L = input.width
        let lay = drawn
        hover = lay.pieces.firstIndex { px >= $0.X0 && px <= $0.X1 }
        if !locked {
            fx.t = clamp(px); ax.t = clamp(px)
            // (Not while the hold is still letting go: the song shrinking under a fast pointer
            // mustn't grab it straight back.)
            if hover == c, hov.v > 0.5, ex.v > 0.5, lock.v < 0.1 { hold() }
        } else {
            // Hold the playing song until the pointer is 8 pt past either end of it.
            let cp = DockLine.pieces(ls, current: c, width: L, fx: fx.v, ax: ax.v, hov: hov.v, lock: lock.v)[c]
            if px < cp.X0 - 8 || px > cp.X1 + 8 {
                locked = false; lock.t = 0; fx.t = clamp(px); ax.t = clamp(px)
            }
        }
        head.t = locked ? 1 : 0
    }

    private func clamp(_ x: CGFloat) -> CGFloat { min(input.width, max(0, x)) }

    // MARK: Frames

    private var springsMoving: Bool { ex.moving || hov.moving || lock.moving || head.moving || fx.moving || ax.moving }

    /// Starts the display link if a spring has somewhere to go (with Reduce Motion, jumps there).
    private func kick() {
        if input.reduceMotion {
            for _ in 0..<2 { snapAll(); retarget() }
            snapAll()
        } else if springsMoving, link == nil, let screen = NSApp?.keyWindow?.screen ?? NSScreen.main {
            let l = screen.displayLink(target: self, selector: #selector(tick(_:)))
            l.add(to: .main, forMode: .common)
            link = l
            last = CACurrentMediaTime()
        }
        objectWillChange.send()
    }

    private func snapAll() { ex.snap(); hov.snap(); lock.snap(); head.snap(); fx.snap(); ax.snap() }

    @objc private func tick(_ l: CADisplayLink) {
        let now = CACurrentMediaTime(), dt = CGFloat(min(0.05, max(0, now - last)))
        last = now
        advance(dt)
        if !springsMoving { stop() }
    }

    /// One frame: springs step, the pointer is re-read against the line as it now is.
    func advance(_ dt: CGFloat) {
        ex.step(dt); hov.step(dt); lock.step(dt); head.step(dt); fx.step(dt); ax.step(dt)
        if px != nil, !dragging { retarget() }
        objectWillChange.send()
    }

    func stop() { link?.invalidate(); link = nil }
}

// MARK: - Dock layout

/// Where each song sits on the whole-album line, magnified around a point like the Dock.
enum DockLine {
    static let gap: CGFloat = 2

    /// Song `i`'s span on the line at rest, unmagnified (widths by length, no gaps).
    static func baseSpan(_ ls: [CGFloat], _ i: Int, width: CGFloat) -> (a: CGFloat, b: CGFloat, mid: CGFloat) {
        let total = max(1e-6, ls.reduce(0, +))
        let a = ls.prefix(i).reduce(0, +) / total * width, b = a + ls[i] / total * width
        return (a, b, (a + b) / 2)
    }

    /// A fisheye over the line at rest: the point `fx` there is pinned at `ax` on screen, and songs
    /// near it widen (`hov` 1: up to 17× denser, ~20 pt for a song of 64). `lock` 1 also holds the
    /// playing song at ~58 % of the line, for seeking. Every song keeps its slot (`X0`…`X1`, which
    /// tile the line with no holes) and is drawn inside it with up to 2 pt of gap.
    static func pieces(_ ls: [CGFloat], current c: Int, width: CGFloat, fx: CGFloat, ax: CGFloat,
                       hov: CGFloat, lock: CGFloat) -> [DockLineModel.Piece] {
        guard ls.indices.contains(c), width > 0 else { return [] }
        let total = max(1e-6, ls.reduce(0, +))
        var a = [CGFloat](repeating: 0, count: ls.count), b = a
        var acc: CGFloat = 0
        for (i, d) in ls.enumerated() { a[i] = acc / total * width; acc += d; b[i] = acc / total * width }
        let M = 16 * hov, sig = width * 0.04, s2 = sig * 2.squareRoot()
        let gk = M * sig * (Double.pi / 2).squareRoot(), gm = M * sig * (2 * Double.pi).squareRoot()
        let bc = max(0.5, b[c] - a[c])
        let K = lock * 1.4 * (width + gm) / bc
        let e0 = erf(Double((0 - fx) / s2))
        func F(_ x: CGFloat) -> CGFloat {
            x + gk * CGFloat(erf(Double((x - fx) / s2)) - e0) + K * min(bc, max(0, x - a[c]))
        }
        let Ffx = F(fx), FL = F(width)
        let sl = ax / max(Ffx, 1e-6), sr = (width - ax) / max(FL - Ffx, 1e-6)
        func map(_ x: CGFloat) -> CGFloat { x <= fx ? ax - (Ffx - F(x)) * sl : ax + (F(x) - Ffx) * sr }
        var X = ls.indices.map { map(a[$0]) }
        X.append(map(width))
        return ls.indices.map { i in
            let X0 = X[i], X1 = X[i + 1], slot = X1 - X0, g = min(gap, slot * 0.66)
            return DockLineModel.Piece(x: X0 + g / 2, w: max(0.6, slot - g), X0: X0, X1: X1, o: 1)
        }
    }
}

@inline(__always) private func mix(_ a: CGFloat, _ b: CGFloat, _ t: CGFloat) -> CGFloat { a + (b - a) * t }
@inline(__always) private func smoothstep(_ t: CGFloat) -> CGFloat { let t = min(1, max(0, t)); return t * t * (3 - 2 * t) }
