#if os(iOS)
import SwiftUI
import UIKit
import UIKit.UIGestureRecognizerSubclass

// Crate and Grid are two zoom levels of one Library tab, like Photos' Days / All Photos (the Mac
// redesign's LibraryZoom). On iPhone a pinch or the toolbar's zoom button moves between them: pinch
// in on the crate to see every cover, spread on the grid to bring the album you were on back to the
// front of the crate. The album you're on stays the album you're on: the grid opens scrolled to the
// crate's front cover, and tapping into the crate from the grid keeps it in front.

/// The cover-carousel looks for the crate (the Mac's Ring and Stack; Coverflow stays Mac-only).
enum CrateStyle: String, CaseIterable, Identifiable {
    case ring, stack
    var id: String { rawValue }
    var label: String {
        switch self {
        case .ring:  "Ring"
        case .stack: "Stack"
        }
    }
    var icon: String {
        switch self {
        case .ring:  "circle.dashed"
        case .stack: "square.stack.3d.down.forward"
        }
    }
}

struct LibraryView: View {
    @EnvironmentObject var state: AppState
    @EnvironmentObject var player: PlayerEngine
    @Environment(\.palette) private var p
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.verticalSizeClass) private var vSize
    /// The album pages' zoom namespace (shared with the tab's navigation destination).
    var coverNS: Namespace.ID
    /// Library search (the old Search tab): its field lives on the grid.
    @Binding var query: String
    @Binding var searching: Bool
    /// Open the search field once a zoom out to the grid lands (the crate's search button).
    @State private var searchAfterZoom = false

    /// The crate ⇄ grid morph in progress (nil = resting on `state.libraryZoom`).
    @State private var flight: ZoomFlight?
    /// Its progress: 0 = the level it left, 1 = the level it's going to. Follows the pinch, then
    /// springs to an end.
    @State private var t: Double = 0
    @GestureState private var pinchLive = false

    var body: some View {
        ZStack {
            // Both levels stay mounted while a morph runs: the one it's going to is laid out
            // underneath (so its covers' places are known) and fades in as the covers land.
            if state.libraryZoom == .crate || flight != nil {
                LibraryWheel(coverNS: coverNS)
                    .opacity(layerOpacity(.crate))
                    .allowsHitTesting(flight == nil && state.libraryZoom == .crate)
                    .transition(.opacity)
            }
            if state.libraryZoom == .grid || flight != nil {
                LibraryGrid(coverNS: coverNS, query: $query, searching: $searching)
                    .opacity(layerOpacity(.grid))
                    .allowsHitTesting(flight == nil && state.libraryZoom == .grid)
                    .transition(.opacity)
            }
        }
        .overlay { flightLayer }
        .contentShape(Rectangle())
        .onGeometryChange(for: CGSize.self) { $0.size } action: {
            ZoomGeometry.shared.bounds = CGRect(origin: .zero, size: $0)
        }
        .coordinateSpace(.named(ZoomGeometry.space))
        .simultaneousGesture(pinchGesture)
        // A cancelled pinch never calls onEnded: settle the morph from wherever it got to.
        .onChange(of: pinchLive) { _, live in
            guard !live else { return }
            LibraryTouch.pinchEnded()
            if let f = flight, !f.settling { finish(commit: t > 0.33) }
        }
        // Watches for a second finger, so a pinch never ends as a cover tap (LibraryTouch).
        .gesture(MultiTouchWatcher())
        .toolbar {
            if !state.albums.isEmpty {
                ToolbarItemGroup(placement: .topBarLeading) {
                    zoomButton
                    sortMenu
                }
                // The grid reveals its search field by pulling down; the crate (no scroll to pull)
                // has this button, which zooms out to the grid with the field open.
                if state.libraryZoom == .crate {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button { openSearch() } label: { Image(systemName: "magnifyingglass") }
                            .accessibilityLabel("Search your library")
                    }
                }
            }
        }
    }

    // MARK: Zoom

    private func layerOpacity(_ level: AppState.LibraryZoom) -> Double {
        guard let f = flight, f.ready else { return level == state.libraryZoom ? 1 : 0 }
        // The covers fly in the overlay; each level's titles and chrome only show near its end.
        let near = level == f.to ? t : 1 - t
        return min(1, max(0, (near - 0.7) / 0.3))
    }

    @ViewBuilder private var flightLayer: some View {
        if let f = flight, f.ready {
            ZStack(alignment: .topLeading) {
                ForEach(f.covers) { c in
                    FlyingCoverArt(cover: c)
                        .modifier(FlyFrame(from: c.from, to: c.to, t: t))
                        .zIndex(c.z)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .clipped()
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
    }

    private var pinchGesture: some Gesture {
        MagnifyGesture(minimumScaleDelta: 0.02)
            .updating($pinchLive) { _, live, _ in live = true }
            .onChanged { v in
                LibraryTouch.pinchMoved()
                guard !reduceMotion, !isFiltering else { return }
                let m = v.magnification
                if flight == nil {
                    // Only the way that goes somewhere starts a morph: pinch in on the crate,
                    // spread on the grid.
                    let toGrid = state.libraryZoom == .crate
                    guard toGrid ? m < 0.97 : m > 1.03 else { return }
                    begin(toGrid: toGrid, at: v.startLocation)
                }
                guard let f = flight, !f.settling else { return }
                let raw = f.to == .grid ? (1 - m) / 0.5 : (m - 1) / 0.9
                t = min(1, max(0, raw))
            }
            .onEnded { v in
                LibraryTouch.pinchEnded()
                let m = v.magnification
                if isFiltering { return }
                if reduceMotion {
                    if m < 0.82, state.libraryZoom == .crate { setZoom(.grid) }
                    else if m > 1.2, state.libraryZoom == .grid { setZoom(.crate) }
                    return
                }
                guard let f = flight, !f.settling else { return }
                // Past a third of the way, or flicked the right way, it goes; else it springs back.
                let flick = f.to == .grid ? v.velocity < -0.6 : v.velocity > 0.6
                finish(commit: t > 0.33 || flick)
            }
    }

    /// Mount the level it's going to, then (once its covers have places) build the morph.
    private func begin(toGrid: Bool, at location: CGPoint?) {
        let albums = state.visibleAlbums
        guard !albums.isEmpty else { return }
        let focus: UUID
        if toGrid {
            focus = state.current.id
            LibraryGrid.pendingFocus = focus
            ZoomGeometry.shared.gridCells = [:]   // the grid mounts fresh and reports again
        } else {
            ZoomGeometry.shared.ring = nil          // likewise the crate
            ZoomGeometry.shared.stack = nil
            // Spread on a cover and that one comes to the front of the crate.
            let cells = ZoomGeometry.shared.visibleGridCovers()
            let hit = location.flatMap { loc in
                cells.first { $0.value.insetBy(dx: -8, dy: -8).contains(loc) }?.key
                    ?? cells.min { dist($0.value, loc) < dist($1.value, loc) }?.key
            }
            focus = hit ?? state.current.id
            if let i = albums.firstIndex(where: { $0.id == focus }) {
                state.front = i
                LibraryWheel.pendingFront = i
            }
        }
        flight = ZoomFlight(from: toGrid ? .crate : .grid, to: toGrid ? .grid : .crate, focus: focus)
        t = 0
        let id = flight!.id
        Task { @MainActor in
            // Give the incoming level a few frames to lay out (and the grid to scroll to the focus).
            for _ in 0..<14 {
                try? await Task.sleep(for: .milliseconds(16))
                if ZoomGeometry.shared.hasPlaces(for: toGrid ? .grid : .crate, focus: focus) { break }
            }
            try? await Task.sleep(for: .milliseconds(16))
            guard flight?.id == id else { return }
            let covers = await buildCovers(focus: focus, toGrid: toGrid)
            guard var f = flight, f.id == id else { return }
            f.covers = covers
            f.ready = true
            flight = f
            if let commit = f.pendingEnd { finish(commit: commit) }
        }
    }

    private func dist(_ r: CGRect, _ p: CGPoint) -> CGFloat { hypot(r.midX - p.x, r.midY - p.y) }

    private func finish(commit: Bool) {
        guard var f = flight else { return }
        guard f.ready else { f.pendingEnd = commit; flight = f; return }
        f.settling = true
        flight = f
        if commit { Haptics.selection() }
        let id = f.id
        withAnimation(.spring(response: 0.42, dampingFraction: 0.9)) {
            t = commit ? 1 : 0
        } completion: {
            guard flight?.id == id else { return }
            var tx = Transaction()
            tx.disablesAnimations = true
            withTransaction(tx) {
                if commit { state.libraryZoom = f.to == .grid ? .grid : .crate }
                flight = nil
                t = 0
            }
            if searchAfterZoom {
                searchAfterZoom = false
                if commit && f.to == .grid { activateSearchSoon() }
            }
        }
    }

    /// Search results are showing (the grid is filtered): no zooming under them.
    private var isFiltering: Bool { !query.trimmingCharacters(in: .whitespaces).isEmpty }

    private func openSearch() {
        if state.libraryZoom == .grid { searching = true; return }
        searchAfterZoom = true
        setZoom(.grid)
        if reduceMotion { searchAfterZoom = false; activateSearchSoon() }
    }

    /// The grid's `.searchable` has to be on screen before it can be activated.
    private func activateSearchSoon() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { searching = true }
    }

    private func setZoom(_ level: AppState.LibraryZoom) {
        guard level != state.libraryZoom, flight == nil else { return }
        // Back to the crate: the search (which lives on the grid) is done.
        if level == .crate { searching = false; query = "" }
        if reduceMotion {
            if level == .grid { LibraryGrid.pendingFocus = state.current.id }
            Haptics.selection()
            withAnimation(.easeInOut(duration: 0.2)) { state.libraryZoom = level }
            return
        }
        begin(toGrid: level == .grid, at: nil)
        finish(commit: true)
    }

    /// Every cover on screen at either end, with where it is in the crate and in the grid. A cover
    /// with no place at one end comes from (or goes to) where it would be if the whole grid were
    /// scaled about the focus cover, fading — so the grid opens out of the crate's front sleeve.
    private func buildCovers(focus: UUID, toGrid: Bool) async -> [FlyCover] {
        let g = ZoomGeometry.shared
        let albums = state.visibleAlbums
        let byID = Dictionary(albums.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let landscape = vSize == .compact && g.bounds.width > g.bounds.height
        let crate = g.crateRests(albums: albums, front: state.front, style: landscape ? nil : state.crateStyle)
        let grid = g.visibleGridCovers()

        var k: CGFloat = 1.3
        var gc = CGPoint(x: g.bounds.midX, y: g.bounds.midY), cc = gc
        if let gr = grid[focus], let cr = crate[focus]?.rect, gr.width > 0 {
            k = cr.width / gr.width
            gc = CGPoint(x: gr.midX, y: gr.midY)
            cc = CGPoint(x: cr.midX, y: cr.midY)
        }
        func gridToCrate(_ r: CGRect) -> CGRect {
            CGRect(x: cc.x + (r.minX - gc.x) * k, y: cc.y + (r.minY - gc.y) * k, width: r.width * k, height: r.height * k)
        }
        func crateToGrid(_ r: CGRect) -> CGRect {
            CGRect(x: gc.x + (r.minX - cc.x) / k, y: gc.y + (r.minY - cc.y) / k, width: r.width / k, height: r.height / k)
        }

        var out: [FlyCover] = []
        for id in Set(crate.keys).union(grid.keys) {
            guard let album = byID[id] else { continue }
            let c = crate[id], gr = grid[id]
            guard let crateRect = c?.rect ?? gr.map(gridToCrate),
                  let gridRect = gr ?? c.map({ crateToGrid($0.rect) }) else { continue }
            let crateEnd = FlyCover.End(rect: crateRect, opacity: c?.opacity ?? 0,
                                        radius: c?.radius ?? 14 * k)
            let gridEnd = FlyCover.End(rect: gridRect, opacity: gr == nil ? 0 : 1, radius: CoverGrid.corner)
            out.append(FlyCover(album: album, from: toGrid ? crateEnd : gridEnd, to: toGrid ? gridEnd : crateEnd,
                                z: c?.z ?? -50))
        }
        // The artwork is decoded already (both levels just showed it): fetch it up front so no
        // flying cover flashes its placeholder colour on the first frame.
        await withTaskGroup(of: (Int, PlatformImage?).self) { group in
            for (i, c) in out.enumerated() {
                let a = c.album
                group.addTask {
                    if let d = a.artworkData { return (i, await ArtworkCache.embedded(id: a.id, data: d)) }
                    if let u = a.artworkURL { return (i, await ArtworkCache.remote(u)) }
                    return (i, nil)
                }
            }
            for await (i, img) in group { out[i].image = img }
        }
        return out
    }

    private var zoomButton: some View {
        let out = state.libraryZoom == .grid
        return Button { setZoom(out ? .crate : .grid) } label: {
            Image(systemName: out ? "square.stack" : "square.grid.2x2")
                .contentTransition(.symbolEffect(.replace))
        }
        .accessibilityLabel(out ? "Show crate" : "Show all covers")
        .accessibilityHint("Pinch to switch, too")
    }

    /// One clearly labelled Sort menu with the standard sort symbol (it used to show sliders on
    /// the crate, which read as Settings). The crate's style sits under it in its own section.
    private var sortMenu: some View {
        Menu {
            Section("Sort By") {
                Picker("Sort By", selection: $state.sort) {
                    ForEach(AppState.Sort.allCases, id: \.self) { s in Label(s.label, systemImage: s.icon).tag(s) }
                }
                .pickerStyle(.inline)
            }
            if state.libraryZoom == .crate {
                Section("Crate Style") {
                    Picker("Crate Style", selection: $state.crateStyle) {
                        ForEach(CrateStyle.allCases) { s in Label(s.label, systemImage: s.icon).tag(s) }
                    }
                    .pickerStyle(.inline)
                }
            }
        } label: {
            Label("Sort", systemImage: "arrow.up.arrow.down")
        }
        .accessibilityLabel("Sort")
    }
}

// MARK: - Crate ⇄ grid morph

/// Where each level's covers are, in the Library's own coordinate space. Written by the levels
/// as they lay out (a plain object, so it never re-renders anything); read once when a morph
/// starts. Grid cells record their cover in the grid's *content* space, which doesn't move while
/// scrolling, so a scroll costs one callback (the content's frame), not one per cell.
@MainActor
final class ZoomGeometry {
    static let shared = ZoomGeometry()
    static let space = "cabin.libraryZoom"
    static let gridSpace = "cabin.gridContent"

    /// The Library's bounds (its coordinate space).
    var bounds: CGRect = .zero
    /// Grid: per album, its cover's frame in grid-content space.
    var gridCells: [UUID: CGRect] = [:]
    var gridContent: CGRect = .zero
    var gridViewport: CGRect = .zero
    /// The Ring's wheel area, or the Stack's deck (and its width share).
    var ring: CGRect?
    var stack: (frame: CGRect, share: CGFloat)?

    func visibleGridCovers() -> [UUID: CGRect] {
        var out: [UUID: CGRect] = [:]
        let o = gridContent.origin
        for (id, r) in gridCells {
            let s = r.offsetBy(dx: o.x, dy: o.y)
            if s.intersects(gridViewport) { out[id] = s }
        }
        return out
    }

    func hasPlaces(for level: AppState.LibraryZoom, focus: UUID) -> Bool {
        switch level {
        case .grid: return visibleGridCovers()[focus] != nil
        case .crate: return (ring.map { $0.width > 0 } ?? false) || (stack.map { $0.frame.width > 0 } ?? false)
        }
    }

    /// The crate's covers at rest with `front` in front: frame, fade, corner and stacking.
    /// `style` nil = the landscape shelf, which has no places to morph from.
    func crateRests(albums: [Album], front: Int, style: CrateStyle?) -> [UUID: (rect: CGRect, opacity: Double, radius: CGFloat, z: Double)] {
        let n = albums.count
        guard n > 0 else { return [:] }
        var out: [UUID: (rect: CGRect, opacity: Double, radius: CGFloat, z: Double)] = [:]
        if style == .ring, let ring, ring.width > 0 {
            for r in LibraryWheel.restCovers(in: ring, front: front, count: n) {
                out[albums[r.index].id] = (r.rect, r.opacity, r.radius, r.z)
            }
        } else if style == .stack, let stack, stack.frame.width > 0 {
            let faces = StackDeck.restingFaces(in: stack.frame.size, share: stack.share)
            for (rel, f) in faces.enumerated() where rel < n {
                let i = ((front + rel) % n + n) % n
                guard out[albums[i].id] == nil else { continue }
                out[albums[i].id] = (f.offsetBy(dx: stack.frame.minX, dy: stack.frame.minY),
                                     rel == 0 ? 1 : max(0.35, 1 - Double(rel) * 0.15), 10, -Double(rel))
            }
        }
        return out
    }
}

struct ZoomFlight {
    let id = UUID()
    let from: AppState.LibraryZoom
    let to: AppState.LibraryZoom
    let focus: UUID
    var covers: [FlyCover] = []
    var ready = false
    var settling = false
    /// The gesture (or the button) ended before the covers were ready: how to finish then.
    var pendingEnd: Bool?
}

struct FlyCover: Identifiable {
    nonisolated struct End: Sendable { var rect: CGRect; var opacity: Double; var radius: CGFloat }
    var id: UUID { album.id }
    let album: Album
    let from: End
    let to: End
    let z: Double
    var image: PlatformImage?
}

private struct FlyingCoverArt: View {
    let cover: FlyCover
    var body: some View {
        Rectangle().fill(cover.album.cover)
            .overlay {
                if let img = cover.image { Image(platformImage: img).resizable().scaledToFill() }
            }
    }
}

/// A flying cover's frame, corner and fade at progress `t` (animatable, so a spring on `t` moves
/// every cover along its own path).
private struct FlyFrame: ViewModifier, Animatable {
    let from: FlyCover.End
    let to: FlyCover.End
    var t: Double
    nonisolated var animatableData: Double {
        get { t }
        set { t = newValue }
    }

    func body(content: Content) -> some View {
        let a = from, b = to
        let u = CGFloat(t)
        let r = CGRect(x: a.rect.minX + (b.rect.minX - a.rect.minX) * u,
                       y: a.rect.minY + (b.rect.minY - a.rect.minY) * u,
                       width: a.rect.width + (b.rect.width - a.rect.width) * u,
                       height: a.rect.height + (b.rect.height - a.rect.height) * u)
        let radius = a.radius + (b.radius - a.radius) * u
        content
            .frame(width: max(1, r.width), height: max(1, r.height))
            .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
            .opacity(a.opacity + (b.opacity - a.opacity) * t)
            .position(x: r.midX, y: r.midY)
    }
}

/// Lets a pinch win over taps: covers check `allowsTap` before opening, so a two-finger gesture
/// (or the moment right after one) never opens an album by accident.
@MainActor
enum LibraryTouch {
    /// A second finger landed during the current touch sequence.
    static var sawMultiTouch = false
    /// When the pinch last moved. Time-based rather than a flag, so a cancelled gesture (which
    /// never calls onEnded) can't leave taps blocked.
    static var lastPinch = Date.distantPast
    static var quietUntil = Date.distantPast

    /// A pinch/spread is under way.
    static var pinching: Bool { Date().timeIntervalSince(lastPinch) < 0.3 }
    static var allowsTap: Bool {
        !sawMultiTouch && Date() >= quietUntil && Date().timeIntervalSince(lastPinch) > 0.45
    }

    static func pinchMoved() { lastPinch = Date() }
    static func pinchEnded() {
        lastPinch = .distantPast
        quietUntil = Date().addingTimeInterval(0.45)
    }
}

/// Never recognises; only counts fingers, so `LibraryTouch` knows when a touch sequence went
/// multi-touch (before the pinch itself is recognised, and even if it never is).
struct MultiTouchWatcher: UIGestureRecognizerRepresentable {
    func makeUIGestureRecognizer(context: Context) -> Watcher {
        let r = Watcher()
        r.cancelsTouchesInView = false
        r.delaysTouchesBegan = false
        r.delaysTouchesEnded = false
        r.delegate = context.coordinator
        return r
    }

    func makeCoordinator(converter: CoordinateSpaceConverter) -> Coordinator { Coordinator() }

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        func gestureRecognizer(_ g: UIGestureRecognizer,
                               shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { true }
    }

    final class Watcher: UIGestureRecognizer {
        private var down = Set<UITouch>()

        override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
            down.formUnion(touches)
            if down.count >= 2 { LibraryTouch.sawMultiTouch = true }
        }
        override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) {
            down.subtract(touches); endIfDone()
        }
        override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) {
            down.subtract(touches); endIfDone()
        }
        override func reset() {
            down.removeAll()
            // Failed or cancelled mid-sequence (a scroll took over): never leave taps blocked.
            if LibraryTouch.sawMultiTouch {
                LibraryTouch.sawMultiTouch = false
                LibraryTouch.quietUntil = Date().addingTimeInterval(0.45)
            }
        }

        private func endIfDone() {
            guard down.isEmpty else { return }
            if LibraryTouch.sawMultiTouch {
                LibraryTouch.sawMultiTouch = false
                LibraryTouch.quietUntil = Date().addingTimeInterval(0.45)
            }
            state = .failed
        }
    }
}

// MARK: - Now-playing mark + primary action (shared by the crate styles and the grid)

extension PlayerEngine {
    /// The library album the current track belongs to. Playlist, set and radio queues mix albums,
    /// so the track's own album wins; nil when nothing's loaded.
    func playingAlbumID(fallback: UUID?) -> UUID? {
        guard let t = current else { return nil }
        return t.albumID ?? fallback
    }
}

/// A small light under the playing cover, like a running app's dot in the Dock (the Mac's mark):
/// the artwork itself is left untouched. It rides the cover's own transform.
struct PlayingCoverMark: ViewModifier {
    var active: Bool
    var side: CGFloat
    @Environment(\.palette) private var p

    func body(content: Content) -> some View {
        let dot = max(6, side * 0.02)
        content
            .overlay(alignment: .bottom) {
                if active {
                    Circle().fill(p.text.opacity(0.9))
                        .frame(width: dot, height: dot)
                        // A soft halo reads as a light in dark mode; in light mode the dot is dark ink.
                        .shadow(color: p.scheme == .dark ? .white.opacity(0.6) : .clear, radius: 5)
                        .offset(y: max(12, side * 0.06))
                        .transition(.opacity)
                        .accessibilityHidden(true)
                }
            }
            .animation(.easeInOut(duration: 0.25), value: active)
    }
}

/// The crate's Play button: Pause / Play (resume) when its album is the one in the player, a
/// spinner while that album is being fetched or buffered, else Play.
struct CratePlayButton: View {
    let album: Album
    var compact = false
    @EnvironmentObject var state: AppState
    @EnvironmentObject var player: PlayerEngine
    @Environment(\.palette) private var p

    var body: some View {
        let playingID = player.playingAlbumID(fallback: state.nowPlayingAlbumID)
        let isCurrent = playingID == album.id && player.loadingAlbumID == nil
        let loading = player.isLoading && (playingID == album.id || player.loadingAlbumID == album.id)
        let pausing = isCurrent && player.isPlaying
        Button {
            if isCurrent { player.toggle() } else { state.play(album, on: player) }
        } label: {
            HStack(spacing: Space.s2) {
                if loading {
                    ProgressView().controlSize(.small).tint(p.accentInk)
                } else {
                    Image(systemName: pausing ? "pause.fill" : "play.fill")
                        .font(.system(size: compact ? 12 : 13, weight: .bold))
                        .contentTransition(.symbolEffect(.replace))
                }
                Text(loading ? "Loading…" : pausing ? "Pause" : "Play")
                    .font(.system(size: compact ? 14 : 15, weight: .bold))
                    .contentTransition(.interpolate)
            }
            .foregroundStyle(p.accentInk)
            .padding(.vertical, compact ? 9 : 11).padding(.horizontal, compact ? Space.s5 : Space.s6)
            .frame(minWidth: compact ? 96 : 110)
            .background(Capsule().fill(p.accent))
            .fixedSize()
        }
        .buttonStyle(.soft(press: Press.medium))
        .opacity(album.isPlayable ? 1 : 0.4)
        .disabled(!album.isPlayable)
        .animation(Motion.press, value: pausing)
        .animation(Motion.press, value: loading)
        .accessibilityLabel(loading ? "Loading" : pausing ? "Pause" : "Play \(album.title)")
    }
}
#endif
