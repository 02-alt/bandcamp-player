import SwiftUI
import AppKit
import CabinCore

/// The opening played on every launch: a pen draws an isometric
/// record crate, your own front sleeves drop into it, then the drawing fades and the sleeves fly
/// to their places in the real crate underneath. On the first launch and after an update it has the
/// whole window; on every other launch the header and player are there, and working, throughout.
/// A click, key or scroll skips it; it never plays with Reduce Motion or VoiceOver.
struct LaunchIntro: Equatable {
    let id = UUID()
    /// The real deck stays hidden until the flying sleeves have landed on it.
    var holdsDeck = true
    /// An ordinary launch: only the page is covered, the window's header and player already work.
    var everyday = false

    /// Only the launch itself gets the everyday one, not a later sync.
    @MainActor private static var launched = false

    /// The opening to play now, if any.
    @MainActor static func next() -> LaunchIntro? {
        defer { launched = true }
        if isDue { markSeen(); return LaunchIntro() }
        guard !launched, forcedEveryday || (!AppState.isScreenshotRun && motionAllowed) else { return nil }
        return LaunchIntro(everyday: true)
    }

    @MainActor private static var motionAllowed: Bool {
        let ws = NSWorkspace.shared
        return !ws.accessibilityDisplayShouldReduceMotion && !ws.isVoiceOverEnabled
    }

    private static let seenKey = "launchIntroVersion"
    /// QA hooks: CABIN_DRAWINTRO=1 always plays the first-launch one, =everyday the everyday one;
    /// CABIN_DRAWINTRO_T=2.5 freezes it at 2.5 s; CABIN_DRAWINTRO_WAIT=4 starts it 4 s late (recordings).
    static let forcedEveryday = ProcessInfo.processInfo.environment["CABIN_DRAWINTRO"] == "everyday"
    static let forced = !forcedEveryday && (ProcessInfo.processInfo.environment["CABIN_DRAWINTRO"] == "1" || frozenAt != nil)
    static let wait = ProcessInfo.processInfo.environment["CABIN_DRAWINTRO_WAIT"].flatMap(Double.init) ?? 0
    static let frozenAt = ProcessInfo.processInfo.environment["CABIN_DRAWINTRO_T"].flatMap(Double.init)

    /// Due on this launch? (Asking doesn't mark it as seen.)
    @MainActor static var isDue: Bool {
        if forced { return true }
        guard !AppState.isScreenshotRun, let version = WhatsNew.version else { return false }
        guard motionAllowed else { return false }
        return UserDefaults.standard.string(forKey: seenKey) != version
    }

    static func markSeen() {
        guard !forced, let version = WhatsNew.version else { return }
        UserDefaults.standard.set(version, forKey: seenKey)
    }
}

extension AppState {
    /// Start the intro if it's due and there are sleeves to drop. Called before the first frame,
    /// and again when a new account's first sync brings its albums in.
    func startLaunchIntroIfDue() {
        guard launchIntro == nil, screen == .crate, !libraryCovered, !visibleAlbums.isEmpty else { return }
        launchIntro = LaunchIntro.next()
    }

    func launchIntroLanded() {
        guard launchIntro?.holdsDeck == true else { return }
        withAnimation(.easeOut(duration: 0.16)) { launchIntro?.holdsDeck = false }
    }

    /// Over (or skipped): show the real window, then whatever was waiting for it.
    func endLaunchIntro() {
        guard launchIntro != nil else { return }
        withAnimation(.easeOut(duration: 0.25)) { launchIntro = nil }
        guard let next = afterLaunchIntro else { return }
        afterLaunchIntro = nil
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(0.5))
            next()
        }
    }

    /// Run `action` now, or once the intro is over (What's New, the monthly receipt).
    func onceIntroIsOver(_ action: @escaping () -> Void) {
        if launchIntro == nil { action() } else { afterLaunchIntro = action }
    }
}

// MARK: - The drawing

/// An open record crate as a 2:1 isometric line drawing that can be shown part-drawn: faint
/// construction lines first, then every line at a steady pen speed, then the construction lines
/// are wiped. (Style: one ink, round caps, three line strengths.) x runs right-down, y left-down, z up.
struct CrateDrawing {
    static let width = 112.0, depth = 124.0, height = 64.0, wall = 6.0
    private static let inkStart = 0.28, inkLength = 1.2, guideLength = 0.42, wipeLength = 0.34

    /// Points per crate unit, and where the crate's back corner sits.
    let k: Double
    let origin: CGPoint

    enum Layer { case back, front }
    private struct Line {
        let layer: Layer
        let path: Path
        let strength: Double
        let start: Double, length: Double
    }
    private var lines: [Line] = []
    private var guides: [(a: CGPoint, b: CGPoint)] = []
    /// The two near walls: they hide whatever stands inside the crate.
    private(set) var nearWalls = Path()
    /// When the last line is finished.
    private(set) var inked = 0.0
    /// When the last construction line is gone.
    var finished: Double { inked + 0.3 + Self.wipeLength }

    /// A crate centred in `size`, `k` points per unit.
    init(size: CGSize, k: Double) {
        self.k = k
        let W = Self.width, D = Self.depth, H = Self.height, w = Self.wall
        // Drawn extent around the back corner: x −D…W, y −H…(W+D)/2 (in projected units).
        origin = CGPoint(x: size.width / 2 - CGFloat((W - D) / 2 * 0.894 * k),
                         y: size.height / 2 - CGFloat(((W + D) * 0.447 - H) / 2 * k))

        typealias P3 = (Double, Double, Double)
        var raw: [(layer: Layer, pts: [CGPoint], strength: Double, guided: Bool)] = []
        func line(_ layer: Layer, _ pts: [P3], _ strength: Double, guided: Bool = true) {
            raw.append((layer, pts.map { point($0.0, $0.1, $0.2) }, strength, guided))
        }
        let strong = 1.0, mid = 0.62, faint = 0.32
        line(.back, [(0, D, H), (0, 0, H), (W, 0, H)], strong)
        line(.back, [(w, D - w, H), (w, w, H), (W - w, w, H)], mid)
        line(.back, [(w, w, H), (w, w, 0)], faint)
        line(.front, [(0, D, H), (0, D, 0), (W, D, 0), (W, 0, 0), (W, 0, H)], strong)
        line(.front, [(0, D, H), (W, D, H), (W, 0, H)], strong)
        line(.front, [(w, D - w, H), (W - w, D - w, H), (W - w, w, H)], mid)
        line(.front, [(W, D, H), (W, D, 0)], mid)
        for z in [21.0, 42] { line(.front, [(0, D, z), (W, D, z), (W, 0, z)], faint) }
        line(.front, Self.handle(x: 38).map { ($0.0, D, $0.1) }, mid, guided: false)
        line(.front, Self.handle(x: 44).map { (W, $0.0, $0.1) }, mid, guided: false)

        nearWalls = Self.polyline([(0, D, H), (0, D, 0), (W, D, 0), (W, 0, 0), (W, 0, H),
                                   (W - w, w, H), (W - w, D - w, H), (w, D - w, H)].map { point($0.0, $0.1, $0.2) })
        nearWalls.closeSubpath()

        let lengths = raw.map { Self.length($0.pts) }, total = lengths.reduce(0, +)
        var t = Self.inkStart
        for (r, l) in zip(raw, lengths) {
            let d = max(0.06, Self.inkLength * pow(l / total, 0.75) * 1.6)
            lines.append(Line(layer: r.layer, path: Self.polyline(r.pts), strength: r.strength, start: t, length: d))
            inked = max(inked, t + d)
            t += Self.inkLength * l / total
        }

        // Construction lines: the longest distinct edges, run on past both ends.
        var edges: [(a: CGPoint, b: CGPoint, u: CGPoint, off: CGFloat, len: CGFloat)] = []
        let over = CGFloat(26 * k)
        for r in raw where r.guided {
            for (a, b) in zip(r.pts, r.pts.dropFirst()) {
                let l = hypot(b.x - a.x, b.y - a.y)
                guard l > CGFloat(26 * k) else { continue }
                let u = CGPoint(x: (b.x - a.x) / l, y: (b.y - a.y) / l)
                let off = u.x * a.y - u.y * a.x
                let same = edges.contains { abs($0.u.x * u.y - $0.u.y * u.x) < 0.02 && abs(abs($0.off) - abs(off)) < CGFloat(4 * k) }
                if !same { edges.append((a, b, u, off, l)) }
            }
        }
        guides = edges.sorted { $0.len > $1.len }.prefix(10).map { e in
            (CGPoint(x: e.a.x - e.u.x * over, y: e.a.y - e.u.y * over),
             CGPoint(x: e.b.x + e.u.x * over, y: e.b.y + e.u.y * over))
        }
    }

    /// Crate space → view.
    func point(_ x: Double, _ y: Double, _ z: Double) -> CGPoint {
        CGPoint(x: origin.x + CGFloat((x - y) * 0.894 * k), y: origin.y + CGFloat(((x + y) * 0.447 - z) * k))
    }

    /// Draw one layer as it is `t` seconds in (nil = finished).
    func draw(_ layer: Layer, in ctx: GraphicsContext, at t: Double?, ink: Color) {
        let t = t ?? .infinity
        var ctx = ctx
        if layer == .front {
            for (i, g) in guides.enumerated() {
                let on = 1 - pow(1 - Self.part(t, Double(i) * 0.025, Self.guideLength), 3)
                let off = pow(Self.part(t, inked + 0.02 + Double(i) * 0.025, Self.wipeLength), 2)
                guard on > off else { continue }
                let at = { (u: Double) in CGPoint(x: g.a.x + (g.b.x - g.a.x) * CGFloat(u), y: g.a.y + (g.b.y - g.a.y) * CGFloat(u)) }
                ctx.stroke(Self.polyline([at(off), at(on)]), with: .color(ink.opacity(0.2)), lineWidth: 0.9)
            }
        } else {
            ctx.clip(to: nearWalls, options: .inverse)
        }
        let style = StrokeStyle(lineWidth: 1.15, lineCap: .round, lineJoin: .round)
        for l in lines where l.layer == layer {
            let u = Self.part(t, l.start, l.length)
            guard u > 0 else { continue }
            let path = u < 1 ? l.path.trimmedPath(from: 0, to: CGFloat(Self.inOut(u))) : l.path
            ctx.stroke(path, with: .color(ink.opacity(l.strength)), style: style)
        }
    }

    // MARK: Helpers

    /// 0…1 progress of something starting at `a` and lasting `d`.
    static func part(_ t: Double, _ a: Double, _ d: Double) -> Double { max(0, min(1, (t - a) / d)) }
    static func inOut(_ u: Double) -> Double { u < 0.5 ? 4 * u * u * u : 1 - pow(-2 * u + 2, 3) / 2 }

    static func out(_ u: Double) -> Double { 1 - pow(1 - u, 3) }

    private static func polyline(_ pts: [CGPoint]) -> Path { Path { $0.addLines(pts) } }
    private static func length(_ p: [CGPoint]) -> Double {
        zip(p, p.dropFirst()).reduce(0) { $0 + Double(hypot($1.1.x - $1.0.x, $1.1.y - $1.0.y)) }
    }
    /// The hand hole: a 36×10 capsule, 48 up the wall, as (along, up) points.
    private static func handle(x: Double) -> [(Double, Double)] {
        var out: [(Double, Double)] = []
        for (cx, from) in [(x + 31, -90.0), (x + 5, 90.0)] {
            for i in 0...12 {
                let a = (from + 15 * Double(i)) * .pi / 180
                out.append((cx + 5 * cos(a), 53 + 5 * sin(a)))
            }
        }
        return out + [out[0]]
    }
}

/// The empty crate drawing itself once — the welcome screen's picture, before there are any albums.
struct EmptyCrateDrawing: View {
    @Environment(\.palette) private var p
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var start = Date().addingTimeInterval(0.35)
    @State private var done = false

    var body: some View {
        GeometryReader { geo in
            let crate = CrateDrawing(size: geo.size, k: min(Double(geo.size.width) / 236, Double(geo.size.height) / 178))
            TimelineView(.animation(paused: done || reduceMotion)) { tl in
                let t = tl.date.timeIntervalSince(start)
                Canvas { ctx, _ in
                    let at: Double? = done || reduceMotion ? nil : t
                    crate.draw(.back, in: ctx, at: at, ink: p.text)
                    crate.draw(.front, in: ctx, at: at, ink: p.text)
                }
                .onChange(of: t > crate.finished) { _, over in if over { done = true } }
            }
        }
        .accessibilityHidden(true)
    }
}

// MARK: - The intro

struct LaunchIntroView: View {
    let everyday: Bool
    @EnvironmentObject var state: AppState
    @EnvironmentObject var player: PlayerEngine
    @Environment(\.palette) private var p

    @State private var clock = Clock()
    @State private var albums: [Album] = []
    @State private var keys: Any?

    /// Board thickness in crate units (a sleeve is 100 wide), and each sleeve's place and lean.
    private static let thickness = 2.0
    private static let places: [(y: Double, lean: Double)] = [(106, 9), (82, 6.5), (58, 9.5), (34, 6)]

    /// Seconds from the first construction line. `inked` is when the crate is drawn.
    private struct Timing {
        let drop: Double
        init(inked: Double) { drop = inked - 0.12 }
        static let stagger = 0.13, fall = 0.5, flight = 0.72, flightStagger = 0.035
        /// The crate lets go.
        var off: Double { drop + 1.06 }
        /// The last sleeve is on its real place.
        var landed: Double { off + Self.flight + 3 * Self.flightStagger + 0.02 }
        var over: Double { landed + 0.4 }
        /// Front sleeve (0) falls last.
        func falls(_ i: Int, of n: Int) -> Double { drop + Double(n - 1 - i) * Self.stagger }
    }

    /// Counts frames rather than wall time, so a hitch while the app is still loading holds the
    /// drawing back instead of skipping part of it.
    private final class Clock {
        private var t = -0.25 - LaunchIntro.wait      // a beat for the window to appear
        private var last: Date?
        func tick(_ now: Date) -> Double {
            if let f = LaunchIntro.frozenAt { return f }
            if let last { t += max(0, min(1.0 / 24, now.timeIntervalSince(last))) }
            last = now
            return t
        }
    }

    var body: some View {
        GeometryReader { geo in
            let scale = max(0.5, min(1.5, min(geo.size.width / 1280, geo.size.height / 820)))
            let crate = CrateDrawing(size: geo.size, k: 2.32 * Double(scale))
            let timing = Timing(inked: crate.inked)
            let rootOrigin = geo.frame(in: .named(CrateCoverSource.space)).origin
            TimelineView(.animation(paused: LaunchIntro.frozenAt != nil)) { tl in
                let t = clock.tick(tl.date)
                let gone = CrateDrawing.part(t, timing.off, 0.34)
                let sink = CGFloat(gone * gone) * 46 * scale
                ZStack {
                    // The page itself, over the header and player until the sleeves are on their way.
                    AmbientBackground(album: state.nowPlayingAlbum, palette: p)
                        .mask { if everyday { pageMask(geo.size) } else { Rectangle() } }
                        .opacity(1 - CrateDrawing.out(CrateDrawing.part(t, timing.off + 0.3, 0.45)))
                    Canvas { ctx, _ in crate.draw(.back, in: ctx, at: t, ink: p.text) }
                        .opacity(1 - gone).offset(y: sink)
                    sleeves(crate, timing, t: t, size: geo.size, origin: rootOrigin)
                        .frame(width: geo.size.width, height: geo.size.height, alignment: .topLeading)
                        .drawingGroup()
                        // Standing in the crate, they're hidden by its near walls.
                        .mask {
                            ZStack {
                                NearWallsCutout(walls: crate.nearWalls).fill(style: FillStyle(eoFill: true))
                                crate.nearWalls.fill(.black).opacity(gone)
                            }
                            .offset(y: gone < 1 ? sink : 0)
                        }
                        // They drop in from under the header, not across it.
                        .mask { if everyday { underHeader(geo.size) } else { Rectangle() } }
                        .opacity(1 - CrateDrawing.part(t, timing.landed + 0.18, 0.2))
                    Canvas { ctx, _ in crate.draw(.front, in: ctx, at: t, ink: p.text) }
                        .opacity(1 - gone).offset(y: sink)
                }
                .onChange(of: t >= timing.landed) { _, yes in if yes { state.launchIntroLanded() } }
                .onChange(of: t >= timing.over) { _, yes in
                    if yes { QAFrameMeter.stop(); state.endLaunchIntro() }
                }
            }
        }
        .ignoresSafeArea()
        // On an ordinary launch the header and player take their own clicks; one on the page only
        // skips, as what's under it can't be seen yet.
        .contentShape(PageArea(top: everyday ? Self.headerBottom : 0, bottom: everyday ? state.playerBarHeight : 0))
        .onTapGesture { state.endLaunchIntro() }
        .onAppear {
            let all = state.visibleAlbums, n = all.count
            // The sleeves you'll see at the front: the Ring spreads to both sides, the others stack back.
            let near = state.crateStyle == .ring && state.sizeBand > .small ? [0, 1, -1, 2] : [0, 1, 2, 3]
            var seen = Set<Int>()
            albums = n == 0 ? [] : near.map { ((state.front + $0) % n + n) % n }.filter { seen.insert($0).inserted }.map { all[$0] }
            QAFrameMeter.start("launch intro")
            guard LaunchIntro.frozenAt == nil else { return }
            // A key or a scroll skips too. Shortcuts still do their job; a bare key only skips.
            // On an ordinary launch a bare key works too (Space plays).
            keys = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .scrollWheel]) { [state, everyday] e in
                MainActor.assumeIsolated { state.endLaunchIntro() }
                if everyday { return e }
                return e.type == .keyDown && e.modifierFlags.isDisjoint(with: [.command, .control]) ? nil : e
            }
        }
        .onDisappear { if let keys { NSEvent.removeMonitor(keys) }; keys = nil }
        // Something else took the window (a link, a just-bought album's reveal, another tab).
        .onChange(of: state.screen != .crate || state.libraryCovered || state.fullScreenOverlay(player)) { _, taken in
            if taken { state.endLaunchIntro() }
        }
        .accessibilityElement()
        .accessibilityLabel("Opening Cabin")
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { state.endLaunchIntro() }
        .accessibilityHidden(everyday)
    }

    private func underHeader(_ size: CGSize) -> some View {
        let h = max(1, size.height)
        return LinearGradient(stops: [.init(color: .clear, location: 100 / h), .init(color: .black, location: 120 / h)],
                              startPoint: .top, endPoint: .bottom)
    }

    /// The page between the header and the player, with soft edges: all an ordinary launch covers.
    private static let headerBottom: CGFloat = 108
    private func pageMask(_ size: CGSize) -> some View {
        let h = max(1, size.height)
        let top = Self.headerBottom / h, bottom = 1 - (max(0, state.playerBarHeight) + 4) / h
        return LinearGradient(stops: [.init(color: .clear, location: top), .init(color: .black, location: top + 24 / h),
                                      .init(color: .black, location: bottom - 16 / h), .init(color: .clear, location: bottom)],
                              startPoint: .top, endPoint: .bottom)
    }

    // MARK: Sleeves

    /// One sleeve at one moment: the cover's corners, and the same corners on the back board.
    private struct Pose { var face: [CGPoint]; var back: [CGPoint] }

    /// Sleeve `i` standing in the crate, `up` units above its place.
    private func standing(_ i: Int, up: Double, lean: Double, in c: CrateDrawing) -> Pose {
        let y = Self.places[i].y, x0 = 6.0, x1 = 106.0, z0 = 4 + up, z1 = 104 + up
        func board(_ y: Double) -> [CGPoint] {
            [c.point(x0, y - lean, z1), c.point(x1, y - lean, z1), c.point(x1, y, z0), c.point(x0, y, z0)]
        }
        return Pose(face: board(y), back: board(y - Self.thickness))
    }

    /// A sleeve rocks when it lands, and a little again when the next one lands against it.
    private func rock(_ i: Int, _ t: Double, _ timing: Timing) -> Double {
        guard i >= 0 else { return 0 }
        let d = t - timing.falls(i, of: albums.count) - 0.3
        return d < 0 ? 0 : exp(-7 * d) * sin(17 * d)
    }

    private func sleeves(_ c: CrateDrawing, _ timing: Timing, t: Double, size: CGSize, origin: CGPoint) -> some View {
        // Where they'll land — read every frame, so a resize or a sync mid-flight is followed.
        let seats = t >= timing.off - 0.1 ? CrateCoverSource.shared.snapshot() : []
        // The deck's other sleeves didn't stand in the crate: they come up as the flyers arrive.
        let arriving = CoverOrbit.smooth(CrateDrawing.part(t, timing.off + 0.4 * Timing.flight, 0.6 * Timing.flight))
        let rest = arriving > 0 ? seats.filter { s in !albums.contains { $0.id == s.album.id } } : []
        return ZStack(alignment: .topLeading) {
            ForEach(rest, id: \.album.id) { seat in
                let pose = fly(Pose(face: seat.corners, back: seat.corners), to: seat, 1, origin: origin)
                SleeveBody(album: seat.album, face: pose.face, back: pose.back, size: size, turn: 1, depth: 0, seat: seat)
                    .opacity(arriving * seat.opacity)
                    .zIndex(seat.depth - 10_000)
            }
            ForEach(Array(albums.enumerated()), id: \.element.id) { i, album in
                let fall = CrateDrawing.part(t, timing.falls(i, of: albums.count), Timing.fall)
                let lean = Self.places[i].lean * min(1, fall * 1.6) + 5 * rock(i, t, timing) + 2.2 * rock(i - 1, t, timing)
                let here = standing(i, up: (1 - Self.land(fall)) * 150, lean: lean, in: c)
                let seat = seats.first { $0.album.id == album.id }
                let m = CrateDrawing.inOut(CrateDrawing.part(t, timing.off + Double(i) * Timing.flightStagger, Timing.flight))
                let pose = fly(here, to: seat, m, origin: origin)
                // No seat on screen (a tiny window shows fewer covers): it goes with the crate.
                // A classic deck's back covers are see-through, so they turn that on the way.
                let stays = seat.map { 1 + ($0.opacity - 1) * m } ?? 1 - CrateDrawing.part(t, timing.off, 0.3)
                SleeveBody(album: album, face: pose.face, back: pose.back, size: size, turn: m,
                           depth: i, seat: seat)
                    .opacity(min(1, fall * 7) * stays)
                    .zIndex(Double(-i))
            }
        }
    }

    private func fly(_ a: Pose, to seat: CoverQuad?, _ m: Double, origin: CGPoint) -> Pose {
        guard let seat, m > 0 else { return a }
        let local = { (q: CGPoint) in CGPoint(x: q.x - origin.x, y: q.y - origin.y) }
        let face = seat.corners.map(local)
        // The board's thickness turns into the Stack's spine, or closes up on the flat styles.
        let back = seat.spine.map { [local($0[0]), local($0[1]), face[2], face[3]] } ?? face
        let arc = CGFloat(sin(.pi * m)) * -26
        let mix = { (p: [CGPoint], q: [CGPoint]) in
            zip(p, q).map { CGPoint(x: $0.x + ($1.x - $0.x) * CGFloat(m), y: $0.y + ($1.y - $0.y) * CGFloat(m) + arc) }
        }
        return Pose(face: mix(a.face, face), back: mix(a.back, back))
    }

    /// Falls fast and settles with a slight overshoot.
    private static func land(_ u: Double) -> Double { 1 + 2.1 * pow(u - 1, 3) + 1.1 * pow(u - 1, 2) }
}

/// The window minus a strip at the top and bottom.
private struct PageArea: Shape {
    let top: CGFloat, bottom: CGFloat
    func path(in r: CGRect) -> Path {
        Path(CGRect(x: r.minX, y: r.minY + top, width: r.width, height: max(0, r.height - top - bottom)))
    }
}

/// Everything but the crate's near walls (even-odd).
private struct NearWallsCutout: Shape {
    let walls: Path
    func path(in rect: CGRect) -> Path {
        var p = Path(rect.insetBy(dx: -200, dy: -200))
        p.addPath(walls)
        return p
    }
}

/// A cardboard sleeve: the cover, its top edge and its open side, where the paper inner sleeve shows.
/// The edges carry the artwork's own colours, as if the print wrapped round the board.
private struct SleeveBody: View {
    let album: Album
    let face: [CGPoint], back: [CGPoint]
    let size: CGSize
    /// 0 = standing in the crate, 1 = on its seat in the deck.
    let turn: Double
    let depth: Int
    let seat: CoverQuad?

    var body: some View {
        let edges = SleeveEdges.of(album)
        let shade = 0.1 * Double(depth)
        let width = CoverOrbit.width(face)
        let render = max(width, CoverOrbit.width(seat?.corners), 60)
        // Board corners in the crate; the deck's own by the time it lands.
        let corner = 3 + ((seat.map { $0.corner * render } ?? 3) - 3) * CGFloat(turn)
        ZStack(alignment: .topLeading) {
            if turn < 1 {
                // The open side: board, dark mouth, paper inner sleeve, board.
                Group {
                    Self.quad(face[1], face[2], back[2], back[1])
                        .fill(LinearGradient(colors: edges.side, startPoint: unit(face[1]), endPoint: unit(face[2])))
                    strip(0.24, 0.76, 0.02).fill(Color(white: 0.03))
                    strip(0.43, 0.62, 0.035).fill(Color(red: 0.85, green: 0.83, blue: 0.79))
                }
                .overlay { Self.quad(face[1], face[2], back[2], back[1]).fill(.black.opacity(shade)) }
                .opacity(1 - pow(turn, 3))
            }
            Self.quad(back[0], back[1], face[1], face[0])
                .fill(LinearGradient(colors: edges.top, startPoint: unit(face[0]), endPoint: unit(face[1])))
                .overlay { Self.quad(back[0], back[1], face[1], face[0]).fill(.black.opacity(shade * (1 - turn))) }
            if seat?.spine != nil, turn > 0.5 {
                // The printed spine the Stack shows.
                let h = render * StackDeck.spineRatio
                SleeveSpine(album: album)
                    .frame(width: render, height: h)
                    .projectionEffect(CoverOrbit.rectToQuad([back[0], back[1], face[1], face[0]], width: render, height: h))
                    .opacity((turn - 0.5) * 2)
            }
            AlbumArt(album: album, corner: corner)
                .overlay {
                    ZStack {
                        // Down in the crate it's darker.
                        LinearGradient(stops: [.init(color: .clear, location: 0.3), .init(color: .black.opacity(0.55), location: 0.85)],
                                       startPoint: .top, endPoint: .bottom)
                        Color.black.opacity(shade)
                    }
                    .opacity(1 - turn)
                    .clipShape(RoundedRectangle(cornerRadius: corner, style: .continuous))
                }
                .overlay {
                    if let seat, turn > 0 {
                        Group {
                            if seat.spine != nil { StackDeck.SleeveLight(shade: seat.shade) } else { Color.black.opacity(seat.shade) }
                        }
                        .opacity(turn)
                        .clipShape(RoundedRectangle(cornerRadius: corner, style: .continuous))
                    }
                }
                .frame(width: render, height: render)
                .projectionEffect(CoverOrbit.squareToQuad(face, side: render))
            // On the way it becomes the deck's own sleeve (ring wear, board, light), so landing
            // changes nothing.
            if let seat, turn > 0.2 {
                seat.sleeve
                    .frame(width: seat.sleeveSide, height: seat.sleeveSide)
                    .projectionEffect(CoverOrbit.squareToQuad(face, side: seat.sleeveSide))
                    .opacity(CoverOrbit.smooth((turn - 0.2) / 0.65))
            }
            // The fold catches the light.
            Path { $0.addLines([face[0], face[1]]) }
                .stroke(.white.opacity(0.34 * (1 - turn)), lineWidth: 1)
        }
    }

    private func unit(_ q: CGPoint) -> UnitPoint { UnitPoint(x: q.x / max(1, size.width), y: q.y / max(1, size.height)) }

    /// Part of the open side: `a`…`b` across the board, `inset` from its ends.
    private func strip(_ a: CGFloat, _ b: CGFloat, _ inset: CGFloat) -> Path {
        func at(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
            let t = Self.mix(face[1], back[1], x), u = Self.mix(face[2], back[2], x)
            return Self.mix(t, u, y)
        }
        return Self.quad(at(a, inset), at(b, inset), at(b, 1 - inset), at(a, 1 - inset))
    }
    private static func mix(_ a: CGPoint, _ b: CGPoint, _ k: CGFloat) -> CGPoint { CGPoint(x: a.x + (b.x - a.x) * k, y: a.y + (b.y - a.y) * k) }
    private static func quad(_ a: CGPoint, _ b: CGPoint, _ c: CGPoint, _ d: CGPoint) -> Path {
        Path { $0.addLines([a, b, c, d]); $0.closeSubpath() }
    }
}

/// The colours along a cover's top and right edges (cached once its art is decoded).
@MainActor
private enum SleeveEdges {
    struct Edges { let top: [Color], side: [Color] }
    private static var cache: [UUID: Edges] = [:]
    private static let plain = Edges(top: [Color(white: 0.24), Color(white: 0.24)], side: [Color(white: 0.12), Color(white: 0.12)])

    static func of(_ album: Album) -> Edges {
        if let e = cache[album.id] { return e }
        guard let cg = SleeveTone.image(for: album) else { return plain }
        let n = 16
        var buf = [UInt8](repeating: 0, count: n * n * 4)
        guard let ctx = CGContext(data: &buf, width: n, height: n, bitsPerComponent: 8, bytesPerRow: n * 4,
                                  space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return plain }
        ctx.interpolationQuality = .medium
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: n, height: n))
        func color(_ x: Int, _ y: Int, times k: Double, plus add: Double) -> Color {
            let i = (y * n + x) * 4                       // row 0 = the image's top
            let c = (0..<3).map { min(1, Double(buf[i + $0]) / 255 * k + add) }
            return Color(.sRGB, red: c[0], green: c[1], blue: c[2], opacity: 1)
        }
        // Lit from above: the top edge catches the light, the side falls into shade.
        let e = Edges(top: (0..<n).map { color($0, 0, times: 1.02, plus: 0.08) },
                      side: (0..<n).map { color(n - 1, $0, times: 0.62, plus: 0.02) })
        cache[album.id] = e
        return e
    }
}
