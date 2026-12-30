#if os(iOS)
import SwiftUI

/// "Stack" crate style (the Mac's StackDeck): record sleeves standing one behind the other in a
/// crate, seen from the front and a little above, so each sleeve behind the front one peeks out
/// higher and smaller, with its spine (printed with the artist and album) along the top edge.
/// Swiping flips through the crate: the front sleeve slides down and out toward you and the next
/// one comes forward (and back again the other way).
///
/// The position is continuous (album units: slot k is in front at position k), every sleeve is
/// seen through one shared camera, and `state.front` changes only when the crate commits to an album.
/// The crate runs from the first album to the last (no wrap-around): pushing on past the first is
/// the pull to re-sync with Bandcamp, and past the last it just rubber-bands.
struct StackDeck: View {
    @EnvironmentObject var state: AppState
    @EnvironmentObject var player: PlayerEngine
    @Environment(\.palette) private var p
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.hiddenCoverID) private var hiddenCoverID
    /// The album pages' zoom namespace: the front sleeve is the cover its page zooms out of.
    var coverNS: Namespace.ID?
    /// Share of the deck's width the front sleeve may take (wider on a phone).
    var widthShare: CGFloat = 0.62
    /// The sleeve in front *during* a drag (nil = `state.front`, once the deck commits), so the
    /// title can follow the finger before you let go.
    var onPreview: (Int?) -> Void = { _ in }

    // Geometry, in units of the sleeve width W.
    private static let camera = 3.6       // perspective distance
    private static let gap = 0.42         // depth between neighbouring sleeves
    private static let above = 1.2        // camera height over the front sleeve's top edge
    private static let lean = 7.0         // degrees each sleeve leans back in the crate
    private static let board = 0.035      // spine thickness
    private static let behind = 4         // sleeves drawn (front included)
    /// Room kept under the front sleeve for the playing dot (`PlayingCoverMark`).
    private static let markRoom = 0.1

    @State private var live: Double = 0
    @State private var tween: RingTween?
    @State private var dragStart: Double?
    @State private var dragFront: Int?
    @State private var didDrag = false
    @State private var appeared = false
    @State private var deckHeight: CGFloat = 600
    /// The deck's size, for the long-press preview's outline (`frontSleeveOutline`).
    @State private var deckSize: CGSize = .zero
    @State private var lastPreview: Int?
    /// Pushing on past the first album = pull to re-sync with Bandcamp.
    @EnvironmentObject var pull: CratePull
    /// When the rise-in intro started (nil once it's over): the sleeves rise into the crate one
    /// after another, the back one first. Once per launch.
    @State private var introStart: Date?
    static var didIntro = false

    private var playingID: UUID? { player.playingAlbumID(fallback: state.nowPlayingAlbumID) }

    var body: some View {
        GeometryReader { geo in
            let size = geo.size
            let w = Self.cardWidth(for: size, share: widthShare)
            // At rest the front sleeve is `menuTarget`'s, not the deck's (see there).
            let frontIsTarget = atRest
            ZStack {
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
                            // Its copy is flying to (or from) the album page; or, at rest, the
                            // front one is drawn by the menu target instead.
                            .opacity(c.album.id == hiddenCoverID || (frontIsTarget && c.id == state.front) ? 0 : c.opacity)
                            .zIndex(c.z)
                            .allowsHitTesting(false)
                        }
                    }
                    .frame(width: size.width, height: size.height)
                    .onChange(of: introStart != nil && tl.date.timeIntervalSince(introStart ?? tl.date) > introLength) { _, done in
                        if done { introStart = nil }
                    }
                }
                // The front sleeve's resting face: the cover that flies into the album page.
                if coverNS != nil, !state.visibleAlbums.isEmpty, let front = Self.restingFaces(in: size, share: widthShare).first {
                    Color.clear
                        .frame(width: front.width, height: front.height)
                        // Measured before `.position`, which fills the whole deck.
                        .albumMorphSource(state.current.id, scope: .library, morph: state.albumMorph, corner: Self.corner,
                                           sleeve: true, shadowOpacity: 0.28, radius: 10, y: 6)
                        .position(x: front.midX, y: front.midY)
                        .allowsHitTesting(false)
                }
                if !state.visibleAlbums.isEmpty { menuTarget(w: w, size: size, shown: frontIsTarget) }
            }
            .frame(width: size.width, height: size.height)
            // No clip: the front sleeve leaves down past the bottom of the screen (over the title,
            // which crossfades to the next album) and the intro rises in from below it, like
            // flipping records out of a crate's front. A clip here showed as a hard black band.
            // Its height is the pull's rubber-band dimension.
            .onGeometryChange(for: CGSize.self) { $0.size } action: { deckHeight = $0.height; deckSize = $0 }
            .contentShape(Rectangle())
            .gesture(dragGesture(w: w))
            .simultaneousGesture(SpatialTapGesture().onEnded { tap($0.location, w: w, size: size) })
        }
        .onAppear(perform: appear)
        .onChange(of: state.front) { _, new in follow(front: new) }
        .onChange(of: ListKey(state.visibleAlbums)) { _, _ in jump() }
        .accessibilityElement()
        .accessibilityLabel("Albums")
        .accessibilityValue(state.visibleAlbums.isEmpty ? "None" : "\(state.current.title) by \(state.current.artist)")
        .accessibilityHint("Swipe up or down to change album; double-tap to open it.")
        .accessibilityAddTraits(.isButton)
        .accessibilityAction {
            if !state.visibleAlbums.isEmpty { state.openAlbumFromCover(state.current.id) }
        }
        .accessibilityAdjustableAction { dir in
            switch dir {
            case .increment: state.flip(1)
            case .decrement: state.flip(-1)
            @unknown default: break
            }
        }
    }

    // MARK: Long-press menu

    /// The crate is still, with the current album in front where it rests.
    private var atRest: Bool {
        tween == nil && introStart == nil && dragStart == nil && abs(live - Double(state.front)) < 0.001
            && hiddenCoverID != state.current.id
    }

    /// The long-press menu's target, and at rest THE front sleeve: while the crate is still, the
    /// deck leaves its front card out and this draws it instead (same projections, light, shadow
    /// and playing dot, so nothing changes on screen when they swap). The menu is on it alone.
    ///
    /// UIKit hides a menu's source view for as long as it shows the preview. With the menu on the
    /// whole deck (build 12), every sleeve behind the front one vanished while the finger was down;
    /// with a copy over the deck's own front sleeve (build 13), that sleeve stayed behind the lifted
    /// one, so the cover showed twice. Here the source IS the front sleeve: it lifts out of the
    /// crate, the sleeves behind stay, and UIKit puts it back in its slot when the menu closes,
    /// with no callbacks or timing of our own.
    ///
    /// The deck's gestures still see touches on it (it's inside the view they're attached to).
    /// While the crate moves the deck draws its front card and this one is hidden.
    private func menuTarget(w: CGFloat, size: CGSize, shown: Bool) -> some View {
        let s = Self.restingSleeve(W: Double(w))
        let outline = Self.frontSleeveOutline(in: size, share: widthShare)
        return ZStack {
            SleeveSpine(album: state.current)
                .frame(width: w, height: w * CGFloat(Self.board))
                .projectionEffect(s.top)
            Self.sleeveFace(album: state.current, shade: 0)
                .modifier(PlayingCoverMark(active: state.current.id == playingID, side: w))
                .frame(width: w, height: w)
                .projectionEffect(s.face)
        }
        .frame(width: w, height: w)
        .frame(width: size.width, height: size.height)
        .opacity(shown ? 1 : 0)
        .contentShape(outline)
        // Long-press lifts only the front sleeve (face + spine), not the whole crate.
        .contentShape(.contextMenuPreview, outline)
        // Always on: a press that lands while a flip settles still gets the menu (the copy is in
        // place again by the time UIKit lifts it). The preview is the same sleeve, drawn by
        // `SleeveCover`, so the lift reads as that sleeve coming forward (Reduce Motion: the
        // system cross-fades instead).
        .albumContextMenu(sleeve: true, state: state, player: player) { state.current }
        .accessibilityHidden(true)
    }

    // MARK: Sleeve

    /// One sleeve shape, split at the fold (same as the Mac's StackDeck): a continuous 3 pt radius
    /// on the outer corners only (the face's bottom, the spine's back); square where they meet.
    static let corner: CGFloat = 3
    static let faceShape = UnevenRoundedRectangle(bottomLeadingRadius: corner, bottomTrailingRadius: corner, style: .continuous)
    static let spineShape = UnevenRoundedRectangle(topLeadingRadius: corner, topTrailingRadius: corner, style: .continuous)

    private func face(_ c: Card) -> some View {
        Self.sleeveFace(album: c.album, shade: c.shade)
            .modifier(PlayingCoverMark(active: c.album.id == playingID, side: c.side))
    }

    /// A sleeve's face. Face and spine are one board folded along the top edge: the face is square
    /// where it meets the spine and rounded only at the bottom, the spine rounded only at its far
    /// edge, so no corner leaves a see-through notch between them. Shared with `SleeveCover`.
    static func sleeveFace(album: Album, shade: Double, image: UIImage? = nil) -> some View {
        Group {
            if let image {
                // Drawn synchronously (flight). Filled into the face's square and cropped there:
                // a bare `scaledToFill` takes the art's own shape, so a portrait cover stood tall.
                Color.clear.overlay { Image(uiImage: image).resizable().scaledToFill() }
            } else {
                AlbumArt(album: album, corner: 0)
            }
        }
            .aspectRatio(1, contentMode: .fit)
            .overlay { SleeveLight(shade: shade) }
            .clipShape(faceShape)
            .overlay { faceShape.strokeBorder(Color.white.opacity(0.14), lineWidth: 0.75) }
            .shadow(color: .black.opacity(0.28), radius: 10, y: 6)
    }

    /// Spine thickness as a share of the sleeve's width.
    static var boardShare: CGFloat { CGFloat(board) }

    /// The front sleeve at rest, for a sleeve `W` wide, in its own W × W frame: the face's and the
    /// spine's projections (as the deck draws them) and the face's on-screen bounds. Everything
    /// scales with W, so `SleeveCover` draws the same sleeve at any size.
    static func restingSleeve(W: Double) -> (face: ProjectionTransform, top: ProjectionTransform, bbox: CGRect) {
        let d = camera * W
        let lean = Self.lean * .pi / 180
        let floorY = Self.floorY(W)
        let cam = Cam(d: d, cy: floorY - W * cos(lean) - above * W)
        let ex = V3(1, 0, 0), ey = V3(0, cos(lean), sin(lean))
        let normal = V3(0, -sin(lean), cos(lean))
        let topLeft = V3(-W / 2, floorY - W * cos(lean), -W * sin(lean))
        let face = cam.project(origin: topLeft, e1: ex, e2: ey, viewW: W, viewH: W)
        let top = cam.project(origin: topLeft - normal * (board * W), e1: ex, e2: normal, viewW: W, viewH: board * W)
        let w = CGFloat(W)
        let pts = [CGPoint(x: 0, y: 0), CGPoint(x: w, y: 0), CGPoint(x: w, y: w), CGPoint(x: 0, y: w)].map { $0.applying(face) }
        let xs = pts.map(\.x), ys = pts.map(\.y)
        return (face, top, CGRect(x: xs.min()!, y: ys.min()!, width: xs.max()! - xs.min()!, height: ys.max()! - ys.min()!))
    }

    /// The front sleeve at rest (spine + face, outer corners rounded like the sleeve) in a deck
    /// of `size`: the long-press menu target's hit area and preview outline, so the menu lifts that one sleeve.
    static func frontSleeveOutline(in size: CGSize, share: CGFloat) -> Path {
        guard size.width > 0, size.height > 0 else { return Path() }
        let w = cardWidth(for: size, share: share)
        let t = w * boardShare
        let s = restingSleeve(W: Double(w))
        // Each view is laid out centred in the deck; the projections are in its own frame.
        func face(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
            let p = CGPoint(x: x, y: y).applying(s.face)
            return CGPoint(x: p.x + (size.width - w) / 2, y: p.y + (size.height - w) / 2)
        }
        func spine(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
            let p = CGPoint(x: x, y: y).applying(s.top)
            return CGPoint(x: p.x + (size.width - w) / 2, y: p.y + (size.height - t) / 2)
        }
        let backL = spine(0, 0), backR = spine(w, 0)
        let foldL = face(0, 0), foldR = face(w, 0)
        let botR = face(w, w), botL = face(0, w)
        var path = Path()
        path.move(to: CGPoint(x: (backL.x + backR.x) / 2, y: (backL.y + backR.y) / 2))
        path.addArc(tangent1End: backR, tangent2End: foldR, radius: corner)
        path.addLine(to: foldR)
        path.addArc(tangent1End: botR, tangent2End: botL, radius: corner)
        path.addArc(tangent1End: botL, tangent2End: foldL, radius: corner)
        path.addLine(to: foldL)
        path.addArc(tangent1End: backL, tangent2End: backR, radius: corner)
        path.closeSubpath()
        return path
    }

    /// Light from above: the top of each sleeve catches it, the bottom falls off a touch, and
    /// sleeves further back sit in the crate's shade.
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

    // MARK: Geometry

    private struct Card: Identifiable {
        let id: Int               // crate slot (unbounded), stable while the stack moves
        let album: Album
        let face: ProjectionTransform
        let top: ProjectionTransform
        let z: Double
        let opacity: Double
        let shade: Double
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

    static func cardWidth(for size: CGSize, share: CGFloat = 0.62) -> CGFloat {
        max(60, min(size.width * share, size.height * 0.94 / (stackHeight + markRoom), 760))
    }

    /// The front sleeve's bottom edge (deck-centred, y down): the stack plus the dot's room below
    /// it is centred in the deck.
    private static func floorY(_ W: Double) -> Double { (stackHeight - markRoom) * W / 2 }

    /// Where each sleeve's face sits at rest (front first), in a deck of `size`.
    static func restingFaces(in size: CGSize, share: CGFloat = 0.62) -> [CGRect] {
        let w = cardWidth(for: size, share: share)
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
        guard n > 0, pos.isFinite else { return [] }
        let W = Double(w)
        let d = Self.camera * W
        let lean = Self.lean * .pi / 180
        let floorY = Self.floorY(W)
        let cy = floorY - W * cos(lean) - Self.above * W
        let cam = Cam(d: d, cy: cy)
        let ex = V3(1, 0, 0), ey = V3(0, cos(lean), sin(lean))
        let normal = V3(0, -sin(lean), cos(lean))             // out of the face, toward the viewer
        let t = Self.board * W

        // From the one sliding out in front to the last one fading in at the back; never the same
        // album twice in a small library.
        let lo = max(0, Int(pos.rounded(.down)))
        let count = Self.behind + 2
        var out: [Card] = []
        for k in lo..<(lo + count) {
            let rel = Double(k) - pos
            guard rel > -1, rel < Double(Self.behind) else { continue }
            var y = floorY
            var opacity = 1.0
            guard k >= 0, k < n else { continue }   // the crate has a first and a last album
            if rel < 0 {
                // Leaving: it slides down toward you and out past the bottom of the screen; it only
                // fades over the last stretch, when it's mostly gone.
                y += pow(-rel, 1.15) * W * 1.6
                opacity = rel < -0.8 ? max(0, (1 + rel) / 0.2) : 1
            }
            // The newest sleeve at the back rises up out of the crate behind the one in front of it
            // (which hides its lower part), fading in as it comes, instead of appearing in place.
            let backRel = Double(Self.behind - 1)
            if rel > backRel {
                y += (rel - backRel) * W * 0.35
                opacity *= min(1, max(0, Double(Self.behind) - rel) * 1.5)
            }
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
            out.append(Card(id: k, album: albums[k], face: face, top: top,
                            z: -rel, opacity: opacity,
                            shade: min(0.3, max(0, rel) * 0.05),
                            side: w * CGFloat(d / (d - zb)), corners: corners))
        }
        return out
    }

    /// Screen travel per album — roughly the strip each sleeve peeks out above the one in front.
    private func pxPerAlbum(_ w: CGFloat) -> CGFloat { w * 0.4 }

    // MARK: Motion

    private func position(at date: Date) -> Double { tween?.value(at: date) ?? live }

    private func clamped(_ k: Int) -> Int { min(max(0, k), max(0, state.visibleAlbums.count - 1)) }

    private func animate(to target: Double, duration: Double, curve: RingTween.Curve) {
        let dur = reduceMotion ? 0.001 : duration
        let t = RingTween(from: position(at: Date()), to: target, start: Date(), duration: dur, curve: curve)
        tween = t
        live = target
        commitFront(target)
        endPreview()
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(dur + 0.02))
            if tween?.id == t.id { tween = nil }
        }
    }

    /// The drag passed a new sleeve into the front: tell the title, with a light tick.
    private func preview(_ pos: Double) {
        let idx = clamped(Int(pos.rounded()))
        guard idx != (lastPreview ?? state.front) else { return }
        lastPreview = idx
        onPreview(idx)
        Haptics.selection()
    }

    private func endPreview() {
        guard lastPreview != nil else { return }
        lastPreview = nil
        onPreview(nil)
    }

    private func commitFront(_ pos: Double) {
        let idx = clamped(Int(pos.rounded()))
        guard state.front != idx else { return }
        var tx = Transaction(); tx.disablesAnimations = true
        withTransaction(tx) { state.front = idx }
    }

    private func settle(velocity v: Double) {
        let p = position(at: Date())
        let last = Double(max(0, state.visibleAlbums.count - 1))
        let target = min(last, max(0, max(p - 12, min(p + 12, p + v * 0.3)).rounded()))
        let dist = abs(target - p)
        if abs(v) > 0.5 && dist > 0.05 {
            animate(to: target, duration: max(0.25, min(1.1, 3 * dist / abs(v))), curve: .out)
        } else {
            animate(to: target, duration: 0.34, curve: .inOut)
        }
    }

    /// VoiceOver, a filter or the Ring moved `state.front`: flip there.
    private func follow(front new: Int) {
        let n = state.visibleAlbums.count
        let here = Int(live.rounded())
        guard n > 0, new != here, new < n, dragStart == nil else { return }
        let d = new - here
        animate(to: Double(new), duration: min(1.0, 0.38 + 0.12 * Double(abs(d))), curve: .inOut)
    }

    private struct ListKey: Equatable {
        let count: Int, first: UUID?, last: UUID?
        init(_ a: [Album]) { count = a.count; first = a.first?.id; last = a.last?.id }
    }

    private func jump() {
        tween = nil
        if let start = dragStart { dragStart = Double(state.front) - (live - start); dragFront = state.front }
        live = Double(state.front)
    }

    private func appear() {
        guard !appeared else { return }
        appeared = true
        // QA hook: CABIN_STACK_FRONT=<title words> puts that album in front (screenshots).
        if let t = ProcessInfo.processInfo.environment["CABIN_STACK_FRONT"] {
            // Re-applied a few times: the library may still be loading, and a launch sync resets
            // the front album.
            let frac = Double(ProcessInfo.processInfo.environment["CABIN_STACK_POS"] ?? "") ?? 0
            for delay in [0.0, 1.0, 2.5, 4.0, 5.5] {
                DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
                    guard let i = state.visibleAlbums.firstIndex(where: { $0.title.localizedCaseInsensitiveContains(t) }) else { return }
                    tween = nil
                    state.front = i
                    live = Double(i) + frac
                }
            }
        }
        live = Double(state.front)
        // QA hook: CABIN_STACK_POS=0…1 holds the crate part-way through a flip (screenshots).
        if let f = ProcessInfo.processInfo.environment["CABIN_STACK_POS"].flatMap(Double.init) {
            live += f; return
        }
        // Once per launch the crate fills itself: sleeves rise in from below, back to front.
        if (CrateIntro.forced || !Self.didIntro) && !reduceMotion && !state.visibleAlbums.isEmpty {
            Self.didIntro = true
            introStart = Date().addingTimeInterval(0.15)
        }
    }

    // MARK: Input

    /// Content follows the finger: pulling down brings the next sleeve forward, pushing up sends
    /// the front one back. A horizontal swipe left also goes forward.
    private func dragGesture(w: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: 8)
            .onChanged { value in
                if dragStart == nil {
                    dragStart = position(at: Date())
                    dragFront = state.front
                    tween = nil
                }
                didDrag = true
                let tr = value.translation
                let travel = abs(tr.height) >= abs(tr.width) ? tr.height : -tr.width
                let px = pxPerAlbum(w)
                let raw = (dragStart ?? live) + travel / px
                let last = Double(max(0, state.visibleAlbums.count - 1))
                if raw < 0 {
                    // Past the first album: the deck holds and the push becomes the pull to sync.
                    live = 0
                    pull.drag(over: CGFloat(-raw) * px, dim: deckHeight, connected: state.isConnected)
                } else if raw > last {
                    live = last + Double(CratePull.rubber(CGFloat(raw - last) * px, dim: deckHeight) / px)
                } else {
                    live = raw
                    if pull.phase == .pulling { pull.drag(over: 0, dim: deckHeight, connected: state.isConnected) }
                }
                preview(live)
            }
            .onEnded { value in
                dragStart = nil
                if pull.phase == .pulling {
                    // Pushing up is "further out" for the Stack's pull.
                    pull.release(velocity: -value.velocity.height, dim: deckHeight, state: state)
                    animate(to: 0, duration: 0.3, curve: .out)
                    dragFront = nil
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { didDrag = false }
                    return
                }
                if let f = dragFront, f != state.front {
                    follow(front: state.front)
                } else {
                    let v = value.velocity
                    settle(velocity: (abs(v.height) >= abs(v.width) ? v.height : -v.width) / pxPerAlbum(w))
                }
                dragFront = nil
                if tween == nil { endPreview() }   // settled where it was: no commit to hand over to
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { didDrag = false }
            }
    }

    private func card(at location: CGPoint, pos: Double, w: CGFloat, size: CGSize) -> Card? {
        let cards = layout(pos: pos, w: w, size: size, now: Date())
        let local = CGPoint(x: location.x - (size.width - w) / 2, y: location.y - (size.height - w) / 2)
        return cards.filter { $0.opacity > 0.5 && contains($0.corners, local) }.max { $0.z < $1.z }
    }

    /// Tap the front sleeve to open it; tap one behind to bring it forward.
    private func tap(_ location: CGPoint, w: CGFloat, size: CGSize) {
        guard !didDrag else { return }
        let pos = position(at: Date())
        guard let hit = card(at: location, pos: pos, w: w, size: size) else { return }
        if hit.id == Int(pos.rounded()) && abs(pos - Double(hit.id)) < 0.3 {
            state.openAlbumFromCover(hit.album.id)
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

/// The Stack style laid out for a phone: the crate on top, the front album's title, artist (serif
/// italic, like a magazine cover line) beneath it. No button row: tap the sleeve to open it,
/// long-press for its menu.
struct StackCrate: View {
    @EnvironmentObject var state: AppState
    @EnvironmentObject var pull: CratePull
    @Environment(\.palette) private var p
    @Environment(\.horizontalSizeClass) private var hSize
    var coverNS: Namespace.ID?
    /// The sleeve in front mid-drag (nil = `state.front`): the title follows it live.
    @State private var preview: Int?
    /// The title block's height (measured), for centring the sleeves + title as one group.
    @State private var titleHeight: CGFloat = 76

    /// Room under the front sleeve for its playing dot before the title starts.
    private static let titleGap: CGFloat = 22

    var body: some View {
        GeometryReader { geo in
            let share: CGFloat = hSize == .regular ? 0.5 : 0.8
            // The deck leaves room for the title under it, so the sleeve is sized the same as before.
            let deck = CGSize(width: geo.size.width, height: max(200, geo.size.height - titleHeight - Self.titleGap))
            let faces = StackDeck.restingFaces(in: deck, share: share)
            let front = faces.first ?? .zero
            let top = (faces.last?.minY ?? 0) - 14            // the back sleeve's spine
            // Sleeves and title are one group (the title belongs to the front sleeve), centred.
            let block = front.maxY + Self.titleGap + titleHeight - top
            let dy = max(0, (geo.size.height - block) / 2) - top
            let titleY = front.maxY + dy + Self.titleGap
            ZStack(alignment: .top) {
                StackDeck(coverNS: coverNS, widthShare: share) { preview = $0 }
                    .frame(width: deck.width, height: deck.height)
                    .offset(y: dy - pull.shown)
                title
                    .padding(.horizontal, Space.s5)
                    .frame(width: geo.size.width)
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { titleHeight = $0 }
                    .offset(y: titleY - pull.shown)
                    // Over the deck: a sleeve leaving the front slides down *behind* the title,
                    // then off the screen.
                    .zIndex(1)
                // The pull lifts sleeves and title together (you push the first sleeve back into
                // the crate); the ring and words come up from below, where an earlier record would.
                CratePullIndicator(pull: pull, pointsUp: true)
                    .offset(y: titleY + titleHeight + Space.s3 - pull.shown * 0.55)
                    .zIndex(2)
            }
            .frame(width: geo.size.width, height: geo.size.height, alignment: .top)
        }
    }

    private func titleText(_ a: Album, title: Color, artist: Color) -> some View {
        VStack(spacing: 4) {
            Text(a.title)
                .font(.uiTitle.weight(.bold)).kerning(-0.4)
                .foregroundStyle(title)
                .multilineTextAlignment(.center).lineLimit(2)
            Text(a.year.isEmpty ? a.artist : "\(a.artist), \(a.year)")
                .scaledFont(16, design: .serif).italic()
                .foregroundStyle(artist).lineLimit(1)
        }
    }

    private var title: some View {
        let list = state.visibleAlbums
        let a = preview.flatMap { list.indices.contains($0) ? list[$0] : nil } ?? state.current
        return ZStack(alignment: .top) {
            // Two-line placeholder keeps the block's height steady between short and long titles.
            Text("X\nX").font(.uiTitle.weight(.bold)).hidden().accessibilityHidden(true)
            titleText(a, title: p.text, artist: p.muted)
                // Readable over any sleeve sliding behind, with no visible shape: a feathered glow
                // in the page's own colour, the shape of the letters themselves (a blurred copy),
                // so over the plain background it disappears and over a cover it only darkens
                // (or, in light mode, lightens) the art right around the strokes.
                .background {
                    ZStack {
                        // Wide and faint, then tight around the strokes for edge contrast (the
                        // thin grey artist line needs it most over light art).
                        titleText(a, title: p.page, artist: p.page).blur(radius: 10).opacity(0.55)
                        titleText(a, title: p.page, artist: p.page).blur(radius: 3).opacity(0.5)
                    }
                    .accessibilityHidden(true)
                }
                .shadow(color: p.page.opacity(0.35), radius: 2)
            .id(a.id)
            // Quick and light, so a fast drag through many sleeves doesn't flicker.
            .transition(.opacity.combined(with: .offset(y: 4)))
        }
        .padding(.vertical, Space.s3)
        .frame(maxWidth: .infinity)
        .animation(.easeOut(duration: 0.16), value: a.id)
    }
}

/// A sleeve's spine (its top edge): the cover's top-edge colour over the fold, with the artist
/// and album printed along it, like the spines in a record crate.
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
                tone.color
                LinearGradient(colors: [.black.opacity(0.28), .clear], startPoint: .top, endPoint: .bottom)
                VStack { Spacer(); Rectangle().fill(.white.opacity(0.22)).frame(height: max(0.5, h * 0.06)) }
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
        // The far (back) edge carries the sleeve's rounded corners; the fold, where it meets the
        // face's square top edge, stays square — one continuous board.
        .clipShape(UnevenRoundedRectangle(topLeadingRadius: corner, topTrailingRadius: corner, style: .continuous))
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .task(id: album.id) {
            guard SleeveTone.cached(album) == nil, let t = await SleeveTone.top(of: album) else { return }
            withAnimation(.easeOut(duration: 0.25)) { sampled = t }
        }
    }
}

/// The colour along the top edge of a cover (cached per album), so the spine reads as the cover
/// carrying on rather than a label stuck on top.
@MainActor
enum SleeveTone {
    struct Tone { let color: Color; let light: Bool }
    private static var cache: [UUID: Tone] = [:]
    static let fallback = Tone(color: Color(white: 0.16), light: false)

    static func cached(_ album: Album) -> Tone? { cache[album.id] }

    /// The same decode `AlbumArt` asks for, so it's a cache hit once the cover shows.
    static func top(of album: Album) async -> Tone? {
        if let t = cache[album.id] { return t }
        let img: UIImage?
        if let d = album.artworkData { img = await ArtworkCache.embedded(id: album.id, data: d) }
        else if let u = album.artworkURL { img = await ArtworkCache.remote(u) }
        else { img = nil }
        guard let cg = img?.cgImage else { return nil }
        // Scaling the cover down to sample it runs off the main thread (it's a full-size draw).
        guard let (r, g, b, lum) = await Task.detached(priority: .userInitiated, operation: { topEdge(of: cg) }).value
        else { return nil }
        let tone = Tone(color: Color(.sRGB, red: r, green: g, blue: b, opacity: 1), light: lum > 0.18)
        cache[album.id] = tone
        return tone
    }

    /// The average colour of a cover's top edge, and its luminance.
    nonisolated private static func topEdge(of cg: CGImage) -> (Double, Double, Double, Double)? {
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
        let lin = { (c: Double) in c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4) }
        let lum = 0.2126 * lin(r) + 0.7152 * lin(g) + 0.0722 * lin(b)
        return (r, g, b, lum)
    }
}

// MARK: - Shared deck pieces (the Mac's RingDeck.swift)

/// The crate's launch rise-in: sleeves rise into place one after another with a small overshoot.
enum CrateIntro {
    static let duration = 0.8, stagger = 0.07
    /// QA hook: CABIN_INTRO=1 replays the intro every time a deck appears.
    static let forced = ProcessInfo.processInfo.environment["CABIN_INTRO"] == "1"

    static func progress(slot: Double, since start: Date, now: Date) -> Double {
        max(0, min(1, (now.timeIntervalSince(start) - slot * stagger) / duration))
    }

    /// Ease-out with a slight overshoot.
    static func ease(_ u: Double) -> Double {
        let c1 = 1.1, c3 = c1 + 1
        return 1 + c3 * pow(u - 1, 3) + c1 * pow(u - 1, 2)
    }

    static func length(slots: Int) -> Double { duration + stagger * Double(slots) + 0.05 }
}

/// One eased move of the deck.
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

    /// The projective transform that draws a flat view (`viewW`×`viewH`, laid out centred in the
    /// deck) onto the plane `origin + px·e1 + py·e2` seen through this camera.
    func project(origin o: V3, e1: V3, e2: V3, viewW: Double, viewH: Double) -> ProjectionTransform {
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
#endif
