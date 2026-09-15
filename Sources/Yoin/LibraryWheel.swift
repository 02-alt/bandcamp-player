#if os(iOS)
import SwiftUI

/// iOS Library: a vertical "cover wheel". Album covers scroll vertically with the
/// centered one enlarged and in focus (square covers), the rest shrinking and fading
/// toward the edges. The centered album's info + Play sit below.
struct LibraryWheel: View {
    @EnvironmentObject var state: AppState
    @EnvironmentObject var player: PlayerEngine
    @Environment(\.palette) private var p

    @State private var centeredID: UUID?

    private var albums: [Album] { state.visibleAlbums }
    private var centered: Album? {
        albums.first { $0.id == centeredID } ?? albums.first
    }

    var body: some View {
        VStack(spacing: 0) {
            FilterChips()
                .padding(.horizontal, Space.s4)
                .padding(.bottom, Space.s2)

            GeometryReader { geo in
                let big = min(geo.size.width * 0.52, geo.size.height * 0.38)
                ScrollView(.vertical) {
                    // Steep scale falloff so the centred cover is clearly the focus, with
                    // neighbours shrinking + tilting away like a turning wheel.
                    LazyVStack(spacing: -big * 0.16) {
                        ForEach(albums) { album in
                            cover(album, side: big, focused: album.id == centeredID)
                                .scrollTransition(.interactive, axis: .vertical) { content, phase in
                                    let v = Double(phase.value)          // -1 (top) … 0 (centre) … 1 (bottom)
                                    let d = min(abs(v), 1)
                                    return content
                                        .scaleEffect(1 - d * 0.44)
                                        .rotation3DEffect(.degrees(v * 46),
                                                          axis: (x: 1, y: 0, z: 0),
                                                          anchor: .center, perspective: 0.6)
                                        .opacity(1 - d * 0.45)
                                }
                                .zIndex(album.id == centeredID ? 1 : 0)   // centred cover on top
                                .id(album.id)
                        }
                    }
                    .scrollTargetLayout()
                    // Top/bottom padding so the first and last covers can reach the centre.
                    .padding(.vertical, geo.size.height / 2 - big / 2)
                }
                .scrollTargetBehavior(.viewAligned)
                .scrollPosition(id: $centeredID, anchor: .center)
                .scrollIndicators(.hidden)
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

    private func cover(_ album: Album, side: CGFloat, focused: Bool) -> some View {
        Button { state.openedAlbumID = album.id } label: {
            AlbumArt(album: album, corner: 16)
                .frame(width: side, height: side)
                .overlay(
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .strokeBorder(.white.opacity(focused ? 0.9 : 0), lineWidth: 2)
                )
                .shadow(color: .black.opacity(focused ? 0.6 : 0.35),
                        radius: focused ? 30 : 16, y: focused ? 18 : 10)
        }
        .buttonStyle(.plain)
        .appContextMenu { albumMenuItems(for: album, state: state, player: player) }
    }
}
#endif
