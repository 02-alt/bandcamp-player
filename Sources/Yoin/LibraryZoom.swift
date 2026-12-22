#if os(iOS)
import SwiftUI

// Crate and Grid are two zoom levels of one Library tab, like Photos' Days / All Photos (the Mac
// redesign's LibraryZoom). On iPhone a pinch or the toolbar's zoom button moves between them: pinch
// in on the crate to see every cover, spread on the grid to bring the album you were on back to the
// front of the crate. The album you're on stays the album you're on: the grid opens scrolled to the
// crate's front cover, and tapping into the crate from the grid keeps it in front.

/// The cover-carousel looks for the crate (the Mac's Ring and Stack; Coverflow stays Mac-only).
enum CrateStyle: String, CaseIterable, Identifiable {
    case ring, stack
    var id: String { rawValue }
    var label: String {
        switch self {
        case .ring:  "Ring"
        case .stack: "Stack"
        }
    }
    var icon: String {
        switch self {
        case .ring:  "circle.dashed"
        case .stack: "square.stack.3d.down.forward"
        }
    }
}

struct LibraryView: View {
    @EnvironmentObject var state: AppState
    @EnvironmentObject var player: PlayerEngine
    @Environment(\.palette) private var p
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// The album pages' zoom namespace (shared with the tab's navigation destination).
    var coverNS: Namespace.ID

    /// Live pinch scale while two fingers are down (1 = none), for a little follow-the-fingers give.
    @State private var pinch: CGFloat = 1
    /// Direction of the last zoom, so the levels swap with the right scale (out = toward the grid).
    @State private var zoomingOut = true

    var body: some View {
        ZStack {
            switch state.libraryZoom {
            case .crate:
                LibraryWheel(coverNS: coverNS)
                    .transition(levelTransition())
            case .grid:
                LibraryGrid(coverNS: coverNS)
                    .transition(levelTransition())
            }
        }
        .scaleEffect(reduceMotion ? 1 : pinchScale)
        .simultaneousGesture(pinchGesture)
        .toolbar {
            if !state.albums.isEmpty {
                ToolbarItemGroup(placement: .topBarLeading) {
                    zoomButton
                    optionsMenu
                }
            }
        }
    }

    // MARK: Zoom

    /// The pinch follows the fingers a little, rubber-banded, so the switch feels physical.
    private var pinchScale: CGFloat {
        let s = pinch
        return s < 1 ? 1 - (1 - s) * 0.25 : 1 + (s - 1) * 0.12
    }

    /// Covers shrink away when zooming out (crate → grid) and grow when zooming in, like Photos.
    private func levelTransition() -> AnyTransition {
        if reduceMotion { return .opacity }
        // Zooming out, the grid settles in from larger (we pull back onto it) as the crate shrinks
        // away; zooming in, the crate grows into place as the grid swells past.
        let inScale: CGFloat = zoomingOut ? 1.12 : 0.88
        let outScale: CGFloat = zoomingOut ? 0.88 : 1.12
        return .asymmetric(insertion: .scale(scale: inScale).combined(with: .opacity),
                           removal: .scale(scale: outScale).combined(with: .opacity))
    }

    private var pinchGesture: some Gesture {
        MagnifyGesture(minimumScaleDelta: 0.02)
            .onChanged { v in pinch = v.magnification }
            .onEnded { v in
                let m = v.magnification
                withAnimation(Motion.settle) { pinch = 1 }
                if m < 0.82, state.libraryZoom == .crate { setZoom(.grid) }
                else if m > 1.2, state.libraryZoom == .grid { setZoom(.crate) }
            }
    }

    private func setZoom(_ level: AppState.LibraryZoom) {
        guard level != state.libraryZoom else { return }
        zoomingOut = level == .grid
        if level == .grid { LibraryGrid.pendingFocus = state.current.id }
        Haptics.selection()
        withAnimation(reduceMotion ? .easeInOut(duration: 0.2) : Motion.screen) { state.libraryZoom = level }
    }

    private var zoomButton: some View {
        let out = state.libraryZoom == .grid
        return Button { setZoom(out ? .crate : .grid) } label: {
            Image(systemName: out ? "square.stack" : "square.grid.2x2")
                .contentTransition(.symbolEffect(.replace))
        }
        .accessibilityLabel(out ? "Show crate" : "Show all covers")
        .accessibilityHint("Pinch to switch, too")
    }

    /// The level's own options: the crate's style, or the grid's order (Artist groups the grid).
    private var optionsMenu: some View {
        Menu {
            if state.libraryZoom == .crate {
                Picker("Crate style", selection: $state.crateStyle) {
                    ForEach(CrateStyle.allCases) { s in Label(s.label, systemImage: s.icon).tag(s) }
                }
            }
            Picker("Sort by", selection: $state.sort) {
                ForEach(AppState.Sort.allCases, id: \.self) { s in Label(s.label, systemImage: s.icon).tag(s) }
            }
        } label: {
            Image(systemName: state.libraryZoom == .crate ? "slider.horizontal.3" : "arrow.up.arrow.down")
        }
        .accessibilityLabel(state.libraryZoom == .crate ? "Crate style and order" : "Sort")
    }
}

// MARK: - Now-playing mark + primary action (shared by the crate styles and the grid)

extension PlayerEngine {
    /// The library album the current track belongs to. Playlist, set and radio queues mix albums,
    /// so the track's own album wins; nil when nothing's loaded.
    func playingAlbumID(fallback: UUID?) -> UUID? {
        guard let t = current else { return nil }
        return t.albumID ?? fallback
    }
}

/// A small light under the playing cover, like a running app's dot in the Dock (the Mac's mark):
/// the artwork itself is left untouched. It rides the cover's own transform.
struct PlayingCoverMark: ViewModifier {
    var active: Bool
    var side: CGFloat
    @Environment(\.palette) private var p

    func body(content: Content) -> some View {
        let dot = max(6, side * 0.02)
        content
            .overlay(alignment: .bottom) {
                if active {
                    Circle().fill(p.text.opacity(0.9))
                        .frame(width: dot, height: dot)
                        // A soft halo reads as a light in dark mode; in light mode the dot is dark ink.
                        .shadow(color: p.scheme == .dark ? .white.opacity(0.6) : .clear, radius: 5)
                        .offset(y: max(12, side * 0.06))
                        .transition(.opacity)
                        .accessibilityHidden(true)
                }
            }
            .animation(.easeInOut(duration: 0.25), value: active)
    }
}

/// The crate's Play button: Pause / Play (resume) when its album is the one in the player, a
/// spinner while that album is being fetched or buffered, else Play.
struct CratePlayButton: View {
    let album: Album
    var compact = false
    @EnvironmentObject var state: AppState
    @EnvironmentObject var player: PlayerEngine
    @Environment(\.palette) private var p

    var body: some View {
        let playingID = player.playingAlbumID(fallback: state.nowPlayingAlbumID)
        let isCurrent = playingID == album.id && player.loadingAlbumID == nil
        let loading = player.isLoading && (playingID == album.id || player.loadingAlbumID == album.id)
        let pausing = isCurrent && player.isPlaying
        Button {
            if isCurrent { player.toggle() } else { state.play(album, on: player) }
        } label: {
            HStack(spacing: Space.s2) {
                if loading {
                    ProgressView().controlSize(.small).tint(p.accentInk)
                } else {
                    Image(systemName: pausing ? "pause.fill" : "play.fill")
                        .font(.system(size: compact ? 12 : 13, weight: .bold))
                        .contentTransition(.symbolEffect(.replace))
                }
                Text(loading ? "Loading…" : pausing ? "Pause" : "Play")
                    .font(.system(size: compact ? 14 : 15, weight: .bold))
                    .contentTransition(.interpolate)
            }
            .foregroundStyle(p.accentInk)
            .padding(.vertical, compact ? 9 : 11).padding(.horizontal, compact ? Space.s5 : Space.s6)
            .frame(minWidth: compact ? 96 : 110)
            .background(Capsule().fill(p.accent))
            .fixedSize()
        }
        .buttonStyle(.soft(press: Press.medium))
        .opacity(album.isPlayable ? 1 : 0.4)
        .disabled(!album.isPlayable)
        .animation(Motion.press, value: pausing)
        .animation(Motion.press, value: loading)
        .accessibilityLabel(loading ? "Loading" : pausing ? "Pause" : "Play \(album.title)")
    }
}
#endif
