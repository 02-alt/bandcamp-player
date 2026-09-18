#if os(iOS)
import SwiftUI

/// Native iOS shell. A `TabView` (Library / Search / Playlists / Settings), each in its
/// own `NavigationStack`, with album detail / now-playing / queue as covers & sheets, and
/// a Tidal-style now-playing bar merged into the tab bar via the iOS 26 bottom accessory.
struct RootView_iOS: View {
    @EnvironmentObject var state: AppState
    @EnvironmentObject var player: PlayerEngine

    enum TabID: Hashable { case library, search, playlists, settings }
    enum SearchScope: String, CaseIterable { case library = "Library", wishlist = "Wishlist" }
    @State private var tab: TabID = .library
    @State private var query = ""
    @State private var searchScope: SearchScope = .library
    @Environment(\.openURL) private var openURL
    @Environment(\.verticalSizeClass) private var vSize   // .compact == iPhone landscape
    @State private var mapShown = false
    @State private var artistShown = false
    @State private var recapShown = false
    @State private var importingSongs = false
    /// Shared namespace so the mini-player pill zooms into the Now Playing screen (Apple Music-style).
    @Namespace private var zoomNS

    var body: some View {
        let p = Palette(scheme: state.scheme)
        // The presentation chain is split across small `coverLayer` helpers so the Swift
        // type-checker isn't asked to infer one enormous modifier chain (it times out past a
        // certain length — even a dozen chained covers/sheets can trip it).
        coverLayerC(coverLayerB(coverLayerA(tabs(p), p), p), p)
        .sheet(isPresented: $state.queueOpen) {
            QueueView().environment(\.palette, p)
        }
        .sheet(isPresented: $state.showLogin) {
            BandcampLoginSheet().environment(\.palette, p)
        }
        .fullScreenCover(isPresented: $state.showWhatsNew) {
            WhatsNewView { state.showWhatsNew = false }
                .environment(\.palette, p)
                .presentationBackground(.clear)   // let the card float over the frosted backdrop
        }
        .sheet(item: $state.addToChooser) { chooser in
            AddToChooserSheet(chooser: chooser).environment(\.palette, p)
        }
        .sheet(item: $state.previewWall) { wall in
            PreviewWallView(wall: wall).environment(\.palette, p)
        }
        .sheet(isPresented: $state.cloudSyncOpen) {
            CloudSyncView().environmentObject(state).environment(\.palette, p)
        }
        .overlay(alignment: .top) { noticeBanner(p) }
        .overlay { ContextMenuLayer().environment(\.palette, p) }
        .animation(.spring(response: 0.35, dampingFraction: 0.85), value: state.notice)
        .task { if state.isConnected { await state.buildFriendOwnership() } }
        .onAppear {
            state.startNetworkMonitoring()
            // One-time cleanup: drop the retired Apple Music metadata import (no playable files).
            if !UserDefaults.standard.bool(forKey: "yoinCleanedAppleMusic") {
                UserDefaults.standard.set(true, forKey: "yoinCleanedAppleMusic")
                if state.albums.contains(where: { $0.format == "Apple Music" }) {
                    state.albums.removeAll { $0.format == "Apple Music" }
                    state.persist()
                }
            }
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
                // Test hook: also expand the full Now Playing screen for screenshots.
                if ProcessInfo.processInfo.environment["YOIN_NP"] != nil {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { player.expanded = true }
                }
            }
            if let a = ProcessInfo.processInfo.environment["YOIN_ARTIST"] {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) {
                    state.openedArtistSourceURL = ProcessInfo.processInfo.environment["YOIN_ARTIST_URL"]
                    state.openedArtist = a.isEmpty ? state.albums.first?.artist : a
                }
            }
            if ProcessInfo.processInfo.environment["YOIN_OPEN"] != nil {
                // Delay so the library has loaded (onAppear can fire before albums populate).
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
                    state.openedAlbumID = state.albums.first?.id
                }
            }
            if ProcessInfo.processInfo.environment["YOIN_UNBOX"] != nil {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
                    state.unboxAlbums = Array(state.albums.prefix(2))
                    state.showNewAlbumReveal = true
                }
            }
            if ProcessInfo.processInfo.environment["YOIN_FIRSTLISTEN"] != nil {
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                    state.firstListenAlbum = state.albums.first { $0.isPlayable } ?? state.albums.first
                }
            }
            if ProcessInfo.processInfo.environment["YOIN_MAP"] != nil {
                let delay = Double(ProcessInfo.processInfo.environment["YOIN_MAP"] ?? "0.5") ?? 0.5
                DispatchQueue.main.asyncAfter(deadline: .now() + delay) { mapShown = true }
            }
            if ProcessInfo.processInfo.environment["YOIN_RECAP"] != nil {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { recapShown = true }
            }
            if ProcessInfo.processInfo.environment["YOIN_NP"] != nil {
                // Defer so the accessory's zoom source is laid out first (mimics a real tap).
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { player.expanded = true }
            }
            if ProcessInfo.processInfo.environment["YOIN_WHATSNEW"] != nil {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { state.showWhatsNew = true }
            }
            if ProcessInfo.processInfo.environment["YOIN_QUEUE"] != nil {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
                    if let a = state.albums.first(where: { $0.isPlayable }) { state.play(a, on: player) }
                }
                DispatchQueue.main.asyncAfter(deadline: .now() + 3.5) { state.queueOpen = true }
            }
        }
    }

    // The presentation chain, split into small chunks. Each returns `some View` so the
    // type-checker infers a few modifiers at a time instead of one giant chain (which times out).

    private func coverLayerA<V: View>(_ base: V, _ p: Palette) -> some View {
        base
        .fullScreenCover(isPresented: $player.expanded) {
            NowPlayingView().environment(\.palette, p)
                .navigationTransition(.zoom(sourceID: "nowplaying", in: zoomNS))
        }
        .fullScreenCover(isPresented: $mapShown) {
            CollectionMapView().environment(\.palette, p)
        }
        // Any screen can request the map (album origin row, top-country stat card): dismiss a
        // presented album first, then open the map so the two full-screen covers don't clash.
        .onChange(of: state.showCollectionMap) { _, open in
            guard open else { return }
            state.showCollectionMap = false
            state.openedAlbumID = nil
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { mapShown = true }
        }
        .fullScreenCover(isPresented: $artistShown, onDismiss: { state.openedArtist = nil; state.openedArtistSourceURL = nil }) {
            ArtistDetailView(artist: state.openedArtist ?? "").environment(\.palette, p)
        }
    }

    private func coverLayerB<V: View>(_ base: V, _ p: Palette) -> some View {
        base
        // The artist page can be requested from anywhere (Now Playing artist tap, external album
        // page, Artists grid): dismiss any presented Now Playing cover, album, AND the Friends
        // sheet first — a full-screen cover can't present over another cover or a sheet, which
        // otherwise leaves `openedArtist` stuck and bricks every later tap.
        .onChange(of: state.openedArtist) { _, name in
            guard name != nil, !artistShown else { return }
            player.expanded = false
            state.openedAlbumID = nil
            state.friendsBrowserOpen = false
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { artistShown = true }
        }
        // Keep an endless radio station fed as the queue advances.
        .onChange(of: player.index) { _, _ in state.radioTopUpIfNeeded(on: player) }
        .sheet(isPresented: $state.friendsBrowserOpen) {
            FriendsRootView().environment(\.palette, p)
                // The sheet covers the tab bar's mini-player, so pin one inside it too.
                .safeAreaInset(edge: .bottom) { friendsSheetMiniBar }
        }
        // A friend-album row can close the sheet and open the owned copy in the tab beneath.
        .onChange(of: state.openedAlbumID) { _, id in
            if id != nil, state.friendsBrowserOpen { state.friendsBrowserOpen = false }
        }
        // Expanding Now Playing from the sheet's mini-player: close the sheet so the full-screen
        // player can present cleanly (you can't stack a full-screen cover over a sheet).
        .onChange(of: player.expanded) { _, exp in
            if exp, state.friendsBrowserOpen { state.friendsBrowserOpen = false }
        }
    }

    private func coverLayerC<V: View>(_ base: V, _ p: Palette) -> some View {
        base
        .fullScreenCover(isPresented: $recapShown) {
            RecapView().environment(\.palette, p)
        }
        .fullScreenCover(isPresented: $state.showNewAlbumReveal) {
            UnboxRevealView(albums: state.unboxAlbums).environment(\.palette, p)
        }
        .fullScreenCover(item: $state.firstListenAlbum) { album in
            FirstListenView(album: album).environment(\.palette, p)
        }
    }

    /// Mini-player pinned inside the friends sheet (which covers the tab bar's own accessory).
    @ViewBuilder
    private var friendsSheetMiniBar: some View {
        if player.current != nil {
            MiniNowPlayingBar().environment(\.palette, pal)
                .padding(.horizontal, Space.s4)
                .padding(.vertical, Space.s3)
                .glass(radius: Radius.card, glow: true)
                .padding(.horizontal, Space.s3)
                .padding(.bottom, Space.s2)
        }
    }

    /// The four tabs with the native system tab bar; the mini-player rides in the iOS 26
    /// bottom accessory (its own Liquid-Glass pill above the tab bar, Apple Music-style).
    @ViewBuilder
    private func tabs(_ p: Palette) -> some View {
        TabView(selection: $tab) {
            Tab("Library", systemImage: "square.grid.2x2.fill", value: TabID.library) {
                NavigationStack {
                    LibraryWheel(coverNS: zoomNS)
                        .navigationBarTitleDisplayMode(.inline)
                        .toolbar {
                            // Hidden in landscape: presenting the map there re-lays-out the
                            // library wheel and can trip a crash. The map is a portrait experience.
                            ToolbarItem(placement: .topBarLeading) {
                                if vSize != .compact {
                                    Button { mapShown = true } label: { Image(systemName: "map") }
                                }
                            }
                            ToolbarItem(placement: .topBarTrailing) {
                                Button { state.friendsBrowserOpen = true } label: { Image(systemName: "person.2") }
                            }
                            ToolbarItem(placement: .principal) {
                                LibraryFilterMenu().environment(\.palette, p)
                            }
                            connectToolbarItem
                        }
                        .albumDetailDestination(p, ns: zoomNS)
                }
            }
            Tab("Search", systemImage: "magnifyingglass", value: TabID.search) {
                NavigationStack {
                    searchTab
                        .navigationTitle("Search")
                        .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always),
                                    prompt: searchScope == .wishlist ? "Your wishlist" : "Albums & artists")
                        .task(id: searchScope) { if searchScope == .wishlist { await state.syncWishlist() } }
                        .toolbar {
                            ToolbarItem(placement: .topBarTrailing) {
                                Menu {
                                    Button { importingSongs = true } label: {
                                        Label("Import songs", systemImage: "square.and.arrow.down")
                                    }
                                    Button { Task { await state.syncBandcamp(announce: true) } } label: {
                                        Label("Refresh Bandcamp albums", systemImage: "arrow.clockwise")
                                    }
                                } label: {
                                    Image(systemName: "plus")
                                }
                            }
                        }
                        .fileImporter(isPresented: $importingSongs,
                                      allowedContentTypes: [.audio, .folder],
                                      allowsMultipleSelection: true) { result in
                            if case let .success(urls) = result {
                                for url in urls { state.importSecurityScoped(url) }
                            }
                        }
                        .albumDetailDestination(p, ns: zoomNS)
                }
            }
            Tab("Playlists", systemImage: "music.note.list", value: TabID.playlists) {
                NavigationStack {
                    PlaylistsView()
                        .navigationTitle("Playlists")
                        .navigationBarTitleDisplayMode(.inline)
                        .albumDetailDestination(p, ns: zoomNS)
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
        // Native iOS 26 mini-player: the bar rides in the system bottom accessory (so it's the
        // same size as the tab bar) and, with `.tabBarMinimizeBehavior(.onScrollDown)`, the tab
        // bar shrinks on scroll and the player inlines between the tab icons — Apple Music-style.
        .tabBarMinimizeBehavior(.onScrollDown)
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

    /// Search tab: a Library / Wishlist scope, then either the library grid or the wishlist browser.
    @ViewBuilder
    private var searchTab: some View {
        VStack(spacing: 0) {
            Picker("Scope", selection: $searchScope) {
                ForEach(SearchScope.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)
            .padding(.horizontal, Space.s4).padding(.top, Space.s2).padding(.bottom, Space.s3)

            if searchScope == .wishlist { wishlistBrowser } else { searchResults }
        }
    }

    /// Your Bandcamp wishlist — support the artists who made them. Tap to preview, buy on Bandcamp.
    @ViewBuilder
    private var wishlistBrowser: some View {
        let q = query.trimmingCharacters(in: .whitespaces).lowercased()
        let items = q.isEmpty ? state.wishlist : state.wishlist.filter {
            $0.title.lowercased().contains(q) || $0.artist.lowercased().contains(q)
        }
        let cols = [GridItem(.adaptive(minimum: 160), spacing: Space.s5)]
        ScrollView {
            if BandcampFriday.isToday() { bandcampFridayBanner }
            if state.wishlist.isEmpty {
                switch state.wishlistLoad {
                case .loading:
                    ProgressView().controlSize(.large).frame(maxWidth: .infinity).padding(.top, Space.s7)
                case .failed(let msg):
                    ContentUnavailableView("Couldn’t load wishlist", systemImage: "heart.slash", description: Text(msg))
                        .padding(.top, Space.s6)
                default:
                    ContentUnavailableView("Your wishlist is empty", systemImage: "heart",
                                           description: Text("Save albums on Bandcamp and they'll show up here."))
                        .padding(.top, Space.s6)
                }
            } else {
                LazyVGrid(columns: cols, alignment: .leading, spacing: Space.s6) {
                    ForEach(items) { album in
                        NavigationLink { ExternalAlbumDetailView(album: album).environment(\.palette, pal) } label: {
                            VStack(alignment: .leading, spacing: Space.s2) {
                                AlbumArt(album: album, corner: 12).aspectRatio(1, contentMode: .fit)
                                    .overlay(alignment: .bottomTrailing) {
                                        let owners = state.owners(forBandcampURL: album.bandcampItemURL)
                                        if !owners.isEmpty { OwnersMacaron(friends: owners, size: 33).padding(Space.s2) }
                                    }
                                Text(album.title).font(.system(size: 13, weight: .semibold)).lineLimit(1)
                                Text(album.artist).font(.system(size: 12)).foregroundStyle(.secondary).lineLimit(1)
                            }
                        }
                        .buttonStyle(.plain)
                        .contextMenu {
                            Button { state.play(album, on: player) } label: { Label("Play", systemImage: "play.fill") }
                            if let s = album.bandcampItemURL, let url = URL(string: s) {
                                Button { openURL(url) } label: { Label("Buy on Bandcamp", systemImage: "bag") }
                            }
                        }
                    }
                }
                .padding(Space.s4)
            }
        }
        .scrollIndicators(.hidden)
        .refreshable { await state.syncWishlist(force: true) }
    }

    private var pal: Palette { Palette(scheme: state.scheme) }

    /// Bandcamp Friday banner — shown atop the wishlist on the first Friday of the month.
    private var bandcampFridayBanner: some View {
        HStack(spacing: Space.s3) {
            Image(systemName: "party.popper.fill").font(.system(size: 20)).foregroundStyle(pal.accent)
            VStack(alignment: .leading, spacing: 2) {
                Text("It's Bandcamp Friday").font(.system(size: 15, weight: .bold)).foregroundStyle(pal.text)
                Text("Bandcamp waives its cut today — ~100% goes to the artists.")
                    .font(.system(size: 12)).foregroundStyle(pal.muted).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .padding(Space.s4)
        .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(pal.accent.opacity(0.14)))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(pal.accent.opacity(0.5), lineWidth: 1))
        .padding(.horizontal, Space.s4).padding(.top, Space.s2).padding(.bottom, Space.s3)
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
                    .matchedTransitionSource(id: album.id, in: zoomNS)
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

/// Compact now-playing bar for the native iOS 26 tab-bar bottom accessory (so it's sized like the
/// tab bar and inlines with it when the bar minimizes on scroll). The cover shows as a slowly
/// spinning disc; tap to expand to Now Playing.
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
            spinningDisc(38)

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
        // Tap grows to the full Now Playing screen (the .zoom navigationTransition owns the animation);
        // long-press opens the Up Next queue directly, with a light haptic.
        .onTapGesture { player.expanded = true }
        .onLongPressGesture(minimumDuration: 0.35) {
            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
            state.queueOpen = true
        }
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
        (.all, "All"), (.new, "New"), (.favourites, "Favourites"), (.downloaded, "Downloaded"),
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
    let ns: Namespace.ID

    func body(content: Content) -> some View {
        content.navigationDestination(isPresented: Binding(
            get: { state.openedAlbumID != nil },
            set: { if !$0 { state.openedAlbumID = nil } }
        )) {
            // Resolve the album reactively inside the destination — a plain
            // `openedAlbum ?? .placeholder` is captured once at push time, so any moment
            // where the lookup is briefly nil locks in the "Nothing here" placeholder.
            AlbumDetailHost(p: p, ns: ns)
        }
    }
}

/// Renders the opened album, re-resolving it from state each update; auto-dismisses if the id
/// no longer maps to a library album (e.g. an external/removed album) rather than showing a blank.
private struct AlbumDetailHost: View {
    @EnvironmentObject var state: AppState
    let p: Palette
    let ns: Namespace.ID

    var body: some View {
        Group {
            if let album = state.openedAlbum {
                AlbumDetailView(album: album)
                    .environment(\.palette, p)
                    .toolbar(.hidden, for: .navigationBar)   // use AlbumDetailView's own header
                    // NB: a `.navigationTransition(.zoom(sourceID:in:))` here silently drops the
                    // push whenever the opened album has no matching `matchedTransitionSource` in
                    // the current view — which is every entry point except the library wheel's
                    // centered cover (search, artist page, wishlist, YOIN_OPEN, …). Use the
                    // default push so opening an album works from everywhere.
            } else {
                Color.clear.onAppear { state.openedAlbumID = nil }
            }
        }
    }
}

private extension View {
    func albumDetailDestination(_ p: Palette, ns: Namespace.ID) -> some View {
        modifier(AlbumDetailDestination(p: p, ns: ns))
    }

    /// Attach the mini-player bottom accessory only when `show` is true. Toggling the modifier
    /// itself (rather than its content) fully removes the accessory pill when nothing plays —
    /// a conditionally *empty* accessory otherwise leaves a blank pill on iOS 26.
    @ViewBuilder
    func playerAccessory<C: View>(show: Bool, @ViewBuilder _ content: () -> C) -> some View {
        if show { tabViewBottomAccessory { content() } } else { self }
    }
}

/// A detail page for an album you don't own (a wishlist item, or a friend's pick): cover, buy
/// button, a streamable (greyed) tracklist, album + artist info, who of your friends owns it, and
/// more by the artist. Reuses the same Bandcamp/track/bio services the owned-album page uses.
struct ExternalAlbumDetailView: View {
    let album: Album
    /// Small pill under the title, e.g. "In your wishlist" or "In Alice's collection".
    var note: String = "In your wishlist"
    @EnvironmentObject var state: AppState
    @EnvironmentObject var player: PlayerEngine
    @Environment(\.palette) private var p
    @Environment(\.openURL) private var openURL

    @State private var tracks: [Track] = []
    @State private var loadingTracks = true
    @State private var extras: BandcampClient.Extras?
    @State private var bio: ArtistBio?

    private var moreByArtist: [Album] {
        var seen = Set<UUID>()
        return state.albums
            .filter { $0.artist.caseInsensitiveCompare(album.artist) == .orderedSame && $0.id != album.id }
            .filter { seen.insert($0.id).inserted }
    }
    private var buyURL: URL? { album.bandcampItemURL.flatMap(URL.init(string:)) }
    private var owners: [Friend] { state.owners(forBandcampURL: album.bandcampItemURL) }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Space.s5) {
                header
                buyRow
                trackSection
                infoSection
                if let bio, !bio.text.isEmpty { bioSection(bio) }
                if !moreByArtist.isEmpty { moreSection }
            }
            .padding(Space.s4)
            .padding(.bottom, Space.s7)
        }
        .scrollIndicators(.hidden)
        .navigationTitle(album.title)
        .navigationBarTitleDisplayMode(.inline)
        .task {
            // Bio is independent of the page — resolve it concurrently instead of after tracks/extras.
            async let bioTask = ArtistBioService.bio(artist: album.artist, ownedAlbumTitles: moreByArtist.map(\.title),
                                                     bandcampItemURL: album.bandcampItemURL, identity: state.identity)
            // One fetch for tracks + extras (was two downloads of the same page).
            let page = await state.resolveAlbumPage(for: album)
            tracks = page.tracks
            extras = page.extras
            loadingTracks = false
            bio = await bioTask
        }
    }

    private var header: some View {
        VStack(spacing: Space.s4) {
            AlbumArt(album: album, corner: Radius.card)
                .frame(maxWidth: 280).aspectRatio(1, contentMode: .fit)
                .shadow(color: .black.opacity(0.4), radius: 20, y: 10)
                .overlay(alignment: .bottomTrailing) {
                    if !owners.isEmpty { OwnersMacaron(friends: owners, size: 40).padding(Space.s3) }
                }
            VStack(spacing: 4) {
                Text(album.title).font(.system(size: 22, weight: .bold)).kerning(-0.3)
                    .multilineTextAlignment(.center).foregroundStyle(p.text)
                Button { state.openedArtistSourceURL = album.bandcampItemURL; state.openedArtist = album.artist } label: {
                    Text(album.artist).font(.system(size: 15)).foregroundStyle(p.muted)
                }.buttonStyle(.plain)
                Text(note).font(.system(size: 11, weight: .semibold)).kerning(0.5)
                    .foregroundStyle(p.muted2)
                    .padding(.horizontal, 8).padding(.vertical, 3)
                    .background(Capsule().fill(p.glassFill))
                    .padding(.top, 2)
            }
        }
        .frame(maxWidth: .infinity)
    }

    private var buyRow: some View {
        HStack(spacing: Space.s3) {
            Button { if tracks.isEmpty { state.play(album, on: player) } else { player.play(tracks) } } label: {
                Label("Play", systemImage: "play.fill")
                    .font(.system(size: 16, weight: .bold)).foregroundStyle(p.text)
                    .frame(maxWidth: .infinity).padding(.vertical, 12)
                    .background(Capsule().fill(p.glassFill))
                    .overlay(Capsule().strokeBorder(p.edgeSoft, lineWidth: 1))
            }.buttonStyle(.plain)
            if let url = buyURL {
                Button { openURL(url) } label: {
                    Label("Buy on Bandcamp", systemImage: "bag.fill")
                        .font(.system(size: 16, weight: .bold)).foregroundStyle(p.accentInk)
                        .frame(maxWidth: .infinity).padding(.vertical, 12)
                        .background(Capsule().fill(p.accent))
                }.buttonStyle(.plain)
            }
        }
    }

    @ViewBuilder private var trackSection: some View {
        if loadingTracks {
            HStack { Spacer(); ProgressView(); Spacer() }.padding(.vertical, Space.s4)
        } else if !tracks.isEmpty {
            VStack(spacing: 0) {
                ForEach(Array(tracks.enumerated()), id: \.element.id) { i, t in
                    Button { player.play(tracks, startAt: i) } label: {
                        HStack(spacing: Space.s3) {
                            Text("\(i + 1)").font(.system(size: 13, design: .monospaced))
                                .foregroundStyle(p.muted2).frame(width: 22, alignment: .trailing)
                            Text(t.title).font(.system(size: 15)).foregroundStyle(p.muted).lineLimit(1)
                            Spacer(minLength: 0)
                            Image(systemName: "play.circle").font(.system(size: 18)).foregroundStyle(p.muted2)
                        }
                        .padding(.vertical, 10).contentShape(Rectangle())
                    }.buttonStyle(.plain)
                    if i < tracks.count - 1 { Divider().overlay(p.edgeSoft) }
                }
            }
            .padding(.horizontal, Space.s4)
            .background(RoundedRectangle(cornerRadius: Radius.sm, style: .continuous).fill(p.glassFill))
        }
    }

    @ViewBuilder private var infoSection: some View {
        let meta = [album.year, album.genre, extras?.label ?? album.label, extras?.location]
            .compactMap { ($0?.isEmpty == false) ? $0 : nil }
        if !meta.isEmpty || (extras?.about?.isEmpty == false) {
            VStack(alignment: .leading, spacing: Space.s2) {
                if !meta.isEmpty {
                    Text(meta.joined(separator: " · ")).font(.system(size: 13)).foregroundStyle(p.muted)
                }
                if let about = extras?.about, !about.isEmpty {
                    Text(about).font(.system(size: 13)).foregroundStyle(p.text.opacity(0.9))
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func bioSection(_ bio: ArtistBio) -> some View {
        VStack(alignment: .leading, spacing: Space.s2) {
            Text(album.artist.uppercased()).font(.system(size: 11, weight: .bold)).kerning(1).foregroundStyle(p.muted2)
            Text(bio.text).font(.system(size: 13)).foregroundStyle(p.text)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var moreSection: some View {
        VStack(alignment: .leading, spacing: Space.s3) {
            Text("MORE BY \(album.artist.uppercased())")
                .font(.system(size: 11, weight: .bold)).kerning(1).foregroundStyle(p.muted2).lineLimit(1)
            ScrollView(.horizontal) {
                HStack(spacing: Space.s4) {
                    ForEach(moreByArtist) { a in
                        Button { state.openedAlbumID = a.id } label: {
                            VStack(alignment: .leading, spacing: 6) {
                                AlbumArt(album: a, corner: 10).frame(width: 132, height: 132)
                                Text(a.title).font(.system(size: 12, weight: .semibold))
                                    .lineLimit(1).frame(width: 132, alignment: .leading)
                            }
                        }.buttonStyle(.plain)
                    }
                }
            }.scrollIndicators(.hidden)
        }
    }
}

/// The buy wall shown when a not-owned preview track reaches its 30-second sample cap. Nudges
/// the listener to support the artist on Bandcamp rather than stream the rest for free.
struct PreviewWallView: View {
    let wall: AppState.PreviewWall
    @Environment(\.palette) private var p
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL

    var body: some View {
        VStack(spacing: Space.s5) {
            Image(systemName: "headphones")
                .font(.system(size: 34, weight: .semibold)).foregroundStyle(p.accent)
                .padding(.top, Space.s6)
            VStack(spacing: Space.s2) {
                Text("That's the preview").font(.system(size: 22, weight: .bold)).kerning(-0.3)
                Text("You've heard a 30-second sample of “\(wall.title)”. Buy it on Bandcamp to hear the whole thing — almost all of it goes straight to \(wall.artist).")
                    .font(.system(size: 15)).foregroundStyle(p.muted)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.horizontal, Space.s5)

            VStack(spacing: Space.s3) {
                if let url = wall.url {
                    Button { openURL(url); dismiss() } label: {
                        Label("Buy on Bandcamp", systemImage: "bag.fill")
                            .font(.system(size: 16, weight: .bold)).foregroundStyle(p.accentInk)
                            .frame(maxWidth: .infinity).padding(.vertical, 14)
                            .background(Capsule().fill(p.accent))
                    }.buttonStyle(.plain)
                }
                Button { dismiss() } label: {
                    Text("Maybe later").font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(p.muted).frame(maxWidth: .infinity).padding(.vertical, 12)
                }.buttonStyle(.plain)
            }
            .padding(.horizontal, Space.s5)
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity)
        .background(p.page)
        .presentationDetents([.height(360)])
        .presentationDragIndicator(.visible)
    }
}
#endif
