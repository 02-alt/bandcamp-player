#if os(iOS)
import SwiftUI

/// The Search tab: your whole library as a cover grid (two across on a phone, the Mac's columns on
/// iPad), in the Library's sort order; sorted by Artist it groups into per-artist sections, each
/// led by a big title (the old Artists view, folded in). Typing in the search field narrows it in
/// place to your own artists, albums, songs and credited people. Pull down to re-sync.
struct SearchGrid: View {
    @EnvironmentObject var state: AppState
    @EnvironmentObject var player: PlayerEngine
    @Environment(\.palette) private var p
    @Environment(\.pageMargin) private var pageMargin
    let query: String
    /// The Search tab's zoom namespace: a tapped cover is the album page's zoom source.
    var coverNS: Namespace.ID

    @State private var width: CGFloat = 0
    /// A pull-to-sync is running: the "Syncing with Bandcamp…" line shows under the spinner.
    @State private var pullSyncing = false

    var body: some View {
        // The whole library (not the crate's filter), in the shared sort order.
        let albums = state.sortedLibrary   // cached; re-sorted only when the library or sort changes
        let q = query.trimmingCharacters(in: .whitespaces)
        ScrollView {
            if pullSyncing {
                Label("Syncing with Bandcamp…", systemImage: "arrow.triangle.2.circlepath")
                    .font(.uiSubheadline.weight(.medium))
                    .foregroundStyle(p.muted)
                    .frame(maxWidth: .infinity)
                    .padding(.top, Space.s2)
                    .transition(.opacity)
            }
            Group {
                if state.albums.isEmpty {
                    ContentUnavailableView(state.isConnected ? "No music yet" : "Your library lives here",
                                           systemImage: "square.grid.2x2",
                                           description: Text(state.isConnected
                                                ? "Albums from your Bandcamp collection will appear here once they sync."
                                                : "Log in to Bandcamp to bring in the music you own."))
                        .padding(.top, Space.s7)
                } else if !q.isEmpty {
                    LibrarySearchResults(query: q, width: width, coverNS: coverNS)
                } else if state.sort == .artist {
                    groupedGrid(albums)
                } else {
                    let g = CoverGrid.columns(for: width)
                    LazyVGrid(columns: g.columns, alignment: .leading, spacing: CoverGrid.rowSpacing(for: width)) {
                        ForEach(albums) { cell($0) }
                    }
                    .padding(.top, Space.s4)
                }
            }
            .measureWidth { width = $0 }
            .padding(.horizontal, pageMargin)
            .padding(.bottom, Space.s6)
        }
        .scrollIndicators(.hidden)
        // Pull down to re-sync with Bandcamp. UIScrollView's own physics give the rubber band
        // (c ≈ 0.55), the threshold and the critically damped settle back, holding open while it
        // syncs.
        .modifier(PullToSync(enabled: state.isConnected) { await pullSync() })
        // The non-gesture path (Settings has the same as a button).
        .accessibilityAction(named: "Sync with Bandcamp") { Task { await pullSync() } }
        .task { if state.isConnected { Task { await state.buildFriendOwnership() } } }
    }

    private func pullSync() async {
        guard state.isConnected, !pullSyncing else { return }
        // Called the moment the pull crosses its threshold, finger still down: the commit tick.
        Haptics.threshold()
        withAnimation(.easeOut(duration: 0.2)) { pullSyncing = true }
        await state.pullSyncBandcamp()
        withAnimation(.easeOut(duration: 0.2)) { pullSyncing = false }
    }

    private func cell(_ album: Album) -> some View {
        Button { state.openAlbumFromCover(album.id, from: .search) } label: {
            GridCover(album: album, owners: state.owners(of: album))
        }
        .buttonStyle(.soft(press: Press.large))
        .albumMorphSource(album.id, scope: .search, morph: state.albumMorph, corner: CoverGrid.corner,
                           shadowOpacity: AlbumMorph.opacity(0.3, p), radius: 14, y: 10, square: true)
        .nativeContextMenu { albumMenuItems(for: album, state: state, player: player) }
    }

    /// Albums already sorted by artist, split into consecutive per-artist groups.
    private func artistGroups(_ albums: [Album]) -> [(name: String, albums: [Album])] {
        var groups: [(name: String, albums: [Album])] = []
        for album in albums {
            if groups.last?.name == album.artist {
                groups[groups.count - 1].albums.append(album)
            } else {
                groups.append((name: album.artist, albums: [album]))
            }
        }
        return groups
    }

    /// Grid grouped by artist, each section led by a big Apple-Music-style title (the folded-in
    /// Artists view). Headers scroll with the content rather than pinning.
    private func groupedGrid(_ albums: [Album]) -> some View {
        let g = CoverGrid.columns(for: width)
        return LazyVGrid(columns: g.columns, alignment: .leading, spacing: CoverGrid.rowSpacing(for: width)) {
            ForEach(Array(artistGroups(albums).enumerated()), id: \.offset) { index, group in
                Section {
                    ForEach(group.albums) { cell($0) }
                } header: {
                    artistHeader(group.name, first: index == 0)
                }
            }
        }
    }

    private func artistHeader(_ name: String, first: Bool) -> some View {
        Button { state.openedArtist = name } label: {
            HStack(spacing: 6) {
                Text(name)
                    .font(.uiTitle.weight(.bold)).kerning(-0.3)
                    .foregroundStyle(p.text)
                    .lineLimit(1)
                Image(systemName: "chevron.right").font(.uiSubheadline.weight(.bold))
                    .foregroundStyle(p.muted2)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(.top, first ? Space.s4 : Space.s6)
        .padding(.bottom, Space.s1)
        .accessibilityAddTraits(.isHeader)
        .accessibilityHint("Opens the artist")
        .contextMenu {
            Button { state.startRadioForArtist(name, on: player) } label: {
                Label("Start Radio", systemImage: "dot.radiowaves.left.and.right")
            }
        }
    }
}
/// The Search tab's results while typing, Apple-Music-library style but only ever your own collection: artists,
/// albums, songs (tracklists already on the phone) and the people in your credits. No catalog,
/// no browse sections: Cabin searches what you own.
struct LibrarySearchResults: View {
    let query: String
    let width: CGFloat
    /// The album pages' zoom namespace.
    var coverNS: Namespace.ID
    @EnvironmentObject var state: AppState
    @EnvironmentObject var player: PlayerEngine
    @Environment(\.palette) private var p

    private var q: String { query.trimmingCharacters(in: .whitespaces) }

    private var albumHits: [Album] {
        var seen = Set<String>()
        return state.albums.filter {
            ($0.title.localizedCaseInsensitiveContains(q) || $0.artist.localizedCaseInsensitiveContains(q))
                && seen.insert($0.dedupeKey).inserted
        }
    }

    /// Artists whose name matches, with how many albums of theirs you own and one cover.
    private var artistHits: [(name: String, count: Int, cover: Album)] {
        var order: [String] = []
        var byName: [String: (count: Int, cover: Album)] = [:]
        for a in state.albums where a.artist.localizedCaseInsensitiveContains(q) {
            if let e = byName[a.artist] { byName[a.artist] = (e.count + 1, e.cover) }
            else { byName[a.artist] = (1, a); order.append(a.artist) }
        }
        return order.prefix(6).compactMap { n in byName[n].map { (n, $0.count, $0.cover) } }
    }

    var body: some View {
        let artists = artistHits, albums = albumHits
        let songs = state.librarySongs(matching: q).map { (key: "\($0.album.id)-\($0.index)", album: $0.album, index: $0.index, track: $0.track) }
        VStack(alignment: .leading, spacing: Space.s5) {
            if !artists.isEmpty {
                section("Artists") {
                    ForEach(artists, id: \.name) { a in
                        Button { state.openedArtist = a.name } label: {
                            row(title: a.name, subtitle: a.count == 1 ? "1 album" : "\(a.count) albums") {
                                AlbumArt(album: a.cover, corner: 0).clipShape(Circle())
                            }
                        }
                        .buttonStyle(RowPressStyle())
                        .accessibilityHint("Opens the artist")
                    }
                }
            }
            if !albums.isEmpty {
                section("Albums") {
                    let g = CoverGrid.columns(for: width)
                    LazyVGrid(columns: g.columns, alignment: .leading, spacing: CoverGrid.rowSpacing(for: width)) {
                        ForEach(albums) { album in
                            Button { state.openAlbumFromCover(album.id, from: .search) } label: {
                                GridCover(album: album, owners: state.owners(of: album))
                            }
                            .buttonStyle(.soft(press: Press.large))
                            .albumMorphSource(album.id, scope: .search, morph: state.albumMorph, corner: CoverGrid.corner,
                                               shadowOpacity: AlbumMorph.opacity(0.3, p), radius: 14, y: 10, square: true)
                            .nativeContextMenu { albumMenuItems(for: album, state: state, player: player) }
                        }
                    }
                }
            }
            if !songs.isEmpty {
                section("Songs") {
                    ForEach(songs, id: \.key) { s in
                        Button { state.play(s.album, on: player, startAt: s.index) } label: {
                            row(title: s.track.title, subtitle: "\(s.album.title) · \(s.album.artist)") {
                                AlbumArt(album: s.album, corner: 6)
                            }
                        }
                        .buttonStyle(RowPressStyle())
                        .accessibilityHint("Plays the song")
                        .contextMenu {
                            Button { state.openedAlbumID = s.album.id } label: {
                                Label("Go to Album", systemImage: "square.stack")
                            }
                        }
                    }
                }
            }
            CreditPeopleSearchSection(query: q)
            if artists.isEmpty && albums.isEmpty && songs.isEmpty && CreditIndex.shared.search(q).isEmpty {
                ContentUnavailableView.search(text: q)
                    .padding(.top, Space.s6)
            }
        }
        .padding(.top, Space.s4)
    }

    private func section<C: View>(_ title: String, @ViewBuilder _ content: () -> C) -> some View {
        VStack(alignment: .leading, spacing: Space.s2) {
            Text(title).font(.uiTitle3.weight(.bold)).foregroundStyle(p.text)
                .accessibilityAddTraits(.isHeader)
            content()
        }
    }

    private func row<Art: View>(title: String, subtitle: String, @ViewBuilder art: () -> Art) -> some View {
        HStack(spacing: Space.s3) {
            art().frame(width: 48, height: 48)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.uiBody.weight(.semibold)).foregroundStyle(p.text).lineLimit(1)
                Text(subtitle).font(.uiSubheadline).foregroundStyle(p.muted).lineLimit(1)
            }
            Spacer(minLength: 0)
        }
        .frame(minHeight: 56)
        .contentShape(Rectangle())
    }
}
/// `.refreshable` only when there's something to sync with (a pull otherwise just shows search).
private struct PullToSync: ViewModifier {
    let enabled: Bool
    let action: @Sendable () async -> Void
    func body(content: Content) -> some View {
        if enabled { content.refreshable(action: action) } else { content }
    }
}
#endif
