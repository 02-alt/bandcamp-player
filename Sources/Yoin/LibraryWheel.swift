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
    /// The album actually nearest the geometric centre (from live layout), which can differ
    /// from `scrollPosition`'s idea of centre by a slot — used for the front-most z + info.
    @State private var focusID: UUID?

    private var albums: [Album] { state.visibleAlbums }
    private var centered: Album? {
        albums.first { $0.id == focusID } ?? albums.first { $0.id == centeredID } ?? albums.first
    }

    private struct FocusEntry: Equatable { let id: UUID; let d: CGFloat }
    private struct FocusKey: PreferenceKey {
        static let defaultValue: [FocusEntry] = []
        static func reduce(value: inout [FocusEntry], nextValue: () -> [FocusEntry]) { value += nextValue() }
    }

    var body: some View {
        VStack(spacing: 0) {
            FilterChips()
                .padding(.horizontal, Space.s4)
                .padding(.bottom, Space.s2)

            GeometryReader { geo in
                let big = min(geo.size.width * 0.62, geo.size.height * 0.46)
                let slot = big * 0.4          // pitch: covers overlap into a column, focus stays on top
                let centerY = geo.size.height / 2
                ScrollView(.vertical) {
                    LazyVStack(spacing: 0) {
                        ForEach(albums) { album in
                            GeometryReader { ig in
                                // Distance of this slot's centre from the viewport centre,
                                // normalised over the half-height. Drives a true cylinder:
                                // covers rotate toward edge-on (foreshorten to thin strips)
                                // the further they are from the centre.
                                let dist = (ig.frame(in: .named("wheel")).midY - centerY) / centerY
                                let d = min(abs(dist), 1)
                                cover(album, side: big, focused: album.id == focusID)
                                    .rotation3DEffect(.degrees(max(-85, min(85, dist * 135))),
                                                      axis: (x: 1, y: 0, z: 0),
                                                      anchor: .center, perspective: 0.5)
                                    .scaleEffect(1 - d * 0.18)
                                    .opacity(1 - d * 0.3)
                                    .frame(width: geo.size.width, height: slot)
                                    .preference(key: FocusKey.self, value: [FocusEntry(id: album.id, d: abs(dist))])
                            }
                            .frame(height: slot)
                            // The cover nearest the centre must sit in front so the covers just
                            // above/below (which overlap it) tuck behind instead of hiding it.
                            .zIndex(album.id == focusID ? 1 : 0)
                            .id(album.id)
                        }
                    }
                    .scrollTargetLayout()
                    // Padding so the first and last covers can reach the centre.
                    .padding(.vertical, centerY - slot / 2)
                }
                .coordinateSpace(name: "wheel")
                .scrollTargetBehavior(.viewAligned)
                .scrollPosition(id: $centeredID, anchor: .center)
                .scrollIndicators(.hidden)
                .scrollClipDisabled()
                .onPreferenceChange(FocusKey.self) { entries in
                    let id = entries.min(by: { $0.d < $1.d })?.id
                    if id != focusID { focusID = id }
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
