import SwiftUI
import AppKit
import CabinCore

/// A compact, art-forward player styled after TIDAL's floating mini player: full-bleed
/// album artwork with the title, artist, progress and transport controls over a dark
/// scrim, in a rounded square. Lives in a floating panel (see MiniPlayerController).
struct MiniPlayerView: View {
    @EnvironmentObject var player: PlayerEngine
    @EnvironmentObject var clock: PlaybackClock
    @EnvironmentObject var state: AppState
    var onExpand: () -> Void

    private let side: CGFloat = 360

    private var np: NowPlayingSubject { state.nowPlaying(player.current) }
    private var album: Album { np.album }
    private var title: String { np.title }
    private var artist: String { np.artist }
    private var coverImage: NSImage? {
        if let t = player.current, let d = t.artworkData { return ArtworkCache.image(for: t.id, data: d) }
        return album.artwork
    }
    private var coverURL: URL? { np.coverURL }

    var body: some View {
        ZStack {
            background
            scrim
            WindowDragHandle()   // the cover itself moves the panel; controls sit above
            content
        }
        .frame(width: side, height: side)
        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(.white.opacity(0.08), lineWidth: 1))
        .colorScheme(.dark)
    }

    @ViewBuilder private var background: some View {
        Group {
            if let img = coverImage {
                Image(nsImage: img).resizable().interpolation(.high).aspectRatio(contentMode: .fill)
            } else if let url = coverURL {
                CachedRemoteImage(url: url) { album.cover }
            } else {
                album.cover
            }
        }
        .frame(width: side, height: side)
        .clipped()
    }

    /// Darkens the top (for the expand button) and bottom (for text/controls).
    private var scrim: some View {
        LinearGradient(stops: [
            .init(color: .black.opacity(0.45), location: 0.0),
            .init(color: .black.opacity(0.0), location: 0.30),
            .init(color: .black.opacity(0.0), location: 0.45),
            .init(color: .black.opacity(0.88), location: 1.0),
        ], startPoint: .top, endPoint: .bottom)
    }

    private var content: some View {
        VStack(spacing: 0) {
            HStack {
                Button(action: onExpand) {
                    Image(systemName: "arrow.up.forward").font(.uiCallout.weight(.semibold))
                        .frame(width: 16, height: 16)
                }
                .modifier(OverArtButton())
                .tip("Expand").accessibilityLabel("Expand player")
                Spacer()
            }
            Spacer(minLength: 0)
            VStack(alignment: .leading, spacing: 12) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(title).font(.system(size: 20, weight: .bold)).lineLimit(2)
                    Text(artist).font(.system(size: 14, weight: .medium))
                        .foregroundStyle(.white.opacity(0.75)).lineLimit(1)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .shadow(color: .black.opacity(0.5), radius: 3, y: 1)
                progressBar
                controls
                volumeBar
            }
            .foregroundStyle(.white)
        }
        .padding(16)
    }

    private var progressBar: some View {
        VStack(spacing: 4) {
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(.white.opacity(0.25))
                    Capsule().fill(.white).frame(width: max(0, geo.size.width * clock.progress))
                }
                .frame(maxHeight: .infinity)
                .contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 0).onChanged { v in
                    player.seek(fraction: v.location.x / geo.size.width)
                })
            }
            .frame(height: 3)
            .accessibilityElement()
            .accessibilityLabel("Playback position")
            .accessibilityValue(timeString(clock.time))
            .accessibilityAdjustableAction { direction in
                guard player.duration > 0 else { return }
                let step = 5.0 / player.duration
                switch direction {
                case .increment: player.seek(fraction: min(1, player.progress + step))
                case .decrement: player.seek(fraction: max(0, player.progress - step))
                @unknown default: break
                }
            }
            HStack {
                Text(timeString(clock.time))
                Spacer()
                Text(timeString(clock.duration))
            }
            .font(.uiCaption.weight(.medium).monospacedDigit())
            .foregroundStyle(.white.opacity(0.7))
        }
    }

    private var controls: some View {
        HStack(spacing: 22) {
            MiniControl(system: "shuffle", size: 15, dim: true, active: player.shuffle, label: "Shuffle") { player.shuffle.toggle() }
            MiniControl(system: "backward.fill", size: 19, label: "Previous track") { player.prev() }
            Button { playOrToggle() } label: {
                Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                    .font(.uiTitle.weight(.semibold))
                    .frame(width: 30, height: 30)
                    .contentTransition(.symbolEffect(.replace))
            }
            .modifier(OverArtButton(prominent: true))
            .tip(player.isPlaying ? "Pause" : "Play")
            MiniControl(system: "forward.fill", size: 19, label: "Next track") { player.next() }
            MiniControl(system: "repeat", size: 15, dim: true, active: player.repeatOne, label: "Repeat") { player.repeatOne.toggle() }
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 2)
    }

    private var volumeBar: some View {
        HStack(spacing: 8) {
            Image(systemName: "speaker.fill").font(.uiCaption.weight(.semibold))
                .foregroundStyle(.white.opacity(0.7))
            // The system slider (native glass thumb on macOS 26), white over the art.
            Slider(value: Binding(get: { player.volume }, set: { player.volume = min(1, max(0, $0)) }))
                .controlSize(.mini)
                .tint(.white)
                .accessibilityLabel("Volume")
                .accessibilityValue("\(Int(player.volume * 100)) percent")
            Image(systemName: "speaker.wave.3.fill").font(.uiCaption.weight(.semibold))
                .foregroundStyle(.white.opacity(0.7))
        }
    }

    private func playOrToggle() {
        if player.current == nil { state.playFromIdle(on: player) } else { player.toggle() }
    }

    private func timeString(_ t: Double) -> String { PlayerControls.timeString(t) }
}

/// A transport glyph that dims when off, lifts on hover, and marks active toggles.
private struct MiniControl: View {
    let system: String
    let size: CGFloat
    var dim: Bool = false
    var active: Bool = false
    var label: String
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: system)
                .font(.system(size: size, weight: .semibold))
                .foregroundStyle(.white.opacity(active ? 1 : (dim ? (hovering ? 0.9 : 0.6) : 1)))
                .shadow(color: .black.opacity(0.45), radius: 3, y: 1)
                .frame(width: size + 14, height: size + 14)
                .overlay(alignment: .bottom) {
                    if active { Circle().fill(.white).frame(width: 3, height: 3) }
                }
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .scaleEffect(hovering ? 1.12 : 1)
        .animation(.easeOut(duration: 0.12), value: hovering)
        .onHover { hovering = $0 }
        .accessibilityLabel(label)
        .accessibilityAddTraits(active ? [.isSelected] : [])
    }
}

/// A control over the cover art: native Liquid Glass circles on macOS 26 (`.glassProminent` in
/// white for Play, `.glass` for the rest); the system bordered styles before that.
private struct OverArtButton: ViewModifier {
    var prominent = false
    func body(content: Content) -> some View {
        if #available(macOS 26.0, *) {
            if prominent {
                content.buttonStyle(.glassProminent).buttonBorderShape(.circle).controlSize(.extraLarge)
                    .tint(.white).foregroundStyle(.black)
            } else {
                content.buttonStyle(.glass).buttonBorderShape(.circle).controlSize(.regular)
                    .tint(nil).foregroundStyle(.white)
            }
        } else if prominent {
            content.buttonStyle(.borderedProminent).buttonBorderShape(.circle).controlSize(.large)
                .tint(.white).foregroundStyle(.black)
        } else {
            content.buttonStyle(.bordered).buttonBorderShape(.circle).foregroundStyle(.white)
        }
    }
}
