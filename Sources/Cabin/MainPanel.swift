import SwiftUI
import AppKit
import CabinCore

struct MainPanel: View {
    /// Re-render on live window resizes (this view reads the raw size) — see AppState.window.
    @EnvironmentObject private var windowMetrics: WindowMetrics
    @EnvironmentObject var state: AppState
    @EnvironmentObject var ipod: IPodWatcher
    @Environment(\.palette) private var p

    // Narrow window: drop the whole top bar and let the Crate show a single big focused cover with
    // slivers of its neighbours — just covers + a minimal player bar. Uses the real NSWindow width
    // (state.windowWidth), not a GeometryReader — see WindowAccessor.
    private var solo: Bool { state.screen == .crate && state.windowWidth < 520 }
    // Too narrow for the full header (centred tabs + trailing cluster overlap): swap to a compact
    // header — a screen-picker menu + Search + a "•••" overflow — so nothing collides or clips.
    private var compactHeader: Bool { !solo && state.windowWidth < 620 }

    private var detailOpen: Bool {
        state.anyDetailOpen
    }
    private var firstRun: Bool { !state.isConnected && state.albums.isEmpty }

    @EnvironmentObject var player: PlayerEngine

    var body: some View {
        let covered = state.anyDetailOpen && !state.searchOpen
        let flying = state.albumFlight != nil
        ZStack {
            VStack(spacing: 0) {
                // Music-style header in the page, just below the title bar: the draggable glass tab
                // switch centred, the library buttons + Search on the right, at 44pt.
                if !solo && state.hasLibraryHeader(player) {
                    headerBar
                        .padding(.horizontal, Space.s5)
                        .padding(.top, Space.s1)
                        .allowsHitTesting(!covered)
                        .disabled(covered && !flying)   // out of keyboard reach too, once it's gone
                        .accessibilityHidden(covered)
                        .zIndex(1)
                }
                pages
            }
            // Hidden while a detail page is up, so that can be transparent and let RootView's ambient
            // show through instead of covering it in black.
            .modifier(LibraryUnderPage(covered: covered, flight: state.albumFlight, driver: state.albumDriver))
            .zIndex(state.searchOpen ? 1 : 0)   // search opens over a page, too

            details

            // The cover on its way between the Library and its album page.
            if let flight = state.albumFlight {
                AlbumFlightOverlay(flight: flight, driver: state.albumDriver)
                    .id(flight.id)
                    .transition(.identity)
                    .zIndex(2)
            }
        }
        // Every way of opening/closing a page (grid, crate, palette, search, map, Back…) animates
        // the same way, scoped to the pages — one critically damped settle, no bounce. (Not while a
        // cover flies: the flight does the animating.)
        .animation(flying ? nil : pageAnimation, value: state.detail)
        .onChange(of: state.fullScreenOverlay(player), initial: true) { _, on in state.libraryBuried = on }
    }

    /// The detail stack, bottom → top (see Navigation.swift). Every page stays alive so Back returns
    /// to the same scroll position; only the top one is visible, clickable, and allowed to put
    /// toolbar items / shortcuts in play.
    private var details: some View {
        ZStack {
            let entries = state.shownDetails
            ForEach(Array(entries.enumerated()), id: \.element.id) { i, entry in
                let isTop = i == entries.count - 1
                detailPage(entry.page)
                    .environment(\.isTopDetail, isTop && state.anyDetailOpen)
                    .opacity(isTop ? 1 : 0)
                    .allowsHitTesting(isTop && state.anyDetailOpen)
                    .accessibilityHidden(!isTop || !state.anyDetailOpen)
                    .zIndex(Double(i))
                    // (Only a fade: scaled, the page loses its run up under the title bar, and drops
                    // and jumps back by that strip. Under a flight nothing animates it at all.)
                    .transition(.opacity)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .clipShape(OpenTopRect())
    }

    /// Tabs truly centred when there's room (a hidden copy of the right-hand cluster balances the
    /// row); otherwise they slide left of the cluster instead of running into it.
    private var headerBar: some View {
        // Tabs always dead-centre and the button cluster pinned right — neither moves when you
        // switch tabs (screen-specific controls live in the pages themselves).
        ScreenSwitch()
            .frame(maxWidth: .infinity)
            .overlay(alignment: .leading) {
                // The Library's zoom: Crate ⇄ Grid.
                if state.inLibrary && !state.searchOpen && !state.visibleAlbums.isEmpty {
                    LibraryZoomButton().transition(.opacity.animation(.easeOut(duration: 0.15)))
                }
            }
            .overlay(alignment: .trailing) { HeaderTrailing() }
            .frame(height: HeaderMetrics.height)
    }

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private var pageAnimation: Animation { reduceMotion ? .easeOut(duration: 0.15) : Motion.fluid }
    /// The view for one detail page. Albums are keyed by id so stepping ˄ ˅ rebuilds the page (and
    /// its toolbar items) as a crossfade.
    @ViewBuilder private func detailPage(_ page: DetailPage) -> some View {
        switch page {
        case .album(let id):
            if let album = state.album(id: id) { AlbumDetailView(album: album).id(album.id) }
        case .artist(let name):
            ArtistView(name: name)
        case .external(let x):
            ExternalAlbumDetailView(album: x.album, note: x.note)
        case .credit(let key):
            CreditProfileView(key: key).id(key)
        case .receivedRecap(let id):
            ReceivedRecapView(id: id).id(id)
        }
    }

    /// A search result's cover is flying to its album page (or back out of it, caught mid-flight).
    private var leavingSearch: Bool { state.albumFlight?.source == .search }
    private var hiddenBySearch: Bool { (state.searchOpen && !state.searchFlying) || leavingSearch }

    private var pages: some View {
        ZStack {
                // Hidden while search is up, so that can be transparent and let RootView's ambient
                // show through instead of covering it in black (detail pages: see `body`).
                // Kept mounted (not removed) so Back returns to the same scroll position without
                // rebuilding the grid and re-running its tasks.
                    Group {
                        if state.screen == .settings {
                            SettingsView().environmentObject(state.bpmProgress)
                        } else if state.screen == .recap {
                            RecapView()
                        } else {
                            VStack(spacing: Space.s5) {
                                // First run (not connected, empty library): drop the tabs + toolbar so
                                // the welcome stands alone — nothing to browse or search yet.
                                content(solo: solo)
                            }
                            // Flat layout: pull the header up to reclaim the old card's top margin,
                            // keeping just enough clearance for the window's traffic-light buttons.
                            // Pages over the Playlists hub are full-bleed like album pages (no tab header).
                            .padding(.horizontal, state.playlistPageOpen ? 0 : (solo || compactHeader) ? Space.s4 : Space.s7)
                            .padding(.top, state.playlistPageOpen ? 0 : solo ? Space.s4 : Space.s5)
                            // Scrolling screens run to the player bar so their content scrolls up
                            // behind it; a bottom margin here clipped the covers short of the bar.
                            .padding(.bottom, scrollsToBar ? 0 : solo ? Space.s4 : Space.s5)
                        }
                    }
                    // (Covers flying to or from search fade it themselves, with the flight.)
                    .opacity(hiddenBySearch ? 0 : 1)
                    .allowsHitTesting(!state.libraryCovered)
                    .accessibilityHidden(state.libraryCovered)

                // (Kept while a cover flies out of it to an album page: the flight fades it.)
                if state.searchOpen || state.searchFlying || leavingSearch {
                    SearchOverlay()
                        .allowsHitTesting(state.searchOpen)
                        .transition(state.zoomFlight?.isSearch == true || leavingSearch ? .identity : .opacity)
                }

                // The covers in flight between the Crate, the Grid and search: over both pages, so the
                // real covers (and their shadows) fade up beneath the ones that just landed.
                if let flight = state.zoomFlight {
                    LibraryZoomOverlay(flight: flight, driver: state.zoom)
                        .id(flight.id)
                        .transition(.asymmetric(insertion: .identity, removal: .opacity))
                }
            }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        // (Not while covers fly to or from search: the flight does the animating, and the covers it
        // takes over have to vanish beneath it at once.)
        .animation(state.searchFlying || leavingSearch ? nil : pageAnimation, value: state.searchOpen)
        // Clip at the panel's bottom so nothing (e.g. the crate's filter list in a short window)
        // bleeds down over the transparent player bar below — but not the top, so detail pages can
        // run up under the (bar-less) title bar.
        .clipShape(OpenTopRect())
    }

    // MARK: Header (replaces the sidebar)

    /// Narrow header: a screen-picker menu on the left, Search + a "•••" overflow on the right.
    private var compactHeaderBar: some View {
        HStack(spacing: Space.s3) {
            ScreenPickerButton()
            Spacer(minLength: Space.s2)
            if !state.isConnected {
                Button { state.connect() } label: {
                    Text("Connect").font(.uiCallout.weight(.bold))
                }
                .modifier(GlassButton(prominent: true)).controlSize(.large)
            }
            IconButton(system: "magnifyingglass", label: "Search", tip: "Search") {
                state.openSearch()
            }
            HeaderOverflowButton()
        }
        .animation(.spring(response: 0.5, dampingFraction: 0.62), value: ipod.device != nil)
    }


    /// Library screens that are one tall scroll view (no fixed bottom chrome of their own).
    private var scrollsToBar: Bool {
        switch state.screen {
        // (The Crate pads itself, so it keeps its place while both layouts are up mid-zoom.)
        case .crate, .grid, .wishlist, .playlists: true
        default: false
        }
    }

    @ViewBuilder
    private func content(solo: Bool) -> some View {
        switch state.screen {
        case .crate, .grid: LibraryPages(solo: solo)
        case .playlists: PlaylistsView()
        case .wishlist:  WishlistView()
        case .ipod:      IPodView()
        case .recap, .settings: EmptyView()
        }
    }
}

/// The grid's sort control: a circular icon button that opens the app-styled menu
/// with the ordering options (Added / Artist / Title / Year), a checkmark on the active one.
/// The Crate's filters (all / new / favourites / …) as a native title-bar filter button, used in a
/// small window, where the Crate shows only the cover pile. The icon fills while a filter is on.
struct CrateFilterMenu: View {
    @EnvironmentObject var state: AppState

    var body: some View {
        let rows = FilterList.visibleRows(state)
        Menu {
            Picker("Show", selection: Binding(get: { state.filter },
                                              set: { f in state.filter = f })) {
                ForEach(rows, id: \.0) { f, label in
                    Text("\(label.capitalized)  \(state.count(for: f))").tag(f)
                }
            }
            .pickerStyle(.inline)
            .labelsHidden()
        } label: {
            HeaderIcon(system: state.filter == .all
                       ? "line.3.horizontal.decrease.circle" : "line.3.horizontal.decrease.circle.fill",
                       on: state.filter != .all)
        }
        .menuStyle(.button).buttonStyle(.plain)
        .menuIndicator(.hidden)
        .help(state.filter == .all ? "Filter" : "Showing \(rows.first { $0.0 == state.filter }?.1 ?? "")")
        .modifier(LinkCursor())
    }
}

struct SortMenuButton: View {
    @EnvironmentObject var state: AppState
    @State private var frame: CGRect = .zero

    var body: some View {
        IconButton(system: "arrow.up.arrow.down", label: "Sort", tip: "Sort") { open() }
            .background(
                GeometryReader { g in
                    Color.clear
                        .onAppear { frame = g.frame(in: .global) }
                        .onChange(of: g.frame(in: .global)) { _, f in frame = f }
                }
            )
    }

    private func open() {
        let items = AppState.Sort.allCases.map { s in
            AppMenuItem(title: s.label, systemImage: state.sort == s ? "checkmark" : s.icon) {
                state.sort = s
            }
        }
        state.showMenu(items, at: CGPoint(x: frame.minX, y: frame.maxY + 6))
    }
}

/// Compact-header screen switcher: a labelled popup ("Grid ▾") that opens the view list, used in
/// place of the full segmented bar when the window is too narrow for it.
private struct ScreenPickerButton: View {
    @EnvironmentObject var state: AppState
    @EnvironmentObject var ipod: IPodWatcher
    @Environment(\.palette) private var p
    @State private var frame: CGRect = .zero

    private var currentLabel: String {
        switch state.screen {
        case .crate: return "Crate"; case .grid: return "Grid"
        case .playlists: return "Playlists"; case .wishlist: return "Wishlist"
        case .ipod: return "iPod"; default: return "Library"
        }
    }

    var body: some View {
        Button { open() } label: {
            HStack(spacing: 5) {
                Text(currentLabel).font(.uiBody.weight(.bold)).lineLimit(1)
                Image(systemName: "chevron.down").font(.uiCaption.weight(.bold)).foregroundStyle(p.muted)
            }
        }
        .modifier(GlassButton()).controlSize(.large)
        .accessibilityLabel("Switch view, \(currentLabel)")
        .background(GeometryReader { g in
            Color.clear.onAppear { frame = g.frame(in: .global) }
                .onChange(of: g.frame(in: .global)) { _, f in frame = f }
        })
    }

    private func open() {
        var opts: [(String, String, AppState.Screen)] = [
            ("Crate", "square.stack", .crate), ("Grid", "square.grid.2x2", .grid),
            ("Playlists", "music.note.list", .playlists), ("Wishlist", "heart", .wishlist)
        ]
        if ipod.device != nil { opts.append(("iPod", "ipod", .ipod)) }
        let items = opts.map { o in
            AppMenuItem(title: o.0, systemImage: state.screen == o.2 ? "checkmark" : o.1) {
                state.screen = o.2
            }
        }
        state.showMenu(items, at: CGPoint(x: frame.minX, y: frame.maxY + 6))
    }
}

/// Compact-header overflow ("•••"): the secondary actions (sort, select, add music, sync/connect,
/// friends, settings) that don't fit as their own buttons on a narrow window.
private struct HeaderOverflowButton: View {
    @EnvironmentObject var state: AppState
    @State private var frame: CGRect = .zero

    var body: some View {
        IconButton(system: "ellipsis", label: "More", tip: "More") { open() }
            .background(GeometryReader { g in
                Color.clear.onAppear { frame = g.frame(in: .global) }
                    .onChange(of: g.frame(in: .global)) { _, f in frame = f }
            })
    }

    private func open() {
        var items: [AppMenuItem] = []
        if state.screen == .grid {
            var sort = AppMenuItem(title: "Sort", systemImage: "arrow.up.arrow.down") {}
            sort.submenu = AppState.Sort.allCases.map { s in
                AppMenuItem(title: s.label, systemImage: state.sort == s ? "checkmark" : s.icon) {
                    state.sort = s
                }
            }
            items.append(sort)
            items.append(AppMenuItem(title: state.selecting ? "Done Selecting" : "Select Albums",
                                     systemImage: "checkmark.circle") { state.enterSelection(!state.selecting) })
            items.append(.divider())
        }
        items.append(AppMenuItem(title: "Import Files or Folder…", systemImage: "folder") { state.pickAndImport() })
        items.append(AppMenuItem(title: "Import From Apple Music…", systemImage: "music.note") { state.importFromAppleMusic() })
        if state.isConnected {
            items.append(AppMenuItem(title: state.sync == .syncing ? "Syncing Bandcamp…" : "Sync Bandcamp",
                                     systemImage: "arrow.triangle.2.circlepath") {
                Task { await state.syncBandcamp(announce: true) }
            })
        } else {
            items.append(AppMenuItem(title: "Connect Bandcamp…", systemImage: "link") { state.connect() })
        }
        items.append(.divider())
        items.append(AppMenuItem(title: "Profile", systemImage: "person.crop.circle") { state.openProfile() })
        if state.isConnected {
            items.append(AppMenuItem(title: "Friends", systemImage: "person.2") { state.openFriends() })
        }
        items.append(AppMenuItem(title: "Settings", systemImage: "gearshape") {
            withAnimation(.easeInOut(duration: 0.15)) { state.screen = .settings }
        })
        state.showMenu(items, at: CGPoint(x: frame.minX, y: frame.maxY + 6))
    }
}

/// Switch for the collection views — the native segmented control, like Music's
/// Library / Apple Music / iTunes Store switch.
/// Frame of each segment, reported up in the switcher's own coordinate space so the draggable
/// pill can be positioned over any tab.
private struct SegFrameKey: PreferenceKey {
    static let defaultValue: [AppState.Screen: CGRect] = [:]
    static func reduce(value: inout [AppState.Screen: CGRect], nextValue: () -> [AppState.Screen: CGRect]) {
        value.merge(nextValue()) { $1 }
    }
}

struct ScreenSwitch: View {
    @EnvironmentObject var state: AppState
    @Environment(\.palette) private var p

    private let items: [(String, AppState.Screen)] = [
        // `.crate` stands for the Library at either zoom level (Crate / Grid) — see `tab(for:)`.
        ("Library", .crate), ("Playlists", .playlists), ("Wishlist", .wishlist)
    ]

    // The bar itself never moves. Only the glass selection pill is draggable: while `dragX`
    // is set it follows the pointer along the bar (clamped between the first and last tab),
    // the tab under it lights up, and on release the nearest tab is committed — exactly like
    // the Apple Music tab bar.
    @State private var frames: [AppState.Screen: CGRect] = [:]
    @State private var dragX: CGFloat? = nil
    @State private var hovering = false
    @State private var lastDragX: CGFloat? = nil
    // Liquid side-stretch: grows while the pill is moving, springs back to 0 at rest.
    @State private var stretch: CGFloat = 0
    private var dragging: Bool { dragX != nil }
    private var active: Bool { dragging || hovering }

    // Tab shown as selected: the one under the pill while dragging, else the real screen.
    private var previewScreen: AppState.Screen? {
        if let x = dragX { return nearest(toX: x) }
        return state.searchOpen ? nil : tab(for: state.screen)   // no tab lit while searching
    }
    private func tab(for screen: AppState.Screen) -> AppState.Screen { screen == .grid ? .crate : screen }
    private func go(to tab: AppState.Screen) {
        if tab == .crate, state.inLibrary { state.closeSearch() } else { state.searchOpen = false }
        if tab == .crate { if !state.inLibrary { state.screen = state.lastLibraryScreen } }
        else { state.screen = tab }
    }

    var body: some View {
        // A native GlassEffectContainer so the bar glass and the selection-pill glass are ONE
        // system — the pill lenses and merges into the bar (like the native Messenger tab bar),
        // instead of a flat coloured capsule sitting on top.
        glassContainer {
            HStack(spacing: 3) {
                ForEach(items, id: \.1) { segment($0.0, $0.1) }
                // The iPod is no longer a tab — it's entered from the trailing iPod button (see
                // MainPanel.trailingButtons), which only appears while a click-wheel iPod is connected.
            }
            .padding(4)
            .background(alignment: .topLeading) { pill }
            .coordinateSpace(name: "screenSwitch")
            // Pure system Liquid Glass bar (no dark scrim) so it refracts clean like the native
            // tab-bar pill, instead of reading as a smoked-black capsule.
            .glass(in: Capsule(), pure: true)
            // The pill is draggable, but as a *simultaneous* gesture so a plain tap still reaches the
            // segment buttons underneath (a clear overlay handle swallowed taps under the macOS 26 SDK).
            .simultaneousGesture(barDrag)
            .onHover { h in hovering = h; (h ? NSCursor.openHand : NSCursor.arrow).set() }
        }
        .onPreferenceChange(SegFrameKey.self) { frames = $0 }
    }

    /// Wraps the switcher in Apple's `GlassEffectContainer` on macOS 26 (so the bar + pill glass
    /// blend as one fluid shape); plain pass-through on older systems (material fallback).
    @ViewBuilder private func glassContainer<C: View>(@ViewBuilder _ content: () -> C) -> some View {
        if #available(macOS 26.0, *) {
            GlassEffectContainer(spacing: 6) { content() }
        } else {
            content()
        }
    }

    private func clampedCenter(_ rect: CGRect) -> CGFloat {
        let mids = frames.values.map(\.midX)
        let lo = mids.min() ?? rect.midX
        let hi = mids.max() ?? rect.midX
        return dragging ? min(max(dragX ?? rect.midX, lo), hi) : rect.midX
    }

    // Base uniform scale — the pill grows on hover and grows more while dragging.
    private var pillScale: CGFloat { dragging ? 1.12 : hovering ? 1.05 : 1 }

    // The single glass pill, positioned over the previewed tab (or under the pointer).
    @ViewBuilder private var pill: some View {
        if let screen = previewScreen, let rect = frames[screen] {
            pillGlass
                // Brighter, thicker light-catching rim when the pill is live.
                .overlay(Capsule().strokeBorder(active ? p.text.opacity(0.4) : p.edge,
                                                lineWidth: active ? 1.5 : 1))
                .frame(width: rect.width, height: rect.height)
                // Uniform grow + a liquid horizontal stretch (wider, a touch shorter) that
                // pulses on the sides as the pill is dragged.
                .scaleEffect(CGSize(width: pillScale * (1 + stretch),
                                    height: pillScale * (1 - stretch * 0.55)))
                .shadow(color: .black.opacity(active ? 0.3 : 0),
                        radius: active ? 14 : 0, y: active ? 6 : 0)
                .position(x: clampedCenter(rect), y: rect.midY)
                .animation(.spring(response: 0.32, dampingFraction: 0.7), value: hovering)
                .animation(Motion.glide, value: previewScreen)
        }
    }

    // Real Liquid Glass (interactive → live edge lensing/refraction) on macOS 26, tinted
    // brighter than the bar; material fallback on older systems.
    @ViewBuilder private var pillGlass: some View {
        if #available(macOS 26.0, *) {
            // Pure Liquid Glass (no colour fill on top, which would mute it) → the pill reads as
            // real glass that lenses and merges with the bar inside the GlassEffectContainer.
            Color.clear.glassEffect(.regular.interactive(), in: Capsule())
        } else {
            Capsule().fill(p.glassFill).background(.ultraThinMaterial, in: Capsule())
        }
    }

    // Invisible, sits exactly over the pill and captures the drag + hover.
    /// Drag-to-move-the-pill, attached to the whole bar as a simultaneous gesture. `minimumDistance`
    /// keeps a tap from ever starting a drag, and `onEnded` no-ops unless a drag actually began — so
    /// tapping a tab is handled by its button, not misread as a zero-length drag to the same spot.
    private var barDrag: some Gesture {
        DragGesture(minimumDistance: 6, coordinateSpace: .named("screenSwitch"))
            .onChanged { v in
                let dx = v.location.x - (lastDragX ?? v.location.x)
                lastDragX = v.location.x
                withAnimation(.interactiveSpring(response: 0.22, dampingFraction: 0.8)) {
                    dragX = v.location.x
                    stretch = min(0.16, abs(dx) * 0.018)
                }
            }
            .onEnded { v in
                guard dragX != nil else { lastDragX = nil; return }   // a tap, not a drag
                let target = nearest(toX: v.location.x)
                lastDragX = nil
                go(to: target)
                withAnimation(Motion.glide) {
                    dragX = nil
                    stretch = 0
                }
            }
    }

    private func nearest(toX x: CGFloat) -> AppState.Screen {
        frames.min { abs($0.value.midX - x) < abs($1.value.midX - x) }?.key ?? tab(for: state.screen)
    }

    private func segment(_ label: String, _ screen: AppState.Screen) -> some View {
        let on = previewScreen == screen
        return Button {
            if state.screen == .playlists && screen == .playlists && !state.searchOpen { state.closePlaylistPage() }
            // Swap the page instantly — only the selection pill glides (keyed on previewScreen);
            // a spring over the whole swap re-flowed hundreds of covers.
            go(to: screen)
        } label: {
            // HIG large-control size: the bar is 44pt tall (see HeaderMetrics).
            Text(label)
                .font(.system(size: 14, weight: .semibold))
                .lineLimit(1).fixedSize()
                .foregroundStyle(on ? p.text : p.muted)
                .padding(.horizontal, 18)
                .frame(height: HeaderMetrics.height - 8)
                .background {
                    // Report this segment's frame so the draggable pill can find it.
                    GeometryReader { g in
                        Color.clear.preference(
                            key: SegFrameKey.self,
                            value: [screen: g.frame(in: .named("screenSwitch"))])
                    }
                }
                .contentShape(Capsule())
                .hoverHighlight(active: on)
        }
        .buttonStyle(.soft(hover: 1.0, press: Press.small, brighten: 0))
        .accessibilityAddTraits(on ? [.isSelected] : [])
    }
}


/// The title bar's right-hand cluster: Offline / Connect / Grid sort + Select, the glass group of
/// Filter (small Crate) / Add / iPod / Friends / Settings, and Search (which opens a field in place).
struct HeaderTrailing: View {
    @EnvironmentObject var state: AppState
    @EnvironmentObject var ipod: IPodWatcher
    @Environment(\.palette) private var p

    var body: some View {
        headerTrailing
            .onAppear { filterShown = showsCrateFilter; searchShown = state.searchOpen }
            .onChange(of: state.searchOpen) { _, open in
                withAnimation(reduceMotion ? .easeInOut(duration: 0.15) : .spring(response: 0.42, dampingFraction: 0.8)) {
                    searchShown = open
                }
            }
            .onChange(of: showsCrateFilter) { _, show in
                withAnimation(reduceMotion ? .easeOut(duration: 0.15) : Motion.fluid) { filterShown = show }
            }
    }

    private var headerTrailing: some View {
        // In a small window the open search field needs the room: the other buttons step aside
        // (they'd otherwise slide under the centred tabs) and come back when search closes.
        let makeRoom = searchShown && state.sizeBand == .small
        return GlassGroup { HStack(spacing: Space.s3) {
            if !makeRoom {
                trailingButtons
                libraryButtons
                    .transition(.opacity.combined(with: .scale(scale: 0.85, anchor: .trailing)))
            }
            searchButton
        } }
        .fixedSize()
    }

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// `showsCrateFilter`, followed with an explicit animation: the whole cluster has to re-lay out
    /// in it. (A scoped `.animation` moved the icons but let the capsule jump to its new place.)
    @State private var filterShown = false
    /// `state.searchOpen`, followed the same way, so the buttons slide aside as the field stretches.
    @State private var searchShown = false
    /// The filter icon belongs to the crate: the grid has its own filter row.
    private var showsCrateFilter: Bool {
        state.inLibrary && !state.zoomedOut
            && (state.sizeBand == .small || state.crateStyle == .ring || state.crateStyle == .stack)
    }

    /// Filter (small Crate) / Add / iPod / Friends / Settings, grouped on one glass capsule.
    private var libraryButtons: some View {
        HStack(spacing: 0) {
            // Small windows and the Ring (centred caption, no side panel) keep the filters here.
            // It comes and goes as a Crate ⇄ Grid zoom sets off (not when it lands), the capsule
            // opening and closing around it.
            if filterShown {
                CrateFilterMenu()
                    .transition(reduceMotion ? .opacity
                                : .scale(scale: 0.4, anchor: .trailing).combined(with: .opacity))
            }
            Menu {
                Button("Import Files or Folder…", systemImage: "folder") { state.pickAndImport() }
                Button("Import from Apple Music…", systemImage: "music.note") { state.importFromAppleMusic() }
                Divider()
                Button("Discover on Bandcamp…", systemImage: "safari") {
                    NSWorkspace.shared.open(URL(string: "https://bandcamp.com/discover")!)
                }
                Divider()
                if state.isConnected {
                    Button(state.sync == .syncing ? "Syncing Bandcamp…" : "Sync Bandcamp",
                           systemImage: "arrow.triangle.2.circlepath") {
                        Task { await state.syncBandcamp(announce: true) }
                    }
                } else {
                    Button("Connect Bandcamp…", systemImage: "link") { state.connect() }
                }
            } label: { HeaderIcon(system: "plus") }
            .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden)
            .help("Add music").modifier(LinkCursor())
            // Only while a click-wheel iPod is connected; opens the full-window iPod mode.
            if ipod.device != nil {
                headerIconButton("ipod", help: "iPod", on: state.screen == .ipod) {
                    withAnimation(.easeInOut(duration: 0.18)) {
                        state.searchOpen = false
                        state.goTo(state.screen == .ipod ? state.lastLibraryScreen : .ipod)
                    }
                }
            }
            // Your photo: opens the drawer with your profile and the fans you follow.
            // (One geometry group: its "new music" dot can appear while the capsule is resizing, and
            // would otherwise slide in from where the photo used to be.)
            Button { state.openPeople() } label: { HeaderProfileIcon().geometryGroup() }
                .buttonStyle(.plain)
                .help("Profile & Friends")
                .accessibilityLabel(state.friendsWithNews > 0 ? "Profile and Friends, new music from friends" : "Profile and Friends")
            headerIconButton("gearshape", help: "Settings") {
                withAnimation(.easeInOut(duration: 0.15)) { state.goTo(.settings) }
            }
        }
        .padding(.horizontal, 4)
        .frame(height: HeaderMetrics.height)
        .modifier(HeaderGlass(shape: Capsule()))
        .animation(.spring(response: 0.5, dampingFraction: 0.62), value: ipod.device != nil)
    }

    /// Search: a round glass button that turns into a search field in place.
    private var searchButton: some View { ExpandingSearch(open: searchShown) }

    private func headerIconButton(_ system: String, help: String, on: Bool = false,
                                  _ action: @escaping () -> Void) -> some View {
        Button(action: action) { HeaderIcon(system: system, on: on) }
            .buttonStyle(.plain)
            .help(help)
            .accessibilityLabel(help)
            .modifier(LinkCursor())
    }

    private var trailingButtons: some View {
        HStack(spacing: Space.s4) {
            if !state.isOnline {
                Button {
                    withAnimation(.easeInOut(duration: 0.2)) {
                        state.screen = .grid
                        state.filter = .downloaded
                    }
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "wifi.slash").font(.uiSubheadline.weight(.semibold))
                        Text("Offline").font(.uiCallout.weight(.semibold))
                    }
                }
                .modifier(GlassButton()).controlSize(.large)
                .help("You're offline — tap to see your downloaded albums")
                .transition(.scale(scale: 0.2).combined(with: .opacity))
            }
            if !state.isConnected {
                Button { state.connect() } label: {
                    Text("Connect Bandcamp").font(.uiCallout.weight(.bold))
                }
                .modifier(GlassButton(prominent: true)).controlSize(.large)
            }
            // (Grid's Sort + Select sit on its filter row — GridSortSelect — so this cluster, and the
            // tabs beside it, never change width between tabs.)
        }
        .animation(.spring(response: 0.5, dampingFraction: 0.62), value: ipod.device != nil)
        .animation(.spring(response: 0.5, dampingFraction: 0.62), value: state.isOnline)
    }
}

/// The view tabs as the native segmented control — in the title bar it gets the system's
/// Liquid Glass toolbar look, exactly like Music's Library / Apple Music / iTunes Store switch.
struct NativeScreenSwitch: View {
    @EnvironmentObject var state: AppState

    private let items: [(String, AppState.Screen)] = [
        ("Crate", .crate), ("Grid", .grid), ("Playlists", .playlists), ("Wishlist", .wishlist)
    ]

    var body: some View {
        // Screens outside the four tabs (settings, recap, iPod) — and search — leave none selected.
        Picker("View", selection: Binding(
            get: { !state.searchOpen && items.contains { $0.1 == state.screen } ? state.screen : nil },
            set: { s in
                guard let s else { return }
                withAnimation(.easeInOut(duration: 0.2)) { state.goTo(s) }
            }
        )) {
            ForEach(items, id: \.1) { Text($0.0).tag(Optional($0.1)) }
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .fixedSize()
        .modifier(LinkCursor())
    }
}

/// Size of the page header's controls — HIG large controls (44pt tall).
enum HeaderMetrics {
    static let height: CGFloat = 44
}

/// One icon in the header's glass button group.
struct HeaderIcon: View {
    let system: String
    var on: Bool = false
    @Environment(\.palette) private var p
    @State private var hovering = false

    var body: some View {
        Image(systemName: system)
            .font(.uiTitle2.weight(.regular))
            .foregroundStyle(on ? p.accent : p.text)
            .frame(width: 40, height: 36)
            .background(Capsule().fill(p.text.opacity(hovering ? 0.10 : 0)))
            .contentShape(Rectangle())
            .onHover { hovering = $0 }
            .animation(.easeOut(duration: 0.12), value: hovering)
    }
}

/// `HeaderIcon`'s hover wash for the header's stand-alone round buttons (zoom, Search): the same
/// tint and timing, 4pt inside the glass.
struct HeaderHoverWash: ViewModifier {
    var enabled = true
    @Environment(\.palette) private var p
    @State private var hovering = false

    func body(content: Content) -> some View {
        content
            .background(Capsule().fill(p.text.opacity(hovering && enabled ? 0.10 : 0)).padding(4))
            .contentShape(Capsule())
            .onHover { hovering = $0 }
            .animation(.easeOut(duration: 0.12), value: hovering)
    }
}

/// The header's profile button: your photo in a circle (a person glyph until you set one), with
/// the friends' "new music" dot. Same 40×36 hit area and hover wash as `HeaderIcon`.
struct HeaderProfileIcon: View {
    @EnvironmentObject var state: AppState
    @Environment(\.palette) private var p
    @State private var hovering = false

    var body: some View {
        ZStack {
            if let img = state.profile.avatarImage {
                Image(nsImage: img).resizable().scaledToFill()
                    .frame(width: 24, height: 24)
                    .clipShape(Circle())
                    .overlay(Circle().strokeBorder(p.edgeSoft, lineWidth: 1))
            } else {
                Image(systemName: "person.crop.circle").font(.uiTitle2.weight(.regular))
                    .foregroundStyle(p.text)
            }
        }
        .frame(width: 24, height: 24)
        .overlay(alignment: .topTrailing) {
            if state.isConnected && state.friendsWithNews > 0 {
                Circle().fill(p.accent).frame(width: 8, height: 8)
                    .overlay(Circle().strokeBorder(p.page, lineWidth: 1.5))
                    .offset(x: 2, y: -2)
            }
        }
        .frame(width: 40, height: 36)
        .background(Capsule().fill(p.text.opacity(hovering ? 0.10 : 0)))
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .animation(.easeOut(duration: 0.12), value: hovering)
    }
}

/// Native Liquid Glass behind the header controls (material on macOS 14–15).
struct HeaderGlass<S: Shape>: ViewModifier {
    let shape: S
    @Environment(\.palette) private var p

    func body(content: Content) -> some View {
        if #available(macOS 26.0, *) {
            content.glassEffect(.regular.interactive(), in: shape)
        } else {
            content
                .background(.ultraThinMaterial, in: shape)
                .overlay(shape.stroke(p.edgeSoft, lineWidth: 1))
        }
    }
}


/// A clip rectangle with no top edge: clips the sides and bottom, lets content run up past the top.
private struct OpenTopRect: Shape {
    func path(in rect: CGRect) -> Path {
        Path(CGRect(x: rect.minX, y: rect.minY - 10_000, width: rect.width, height: rect.height + 10_000))
    }
}

/// Search, Apple-style: a round glass button whose glass stretches leftward into a search capsule —
/// the magnifier rides along to the leading edge, then the field and clear button fade in and the
/// caret lands in the field. Closing runs it in reverse. One glass shape morphing, not two views
/// cross-fading. Reduce Motion falls back to a quick fade.
struct ExpandingSearch: View {
    @EnvironmentObject var state: AppState
    @Environment(\.palette) private var p
    @FocusState private var focused: Bool

    /// Whether the field is out. The cluster it sits in animates this (it has to move with it).
    let open: Bool
    private let openWidth: CGFloat = 260

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: open ? 14 : 17, weight: .regular))
                .foregroundStyle(open ? p.muted : p.text)
                .frame(width: open ? 18 : HeaderMetrics.height - 4)
            if open {
                TextField("Search your library", text: $state.searchQuery)
                    .textFieldStyle(.plain)
                    .font(.system(size: 14))
                    .focused($focused)
                    .onExitCommand(perform: close)
                    .transition(.opacity.combined(with: .offset(x: 12)))
                Button {
                    if state.searchQuery.isEmpty { close() } else { state.searchQuery = "" }
                } label: {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(p.muted)
                }
                .buttonStyle(.plain)
                .modifier(LinkCursor())
                .help(state.searchQuery.isEmpty ? "Close search" : "Clear")
                .transition(.opacity.combined(with: .scale(scale: 0.6)))
            }
        }
        .padding(.horizontal, open ? 12 : 0)
        .frame(width: open ? openWidth : HeaderMetrics.height, height: HeaderMetrics.height,
               alignment: open ? .leading : .center)
        // The field's text and clear button stay inside the glass while it shrinks around them.
        .clipShape(Capsule())
        .modifier(HeaderHoverWash(enabled: !open))
        .modifier(HeaderGlass(shape: Capsule()))
        .contentShape(Capsule())
        .onTapGesture { if !open { openSearch() } else { focused = true } }
        .modifier(LinkCursor())
        .help(open ? "" : "Search")
        .accessibilityElement(children: open ? .contain : .ignore)
        .accessibilityLabel(open ? "" : "Search")
        .accessibilityAddTraits(open ? [] : .isButton)
        .accessibilityAction { if !open { openSearch() } }
        // ⌘F / the palette open search from elsewhere: land the caret once the capsule is out.
        .onChange(of: open) { _, isOpen in
            if isOpen { DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) { focused = true } }
        }
        .onAppear { if open { focused = true } }
    }

    private func openSearch() { state.openSearch() }
    private func close() { state.closeSearch() }
}
