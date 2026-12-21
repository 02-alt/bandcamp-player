import SwiftUI
import AppKit
import CabinCore

/// Artist page. The releases shown are derived from albums you already have (library +
/// wishlist); the bio is the same one First Listen fetches (`ArtistBioService`), shown inline
/// instead of only linking out to Bandcamp.
struct ArtistView: View {
    let name: String
    @EnvironmentObject var state: AppState
    @EnvironmentObject var player: PlayerEngine
    @Environment(\.palette) private var p

    @State private var bio: ArtistBio? = nil
    @State private var bioLoaded = false

    /// The artist's Bandcamp releases you don't already own or wishlist — scraped once, then
    /// stored as ready-to-open `Album`s (stable ids, so the grid doesn't churn on every render).
    @State private var moreAlbums: [Album] = []
    @State private var discoLoaded = false
    @State private var discoLoading = false

    @State private var gridWidth: CGFloat = 1084
    private var grid: (columns: [GridItem], spacing: CGFloat) { CoverGrid.columns(for: gridWidth) }

    private var library: [Album] { state.libraryAlbums(byArtist: name) }
    private var wished: [Album] { state.wishlistAlbums(byArtist: name) }

    /// Best-effort band page URL, taken from the host of any owned Bandcamp item URL
    /// (e.g. `https://artist.bandcamp.com/album/…` → `https://artist.bandcamp.com`).
    private var bandcampURL: URL? {
        for a in library + wished {
            if let s = a.bandcampItemURL, let u = URL(string: s), let host = u.host {
                return URL(string: "https://\(host)")
            }
        }
        return nil
    }

    private var subtitle: String {
        var parts: [String] = []
        if !library.isEmpty { parts.append("\(library.count) album\(library.count == 1 ? "" : "s") in your library") }
        if !wished.isEmpty { parts.append("\(wished.count) on your wishlist") }
        return parts.joined(separator: " · ")
    }

    var body: some View {
        ZStack(alignment: .top) {
            // Transparent so RootView's ambient shows through (no black block). MainPanel hides the
            // content below while this is up. RootView already provides the cover-tinted ambient, so
            // no second wash here (doubling it would wash out muted text below the WCAG AA floor).
            Color.clear.ignoresSafeArea()

            VStack(alignment: .leading, spacing: Space.s6) {
                header
                Divider().overlay(p.edgeSoft)
                ScrollView {
                    VStack(alignment: .leading, spacing: Space.s7) {
                        if bio?.text.isEmpty == false { aboutSection }
                        if !library.isEmpty { librarySection }
                        if !wished.isEmpty { wishlistSection }
                        moreSection
                        if library.isEmpty && wished.isEmpty && moreAlbums.isEmpty && !discoLoading { empty }
                    }
                    .padding(.top, Space.s2)
                    BottomRoom(height: Space.s7 + state.playerBarHeight)
                }
                .runsUnderPlayer()
                .scrollIndicators(.never)
                // Runs to the player bar and scrolls behind it, like every other page.
                .pageBleed()
                .measureWidth { gridWidth = $0 }
            }
            .padding(.horizontal, Space.page)
            .padding(.top, Space.s4)   // Back sits in the title-bar row above
        }
        // Flat, full-bleed screen (see AlbumDetailView) — no rounded card corners.
        .clipShape(Rectangle())
        .task(id: name) { await loadBio() }
        .task(id: name) { await loadDiscography() }
    }

    private func loadBio() async {
        guard !bioLoaded else { return }
        bioLoaded = true
        bio = await ArtistBioService.bio(artist: name, ownedAlbumTitles: library.map(\.title))
    }

    /// Scrape the artist's Bandcamp discography once, keep only what you don't already own or
    /// wishlist, and stash it as openable `Album`s. Needs a band page URL (derived from an owned/
    /// wishlisted item) — artists that only exist as local imports have none, so this no-ops.
    private func loadDiscography() async {
        guard !discoLoaded, let band = bandcampURL?.absoluteString else { return }
        discoLoaded = true
        discoLoading = true
        defer { discoLoading = false }
        let items = await state.artistDiscography(bandURL: band, fallbackArtist: name)
        let owned = ownedKeys
        moreAlbums = items
            .filter { item in Self.urlKey(item.pageURL).map { !owned.contains($0) } ?? true }
            .map(album(from:))
    }

    /// Item URLs already in your library or wishlist, normalised (host + path, lowercased) so a
    /// scraped `/album/slug` matches the owned canonical URL and isn't shown twice.
    private var ownedKeys: Set<String> {
        Set((library + wished).compactMap { Self.urlKey($0.bandcampItemURL) })
    }

    private static func urlKey(_ s: String?) -> String? {
        guard let s, let c = URLComponents(string: s), let host = c.host else { return nil }
        var path = c.path
        if path.hasSuffix("/") { path.removeLast() }
        return (host + path).lowercased()
    }

    /// A read-only, buyable `Album` for a scraped discography release (preview + Buy on Bandcamp).
    private func album(from item: BCDiscographyItem) -> Album {
        Album(title: item.title, artist: item.artist, year: "", format: "Bandcamp",
              lossless: true, g0: 0.30, g1: 0.09, artworkURL: item.artworkURL,
              source: .bandcamp, bandcampItemURL: item.pageURL)
    }

    private var aboutSection: some View {
        VStack(alignment: .leading, spacing: Space.s3) {
            SectionTitle("About")
            Text(bio?.text ?? "")
                .font(.system(size: 14)).foregroundStyle(p.muted)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
            if let b = bio, !b.text.isEmpty {
                Button {
                    if let s = b.sourceURL, let u = URL(string: s) { NSWorkspace.shared.open(u) }
                } label: {
                    Text("via \(b.sourceName)").font(.uiSubheadline.weight(.medium))
                        .foregroundStyle(p.muted2).underline(b.sourceURL != nil)
                }
                .buttonStyle(.plain).disabled(b.sourceURL == nil)
            }
        }
        .frame(maxWidth: 720, alignment: .leading)
    }

    private var header: some View {
        HStack(alignment: .center, spacing: Space.s4) {
            VStack(alignment: .leading, spacing: 2) {
                Text("ARTIST").font(.uiSubheadline).kerning(1).foregroundStyle(p.muted2)
                Text(name).font(.uiPageTitle.weight(.bold)).kerning(-0.6)
                    .foregroundStyle(p.text).lineLimit(1).truncationMode(.tail)
                if !subtitle.isEmpty {
                    Text(subtitle).font(.uiBody).foregroundStyle(p.muted)
                }
            }
            Spacer(minLength: Space.s3)
            HStack(spacing: Space.s2) {
                if !library.isEmpty {
                    pill("Start radio", systemImage: "dot.radiowaves.left.and.right") {
                        state.startRadioForArtist(name, on: player)
                    }
                    pill("Only \(name)", systemImage: "person.crop.circle") {
                        state.startOnlyArtistRadio(name, on: player)
                    }
                }
                if let url = bandcampURL {
                    pill("Bandcamp", systemImage: "safari") { NSWorkspace.shared.open(url) }
                }
            }
        }
    }

    private var librarySection: some View {
        VStack(alignment: .leading, spacing: Space.s3) {
            SectionTitle("In Your Library")
            LazyVGrid(columns: grid.columns, alignment: .leading, spacing: grid.spacing) {
                ForEach(library) { AlbumCard(album: $0) }
            }
        }
    }

    private var wishlistSection: some View {
        VStack(alignment: .leading, spacing: Space.s3) {
            SectionTitle("On Your Wishlist")
            LazyVGrid(columns: grid.columns, alignment: .leading, spacing: grid.spacing) {
                ForEach(wished) { WishlistCard(album: $0) }
            }
        }
    }

    /// The artist's other Bandcamp releases — preview + buy. Self-hides when there's nothing to
    /// show and nothing loading (e.g. no band page URL, or you already own everything).
    @ViewBuilder private var moreSection: some View {
        if discoLoading || !moreAlbums.isEmpty {
            VStack(alignment: .leading, spacing: Space.s3) {
                SectionTitle("More on Bandcamp")
                if moreAlbums.isEmpty && discoLoading {
                    HStack(spacing: Space.s3) {
                        ProgressView().controlSize(.small)
                        Text("Finding more from \(name)…")
                            .font(.uiBody).foregroundStyle(p.muted)
                    }
                    .padding(.vertical, Space.s2)
                } else {
                    Text("Not in your library yet — preview, then buy to support the artist.")
                        .font(.uiCallout).foregroundStyle(p.muted2)
                    LazyVGrid(columns: grid.columns, alignment: .leading, spacing: grid.spacing) {
                        ForEach(moreAlbums) { WishlistCard(album: $0) }
                    }
                }
            }
        }
    }

    /// Only reachable if the artist's albums were removed after opening the page.
    private var empty: some View {
        VStack(spacing: Space.s3) {
            Image(systemName: "music.mic").font(.uiLargeTitle).foregroundStyle(p.muted2)
            Text("No albums by \(name) in your library or wishlist.")
                .font(.uiBody).foregroundStyle(p.muted).multilineTextAlignment(.center)
            if let url = bandcampURL {
                pill("Open on Bandcamp", systemImage: "safari") { NSWorkspace.shared.open(url) }
            }
        }
        .frame(maxWidth: .infinity, minHeight: 240)
    }

    private func pill(_ title: String, systemImage: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Image(systemName: systemImage).font(.uiCallout)
                Text(title).font(.uiBody.weight(.semibold))
            }
        }
        .modifier(GlassButton())
        .controlSize(.large)
    }
}
