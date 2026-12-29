#if os(iOS)
import SwiftUI

/// Artist page: a round hero, the artist's origin + bio (Wikipedia via MusicBrainz, then Genius /
/// Bandcamp band page), the albums you own by them, and — when you own nothing — their Bandcamp
/// discography so you can preview & buy. Always pushed on a navigation stack: on the tab's stack
/// by `RootView_iOS` (`state.openedArtist` — Now Playing, credit, wishlist and friend album
/// pages), or on top of the album page it was opened from.
struct ArtistDetailView: View {
    let artist: String
    /// A Bandcamp album URL by this artist from the page you came from, to find the bio and
    /// discography when you own nothing by them.
    var sourceURL: String? = nil
    @EnvironmentObject var state: AppState
    @EnvironmentObject var player: PlayerEngine
    @Environment(\.palette) private var p
    @Environment(\.openURL) private var openURL

    @State private var bio: ArtistBio?
    @State private var bioLoading = true
    @State private var discography: [Album] = []
    @State private var discoLoading = false
    @State private var route: ExternalRoute?
    @State private var pushedAlbum: SheetAlbumRoute?
    @State private var pushedArtist: SheetArtistRoute?
    @Environment(\.creditLeave) private var creditLeave

    @Environment(\.pageMargin) private var pageMargin

    private func matches(_ name: String) -> Bool {
        name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            == artist.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    /// Every album by this artist in the library (case-insensitive, trimmed match), newest first.
    private var albums: [Album] {
        state.albums.filter { matches($0.artist) }
            .sorted { ($0.dateAdded ?? .distantPast) > ($1.dateAdded ?? .distantPast) }
    }

    private var location: String? { ArtistLocationStore.shared.location(forArtist: artist) }

    /// The playing track, if it's by this artist — a cover + Bandcamp source even with nothing owned.
    private var nowPlayingHere: Track? {
        guard let t = player.current, matches(t.artist) else { return nil }
        return t
    }
    /// Any known Bandcamp album URL for this artist — used to fetch the bio + discography. The
    /// entry point may hand one in (`sourceURL`), e.g. the album page you came from.
    private var sourceItemURL: String? {
        albums.first(where: { $0.bandcampItemURL != nil })?.bandcampItemURL
            ?? sourceURL
            ?? nowPlayingHere?.previewSourceURL
            ?? state.wishlist.first(where: { matches($0.artist) })?.bandcampItemURL
    }
    private var heroURL: URL? { albums.first?.artworkURL ?? nowPlayingHere?.artworkURL ?? discography.first?.artworkURL }
    private var buyURL: URL? {
        (nowPlayingHere?.previewSourceURL ?? sourceItemURL).flatMap { URL(string: $0) }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Space.s5) {
                header
                if let loc = location {
                    Label(loc, systemImage: "mappin.and.ellipse")
                        .scaledFont(14).foregroundStyle(p.muted)
                }
                bioSection
                if !albums.isEmpty { albumsSection(albums, title: "In your library", owned: true) }
                discoSection
            }
            .padding(.horizontal, pageMargin)
            .padding(.bottom, 120)   // clear the mini-player
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .scrollIndicators(.hidden)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .cabinPage()
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            // The artist's share card (Bandcamp photo, releases in your library, plays).
            if !albums.isEmpty {
                ToolbarItem(placement: .topBarTrailing) {
                    Button { ShareCardPresenter.present(.artist(artist), state: state, palette: p) } label: {
                        Label("Share", systemImage: "square.and.arrow.up")
                    }
                }
            }
        }
        // A tapped discography album pushes the external album page on the same stack.
        .navigationDestination(item: $route) { r in
            ExternalAlbumDetailView(album: r.album, note: "On Bandcamp").environment(\.palette, p)
        }
        .sheetPushes(album: $pushedAlbum, artist: $pushedArtist)
        .task(id: artist) { await load() }
    }

    private func load() async {
        bio = nil; bioLoading = true
        discography = []
        async let bioTask = ArtistBioService.bio(
            artist: artist, ownedAlbumTitles: albums.map(\.title),
            bandcampItemURL: sourceItemURL, identity: state.identity)
        // Only fetch the Bandcamp discography when you own nothing by this artist (that's the empty case).
        if albums.isEmpty, let url = sourceItemURL {
            discoLoading = true
            discography = await state.artistDiscography(fromItemURL: url, artist: artist)
            discoLoading = false
        }
        bio = await bioTask
        bioLoading = false
    }

    // MARK: Header

    private var header: some View {
        VStack(alignment: .leading, spacing: Space.s4) {
            hero
                .frame(width: 128, height: 128)
                .clipShape(Circle())
                .heroShadow()
            Text(artist).font(.uiPageTitle.weight(.bold)).kerning(-0.6)
                .fixedSize(horizontal: false, vertical: true)
            if !albums.isEmpty {
                HStack(spacing: Space.s3) {
                    Text("\(albums.count) album\(albums.count == 1 ? "" : "s") in your library")
                        .scaledFont(13).foregroundStyle(p.muted)
                    Button { if let first = albums.first { state.play(first, on: player) } } label: {
                        Label("Play", systemImage: "play.fill").scaledFont(14, weight: .bold)
                    }
                    .buttonStyle(.glassProminent).tint(p.text).foregroundStyle(p.accentInk)
                }
            } else if let url = buyURL {
                // Nothing owned — nudge toward supporting them on Bandcamp.
                VStack(alignment: .leading, spacing: Space.s3) {
                    Text("Not in your library yet").scaledFont(13).foregroundStyle(p.muted)
                    Button { openURL(url) } label: {
                        Label("Buy on Bandcamp", systemImage: "bag.fill")
                            .scaledFont(14, weight: .bold)
                    }
                    .buttonStyle(.glassProminent).tint(p.text).foregroundStyle(p.accentInk)
                }
            }
        }
        .padding(.top, Space.s7)
    }

    /// Round hero image: a library album cover, else the playing track's art, else a placeholder.
    @ViewBuilder private var hero: some View {
        if let cover = albums.first {
            AlbumArt(album: cover, corner: 500)
        } else if let url = heroURL {
            CachedRemoteImage(url: url) { heroPlaceholder }
        } else {
            heroPlaceholder
        }
    }

    private var heroPlaceholder: some View {
        Circle().fill(p.glassFill)
            .overlay(Image(systemName: "music.mic").scaledFont(40).foregroundStyle(p.muted2))
    }

    // MARK: Bio

    @ViewBuilder private var bioSection: some View {
        if let bio, !bio.text.isEmpty {
            VStack(alignment: .leading, spacing: Space.s2) {
                Text(bio.text).font(.uiBody).foregroundStyle(p.text.opacity(0.9))
                    .fixedSize(horizontal: false, vertical: true)
                if let src = bio.sourceURL, let url = URL(string: src) {
                    Link("Read more on \(bio.sourceName)", destination: url)
                        .scaledFont(13).foregroundStyle(p.accent)
                } else {
                    Text("Source: \(bio.sourceName)").scaledFont(12).foregroundStyle(p.muted2)
                }
            }
        } else if bioLoading {
            OrbLoadingRow(text: "Finding artist…", size: 48)
        }
        // No bio + not loading: stay silent (the discography/buy CTA carries the page).
    }

    // MARK: Albums

    /// Owned library albums (open the library page) or Bandcamp discography (push the external page).
    private func albumsSection(_ list: [Album], title: String, owned: Bool) -> some View {
        VStack(alignment: .leading, spacing: Space.s3) {
            SectionTitle(title)
            CoverGridStack(list) { album in
                Button { owned ? openOwned(album) : (route = ExternalRoute(album: album)) } label: {
                    GridCover(album: album, subtitle: album.year)
                }.buttonStyle(.soft(hover: 1.0, press: Press.large, brighten: 0))
                .nativeContextMenu { albumMenuItems(for: album, state: state, player: player) }
            }
        }
    }

    @ViewBuilder private var discoSection: some View {
        if !discography.isEmpty {
            albumsSection(discography, title: "Discography", owned: false)
        } else if discoLoading {
            OrbLoadingRow(text: "Loading discography…", size: 48)
        }
    }

    /// Library album: push it on top of this page (in a sheet or on a tab), so Back comes straight
    /// back here — the artist page is never closed under it.
    private func openOwned(_ album: Album) {
        pushedAlbum = SheetAlbumRoute(id: album.id)
    }
}

#endif
