#if os(iOS)
import SwiftUI

/// iOS Library: a vertical "cover wheel". Covers are mapped onto a rotating cylinder —
/// the centred one is flat and large, and neighbours rotate toward edge-on, foreshortening
/// into thin strips. Positioned by angle (y = R·sinθ with R chosen so covers touch), so
/// they stack into one continuous, gapless column instead of spaced cards.
struct LibraryWheel: View {
    @EnvironmentObject var state: AppState
    @EnvironmentObject var player: PlayerEngine
    @Environment(\.palette) private var p

    /// Fractional index at the centre of the wheel; integer = an album snapped to centre.
    @State private var pos: CGFloat = 0
    @State private var drag: CGFloat = 0        // in-flight drag, in index units
    @State private var started = false

    private let anglePerItem: Double = 20        // degrees between adjacent covers on the sphere

    private var albums: [Album] { state.visibleAlbums }
    private var live: CGFloat { pos + drag }
    private var focusIndex: Int { Int(live.rounded()) }
    private var centered: Album? { albums.indices.contains(focusIndex) ? albums[focusIndex] : nil }

    var body: some View {
        if albums.isEmpty {
            emptyState
        } else {
            wheel
        }
    }

    /// Friendly first-run state: nothing in the library yet. Invites the user to log in to
    /// Bandcamp (or, once connected, explains that their collection will show up here).
    private var emptyState: some View {
        VStack(spacing: Space.s4) {
            Spacer()
            Image(systemName: state.isConnected ? "square.stack" : "square.grid.2x2")
                .font(.system(size: 46, weight: .light))
                .foregroundStyle(p.muted2)
            VStack(spacing: Space.s2) {
                Text(state.isConnected ? "No music yet" : "Your library lives here")
                    .font(.system(size: 22, weight: .bold)).kerning(-0.4)
                    .foregroundStyle(p.text)
                Text(state.isConnected
                     ? "Albums from your Bandcamp collection will appear here once they sync."
                     : "Log in to Bandcamp to bring in the music you own.")
                    .font(.system(size: 15))
                    .foregroundStyle(p.muted)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.horizontal, Space.s6)
            if !state.isConnected {
                Button { state.connect() } label: {
                    Text("Log in to Bandcamp")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(p.accentInk)
                        .padding(.horizontal, Space.s6)
                        .padding(.vertical, Space.s3)
                        .background(Capsule().fill(p.accent))
                }
                .buttonStyle(.plain)
                .padding(.top, Space.s2)
            }
            Spacer()
            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var wheel: some View {
        VStack(spacing: 0) {
            if let album = centered {
                VStack(spacing: 2) {
                    Text(album.title).font(.system(size: 18, weight: .bold)).kerning(-0.3)
                        .lineLimit(1).foregroundStyle(p.text)
                    Text(album.artist).font(.system(size: 14))
                        .lineLimit(1).foregroundStyle(p.muted)
                }
                .frame(maxWidth: .infinity)
                .padding(.horizontal, Space.s5)
                .padding(.top, Space.s3)
                .padding(.bottom, Space.s2)
                .animation(.easeOut(duration: 0.2), value: album.id)
            }
            GeometryReader { geo in
                // Sphere: covers scale by cos(θ) so they shrink toward the poles, and sit at
                // y = R·sinθ so they bunch together near the top/bottom (sinθ flattens) while
                // shrinking — the big centre cover with small covers stacking away from it.
                let big = min(geo.size.width * 0.68, geo.size.height * 0.52)
                let radius = big * 1.15
                let ppi = big * 0.7                              // drag pixels per one index step
                ZStack {
                    ForEach(visibleIndices(count: albums.count), id: \.self) { i in
                        let rel = Double(i) - Double(live)
                        let angle = rel * anglePerItem
                        let rad = angle * .pi / 180
                        let s = cos(rad)                          // sphere size falloff
                        cover(albums[i], side: big, focused: i == focusIndex)
                            // Flatten each cover to one GPU layer first, so the scale/3D/opacity
                            // below composite in a single pass instead of re-blending sub-layers.
                            .compositingGroup()
                            // Width shrinks by cosθ; height by cos²θ so covers flatten into
                            // thin ellipses toward the poles instead of overlapping as cards.
                            .scaleEffect(x: max(0.05, s), y: max(0.02, s * s))
                            .rotation3DEffect(.degrees(angle * 0.35), axis: (x: 1, y: 0, z: 0),
                                              anchor: .center, perspective: 0.5)
                            .opacity(min(1, s * 1.6 + 0.08))
                            .offset(y: radius * sin(rad))
                            .zIndex(-abs(rel))
                    }
                }
                .frame(width: geo.size.width, height: geo.size.height)
                .clipped()                       // keep the column inside the wheel area
                .contentShape(Rectangle())
                // High-priority so a drag (finger movement) is claimed by the wheel and the
                // cover's tap is cancelled — a scroll never opens an album. A pure tap (no
                // movement past the threshold) still falls through to the cover Button.
                .highPriorityGesture(
                    DragGesture(minimumDistance: 10)
                        .onChanged { v in drag = -v.translation.height / ppi }
                        .onEnded { v in
                            let landed = pos + drag
                            drag = 0
                            let extra = -(v.predictedEndTranslation.height - v.translation.height) / ppi
                            let target = min(max(0, (landed + extra).rounded()), CGFloat(max(0, albums.count - 1)))
                            pos = landed
                            withAnimation(.spring(response: 0.5, dampingFraction: 0.82)) { pos = target }
                        }
                )
                .onAppear {
                    // Open a few covers in so the wheel shows albums above *and* below the focus.
                    if !started {
                        started = true
                        if albums.count > 3 { pos = CGFloat(min(3, albums.count - 1)) }
                    }
                }
            }
        }
    }

    /// Indices whose covers are within the visible half-cylinder (|angle| < 90°).
    private func visibleIndices(count: Int) -> [Int] {
        guard count > 0 else { return [] }
        let span = Int((90.0 / anglePerItem).rounded(.up)) + 1
        let lo = max(0, focusIndexApprox() - span)
        let hi = min(count - 1, focusIndexApprox() + span)
        return Array(lo...hi)
    }
    private func focusIndexApprox() -> Int { Int(live.rounded()) }

    private func cover(_ album: Album, side: CGFloat, focused: Bool) -> some View {
        Button { state.openedAlbumID = album.id } label: {
            AlbumArt(album: album, corner: 14)
                .frame(width: side, height: side)
                // Only the focused cover casts a (blurred, expensive) shadow — the squished
                // off-centre covers are mostly hidden behind it, so skip theirs entirely.
                .shadow(color: .black.opacity(focused ? 0.55 : 0), radius: focused ? 20 : 0,
                        y: focused ? 12 : 0)
                .overlay(alignment: .bottomTrailing) {
                    // Only on the focused cover — off-centre covers are foreshortened/hidden.
                    if focused {
                        let owners = state.owners(of: album)
                        if !owners.isEmpty { OwnersMacaron(friends: owners, size: 39).padding(Space.s3) }
                    }
                }
        }
        .buttonStyle(.plain)
        // Native long-press menu, only on the focused (centred) cover.
        .nativeContextMenu { focused ? albumMenuItems(for: album, state: state, player: player) : [] }
    }
}
#endif
