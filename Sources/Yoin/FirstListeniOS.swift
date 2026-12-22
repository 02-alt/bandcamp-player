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
    /// Shows the playhead — re-renders on position ticks (nothing else in the tree does).
    @EnvironmentObject private var clock: PlaybackClock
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
    @State private var addChooser: AppState.AddToChooser?
    // The effects drawer under the cover (portrait): pull the cover down to slide it out.
    @State private var fxOpen = false
    @State private var fxOffset: CGFloat = 0        // how far it's pulled out, 0 … fxPanelHeight
    @State private var fxBase: CGFloat?             // fxOffset when the current drag began
    private let fxPanelHeight: CGFloat = 176
    /// The one value the whole pull runs on: 0 closed … 1 open (clamped; the rubber-band lives in
    /// `fxOffset`, read through `fxStretch`).
    private var fxProgress: CGFloat { min(1, max(0, fxOffset / fxPanelHeight)) }
    /// Unclamped progress past fully open (rubber-banded), so the stretch shows in the panel.
    private var fxStretch: CGFloat { max(0, fxOffset / fxPanelHeight) }
    /// The cover's scale and lift as the drawer opens: 100 % → 85 %, rising 12 pt.
    private let fxCoverScale: CGFloat = 0.85
    private let fxCoverRise: CGFloat = 12
    private var coverScale: CGFloat { 1 - (1 - fxCoverScale) * fxProgress }
    /// 0 → 1 across one stretch of the pull (for staggered fades).
    private func fxRamp(_ from: CGFloat, _ to: CGFloat) -> CGFloat {
        min(1, max(0, (fxProgress - from) / (to - from)))
    }
    @AppStorage("cabin.firstListenIntroSeen") private var introSeen = false
    /// The one-time "effects live under the cover" dip has run (or the user found the drawer).
    @AppStorage("cabin.fxNudgeSeen") private var fxNudgeSeen = false
    /// Bumped to play the one-time glint on the corner icon (a pop, a ring, chevrons dropping down).
    @State private var glintTrigger = 0
    @State private var glintHold = false            // test hook: freeze the glint mid-way
    /// The corner hint spells itself out only on the visit that plays the one-time dip; after
    /// that it's just the icon.
    @State private var hintSpelledOut = false

    private let ticker = Timer.publish(every: 1, on: .main, in: .common).autoconnect()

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
    private func timeString(_ t: Double) -> String {
        guard t.isFinite, t > 0 else { return "0:00" }
        let s = Int(t)
        return String(format: "%d:%02d", s / 60, s % 60)
    }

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
                            .contentShape(Rectangle())
                            .gesture(dismissDrag)

                            // No top Spacer → the cover rides high like Apple Music; the single
                            // bottom Spacer lets the title / scrubber / controls fill the lower half.
                            // The panel + dots together take `hero + 28`.
                            VStack(spacing: Space.s3) {
                                swipeHero.frame(width: content)
                                dotsRow(width: coverSide)   // under the panel, so the cover never hides it
                            }
                            .frame(width: content, height: hero + 28)
                            // The effects panel unfolds into the room the shrinking cover opens.
                            .overlay(alignment: .top) {
                                effectsDrawer(coverSide: coverSide)
                                    .padding(.top, (pagerH - coverSide) / 2 + coverSide * coverScale)
                            }
                            .offset(y: -fxCoverRise * fxProgress)
                            .zIndex(1)

                            // Pull down here (or on the header) to close; the cover's own pull is
                            // the effects drawer.
                            VStack(spacing: Space.s6) {
                                // Out of the panel's way before it gets there: the title by
                                // 30 % of the pull, the scrubber by 60 %, both easing down.
                                titleBlock.frame(maxWidth: content)
                                    .opacity(1 - fxRamp(0, 0.3))
                                    .offset(y: 16 * fxProgress)
                                    .allowsHitTesting(!fxOpen)
                                scrubber.frame(maxWidth: content)
                                    .opacity(1 - fxRamp(0.1, 0.6))
                                    .offset(y: 16 * fxProgress)
                                    .allowsHitTesting(!fxOpen)
                                transport
                                bottomBar.frame(maxWidth: content)
                                Spacer(minLength: 0)
                            }
                            .contentShape(Rectangle())
                            .gesture(dismissDrag)
                        }
                        // Extra bottom inset lifts the player off the home-indicator edge.
                        .padding(.horizontal, pagePad)
                        .padding(.top, pagePad + geo.safeAreaInsets.top)
                        .padding(.bottom, pagePad + 36)
                        .frame(width: geo.size.width, height: geo.size.height)
                    }
                }
                .offset(y: dragOffset)
                .gesture(dismissDrag, including: LandscapeLayouts.enabled && geo.size.width > geo.size.height ? .all : .subviews)
            }

            if finished { endCard.transition(.opacity) }
            if showIntro { introCard.transition(.opacity).zIndex(2).accessibilityAddTraits(.isModal) }
        }
        // The redesign's one ambient background, full-bleed so no bare strip shows at the edges.
        .background { CabinBackground(album: fixedAlbum).clipped().ignoresSafeArea() }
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
            // Test hook: YOIN_FL_PANEL=lyrics | info opens that page.
            switch ProcessInfo.processInfo.environment["YOIN_FL_PANEL"] {
            case "lyrics": heroPage = 2; landIndex = 1
            case "info": heroPage = 0; landIndex = 0
            case "fx": setFX(open: true)
            default: break
            }
            // Test hook: YOIN_FX_PROGRESS=0.3 freezes the effects pull at that point (screenshots).
            if let v = ProcessInfo.processInfo.environment["YOIN_FX_PROGRESS"].flatMap(Double.init) {
                fxOffset = fxPanelHeight * v
                fxOpen = v >= 1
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
        .onReceive(ticker) { _ in if isSession && player.isPlaying && !finished { elapsed += 1 } }
        .onChange(of: player.current?.id) { _, _ in
            if lyricsOnScreen { Task { await loadLyrics() } }   // new song: refresh what's open
        }
        .onChange(of: player.currentTime) { _, t in detectFinish(at: t) }
        .previewWallHost(state, active: true)   // this is the top screen while it's up
        .sheet(isPresented: $fxShown) {
            EffectsSheet()
                .environment(\.palette, p)
                .presentationDetents([.medium, .large])
                .presentationBackground(.ultraThinMaterial)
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
            if page != 1, fxOpen { setFX(open: false) }
        }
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
            Button { if fxOpen { setFX(open: false) } else { openAlbum() } } label: {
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
                    .overlay(alignment: .bottom) { pullCue }
            }
            .buttonStyle(.soft(hover: 1.0, press: Press.surface, brighten: 0))
            // Pulling the drawer shrinks the cover toward its top edge, opening room below.
            .scaleEffect(coverScale, anchor: .top)
            .contextMenu { coverMenu }
            .gesture(VerticalPan(onChange: fxDragChanged, onEnd: fxDragEnded))
            .accessibilityLabel("Album cover, \(album.title)")
            .accessibilityHint("Opens the album. Swipe left for lyrics, right for info, down for effects. Touch and hold for more actions.")
            .accessibilityAction(named: fxOpen ? "Hide effects" : "Show effects") { setFX(open: !fxOpen) }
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
            Button { fxShown = true } label: { Label("Effects…", systemImage: "slider.horizontal.3") }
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

    private var scrubber: some View {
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
                Text(timeString(player.currentTime))
                Spacer()
                Text(timeString(player.duration))
            }
            .font(.system(size: 11, design: .monospaced)).foregroundStyle(p.muted)
            .accessibilityHidden(true)
        }
    }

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
                    Image(systemName: "backward.fill").font(.system(size: 20))
                        .foregroundStyle(player.current == nil ? p.muted2 : p.text)
                        .frame(width: 44, height: 44)
                }.buttonStyle(.soft).disabled(player.current == nil)
                .accessibilityLabel("Previous track")
            }

            Button { playOrToggle() } label: {
                ZStack {
                    Circle().fill(p.accent)
                    if player.isLoading {
                        ProgressView().tint(p.accentInk)
                    } else {
                        Image(systemName: player.isPlaying ? "pause.fill" : "play.fill").font(.system(size: 22))
                            .foregroundStyle(p.accentInk)
                            .contentTransition(.symbolEffect(.replace))
                    }
                }
                .frame(width: 68, height: 68)
            }.buttonStyle(.soft)
            .accessibilityLabel(player.isLoading ? "Loading" : (player.isPlaying ? "Pause" : "Play"))

            if isSession {
                HoldToSkipButton(system: "forward.fill", tint: p.text, direction: .next,
                                 activeDir: $activeSkip, progress: $skipProgress) { player.next() }
            } else {
                Button { player.next() } label: {
                    Image(systemName: "forward.fill").font(.system(size: 20))
                        .foregroundStyle(player.hasNext ? p.text : p.muted2)
                        .frame(width: 44, height: 44)
                }.buttonStyle(.soft).disabled(!player.hasNext)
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

    // MARK: Effects drawer (pull the cover down)

    /// The page dots, plus — while the drawer is closed — a small note under the cover's trailing
    /// edge: "Effects ⌄" when none are on (so the drawer can be found), else the full names of the
    /// ones that are. Tapping it opens the drawer, which is also the way back to a truncated list.
    private func dotsRow(width: CGFloat) -> some View {
        dots(current: heroPage)
            .frame(width: width)
            .overlay(alignment: .trailing) {
                if heroPage == 1 {
                    Button { setFX(open: true) } label: { effectsHint }
                        .buttonStyle(.soft(hover: 1.0, press: Press.small, brighten: 0))
                        // The half of the row right of the dots.
                        .frame(maxWidth: width / 2 - 24, alignment: .trailing)
                        .opacity(1 - fxProgress)
                        .transition(.opacity)
                        .accessibilityLabel(activeEffects.isEmpty
                            ? "Effects"
                            : "Effects on: \(activeEffects.joined(separator: ", "))")
                        .accessibilityHint("Shows the effects")
                }
            }
            .opacity(1 - fxRamp(0, 0.06))   // the panel takes this row first
            .animation(.easeOut(duration: 0.2), value: activeEffects)
            // Pulling from just under the cover (dots, hint) opens the drawer too — not the dismiss.
            .contentShape(Rectangle().inset(by: -10))   // a finger-sized strip, layout untouched
            .gesture(VerticalPan(onChange: fxDragChanged, onEnd: fxDragEnded))
    }

    /// First visit: the icon + "Effects ⌄" or the names of what's on. After that, the icon alone —
    /// brighter with a small dot when an effect is on (VoiceOver reads the names). The whole hint
    /// carries the one-time glint (see `playFXNudge`).
    private var effectsHint: some View {
        let on = !activeEffects.isEmpty
        return Group {
            if hintSpelledOut {
                HStack(alignment: .firstTextBaseline, spacing: 4) {
                    glintIcon(Image(systemName: "dial.low.fill").font(.system(size: 10, weight: .semibold)))
                    if on {
                        Text(activeEffects.joined(separator: " · "))
                            .multilineTextAlignment(.trailing)
                            .lineLimit(2)
                            .fixedSize(horizontal: false, vertical: true)
                    } else {
                        Text("Effects")
                        Image(systemName: "chevron.down").font(.system(size: 9, weight: .semibold))
                    }
                }
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(p.muted)
                .padding(.vertical, 6)   // a fingertip-sized target around small type
            } else {
                glintIcon(
                    Image(systemName: "dial.low.fill")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(on ? p.text : p.muted2)
                        .overlay(alignment: .topTrailing) {
                            if on {
                                Circle().fill(p.accent).frame(width: 5, height: 5)
                                    .overlay(Circle().strokeBorder(p.page, lineWidth: 1))
                                    .offset(x: 3, y: -2)
                            }
                        }
                )
                .frame(width: 44, height: 30, alignment: .trailing)   // a fingertip target, flush right
                .animation(.easeOut(duration: 0.2), value: on)
            }
        }
        .contentShape(Rectangle())
    }

    /// The effects icon with its one-time glint: it pops and a ring blooms and fades.
    private func glintIcon<V: View>(_ icon: V) -> some View {
        icon.keyframeAnimator(initialValue: GlintFrame(), trigger: glintTrigger) { view, live in
            let g = glintHold ? GlintFrame.held : live
            view
                .scaleEffect(g.scale)
                .background {
                    Circle().strokeBorder(p.text.opacity(0.6), lineWidth: 1.2)
                        .frame(width: 20, height: 20)
                        .background(Circle().fill(p.text.opacity(0.14)).blur(radius: 3))
                        .scaleEffect(g.ring)
                        .opacity(g.ringOpacity)
                        .allowsHitTesting(false)
                }
        } keyframes: { _ in
            KeyframeTrack(\.scale) {
                SpringKeyframe(1.35, duration: 0.18, spring: .snappy)
                SpringKeyframe(1, duration: 0.35, spring: .smooth)
            }
            KeyframeTrack(\.ring) {
                CubicKeyframe(1.9, duration: 0.6)
            }
            KeyframeTrack(\.ringOpacity) {
                LinearKeyframe(0.8, duration: 0.08)
                CubicKeyframe(0, duration: 0.52)
            }
        }
    }

    /// The one-time coach mark ON the cover (where the pull starts): a small glass chip at its
    /// bottom edge that slides down twice, then fades. Pulling below the cover closes Now Playing,
    /// so the cue has to sit on the artwork itself.
    private var pullCue: some View {
        HStack(spacing: 5) {
            Image(systemName: "chevron.down").font(.system(size: 11, weight: .bold))
            Text("Pull Down for Effects").font(.system(size: 12, weight: .semibold))
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 11).padding(.vertical, 6)
        .background(Capsule().fill(.ultraThinMaterial))
        .background(Capsule().fill(.black.opacity(0.25)))
        .overlay(Capsule().strokeBorder(.white.opacity(0.18), lineWidth: 1))
        .environment(\.colorScheme, .dark)
        .keyframeAnimator(initialValue: CueFrame(), trigger: glintTrigger) { view, live in
            let c = glintHold ? CueFrame.held : live
            view.offset(y: c.drop).opacity(c.opacity)
        } keyframes: { _ in
            KeyframeTrack(\.opacity) {
                LinearKeyframe(0, duration: 0.3)
                CubicKeyframe(1, duration: 0.25)
                LinearKeyframe(1, duration: 2.0)
                CubicKeyframe(0, duration: 0.35)
            }
            KeyframeTrack(\.drop) {
                LinearKeyframe(0, duration: 0.6)
                SpringKeyframe(10, duration: 0.3, spring: .snappy)
                SpringKeyframe(0, duration: 0.4, spring: .smooth)
                SpringKeyframe(10, duration: 0.3, spring: .snappy)
                SpringKeyframe(0, duration: 0.5, spring: .smooth)
            }
        }
        .padding(.bottom, Space.s4)
        .allowsHitTesting(false)
        .accessibilityHidden(true)   // VoiceOver gets the cover's "Show effects" action instead
    }

    /// The effects in play, by their full names, in the panel's order.
    private var activeEffects: [String] {
        var on: [String] = []
        if player.djMode { on.append("Slowed + Reverb") }
        if player.roomEnabled, !player.currentRoom.isNeutral { on.append(player.currentRoom.name) }
        if player.vinylCrackle { on.append("Vinyl Crackle") }
        return on
    }

    /// The panel, unfolding from the cover's (moving) bottom edge: a full card whose height grows
    /// with the pull, its contents clipped inside it. The header row is always whole — the card
    /// starts at header height and fades in over the first stretch of the pull.
    private func effectsDrawer(coverSide: CGFloat) -> some View {
        let header: CGFloat = 40          // gap + padding + the EFFECTS row
        let card = fxPanelHeight - Space.s2
        let visible = header + (card - header) * fxStretch
        return fxPanel
            .frame(width: coverSide, height: card, alignment: .top)
            .frame(width: coverSide, height: max(header, visible), alignment: .top)
            .clipped()
            .background(RoundedRectangle(cornerRadius: Radius.sm, style: .continuous).fill(.regularMaterial))
            .overlay(RoundedRectangle(cornerRadius: Radius.sm, style: .continuous).strokeBorder(p.edgeSoft, lineWidth: 1))
            .clipShape(RoundedRectangle(cornerRadius: Radius.sm, style: .continuous))
            .padding(.top, Space.s2)      // a hairline of air between the cover and the panel
            .opacity(min(1, fxStretch / 0.06))
            .scaleEffect(0.96 + 0.04 * fxProgress, anchor: .top)
            // Pull the panel itself up to put it away, too.
            .gesture(VerticalPan(onChange: fxDragChanged, onEnd: fxDragEnded))
            .allowsHitTesting(fxOpen && fxBase == nil)
            .accessibilityHidden(!fxOpen)
    }

    private var fxPanel: some View {
        VStack(alignment: .leading, spacing: Space.s2) {
            HStack {
                Text("EFFECTS").font(.system(size: 10, weight: .bold)).kerning(1)
                    .foregroundStyle(p.muted2)
                    .accessibilityAddTraits(.isHeader)
                Spacer()
                // The full card (amount, speed, pitch, reverb) for fine-tuning.
                Button { fxShown = true } label: {
                    Image(systemName: "slider.horizontal.3").font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(p.muted)
                        .frame(width: 28, height: 22).contentShape(Rectangle())
                }
                .buttonStyle(.soft(hover: 1.0, press: Press.small, brighten: 0))
                .accessibilityLabel("Effect settings")
            }
            LazyVGrid(columns: [GridItem(.flexible(), spacing: Space.s2), GridItem(.flexible())],
                      spacing: Space.s2) {
                fxChip("Slowed + Reverb", on: player.djMode) { toggleSlowed() }
                ForEach(Room.presets) { r in
                    fxChip(r.name, on: player.roomEnabled && player.roomPresetName == r.name) { toggleRoom(r) }
                }
            }
            Toggle(isOn: $player.vinylCrackle) {
                Text("Vinyl crackle").font(.system(size: 13, weight: .medium)).foregroundStyle(p.text)
            }
            .tint(p.accent)
            .controlSize(.small)
        }
        .padding(Space.s3)
    }

    private func fxChip(_ name: String, on: Bool, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(name).font(.system(size: 13, weight: .semibold))
                .lineLimit(1).minimumScaleFactor(0.8)
                .foregroundStyle(on ? p.accentInk : p.text)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 9).padding(.horizontal, 8)
                .background(Capsule().fill(on ? p.accent : p.glassFill))
                .overlay(Capsule().strokeBorder(on ? .clear : p.edgeSoft, lineWidth: 1))
                .animation(.easeOut(duration: 0.15), value: on)
        }
        .buttonStyle(.soft(hover: 1.0, press: Press.small, brighten: 0))
        .accessibilityAddTraits(on ? [.isSelected] : [])
    }

    /// Slowed + Reverb on lands on the classic 0.80× with a 40 % tail (speed isn't kept between
    /// launches; a reverb the user dialled in is).
    private func toggleSlowed() {
        if player.djMode {
            player.djMode = false
        } else {
            player.djMode = true
            if player.speed == 1 { player.speed = 0.80 }
            if player.reverbMix == 0 { player.reverbMix = 40 }
        }
        Haptics.selection()
    }

    /// One room at a time; tapping the lit one turns rooms off. Stacks with Slowed + Reverb and crackle.
    private func toggleRoom(_ r: RoomProfile) {
        if player.roomEnabled && player.roomPresetName == r.name {
            player.roomEnabled = false
        } else {
            player.roomPresetName = r.name
            player.roomEnabled = true
        }
        Haptics.selection()
    }

    /// Follow the finger 1:1 inside the travel, rubber-band past either end.
    private func fxDragChanged(_ t: CGFloat) {
        if fxBase == nil {
            fxBase = fxOpen ? fxPanelHeight : 0
        }
        fxOffset = rubberBand((fxBase ?? 0) + t, max: fxPanelHeight)
    }

    /// Decide on where the throw is heading (position + projected momentum), not where it stopped.
    private func fxDragEnded(_ t: CGFloat, _ v: CGFloat) {
        let raw = (fxBase ?? (fxOpen ? fxPanelHeight : 0)) + t
        fxBase = nil
        // Sheet-rate deceleration (0.995): ~0.2 s of the release velocity.
        let projected = raw + v / 1000 * (-1 / log(0.995))
        setFX(open: projected > fxPanelHeight / 2, velocity: v)
    }

    /// Settle the drawer open or shut with a critically damped spring that leaves at the
    /// finger's release velocity. Reduce Motion: a short ease instead of the physical spring.
    private func setFX(open: Bool, velocity v: CGFloat = 0) {
        let target: CGFloat = open ? fxPanelHeight : 0
        let distance = target - fxOffset
        let relative = abs(distance) > 1 ? Double(v / distance) : 0
        if open != fxOpen { Haptics.selection() }
        if open { fxNudgeSeen = true }   // found it — no need to hint any more
        fxOpen = open
        withAnimation(reduceMotion ? .easeInOut(duration: 0.18)
                                   : .interpolatingSpring(duration: 0.42, bounce: 0, initialVelocity: relative)) {
            fxOffset = target
        }
    }

    /// Once per install, the first time Now Playing opens: the corner icon glints (a pop and a
    /// ring) and a "Pull Down for Effects" chip on the cover's bottom edge slides down twice.
    /// Skipped under Reduce Motion (the spelled-out hint still shows), in landscape, while the First
    /// Listen intro is up, and once the user has opened the drawer.
    /// Test hook: YOIN_FX_NUDGE=1 replays it; =hold freezes it mid-glint (screenshots).
    private func playFXNudge() async {
        let hook = ProcessInfo.processInfo.environment["YOIN_FX_NUDGE"]
        if hook != nil { fxNudgeSeen = false }
        hintSpelledOut = !fxNudgeSeen
        guard !fxNudgeSeen, !reduceMotion, !(isSession && !introSeen) else { return }
        let landscape = (UIApplication.shared.connectedScenes.first as? UIWindowScene)?
            .effectiveGeometry.interfaceOrientation.isLandscape ?? false
        guard !landscape else { return }
        try? await Task.sleep(for: .milliseconds(900))   // let the screen settle first
        guard !Task.isCancelled, !fxOpen, fxBase == nil, heroPage == 1 else { return }
        if hook == "hold" { glintHold = true; return }
        glintTrigger += 1
        fxNudgeSeen = true
    }

    /// Progressive resistance past `0` and `max` (c = 0.55, dimension = the panel's travel).
    private func rubberBand(_ x: CGFloat, max m: CGFloat) -> CGFloat {
        func rubber(_ over: CGFloat) -> CGFloat { (1 - 1 / (over * 0.55 / m + 1)) * m }
        if x < 0 { return -rubber(-x) }
        if x > m { return m + rubber(x - m) }
        return x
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
            Image(systemName: system).font(.system(size: 22)).foregroundStyle(tint)
                .scaleEffect(holding ? 0.84 : 1)
        }
        .frame(width: 56, height: 56)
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
/// A pan that only starts when the drag is more vertical than horizontal, for a view inside a
/// paging TabView: the pager waits for it to fail, so left/right swipes still turn pages while a
/// downward pull belongs to the view. Reports the vertical translation and release velocity.
private struct VerticalPan: UIGestureRecognizerRepresentable {
    var onChange: (CGFloat) -> Void
    var onEnd: (_ translation: CGFloat, _ velocity: CGFloat) -> Void

    func makeCoordinator(converter: CoordinateSpaceConverter) -> Coordinator { Coordinator() }

    func makeUIGestureRecognizer(context: Context) -> UIPanGestureRecognizer {
        let g = UIPanGestureRecognizer()
        g.delegate = context.coordinator
        g.maximumNumberOfTouches = 1
        return g
    }

    func handleUIGestureRecognizerAction(_ g: UIPanGestureRecognizer, context: Context) {
        switch g.state {
        case .changed:
            onChange(g.translation(in: nil).y)
        case .ended, .cancelled, .failed:
            onEnd(g.translation(in: nil).y, g.state == .ended ? g.velocity(in: nil).y : 0)
        default:
            break
        }
    }

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        func gestureRecognizerShouldBegin(_ g: UIGestureRecognizer) -> Bool {
            guard let pan = g as? UIPanGestureRecognizer else { return true }
            let v = pan.velocity(in: nil)
            return abs(v.y) > abs(v.x)
        }
        /// The pager's (and any enclosing scroll view's) pan waits for this one to fail.
        func gestureRecognizer(_ g: UIGestureRecognizer,
                               shouldBeRequiredToFailBy other: UIGestureRecognizer) -> Bool {
            other.view is UIScrollView && other is UIPanGestureRecognizer
        }
    }
}

/// One frame of the effects icon's arrival glint.
private struct GlintFrame {
    var scale: CGFloat = 1
    var ring: CGFloat = 0.6
    var ringOpacity: CGFloat = 0
    /// A representative mid-glint frame, for the screenshot hook.
    static let held = GlintFrame(scale: 1.2, ring: 1.3, ringOpacity: 0.5)
}

/// One frame of the on-cover "Pull Down for Effects" cue.
private struct CueFrame {
    var opacity: CGFloat = 0
    var drop: CGFloat = 0
    static let held = CueFrame(opacity: 1, drop: 6)
}
#endif
