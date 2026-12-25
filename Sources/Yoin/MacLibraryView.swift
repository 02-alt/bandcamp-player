#if os(iOS)
import SwiftUI

/// The Mac's library on the phone: its albums as the Library's cover grid, each marked with where
/// it stands here (↓ Get · ✓ on iPhone · Streaming only · Newer on Mac), and its playlists.
/// Searchable; Select picks several to download at once.
struct MacLibraryView: View {
    let mac: NearbyMac
    @EnvironmentObject var state: AppState
    @ObservedObject var transfer = MacTransfer.shared
    @Environment(\.palette) private var p
    @Environment(\.pageMargin) private var pageMargin

    enum Section: String, CaseIterable, Identifiable {
        case albums = "Albums", playlists = "Playlists"
        var id: String { rawValue }
    }
    @State private var section: Section = .albums
    @State private var query = ""
    @State private var selecting = false
    @State private var selection: Set<UUID> = []
    @State private var width: CGFloat = 0

    var body: some View {
        Group {
            switch transfer.libraryLoad {
            case .idle, .loading where transfer.library == nil:
                ProgressView().controlSize(.large).tint(p.muted)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            case .failed(let message) where transfer.library == nil:
                ContentUnavailableView {
                    Label("Can’t load your Mac’s library", systemImage: "exclamationmark.triangle")
                } description: {
                    Text(message)
                } actions: {
                    Button("Try Again") { Task { await transfer.loadLibrary(local: state.albums) } }
                        .buttonStyle(.glass).tint(p.text)
                }
            default:
                content(transfer.library ?? MacLibrary(albums: [], playlists: []))
            }
        }
        .task(id: mac.id) { await transfer.loadLibrary(local: state.albums) }
        .onChange(of: libraryShape) { _, _ in transfer.refreshMatches(local: state.albums) }
        .toolbar {
            if section == .albums, transfer.library != nil {
                ToolbarItem(placement: .topBarTrailing) {
                    Button(selecting ? "Done" : "Select") {
                        withAnimation(.snappy(duration: 0.25)) {
                            selecting.toggle()
                            selection = []
                        }
                    }
                }
            }
        }
    }

    /// Changes when an album arrives or gets its files: the states need matching again.
    private var libraryShape: [Int] { [state.albums.count, state.albums.lazy.filter(\.hasLocalFiles).count] }

    private func content(_ library: MacLibrary) -> some View {
        let albums = filtered(library.albums)
        return ScrollView {
            VStack(alignment: .leading, spacing: Space.s4) {
                Picker("Show", selection: $section) {
                    ForEach(Section.allCases) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented)
                .disabled(selecting)

                Text(summary(library))
                    .font(.uiSubheadline).foregroundStyle(p.muted)
                    .accessibilityAddTraits(.isHeader)

                switch section {
                case .albums:
                    if albums.isEmpty {
                        emptyResults(library.albums.isEmpty ? "No albums on your Mac" : nil)
                    } else {
                        let g = CoverGrid.columns(for: width)
                        LazyVGrid(columns: g.columns, alignment: .leading, spacing: CoverGrid.rowSpacing(for: width)) {
                            ForEach(albums) { cell($0) }
                        }
                    }
                case .playlists:
                    let lists = filteredPlaylists(library)
                    if lists.isEmpty {
                        emptyResults(library.playlists.isEmpty ? "No playlists on your Mac" : nil)
                    } else {
                        VStack(spacing: 0) {
                            ForEach(lists) { playlistRow($0, in: library) }
                        }
                    }
                }
            }
            .measureWidth { width = $0 }
            .padding(.horizontal, pageMargin)
            .padding(.top, Space.s2)
            .padding(.bottom, Space.s6)
        }
        .scrollIndicators(.hidden)
        .refreshable { await transfer.loadLibrary(local: state.albums) }
        .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: "Your Mac’s library")
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if selecting { selectionBar(library) }
        }
    }

    // MARK: Albums

    /// Matching the search, with what you can get first (then the Mac's own order).
    private func filtered(_ albums: [MacAlbum]) -> [MacAlbum] {
        let q = query.trimmingCharacters(in: .whitespaces)
        let hits = q.isEmpty ? albums
            : albums.filter { $0.title.localizedCaseInsensitiveContains(q) || $0.artist.localizedCaseInsensitiveContains(q) }
        let rank: (MacAlbumState) -> Int = { $0.isDownloadable ? 0 : $0 == .onPhone ? 1 : 2 }
        return hits.enumerated()
            .sorted { (rank(transfer.state(of: $0.element)), $0.offset) < (rank(transfer.state(of: $1.element)), $1.offset) }
            .map(\.element)
    }

    private func summary(_ library: MacLibrary) -> String {
        let n = library.albums.count
        let toGet = library.albums.filter { transfer.state(of: $0).isDownloadable }.count
        let albums = n == 1 ? "1 album" : "\(n) albums"
        return toGet == 0 ? "\(albums) · all on your iPhone" : "\(albums) · \(toGet) not on your iPhone"
    }

    private func cell(_ album: MacAlbum) -> some View {
        let st = transfer.state(of: album)
        let selected = selection.contains(album.id)
        return Button { tap(album, st) } label: {
            MacCoverCell(album: album, state: st, selecting: selecting, selected: selected)
        }
        .buttonStyle(.soft(press: Press.large))
        .disabled(selecting && !st.isDownloadable)
        .contextMenu {
            if st.isDownloadable {
                Button { transfer.download([album]) } label: {
                    Label(st == .newer ? "Download Newer Version" : "Download", systemImage: "arrow.down.circle")
                }
            }
            if let local = transfer.matches[album.id]?.localID {
                Button { state.openedAlbumID = local } label: { Label("Show in Library", systemImage: "square.stack") }
            }
        }
        .accessibilityLabel("\(album.title), \(album.artist)")
        .accessibilityValue(MacCoverCell.stateLabel(st) + (selecting && selected ? ", selected" : ""))
        .accessibilityAddTraits(selecting && selected ? .isSelected : [])
    }

    private func tap(_ album: MacAlbum, _ st: MacAlbumState) {
        if selecting {
            guard st.isDownloadable else { return }
            if !selection.insert(album.id).inserted { selection.remove(album.id) }
            return
        }
        switch st {
        case .get, .streamingOnly, .newer: transfer.download([album])
        case .onPhone: if let local = transfer.matches[album.id]?.localID { state.openedAlbumID = local }
        case .unavailable: break
        }
    }

    private func selectionBar(_ library: MacLibrary) -> some View {
        let picked = library.albums.filter { selection.contains($0.id) }
        let bytes = picked.reduce(Int64(0)) { $0 + $1.totalBytes }
        let downloadable = filtered(library.albums).filter { transfer.state(of: $0).isDownloadable }
        let allPicked = !downloadable.isEmpty && downloadable.allSatisfy { selection.contains($0.id) }
        return HStack(spacing: Space.s3) {
            Button(allPicked ? "Deselect All" : "Select All") {
                if allPicked { selection = [] } else { selection = Set(downloadable.map(\.id)) }
            }
            .buttonStyle(.glass)
            .disabled(downloadable.isEmpty)
            Spacer(minLength: 0)
            Button {
                transfer.download(picked)
                withAnimation(.snappy(duration: 0.25)) { selecting = false; selection = [] }
            } label: {
                Text(picked.isEmpty ? "Download" : "Download \(picked.count) · \(Self.size(bytes))")
                    .font(.uiBody.weight(.semibold))
                    .padding(.horizontal, Space.s2)
            }
            .buttonStyle(.glassProminent)
            .foregroundStyle(p.accentInk)
            .disabled(picked.isEmpty)
        }
        .tint(p.text)
        .controlSize(.large)
        .padding(.horizontal, pageMargin)
        .padding(.vertical, Space.s3)
        .transition(.move(edge: .bottom).combined(with: .opacity))
    }

    // MARK: Playlists

    private func filteredPlaylists(_ library: MacLibrary) -> [MacPlaylist] {
        let q = query.trimmingCharacters(in: .whitespaces)
        let lists = library.playlists.filter { !$0.isSmart }
        return q.isEmpty ? lists : lists.filter { $0.name.localizedCaseInsensitiveContains(q) }
    }

    private func playlistRow(_ list: MacPlaylist, in library: MacLibrary) -> some View {
        let albums = list.albumIDs.compactMap(library.album)
        let missing = albums.filter { transfer.state(of: $0).isDownloadable }
        let unit = list.isSet ? (list.itemCount == 1 ? "album" : "albums") : (list.itemCount == 1 ? "track" : "tracks")
        return HStack(spacing: Space.s3) {
            MacCoverThumb(album: albums.first)
                .frame(width: 56, height: 56)
            VStack(alignment: .leading, spacing: 2) {
                Text(list.name).font(.uiBody.weight(.semibold)).foregroundStyle(p.text).lineLimit(1)
                Text("\(list.isSet ? "Set" : "Playlist") · \(list.itemCount) \(unit)"
                     + (missing.isEmpty ? " · on your iPhone" : " · \(missing.count) to get"))
                    .font(.uiSubheadline).foregroundStyle(p.muted).lineLimit(1)
            }
            Spacer(minLength: 0)
            if missing.isEmpty {
                Image(systemName: "checkmark").font(.uiSubheadline.weight(.semibold)).foregroundStyle(p.muted2)
                    .accessibilityLabel("On your iPhone")
            } else {
                Button("Get All") { transfer.download(missing) }
                    .buttonStyle(.glass)
                    .tint(p.text)
                    .accessibilityHint("Downloads \(missing.count) albums")
            }
        }
        .padding(.vertical, Space.s2)
        .accessibilityElement(children: .combine)
    }

    private func emptyResults(_ title: String?) -> some View {
        Group {
            if let title {
                ContentUnavailableView(title, systemImage: "laptopcomputer")
            } else {
                ContentUnavailableView.search(text: query)
            }
        }
        .padding(.top, Space.s6)
    }

    static func size(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }
}

/// One of the Mac's covers in the grid: the Library's `GridCover`, with the state badge where the
/// friends macaron sits, and a selection mark in Select.
struct MacCoverCell: View {
    let album: MacAlbum
    let state: MacAlbumState
    var selecting = false
    var selected = false
    @ObservedObject var transfer = MacTransfer.shared
    @Environment(\.palette) private var p
    @State private var cover: Data?

    var body: some View {
        GridCover(album: album.preview(cover: cover), subtitle: subtitle) {
            badge.padding(Space.s2)
        }
        .opacity(state == .unavailable || (selecting && !state.isDownloadable) ? 0.45 : 1)
        .task(id: album.id) { if cover == nil { cover = await transfer.cover(for: album) } }
    }

    private var subtitle: String {
        switch state {
        case .streamingOnly: "Streaming only"
        case .newer: "Newer on Mac"
        case .unavailable: "Not downloaded on Mac"
        default: album.artist
        }
    }

    @ViewBuilder private var badge: some View {
        if selecting {
            if state.isDownloadable {
                Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 24, weight: .regular))
                    .symbolRenderingMode(.palette)
                    .foregroundStyle(selected ? p.accentInk : .white, selected ? p.text : .black.opacity(0.25))
                    .shadow(color: .black.opacity(0.3), radius: 3, y: 1)
                    .contentTransition(.symbolEffect(.replace))
            }
        } else if let symbol = Self.symbol(state) {
            Image(systemName: symbol)
                .font(.system(size: 13, weight: .bold))
                .foregroundStyle(p.text)
                .frame(width: 28, height: 28)
                .background(p.page.opacity(0.82), in: Circle())
                .overlay { Circle().stroke(p.edge, lineWidth: 1) }
                .shadow(color: .black.opacity(0.25), radius: 4, y: 2)
        }
    }

    static func symbol(_ s: MacAlbumState) -> String? {
        switch s {
        case .get, .streamingOnly: "arrow.down"
        case .onPhone: "checkmark"
        case .newer: "arrow.triangle.2.circlepath"
        case .unavailable: nil
        }
    }

    static func stateLabel(_ s: MacAlbumState) -> String {
        switch s {
        case .get: "Not on your iPhone"
        case .onPhone: "On your iPhone"
        case .streamingOnly: "Streaming only on your iPhone"
        case .newer: "Newer on your Mac"
        case .unavailable: "Not downloaded on your Mac"
        }
    }
}

/// A small cover for a playlist row: the first album's art, or the placeholder.
private struct MacCoverThumb: View {
    let album: MacAlbum?
    @ObservedObject var transfer = MacTransfer.shared
    @State private var cover: Data?

    var body: some View {
        Group {
            if let album {
                AlbumArt(album: album.preview(cover: cover), corner: Radius.thumb)
                    .task(id: album.id) { if cover == nil { cover = await transfer.cover(for: album) } }
            } else {
                RoundedRectangle(cornerRadius: Radius.thumb, style: .continuous).fill(.quaternary)
            }
        }
    }
}
#endif
