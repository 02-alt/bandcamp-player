#if os(iOS)
import SwiftUI
import UIKit
import Combine

/// A focused "listen start to finish" screen for a whole album — the mobile take on the macOS
/// First Listen. Big cover, a tappable track ruler, clean transport, and a
/// commit-to-it feel: skipping needs a long-press. Credits / album+artist info / synced lyrics are
/// a tap away, you can heart tracks as you go, and when the record ends a closing card sums it up.
/// Opens on `state.firstListenAlbum`; plays the album from the top on appear.
struct FirstListenView: View {
    /// Shows the playhead — re-renders on position ticks (nothing else in the tree does).
    @EnvironmentObject private var clock: PlaybackClock
    let album: Album
    @EnvironmentObject var state: AppState
    @EnvironmentObject var player: PlayerEngine
    @Environment(\.palette) private var p
    @Environment(\.dismiss) private var dismiss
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
    @AppStorage("cabin.firstListenIntroSeen") private var introSeen = false

    private let ticker = Timer.publish(every: 1, on: .main, in: .common).autoconnect()

    /// Real top safe-area inset (status bar / Dynamic Island). The backdrop bleeds under it, but the
    /// grabber + header must sit below it.
    private var topInset: CGFloat {
        UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }.flatMap(\.windows)
            .first { $0.isKeyWindow }?.safeAreaInsets.top ?? 59
    }

    private var tracks: [Track] { player.queue }
    private var current: Track? { player.current }
    private var currentTitle: String { player.current?.title ?? album.title }
    private var currentLiked: Bool { current.map { state.isLiked($0) } ?? false }
    private var lovedTracks: [Track] { tracks.filter { state.isLiked($0) } }

    private func clock(_ s: Int) -> String { String(format: "%d:%02d", s / 60, s % 60) }
    private func mmss(_ s: Double) -> String { let t = max(0, Int(s)); return String(format: "%d:%02d", t / 60, t % 60) }

    var body: some View {
        ZStack {
            backdrop
            GeometryReader { geo in
                if geo.size.width > geo.size.height {
                    landscapeLayout(geo.size)
                } else {
                    portraitLayout
                }
            }
            .offset(y: dragOffset)

            if finished { endCard.transition(.opacity) }
            if showIntro { introCard.transition(.opacity).zIndex(2).accessibilityAddTraits(.isModal) }
        }
        // VoiceOver "scrub" (two-finger Z) closes it, like any modal.
        .accessibilityAction(.escape) { dismiss() }
        .task {
            if state.firstListenSession?.id != album.id { state.firstListenSession = album }
            if state.nowPlayingAlbumID != album.id || player.queue.isEmpty {
                state.nowPlayingAlbumID = album.id
                state.play(album, on: player)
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
            if !introSeen {
                try? await Task.sleep(nanoseconds: 500_000_000)   // let the screen settle first
                withAnimation(.easeOut(duration: 0.25)) { showIntro = true }
            }
        }
        .onReceive(ticker) { _ in if player.isPlaying && !finished { elapsed += 1 } }
        .onChange(of: player.index) { _, _ in Task { await loadLyrics() } }
        .onChange(of: player.currentTime) { _, t in detectFinish(at: t) }
        .sheet(isPresented: $infoShown) {
            NowPlayingInfoPanel(album: album, title: currentTitle, artist: album.artist, tabsAtBottom: true)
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
    }

    /// Phone upright: cover on top, then title, ruler and transport stacked below.
    private var portraitLayout: some View {
        VStack(spacing: 0) {
            // The whole upper block (handle + cover + title + ruler) is the drag-to-dismiss
            // target — a big, natural grab area like pulling the artwork down in Now Playing.
            // The controls below stay gesture-free so the skip buttons keep working.
            VStack(spacing: 0) {
                grabber.frame(maxWidth: .infinity).padding(.vertical, Space.s2)
                    .contentShape(Rectangle()).gesture(dismissDrag)
                coverOrLyrics(side: min(UIScreen.main.bounds.width * 0.80, 380)).padding(.top, Space.s5)
                info(maxWidth: UIScreen.main.bounds.width - Space.s5 * 2, compact: false).padding(.top, Space.s6)
                ruler(maxWidth: UIScreen.main.bounds.width - Space.s6 * 2).padding(.top, Space.s4)
            }
            .contentShape(Rectangle())
            // While lyrics are up, their scroll owns vertical drags; pull the grabber to dismiss.
            .gesture(dismissDrag, including: lyricsShown ? .subviews : .all)

            Spacer(minLength: Space.s6)
            transport
            secondaryBar.padding(.top, Space.s6)
            Spacer(minLength: 0).frame(maxHeight: Space.s5)
        }
        .padding(.horizontal, Space.s5)
        .padding(.top, topInset - Space.s6)
        .padding(.bottom, Space.s5)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    /// Phone on its side: the cover fills the left, sized to the height, with title, ruler and
    /// transport in a column on the right — so nothing is cropped off the top.
    private func landscapeLayout(_ size: CGSize) -> some View {
        let side = min(size.height - Space.s5 * 2, size.width * 0.42)
        let column = min(size.width - side - Space.s7 - Space.s5 * 2, 460)
        return HStack(spacing: Space.s7) {
            coverOrLyrics(side: side)
                .contentShape(Rectangle())
                .gesture(dismissDrag, including: lyricsShown ? .subviews : .all)
            VStack(spacing: 0) {
                VStack(spacing: 0) {
                    info(maxWidth: column, compact: true)
                    ruler(maxWidth: column).padding(.top, Space.s2)
                }
                .contentShape(Rectangle())
                .gesture(dismissDrag)
                Spacer(minLength: Space.s4).frame(maxHeight: Space.s6)
                transport
                secondaryBar.padding(.top, Space.s4)
            }
            .frame(width: column)
        }
        .padding(Space.s5)
        .frame(width: size.width, height: size.height)
    }

    // MARK: Pieces

    private var backdrop: some View {
        ZStack {
            p.page
            // The square cover rides in an overlay on a Color.clear so its scaledToFill size never
            // feeds layout — otherwise it reports 852×852 and stretches the whole screen square
            // (content cropped off the top, and landscape never detected).
            Color.clear
                .overlay { AlbumArt(album: album, corner: 0).scaledToFill().blur(radius: 90).opacity(0.45) }
                .overlay(p.page.opacity(0.72))
        }
        .clipped().ignoresSafeArea()
    }

    private var grabber: some View {
        Capsule().fill(Color.white.opacity(0.32)).frame(width: 40, height: 5)
            // The only way out was a swipe — expose the grabber as a close button for VoiceOver,
            // Switch Control and Voice Control.
            .accessibilityElement()
            .accessibilityLabel("Close First Listen")
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { dismiss() }
    }

    /// Swipe the top of the sheet down to dismiss (fullScreenCover has no built-in interactive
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

    private func cover(side: CGFloat) -> some View {
        AlbumArt(album: album, corner: 22)
            .frame(width: side, height: side)
            .shadow(color: .black.opacity(0.55), radius: 34, y: 20)
            .scaleEffect(appeared ? 1 : 0.9)
            .opacity(appeared ? 1 : 0)
    }

    private func info(maxWidth: CGFloat, compact: Bool) -> some View {
        VStack(spacing: compact ? 4 : Space.s2) {
            Text(album.title).font(.system(size: compact ? 21 : 24, weight: .bold)).kerning(-0.4)
                .multilineTextAlignment(.center).lineLimit(compact ? 1 : 2).truncationMode(.tail)
                .foregroundStyle(p.text)
            Text(album.artist).font(.system(size: 15, weight: .medium)).foregroundStyle(p.muted)
                .lineLimit(1).truncationMode(.tail)
            if !tracks.isEmpty {
                HStack(spacing: 8) {
                    if tracks.count > 1 {
                        Text("Track \(player.index + 1) of \(tracks.count)")
                        Text("·")
                    }
                    Text("\(mmss(player.currentTime)) / \(mmss(player.duration))").monospacedDigit()
                }
                .font(.system(size: 13)).foregroundStyle(p.muted2).lineLimit(1)
                .padding(.top, 2)
                Text(currentTitle).font(.system(size: 13, weight: .medium))
                    .foregroundStyle(p.muted).lineLimit(1).truncationMode(.tail)
            }
        }
        // Bound to the content width so long titles wrap to two lines (then ellipsize) instead of
        // bleeding off the screen edges.
        .frame(maxWidth: maxWidth)
        .padding(.bottom, compact ? Space.s2 : Space.s4)
    }

    /// The album as a row of segments — filled for played tracks, the current one filling live.
    private func ruler(maxWidth: CGFloat) -> some View {
        HStack(spacing: 3) {
            ForEach(tracks.indices, id: \.self) { i in
                let fill: Double = i < player.index ? 1 : (i == player.index ? player.progress : 0)
                Capsule().fill(p.text.opacity(0.15))
                    .overlay(alignment: .leading) {
                        GeometryReader { g in
                            Capsule().fill(i == player.index ? p.accent : p.text.opacity(0.6))
                                .frame(width: g.size.width * fill)
                        }
                    }
                    .frame(height: 5)
                    .contentShape(Rectangle())
                    .onTapGesture { player.jump(to: i) }
            }
        }
        .animation(.linear(duration: 0.25), value: player.progress)
        // Hard-cap so the flexible ruler can never bleed past the screen edges.
        .frame(maxWidth: maxWidth)
    }

    private var transport: some View {
        HStack(spacing: Space.s7) {
            HoldToSkipButton(system: "backward.fill", tint: p.text, direction: .prev,
                             activeDir: $activeSkip, progress: $skipProgress) { player.prev() }
            Button { player.toggle() } label: {
                Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                    .font(.system(size: 26, weight: .bold)).foregroundStyle(p.accentInk)
                    .contentTransition(.symbolEffect(.replace))
                    .frame(width: 74, height: 74).background(Circle().fill(p.text))
            }.buttonStyle(.soft)
            HoldToSkipButton(system: "forward.fill", tint: p.text, direction: .next,
                             activeDir: $activeSkip, progress: $skipProgress) { player.next() }
        }
        // The hold feedback floats above the row so a fingertip on a skip button can't hide it.
        .overlay(alignment: .top) {
            skipIndicator.offset(y: -58).allowsHitTesting(false)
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

    private var secondaryBar: some View {
        HStack(spacing: Space.s5) {
            roundButton(currentLiked ? "heart.fill" : "heart", tint: currentLiked ? .pink : p.text) {
                if let t = current {
                    state.toggleLikedSong(t)   // haptic fires there, on like only
                }
            }
            roundButton(lyricsShown ? "quote.bubble.fill" : "quote.bubble", tint: p.text) {
                withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.3)) { lyricsShown.toggle() }
            }
            .accessibilityLabel(lyricsShown ? "Show cover" : "Show lyrics")
            roundButton("info.circle", tint: p.text) { infoShown = true }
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

    private func detectFinish(at t: Double) {
        guard !finished, !tracks.isEmpty, player.index == tracks.count - 1,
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
