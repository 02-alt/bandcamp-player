import SwiftUI
import AVFoundation

/// Full album screen — cover, info, actions, and the tracklist.
struct AlbumDetailView: View {
    let album: Album
    @EnvironmentObject var state: AppState
    @EnvironmentObject var player: PlayerEngine
    @Environment(\.palette) private var basePalette
    /// Over a bespoke album skin (teal/ocean/black wash) the app's normal muted greys drown out;
    /// swap in high-contrast inks so the tracklist, numbers and section headers stay legible.
    private var p: Palette { AlbumTheme.ink(over: basePalette, for: live) ?? basePalette }
    /// Over a bespoke skin the circular controls + Play button ride on real Liquid Glass so they
    /// read on any background. Dark skins → dark glass + white glyphs; the light-sky skin → a
    /// light see-through glass + dark navy glyphs (readable on both the blue sky and white halo).
    private var themedControls: Bool { AlbumTheme.hasBackground(live) }
    private var controlInk: Color { themedControls ? .white : p.text }
    /// Glass backing tint override for themed controls — nil = the app's default Liquid Glass.
    private var controlGlassTint: Color? { nil }
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.pageMargin) private var pageMargin
    #if os(iOS)
    /// Compact height = iPhone landscape. Drives the two-column layout — reliably, unlike a
    /// GeometryReader width/height check which reports stale sizes mid-rotation.
    @Environment(\.verticalSizeClass) private var vSize
    #endif

    @State private var tracks: [Track] = []
    @State private var loading = true
    /// Lengths read from local files (imports, downloads), which carry no `duration` of their own.
    @State private var fileDurations: [URL: TimeInterval] = [:]
    /// The page's width (the window's, or the Split View pane's), for sizing the cover.
    /// Starts at the window's width (on iOS), so the first layout is the real one: starting at 0
    /// laid the whole page out twice as it opened.
    @State private var pageWidth: CGFloat = Self.initialWidth
    /// Lengths read earlier this session, so reopening a downloaded album shows them at once.
    @MainActor private static var knownDurations: [URL: TimeInterval] = [:]
    /// Cover-derived palette for the bespoke album skin (empty → the skin's built-in ramp).
    @State private var creditsShown = false          // read-only album-wide credits
    @State private var editCreditsShown = false      // editable credits (Manage ▸ Album credits…)
    @State private var editShown = false
    @State private var trackRef: TrackRef?
    @State private var coverZoomed = false
    #if os(iOS)
    /// On a tab's overlay: this page came out of a library cover (see `AlbumMorph`).
    @Environment(\.albumOverlay) private var inOverlay
    @Environment(\.albumBack) private var albumBack
    #endif
    @State private var extras: BandcampClient.Extras?
    @State private var showArtist = false
    /// Cached per-album listening rollup (count + first/last), computed once on open.
    @State private var albumHist = AlbumHistory()
    #if os(iOS)
    /// One-time bottom sheet telling people Play can start a First Listen.
    @State private var firstListenTipShown = false
    @AppStorage("cabin.firstListenHoldTipSeen") private var firstListenTipSeen = false
    @MainActor private static var tipReplayed = false
    #endif
    @Namespace private var coverNS

    /// Other albums by this artist already in the library.
    private var moreByArtist: [Album] {
        var seen = Set<String>()
        return state.albums
            .filter { $0.id != album.id && $0.artist.caseInsensitiveCompare(live.artist) == .orderedSame }
            .filter { seen.insert($0.dedupeKey).inserted }
    }

    /// Identifies a track for the per-track credits sheet.
    private struct TrackRef: Identifiable { let id = UUID(); let title: String; let index: Int }

    private static var initialWidth: CGFloat {
        #if os(iOS)
        UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first?.keyWindow?.bounds.width ?? 0
        #else
        0
        #endif
    }
    private var isCurrentAlbum: Bool { state.nowPlayingAlbumID == album.id }
    /// The live album from state, so cover/title/credits update as enrichment lands.
    private var live: Album { state.album(id: album.id) ?? album }
    /// Public Bandcamp page to share (nil for imported albums with no online page).
    private var shareURL: URL? { live.bandcampItemURL.flatMap { URL(string: $0) } }

    /// Built once, hidden, shortly after launch (`PageWarmup`): no tasks, no sheets. Opening the
    /// first album of a session cost ~100 ms of one-time setup (types, symbols, glass), which
    /// stalled the cover flight; a second open costs ~2 frames.
    var warmup = false

    var body: some View {
        if warmup {
            page.onAppear { tracks = state.cachedTracks(for: album) ?? [] }
        } else {
            decorated
        }
    }

    private var page: some View {
        ZStack(alignment: .top) {
            // The shared background, taken from this album's cover: its bespoke skin when it has one
            // (Honestly Nevermind, Forever Alone…), else the cover-washed wall (white) or glow (dark).
            CabinBackground(album: live)
                #if os(iOS)
                .modifier(MorphBackdrop(id: live.id, morph: state.albumMorph))
                #endif

            content

            // Tap-to-zoom cover lightbox.
            if coverZoomed { lightbox }
        }
    }

    private var decorated: some View {
        page
        #if os(iOS)
        .task(id: album.id) {
            // Test hook: YOIN_FLTIP=1 replays the tip — once per launch, not every time the page reappears.
            if !Self.tipReplayed, ProcessInfo.processInfo.environment["YOIN_FLTIP"] != nil {
                Self.tipReplayed = true
                firstListenTipSeen = false
            }
            guard !firstListenTipSeen, live.isPlayable else { return }
            try? await Task.sleep(nanoseconds: 700_000_000)   // let the page settle first
            firstListenTipShown = true
        }
        #endif
        #if os(macOS)
        .clipShape(RoundedRectangle(cornerRadius: Radius.card, style: .continuous))
        #endif
        #if os(iOS)
        // A cached tracklist is there from the first frame, so the page comes up whole as it morphs.
        .onAppear {
            guard tracks.isEmpty, let cached = state.cachedTracks(for: album) else { return }
            tracks = cached
            extras = state.cachedExtras(for: album)
            loading = false
        }
        #endif
        .task(id: album.id) { await load() }
        .task(id: tracks.map(\.streamURL)) { await morphSettled(); await loadFileDurations() }
        .task(id: album.id) { await morphSettled(); albumHist = state.albumHistory(for: album) }
        .sheet(isPresented: $creditsShown) {
            #if os(iOS)
            // Credited names push their credit profile inside the sheet; opening an album or an
            // artist from a profile closes the sheet first.
            NavigationStack {
                CreditsSheet(albumID: album.id, readOnly: true)
                    .toolbarVisibility(.hidden, for: .navigationBar)
                    .creditDestinations()
            }
            .environment(\.palette, basePalette).environmentObject(state)
            .environment(\.creditLeave) { action in
                creditsShown = false
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { action() }
            }
            #else
            CreditsSheet(albumID: album.id, readOnly: true)
                .environment(\.palette, basePalette).environmentObject(state)
            #endif
        }
        .sheet(isPresented: $editCreditsShown) {
            CreditsSheet(albumID: album.id, readOnly: false)
                .environment(\.palette, basePalette).environmentObject(state)
        }
        .sheet(item: $trackRef) { ref in
            TrackCreditsSheet(albumID: album.id, title: ref.title, index: ref.index)
                .environment(\.palette, basePalette).environmentObject(state)
        }
        .sheet(isPresented: $editShown) {
            EditDetailsSheet(albumID: album.id)
                .environment(\.palette, basePalette).environmentObject(state)
        }
        #if os(iOS)
        // The full artist page (avatar, Play, bio, discography), pushed on this tab's stack.
        .navigationDestination(isPresented: $showArtist) {
            ArtistDetailView(artist: live.artist, sourceURL: live.bandcampItemURL)
                .environment(\.palette, basePalette)
        }
        .sheet(isPresented: $firstListenTipShown, onDismiss: { firstListenTipSeen = true }) {
            firstListenTip
                .presentationDetents([.height(360)])
                .presentationDragIndicator(.visible)
                // Solid (see-through glass made it unreadable) and a step lighter than the page in
                // dark mode, like iOS's elevated sheets, so its edge reads against the album behind.
                .presentationBackground(basePalette.scheme == .dark ? Color(white: 0.14) : .white)
        }
        #endif
        .onAppear { consumeEditRequest() }
        .onChange(of: state.editRequestID) { _, _ in consumeEditRequest() }
    }

    // MARK: - Composed content

    @ViewBuilder private var content: some View {
        #if os(iOS)
        // Landscape gets a two-column "poster" layout; portrait stacks vertically. Decide by
        // size class (updates cleanly on rotation) but size the landscape columns off geometry.
        GeometryReader { geo in
            Group {
                // Landscape disabled for now
                if LandscapeLayouts.enabled && vSize == .compact {
                    landscapeContent(size: geo.size)
                } else {
                    // Content extends under the status bar; SwiftUI's automatic top safe-area inset
                    // keeps the first row clear, and the native scroll-edge effect frosts whatever
                    // scrolls up into that band.
                    portraitContent
                }
            }
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { pageWidth = $0 }
        }
        #else
        VStack(alignment: .leading, spacing: Space.s6) {
            header
            coverInfo
            Divider().overlay(p.edgeSoft)
            ScrollView { trackListContent }.scrollIndicators(.hidden)
        }
        .padding(Space.s7)
        #endif
    }

    #if os(iOS)
    /// The floating top controls' size: Apple's 44 × 44 pt minimum hit target (HIG, Buttons /
    /// Accessibility), drawn as Liquid Glass so they read over any artwork.
    static let topControl: CGFloat = 44
    /// Space between the top controls and the cover beneath: the standard 16 pt.
    static let topControlGap: CGFloat = Space.s4
    #endif

    @ViewBuilder private var header: some View {
        #if os(iOS)
        HStack {
            Button {
                // Opened from a library cover: the cover flies home into it.
                if let albumBack { albumBack() } else if inOverlay { state.albumMorph.close() } else { state.openedAlbumID = nil }
            } label: {
                Image(systemName: "chevron.left").scaledFont(17, weight: .semibold)
                    .foregroundStyle(controlInk)
                    .frame(width: Self.topControl, height: Self.topControl)
                    .modifier(SkinControlChip(glass: themedControls, glassFill: p.glassFill, edgeSoft: p.edgeSoft, tint: controlGlassTint, top: true))
            }.pressStyle(onInteractiveGlass: true)
            .accessibilityLabel("Back")
            Spacer()
            headerActions
        }
        #else
        HStack {
            Button { state.openedAlbumID = nil } label: {
                HStack(spacing: 6) {
                    Image(systemName: "chevron.left").scaledFont(13, weight: .semibold)
                    Text("Back").scaledFont(13, weight: .semibold)
                }.foregroundStyle(p.muted)
            }.buttonStyle(.soft)
            Spacer()
        }
        #endif
    }

    #if os(iOS)
    #endif

    @ViewBuilder private var coverInfo: some View {
                #if os(iOS)
                VStack(spacing: Space.s5) {
                    // Three-quarters of the page's width, capped so an iPad (or a wide Split View)
                    // doesn't get a cover taller than the screen.
                    let coverSize = min(max(pageWidth, 280) * 0.74, 460)
                    if !coverZoomed {
                        iosCover(size: coverSize)
                    } else {
                        // Hold the cover's place while it's enlarged, so the page doesn't reflow
                        // under the lightbox and the cover lands back where it left.
                        Color.clear.frame(width: coverSize, height: coverHeight(coverSize))
                    }
                    // Come up around the cover as it arrives.
                    iosMeta.modifier(MorphReveal(id: live.id, order: 0, morph: state.albumMorph))
                    iosActions.modifier(MorphReveal(id: live.id, order: 0.5, morph: state.albumMorph))
                }
                .frame(maxWidth: .infinity)
                #else
                HStack(alignment: .bottom, spacing: Space.s6) {
                    ZStack {
                        Color.clear.frame(width: 220, height: 220)   // reserves layout while zoomed
                        if !coverZoomed {
                            AlbumArt(album: live, corner: 18)
                                .frame(width: 220, height: 220)
                                .matchedGeometryEffect(id: "albumCover", in: coverNS)
                                .shadow(color: .black.opacity(0.16), radius: 14, y: 5)
                                .modifier(LinkCursor())
                                .onTapGesture {
                                    withAnimation(reduceMotion ? nil : Motion.zoom) {
                                        coverZoomed = true
                                    }
                                }
                        }
                    }

                    VStack(alignment: .leading, spacing: Space.s3) {
                        Text(live.source == .bandcamp ? "BANDCAMP ALBUM" : "IN YOUR LIBRARY")
                            .scaledFont(11).kerning(1).foregroundStyle(p.muted2)
                        ShimmerTitle(active: AlbumTheme.titleShimmer(for: live) != nil, colors: AlbumTheme.titleShimmer(for: live) ?? []) {
                            Text(live.title).scaledFont(34, weight: .bold).kerning(-0.6)
                                .foregroundStyle(AlbumTheme.titleStyle(for: live) ?? AnyShapeStyle(p.text))
                                .lineLimit(2).truncationMode(.tail)
                        }
                        Text(live.year.isEmpty ? live.artist : "\(live.artist) · \(live.year)")
                            .scaledFont(15).foregroundStyle(p.muted)

                        HStack(spacing: Space.s2) {
                            if live.lossless { Pill(text: live.isDownloaded ? "FLAC · OFFLINE" : "LOSSLESS", filled: true) }
                            Pill(text: live.format)
                        }.padding(.top, 2)

                        HStack(spacing: Space.s3) {
                            Button { state.play(live, on: player) } label: {
                                HStack(spacing: Space.s2) {
                                    Image(systemName: "play.fill").scaledFont(12)
                                    Text("Play").scaledFont(13, weight: .bold)
                                }
                                .foregroundStyle(AlbumTheme.playInk(for: live) ?? p.accentInk)
                                .padding(.vertical, 11).padding(.horizontal, Space.s5)
                                .background(Capsule().fill(AlbumTheme.playFill(for: live) ?? AnyShapeStyle(p.accent)))
                            }
                            .buttonStyle(.soft)
                            .opacity(live.isPlayable ? 1 : 0.4).disabled(!live.isPlayable)

                            circleButton(live.isFavourite ? "heart.fill" : "heart", bounce: live.isFavourite) { state.toggleFavourite(live.id) }
                            downloadButton()

                            Button { creditsShown = true } label: {
                                HStack(spacing: Space.s2) {
                                    Image(systemName: "person.2.fill").scaledFont(12)
                                    Text("Credits").scaledFont(13, weight: .semibold)
                                }
                                .foregroundStyle(p.text)
                                .padding(.vertical, 11).padding(.horizontal, Space.s4)
                                .background(Capsule().fill(p.glassFill))
                                .overlay(Capsule().strokeBorder(p.edgeSoft, lineWidth: 1))
                            }
                            .buttonStyle(.soft)
                        }.padding(.top, Space.s3)
                    }
                    Spacer()
                }
                #endif
    }

    #if os(iOS)
    // MARK: - iOS layouts (portrait stack / landscape poster columns)

    /// Apple-Music-style: the back/⋯ controls float over the artwork (no solid bar), and the
    /// cover + tracks scroll up and dissolve beneath the system's native top scroll-edge blur —
    /// correct strength, neutral (no colour cast from the ambient art wash).
    private var portraitContent: some View {
        ScrollView {
            // Lazy: only what's on screen is built as the page opens (the cover, title, buttons and
            // the first tracks), so it's cheap enough to be live while the cover morphs into it.
            LazyVStack(alignment: .leading, spacing: 0) {
                coverInfo
                    .padding(.horizontal, pageMargin)
                    // Clear the floating controls, plus the standard gap, so the cover never
                    // crowds them.
                    .padding(.top, Space.s2 + Self.topControl + Self.topControlGap)
                    .padding(.bottom, Space.s6 + Space.s5)
                // The tracklist/extras/footer sit straight on the shared background (its veil and
                // wall keep the grey text legible), like every other page. One row each, so the
                // lazy stack builds them as they scroll in.
                Group {
                    trackRows
                    playedStat.padding(.top, Space.s5)
                    moreFromArtist
                    aboutSection
                    albumFooter
                    Color.clear.frame(height: 48)
                }
                .padding(.horizontal, pageMargin)
                .frame(maxWidth: .infinity, alignment: .leading)
                .modifier(MorphReveal(id: live.id, order: 1, morph: state.albumMorph))
            }
        }
        .scrollIndicators(.hidden)
        .scrollEdgeEffectStyle(.soft, for: .top)
        .overlay(alignment: .top) {
            header
                .padding(.horizontal, pageMargin)
                .padding(.top, Space.s2)
                .modifier(MorphReveal(id: live.id, order: 0, morph: state.albumMorph))
        }
    }

    /// Two columns: a fixed-width cover/info "poster" on the left, the tracklist
    /// (and extras) scrolling independently on the right.
    private func landscapeContent(size: CGSize) -> some View {
        // Small inset for the native mini-player accessory (it minimizes on scroll, so the
        // tracklist is free to scroll under it — no big reserved band needed).
        // The poster clears the floating mini-player + tab bar; the tracklist just scrolls
        // under them (Apple-Music style), so it can use the whole height.
        let posterReserve: CGFloat = 104
        let colWidth = min(size.width * 0.40, 380)
        let availH = size.height - 56 - posterReserve   // minus the header
        let coverSize = max(160, min(colWidth, availH - 60))
        return VStack(spacing: 0) {
            landscapeHeader
                .padding(.horizontal, pageMargin)
                .padding(.top, Space.s2)
                .padding(.bottom, Space.s3)
                .modifier(MorphReveal(id: live.id, order: 0, morph: state.albumMorph))
            HStack(alignment: .top, spacing: Space.s6) {
                // Left poster: vertically centred within the space above the mini-player.
                VStack(spacing: 0) {
                    Spacer(minLength: 0)
                    heroColumn(colWidth: colWidth, coverSize: coverSize)
                    Spacer(minLength: 0)
                }
                .frame(width: colWidth).frame(maxHeight: .infinity)
                .padding(.bottom, posterReserve)

                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        trackListContent
                        playedStat.padding(.top, Space.s5)
                        moreFromArtist
                        aboutSection
                        albumFooter
                    }
                    .padding(.trailing, pageMargin)
                    .padding(.bottom, 96)   // last tracks clear the mini-player when scrolled up
                    .modifier(MorphReveal(id: live.id, order: 1, morph: state.albumMorph))
                }
                .scrollIndicators(.hidden)
                .frame(maxHeight: .infinity)
            }
            .padding(.leading, pageMargin)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    /// Landscape header: back button, the Credits·Play·Download actions (which have no room in
    /// the short left column), and the favourite + overflow menu.
    private var landscapeHeader: some View {
        HStack(spacing: Space.s4) {
            Button { if let albumBack { albumBack() } else if inOverlay { state.albumMorph.close() } else { state.openedAlbumID = nil } } label: {
                Image(systemName: "chevron.left").scaledFont(17, weight: .semibold)
                    .foregroundStyle(controlInk)
                    .frame(width: Self.topControl, height: Self.topControl)
                    .modifier(SkinControlChip(glass: themedControls, glassFill: p.glassFill, edgeSoft: p.edgeSoft, tint: controlGlassTint, top: true))
            }.pressStyle(onInteractiveGlass: true)
            .accessibilityLabel("Back")
            Spacer()
            circleButton("person.2.fill", size: 44) { creditsShown = true }
            Button {
                if isPlayerAlbum && player.loadingAlbumID == nil { player.toggle() } else { state.play(live, on: player) }
            } label: {
                HStack(spacing: Space.s2) {
                    if playLoading {
                        ProgressView().controlSize(.small).tint(AlbumTheme.playInk(for: live) ?? p.accentInk)
                    } else {
                        Image(systemName: isPlayerAlbum && player.isPlaying ? "pause.fill" : "play.fill")
                            .scaledFont(14, weight: .bold)
                            .contentTransition(.symbolEffect(.replace))
                    }
                    Text(playLoading ? "Loading…" : isPlayerAlbum && player.isPlaying ? "Pause" : "Play")
                        .scaledFont(16, weight: .bold)
                }
                .foregroundStyle(AlbumTheme.playInk(for: live) ?? p.accentInk)
                .padding(.vertical, 12).padding(.horizontal, Space.s6)
                .background(Capsule().fill(AlbumTheme.playFill(for: live) ?? AnyShapeStyle(p.accent)))
            }
            .buttonStyle(.soft)
            .opacity(live.isPlayable ? 1 : 0.4).disabled(!live.isPlayable)
            circleButton(live.isFavourite ? "heart.fill" : "heart",
                         bounce: live.isFavourite, size: 44) { state.toggleFavourite(live.id) }
            Spacer()
            headerActions
        }
    }

    /// The left poster in landscape: a large cover with the title/artist centred beneath it.
    private func heroColumn(colWidth: CGFloat, coverSize: CGFloat) -> some View {
        VStack(spacing: Space.s4) {
            if !coverZoomed {
                iosCover(size: coverSize)
            } else {
                Color.clear.frame(width: coverSize, height: coverHeight(coverSize))   // reserve layout while zoomed
            }
            VStack(spacing: 4) {
                Text(live.title).scaledFont(20, weight: .bold).kerning(-0.3)
                    .lineLimit(2).multilineTextAlignment(.center).foregroundStyle(p.text)
                Button { showArtist = true } label: {
                    Text(live.year.isEmpty ? live.artist : "\(live.artist) · \(live.year)")
                        .scaledFont(14, weight: .medium).foregroundStyle(p.muted)
                }.buttonStyle(.plain)
                let owners = state.owners(of: live)
                if !owners.isEmpty {
                    HStack(spacing: Space.s2) {
                        OwnersMacaron(friends: owners, size: 20)
                        Text("\(owners.count) friend\(owners.count == 1 ? "" : "s") own this")
                            .scaledFont(11).foregroundStyle(p.muted2)
                    }
                    .padding(.top, 2)
                }
            }
            .modifier(MorphReveal(id: live.id, order: 0, morph: state.albumMorph))
        }
        .frame(width: colWidth)
    }

    /// Stack mode: the page and its lightbox show the crate's sleeve (face, spine, fold).
    private var showsSleeve: Bool { state.crateStyle == .stack }
    /// The page cover's height for a width: a sleeve's face is a touch shorter than a square.
    private func coverHeight(_ size: CGFloat) -> CGFloat { showsSleeve ? size * SleeveCover.aspect : size }

    /// Tappable album cover (shared by both iOS layouts) — drives the zoom lightbox.
    private func iosCover(size: CGFloat) -> some View {
        // Stack mode: the crate's own sleeve (face, spine, fold), so the cover that came out of the
        // crate is the same object here. On the overlay, this is the cover that morphs.
        AlbumPageCover(album: live, size: size, sleeve: showsSleeve, morph: state.albumMorph)
            .matchedGeometryEffect(id: "albumCover", in: coverNS)
            .onTapGesture {
                withAnimation(reduceMotion ? nil : Motion.zoom) { coverZoomed = true }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Album cover, \(live.title)")
            .accessibilityHint("Shows the artwork full screen")
            .accessibilityAddTraits([.isButton, .isImage])
            // QA hook (YOIN_COVER_ZOOM=1, once per launch): enlarge the cover, for screenshots.
            .task {
                guard ProcessInfo.processInfo.environment["YOIN_COVER_ZOOM"] != nil, !Self.qaZoomFired else { return }
                Self.qaZoomFired = true
                try? await Task.sleep(for: .seconds(1.5))
                withAnimation(Motion.zoom) { coverZoomed = true }
            }
    }
    nonisolated(unsafe) private static var qaZoomFired = false

    /// Title, artist/year, and the "friends own this" line — centred.
    private var iosMeta: some View {
        VStack(spacing: Space.s2) {
            ShimmerTitle(active: AlbumTheme.titleShimmer(for: live) != nil, colors: AlbumTheme.titleShimmer(for: live) ?? []) {
                Text(live.title).font(.uiLargeTitle.weight(.bold)).kerning(-0.4)
                    .foregroundStyle(AlbumTheme.titleStyle(for: live) ?? AnyShapeStyle(p.text))
                    .multilineTextAlignment(.center).lineLimit(3)
            }
            Button { showArtist = true } label: {
                Text(live.year.isEmpty ? live.artist : "\(live.artist) · \(live.year)")
                    .font(.uiTitle3.weight(.medium)).foregroundStyle(p.muted)
            }.buttonStyle(.plain)
            if let pre = live.preorder { preorderBanner(pre).padding(.top, 2) }
            let owners = state.owners(of: live)
            if !owners.isEmpty {
                HStack(spacing: Space.s2) {
                    OwnersMacaron(friends: owners, size: 22)
                    Text("\(owners.count) friend\(owners.count == 1 ? "" : "s") you follow own this")
                        .scaledFont(12).foregroundStyle(p.muted2)
                }
                .padding(.top, 2)
            }
            metaRibbons
        }
    }

    /// The compact "your history" line + the occasional anniversary / first-listen ribbon, shown
    /// under the title. All derived from cached history + the Bandcamp purchase date.
    @ViewBuilder private var metaRibbons: some View {
        if let years = anniversaryYears {
            ribbon("party.popper.fill",
                   "\(years) year\(years == 1 ? "" : "s") in your library today",
                   tint: .pink)
                .padding(.top, 4)
        }
    }

    private func ribbon(_ icon: String, _ text: String, tint: Color) -> some View {
        HStack(spacing: 5) {
            Image(systemName: icon).scaledFont(11, weight: .semibold)
            Text(text).scaledFont(12, weight: .semibold)
        }
        .foregroundStyle(tint)
        .padding(.vertical, 5).padding(.horizontal, 10)
        .background(Capsule().fill(tint.opacity(0.12)))
    }

    /// e.g. "Played 12× · first listen Mar 2024 · last night".
    private var historySummary: String {
        var parts = ["Played \(albumHist.count)×"]
        if let first = albumHist.first {
            parts.append("first listen \(Self.monthYear.string(from: first))")
        }
        if let last = albumHist.last {
            parts.append("last \(Self.relative.localizedString(for: last, relativeTo: Date()))")
        }
        return parts.joined(separator: " · ")
    }

    /// Whole years since the Bandcamp purchase, but only when today is that anniversary date.
    private var anniversaryYears: Int? {
        guard let added = live.dateAdded else { return nil }
        let cal = Calendar.current
        let now = Date()
        guard cal.component(.month, from: added) == cal.component(.month, from: now),
              cal.component(.day, from: added) == cal.component(.day, from: now) else { return nil }
        let years = cal.dateComponents([.year], from: added, to: now).year ?? 0
        return years >= 1 ? years : nil
    }

    private static let monthYear: DateFormatter = {
        let f = DateFormatter(); f.dateFormat = "MMM yyyy"; return f
    }()
    private static let relative = RelativeDateTimeFormatter()

    /// Apple-Music-style action row: Credits · big Play pill · Download.
    private var iosActions: some View {
        HStack(spacing: Space.s4) {
            circleButton("person.2.fill", size: 52) { creditsShown = true }

            // Tap plays; hold shows the standard iOS context menu — the pill lifts in place and
            // Play / Shuffle / First Listen appear beneath it (system haptic included). A Menu with
            // a primary action instead morphed the pill into a left-aligned panel.
            // A pre-order only has its singles so far — say so on the button.
            let playLabel = live.preorder.map { "Play \($0.releasedCount) available" } ?? "Play"
            // This album already in the player: the button pauses / resumes it rather than
            // restarting from track 1; a spinner while it's being fetched or buffered.
            Button {
                if isPlayerAlbum && player.loadingAlbumID == nil { player.toggle() } else { state.play(live, on: player) }
            } label: { playPill(playLoading ? "Loading…" : isPlayerAlbum && player.isPlaying ? "Pause" : playLabel) }
                .buttonStyle(.soft(press: Press.large))
                .contentShape(.contextMenuPreview, Capsule())   // lift as a clean pill
                .contextMenu { playMenuItems(playLabel) }
                .opacity(live.isPlayable ? 1 : 0.4).disabled(!live.isPlayable)
                .accessibilityHint("Hold for Shuffle and First Listen")

            circleButton(live.isFavourite ? "heart.fill" : "heart",
                         bounce: live.isFavourite, size: 52) { state.toggleFavourite(live.id) }
        }
        .padding(.top, Space.s2)
    }

    @ViewBuilder private func playMenuItems(_ playLabel: String) -> some View {
        Button { state.play(live, on: player) } label: { Label(playLabel, systemImage: "play.fill") }
        Button { state.play(live, on: player, shuffled: true) } label: { Label("Shuffle", systemImage: "shuffle") }
        Button { state.startFirstListen(live) } label: { Label("First Listen", systemImage: "sparkles") }
    }

    /// The album in the player (the current track's own album wins over `nowPlayingAlbumID`).
    private var isPlayerAlbum: Bool { player.playingAlbumID(fallback: state.nowPlayingAlbumID) == live.id }
    private var playLoading: Bool { player.isLoading && (isPlayerAlbum || player.loadingAlbumID == live.id) }

    private func playPill(_ title: String) -> some View {
        HStack(spacing: Space.s2) {
            if playLoading {
                ProgressView().controlSize(.small)
                    .tint(AlbumTheme.isLightSkin(live) ? controlInk : (AlbumTheme.playInk(for: live) ?? p.accentInk))
            } else {
                Image(systemName: isPlayerAlbum && player.isPlaying ? "pause.fill" : "play.fill")
                    .scaledFont(15, weight: .bold)
                    .contentTransition(.symbolEffect(.replace))
            }
            Text(title)
                .scaledFont(17, weight: .bold)
                .lineLimit(1).minimumScaleFactor(0.8)
        }
        .foregroundStyle(AlbumTheme.isLightSkin(live) ? controlInk : (AlbumTheme.playInk(for: live) ?? p.accentInk))
        .padding(.horizontal, Space.s4)   // a long label ("Play 3 available") never meets the edge
        .frame(maxWidth: .infinity)
        .padding(.vertical, 15)
        .modifier(PlayBackground(glass: AlbumTheme.isLightSkin(live),
                                 fill: AlbumTheme.playFill(for: live) ?? AnyShapeStyle(p.accent),
                                 tint: controlGlassTint))
    }

    /// One-time bottom sheet (first album page opened) explaining tap-vs-hold on Play.
    private var firstListenTip: some View {
        VStack(spacing: Space.s5) {
            // A small eyebrow, not an icon — a big play glyph up here read as a tappable button.
            VStack(spacing: 6) {
                Text("TIP").scaledFont(12, weight: .bold).kerning(1.5)
                    .foregroundStyle(basePalette.muted)
                Text("Two ways to press Play").font(.title2.bold())
                    .foregroundStyle(basePalette.text)
            }
            .padding(.top, Space.s5)

            VStack(alignment: .leading, spacing: Space.s4) {
                firstListenTipRow("hand.tap.fill", "**Tap** to play the album as usual.")
                firstListenTipRow("sparkles", "**Hold** for a First Listen — just you and the record, start to finish, nothing else on screen.")
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            Spacer(minLength: 0)
            Button { firstListenTipShown = false } label: {
                Text("Got it").font(.headline).frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .tint(basePalette.accent)
            .foregroundStyle(basePalette.accentInk)
        }
        .padding(.horizontal, Space.s5)
        .padding(.bottom, Space.s4)
    }

    private func firstListenTipRow(_ symbol: String, _ text: LocalizedStringKey) -> some View {
        HStack(spacing: Space.s3) {
            Image(systemName: symbol)
                .scaledFont(20, weight: .semibold)
                .frame(width: 32)
            Text(text).font(.body)
        }
        .foregroundStyle(basePalette.text)
    }
    #endif

    /// The lightbox's cover: in Stack mode the same sleeve as the page, scaled up (spine with
    /// artist/title, shading, fold), so the zoom morphs one sleeve into a bigger one; elsewhere
    /// the plain rounded cover.
    @ViewBuilder private func enlargedCover(side: CGFloat) -> some View {
        #if os(iOS)
        if showsSleeve {
            SleeveCover(album: live, image: ArtworkCache.loadedCover(live))
                .frame(width: side, height: side * SleeveCover.aspect)
        } else {
            AlbumArt(album: live, corner: 28).frame(width: side, height: side)
        }
        #else
        AlbumArt(album: live, corner: 28).frame(width: side, height: side)
        #endif
    }

    private var sleeveZoom: Bool {
        #if os(iOS)
        showsSleeve
        #else
        false
        #endif
    }

    @ViewBuilder private var lightbox: some View {
        GeometryReader { geo in
            let plain = min(min(geo.size.width, geo.size.height) - 120, 640)
            // The sleeve fills the width (less the page margins) so it reads as a real enlargement
            // of the page's sleeve — the plain cover's inset made it smaller than the page on iPhone.
            let side = sleeveZoom ? min(geo.size.width - 2 * Space.s5, geo.size.height - 200, 640) : plain
            ZStack {
                Rectangle().fill(.black.opacity(0.82)).ignoresSafeArea()
                    .transition(.opacity)
                enlargedCover(side: max(side, 200))
                    .matchedGeometryEffect(id: "albumCover", in: coverNS)
                    .shadow(color: .black.opacity(0.6), radius: 50, y: 24)
                    .modifier(LinkCursor())
            }
            .frame(width: geo.size.width, height: geo.size.height)
            .contentShape(Rectangle())
            .onTapGesture {
                withAnimation(reduceMotion ? nil : Motion.zoom) { coverZoomed = false }
            }
            // Full-screen artwork: VoiceOver stays inside it, and a tap or the escape gesture closes.
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Album artwork, \(live.title)")
            .accessibilityHint("Double-tap to close")
            .accessibilityAddTraits([.isModal, .isImage, .isButton])
            .accessibilityAction { withAnimation(reduceMotion ? nil : Motion.zoom) { coverZoomed = false } }
            .accessibilityAction(.escape) { withAnimation(reduceMotion ? nil : Motion.zoom) { coverZoomed = false } }
        }
        .zIndex(10)
    }

    /// Auto-open the Edit sheet when something (e.g. Combine) requested it for this album.
    private func consumeEditRequest() {
        if state.editRequestID == album.id {
            state.editRequestID = nil
            editShown = true
        }
    }

    #if os(iOS)
    /// Shared action list for a track, used by both the row's "…" menu and its long-press menu.
    private func trackMenuItems(_ i: Int, _ track: Track) -> [AppMenuItem] {
        [
            AppMenuItem(title: "Play", systemImage: "play.fill") {
                state.nowPlayingAlbumID = album.id; player.play(tracks, startAt: i)
            },
            AppMenuItem(title: "Play next", systemImage: "text.insert") { player.playNext([track]) },
            AppMenuItem(title: "Add to queue", systemImage: "text.append") { player.addToQueue([track]) },
            AppMenuItem(title: state.isLiked(track) ? "Unlike" : "Like",
                        systemImage: state.isLiked(track) ? "heart.slash" : "heart") {
                state.toggleLikedSong(track)
            },
            AppMenuItem(title: "Add to playlist", systemImage: "music.note.list",
                        children: playlistChildren(i, track)),
            AppMenuItem(title: "Start radio", systemImage: "antenna.radiowaves.left.and.right") {
                state.startRadio(album: live, track: track, on: player)
            },
            .divider(),
            AppMenuItem(title: "View credits", systemImage: "person.2.fill") {
                trackRef = TrackRef(title: track.title, index: i)
            },
        ]
    }

    /// The "Add to playlist" submenu for a track: a new playlist, or any existing one.
    private func playlistChildren(_ i: Int, _ track: Track) -> [AppMenuItem] {
        var kids: [AppMenuItem] = [
            AppMenuItem(title: "New playlist…", systemImage: "plus") {
                state.createPlaylistAndAdd(track: track, index: i, of: live)
            }
        ]
        for pl in state.playlists.filter({ $0.kind == .playlist }) {
            kids.append(AppMenuItem(title: pl.name, systemImage: "music.note.list") {
                state.addTrack(track, index: i, of: live, toPlaylist: pl.id)
            })
        }
        return kids
    }
    #endif

    private func trackRow(_ i: Int, _ track: Track, number: Int? = nil) -> some View {
        // Match on identity OR title/index — the detail list and the player queue are
        // resolved separately, so their Track UUIDs differ even for the same song.
        let isCurrentTrack = player.current?.id == track.id
            || player.current?.title == track.title
            || (player.current != nil && player.index == i)
        let playing = isCurrentAlbum && isCurrentTrack
        #if os(iOS)
        return AlbumTrackRow(number: number ?? i + 1, track: track, playing: playing,
                             isPlaying: player.isPlaying, duration: duration(of: track), p: p,
                             shareURL: shareURL, menuItems: { trackMenuItems(i, track) }) {
            state.nowPlayingAlbumID = album.id; player.play(tracks, startAt: i)
        }
        #else
        return Button {
            state.nowPlayingAlbumID = album.id
            player.play(tracks, startAt: i)
        } label: {
            HStack(spacing: Space.s4) {
                ZStack {
                    if playing && player.isPlaying {
                        NowPlayingBars(color: p.accent)
                    } else if playing {
                        Image(systemName: "pause.fill").scaledFont(11).foregroundStyle(p.accent)
                    } else {
                        Text("\(i + 1)").scaledFont(13, design: .monospaced).foregroundStyle(p.muted2)
                    }
                }.frame(width: 26)
                Text(track.title).scaledFont(14, weight: playing ? .semibold : .regular)
                    .foregroundStyle(playing ? p.accent : p.text.opacity(0.85)).lineLimit(1)
                Spacer()
            }
            .padding(.vertical, Space.s3).padding(.horizontal, Space.s3)
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(playing ? p.glassFill : .clear))
            .contentShape(Rectangle())
            .hoverHighlight(cornerRadius: 10, active: playing)
        }
        .buttonStyle(.soft(hover: 1.0, press: Press.surface, brighten: 0))
        .appContextMenu {
            [
                AppMenuItem(title: "Play", systemImage: "play.fill") {
                    state.nowPlayingAlbumID = album.id; player.play(tracks, startAt: i)
                },
                AppMenuItem(title: "View credits", systemImage: "person.2.fill") {
                    trackRef = TrackRef(title: track.title, index: i)
                }
            ]
        }
        #endif
    }

    @ViewBuilder
    private var trackListContent: some View {
        VStack(alignment: .leading, spacing: Space.s3) {
            HStack {
                SectionTitle("Tracks").environment(\.palette, p)
                Spacer()
                #if os(macOS)
                Text("Right-click a track for its credits")
                    .scaledFont(11).foregroundStyle(p.muted2)
                #endif
            }
            if loading {
                OrbLoadingRow(text: "Loading tracks…", size: 64)
            } else if tracks.isEmpty {
                Text("Couldn't load tracks for this album.")
                    .scaledFont(13).foregroundStyle(p.muted)
                    .frame(maxWidth: .infinity, minHeight: 120)
            } else if let pre = live.preorder, pre.releasedCount == tracks.count {
                preorderTrackList(pre)
            } else {
                VStack(spacing: 0) {
                    ForEach(Array(tracks.enumerated()), id: \.element.id) { i, track in
                        trackRow(i, track)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        // Loading row → tracklist crossfades (and the page below settles) instead of jumping.
        .animation(.easeOut(duration: 0.22), value: loading)
    }

    #if os(iOS)
    /// The tracklist as separate rows, for the portrait page's lazy stack: its title, then each
    /// track, so only the ones on screen are built.
    @ViewBuilder private var trackRows: some View {
        SectionTitle("Tracks").environment(\.palette, p)
            .padding(.bottom, Space.s3)
        if loading {
            OrbLoadingRow(text: "Loading tracks…", size: 64)
        } else if tracks.isEmpty {
            Text("Couldn't load tracks for this album.")
                .scaledFont(13).foregroundStyle(p.muted)
                .frame(maxWidth: .infinity, minHeight: 120)
        } else if let pre = live.preorder, pre.releasedCount == tracks.count {
            preorderTrackList(pre)
        } else {
            ForEach(Array(tracks.enumerated()), id: \.element.id) { i, track in
                trackRow(i, track)
            }
        }
    }
    #endif

    /// "Pre-order · Out 6 Nov" with how much of it you can already hear — so a pre-order reads as
    /// a coming album, not a broken 3-track one.
    private func preorderBanner(_ pre: Preorder) -> some View {
        HStack(spacing: 6) {
            Image(systemName: "clock.fill").scaledFont(11, weight: .bold)
            Text("Pre-order · Out \(pre.shortDate)").scaledFont(12, weight: .bold)
            Text("· \(pre.releasedCount) of \(pre.tracks.count) out").scaledFont(12, weight: .medium)
                .foregroundStyle(controlInk.opacity(0.7))
        }
        .foregroundStyle(controlInk)
        .padding(.horizontal, 12).padding(.vertical, 6)
        .background(Capsule().fill(p.accent.opacity(0.18)))
        .overlay(Capsule().strokeBorder(p.accent.opacity(0.45), lineWidth: 1))
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Pre-order, out \(pre.countdown). \(pre.releasedCount) of \(pre.tracks.count) tracks are out now.")
    }

    /// A pre-order's whole tracklist in album order: the released singles play as usual, the rest
    /// are listed dimmed with the release date, so it doesn't read as a 3-track album.
    private func preorderTrackList(_ pre: Preorder) -> some View {
        var playable = 0
        let rows: [(number: Int, listed: Preorder.ListedTrack, playIndex: Int?)] = pre.tracks.enumerated().map { n, t in
            defer { if t.released { playable += 1 } }
            return (n + 1, t, t.released ? playable : nil)
        }
        let waiting = pre.tracks.count - pre.releasedCount
        return VStack(alignment: .leading, spacing: 0) {
            ForEach(rows, id: \.number) { row in
                if let i = row.playIndex, tracks.indices.contains(i) {
                    trackRow(i, tracks[i], number: row.number)
                } else {
                    unreleasedRow(number: row.number, title: row.listed.title, date: pre.shortDate)
                }
            }
            if waiting > 0 {
                Label("\(waiting) more track\(waiting == 1 ? "" : "s") arrive\(waiting == 1 ? "s" : "") \(pre.countdown) (\(pre.shortDate)).",
                      systemImage: "calendar")
                    .scaledFont(13).foregroundStyle(p.muted2)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, Space.s3)
            }
        }
    }

    /// A pre-order track that isn't out yet: same rhythm as a playable row, dimmed and not
    /// tappable, with a clock and the release date where the ••• menu would be.
    private func unreleasedRow(number: Int, title: String, date: String) -> some View {
        HStack(spacing: Space.s4) {
            Text("\(number)").scaledFont(15).foregroundStyle(p.muted2.opacity(0.6))
                .frame(width: 24)
            Text(title).scaledFont(17, weight: .semibold)
                .foregroundStyle(p.text.opacity(0.6)).lineLimit(1)
            Spacer(minLength: Space.s2)
            Label(date, systemImage: "clock")
                .scaledFont(12, weight: .semibold).foregroundStyle(p.muted2)
                .labelStyle(.titleAndIcon)
        }
        .frame(minHeight: 44)
        .padding(.vertical, 4)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Track \(number), \(title), not released yet — out on \(date)")
    }

    #if os(iOS)
    /// True when the download/checkmark control is showing, so the top-right pair renders as a
    /// merged capsule (else the ⋯ sits alone as a circle).
    private var showsDownload: Bool {
        (album.canDownload && state.downloads[album.id] != .done) || album.isDownloaded
    }

    /// Top-right actions: download + an "…" menu, sharing one Liquid Glass capsule so they merge
    /// into a single Apple-style pill (with a hairline divider) rather than two separate circles.
    private var headerActions: some View {
        HStack(spacing: 0) {
            if showsDownload {
                downloadButton(size: Self.topControl, bare: true)
                Rectangle().fill(controlInk.opacity(0.18)).frame(width: 1, height: 22)
            }
            Menu {
                Button { creditsShown = true } label: { Label("Credits", systemImage: "person.2.fill") }
                if let url = shareURL {
                    ShareLink(item: url, subject: Text(live.title),
                              message: Text("\(live.title) — \(live.artist)")) {
                        Label("Share", systemImage: "square.and.arrow.up")
                    }
                }
                Menu {
                    Button { state.createPlaylistAndAdd(live) } label: { Label("New playlist…", systemImage: "plus") }
                    ForEach(state.playlists.filter { $0.kind == .playlist }) { pl in
                        Button { state.addAlbum(live, toPlaylist: pl.id) } label: { Text(pl.name) }
                    }
                } label: { Label("Add to playlist", systemImage: "music.note.list") }
                Divider()
                // Maintenance actions — editing details, credits fetch/edit/reset — under Manage.
                Menu {
                    Button { editShown = true } label: { Label("Edit details", systemImage: "pencil") }
                    Button { editCreditsShown = true } label: { Label("Album credits…", systemImage: "square.and.pencil") }
                    if live.canResetToOriginal {
                        Button { state.resetToOriginal(albumID: live.id) } label: {
                            Label("Reset to original", systemImage: "arrow.uturn.backward")
                        }
                    }
                } label: { Label("Manage", systemImage: "slider.horizontal.3") }
                Divider()
                Button(role: .destructive) {
                    state.deleteAlbums([live.id]); state.openedAlbumID = nil
                } label: { Label("Remove from library", systemImage: "trash") }
            } label: {
                Image(systemName: "ellipsis").scaledFont(17, weight: .semibold)
                    .foregroundStyle(controlInk)
                    .frame(width: Self.topControl, height: Self.topControl)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel("More")
        }
        // Several buttons share this capsule: plain (non-interactive) glass, so each button
        // presses on its own instead of the whole capsule lighting up.
        .topControlGlass(in: Capsule(), interactive: false)
    }
    #endif

    @ViewBuilder
    private func downloadButton(size: CGFloat = 40, top: Bool = false, bare: Bool = false) -> some View {
        // One stable slot that crossfades arrow → orb → checkmark, instead of three views that
        // snap. The checkmark is a status, not a button (it used to be a press-able no-op).
        let phase = downloadPhase
        ZStack {
            switch phase {
            case 1:
                circleProgress(size: size, bare: bare).transition(.opacity.combined(with: .scale(scale: 0.85)))
            case 2:
                doneBadge(size: size, top: top, bare: bare).transition(.opacity.combined(with: .scale(scale: 0.85)))
            case 0:
                circleButton("arrow.down", size: size, top: top, bare: bare) { state.download(album) }
                    .transition(.opacity.combined(with: .scale(scale: 0.85)))
            default:
                EmptyView()
            }
        }
        .animation(Motion.settle, value: phase)
        // Success haptic when THIS album finishes while you're looking at it (not per album
        // during a bulk "Prep for trip" download).
        .sensoryFeedback(.success, trigger: phase) { old, new in old == 1 && new == 2 }
    }

    /// 0 = can download, 1 = downloading, 2 = downloaded, -1 = nothing to show.
    private var downloadPhase: Int {
        if album.canDownload, state.downloads[album.id] != .done {
            return state.downloads[album.id] == .downloading ? 1 : 0
        }
        return album.isDownloaded ? 2 : -1
    }

    /// "Downloaded" — same footprint as the round buttons, but inert.
    private func doneBadge(size: CGFloat, top: Bool, bare: Bool) -> some View {
        let icon = Image(systemName: "checkmark").scaledFont(size * 0.36, weight: .semibold)
            .foregroundStyle(controlInk)
            .frame(width: size, height: size)
        return Group {
            if bare { icon }
            else { icon.modifier(SkinControlChip(glass: themedControls, glassFill: p.glassFill, edgeSoft: p.edgeSoft, tint: controlGlassTint, top: top)) }
        }
        .accessibilityLabel("Downloaded")
    }

    /// The orb sits inside the button's footprint; `bare` drops the chip inside a merged glass capsule.
    private func circleProgress(size: CGFloat = 40, bare: Bool = false) -> some View {
        OrbLoader(size: size * 0.62)
            .frame(width: size, height: size)
            .background {
                if !bare {
                    Circle().fill(p.glassFill).overlay(Circle().strokeBorder(p.edgeSoft, lineWidth: 1))
                }
            }
            .accessibilityElement()
            .accessibilityLabel("Downloading")
    }

    /// `bare` skips the per-button glass chip — used when several controls share one merged
    /// Liquid Glass capsule (e.g. the top-right download + ⋯ group), Apple-style.
    private func circleButton(_ system: String, bounce: Bool = false, size: CGFloat = 40, top: Bool = false, bare: Bool = false, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            let icon = Image(systemName: system).scaledFont(size * 0.36).foregroundStyle(controlInk)
                .contentTransition(.symbolEffect(.replace))
                .symbolEffect(.bounce, value: bounce)
                .frame(width: size, height: size)
            if bare {
                icon
            } else {
                icon.modifier(SkinControlChip(glass: themedControls, glassFill: p.glassFill, edgeSoft: p.edgeSoft, tint: controlGlassTint, top: top))
            }
        }.pressStyle(onInteractiveGlass: !bare && (top || themedControls))
        .symbolButtonAccessibility(system)
    }

    /// Waits while this page's cover is still morphing in (or out): what would stall it goes after.
    private func morphSettled() async {
        #if os(iOS)
        if inOverlay { await state.albumMorph.settled() }
        #endif
    }

    private func load() async {
        // Show a cached tracklist immediately (offline, single-track, a prior visit, or a persisted
        // page from a previous launch) — no spinner.
        if let cached = state.cachedTracks(for: album) {
            // (Already there if `onAppear` put it there: don't redraw the page for nothing.)
            if tracks.map(\.streamURL) != cached.map(\.streamURL) { tracks = cached }
            if extras == nil { extras = state.cachedExtras(for: album) }
            if loading { loading = false }
            // A persisted (stale) page has expired stream URLs, and extras may still be missing —
            // refresh in the background. The display already showed instantly above.
            if state.isStalePage(album) || extras == nil || (live.preorder?.isOutByNow ?? false) {
                let page = await state.resolveAlbumPage(for: album)
                await morphSettled()
                tracks = page.tracks
                extras = page.extras
            }
        } else {
            loading = true
            // One fetch for both the tracklist and the About/extras (previously two downloads).
            let page = await state.resolveAlbumPage(for: album)
            await morphSettled()
            tracks = page.tracks
            extras = page.extras
            loading = false
        }
    }

    private func duration(of track: Track) -> TimeInterval? {
        track.duration ?? fileDurations[track.streamURL]
    }

    /// Reads the length of each local file that doesn't carry one (imports, downloads), all at
    /// once (one write, one redraw), and remembers them for the session.
    private func loadFileDurations() async {
        let known = Self.knownDurations
        var found: [URL: TimeInterval] = [:]
        for t in tracks where t.duration == nil && t.streamURL.isFileURL && fileDurations[t.streamURL] == nil {
            if let k = known[t.streamURL] { found[t.streamURL] = k; continue }
            guard let d = try? await AVURLAsset(url: t.streamURL).load(.duration) else { continue }
            if Task.isCancelled { return }
            if d.seconds.isFinite, d.seconds > 0 { found[t.streamURL] = d.seconds }
        }
        guard !found.isEmpty, !Task.isCancelled else { return }
        fileDurations.merge(found) { _, new in new }
        Self.knownDurations.merge(found) { _, new in new }
    }

    /// "3:07", or "1:02:45" past an hour.
    static func mmss(_ t: TimeInterval) -> String {
        let s = Int(t.rounded())
        return s >= 3600 ? String(format: "%d:%02d:%02d", s / 3600, s / 60 % 60, s % 60)
                         : String(format: "%d:%02d", s / 60, s % 60)
    }

    /// "3 minutes, 7 seconds" for VoiceOver.
    static func spokenLength(_ t: TimeInterval) -> String {
        let f = DateComponentsFormatter()
        f.unitsStyle = .full
        f.allowedUnits = t >= 3600 ? [.hour, .minute, .second] : [.minute, .second]
        return f.string(from: t.rounded()) ?? mmss(t)
    }

    #if os(iOS)
    // MARK: - Sections below the tracks (the Mac's order: where from + plays, More from, About)

    /// Space above each section below the tracklist — no dividers, just air (like Music).
    private static let sectionGap: CGFloat = Space.s6

    /// Where the artist's from (Bandcamp's page, else the collection map's MusicBrainz cache — tap to
    /// fly the map there) and how often you've played it. The label, song count and running time
    /// live in the footer (`albumFooter`), like Music's album page.
    private var playedStat: some View {
        let loc = extras?.location ?? ArtistLocationStore.shared.location(forArtist: live.artist)
        return VStack(alignment: .leading, spacing: Space.s2) {
            if let loc {
                Button { state.mapFocusLocation = loc; state.showCollectionMap = true } label: {
                    statLine("mappin.and.ellipse", loc)
                }
                .buttonStyle(.plain)
                .accessibilityHint("Shows it on the collection map")
            }
            statLine("play.circle", albumHist.hasPlayed ? historySummary : "Not played yet")
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func statLine(_ icon: String, _ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 7) {
            Image(systemName: icon).font(.uiSubheadline).foregroundStyle(p.muted2)
                .frame(width: 18)
            Text(text).font(.uiSubheadline.weight(.medium)).foregroundStyle(p.muted)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    /// Other albums by this artist you own — a sideways shelf.
    @ViewBuilder private var moreFromArtist: some View {
        if !moreByArtist.isEmpty {
            VStack(alignment: .leading, spacing: Space.s2) {
                SectionTitle("More from \(live.artist)").environment(\.palette, p)
                ScrollView(.horizontal) {
                    HStack(alignment: .top, spacing: Space.s4) {
                        ForEach(moreByArtist) { a in
                            Button { state.openedAlbumID = a.id } label: {
                                VStack(alignment: .leading, spacing: 6) {
                                    AlbumArt(album: a, corner: CoverGrid.corner).frame(width: 140, height: 140).tileShadow()
                                    Text(a.title).font(.uiSubheadline.weight(.semibold)).foregroundStyle(p.text)
                                        .lineLimit(1).frame(width: 140, alignment: .leading)
                                    if !a.year.isEmpty {
                                        Text(a.year).font(.uiSubheadline).foregroundStyle(p.muted2)
                                    }
                                }
                            }
                            .buttonStyle(.soft(press: Press.large))
                            .nativeContextMenu { albumMenuItems(for: a, state: state, player: player) }
                        }
                    }
                    .padding(.vertical, Space.s3)   // room for the covers' shadows
                }
                .scrollIndicators(.hidden)
                .pageBleed(pageMargin)
            }
            .padding(.top, Self.sectionGap)
        }
    }

    /// Bandcamp's liner notes for the album.
    @ViewBuilder private var aboutSection: some View {
        if let about = extras?.about {
            VStack(alignment: .leading, spacing: Space.s2) {
                SectionTitle("About \(live.title)").environment(\.palette, p)
                ExpandableText(text: about, lineLimit: 5)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.top, Self.sectionGap)
        }
    }

    /// Whole-album running time, only once every song's length is known (a partial sum would read
    /// misleadingly short). A pre-order counts every listed track, out or not.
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

    /// Music-style footer at the foot of the page: quiet footnote lines (year · songs · length, the
    /// label, and how this copy entered your library), with a Details disclosure for the rest.
    /// Monochrome and link-free; play counts stay in `playedStat` above. (Bandcamp doesn't expose
    /// the price paid, so there's no price.)
    private var albumFooter: some View {
        AlbumFooter(lines: footerLines, details: footerDetails, files: footerFiles,
                    streamsFrom: footerStreamsFrom)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.top, Self.sectionGap)
    }

    /// Where the album came from: Bandcamp, Apple Music, or an import.
    private var footerSource: String {
        if live.source == .bandcamp { return "Bandcamp" }
        return live.format == "Apple Music" ? "Apple Music" : "Imported"
    }

    /// "FLAC", "Lossless", or the stored format ("MP3", "AAC"…); nil when it adds nothing.
    private var footerFormat: String? {
        if live.lossless { return live.isDownloaded ? "FLAC" : "Lossless" }
        let f = live.format
        return f.isEmpty || f == "Apple Music" ? nil : f
    }

    /// e.g. "2024 · 9 songs, 42 min" / "Quiet Field Records" / "Bought on Bandcamp, 14 March 2024 · FLAC".
    private var footerLines: [String] {
        var lines: [String] = []
        var release: [String] = []
        let year = live.year.isEmpty ? (extras?.year ?? "") : live.year
        if !year.isEmpty { release.append(year) }
        if let total = totalDuration {
            release.append("\(songCount) song\(songCount == 1 ? "" : "s"), \(albumLength(total))")
        }
        if !release.isEmpty { lines.append(release.joined(separator: " · ")) }
        if let label = extras?.label ?? live.label, !label.isEmpty { lines.append(label) }

        let date = live.dateAdded.map { Self.longDate.string(from: $0) }
        var owned: String
        switch footerSource {
        case "Bandcamp": owned = date.map { "Bought on Bandcamp, \($0)" } ?? "Bought on Bandcamp"
        case "Apple Music": owned = date.map { "Added from Apple Music, \($0)" } ?? "From Apple Music"
        default: owned = date.map { "Imported \($0)" } ?? "Imported"
        }
        if let f = footerFormat { owned += " · \(f)" }
        lines.append(owned)
        return lines
    }

    /// The rows under Details (storage is added by the footer, once it has summed the files).
    private var footerDetails: [AlbumFooter.Row] {
        var rows = [AlbumFooter.Row(label: "Source", value: footerSource)]
        if let added = live.dateAdded {
            rows.append(.init(label: live.source == .bandcamp ? "Purchased" : "Added",
                              value: Self.longDate.string(from: added)))
        }
        if live.lossless {
            rows.append(.init(label: "Format", value: live.isDownloaded ? "FLAC (lossless)" : "Lossless download"))
        } else if let f = footerFormat {
            rows.append(.init(label: "Format", value: f))
        }
        if let genre = live.genre, !genre.isEmpty { rows.append(.init(label: "Genre", value: genre)) }
        return rows
    }

    /// The audio files on this device backing the album (a download or an import).
    private var footerFiles: [URL] {
        if let local = live.localTracks, !local.isEmpty { return local }
        return live.url.map { [$0] } ?? []
    }

    /// Where it plays from when nothing's on this device.
    private var footerStreamsFrom: String? {
        footerFiles.isEmpty && live.source == .bandcamp ? "Bandcamp" : nil
    }

    private static let longDate: DateFormatter = {
        let f = DateFormatter(); f.dateStyle = .long; return f
    }()
    #endif
}

#if os(iOS)
/// The album page's footer, after Music's: a few secondary footnote lines, then a native Details
/// disclosure with the rest as label/value rows. System text styles throughout (Dynamic Type), and
/// the lines read as one VoiceOver element. The size of the album's files on this device is
/// summed off the main thread.
private struct AlbumFooter: View {
    struct Row: Identifiable, Hashable {
        let label: String
        let value: String
        var id: String { label }
    }

    let lines: [String]
    let details: [Row]
    /// Audio files on this device (a download or an import); empty when it streams.
    let files: [URL]
    /// Where it streams from when there are no files ("Bandcamp"), else nil.
    let streamsFrom: String?

    @State private var expanded = false
    @State private var bytes: Int64?
    @Environment(\.dynamicTypeSize) private var typeSize

    private var rows: [Row] {
        var rows = details
        if !files.isEmpty {
            let size = bytes.map { " · " + ByteCountFormatter.string(fromByteCount: $0, countStyle: .file) } ?? ""
            rows.append(Row(label: "Storage", value: "On this iPhone" + size))
        } else if let streamsFrom {
            rows.append(Row(label: "Storage", value: "Streams from \(streamsFrom)"))
        }
        return rows
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 3) {
                ForEach(Array(lines.enumerated()), id: \.offset) { Text($0.element) }
            }
            .font(.footnote)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityElement(children: .combine)

            DisclosureGroup(isExpanded: $expanded) {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(rows) { row in
                        Divider()
                        rowView(row).padding(.vertical, 9)
                    }
                }
                .font(.subheadline)
                .padding(.top, 6)
            } label: {
                Text("Details").font(.footnote.weight(.semibold))
            }
            .tint(.primary)   // a monochrome chevron, never the accent colour
        }
        .task(id: files) { bytes = await Self.totalSize(of: files) }
    }

    /// Label leading, value trailing; stacked at accessibility sizes so neither truncates.
    @ViewBuilder private func rowView(_ row: Row) -> some View {
        if typeSize.isAccessibilitySize {
            VStack(alignment: .leading, spacing: 2) {
                Text(row.label)
                Text(row.value).foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .combine)
        } else {
            LabeledContent(row.label, value: row.value)
        }
    }

    private static func totalSize(of files: [URL]) async -> Int64? {
        guard !files.isEmpty else { return nil }
        return await Task.detached(priority: .utility) {
            let total = files.reduce(Int64(0)) { sum, url in
                sum + Int64((try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0)
            }
            return total > 0 ? total : nil
        }.value
    }
}

/// Text clamped to `lineLimit` lines with a "More"/"Show less" toggle — shown only when the
/// text actually overflows (measured by comparing the clamped vs full rendered height).
private struct ExpandableText: View {
    let text: String
    let lineLimit: Int
    @Environment(\.palette) private var p
    @State private var expanded = false
    @State private var truncated = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(text)
                .scaledFont(14).foregroundStyle(p.text.opacity(0.85))
                .lineLimit(expanded ? nil : lineLimit)
                .fixedSize(horizontal: false, vertical: true)
                .background(
                    Text(text).scaledFont(14).lineLimit(lineLimit)
                        .fixedSize(horizontal: false, vertical: true).hidden()
                        .overlay(GeometryReader { clamped in
                            Text(text).scaledFont(14)
                                .fixedSize(horizontal: false, vertical: true).hidden()
                                .background(GeometryReader { full in
                                    Color.clear.onAppear {
                                        truncated = full.size.height > clamped.size.height + 1
                                    }
                                })
                        })
                )
            if truncated {
                Button(expanded ? "Show less" : "More") {
                    withAnimation(Motion.screen) { expanded.toggle() }
                }
                .scaledFont(13, weight: .semibold).foregroundStyle(p.accent)
            }
        }
    }
}

/// Bottom sheet with the artist's location + bio. Location comes from Bandcamp
/// (the album page); the bio is fetched + cached by ArtistBioService
/// (MusicBrainz → Wikipedia, then Genius), the same source the macOS app uses.
private struct ArtistSheet: View {
    let artist: String
    let location: String?
    let ownedTitles: [String]
    var bandcampItemURL: String? = nil
    var identity: String? = nil
    @Environment(\.palette) private var p
    @Environment(\.dismiss) private var dismiss

    @State private var bio: ArtistBio?
    @State private var loading = true

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Space.s4) {
                HStack {
                    Text(artist).scaledFont(24, weight: .bold).kerning(-0.4)
                    Spacer()
                    Button { dismiss() } label: {
                        Image(systemName: "xmark").scaledFont(14, weight: .semibold)
                            .foregroundStyle(p.text).frame(width: 32, height: 32)
                            .background(Circle().fill(p.glassFill))
                    }.buttonStyle(.plain)
                }
                if let loc = location {
                    Label(loc, systemImage: "mappin.and.ellipse")
                        .scaledFont(14).foregroundStyle(p.muted)
                }
                if let bio, !bio.text.isEmpty {
                    Text(bio.text).scaledFont(15).foregroundStyle(p.text.opacity(0.9))
                        .fixedSize(horizontal: false, vertical: true)
                    if let src = bio.sourceURL, let url = URL(string: src) {
                        Link("Read more on \(bio.sourceName)", destination: url)
                            .scaledFont(13).foregroundStyle(p.accent)
                    } else {
                        Text("Source: \(bio.sourceName)").scaledFont(12).foregroundStyle(p.muted2)
                    }
                } else if loading {
                    HStack(spacing: Space.s2) { OrbLoader(size: 48); Text("Looking up…").scaledFont(13).foregroundStyle(p.muted) }
                } else {
                    Text("No artist bio found.").scaledFont(14).foregroundStyle(p.muted2)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(Space.s5)
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
        .background(p.page)
        .task {
            bio = await ArtistBioService.bio(artist: artist, ownedAlbumTitles: ownedTitles,
                                             bandcampItemURL: bandcampItemURL, identity: identity)
            loading = false
        }
    }
}
#endif

/// Wraps content in a vertical ScrollView on iOS (so the whole album page scrolls),
/// and leaves it untouched on macOS (which scrolls the tracklist independently).
/// A circular control's backdrop: real Liquid Glass over a bespoke skin (legible on any
/// background), the subtle app chip otherwise.
private struct SkinControlChip: ViewModifier {
    let glass: Bool
    let glassFill: Color
    let edgeSoft: Color
    var tint: Color? = nil
    /// Top nav controls (back / ⋯ / download) always ride on clean native Liquid Glass — the
    /// same depth Apple gives its album-page controls — regardless of skin.
    var top: Bool = false
    func body(content: Content) -> some View {
        if top {
            content.topControlGlass(in: Circle())
        } else if glass {
            content.glass(in: Circle(), interactive: true, tint: tint)
        } else {
            content.background(Circle().fill(glassFill))
                .overlay(Circle().strokeBorder(edgeSoft, lineWidth: 1))
        }
    }
}

extension View {
    /// Clean Apple Liquid Glass for the floating top controls (iOS 26). On macOS it falls back to
    /// the app's own glass surface, which already gates `glassEffect` behind availability.
    @ViewBuilder func topControlGlass<S: Shape>(in shape: S, interactive: Bool = true) -> some View {
        #if os(iOS)
        self.glassEffect(.regular.interactive(interactive), in: shape)
        #else
        self.glass(in: shape, interactive: interactive)
        #endif
    }
}

/// The Play button's backdrop: Liquid Glass over a light-sky skin (so it reads on the bright
/// clouds), else the album's normal accent / bespoke fill capsule.
private struct PlayBackground: ViewModifier {
    let glass: Bool
    let fill: AnyShapeStyle
    var tint: Color? = nil
    func body(content: Content) -> some View {
        if glass {
            content.glass(in: Capsule(), interactive: true, tint: tint)
        } else {
            content.background(Capsule().fill(fill))
        }
    }
}

private struct ScrollIfIOS: ViewModifier {
    func body(content: Content) -> some View {
        #if os(iOS)
        ScrollView { content }.scrollIndicators(.hidden)
        #else
        content
        #endif
    }
}

/// A tiny equalizer shown next to the currently-playing track. It moves only while audio is
/// actually playing (paused = still bars) and holds still under Reduce Motion.
struct NowPlayingBars: View {
    var color: Color
    @EnvironmentObject private var player: PlayerEngine
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        // Separate identities so the looping animation restarts cleanly when playback resumes.
        if player.isPlaying && !reduceMotion { Bars(color: color, live: true) } else { Bars(color: color, live: false) }
    }

    private struct Bars: View {
        let color: Color
        let live: Bool
        @State private var animating = false
        private let rest: [CGFloat] = [0.55, 1, 0.4]

        var body: some View {
            HStack(spacing: 2) {
                ForEach(0..<3) { i in
                    Capsule().fill(color)
                        .frame(width: 3, height: 13)
                        // Animate a transform (scaleY), not the frame height — a height change
                        // re-lays-out every frame; a scale runs on the GPU.
                        .scaleEffect(y: live ? (animating ? 1 : 0.3) : rest[i], anchor: .bottom)
                        .animation(live ? .easeInOut(duration: 0.5).repeatForever().delay(Double(i) * 0.15) : nil,
                                   value: animating)
                }
            }
            .frame(height: 13)
            .onAppear { if live { animating = true } }
        }
    }
}

#if os(iOS)
/// One row of an album's tracklist on iOS: number (or the playing bars), title + artist, length,
/// and a ••• menu (also the long-press menu). Shared by the owned album page and the page for an
/// album you don't own (wishlist, a friend's, an artist's), so both tracklists are the same.
struct AlbumTrackRow: View {
    let number: Int
    let track: Track
    /// This row is the song the player is on.
    let playing: Bool
    let isPlaying: Bool
    let duration: TimeInterval?
    let p: Palette
    var shareURL: URL? = nil
    let menuItems: () -> [AppMenuItem]
    let play: () -> Void

    /// The number column: 24 pt at the default text size, growing with it.
    @ScaledMetric(relativeTo: .subheadline) private var numberWidth: CGFloat = 24

    var body: some View {
        // Capped: a dense row / fixed layout that breaks past this text size.
        rowBody.dynamicTypeSize(...DynamicTypeSize.accessibility2)
    }

    @ViewBuilder private var rowBody: some View {
        HStack(spacing: 0) {
            Button(action: play) {
                HStack(spacing: Space.s4) {
                    ZStack {
                        if playing && isPlaying {
                            NowPlayingBars(color: p.accent)
                        } else if playing {
                            Image(systemName: "pause.fill").scaledFont(12).foregroundStyle(p.accent)
                        } else {
                            Text("\(number)").scaledFont(15).foregroundStyle(p.muted2)
                        }
                    }.frame(width: numberWidth)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(track.title).scaledFont(17, weight: .semibold)
                            .foregroundStyle(playing ? p.accent : p.text).lineLimit(1)
                        Text(track.artist).scaledFont(14)
                            .foregroundStyle(p.muted).lineLimit(1)
                    }
                    Spacer(minLength: Space.s2)
                    if let d = duration {
                        Text(AlbumDetailView.mmss(d))
                            .scaledFont(14).monospacedDigit()
                            .fixedSize()   // the title truncates first, never the time
                            .foregroundStyle(playing ? p.accent : p.muted2)
                            .accessibilityLabel(AlbumDetailView.spokenLength(d))
                    }
                }
                .padding(.vertical, Space.s3)
                .contentShape(Rectangle())
            }
            .buttonStyle(RowPressStyle())
            // The bars/accent colour that mark the playing song aren't spoken — say it.
            .accessibilityValue(playing ? (isPlaying ? "Now playing" : "Paused") : "")
            Menu {
                ForEach(menuItems()) { item in
                    if item.isDivider {
                        Divider()
                    } else if let kids = item.children {
                        Menu {
                            ForEach(kids) { k in
                                Button(action: k.action) { Label(k.title, systemImage: k.systemImage) }
                            }
                        } label: { Label(item.title, systemImage: item.systemImage) }
                    } else {
                        Button(action: item.action) { Label(item.title, systemImage: item.systemImage) }
                    }
                }
                if let url = shareURL {
                    Divider()
                    ShareLink(item: url, subject: Text(track.title),
                              message: Text("\(track.title) — \(track.artist)")) {
                        Label("Share", systemImage: "square.and.arrow.up")
                    }
                }
            } label: {
                Image(systemName: "ellipsis").scaledFont(17).foregroundStyle(p.muted)
                    .frame(width: 40, height: 44).contentShape(Rectangle())
            }
        }
        .nativeContextMenu { menuItems() }
    }
}
#endif
