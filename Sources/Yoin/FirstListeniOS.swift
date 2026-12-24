#if os(iOS)
import SwiftUI
import UIKit
import Combine

/// Now Playing — the swipeable-cover player: swipe the cover left for Artist / Album / Credits,
/// right for the synced lyrics. Under it the song, a scrubber, the transport, and the favourite +
/// volume + AirPlay row. Long-press the cover for the song's and album's actions (Share Now
/// Playing lives there). Pull down anywhere to close. On its side it splits into the cover on the
/// left and an Info · Lyrics · Player pager on the right.
///
/// Two ways in:
/// • `FirstListenView()` follows whatever plays (presented on `player.expanded`).
/// • `FirstListenView(album:)` is the First Listen ceremony for one album (`state.firstListenAlbum`):
///   it plays the album from the top on appear.
/// While a First Listen session runs for the album on screen, skipping needs a long-press (the
/// commit-to-it rule), a one-time intro explains that, and a closing card sums the record up.
struct FirstListenView: View {
    // No `PlaybackClock` here: the playhead is read only by small children (`NowPlayingScrubber`,
    // `SessionFinishWatcher`, the lyrics' line watcher), so position ticks don't rebuild the pages,
    // the background or an open Effects sheet.
    /// The ceremony's album; nil = follow the player.
    private let fixedAlbum: Album?
    init(album: Album? = nil) { fixedAlbum = album }

    @EnvironmentObject var state: AppState
    @EnvironmentObject var player: PlayerEngine
    @Environment(\.palette) private var basePalette
    /// Ink-adjusted for the album's bespoke skin so text and controls stay legible on it.
    private var p: Palette { AlbumTheme.ink(over: basePalette, for: album) ?? basePalette }
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var heroPage = 1                 // portrait: 0 Info · 1 Cover · 2 Lyrics
    @State private var landIndex = 2                // landscape right block: 0 Info · 1 Lyrics · 2 Player
    @State private var lyrics: SyncedLyrics?
    @State private var lyricsLoading = false
    @State private var lyricsKey = ""
    @State private var dragOffset: CGFloat = 0
    @State private var elapsed = 0                 // session seconds spent actually listening
    @State private var finished = false
    @State private var activeSkip: SkipDir?        // which skip button is being held
    @State private var skipProgress: CGFloat = 0   // 0→1 hold progress, driven by the button
    @State private var showIntro = false           // one-time "hold to skip" intro card
    // Sheets opened from the cover's menu — presented here, since a root-level sheet would open
    // UNDER this full-screen cover.
    @State private var fxShown = false
    @State private var fxDetent: PresentationDetent = .medium
    @State private var addChooser: AppState.AddToChooser?
    @AppStorage("cabin.firstListenIntroSeen") private var introSeen = false
    /// The one-time glint on the effects icon has run (or the user already found the sheet).
    @AppStorage("cabin.fxNudgeSeen") private var fxNudgeSeen = false
    /// Bumped to play the one-time glint on the corner icon (a pop and a ring).
    @State private var glintTrigger = 0
    @State private var glintHold = false            // test hook: freeze the glint mid-way

    // MARK: What's on screen

    /// The album of the song that's actually playing. Prefer the track's own `albumID` (right even
    /// in playlist / mix contexts, where `nowPlayingAlbumID` is nil), then the app's pointer.
    private var album: Album {
        if let fixedAlbum { return fixedAlbum }
        if let id = player.current?.albumID, let a = state.album(id: id) { return a }
        return state.nowPlayingAlbum ?? state.current
    }
    /// False for a not-owned track whose album isn't in the library — `album` is then an unrelated
    /// fallback, so the cover comes from the track itself.
    private var albumMatchesTrack: Bool {
        guard fixedAlbum == nil, let id = player.current?.albumID else { return true }
        return album.id == id
    }
    /// A First Listen session is running for the album on screen.
    private var isSession: Bool {
        fixedAlbum != nil || (state.firstListenSession.map { $0.id == album.id } ?? false)
    }
    private var run: (tracks: [Track], current: Int, offset: Int)? { player.albumRun }
    private var tracks: [Track] { run?.tracks ?? [] }
    private var runIndex: Int { run?.current ?? 0 }
    private var current: Track? { player.current }
    private var title: String { current?.title ?? album.title }
    private var artist: String { current?.artist ?? album.artist }
    private var lovedTracks: [Track] { player.queue.filter { state.isLiked($0) } }
    private var isPreview: Bool { current?.isPreview ?? false }
    private var buyURL: URL? { current?.previewSourceURL.flatMap { URL(string: $0) } }
    /// Lyrics are on screen (the portrait Lyrics page, or the landscape Lyrics tab).
    private var lyricsOnScreen: Bool { heroPage == 2 || landIndex == 1 }

    private func clock(_ s: Int) -> String { String(format: "%d:%02d", s / 60, s % 60) }
    var body: some View {
        ZStack {
            GeometryReader { geo in
                // Phone: a large cover and near-full-width controls; the column is capped so an
                // iPad doesn't stretch them edge to edge.
                let hero = min(min(geo.size.width * 0.72, geo.size.height * 0.42), 440)
                let content = min(geo.size.width - Space.s5 * 2, 480)
                let pagePad = Space.s5
                ZStack {
                    // Landscape disabled for now
                    if LandscapeLayouts.enabled && geo.size.width > geo.size.height {
                        landscapeLayout
                            .padding(pagePad)
                            .frame(width: geo.size.width, height: geo.size.height)
                    } else {
                        // The cover inside the pager: square, centred in the pager's height.
                        let pagerH = hero + 28 - Space.s3 - 8
                        let coverSide = min(content, pagerH)
                        VStack(spacing: Space.s6) {
                            VStack(spacing: Space.s3) {
                                grabber
                                header
                            }

                            // No top Spacer → the cover rides high like Apple Music; the single
                            // bottom Spacer lets the title / scrubber / controls fill the lower half.
                            // The panel + dots together take `hero + 28`.
                            VStack(spacing: Space.s3) {
                                swipeHero.frame(width: content)
                                dotsRow(width: coverSide)
                            }
                            .frame(width: content, height: hero + 28)

                            VStack(spacing: Space.s6) {
                                titleBlock.frame(maxWidth: content)
                                scrubber.frame(maxWidth: content)
                                transport
                                bottomBar.frame(maxWidth: content)
                                Spacer(minLength: 0)
                            }
                        }
                        // Extra bottom inset lifts the player off the home-indicator edge.
                        .padding(.horizontal, pagePad)
                        .padding(.top, pagePad + geo.safeAreaInsets.top)
                        .padding(.bottom, pagePad + 36)
                        .frame(width: geo.size.width, height: geo.size.height)
                    }
                }
                .offset(y: dragOffset)
                // Pull down anywhere — the cover included — to close.
                .gesture(dismissDrag)
            }

            // A First Listen ends on its closing card when the last song runs out (plain Now Playing
            // just plays on, so it watches nothing).
            if isSession && !finished {
                SessionFinishWatcher { t in detectFinish(at: t) }
            }
            if finished { endCard.transition(.opacity) }
            if showIntro { introCard.transition(.opacity).zIndex(2).accessibilityAddTraits(.isModal) }
        }
        // The redesign's one ambient background, full-bleed so no bare strip shows at the edges.
        // The Effects sheet at full height hides it: an animated album skin holds still meanwhile.
        .background {
            CabinBackground(album: fixedAlbum).clipped().ignoresSafeArea()
                .environment(\.skinPaused, fxShown && fxDetent == .large)
        }
        // VoiceOver "scrub" (two-finger Z) closes it, like any modal.
        .accessibilityAction(.escape) { dismiss() }
        .task {
            if let fixedAlbum {
                if state.firstListenSession?.id != fixedAlbum.id { state.firstListenSession = fixedAlbum }
                if state.nowPlayingAlbumID != fixedAlbum.id || player.queue.isEmpty {
                    state.nowPlayingAlbumID = fixedAlbum.id
                    state.play(fixedAlbum, on: player)
                }
            }
            if ProcessInfo.processInfo.environment["YOIN_RESET_INTRO"] != nil { introSeen = false }
            // Test hook: YOIN_FL_PANEL=lyrics | info opens that page; fx | fxlarge opens the Effects sheet.
            switch ProcessInfo.processInfo.environment["YOIN_FL_PANEL"] {
            case "lyrics": heroPage = 2; landIndex = 1
            case "info": heroPage = 0; landIndex = 0
            case "fx", "fxlarge":   // after the cover has finished presenting (a sheet mid-transition is dropped)
                Task {
                    try? await Task.sleep(for: .seconds(1.2))
                    if ProcessInfo.processInfo.environment["YOIN_FL_PANEL"] == "fxlarge" { fxDetent = .large }
                    fxShown = true
                }
            default: break
            }
            // Test hook: force the interface orientation (no simulators on this Mac).
            // YOIN_ORIENT=landscape | portrait
            // Landscape disabled for now — the hook is inert while the app is portrait-locked.
            if LandscapeLayouts.enabled, let o = ProcessInfo.processInfo.environment["YOIN_ORIENT"] {
                (UIApplication.shared.connectedScenes.first as? UIWindowScene)?
                    .requestGeometryUpdate(.iOS(interfaceOrientations: o == "portrait" ? .portrait : .landscapeRight))
            }
            if isSession && !introSeen {
                try? await Task.sleep(nanoseconds: 500_000_000)   // let the screen settle first
                withAnimation(.easeOut(duration: 0.25)) { showIntro = true }
            }
        }
        .task { await playFXNudge() }
        // Session listening time, a second at a time (only while a First Listen runs).
        .task(id: isSession) {
            guard isSession else { return }
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                guard !Task.isCancelled else { return }
                if player.isPlaying && !finished { elapsed += 1 }
            }
        }
        .onChange(of: player.current?.id) { _, _ in
            if lyricsOnScreen { Task { await loadLyrics() } }   // new song: refresh what's open
        }
        .previewWallHost(state, active: true)   // this is the top screen while it's up
        .sheet(isPresented: $fxShown, onDismiss: { fxDetent = .medium }) {
            EffectsSheet(detent: $fxDetent)
                .environmentObject(player.fx)
                .environment(\.palette, p)
                .presentationDetents([.medium, .large], selection: $fxDetent)
                .presentationDragIndicator(.visible)
        }
        .sheet(item: $addChooser) { chooser in AddToChooserSheet(chooser: chooser).environment(\.palette, p) }
    }

    /// Pull down anywhere to close (fullScreenCover has no built-in interactive dismiss), with the
    /// whole screen tracking the finger. Read in GLOBAL space: the content is `.offset` by
    /// dragOffset, so a local-space translation would fight its own movement and jitter.
    private var dismissDrag: some Gesture {
        DragGesture(minimumDistance: 12, coordinateSpace: .global)
            .onChanged { v in dragOffset = max(0, v.translation.height) }
            .onEnded { v in
                // Follow the flick: a fast downward gesture closes even if it hasn't travelled
                // far (predictedEndTranslation carries the release velocity), like an iOS sheet.
                if v.translation.height > 160 || v.predictedEndTranslation.height > 320 {
                    dismiss()
                } else {
                    withAnimation(Motion.settle) { dragOffset = 0 }
                }
            }
    }

    // MARK: Swipeable hero (Info / Cover / Lyrics)

    /// Only the hero area pages; the title, scrubber and transport below stay fixed.
    private var swipeHero: some View {
        TabView(selection: $heroPage) {
            infoPanel.padding(.horizontal, 2).tag(0)
            coverPage.tag(1)
            lyricsHero.tag(2)
        }
        // The side panels read `@Environment(\.palette)` — hand them the skin's ink-adjusted
        // palette so their text stays legible over a bespoke background.
        .environment(\.palette, p)
        .tabViewStyle(.page(indexDisplayMode: .never))
        .onChange(of: heroPage, initial: true) { _, page in
            if page == 2 { Task { await loadLyrics() } }
        }
        // QA hook: YOIN_NP_PERSON=1 opens the Info page (it then opens a credited person).
        .onAppear { if ProcessInfo.processInfo.environment["YOIN_NP_PERSON"] != nil { heroPage = 0 } }
    }

    private var infoPanel: some View {
        NowPlayingInfoPanel(album: album, title: title, artist: artist)
            .environmentObject(state).environmentObject(player).environmentObject(player.clock)
    }

    // MARK: Landscape — cover left, Info · Lyrics · Player pager right

    private var landscapeLayout: some View {
        VStack(spacing: Space.s4) {
            HStack {
                circleButton("chevron.down") { dismiss() }
                    .accessibilityLabel("Close Now Playing")
                Spacer()
            }
            HStack(alignment: .center, spacing: Space.s6) {
                coverSquare.frame(maxHeight: .infinity)
                landscapePanel.frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }

    private var landscapePanel: some View {
        VStack(spacing: Space.s3) {
            // A fixed-size pager, so switching pages never nudges the cover or the dots.
            TabView(selection: $landIndex) {
                infoPanel
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    .tag(0)
                lyricsHero
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .tag(1)
                VStack(spacing: Space.s5) {
                    titleBlock
                    scrubber
                    transport
                    bottomBar
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .tag(2)
            }
            .environment(\.palette, p)
            .tabViewStyle(.page(indexDisplayMode: .never))
            .onChange(of: landIndex, initial: true) { _, i in
                if i == 1 { Task { await loadLyrics() } }
            }

            dots(current: landIndex)
        }
    }

    /// Cover art sized square to its container height (the landscape left column).
    private var coverSquare: some View {
        Button { openAlbum() } label: {
            Color.clear
                .aspectRatio(1, contentMode: .fit)
                .overlay { coverArt }
                .clipShape(RoundedRectangle(cornerRadius: Radius.sm, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: Radius.sm, style: .continuous)
                    .strokeBorder(.white.opacity(0.08), lineWidth: 1))
                .shadow(color: .black.opacity(0.16), radius: 14, y: 5)
        }
        .buttonStyle(.soft(hover: 1.0, press: Press.surface, brighten: 0))
        .contextMenu { coverMenu }
        .accessibilityLabel("Album cover, \(album.title)")
        .accessibilityHint("Opens the album. Touch and hold for more actions.")
    }

    // MARK: Pieces

    /// Drag grabber — signals pull-down-to-close (Apple-Music-style).
    private var grabber: some View {
        Capsule().fill(p.text.opacity(0.35)).frame(width: 40, height: 5)
            .accessibilityHidden(true)
    }

    private var header: some View {
        HStack(spacing: Space.s2) {
            circleButton("chevron.down") { dismiss() }
                .accessibilityLabel("Close Now Playing")
            Spacer()
        }
    }

    private func circleButton(_ system: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: system).font(.system(size: 16, weight: .semibold))
                .foregroundStyle(p.text)
                .frame(width: 44, height: 44)                 // HIG minimum tap target
                .background(Circle().fill(p.glassFill))
                .overlay(Circle().strokeBorder(p.edgeSoft, lineWidth: 1))
        }.buttonStyle(.soft)
        .symbolButtonAccessibility(system)
    }

    /// Flat square album art, tap to open the album, touch and hold for its actions.
    private var coverPage: some View {
        VStack {
            Spacer(minLength: 0)
            Button { openAlbum() } label: {
                // Square container drives layout; the image fills + clips inside it, so a
                // non-square (imported) cover is always cropped square, never letterboxed.
                Color.clear
                    .frame(maxWidth: .infinity)
                    .aspectRatio(1, contentMode: .fit)
                    .overlay { coverArt }
                    .clipShape(RoundedRectangle(cornerRadius: Radius.sm, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: Radius.sm, style: .continuous)
                        .strokeBorder(.white.opacity(0.08), lineWidth: 1))
                    .shadow(color: .black.opacity(0.16), radius: 14, y: 5)
            }
            .buttonStyle(.soft(hover: 1.0, press: Press.surface, brighten: 0))
            .contextMenu { coverMenu }
            .accessibilityLabel("Album cover, \(album.title)")
            .accessibilityHint("Opens the album. Swipe left for lyrics, right for info. Touch and hold for more actions.")
            .accessibilityAction(named: "Effects") { openEffects() }
            Spacer(minLength: 0)
        }
    }

    @ViewBuilder private var coverArt: some View {
        if albumMatchesTrack {
            AlbumArt(album: album, corner: 0)
        } else if let t = current, let d = t.artworkData,
                  let img = ArtworkCache.image(for: t.albumID ?? t.id, data: d) {
            Image(platformImage: img).resizable().scaledToFill()
        } else if let url = current?.artworkURL {
            CachedRemoteImage(url: url) { Rectangle().fill(album.cover) }
        } else {
            Rectangle().fill(album.cover)
        }
    }

    private func dots(current: Int) -> some View {
        HStack(spacing: 7) {
            ForEach(0..<3, id: \.self) { i in
                Circle().fill(current == i ? p.text : p.text.opacity(0.25))
                    .frame(width: 6, height: 6)
            }
        }
        .padding(.bottom, 2)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    /// Touch-and-hold menu on the cover: the song's and album's actions, Effects, and Share Now
    /// Playing.
    @ViewBuilder private var coverMenu: some View {
        if isPreview {
            // Not owned: only offer to support the artist + jump to their page. Library actions
            // (like, queue, playlist, go-to-album) don't apply to a sample.
            if let url = buyURL {
                Button { openURL(url) } label: { Label("Buy on Bandcamp", systemImage: "bag.fill") }
            }
            Button { openArtist() } label: { Label("Go to Artist", systemImage: "music.mic") }
        } else {
            if let track = current {
                Button { state.toggleLikedSong(track) } label: {
                    Label(state.isLiked(track) ? "Unlike Song" : "Like Song",
                          systemImage: state.isLiked(track) ? "heart.slash" : "heart")
                }
            }
            Button { state.addAlbumToQueue(album, on: player) } label: {
                Label("Add Album to Queue", systemImage: "text.append")
            }
            Button { addChooser = AppState.AddToChooser(album: album, kind: .playlist) } label: {
                Label("Add to Playlist…", systemImage: "music.note.list")
            }
            Divider()
            Button { openAlbum() } label: { Label("Go to Album", systemImage: "square.stack") }
            Button { openArtist() } label: { Label("Go to Artist", systemImage: "music.mic") }
            Divider()
            // The same one Effects sheet the corner icon opens.
            Button { openEffects() } label: { Label("Effects…", systemImage: "dial.low") }
        }
        if let track = current {
            Divider()
            Button { state.shareNowPlaying(track, album: album) } label: {
                Label("Share Now Playing", systemImage: "square.and.arrow.up")
            }
        }
    }

    /// The song and its artist (tap for the artist page). A First Listen adds its kicker.
    private var titleBlock: some View {
        VStack(spacing: 6) {
            if isSession && !tracks.isEmpty {
                Text("FIRST LISTEN · TRACK \(runIndex + 1) OF \(tracks.count)")
                    .font(.system(size: 11, weight: .bold)).kerning(1)
                    .foregroundStyle(p.accent).lineLimit(1)
            }
            HStack(spacing: Space.s2) {
                Text(title).font(.system(size: 24, weight: .bold)).kerning(-0.4)
                    .foregroundStyle(AlbumTheme.titleStyle(for: album) ?? AnyShapeStyle(p.text))
                    .lineLimit(1).truncationMode(.tail)
                if isPreview { previewPill }
            }
            Button { openArtist() } label: {
                Text(artist).font(.system(size: 15)).foregroundStyle(p.muted).lineLimit(1)
            }
            .buttonStyle(.soft(hover: 1.0, press: Press.surface, brighten: 0))
            .accessibilityHint("Opens the artist")
        }
    }

    /// Small badge marking the current track as a not-owned sample.
    private var previewPill: some View {
        Text("PREVIEW").font(.system(size: 10, weight: .bold)).kerning(0.5)
            .foregroundStyle(p.muted)
            .padding(.horizontal, 7).padding(.vertical, 3)
            .background(Capsule().fill(p.glassFill))
            .overlay(Capsule().strokeBorder(p.edgeSoft, lineWidth: 1))
    }

    private var scrubber: some View { NowPlayingScrubber(p: p) }

    /// With nothing loaded (a fresh launch) a bare `toggle()` no-ops — start the album on screen.
    private func playOrToggle() {
        if player.current == nil {
            if album.isPlayable { state.play(album, on: player) }
            else if let first = state.albums.first(where: { $0.isPlayable }) { state.play(first, on: player) }
        } else {
            player.toggle()
        }
    }

    /// Previous · play · next. In a First Listen the track skips need a hold.
    private var transport: some View {
        HStack(spacing: Space.s7) {
            if isSession {
                HoldToSkipButton(system: "backward.fill", tint: p.text, direction: .prev,
                                 activeDir: $activeSkip, progress: $skipProgress) { player.prev() }
            } else {
                Button { player.prev() } label: {
                    Image(systemName: "backward.fill").font(.system(size: 34))
                        .foregroundStyle(player.current == nil ? p.muted2 : p.text)
                        .frame(width: 64, height: 64)
                        .contentShape(Circle())
                }.buttonStyle(.transport).disabled(player.current == nil)
                .accessibilityLabel("Previous track")
            }

            // Apple Music-style: a plain, large glyph — no circle behind it at rest.
            Button { playOrToggle() } label: {
                ZStack {
                    if player.isLoading {
                        ProgressView().controlSize(.large).tint(p.text)
                    } else {
                        Image(systemName: player.isPlaying ? "pause.fill" : "play.fill").font(.system(size: 46))
                            .foregroundStyle(p.text)
                            .contentTransition(.symbolEffect(.replace))
                    }
                }
                .frame(width: 76, height: 76)
                .contentShape(Circle())
            }.buttonStyle(.transport)
            .accessibilityLabel(player.isLoading ? "Loading" : (player.isPlaying ? "Pause" : "Play"))

            if isSession {
                HoldToSkipButton(system: "forward.fill", tint: p.text, direction: .next,
                                 activeDir: $activeSkip, progress: $skipProgress) { player.next() }
            } else {
                Button { player.next() } label: {
                    Image(systemName: "forward.fill").font(.system(size: 34))
                        .foregroundStyle(player.hasNext ? p.text : p.muted2)
                        .frame(width: 64, height: 64)
                        .contentShape(Circle())
                }.buttonStyle(.transport).disabled(!player.hasNext)
                .accessibilityLabel("Next track")
            }
        }
        // The hold feedback floats above the row so a fingertip on a skip button can't hide it.
        .overlay(alignment: .top) {
            if isSession { skipIndicator.offset(y: -58).allowsHitTesting(false) }
        }
    }

    /// Favourite (or Buy, for a preview) · volume · AirPlay.
    private var bottomBar: some View {
        HStack(spacing: Space.s5) {
            if isPreview {
                // Not owned: a buy CTA takes the favourite's place — you can't favourite a sample.
                if let url = buyURL {
                    Button { openURL(url) } label: {
                        Image(systemName: "bag.fill").font(.system(size: 15, weight: .bold))
                            .foregroundStyle(p.accentInk).frame(width: 34, height: 34)
                            .background(Circle().fill(p.accent))
                    }.buttonStyle(.soft)
                    .accessibilityLabel("Buy on Bandcamp")
                }
            } else {
                Button { state.toggleFavourite(album.id) } label: {
                    Image(systemName: album.isFavourite ? "heart.fill" : "heart").font(.system(size: 16))
                        .foregroundStyle(album.isFavourite ? p.text : p.muted)
                        .contentTransition(.symbolEffect(.replace))
                        .symbolEffect(.bounce, value: album.isFavourite)
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }.buttonStyle(.soft)
                .symbolButtonAccessibility(album.isFavourite ? "heart.fill" : "heart")
            }

            Image(systemName: "speaker.fill").font(.system(size: 12)).foregroundStyle(p.text.opacity(0.6))
                .accessibilityHidden(true)
            GeometryReader { g in
                ZStack(alignment: .leading) {
                    Capsule().fill(p.text.opacity(0.28)).frame(height: 4)
                    Capsule().fill(p.text).frame(width: g.size.width * player.volume, height: 4)
                }
                .frame(maxHeight: .infinity)
                .contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 0).onChanged { v in
                    player.volume = min(1, max(0, v.location.x / max(1, g.size.width)))
                })
            }
            .frame(height: 16)
            .accessibleVolumeBar(player)
            Image(systemName: "speaker.wave.3.fill").font(.system(size: 12)).foregroundStyle(p.text.opacity(0.6))
                .accessibilityHidden(true)

            AirPlayRoutePicker(tint: UIColor(p.muted))
                .frame(width: 26, height: 26)
                .accessibilityLabel("AirPlay and output device")
        }
    }

    // MARK: Effects (the corner icon → one Effects sheet)

    /// The page dots, plus a small effects control under the cover's trailing edge: the icon alone,
    /// never a text label (VoiceOver reads "Effects" or what's on). Tapping it is the
    /// one way into the Effects sheet (besides the cover's touch-and-hold menu).
    private func dotsRow(width: CGFloat) -> some View {
        dots(current: heroPage)
            .frame(width: width)
            .overlay(alignment: .trailing) {
                if heroPage == 1 {
                    Button { openEffects() } label: { effectsHint }
                        .buttonStyle(.soft(hover: 1.0, press: Press.small, brighten: 0))
                        // The half of the row right of the dots.
                        .frame(maxWidth: width / 2 - 24, alignment: .trailing)
                        .transition(.opacity)
                        .accessibilityLabel(activeEffects.isEmpty
                            ? "Effects"
                            : "Effects on: \(activeEffects.joined(separator: ", "))")
                        .accessibilityHint("Opens the effects")
                }
            }
            .animation(.easeOut(duration: 0.2), value: activeEffects)
    }

    /// The icon alone — brighter with a small dot when an effect is on (VoiceOver reads the names).
    /// It carries the one-time glint (see `playFXNudge`).
    private var effectsHint: some View {
        let on = !activeEffects.isEmpty
        return glintIcon(size: 13, base: on ? p.text : p.muted2)
            .overlay(alignment: .topTrailing) {
                if on {
                    Circle().fill(p.accent).frame(width: 5, height: 5)
                        .overlay(Circle().strokeBorder(p.page, lineWidth: 1))
                        .offset(x: 3, y: -2)
                }
            }
            .frame(width: 44, height: 44, alignment: .trailing)   // a fingertip target, flush right
            .contentShape(Rectangle())
            .animation(.easeOut(duration: 0.2), value: on)
    }

    /// The effects icon with its one-time glint, a sonar that says "tap me": the icon lights up to
    /// full ink and swells a touch while three soft rings radiate from it and fade, then it settles
    /// back to its muted tone (~1.8 s). Reduce Motion keeps only the brighten.
    private func glintIcon(size: CGFloat, base: Color) -> some View {
        let symbol = Image(systemName: "dial.low.fill").font(.system(size: size, weight: .semibold))
        return symbol.foregroundStyle(base)
            .keyframeAnimator(initialValue: GlintFrame(), trigger: glintTrigger) { view, live in
                let g = glintHold ? GlintFrame.held : live
                let motion: CGFloat = reduceMotion ? 0 : 1
                let ink = p.text
                view
                    // Brighten: the same glyph in full ink fades in over the muted one.
                    .overlay { symbol.foregroundStyle(p.text).opacity(g.glow) }
                    .shadow(color: p.scheme == .dark ? p.text.opacity(0.55 * g.glow) : .clear, radius: 5)
                    .scaleEffect(1 + (g.scale - 1) * motion)
                    .background {
                        ZStack {
                            Self.sonarRing(g.ring1, motion: motion, ink: ink)
                            Self.sonarRing(g.ring2, motion: motion, ink: ink)
                            Self.sonarRing(g.ring3, motion: motion, ink: ink)
                        }
                        .allowsHitTesting(false)
                    }
            } keyframes: { _ in
                KeyframeTrack(\.glow) {
                    CubicKeyframe(1, duration: 0.22)
                    LinearKeyframe(1, duration: 0.9)
                    CubicKeyframe(0, duration: 0.6)
                }
                KeyframeTrack(\.scale) {
                    SpringKeyframe(1.15, duration: 0.3, spring: .snappy)
                    LinearKeyframe(1.15, duration: 0.8)
                    SpringKeyframe(1, duration: 0.5, spring: .smooth)
                }
                // Three rings, 0.35 s apart, each easing out as it grows (a sonar ping, not a pulse).
                KeyframeTrack(\.ring1) {
                    LinearKeyframe(0, duration: 0.1)
                    CubicKeyframe(1, duration: 1.0)
                }
                KeyframeTrack(\.ring2) {
                    LinearKeyframe(0, duration: 0.45)
                    CubicKeyframe(1, duration: 1.0)
                }
                KeyframeTrack(\.ring3) {
                    LinearKeyframe(0, duration: 0.8)
                    CubicKeyframe(1, duration: 1.0)
                }
            }
    }

    /// One sonar ring at `t` (0 = at the icon, 1 = fully out and gone).
    nonisolated private static func sonarRing(_ t: CGFloat, motion: CGFloat, ink: Color) -> some View {
        Circle().strokeBorder(ink.opacity(0.7), lineWidth: 1.2)
            .frame(width: 22, height: 22)
            .scaleEffect(0.7 + 2.0 * t)
            .opacity(t > 0 && t < 1 ? Double((1 - t) * 0.85 * motion) : 0)
    }

    /// The effects in play, by their full names, in the sheet's order.
    private var activeEffects: [String] {
        var on: [String] = []
        if player.djMode { on.append("Slowed + Reverb") }
        if player.roomEnabled, !player.currentRoom.isNeutral { on.append(player.currentRoom.name) }
        if player.vinylCrackle { on.append("Vinyl Crackle") }
        return on
    }

    /// The one Effects sheet, from the corner icon, the cover's menu or VoiceOver.
    private func openEffects() {
        fxNudgeSeen = true   // found it — no need to hint any more
        fxShown = true
    }

    /// Once per install, the first time Now Playing opens: the corner icon brightens and sends out
    /// a sonar (see `glintIcon`) to say "tap me". Under Reduce Motion it only brightens. Skipped in
    /// landscape, while the First Listen intro is up, and once the user has opened the sheet.
    /// Test hook: YOIN_FX_NUDGE=1 replays it; =hold freezes it mid-glint (screenshots).
    private func playFXNudge() async {
        let hook = ProcessInfo.processInfo.environment["YOIN_FX_NUDGE"]
        if hook != nil { fxNudgeSeen = false }
        guard !fxNudgeSeen, !(isSession && !introSeen) else { return }
        let landscape = (UIApplication.shared.connectedScenes.first as? UIWindowScene)?
            .effectiveGeometry.interfaceOrientation.isLandscape ?? false
        guard !landscape else { return }
        try? await Task.sleep(for: .milliseconds(900))   // let the screen settle first
        guard !Task.isCancelled, !fxShown, heroPage == 1 else { return }
        if hook == "hold" { glintHold = true; return }
        glintTrigger += 1
        fxNudgeSeen = true
    }

    // MARK: Leaving for a page

    private func openAlbum() {
        let id = album.id
        dismiss()
        state.openedAlbumID = id
    }

    private func openArtist() {
        state.openedArtistSourceURL = current?.previewSourceURL
        state.openedArtist = artist
        dismiss()
    }

    // MARK: Lyrics

    @ViewBuilder private var lyricsHero: some View {
        if let lyrics {
            LyricsPanel(lyrics: lyrics) { t in
                if player.duration > 0 { player.seek(fraction: t / player.duration) }
            }
            .environmentObject(player).environmentObject(player.clock)
        } else if lyricsLoading {
            OrbLoadingRow(text: "Finding lyrics…", size: 56)
        } else {
            VStack(spacing: Space.s2) {
                Image(systemName: "music.mic").font(.system(size: 30)).foregroundStyle(p.muted2)
                Text("No synced lyrics for this track")
                    .font(.system(size: 14, weight: .medium)).foregroundStyle(p.muted)
            }
        }
    }

    private func loadLyrics() async {
        guard let t = current else { return }
        let key = LyricsStore.key(artist: t.artist, title: t.title)
        guard key != lyricsKey else { return }   // already loaded for this track
        lyricsKey = key
        lyrics = nil
        lyricsLoading = true
        lyrics = await LyricsService.synced(artist: t.artist, title: t.title,
                                            album: album.title, durationSec: player.duration)
        lyricsLoading = false
    }

    // MARK: First Listen session

    /// Only a First Listen session ends on a closing card; plain Now Playing just plays on.
    private func detectFinish(at t: Double) {
        guard isSession, !finished, !tracks.isEmpty, runIndex == tracks.count - 1, !player.hasNext,
              player.duration > 0, t >= player.duration - 0.75 else { return }
        withAnimation(.easeInOut(duration: 0.4)) { finished = true }
        state.firstListenDone = true   // the mini player now invites thanking the artist
    }

    /// Floating pill shown above the transport while a skip is being held: names the action and
    /// fills a progress track as the hold completes.
    private var skipIndicator: some View {
        VStack(spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: activeSkip == .prev ? "backward.fill" : "forward.fill")
                    .font(.system(size: 11, weight: .bold))
                Text(activeSkip == .prev ? "Hold — previous track" : "Hold — skip track")
                    .font(.system(size: 12, weight: .semibold))
            }
            .foregroundStyle(p.text)
            Capsule().fill(p.text.opacity(0.15))
                .overlay(alignment: .leading) {
                    GeometryReader { g in Capsule().fill(p.accent).frame(width: g.size.width * skipProgress) }
                }
                .frame(width: 140, height: 4)
        }
        .padding(.vertical, 8).padding(.horizontal, 16)
        .background(Capsule().fill(.ultraThinMaterial))
        .overlay(Capsule().strokeBorder(p.edgeSoft, lineWidth: 1))
        .fixedSize()
        .opacity(activeSkip == nil ? 0 : 1)
        .scaleEffect(activeSkip == nil ? 0.9 : 1)
        .animation(.easeOut(duration: 0.16), value: activeSkip)
    }

    /// One-time floating card the first time a First Listen opens — explains hold-to-skip.
    private var introCard: some View {
        ZStack(alignment: .bottom) {
            Color.black.opacity(0.5).ignoresSafeArea().onTapGesture { dismissIntro() }
            VStack(spacing: Space.s4) {
                Text("FIRST LISTEN").font(.system(size: 11, weight: .bold)).kerning(1.5).foregroundStyle(p.muted2)
                ZStack {
                    RoundedRectangle(cornerRadius: 18, style: .continuous).fill(p.accent.opacity(0.12))
                    Image(systemName: "hand.tap.fill").font(.system(size: 46)).foregroundStyle(p.accent)
                }
                .frame(height: 150)
                Text("Hold to skip any song").font(.system(size: 20, weight: .bold)).kerning(-0.3)
                    .foregroundStyle(p.text).multilineTextAlignment(.center)
                Button { dismissIntro() } label: {
                    Text("Start listening").font(.system(size: 16, weight: .bold)).foregroundStyle(p.accentInk)
                        .frame(maxWidth: .infinity).padding(.vertical, 14)
                        .background(Capsule().fill(p.accent))
                }.buttonStyle(.soft(press: Press.large))
            }
            .padding(Space.s5)
            .background(RoundedRectangle(cornerRadius: 28, style: .continuous).fill(.regularMaterial))
            .overlay(RoundedRectangle(cornerRadius: 28, style: .continuous).strokeBorder(p.edgeSoft, lineWidth: 1))
            .shadow(color: .black.opacity(0.4), radius: 30, y: 12)
            .padding(.horizontal, Space.s5)
            .padding(.bottom, Space.s5)
            .frame(maxWidth: 420)
        }
    }

    private func dismissIntro() {
        introSeen = true
        withAnimation(.easeOut(duration: 0.22)) { showIntro = false }
    }

    private var endCard: some View {
        ZStack {
            CabinBackground(album: fixedAlbum)
            Rectangle().fill(.black.opacity(0.35)).ignoresSafeArea()
            ScrollView {
                VStack(spacing: Space.s5) {
                    Text("THAT'S THE RECORD").font(.system(size: 12, weight: .bold)).kerning(1.5)
                        .foregroundStyle(p.accent)
                    AlbumArt(album: album, corner: 16).frame(width: 150, height: 150)
                        .shadow(color: .black.opacity(0.5), radius: 20, y: 10)
                    VStack(spacing: 4) {
                        Text(album.title).font(.system(size: 20, weight: .bold))
                            .multilineTextAlignment(.center).foregroundStyle(p.text)
                        Text("You listened for \(clock(elapsed))")
                            .font(.system(size: 14, weight: .medium)).foregroundStyle(p.muted)
                    }

                    if !lovedTracks.isEmpty {
                        VStack(spacing: 6) {
                            Label("Tracks you loved", systemImage: "heart.fill")
                                .font(.system(size: 12, weight: .bold)).foregroundStyle(.pink)
                            Text(lovedTracks.map(\.title).joined(separator: " · "))
                                .font(.system(size: 13, weight: .medium)).foregroundStyle(p.text)
                                .multilineTextAlignment(.center)
                        }
                        .padding(Space.s4)
                        .frame(maxWidth: .infinity)
                        .background(RoundedRectangle(cornerRadius: 14).fill(p.glassFill))
                    }

                    // A message from the artist — reserved for a future feature where artists can
                    // leave a note on their album; shown disabled until that ships.
                    VStack(spacing: 4) {
                        Label("A message from the artist", systemImage: "envelope")
                            .font(.system(size: 12, weight: .bold)).foregroundStyle(p.muted)
                        Text("Coming soon — artists will be able to leave a note here.")
                            .font(.system(size: 12)).foregroundStyle(p.muted2)
                            .multilineTextAlignment(.center)
                    }
                    .padding(Space.s4).frame(maxWidth: .infinity)
                    .background(RoundedRectangle(cornerRadius: 14).strokeBorder(p.edgeSoft, lineWidth: 1))

                    VStack(spacing: Space.s3) {
                        if let url = album.bandcampItemURL.flatMap(URL.init) {
                            Link(destination: url) {
                                Label("Thank the artist on Bandcamp", systemImage: "heart")
                                    .font(.system(size: 15, weight: .bold)).foregroundStyle(p.accentInk)
                                    .frame(maxWidth: .infinity).padding(.vertical, 14)
                                    .background(Capsule().fill(p.accent))
                            }
                        }
                        Button {
                            finished = false; elapsed = 0; state.firstListenDone = false
                            state.nowPlayingAlbumID = album.id; state.play(album, on: player)
                        } label: {
                            Label("Listen again", systemImage: "arrow.counterclockwise")
                                .font(.system(size: 15, weight: .semibold)).foregroundStyle(p.text)
                                .frame(maxWidth: .infinity).padding(.vertical, 14)
                                .background(Capsule().fill(p.glassFill))
                        }.buttonStyle(.soft)
                        Button { state.endFirstListen(); dismiss() } label: {
                            Text("Done").font(.system(size: 15, weight: .medium)).foregroundStyle(p.muted)
                                .frame(maxWidth: .infinity).padding(.vertical, 10)
                        }.buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, Space.s5)
                .padding(.vertical, Space.s7)
                .frame(maxWidth: .infinity)
            }
        }
    }
}

enum SkipDir { case prev, next }

/// The scrubber and its time labels: the only part of Now Playing that follows the playhead, so
/// position ticks redraw this row and nothing else.
private struct NowPlayingScrubber: View {
    let p: Palette
    @EnvironmentObject private var clock: PlaybackClock
    @EnvironmentObject private var player: PlayerEngine

    private func timeString(_ t: Double) -> String {
        guard t.isFinite, t > 0 else { return "0:00" }
        let s = Int(t)
        return String(format: "%d:%02d", s / 60, s % 60)
    }

    var body: some View {
        VStack(spacing: 6) {
            GeometryReader { g in
                ZStack(alignment: .leading) {
                    Capsule().fill(p.text.opacity(0.15)).frame(height: 4)
                    Capsule().fill(p.text).frame(width: g.size.width * player.progress, height: 4)
                    Circle().fill(p.text).frame(width: 12, height: 12)
                        .offset(x: max(0, g.size.width * player.progress - 6))
                }
                .frame(maxHeight: .infinity)
                .contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 0).onChanged { v in
                    player.seek(fraction: v.location.x / max(1, g.size.width))
                })
            }
            .frame(height: 16)
            .accessibleSeekBar(player)
            HStack {
                Text(timeString(clock.time))
                Spacer()
                Text(timeString(clock.duration))
            }
            .font(.system(size: 11, design: .monospaced)).foregroundStyle(p.muted)
            .accessibilityHidden(true)
        }
    }
}

/// Follows the playhead for a running First Listen and reports each position, so the session can
/// end on its closing card. Invisible; only it re-renders on position ticks.
private struct SessionFinishWatcher: View {
    @EnvironmentObject private var clock: PlaybackClock
    let onTime: (Double) -> Void
    var body: some View {
        Color.clear
            .frame(width: 0, height: 0)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
            .onChange(of: clock.time) { _, t in onTime(t) }
    }
}

/// A skip control that must be held: while pressed it drives a shared progress (0→1 over ~0.5s)
/// that a floating pill above the transport renders, plus a subtle ring on the button itself. Light
/// haptic on touch-down, firmer one when it completes and fires; springs back if released early.
private struct HoldToSkipButton: View {
    let system: String
    let tint: Color
    let direction: SkipDir
    @Binding var activeDir: SkipDir?
    @Binding var progress: CGFloat
    let action: () -> Void

    private let duration = 1.0
    @State private var fire: Task<Void, Never>?
    /// Latched true once a hold has fired, so a continuous press skips exactly one track — it stays
    /// latched until the finger lifts (onEnded), preventing runaway re-fires.
    @State private var consumed = false
    private var holding: Bool { activeDir == direction }

    var body: some View {
        ZStack {
            Circle().stroke(tint.opacity(0.16), lineWidth: 3).opacity(holding ? 1 : 0)
            Circle().trim(from: 0, to: holding ? progress : 0)
                .stroke(tint, style: StrokeStyle(lineWidth: 3, lineCap: .round))
                .rotationEffect(.degrees(-90))
            Image(systemName: system).font(.system(size: 34)).foregroundStyle(tint)
                .scaleEffect(holding ? 0.84 : 1)
        }
        .frame(width: 64, height: 64)
        .contentShape(Circle())
        .animation(.easeOut(duration: 0.18), value: holding)
        .gesture(
            DragGesture(minimumDistance: 0)
                .onChanged { _ in if activeDir == nil && !consumed { begin() } }
                .onEnded { _ in end() }
        )
        // VoiceOver / Switch / Voice Control can't "hold" — expose it as a plain button that
        // skips straight away (the hold exists to prevent accidental touches, not to gate AT).
        .accessibilityElement()
        .accessibilityLabel(direction == .next ? "Next track" : "Previous track")
        .accessibilityHint("In First Listen, hold to skip.")
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { action() }
    }

    private func begin() {
        activeDir = direction
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        withAnimation(.linear(duration: duration)) { progress = 1 }
        fire = Task {
            try? await Task.sleep(nanoseconds: UInt64(duration * 1_000_000_000))
            guard !Task.isCancelled else { return }
            await MainActor.run {
                UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                consumed = true          // one skip per press; re-arms only on lift
                action()
                reset()
            }
        }
    }

    private func end() {
        fire?.cancel(); fire = nil
        consumed = false
        if activeDir == direction { reset() }
    }

    private func reset() {
        activeDir = nil
        withAnimation(.easeOut(duration: 0.18)) { progress = 0 }
    }
}

/// One frame of the effects icon's arrival glint (brighten + swell + three sonar rings).
private struct GlintFrame {
    var glow: CGFloat = 0
    var scale: CGFloat = 1
    var ring1: CGFloat = 0
    var ring2: CGFloat = 0
    var ring3: CGFloat = 0
    /// A representative mid-sonar frame, for the screenshot hook.
    static let held = GlintFrame(glow: 1, scale: 1.15, ring1: 0.6, ring2: 0.3, ring3: 0.05)
}
#endif
