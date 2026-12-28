import SwiftUI
import AppKit
import CabinCore

struct MainPanel: View {
    /// Re-render on live window resizes (this view reads the raw size) — see AppState.window.
    @EnvironmentObject private var windowMetrics: WindowMetrics
    @EnvironmentObject var state: AppState
    @Environment(\.palette) private var p

    // Narrow window: drop the whole top bar and let the Crate show a single big focused cover with
    // slivers of its neighbours — just covers + a minimal player bar. Uses the real NSWindow width
    // (state.windowWidth), not a GeometryReader — see WindowAccessor.
    private var solo: Bool { state.screen == .crate && state.windowWidth < 520 }

    private var detailOpen: Bool {
        state.anyDetailOpen
    }
    private var firstRun: Bool { !state.isConnected && state.albums.isEmpty }

    @EnvironmentObject var player: PlayerEngine

    var body: some View {
        let covered = state.anyDetailOpen && !state.searchOpen
        let flying = state.albumFlight != nil
        ZStack {
            // (The view tabs, library buttons and search live in the window toolbar — `libraryToolbar`.)
            pages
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
        .toolbar { libraryToolbar }
        // `.searchable` hosted on a leaf that only exists while the toolbar shows: the field comes and
        // goes with the other items, and the pages above keep their identity (and scroll positions).
        .background {
            if showsToolbar {
                Color.clear.searchable(text: searchText, isPresented: searchPresented,
                                       placement: .toolbar, prompt: "Search your library")
            }
        }
        // ⌘= is ⌘+ without reaching for Shift (the View menu shows ⌘+).
        .background {
            if state.inLibrary && state.zoomedOut && !state.libraryCovered && !state.visibleAlbums.isEmpty {
                Button("") { state.zoomLibrary(toGrid: false) }.keyboardShortcut("=", modifiers: .command).hidden()
            }
        }
    }

    // MARK: Toolbar

    /// The library's toolbar shows on the browsing screens (and always while search is open, so search
    /// can be closed); a detail page, Settings, Recap, first run and the narrow solo Crate hide it.
    private var showsToolbar: Bool { !solo && state.showsLibraryHeader(player) }

    /// The filter icon belongs to the crate: the grid has its own filter row. Small windows and the
    /// Ring / Stack (centred caption, no side panel) keep the filters here.
    private var showsCrateFilter: Bool {
        state.inLibrary && !state.zoomedOut && !state.searchOpen
            && (state.sizeBand == .small || state.crateStyle == .ring || state.crateStyle == .stack)
    }

    /// Typing opens search (the covers fly into the results).
    private var searchText: Binding<String> {
        Binding(get: { state.searchQuery }, set: { q in
            state.searchQuery = q
            if !q.isEmpty && !state.searchOpen { state.openSearch() }
        })
    }

    /// Focusing the field (or ⌘F) opens search; cancelling it closes search once the field is empty —
    /// the old field's Escape and clear-then-close.
    private var searchPresented: Binding<Bool> {
        Binding(get: { state.searchOpen }, set: { on in
            if on { state.openSearch() } else if state.searchQuery.isEmpty { state.closeSearch() }
        })
    }

    /// Native toolbar: zoom leading, the tabs centred, the library buttons and search trailing. The
    /// system draws the Liquid Glass, hover and press; the root `.tint` keeps it monochrome.
    @ToolbarContentBuilder private var libraryToolbar: some ToolbarContent {
        if showsToolbar {
            // The Library's zoom: Crate ⇄ Grid.
            if state.inLibrary && !state.searchOpen && !state.visibleAlbums.isEmpty {
                ToolbarItem(placement: .navigation) { LibraryZoomButton() }
            }
            ToolbarItem(placement: .principal) { NativeScreenSwitch() }
            if !state.isOnline {
                ToolbarItem(placement: .primaryAction) {
                    Button {
                        withAnimation(.easeInOut(duration: 0.2)) {
                            state.screen = .grid
                            state.filter = .downloaded
                        }
                    } label: {
                        Label("Offline", systemImage: "wifi.slash").labelStyle(.titleAndIcon)
                    }
                    .help("You're offline — click to see your downloaded albums")
                }
            }
            if !state.isConnected {
                if #available(macOS 26.0, *) {
                    ToolbarItem(placement: .primaryAction) { connectButton }
                        .sharedBackgroundVisibility(.hidden)
                } else {
                    ToolbarItem(placement: .primaryAction) { connectButton }
                }
            }
            if #available(macOS 26.0, *), !state.isOnline || !state.isConnected {
                ToolbarSpacer(.fixed, placement: .primaryAction)
            }
            ToolbarItemGroup(placement: .primaryAction) {
                if showsCrateFilter { CrateFilterMenu() }
                AddMusicMenu()
                // Your photo: opens the drawer with your profile and the fans you follow.
                Button { state.openPeople() } label: {
                    Label { Text("Profile & Friends") } icon: { HeaderProfileIcon() }
                }
                .help("Profile & Friends")
                .accessibilityLabel(state.friendsWithNews > 0 ? "Profile and Friends, new music from friends" : "Profile and Friends")
                // Settings is a full page in the main window (⌘,).
                Button {
                    withAnimation(.easeInOut(duration: 0.15)) { state.goTo(.settings) }
                } label: {
                    Label("Settings", systemImage: "gearshape")
                }
                .help("Settings")
            }
        }
    }

    private var connectButton: some View {
        Button { state.connect() } label: { Text("Connect Bandcamp").font(.uiCallout.weight(.bold)) }
            .modifier(GlassButton(prominent: true))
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
        .clipShape(OpenTopRect(bottomRun: state.playerBarHeight))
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
                            SettingsView()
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
                            .padding(.horizontal, state.playlistPageOpen ? 0 : solo ? Space.s4 : Space.page)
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
        // run up under the (bar-less) title bar. Scrolling screens run on under the floating player.
        .clipShape(OpenTopRect(bottomRun: scrollsToBar ? state.playerBarHeight : 0))
    }

    // MARK: Pages

    /// Library screens that are one tall scroll view (no fixed bottom chrome of their own).
    private var scrollsToBar: Bool {
        switch state.screen {
        // (The Crate pads itself, so it keeps its place while both layouts are up mid-zoom.)
        case .crate, .grid, .wishlist, .playlists, .settings, .recap: true
        default: false
        }
    }

    @ViewBuilder
    private func content(solo: Bool) -> some View {
        switch state.screen {
        case .crate, .grid: LibraryPages(solo: solo)
        case .playlists: PlaylistsView()
        case .wishlist:  WishlistView()
        case .recap, .settings: EmptyView()
        }
    }
}

/// The grid's sort control: a circular icon button that opens the app-styled menu
/// with the ordering options (Added / Artist / Title / Year), a checkmark on the active one.
/// The Crate's filters (all / new / favourites / …) as a native toolbar filter menu, used in a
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
            Label("Filter", systemImage: state.filter == .all
                  ? "line.3.horizontal.decrease.circle" : "line.3.horizontal.decrease.circle.fill")
        }
        .menuIndicator(.hidden)
        .help(state.filter == .all ? "Filter" : "Showing \(rows.first { $0.0 == state.filter }?.1 ?? "")")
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

/// The view tabs as the native segmented control. In the window toolbar it gets the system's
/// Liquid Glass look, like Music's Library / Apple Music / iTunes Store switch. `Library` stands
/// for both zoom levels (Crate / Grid — see LibraryZoom.swift). Settings, Recap and search leave
/// none selected.
struct NativeScreenSwitch: View {
    @EnvironmentObject var state: AppState

    private let items: [(String, AppState.Screen)] = [
        ("Library", .crate), ("Playlists", .playlists), ("Wishlist", .wishlist)
    ]

    private var selection: AppState.Screen? {
        guard !state.searchOpen else { return nil }
        let tab = state.screen == .grid ? .crate : state.screen
        return items.contains { $0.1 == tab } ? tab : nil
    }

    /// Library returns to the zoom level it was last on; from search it flies the covers home.
    private func go(to tab: AppState.Screen) {
        if tab == .crate, state.inLibrary { state.closeSearch() } else { state.searchOpen = false }
        if tab == .crate { if !state.inLibrary { state.screen = state.lastLibraryScreen } }
        else { state.screen = tab }
    }

    var body: some View {
        // Swaps the page instantly (no animation): a spring over the swap re-flowed hundreds of covers.
        Picker("View", selection: Binding(get: { selection }, set: { s in if let s { go(to: s) } })) {
            ForEach(items, id: \.1) { Text($0.0).tag(Optional($0.1)) }
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .fixedSize()
    }
}

/// The toolbar's + menu: import, Discover, Sync / Connect — and, on Playlists, new records.
struct AddMusicMenu: View {
    @EnvironmentObject var state: AppState

    var body: some View {
        Menu {
            // On Playlists the + makes records too (the tab has no + of its own).
            if state.screen == .playlists {
                Button("New Playlist", systemImage: "music.note.list") { state.createPlaylistAndOpen(set: false) }
                Button("New Set", systemImage: "square.stack.3d.up") { state.createPlaylistAndOpen(set: true) }
                let periods = state.bestOfPeriods()
                Menu("Best of Month", systemImage: "trophy") {
                    ForEach(periods.months.map { $0.year * 100 + $0.month }, id: \.self) { key in
                        Button("\(SmartRule.monthName(key % 100)) \(key / 100)") {
                            state.createSmartPlaylist(.bestOf(year: key / 100, month: key % 100))
                        }
                    }
                }
                Menu("Best of Year", systemImage: "trophy.fill") {
                    ForEach(periods.years, id: \.self) { y in
                        Button("\(y)") { state.createSmartPlaylist(.bestOf(year: y, month: nil)) }
                    }
                }
                Divider()
            }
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
        } label: {
            Label("Add Music", systemImage: "plus")
        }
        .menuIndicator(.hidden)
        .help(state.screen == .playlists ? "New playlist, set or mix, or add music" : "Add music")
    }
}

/// The toolbar's profile button face: your photo in a circle (a person glyph until you set one),
/// with the friends' "new music" dot.
struct HeaderProfileIcon: View {
    @EnvironmentObject var state: AppState
    @Environment(\.palette) private var p

    var body: some View {
        ZStack {
            if let img = state.profile.avatarImage {
                Image(nsImage: img).resizable().scaledToFill()
                    .frame(width: 22, height: 22)
                    .clipShape(Circle())
                    .overlay(Circle().strokeBorder(p.edgeSoft, lineWidth: 1))
            } else {
                Image(systemName: "person.crop.circle")
            }
        }
        .frame(width: 22, height: 22)
        .overlay(alignment: .topTrailing) {
            if state.isConnected && state.friendsWithNews > 0 {
                Circle().fill(p.accent).frame(width: 8, height: 8)
                    .overlay(Circle().strokeBorder(p.page, lineWidth: 1.5))
                    .offset(x: 2, y: -2)
            }
        }
    }
}

/// A clip rectangle with no top edge: clips the sides and bottom, lets content run up past the top.
/// `bottomRun` lets it run on under the floating player too, so scrolling pages pass beneath the
/// capsule to the window's edge instead of stopping in a band at its top.
private struct OpenTopRect: Shape {
    var bottomRun: CGFloat = 0
    func path(in rect: CGRect) -> Path {
        Path(CGRect(x: rect.minX, y: rect.minY - 10_000, width: rect.width, height: rect.height + 10_000 + bottomRun))
    }
}

