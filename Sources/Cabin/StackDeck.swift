import SwiftUI
import AppKit
import CabinCore

/// "Stack" cover carousel: record sleeves standing one behind the other in a crate, seen from the
/// front and a little above, so each sleeve behind the front one peeks out higher and smaller, with
/// the spine along its top edge showing (printed with the artist and album). Scrolling flips through the crate: the front sleeve slides
/// down and out toward you and the next one comes forward (and back again the other way).
///
/// Like the Ring, the position is continuous (`Double`, album units: slot k is in front at
/// position k), every sleeve is seen through one shared camera, and `state.front` changes only
/// when the crate commits to an album.
struct StackDeck: View {
    @EnvironmentObject var state: AppState
    @EnvironmentObject var player: PlayerEngine
    @Environment(\.palette) private var p
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    // Geometry, in units of the sleeve width W.
    private static let camera = 3.6       // perspective distance
    private static let gap = 0.42         // depth between neighbouring sleeves
    private static let above = 1.2        // camera height over the front sleeve's top edge (low → shallow crate, large front sleeve)
    private static let lean = 7.0         // degrees each sleeve leans back in the crate
    private static let board = 0.035      // spine thickness (exaggerated a touch so the edge reads; its print is texture, not text)
    private static let behind = 4         // sleeves drawn (front included): three peek out behind the front one
    /// Room kept under the front sleeve for the playing dot (`PlayingCoverMark` hangs ~0.06 W below
    /// the cover); the deck clips everything below its frame, so without it the dot was cut off.
    private static let markRoom = 0.1

    @State private var live: Double = 0
    @State private var tween: RingTween?
    @State private var dragStart: Double?
    @State private var dragFront: Int?
    @State private var didDrag = false
    @State private var snapTask: Task<Void, Never>?
    @State private var appeared = false
    /// When the launch intro started (nil once it's over): the sleeves rise into the crate one after
    /// another, the back one first.
    @State private var introStart: Date?
    @State private var pointer = StackPointer()
    @State private var deckFrame = DeckFrameBox()
    @State private var coverOwner = UUID()
    private static var didIntro = false

    private var playingID: UUID? { player.playingAlbumID(fallback: state.nowPlayingAlbumID) }

    var body: some View {
        GeometryReader { geo in
            let size = geo.size
            let w = Self.cardWidth(for: size)
            ZStack {
                if state.visibleAlbums.isEmpty {
                    Text("Nothing here yet").font(.uiTitle3).foregroundStyle(p.muted)
                }
                TimelineView(.animation(paused: tween == nil && introStart == nil)) { tl in
                    let cards = layout(pos: position(at: tl.date), w: w, size: size, now: tl.date)
                    ZStack {
                        ForEach(cards) { c in
                            ZStack {
                                SleeveSpine(album: c.album)
                                    .frame(width: w, height: w * CGFloat(Self.board))
                                    .projectionEffect(c.top)
                                face(c)
                                    .frame(width: w, height: w)
                                    .projectionEffect(c.face)
                            }
                            .frame(width: w, height: w)
                            // (0 while its cover is out on its way to, or back from, its album page.)
                            .opacity(state.flights.lifted == c.album.id ? 0 : c.opacity)
                            .zIndex(c.z)
                            .allowsHitTesting(false)
                        }
                    }
                    .frame(width: size.width, height: size.height)
                    .onChange(of: introStart != nil && tl.date.timeIntervalSince(introStart ?? tl.date) > introLength) { _, done in
                        if done { introStart = nil }
                    }
                }
            }
            .frame(width: size.width, height: size.height)
            // Clip only below the deck: the front sleeve leaves (and the intro arrives) through
            // the bottom edge, like flipping records out of a crate's front.
            .mask(Rectangle().padding(.top, -size.height).padding(.horizontal, -size.width))
            .contentShape(Rectangle())
            .gesture(dragGesture(w: w))
            .simultaneousGesture(SpatialTapGesture().onEnded { tap($0.location, w: w, size: size) })
            .onContinuousHover { phase in
                switch phase {
                case .active(let pt): pointer.at = (pt, w, size)
                case .ended: pointer.at = nil
                }
            }
            .onScrollWheel { dx, dy, precise, _ in scroll(dx: dx, dy: dy, precise: precise, w: w) }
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
        .appContextMenu { albumMenuItems(for: albumUnderPointer() ?? state.current, state: state, player: player) }
        .onAppear(perform: appear)
        .onAppear { CrateCoverSource.shared.register(coverOwner) { coverQuads() } }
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

    // MARK: Sleeve

    private func face(_ c: Card) -> some View {
        AlbumArt(album: c.album, corner: 0)
            .overlay {
                SleeveLight(shade: c.shade)
            }
            .clipShape(Self.faceShape)
            .overlay {
                Self.faceShape
                    .strokeBorder(Color.white.opacity(0.14), lineWidth: 0.75)
            }
            .shadow(color: .black.opacity(0.28), radius: 10, y: 6)
            .modifier(PlayingCoverMark(active: c.album.id == playingID, side: c.side))
    }

    /// Light from above: the top of each sleeve catches it, the bottom falls off a touch, and
    /// sleeves further back sit in the crate's shade. Shared with the activity overlay's copies.
    struct SleeveLight: View {
        let shade: Double
        var body: some View {
            ZStack {
                LinearGradient(colors: [.white.opacity(0.08), .clear, .black.opacity(0.12)],
                               startPoint: .top, endPoint: .bottom)
                Color.black.opacity(shade)
            }
        }
    }

    /// Spine + cover read as one sleeve: square where they meet at the fold, rounded only on the
    /// outside (the spine's back corners, the cover's bottom ones), so no notch shows at the top.
    static let corner: CGFloat = 3
    static let faceShape = UnevenRoundedRectangle(bottomLeadingRadius: corner, bottomTrailingRadius: corner, style: .continuous)
    static let spineShape = UnevenRoundedRectangle(topLeadingRadius: corner, topTrailingRadius: corner, style: .continuous)
    /// Spine thickness as a share of the sleeve's width.
    static var boardShare: CGFloat { CGFloat(board) }

    /// Spine height : sleeve width.
    static var spineRatio: CGFloat { CGFloat(board) }

    // MARK: Geometry

    private struct Card: Identifiable {
        let id: Int               // crate slot (unbounded), stable while the stack moves
        let album: Album
        let face: ProjectionTransform
        let top: ProjectionTransform
        let z: Double
        let opacity: Double
        let shade: Double
        /// Places behind the front sleeve (continuous; < 0 while leaving) — fades the printed band.
        let rel: Double
        let side: CGFloat         // on-screen width, for the playing mark
        let corners: [CGPoint]    // projected face, card-local (hit testing)
    }

    /// Scale of the sleeve `rel` places behind the front one (1 = front), at rest.
    private static func scale(rel: Double) -> Double {
        let lean = Self.lean * .pi / 180
        return camera / (camera + rel * gap + sin(lean))
    }

    /// Height of the whole stack at rest, in sleeve widths.
    private static var stackHeight: Double {
        let lean = Self.lean * .pi / 180
        return cos(lean) + above * (1 - scale(rel: Double(behind - 1)))
    }

    static func cardWidth(for size: CGSize) -> CGFloat {
        max(60, min(size.width * 0.62, size.height * 0.94 / (stackHeight + markRoom), 760))
    }

    /// The front sleeve's bottom edge (deck-centred, y down): the stack plus the dot's room below
    /// it is centred in the deck.
    private static func floorY(_ W: Double) -> Double { (stackHeight - markRoom) * W / 2 }

    /// Where each sleeve's face sits at rest (front first), in a deck of `size` — for laying the
    /// album caption out against the stack (beside the front sleeve, next to each strip…).
    static func restingFaces(in size: CGSize) -> [CGRect] {
        let w = cardWidth(for: size)
        let W = Double(w)
        let d = camera * W
        let lean = Self.lean * .pi / 180
        let floorY = Self.floorY(W)
        let cam = Cam(d: d, cy: floorY - W * cos(lean) - above * W)
        let ex = V3(1, 0, 0), ey = V3(0, cos(lean), sin(lean))
        let shift = CGPoint(x: (size.width - w) / 2, y: (size.height - w) / 2)
        return (0..<behind).map { rel in
            let zb = -Double(rel) * gap * W
            let t = cam.project(origin: V3(-W / 2, floorY - W * cos(lean), zb - W * sin(lean)),
                                e1: ex, e2: ey, viewW: W, viewH: W)
            let pts = [CGPoint(x: 0, y: 0), CGPoint(x: w, y: 0), CGPoint(x: w, y: w), CGPoint(x: 0, y: w)].map { $0.applying(t) }
            let xs = pts.map(\.x), ys = pts.map(\.y)
            return CGRect(x: xs.min()! + shift.x, y: ys.min()! + shift.y,
                          width: xs.max()! - xs.min()!, height: ys.max()! - ys.min()!)
        }
    }

    private var introLength: Double { CrateIntro.length(slots: Self.behind) }

    private func layout(pos: Double, w: CGFloat, size: CGSize, now: Date) -> [Card] {
        let albums = state.visibleAlbums
        let n = albums.count
        guard n > 0 else { return [] }
        let W = Double(w)
        let d = Self.camera * W
        let lean = Self.lean * .pi / 180
        // Centre the resting stack in the deck (deck-centred space, y down, z toward the viewer).
        let floorY = Self.floorY(W)
        let cy = floorY - W * cos(lean) - Self.above * W
        let cam = Cam(d: d, cy: cy)
        let ex = V3(1, 0, 0), ey = V3(0, cos(lean), sin(lean))
        let normal = V3(0, -sin(lean), cos(lean))             // out of the face, toward the viewer
        let t = Self.board * W

        // From the one sliding out in front to the last one fading in at the back; never the same
        // album twice in a small library.
        let lo = Int(pos.rounded(.down))
        let count = min(Self.behind + 2, n)
        var out: [Card] = []
        for k in lo..<(lo + count) {
            let rel = Double(k) - pos
            guard rel > -1, rel < Double(Self.behind) else { continue }
            var y = floorY
            var opacity = 1.0
            if rel < 0 {
                // Leaving: it slides down toward you and out past the deck's bottom edge, solid
                // until it's mostly gone (a see-through sleeve over the next one reads as a glitch).
                y += pow(-rel, 1.15) * W * 1.35
                opacity = rel < -0.6 ? max(0, (1 + rel) / 0.4) : 1
            }
            // The last sleeve fades in at the back.
            opacity *= min(1, Double(Self.behind) - rel)
            // Launch: each sleeve rises from below the deck into place, back one first.
            if let start = introStart {
                let slot = Double(Self.behind - 1) - max(0, min(Double(Self.behind - 1), rel))
                let u = CrateIntro.progress(slot: slot, since: start, now: now)
                y += (1 - CrateIntro.ease(u)) * Double(size.height) * 1.1
                opacity *= min(1, u * 4)
            }
            guard opacity > 0.001 else { continue }
            let zb = -rel * Self.gap * W
            let topLeft = V3(-W / 2, y - W * cos(lean), zb - W * sin(lean))
            let face = cam.project(origin: topLeft, e1: ex, e2: ey, viewW: W, viewH: W)
            // The spine: a W × t view laid on the top edge, back edge at its top, fold at its bottom.
            let top = cam.project(origin: topLeft - normal * t, e1: ex, e2: normal, viewW: W, viewH: t)
            let corners = [CGPoint(x: 0, y: 0), CGPoint(x: w, y: 0), CGPoint(x: w, y: w), CGPoint(x: 0, y: w)]
                .map { $0.applying(face) }
            out.append(Card(id: k, album: albums[((k % n) + n) % n], face: face, top: top,
                            z: -rel, opacity: opacity,
                            shade: min(0.3, max(0, rel) * 0.05), rel: rel,
                            side: w * CGFloat(d / (d - zb)), corners: corners))
        }
        return out
    }

    /// Every sleeve on screen, as root-space corners, for the activity overlay to lift off.
    private func coverQuads() -> [CoverQuad] {
        guard let f = deckFrame.frame, f.width > 1, f.height > 1 else { return [] }
        let w = Self.cardWidth(for: f.size)
        let tl = CGPoint(x: f.minX + (f.width - w) / 2, y: f.minY + (f.height - w) / 2)
        let pos = position(at: Date())
        return layout(pos: pos, w: w, size: f.size, now: Date()).filter { $0.opacity > 0.05 }.map { c in
            // The spine is laid out centred in the card, so its points shift to the card's origin.
            let t = w * Self.spineRatio
            let spine = [CGPoint(x: 0, y: 0), CGPoint(x: w, y: 0), CGPoint(x: w, y: t), CGPoint(x: 0, y: t)]
                .map { $0.applying(c.top) }
                .map { CGPoint(x: $0.x + tl.x, y: $0.y + (w - t) / 2 + tl.y) }
            return CoverQuad(album: c.album, corners: c.corners.map { CGPoint(x: $0.x + tl.x, y: $0.y + tl.y) },
                             depth: c.z, rank: abs(Double(c.id) - pos), spine: spine, shade: c.shade,
                             sleeve: AnyView(face(c).frame(width: w, height: w)), sleeveSide: w,
                             corner: Self.corner / w, opacity: c.opacity)
        }
    }

    /// Screen travel per album — roughly the strip each sleeve peeks out above the one in front.
    private func pxPerAlbum(_ w: CGFloat) -> CGFloat { w * 0.4 }

    // MARK: Motion (same model as the Ring)

    private func position(at date: Date) -> Double { tween?.value(at: date) ?? live }

    private func wrap(_ k: Int) -> Int {
        let n = max(1, state.visibleAlbums.count)
        return ((k % n) + n) % n
    }

    private func animate(to target: Double, duration: Double, curve: RingTween.Curve) {
        snapTask?.cancel()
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

    private func settle(velocity v: Double) {
        let p = position(at: Date())
        let target = max(p - 12, min(p + 12, p + v * 0.3)).rounded()
        let dist = abs(target - p)
        if abs(v) > 0.5 && dist > 0.05 {
            animate(to: target, duration: max(0.25, min(1.1, 3 * dist / abs(v))), curve: .out)
        } else {
            animate(to: target, duration: 0.34, curve: .inOut)
        }
    }

    /// Arrow keys, ◀ ▶ or a filter moved `state.front`: flip the short way round.
    private func follow(front new: Int) {
        let n = state.visibleAlbums.count
        let here = Int(live.rounded())
        guard n > 0, new != wrap(here), dragStart == nil else { return }
        var d = (new - wrap(here)) % n
        if d >= (n + 1) / 2 { d -= n } else if d < -n / 2 { d += n }
        animate(to: Double(here + d), duration: min(1.0, 0.38 + 0.12 * Double(abs(d))), curve: .inOut)
    }

    private struct ListKey: Equatable {
        let count: Int, first: UUID?, last: UUID?
        init(_ a: [Album]) { count = a.count; first = a.first?.id; last = a.last?.id }
    }

    private func jump() {
        tween = nil
        snapTask?.cancel()
        if let start = dragStart { dragStart = Double(state.front) - (live - start); dragFront = state.front }
        live = Double(state.front)
    }

    private func appear() {
        guard !appeared else { return }
        appeared = true
        live = Double(state.front)
        // QA hook: CABIN_STACK_POS=0…1 holds the crate part-way through a flip (screenshots).
        if let f = ProcessInfo.processInfo.environment["CABIN_STACK_POS"].flatMap(Double.init) {
            live += f; return
        }
        // Once per launch the crate fills itself: sleeves rise in from below, back to front.
        if state.launchIntro != nil { Self.didIntro = true; return }   // the drawn opening brings them in
        if (CrateIntro.forced || !Self.didIntro) && state.zoomFlight == nil && !reduceMotion && !state.visibleAlbums.isEmpty {
            Self.didIntro = true
            introStart = Date().addingTimeInterval(0.15)
        }
    }

    // MARK: Input

    /// Content follows the gesture: pulling down brings the next sleeve forward, pushing up sends
    /// the front one back. A horizontal swipe left also goes forward, like the other decks.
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
                let tr = value.translation
                let travel = abs(tr.height) >= abs(tr.width) ? tr.height : -tr.width
                live = (dragStart ?? live) + travel / pxPerAlbum(w)
            }
            .onEnded { value in
                dragStart = nil
                if let f = dragFront, f != state.front {
                    follow(front: state.front)
                } else {
                    let v = value.velocity
                    settle(velocity: (abs(v.height) >= abs(v.width) ? v.height : -v.width) / pxPerAlbum(w))
                }
                dragFront = nil
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { didDrag = false }
            }
    }

    private func scroll(dx: CGFloat, dy: CGFloat, precise: Bool, w: CGFloat) {
        // Positive dy = the system wants content to move down → the crate slides toward you.
        let raw = abs(dy) >= abs(dx) ? dy : -dx
        guard raw != 0 else { return }
        if !precise {
            let base = (tween?.to ?? live).rounded()
            animate(to: base + (raw > 0 ? 1 : -1), duration: 0.36, curve: .inOut)
            return
        }
        if tween != nil { live = position(at: Date()); tween = nil }
        live += raw / pxPerAlbum(w)
        snapTask?.cancel()
        snapTask = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(90))
            guard !Task.isCancelled else { return }
            settle(velocity: 0)
        }
    }

    private func card(at location: CGPoint, pos: Double, w: CGFloat, size: CGSize) -> Card? {
        let cards = layout(pos: pos, w: w, size: size, now: Date())
        let local = CGPoint(x: location.x - (size.width - w) / 2, y: location.y - (size.height - w) / 2)
        return cards.filter { $0.opacity > 0.5 && contains($0.corners, local) }.max { $0.z < $1.z }
    }

    private func albumUnderPointer() -> Album? {
        guard let at = pointer.at else { return nil }
        return card(at: at.point, pos: position(at: Date()), w: at.w, size: at.size)?.album
    }

    private func tap(_ location: CGPoint, w: CGFloat, size: CGSize) {
        guard !didDrag else { return }
        let pos = position(at: Date())
        guard let hit = card(at: location, pos: pos, w: w, size: size) else { return }
        if hit.id == Int(pos.rounded()) && abs(pos - Double(hit.id)) < 0.3 {
            state.openedAlbumID = hit.album.id
        } else {
            let d = abs(Double(hit.id) - pos)
            animate(to: Double(hit.id), duration: min(1.0, 0.38 + 0.12 * d), curve: .inOut)
        }
    }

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

/// Last pointer position over the stack, for the right-click menu; a reference so hovering
/// doesn't re-render the deck.
private final class StackPointer {
    var at: (point: CGPoint, w: CGFloat, size: CGSize)?
}


/// A sleeve's spine (its top edge): a gradient carrying the cover's top-edge colour over the fold,
/// with the artist and album printed along it, like the spines in a record crate.
struct SleeveSpine: View {
    let album: Album
    /// The radius of the spine's back corners: the crate's 3 pt by default; smaller copies of the
    /// spine (a Set card's) pass one in proportion to their thickness.
    var corner: CGFloat = StackDeck.corner
    @State private var sampled: SleeveTone.Tone?

    var body: some View {
        GeometryReader { geo in
            let h = geo.size.height
            let tone = sampled ?? SleeveTone.cached(album) ?? SleeveTone.fallback
            let ink: Color = tone.light ? .black.opacity(0.8) : .white.opacity(0.92)
            ZStack {
                // Fold (bottom) = the cover's own top-edge colour; the far edge falls into shade.
                tone.color
                LinearGradient(colors: [.black.opacity(0.28), .clear], startPoint: .top, endPoint: .bottom)
                // The fold catches the light.
                VStack { Spacer(); Rectangle().fill(.white.opacity(0.22)).frame(height: max(0.5, h * 0.06)) }
                // Artist (up to about a third of the spine) then the title in the rest, centred.
                HStack(spacing: h * 0.4) {
                    Text(album.artist.uppercased())
                        .font(.system(size: h * 0.38, weight: .semibold).width(.condensed)).kerning(h * 0.03)
                        .foregroundStyle(ink.opacity(0.65))
                        .frame(maxWidth: geo.size.width * 0.36)
                        .fixedSize(horizontal: false, vertical: true)
                    Text(album.title)
                        .font(.system(size: h * 0.52, weight: .bold).width(.condensed))
                        .foregroundStyle(ink)
                }
                .lineLimit(1)
                .truncationMode(.tail)
                .padding(.horizontal, h * 0.6)
            }
        }
        .clipShape(UnevenRoundedRectangle(topLeadingRadius: corner, topTrailingRadius: corner, style: .continuous))
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        // The cover decodes alongside the spine; pick its colour up as soon as it's in.
        .task(id: album.id) {
            for _ in 0..<40 {
                if let t = SleeveTone.top(of: album) {
                    withAnimation(.easeOut(duration: 0.25)) { sampled = t }
                    return
                }
                try? await Task.sleep(for: .milliseconds(150))
            }
        }
    }
}

/// The colour along the top edge of a cover (cached per album once its art is decoded), so the
/// spine reads as the cover carrying on rather than a label stuck on top.
@MainActor
enum SleeveTone {
    struct Tone { let color: Color; let light: Bool }
    private static var cache: [UUID: Tone] = [:]
    static let fallback = Tone(color: Color(white: 0.16), light: false)

    static func cached(_ album: Album) -> Tone? { cache[album.id] }

    /// nil until the cover's art is decoded.
    static func top(of album: Album) -> Tone? {
        if let t = cache[album.id] { return t }
        guard let cg = image(for: album) else { return nil }
        // Average the top tenth of the art: draw it into a 16×16 bitmap, read the top rows.
        let n = 16
        var buf = [UInt8](repeating: 0, count: n * n * 4)
        guard let ctx = CGContext(data: &buf, width: n, height: n, bitsPerComponent: 8, bytesPerRow: n * 4,
                                  space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: n, height: n))
        var r = 0.0, g = 0.0, b = 0.0
        let rows = 2                                   // bitmap row 0 is the image's top
        for y in 0..<rows { for x in 0..<n {
            let i = (y * n + x) * 4
            r += Double(buf[i]); g += Double(buf[i + 1]); b += Double(buf[i + 2])
        } }
        let k = Double(rows * n) * 255
        r /= k; g /= k; b /= k
        // Ink by contrast (WCAG relative luminance): dark text wins above ~0.18.
        let lin = { (c: Double) in c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4) }
        let lum = 0.2126 * lin(r) + 0.7152 * lin(g) + 0.0722 * lin(b)
        let tone = Tone(color: Color(.sRGB, red: r, green: g, blue: b, opacity: 1), light: lum > 0.18)
        cache[album.id] = tone
        return tone
    }

    static func image(for album: Album) -> CGImage? {
        let ns: NSImage?
        if let data = album.artworkData {
            ns = ArtworkCache.cachedThumbnail(for: album.id, data: data, maxPixel: 600)
        } else if let url = album.artworkURL {
            ns = ArtworkCache.remote(url)
        } else { ns = nil }
        return ns?.cgImage(forProposedRect: nil, context: nil, hints: nil)
    }
}
