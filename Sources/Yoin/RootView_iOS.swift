#if os(iOS)
import SwiftUI

/// Native iOS shell. A `TabView` of the collection screens (each in its own
/// `NavigationStack`), with album detail, now-playing, search and the queue
/// presented as covers/sheets. Reuses the same screen views + `AppState` the
/// macOS window uses; only the chrome is iOS-native.
struct RootView_iOS: View {
    @EnvironmentObject var state: AppState
    @EnvironmentObject var player: PlayerEngine

    var body: some View {
        let p = Palette(scheme: state.scheme)
        TabView(selection: screenSelection) {
            Tab("Crate", systemImage: "square.stack.3d.up.fill", value: AppState.Screen.crate) {
                screen("Crate") { CrateView() }
            }
            Tab("Grid", systemImage: "square.grid.2x2.fill", value: AppState.Screen.grid) {
                screen("Grid") { GridView() }
            }
            Tab("Artists", systemImage: "music.mic", value: AppState.Screen.artists) {
                screen("Artists") { ArtistsView() }
            }
            Tab("Playlists", systemImage: "music.note.list", value: AppState.Screen.playlists) {
                screen("Playlists") { PlaylistsView() }
            }
            Tab("Settings", systemImage: "gearshape.fill", value: AppState.Screen.settings) {
                NavigationStack { SettingsView() }
            }
        }
        .tint(p.text)
        .environment(\.palette, p)
        .safeAreaInset(edge: .bottom) {
            if player.current != nil {
                MiniNowPlayingBar()
                    .environment(\.palette, p)
                    .padding(.horizontal, Space.s4)
                    .padding(.bottom, Space.s2)
            }
        }
        .fullScreenCover(isPresented: albumDetailShown) {
            AlbumDetailView(album: state.openedAlbum ?? .placeholder)
                .environment(\.palette, p)
        }
        .fullScreenCover(isPresented: $player.expanded) {
            NowPlayingView().environment(\.palette, p)
        }
        .fullScreenCover(isPresented: $state.searchOpen) {
            SearchOverlay().environment(\.palette, p)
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
        // The app-styled long-press menu (album actions, add-to-playlist submenu).
        .overlay { ContextMenuLayer().environment(\.palette, p) }
        .animation(.spring(response: 0.35, dampingFraction: 0.85), value: state.notice)
    }

    /// Wrap a collection screen in a nav stack + shared toolbar (search / connect).
    @ViewBuilder
    private func screen<Content: View>(_ title: String, @ViewBuilder _ content: () -> Content) -> some View {
        NavigationStack {
            content()
                .navigationTitle(title)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .topBarLeading) {
                        if !state.isConnected {
                            Button("Connect") { state.connect() }
                        }
                    }
                    ToolbarItem(placement: .topBarTrailing) {
                        Button { state.searchOpen = true } label: {
                            Image(systemName: "magnifyingglass")
                        }
                    }
                }
        }
    }

    // MARK: - Bindings bridging AppState's overlay flags to iOS presentation

    /// Tabs cover crate/grid/artists/playlists/settings; recap (a macOS-only screen
    /// today) maps onto settings so selection stays valid.
    private var screenSelection: Binding<AppState.Screen> {
        Binding(
            get: { state.screen == .recap ? .settings : state.screen },
            set: { state.screen = $0 }
        )
    }

    private var albumDetailShown: Binding<Bool> {
        Binding(
            get: { state.openedAlbumID != nil },
            set: { if !$0 { state.openedAlbumID = nil } }
        )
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

/// Compact now-playing bar shown above the tab bar. Tap to expand to Now Playing.
private struct MiniNowPlayingBar: View {
    @EnvironmentObject var player: PlayerEngine
    @Environment(\.palette) private var p

    private var track: Track? { player.current }

    var body: some View {
        HStack(spacing: Space.s3) {
            artwork.frame(width: 40, height: 40)
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))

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
        .padding(.horizontal, Space.s3).padding(.vertical, Space.s2)
        .glass(glow: false)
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
#endif
