#if os(iOS)
import SwiftUI

// The Library tab is the crate: one album in front, Ring or Stack (the grid of every cover lives
// in Search). At the crate's first album, dragging on past it is the pull to re-sync with
// Bandcamp (CratePull): it rubber-bands, arms with a tick, and springs back when you let go.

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
    /// The album pages' zoom namespace (shared with the tab's navigation destination).
    var coverNS: Namespace.ID
    @StateObject private var pull = CratePull()
    @ObservedObject private var transfer = MacTransfer.shared
    @Environment(\.scenePhase) private var scenePhase
    /// The Mac's library page, pushed from the first-time "On your Mac" card.
    @State private var macOpen = false
    /// The card has done its job (opened once, or hidden): "On your Mac" is in Profile now.
    @AppStorage("transfer.cardRetired") private var cardRetired = false

    var body: some View {
        LibraryWheel(coverNS: coverNS)
            .environmentObject(pull)
            // "On your Mac", first time only: a card at the top of Library, over the crate. Its
            // home is the Profile sheet; the card goes for good once opened (or hidden).
            .safeAreaInset(edge: .top, spacing: 0) {
                if OnYourMacSection.isVisible(transfer, libraryEmpty: state.albums.isEmpty, retired: cardRetired) {
                    OnYourMacSection(open: $macOpen) {
                        withAnimation(.easeOut(duration: 0.25)) { OnYourMacCard.retire() }
                    }
                    .transition(.opacity.combined(with: .move(edge: .top)))
                }
            }
            .animation(.easeOut(duration: 0.25), value: cardRetired)
            .navigationDestination(isPresented: $macOpen) { OnYourMacPage() }
            // QA: CABIN_ONMAC=section shows the section, =open also opens the page, =mock opens it on mock data.
            .task {
                guard let hook = ProcessInfo.processInfo.environment["CABIN_ONMAC"] else { return }
                if hook == "section" { UserDefaults.standard.removeObject(forKey: "transfer.cardRetired") }
                transfer.enabled = true
                if hook != "section" {
                    try? await Task.sleep(for: .seconds(1))
                    macOpen = true
                }
            }
            // Look for the Mac only while Cabin is on screen.
            .onChange(of: scenePhase, initial: true) { _, phase in
                if phase == .active {
                    // Pushes from the Mac merge into this library while On your Mac is closed too.
                    MacDownloads.shared.state = state
                    transfer.start()
                } else if phase == .background { transfer.stop() }
            }
            .toolbar {
                if !state.albums.isEmpty {
                    ToolbarItem(placement: .topBarLeading) { LibrarySortMenu(showsCrateStyle: true) }
                }
            }
    }
}

/// One clearly labelled Sort menu with the standard sort symbol (no sliders, which read as
/// Settings). On the crate it also holds the crate's style, in its own section.
struct LibrarySortMenu: View {
    @EnvironmentObject var state: AppState
    var showsCrateStyle: Bool

    var body: some View {
        Menu {
            Section("Sort By") {
                Picker("Sort By", selection: $state.sort) {
                    ForEach(AppState.Sort.allCases, id: \.self) { s in Label(s.label, systemImage: s.icon).tag(s) }
                }
                .pickerStyle(.inline)
            }
            if showsCrateStyle {
                Section("Crate Style") {
                    Picker("Crate Style", selection: $state.crateStyle) {
                        ForEach(CrateStyle.allCases) { s in Label(s.label, systemImage: s.icon).tag(s) }
                    }
                    .pickerStyle(.inline)
                }
            }
        } label: {
            Label("Sort", systemImage: "arrow.up.arrow.down")
        }
        .accessibilityLabel("Sort")
    }
}

// MARK: - Pull to sync (crate)

/// The crate's pull to re-sync with Bandcamp. The crates report how far the finger has gone past
/// their first album (`over`); this turns it into the on-screen pull and runs the sync.
///
/// Physics (the drag-physics guidance, and Apple's): the pull follows the finger through a rubber
/// band — `(1 − 1 / (over·c / dim + 1))·dim`, c = 0.55, so it starts at 55 % of the finger's
/// travel and never reaches `dim` (no wall). It arms at 72 pt shown with one light tick (and
/// disarms 2 % lower, so it can't chatter), commits only when the finger lifts, holds at 80 % of
/// the arm distance while syncing, and every release is a critically damped spring that starts
/// at the finger's own speed.
@MainActor
final class CratePull: ObservableObject {
    enum Phase { case idle, pulling, syncing }
    @Published private(set) var shown: CGFloat = 0
    @Published private(set) var armed = false
    @Published private(set) var phase: Phase = .idle

    static let arm: CGFloat = 72
    static let hold: CGFloat = arm * 0.8

    static func rubber(_ over: CGFloat, dim: CGFloat) -> CGFloat {
        guard over > 0, dim > 0 else { return 0 }
        return (1 - 1 / (over * 0.55 / dim + 1)) * dim
    }

    /// The finger is `over` points past the first album (0 = back inside the list).
    func drag(over: CGFloat, dim: CGFloat, connected: Bool) {
        guard phase != .syncing else { return }
        phase = .pulling
        shown = Self.rubber(over, dim: dim)
        guard connected else { return }   // nothing to sync with: it only stretches
        let nowArmed = armed ? shown >= Self.arm * 0.98 : shown >= Self.arm
        if nowArmed && !armed { Haptics.threshold() }
        armed = nowArmed
    }

    /// The finger lifted, moving at `velocity` (points/s of finger travel, positive = further out).
    func release(velocity: CGFloat, dim: CGFloat, state: AppState) {
        guard phase == .pulling else { return }
        // On-screen speed of the pull = the rubber band's slope × the finger's speed.
        let over = shown >= dim ? dim * 10 : shown * dim / (0.55 * max(1, dim - shown))
        let slope = 0.55 / pow(over * 0.55 / max(1, dim) + 1, 2)
        let v = velocity * slope
        if armed {
            phase = .syncing
            spring(to: Self.hold, velocity: v)
            Task {
                await state.pullSyncBandcamp()
                spring(to: 0, velocity: 0)
                phase = .idle
                armed = false
            }
        } else {
            spring(to: 0, velocity: v)
            phase = .idle
            armed = false
        }
    }

    /// Critically damped (response 0.42 s, the house sheet spring) from the current speed.
    private func spring(to target: CGFloat, velocity: CGFloat) {
        let distance = target - shown
        // interpolatingSpring takes velocity relative to the distance left.
        let rel = abs(distance) > 0.5 ? Double(velocity / distance) : 0
        let k = pow(2 * Double.pi / 0.42, 2)
        withAnimation(.interpolatingSpring(mass: 1, stiffness: k, damping: 2 * k.squareRoot(),
                                           initialVelocity: max(-20, min(20, rel)))) {
            shown = target
        }
    }
}

/// What the pull says: a ring that fills as you pull, an arrow that turns when it's armed, then a
/// spinner and "Syncing with Bandcamp…". `pointsUp` for the Stack, which is pushed up.
struct CratePullIndicator: View {
    @ObservedObject var pull: CratePull
    var pointsUp = false
    @Environment(\.palette) private var p

    var body: some View {
        let progress = min(1, pull.shown / CratePull.arm)
        let syncing = pull.phase == .syncing
        VStack(spacing: 6) {
            ZStack {
                Circle().stroke(p.text.opacity(0.14), lineWidth: 2.5)
                Circle().trim(from: 0, to: syncing ? 1 : progress)
                    .stroke(p.text.opacity(0.85), style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                if syncing {
                    ProgressView().controlSize(.small).tint(p.text)
                } else {
                    Image(systemName: pointsUp ? "arrow.up" : "arrow.down")
                        .scaledFont(13, weight: .bold)
                        .foregroundStyle(p.text)
                        .rotationEffect(.degrees(pull.armed ? 180 : 0))
                        .animation(.spring(response: 0.3, dampingFraction: 1), value: pull.armed)
                }
            }
            .frame(width: 30, height: 30)
            Text(syncing ? "Syncing with Bandcamp…" : pull.armed ? "Release to sync" : "Pull to sync with Bandcamp")
                .font(.uiSubheadline.weight(.medium))
                .foregroundStyle(p.muted)
                .contentTransition(.opacity)
        }
        .opacity(syncing ? 1 : min(1, pull.shown / 36))
        .allowsHitTesting(false)
        .accessibilityHidden(pull.phase == .idle)
        .accessibilityLabel(syncing ? "Syncing with Bandcamp" : "Pull to sync with Bandcamp")
    }
}

// MARK: - Now-playing mark + primary action (shared by the crate styles)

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
                        .scaledFont(compact ? 12 : 13, weight: .bold)
                        .contentTransition(.symbolEffect(.replace))
                }
                Text(loading ? "Loading…" : pausing ? "Pause" : "Play")
                    .scaledFont(compact ? 14 : 15, weight: .bold)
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
