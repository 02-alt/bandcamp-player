import SwiftUI
import AVFoundation
import CabinCore

/// Full album screen — cover, info, actions, and the tracklist.
struct AlbumDetailView: View {
    /// Re-render on live window resizes (this view reads the raw size) — see AppState.window.
    @EnvironmentObject private var windowMetrics: WindowMetrics
    let album: Album
    @EnvironmentObject var state: AppState
    @EnvironmentObject var player: PlayerEngine
    @ObservedObject private var artistLoc = ArtistLocationStore.shared
    @Environment(\.palette) private var p

    @State private var tracks: [Track] = []
    /// Lengths of local/downloaded files, read from the files themselves — Bandcamp tracks carry
    /// their own `duration`, imported files don't.
    @State private var fileDurations: [URL: TimeInterval] = [:]
    @State private var loading = true
    /// Everything on the page has been built (see `brief`).
    @State private var whole = false
    @State private var artistBio: ArtistBio? = nil
    @State private var artistBioLoaded = false
    /// Wikipedia (then Genius) album description — the fallback when Bandcamp has no "about"
    /// (e.g. imported albums), same source as First Listen's Album tab.
    @State private var albumAbout: ArtistBio? = nil
    @State private var creditsShown = false        // read-only credits (the "Credits" button)
    @State private var editCreditsShown = false    // editable credits panel (right-click ▸ Manage)
    @State private var editShown = false
    @State private var trackRef: TrackRef?
    /// The credits sheet a credited name was clicked in — reopened when Back returns here.
    @State private var sheetToReopen: (credits: Bool, edit: Bool, track: TrackRef?)? = nil
    @State private var coverZoomed = false
    @Environment(\.isTopDetail) private var isTopDetail
    @Environment(\.accessibilityReduceMotion) private var zoomReduceMotion
    /// Cover zoom: a settle without overshoot (it's a tap, not a fling); instant under Reduce Motion.
    private var zoomAnimation: Animation? { zoomReduceMotion ? nil : .spring(response: 0.4, dampingFraction: 0.9) }
    @State private var artistHover = false
    @State private var locationHover = false
    @State private var moreFrame: CGRect = .zero
    @Namespace private var coverNS
    @StateObject private var shareAnchor = NSViewAnchor()
    @AppStorage("ambientTheming") private var ambientTheming = true

    /// The panel's live height, so a short window shrinks the fixed header (cover + title) instead
    /// of letting it slide under the docked player bar.
    @State private var panelHeight: CGFloat = 800
    private var compactHeight: Bool { panelHeight - titlebarInset < 600 }
    /// The title-bar strip the page runs up under (in the page's own points, which the laptop UI
    /// zoom scales — see RootView.uiZoom).
    private var titlebarInset: CGFloat { WindowSize.titlebarHeight / (state.uiScale >= 0.999 ? 1 : state.uiScale) }
    /// Narrow (portrait) window: a centred, single-column layout — cover, title/artist and a lone
    /// Play button stacked and centred, sized to fit the width. Uses the real NSWindow width.
    private var narrow: Bool { state.windowWidth < 750 }
    /// Below the desktop landmark (Layout.swift) the whole page scrolls — the header scrolls away with
    /// the tracks — so the cover and title keep their full size instead of shrinking on a short
    /// window. Desktop-size windows keep the pinned header with only the tracklist scrolling.
    private var wholePageScrolls: Bool { state.sizeBand < .desktop }
    /// Laptop size: a bigger cover, and the liner notes + "More from" shelf move into a side column
    /// beside the tracklist.
    /// Laptop size and up: a bigger cover. (Everything else stacks below the tracklist.)
    private var bigCover: Bool { state.sizeBand >= .laptop }
    private var coverSide: CGFloat {
        if narrow { return min(state.windowWidth - 96, 280) }
        if bigCover { return 300 }
        return compactHeight && !wholePageScrolls ? 128 : 220
    }
    /// Air between the title-bar row (traffic lights + Back) and the cover.
    private var topClearance: CGFloat { compactHeight ? Space.s2 : Space.s4 }
    private var titleSize: CGFloat { narrow ? 26 : (compactHeight && !wholePageScrolls ? 24 : 34) }

    /// Identifies a track for the per-track credits sheet.
    private struct TrackRef: Identifiable { let id = UUID(); let title: String; let index: Int; var count: Int? = nil }

    private var isCurrentAlbum: Bool { state.nowPlayingAlbumID == album.id }
    /// The live album from state, so cover/title/credits update as enrichment lands.
    private var live: Album { state.album(id: album.id) ?? album }

    var body: some View {
        ZStack(alignment: .top) {
            // Transparent fill (not an opaque page) so RootView's ambient background shows through
            // the whole screen — no black block behind the album. MainPanel hides the crate below.
            // (RootView already lays down the cover-tinted ambient; a second wash here would double
            // the tint and wash out muted text below the WCAG AA contrast floor.)
            Color.clear.ignoresSafeArea()

            VStack(alignment: .leading, spacing: compactHeight ? Space.s4 : Space.s6) {
                // (Back lives in the window's title bar — see RootView.titlebarToolbar.)
                if wholePageScrolls {
                    ScrollView {
                        VStack(alignment: .leading, spacing: Space.s7) {
                            headerSection
                            VStack(alignment: .leading, spacing: Space.s3) {
                                tracksHeader
                                trackContent()
                            }
                            .modifier(reveal(1))
                        }
                        // Start just below the title-bar row; scrolling carries the page up under
                        // Back and the traffic lights instead of clipping at a reserved top bar.
                        .padding(.top, titlebarInset + topClearance)
                        // Clear the docked player bar the page scrolls behind.
                        .padding(.bottom, state.playerBarHeight + Space.s6)
                    }
                    .scrollIndicators(.never)
                    .pageBleed()
                    // Content dissolves as it scrolls up under the traffic lights and Back.
                    .modifier(TopScrollEdge(hiddenHeight: titlebarInset - Space.s3))
                } else {
                headerSection


                // Tracklist. The header is pinned above the scroll so it stays put while the rows
                // scroll behind the player bar (rather than scrolling away with them).
                VStack(alignment: .leading, spacing: Space.s3) {
                    tracksHeader

                    ScrollView {
                    trackContent()
                    // Clear the docked player bar the list now scrolls behind, so the last rows /
                    // footer can still be scrolled fully into view above it.
                    .padding(.bottom, state.playerBarHeight + Space.s6)
                    }.scrollIndicators(.never).pageBleed()
                }
                .modifier(reveal(1))
                }
            }
            // Bottom padding is handled inside the scroll content instead, so the tracklist runs to
            // the window's bottom edge and continues behind the translucent player bar.
            .padding(.horizontal, Space.page)
            // A whole-page scroll pads its own content, so it can run to the window's top edge.
            .padding(.top, wholePageScrolls ? 0 : titlebarInset + topClearance)

            // Tap-to-zoom cover lightbox.
            if coverZoomed {
                GeometryReader { geo in
                    let side = min(min(geo.size.width, geo.size.height) - 120, 640)
                    ZStack {
                        Rectangle().fill(.black.opacity(0.82)).ignoresSafeArea()
                            .transition(.opacity)
                        AlbumArt(album: live, corner: 28, hiRes: true)
                            .frame(width: max(side, 200), height: max(side, 200))
                            .matchedGeometryEffect(id: "albumCover", in: coverNS)
                            .shadow(color: .black.opacity(0.6), radius: 50, y: 24)
                            .modifier(LinkCursor())
                    }
                    .frame(width: geo.size.width, height: geo.size.height)
                    .contentShape(Rectangle())
                    .onTapGesture {
                        withAnimation(zoomAnimation) {
                            coverZoomed = false
                        }
                    }
                    .background(Button("") { withAnimation(zoomAnimation) { coverZoomed = false } }
                        .keyboardShortcut(.escape, modifiers: []).hidden())
                }
                .zIndex(10)
            }
        }
        // Run up under the title bar (Back + the actions float there, no bar) and past the player
        // bar's bottom safe-area inset so the tracklist can scroll behind both.
        .ignoresSafeArea(.container, edges: [.top, .bottom])
        // (No clip here: it would cut the page off at the title-bar edge. MainPanel clips the sides
        // and bottom.)
        // Track the panel height so a short window shrinks the fixed header instead of pushing it
        // under the player bar.
        .background(GeometryReader { g in
            Color.clear
                .onAppear { panelHeight = g.size.height }
                .onChange(of: g.size.height) { _, h in panelHeight = h }
        })
        .task(id: album.id) { await load() }
        .task(id: tracks.map(\.streamURL)) { await loadFileDurations() }
        .task { await state.albumFlightOver(); whole = true }
        .toolbar { titleBarActions }
        .sheet(isPresented: $creditsShown) {
            CreditsSheet(albumID: album.id, readOnly: true)
                .environment(\.palette, p).environmentObject(state).environmentObject(player)
        }
        // A credited name was clicked inside a credits sheet: close the sheets so the profile shows.
        .onChange(of: state.openedCreditPerson) { _, key in
            guard key != nil, creditsShown || editCreditsShown || trackRef != nil else { return }
            sheetToReopen = (creditsShown, editCreditsShown, trackRef)
            creditsShown = false; editCreditsShown = false; trackRef = nil
        }
        // Back to this page: reopen that sheet, so you're where you clicked the name.
        .onChange(of: isTopDetail) { _, top in
            guard top, let s = sheetToReopen else { return }
            sheetToReopen = nil
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
                creditsShown = s.credits; editCreditsShown = s.edit; trackRef = s.track
            }
        }
        .sheet(isPresented: $editCreditsShown) {
            CreditsSheet(albumID: album.id, readOnly: false)
                .environment(\.palette, p).environmentObject(state).environmentObject(player)
        }
        .sheet(item: $trackRef) { ref in
            TrackCreditsSheet(albumID: album.id, title: ref.title, index: ref.index, trackCount: ref.count)
                .environment(\.palette, p).environmentObject(state).environmentObject(player)
        }
        .sheet(isPresented: $editShown) {
            EditDetailsSheet(albumID: album.id)
                .environment(\.palette, p).environmentObject(state).environmentObject(player)
        }
        .onAppear { rememberTracks(); consumeEditRequest() }
        .onChange(of: state.editRequestID) { _, _ in consumeEditRequest() }
    }

    /// Title bar, trailing (Back sits on the leading side — RootView): Share and Open on Bandcamp.
    /// Native toolbar items on the transparent title bar, like Music.
    @ToolbarContentBuilder private var titleBarActions: some ToolbarContent {
        // Only for the page on top of the detail stack (a covered page's actions would target a
        // hidden album).
        if state.detailChromeShown(player) && isTopDetail {
            // Push the actions to the trailing edge (with only a leading Back, .primaryAction
            // otherwise packs them in right after it).
            if #available(macOS 26.0, *) { ToolbarSpacer(.flexible, placement: .primaryAction) }
            ToolbarItemGroup(placement: .primaryAction) {
                Button { shareAlbum(anchor: shareAnchor.view) } label: {
                    Label("Share album", systemImage: "square.and.arrow.up")
                }
                .help("Share album")
                .background(NSViewAnchorRep(anchor: shareAnchor))
                if let s = live.bandcampItemURL, let url = URL(string: s) {
                    Button { NSWorkspace.shared.open(url) } label: { Label("Open on Bandcamp", systemImage: "safari") }
                        .help("Open on Bandcamp")
                }
            }
        }
    }

    /// While its cover flies in the page is only what you can see of it: the cover can't leave until the
    /// page is built, so the rest (further songs, the sections below them) waits until it has landed.
    private var brief: Bool { !whole && state.flights.away == album.id }
    private static let firstScreenful = 16

    /// Comes up as the cover lands on the page, when it flew here from the Library (AlbumFlight).
    private func reveal(_ order: Double) -> AlbumPageReveal {
        AlbumPageReveal(order: order, album: album.id, flights: state.flights, driver: state.albumDriver)
    }

    /// Cover + title, artist, badges and actions.
    @ViewBuilder private var headerSection: some View {
        // Cover + info
        if narrow {
            narrowHeader
        } else {
        HStack(alignment: .bottom, spacing: Space.s6) {
            ZStack {
                Color.clear.frame(width: coverSide, height: coverSide)   // reserves layout while zoomed
                if !coverZoomed {
                    AlbumArt(album: live, corner: Radius.sm)
                        .frame(width: coverSide, height: coverSide)
                        .matchedGeometryEffect(id: "albumCover", in: coverNS)
                        .heroShadow()
                        .albumPageCover(album.id, state.flights)
                        .modifier(LinkCursor())
                        .onTapGesture {
                            withAnimation(zoomAnimation) {
                                coverZoomed = true
                            }
                        }
                }
            }

            VStack(alignment: .leading, spacing: Space.s3) {
                // Bandcamp albums say so in their tag below.
                if live.source != .bandcamp {
                    Text("IN YOUR LIBRARY")
                        .font(.uiSubheadline).kerning(1).foregroundStyle(p.muted2)
                }
                Group {
                    if AlbumTheme.isForeverAlone(live) {
                        Text(live.title).foregroundStyle(AlbumTheme.gold)
                            .shadow(color: Color(red: 0.85, green: 0.65, blue: 0.25).opacity(0.55), radius: 8, y: 1)
                    } else {
                        Text(live.title).foregroundStyle(p.text)
                    }
                }
                .font(.system(size: titleSize, weight: .bold)).kerning(-0.6)
                .lineLimit(2).truncationMode(.tail)
                HStack(spacing: 6) {
                    Button { state.openArtist(live.artist) } label: {
                        Text(live.artist)
                            .font(.uiTitle3.weight(.semibold))
                            .foregroundStyle(p.text.opacity(0.9))
                            .underline(artistHover, color: p.muted)
                    }
                    .buttonStyle(.soft)
                    .modifier(LinkCursor())
                    .onHover { artistHover = $0 }
                    .help("View artist")
                    if !live.year.isEmpty {
                        Text("· \(live.year)").font(.uiTitle3).foregroundStyle(p.muted)
                    }
                }

                HStack(spacing: Space.s2) {
                    if live.lossless { Pill(text: live.isDownloaded ? "FLAC · OFFLINE" : "LOSSLESS", filled: true) }
                    // Not `format` for Bandcamp: once downloaded that's "FLAC (offline)", said already.
                    Pill(text: live.source == .bandcamp ? "Bandcamp" : live.format)
                    if let pre = live.preorder {
                        Pill(text: "Pre-order · Out \(pre.shortDate)", filled: true)
                            .help("Out \(pre.countdown) — \(pre.releasedCount) of \(pre.tracks.count) tracks are available now")
                    }
                    if live.needsMatch == true {
                        Button { state.openFixMatch(live.id) } label: { Pill(text: "Needs match") }
                            .buttonStyle(.plain)
                            .modifier(LinkCursor())
                            .help("Cabin couldn\u{2019}t tell which release this is, so it kept your file tags. Click to pick it.")
                            .accessibilityLabel("Needs match")
                            .accessibilityHint("Opens Fix Match")
                    }
                }.padding(.top, 2)

                let owners = state.owners(of: live)
                if !owners.isEmpty {
                    FriendOwnersNote(owners: owners, size: 26).padding(.top, 2)
                }

                GlassGroup { HStack(spacing: Space.s3) {
                    // This album already in the player: the button pauses / resumes it rather
                    // than restarting from track 1 (which looked like "nothing happens").
                    let isCurrent = player.playingAlbumID(fallback: state.nowPlayingAlbumID) == live.id
                    let loading = player.isLoading && (isCurrent || player.loadingAlbumID == live.id)
                    Button {
                        if isCurrent && player.loadingAlbumID == nil { player.toggle() } else { state.play(live, on: player) }
                    } label: {
                        HStack(spacing: 6) {
                            if loading {
                                ButtonSpinner()
                            } else {
                                Image(systemName: isCurrent && player.isPlaying ? "pause.fill" : "play.fill")
                            }
                            // A pre-order only has its singles so far — say so on the button.
                            Text(loading ? "Loading…"
                                 : isCurrent && player.isPlaying ? "Pause"
                                 : live.preorder.map { "Play \($0.releasedCount) available" } ?? "Play")
                        }
                        .font(.uiBody.weight(.bold))
                        .padding(.horizontal, Space.s2)
                    }
                    .modifier(GlassButton(prominent: true)).controlSize(.extraLarge)
                    .onHover { if $0 { state.prewarmStreams(for: live) } }
                    .opacity(live.isPlayable ? 1 : 0.4).disabled(!live.isPlayable)

                    Button { creditsShown = true } label: {
                        Label("Credits", systemImage: "person.2.fill").font(.uiBody.weight(.semibold))
                    }
                    .modifier(GlassButton()).controlSize(.extraLarge)

                    circleButton(live.isFavourite ? "heart.fill" : "heart", bounce: live.isFavourite,
                                 label: live.isFavourite ? "Remove from favourites" : "Favourite album") { state.toggleFavourite(live.id) }
                        .tip(live.isFavourite ? "Remove from favourites" : "Favourite album")
                        .accessibilityAddTraits(live.isFavourite ? [.isSelected] : [])
                    downloadButton

                    moreButton
                } }.padding(.top, Space.s3)
            }
            .modifier(reveal(0))
            Spacer()
        }
        }
    }

    @ViewBuilder private var tracksHeader: some View {
        HStack {
            SectionTitle("Tracks")
            Spacer()
        }
    }

    /// The tracklist and everything below it, in order: where the artist's from + your plays,
    /// more from the artist, then the wishlist nudge, liner notes and artist bio.
    @ViewBuilder private func trackContent() -> some View {
        VStack(alignment: .leading, spacing: Space.s3) {
            if loading {
                OrbLoadingRow(text: "Loading tracks…", size: 64)
            } else if tracks.isEmpty {
                emptyTracks
            } else if let pre = live.preorder, pre.releasedCount == tracks.count {
                preorderTrackList(pre)
            } else {
                VStack(spacing: 0) {
                    ForEach(Array((brief ? tracks.prefix(Self.firstScreenful) : tracks[...]).enumerated()), id: \.element.id) { i, track in
                        AlbumTrackRow(index: i,
                                      track: track,
                                      duration: duration(of: track),
                                      playing: rowPlaying(i, track),
                                      liked: state.isLiked(track),
                                      menuItems: { trackMenuItems(i, track) },
                                      onPlay: { playTrack(at: i) },
                                      onLike: { state.toggleLikedSong(track) })
                    }
                }
            }
            if !brief {
                playedStat
                moreFromArtist
                linerNotes
                wishlistNudge
                artistBioSection
            }
        }
    }

    /// Narrow (portrait) header: cover, title/artist and a single Play button, centred and stacked,
    /// sized to fit the width. Secondary actions (favourite, download, credits, more) are dropped —
    /// they live in the wider layout and the right-click menu.
    private var narrowHeader: some View {
        VStack(spacing: Space.s5) {
            ZStack {
                Color.clear.frame(width: coverSide, height: coverSide)   // reserves layout while zoomed
                if !coverZoomed {
                    AlbumArt(album: live, corner: Radius.sm)
                        .frame(width: coverSide, height: coverSide)
                        .matchedGeometryEffect(id: "albumCover", in: coverNS)
                        .heroShadow()
                        .albumPageCover(album.id, state.flights)
                        .modifier(LinkCursor())
                        .onTapGesture {
                            withAnimation(zoomAnimation) { coverZoomed = true }
                        }
                }
            }

            VStack(spacing: Space.s2) {
                if live.source != .bandcamp {
                    Text("IN YOUR LIBRARY")
                        .font(.uiSubheadline).kerning(1).foregroundStyle(p.muted2)
                }
                Text(live.title)
                    .font(.system(size: titleSize, weight: .bold)).kerning(-0.6)
                    .foregroundStyle(p.text)
                    .multilineTextAlignment(.center).lineLimit(2).truncationMode(.tail)
                Button { state.openArtist(live.artist) } label: {
                    Text(live.artist)
                        .font(.uiTitle3.weight(.semibold))
                        .foregroundStyle(p.text.opacity(0.9))
                }
                .buttonStyle(.soft).modifier(LinkCursor()).help("View artist")
            }
            .modifier(reveal(0))

            Button { state.play(live, on: player) } label: {
                Image(systemName: "play.fill").font(.system(size: 20))
                    .frame(width: 30, height: 30)
            }
            .modifier(GlassButton(prominent: true, shape: .circle))
            .controlSize(.extraLarge)
            .opacity(live.isPlayable ? 1 : 0.4).disabled(!live.isPlayable)
            .tip("Play")
            .modifier(reveal(0))
        }
        .frame(maxWidth: .infinity)
    }

    /// Auto-open the Edit sheet when something (e.g. Combine) requested it for this album.
    private func consumeEditRequest() {
        if state.editRequestID == album.id {
            state.editRequestID = nil
            editShown = true
        }
    }

    /// Is this row the currently-playing track? Match on identity OR title/index — the detail
    /// list and the player queue are resolved separately, so their Track UUIDs differ.
    private func rowPlaying(_ i: Int, _ track: Track) -> Bool {
        guard let cur = player.current else { return false }
        // When this album is the known now-playing source, match by identity / index / title.
        if isCurrentAlbum, cur.id == track.id || cur.title == track.title || player.index == i {
            return true
        }
        // Otherwise the same song may be playing from another source (e.g. a
        // duplicate album) — match it by title + artist so the row still lights up.
        return cur.title == track.title && !track.artist.isEmpty
            && cur.artist.caseInsensitiveCompare(track.artist) == .orderedSame
    }

    /// The shared per-track menu used by both right-click and the row's "…" button.
    private func trackMenuItems(_ i: Int, _ track: Track) -> [AppMenuItem] {
        let liked = state.isLiked(track)
        return [
            AppMenuItem(title: liked ? "Unfavourite Song" : "Favourite Song",
                        systemImage: liked ? "heart.slash" : "heart") { state.toggleLikedSong(track) },
            AppMenuItem(title: "Play", systemImage: "play.fill") { playTrack(at: i) },
            addToPlaylistMenuItem(state: state,
                                  add: { state.addTrack(track, toPlaylist: $0) },
                                  createNew: { state.beginPlaylistDraft(track: track) }),
            .divider(),
            AppMenuItem(title: "View Credits", systemImage: "person.2.fill") {
                trackRef = TrackRef(title: track.title, index: i, count: tracks.count)
            }
        ]
    }

    /// Album-level "…" overflow: opens the app-styled menu (re-download, refresh, and the
    /// standard album actions) anchored under the button.
    private var moreButton: some View {
        circleButton("ellipsis", label: "More actions") {
            state.showMenu(albumMoreMenu, at: CGPoint(x: moreFrame.minX, y: moreFrame.maxY + 4))
        }
        .background(GeometryReader { g in
            Color.clear
                .onAppear { moreFrame = g.frame(in: .global) }
                .onChange(of: g.frame(in: .global)) { _, f in moreFrame = f }
        })
        .tip("More")
    }

    /// The overflow menu: the shared, intent-grouped album menu, with the Bandcamp-specific
    /// bits slotted into it — "Open on Bandcamp" in the library group, the re-download/refresh
    /// maintenance pair inside the "Manage" flyout, and "Share album…" before Select.
    private var albumMoreMenu: [AppMenuItem] {
        var source: [AppMenuItem] = []
        var manage: [AppMenuItem] = []
        if live.source == .bandcamp {
            // A first download stays visible (handled by albumMenuItems); only the re-download of an
            // already-downloaded album is a maintenance action → into Manage.
            if live.isDownloaded, live.bandcampDownloadURL != nil {
                let downloading = state.downloads[live.id] == .downloading
                manage.append(AppMenuItem(title: "Re-download in FLAC",
                                          systemImage: downloading ? "arrow.down.circle" : "arrow.down") {
                    if !downloading { state.download(live) }
                })
            }
            manage.append(AppMenuItem(title: "Refresh From Bandcamp", systemImage: "arrow.clockwise") {
                Task { await reloadFromBandcamp() }
            })
        }
        // Editing the credits (fetch / edit / reset / re-match) is a maintenance action → Manage.
        manage.append(AppMenuItem(title: "Album Credits…", systemImage: "square.and.pencil") {
            editCreditsShown = true
        })
        if live.source == .bandcamp {
            if let s = live.bandcampItemURL, let url = URL(string: s) {
                source.append(AppMenuItem(title: "Open on Bandcamp", systemImage: "safari") {
                    NSWorkspace.shared.open(url)
                })
            }
        }
        let share = AppMenuItem(title: "Share Album…", systemImage: "square.and.arrow.up") { shareAlbum(anchor: nil) }
        return albumMenuItems(for: live, state: state, player: player,
                              sourceActions: source, manageExtras: manage, trailingActions: [share])
    }

    /// Render a shareable "ALBUM" card (same poster as Now Playing) and open the macOS share sheet.
    private func shareAlbum(anchor: NSView?) {
        Task { @MainActor in
            let a = live
            let img = await resolvedAlbumCover(a)
            let bcURL = a.bandcampItemURL.flatMap { URL(string: $0) }
            let n = tracks.count
            let bits = [a.year.isEmpty ? nil : a.year,
                        n > 0 ? "\(n) track\(n == 1 ? "" : "s")" : nil].compactMap { $0 }
            let card = NowPlayingCard(title: a.title, artist: a.artist, cover: img,
                                      coverFallback: a.cover, palette: p,
                                      ambient: nil,
                                      ambientBackground: ambientTheming,
                                      skin: .none, skinColors: [],
                                      link: bcURL?.host,
                                      eyebrow: "ALBUM",
                                      subtitle: bits.isEmpty ? nil : bits.joined(separator: " · "))
            if let image = ShareCard.render(card) {
                ShareCard.present(image, anchorView: anchor, url: bcURL)
            } else {
                state.showNotice("Couldn't create the share image.")
            }
        }
    }

    private func resolvedAlbumCover(_ a: Album) async -> NSImage? {
        if let img = a.artwork { return img }
        if let url = a.artworkURL, let (d, _) = try? await URLSession.shared.data(from: url) {
            return NSImage(data: d)
        }
        return nil
    }

    /// Re-fetch this album's tracklist + liner notes from Bandcamp (drops stale/expired stream
    /// URLs), and re-play it if it's the current album.
    private func reloadFromBandcamp() async {
        loading = true
        state.invalidateNotes(for: live.id)
        TracklistCache.shared.invalidate(forItemURL: live.bandcampItemURL)
        let fresh = await state.resolveTracks(for: live)
        await MainActor.run {
            tracks = fresh
            loading = false
            state.loadNotes(for: live.id)
            if isCurrentAlbum { state.play(live, on: player) }
        }
    }

    private var downloadButton: some View {
        Group {
            if album.canDownload, state.downloads[album.id] != .done {
                if state.downloads[album.id] == .downloading {
                    circleProgress
                } else {
                    circleButton("arrow.down", label: "Download album") { state.download(album) }
                        .tip("Download album")
                }
            } else if album.isDownloaded {
                circleButton("checkmark", label: "Downloaded") {}
                    .tip("Downloaded")
                    .accessibilityAddTraits(.isSelected)
            }
        }
    }

    private var circleProgress: some View {
        ZStack { Circle().fill(p.glassFill); OrbLoader(size: 24) }
            .frame(width: 40, height: 40)
            .overlay(Circle().strokeBorder(p.edgeSoft, lineWidth: 1))
    }

    private func circleButton(_ system: String, bounce: Bool = false, label: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: system).font(.system(size: 14))
                .contentTransition(.symbolEffect(.replace))
                .bounceOnLike(bounce, item: album.id)
                .frame(width: 22, height: 22)
        }.glassIconButton(side: 40).accessibilityLabel(label)
    }

    /// Shown when the album resolved zero playable tracks. This can mean the album is
    /// genuinely empty/unstreamable *or* that Bandcamp was momentarily unreachable
    /// (`resolveTracks` returns `[]` on network/auth failures too) — so we never auto-remove.
    /// Offer a Retry for the transient case, and a manual Remove for the dead one.
    /// A pre-order's whole tracklist in album order: the released singles play as usual, the
    /// rest are listed dimmed with the release date, so it doesn't read as a 3-track album.
    private func preorderTrackList(_ pre: Preorder) -> some View {
        // Released tracks map, in order, onto the playable `tracks`.
        var playable = 0
        let rows: [(number: Int, listed: Preorder.ListedTrack, playIndex: Int?)] = pre.tracks.enumerated().map { n, t in
            defer { if t.released { playable += 1 } }
            return (n + 1, t, t.released ? playable : nil)
        }
        let waiting = pre.tracks.count - pre.releasedCount
        return VStack(alignment: .leading, spacing: 0) {
            ForEach(rows, id: \.number) { row in
                if let i = row.playIndex, tracks.indices.contains(i) {
                    let track = tracks[i]
                    AlbumTrackRow(index: i, number: row.number,
                                  track: track,
                                  duration: duration(of: track),
                                  playing: rowPlaying(i, track),
                                  liked: state.isLiked(track),
                                  menuItems: { trackMenuItems(i, track) },
                                  onPlay: { playTrack(at: i) },
                                  onLike: { state.toggleLikedSong(track) })
                } else {
                    UnreleasedTrackRow(number: row.number, title: row.listed.title, date: pre.shortDate)
                }
            }
            if waiting > 0 {
                Text(live.canDownload
                     ? "\(waiting) more track\(waiting == 1 ? "" : "s") arrive\(waiting == 1 ? "s" : "") on \(pre.shortDate). Downloading now gets the \(pre.releasedCount) already out — download again once the album is released."
                     : "\(waiting) more track\(waiting == 1 ? "" : "s") arrive\(waiting == 1 ? "s" : "") on \(pre.shortDate).")
                    .font(.uiSubheadline).foregroundStyle(p.muted2)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, Space.s3).padding(.top, Space.s3)
            }
        }
    }

    private var emptyTracks: some View {
        VStack(spacing: Space.s3) {
            Text("Couldn't load tracks for this album.")
                .font(.uiBody).foregroundStyle(p.muted)
            Text("Bandcamp may be unreachable, or this album is no longer streamable.")
                .font(.uiCallout).foregroundStyle(p.muted2)
                .multilineTextAlignment(.center)
            HStack(spacing: Space.s2) {
                pillButton("Retry", systemImage: "arrow.clockwise") { Task { await load() } }
                pillButton("Remove from library", systemImage: "trash", destructive: true) {
                    state.deleteAlbums([album.id])
                }
            }
            .padding(.top, Space.s1)
        }
        .frame(maxWidth: .infinity, minHeight: 120)
        .padding(.vertical, Space.s4)
    }

    /// Small glass capsule button matching the header's Credits button.
    private func pillButton(_ title: String, systemImage: String, destructive: Bool = false,
                            _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Image(systemName: systemImage).font(.uiCallout)
                Text(title).font(.uiBody.weight(.semibold))
            }
            .foregroundStyle(destructive ? Color.red : p.text)
        }
        .modifier(GlassButton())
        .controlSize(.large)
    }

    /// Play from a given track. The page's list may come from the display cache (stream links
    /// possibly expired, never the downloaded files), so resolve a playable queue first.
    private func playTrack(at i: Int) {
        state.nowPlayingAlbumID = album.id
        Task {
            let playable = await state.resolveTracks(for: live)
            player.play(playable.count == tracks.count ? playable : tracks, startAt: i)
        }
    }

    /// A track's length: Bandcamp's own value, else the one read from its file.
    private func duration(of track: Track) -> TimeInterval? {
        track.duration ?? fileDurations[track.streamURL]
    }

    /// Reads the length of each local file that doesn't carry one (imports, downloads).
    private func loadFileDurations() async {
        var found: [URL: TimeInterval] = [:]
        for t in tracks where t.duration == nil && t.streamURL.isFileURL && fileDurations[t.streamURL] == nil {
            guard let d = try? await AVURLAsset(url: t.streamURL).load(.duration) else { continue }
            if Task.isCancelled { return }
            if d.seconds.isFinite, d.seconds > 0 { found[t.streamURL] = d.seconds }
        }
        guard !found.isEmpty else { return }
        // All at once, and not while the cover is flying in: each write redraws the whole page
        // (one per song stuttered the flight of every downloaded album).
        await state.albumFlightOver()
        if Task.isCancelled { return }
        fileDurations.merge(found) { _, new in new }
        Self.knownDurations.merge(found) { _, new in new }
    }
    /// Lengths read earlier this session, so reopening a downloaded album shows them at once.
    private static var knownDurations: [URL: TimeInterval] = [:]

    /// Whole-album running time, only once every track's length is known (a partial sum would
    /// read misleadingly short). A pre-order counts every listed track, out or not.
    private var totalDuration: TimeInterval? {
        if let pre = live.preorder, pre.releasedCount < pre.tracks.count {
            let d = pre.tracks.compactMap(\.duration)
            return d.count == pre.tracks.count && !d.isEmpty ? d.reduce(0, +) : nil
        }
        guard !loading, !tracks.isEmpty else { return nil }
        let d = tracks.compactMap { duration(of: $0) }
        return d.count == tracks.count ? d.reduce(0, +) : nil
    }

    /// Songs in the album, counting a pre-order's unreleased tracks.
    private var songCount: Int {
        if let pre = live.preorder, pre.releasedCount < pre.tracks.count { return pre.tracks.count }
        return tracks.count
    }

    /// "42 min" / "1 hr 5 min", like Apple Music's album footer.
    private func albumLength(_ t: TimeInterval) -> String {
        let m = Int((t / 60).rounded())
        return m >= 60 ? "\(m / 60) hr\(m % 60 == 0 ? "" : " \(m % 60) min")" : "\(max(m, 1)) min"
    }

    /// Puts an already known tracklist on the page before it's first drawn, so it's built once, while
    /// the cover is still waiting to leave, instead of again in the middle of its flight.
    private func rememberTracks() {
        guard tracks.isEmpty else { return }
        if let local = state.localTracks(of: live) {
            fileDurations = Self.knownDurations.filter { known in local.contains { $0.streamURL == known.key } }
            tracks = local
        } else if !(live.preorder?.isOutByNow ?? false), let cached = TracklistCache.shared.displayTracks(for: album) {
            tracks = cached
        } else { return }
        loading = false
    }

    private func load() async {
        loading = tracks.isEmpty   // (the page opens with a remembered tracklist: see `rememberTracks`)
        // Render the tracklist instantly from cache (even if stream URLs are stale), then
        // resolve in the background to confirm fresh, playable URLs.
        if !(live.localTracks ?? []).isEmpty || live.url != nil {
            // Downloaded / local album: its own files, no network.
            let own = state.localTracks(of: live) ?? []
            if tracks.map(\.streamURL) != own.map(\.streamURL) { tracks = own }
        } else if !(live.preorder?.isOutByNow ?? false), let cached = TracklistCache.shared.displayTracks(for: album) {
            // (A pre-order past its release date skips the cache: fetch the full album now.)
            // Cached tracklist: show it and don't ask Bandcamp at all — stream links are fetched
            // when you actually play (or pre-warmed when the pointer reaches Play).
            if tracks.map(\.streamURL) != cached.map(\.streamURL) { tracks = cached }
            loading = false
        } else {
            tracks = []
            // Settle first: stepping quickly through albums (˄ ˅) cancels this task before it
            // reaches Bandcamp, so only the album you stop on is fetched.
            try? await Task.sleep(for: .milliseconds(350))
            if Task.isCancelled { return }
            let fresh = await state.resolveTracks(for: album, announce: false)
            if Task.isCancelled { return }
            tracks = fresh
        }
        loading = false
        // Settle before any other network work too, so holding ↓ through albums fetches nothing.
        try? await Task.sleep(for: .milliseconds(350))
        // Every answer below redraws the page: not while its cover is still flying in.
        await state.albumFlightOver()
        if Task.isCancelled { return }
        state.loadNotes(for: album.id)
        if !artistBioLoaded {
            artistBioLoaded = true
            let titles = state.libraryAlbums(byArtist: album.artist).map(\.title)
            artistBio = await ArtistBioService.bio(artist: album.artist, ownedAlbumTitles: titles)
        }
        if (live.about ?? "").isEmpty, albumAbout == nil {
            albumAbout = await ArtistBioService.albumDescription(artist: live.artist, album: live.title)
        }
    }

    /// A gentle "support this artist" nudge: if you still have *other* albums by the same artist
    /// sitting on your wishlist (and don't already own them), surface them here with a buy link —
    /// and lean in on Bandcamp Friday, when the artist keeps essentially the whole sale.
    @ViewBuilder private var wishlistNudge: some View {
        let wished = state.wishlistAlbums(byArtist: live.artist)
            .filter { $0.id != live.id && state.libraryAlbum(forBandcampURL: $0.bandcampItemURL) == nil }
        if !wished.isEmpty {
            let friday = BandcampFriday.isToday()
            VStack(alignment: .leading, spacing: Space.s3) {
                sectionTitle(friday ? "It's Bandcamp Friday" : "Still on your wishlist",
                             color: friday ? p.accent : p.text)
                Text(nudgeLine(count: wished.count, friday: friday))
                    .font(.uiCallout).foregroundStyle(p.muted)
                    .fixedSize(horizontal: false, vertical: true)
                VStack(spacing: Space.s2) { ForEach(wished) { wishRow($0) } }
            }
            .padding(friday ? Space.s4 : 0)
            .background {
                if friday {
                    RoundedRectangle(cornerRadius: Radius.sm, style: .continuous).fill(p.accent.opacity(0.10))
                        .overlay(RoundedRectangle(cornerRadius: Radius.sm, style: .continuous)
                            .strokeBorder(p.accent.opacity(0.35), lineWidth: 1))
                }
            }
            .padding(.top, Self.sectionGap)
        }
    }

    private func nudgeLine(count: Int, friday: Bool) -> String {
        let n = count == 1 ? "an album" : "\(count) albums"
        let them = count == 1 ? "it" : "them"
        if friday {
            return "The artist keeps almost all of every sale today. You've kept \(n) by \(live.artist) on your wishlist — a good day to bring \(them) home."
        }
        return "You've kept \(n) by \(live.artist) on your wishlist — support them straight on Bandcamp."
    }

    private func wishRow(_ album: Album) -> some View {
        HStack(spacing: Space.s3) {
            AlbumArt(album: album, corner: Radius.row).frame(width: 44, height: 44)
                .shadow(color: .black.opacity(0.3), radius: 5, y: 3)
            VStack(alignment: .leading, spacing: 1) {
                Text(album.title).font(.uiBody.weight(.semibold)).foregroundStyle(p.text).lineLimit(1).help(album.title)
                if !album.year.isEmpty {
                    Text(album.year).font(.uiSubheadline).foregroundStyle(p.muted2)
                }
            }
            Spacer(minLength: Space.s3)
            if let s = album.bandcampItemURL, let url = URL(string: s) {
                Button { NSWorkspace.shared.open(url) } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "cart").font(.uiSubheadline)
                        Text("Buy").font(.uiCallout.weight(.semibold))
                    }
                }
                .modifier(GlassButton(prominent: true)).tip("Buy on Bandcamp")
            }
        }
        .padding(Space.s2)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: Radius.row, style: .continuous).fill(p.glassFill))
    }

    /// Bandcamp liner notes — the album's "about" description and the artist's credits block.
    @ViewBuilder private var linerNotes: some View {
        if let about = live.about, !about.isEmpty {
            notesSection("About \(live.title)", about)
        } else if let about = albumAbout, !about.text.isEmpty {
            VStack(alignment: .leading, spacing: Space.s2) {
                notesSection("About \(live.title)", about.text)
                sourceLink(about)
            }
        }
        if let credits = live.bcCredits, !credits.isEmpty {
            notesSection("Credits", credits)
        }
    }

    /// The artist bio (same source as First Listen / the Artist page), so the album page is a
    /// one-stop info hub.
    @ViewBuilder private var artistBioSection: some View {
        if let bio = artistBio, !bio.text.isEmpty {
            VStack(alignment: .leading, spacing: Space.s2) {
                notesSection("About \(live.artist)", bio.text)
                sourceLink(bio)
            }
        }
    }

    /// Other owned albums by the same artist — a horizontal shelf at the bottom of the page.
    @ViewBuilder private var moreFromArtist: some View {
        let others = state.albums.filter {
            $0.id != live.id && $0.artist.caseInsensitiveCompare(live.artist) == .orderedSame
        }
        if !others.isEmpty {
            VStack(alignment: .leading, spacing: Space.s2) {
                sectionTitle("More from \(live.artist)")
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(alignment: .top, spacing: Space.s4) {
                        ForEach(others) { other in
                            Button { withAnimation(.easeInOut(duration: 0.2)) { state.openedAlbumID = other.id } } label: {
                                VStack(alignment: .leading, spacing: Space.s3) {
                                    AlbumArt(album: other)
                                        .frame(width: CoverGrid.shelfTile, height: CoverGrid.shelfTile)
                                        .tileShadow()
                                    Text(other.title).font(.uiBody.weight(.semibold))
                                        .foregroundStyle(p.text).lineLimit(1)
                                        .frame(width: CoverGrid.shelfTile, alignment: .leading)
                                    if !other.year.isEmpty {
                                        Text(other.year).font(.uiCallout).foregroundStyle(p.muted2)
                                    }
                                }
                            }
                            .buttonStyle(.soft(hover: 1.03, press: Press.large, brighten: 0))
                            .appContextMenu { albumMenuItems(for: other, state: state, player: player) }
                        }
                    }
                    .padding(.top, Space.s2)
                }
            }
            .padding(.top, Self.sectionGap)
        }
    }

    /// A quiet footer stat: how many times you've played this album, with a record-collector
    /// "condition" grade derived from that play count (mirrors the turntable's vinyl wear).
    private var playedStat: some View {
        let plays = state.playCount(for: album)
        return VStack(alignment: .leading, spacing: Space.s2) {
            // Artist's home from MusicBrainz — the same cache behind the collection map.
            if let loc = artistLoc.location(forArtist: album.artist) {
                Button {
                    state.mapFocusLocation = loc
                    state.openedAlbumID = nil
                    withAnimation(.easeInOut(duration: 0.25)) { state.mapOpen = true }
                } label: {
                    HStack(spacing: 7) {
                        Image(systemName: "mappin.and.ellipse").font(.uiCallout).foregroundStyle(p.muted2)
                        Text(loc).font(.uiCallout).foregroundStyle(p.muted)
                            .underline(locationHover, color: p.muted2)
                    }
                }
                .buttonStyle(.soft)
                .modifier(LinkCursor())
                .onHover { locationHover = $0 }
                .help("Show on the map")
            }
            HStack(spacing: 7) {
                Image(systemName: "play.circle").font(.uiCallout).foregroundStyle(p.muted2)
                Text(plays == 0
                     ? "Not played yet"
                     : "Played \(plays) time\(plays == 1 ? "" : "s") · \(condition(VinylPatina.wear(forCount: plays)))")
                    .font(.uiCallout).foregroundStyle(p.muted)
                if let total = totalDuration {
                    Text("·").font(.uiCallout).foregroundStyle(p.muted2)
                    Image(systemName: "clock").font(.uiCallout).foregroundStyle(p.muted2)
                    Text("\(songCount) song\(songCount == 1 ? "" : "s"), \(albumLength(total))")
                        .font(.uiCallout).foregroundStyle(p.muted)
                }
            }
        }
        .padding(.top, Space.s5)
    }

    /// Record-collector condition grades from play-count wear.
    private func condition(_ wear: Double) -> String {
        switch wear {
        case ..<0.05: "Mint"
        case ..<0.25: "Near Mint"
        case ..<0.55: "Very Good"
        case ..<0.8:  "Well-played"
        default:      "Well-loved"
        }
    }

    /// "via Wikipedia" credit under a fetched description; opens the source.
    private func sourceLink(_ bio: ArtistBio) -> some View {
        Button {
            if let s = bio.sourceURL, let u = URL(string: s) { NSWorkspace.shared.open(u) }
        } label: {
            Text("via \(bio.sourceName)").font(.uiSubheadline.weight(.medium))
                .foregroundStyle(p.muted2).underline(bio.sourceURL != nil)
        }
        .buttonStyle(.plain).disabled(bio.sourceURL == nil)
    }

    /// Space above each section below the tracklist — no dividers, just air (like Music / Tidal).
    static let sectionGap: CGFloat = Space.s7

    /// A section heading below the tracklist: large, bold, sentence case.
    private func sectionTitle(_ title: String, color: Color? = nil) -> some View {
        Text(title)
            .font(.uiTitle.weight(.bold)).kerning(-0.3)
            .foregroundStyle(color ?? p.text)
            .lineLimit(1).truncationMode(.tail)
            .padding(.bottom, Space.s2)
            .accessibilityAddTraits(.isHeader)
    }

    /// Longest comfortable line for prose (~75–90 characters at 14pt), per the HIG's readable width.
    static let readableWidth: CGFloat = 680

    private func notesSection(_ heading: String, _ body: String) -> some View {
        VStack(alignment: .leading, spacing: Space.s2) {
            sectionTitle(heading)
            Text(body)
                .font(.system(size: 14)).lineSpacing(3).foregroundStyle(p.muted)
                .frame(maxWidth: Self.readableWidth, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.top, Self.sectionGap)
    }
}

/// One tracklist row with trailing like + "…" controls.
private struct AlbumTrackRow: View {
    let index: Int
    /// Number shown in the row; defaults to `index + 1` (differs in a pre-order's full list).
    var number: Int? = nil
    let track: Track
    /// Length in seconds, when known (shown as m:ss before the like button).
    var duration: TimeInterval? = nil
    let playing: Bool
    let liked: Bool
    let menuItems: () -> [AppMenuItem]
    let onPlay: () -> Void
    let onLike: () -> Void
    @EnvironmentObject var state: AppState
    @EnvironmentObject var player: PlayerEngine
    @Environment(\.palette) private var p
    @State private var hovering = false
    @State private var moreFrame: CGRect = .zero

    var body: some View {
        Button(action: onPlay) {
            HStack(spacing: Space.s4) {
                ZStack {
                    if playing && player.isPlaying {
                        NowPlayingBars(color: p.accent)
                    } else if playing {
                        Image(systemName: "pause.fill").font(.uiSubheadline).foregroundStyle(p.accent)
                    } else {
                        // Number ↔ play button cross-fade on hover.
                        Text("\(number ?? index + 1)").font(.uiBody.monospacedDigit())
                            .foregroundStyle(p.muted2).opacity(hovering ? 0 : 1)
                        Image(systemName: "play.fill").font(.uiSubheadline)
                            .foregroundStyle(p.text).opacity(hovering ? 1 : 0)
                    }
                }
                .frame(width: 26)
                .animation(.easeInOut(duration: 0.12), value: hovering)

                Text(track.title).font(.system(size: 14, weight: playing ? .semibold : .regular)).help(track.title)
                    .foregroundStyle(playing ? p.accent : p.text.opacity(0.85)).lineLimit(1)
                Spacer(minLength: Space.s3)

                if let duration {
                    Text(Self.mmss(duration))
                        .font(.uiSubheadline.monospacedDigit())
                        .foregroundStyle(playing ? p.accent : p.muted2)
                }

                // Like this song.
                Button(action: onLike) {
                    Image(systemName: liked ? "heart.fill" : "heart").font(.uiBody)
                        .foregroundStyle(liked ? p.accent : p.muted2)
                        .frame(width: 26, height: 26).contentShape(Rectangle())
                }
                .buttonStyle(.soft)
                .opacity(liked || hovering ? 1 : 0.35)
                .tip(liked ? "Unfavourite song" : "Favourite song")

                // More actions (app-styled menu, anchored under the button).
                Button {
                    state.showMenu(menuItems(), at: CGPoint(x: moreFrame.minX, y: moreFrame.maxY + 4))
                } label: {
                    Image(systemName: "ellipsis").font(.system(size: 14))
                        .foregroundStyle(p.muted)
                        .frame(width: 26, height: 26).contentShape(Rectangle())
                }
                .buttonStyle(.soft)
                .opacity(hovering ? 1 : 0.35)
                .background(GeometryReader { g in
                    Color.clear
                        .onAppear { moreFrame = g.frame(in: .global) }
                        .onChange(of: g.frame(in: .global)) { _, f in moreFrame = f }
                })
                .tip("More")
            }
            .padding(.vertical, Space.s3).padding(.horizontal, Space.s3)
            .background(RoundedRectangle(cornerRadius: Radius.row, style: .continuous).fill(playing ? p.glassFill : .clear))
            .contentShape(Rectangle())
            .hoverHighlight(cornerRadius: Radius.row, active: playing)
        }
        .buttonStyle(.soft(hover: 1.0, press: Press.surface, brighten: 0))
        .onHover { hovering = $0 }
        .appContextMenu(menuItems)
    }

    /// "3:07", or "1:02:45" past an hour.
    static func mmss(_ t: TimeInterval) -> String {
        let s = Int(t.rounded())
        return s >= 3600 ? String(format: "%d:%02d:%02d", s / 3600, s / 60 % 60, s % 60)
                         : String(format: "%d:%02d", s / 60, s % 60)
    }
}

/// A pre-order track that isn't out yet: same layout as `AlbumTrackRow`, dimmed, not playable,
/// with a clock and the release date where the actions would be.
private struct UnreleasedTrackRow: View {
    let number: Int
    let title: String
    let date: String
    @Environment(\.palette) private var p

    var body: some View {
        HStack(spacing: Space.s4) {
            Text("\(number)").font(.uiBody.monospacedDigit())
                .foregroundStyle(p.muted2.opacity(0.6))
                .frame(width: 26)
            Text(title).font(.system(size: 14))
                .foregroundStyle(p.text.opacity(0.4)).lineLimit(1)
            Spacer(minLength: Space.s3)
            Label(date, systemImage: "clock")
                .font(.uiSubheadline.weight(.semibold))
                .foregroundStyle(p.muted2)
                .labelStyle(.titleAndIcon)
        }
        .frame(minHeight: 26)   // same height as a playable row (its 26pt like / more buttons)
        .padding(.vertical, Space.s3).padding(.horizontal, Space.s3)
        .help("Out on \(date)")
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Track \(number), \(title), not released yet — out on \(date)")
    }
}

/// A tiny animated equalizer shown next to the currently-playing track.
///
/// Driven by Core Animation, not a SwiftUI `repeatForever`: a SwiftUI animation re-runs the view
/// graph and lays out the WHOLE window every frame for as long as it runs — and these bars run for
/// the entire time music plays, even hidden under Now Playing (~30–65% CPU at idle, and window
/// resizing stuttered). CA animations run in the render server, so the main thread stays idle.
struct NowPlayingBars: View {
    var color: Color
    @EnvironmentObject private var player: PlayerEngine
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// Bars only dance while audio is actually playing (and Reduce Motion is off); otherwise they
    /// hold still at a resting shape.
    private var live: Bool { player.isPlaying && !reduceMotion }

    var body: some View {
        EqualizerBarsView(color: NSColor(color), live: live)
            .frame(width: 13, height: 14)
            .accessibilityHidden(true)
    }
}

/// Three CALayer capsules scaled from the baseline by repeating `CABasicAnimation`s.
private struct EqualizerBarsView: NSViewRepresentable {
    var color: NSColor
    var live: Bool

    func makeNSView(context: Context) -> BarsView { BarsView() }
    func updateNSView(_ v: BarsView, context: Context) { v.update(color: color, live: live) }

    final class BarsView: NSView {
        private static let rest: [CGFloat] = [0.5, 1, 0.7]
        private var bars: [CALayer] = []
        private var color: NSColor = .white
        private var live = false

        override init(frame: NSRect) {
            super.init(frame: frame)
            wantsLayer = true
            for _ in 0..<3 {
                let bar = CALayer()
                bar.anchorPoint = CGPoint(x: 0.5, y: 0)   // scale from the baseline
                bar.cornerRadius = 1.5
                layer?.addSublayer(bar)
                bars.append(bar)
            }
        }
        required init?(coder: NSCoder) { fatalError() }

        override func layout() {
            super.layout()
            CATransaction.begin(); CATransaction.setDisableActions(true)
            let y = (bounds.height - 13) / 2
            for (i, bar) in bars.enumerated() {
                bar.bounds = CGRect(x: 0, y: 0, width: 3, height: 13)
                bar.position = CGPoint(x: CGFloat(i) * 5 + 1.5, y: y)
            }
            CATransaction.commit()
        }

        override func viewDidChangeEffectiveAppearance() {
            super.viewDidChangeEffectiveAppearance()
            applyColor()
        }

        // Animations are dropped when the layer leaves the window; restart on return.
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if window != nil { applyMotion(animated: false) }
        }

        func update(color: NSColor, live: Bool) {
            self.color = color
            applyColor()
            guard live != self.live else { return }
            self.live = live
            applyMotion(animated: true)
        }

        private func applyColor() {
            effectiveAppearance.performAsCurrentDrawingAppearance {
                CATransaction.begin(); CATransaction.setDisableActions(true)
                for bar in bars { bar.backgroundColor = color.cgColor }
                CATransaction.commit()
            }
        }

        private func applyMotion(animated: Bool) {
            let now = CACurrentMediaTime()
            for (i, bar) in bars.enumerated() {
                bar.removeAnimation(forKey: "pulse")
                if live {
                    bar.transform = CATransform3DMakeScale(1, 0.3, 1)
                    let a = CABasicAnimation(keyPath: "transform.scale.y")
                    a.fromValue = 0.3
                    a.toValue = 1
                    a.duration = 0.5
                    a.autoreverses = true
                    a.repeatCount = .infinity
                    a.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                    a.beginTime = now + Double(i) * 0.15
                    a.fillMode = .backwards
                    bar.add(a, forKey: "pulse")
                } else {
                    CATransaction.begin()
                    CATransaction.setAnimationDuration(animated ? 0.2 : 0)
                    CATransaction.setAnimationTimingFunction(CAMediaTimingFunction(name: .easeOut))
                    bar.transform = CATransform3DMakeScale(1, Self.rest[i], 1)
                    CATransaction.commit()
                }
            }
        }
    }
}
