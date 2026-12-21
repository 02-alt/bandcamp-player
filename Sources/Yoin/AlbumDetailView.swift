import SwiftUI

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
    @Environment(\.scenePhase) private var scenePhase
    #if os(iOS)
    /// Compact height = iPhone landscape. Drives the two-column layout — reliably, unlike a
    /// GeometryReader width/height check which reports stale sizes mid-rotation.
    @Environment(\.verticalSizeClass) private var vSize
    #endif

    @State private var tracks: [Track] = []
    @State private var loading = true
    /// Cover-derived palette for the bespoke album skin (empty → the skin's built-in ramp).
    @State private var themePalette: [Color] = []
    @State private var creditsShown = false          // read-only album-wide credits
    @State private var editCreditsShown = false      // editable credits (Manage ▸ Album credits…)
    @State private var editShown = false
    @State private var trackRef: TrackRef?
    @State private var coverZoomed = false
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

    private var isCurrentAlbum: Bool { state.nowPlayingAlbumID == album.id }
    /// The live album from state, so cover/title/credits update as enrichment lands.
    private var live: Album { state.album(id: album.id) ?? album }
    /// Public Bandcamp page to share (nil for imported albums with no online page).
    private var shareURL: URL? { live.bandcampItemURL.flatMap { URL(string: $0) } }

    var body: some View {
        ZStack(alignment: .top) {
            // Bespoke per-album skin (e.g. Honestly Nevermind / Forever Alone) overrides the
            // ambient wash with its own living background; otherwise the Apple-Music cover wash.
            if AlbumTheme.hasBackground(live) {
                AlbumTheme.background(for: live, colors: themePalette).ignoresSafeArea()
                    .task(id: live.id) { themePalette = await AlbumTheme.palette(for: live) }
            } else {
                // Solid page base so the screen (esp. the bottom, behind the tab bar) is never the
                // bare ambient. The ambient is a hero wash masked to the top only, fading into the
                // page — matching Apple, which keeps colour behind the art and the rest solid.
                p.page.ignoresSafeArea()
                AmbientBackdrop(
                    active: state.ambientPlayerBG && !reduceMotion && scenePhase == .active,
                    page: p.page,
                    wash: 0.72
                ) { AlbumArt(album: live, corner: 0) }
                .ignoresSafeArea()
                .mask(
                    LinearGradient(stops: [
                        .init(color: .black, location: 0),
                        .init(color: .black, location: 0.40),
                        .init(color: .clear, location: 0.62)
                    ], startPoint: .top, endPoint: .bottom)
                    .ignoresSafeArea()
                )
            }

            content

            // Tap-to-zoom cover lightbox.
            if coverZoomed { lightbox }
        }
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
        .task(id: album.id) { await load() }
        .task(id: album.id) { albumHist = state.albumHistory(for: album) }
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
        .sheet(isPresented: $showArtist) {
            // The full artist page (avatar, Play, bio, discography) as a bottom sheet.
            ArtistDetailView(artist: live.artist)
                .environment(\.palette, basePalette)
                .presentationDetents([.large])
                .presentationDragIndicator(.visible)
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
            if vSize == .compact {
                landscapeContent(size: geo.size)
            } else {
                // Content extends under the status bar; SwiftUI's automatic top safe-area inset
                // keeps the first row clear, and the native scroll-edge effect frosts whatever
                // scrolls up into that band.
                portraitContent
            }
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

    @ViewBuilder private var header: some View {
        #if os(iOS)
        HStack {
            Button { state.openedAlbumID = nil } label: {
                Image(systemName: "chevron.left").font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(controlInk)
                    .frame(width: 40, height: 40)
                    .modifier(SkinControlChip(glass: themedControls, glassFill: p.glassFill, edgeSoft: p.edgeSoft, tint: controlGlassTint, top: true))
            }.pressStyle(onInteractiveGlass: true)
            Spacer()
            headerActions
        }
        #else
        HStack {
            Button { state.openedAlbumID = nil } label: {
                HStack(spacing: 6) {
                    Image(systemName: "chevron.left").font(.system(size: 13, weight: .semibold))
                    Text("Back").font(.system(size: 13, weight: .semibold))
                }.foregroundStyle(p.muted)
            }.buttonStyle(.soft)
            Spacer()
        }
        #endif
    }

    #if os(iOS)
    /// Solid page behind the tracklist/extras/receipt (so grey text stays legible), fading up out
    /// of the ambient hero over the top ~90pt. Scrolls with the content, so the list is legible at
    /// any scroll offset. Skipped over bespoke skins, which supply their own high-contrast inks.
    private var listBackdrop: some View {
        VStack(spacing: 0) {
            LinearGradient(colors: [.clear, p.page], startPoint: .top, endPoint: .bottom)
                .frame(height: 90)
            Rectangle().fill(p.page)
        }
        .allowsHitTesting(false)
    }

    #endif

    @ViewBuilder private var coverInfo: some View {
                #if os(iOS)
                VStack(spacing: Space.s5) {
                    if !coverZoomed { iosCover(size: UIScreen.main.bounds.width * 0.74) }
                    iosMeta
                    iosActions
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
                            .font(.system(size: 11)).kerning(1).foregroundStyle(p.muted2)
                        ShimmerTitle(active: AlbumTheme.titleShimmer(for: live) != nil, colors: AlbumTheme.titleShimmer(for: live) ?? []) {
                            Text(live.title).font(.system(size: 34, weight: .bold)).kerning(-0.6)
                                .foregroundStyle(AlbumTheme.titleStyle(for: live) ?? AnyShapeStyle(p.text))
                                .lineLimit(2).truncationMode(.tail)
                        }
                        Text(live.year.isEmpty ? live.artist : "\(live.artist) · \(live.year)")
                            .font(.system(size: 15)).foregroundStyle(p.muted)

                        HStack(spacing: Space.s2) {
                            if live.lossless { Pill(text: live.isDownloaded ? "FLAC · OFFLINE" : "LOSSLESS", filled: true) }
                            Pill(text: live.format)
                        }.padding(.top, 2)

                        HStack(spacing: Space.s3) {
                            Button { state.play(live, on: player) } label: {
                                HStack(spacing: Space.s2) {
                                    Image(systemName: "play.fill").font(.system(size: 12))
                                    Text("Play").font(.system(size: 13, weight: .bold))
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
                                    Image(systemName: "person.2.fill").font(.system(size: 12))
                                    Text("Credits").font(.system(size: 13, weight: .semibold))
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
            VStack(spacing: 0) {
                coverInfo
                    .padding(.horizontal, Space.s4)
                    .padding(.top, 44 + Space.s2)   // clear the floating controls
                    .padding(.bottom, Space.s6)
                // The tracklist/extras/receipt ride on a solid page so grey text stays legible
                // (HIG: don't set detail text over vibrant artwork) — the ambient stays a hero
                // backdrop behind the cover, fading into the solid list below.
                VStack(alignment: .leading, spacing: Space.s6) {
                    trackListContent
                    playedLine
                    extrasSection
                    receiptStrip
                }
                .padding(.horizontal, Space.s4)
                .padding(.top, Space.s5)
                .padding(.bottom, 48)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(alignment: .top) {
                    if !AlbumTheme.hasBackground(live) { listBackdrop }
                }
            }
        }
        .scrollIndicators(.hidden)
        .scrollEdgeEffectStyle(.soft, for: .top)
        .overlay(alignment: .top) {
            header
                .padding(.horizontal, Space.s4)
                .padding(.top, Space.s2)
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
                .padding(.horizontal, Space.s5)
                .padding(.top, Space.s2)
                .padding(.bottom, Space.s3)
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
                    VStack(alignment: .leading, spacing: Space.s6) {
                        trackListContent
                        extrasSection
                    }
                    .padding(.trailing, Space.s5)
                    .padding(.bottom, 96)   // last tracks clear the mini-player when scrolled up
                }
                .scrollIndicators(.hidden)
                .frame(maxHeight: .infinity)
            }
            .padding(.leading, Space.s5)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    /// Landscape header: back button, the Credits·Play·Download actions (which have no room in
    /// the short left column), and the favourite + overflow menu.
    private var landscapeHeader: some View {
        HStack(spacing: Space.s4) {
            Button { state.openedAlbumID = nil } label: {
                Image(systemName: "chevron.left").font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(controlInk)
                    .frame(width: 40, height: 40)
                    .modifier(SkinControlChip(glass: themedControls, glassFill: p.glassFill, edgeSoft: p.edgeSoft, tint: controlGlassTint, top: true))
            }.pressStyle(onInteractiveGlass: true)
            Spacer()
            circleButton("person.2.fill", size: 44) { creditsShown = true }
            Button { state.play(live, on: player) } label: {
                HStack(spacing: Space.s2) {
                    Image(systemName: "play.fill").font(.system(size: 14, weight: .bold))
                    Text("Play").font(.system(size: 16, weight: .bold))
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
                Color.clear.frame(width: coverSize, height: coverSize)   // reserve layout while zoomed
            }
            VStack(spacing: 4) {
                Text(live.title).font(.system(size: 20, weight: .bold)).kerning(-0.3)
                    .lineLimit(2).multilineTextAlignment(.center).foregroundStyle(p.text)
                Button { showArtist = true } label: {
                    Text(live.year.isEmpty ? live.artist : "\(live.artist) · \(live.year)")
                        .font(.system(size: 14, weight: .medium)).foregroundStyle(p.muted)
                }.buttonStyle(.plain)
                let owners = state.owners(of: live)
                if !owners.isEmpty {
                    HStack(spacing: Space.s2) {
                        OwnersMacaron(friends: owners, size: 20)
                        Text("\(owners.count) friend\(owners.count == 1 ? "" : "s") own this")
                            .font(.system(size: 11)).foregroundStyle(p.muted2)
                    }
                    .padding(.top, 2)
                }
            }
        }
        .frame(width: colWidth)
    }

    /// Tappable album cover (shared by both iOS layouts) — drives the zoom lightbox.
    private func iosCover(size: CGFloat) -> some View {
        AlbumArt(album: live, corner: 22)
            .frame(width: size, height: size)
            .matchedGeometryEffect(id: "albumCover", in: coverNS)
            .shadow(color: .black.opacity(0.16), radius: 14, y: 5)
            .onTapGesture {
                withAnimation(reduceMotion ? nil : Motion.zoom) { coverZoomed = true }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Album cover, \(live.title)")
            .accessibilityHint("Shows the artwork full screen")
            .accessibilityAddTraits([.isButton, .isImage])
    }

    /// Title, artist/year, and the "friends own this" line — centred.
    private var iosMeta: some View {
        VStack(spacing: Space.s2) {
            ShimmerTitle(active: AlbumTheme.titleShimmer(for: live) != nil, colors: AlbumTheme.titleShimmer(for: live) ?? []) {
                Text(live.title).font(.system(size: 26, weight: .bold)).kerning(-0.4)
                    .foregroundStyle(AlbumTheme.titleStyle(for: live) ?? AnyShapeStyle(p.text))
                    .multilineTextAlignment(.center).lineLimit(3)
            }
            Button { showArtist = true } label: {
                Text(live.year.isEmpty ? live.artist : "\(live.artist) · \(live.year)")
                    .font(.system(size: 15, weight: .medium)).foregroundStyle(p.muted)
            }.buttonStyle(.plain)
            if let pre = live.preorder { preorderBanner(pre).padding(.top, 2) }
            let owners = state.owners(of: live)
            if !owners.isEmpty {
                HStack(spacing: Space.s2) {
                    OwnersMacaron(friends: owners, size: 22)
                    Text("\(owners.count) friend\(owners.count == 1 ? "" : "s") you follow own this")
                        .font(.system(size: 12)).foregroundStyle(p.muted2)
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

    /// "Played N× · first listen … · last …" — sits under the tracklist, with the other metadata.
    @ViewBuilder private var playedLine: some View {
        if albumHist.hasPlayed {
            Label(historySummary, systemImage: "clock.arrow.circlepath")
                .font(.system(size: 13, weight: .medium)).foregroundStyle(p.muted)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func ribbon(_ icon: String, _ text: String, tint: Color) -> some View {
        HStack(spacing: 5) {
            Image(systemName: icon).font(.system(size: 11, weight: .semibold))
            Text(text).font(.system(size: 12, weight: .semibold))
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
            Button { state.play(live, on: player) } label: { playPill(playLabel) }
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

    private func playPill(_ title: String) -> some View {
        HStack(spacing: Space.s2) {
            Image(systemName: "play.fill").font(.system(size: 15, weight: .bold))
            Text(title)
                .font(.system(size: 17, weight: .bold))
                .lineLimit(1).minimumScaleFactor(0.8)
        }
        .foregroundStyle(AlbumTheme.isLightSkin(live) ? controlInk : (AlbumTheme.playInk(for: live) ?? p.accentInk))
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
                Text("TIP").font(.system(size: 12, weight: .bold)).kerning(1.5)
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
                .font(.system(size: 20, weight: .semibold))
                .frame(width: 32)
            Text(text).font(.body)
        }
        .foregroundStyle(basePalette.text)
    }
    #endif

    @ViewBuilder private var lightbox: some View {
        GeometryReader { geo in
            let side = min(min(geo.size.width, geo.size.height) - 120, 640)
            ZStack {
                Rectangle().fill(.black.opacity(0.82)).ignoresSafeArea()
                    .transition(.opacity)
                AlbumArt(album: live, corner: 28)
                    .frame(width: max(side, 200), height: max(side, 200))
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
        return HStack(spacing: 0) {
            Button { state.nowPlayingAlbumID = album.id; player.play(tracks, startAt: i) } label: {
                HStack(spacing: Space.s4) {
                    ZStack {
                        if playing && player.isPlaying {
                            NowPlayingBars(color: p.accent)
                        } else if playing {
                            Image(systemName: "pause.fill").font(.system(size: 12)).foregroundStyle(p.accent)
                        } else {
                            Text("\(number ?? i + 1)").font(.system(size: 15)).foregroundStyle(p.muted2)
                        }
                    }.frame(width: 24)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(track.title).font(.system(size: 17, weight: .semibold))
                            .foregroundStyle(playing ? p.accent : p.text).lineLimit(1)
                        Text(track.artist).font(.system(size: 14))
                            .foregroundStyle(p.muted).lineLimit(1)
                    }
                    Spacer(minLength: Space.s2)
                }
                .padding(.vertical, Space.s3)
                .contentShape(Rectangle())
            }
            .buttonStyle(RowPressStyle())
            // The bars/accent colour that mark the playing song aren't spoken — say it.
            .accessibilityValue(playing ? (player.isPlaying ? "Now playing" : "Paused") : "")
            Menu {
                ForEach(trackMenuItems(i, track)) { item in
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
                Image(systemName: "ellipsis").font(.system(size: 17)).foregroundStyle(p.muted)
                    .frame(width: 40, height: 44).contentShape(Rectangle())
            }
        }
        .nativeContextMenu { trackMenuItems(i, track) }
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
                        Image(systemName: "pause.fill").font(.system(size: 11)).foregroundStyle(p.accent)
                    } else {
                        Text("\(i + 1)").font(.system(size: 13, design: .monospaced)).foregroundStyle(p.muted2)
                    }
                }.frame(width: 26)
                Text(track.title).font(.system(size: 14, weight: playing ? .semibold : .regular))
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
                Text("TRACKS").font(.system(size: 11, weight: .bold)).kerning(1).foregroundStyle(p.muted2)
                Spacer()
                #if os(macOS)
                Text("Right-click a track for its credits")
                    .font(.system(size: 11)).foregroundStyle(p.muted2)
                #endif
            }
            if loading {
                OrbLoadingRow(text: "Loading tracks…", size: 64)
            } else if tracks.isEmpty {
                Text("Couldn't load tracks for this album.")
                    .font(.system(size: 13)).foregroundStyle(p.muted)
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

    /// "Pre-order · Out 6 Nov" with how much of it you can already hear — so a pre-order reads as
    /// a coming album, not a broken 3-track one.
    private func preorderBanner(_ pre: Preorder) -> some View {
        HStack(spacing: 6) {
            Image(systemName: "clock.fill").font(.system(size: 11, weight: .bold))
            Text("Pre-order · Out \(pre.shortDate)").font(.system(size: 12, weight: .bold))
            Text("· \(pre.releasedCount) of \(pre.tracks.count) out").font(.system(size: 12, weight: .medium))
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
                    .font(.system(size: 13)).foregroundStyle(p.muted2)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, Space.s3)
            }
        }
    }

    /// A pre-order track that isn't out yet: same rhythm as a playable row, dimmed and not
    /// tappable, with a clock and the release date where the ••• menu would be.
    private func unreleasedRow(number: Int, title: String, date: String) -> some View {
        HStack(spacing: Space.s4) {
            Text("\(number)").font(.system(size: 15)).foregroundStyle(p.muted2.opacity(0.6))
                .frame(width: 24)
            Text(title).font(.system(size: 17, weight: .semibold))
                .foregroundStyle(p.text.opacity(0.6)).lineLimit(1)
            Spacer(minLength: Space.s2)
            Label(date, systemImage: "clock")
                .font(.system(size: 12, weight: .semibold)).foregroundStyle(p.muted2)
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
                downloadButton(size: 40, bare: true)
                Rectangle().fill(controlInk.opacity(0.18)).frame(width: 1, height: 20)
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
                Image(systemName: "ellipsis").font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(controlInk)
                    .frame(width: 40, height: 40)
            }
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
        let icon = Image(systemName: "checkmark").font(.system(size: size * 0.36, weight: .semibold))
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
            let icon = Image(systemName: system).font(.system(size: size * 0.36)).foregroundStyle(controlInk)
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

    private func load() async {
        // Show a cached tracklist immediately (offline, single-track, a prior visit, or a persisted
        // page from a previous launch) — no spinner.
        if let cached = state.cachedTracks(for: album) {
            tracks = cached
            if extras == nil { extras = state.cachedExtras(for: album) }
            loading = false
            // A persisted (stale) page has expired stream URLs, and extras may still be missing —
            // refresh in the background. The display already showed instantly above.
            if state.isStalePage(album) || extras == nil || (live.preorder?.isOutByNow ?? false) {
                let page = await state.resolveAlbumPage(for: album)
                tracks = page.tracks
                extras = page.extras
            }
        } else {
            loading = true
            // One fetch for both the tracklist and the About/extras (previously two downloads).
            let page = await state.resolveAlbumPage(for: album)
            tracks = page.tracks
            extras = page.extras
            loading = false
        }
    }

    #if os(iOS)
    /// Below the tracks: the album presentation text and other albums by the artist.
    private var hasExtras: Bool {
        extras?.about != nil || extras?.location != nil
            || (extras?.label ?? live.label) != nil || !moreByArtist.isEmpty
    }

    @ViewBuilder
    private var extrasSection: some View {
        if hasExtras {
        VStack(alignment: .leading, spacing: Space.s6) {
            Divider().overlay(p.edgeSoft)
            if let about = extras?.about {
                VStack(alignment: .leading, spacing: Space.s2) {
                    Text("ABOUT").font(.system(size: 11, weight: .bold)).kerning(1).foregroundStyle(p.muted2)
                    ExpandableText(text: about, lineLimit: 5)
                }
            }
            // Place + record label.
            let label = extras?.label ?? live.label
            if extras?.location != nil || label != nil {
                VStack(alignment: .leading, spacing: 8) {
                    if let loc = extras?.location {
                        // Tap the origin → open the collection map flown to this place (macOS parity).
                        Button { state.mapFocusLocation = loc; state.showCollectionMap = true } label: {
                            Label(loc, systemImage: "mappin.and.ellipse")
                                .font(.system(size: 13, weight: .medium)).foregroundStyle(p.muted)
                        }.buttonStyle(.plain)
                    }
                    if let label {
                        Label(label, systemImage: "tag")
                            .font(.system(size: 13, weight: .medium)).foregroundStyle(p.muted)
                    }
                }
            }
            if !moreByArtist.isEmpty {
                VStack(alignment: .leading, spacing: Space.s3) {
                    Text("MORE BY \(live.artist.uppercased())")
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
                    }
                    .scrollIndicators(.hidden)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.top, Space.s5)
        }
    }

    /// A receipt/ticket at the foot of the page: how this record entered your library. For a
    /// Bandcamp purchase it records the date, format and that you paid the artist directly —
    /// something a streaming catalog page can never show. (Bandcamp doesn't expose the price paid.)
    @ViewBuilder private var receiptStrip: some View {
        let bought = live.source == .bandcamp
        VStack(alignment: .leading, spacing: Space.s3) {
            // Perforated ticket edge — a dashed rule that fits any width (no fixed dot count).
            DashedRule().stroke(p.edgeSoft, style: StrokeStyle(lineWidth: 3, lineCap: .round, dash: [3, 7]))
                .frame(height: 3).frame(maxWidth: .infinity)

            HStack {
                Text(bought ? "RECEIPT" : "IN YOUR LIBRARY")
                    .font(.system(size: 11, weight: .bold)).kerning(1.5).foregroundStyle(p.muted2)
                Spacer()
                Image(systemName: bought ? "bag.fill" : "tray.full.fill")
                    .font(.system(size: 12)).foregroundStyle(p.muted2)
            }

            receiptRow("Source", bought ? "Bandcamp" : (live.format == "Apple Music" ? "Apple Music" : "Imported"))
            if let added = live.dateAdded {
                receiptRow(bought ? "Purchased" : "Added", Self.longDate.string(from: added))
            }
            receiptRow("Format", formatLine)
            if albumHist.hasPlayed {
                receiptRow("Listens", "\(albumHist.count)")
            }

            if bought {
                HStack(spacing: 6) {
                    Image(systemName: "heart.fill").font(.system(size: 11)).foregroundStyle(.pink)
                    Text("You bought this directly from the artist.")
                        .font(.system(size: 12, weight: .medium)).foregroundStyle(p.muted)
                }
                .padding(.top, 2)
                if let url = shareURL {
                    Link(destination: url) {
                        HStack(spacing: 5) {
                            Text("View on Bandcamp").font(.system(size: 12, weight: .semibold))
                            Image(systemName: "arrow.up.right").font(.system(size: 10, weight: .semibold))
                        }.foregroundStyle(p.text)
                    }
                }
            }
        }
        .padding(Space.s4)
        .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(p.glassFill))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(p.edgeSoft, lineWidth: 1))
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.top, Space.s6)
    }

    private func receiptRow(_ label: String, _ value: String) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(label).font(.system(size: 13)).foregroundStyle(p.muted)
            Spacer(minLength: Space.s4)
            Text(value).font(.system(size: 13, weight: .semibold)).foregroundStyle(p.text)
                .multilineTextAlignment(.trailing)
        }
    }

    /// e.g. "FLAC · offline", "Lossless", or the raw stored format.
    private var formatLine: String {
        if live.lossless { return live.isDownloaded ? "FLAC · offline" : "Lossless" }
        return live.format.isEmpty ? "—" : live.format
    }

    private static let longDate: DateFormatter = {
        let f = DateFormatter(); f.dateStyle = .long; return f
    }()
    #endif
}

#if os(iOS)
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
                .font(.system(size: 14)).foregroundStyle(p.text.opacity(0.85))
                .lineLimit(expanded ? nil : lineLimit)
                .fixedSize(horizontal: false, vertical: true)
                .background(
                    Text(text).font(.system(size: 14)).lineLimit(lineLimit)
                        .fixedSize(horizontal: false, vertical: true).hidden()
                        .overlay(GeometryReader { clamped in
                            Text(text).font(.system(size: 14))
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
                .font(.system(size: 13, weight: .semibold)).foregroundStyle(p.accent)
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
                    Text(artist).font(.system(size: 24, weight: .bold)).kerning(-0.4)
                    Spacer()
                    Button { dismiss() } label: {
                        Image(systemName: "xmark").font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(p.text).frame(width: 32, height: 32)
                            .background(Circle().fill(p.glassFill))
                    }.buttonStyle(.plain)
                }
                if let loc = location {
                    Label(loc, systemImage: "mappin.and.ellipse")
                        .font(.system(size: 14)).foregroundStyle(p.muted)
                }
                if let bio, !bio.text.isEmpty {
                    Text(bio.text).font(.system(size: 15)).foregroundStyle(p.text.opacity(0.9))
                        .fixedSize(horizontal: false, vertical: true)
                    if let src = bio.sourceURL, let url = URL(string: src) {
                        Link("Read more on \(bio.sourceName)", destination: url)
                            .font(.system(size: 13)).foregroundStyle(p.accent)
                    } else {
                        Text("Source: \(bio.sourceName)").font(.system(size: 12)).foregroundStyle(p.muted2)
                    }
                } else if loading {
                    HStack(spacing: Space.s2) { OrbLoader(size: 48); Text("Looking up…").font(.system(size: 13)).foregroundStyle(p.muted) }
                } else {
                    Text("No artist bio found.").font(.system(size: 14)).foregroundStyle(p.muted2)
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

/// A single horizontal line, dashed via the caller's stroke style — fits whatever width it's given.
private struct DashedRule: Shape {
    func path(in rect: CGRect) -> Path {
        var p = Path()
        p.move(to: CGPoint(x: 0, y: rect.midY))
        p.addLine(to: CGPoint(x: rect.maxX, y: rect.midY))
        return p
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
