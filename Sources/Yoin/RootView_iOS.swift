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

    var body: some View {
        let p = Palette(scheme: state.scheme)
        tabs(p)
        .fullScreenCover(isPresented: albumDetailShown) {
            AlbumDetailView(album: state.openedAlbum ?? .placeholder)
                .environment(\.palette, p)
        }
        .fullScreenCover(isPresented: $player.expanded) {
            NowPlayingView().environment(\.palette, p)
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
            if ProcessInfo.processInfo.environment["YOIN_NP"] != nil {
                player.expanded = true
            }
        }
    }

    /// The four tabs with the system tab bar hidden, plus a custom glass bottom bar
    /// (Tidal-style: the now-playing row and the tab icons live in one Liquid-Glass capsule).
    @ViewBuilder
    private func tabs(_ p: Palette) -> some View {
        TabView(selection: $tab) {
            Tab("Library", systemImage: "square.grid.2x2.fill", value: TabID.library) {
                NavigationStack {
                    LibraryWheel()
                        .navigationBarTitleDisplayMode(.inline)
                        .toolbar {
                            ToolbarItem(placement: .principal) {
                                LibraryFilterMenu().environment(\.palette, p)
                            }
                            connectToolbarItem
                        }
                }
                .toolbar(.hidden, for: .tabBar)
            }
            Tab("Search", systemImage: "magnifyingglass", value: TabID.search) {
                NavigationStack {
                    searchResults
                        .navigationTitle("Search")
                        .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always),
                                    prompt: "Albums & artists")
                }
                .toolbar(.hidden, for: .tabBar)
            }
            Tab("Playlists", systemImage: "music.note.list", value: TabID.playlists) {
                NavigationStack {
                    PlaylistsView()
                        .navigationTitle("Playlists")
                        .navigationBarTitleDisplayMode(.inline)
                }
                .toolbar(.hidden, for: .tabBar)
            }
            Tab("Settings", systemImage: "gearshape.fill", value: TabID.settings) {
                NavigationStack { SettingsView() }
                    .toolbar(.hidden, for: .tabBar)
            }
        }
        .tint(p.text)
        .environment(\.palette, p)
        .safeAreaInset(edge: .bottom) {
            GlassBottomBar(tab: $tab).environment(\.palette, p)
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

    // MARK: Presentation bindings

    private var albumDetailShown: Binding<Bool> {
        Binding(get: { state.openedAlbumID != nil },
                set: { if !$0 { state.openedAlbumID = nil } })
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
    @Environment(\.palette) private var p

    private var track: Track? { player.current }

    var body: some View {
        HStack(spacing: Space.s3) {
            artwork.frame(width: 32, height: 32)
                .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))

            VStack(alignment: .leading, spacing: 1) {
                Text(track?.title ?? "").font(.system(size: 13, weight: .semibold))
                    .lineLimit(1).foregroundStyle(p.text)
                Text(track?.artist ?? "").font(.system(size: 11))
                    .lineLimit(1).foregroundStyle(p.muted)
            }
            Spacer(minLength: Space.s2)

            Button { player.toggle() } label: {
                Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                    .font(.system(size: 16, weight: .bold)).foregroundStyle(p.text)
            }
            Button { player.next() } label: {
                Image(systemName: "forward.fill")
                    .font(.system(size: 14, weight: .bold)).foregroundStyle(p.muted)
            }
        }
        .padding(.horizontal, Space.s3)
        .contentShape(Rectangle())
        .onTapGesture { withAnimation { player.expanded = true } }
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
            .background(Capsule().fill(p.glassFill))
            .overlay(Capsule().strokeBorder(p.edgeSoft, lineWidth: 1))
        }
    }
}

/// Tidal-style merged bottom bar: the now-playing row and the tab icons share one
/// Liquid-Glass capsule (replaces the system tab bar, which is hidden).
private struct GlassBottomBar: View {
    @EnvironmentObject var player: PlayerEngine
    @Environment(\.palette) private var p
    @Binding var tab: RootView_iOS.TabID

    var body: some View {
        VStack(spacing: 0) {
            if player.current != nil {
                MiniNowPlayingBar()
                    .environment(\.palette, p)
                    .padding(.horizontal, Space.s3)
                    .padding(.top, Space.s3).padding(.bottom, Space.s2)
                Divider().overlay(p.edgeSoft).padding(.horizontal, Space.s3)
            }
            HStack(spacing: 0) {
                tabButton(.library, "square.grid.2x2.fill", "Library")
                tabButton(.search, "magnifyingglass", "Search")
                tabButton(.playlists, "music.note.list", "Playlists")
                tabButton(.settings, "gearshape.fill", "Settings")
            }
            .padding(.horizontal, Space.s2)
            .padding(.top, Space.s2).padding(.bottom, Space.s3)
        }
        .glass(in: RoundedRectangle(cornerRadius: 30, style: .continuous), glow: true)
        .padding(.horizontal, Space.s3)
    }

    private func tabButton(_ t: RootView_iOS.TabID, _ icon: String, _ label: String) -> some View {
        let on = tab == t
        return Button {
            withAnimation(.easeInOut(duration: 0.15)) { tab = t }
        } label: {
            VStack(spacing: 3) {
                Image(systemName: icon).font(.system(size: 18))
                Text(label).font(.system(size: 10, weight: .medium))
            }
            .foregroundStyle(on ? p.text : p.muted)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 4)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}
#endif
