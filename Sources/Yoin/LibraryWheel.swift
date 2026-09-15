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
                let big = min(geo.size.width * 0.42, geo.size.height * 0.32)
                ScrollView(.vertical) {
                    // Slight overlap + shrinking neighbours so 2–3 covers peek above/below.
                    LazyVStack(spacing: -big * 0.12) {
                        ForEach(albums) { album in
                            cover(album, side: big)
                                .scrollTransition(.interactive, axis: .vertical) { content, phase in
                                    let v = Double(phase.value)          // -1 (top) … 0 (centre) … 1 (bottom)
                                    let d = min(abs(v), 1)
                                    return content
                                        .scaleEffect(1 - d * 0.32)
                                        .rotation3DEffect(.degrees(v * 52),
                                                          axis: (x: 1, y: 0, z: 0),
                                                          anchor: .center, perspective: 0.55)
                                        .opacity(1 - d * 0.55)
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
                info(album)
                    .padding(.horizontal, Space.s5)
                    .padding(.bottom, Space.s3)
            }
        }
    }

    private func cover(_ album: Album, side: CGFloat) -> some View {
        Button { state.openedAlbumID = album.id } label: {
            AlbumArt(album: album, corner: 16)
                .frame(width: side, height: side)
                .shadow(color: .black.opacity(0.45), radius: 24, y: 14)
        }
        .buttonStyle(.plain)
        .appContextMenu { albumMenuItems(for: album, state: state, player: player) }
    }

    private func info(_ album: Album) -> some View {
        HStack(spacing: Space.s4) {
            VStack(alignment: .leading, spacing: 2) {
                Text(album.title).font(.system(size: 19, weight: .bold)).kerning(-0.3)
                    .lineLimit(1).foregroundStyle(p.text)
                Text(album.artist).font(.system(size: 14))
                    .lineLimit(1).foregroundStyle(p.muted)
            }
            Spacer(minLength: Space.s3)

            Button { state.toggleFavourite(album.id) } label: {
                Image(systemName: album.isFavourite ? "heart.fill" : "heart")
                    .font(.system(size: 17)).foregroundStyle(album.isFavourite ? p.text : p.muted)
                    .symbolEffect(.bounce, value: album.isFavourite)
            }.buttonStyle(.plain)

            Button { state.play(album, on: player) } label: {
                Image(systemName: "play.fill").font(.system(size: 17))
                    .foregroundStyle(p.accentInk)
                    .frame(width: 52, height: 52)
                    .background(Circle().fill(p.accent))
            }
            .buttonStyle(.plain)
            .disabled(!album.isPlayable)
        }
        .animation(.easeOut(duration: 0.2), value: album.id)
    }
}
#endif
