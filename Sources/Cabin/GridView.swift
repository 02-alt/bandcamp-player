import SwiftUI
import QuartzCore
import CabinCore

struct GridView: View {
    @EnvironmentObject var state: AppState
    @EnvironmentObject var player: PlayerEngine
    @Environment(\.palette) private var p

    @State private var gridWidth: CGFloat = 800
    private var grid: (columns: [GridItem], spacing: CGFloat) { CoverGrid.columns(for: gridWidth) }

    @State private var confirmDelete = false

    var body: some View {
        Group {
            if state.albums.isEmpty {
                CollectionEmptyState()
            } else {
                gridBody
            }
        }
        .task { if state.isConnected, !AppState.isScreenshotRun { Task { await state.buildFriendOwnership() } } }
        .overlay(alignment: .bottom) {
            if state.selecting { selectionBar }
        }
        .background { shortcuts }
        .confirmationDialog("Remove \(state.selection.count) album\(state.selection.count == 1 ? "" : "s") from your library?",
                            isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("Remove \(state.selection.count)", role: .destructive) { state.deleteSelected() }
            Button("Cancel", role: .cancel) { }
        } message: {
            Text("They're removed from Cabin only — your audio files stay on disk, and removed Bandcamp albums can be restored from Settings.")
        }
    }

    private var flying: Bool { state.zoomFlight.map { !$0.landed } ?? false }

    private var gridBody: some View {
        VStack(spacing: Space.s4) {
            HStack(spacing: Space.s3) {
                FilterChips()
                    .modifier(ZoomControls(edge: .leading, flight: state.zoomFlight, driver: state.zoom))
                Spacer(minLength: Space.s3)
                GridSortSelect()
                    .modifier(ZoomControls(edge: .trailing, flight: state.zoomFlight, driver: state.zoom))
            }
            ScrollViewReader { proxy in
            ScrollView {
                let albums = state.visibleAlbums
                if albums.isEmpty {
                    Text("Nothing here yet").font(.system(size: 14)).foregroundStyle(p.muted)
                        .frame(maxWidth: .infinity, minHeight: 200)
                }
                if state.sort == .artist {
                    groupedGrid(albums)
                } else {
                    LazyVGrid(columns: grid.columns, alignment: .leading, spacing: grid.spacing) {
                        ForEach(albums) { album in
                            AlbumCard(album: album)
                        }
                    }
                    .modifier(ZoomGridSpace())
                    .padding(.top, Space.s2)
                    .padding(.bottom, state.selecting ? 72 : 0)   // room for the action bar
                }
            }
            .scrollIndicators(.never)
            .contentMargins(.bottom, Space.s5, for: .scrollContent)
            .modifier(TracksScrolling())
            .measureWidth { gridWidth = $0 }
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(CrateCoverSource.space)) } action: {
                GridCoverSource.shared.viewport = $0
            }
            // Zoomed out from the crate: open on the crate's front album, not the top.
            .onAppear {
                if let id = GridCoverSource.shared.pendingFocus {
                    GridCoverSource.shared.pendingFocus = nil
                    proxy.scrollTo(id, anchor: .center)
                }
            }
            // During a zoom the overlay draws the covers and their titles; the real ones come back
            // beneath it as it lands.
            .opacity(flying ? 0 : 1)
            .animation(flying ? nil : .easeOut(duration: 0.15), value: flying)
            }
        }
        .environment(\.reportsGridFrame, true)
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

    /// Grid grouped by artist, each section led by a big Apple-Music-style title (the
    /// folded-in Artists view). Headers scroll with the content rather than pinning.
    @ViewBuilder private func groupedGrid(_ albums: [Album]) -> some View {
        LazyVGrid(columns: grid.columns, alignment: .leading, spacing: grid.spacing) {
            ForEach(Array(artistGroups(albums).enumerated()), id: \.offset) { index, group in
                Section {
                    ForEach(group.albums) { album in
                        AlbumCard(album: album)
                    }
                } header: {
                    artistHeader(group.name, first: index == 0)
                }
            }
        }
        .modifier(ZoomGridSpace())
        .padding(.bottom, state.selecting ? 72 : 0)   // room for the action bar
    }

    private func artistHeader(_ name: String, first: Bool) -> some View {
        Text(name)
            .font(.uiTitle.weight(.bold))
            .foregroundStyle(p.text)
            .lineLimit(1)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.top, first ? Space.s2 : Space.s6)
            .padding(.bottom, Space.s2)
            .appContextMenu {
                [AppMenuItem(title: "Start Radio", systemImage: "dot.radiowaves.left.and.right") {
                    state.startRadioForArtist(name, on: player)
                 },
                 AppMenuItem(title: "Only \(name)", systemImage: "person.crop.circle") {
                    state.startOnlyArtistRadio(name, on: player)
                 }]
            }
    }

    /// Hidden buttons that back the keyboard shortcuts (Delete / ⌘A / Esc). Mounted only while
    /// selecting and no text field can be active — key equivalents fire before the first responder,
    /// so mounted unconditionally they ate Backspace / ⌘A / Esc in the palette and name fields.
    @ViewBuilder private var shortcuts: some View {
        if state.selecting && !state.textEntryActive && !state.libraryCovered {
            Button("") {
                if !state.selection.isEmpty { confirmDelete = true }
            }.keyboardShortcut(.delete, modifiers: []).hidden()

            Button("") { state.selectAllVisible() }
                .keyboardShortcut("a", modifiers: .command).hidden()

            Button("") { state.enterSelection(false) }
                .keyboardShortcut(.escape, modifiers: []).hidden()
        }
    }

    /// Floating bar with the selection count and bulk actions.
    private var selectionBar: some View {
        HStack(spacing: Space.s3) {
            Text("\(state.selection.count) selected")
                .font(.uiBody.weight(.semibold)).foregroundStyle(p.text)
            Spacer()
            Button("Select all") { state.selectAllVisible() }
                .buttonStyle(.soft).foregroundStyle(p.muted).font(.uiCallout.weight(.semibold))
            Button { state.enrichSelection(state.selection) } label: {
                HStack(spacing: 5) {
                    Image(systemName: "person.2").font(.uiCallout)
                    Text("Find credits").font(.uiBody.weight(.semibold))
                }
            }
            .modifier(GlassButton())
            .controlSize(.large)
            .disabled(state.selection.isEmpty)
            Button { confirmDelete = true } label: {
                HStack(spacing: 5) {
                    Image(systemName: "trash").font(.uiCallout)
                    Text("Delete").font(.uiBody.weight(.bold))
                }
            }
            .modifier(DestructiveGlassButton())
            .controlSize(.large)
            .disabled(state.selection.isEmpty)
        }
        .padding(.vertical, Space.s3).padding(.horizontal, Space.s5)
        .background(.ultraThinMaterial, in: Capsule())
        .overlay(Capsule().strokeBorder(p.edge, lineWidth: 1))
        .padding(.bottom, Space.s4)
        .shadow(color: .black.opacity(0.4), radius: 20, y: 8)
        .transition(.move(edge: .bottom).combined(with: .opacity))
    }
}

/// A single grid cover: lifts toward the cursor on hover and reveals a play button.
struct AlbumCard: View {
    let album: Album
    @EnvironmentObject var state: AppState
    @EnvironmentObject var player: PlayerEngine
    @Environment(\.palette) private var p
    @Environment(\.gridIsScrolling) private var isScrolling
    @Environment(\.reportsGridFrame) private var reportsFrame
    @State private var hovering = false

    private var selected: Bool { state.selection.contains(album.id) }
    /// Hover effects are held off while the grid scrolls: otherwise every card that slides under
    /// a still pointer lifts, animates its shadow and mounts a glass Play button — measured at
    /// ~15 fps on a 144 Hz display with the cursor over the grid. They resume when scrolling stops.
    private var lit: Bool { hovering && !isScrolling }

    var body: some View {
        Button {
            if state.selecting { state.toggleSelect(album.id) }
            // In the Library grid a click zooms in on the record; click it again to open it.
            else if reportsFrame { state.zoomLibrary(toGrid: false, focus: album.id) }
            else { state.openedAlbumID = album.id }
        } label: {
            VStack(alignment: .leading, spacing: Space.s3) {
                AlbumArt(album: album)
                    .aspectRatio(1, contentMode: .fit)
                    .gridCoverFrame(album.id, enabled: reportsFrame)
                    .overlay(alignment: .bottomTrailing) {
                        if album.isFavourite && !state.selecting { FavouriteBadge() }
                    }
                    .overlay(alignment: .bottomLeading) {
                        if !state.selecting {
                            let owners = state.owners(of: album)
                            if !owners.isEmpty {
                                OwnersMacaron(owners: owners).padding(Space.s2)
                            }
                        }
                    }
                    .overlay(alignment: .topLeading) {
                        if !state.selecting { downloadControl(album) }
                    }
                    .overlay(alignment: .topTrailing) {
                        if state.selecting { selectionBadge }
                        else if let pre = album.preorder { preorderBadge(pre) }
                    }
                    .overlay { if !state.selecting { hoverPlay } }
                    .overlay {
                        if state.selecting && selected {
                            RoundedRectangle(cornerRadius: Radius.sm, style: .continuous)
                                .strokeBorder(p.accent, lineWidth: 3)
                        }
                    }
                    .scaleEffect(lit && !state.selecting ? 1.035 : 1)
                    .shadow(color: .black.opacity(lit ? 0.5 : 0.3),
                            radius: lit ? 22 : 14, y: lit ? 16 : 10)
                    .animation(Motion.lift, value: lit)
                    .opacity(state.selecting && !selected ? 0.6 : 1)
                    // Out on its way to (or back from) its album page.
                    .liftsOff(album.id, state.flights, enabled: reportsFrame)
                AlbumCaption(album: album)
            }
        }
        .buttonStyle(.soft(hover: 1.0, press: Press.large, brighten: 0))
        .onHover { h in
            hovering = h
            // The cover under the pointer is where a zoom-in (pinch / ⌘+) centres.
            if reportsFrame {
                if h { GridCoverSource.shared.hovered = album.id }
                else if GridCoverSource.shared.hovered == album.id { GridCoverSource.shared.hovered = nil }
            }
        }
        .accessibilityHint(reportsFrame && !state.selecting ? "Shows it in the Crate" : "")
        .accessibilityAction(named: "Open Album") { state.openedAlbumID = album.id }
        // (A click in the Library grid zooms in on the record, so its menu also opens it directly.)
        .appContextMenu {
            albumMenuItems(for: album, state: state, player: player,
                           trailingActions: reportsFrame
                           ? [AppMenuItem(title: "Open Album", systemImage: "arrow.up.right") { state.openedAlbumID = album.id }] : [])
        }
    }

    /// Check/circle shown in the top-right of each cover while selecting.
    private var selectionBadge: some View {
        Image(systemName: selected ? "checkmark.circle.fill" : "circle")
            .font(.system(size: 20))
            .foregroundStyle(selected ? p.accent : .white.opacity(0.9))
            .background(Circle().fill(selected ? .white : .black.opacity(0.35)).padding(3))
            .padding(Space.s2)
    }

    /// Play button that fades up from the cover on hover.
    /// Mounted only while hovered: a Liquid Glass button is costly even at opacity 0, and with one
    /// on every card the grid scrolled at ~75 fps on a 144 Hz display (see QAScrollBench).
    @ViewBuilder private var hoverPlay: some View {
        if album.isPlayable {
            ZStack {
                if lit {
                    RoundedRectangle(cornerRadius: Radius.sm, style: .continuous)
                        .fill(.black.opacity(0.28))
                        .transition(.opacity)
                    Button { state.play(album, on: player) } label: {
                        Image(systemName: "play.fill").font(.system(size: 16))
                            .frame(width: 24, height: 24)
                    }
                    .modifier(GlassButton(prominent: true, shape: .circle))
                    .controlSize(.extraLarge)
                    .tip("Play")
                    .transition(.scale(scale: 0.6).combined(with: .opacity))
                }
            }
            .animation(Motion.lift, value: lit)
        }
    }

    /// "Out 6 Nov" on a pre-order's cover — it isn't a full album yet.
    private func preorderBadge(_ pre: Preorder) -> some View {
        Label("Out \(pre.shortDate)", systemImage: "clock")
            .font(.uiCaption.weight(.bold))
            .labelStyle(.titleAndIcon)
            .foregroundStyle(p.text)
            .padding(.horizontal, 8).padding(.vertical, 4)
            .glass(in: Capsule())
            .padding(Space.s2)
            .help("Pre-order — out \(pre.countdown)")
            .accessibilityLabel("Pre-order, out \(pre.shortDate)")
    }

    /// Download status on the cover. At rest it's a flat translucent chip — no material or glass:
    /// a backdrop-sampling badge on every card was the single biggest scroll cost in the grid
    /// (~77 → ~127 fps at 144 Hz with both cover buttons slimmed). The hovered card swaps the
    /// download chip for the real interactive glass button.
    @ViewBuilder
    private func downloadControl(_ album: Album) -> some View {
        switch state.downloads[album.id] {
        case .downloading:
            CoverChip(system: "arrow.down", spinning: true)
        case .done:
            CoverChip(system: "checkmark")
        case .failed:
            Button { state.download(album) } label: {
                Image(systemName: "exclamationmark.arrow.circlepath").font(.uiCallout).frame(width: 16, height: 16)
            }
            .modifier(GlassButton(shape: .circle))
            .padding(Space.s2)
            .tip("Retry download")
        case nil:
            if album.isDownloaded {
                CoverChip(system: "checkmark")
            } else if album.canDownload, !lit {
                CoverChip(system: "arrow.down")
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("Download")
                    .accessibilityAddTraits(.isButton)
                    .accessibilityAction { state.download(album) }
            } else if album.canDownload {
                Button { state.download(album) } label: {
                    Image(systemName: "arrow.down").font(.uiCallout).frame(width: 16, height: 16)
                }
                .modifier(GlassButton(shape: .circle))
                .padding(Space.s2)
                .tip("Download")
            }
        }
    }
}

/// Title and artist under a grid cover. Shared with the zoom overlay, whose covers carry theirs.
struct AlbumCaption: View {
    let album: Album
    /// The search page's smaller cells.
    var compact = false
    @Environment(\.palette) private var p

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(album.title).font((compact ? Font.uiCallout : .uiBody).weight(.semibold))
                .foregroundStyle(p.text).lineLimit(1).help(album.title)
            Text(album.artist).font(compact ? .uiSubheadline : .uiCallout)
                .foregroundStyle(compact ? p.muted2 : p.muted).lineLimit(1).help(album.artist)
        }
    }
}

/// The heart on a favourite's cover.
struct FavouriteBadge: View {
    @Environment(\.palette) private var p

    var body: some View {
        Image(systemName: "heart.fill")
            .font(.uiSubheadline)
            .foregroundStyle(p.accentInk)
            .frame(width: 28, height: 28)
            .background(Circle().fill(p.accent))
            .padding(Space.s2)
    }
}

/// The flat download-status chip on a cover at rest (see `AlbumCard.downloadControl`).
struct CoverChip: View {
    let system: String
    var spinning = false

    var body: some View {
        ZStack {
            Circle().fill(Color.black.opacity(0.38))
                .overlay(Circle().strokeBorder(Color.white.opacity(0.16), lineWidth: 1))
            if spinning { OrbLoader(size: 18) }
            else { Image(systemName: system).font(.uiCallout).foregroundStyle(.white) }
        }
        .frame(width: 30, height: 30).padding(Space.s2)
    }
}

/// Horizontal filter chips for the Grid (All / Favourites / Downloaded / Bandcamp / Imported).
struct FilterChips: View {
    @EnvironmentObject var state: AppState
    @Environment(\.palette) private var p

    private let rows: [(AppState.Filter, String)] = [
        (.all, "All"), (.new, "New"), (.favourites, "Favourites"),
        (.downloaded, "Downloaded"), (.bandcamp, "Bandcamp"), (.imported, "Imported")
    ]

    var body: some View {
        ScrollView(.horizontal) {
            GlassGroup(blend: 2) { HStack(spacing: Space.s2) {
                ForEach(Array(rows.enumerated()), id: \.offset) { _, r in
                    let on = state.filter == r.0
                    Button {
                        state.filter = r.0
                    } label: {
                        HStack(spacing: 5) {
                            Text(r.1).font(.uiCallout.weight(.semibold))
                            Text("\(state.count(for: r.0))").font(.uiSubheadline).foregroundStyle(on ? p.accentInk.opacity(0.7) : p.muted2)
                        }
                    }
                    .modifier(GlassButton(prominent: on))
                    .accessibilityAddTraits(on ? [.isSelected] : [])
                }
            } }
            .padding(.vertical, 4).padding(.horizontal, 2)
        }
        .scrollIndicators(.never)
    }
}

/// Red-tinted native glass button for destructive bulk actions (falls back to `.soft` pre-26).
private struct DestructiveGlassButton: ViewModifier {
    func body(content: Content) -> some View {
        if #available(macOS 26.0, *) {
            content.buttonStyle(.glassProminent).buttonBorderShape(.capsule)
                .tint(.red).foregroundStyle(.white)
        } else {
            content.modifier(LegacyGlassChrome(fill: .red, ink: .white))
        }
    }
}

/// Grid-only controls, on the filter row (not the header, so the header never changes between tabs).
private struct GridSortSelect: View {
    @EnvironmentObject var state: AppState

    var body: some View {
        HStack(spacing: Space.s2) {
            SortMenuButton()
            Button { state.enterSelection(!state.selecting) } label: {
                Text(state.selecting ? "Done" : "Select").font(.uiCallout.weight(.semibold))
            }
            .modifier(GlassButton(prominent: state.selecting)).controlSize(.large)
        }
        .fixedSize()
    }
}

// MARK: - Scroll activity

private struct GridIsScrollingKey: EnvironmentKey { static let defaultValue = false }
extension EnvironmentValues {
    /// True while the enclosing grid is scrolling (and briefly after) — see `TracksScrolling`.
    var gridIsScrolling: Bool {
        get { self[GridIsScrollingKey.self] }
        set { self[GridIsScrollingKey.self] = newValue }
    }
}

/// Publishes `gridIsScrolling` to a scroll view's content: true from the first offset change until
/// the offset has been still for ~150 ms. Flips twice per scroll, not per frame (the per-frame
/// offset callback only stamps a time in a reference box). macOS 15+; a no-op before.
struct TracksScrolling: ViewModifier {
    @State private var scrolling = false
    @State private var lastMove = MoveStamp()

    private final class MoveStamp { var time: CFTimeInterval = 0 }

    func body(content: Content) -> some View {
        if #available(macOS 15.0, *) {
            content
                .onScrollGeometryChange(for: CGFloat.self) { $0.contentOffset.y } action: { _, _ in
                    lastMove.time = CACurrentMediaTime()
                    if !scrolling { scrolling = true }
                }
                .task(id: scrolling) {
                    guard scrolling else { return }
                    while !Task.isCancelled {
                        try? await Task.sleep(for: .milliseconds(100))
                        if CACurrentMediaTime() - lastMove.time > 0.15 { scrolling = false; return }
                    }
                }
                .environment(\.gridIsScrolling, scrolling)
        } else {
            content
        }
    }
}
