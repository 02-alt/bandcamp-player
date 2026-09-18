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
    @State private var newKind: PlaylistKind = .playlist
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
                if id == AppState.likedSongsID {
                    PlaylistDetail(playlist: state.likedSongsPlaylist)
                } else if let pl = state.playlists.first(where: { $0.id == id }) {
                    PlaylistDetail(playlist: pl)
                }
            }
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        Button { newKind = .playlist; newPlaylistName = ""; newPlaylistShown = true } label: {
                            Label("New playlist", systemImage: "music.note.list")
                        }
                        Button { newKind = .set; newPlaylistName = ""; newPlaylistShown = true } label: {
                            Label("New set", systemImage: "square.grid.2x2")
                        }
                        Divider()
                        // Smart playlists — auto-generated, kept fresh as you listen.
                        Button { state.createSmartPlaylist(.rarelyPlayed) } label: {
                            Label("Rarely played", systemImage: "sparkles")
                        }
                        Menu {
                            let cal = Calendar.current, now = Date()
                            let y = cal.component(.year, from: now), m = cal.component(.month, from: now)
                            Button("This month") { state.createSmartPlaylist(.bestOf(year: y, month: m)) }
                            ForEach(RecapBuilder.years(), id: \.self) { yr in
                                Button("Best of \(String(yr))") { state.createSmartPlaylist(.bestOf(year: yr, month: nil)) }
                            }
                        } label: { Label("Best of…", systemImage: "trophy") }
                    } label: { Image(systemName: "plus") }
                }
            }
            .alert(newKind == .set ? "New Set" : "New Playlist", isPresented: $newPlaylistShown) {
                TextField(newKind == .set ? "Set name" : "Playlist name", text: $newPlaylistName)
                Button("Create") {
                    let name = newPlaylistName.trimmingCharacters(in: .whitespaces)
                    let pl = newKind == .set
                        ? state.createSet(named: name.isEmpty ? "New Set" : name)
                        : state.createPlaylist(named: name.isEmpty ? "New Playlist" : name)
                    state.selectedPlaylistID = pl.id
                }
                Button("Cancel", role: .cancel) { }
            } message: {
                Text(newKind == .set ? "A box of whole albums you flip through." : "Name your playlist.")
            }
        #endif
    }

    #if os(iOS)
    /// Native iOS list: a Radio row on top, then your playlists (swipe to delete, tap to open).
    private var iosRail: some View {
        List {
            Section {
                NavigationLink { RadioView().environment(\.palette, p) } label: {
                    HStack(spacing: Space.s4) {
                        Image(systemName: "antenna.radiowaves.left.and.right")
                            .font(.system(size: 22, weight: .semibold)).foregroundStyle(p.accentInk)
                            .frame(width: 56, height: 56)
                            .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(p.accent))
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Radio").font(.system(size: 17, weight: .semibold)).foregroundStyle(p.text)
                            Text("Moods, stations & endless mixes").font(.system(size: 14)).foregroundStyle(p.muted)
                        }
                        Spacer(minLength: 0)
                    }
                    .padding(.vertical, 4).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .listRowBackground(Color.clear)

                // Liked Songs — individually-liked tracks (distinct from album favourites).
                Button { state.selectedPlaylistID = AppState.likedSongsID } label: {
                    HStack(spacing: Space.s4) {
                        Image(systemName: "heart.fill")
                            .font(.system(size: 22, weight: .semibold)).foregroundStyle(p.accentInk)
                            .frame(width: 56, height: 56)
                            .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(p.accent))
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Liked Songs").font(.system(size: 17, weight: .semibold)).foregroundStyle(p.text)
                            Text("\(state.likedTracks.count) song\(state.likedTracks.count == 1 ? "" : "s")")
                                .font(.system(size: 14)).foregroundStyle(p.muted)
                        }
                        Spacer(minLength: 0)
                        Image(systemName: "chevron.right").font(.system(size: 13, weight: .semibold)).foregroundStyle(p.muted2)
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
                                    HStack(spacing: 5) {
                                        Image(systemName: pl.kind == .set ? "square.grid.2x2" : "music.note.list")
                                            .font(.system(size: 11, weight: .semibold)).foregroundStyle(p.muted)
                                        Text(pl.itemCountLabel)
                                            .font(.system(size: 14)).foregroundStyle(p.muted)
                                    }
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
                        .nativeContextMenu {
                            var items: [AppMenuItem] = []
                            if !pl.isEmpty {
                                items.append(AppMenuItem(title: "Play", systemImage: "play.fill") {
                                    state.playPlaylist(pl, on: player)
                                })
                            }
                            items.append(AppMenuItem(title: "Rename", systemImage: "pencil") {
                                state.renamingPlaylistID = pl.id; state.selectedPlaylistID = pl.id
                            })
                            items.append(.divider())
                            items.append(AppMenuItem(title: "Delete", systemImage: "trash", role: .destructive) {
                                state.deletePlaylist(pl.id)
                            })
                            return items
                        }
                    }
                }
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .task { await state.rebuildSmartPlaylistsIfStale() }
    }
    #endif

    // MARK: Left rail

    private var rail: some View {
        VStack(alignment: .leading, spacing: Space.s3) {
            HStack {
                Text("Playlists").font(.system(size: 18, weight: .bold)).kerning(-0.3)
                Spacer()
                Menu {
                    Button {
                        let pl = state.createPlaylist()
                        state.selectedPlaylistID = pl.id
                        state.renamingPlaylistID = pl.id
                    } label: { Label("New playlist", systemImage: "music.note.list") }
                    Button {
                        let s = state.createSet()
                        state.selectedPlaylistID = s.id
                        state.renamingPlaylistID = s.id
                    } label: { Label("New set", systemImage: "square.grid.2x2") }
                } label: {
                    Image(systemName: "plus").font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(p.text).frame(width: 30, height: 30)
                        .glass(in: Circle(), interactive: true)
                }
                .menuStyle(.button).buttonStyle(.soft).menuIndicator(.hidden)
                .fixedSize().help("New playlist or set")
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
                    HStack(spacing: 4) {
                        Image(systemName: playlist.kind == .set ? "square.grid.2x2" : "music.note.list")
                            .font(.system(size: 9, weight: .semibold)).foregroundStyle(p.muted2)
                        Text(playlist.itemCountLabel)
                            .font(.system(size: 11)).foregroundStyle(p.muted2)
                    }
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
             AppMenuItem(title: playlist.kind == .set ? "Delete set" : "Delete playlist", systemImage: "trash", role: .destructive, holdToConfirm: true) { state.deletePlaylist(playlist.id) }]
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

    /// The virtual Liked Songs list is read-only (edit via the heart on tracks).
    private var isLikedList: Bool { playlist.id == AppState.likedSongsID }
    /// Smart playlists are auto-generated, so they're read-only too.
    private var isReadOnly: Bool { isLikedList || playlist.isSmart }

    #if os(iOS)
    @State private var renameShown = false
    @State private var renameDraft = ""

    var body: some View {
        VStack(alignment: .leading, spacing: Space.s5) {
            iosHeader
            if playlist.isEmpty {
                VStack(spacing: Space.s2) {
                    Text(isLikedList ? "No liked songs yet"
                         : playlist.isSmart ? "Nothing here yet"
                         : playlist.kind == .set ? "This set is empty" : "This playlist is empty")
                        .font(.system(size: 15, weight: .medium)).foregroundStyle(p.muted)
                    Text(isLikedList ? "Tap the heart on any song to save it here."
                         : playlist.isSmart ? "It fills in automatically as you listen."
                         : playlist.kind == .set ? "Long-press an album → “Add to set”." : "Long-press an album → “Add to playlist”.")
                        .font(.system(size: 13)).foregroundStyle(p.muted2)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if playlist.kind == .set {
                SetGrid(playlist: playlist)
            } else {
                trackList
            }
        }
        .padding(.horizontal, Space.s4)
        .padding(.top, Space.s3)
        .navigationTitle(playlist.name)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if playlist.isSmart {
                ToolbarItem(placement: .topBarTrailing) {
                    Button { Task { await state.rebuildSmartPlaylist(playlist.id) } } label: {
                        if state.rebuildingSmart.contains(playlist.id) { ProgressView() }
                        else { Image(systemName: "arrow.clockwise") }
                    }
                    .disabled(state.rebuildingSmart.contains(playlist.id))
                }
            } else if !isLikedList {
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
                        } label: { Label(playlist.kind == .set ? "Delete set" : "Delete playlist", systemImage: "trash") }
                    } label: { Image(systemName: "ellipsis.circle") }
                }
            }
        }
        .alert(playlist.kind == .set ? "Rename Set" : "Rename Playlist", isPresented: $renameShown) {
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
                Text(playlist.itemCountLabel)
                    .font(.system(size: 14)).foregroundStyle(p.muted)
            }
            HStack(spacing: Space.s3) {
                Button { play() } label: {
                    Label("Play", systemImage: "play.fill")
                        .font(.system(size: 16, weight: .bold)).foregroundStyle(p.accentInk)
                        .frame(maxWidth: .infinity).padding(.vertical, 12)
                        .background(Capsule().fill(p.accent))
                }
                .buttonStyle(.plain).disabled(playlist.isEmpty)
                Button {
                    player.shuffle = true
                    play()
                } label: {
                    Label("Shuffle", systemImage: "shuffle")
                        .font(.system(size: 16, weight: .bold)).foregroundStyle(p.text)
                        .frame(maxWidth: .infinity).padding(.vertical, 12)
                        .background(Capsule().fill(p.glassFill))
                        .overlay(Capsule().strokeBorder(p.edgeSoft, lineWidth: 1))
                }
                .buttonStyle(.plain).disabled(playlist.isEmpty)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.top, Space.s2)
    }
    #else
    var body: some View {
        VStack(alignment: .leading, spacing: Space.s5) {
            header
            if playlist.isEmpty {
                VStack(spacing: Space.s2) {
                    Text(playlist.kind == .set ? "This set is empty" : "This playlist is empty")
                        .font(.system(size: 14, weight: .medium)).foregroundStyle(p.muted)
                    Text(playlist.kind == .set ? "Right-click an album → “Add to set”." : "Right-click an album → “Add to playlist”.")
                        .font(.system(size: 12)).foregroundStyle(p.muted2)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if playlist.kind == .set {
                SetGrid(playlist: playlist)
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

    /// Play this record, dispatching to the set or playlist queue builder.
    private func play() {
        if playlist.kind == .set { state.playSet(playlist, on: player) }
        else { state.playPlaylist(playlist, on: player) }
    }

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
                Text(playlist.kind == .set ? "SET" : "PLAYLIST")
                    .font(.system(size: 11, weight: .bold)).kerning(1.5).foregroundStyle(p.muted2)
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
                Text(playlist.itemCountLabel)
                    .font(.system(size: 13)).foregroundStyle(p.muted)

                HStack(spacing: Space.s3) {
                    Button { play() } label: {
                        HStack(spacing: 6) {
                            Image(systemName: "play.fill").font(.system(size: 12))
                            Text("Play").font(.system(size: 13, weight: .bold))
                        }
                        .foregroundStyle(p.accentInk)
                        .padding(.vertical, 9).padding(.horizontal, Space.s5)
                        .background(Capsule().fill(p.accent))
                    }
                    .buttonStyle(.soft).disabled(playlist.isEmpty)

                    Button {
                        player.shuffle = true
                        play()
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
                    .buttonStyle(.soft).disabled(playlist.isEmpty)
                }
                .padding(.top, Space.s2)
            }
            Spacer()
        }
    }
    #endif

    private func playlistTrackMenu(_ i: Int, _ track: PlaylistTrack) -> [AppMenuItem] {
        var items: [AppMenuItem] = [
            AppMenuItem(title: "Play from here", systemImage: "play.fill") {
                state.playPlaylist(playlist, on: player, startAt: i)
            }
        ]
        if let album = state.albums.first(where: { $0.id == track.albumID }) {
            items.append(AppMenuItem(title: "Go to album", systemImage: "square.stack") {
                state.openedAlbumID = album.id
            })
        }
        if isLikedList {
            items.append(.divider())
            items.append(AppMenuItem(title: "Unlike song", systemImage: "heart.slash", role: .destructive) {
                state.unlikeSongs(at: IndexSet(integer: i))
            })
        } else if !isReadOnly && !playlist.isSmart {
            items.append(.divider())
            items.append(AppMenuItem(title: "Remove from playlist", systemImage: "minus.circle", role: .destructive) {
                state.removeFromPlaylist(playlist.id, at: IndexSet(integer: i))
            })
        }
        return items
    }

    private var trackList: some View {
        List {
            ForEach(Array(playlist.tracks.enumerated()), id: \.element.id) { i, track in
                PlaylistTrackRow(index: i, track: track) {
                    state.playPlaylist(playlist, on: player, startAt: i)
                }
                .nativeContextMenu { playlistTrackMenu(i, track) }
                .listRowInsets(EdgeInsets(top: 2, leading: 0, bottom: 2, trailing: 0))
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
            }
            .onMove { from, to in
                guard !isReadOnly else { return }
                state.moveInPlaylist(playlist.id, from: from, to: to)
            }
            .onDelete { offsets in
                if isLikedList { state.unlikeSongs(at: offsets) }
                else if !playlist.isSmart { state.removeFromPlaylist(playlist.id, at: offsets) }
            }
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

// MARK: - Set (vinyl-box) grid

/// A set's detail body: a grid of whole-album covers you flip through, tap to open,
/// drag to reorder, and right-click / long-press to play-from-here or remove.
private struct SetGrid: View {
    let playlist: Playlist
    @EnvironmentObject var state: AppState
    @EnvironmentObject var player: PlayerEngine
    @Environment(\.palette) private var p

    #if os(macOS)
    private let cols = [GridItem(.adaptive(minimum: 130, maximum: 190), spacing: Space.s4)]
    #else
    private let cols = [GridItem(.adaptive(minimum: 108, maximum: 160), spacing: Space.s4)]
    #endif

    var body: some View {
        ScrollView {
            LazyVGrid(columns: cols, alignment: .leading, spacing: Space.s4) {
                ForEach(playlist.albumRefs) { ref in
                    cover(ref)
                }
            }
            .padding(.top, Space.s2)
            .padding(.bottom, Space.s6)
        }
        .scrollIndicators(.hidden)
    }

    @ViewBuilder
    private func cover(_ ref: SetAlbum) -> some View {
        let view = SetCover(ref: ref)
            .contentShape(Rectangle())
            .onTapGesture { state.openedAlbumID = ref.id }
            .draggable(ref.id.uuidString)
            .dropDestination(for: String.self) { items, _ in
                guard let src = items.first,
                      let from = playlist.albumRefs.firstIndex(where: { $0.id.uuidString == src }),
                      let toIdx = playlist.albumRefs.firstIndex(where: { $0.id == ref.id }),
                      from != toIdx else { return false }
                // `.move(to:)` inserts *before* the destination offset.
                state.moveInSet(playlist.id, from: IndexSet(integer: from), to: from < toIdx ? toIdx + 1 : toIdx)
                return true
            }
        #if os(macOS)
        view.appContextMenu { menu(ref) }
        #else
        view.nativeContextMenu { menu(ref) }
        #endif
    }

    private func menu(_ ref: SetAlbum) -> [AppMenuItem] {
        [AppMenuItem(title: "Play from here", systemImage: "play.fill") { state.playSet(playlist, on: player, startAtAlbum: ref.id) },
         AppMenuItem(title: "Open album", systemImage: "square.stack") { state.openedAlbumID = ref.id },
         AppMenuItem(title: "Remove from set", systemImage: "trash", role: .destructive) { state.removeFromSet(playlist.id, albumID: ref.id) }]
    }
}

/// One album spine in a set: a square cover that fills its grid cell, with title/artist below.
private struct SetCover: View {
    let ref: SetAlbum
    @Environment(\.palette) private var p

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            let gradient = LinearGradient(colors: [Color(white: ref.g0), Color(white: ref.g1)],
                                          startPoint: .topLeading, endPoint: .bottomTrailing)
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(gradient)
                .aspectRatio(1, contentMode: .fit)
                .overlay {
                    if let data = ref.artworkData, let img = PlatformImage(data: data) {
                        Image(platformImage: img).resizable().scaledToFill()
                    } else if let url = ref.artworkURL {
                        CachedRemoteImage(url: url) { Color.clear }
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                .shadow(color: .black.opacity(0.35), radius: 8, y: 4)
            Text(ref.title).font(.system(size: 12, weight: .semibold))
                .foregroundStyle(p.text).lineLimit(1)
            Text(ref.artist).font(.system(size: 11))
                .foregroundStyle(p.muted).lineLimit(1)
        }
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

// MARK: - Add-to chooser (bottom sheet on iOS; standard sheet on macOS)

/// "Add to playlist" / "Add to set": a New row plus your existing records of that kind.
/// Tapping any option adds the album and dismisses.
struct AddToChooserSheet: View {
    let chooser: AppState.AddToChooser
    @EnvironmentObject var state: AppState
    @Environment(\.palette) private var p
    @Environment(\.dismiss) private var dismiss

    private var isSet: Bool { chooser.kind == .set }
    private var lists: [Playlist] { state.playlists.filter { $0.kind == chooser.kind } }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Button {
                        let created = isSet ? state.createSet() : state.createPlaylist()
                        add(to: created.id)
                    } label: {
                        HStack(spacing: Space.s4) {
                            Image(systemName: isSet ? "square.grid.2x2" : "music.note.list")
                                .font(.system(size: 20, weight: .semibold)).foregroundStyle(p.accentInk)
                                .frame(width: 56, height: 56)
                                .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(p.accent))
                            Text(isSet ? "New set" : "New playlist")
                                .font(.system(size: 17, weight: .semibold)).foregroundStyle(p.text)
                            Spacer(minLength: 0)
                        }
                        .padding(.vertical, 4).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain).listRowBackground(Color.clear)
                }

                if !lists.isEmpty {
                    Section(isSet ? "Your sets" : "Your playlists") {
                        ForEach(lists) { pl in
                            Button { add(to: pl.id) } label: {
                                HStack(spacing: Space.s4) {
                                    PlaylistMosaic(tracks: pl.coverTracks, side: 56, custom: pl.coverImageData)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(pl.name).font(.system(size: 17, weight: .semibold))
                                            .foregroundStyle(p.text).lineLimit(1)
                                        Text(pl.itemCountLabel).font(.system(size: 14)).foregroundStyle(p.muted)
                                    }
                                    Spacer(minLength: 0)
                                }
                                .padding(.vertical, 4).contentShape(Rectangle())
                            }
                            .buttonStyle(.plain).listRowBackground(Color.clear)
                        }
                    }
                }
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .navigationTitle(isSet ? "Add to set" : "Add to playlist")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) { Button("Cancel") { dismiss() } }
            }
        }
        .presentationDetents([.medium, .large])
        .presentationBackground(p.page)
    }

    private func add(to id: UUID) {
        if isSet { state.addAlbum(chooser.album, toSet: id) }
        else { state.addAlbum(chooser.album, toPlaylist: id) }
        dismiss()
    }
}

#if os(iOS)
/// The Radio screen: a quick library-radio start, a grid of mood stations, and your saved stations.
struct RadioView: View {
    @EnvironmentObject var state: AppState
    @EnvironmentObject var player: PlayerEngine
    @Environment(\.palette) private var p

    private let cols = [GridItem(.flexible(), spacing: Space.s3), GridItem(.flexible(), spacing: Space.s3)]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Space.s6) {
                // Library radio — one tap, endless mix from everything you own.
                Button { state.startLibraryRadio(on: player) } label: {
                    HStack(spacing: Space.s4) {
                        Image(systemName: "antenna.radiowaves.left.and.right")
                            .font(.system(size: 22, weight: .semibold)).foregroundStyle(p.accentInk)
                            .frame(width: 52, height: 52)
                            .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(p.accent))
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Library radio").font(.system(size: 17, weight: .semibold)).foregroundStyle(p.text)
                            Text("Endless mix from your whole library").font(.system(size: 13)).foregroundStyle(p.muted)
                        }
                        Spacer(minLength: 0)
                        Image(systemName: "play.fill").font(.system(size: 15)).foregroundStyle(p.muted2)
                    }
                    .padding(Space.s4)
                    .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(p.glassFill))
                    .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(p.edgeSoft, lineWidth: 1))
                }.buttonStyle(.plain)

                // Now-playing station: save it.
                if state.radioActive, let label = state.currentRadioLabel {
                    HStack(spacing: Space.s3) {
                        Image(systemName: "dot.radiowaves.left.and.right").foregroundStyle(p.accent)
                        Text("Playing: \(label)").font(.system(size: 14, weight: .semibold)).foregroundStyle(p.text).lineLimit(1)
                        Spacer(minLength: 0)
                        Button { state.saveCurrentRadio() } label: {
                            Label(state.isCurrentRadioSaved ? "Saved" : "Save", systemImage: state.isCurrentRadioSaved ? "checkmark" : "plus")
                                .font(.system(size: 13, weight: .semibold))
                        }.buttonStyle(.soft).disabled(state.isCurrentRadioSaved)
                    }
                    .padding(.horizontal, Space.s2)
                }

                // Saved stations.
                if !state.savedRadios.isEmpty {
                    VStack(alignment: .leading, spacing: Space.s3) {
                        Text("YOUR STATIONS").font(.system(size: 11, weight: .bold)).kerning(1).foregroundStyle(p.muted2)
                        ForEach(state.savedRadios) { r in
                            Button { state.playSavedRadio(r, on: player) } label: {
                                HStack(spacing: Space.s3) {
                                    Image(systemName: r.seed.icon).font(.system(size: 16))
                                        .foregroundStyle(p.text).frame(width: 44, height: 44)
                                        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(p.glassFill))
                                    VStack(alignment: .leading, spacing: 1) {
                                        Text(r.name).font(.system(size: 15, weight: .semibold)).foregroundStyle(p.text).lineLimit(1)
                                        Text(r.seed.kindLabel).font(.system(size: 12)).foregroundStyle(p.muted)
                                    }
                                    Spacer(minLength: 0)
                                    if state.radioStarting == r.seed { ProgressView() }
                                    else { Image(systemName: "play.fill").font(.system(size: 13)).foregroundStyle(p.muted2) }
                                }
                                .padding(.vertical, 4).contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .contextMenu {
                                Button { state.playSavedRadio(r, on: player) } label: { Label("Play", systemImage: "play.fill") }
                                Divider()
                                Button(role: .destructive) { state.deleteSavedRadio(r.id) } label: { Label("Delete", systemImage: "trash") }
                            }
                        }
                    }
                }

                // Mood stations.
                VStack(alignment: .leading, spacing: Space.s3) {
                    Text("MOODS").font(.system(size: 11, weight: .bold)).kerning(1).foregroundStyle(p.muted2)
                    LazyVGrid(columns: cols, spacing: Space.s3) {
                        ForEach(Mood.allCases) { mood in
                            Button { state.startRadioForMood(mood, on: player) } label: {
                                HStack(spacing: Space.s3) {
                                    Image(systemName: mood.symbol).font(.system(size: 18)).foregroundStyle(p.accent)
                                        .frame(width: 26)
                                    Text(mood.label).font(.system(size: 15, weight: .semibold)).foregroundStyle(p.text)
                                        .lineLimit(1)
                                    Spacer(minLength: 0)
                                    if state.radioStarting == .mood(mood) { ProgressView().controlSize(.small) }
                                }
                                .padding(.vertical, 14).padding(.horizontal, Space.s4)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(p.glassFill))
                                .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(p.edgeSoft, lineWidth: 1))
                            }.buttonStyle(.plain)
                        }
                    }
                }
            }
            .padding(Space.s4)
        }
        .scrollContentBackground(.hidden)
        .navigationTitle("Radio")
        .navigationBarTitleDisplayMode(.inline)
        .tint(p.accent)
    }
}
#endif
