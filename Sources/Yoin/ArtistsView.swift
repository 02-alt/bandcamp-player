import SwiftUI

struct ArtistsView: View {
    @EnvironmentObject var state: AppState
    @EnvironmentObject var player: PlayerEngine
    @Environment(\.palette) private var p

    private struct Artist: Identifiable {
        let id: String
        var name: String { id }
        let cover: Album
        let count: Int
    }

    private var artists: [Artist] {
        let groups = Dictionary(grouping: state.albums, by: \.artist)
        return groups.map { name, albums in
            Artist(id: name, cover: albums[0], count: albums.count)
        }
        .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    private let columns = [GridItem(.adaptive(minimum: 150), spacing: Space.s6)]

    private func artistMenu(_ name: String) -> [AppMenuItem] {
        let playable = state.albums.filter {
            $0.artist.localizedCaseInsensitiveCompare(name) == .orderedSame && $0.isPlayable
        }
        var items: [AppMenuItem] = []
        if !playable.isEmpty {
            items.append(AppMenuItem(title: "Play all", systemImage: "play.fill") { playArtist(playable, shuffled: false) })
            items.append(AppMenuItem(title: "Shuffle", systemImage: "shuffle") { playArtist(playable, shuffled: true) })
        }
        items.append(AppMenuItem(title: "Artist radio", systemImage: "antenna.radiowaves.left.and.right") {
            state.startRadioForArtist(name, on: player)
        })
        items.append(.divider())
        items.append(AppMenuItem(title: "Go to artist", systemImage: "music.mic") { state.openedArtist = name })
        return items
    }

    /// Play (or shuffle) every playable album by an artist: the first plays, the rest queue up.
    private func playArtist(_ albums: [Album], shuffled: Bool) {
        guard let first = albums.first else { return }
        player.shuffle = shuffled
        state.play(first, on: player)
        for a in albums.dropFirst() { state.addAlbumToQueue(a, on: player) }
    }

    var body: some View {
        ScrollView {
            LazyVGrid(columns: columns, alignment: .leading, spacing: Space.s6) {
                ForEach(artists) { artist in
                    let tile = VStack(spacing: Space.s3) {
                        AlbumArt(album: artist.cover, corner: 500)
                            .aspectRatio(1, contentMode: .fit)
                            .clipShape(Circle())
                            .shadow(color: .black.opacity(0.3), radius: 14, y: 10)
                        VStack(spacing: 2) {
                            Text(artist.name).font(.system(size: 13, weight: .semibold)).lineLimit(1)
                            Text("\(artist.count) album\(artist.count == 1 ? "" : "s")")
                                .font(.system(size: 12)).foregroundStyle(p.muted)
                        }
                    }
                    #if os(iOS)
                    Button { state.openedArtist = artist.name } label: { tile }
                        .buttonStyle(.soft(hover: 1.0, press: Press.large, brighten: 0))
                        .nativeContextMenu { artistMenu(artist.name) }
                    #else
                    tile
                    #endif
                }
            }
            .padding(.top, Space.s2)
        }
        .scrollIndicators(.hidden)
    }
}
