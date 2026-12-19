import SwiftUI
import CoreImage
import CabinCore

/// "Ring" cover carousel: covers stand on the inside of one big cylinder and are all
/// seen through ONE shared camera, so the row curves as a single object with a single vanishing
/// point (the per-card `rotation3DEffect` decks give every cover its own perspective).
///
/// The row position is continuous (`Double`, album units: slot k is centred at position k):
/// drag/trackpad move it 1:1 under the finger, a release coasts and settles on the nearest album,
/// a click eases the short way round. `state.front` changes once, when the row commits to an album.
struct RingDeck: View {
    @EnvironmentObject var state: AppState
    @EnvironmentObject var player: PlayerEngine
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// Settings › Cover carousel › Listening marks: ring wear on well-played sleeves.
    @AppStorage("listeningMarks") private var listeningMarks = true

    // Cylinder, in units of the card width W (after myplastic.app's cover row: R 900, Z 540,
    // perspective 1100 at W 250).
    private static let radius = 3.6, axisZ = 2.16, camera = 4.4
    private static let step = 18.0          // degrees between neighbouring covers
    private static let maxAngle = 84.0      // covers further round than this are behind the camera

    /// Rest/target position. While a tween runs this already holds its destination.
    @State private var live: Double = 0
    @State private var tween: RingTween?
    @State private var dragStart: Double?
    /// `state.front` when the drag began — if a key/button moves it meanwhile, that wins on release.
    @State private var dragFront: Int?
    @State private var didDrag = false
    @State private var snapTask: Task<Void, Never>?
    /// Pointer height over the deck, −1 (top) … 1 (bottom); tilts the camera a touch.
    @State private var tiltTarget: Double = 0
    @State private var tiltSettled = true
    @State private var cam = RingCamera()
    @State private var appeared = false
    /// When the launch intro started (nil once it's over).
    @State private var introStart: Date?
    private static var didIntro = false
    /// Root-space frame + owner id for the activity overlay's cover hand-off (CoverActivity.swift).
    @State private var deckFrame = DeckFrameBox()
    @State private var coverOwner = UUID()

    private var playingID: UUID? { player.playingAlbumID(fallback: state.nowPlayingAlbumID) }

    /// QA hook: CABIN_RING_WEAR=0…1 gives every sleeve that much ring wear (screenshots).
    static let qaWear = ProcessInfo.processInfo.environment["CABIN_RING_WEAR"].flatMap(Double.init)

    /// A sleeve's ring wear (0…1) from its play count, ignoring the Listening marks setting.
    static func wear(_ album: Album, _ state: AppState) -> Double {
        qaWear ?? VinylPatina.wear(forCount: state.playCount(forAlbum: album.id))
    }

    var body: some View {
        GeometryReader { geo in
            // The row runs to the window's edges, past the screen's side padding (assumed
            // symmetric), so covers slide off the window's sides rather than a margin's edge.
            let bleed = max(0, geo.frame(in: .global).minX)
            let size = CGSize(width: geo.size.width + 2 * bleed, height: geo.size.height)
            let w = Self.cardWidth(for: geo.size)
            ZStack {
                if state.visibleAlbums.isEmpty {
                    Text("Nothing here yet").font(.uiTitle3).foregroundStyle(.secondary)
                }
                TimelineView(.animation(paused: tween == nil && tiltSettled && introStart == nil)) { tl in
                    let pos = position(at: tl.date)
                    let tilt = reduceMotion ? 0 : cam.step(toward: tiltTarget, now: tl.date)
                    let cards = layout(pos: pos, tilt: tilt, w: w, size: size, now: tl.date)
                    ZStack {
                        ForEach(cards) { c in
                            sleeve(c, w: w, wear: listeningMarks ? Self.wear(c.album, state) : 0)
                                .projectionEffect(c.projection)
                                .opacity(c.opacity)
                                .zIndex(c.z)
                                .allowsHitTesting(false)
                        }
                    }
                    .frame(width: size.width, height: size.height)
                    .onChange(of: abs(tilt - tiltTarget) < 0.002) { _, settled in
                        if settled { tiltSettled = true }
                    }
                    .onChange(of: introStart != nil && tl.date.timeIntervalSince(introStart ?? tl.date) > CrateIntro.length(slots: 6)) { _, done in
                        if done { introStart = nil }
                    }
                }
            }
            .frame(width: size.width, height: size.height)
            // Clip only at the window's sides; covers may overhang the row vertically.
            .mask(Rectangle().padding(.vertical, -size.height))
            .contentShape(Rectangle())
            .gesture(dragGesture(w: w))
            .simultaneousGesture(SpatialTapGesture().onEnded { tap($0.location, w: w, size: size) })
            .onContinuousHover { phase in
                switch phase {
                case .active(let pt):
                    cam.pointer = (pt, w, size)
                    tiltTarget = max(-1, min(1, pt.y / max(1, size.height) * 2 - 1))
                case .ended:
                    cam.pointer = nil
                    tiltTarget = 0
                }
                // Run the timeline only while the camera has somewhere to go: the settle check
                // below fires on a change, so a target the tilt already sits on must not unpause it.
                if !reduceMotion && abs(tiltTarget - cam.tilt) >= 0.002 { tiltSettled = false }
            }
            .onScrollWheel { dx, dy, precise, _ in scroll(dx: dx, dy: dy, precise: precise, w: w) }
            .offset(x: -bleed)
            // The orbiting-covers overlay is flying these sleeves: hide the originals meanwhile.
            .opacity(state.coverActivity?.hidesCrate == true ? 0 : 1)
            // Swap instantly: the overlay draws the same covers in the same places.
            .animation(nil, value: state.coverActivity?.hidesCrate)
            .opacity(state.launchIntro?.holdsDeck == true ? 0 : 1)
            // During a Crate ⇄ Grid zoom the overlay draws the covers; the real ones come back as it lands.
            .opacity(state.zoomFlight.map { !$0.landed } == true ? 0 : 1)
        }
        .background {
            Color.clear.onGeometryChange(for: CGRect.self) { $0.frame(in: .named(CrateCoverSource.space)) } action: { [deckFrame] in
                deckFrame.frame = $0
            }
        }
        // Right-click acts on the sleeve under the pointer, not always the centre one.
        .appContextMenu { albumMenuItems(for: albumUnderPointer() ?? state.current, state: state, player: player) }
        .onAppear(perform: appear)
        .onAppear {
            // The orbit overlay keeps the sleeves' ring wear while it flies them (read live, so a
            // Settings change made while the Ring is up still applies).
            CrateCoverSource.shared.register(coverOwner, wear: { [state] album in
                Self.shownWear(album, state)
            }) { coverQuads() }
        }
        .onDisappear { CrateCoverSource.shared.unregister(coverOwner) }
        .onChange(of: state.front) { _, new in follow(front: new) }
        .onChange(of: ListKey(state.visibleAlbums)) { _, _ in jump() }
        .accessibilityElement()
        .accessibilityLabel("Albums")
        .accessibilityValue(state.visibleAlbums.isEmpty ? "None" : "\(state.current.title) by \(state.current.artist)")
        .accessibilityHint("Swipe up or down to change album; double-tap to open it.")
        .accessibilityAddTraits(.isButton)
        .accessibilityAction {
            if !state.visibleAlbums.isEmpty { state.openedAlbumID = state.current.id }
        }
        .accessibilityAdjustableAction { dir in
            switch dir {
            case .increment: state.flip(1)
            case .decrement: state.flip(-1)
            @unknown default: break
            }
        }
    }

    /// `wear`, or none with Listening marks off — read live, for copies of the sleeves drawn elsewhere.
    private static func shownWear(_ album: Album, _ state: AppState) -> Double {
        UserDefaults.standard.object(forKey: "listeningMarks") as? Bool ?? true ? wear(album, state) : 0
    }

    private func sleeve(_ c: Card, w: CGFloat, wear: Double) -> some View {
        SleeveFace(album: c.album, extrude: c.extrude, wear: wear)
            .frame(width: w, height: w)
            .shadow(color: .black.opacity(0.22), radius: w * 0.045, y: w * 0.025)
            // The playing record, wherever it sits on the row.
            .modifier(PlayingCoverMark(active: c.album.id == playingID, side: w))
    }

    // MARK: Geometry

    /// Every sleeve on screen, as root-space corners, for the activity overlay to lift off.
    private func coverQuads() -> [CoverQuad] {
        guard let f = deckFrame.frame, f.width > 1, f.height > 1 else { return [] }
        let w = Self.cardWidth(for: f.size)
        let bleed = max(0, f.minX)
        let size = CGSize(width: f.width + 2 * bleed, height: f.height)
        // Cards are laid out centred in the bled row, which is shifted back by the bleed.
        let tl = CGPoint(x: f.minX + (f.width - w) / 2, y: f.minY + (f.height - w) / 2)
        let pos = position(at: Date())
        return layout(pos: pos, tilt: cam.tilt, w: w, size: size).map { c in
            CoverQuad(album: c.album, corners: c.corners.map { CGPoint(x: $0.x + tl.x, y: $0.y + tl.y) },
                      depth: c.z, rank: abs(Double(c.id) - pos),
                      sleeve: AnyView(sleeve(c, w: w, wear: Self.shownWear(c.album, state))), sleeveSide: w,
                      corner: 2.5 / w)
        }
    }

    // Pointer tilt: the camera rises/falls a little and the row shifts the other way.
    private func cameraY(tilt: Double, size: CGSize) -> Double { tilt * 0.07 * Double(size.height) }
    private func rowY(tilt: Double, w: CGFloat) -> Double { -tilt * 0.2 * Double(w) }

    private struct Card: Identifiable {
        let id: Int            // ring slot (unbounded), stable while the row moves
        let album: Album
        let projection: ProjectionTransform
        /// How far the sleeve's outer edge shows past the face (face-local points, ± = side).
        let extrude: CGFloat
        let z: Double
        let corners: [CGPoint] // projected, in card-local coords (for hit testing)
        var opacity: Double = 1
    }

    /// Sleeve thickness — a real 12" sleeve is ~1% of its width; a touch more reads as cardboard.
    private func sleeveDepth(_ w: CGFloat) -> CGFloat { max(1.5, w * 0.012) }

    /// Big enough to read, small enough that ~2½ covers show either side of the centre. A deck
    /// that's tall for its width (the full-height small layout, narrow windows) has room to spare
    /// vertically, so it trades a neighbour for bigger covers: ~2½ per side when wide → ~1½ when tall.
    static func cardWidth(for size: CGSize) -> CGFloat {
        let aspect = size.height / max(1, size.width)
        let t = max(0, min(1, (aspect - 0.35) / 0.25))      // 0 wide … 1 tall
        let perWidth = 3.8 - 0.8 * t
        return max(60, min(size.width / perWidth, size.height / 1.2, 520))
    }

    /// Screen distance between the centre cover and its neighbour — px of drag per album.
    private func pxPerAlbum(_ w: CGFloat) -> CGFloat {
        let a = Self.step * .pi / 180
        let x = Self.radius * sin(a), z = Self.axisZ - Self.radius * cos(a)
        return w * x * Self.camera / (Self.camera - z)
    }

    private func layout(pos: Double, tilt: Double, w: CGFloat, size: CGSize, now: Date = Date()) -> [Card] {
        let albums = state.visibleAlbums
        let n = albums.count
        guard n > 0 else { return [] }
        let center = Int(pos.rounded())
        // Never show the same album twice: a small library gets a partial ring.
        let left = min(6, (n - 1) / 2), right = min(6, n / 2)
        let h = Double(w) / 2
        let d = Self.camera * Double(w)
        let cy = cameraY(tilt: tilt, size: size)          // camera height (perspective origin)
        let y0 = rowY(tilt: tilt, w: w)                   // the row dips the other way
        var out: [Card] = []
        for k in (center - left)...(center + right) {
            let deg = (Double(k) - pos) * Self.step
            guard abs(deg) <= Self.maxAngle else { continue }
            let a = deg * .pi / 180
            let x0 = Self.radius * sin(a) * Double(w)
            let z0 = (Self.axisZ - Self.radius * cos(a)) * Double(w)
            let s = d / (d - z0)
            // Cull covers entirely off the sides.
            if abs(x0 * s) - h * s * 1.4 > Double(size.width) / 2 { continue }
            // The sleeve's own axes on the ring: across the face, down, and out of the face.
            let sinA = sin(a), cosA = cos(a)
            let ex = V3(cosA, 0, sinA), ey = V3(0, 1, 0)
            // Launch: each sleeve rises into the row from below, the middle one (furthest
            // back on the curve) first, then outward.
            var rise = 0.0, opacity = 1.0
            if let start = introStart {
                let u = CrateIntro.progress(slot: Double(abs(k - center)), since: start, now: now)
                rise = (1 - CrateIntro.ease(u)) * Double(size.height) * 0.9
                // Invisible while still down over the caption; fades in as it nears the row.
                opacity = max(0, min(1, 1 - rise / (Double(size.height) * 0.45)))
            }
            let c = V3(x0, y0 + rise, z0)                           // face centre
            let cam = Cam(d: d, cy: cy)
            let front = cam.project(origin: c - ex * h - ey * h, e1: ex, e2: ey,
                                    viewW: Double(w), viewH: Double(w))
            // Sleeve thickness, drawn in the face's plane (a true 3D edge is almost edge-on from
            // this camera, so it wouldn't read): just the outer side — a sleeve is a few
            // millimetres of board — showing more the further round the cover is.
            let t = Double(sleeveDepth(w))
            let side: Double = deg > 0.5 ? 1 : (deg < -0.5 ? -1 : 0)
            let extrude = CGFloat(side * t * (0.4 + 0.6 * min(1, abs(sinA) * 1.6)))
            let corners = [CGPoint(x: 0, y: 0), CGPoint(x: w, y: 0), CGPoint(x: w, y: w), CGPoint(x: 0, y: w)]
                .map { $0.applying(front) }
            out.append(Card(id: k, album: albums[((k % n) + n) % n], projection: front,
                            extrude: extrude, z: z0, corners: corners, opacity: opacity))
        }
        return out
    }

    // MARK: Motion

    private func position(at date: Date) -> Double { tween?.value(at: date) ?? live }

    private func wrap(_ k: Int) -> Int {
        let n = max(1, state.visibleAlbums.count)
        return ((k % n) + n) % n
    }

    /// Ease the row to `target`; commits `state.front` immediately so the panel follows the click.
    private func animate(to target: Double, duration: Double, curve: RingTween.Curve) {
        snapTask?.cancel()                // a pending trackpad settle mustn't override this move
        let from = position(at: Date())
        let dur = reduceMotion ? 0.001 : duration
        let t = RingTween(from: from, to: target, start: Date(), duration: dur, curve: curve)
        tween = t
        live = target
        commitFront(target)
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(dur + 0.02))
            if tween?.id == t.id { tween = nil }
        }
    }

    private func commitFront(_ pos: Double) {
        let idx = wrap(Int(pos.rounded()))
        guard state.front != idx else { return }
        var tx = Transaction(); tx.disablesAnimations = true
        withTransaction(tx) { state.front = idx }
    }

    /// Settle after a drag/scroll: coast on with the release velocity, land on the nearest album.
    /// Duration matches the ease-out's starting slope to the release speed, so there is no jolt.
    private func settle(velocity v: Double) {
        let p = position(at: Date())
        let target = max(p - 15, min(p + 15, p + v * 0.3)).rounded()
        let dist = abs(target - p)
        if abs(v) > 0.5 && dist > 0.05 {
            animate(to: target, duration: max(0.25, min(1.2, 3 * dist / abs(v))), curve: .out)
        } else {
            animate(to: target, duration: 0.32, curve: .inOut)
        }
    }

    /// Something else moved `state.front` (arrow keys, ◀ ▶, a filter): roll the short way round.
    private func follow(front new: Int) {
        let n = state.visibleAlbums.count
        let here = Int(live.rounded())
        guard n > 0, new != wrap(here), dragStart == nil else { return }
        var d = (new - wrap(here)) % n
        if d >= (n + 1) / 2 { d -= n } else if d < -n / 2 { d += n }
        animate(to: Double(here + d), duration: min(1.1, 0.4 + 0.15 * Double(abs(d))), curve: .inOut)
    }

    /// Cheap identity for the visible list: a filter/sort change that keeps the count still
    /// changes the ends.
    private struct ListKey: Equatable {
        let count: Int, first: UUID?, last: UUID?
        init(_ a: [Album]) { count = a.count; first = a.first?.id; last = a.last?.id }
    }

    /// The list changed under the row: stand on `state.front` without rolling through it.
    private func jump() {
        tween = nil
        snapTask?.cancel()
        // Mid-drag: re-anchor so the finger keeps moving the row on from the new front.
        if let start = dragStart { dragStart = Double(state.front) - (live - start); dragFront = state.front }
        live = Double(state.front)
    }

    private func appear() {
        guard !appeared else { return }
        appeared = true
        live = Double(state.front)
        // QA hook: CABIN_RING_TILT=-1…1 holds the pointer tilt (screenshots without mouse input).
        if let t = ProcessInfo.processInfo.environment["CABIN_RING_TILT"].flatMap(Double.init) {
            tiltTarget = max(-1, min(1, t)); tiltSettled = false
        }
        // Once per launch the sleeves rise into the row one after another (CABIN_INTRO=1 replays).
        if state.launchIntro != nil { Self.didIntro = true; return }   // the drawn opening brings them in
        if (CrateIntro.forced || !Self.didIntro) && state.zoomFlight == nil && !reduceMotion && !state.visibleAlbums.isEmpty {
            Self.didIntro = true
            introStart = Date().addingTimeInterval(0.15)
        }
    }

    // MARK: Input

    private func dragGesture(w: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: 6)
            .onChanged { value in
                if dragStart == nil {
                    dragStart = position(at: Date())
                    dragFront = state.front
                    tween = nil
                    snapTask?.cancel()
                }
                didDrag = true
                live = (dragStart ?? live) - value.translation.width / pxPerAlbum(w)
            }
            .onEnded { value in
                dragStart = nil
                if let f = dragFront, f != state.front {
                    follow(front: state.front)
                } else {
                    settle(velocity: -value.velocity.width / pxPerAlbum(w))
                }
                dragFront = nil
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { didDrag = false }
            }
    }

    private func scroll(dx: CGFloat, dy: CGFloat, precise: Bool, w: CGFloat) {
        let raw = abs(dx) >= abs(dy) ? dx : dy
        guard raw != 0 else { return }
        if !precise {
            // Notched wheel: one album per notch (wheel down → forward).
            let base = (tween?.to ?? live).rounded()
            animate(to: base - (raw > 0 ? 1 : -1), duration: 0.35, curve: .inOut)
            return
        }
        // Trackpad (incl. momentum): the row follows the fingers 1:1, then settles once the
        // events stop. Swipe left (dx < 0) → forward, like the other decks.
        if tween != nil { live = position(at: Date()); tween = nil }
        live -= raw / pxPerAlbum(w)
        snapTask?.cancel()
        snapTask = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(90))
            guard !Task.isCancelled else { return }
            settle(velocity: 0)
        }
    }

    /// The frontmost sleeve under a point in the deck.
    private func card(at location: CGPoint, pos: Double, w: CGFloat, size: CGSize) -> Card? {
        let cards = layout(pos: pos, tilt: cam.tilt, w: w, size: size)
        // Card-local coords: every card is laid out centred in the deck.
        let local = CGPoint(x: location.x - (size.width - w) / 2, y: location.y - (size.height - w) / 2)
        return cards.filter { contains($0.corners, local) }.max { $0.z < $1.z }
    }

    private func albumUnderPointer() -> Album? {
        guard let p = cam.pointer else { return nil }
        return card(at: p.point, pos: position(at: Date()), w: p.w, size: p.size)?.album
    }

    private func tap(_ location: CGPoint, w: CGFloat, size: CGSize) {
        guard !didDrag else { return }
        let pos = position(at: Date())
        guard let hit = card(at: location, pos: pos, w: w, size: size) else { return }
        if hit.id == Int(pos.rounded()) && abs(pos - Double(hit.id)) < 0.3 {
            state.openedAlbumID = hit.album.id
        } else {
            let d = abs(Double(hit.id) - pos)
            animate(to: Double(hit.id), duration: min(1.1, 0.4 + 0.15 * d), curve: .inOut)
        }
    }

    /// Point-in-convex-quad (projected corners keep their winding).
    private func contains(_ q: [CGPoint], _ p: CGPoint) -> Bool {
        var sign: CGFloat = 0
        for i in 0..<q.count {
            let a = q[i], b = q[(i + 1) % q.count]
            let c = (b.x - a.x) * (p.y - a.y) - (b.y - a.y) * (p.x - a.x)
            if c != 0 {
                if sign == 0 { sign = c } else if (c > 0) != (sign > 0) { return false }
            }
        }
        return true
    }
}

/// The launch intro shared by the Ring and Stack decks: sleeves rise into place one after
/// another with a small overshoot, like records dropped into a crate.
enum CrateIntro {
    static let duration = 0.8, stagger = 0.07
    /// QA hook: CABIN_INTRO=1 replays the intro every time a deck appears.
    static let forced = ProcessInfo.processInfo.environment["CABIN_INTRO"] == "1"

    /// 0…1 progress of the sleeve that starts `slot` staggers after `start`.
    static func progress(slot: Double, since start: Date, now: Date) -> Double {
        max(0, min(1, (now.timeIntervalSince(start) - slot * stagger) / duration))
    }

    /// Ease-out with a slight overshoot.
    static func ease(_ u: Double) -> Double {
        let c1 = 1.1, c3 = c1 + 1
        return 1 + c3 * pow(u - 1, 3) + c1 * pow(u - 1, 2)
    }

    /// Total time until the last of `slots` sleeves lands.
    static func length(slots: Int) -> Double { duration + stagger * Double(slots) + 0.05 }
}

/// One eased move of the row.
struct RingTween {
    enum Curve { case inOut, out }
    let id = UUID()
    let from: Double, to: Double, start: Date, duration: Double, curve: Curve

    func value(at date: Date) -> Double {
        let u = max(0, min(1, date.timeIntervalSince(start) / duration))
        let e: Double
        switch curve {
        case .inOut: e = u < 0.5 ? 4 * u * u * u : 1 - pow(2 - 2 * u, 3) / 2
        case .out:   e = 1 - pow(1 - u, 3)
        }
        return from + (to - from) * e
    }
}

/// Smoothed camera tilt, stepped once per rendered frame (a reference so the timeline can
/// advance it without a state write per frame).
final class RingCamera {
    var tilt: Double = 0
    /// Last pointer position over the deck (with the deck's card width and size), for the
    /// right-click menu; not state, so hovering doesn't re-render.
    var pointer: (point: CGPoint, w: CGFloat, size: CGSize)?
    private var last: Date?

    func step(toward target: Double, now: Date) -> Double {
        let dt = min(0.05, max(0, now.timeIntervalSince(last ?? now)))
        last = now
        tilt += (target - tilt) * (1 - pow(4e-4, dt))
        if abs(target - tilt) < 0.002 { tilt = target }
        return tilt
    }
}

// MARK: - Projection

struct V3 {
    var x, y, z: Double
    init(_ x: Double, _ y: Double, _ z: Double) { self.x = x; self.y = y; self.z = z }
    static func + (a: V3, b: V3) -> V3 { V3(a.x + b.x, a.y + b.y, a.z + b.z) }
    static func - (a: V3, b: V3) -> V3 { V3(a.x - b.x, a.y - b.y, a.z - b.z) }
    static func * (a: V3, k: Double) -> V3 { V3(a.x * k, a.y * k, a.z * k) }
}

/// The deck's one camera: perspective distance `d`, origin at the deck centre shifted down `cy`.
/// Space is centred on the deck: x right, y down, z toward the viewer.
struct Cam {
    let d: Double, cy: Double

    /// The 3×3 projective transform that draws a flat view (`viewW`×`viewH`, laid out centred in
    /// the deck) onto the plane `origin + px·e1 + py·e2` seen through this camera.
    func project(origin o: V3, e1: V3, e2: V3, viewW: Double, viewH: Double) -> ProjectionTransform {
        // w = 1 − z/d;  out = (P.xy, with the perspective origin at (0, cy)) / w, then shifted
        // back by half the view's size into its own coordinates.
        let ox = viewW / 2, oy = viewH / 2
        var m = ProjectionTransform()
        m.m13 = -e1.z / d
        m.m23 = -e2.z / d
        m.m33 = 1 - o.z / d
        m.m11 = e1.x + ox * m.m13
        m.m21 = e2.x + ox * m.m23
        m.m31 = o.x + ox * m.m33
        m.m12 = e1.y + (cy + oy) * m.m13
        m.m22 = e2.y + (cy + oy) * m.m23
        m.m32 = o.y - cy + (cy + oy) * m.m33
        return m
    }
}

// MARK: - Cardboard sleeve

/// A record sleeve: the cover printed on matte board, with the board's thickness showing along
/// the outer side, paper grain, a soft sheen, a worn lighter edge, and the ring a record wears
/// into the sleeve over many plays.
private struct SleeveFace: View {
    let album: Album
    /// Outer-edge width in face-local points (+ right side, − left side, 0 none).
    let extrude: CGFloat
    /// Play-count wear 0…1 (VinylPatina.wear) — deepens the ring wear; 0 when Listening marks is off.
    let wear: Double

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width
            ZStack {
                edge(w)
                face(w)
            }
        }
    }

    /// The board's thickness: the cover stretched just past the face so the strip picks up the
    /// print's own edge colours (it wraps round the fold), masked to the strip, lit like paper.
    @ViewBuilder
    private func edge(_ w: CGFloat) -> some View {
        let dx = extrude
        if dx != 0 {
            AlbumArt(album: album, corner: 0)
                .frame(width: w, height: w)
                .scaleEffect(x: (w + abs(dx)) / w, y: 1)
                .offset(x: dx / 2)
                .overlay {
                    ZStack {
                        // Paper edge: the fold catches light, the cut board behind it is a touch darker.
                        LinearGradient(colors: [.white.opacity(0.22), .black.opacity(0.18)],
                                       startPoint: dx > 0 ? .leading : .trailing,
                                       endPoint: dx > 0 ? .trailing : .leading)
                        SleeveGrain.image.resizable(resizingMode: .tile).blendMode(.overlay).opacity(0.7)
                    }
                }
                .mask(SleeveEdgeStrip(dx: dx))
        }
    }

    private func face(_ w: CGFloat) -> some View {
        AlbumArt(album: album, corner: 2.5)
            .overlay { ringWear(w) }
            .overlay {
                // Matte board: grain + a broad, soft light falling from the top-left.
                SleeveGrain.image.resizable(resizingMode: .tile)
                    .blendMode(.overlay).opacity(0.55)
                LinearGradient(colors: [.white.opacity(0.10), .clear, .black.opacity(0.14)],
                               startPoint: .topLeading, endPoint: .bottomTrailing)
            }
            .overlay {
                // Scuffed board edge catching light — the fold where face meets edge.
                RoundedRectangle(cornerRadius: 2.5)
                    .strokeBorder(Color.white.opacity(0.18), lineWidth: max(0.75, w * 0.004))
                    .blur(radius: 0.4)
            }
            .clipShape(RoundedRectangle(cornerRadius: 2.5))
    }

    private func ringWear(_ w: CGFloat) -> some View {
        SleeveWearMarks(album: album, wear: wear, side: w)
    }
}

/// Ring wear: the disc inside slowly marks the board — only on albums you've actually played
/// a lot (none below ~8 plays). Records stand upright, so it starts as scuffs along the bottom
/// and works its way round with plays: the print rubs off there (paler, greyer artwork, in
/// the cover's own colours) and the disc pushes the board into a low plateau, catching the
/// top-left light on its rim, its label and the spindle. Shared by the Ring's sleeves and the
/// activity overlay's flying copies of them (CoverActivity.swift).
struct SleeveWearMarks: View {
    let album: Album
    /// Play-count wear 0…1 (VinylPatina.wear).
    let wear: Double
    /// The sleeve's width.
    let side: CGFloat

    var body: some View {
        let k = SleeveWear.strength(wear)
        let w = side
        if k > 0 {
            let marks = SleeveWear.marks(strength: k, seed: Int(album.id.uuid.0))
            ZStack {
                // Ink loss, masked to the scuffed band.
                AlbumArt(album: album, corner: 0)
                    .saturation(0.15).brightness(0.16).contrast(0.72)
                    .mask(marks.band.resizable())
                    .opacity(min(1, k * 1.6))
                // The plateau: a whisper of lift inside the disc.
                LinearGradient(colors: [.white.opacity(0.4 * k), .black.opacity(0.35 * k)],
                               startPoint: .topLeading, endPoint: .bottomTrailing)
                    .mask(Circle().padding(w * SleeveWear.discInset)
                        .offset(y: w * SleeveWear.drop))
                    .blendMode(.softLight)
                // Rim, label and spindle relief.
                marks.relief.resizable()
            }
            .allowsHitTesting(false)
        }
    }
}

/// Bakes the sleeve's ring-wear marks once per (strength step, album seed) into small images,
/// so the Ring's per-frame redraw only composites them. Geometry is in sleeve-width units.
@MainActor
private enum SleeveWear {
    static let px = 256
    static let steps = 16
    /// Disc edge inset and how far the disc has sagged toward the bottom of the sleeve.
    static let discInset = 0.06, drop = 0.01

    struct Marks { let band: Image; let relief: Image }
    private struct Key: Hashable { let step: Int; let seed: Int }
    private static var cache: [Key: Marks] = [:]
    private static let ci = CIContext(options: [.cacheIntermediates: false])

    /// 0 below ~8 plays (wear 0.2), 1 when fully worn.
    static func strength(_ wear: Double) -> Double { max(0, min(1, (wear - 0.2) / 0.8)) }

    static func marks(strength k: Double, seed: Int) -> Marks {
        let key = Key(step: Int((k * Double(steps)).rounded()), seed: abs(seed % 4))
        if let m = cache[key] { return m }
        let m = Marks(band: band(Double(key.step) / Double(steps), seed: key.seed),
                      relief: relief(Double(key.step) / Double(steps)))
        cache[key] = m
        return m
    }

    // MARK: Geometry (y down, angle π/2 = bottom)

    private static let w = Double(px)
    private static let sw = w * 0.03                          // band width
    private static let R = w / 2 - w * 0.045 - sw / 2        // band centre radius
    private static let C = CGPoint(x: w / 2, y: w / 2 + w * drop)

    /// Records stand upright: the bottom of the ring takes the weight.
    private static func gravity(_ a: Double) -> Double { pow((1 + sin(a)) / 2, 1.4) }
    /// Fragments start at the bottom and spread both ways round as plays add up.
    private static func grown(_ a: Double, _ k: Double) -> Double {
        let d = abs(atan2(sin(a - .pi / 2), cos(a - .pi / 2)))
        let reach = Double.pi * (0.15 + 1.05 * k)
        return d < reach ? 1 : max(0, 1 - (d - reach) / 0.35)
    }

    /// A ring as short chords, each with its own width/alpha/colour.
    private static func ring(_ c: CGContext, center: CGPoint, radius r: Double, steps n: Int = 240,
                             _ style: (Double) -> (width: Double, alpha: Double)?, color: CGColor) {
        c.setLineCap(.butt)
        for i in 0..<n {
            let a0 = Double(i) / Double(n) * 2 * .pi, a1 = (Double(i) + 1.15) / Double(n) * 2 * .pi
            guard let s = style((a0 + a1) / 2), s.alpha > 0.002 else { continue }
            c.setStrokeColor(color.copy(alpha: min(1, s.alpha)) ?? color)
            c.setLineWidth(s.width)
            c.move(to: CGPoint(x: center.x + r * cos(a0), y: center.y + r * sin(a0)))
            c.addLine(to: CGPoint(x: center.x + r * cos(a1), y: center.y + r * sin(a1)))
            c.strokePath()
        }
    }

    private static func context(flipped: Bool = true) -> CGContext {
        let c = CGContext(data: nil, width: px, height: px, bitsPerComponent: 8, bytesPerRow: 0,
                          space: CGColorSpaceCreateDeviceRGB(),
                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        if flipped { c.translateBy(x: 0, y: w); c.scaleBy(x: 1, y: -1) }   // y down
        return c
    }

    private static func blurred(_ img: CGImage, _ sigma: Double) -> CGImage {
        let out = CIImage(cgImage: img).clampedToExtent().applyingGaussianBlur(sigma: sigma)
            .cropped(to: CGRect(x: 0, y: 0, width: px, height: px))
        return ci.createCGImage(out, from: out.extent) ?? img
    }

    private static func image(_ cg: CGImage) -> Image { Image(decorative: cg, scale: 1) }

    /// Where the print has rubbed off: a gravity-weighted band, broken up into scuffs.
    private static func band(_ k: Double, seed: Int) -> Image {
        let c = context()
        ring(c, center: C, radius: R, { a in
            let g = gravity(a)
            return (sw * 1.25 * (0.5 + 1.1 * g), grown(a, k) * (0.35 + 0.65 * g))
        }, color: CGColor(gray: 1, alpha: 1))
        let soft = blurred(c.makeImage()!, w * 0.006)
        // Scuff: multiply by coarse noise (2px cells).
        let n = px
        let out = context(flipped: false)   // drawing an image into a flipped context would invert it
        out.draw(soft, in: CGRect(x: 0, y: 0, width: n, height: n))
        let bpr = out.bytesPerRow
        let buf = out.data!.bindMemory(to: UInt8.self, capacity: n * bpr)
        var s = UInt32(truncatingIfNeeded: 0x9E37_79B9 &+ seed &* 7919)
        var cells = [UInt8](repeating: 0, count: (n / 2) * (n / 2))
        for i in cells.indices { s = s &* 1_664_525 &+ 1_013_904_223; cells[i] = UInt8(s >> 24) }
        for y in 0..<n { for x in 0..<n {
            let v = UInt16(cells[(y / 2) * (n / 2) + x / 2]), i = y * bpr + x * 4
            for ch in 0..<4 { buf[i + ch] = UInt8(UInt16(buf[i + ch]) * v / 255) }
        } }
        return image(out.makeImage()!)
    }

    /// The disc's raised outline: highlight up-left, shadow down-right, plus label and spindle.
    private static func relief(_ k: Double) -> Image {
        let c = context()
        let lightAngle = -3 * Double.pi / 4
        let lit = { (a: Double) in max(0, cos(a - lightAngle)) }, shd = { (a: Double) in max(0, -cos(a - lightAngle)) }
        let o = w * 0.0045
        let up = CGPoint(x: C.x - o, y: C.y - o), down = CGPoint(x: C.x + o, y: C.y + o)
        let rim = R + sw * 0.55, label = R * 0.36
        let white = CGColor(gray: 1, alpha: 1), black = CGColor(gray: 0, alpha: 1)
        ring(c, center: up, radius: rim, { a in (w * 0.008, k * lit(a) * grown(a, k)) }, color: white)
        ring(c, center: down, radius: rim, { a in (w * 0.009, k * shd(a) * grown(a, k)) }, color: black)
        ring(c, center: up, radius: label, { a in (w * 0.006, k * 0.7 * lit(a)) }, color: white)
        ring(c, center: down, radius: label, { a in (w * 0.006, k * 0.75 * shd(a)) }, color: black)
        // Spindle bump.
        let r = w * 0.018
        let g = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: [
            CGColor(gray: 1, alpha: 0.22 * k), CGColor(gray: 1, alpha: 0.05 * k), CGColor(gray: 0, alpha: 0.16 * k),
        ] as CFArray, locations: [0, 0.6, 1])!
        c.saveGState()
        c.addEllipse(in: CGRect(x: C.x - r, y: C.y - r, width: 2 * r, height: 2 * r)); c.clip()
        c.drawRadialGradient(g, startCenter: up, startRadius: 0, endCenter: C, endRadius: r, options: [])
        c.restoreGState()
        return image(blurred(c.makeImage()!, w * 0.0025))
    }
}

/// The sleeve's outer edge strip, in the face's coordinates: the right edge for dx > 0, the
/// left for dx < 0 (the face is the rect's own bounds).
private struct SleeveEdgeStrip: Shape {
    let dx: CGFloat

    func path(in r: CGRect) -> Path {
        let x = dx > 0 ? r.width : 0
        return Path(CGRect(x: min(x, x + dx), y: 0, width: abs(dx), height: r.height))
    }
}

/// A small tile of neutral-grey noise (blend `.overlay`: mid-grey is invisible, the variance
/// reads as paper grain). Built once.
private enum SleeveGrain {
    static let image: Image = {
        let n = 128
        var px = [UInt8](repeating: 255, count: n * n * 4)
        var seed: UInt32 = 0x9E37_79B9
        for i in 0..<(n * n) {
            seed = seed &* 1_664_525 &+ 1_013_904_223
            let v = UInt8(110 + Int(seed >> 24) % 37)       // 110…146 around mid-grey
            px[i * 4] = v; px[i * 4 + 1] = v; px[i * 4 + 2] = v
        }
        guard let provider = CGDataProvider(data: Data(px) as CFData),
              let cg = CGImage(width: n, height: n, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: n * 4,
                               space: CGColorSpaceCreateDeviceRGB(),
                               bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
                               provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
        else { return Image(systemName: "square") }
        return Image(decorative: cg, scale: 2)
    }()
}
