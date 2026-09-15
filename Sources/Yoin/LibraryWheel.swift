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
        VStack(spacing: 0) {
            FilterChips()
                .padding(.horizontal, Space.s4)
                .padding(.bottom, Space.s2)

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

            if let album = centered {
                VStack(spacing: 2) {
                    Text(album.title).font(.system(size: 18, weight: .bold)).kerning(-0.3)
                        .lineLimit(1).foregroundStyle(p.text)
                    Text(album.artist).font(.system(size: 14))
                        .lineLimit(1).foregroundStyle(p.muted)
                }
                .frame(maxWidth: .infinity)
                .padding(.horizontal, Space.s5)
                .padding(.bottom, Space.s3)
                .animation(.easeOut(duration: 0.2), value: album.id)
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
                .overlay(
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .strokeBorder(.white.opacity(focused ? 0.9 : 0), lineWidth: 2)
                )
                .shadow(color: .black.opacity(focused ? 0.6 : 0.3),
                        radius: focused ? 26 : 12, y: focused ? 14 : 8)
        }
        .buttonStyle(.plain)
        .appContextMenu { albumMenuItems(for: album, state: state, player: player) }
    }
}
#endif
