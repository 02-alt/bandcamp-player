#if os(iOS)
import SwiftUI
import UIKit
import CabinUI

// MARK: - Album morph: a library cover becomes its album page, and back
//
// The Mac's AlbumFlight, on iOS. Tapping the crate's front cover (Ring or Stack) or a Search grid
// cover opens the album page as an overlay over that tab's root, not a navigation push, so the
// crate (or the grid) stays live underneath the whole time. One progress value, 0 = library,
// 1 = page, moved by a critically damped spring, drives everything together:
//  - the page's own cover travels from the tapped cover's spot into its place on the page, its size,
//    corners and shadow interpolating (Stack mode keeps the sleeve's shape all the way);
//  - the page's backdrop fades in over the library, which recedes a little;
//  - the page's controls, title, buttons and tracks come up as the cover arrives, and leave first.
// Back runs the same value the other way, from wherever it is and with its speed; a swipe right
// from anywhere on the page drives it with the finger, and on release springs on with its speed.
//
// Nothing is a copy: the page's cover is the thing that travels (no still, no swap on landing). At 0
// on the way home it is pixel for pixel the library's cover, which takes over in the same frame.
//
// Timings from surface-morph: D = clamp(240, 160 + 7√d, 520) ms by distance, critically damped
// open, home in 0.7 D; the page text comes up late (from 60% of the progress), staggered.
//
// The Wishlist grid morphs the same way into its (not-owned) album page, `ExternalAlbumDetailView`.
// Pages opened from anywhere else (Playlists, Now Playing, an off-centre crate cover) keep the plain
// push; so does everything under Reduce Motion.
//
// QA hooks (no synthetic input): CABIN_FLIGHT_OPEN=<s> opens the crate's front album; then
// CABIN_FLIGHT_BACK=<s> goes back, CABIN_FLIGHT_SWIPE=<s> swipes back (a scripted finger track),
// CABIN_FLIGHT_REOPEN=<s> opens it again; CABIN_FLIGHT_FREEZE=<0…1> holds the opening there;
// CABIN_FLIGHT_PACE=1 logs frame pacing.

@MainActor @Observable
final class AlbumMorph {
    /// What a cover looks like where it rests (window coordinates).
    struct Look: Equatable {
        var rect: CGRect
        var corner: CGFloat
        var sleeve: Bool             // the Stack crate's sleeve (face + spine), not a flat square
        var shadowOpacity: Double    // black, as drawn
        var shadowRadius: CGFloat
        var shadowY: CGFloat
    }

    /// The screen a cover sits on; each has its own overlay. Tabs stay alive offscreen, so the same
    /// album can be on the crate and in the Search grid at once.
    enum Scope: Hashable { case library, search, wishlist }

    /// The album a page on `scope` shows: the Wishlist's are Bandcamp albums you don't own (not in
    /// the library), the others the library's.
    static func album(_ id: UUID, scope: Scope, state: AppState) -> Album? {
        scope == .wishlist ? state.wishlist.first { $0.id == id } : state.album(id: id)
    }

    struct Page: Equatable {
        var id: UUID
        let scope: Scope
        /// Where its cover rests in the library. Nil = the page fades instead (it switched to
        /// another album, or its cover had scrolled out of sight).
        var source: Look?
    }

    /// The album page open over a tab's root (observed by the overlays). Drawn while it's set.
    private(set) var page: Page? { didSet { sync() } }
    /// The page has laid its cover out: the cover is out of the library and on its way.
    private(set) var ready = false
    /// 0 = in the library, 1 = on the page. Read only by the few views that move with it.
    private(set) var t = 0.0
    /// The end it's heading for.
    private(set) var goal = 1.0 { didSet { sync() } }
    /// The overlay takes touches: a page is drawn and it isn't on its way home. One value, derived
    /// from the same state that draws it, so a drawn page at rest always takes touches (heading home
    /// always runs to the end and removes the page).
    private(set) var interactive = false
    private func sync() {
        let i = page != nil && (goal == 1 || dragFrom != nil)
        if i != interactive { interactive = i }
    }

    /// The library cover that's out of its place on `scope` (the page is drawing it).
    func hiddenID(in scope: Scope) -> UUID? {
        guard ready, let page, page.scope == scope, page.source != nil else { return nil }
        return page.id
    }

    /// The cover that reported last on each screen (QA hook: the crate's front / centred cover).
    @ObservationIgnored private(set) var latestSource: [Scope: UUID] = [:]
    @ObservationIgnored private var sources: [Scope: [UUID: Look]] = [:]
    /// The page cover's own frame, untransformed (it scrolls with the page).
    @ObservationIgnored private(set) var pageCover: CGRect?
    @ObservationIgnored private weak var state: AppState?
    @ObservationIgnored private var velocity = 0.0
    @ObservationIgnored private var response = 0.4
    /// This trip's D.
    @ObservationIgnored private var length = 0.4
    @ObservationIgnored private var link: CADisplayLink?
    @ObservationIgnored private var lastFrame: CFTimeInterval = 0
    @ObservationIgnored private var restFrames = 0
    /// Where the progress was when the finger came down (nil = not dragging).
    @ObservationIgnored private var dragFrom: Double? { didSet { sync() } }
    /// The swipe's recognizer, watched while dragging: if its view is rebuilt under the finger (or
    /// it stops without an end), the swipe is settled anyway, never left half-way.
    @ObservationIgnored private weak var dragRecognizer: UIGestureRecognizer?
    @ObservationIgnored private var watchdog: Timer?
    @ObservationIgnored private var openedAt: CFTimeInterval = 0
    @ObservationIgnored private var generation = 0

    // MARK: Timing and shape

    /// surface-morph's length by distance: D = clamp(240, 160 + 7·√d, 520) ms, d = how far the
    /// centre moves plus half the change in width and height.
    static func length(_ a: CGRect, _ b: CGRect) -> Double {
        let d = hypot(b.midX - a.midX, b.midY - a.midY) + (abs(b.width - a.width) + abs(b.height - a.height)) / 2
        return min(0.52, max(0.24, (160 + 7 * sqrt(Double(d))) / 1000))
    }
    static func smooth(_ x: Double) -> Double { let c = min(1, max(0, x)); return c * c * (3 - 2 * c) }
    /// A page part's presence: up once the cover has cleared the title (60%), 6% apart per order.
    static func reveal(_ t: Double, order: Double) -> Double { smooth((t - 0.6 - 0.06 * order) / 0.3) }
    /// The page's backdrop over the library: opaque by 60%, so the page never reads through.
    static func backdrop(_ t: Double) -> Double { smooth(t / 0.6) }
    /// How far the library sinks back under an open page.
    static let recede = 0.05
    /// The page cover's corner and shadow (flat covers; a sleeve brings its own).
    nonisolated static let pageCorner: CGFloat = 22
    static func pageShadow(_ p: Palette) -> (opacity: Double, radius: CGFloat, y: CGFloat) { (opacity(0.5, p), 30, 16) }
    /// `Palette.shadow`'s opacity as drawn (lighter on the white wall).
    static func opacity(_ o: Double, _ p: Palette) -> Double { p.scheme == .dark ? o : o * 0.62 }

    private static let freeze: Double? = ProcessInfo.processInfo.environment["CABIN_FLIGHT_FREEZE"].flatMap(Double.init)
    static var window: UIWindow? {
        UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first?.keyWindow
    }

    // MARK: Reports from the views

    func reportSource(_ id: UUID, _ look: Look, scope: Scope) {
        latestSource[scope] = id
        // Held while a page is open over this screen: the library recedes under it (which moves what's
        // measured), and the cover goes home to the spot it left.
        guard page?.scope != scope else { return }
        sources[scope, default: [:]][id] = look
    }

    /// The page cover moved (laid out, scrolled). The first time, the cover sets off.
    func pageCoverMoved(_ id: UUID, _ rect: CGRect) {
        guard page?.id == id else { return }
        pageCover = rect
        // The first report can come before the page is placed (centred on the origin).
        guard !ready, let src = page?.source, let w = Self.window?.bounds.width,
              rect.width > 1, rect.minX >= -1, rect.maxX <= w + 1 else { return }
        FramePacer.shared.mark("tap to laid out", (CACurrentMediaTime() - openedAt) * 1000)
        length = Self.length(src.rect, rect)
        ready = true
        if let f = Self.freeze { t = f; return }
        // One frame at rest first: the one that hands the cover from the library to the page.
        run(response: length, rest: 1)
    }

    // MARK: Open and close

    /// Open `id`'s page out of its cover on `scope`. False = no cover to morph from (push it).
    func open(_ id: UUID, from scope: Scope, state: AppState) -> Bool {
        if let p = page {
            if p.id == id, p.scope == scope, ready {
                // Tapped again on its way home: turn round. (On its way in: already coming.)
                if goal == 0 { retarget(1) }
                return true
            }
            drop()
        }
        guard !UIAccessibility.isReduceMotionEnabled, let src = sources[scope]?[id], Self.album(id, scope: scope, state: state) != nil,
              let window = Self.window, window.bounds.intersects(src.rect) else { return false }
        self.state = state
        generation += 1
        let gen = generation
        stopLink()
        page = Page(id: id, scope: scope, source: src)
        ready = false
        t = 0
        velocity = 0
        goal = 1
        pageCover = nil
        openedAt = CACurrentMediaTime()
        FramePacer.shared.start("open")
        // A wishlist page isn't a library album: it stays off the shared album route.
        if scope != .wishlist {
            state.albumRoute.overlay = true
            state.openedAlbumID = id
        }
        // The page never laid its cover out (an odd layout): show it without the move.
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in
            guard let self, self.generation == gen, self.page != nil, !self.ready else { return }
            self.page?.source = nil
            self.ready = true
            self.t = 1
            FramePacer.shared.stop()
        }
        return true
    }

    /// Back from the overlay's page: the cover flies home (or the page fades, if it can't).
    func close() {
        guard page != nil else { return }
        guard ready else { finish(); return }
        checkHome()
        retarget(0)
    }

    /// The open album changed some other way: a "More from" album, the artist page's albums, an
    /// artist opened from Now Playing (which closes the page), a deleted album.
    func routeChanged(to id: UUID?) {
        guard let p = page, p.scope != .wishlist, id != p.id else { return }
        if let id {
            // The page switches to it; there's no cover in the library to fly home into.
            page?.id = id
            page?.source = nil
        } else if goal == 1 {
            if state?.album(id: p.id) == nil { drop() } else { close() }
        }
    }

    /// Forget the page at once (a tab switch).
    func drop() {
        guard page != nil else { return }
        stopWatchdog()
        stopLink()
        FramePacer.shared.stop()
        dragFrom = nil
        let wasWishlist = page?.scope == .wishlist
        page = nil
        ready = false
        t = 0
        velocity = 0
        if !wasWishlist { state?.albumRoute.overlay = false }
    }

    /// Waits while a cover is moving: work that would stall it goes after.
    func settled() async {
        while page != nil, link != nil || !ready || dragFrom != nil, !Task.isCancelled {
            try? await Task.sleep(for: .milliseconds(30))
        }
    }

    /// QA (CABIN_FLIGHT_PACE=1): where the morph stands.
    var debugState: String {
        "page=\(page.map { "\($0.id.uuidString.prefix(4)) src=\($0.source != nil)" } ?? "nil") ready=\(ready) t=\(String(format: "%.3f", t)) goal=\(goal) interactive=\(interactive) dragging=\(dragFrom != nil) moving=\(link != nil)"
    }

    // MARK: Swipe back

    /// Finger travel that takes the whole way from page to library.
    private var dragDistance: Double { Double(Self.window?.bounds.width ?? 390) * 0.8 }

    /// `recognizer`: the swipe's (nil = a scripted swipe, QA).
    func dragBegan(_ recognizer: UIGestureRecognizer? = nil) {
        guard page != nil, ready, goal == 1, dragFrom == nil else { return }
        checkHome()
        stopLink()
        dragFrom = t
        dragRecognizer = recognizer
        FramePacer.shared.start("swipe")
        guard recognizer != nil else { return }
        stopWatchdog()
        watchdog = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.checkDrag() }
        }
    }

    /// The swipe stopped without an end of its own (its view was rebuilt under the finger, or it
    /// was cancelled without telling us): settle it from where it is.
    private func checkDrag() {
        guard dragFrom != nil else { stopWatchdog(); return }
        if let g = dragRecognizer, g.view?.window != nil, g.state == .began || g.state == .changed { return }
        FramePacer.shared.note("swipe lost")
        dragEnded(.zero, velocity: .zero)
    }

    private func stopWatchdog() { watchdog?.invalidate(); watchdog = nil }

    /// The system took the swipe away (a call, an alert): back onto the page.
    func dragCancelled() {
        guard dragFrom != nil else { return }
        dragFrom = nil
        stopWatchdog()
        velocity = 0
        goal = 1
        run(response: length)
    }

    /// After the overlay's views were rebuilt (the player appearing used to rebuild the tab view):
    /// the morph must be at rest at its end, or on its way there.
    func heal() {
        guard page != nil, ready else { return }
        if dragFrom != nil { checkDrag(); return }
        if link == nil, t != goal { run(response: goal == 0 ? 0.7 * length : length) }
    }

    func dragChanged(_ translation: CGSize) {
        guard let from = dragFrom else { return }
        t = min(1, max(0, from - Double(translation.width) / dragDistance))
    }

    /// Past a third of the way, or flicked right: home on a spring carrying the finger's speed;
    /// otherwise back onto the page.
    func dragEnded(_ translation: CGSize, velocity v: CGSize) {
        guard dragFrom != nil else { return }
        dragFrom = nil
        stopWatchdog()
        velocity = -Double(v.width) / dragDistance
        let home = v.width > 500 || (t < 2.0 / 3 && v.width > -200)
        goal = home ? 0 : 1
        run(response: home ? 0.7 * length : length)
    }

    // MARK: The spring

    private func retarget(_ g: Double) {
        goal = g
        dragFrom = nil
        FramePacer.shared.start(g == 0 ? "back" : "reopen")
        run(response: g == 0 ? 0.7 * length : length)
    }

    /// The cover can only fly home from where it can be seen (its page may have scrolled).
    private func checkHome() {
        guard page?.source != nil else { return }
        if (pageCover?.maxY ?? 0) < 60 { page?.source = nil }
    }

    private func run(response r: Double, rest: Int = 0) {
        response = r
        restFrames = rest
        guard link == nil else { return }
        lastFrame = 0
        let l = CADisplayLink(target: Ticker { [weak self] in self?.step($0) }, selector: #selector(Ticker.tick(_:)))
        l.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: 120, preferred: 120)
        l.add(to: .main, forMode: .common)
        link = l
    }

    private func stopLink() { link?.invalidate(); link = nil }

    /// One frame of a critically damped spring toward `goal` (the Mac's `LibraryZoomDriver`).
    private func step(_ l: CADisplayLink) {
        if restFrames > 0 { restFrames -= 1; return }
        let dt = lastFrame == 0 ? l.duration : min(0.05, l.timestamp - lastFrame)
        lastFrame = l.timestamp
        let w = 2 * Double.pi / response
        let x = t - goal, c = velocity + w * x, e = exp(-w * dt)
        let next = goal + (x + c * dt) * e
        velocity = (velocity - w * c * dt) * e
        // A fast release can carry it past the end: that's arriving.
        let past = goal == 1 ? next >= 1 : next <= 0
        if past || (abs(next - goal) < 0.002 && abs(velocity) < 0.05) { arrive(); return }
        t = next
    }

    private func arrive() {
        stopLink()
        velocity = 0
        t = goal
        FramePacer.shared.stop()
        if goal == 0 { finish() }
    }

    /// Home: the library's own cover takes over (same frame), and the overlay goes.
    private func finish() {
        let wasWishlist = page?.scope == .wishlist
        page = nil
        ready = false
        t = 0
        pageCover = nil
        guard !wasWishlist else { return }
        state?.albumRoute.overlay = false
        if state?.openedAlbumID != nil { state?.openedAlbumID = nil }
    }

    /// CADisplayLink retains its target, and needs an Objective-C one.
    private final class Ticker: NSObject {
        let onTick: (CADisplayLink) -> Void
        init(_ f: @escaping (CADisplayLink) -> Void) { onTick = f }
        @objc func tick(_ link: CADisplayLink) { onTick(link) }
    }
}

// MARK: - The overlay

private struct AlbumOverlayKey: EnvironmentKey { static let defaultValue = false }
/// The cover out of its place on this screen (set once per screen; covers read it).
private struct HiddenCoverKey: EnvironmentKey { static let defaultValue: UUID? = nil }
extension EnvironmentValues {
    /// This album page is a tab's overlay (it morphs out of a cover), not a pushed one.
    var albumOverlay: Bool {
        get { self[AlbumOverlayKey.self] }
        set { self[AlbumOverlayKey.self] = newValue }
    }
    var hiddenCoverID: UUID? {
        get { self[HiddenCoverKey.self] }
        set { self[HiddenCoverKey.self] = newValue }
    }
}

/// The album page over a tab's root while a cover morph has one open there. It sits above the tab's
/// own navigation stack (so it covers its bar and search field) and under the tab bar and player.
/// Its own stack takes the artist page and anything else the album page pushes, so the album page
/// stays as it was underneath.
struct AlbumOverlay: View {
    let scope: AlbumMorph.Scope
    @EnvironmentObject private var state: AppState

    var body: some View {
        let morph = state.albumMorph
        if scope == .wishlist {
            if let page = morph.page, page.scope == .wishlist,
               let album = AlbumMorph.album(page.id, scope: .wishlist, state: state) {
                NavigationStack {
                    ExternalAlbumDetailView(album: album)
                        .environment(\.albumOverlay, true)
                        .albumPageChrome()
                        .gesture(SwipeBack(began: { morph.dragBegan($0) }, changed: { morph.dragChanged($0) },
                                           ended: { morph.dragEnded($0, velocity: $1) }, cancelled: { morph.dragCancelled() }))
                        .containerBackground(.clear, for: .navigation)
                }
                .allowsHitTesting(morph.interactive)
                .onAppear { morph.heal() }
            }
        } else if let page = morph.page, page.scope == scope, let album = state.album(id: page.id) {
            NavigationStack {
                AlbumDetailView(album: album)
                    .environment(\.albumOverlay, true)
                    .albumPageChrome()
                    .gesture(SwipeBack(began: { morph.dragBegan($0) }, changed: { morph.dragChanged($0) },
                                       ended: { morph.dragEnded($0, velocity: $1) }, cancelled: { morph.dragCancelled() }))
                    .containerBackground(.clear, for: .navigation)
            }
            // Touches go back to the library as soon as it's heading home.
            .allowsHitTesting(morph.interactive)
            .onAppear { morph.heal() }
        }
    }
}

extension View {
    /// An album page's own header in place of the navigation bar, its top pinned to the window's
    /// real safe area (status bar / island).
    func albumPageChrome() -> some View {
        toolbarVisibility(.hidden, for: .navigationBar)
            .navigationBarBackButtonHidden(true)
            // Pushed from an active search, the hidden bar still reserves the search drawer's height.
            .safeAreaPadding(.top, AlbumMorph.window?.safeAreaInsets.top ?? 0)
            .ignoresSafeArea(.container, edges: .top)
    }

    /// This view is where `id`'s cover rests on `scope`: report it for the morph. `square` takes the
    /// top square of the frame (a grid cell's cover, above its title).
    func albumMorphSource(_ id: UUID?, scope: AlbumMorph.Scope, morph: AlbumMorph, corner: CGFloat, sleeve: Bool = false,
                          shadowOpacity: Double, radius: CGFloat, y: CGFloat, square: Bool = false) -> some View {
        // Keyed on the id too: the Ring's centre marker never moves, only the album it stands for
        // changes as the wheel turns — keyed on the frame alone, only the first album ever reported.
        onGeometryChange(for: MorphSourceKey.self) { MorphSourceKey(id: id, rect: $0.frame(in: .global)) } action: { k in
            guard let id = k.id else { return }
            let r = k.rect
            let rect = square ? CGRect(x: r.minX, y: r.minY, width: r.width, height: r.width) : r
            morph.reportSource(id, .init(rect: rect, corner: corner, sleeve: sleeve, shadowOpacity: shadowOpacity,
                                         shadowRadius: radius, shadowY: y), scope: scope)
        }
    }

    /// A tab's root under its overlay: it recedes as the page comes up, and hides the cover that's out.
    func underAlbumOverlay(_ morph: AlbumMorph, scope: AlbumMorph.Scope) -> some View {
        modifier(LibraryUnderPage(morph: morph, scope: scope))
    }
}

/// (Its own modifier so a frame of the move re-renders only this, not the screen.)
private struct LibraryUnderPage: ViewModifier {
    let morph: AlbumMorph
    let scope: AlbumMorph.Scope
    func body(content: Content) -> some View {
        let open = morph.page?.scope == scope
        content
            .environment(\.hiddenCoverID, morph.hiddenID(in: scope))
            .scaleEffect(open ? 1 - AlbumMorph.recede * morph.t : 1)
    }
}

/// A part of the overlay's album page that comes up as the cover arrives, a little after the part
/// above it, with a small lift, and leaves first when the cover goes. The Mac's `AlbumPageReveal`.
struct MorphReveal: ViewModifier {
    let id: UUID
    /// 0 = the controls, title and buttons; 1 = the tracks.
    let order: Double
    let morph: AlbumMorph
    @Environment(\.albumOverlay) private var overlay
    func body(content: Content) -> some View {
        let level = overlay && morph.page?.id == id ? AlbumMorph.reveal(morph.t, order: order) : 1
        content
            .opacity(level)
            .offset(y: (1 - level) * (10 + 8 * order))
    }
}

/// The overlay page's backdrop, fading in over the library.
struct MorphBackdrop: ViewModifier {
    let id: UUID
    let morph: AlbumMorph
    @Environment(\.albumOverlay) private var overlay
    func body(content: Content) -> some View {
        content.opacity(overlay && morph.page?.id == id ? AlbumMorph.backdrop(morph.t) : 1)
    }
}

/// The album page's cover. In the overlay it is the cover that travels: at 0 it's drawn on the
/// library cover's spot with its size, corners and shadow, at 1 in its own place on the page. Only
/// transform, corner and shadow change, never the page's layout.
struct AlbumPageCover: View {
    let album: Album
    let size: CGFloat
    /// Stack mode: the crate's sleeve, so the cover that left the crate is the same object here.
    let sleeve: Bool
    let morph: AlbumMorph
    /// The cover's corner at rest on the page (the wishlist page's cover is rounder).
    var corner: CGFloat = AlbumMorph.pageCorner
    @Environment(\.albumOverlay) private var overlay
    @Environment(\.palette) private var p

    private struct Motion {
        var scale: CGFloat = 1, dx: CGFloat = 0, dy: CGFloat = 0
        var corner = AlbumMorph.pageCorner
        var shadow: (opacity: Double, radius: CGFloat, y: CGFloat)
        /// How much of the flat print shows over the sleeve (a flat grid cover turning into one).
        var flat: Double
        var opacity = 1.0
    }

    private var motion: Motion {
        var m = Motion(corner: corner, shadow: AlbumMorph.pageShadow(p), flat: sleeve ? 0 : 1)
        guard overlay, let page = morph.page, page.id == album.id else { return m }
        let u = morph.t
        // Waiting for the page's layout: the library's own cover still shows.
        guard morph.ready else { m.opacity = 0; return m }
        guard let src = page.source, let home = morph.pageCover else {
            m.opacity = AlbumMorph.backdrop(u)
            return m
        }
        func l(_ a: CGFloat, _ b: CGFloat) -> CGFloat { a + (b - a) * u }
        let width = l(src.rect.width, home.width)
        m.scale = width / max(1, home.width)
        // Tops aligned: a flat square at one end and the slightly shorter sleeve at the other
        // share their top edge and width.
        m.dx = l(src.rect.minX, home.minX) - home.minX
        m.dy = l(src.rect.minY, home.minY) - home.minY
        // The scale shrinks corner and shadow too: set them so they're right on screen.
        m.corner = l(src.corner, corner) / m.scale
        let to = m.shadow
        m.shadow = (Double(l(CGFloat(src.shadowOpacity), CGFloat(to.opacity))),
                    l(src.shadowRadius, to.radius) / m.scale, l(src.shadowY, to.y) / m.scale)
        if sleeve, !src.sleeve { m.flat = 1 - AlbumMorph.smooth((u - 0.1) / 0.45) }
        return m
    }

    /// A grid cover turning into the sleeve keeps its flat print while it does.
    private var showsFlat: Bool {
        !sleeve || (overlay && morph.page?.id == album.id && morph.page?.source.map { !$0.sleeve } == true)
    }

    var body: some View {
        let m = motion
        let image = ArtworkCache.loadedCover(album)   // drawn at once, not a frame later
        ZStack(alignment: .top) {
            if sleeve {
                SleeveCover(album: album, image: image)
                    .frame(width: size, height: size * SleeveCover.aspect)
                    .opacity(1 - m.flat)
            }
            if showsFlat {
                AlbumArt(album: album, corner: m.corner, image: image)
                    .frame(width: size, height: size)
                    .shadow(color: .black.opacity(m.shadow.opacity), radius: m.shadow.radius, y: m.shadow.y)
                    .opacity(m.flat)
            }
        }
        .frame(width: size, height: sleeve ? size * SleeveCover.aspect : size, alignment: .top)
        .scaleEffect(m.scale, anchor: .topLeading)
        .offset(x: m.dx, y: m.dy)
        .opacity(m.opacity)
        // Outside the transform: the cover's own place on the page.
        .background {
            if overlay {
                Color.clear.onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: {
                    morph.pageCoverMoved(album.id, $0)
                }
            }
        }
    }
}

// MARK: - Swipe right to go back

/// A pan from anywhere on the album page that only starts moving right, so it never fights the
/// page's vertical scroll (the scroll views wait for it to fail, which it does at once on a
/// vertical move), and not inside a strip that's scrolled sideways (that scrolls back first).
struct SwipeBack: UIGestureRecognizerRepresentable {
    var began: (UIGestureRecognizer) -> Void
    var changed: (CGSize) -> Void
    var ended: (CGSize, CGSize) -> Void
    var cancelled: () -> Void = {}

    func makeUIGestureRecognizer(context: Context) -> UIPanGestureRecognizer {
        let g = UIPanGestureRecognizer()
        g.delegate = context.coordinator
        g.maximumNumberOfTouches = 1
        return g
    }

    func makeCoordinator(converter: CoordinateSpaceConverter) -> Coordinator { Coordinator() }

    func handleUIGestureRecognizerAction(_ g: UIPanGestureRecognizer, context: Context) {
        let t = g.translation(in: nil), v = g.velocity(in: nil)
        let ts = CGSize(width: t.x, height: t.y)
        switch g.state {
        case .began: began(g); changed(ts)
        case .changed: changed(ts)
        case .ended: ended(ts, CGSize(width: v.x, height: v.y))
        case .cancelled, .failed: cancelled()
        default: break
        }
    }

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        func gestureRecognizerShouldBegin(_ g: UIGestureRecognizer) -> Bool {
            guard let pan = g as? UIPanGestureRecognizer else { return false }
            let v = pan.velocity(in: nil)
            guard v.x > 0, abs(v.x) > abs(v.y) * 1.2 else { return false }
            var view = pan.view?.hitTest(pan.location(in: pan.view), with: nil)
            while let v = view {
                if let s = v as? UIScrollView, s.contentSize.width > s.bounds.width + 1,
                   s.contentOffset.x > -s.adjustedContentInset.left + 1 { return false }
                view = v.superview
            }
            return true
        }
        func gestureRecognizer(_ g: UIGestureRecognizer, shouldBeRequiredToFailBy other: UIGestureRecognizer) -> Bool {
            other.view is UIScrollView
        }
    }
}

/// Builds one album page (in a navigation stack, as the overlay has it), hidden behind everything,
/// a few seconds after launch, then drops it: the first real open then costs what later ones do
/// (see `AlbumDetailView.warmup`).
struct PageWarmup: View {
    @EnvironmentObject var state: AppState
    @State private var album: Album?
    @State private var done = false

    var body: some View {
        ZStack {
            if let album, !done {
                NavigationStack {
                    AlbumDetailView(album: album, warmup: true)
                        .gesture(SwipeBack(began: { _ in }, changed: { _ in }, ended: { _, _ in }))
                        .containerBackground(.clear, for: .navigation)
                }
                .frame(width: 390, height: 844)
                .opacity(0.01)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            }
        }
        .task {
            try? await Task.sleep(for: .seconds(2.5))
            guard !state.visibleAlbums.isEmpty else { done = true; return }
            album = state.current
            try? await Task.sleep(for: .seconds(1))
            done = true
        }
    }
}

// MARK: - The sleeve as a cover (J)

/// The Stack crate's front sleeve, at rest, as a standalone cover: the same face and spine, with
/// the same fold, lean and perspective, so the album page (in Stack mode) holds the very object
/// the crate showed. Its frame is the face; the spine sits just above it, outside the frame.
/// `image`: the art itself, for drawing it into an image synchronously (the flight).
struct SleeveCover: View {
    let album: Album
    var image: UIImage? = nil

    /// Face height ÷ width (the lean foreshortens it a touch).
    static let aspect: CGFloat = {
        let b = StackDeck.restingSleeve(W: 100).bbox
        return b.height / b.width
    }()
    private static let unitWidth: CGFloat = StackDeck.restingSleeve(W: 100).bbox.width / 100

    var body: some View {
        GeometryReader { geo in
            let W = geo.size.width / Self.unitWidth
            let s = StackDeck.restingSleeve(W: Double(W))
            ZStack {
                SleeveSpine(album: album)
                    .frame(width: W, height: W * StackDeck.boardShare)
                    .projectionEffect(s.top)
                StackDeck.sleeveFace(album: album, shade: 0, image: image)
                    .frame(width: W, height: W)
                    .projectionEffect(s.face)
            }
            .frame(width: W, height: W)
            .offset(x: -s.bbox.minX, y: -s.bbox.minY)
        }
        .aspectRatio(1 / Self.aspect, contentMode: .fit)
    }
}

/// QA (CABIN_FLIGHT_PACE=1): the main thread's frame pacing while a flight runs — frames, dropped
/// frames and the worst gap — printed to the console.
@MainActor
final class FramePacer: NSObject {
    static let shared = FramePacer()
    static let enabled = ProcessInfo.processInfo.environment["CABIN_FLIGHT_PACE"] != nil
    private var link: CADisplayLink?
    private var last: CFTimeInterval = 0
    private var gaps: [Double] = []
    private var label = ""

    func start(_ label: String) {
        guard Self.enabled else { return }
        stop()
        self.label = label
        gaps = []
        last = 0
        let l = CADisplayLink(target: self, selector: #selector(tick(_:)))
        l.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: 120, preferred: 120)
        l.add(to: .main, forMode: .common)
        link = l
    }

    func mark(_ what: String, _ ms: Double) {
        guard Self.enabled else { return }
        print("FLIGHTPACE \(what) \(String(format: "%.1f", ms)) ms")
        events.append("\(what)@\(gaps.count)")
    }
    /// A step of the flight, noted against the frame it happened in.
    func note(_ what: String) { if Self.enabled, link != nil { events.append("\(what)@\(gaps.count)") } }
    private var events: [String] = []

    @objc private func tick(_ l: CADisplayLink) {
        if last > 0 { gaps.append((l.timestamp - last) * 1000) }
        last = l.timestamp
    }

    func stop() {
        guard let link else { return }
        link.invalidate()
        self.link = nil
        guard !gaps.isEmpty else { return }
        let frame = gaps.sorted()[gaps.count / 2]
        let dropped = gaps.reduce(0) { $0 + max(0, Int(($1 / frame).rounded()) - 1) }
        print("FLIGHTPACE \(label) frames: " + gaps.map { String(format: "%.0f", $0) }.joined(separator: " ") + " | " + events.joined(separator: " "))
        events = []
        print("FLIGHTPACE \(label): \(gaps.count) frames, median \(String(format: "%.1f", frame)) ms, dropped \(dropped), worst \(String(format: "%.1f", gaps.max() ?? 0)) ms")
    }
}

private struct MorphSourceKey: Equatable {
    let id: UUID?
    let rect: CGRect
}

#endif
