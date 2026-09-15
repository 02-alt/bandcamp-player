#if os(iOS)
import SwiftUI

/// Native iOS shell. A `TabView` (Library / Search / Playlists / Settings), each in its
/// own `NavigationStack`, with album detail / now-playing / queue as covers & sheets, and
/// a Tidal-style now-playing bar merged into the tab bar via the iOS 26 bottom accessory.
struct RootView_iOS: View {
    @EnvironmentObject var state: AppState
    @EnvironmentObject var player: PlayerEngine

    enum TabID: Hashable { case library, search, playlists, settings }
    @State private var tab: TabID = .library
    @State private var query = ""
    @State private var mapShown = false
    @State private var friendsShown = false
    /// Shared namespace so the mini-player pill zooms into the Now Playing screen (Apple Music-style).
    @Namespace private var zoomNS

    var body: some View {
        let p = Palette(scheme: state.scheme)
        tabs(p)
        .fullScreenCover(isPresented: $player.expanded) {
            NowPlayingView().environment(\.palette, p)
                .navigationTransition(.zoom(sourceID: "nowplaying", in: zoomNS))
        }
        .fullScreenCover(isPresented: $mapShown) {
            CollectionMapView().environment(\.palette, p)
        }
        .sheet(isPresented: $friendsShown) {
            FriendsRootView().environment(\.palette, p)
        }
        .sheet(isPresented: $state.queueOpen) {
            QueueView().environment(\.palette, p)
        }
        .sheet(isPresented: $state.showLogin) {
            BandcampLoginSheet().environment(\.palette, p)
        }
        .sheet(isPresented: $state.showWhatsNew) {
            WhatsNewView { state.showWhatsNew = false }.environment(\.palette, p)
        }
        .overlay(alignment: .top) { noticeBanner(p) }
        .overlay { ContextMenuLayer().environment(\.palette, p) }
        .animation(.spring(response: 0.35, dampingFraction: 0.85), value: state.notice)
        .task { if state.isConnected { await state.buildFriendOwnership() } }
        .onAppear {
            // Test hook: SIMCTL_CHILD_YOIN_TAB=search jumps to a tab for screenshots.
            switch ProcessInfo.processInfo.environment["YOIN_TAB"] {
            case "search": tab = .search
            case "playlists": tab = .playlists
            case "settings": tab = .settings
            default: break
            }
            if ProcessInfo.processInfo.environment["YOIN_SEED"] != nil, state.albums.isEmpty {
                state.albums = Album.sample
            }
            // One-time seed of the Genius token from a launch env var (avoids typing it on device).
            if let tok = ProcessInfo.processInfo.environment["YOIN_GENIUS_TOKEN"], !tok.isEmpty {
                MetadataPrefs.geniusToken = tok
            }
            if ProcessInfo.processInfo.environment["YOIN_PLAY"] != nil, let a = state.albums.first {
                player.queue = [Track(title: a.title, artist: a.artist,
                                      streamURL: URL(string: "https://example.com/x.mp3")!,
                                      artworkURL: a.artworkURL, albumID: a.id, g0: a.g0, g1: a.g1)]
                player.index = 0
                player.isPlaying = true
            }
            if ProcessInfo.processInfo.environment["YOIN_OPEN"] != nil {
                state.openedAlbumID = state.albums.first?.id
            }
            if ProcessInfo.processInfo.environment["YOIN_MAP"] != nil {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { mapShown = true }
            }
            if ProcessInfo.processInfo.environment["YOIN_NP"] != nil {
                // Defer so the accessory's zoom source is laid out first (mimics a real tap).
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { player.expanded = true }
            }
        }
    }

    /// The four tabs with the native system tab bar; the mini-player rides in the iOS 26
    /// bottom accessory (its own Liquid-Glass pill above the tab bar, Apple Music-style).
    @ViewBuilder
    private func tabs(_ p: Palette) -> some View {
        TabView(selection: $tab) {
            Tab("Library", systemImage: "square.grid.2x2.fill", value: TabID.library) {
                NavigationStack {
                    LibraryWheel()
                        .navigationBarTitleDisplayMode(.inline)
                        .toolbar {
                            ToolbarItem(placement: .topBarLeading) {
                                Button { mapShown = true } label: { Image(systemName: "map") }
                            }
                            ToolbarItem(placement: .topBarTrailing) {
                                Button { friendsShown = true } label: { Image(systemName: "person.2") }
                            }
                            ToolbarItem(placement: .principal) {
                                LibraryFilterMenu().environment(\.palette, p)
                            }
                            connectToolbarItem
                        }
                        .albumDetailDestination(p)
                }
            }
            Tab("Search", systemImage: "magnifyingglass", value: TabID.search) {
                NavigationStack {
                    searchResults
                        .navigationTitle("Search")
                        .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always),
                                    prompt: "Albums & artists")
                        .albumDetailDestination(p)
                }
            }
            Tab("Playlists", systemImage: "music.note.list", value: TabID.playlists) {
                NavigationStack {
                    PlaylistsView()
                        .navigationTitle("Playlists")
                        .navigationBarTitleDisplayMode(.inline)
                        .albumDetailDestination(p)
                }
            }
            Tab("Settings", systemImage: "gearshape.fill", value: TabID.settings) {
                NavigationStack { SettingsView() }
            }
        }
        .tint(p.text)
        .environment(\.palette, p)
        // Album detail is pushed inside the active tab (not presented), so the native tab
        // bar + mini-player accessory stay on screen. Clear it when switching tabs so a
        // stale push doesn't ride along to another tab.
        .onChange(of: tab) { _, _ in
            if state.openedAlbumID != nil { state.openedAlbumID = nil }
        }
        // Native iOS 26 bottom accessory: the mini-player rides in its own Liquid-Glass
        // pill above the system tab bar (Apple Music-style two-pill layout). Applied
        // conditionally (not via empty content) so nothing is shown when nothing is playing —
        // a conditionally *empty* accessory otherwise leaves a blank pill on iOS 26.
        .playerAccessory(show: player.current != nil) {
            MiniNowPlayingBar().environment(\.palette, p)
                .matchedTransitionSource(id: "nowplaying", in: zoomNS)
        }
    }

    @ToolbarContentBuilder
    private var connectToolbarItem: some ToolbarContent {
        ToolbarItem(placement: .topBarTrailing) {
            if !state.isConnected {
                Button("Connect") { state.connect() }
            }
        }
    }

    // MARK: Search results

    private var searchHits: [Album] {
        let q = query.trimmingCharacters(in: .whitespaces).lowercased()
        let base = q.isEmpty ? state.albums : state.albums.filter {
            $0.title.lowercased().contains(q) || $0.artist.lowercased().contains(q)
        }
        var seen = Set<String>()
        return base.filter { seen.insert($0.dedupeKey).inserted }
    }

    @ViewBuilder
    private var searchResults: some View {
        let cols = [GridItem(.adaptive(minimum: 160), spacing: Space.s5)]
        ScrollView {
            LazyVGrid(columns: cols, alignment: .leading, spacing: Space.s6) {
                ForEach(searchHits) { album in
                    Button { state.openedAlbumID = album.id } label: {
                        VStack(alignment: .leading, spacing: Space.s2) {
                            AlbumArt(album: album, corner: 12).aspectRatio(1, contentMode: .fit)
                                .overlay(alignment: .bottomTrailing) {
                                    let owners = state.owners(of: album)
                                    if !owners.isEmpty { OwnersMacaron(friends: owners, size: 33).padding(Space.s2) }
                                }
                            Text(album.title).font(.system(size: 13, weight: .semibold)).lineLimit(1)
                            Text(album.artist).font(.system(size: 12)).foregroundStyle(.secondary).lineLimit(1)
                        }
                    }
                    .buttonStyle(.plain)
                    .appContextMenu { albumMenuItems(for: album, state: state, player: player) }
                }
            }
            .padding(Space.s4)
        }
        .scrollIndicators(.hidden)
    }

    @ViewBuilder
    private func noticeBanner(_ p: Palette) -> some View {
        if let notice = state.notice {
            Text(notice)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(p.text)
                .padding(.horizontal, Space.s4).padding(.vertical, Space.s3)
                .background(.ultraThinMaterial, in: Capsule())
                .overlay(Capsule().strokeBorder(p.text.opacity(0.12)))
                .shadow(color: .black.opacity(0.2), radius: 12, y: 6)
                .padding(.top, Space.s3)
                .onTapGesture { withAnimation { state.notice = nil } }
                .transition(.move(edge: .top).combined(with: .opacity))
        }
    }
}

/// Compact now-playing bar for the tab bar's bottom accessory. Tap to expand to Now Playing.
private struct MiniNowPlayingBar: View {
    @EnvironmentObject var player: PlayerEngine
    @EnvironmentObject var state: AppState
    @Environment(\.palette) private var p

    private var track: Track? { player.current }

    // Continuous rotation baked into `baseAngle` on pause so resuming doesn't jump; the live
    // offset is driven off `spinStart` by the timeline. Mirrors the Now Playing disc.
    @State private var baseAngle = 0.0
    @State private var spinStart: Date?
    private let degPerSecond = 12.0   // ~30s per revolution, matching the Now Playing disc

    var body: some View {
        HStack(spacing: Space.s4) {
            spinningDisc(46)

            VStack(alignment: .leading, spacing: 2) {
                Text(track?.title ?? "").font(.system(size: 15, weight: .semibold))
                    .lineLimit(1).foregroundStyle(p.text)
                Text(track?.artist ?? "").font(.system(size: 13))
                    .lineLimit(1).foregroundStyle(p.muted)
            }
            Spacer(minLength: Space.s3)

            Button { player.toggle() } label: {
                Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                    .font(.system(size: 22, weight: .bold)).foregroundStyle(p.text)
            }
            Button { player.next() } label: {
                Image(systemName: "forward.fill")
                    .font(.system(size: 20, weight: .bold)).foregroundStyle(p.text)
            }
        }
        .padding(.horizontal, Space.s2)
        .contentShape(Rectangle())
        // No withAnimation here — the .zoom navigationTransition owns the grow-to-fullscreen.
        .onTapGesture { player.expanded = true }
        .nativeContextMenu { nowPlayingMenuItems(state: state, player: player) }
        .onAppear { if player.isPlaying, spinStart == nil { spinStart = Date() } }
        .onChange(of: player.isPlaying) { _, playing in
            if playing {
                if spinStart == nil { spinStart = Date() }
            } else if let s = spinStart {
                baseAngle += Date().timeIntervalSince(s) * degPerSecond
                spinStart = nil
            }
        }
        .onChange(of: track?.id) { _, _ in
            // New track: start each song from upright.
            baseAngle = 0
            spinStart = player.isPlaying ? Date() : nil
        }
    }

    /// Circular album disc that turns slowly while playing (paused when stopped/scrubbing away).
    private func spinningDisc(_ size: CGFloat) -> some View {
        TimelineView(.animation(paused: !player.isPlaying)) { tl in
            let live = spinStart.map { tl.date.timeIntervalSince($0) * degPerSecond } ?? 0
            artwork
                .frame(width: size, height: size)
                .clipShape(Circle())
                .overlay(Circle().strokeBorder(.white.opacity(0.08), lineWidth: 1))
                .overlay(Circle().fill(p.page).frame(width: size * 0.14)) // spindle
                .rotationEffect(.degrees(baseAngle + live))
        }
    }

    @ViewBuilder
    private var artwork: some View {
        if let data = track?.artworkData, let img = PlatformImage(data: data) {
            Image(platformImage: img).resizable().scaledToFill()
        } else if let url = track?.artworkURL {
            CachedRemoteImage(url: url) { coverFallback }
        } else {
            coverFallback
        }
    }

    private var coverFallback: some View {
        LinearGradient(colors: [Color(white: track?.g0 ?? 0.28), Color(white: track?.g1 ?? 0.08)],
                       startPoint: .topLeading, endPoint: .bottomTrailing)
    }
}

/// Nav-bar pill that shows the current library filter and opens a menu to change it
/// (replaces the "Library" title and the old filter chips).
private struct LibraryFilterMenu: View {
    @EnvironmentObject var state: AppState
    @Environment(\.palette) private var p

    private let filters: [(AppState.Filter, String)] = [
        (.all, "All"), (.favourites, "Favourites"), (.downloaded, "Downloaded"),
        (.bandcamp, "Bandcamp"), (.imported, "Imported"),
    ]
    private var currentLabel: String { filters.first { $0.0 == state.filter }?.1 ?? "All" }

    var body: some View {
        Menu {
            Picker("Filter", selection: $state.filter) {
                ForEach(filters, id: \.0) { f in
                    Text("\(f.1)   \(state.count(for: f.0))").tag(f.0)
                }
            }
        } label: {
            HStack(spacing: 6) {
                Image(systemName: "square.grid.2x2.fill").font(.system(size: 12, weight: .semibold))
                Text(currentLabel).font(.system(size: 15, weight: .semibold))
            }
            .foregroundStyle(p.text)
            .padding(.vertical, 7).padding(.horizontal, 14)
            .glass(in: Capsule(), interactive: true)
        }
    }
}

/// Pushes `AlbumDetailView` onto the current tab's navigation stack when an album is opened,
/// so the native tab bar + mini-player accessory stay visible (vs. a full-screen cover that
/// would hide them). Driven by the shared `openedAlbumID` so every entry point keeps working.
private struct AlbumDetailDestination: ViewModifier {
    @EnvironmentObject var state: AppState
    let p: Palette

    func body(content: Content) -> some View {
        content.navigationDestination(isPresented: Binding(
            get: { state.openedAlbumID != nil },
            set: { if !$0 { state.openedAlbumID = nil } }
        )) {
            // Resolve the album reactively inside the destination — a plain
            // `openedAlbum ?? .placeholder` is captured once at push time, so any moment
            // where the lookup is briefly nil locks in the "Nothing here" placeholder.
            AlbumDetailHost(p: p)
        }
    }
}

/// Renders the opened album, re-resolving it from state each update; auto-dismisses if the id
/// no longer maps to a library album (e.g. an external/removed album) rather than showing a blank.
private struct AlbumDetailHost: View {
    @EnvironmentObject var state: AppState
    let p: Palette

    var body: some View {
        Group {
            if let album = state.openedAlbum {
                AlbumDetailView(album: album)
                    .environment(\.palette, p)
                    .toolbar(.hidden, for: .navigationBar)   // use AlbumDetailView's own header
            } else {
                Color.clear.onAppear { state.openedAlbumID = nil }
            }
        }
    }
}

private extension View {
    func albumDetailDestination(_ p: Palette) -> some View {
        modifier(AlbumDetailDestination(p: p))
    }

    /// Attach the mini-player bottom accessory only when `show` is true. Toggling the modifier
    /// itself (rather than its content) fully removes the accessory pill when nothing plays.
    @ViewBuilder
    func playerAccessory<C: View>(show: Bool, @ViewBuilder _ content: () -> C) -> some View {
        if show { tabViewBottomAccessory { content() } } else { self }
    }
}
#endif
