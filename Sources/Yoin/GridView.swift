#if os(iOS)
import SwiftUI

/// The Library zoomed out: every cover on the shared grid columns (two across on a phone, the
/// Mac's columns on iPad). Sorted by Artist it groups into per-artist sections, each led by a big
/// title — the old Artists view, folded in (the Mac's GridView).
struct LibraryGrid: View {
    @EnvironmentObject var state: AppState
    @EnvironmentObject var player: PlayerEngine
    @Environment(\.palette) private var p
    @Environment(\.pageMargin) private var pageMargin
    var coverNS: Namespace.ID

    /// Album the grid scrolls to when it next appears (the crate's front, on zoom-out).
    @MainActor static var pendingFocus: UUID?

    @State private var width: CGFloat = 0

    var body: some View {
        let albums = state.visibleAlbums
        ScrollViewReader { proxy in
            ScrollView {
                Group {
                    if state.albums.isEmpty {
                        ContentUnavailableView(state.isConnected ? "No music yet" : "Your library lives here",
                                               systemImage: "square.grid.2x2",
                                               description: Text(state.isConnected
                                                    ? "Albums from your Bandcamp collection will appear here once they sync."
                                                    : "Log in to Bandcamp to bring in the music you own."))
                            .padding(.top, Space.s7)
                    } else if albums.isEmpty {
                        Text("Nothing here yet").font(.uiBody).foregroundStyle(p.muted)
                            .frame(maxWidth: .infinity, minHeight: 200)
                    } else if state.sort == .artist {
                        groupedGrid(albums)
                    } else {
                        let g = CoverGrid.columns(for: width)
                        LazyVGrid(columns: g.columns, alignment: .leading, spacing: CoverGrid.rowSpacing(for: width)) {
                            ForEach(albums) { cell($0) }
                        }
                        .padding(.top, Space.s4)
                    }
                }
                .measureWidth { width = $0 }
                // Cells record their covers in this content space (it scrolls with them); its own
                // frame is the one callback per scroll frame — for the crate ⇄ grid morph.
                .coordinateSpace(.named(ZoomGeometry.gridSpace))
                .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(ZoomGeometry.space)) } action: {
                    ZoomGeometry.shared.gridContent = $0
                }
                .padding(.horizontal, pageMargin)
                .padding(.bottom, Space.s6)
            }
            .scrollIndicators(.hidden)
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(ZoomGeometry.space)) } action: {
                ZoomGeometry.shared.gridViewport = $0
            }
            // A new order, filter or width moves every cell: forget the old places.
            .onChange(of: state.sort) { _, _ in ZoomGeometry.shared.gridCells = [:] }
            .onChange(of: state.filter) { _, _ in ZoomGeometry.shared.gridCells = [:] }
            .onChange(of: width) { _, _ in ZoomGeometry.shared.gridCells = [:] }
            // Zoomed out from the crate: open on the crate's front album, not the top.
            .onAppear {
                if let id = Self.pendingFocus {
                    Self.pendingFocus = nil
                    DispatchQueue.main.async { proxy.scrollTo(id, anchor: .center) }
                }
            }
        }
        .task { if state.isConnected { Task { await state.buildFriendOwnership() } } }
    }

    private func cell(_ album: Album) -> some View {
        Button {
            guard LibraryTouch.allowsTap else { return }   // the end of a spread, not a tap
            if let i = state.visibleAlbums.firstIndex(where: { $0.id == album.id }) { state.front = i }
            state.openAlbumFromCover(album.id)
        } label: {
            GridCover(album: album, owners: state.owners(of: album))
        }
        .buttonStyle(.soft(press: Press.large))
        // The cover is the cell's top square: record it for the crate ⇄ grid morph.
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(ZoomGeometry.gridSpace)) } action: { f in
            ZoomGeometry.shared.gridCells[album.id] = CGRect(x: f.minX, y: f.minY, width: f.width, height: f.width)
        }
        .matchedTransitionSource(id: album.id, in: coverNS)
        .nativeContextMenu { albumMenuItems(for: album, state: state, player: player) }
        .id(album.id)
    }

    /// Albums already sorted by artist, split into consecutive per-artist groups.
    private func artistGroups(_ albums: [Album]) -> [(name: String, albums: [Album])] {
        var groups: [(name: String, albums: [Album])] = []
        for album in albums {
            if groups.last?.name == album.artist {
                groups[groups.count - 1].albums.append(album)
            } else {
                groups.append((name: album.artist, albums: [album]))
            }
        }
        return groups
    }

    /// Grid grouped by artist, each section led by a big Apple-Music-style title (the folded-in
    /// Artists view). Headers scroll with the content rather than pinning.
    private func groupedGrid(_ albums: [Album]) -> some View {
        let g = CoverGrid.columns(for: width)
        return LazyVGrid(columns: g.columns, alignment: .leading, spacing: CoverGrid.rowSpacing(for: width)) {
            ForEach(Array(artistGroups(albums).enumerated()), id: \.offset) { index, group in
                Section {
                    ForEach(group.albums) { cell($0) }
                } header: {
                    artistHeader(group.name, first: index == 0)
                }
            }
        }
    }

    private func artistHeader(_ name: String, first: Bool) -> some View {
        Button { state.openedArtist = name } label: {
            HStack(spacing: 6) {
                Text(name)
                    .font(.uiTitle.weight(.bold)).kerning(-0.3)
                    .foregroundStyle(p.text)
                    .lineLimit(1)
                Image(systemName: "chevron.right").font(.uiSubheadline.weight(.bold))
                    .foregroundStyle(p.muted2)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(.top, first ? Space.s4 : Space.s6)
        .padding(.bottom, Space.s1)
        .accessibilityAddTraits(.isHeader)
        .accessibilityHint("Opens the artist")
        .contextMenu {
            Button { state.startRadioForArtist(name, on: player) } label: {
                Label("Start Radio", systemImage: "dot.radiowaves.left.and.right")
            }
        }
    }
}
#endif
