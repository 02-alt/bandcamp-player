import SwiftUI
import CabinCore

// Opening an album from the Library is one move: its cover lifts out of the crate (or off its grid
// or search cell) and travels to its place on the album page, turning flat and growing as it goes,
// while the Library fades behind it and the page's text comes up around it. Back plays the same move
// the other way, and either can be turned round part-way.
//
// The Wishlist grid does the same into its (not-owned) album page, `ExternalAlbumDetailView`.
//
// Only for a cover that's actually on screen: an album opened from anywhere else (a playlist, the
// map, Now Playing) keeps the plain page fade, as does everything under Reduce Motion.

/// One album's trip between the Library and its page. Progress (`AppState.albumDriver.t`) is always
/// 0 = in the Library, 1 = on the page.
struct AlbumFlight: Equatable {
    enum Source { case crate, grid, search, wishlist }
    let id = UUID()
    let album: Album
    let source: Source
    /// The page it flies to: a library album's, or (from the Wishlist) an unowned album's.
    let page: DetailPage
    /// Its cover in the Library: root-space corners, and how that place dresses it.
    let corners: [CGPoint]
    let radius: CGFloat
    var opacity = 1.0
    /// The crate sleeve it is there, marks and all.
    var sleeve: CoverQuad?
    /// The grid cell's width, for its badges.
    var cell: CGFloat?
    /// Where the Library's covers are cut off at the top.
    var clipTop: CGFloat = -400
    /// The page's place in the detail stack. The page stays mounted under this while the cover flies
    /// home, so its text can fade with the flight.
    var entry: UUID
    var opening: Bool
    /// The page has been laid out, so the cover knows where it's going.
    var ready = false
    /// Arrived (at whichever end it was heading for): the real cover shows beneath the overlay's.
    var landed = false

    static func == (a: Self, b: Self) -> Bool {
        a.id == b.id && a.opening == b.opening && a.ready == b.ready && a.landed == b.landed && a.entry == b.entry
    }
}

/// Root-space frames of the covers on the open album pages. A plain box: written as a page scrolls
/// or resizes without re-rendering anything, and read by the flight on every frame.
@MainActor
final class AlbumPageCover {
    static let shared = AlbumPageCover()
    private var frames: [UUID: (page: UUID, frame: CGRect)] = [:]

    subscript(album: UUID) -> CGRect? { frames[album]?.frame }
    func set(_ frame: CGRect, album: UUID, page: UUID) { frames[album] = (page, frame) }
    /// A rebuilt page can appear before the old one goes: only drop our own frame.
    func drop(album: UUID, page: UUID) { if frames[album]?.page == page { frames[album] = nil } }
}

/// The flight under way, and what it hides. Observed piece by piece, so a step of the flight only
/// re-renders the few views that read that piece, never the whole window.
@MainActor @Observable
final class AlbumFlights {
    var current: AlbumFlight? {
        didSet {
            let lifted = current.flatMap { $0.landed && !$0.opening ? nil : $0.album.id }
            let away = current.flatMap { $0.landed && $0.opening ? nil : $0.album.id }
            if lifted != self.lifted { self.lifted = lifted }
            if away != self.away { self.away = away }
        }
    }
    /// The album whose cover is out of its place in the Library (the overlay is drawing it).
    private(set) var lifted: UUID?
    /// The album whose place on its page is empty for the same reason.
    private(set) var away: UUID?
}

// MARK: - Flying

extension AppState {
    /// The flight is over (or there never was one): time for work that would stall it.
    func albumFlightOver() async {
        while albumFlight != nil, !Task.isCancelled { try? await Task.sleep(for: .milliseconds(30)) }
    }

    /// The detail pages to draw: the stack, plus the album page a cover is still flying home from.
    var shownDetails: [DetailStack.Entry] {
        guard detail.isEmpty, let f = albumFlight, !f.opening, !f.landed else { return detail.entries }
        return [DetailStack.Entry(id: f.entry, page: f.page)]
    }

    /// The entry id to reopen `album` under: the page that's still leaving, if it's that one, so it
    /// turns round instead of being rebuilt.
    func reopeningEntry(_ album: UUID) -> UUID? {
        guard let f = albumFlight, !f.opening, !f.landed, f.album.id == album else { return nil }
        return f.entry
    }

    /// The detail stack changed: if that was an album page opening over the Library, or closing back
    /// to it, fly its cover between the two.
    func flyAlbum(from old: DetailStack) {
        guard detail != old else { return }
        let opened: DetailStack.Entry? = old.isEmpty && detail.depth == 1 ? detail.entries.first : nil
        let closed: DetailStack.Entry? = detail.isEmpty && old.depth == 1 ? old.entries.first : nil

        // Already in the air: turn round, or (somewhere else entirely) let it go.
        // (Out of search it can't go back: search has closed behind it, so the page just fades.)
        if let f = albumFlight, !f.landed, f.source == .search, closed?.id == f.entry { dropAlbumFlight(); return }
        if var f = albumFlight, !f.landed {
            if f.opening ? closed?.id == f.entry : opened?.id == f.entry {
                f.opening.toggle()
                albumFlight = f
                albumDriver.goal = f.opening ? 1 : 0
                if f.ready { albumDriver.run() }
                return
            }
        }
        dropAlbumFlight()

        guard let entry = opened ?? closed, let album = flyingAlbum(entry.page), canFlyAlbum(entry.page),
              var flight = albumSpot(album, page: entry.page, entry: entry.id, opening: opened != nil) else { return }
        let id = album.id
        // Closing: the cover has to be in view on the page (its header may have scrolled away).
        if closed != nil {
            guard let r = AlbumPageCover.shared[id], r.maxY > 60 else { return }
            flight.ready = true
        }
        albumDriver.reset(at: opened != nil ? 0 : 1)
        albumDriver.goal = opened != nil ? 1 : 0
        albumFlight = flight
        let token = flight.id
        albumDriver.onArrive = { [weak self] in self?.landAlbum(token) }
        if flight.ready { albumDriver.run(); return }
        Task { @MainActor in
            // The page is only now being laid out: the cover waits in its place until it has one to go to.
            await Self.settled { AlbumPageCover.shared[id].map { [$0] } }
            guard var f = self.albumFlight, f.id == token else { return }
            guard AlbumPageCover.shared[id] != nil else { self.dropAlbumFlight(); return }
            f.ready = true
            self.albumFlight = f
            self.albumDriver.run()
        }
    }

    /// The album a page shows, if it's one a cover can fly to: a library album's page, or a wishlist
    /// album's page opened on the Wishlist.
    private func flyingAlbum(_ page: DetailPage) -> Album? {
        switch page {
        case .album(let id): album(id: id)
        case .external(let x): screen == .wishlist && wishlist.contains { $0.id == x.album.id } ? x.album : nil
        default: nil
        }
    }

    private func canFlyAlbum(_ page: DetailPage) -> Bool {
        let onScreen = if case .external = page { screen == .wishlist && !searchOpen } else { inLibrary }
        return onScreen && !libraryBuried && coverActivity == nil && launchIntro == nil && !selecting
            && zoomFlight.map(\.landed) ?? true
            && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    }

    /// Where `album`'s cover is in what's on screen now (search results, the crate, the grid or the
    /// Wishlist).
    private func albumSpot(_ album: Album, page: DetailPage, entry: UUID, opening: Bool) -> AlbumFlight? {
        if case .external = page {
            let source = GridCoverSource.wishlist
            guard let r = source.visible()[album.id] else { return nil }
            return AlbumFlight(album: album, source: .wishlist, page: page, corners: LibraryZoom.corners(r),
                               radius: LibraryZoom.radius(LibraryZoom.gridRadius, onScreen: r.width),
                               clipTop: source.viewport.minY, entry: entry, opening: opening)
        }
        if !searchOpen && screen == .crate {
            guard let q = CrateCoverSource.shared.snapshot().filter({ $0.album.id == album.id }).min(by: { $0.rank < $1.rank })
            else { return nil }
            return AlbumFlight(album: album, source: .crate, page: page, corners: q.corners, radius: LibraryZoom.side * q.corner,
                               opacity: q.opacity, sleeve: q, entry: entry, opening: opening)
        }
        let source = searchOpen ? GridCoverSource.search : .shared
        guard let r = source.visible()[album.id] else { return nil }
        return AlbumFlight(album: album, source: searchOpen ? .search : .grid, page: page, corners: LibraryZoom.corners(r),
                           radius: LibraryZoom.radius(LibraryZoom.gridRadius, onScreen: r.width),
                           cell: searchOpen ? nil : r.width, clipTop: source.viewport.minY, entry: entry, opening: opening)
    }

    /// Show the real cover under the overlay's identical one, then drop the overlay.
    private func landAlbum(_ token: UUID) {
        guard var f = albumFlight, f.id == token, !f.landed else { return }
        f.landed = true
        albumFlight = f
        Task { @MainActor in
            // The real one is drawn by now and pixel for pixel the same, so it's a straight swap
            // (fading the overlay off it showed as a dip in brightness).
            try? await Task.sleep(for: .milliseconds(100))
            guard self.albumFlight?.id == token else { return }
            self.albumFlight = nil
        }
    }

    /// Forget the current flight: you went somewhere else while the cover was in the air.
    func dropAlbumFlight() {
        guard albumFlight != nil else { return }
        albumDriver.reset(at: 0)
        albumFlight = nil
    }

    /// QA hook: CABIN_ZOOM=album opens the front album, closes it, then turns round both ways
    /// mid-flight; album:0.5 holds it part-way. With CABIN_SCREEN=grid it leaves from a grid cell.
    func runAlbumHook(_ v: String, delay: Double, front wanted: Int?) {
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(delay))
            if let n = wanted, visibleAlbums.indices.contains(n) { front = n; try? await Task.sleep(for: .seconds(1.5)) }
            if v.contains("search") { openSearch(); try? await Task.sleep(for: .seconds(1.5)) }
            let onScreen = searchOpen ? GridCoverSource.search.visible() : GridCoverSource.shared.visible()
            let id = screen == .crate && !searchOpen ? current.id : onScreen.max { $0.value.minY < $1.value.minY }?.key
            guard let id else { return }
            if let hold = v.split(separator: ":").dropFirst().first.flatMap({ Double($0) }) {
                albumDriver.held = hold
                openedAlbumID = id
                searchOpen = false
                return
            }
            openedAlbumID = id
            searchOpen = false
            try? await Task.sleep(for: .seconds(2))
            detail.pop()
            try? await Task.sleep(for: .seconds(2))
            openedAlbumID = id
            try? await Task.sleep(for: .milliseconds(220))
            detail.pop()
            try? await Task.sleep(for: .milliseconds(160))
            openedAlbumID = id
        }
    }
}

extension AppState {
    /// QA hook: CABIN_ZOOM=wishlist opens the Wishlist, opens its top cover's page and closes it again;
    /// wishlist:0.5 holds the cover part-way.
    func runWishlistFlightHook(_ v: String, delay: Double) {
        Task { @MainActor in
            screen = .wishlist
            try? await Task.sleep(for: .seconds(delay))
            let onScreen = GridCoverSource.wishlist.visible()
            guard let id = onScreen.min(by: { ($0.value.minY, $0.value.minX) < ($1.value.minY, $1.value.minX) })?.key,
                  let album = wishlist.first(where: { $0.id == id }) else { return }
            if let hold = v.split(separator: ":").dropFirst().first.flatMap({ Double($0) }) { albumDriver.held = hold }
            openExternalAlbum(album)
            guard albumDriver.held == nil else { return }
            try? await Task.sleep(for: .seconds(2))
            detail.pop()
        }
    }
}

// MARK: - The pages around the cover

/// Fades the Library (and its header) away behind an album page, and back.
struct LibraryUnderPage: ViewModifier {
    /// A detail page covers the Library.
    let covered: Bool
    let flight: AlbumFlight?
    @ObservedObject var driver: LibraryZoomDriver

    func body(content: Content) -> some View {
        content.opacity(level)
    }
    private var level: Double {
        guard let f = flight, !f.landed else { return covered ? 0 : 1 }
        // Gone while the cover is still on its way, so the page never reads through it.
        return CoverOrbit.smooth(1 - driver.t / 0.6)
    }
}

/// A part of the album page that comes up as the cover arrives (once it has cleared the title it flies
/// across), a little after the part above it, and leaves first when the cover goes.
struct AlbumPageReveal: ViewModifier {
    /// 0 = the title and buttons, 1 = the tracks.
    let order: Double
    let album: UUID
    let flights: AlbumFlights
    @ObservedObject var driver: LibraryZoomDriver

    func body(content: Content) -> some View {
        let level = flights.away == album ? CoverOrbit.smooth((driver.t - 0.62 - 0.06 * order) / 0.3) : 1
        content
            .opacity(level)
            .offset(y: (1 - level) * (10 + 8 * order))
    }
}

extension View {
    /// Keeps the page's own cover out of sight while the overlay flies it, and records where it is.
    func albumPageCover(_ album: UUID, _ flights: AlbumFlights) -> some View { modifier(AlbumPageCoverFrame(album: album, flights: flights)) }
    /// Takes a cover out of the Library while it's on its way to (or back from) its album page.
    func liftsOff(_ album: UUID, _ flights: AlbumFlights, enabled: Bool = true) -> some View {
        modifier(CoverLiftsOff(album: album, flights: flights, enabled: enabled))
    }
}

/// (A modifier of its own so only this re-renders when a cover lifts off, not the cell around it.)
private struct CoverLiftsOff: ViewModifier {
    let album: UUID
    let flights: AlbumFlights
    let enabled: Bool

    func body(content: Content) -> some View {
        let out = enabled && flights.lifted == album
        content.opacity(out ? 0 : 1).animation(nil, value: out)
    }
}

private struct AlbumPageCoverFrame: ViewModifier {
    let album: UUID
    let flights: AlbumFlights
    @State private var page = UUID()

    func body(content: Content) -> some View {
        let away = flights.away == album
        content
            .opacity(away ? 0 : 1)
            .animation(nil, value: away)   // swapped for the overlay's identical copy at once
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(CrateCoverSource.space)) } action: {
                AlbumPageCover.shared.set($0, album: album, page: page)
            }
            .onDisappear { AlbumPageCover.shared.drop(album: album, page: page) }
    }
}

// MARK: - The cover in the air

/// Everything below a line, with room to spare on the other sides.
private struct BelowTop: Shape {
    let top: CGFloat
    func path(in r: CGRect) -> Path {
        Path(CGRect(x: r.minX - 400, y: r.minY + top, width: r.width + 800, height: r.height + 400 - top))
    }
}

/// Draws the travelling cover over both pages (and under the player bar).
struct AlbumFlightOverlay: View {
    let flight: AlbumFlight
    @ObservedObject var driver: LibraryZoomDriver

    /// The cover's corner radius and shadow on the album page.
    static let pageRadius = Radius.sm

    var body: some View {
        GeometryReader { geo in
            let origin = geo.frame(in: .named(CrateCoverSource.space)).origin
            let u = driver.t
            let home = flight.corners.map { CGPoint(x: $0.x - origin.x, y: $0.y - origin.y) }
            // Read live, so it lands right even if the page is resized or scrolled meanwhile.
            let page = AlbumPageCover.shared[flight.album.id]
            let pts = page.map { CoverOrbit.morph(home, LibraryZoom.corners($0.offsetBy(dx: -origin.x, dy: -origin.y)), u) } ?? home
            // The crate's sleeve (its light, ring wear, playing mark) gives way to the plain print, whose
            // corners only then round off (or the sleeve's would show behind them).
            let look = flight.sleeve == nil ? 0 : CoverOrbit.smooth((0.5 - u) / 0.42)
            let round = flight.sleeve == nil ? u : CoverOrbit.smooth((u - 0.4) / 0.55)
            let radius = flight.radius + (LibraryZoom.radius(Self.pageRadius, onScreen: page?.width ?? 300) - flight.radius) * round
            // It leaves from under the Library's top edge and is clear of it at once.
            let top = flight.clipTop - origin.y - (flight.clipTop - origin.y + 400) * min(1, u * 4)
            // The page's shadow, in render units; the real cover brings its own once it's down.
            let k = LibraryZoom.side / max(1, LibraryZoom.width(pts))
            let shade = flight.landed ? 0 : u

            ZStack(alignment: .topLeading) {
                AlbumArt(album: flight.album, corner: radius)
                    .frame(width: LibraryZoom.side, height: LibraryZoom.side)
                    .overlay {
                        if let cell = flight.cell {
                            ZoomBadges(album: flight.album, cell: cell).opacity(CoverOrbit.smooth((0.4 - u) / 0.3))
                        }
                    }
                    .shadow(color: .black.opacity(0.5 * shade), radius: 30 * k, y: 16 * k)
                    .projectionEffect(CoverOrbit.squareToQuad(pts, side: LibraryZoom.side))
                    .opacity(look < 1 ? 1 : 0)
                if let q = flight.sleeve, look > 0 { FlyingSleeve(quad: q, pts: pts).opacity(look) }
            }
            .opacity(flight.opacity + (1 - flight.opacity) * u)
            .frame(width: geo.size.width, height: geo.size.height, alignment: .topLeading)
            // (A plain clip: a mask has the whole window drawn aside and blended, every frame.)
            .clipShape(BelowTop(top: top))
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}
