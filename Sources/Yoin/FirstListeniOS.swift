#if os(iOS)
import SwiftUI
import UIKit
import Combine

/// Now Playing — the First Listen screen, the Mac redesign's only Now Playing, adapted for iPhone.
/// Big flat cover (lyrics can take its place), the song, the album as a tappable ruler, a scrubber,
/// ±10 s and track transport, and a row of quick actions with a "…" menu (Share Now Playing lives
/// there).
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

    @State private var appeared = false
    @State private var elapsed = 0                 // session seconds spent actually listening
    @State private var infoShown = false           // Artist / Album / Credits sheet
    @State private var lyricsShown = false        // lyrics stand in for the cover
    @State private var lyrics: SyncedLyrics?
    @State private var lyricsLoading = false
    @State private var lyricsKey = ""
    @State private var finished = false
    @State private var dragOffset: CGFloat = 0
    @State private var activeSkip: SkipDir?        // which skip button is being held
    @State private var skipProgress: CGFloat = 0   // 0→1 hold progress, driven by the button
    @State private var showIntro = false           // one-time "hold to skip" intro sheet
    // Sheets opened from the "…" menu — presented here, since a root-level sheet would open
    // UNDER this full-screen cover.
    @State private var fxShown = false
    @State private var queueShown = false
    @State private var addChooser: AppState.AddToChooser?
    @AppStorage("cabin.firstListenIntroSeen") private var introSeen = false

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
    private var currentLiked: Bool { current.map { state.isLiked($0) } ?? false }
    private var lovedTracks: [Track] { player.queue.filter { state.isLiked($0) } }
    private var isPreview: Bool { current?.isPreview ?? false }
    private var buyURL: URL? { current?.previewSourceURL.flatMap { URL(string: $0) } }

    private func clock(_ s: Int) -> String { String(format: "%d:%02d", s / 60, s % 60) }
    private func mmss(_ s: Double) -> String {
        guard s.isFinite else { return "0:00" }
        let t = max(0, Int(s)); return String(format: "%d:%02d", t / 60, t % 60)
    }

    var body: some View {
        ZStack {
            backdrop
            // Full-bleed reader so landscape is detected on the real screen and the insets are known;
            // every layout pads itself inside them.
            GeometryReader { geo in
                Group {
                    if geo.size.width > geo.size.height {
                        landscapeLayout(geo)
                    } else {
                        portraitLayout(geo)
                    }
                }
                .frame(width: geo.size.width, height: geo.size.height)
            }
            .ignoresSafeArea()
            .offset(y: dragOffset)

            if finished { endCard.transition(.opacity) }
            if showIntro { introCard.transition(.opacity).zIndex(2).accessibilityAddTraits(.isModal) }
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
            await loadLyrics()
            withAnimation(reduceMotion ? nil : .spring(response: 0.6, dampingFraction: 0.78).delay(0.1)) { appeared = true }
            if ProcessInfo.processInfo.environment["YOIN_RESET_INTRO"] != nil { introSeen = false }
            // Test hook: YOIN_FL_PANEL=lyrics | info opens that panel.
            switch ProcessInfo.processInfo.environment["YOIN_FL_PANEL"] {
            case "lyrics": lyricsShown = true
            case "info": infoShown = true
            default: break
            }
            // Test hook: force the interface orientation (no simulators on this Mac).
            // YOIN_ORIENT=landscape | portrait
            if let o = ProcessInfo.processInfo.environment["YOIN_ORIENT"] {
                (UIApplication.shared.connectedScenes.first as? UIWindowScene)?
                    .requestGeometryUpdate(.iOS(interfaceOrientations: o == "portrait" ? .portrait : .landscapeRight))
            }
            if isSession && !introSeen {
                try? await Task.sleep(nanoseconds: 500_000_000)   // let the screen settle first
                withAnimation(.easeOut(duration: 0.25)) { showIntro = true }
            }
        }
        .onReceive(ticker) { _ in if isSession && player.isPlaying && !finished { elapsed += 1 } }
        .onChange(of: player.current?.id) { _, _ in Task { await loadLyrics() } }
        .onChange(of: player.currentTime) { _, t in detectFinish(at: t) }
        .previewWallHost(state, active: true)   // this is the top screen while it's up
        .sheet(isPresented: $infoShown) {
            NowPlayingInfoPanel(album: album, title: title, artist: artist, tabsAtBottom: true)
                .environmentObject(state).environmentObject(player).environmentObject(player.clock)
                .environment(\.palette, p)
                .padding(.horizontal, Space.s5)
                .padding(.top, Space.s5)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
                .presentationBackground(.ultraThinMaterial)
                .presentationCornerRadius(28)
        }
        .sheet(isPresented: $fxShown) {
            EffectsSheet()
                .environment(\.palette, p)
                .presentationDetents([.medium, .large])
                .presentationBackground(.ultraThinMaterial)
                .presentationDragIndicator(.visible)
        }
        .sheet(isPresented: $queueShown) { QueueView().environment(\.palette, p) }
        .sheet(item: $addChooser) { chooser in AddToChooserSheet(chooser: chooser).environment(\.palette, p) }
    }

    // MARK: Layouts

    /// Phone upright (and iPad / narrow split view): cover on top, then the song, ruler, scrubber,
    /// transport and actions. Everything sizes off the real container, never the screen, and the
    /// column is capped so an iPad doesn't stretch the controls edge to edge.
    private func portraitLayout(_ geo: GeometryProxy) -> some View {
        let inset = geo.safeAreaInsets
        let regular = geo.size.width >= 600
        let column = min(geo.size.width - Space.s5 * 2, regular ? 480 : 440)
        // The controls below the cover take ~380 pt; the cover gets what's left (capped).
        let room = geo.size.height - inset.top - inset.bottom - 390
        let side = max(180, min(column, regular ? 480 : 380, room))
        return VStack(spacing: 0) {
            // The whole upper block (handle + cover + song + ruler) is the drag-to-dismiss target —
            // a big, natural grab area like pulling the artwork down in Now Playing. The controls
            // below stay gesture-free so the skip buttons and scrubber keep working.
            VStack(spacing: 0) {
                grabber.frame(maxWidth: .infinity).padding(.vertical, Space.s2)
                coverOrLyrics(side: side).padding(.top, Space.s3)
                info(compact: false).frame(width: column).padding(.top, Space.s5)
                if tracks.count > 1 { ruler.frame(width: column).padding(.top, Space.s3) }
            }
            .contentShape(Rectangle())
            // While lyrics are up, their scroll owns vertical drags; pull the grabber to dismiss.
            .gesture(dismissDrag, including: lyricsShown ? .subviews : .all)

            scrubber.frame(width: column).padding(.top, Space.s4)
            Spacer(minLength: Space.s3)
            transport(width: column, big: true)
            Spacer(minLength: Space.s3).frame(maxHeight: Space.s5)
            secondaryBar
            Spacer(minLength: 0).frame(maxHeight: Space.s4)
        }
        .padding(.top, inset.top)
        .padding(.bottom, max(inset.bottom, Space.s4))
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    /// Phone on its side (and iPad landscape): the cover fills the left, sized to the height, with
    /// the song, ruler, scrubber and transport in a column on the right.
    private func landscapeLayout(_ geo: GeometryProxy) -> some View {
        let inset = geo.safeAreaInsets
        let w = geo.size.width - inset.leading - inset.trailing
        let h = geo.size.height - inset.top - inset.bottom
        let side = max(140, min(h - Space.s5 * 2, w * 0.42, 520))
        let column = max(240, min(w - side - Space.s7 - Space.s5 * 2, 460))
        return HStack(spacing: Space.s7) {
            coverOrLyrics(side: side)
                .contentShape(Rectangle())
                .gesture(dismissDrag, including: lyricsShown ? .subviews : .all)
            VStack(spacing: 0) {
                VStack(spacing: 0) {
                    info(compact: true)
                    if tracks.count > 1 { ruler.padding(.top, Space.s2) }
                }
                .contentShape(Rectangle())
                .gesture(dismissDrag)
                scrubber.padding(.top, Space.s3)
                Spacer(minLength: Space.s2).frame(maxHeight: Space.s5)
                transport(width: column, big: h > 420)
                Spacer(minLength: Space.s2).frame(maxHeight: Space.s5)
                secondaryBar
            }
            .frame(width: column)
        }
        .padding(Space.s5)
        .padding(.top, inset.top).padding(.bottom, inset.bottom)
        .padding(.leading, inset.leading).padding(.trailing, inset.trailing)
    }

    // MARK: Pieces

    /// The one ambient background every screen shares, following the playing album.
    private var backdrop: some View {
        CabinBackground(album: fixedAlbum)
    }

    private var grabber: some View {
        Capsule().fill(p.text.opacity(0.3)).frame(width: 40, height: 5)
            // The only way out was a swipe — expose the grabber as a close button for VoiceOver,
            // Switch Control and Voice Control.
            .accessibilityElement()
            .accessibilityLabel("Close Now Playing")
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { dismiss() }
    }

    /// Swipe the top of the screen down to dismiss (fullScreenCover has no built-in interactive
    /// dismiss), with the whole screen tracking the drag.
    private var dismissDrag: some Gesture {
        // Read the drag in GLOBAL space: the content is `.offset` by dragOffset, so a local-space
        // translation would fight its own movement and jitter. Global space tracks the finger 1:1.
        DragGesture(minimumDistance: 1, coordinateSpace: .global)
            .onChanged { v in dragOffset = max(0, v.translation.height) }
            .onEnded { v in
                // Dismiss on a modest pull OR a downward fling (predicted end), like a native sheet.
                if v.translation.height > 80 || v.predictedEndTranslation.height > 240 { dismiss() }
                else { withAnimation(.spring(response: 0.35, dampingFraction: 0.85)) { dragOffset = 0 } }
            }
    }

    /// Flat square cover (non-square imported art is cropped square, never letterboxed).
    private func cover(side: CGFloat) -> some View {
        Color.clear
            .frame(width: side, height: side)
            .overlay { coverArt }
            .clipShape(RoundedRectangle(cornerRadius: Radius.sm, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: Radius.sm, style: .continuous)
                .strokeBorder(.white.opacity(0.08), lineWidth: 1))
            .shadow(color: .black.opacity(0.35), radius: 28, y: 14)
            .scaleEffect(appeared ? 1 : 0.94)
            .opacity(appeared ? 1 : 0)
            .accessibilityHidden(true)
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

    /// The song, then "artist — album" (tap for the artist). A First Listen adds its kicker.
    private func info(compact: Bool) -> some View {
        VStack(spacing: compact ? 3 : 5) {
            if isSession && !tracks.isEmpty {
                HStack(spacing: 4) {
                    Image(systemName: "sparkles").font(.system(size: 10, weight: .bold))
                    Text("FIRST LISTEN · TRACK \(runIndex + 1) OF \(tracks.count)")
                        .font(.system(size: 11, weight: .bold)).kerning(1)
                }
                .foregroundStyle(p.accent).lineLimit(1)
                .padding(.bottom, 2)
            }
            HStack(spacing: Space.s2) {
                Text(title).font(.system(size: compact ? 20 : 23, weight: .bold)).kerning(-0.4)
                    .foregroundStyle(AlbumTheme.titleStyle(for: album) ?? AnyShapeStyle(p.text))
                    .multilineTextAlignment(.center).lineLimit(compact ? 1 : 2).truncationMode(.tail)
                if isPreview { previewPill }
            }
            Button { openArtist() } label: {
                Text(albumMatchesTrack ? "\(artist) — \(album.title)" : artist)
                    .font(.system(size: 15)).foregroundStyle(p.muted)
                    .lineLimit(1).truncationMode(.tail)
            }
            .buttonStyle(.soft(hover: 1.0, press: Press.surface, brighten: 0))
            .accessibilityHint("Opens the artist")
        }
        .frame(maxWidth: .infinity)
    }

    /// Small badge marking the current track as a not-owned sample.
    private var previewPill: some View {
        Text("PREVIEW").font(.system(size: 10, weight: .bold)).kerning(0.5)
            .foregroundStyle(p.muted)
            .padding(.horizontal, 7).padding(.vertical, 3)
            .background(Capsule().fill(p.glassFill))
            .overlay(Capsule().strokeBorder(p.edgeSoft, lineWidth: 1))
    }

    /// The album as a row of segments — filled for played songs, the current one filling live.
    /// Tap one to play it.
    private var ruler: some View {
        let offset = run?.offset ?? 0
        return HStack(spacing: 3) {
            ForEach(tracks.indices, id: \.self) { i in
                let fill: Double = i < runIndex ? 1 : (i == runIndex ? player.progress : 0)
                Capsule().fill(p.text.opacity(0.15))
                    .overlay(alignment: .leading) {
                        GeometryReader { g in
                            Capsule().fill(i == runIndex ? p.accent : p.text.opacity(0.6))
                                .frame(width: g.size.width * fill)
                        }
                    }
                    .frame(height: 5)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 8)
                    .contentShape(Rectangle())
                    .onTapGesture { if i != runIndex { player.jump(to: offset + i) } }
                    .accessibilityElement()
                    .accessibilityLabel("Song \(i + 1), \(tracks[i].title)\(i == runIndex ? ", playing" : "")")
                    .accessibilityAddTraits(.isButton)
                    .accessibilityAction { if i != runIndex { player.jump(to: offset + i) } }
            }
        }
        .animation(.linear(duration: 0.25), value: player.progress)
    }

    /// Scrubber with elapsed / remaining time, like Music.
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
                Text(mmss(player.currentTime))
                Spacer()
                Text("-" + mmss(max(0, player.duration - player.currentTime)))
            }
            .font(.system(size: 11, design: .monospaced)).foregroundStyle(p.muted)
            .accessibilityHidden(true)
        }
    }

    /// −10 s · previous · play · next · +10 s. In a First Listen the track skips need a hold.
    private func transport(width: CGFloat, big: Bool) -> some View {
        HStack(spacing: 0) {
            jumpButton(-10)
            Spacer(minLength: Space.s2)
            if isSession {
                HoldToSkipButton(system: "backward.fill", tint: p.text, direction: .prev,
                                 activeDir: $activeSkip, progress: $skipProgress) { player.prev() }
            } else {
                trackButton("backward.fill", label: "Previous track", enabled: current != nil) { player.prev() }
            }
            Spacer(minLength: Space.s2)
            playButton(big ? 72 : 60)
            Spacer(minLength: Space.s2)
            if isSession {
                HoldToSkipButton(system: "forward.fill", tint: p.text, direction: .next,
                                 activeDir: $activeSkip, progress: $skipProgress) { player.next() }
            } else {
                trackButton("forward.fill", label: "Next track", enabled: player.hasNext) { player.next() }
            }
            Spacer(minLength: Space.s2)
            jumpButton(10)
        }
        .frame(width: min(width, 380))
        // The hold feedback floats above the row so a fingertip on a skip button can't hide it.
        .overlay(alignment: .top) {
            if isSession { skipIndicator.offset(y: -58).allowsHitTesting(false) }
        }
    }

    @ViewBuilder private func playButton(_ size: CGFloat) -> some View {
        Button { playOrToggle() } label: {
            ZStack {
                Circle().fill(p.text)
                if player.isLoading {
                    ProgressView().controlSize(.regular).tint(p.accentInk)
                } else {
                    Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                        .font(.system(size: size * 0.36, weight: .bold)).foregroundStyle(p.accentInk)
                        .contentTransition(.symbolEffect(.replace))
                }
            }
            .frame(width: size, height: size)
        }
        .buttonStyle(.soft)
        .accessibilityLabel(player.isLoading ? "Loading" : (player.isPlaying ? "Pause" : "Play"))
    }

    private func trackButton(_ system: String, label: String, enabled: Bool,
                             _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: system).font(.system(size: 22))
                .foregroundStyle(enabled ? p.text : p.muted2)
                .frame(width: 56, height: 56).contentShape(Circle())
        }
        .buttonStyle(.soft).disabled(!enabled)
        .accessibilityLabel(label)
    }

    /// Skip back / ahead 10 seconds within the song.
    private func jumpButton(_ seconds: Double) -> some View {
        Button { player.skip(by: seconds) } label: {
            Image(systemName: seconds < 0 ? "gobackward.10" : "goforward.10")
                .font(.system(size: 19, weight: .medium))
                .foregroundStyle(current == nil ? p.muted2 : p.muted)
                .frame(width: 44, height: 44).contentShape(Circle())
        }
        .buttonStyle(.soft).disabled(current == nil)
        .accessibilityLabel(seconds < 0 ? "Back 10 seconds" : "Ahead 10 seconds")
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

    /// Like (or Buy, for a preview) · lyrics · about · AirPlay · more.
    private var secondaryBar: some View {
        HStack(spacing: Space.s4) {
            if isPreview {
                if let url = buyURL {
                    roundButton("bag.fill", tint: p.text) { openURL(url) }
                        .accessibilityLabel("Buy on Bandcamp")
                }
            } else {
                roundButton(currentLiked ? "heart.fill" : "heart", tint: currentLiked ? .pink : p.text) {
                    if let t = current { state.toggleLikedSong(t) }   // haptic fires there, on like only
                }
                .disabled(current == nil)
            }
            roundButton(lyricsShown ? "quote.bubble.fill" : "quote.bubble", tint: p.text) {
                withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.3)) { lyricsShown.toggle() }
            }
            .accessibilityLabel(lyricsShown ? "Show cover" : "Show lyrics")
            roundButton("info.circle", tint: p.text) { infoShown = true }
                .accessibilityLabel("About this album")
            AirPlayRoutePicker(tint: UIColor(p.text))
                .frame(width: 24, height: 24)
                .frame(width: 46, height: 46)
                .background(Circle().fill(p.glassFill))
                .accessibilityLabel("AirPlay and output device")
            Menu { moreMenu } label: {
                Image(systemName: "ellipsis").font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(p.text).frame(width: 46, height: 46)
                    .background(Circle().fill(p.glassFill))
                    .contentShape(Circle())
            }
            .menuIndicator(.hidden)
            .accessibilityLabel("More actions")
        }
    }

    /// The "…" menu: the song's and album's actions, Up Next and Effects, and Share Now Playing.
    @ViewBuilder private var moreMenu: some View {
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
        }
        Divider()
        Button { queueShown = true } label: { Label("Up Next", systemImage: "list.bullet") }
        Button { fxShown = true } label: { Label("Effects…", systemImage: "slider.horizontal.3") }
        if let track = current {
            Divider()
            Button { state.shareNowPlaying(track, album: album) } label: {
                Label("Share Now Playing", systemImage: "square.and.arrow.up")
            }
        }
    }

    private func roundButton(_ system: String, tint: Color, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: system).font(.system(size: 17, weight: .semibold))
                .foregroundStyle(tint).frame(width: 46, height: 46)
                .background(Circle().fill(p.glassFill))
                .contentTransition(.symbolEffect(.replace))
        }.buttonStyle(.soft)
        .symbolButtonAccessibility(system)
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

    /// One-time floating card the first time a First Listen opens — explains hold-to-skip so the
    /// player itself can stay clean (no persistent hint). A card inset from every edge with a
    /// uniform corner radius (not a full-width sheet).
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

    // MARK: Lyrics

    /// The cover, or — with the lyrics button on — the synced lyrics in the same square.
    private func coverOrLyrics(side: CGFloat) -> some View {
        ZStack {
            if lyricsShown {
                lyricsInline.transition(.opacity)
            } else {
                cover(side: side).transition(.opacity)
            }
        }
        .frame(width: side, height: side)
    }

    @ViewBuilder private var lyricsInline: some View {
        if let lyrics {
            LyricsPanel(lyrics: lyrics, onSeek: { t in
                if player.duration > 0 { player.seek(fraction: t / player.duration) }
            }, fontSize: 24)
            .environmentObject(player).environmentObject(player.clock).environment(\.palette, p)
        } else if lyricsLoading {
            OrbLoadingRow(text: "Finding lyrics…", size: 56).frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            VStack(spacing: Space.s3) {
                Image(systemName: "music.mic").font(.system(size: 34)).foregroundStyle(p.muted2)
                Text("No synced lyrics for this track")
                    .font(.system(size: 15, weight: .medium)).foregroundStyle(p.muted)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func loadLyrics() async {
        guard let t = current else { return }
        let key = LyricsStore.key(artist: t.artist, title: t.title)
        guard key != lyricsKey else { return }
        lyricsKey = key
        lyrics = nil
        lyricsLoading = true
        lyrics = await LyricsService.synced(artist: t.artist, title: t.title,
                                            album: album.title, durationSec: player.duration)
        lyricsLoading = false
    }

    // MARK: End of the record

    /// Only a First Listen session ends on a closing card; plain Now Playing just plays on.
    private func detectFinish(at t: Double) {
        guard isSession, !finished, !tracks.isEmpty, runIndex == tracks.count - 1, !player.hasNext,
              player.duration > 0, t >= player.duration - 0.75 else { return }
        withAnimation(.easeInOut(duration: 0.4)) { finished = true }
        state.firstListenDone = true   // the mini player now invites thanking the artist
    }

    private var endCard: some View {
        ZStack {
            backdrop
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
#endif
