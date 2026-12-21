import SwiftUI

/// The 3D "record crate" shelf — covers receding into depth, front cover = current album.
/// Used by the iOS landscape library (`LibraryWheel`), beside its own info column.
struct CrateView: View {
    @EnvironmentObject var state: AppState
    @EnvironmentObject var player: PlayerEngine
    @Environment(\.palette) private var p

    private let visible = 9
    private let dragPerCard: CGFloat = 55   // px of horizontal drag per album step

    @State private var dragBaseFront: Int? = nil
    /// True during (and briefly after) a deck drag, so the card's tap-to-flip doesn't
    /// fire on release and yank the crate back to where it started.
    @State private var didDrag = false

    var body: some View {
        GeometryReader { geo in
            // Size the front cover off the height so it fills the shelf.
            let card = min(geo.size.height * 0.72, geo.size.width * 0.5)
            deck(cardSize: card, width: geo.size.width)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    // MARK: Deck

    private func deck(cardSize: CGFloat, width: CGFloat) -> some View {
        let albums = state.visibleAlbums
        return ZStack {
            if albums.isEmpty {
                Text("Nothing here yet").font(.system(size: 15)).foregroundStyle(p.muted)
            }
            ForEach(Array(albums.enumerated()), id: \.element.id) { index, album in
                let d = depth(of: index, count: albums.count)
                if d < visible {
                    let g = fanTransform(d, cardSize: cardSize, width: width)
                    AlbumArt(album: album, corner: 14)
                        .frame(width: cardSize, height: cardSize)
                        .shadow(color: .black.opacity(0.45), radius: g.shadow, x: -14, y: 18)
                        .scaleEffect(g.scale, anchor: g.scaleAnchor)
                        .rotation3DEffect(.degrees(g.rotY), axis: (x: 0, y: 1, z: 0), anchor: g.rotAnchor, perspective: 0.6)
                        .rotation3DEffect(.degrees(g.rotX), axis: (x: 1, y: 0, z: 0))
                        .offset(x: g.x, y: g.y)
                        .opacity(g.op)
                        .zIndex(Double(visible - d))
                        .animation(.spring(response: 0.35, dampingFraction: 0.82), value: state.front)
                        .modifier(LinkCursor())
                        .onTapGesture {
                            if didDrag { return }   // ignore the tap that ends a drag
                            if d == 0 { state.openedAlbumID = album.id }
                            else { state.flip(d <= visible / 2 ? d : -(albums.count - d)) }
                        }
                        .appContextMenu { albumMenuItems(for: album, state: state, player: player) }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .contentShape(Rectangle())
        .gesture(
            DragGesture(minimumDistance: 6)
                .onChanged { value in
                    didDrag = true   // a real drag started (past minimumDistance)
                    let base = dragBaseFront ?? state.front
                    if dragBaseFront == nil { dragBaseFront = base }
                    // Drag left → travel forward through the crate.
                    let steps = Int((-value.translation.width / dragPerCard).rounded())
                    let n = state.visibleAlbums.count
                    guard n > 0 else { return }
                    let target = ((base + steps) % n + n) % n
                    if target != state.front {
                        withAnimation(.spring(response: 0.3, dampingFraction: 0.85)) {
                            state.front = target
                        }
                    }
                }
                .onEnded { _ in
                    dragBaseFront = nil
                    // Clear shortly after so the release tap is swallowed, but real taps
                    // (a moment later) still work.
                    if didDrag {
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { didDrag = false }
                    }
                }
        )
    }

    private func depth(of index: Int, count n: Int) -> Int {
        guard n > 0 else { return 0 }
        return (index - state.front + n) % n
    }

    private typealias CardGeometry = (x: CGFloat, y: CGFloat, scale: Double, rotY: Double, rotX: Double, op: Double, shadow: CGFloat, scaleAnchor: UnitPoint, rotAnchor: UnitPoint)

    /// A coverflow "shelf": front cover hugs the left, the rest recede across the width toward
    /// a vanishing point on the right. Covers share a common baseline (bottom-anchored scaling)
    /// and pivot from their leading edge, so they read as records standing in a crate.
    private func fanTransform(_ d: Int, cardSize: CGFloat, width: CGFloat) -> CardGeometry {
        let t = visible > 1 ? Double(d) / Double(visible - 1) : 0   // 0 (front) … 1 (deepest)
        // Covers bunch toward the vanishing point and the tail dissolves.
        let ease = 1 - pow(1 - t, 1.6)
        let leftPad = cardSize * 0.46                               // front card hugs the left edge
        let reach = max(0, width - leftPad - cardSize * 0.2)        // travel to the right edge
        return (
            x: -width / 2 + leftPad + CGFloat(ease) * reach,
            y: -CGFloat(t) * cardSize * 0.03,                       // subtle rise toward the vanishing point
            scale: 1 - t * 0.42,
            rotY: -34 - t * 6,
            rotX: 0,
            op: max(0, 1 - pow(t, 0.85) * 1.2),
            shadow: d == 0 ? 26 : max(3, 14 * (1 - CGFloat(t))),
            scaleAnchor: .bottom,                                   // common baseline → clean shelf line
            rotAnchor: .leading                                     // pivot the left edge → curls into depth
        )
    }
}
