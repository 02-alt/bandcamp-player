#if os(iOS)
import SwiftUI

/// Full-screen artist page: a round hero, the artist's origin + bio (Wikipedia via MusicBrainz,
/// then Genius / Bandcamp band page), the albums you own by them, and — when you own nothing —
/// their Bandcamp discography so you can preview & buy. Driven by `state.openedArtist`; presented
/// as a full-screen cover in `RootView_iOS` (Now Playing artist tap, Artists grid, album pages).
struct ArtistDetailView: View {
    let artist: String
    @EnvironmentObject var state: AppState
    @EnvironmentObject var player: PlayerEngine
    @Environment(\.palette) private var p
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL

    @State private var bio: ArtistBio?
    @State private var bioLoading = true
    @State private var discography: [Album] = []
    @State private var discoLoading = false
    @State private var route: ExternalRoute?

    private let columns = [GridItem(.adaptive(minimum: 150), spacing: Space.s4)]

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
    /// entry point may hand one in (`openedArtistSourceURL`), e.g. the album page you came from.
    private var sourceItemURL: String? {
        albums.first(where: { $0.bandcampItemURL != nil })?.bandcampItemURL
            ?? state.openedArtistSourceURL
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
                        .font(.system(size: 14)).foregroundStyle(p.muted)
                }
                bioSection
                if !albums.isEmpty { albumsSection(albums, title: "IN YOUR LIBRARY", owned: true) }
                discoSection
            }
            .padding(.horizontal, Space.s5)
            .padding(.bottom, 120)   // clear the mini-player
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .scrollIndicators(.hidden)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(p.page.ignoresSafeArea())
        .overlay(alignment: .topTrailing) { closeButton }
        // A tapped discography album opens the external album page as a cover over this one
        // (a NavigationStack here rendered at a constrained width inside the full-screen cover).
        .fullScreenCover(item: $route) { r in
            ExternalAlbumCover(album: r.album)
                .environment(\.palette, p)
        }
        #if os(iOS)
        .previewWallHost(state, active: route == nil)
        #endif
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
                .shadow(color: .black.opacity(0.35), radius: 18, y: 12)
            Text(artist).font(.system(size: 30, weight: .bold)).kerning(-0.5)
                .fixedSize(horizontal: false, vertical: true)
            if !albums.isEmpty {
                HStack(spacing: Space.s3) {
                    Text("\(albums.count) album\(albums.count == 1 ? "" : "s") in your library")
                        .font(.system(size: 13)).foregroundStyle(p.muted)
                    Button { if let first = albums.first { state.play(first, on: player) } } label: {
                        HStack(spacing: 6) {
                            Image(systemName: "play.fill").font(.system(size: 12, weight: .bold))
                            Text("Play").font(.system(size: 14, weight: .bold))
                        }
                        .foregroundStyle(p.accentInk)
                        .padding(.vertical, 8).padding(.horizontal, Space.s4)
                        .background(Capsule().fill(p.accent))
                    }.buttonStyle(.soft)
                }
            } else if let url = buyURL {
                // Nothing owned — nudge toward supporting them on Bandcamp.
                VStack(alignment: .leading, spacing: Space.s3) {
                    Text("Not in your library yet").font(.system(size: 13)).foregroundStyle(p.muted)
                    Button { openURL(url) } label: {
                        Label("Buy on Bandcamp", systemImage: "bag.fill")
                            .font(.system(size: 14, weight: .bold)).foregroundStyle(p.accentInk)
                            .padding(.vertical, 8).padding(.horizontal, Space.s4)
                            .background(Capsule().fill(p.accent))
                    }.buttonStyle(.soft)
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
            .overlay(Image(systemName: "music.mic").font(.system(size: 40)).foregroundStyle(p.muted2))
    }

    // MARK: Bio

    @ViewBuilder private var bioSection: some View {
        if let bio, !bio.text.isEmpty {
            VStack(alignment: .leading, spacing: Space.s2) {
                Text(bio.text).font(.system(size: 15)).foregroundStyle(p.text.opacity(0.9))
                    .fixedSize(horizontal: false, vertical: true)
                if let src = bio.sourceURL, let url = URL(string: src) {
                    Link("Read more on \(bio.sourceName)", destination: url)
                        .font(.system(size: 13)).foregroundStyle(p.accent)
                } else {
                    Text("Source: \(bio.sourceName)").font(.system(size: 12)).foregroundStyle(p.muted2)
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
            Text(title).font(.system(size: 13, weight: .bold)).kerning(1).foregroundStyle(p.muted2)
            LazyVGrid(columns: columns, alignment: .leading, spacing: Space.s5) {
                ForEach(list) { album in
                    Button { owned ? openOwned(album) : (route = ExternalRoute(album: album)) } label: {
                        VStack(alignment: .leading, spacing: Space.s2) {
                            AlbumArt(album: album)
                                .aspectRatio(1, contentMode: .fit)
                                .shadow(color: .black.opacity(0.25), radius: 10, y: 6)
                            Text(album.title).font(.system(size: 13, weight: .semibold))
                                .foregroundStyle(p.text).lineLimit(1)
                            if !album.year.isEmpty {
                                Text(album.year).font(.system(size: 12)).foregroundStyle(p.muted)
                            }
                        }
                    }.buttonStyle(.soft(hover: 1.0, press: Press.large, brighten: 0))
                    .nativeContextMenu { albumMenuItems(for: album, state: state, player: player) }
                }
            }
        }
    }

    @ViewBuilder private var discoSection: some View {
        if !discography.isEmpty {
            albumsSection(discography, title: "DISCOGRAPHY", owned: false)
        } else if discoLoading {
            OrbLoadingRow(text: "Loading discography…", size: 48)
        }
    }

    // MARK: Chrome

    private var closeButton: some View {
        Button { dismiss() } label: {
            Image(systemName: "xmark").font(.system(size: 15, weight: .semibold))
                .foregroundStyle(p.text).frame(width: 36, height: 36)
                .background(Circle().fill(p.glassFill))
                .overlay(Circle().strokeBorder(p.edgeSoft, lineWidth: 1))
        }
        .buttonStyle(.soft)
        .padding(.trailing, Space.s4).padding(.top, Space.s4)
    }

    private func openOwned(_ album: Album) {
        // Library album: request it, then dismiss so it pushes onto the tab stack beneath.
        state.openedAlbumID = album.id
        dismiss()
    }
}

/// The external (not-owned) album page shown over the artist page — a full-width cover with a
/// back button (ExternalAlbumDetailView is a plain ScrollView, so it fills the screen here; a
/// NavigationStack inside a full-screen cover renders at a constrained width on iOS 26).
private struct ExternalAlbumCover: View {
    let album: Album
    @Environment(\.palette) private var p
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        ExternalAlbumDetailView(album: album, note: "On Bandcamp")
            .environment(\.palette, p)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(p.page.ignoresSafeArea())
            .overlay(alignment: .topLeading) {
                Button { dismiss() } label: {
                    Image(systemName: "chevron.left").font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(p.text).frame(width: 36, height: 36)
                        .background(Circle().fill(p.glassFill))
                        .overlay(Circle().strokeBorder(p.edgeSoft, lineWidth: 1))
                }
                .buttonStyle(.soft)
                .padding(.leading, Space.s4).padding(.top, Space.s4)
            }
    }
}
#endif
