import SwiftUI
import UniformTypeIdentifiers

/// The Playlists screen: a rail of playlists on the left, the selected playlist's
/// ordered tracks (drag to reorder, swipe/⌫ to remove) on the right.
struct PlaylistsView: View {
    @EnvironmentObject var state: AppState
    @EnvironmentObject var player: PlayerEngine
    @Environment(\.palette) private var p

    private var selected: Playlist? {
        state.playlists.first { $0.id == state.selectedPlaylistID } ?? state.playlists.first
    }

    #if os(iOS)
    @State private var newPlaylistShown = false
    @State private var newPlaylistName = ""
    #endif

    var body: some View {
        #if os(macOS)
        HStack(spacing: 0) {
            rail
                .frame(width: 260)
            Divider().overlay(p.edgeSoft)
            Group {
                if let pl = selected {
                    PlaylistDetail(playlist: pl)
                } else {
                    emptyDetail
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .onAppear {
            if state.selectedPlaylistID == nil { state.selectedPlaylistID = state.playlists.first?.id }
        }
        #else
        // iOS: single column — a native list; tapping a row pushes its detail.
        iosRail
            .navigationDestination(item: $state.selectedPlaylistID) { id in
                if let pl = state.playlists.first(where: { $0.id == id }) {
                    PlaylistDetail(playlist: pl)
                }
            }
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button { newPlaylistName = ""; newPlaylistShown = true } label: {
                        Image(systemName: "plus")
                    }
                }
            }
            .alert("New Playlist", isPresented: $newPlaylistShown) {
                TextField("Playlist name", text: $newPlaylistName)
                Button("Create") {
                    let name = newPlaylistName.trimmingCharacters(in: .whitespaces)
                    let pl = state.createPlaylist(named: name.isEmpty ? "New Playlist" : name)
                    state.selectedPlaylistID = pl.id
                }
                Button("Cancel", role: .cancel) { }
            } message: { Text("Name your playlist.") }
        #endif
    }

    #if os(iOS)
    /// Native iOS list: a Radio row on top, then your playlists (swipe to delete, tap to open).
    private var iosRail: some View {
        List {
            Section {
                Button { state.startLibraryRadio(on: player) } label: {
                    HStack(spacing: Space.s4) {
                        Image(systemName: "antenna.radiowaves.left.and.right")
                            .font(.system(size: 22, weight: .semibold)).foregroundStyle(p.accentInk)
                            .frame(width: 56, height: 56)
                            .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(p.accent))
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Radio").font(.system(size: 17, weight: .semibold)).foregroundStyle(p.text)
                            Text("Endless mix from your library").font(.system(size: 14)).foregroundStyle(p.muted)
                        }
                        Spacer(minLength: 0)
                        Image(systemName: "play.fill").font(.system(size: 15)).foregroundStyle(p.muted2)
                    }
                    .padding(.vertical, 4).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .listRowBackground(Color.clear)
            }

            if state.playlists.isEmpty {
                Section {
                    Text("No playlists yet. Tap ✚ to create one, or long-press any album and choose “Add to playlist”.")
                        .font(.system(size: 14)).foregroundStyle(p.muted)
                        .listRowBackground(Color.clear)
                }
            } else {
                Section("Playlists") {
                    ForEach(state.playlists) { pl in
                        Button { state.selectedPlaylistID = pl.id } label: {
                            HStack(spacing: Space.s4) {
                                PlaylistMosaic(tracks: pl.coverTracks, side: 56, custom: pl.coverImageData)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(pl.name).font(.system(size: 17, weight: .semibold))
                                        .foregroundStyle(p.text).lineLimit(1)
                                    Text("\(pl.tracks.count) track\(pl.tracks.count == 1 ? "" : "s")")
                                        .font(.system(size: 14)).foregroundStyle(p.muted)
                                }
                                Spacer(minLength: 0)
                                Image(systemName: "chevron.right").font(.system(size: 13, weight: .semibold))
                                    .foregroundStyle(p.muted2)
                            }
                            .padding(.vertical, 4)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .listRowBackground(Color.clear)
                        .swipeActions(edge: .trailing) {
                            Button(role: .destructive) { state.deletePlaylist(pl.id) } label: {
                                Label("Delete", systemImage: "trash")
                            }
                        }
                    }
                }
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }
    #endif

    // MARK: Left rail

    private var rail: some View {
        VStack(alignment: .leading, spacing: Space.s3) {
            HStack {
                Text("Playlists").font(.system(size: 18, weight: .bold)).kerning(-0.3)
                Spacer()
                Button {
                    let pl = state.createPlaylist()
                    state.selectedPlaylistID = pl.id
                    state.renamingPlaylistID = pl.id
                } label: {
                    Image(systemName: "plus").font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(p.text).frame(width: 30, height: 30)
                        .glass(in: Circle(), interactive: true)
                }.buttonStyle(.soft).help("New playlist")
            }
            .padding(.horizontal, Space.s2)

            if state.playlists.isEmpty {
                #if os(macOS)
                let gesture = "Right-click"
                #else
                let gesture = "Long-press"
                #endif
                Text("No playlists yet.\n\(gesture) any album →\n“Add to playlist”.")
                    .font(.system(size: 12)).foregroundStyle(p.muted2)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, Space.s2).padding(.top, Space.s3)
                Spacer()
            } else {
                ScrollView {
                    VStack(spacing: 2) {
                        ForEach(state.playlists) { pl in
                            PlaylistRailRow(playlist: pl,
                                            selected: pl.id == (selected?.id))
                        }
                    }
                }
                .scrollIndicators(.hidden)
            }
        }
        .padding(Space.s4)
    }

    private var emptyDetail: some View {
        VStack(spacing: Space.s3) {
            Image(systemName: "music.note.list").font(.system(size: 34)).foregroundStyle(p.muted2)
            Text("Create a playlist to get started")
                .font(.system(size: 14, weight: .medium)).foregroundStyle(p.muted)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

// MARK: - Rail row

private struct PlaylistRailRow: View {
    let playlist: Playlist
    let selected: Bool
    @EnvironmentObject var state: AppState
    @Environment(\.palette) private var p
    @State private var hovering = false

    var body: some View {
        Button { state.selectedPlaylistID = playlist.id } label: {
            HStack(spacing: Space.s3) {
                PlaylistMosaic(tracks: playlist.coverTracks, side: 40, custom: playlist.coverImageData)
                VStack(alignment: .leading, spacing: 1) {
                    Text(playlist.name).font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(p.text).lineLimit(1)
                    Text("\(playlist.tracks.count) track\(playlist.tracks.count == 1 ? "" : "s")")
                        .font(.system(size: 11)).foregroundStyle(p.muted2)
                }
                Spacer(minLength: 0)
            }
            .padding(.vertical, 6).padding(.horizontal, Space.s2)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(p.glassFill).opacity(selected ? 1 : (hovering ? 0.5 : 0)))
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(selected ? p.edge : .clear, lineWidth: 1))
            .contentShape(Rectangle())
        }
        .buttonStyle(.soft(hover: 1.0, press: 0.98, brighten: 0))
        .onHover { hovering = $0 }
        .appContextMenu {
            [AppMenuItem(title: "Rename", systemImage: "pencil") { state.renamingPlaylistID = playlist.id; state.selectedPlaylistID = playlist.id },
             AppMenuItem(title: "Delete playlist", systemImage: "trash", role: .destructive, holdToConfirm: true) { state.deletePlaylist(playlist.id) }]
        }
    }
}

// MARK: - Detail pane

/// Wraps a picked image for the cover crop sheet so `.sheet(item:)` always has content.
private struct CoverCropRequest: Identifiable {
    let id = UUID()
    let image: PlatformImage
}

private struct PlaylistDetail: View {
    let playlist: Playlist
    @EnvironmentObject var state: AppState
    @EnvironmentObject var player: PlayerEngine
    @Environment(\.palette) private var p
    @State private var coverCrop: CoverCropRequest?
    @State private var pickingCover = false

    #if os(macOS)
    @FocusState private var nameFocused: Bool
    @State private var draftName = ""
    private var isRenaming: Bool { state.renamingPlaylistID == playlist.id }
    #endif

    #if os(iOS)
    @State private var renameShown = false
    @State private var renameDraft = ""

    var body: some View {
        VStack(alignment: .leading, spacing: Space.s5) {
            iosHeader
            if playlist.tracks.isEmpty {
                VStack(spacing: Space.s2) {
                    Text("This playlist is empty").font(.system(size: 15, weight: .medium)).foregroundStyle(p.muted)
                    Text("Long-press an album → “Add to playlist”.").font(.system(size: 13)).foregroundStyle(p.muted2)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                trackList
            }
        }
        .padding(.horizontal, Space.s4)
        .padding(.top, Space.s3)
        .navigationTitle(playlist.name)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Button { renameDraft = playlist.name; renameShown = true } label: {
                        Label("Rename", systemImage: "pencil")
                    }
                    Button { pickCover() } label: { Label("Change cover…", systemImage: "photo") }
                    if playlist.coverImageData != nil {
                        Button { state.setPlaylistCover(playlist.id, data: nil) } label: {
                            Label("Remove custom cover", systemImage: "photo.badge.arrow.down")
                        }
                    }
                    Divider()
                    Button(role: .destructive) {
                        state.deletePlaylist(playlist.id); state.selectedPlaylistID = nil
                    } label: { Label("Delete playlist", systemImage: "trash") }
                } label: { Image(systemName: "ellipsis.circle") }
            }
        }
        .alert("Rename Playlist", isPresented: $renameShown) {
            TextField("Playlist name", text: $renameDraft)
            Button("Save") {
                let n = renameDraft.trimmingCharacters(in: .whitespaces)
                if !n.isEmpty { state.renamePlaylist(playlist.id, to: n) }
            }
            Button("Cancel", role: .cancel) { }
        }
        .sheet(item: $coverCrop) { req in
            ProfileCropSheet(image: req.image, square: true, title: "Crop cover",
                             onCancel: { coverCrop = nil },
                             onCrop: { data in
                state.setPlaylistCover(playlist.id, data: data)
                coverCrop = nil
            })
            .environment(\.palette, p)
        }
        .fileImporter(isPresented: $pickingCover, allowedContentTypes: [.image]) { result in
            guard case let .success(url) = result else { return }
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            if let img = PlatformImage.load(contentsOf: url) {
                coverCrop = CoverCropRequest(image: img)
            }
        }
    }

    /// Apple Music-style vertical header: centred cover, name, count, then Play / Shuffle.
    private var iosHeader: some View {
        VStack(spacing: Space.s4) {
            PlaylistMosaic(tracks: playlist.coverTracks, side: 200, custom: playlist.coverImageData)
                .clipShape(RoundedRectangle(cornerRadius: Radius.card, style: .continuous))
                .shadow(color: .black.opacity(0.4), radius: 20, y: 10)
                .onTapGesture { pickCover() }
            VStack(spacing: 4) {
                Text(playlist.name).font(.system(size: 24, weight: .bold)).kerning(-0.4)
                    .foregroundStyle(p.text).multilineTextAlignment(.center).lineLimit(2)
                Text("\(playlist.tracks.count) track\(playlist.tracks.count == 1 ? "" : "s")")
                    .font(.system(size: 14)).foregroundStyle(p.muted)
            }
            HStack(spacing: Space.s3) {
                Button { state.playPlaylist(playlist, on: player) } label: {
                    Label("Play", systemImage: "play.fill")
                        .font(.system(size: 16, weight: .bold)).foregroundStyle(p.accentInk)
                        .frame(maxWidth: .infinity).padding(.vertical, 12)
                        .background(Capsule().fill(p.accent))
                }
                .buttonStyle(.plain).disabled(playlist.tracks.isEmpty)
                Button {
                    player.shuffle = true
                    state.playPlaylist(playlist, on: player)
                } label: {
                    Label("Shuffle", systemImage: "shuffle")
                        .font(.system(size: 16, weight: .bold)).foregroundStyle(p.text)
                        .frame(maxWidth: .infinity).padding(.vertical, 12)
                        .background(Capsule().fill(p.glassFill))
                        .overlay(Capsule().strokeBorder(p.edgeSoft, lineWidth: 1))
                }
                .buttonStyle(.plain).disabled(playlist.tracks.isEmpty)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.top, Space.s2)
    }
    #else
    var body: some View {
        VStack(alignment: .leading, spacing: Space.s5) {
            header
            if playlist.tracks.isEmpty {
                VStack(spacing: Space.s2) {
                    Text("This playlist is empty").font(.system(size: 14, weight: .medium)).foregroundStyle(p.muted)
                    Text("Right-click an album → “Add to playlist”.").font(.system(size: 12)).foregroundStyle(p.muted2)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                trackList
            }
        }
        .padding(Space.s6)
        .sheet(item: $coverCrop) { req in
            ProfileCropSheet(image: req.image, square: true, title: "Crop cover",
                             onCancel: { coverCrop = nil },
                             onCrop: { data in
                state.setPlaylistCover(playlist.id, data: data)
                coverCrop = nil
            })
            .environment(\.palette, p)
        }
        .fileImporter(isPresented: $pickingCover, allowedContentTypes: [.image]) { result in
            guard case let .success(url) = result else { return }
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            if let img = PlatformImage.load(contentsOf: url) {
                coverCrop = CoverCropRequest(image: img)
            }
        }
    }
    #endif

    private func pickCover() { pickingCover = true }

    #if os(macOS)
    private var header: some View {
        HStack(alignment: .bottom, spacing: Space.s5) {
            PlaylistMosaic(tracks: playlist.coverTracks, side: 116, custom: playlist.coverImageData)
                .clipShape(RoundedRectangle(cornerRadius: Radius.sm, style: .continuous))
                .shadow(color: .black.opacity(0.4), radius: 16, y: 8)
                .overlay(alignment: .bottomTrailing) {
                    Button { pickCover() } label: {
                        Image(systemName: "camera.fill").font(.system(size: 11))
                            .foregroundStyle(p.accentInk)
                            .frame(width: 26, height: 26)
                            .background(Circle().fill(p.accent))
                            .overlay(Circle().strokeBorder(p.page, lineWidth: 2))
                    }
                    .buttonStyle(.soft).offset(x: 4, y: 4)
                    .help("Change cover")
                }
                .contextMenu {
                    Button("Change cover…") { pickCover() }
                    if playlist.coverImageData != nil {
                        Button("Remove custom cover") { state.setPlaylistCover(playlist.id, data: nil) }
                    }
                }
            VStack(alignment: .leading, spacing: Space.s2) {
                Text("PLAYLIST").font(.system(size: 11, weight: .bold)).kerning(1.5).foregroundStyle(p.muted2)
                if isRenaming {
                    TextField("Playlist name", text: $draftName)
                        .textFieldStyle(.plain)
                        .font(.system(size: 30, weight: .bold)).kerning(-0.5)
                        .foregroundStyle(p.text)
                        .focused($nameFocused)
                        .onSubmit { commitName() }
                        .onAppear { draftName = playlist.name; nameFocused = true }
                        .onChange(of: nameFocused) { _, focused in if !focused { commitName() } }
                } else {
                    Text(playlist.name).font(.system(size: 30, weight: .bold)).kerning(-0.5)
                        .foregroundStyle(p.text).lineLimit(2)
                        .onTapGesture(count: 2) { state.renamingPlaylistID = playlist.id }
                }
                Text("\(playlist.tracks.count) track\(playlist.tracks.count == 1 ? "" : "s")")
                    .font(.system(size: 13)).foregroundStyle(p.muted)

                HStack(spacing: Space.s3) {
                    Button { state.playPlaylist(playlist, on: player) } label: {
                        HStack(spacing: 6) {
                            Image(systemName: "play.fill").font(.system(size: 12))
                            Text("Play").font(.system(size: 13, weight: .bold))
                        }
                        .foregroundStyle(p.accentInk)
                        .padding(.vertical, 9).padding(.horizontal, Space.s5)
                        .background(Capsule().fill(p.accent))
                    }
                    .buttonStyle(.soft).disabled(playlist.tracks.isEmpty)

                    Button {
                        player.shuffle = true
                        state.playPlaylist(playlist, on: player)
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: "shuffle").font(.system(size: 12))
                            Text("Shuffle").font(.system(size: 13, weight: .bold))
                        }
                        .foregroundStyle(p.muted)
                        .padding(.vertical, 9).padding(.horizontal, Space.s4)
                        .background(Capsule().fill(p.glassFill))
                        .overlay(Capsule().strokeBorder(p.edgeSoft, lineWidth: 1))
                    }
                    .buttonStyle(.soft).disabled(playlist.tracks.isEmpty)
                }
                .padding(.top, Space.s2)
            }
            Spacer()
        }
    }
    #endif

    private var trackList: some View {
        List {
            ForEach(Array(playlist.tracks.enumerated()), id: \.element.id) { i, track in
                PlaylistTrackRow(index: i, track: track) {
                    state.playPlaylist(playlist, on: player, startAt: i)
                }
                .listRowInsets(EdgeInsets(top: 2, leading: 0, bottom: 2, trailing: 0))
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
            }
            .onMove { from, to in state.moveInPlaylist(playlist.id, from: from, to: to) }
            .onDelete { offsets in state.removeFromPlaylist(playlist.id, at: offsets) }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .scrollIndicators(.hidden)
    }

    #if os(macOS)
    private func commitName() {
        if !draftName.trimmingCharacters(in: .whitespaces).isEmpty {
            state.renamePlaylist(playlist.id, to: draftName)
        }
        state.renamingPlaylistID = nil
    }
    #endif
}

private struct PlaylistTrackRow: View {
    let index: Int
    let track: PlaylistTrack
    let onPlay: () -> Void
    @Environment(\.palette) private var p
    @State private var hovering = false

    var body: some View {
        Button(action: onPlay) {
            HStack(spacing: Space.s3) {
                ZStack {
                    Text("\(index + 1)").font(.system(size: 12, design: .monospaced))
                        .foregroundStyle(p.muted2).opacity(hovering ? 0 : 1)
                    Image(systemName: "play.fill").font(.system(size: 11))
                        .foregroundStyle(p.text).opacity(hovering ? 1 : 0)
                }
                .frame(width: 22)
                PlaylistMosaic(tracks: [track], side: 34)
                VStack(alignment: .leading, spacing: 1) {
                    Text(track.title).font(.system(size: 13, weight: .medium))
                        .foregroundStyle(p.text).lineLimit(1)
                    Text("\(track.artist) · \(track.albumTitle)")
                        .font(.system(size: 11)).foregroundStyle(p.muted).lineLimit(1)
                }
                Spacer(minLength: 0)
            }
            .padding(.vertical, 5).padding(.horizontal, Space.s2)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(p.glassFill).opacity(hovering ? 1 : 0))
            .contentShape(Rectangle())
        }
        .buttonStyle(.soft(hover: 1.0, press: 0.98, brighten: 0))
        .onHover { hovering = $0 }
    }
}

// MARK: - Cover mosaic

/// A stacked 1–4 cover mosaic that stands in for a playlist's artwork.
struct PlaylistMosaic: View {
    let tracks: [PlaylistTrack]
    let side: CGFloat
    var custom: Data? = nil
    @Environment(\.palette) private var p

    var body: some View {
        let covers = Array(tracks.prefix(4))
        RoundedRectangle(cornerRadius: 6, style: .continuous)
            .fill(p.glassFill)
            .frame(width: side, height: side)
            .overlay {
                if let custom, let img = PlatformImage(data: custom) {
                    Image(platformImage: img).resizable().scaledToFill().frame(width: side, height: side)
                } else if covers.isEmpty {
                    Image(systemName: "music.note").font(.system(size: side * 0.34)).foregroundStyle(p.muted2)
                } else if covers.count < 4 {
                    cover(covers[0])
                } else {
                    let cols = [GridItem(.fixed(side / 2), spacing: 0), GridItem(.fixed(side / 2), spacing: 0)]
                    LazyVGrid(columns: cols, spacing: 0) {
                        ForEach(covers) { t in cover(t).frame(width: side / 2, height: side / 2) }
                    }
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
    }

    @ViewBuilder
    private func cover(_ t: PlaylistTrack) -> some View {
        let gradient = LinearGradient(colors: [Color(white: t.g0), Color(white: t.g1)],
                                      startPoint: .topLeading, endPoint: .bottomTrailing)
        Rectangle().fill(gradient)
            .overlay {
                if let data = t.artworkData, let img = PlatformImage(data: data) {
                    Image(platformImage: img).resizable().scaledToFill()
                } else if let url = t.artworkURL {
                    CachedRemoteImage(url: url) { Color.clear }
                }
            }
            .clipped()
    }
}
