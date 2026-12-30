import SwiftUI
import AppKit
import CabinCore

// Crate and Grid are two zoom levels of one Library, like Photos' Days / All Photos: the zoom
// button, a trackpad pinch or ⌘− / ⌘+ move between them, and the covers morph from one layout to
// the other. The album you're on stays the album you're on: zooming out lands the crate's front
// sleeve on its grid cell (the grid scrolls to it); zooming in brings the cover you clicked or
// pinched on (else the album you were on) to the front of the crate.
//
// Search is a third layout: opening it flies the covers from whichever level you're on into the
// results grid, and closing it flies them back.

// MARK: - Grid cover positions

/// Where the grid's covers are on screen. Each cell records its cover frame in the grid's content
/// space (constant while scrolling, so nothing fires per scroll frame per cell); the grid adds its
/// own root-space frame and viewport, and the morph turns those into root-space rects on demand.
@MainActor
final class GridCoverSource {
    static let shared = GridCoverSource()
    /// The search page's results grid.
    static let search = GridCoverSource()
    /// The Wishlist grid (its covers fly to their album pages too).
    static let wishlist = GridCoverSource()
    /// Named coordinate space on the grid's LazyVGrid (scrolls with the content).
    static let space = "cabin.gridContent"

    /// Per album: the grid cell reporting, and its cover's frame in the grid content.
    var cells: [UUID: (cell: UUID, frame: CGRect)] = [:]
    /// Root-space frame of the grid content (moves as it scrolls).
    var contentFrame: CGRect = .zero
    /// Root-space frame of the grid's scroll view.
    var viewport: CGRect = .zero
    /// The cover under the pointer — the point a zoom-in centres on.
    var hovered: UUID?
    /// Album the grid scrolls to when it next appears (the crate's front, on zoom-out).
    var pendingFocus: UUID?
    /// Scrolls the grid to an album (set by the search page while it's up).
    var scroll: ((UUID) -> Void)?

    /// Root-space cover frames of the cells at least partly on screen.
    func visible() -> [UUID: CGRect] {
        var out: [UUID: CGRect] = [:]
        let o = contentFrame.origin
        for (id, c) in cells {
            let r = c.frame.offsetBy(dx: o.x, dy: o.y)
            // A cell counts while its titles show, even with the cover itself scrolled off the top.
            if CGRect(x: r.minX, y: r.minY, width: r.width, height: r.height + 48).intersects(viewport) { out[id] = r }
        }
        return out
    }
}

private struct ReportsGridFrameKey: EnvironmentKey { static let defaultValue = false }
extension EnvironmentValues {
    /// Set by GridView: its cards report their cover frames for the zoom morph.
    var reportsGridFrame: Bool {
        get { self[ReportsGridFrameKey.self] }
        set { self[ReportsGridFrameKey.self] = newValue }
    }
}

extension View {
    /// Records a grid cover's frame (grid-content space) for the zoom morph.
    @ViewBuilder func gridCoverFrame(_ id: UUID, enabled: Bool, in source: GridCoverSource = .shared) -> some View {
        if enabled {
            modifier(GridCoverFrame(id: id, source: source))
        } else {
            self
        }
    }
}

private struct GridCoverFrame: ViewModifier {
    let id: UUID
    let source: GridCoverSource
    @State private var cell = UUID()

    func body(content: Content) -> some View {
        content
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(GridCoverSource.space)) } action: {
                source.cells[id] = (cell, $0)
            }
            // A rebuilt grid's new cell can appear before the old one goes: only drop our own frame.
            .onDisappear {
                if source.cells[id]?.cell == cell { source.cells[id] = nil }
            }
    }
}

// MARK: - Flight

/// Names a cover grid's content space (cells report their cover frames in it) and keeps its
/// root-space frame for the zoom morph — one geometry callback per scroll frame, not per cell.
struct ZoomGridSpace: ViewModifier {
    var source = GridCoverSource.shared

    func body(content: Content) -> some View {
        content
            .coordinateSpace(name: GridCoverSource.space)
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(CrateCoverSource.space)) } action: {
                source.contentFrame = $0
            }
    }
}

/// One morph between two layouts. Until it's `ready` the overlay holds the covers still where they were
/// (the other layout is being laid out underneath); then they follow `LibraryZoomDriver.t`, driven
/// by a pinch or a spring. Both layouts stay mounted meanwhile, so it can turn back at any point.
/// Once `landed`, the layout it ended on shows under the overlay's identical covers.
struct ZoomFlight: Equatable {
    enum Layout { case crate, grid, search }
    let id = UUID()
    let from: Layout
    let to: Layout
    /// The album it turns around: the crate's front sleeve ⇄ its grid cell.
    var focus: UUID?
    var covers: [ZoomCover] = []
    var ready = false
    var landed = false

    /// To or from the search page (else it's a Crate ⇄ Grid zoom).
    var isSearch: Bool { from == .search || to == .search }

    /// How near the flight is to `layout` at progress `t`: 1 = there, 0 = at the other end.
    func near(_ layout: Layout, _ t: Double) -> Double { layout == to ? t : layout == from ? 1 - t : 0 }

    static func == (a: Self, b: Self) -> Bool {
        a.id == b.id && a.ready == b.ready && a.landed == b.landed && a.covers.count == b.covers.count
    }
}

/// Progress of the current zoom, 0 (where it started) … 1 (the other layout), on a critically
/// damped spring stepped by the display. Its own spring rather than `withAnimation`, because it has
/// to be caught, dragged and turned round mid-flight from its real position and velocity. Its own
/// observable, so a frame re-renders the overlay only, not every AppState observer.
@MainActor
final class LibraryZoomDriver: ObservableObject {
    @Published fileprivate(set) var t = 0.0
    private var velocity = 0.0
    /// Where the pinch is, while fingers are down (nil = the spring is on its way to `goal`).
    var held: Double?
    /// The end the zoom is heading for.
    var goal = 1.0
    /// Called when the spring comes to rest at `goal`.
    var onArrive: (() -> Void)?

    private var link: CADisplayLink?
    private var lastFrame: CFTimeInterval = 0
    /// Frames to sit out before moving.
    private var warmup = 0
    private lazy var ticker = Ticker { [weak self] link in self?.step(link) }

    func reset(at start: Double = 0) { stop(); t = start; velocity = 0; onArrive = nil }

    /// Start moving (toward the fingers, or the goal); no-op if already running.
    func run() {
        guard link == nil else { return }
        guard let screen = NSApp.keyWindow?.screen ?? NSScreen.main else {
            t = held ?? goal
            if held == nil { onArrive?() }
            return
        }
        lastFrame = 0
        // Leaving: the incoming covers are only now being mounted. Let that frame go by at rest,
        // or it shows as a hitch just as they set off.
        warmup = t == 0 && velocity == 0 ? 2 : 0
        let l = screen.displayLink(target: ticker, selector: #selector(Ticker.tick(_:)))
        l.add(to: .main, forMode: .common)
        link = l
    }

    private func stop() { link?.invalidate(); link = nil }

    private func step(_ link: CADisplayLink) {
        if warmup > 0 { warmup -= 1; return }
        let now = link.timestamp
        let dt = lastFrame == 0 ? link.duration : min(0.05, now - lastFrame)
        lastFrame = now
        let target = held ?? goal
        // Tight on the fingers; the house settle (response 0.5) on its own.
        let w = 2 * Double.pi / (held == nil ? LibraryZoom.response : 0.09)
        let x = t - target, c = velocity + w * x, e = exp(-w * dt)
        let next = target + (x + c * dt) * e
        velocity = (velocity - w * c * dt) * e
        if abs(next - target) < 0.0025 && abs(velocity) < 0.04 {
            t = target; velocity = 0
            stop()
            if held == nil { onArrive?() }
        } else {
            t = next
        }
    }

    /// CADisplayLink retains its target, and needs an Objective-C one.
    private final class Ticker: NSObject {
        let onTick: (CADisplayLink) -> Void
        init(_ f: @escaping (CADisplayLink) -> Void) { onTick = f }
        @objc func tick(_ link: CADisplayLink) { onTick(link) }
    }
}

/// One cover in a zoom: root-space corners (TL, TR, BR, BL) at each end, plus fade and corner
/// radius (in the overlay's render units) at each end.
struct ZoomCover: Identifiable {
    let id: Int
    let album: Album
    var from: [CGPoint]
    var to: [CGPoint]
    var fromOpacity = 1.0
    var toOpacity = 1.0
    var fromRadius: CGFloat
    var toRadius: CGFloat
    /// Fraction of the flight this cover waits before it moves (closer to the focus = sooner).
    var delay = 0.0
    var z = 0.0
    /// The crate sleeve it starts as or turns into, marks and all, blended in with the flight so the
    /// cover is the real one at both ends; nil for covers that are only in a grid.
    var sleeve: CoverQuad?
    /// The grid cell this cover leaves and the one it lands in: it carries that cell's title, artist
    /// and badges while it's near. Nil at an end where it has no cell on screen.
    var fromCell: ZoomCell?
    var toCell: ZoomCell?
    /// It has no place at the other end: gone by mid-flight, so it never sits over covers landing.
    var leaves = false
}

/// A grid cell a flying cover dresses up as.
struct ZoomCell {
    let width: CGFloat
    /// A cell of the search page: smaller titles, no badges.
    var search = false
}

enum LibraryZoom {
    /// Side of the square each overlay cover is drawn at before it's projected onto its quad.
    static let side: CGFloat = 300
    /// The cover radii of the Library grid and the search page.
    static let gridRadius = Radius.sm
    /// How far the far layer is "zoomed" when it comes in or goes out around the focus.
    static let spread: CGFloat = 1.5
    /// The zoom's settle: critically damped, and re-targetable mid-flight with its velocity.
    static let response = 0.5

    static func corners(_ r: CGRect) -> [CGPoint] {
        [CGPoint(x: r.minX, y: r.minY), CGPoint(x: r.maxX, y: r.minY),
         CGPoint(x: r.maxX, y: r.maxY), CGPoint(x: r.minX, y: r.maxY)]
    }
    /// `r` scaled by `k` about `c` (position and size) — the grid as seen zoomed in on `c`.
    static func zoomed(_ r: CGRect, about c: CGPoint, by k: CGFloat) -> CGRect {
        CGRect(x: c.x + (r.minX - c.x) * k, y: c.y + (r.minY - c.y) * k, width: r.width * k, height: r.height * k)
    }
    static func width(_ q: [CGPoint]) -> CGFloat { hypot(q[1].x - q[0].x, q[1].y - q[0].y) }
    /// A corner radius of `pt` points on a cover drawn `onScreen` points wide, in render units.
    static func radius(_ pt: CGFloat, onScreen: CGFloat) -> CGFloat { pt * side / max(1, onScreen) }
    static func center(_ r: CGRect) -> CGPoint { CGPoint(x: r.midX, y: r.midY) }
}

extension AppState {
    /// On the Library tab, at either zoom level.
    var inLibrary: Bool { screen == .crate || screen == .grid }

    /// Go to the Library at the zoom level it was last on.
    func openLibrary() { goTo(inLibrary ? screen : lastLibraryScreen) }

    /// Zoom the Library out to the Grid or in to the Crate (on `focus`, else the
    /// album you were on). From another tab it just goes there; on the Library it morphs. Asked again
    /// mid-flight, it turns round from where it is.
    func zoomLibrary(toGrid: Bool, focus: UUID? = nil) {
        let target: Screen = toGrid ? .grid : .crate
        if let f = zoomFlight, !f.landed {
            if !f.isSearch { settleZoom(to: (f.to == .grid) == toGrid ? 1 : 0); return }
            if !searchOpen && screen == target { return }   // already flying back there
        }
        if searchOpen && screen == target && !anyDetailOpen { closeSearch(); return }
        dropFlight()   // one that has just landed is only fading its overlay: don't wait for it
        guard canZoom, screen != target else {
            if screen != target || libraryCovered { goTo(target) }
            return
        }
        zoom.goal = 1
        startZoom(toGrid: toGrid, focus: focus)
    }

    /// The zoom level the Library is at, or is on its way to.
    var zoomedOut: Bool {
        guard let f = zoomFlight, !f.landed, !f.isSearch else { return screen == .grid }
        return (f.to == .grid) == (zoom.goal > 0.5)
    }

    private var canZoom: Bool {
        inLibrary && !libraryCovered && coverActivity == nil && !selecting && !visibleAlbums.isEmpty
    }
    private var stillZoom: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }

    /// QA hook: CABIN_ZOOM=0…1 holds a zoom part-way (screenshots); CABIN_ZOOM=run plays it out
    /// and back, then turns one round mid-flight. CABIN_FRONT=n starts on the n-th album;
    /// CABIN_ZOOM_DELAY=s waits longer first (the launch sync puts the crate back on its first album).
    func runZoomHook() {
        let env = ProcessInfo.processInfo.environment
        guard let v = env["CABIN_ZOOM"] else { return }
        if v.hasPrefix("search") || v.hasPrefix("close") { runSearchHook(v); return }
        if v.hasPrefix("leave") { runLeaveHook(v); return }
        if v.hasPrefix("wishlist") {
            runWishlistFlightHook(v, delay: env["CABIN_ZOOM_DELAY"].flatMap(Double.init) ?? 6)
            return
        }
        if v.hasPrefix("album") {
            runAlbumHook(v, delay: env["CABIN_ZOOM_DELAY"].flatMap(Double.init) ?? 4, front: env["CABIN_FRONT"].flatMap(Int.init))
            return
        }
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(env["CABIN_ZOOM_DELAY"].flatMap(Double.init) ?? 4))
            if let n = env["CABIN_FRONT"].flatMap(Int.init), visibleAlbums.indices.contains(n) {
                front = n
                try? await Task.sleep(for: .seconds(1.5))
            }
            if let t = Double(v) {
                zoom.held = t; zoom.goal = 1
                startZoom(toGrid: screen == .crate, focus: nil)
            } else {
                zoomLibrary(toGrid: true)
                try? await Task.sleep(for: .seconds(2))
                zoomLibrary(toGrid: false)
                try? await Task.sleep(for: .seconds(2))
                zoomLibrary(toGrid: true)
                try? await Task.sleep(for: .milliseconds(260))
                zoomLibrary(toGrid: false)
            }
        }
    }

    /// CABIN_ZOOM=leave-zoom-tab | leave-zoom-album | leave-search-tab | leave-search-album goes
    /// somewhere else while covers are flying: it must end up there, with nothing left over it.
    private func runLeaveHook(_ v: String) {
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(4))
            if v.contains("search") { openSearch() } else { zoomLibrary(toGrid: screen == .crate) }
            try? await Task.sleep(for: .milliseconds(280))
            if v.contains("tab") { goTo(.playlists) } else { openedAlbumID = visibleAlbums.first?.id; searchOpen = false }
        }
    }

    /// CABIN_ZOOM=search plays search opening and closing, then turns it round both ways mid-flight;
    /// search:0.5 / close:0.5 hold the way in / out part-way. CABIN_QUERY types before closing.
    private func runSearchHook(_ v: String) {
        let env = ProcessInfo.processInfo.environment
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(env["CABIN_ZOOM_DELAY"].flatMap(Double.init) ?? 4))
            if let n = env["CABIN_FRONT"].flatMap(Int.init), visibleAlbums.indices.contains(n) {
                front = n
                try? await Task.sleep(for: .seconds(1.5))
            }
            let hold = v.split(separator: ":").dropFirst().first.flatMap { Double($0) }
            if v.hasPrefix("search") { zoom.held = hold }
            openSearch()
            if v.hasPrefix("search"), hold != nil { return }
            try? await Task.sleep(for: .seconds(1.5))
            if let q = env["CABIN_QUERY"] { searchQuery = q; try? await Task.sleep(for: .seconds(0.5)) }
            zoom.held = hold
            closeSearch()
            guard hold == nil else { return }
            try? await Task.sleep(for: .seconds(1.5))
            openSearch()
            try? await Task.sleep(for: .milliseconds(260))
            closeSearch()
            try? await Task.sleep(for: .milliseconds(200))
            openSearch()
        }
    }

    // MARK: Pinch

    /// Fingers moving: pinch in on the crate zooms out, spread on the grid zooms in; the covers
    /// track the fingers. With Reduce Motion the level just switches at the end.
    func pinchLibrary(_ magnification: CGFloat) {
        let m = log(max(0.05, Double(magnification))) / log(1.9)
        if zoom.held == nil {
            guard !stillZoom, abs(m) > 0.06 else { return }
            if let f = zoomFlight, !f.landed {
                guard !f.isSearch else { return }
                // Caught mid-flight: carry on from where the covers are heading.
                guard f.ready else { return }
                zoom.held = zoom.goal
            } else {
                guard canZoom, (screen == .crate) == (m < 0) else { return }
                zoomFlight = nil
                zoom.held = 0
                zoom.goal = 0
                startZoom(toGrid: m < 0, focus: nil)
            }
        }
        guard let f = zoomFlight, zoom.held != nil else { return }
        let t = max(0, min(1, f.to == .grid ? -m : m))
        zoom.held = t
        if f.ready { zoom.run() }
    }

    /// Fingers lifted: settle where the pinch was going, not just where it stopped.
    func endPinch(_ magnification: CGFloat, velocity: CGFloat) {
        let m = log(max(0.05, Double(magnification))) / log(1.9)
        guard let held = zoom.held, let f = zoomFlight else {
            zoom.held = nil
            if stillZoom, abs(m) > 0.25 { zoomLibrary(toGrid: m < 0) }
            return
        }
        zoom.held = nil
        let speed = Double(velocity) / max(0.05, Double(magnification)) / log(1.9)
        let projected = held + (f.to == .grid ? -speed : speed) * 0.2
        zoom.goal = projected > 0.45 ? 1 : 0
        if f.ready { settleZoom(to: zoom.goal) }
    }

    /// The pinch went away without ending (the system took the gesture over): settle at the nearer
    /// level, so the page is never left part-way.
    func pinchLost() {
        guard let held = zoom.held, zoomFlight != nil else { return }
        zoom.held = nil
        settleZoom(to: held > 0.5 ? 1 : 0)
    }

    // MARK: Flight

    private func startZoom(toGrid: Bool, focus: UUID?) {
        dropAlbumFlight()
        zoom.reset()
        if toGrid { zoomOut(still: stillZoom) } else { zoomIn(still: stillZoom, focus: focus) }
    }

    /// Both ends are measured: show the covers' paths and fly (or follow the fingers).
    private func launchZoom(_ flight: ZoomFlight) {
        var f = flight
        f.ready = true
        zoomFlight = f
        let token = f.id
        zoom.onArrive = { [weak self] in
            guard let self else { return }
            self.landZoom(token, arrived: self.zoom.goal > 0.5)
        }
        zoom.run()   // toward the fingers if they're still down, else the goal
    }

    private func settleZoom(to goal: Double) {
        guard let f = zoomFlight, !f.landed else { return }
        objectWillChange.send()   // the zoom button's icon (`zoomedOut`) follows the goal
        zoom.goal = goal
        if f.ready { zoom.run() }   // else launchZoom picks the goal up
    }

    /// Show the layout the zoom ended on under the overlay's covers, then drop the overlay.
    private func landZoom(_ token: UUID, arrived: Bool) {
        guard var f = zoomFlight, f.id == token else { return }
        if !f.isSearch { screen = (f.to == .grid) == arrived ? .grid : .crate }
        f.landed = true
        zoomFlight = f
        Task { @MainActor in
            // The real covers (and their shadows) fade up beneath the still ones first: 0.15 s from
            // when they're actually drawn (laying the page out again can itself take that long, and
            // both fading at once showed as a dip in brightness).
            try? await Task.sleep(for: .milliseconds(16))
            try? await Task.sleep(for: .milliseconds(180))
            guard self.zoomFlight?.id == token else { return }
            withAnimation(.easeOut(duration: 0.15)) { self.zoomFlight = nil }
        }
    }

    /// Forget the current flight, wherever it is.
    private func dropFlight() {
        guard zoomFlight != nil else { return }
        zoom.reset()
        zoom.held = nil
        zoomFlight = nil
    }

    /// You went somewhere else (another tab, an album) while covers were flying: let them go, or
    /// they'd fly over the new page and bring you back as they land.
    func cancelZoom() {
        if zoomFlight?.landed == false { dropFlight() }
    }

    /// Wait until `measure` gives the same frames twice running (the new layout has settled), so
    /// the covers leave as soon as they know where they're going. Gives up after ~¼ s.
    static func settled(_ measure: () -> [CGRect]?) async {
        var last: [CGRect]?
        for _ in 0..<30 {
            try? await Task.sleep(for: .milliseconds(8))
            let now = measure()
            if let now, now == last { return }
            last = now
        }
    }

    private func zoomOut(still: Bool) {
        let quads = CrateCoverSource.shared.snapshot()
        let focus = quads.min { $0.rank < $1.rank }?.album.id ?? (visibleAlbums.isEmpty ? nil : current.id)
        GridCoverSource.shared.pendingFocus = focus
        guard !still, !quads.isEmpty else { withAnimation(.easeOut(duration: 0.2)) { screen = .grid }; return }

        var flight = ZoomFlight(from: .crate, to: .grid, focus: focus)
        flight.covers = quads.enumerated().map { i, q in
            let r = LibraryZoom.side * q.corner
            return ZoomCover(id: i, album: q.album, from: q.corners, to: q.corners,
                             fromOpacity: q.opacity, toOpacity: q.opacity, fromRadius: r, toRadius: r, z: 1000 + q.depth, sleeve: q)
        }
        zoomFlight = flight   // mounts the grid under the overlay
        let token = flight.id
        Task { @MainActor in
            // Let the grid lay out and scroll to the focus before measuring its cells.
            await Self.settled {
                let r = GridCoverSource.shared.visible()
                guard let focus, !r.isEmpty else { return r.isEmpty ? nil : [GridCoverSource.shared.contentFrame] }
                return r[focus].map { [$0] }
            }
            guard var cur = self.zoomFlight, cur.id == token else { return }
            let rects = GridCoverSource.shared.visible()
            let view = GridCoverSource.shared.viewport
            let anchor = focus.flatMap { rects[$0] }
                ?? CGRect(x: view.midX - 90, y: view.midY - 90, width: 180, height: 180)
            let c = LibraryZoom.center(anchor)
            let diag = max(1, hypot(view.width, view.height))
            var covers: [ZoomCover] = []
            var inCrate = Set<UUID>()
            for (i, q) in quads.enumerated() {
                inCrate.insert(q.album.id)
                let fromR = LibraryZoom.side * q.corner
                if let r = rects[q.album.id] {
                    covers.append(ZoomCover(id: i, album: q.album, from: q.corners, to: LibraryZoom.corners(r),
                                            fromOpacity: q.opacity, fromRadius: fromR, toRadius: LibraryZoom.radius(LibraryZoom.gridRadius, onScreen: r.width),
                                            z: 1000 + q.depth, sleeve: q, toCell: ZoomCell(width: r.width)))
                } else {
                    // Not on screen in the grid: sink into the focus cell and fade.
                    let r = LibraryZoom.zoomed(anchor, about: c, by: 0.6)
                    covers.append(ZoomCover(id: i, album: q.album, from: q.corners, to: LibraryZoom.corners(r),
                                            fromOpacity: q.opacity, toOpacity: 0, fromRadius: fromR,
                                            toRadius: LibraryZoom.radius(LibraryZoom.gridRadius, onScreen: r.width),
                                            z: 1000 + q.depth, sleeve: q))
                }
            }
            // The rest of the grid comes in from "zoomed in" around the focus, nearest first.
            var n = quads.count
            for (id, r) in rects where !inCrate.contains(id) {
                guard let album = self.album(id: id) else { continue }
                let from = LibraryZoom.zoomed(r, about: c, by: LibraryZoom.spread)
                let d = hypot(r.midX - c.x, r.midY - c.y) / diag
                covers.append(ZoomCover(id: n, album: album, from: LibraryZoom.corners(from), to: LibraryZoom.corners(r),
                                        fromOpacity: 0,
                                        fromRadius: LibraryZoom.radius(LibraryZoom.gridRadius, onScreen: from.width),
                                        toRadius: LibraryZoom.radius(LibraryZoom.gridRadius, onScreen: r.width),
                                        delay: min(0.22, d * 0.35), z: 0, toCell: ZoomCell(width: r.width)))
                n += 1
            }
            cur.covers = covers
            self.launchZoom(cur)
        }
    }

    private func zoomIn(still: Bool, focus wanted: UUID?) {
        let rects = GridCoverSource.shared.visible()
        let view = GridCoverSource.shared.viewport
        let mid = LibraryZoom.center(view)
        // The cover asked for (a click) or under the pointer (a pinch); else the album you were on,
        // if it's still in view; else whatever is nearest the middle.
        let pointed = wanted ?? (zoom.held != nil ? GridCoverSource.shared.hovered : nil)
        let focus = [pointed, current.id].compactMap { $0 }.first { rects[$0] != nil } ?? rects.min {
            hypot($0.value.midX - mid.x, $0.value.midY - mid.y) < hypot($1.value.midX - mid.x, $1.value.midY - mid.y)
        }?.key
        if let focus, let i = visibleAlbums.firstIndex(where: { $0.id == focus }) { front = i }
        guard !still, let focus, let anchor = rects[focus] else { withAnimation(.easeOut(duration: 0.2)) { screen = .crate }; return }

        var flight = ZoomFlight(from: .grid, to: .crate, focus: focus)
        var ids: [UUID: Int] = [:]
        flight.covers = rects.enumerated().compactMap { i, e in
            guard let album = album(id: e.key) else { return nil }
            ids[e.key] = i
            let rad = LibraryZoom.radius(LibraryZoom.gridRadius, onScreen: e.value.width)
            return ZoomCover(id: i, album: album, from: LibraryZoom.corners(e.value), to: LibraryZoom.corners(e.value),
                             fromRadius: rad, toRadius: rad, fromCell: ZoomCell(width: e.value.width))
        }
        zoomFlight = flight   // mounts the crate under the overlay
        let token = flight.id
        Task { @MainActor in
            // Let the deck appear and register where its sleeves are.
            await Self.settled {
                let q = CrateCoverSource.shared.snapshot().filter { $0.rank < 0.5 }
                return q.isEmpty ? nil : q.map { CGRect(origin: $0.corners[0], size: CGSize(width: LibraryZoom.width($0.corners), height: 0)) }
            }
            guard var cur = self.zoomFlight, cur.id == token else { return }
            let quads = CrateCoverSource.shared.snapshot()
            let c = LibraryZoom.center(anchor)
            var covers: [ZoomCover] = []
            var inCrate = Set<UUID>()
            var used = Set<Int>()
            var n = rects.count
            // Keep each cover's identity from the still frame (no reload); a ring that shows an
            // album twice gets a fresh id for the second copy.
            func slot(_ id: UUID) -> Int { ids[id].flatMap { used.insert($0).inserted ? $0 : nil } ?? n }
            for q in quads {
                inCrate.insert(q.album.id)
                let toR = LibraryZoom.side * q.corner
                if let r = rects[q.album.id] {
                    covers.append(ZoomCover(id: slot(q.album.id), album: q.album, from: LibraryZoom.corners(r), to: q.corners,
                                            toOpacity: q.opacity, fromRadius: LibraryZoom.radius(LibraryZoom.gridRadius, onScreen: r.width), toRadius: toR,
                                            delay: min(0.15, q.rank * 0.04), z: 1000 + q.depth, sleeve: q, fromCell: ZoomCell(width: r.width)))
                } else {
                    // Off screen in the grid: rise out of the focus cell.
                    let r = LibraryZoom.zoomed(anchor, about: c, by: 0.7)
                    covers.append(ZoomCover(id: n, album: q.album, from: LibraryZoom.corners(r), to: q.corners,
                                            fromOpacity: 0, toOpacity: q.opacity, fromRadius: LibraryZoom.radius(LibraryZoom.gridRadius, onScreen: r.width),
                                            toRadius: toR, delay: min(0.2, 0.05 + q.rank * 0.04), z: 1000 + q.depth, sleeve: q))
                }
                n += 1
            }
            // The rest of the grid flies out past the edges, as if zooming in on the focus.
            for (id, r) in rects where !inCrate.contains(id) {
                guard let album = self.album(id: id) else { continue }
                let to = LibraryZoom.zoomed(r, about: c, by: LibraryZoom.spread)
                covers.append(ZoomCover(id: slot(id), album: album, from: LibraryZoom.corners(r), to: LibraryZoom.corners(to),
                                        toOpacity: 0,
                                        fromRadius: LibraryZoom.radius(LibraryZoom.gridRadius, onScreen: r.width),
                                        toRadius: LibraryZoom.radius(LibraryZoom.gridRadius, onScreen: to.width), z: 0,
                                        fromCell: ZoomCell(width: r.width)))
                n += 1
            }
            cur.covers = covers
            self.launchZoom(cur)
        }
    }
}

// MARK: - Search

extension AppState {
    /// Covers are flying to or from the search page.
    var searchFlying: Bool { zoomFlight.map { $0.isSearch && !$0.landed } ?? false }

    private var canFlyToSearch: Bool {
        inLibrary && !anyDetailOpen && coverActivity == nil && !selecting && !stillZoom && !visibleAlbums.isEmpty
    }

    /// Open search. From the Library the covers fly into the results; elsewhere the page fades in.
    func openSearch() {
        guard !searchOpen else { return }
        dropAlbumFlight()
        if searchFlying { searchOpen = true; return }   // on its way out: turns round
        // A Crate ⇄ Grid zoom under way goes straight to where it was heading.
        if zoomFlight?.landed == false { screen = zoomedOut ? .grid : .crate }
        dropFlight()
        let base = librarySpots()
        guard canFlyToSearch, !base.isEmpty else { searchOpen = true; return }

        let focus = screen == .crate ? base.min { $0.rank < $1.rank }?.album.id : gridMiddle()
        zoom.reset()
        zoom.goal = 1
        var flight = ZoomFlight(from: screen == .crate ? .crate : .grid, to: .search, focus: focus)
        flight.covers = base.enumerated().map { i, s in
            ZoomCover(id: i, album: s.album, from: s.corners, to: s.corners,
                      fromOpacity: s.opacity, toOpacity: s.opacity, fromRadius: s.radius, toRadius: s.radius,
                      z: s.z, sleeve: s.sleeve, fromCell: s.cell)
        }
        zoomFlight = flight
        searchOpen = true   // mounts the results under the overlay
        let token = flight.id
        Task { @MainActor in
            let source = GridCoverSource.search
            let measure = { () -> [CGRect]? in
                source.visible().isEmpty ? nil : [source.contentFrame, source.viewport]
            }
            await Self.settled(measure)
            // Only scroll if the album you're on isn't already in view: search opens at the top.
            if let focus, source.visible()[focus].map({ source.viewport.contains($0) }) != true {
                source.scroll?(focus)
                await Self.settled(measure)
            }
            guard let cur = self.zoomFlight, cur.id == token else { return }
            var f = cur
            f.covers = self.searchCovers(base: base, focus: focus)
            self.launchZoom(f)
        }
    }

    /// Close search, back to what it covers; over the Library the covers fly back to their places.
    func closeSearch() {
        guard searchOpen else { return }
        if searchFlying { searchOpen = false; return }   // on its way in: turns round
        dropFlight()
        let base = librarySpots()
        guard canFlyToSearch, !base.isEmpty else { searchOpen = false; return }
        zoom.reset()
        zoom.goal = 1
        let focus = screen == .crate ? base.min { $0.rank < $1.rank }?.album.id : gridMiddle()
        var flight = ZoomFlight(from: .search, to: screen == .crate ? .crate : .grid, focus: focus)
        flight.covers = searchCovers(base: base, focus: focus).map(\.reversed)
        launchZoom(flight)   // both layouts are already up: it leaves at once
        searchOpen = false
    }

    /// However search was opened or closed, covers in the air head for where it now is.
    func searchChangedMidFlight() {
        guard searchFlying, let f = zoomFlight else { return }
        settleZoom(to: searchOpen == (f.to == .search) ? 1 : 0)
    }

    /// New results came in (typing): show them, don't finish flying to the old ones.
    func endSearchFlight() {
        guard let f = zoomFlight, f.isSearch, searchOpen else { return }
        zoom.reset()
        withAnimation(.easeOut(duration: 0.15)) { zoomFlight = nil }
    }

    /// One cover as the Library shows it now, at either zoom level.
    private struct Spot {
        let album: Album
        let corners: [CGPoint]
        let radius: CGFloat
        var z = 0.0
        var rank = 0.0
        var sleeve: CoverQuad?
        var opacity: Double { sleeve?.opacity ?? 1 }
        var cell: ZoomCell?
    }

    private func librarySpots() -> [Spot] {
        if screen == .crate {
            return CrateCoverSource.shared.snapshot().map { q in
                Spot(album: q.album, corners: q.corners,
                     radius: LibraryZoom.side * q.corner,
                     z: 1000 + q.depth, rank: q.rank, sleeve: q)
            }
        }
        guard screen == .grid else { return [] }
        return GridCoverSource.shared.visible().compactMap { id, r in
            album(id: id).map {
                Spot(album: $0, corners: LibraryZoom.corners(r),
                     radius: LibraryZoom.radius(LibraryZoom.gridRadius, onScreen: r.width), z: 1,
                     cell: ZoomCell(width: r.width))
            }
        }
    }

    /// The grid's cover nearest the middle of the window.
    private func gridMiddle() -> UUID? {
        let mid = LibraryZoom.center(GridCoverSource.shared.viewport)
        return GridCoverSource.shared.visible().min {
            hypot($0.value.midX - mid.x, $0.value.midY - mid.y) < hypot($1.value.midX - mid.x, $1.value.midY - mid.y)
        }?.key
    }

    /// Every cover's path from the Library (`base`) to the search results on screen now. Covers in
    /// both fly across; the rest come from, or go to, just beyond where they'd be.
    private func searchCovers(base: [Spot], focus: UUID?) -> [ZoomCover] {
        let rects = GridCoverSource.search.visible()
        let view = GridCoverSource.search.viewport
        let c = focus.flatMap { rects[$0] }.map(LibraryZoom.center) ?? LibraryZoom.center(view)
        let diag = max(1, hypot(view.width, view.height))
        var covers: [ZoomCover] = []
        var landed = Set<UUID>()
        for (i, s) in base.enumerated() {
            if let r = rects[s.album.id], landed.insert(s.album.id).inserted {
                covers.append(ZoomCover(id: i, album: s.album, from: s.corners, to: LibraryZoom.corners(r),
                                        fromOpacity: s.opacity, fromRadius: s.radius,
                                        toRadius: LibraryZoom.radius(LibraryZoom.gridRadius, onScreen: r.width),
                                        z: s.z, sleeve: s.sleeve, fromCell: s.cell,
                                        toCell: ZoomCell(width: r.width, search: true)))
            } else {
                // Not in the results on screen: recede where it stands.
                let mid = CGPoint(x: s.corners.map(\.x).reduce(0, +) / 4, y: s.corners.map(\.y).reduce(0, +) / 4)
                let to = s.corners.map { CGPoint(x: mid.x + ($0.x - mid.x) * 0.7, y: mid.y + ($0.y - mid.y) * 0.7) }
                covers.append(ZoomCover(id: i, album: s.album, from: s.corners, to: to,
                                        fromOpacity: s.opacity, toOpacity: 0,
                                        fromRadius: s.radius, toRadius: s.radius, z: s.z - 2000, sleeve: s.sleeve,
                                        fromCell: s.cell, leaves: true))
            }
        }
        var n = base.count
        for (id, r) in rects where !landed.contains(id) {
            guard let album = album(id: id) else { continue }
            let from = LibraryZoom.zoomed(r, about: c, by: LibraryZoom.spread)
            let d = hypot(r.midX - c.x, r.midY - c.y) / diag
            covers.append(ZoomCover(id: n, album: album, from: LibraryZoom.corners(from), to: LibraryZoom.corners(r),
                                    fromOpacity: 0,
                                    fromRadius: LibraryZoom.radius(LibraryZoom.gridRadius, onScreen: from.width),
                                    toRadius: LibraryZoom.radius(LibraryZoom.gridRadius, onScreen: r.width),
                                    delay: min(0.22, d * 0.35), z: 0, toCell: ZoomCell(width: r.width, search: true)))
            n += 1
        }
        return covers
    }
}

private extension ZoomCover {
    /// The same path, flown the other way.
    var reversed: ZoomCover {
        ZoomCover(id: id, album: album, from: to, to: from, fromOpacity: toOpacity, toOpacity: fromOpacity,
                  fromRadius: toRadius, toRadius: fromRadius, z: z, sleeve: sleeve, fromCell: toCell, toCell: fromCell, leaves: leaves)
    }
}

// MARK: - The layouts during a zoom

/// The Library page: the Crate or the Grid, and both while a zoom flies between them.
struct LibraryPages: View {
    let solo: Bool
    @EnvironmentObject var state: AppState
    @GestureState private var pinching = false

    var body: some View {
        let zooming = state.zoomFlight.map { !$0.landed && !$0.isSearch } ?? false
        ZStack {
            if zooming || state.screen == .crate {
                CrateView(solo: solo)
                    .padding(.bottom, solo ? Space.s4 : Space.s5)
                    .modifier(ZoomLayer(layout: .crate, flight: state.zoomFlight, driver: state.zoom))
            }
            if zooming || state.screen == .grid {
                GridView()
                    .modifier(ZoomLayer(layout: .grid, flight: state.zoomFlight, driver: state.zoom))
            }
        }
        // Pinch anywhere on the page. Simultaneous, so scrolling and clicks are untouched.
        .simultaneousGesture(
            MagnifyGesture(minimumScaleDelta: 0.02)
                .updating($pinching) { _, on, _ in on = true }
                .onChanged { state.pinchLibrary($0.magnification) }
                .onEnded { state.endPinch($0.magnification, velocity: $0.velocity) }
        )
        // Resets on a cancelled pinch too, which never reaches `onEnded` (given a moment to run first).
        .onChange(of: pinching) { _, on in
            if !on { Task { @MainActor in state.pinchLost() } }
        }
    }
}

/// Fades a layout's own chrome (the crate's title and buttons, the grid's filter row) in and out
/// with the zoom. The covers themselves are hidden separately: the overlay is drawing them.
struct ZoomLayer: ViewModifier {
    let layout: ZoomFlight.Layout
    let flight: ZoomFlight?
    @ObservedObject var driver: LibraryZoomDriver

    func body(content: Content) -> some View {
        let near = flight.flatMap { $0.landed ? nil : $0.near(layout, driver.t) } ?? 1
        content
            .modifier(ZoomFade(near: near))
            .allowsHitTesting(flight == nil)
            .accessibilityHidden(near < 0.5)
    }
}

/// Opacity for a layout's chrome: gone well before the covers reach it.
private struct ZoomFade: ViewModifier {
    /// 1 = this layout is the one on screen, 0 = the other one is.
    let near: Double
    func body(content: Content) -> some View {
        content.opacity(Self.level(near))
    }
    /// Out over the first stretch of the flight away, in over the last stretch of the flight here
    /// (done a little before the end, whose settle is too slow to fade over).
    static func level(_ near: Double) -> Double { CoverOrbit.smooth((near - 0.65) / 0.3) }
}

/// The grid's controls (filter chips, Sort, Select) slide in from their own side of the window and
/// grow to size as the zoom arrives, and leave the same way.
struct ZoomControls: ViewModifier {
    let edge: HorizontalEdge
    let flight: ZoomFlight?
    @ObservedObject var driver: LibraryZoomDriver

    func body(content: Content) -> some View {
        let near = flight.flatMap { $0.landed ? nil : $0.near(.grid, driver.t) } ?? 1
        let away = 1 - ZoomFade.level(near)
        content
            .scaleEffect(1 - 0.12 * away, anchor: edge == .leading ? .leading : .trailing)
            .offset(x: (edge == .leading ? -18 : 18) * away)
    }
}

/// The Library's zoom button: one button, showing the level it takes you to. Always in the same
/// place (leading, like Photos' zoom control), whichever level you're on.
struct LibraryZoomButton: View {
    @EnvironmentObject var state: AppState

    var body: some View {
        let out = state.zoomedOut
        Button { state.zoomLibrary(toGrid: !out) } label: {
            Image(systemName: out ? "square.stack" : "square.grid.2x2")
                .font(.uiTitle2.weight(.regular))
                .contentTransition(.symbolEffect(.replace))
                .frame(width: HeaderMetrics.height, height: HeaderMetrics.height)
                .modifier(HeaderHoverWash())
        }
        .buttonStyle(.plain)
        .modifier(HeaderGlass(shape: Circle()))
        .help(out ? "Zoom In to the Crate (⌘+)" : "Zoom Out to the Grid (⌘−)")
        .accessibilityLabel(out ? "Zoom in to the Crate" : "Zoom out to the Grid")
        .modifier(LinkCursor())
        .animation(.easeOut(duration: 0.2), value: out)
        // ⌘= is ⌘+ without reaching for Shift (the menu shows ⌘+).
        .background {
            if out && !state.libraryCovered { Button("") { state.zoomLibrary(toGrid: false) }.keyboardShortcut("=", modifiers: .command).hidden() }
        }
    }
}

// MARK: - Overlay

/// Draws a zoom's covers over the page, each projected onto its quad and morphing between ends.
/// Sits under the header and the player bar, so covers pass behind them as the real ones do.
struct LibraryZoomOverlay: View {
    let flight: ZoomFlight
    @ObservedObject var driver: LibraryZoomDriver

    var body: some View {
        GeometryReader { geo in
            let origin = geo.frame(in: .named(CrateCoverSource.space)).origin
            // At a grid the covers clip at the top of its scroll view, like the real cells.
            let top = edge(flight.from, origin) + (edge(flight.to, origin) - edge(flight.from, origin)) * driver.t
            ZStack(alignment: .topLeading) {
                ForEach(flight.covers) { c in
                    ZoomCoverView(cover: c, t: driver.t, origin: origin, crateStart: flight.from == .crate)
                        .zIndex(c.z)
                }
            }
            .frame(width: geo.size.width, height: geo.size.height, alignment: .topLeading)
            .mask(alignment: .top) {
                Rectangle().padding(.top, top).padding(.bottom, -400)
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private func edge(_ layout: ZoomFlight.Layout, _ origin: CGPoint) -> CGFloat {
        switch layout {
        case .crate: -400
        case .grid: max(0, GridCoverSource.shared.viewport.minY - origin.y)
        case .search: max(0, GridCoverSource.search.viewport.minY - origin.y)
        }
    }
}

/// One cover at flight progress `t`, with its grid titles and badges in tow. The titles keep their
/// real size and stay pinned under the cover's bottom-left corner while it shrinks into its cell:
/// they come up as it settles there, and are gone first when it leaves.
private struct ZoomCoverView: View {
    let cover: ZoomCover
    let t: Double
    let origin: CGPoint
    /// The crate is where it started (its sleeve lighting belongs to that end).
    let crateStart: Bool

    var body: some View {
        let u = max(0, min(1, (t - cover.delay) / max(0.001, 1 - cover.delay)))
        let pts = zip(cover.from, cover.to).map { a, b in
            CGPoint(x: a.x + (b.x - a.x) * u - origin.x, y: a.y + (b.y - a.y) * u - origin.y)
        }
        let opacity = cover.leaves
            ? max(cover.fromOpacity, cover.toOpacity) * CoverOrbit.smooth(1 - (cover.toOpacity < cover.fromOpacity ? u : 1 - u) / 0.55)
            : cover.fromOpacity + (cover.toOpacity - cover.fromOpacity) * u
        // The print becomes the crate's sleeve on the way (board, light, the ring its record has worn
        // into it, the playing mark), and is wholly it before it gets there.
        let look = cover.sleeve == nil ? 0 : CoverOrbit.smooth(((crateStart ? 1 - u : u) - 0.25) / 0.6)
        ZStack(alignment: .topLeading) {
            AlbumArt(album: cover.album, corner: 0)
                .frame(width: LibraryZoom.side, height: LibraryZoom.side)
                .overlay {
                    // Badges come up as the cover nears its cell, done a little before it's home
                    // (the end of a critically damped settle is too slow to fade over).
                    badges(cover.fromCell, home: 1 - u)
                    badges(cover.toCell, home: u)
                }
                .clipShape(RoundedRectangle(cornerRadius: cover.fromRadius + (cover.toRadius - cover.fromRadius) * u,
                                            style: .continuous))
                .projectionEffect(CoverOrbit.squareToQuad(pts, side: LibraryZoom.side))
                .opacity(look < 1 ? 1 : 0)
            if let q = cover.sleeve, look > 0 { FlyingSleeve(quad: q, pts: pts).opacity(look) }
            titles(cover.fromCell, home: 1 - u, under: pts)
            titles(cover.toCell, home: u, under: pts)
        }
        .opacity(opacity)
    }

    @ViewBuilder private func badges(_ cell: ZoomCell?, home: Double) -> some View {
        if let cell, !cell.search {
            ZoomBadges(album: cover.album, cell: cell.width).opacity(CoverOrbit.smooth((home - 0.6) / 0.3))
        }
    }

    /// The titles wait until the sleeves have spread a cell apart, or they'd run into each other.
    @ViewBuilder private func titles(_ cell: ZoomCell?, home: Double, under pts: [CGPoint]) -> some View {
        if let cell {
            AlbumCaption(album: cover.album)
                .frame(width: cell.width, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
                .offset(x: pts[3].x, y: max(pts[2].y, pts[3].y) + Space.s3)
                .opacity(CoverOrbit.smooth((home - 0.82) / 0.16))
        }
    }
}

/// A crate sleeve as its deck draws it (the Stack's spine riding along its top edge), laid on `pts`.
struct FlyingSleeve: View {
    let quad: CoverQuad
    let pts: [CGPoint]

    var body: some View {
        ZStack(alignment: .topLeading) {
            if let s = quad.spine {
                let c = quad.corners
                let w = LibraryZoom.width(c), h = w * StackDeck.spineRatio
                let k = LibraryZoom.width(pts) / max(1, w)
                let tl = CGPoint(x: pts[0].x + (s[0].x - c[0].x) * k, y: pts[0].y + (s[0].y - c[0].y) * k)
                let tr = CGPoint(x: pts[1].x + (s[1].x - c[1].x) * k, y: pts[1].y + (s[1].y - c[1].y) * k)
                SleeveSpine(album: quad.album)
                    .frame(width: w, height: h)
                    .projectionEffect(CoverOrbit.rectToQuad([tl, tr, pts[1], pts[0]], width: w, height: h))
            }
            // Flattened first, or its grain and light blend with the copy beneath while it fades.
            quad.sleeve
                .frame(width: quad.sleeveSide, height: quad.sleeveSide)
                .compositingGroup()
                .projectionEffect(CoverOrbit.squareToQuad(pts, side: quad.sleeveSide))
        }
    }
}

/// A grid cover's resting badges (download state, favourite heart, friends who own it), laid out
/// at cell size and scaled to the overlay's render square.
struct ZoomBadges: View {
    let album: Album
    let cell: CGFloat
    @EnvironmentObject var state: AppState

    var body: some View {
        Color.clear
            .overlay(alignment: .topLeading) {
                switch state.downloads[album.id] {
                case .downloading: CoverChip(system: "arrow.down", spinning: true)
                case .done: CoverChip(system: "checkmark")
                case .failed: EmptyView()
                case nil:
                    if album.isDownloaded { CoverChip(system: "checkmark") }
                    else if album.canDownload { CoverChip(system: "arrow.down") }
                }
            }
            .overlay(alignment: .bottomTrailing) { if album.isFavourite { FavouriteBadge() } }
            .overlay(alignment: .bottomLeading) {
                let owners = state.owners(of: album)
                if !owners.isEmpty { OwnersMacaron(owners: owners).padding(Space.s2) }
            }
            .frame(width: cell, height: cell)
            .scaleEffect(LibraryZoom.side / max(1, cell))
            .frame(width: LibraryZoom.side, height: LibraryZoom.side)
    }
}
