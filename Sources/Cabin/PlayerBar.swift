import SwiftUI
import AppKit
import AVKit
import CabinCore

/// AirPlay / audio-output picker, wrapping AppKit's `AVRoutePickerView`. It routes the system's
/// AVPlayer audio (the normal streaming/local path) to AirPlay devices. Note: DJ varispeed mode
/// uses a separate AVAudioEngine that renders to the default device and won't follow this route.
struct AirPlayButton: NSViewRepresentable {
    var color: NSColor
    var activeColor: NSColor

    func makeNSView(context: Context) -> AVRoutePickerView {
        let v = AVRoutePickerView()
        v.isRoutePickerButtonBordered = false
        v.setRoutePickerButtonColor(color, for: .normal)
        v.setRoutePickerButtonColor(activeColor, for: .activeHighlighted)
        return v
    }

    func updateNSView(_ v: AVRoutePickerView, context: Context) {
        v.setRoutePickerButtonColor(color, for: .normal)
        v.setRoutePickerButtonColor(activeColor, for: .activeHighlighted)
    }
}

/// Liquid Glass background for the docked player bar (macOS 26+), so scrolling content lenses
/// through it; a translucent material on earlier systems.
private struct GlassBarBackground: ViewModifier {
    @Environment(\.palette) private var p
    func body(content: Content) -> some View {
        if p.scheme == .light {
            content
                // White mode: a white sheet laid over the bottom of the page.
                .background {
                    Rectangle().fill(.white.opacity(0.94)).background(.ultraThinMaterial)
                        .overlay(alignment: .top) { Rectangle().fill(.black.opacity(0.05)).frame(height: 1) }
                        .shadow(color: .black.opacity(0.08), radius: 18, y: -4)
                }
        } else if #available(macOS 26.0, *) {
            content.glassEffect(.regular, in: .rect)
        } else {
            content.background(.ultraThinMaterial)
        }
    }
}

struct PlayerBar: View {
    /// Re-render on live window resizes (this view reads the raw size) — see AppState.window.
    @EnvironmentObject private var windowMetrics: WindowMetrics
    @EnvironmentObject var state: AppState
    @EnvironmentObject var player: PlayerEngine
    @Environment(\.palette) private var p

    // What the bar displays: the playing track, else the now-playing album, else the crate's
    // front album — the shared NowPlayingSubject precedence (previously this bar diverged by
    // reading state.current directly, ignoring nowPlayingAlbum).
    private var np: NowPlayingSubject { state.nowPlaying(player.current) }
    private var album: Album { np.album }
    private var title: String { np.title }
    private var artist: String { np.artist }
    private var coverGradient: LinearGradient { album.cover }
    private var coverImage: NSImage? {
        // Cached: a fresh NSImage(data:) per body re-decoded the full cover on every redraw.
        if let d = player.current?.artworkData { return ArtworkCache.image(data: d) }
        return album.artwork
    }
    private var coverURL: URL? { np.coverURL }

    /// Progressive collapse, driven by the real NSWindow size (a GeometryReader can't be trusted —
    /// the full bar overflows/clips when the window is smaller than its natural minimum):
    ///   • `compact` — a narrow window → just the transport (◀ / play / ▶).
    ///   • `reduced` — a short window → single row (no waveform), so the bar never overflows the
    ///     window's bottom edge. Shrink further and RootView drops the bar entirely.
    private var compact: Bool { state.windowWidth < 520 }
    private var reduced: Bool { state.windowHeight < 440 }

    var body: some View {
        Group {
            if compact { compactBar } else { fullBar }
        }
        // Consistent inset from the Space scale: md (Space.s4) vertical, the window margin horizontal.
        .padding(.vertical, Space.s4).padding(.horizontal, Space.page)
        // The whole bar must swallow clicks so taps on its empty areas don't fall through the
        // translucent material to the tracklist scrolling behind it.
        .contentShape(Rectangle())
        .onTapGesture { }
        // Docked bar in Liquid Glass: the content fills the window and scrolls behind it, lensing
        // through the glass. Falls back to a translucent material pre-macOS 26, where a hairline
        // separates it from the content above (on 26 the safe-area bar's scroll edge does that).
        .modifier(GlassBarBackground())
        .overlay(alignment: .top) {
            if #unavailable(macOS 26.0) { Rectangle().fill(p.edgeSoft).frame(height: 1) }
        }
        // Publish the measured bar height so the album tracklist can clear it when scrolling behind.
        .background(GeometryReader { g in
            Color.clear
                .onAppear { state.playerBarHeight = g.size.height }
                .onChange(of: g.size.height) { _, h in state.playerBarHeight = h }
        })
    }

    /// Narrow window: a compact stack — title/artist, transport, and a volume slider. Spacing follows
    /// the Space scale: a 2xs (2) pair for title/artist, an md (Space.s4) stack between the three
    /// related-but-distinct groups.
    private var compactBar: some View {
        VStack(spacing: Space.s4) {
            Button { openNowPlayingAlbum() } label: {
                VStack(spacing: 2) {
                    Text(title).font(.uiBody.weight(.bold)).lineLimit(1).help(title)
                        .foregroundStyle(p.text)
                    Text(artist).font(.uiSubheadline).foregroundStyle(p.muted).lineLimit(1).help(artist)
                }
                .frame(maxWidth: .infinity)
                .contentShape(Rectangle())
            }
            .buttonStyle(.soft(hover: 1.0, press: Press.large, brighten: 0))
            .appContextMenu {
                player.current.map { nowPlayingTrackMenuItems(for: $0, state: state, player: player, includeEffects: true) } ?? []
            }
            transportControls
            VolumeControl().frame(maxWidth: 220)
        }
        .frame(maxWidth: .infinity)
    }

    /// Previous · Play/Pause · Next — the transport shared by both layouts.
    private var transportControls: some View {
        HStack(spacing: Space.s5) {
            Button { player.prev() } label: {
                Image(systemName: "backward.fill").font(.uiTitle3)
                    .foregroundStyle(player.current == nil ? p.muted2 : p.muted)
                    .hitPadding()
            }.buttonStyle(.soft).disabled(player.current == nil).tip("Previous track")
            Button { playOrToggle() } label: {
                ZStack {
                    if player.isLoading {
                        ButtonSpinner()
                    } else {
                        Image(systemName: player.isPlaying ? "pause.fill" : "play.fill").font(.uiBody)
                            .contentTransition(.symbolEffect(.replace))
                    }
                }
                .frame(width: 24, height: 24)
            }.modifier(GlassButton(prominent: true, shape: .circle)).controlSize(.large)
            .tip(player.isLoading ? "Loading…" : player.isPlaying ? "Pause" : "Play")
            .accessibilityValue(player.isLoading ? "Loading" : "")
            Button { player.next() } label: {
                Image(systemName: "forward.fill").font(.uiTitle3)
                    .foregroundStyle(player.hasNext ? p.muted : p.muted2)
                    .hitPadding()
            }.buttonStyle(.soft).disabled(!player.hasNext).tip("Next track")
        }
    }

    private var fullBar: some View {
        HStack(spacing: Space.s5) {
            // Now playing — click the title/artist to open its album.
            HStack(spacing: Space.s4) {
                Button {
                    withAnimation(.spring(response: 0.42, dampingFraction: 0.86)) { player.expanded = true }
                } label: {
                    Vinyl(cover: coverGradient, artwork: coverImage, artworkURL: coverURL, spinning: player.isPlaying)
                }.buttonStyle(.soft).tip("Open now playing")
                Button { openNowPlayingAlbum() } label: {
                    VStack(alignment: .leading, spacing: 1) {
                        if state.radioActive {
                            HStack(spacing: 3) {
                                Image(systemName: "dot.radiowaves.left.and.right").font(.system(size: 8, weight: .bold))
                                Text("RADIO · \(state.currentRadioLabel ?? "")").font(.uiCaption.weight(.bold)).kerning(0.5).lineLimit(1)
                            }
                            .foregroundStyle(p.accent)
                        }
                        Text(title).font(.uiBody.weight(.bold)).lineLimit(1).help(title)
                        Text(artist).font(.uiCallout).foregroundStyle(p.muted).lineLimit(1).help(artist)
                    }
                    .id(title + artist)                 // new track → fresh views → run the transition
                    .transition(.blurReplace)
                    .contentShape(Rectangle())
                    .animation(.easeInOut(duration: 0.3), value: title + artist)
                }
                .buttonStyle(.soft(hover: 1.0, press: Press.large, brighten: 0))
                .appContextMenu {
                    player.current.map { nowPlayingTrackMenuItems(for: $0, state: state, player: player, includeEffects: true) } ?? []
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            // Center: controls + waveform. A short window drops the waveform to a single row so the
            // bar never spills past the window's bottom edge.
            VStack(spacing: Space.s2) {
                transportControls
                if !reduced { WaveformView() }
            }
            .frame(maxWidth: .infinity)

            // Right
            HStack(spacing: Space.s4) {
                Button { if let t = player.current { state.toggleLikedSong(t) } } label: {
                    let liked = player.current.map { state.isLiked($0) } ?? false
                    Image(systemName: liked ? "heart.fill" : "heart")
                        .font(.system(size: 14))
                        .foregroundStyle(liked ? p.text : p.muted)
                        .contentTransition(.symbolEffect(.replace))
                        .bounceOnLike(liked, item: player.current?.id)
                        .hitPadding()
                }.buttonStyle(.soft).disabled(player.current == nil).tip("Favourite song")
                    .accessibilityValue((player.current.map { state.isLiked($0) } ?? false) ? "On" : "Off")

                VolumeControl()

                Button {
                    withAnimation(.easeInOut(duration: 0.2)) { state.queueOpen.toggle() }
                } label: {
                    Image(systemName: "list.bullet").font(.uiBody)
                        .foregroundStyle(state.queueOpen ? p.text : p.muted)
                        .hitPadding()
                }.buttonStyle(.soft).tip("Up Next")
                    .accessibilityValue(state.queueOpen ? "Shown" : "Hidden")

                AirPlayButton(color: NSColor(p.muted), activeColor: NSColor(p.text))
                    .frame(width: 18, height: 18)
                    .help("AirPlay / output device")
                    .accessibilityLabel("AirPlay and output device")

                Button { MiniPlayerController.shared.toggle() } label: {
                    Image(systemName: "pip").font(.uiBody)
                        .foregroundStyle(p.muted)
                        .hitPadding()
                }.buttonStyle(.soft).tip("Mini player").accessibilityLabel("Toggle mini player")

                Button { NSApp.keyWindow?.toggleFullScreen(nil) } label: {
                    Image(systemName: "arrow.up.left.and.arrow.down.right").font(.uiBody)
                        .foregroundStyle(p.muted)
                        .hitPadding()
                }.buttonStyle(.soft).accessibilityLabel("Toggle full screen").tip("Full screen")
            }
            .frame(maxWidth: .infinity, alignment: .trailing)
        }
    }

    /// Open the album of the track shown in the bar.
    private func openNowPlayingAlbum() {
        withAnimation(.easeInOut(duration: 0.2)) {
            state.openedAlbumID = (state.nowPlayingAlbum ?? state.current).id
        }
    }

    private func playOrToggle() {
        guard player.current == nil else { player.toggle(); return }
        // Nothing loaded yet: play what the bar is showing — the fronted crate album (state.current)
        // — not just the first album in the library. Fall back to the first playable one only if the
        // shown album can't stream.
        if state.current.isPlayable {
            state.play(state.current, on: player)
        } else if let first = state.albums.first(where: { $0.isPlayable }) {
            state.play(first, on: player)
        }
    }
}

/// Spinning record with the album label in the middle. Spins only while playing, freezing at its
/// current angle on pause and resuming seamlessly.
///
/// Only the label turns — the grooves, gradient and spindle hole look identical at any angle — and
/// it turns on a Core Animation layer (`SpinningLabel`). The old 60 fps `TimelineView` rebuilt the
/// disc and laid out the whole window every frame for as long as music played (~20% CPU at idle,
/// and it made window resizing stutter).
private struct Vinyl: View {
    let cover: LinearGradient
    let artwork: NSImage?
    let artworkURL: URL?
    let spinning: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.displayScale) private var displayScale
    /// The label art fetched from `artworkURL` when no decoded `artwork` was handed in.
    @State private var remoteArt: NSImage?

    var body: some View {
        disc
            .overlay {
                SpinningLabel(image: labelImage, spinning: spinning && !reduceMotion)
                    .frame(width: 26, height: 26)
            }
            .overlay(Circle().fill(Color(white: 0.05)).frame(width: 6, height: 6))
            .frame(width: 48, height: 48)
            // The shadow sits on a static circle behind the disc, so it's never re-blurred.
            .background(Circle().fill(Color.black).shadow(color: .black.opacity(0.5), radius: 8, y: 4))
            .task(id: artworkURL) { await loadRemoteArt() }
    }

    /// The label (cover gradient + art, circle-clipped) rasterised once for the spinning layer.
    /// Re-rendered only when the cover changes — `body` doesn't run while the disc spins.
    @MainActor private var labelImage: CGImage? {
        let r = ImageRenderer(content: label)
        r.scale = displayScale
        return r.cgImage
    }

    private var label: some View {
        Circle().fill(cover)
            .overlay {
                if let art = artwork ?? remoteArt {
                    Image(nsImage: art).resizable().scaledToFill()
                }
            }
            .frame(width: 26, height: 26)
            .clipShape(Circle())
    }

    private var disc: some View {
        Circle()
            .fill(RadialGradient(colors: [Color(white: 0.10), Color(white: 0.04)],
                                 center: .center, startRadius: 2, endRadius: 24))
            .overlay(
                ForEach(0..<6) { i in
                    Circle().strokeBorder(Color.white.opacity(0.05), lineWidth: 1)
                        .padding(CGFloat(i) * 4 + 3)
                }
            )
    }

    private func loadRemoteArt() async {
        guard artwork == nil, let url = artworkURL else { remoteArt = nil; return }
        if let hit = ArtworkCache.remote(url) { remoteArt = hit; return }
        guard let (data, _) = try? await URLSession.shared.data(from: url) else { return }
        guard let img = await Task.detached(priority: .userInitiated, operation: {
            ArtworkCache.decode(data, maxPixel: 1600)
        }).value else { return }
        ArtworkCache.store(img, for: url)
        remoteArt = img
    }
}

/// A circular image turned by a repeating Core Animation rotation (4 s per revolution, clockwise).
/// Pausing banks the current angle so the next spin resumes from it.
private struct SpinningLabel: NSViewRepresentable {
    var image: CGImage?
    var spinning: Bool

    func makeNSView(context: Context) -> LabelView { LabelView() }
    func updateNSView(_ v: LabelView, context: Context) { v.update(image: image, spinning: spinning) }

    final class LabelView: NSView {
        private static let period: CFTimeInterval = 4
        private let label = CALayer()
        private var spinning = false
        private var angle: CGFloat = 0                 // radians banked before the current spin
        private var spinStart: CFTimeInterval = 0

        override init(frame: NSRect) {
            super.init(frame: frame)
            wantsLayer = true
            label.contentsGravity = .resizeAspectFill
            label.masksToBounds = true
            layer?.addSublayer(label)
        }
        required init?(coder: NSCoder) { fatalError() }

        override func layout() {
            super.layout()
            CATransaction.begin(); CATransaction.setDisableActions(true)
            label.bounds = bounds
            label.position = CGPoint(x: bounds.midX, y: bounds.midY)
            label.cornerRadius = bounds.width / 2
            CATransaction.commit()
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if window != nil, spinning, label.animation(forKey: "spin") == nil { startSpin() }
        }

        func update(image: CGImage?, spinning: Bool) {
            CATransaction.begin(); CATransaction.setDisableActions(true)
            label.contents = image
            CATransaction.commit()
            guard spinning != self.spinning else { return }
            self.spinning = spinning
            if spinning { startSpin() } else { stopSpin() }
        }

        private func startSpin() {
            spinStart = CACurrentMediaTime()
            let a = CABasicAnimation(keyPath: "transform.rotation.z")
            a.fromValue = angle
            a.toValue = angle - 2 * .pi                // negative = clockwise (y-up layer space)
            a.duration = Self.period
            a.repeatCount = .infinity
            label.add(a, forKey: "spin")
        }

        private func stopSpin() {
            let turns = (CACurrentMediaTime() - spinStart) / Self.period
            angle -= CGFloat(turns.truncatingRemainder(dividingBy: 1)) * 2 * .pi
            CATransaction.begin(); CATransaction.setDisableActions(true)
            label.transform = CATransform3DMakeRotation(angle, 0, 0, 1)
            label.removeAnimation(forKey: "spin")
            CATransaction.commit()
        }
    }
}

/// Speaker icon (level-aware) + a thin draggable volume bar.
private struct VolumeControl: View {
    @EnvironmentObject var player: PlayerEngine
    @Environment(\.palette) private var p

    private var icon: String {
        if player.volume <= 0.001 { return "speaker.slash.fill" }
        if player.volume < 0.34 { return "speaker.wave.1.fill" }
        if player.volume < 0.67 { return "speaker.wave.2.fill" }
        return "speaker.wave.3.fill"
    }

    var body: some View {
        HStack(spacing: Space.s2) {
            Button {
                player.volume = player.volume > 0 ? 0 : 0.8
            } label: {
                Image(systemName: icon).font(.uiBody).foregroundStyle(p.muted)
                    .contentTransition(.symbolEffect(.replace))
                    .frame(width: 18, alignment: .leading)
                    .hitPadding()
            }.buttonStyle(.soft)
                .tip(player.volume <= 0.001 ? "Unmute" : "Mute")

            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(p.text.opacity(0.14)).frame(height: 4)
                    Capsule().fill(p.text).frame(width: geo.size.width * player.volume, height: 4)
                }
                .frame(maxHeight: .infinity)
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 0).onChanged { v in
                        player.volume = min(1, max(0, v.location.x / geo.size.width))
                    }
                )
            }
            .frame(width: 72, height: 20)
            .accessibilityElement()
            .accessibilityLabel("Volume")
            .accessibilityValue("\(Int(player.volume * 100)) percent")
            .accessibilityAdjustableAction { direction in
                switch direction {
                case .increment: player.volume = min(1, player.volume + 0.05)
                case .decrement: player.volume = max(0, player.volume - 0.05)
                @unknown default: break
                }
            }
            .onScrollWheel { dx, dy, precise, _ in
                let raw = abs(dx) >= abs(dy) ? dx : -dy
                player.volume = PlayerControls.scrollNudge(base: player.volume, raw: raw, precise: precise, divisor: PlayerControls.volumeDivisor)
            }
        }
    }
}

private struct WaveformView: View {
    @EnvironmentObject var state: AppState
    @EnvironmentObject var player: PlayerEngine
    @EnvironmentObject var clock: PlaybackClock
    @Environment(\.palette) private var p

    var body: some View {
        HStack(alignment: .center, spacing: Space.s3) {
            Text(timeString(clock.time))
                .font(.uiSubheadline.monospacedDigit()).foregroundStyle(p.muted)
                .frame(minWidth: 34).fixedSize()   // grows for h:mm:ss instead of clipping
                // No `.numericText()` roll here: it re-ran a blurred transition (rasterised on the
                // CPU) plus a whole-window layout every second for as long as music plays (~30% CPU).
            GeometryReader { geo in
                // Real per-track waveform when we've analysed it (local files); else placeholder.
                let src = state.nowPlayingWaveform ?? Waveform.bars
                // Fit the bar count to the available width so bars never collapse to nothing.
                let count = max(20, min(src.count, Int(geo.size.width / 4)))
                let bars = (0..<count).map { src[$0 * src.count / count] }
                let prog = player.current != nil ? clock.progress : Waveform.progress
                let onCount = Int(Double(count) * prog)
                HStack(alignment: .center, spacing: 2) {
                    ForEach(0..<count, id: \.self) { i in
                        Capsule()
                            .fill(i < onCount ? p.text : p.text.opacity(0.22))
                            .frame(height: max(2, bars[i] * geo.size.height))
                    }
                }
                .frame(width: geo.size.width, height: geo.size.height, alignment: .center)
                .contentShape(Rectangle())
                .accessibilityHidden(true)
                .gesture(
                    DragGesture(minimumDistance: 0).onEnded { v in
                        player.seek(fraction: v.location.x / geo.size.width)
                    }
                )
            }
            // Low min so the full bar can compress far enough for the window to reach the narrow
            // ("solo") threshold, at which point the bar swaps to its minimal transport.
            .frame(minWidth: 32, maxWidth: 340)
            .frame(height: 26)
            .task(id: player.current?.id) { state.ensureWaveform(for: player.current) }
            .accessibilityElement()
            .accessibilityLabel("Playback position")
            .accessibilityValue(timeString(clock.time))
            .accessibilityAdjustableAction { direction in
                guard player.current != nil, player.duration > 0 else { return }
                let step = 5.0 / player.duration
                switch direction {
                case .increment: player.seek(fraction: min(1, player.progress + step))
                case .decrement: player.seek(fraction: max(0, player.progress - step))
                @unknown default: break
                }
            }
            .onScrollWheel { dx, dy, precise, _ in
                guard player.current != nil, player.duration > 0 else { return }
                let raw = abs(dx) >= abs(dy) ? dx : -dy
                player.seek(fraction: PlayerControls.scrollNudge(base: player.progress, raw: raw, precise: precise, divisor: PlayerControls.seekDivisor))
            }
            Text(player.current != nil ? timeString(clock.duration) : "2:26")
                .font(.uiSubheadline.monospacedDigit()).foregroundStyle(p.muted)
                .contentTransition(.numericText())
                .animation(.snappy(duration: 0.2), value: Int(clock.duration))
                .frame(minWidth: 34).fixedSize()
        }
    }

    private func timeString(_ t: Double) -> String { PlayerControls.timeString(t) }
}

/// A small spinner for inside a prominent (light-filled) button while playback is loading. The
/// system spinner takes its colour from the appearance, not `tint` — light grey in dark mode,
/// invisible on the white button — so it's drawn in the opposite scheme to read as the button's ink.
struct ButtonSpinner: View {
    @Environment(\.palette) private var p
    var body: some View {
        ProgressView().progressViewStyle(.circular).controlSize(.small)
            .environment(\.colorScheme, p.scheme == .dark ? .light : .dark)
            .accessibilityLabel("Loading")
    }
}
