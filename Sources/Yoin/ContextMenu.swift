import SwiftUI
#if canImport(AppKit)
import AppKit
#endif
#if canImport(UIKit)
import UIKit
#endif

/// Open a URL from a non-View context (menu action), on either platform.
@MainActor func openExternalURL(_ url: URL) {
    #if canImport(UIKit)
    UIApplication.shared.open(url)
    #elseif canImport(AppKit)
    NSWorkspace.shared.open(url)
    #endif
}

// MARK: - Model

/// One row in a custom right-click menu.
struct AppMenuItem: Identifiable {
    enum Role { case normal, destructive }
    let id = UUID()
    var title: String
    var systemImage: String
    var role: Role = .normal
    /// Destructive rows require a press-and-hold before firing.
    var holdToConfirm: Bool = false
    /// If set, this row is a submenu of these children instead of a plain action.
    var children: [AppMenuItem]? = nil
    /// With `children`: shown as the native menu's quick-action row (`ControlGroup`, icon over
    /// label) instead of a submenu. The app-styled menu lists the children as plain rows.
    var isControlGroup: Bool = false
    var action: () -> Void = {}

    static func controlGroup(_ items: [AppMenuItem]) -> AppMenuItem {
        AppMenuItem(title: "—group—", systemImage: "", children: items, isControlGroup: true)
    }

    static func divider() -> AppMenuItem {
        AppMenuItem(title: "—divider—", systemImage: "", action: {})
    }
    var isDivider: Bool { title == "—divider—" }
}

/// The currently open menu: its anchor point (SwiftUI global coords) and its rows.
struct AppMenuState: Identifiable {
    let id = UUID()
    var location: CGPoint
    var items: [AppMenuItem]
}

// MARK: - Shared album menu

/// The standard right-click actions for an album, used everywhere covers appear.
@MainActor
func albumMenuItems(for album: Album, state: AppState, player: PlayerEngine) -> [AppMenuItem] {
    // Right-clicking one of several selected albums acts on the whole selection.
    let sel = state.selection
    if state.selecting, sel.count > 1, sel.contains(album.id) {
        return selectionMenuItems(sel, state: state)
    }

    #if os(iOS)
    return albumMenuItemsPhone(album, state: state, player: player)
    #else
    var items: [AppMenuItem] = []
    if album.isPlayable {
        items.append(AppMenuItem(title: "Play", systemImage: "play.fill") { state.play(album, on: player) })
        items.append(AppMenuItem(title: "Play next", systemImage: "text.insert") { state.playNextAlbum(album, on: player) })
        items.append(AppMenuItem(title: "Add to queue", systemImage: "text.append") { state.addAlbumToQueue(album, on: player) })
        items.append(AppMenuItem(title: "Add to playlist…", systemImage: "music.note.list") { state.showAddToPlaylistMenu(for: album) })
        items.append(AppMenuItem(title: "Add to set…", systemImage: "square.grid.2x2") { state.showAddToSetMenu(for: album) })
    }
    items.append(AppMenuItem(title: album.isFavourite ? "Remove favourite" : "Add to favourites",
                             systemImage: album.isFavourite ? "heart.slash" : "heart") { state.toggleFavourite(album.id) })
    if album.canDownload {
        items.append(AppMenuItem(title: "Download in FLAC", systemImage: "arrow.down") { state.download(album) })
    }
    if album.isDownloaded {
        // Apple Music's "Remove Download": the files go, the album stays (and streams).
        items.append(AppMenuItem(title: "Remove Download", systemImage: "arrow.down.circle.badge.xmark") {
            state.askRemoveDownload(album)
        })
    }
    if album.canResetToOriginal {
        items.append(AppMenuItem(title: "Reset to original", systemImage: "arrow.uturn.backward") { state.resetToOriginal(albumID: album.id) })
    }
    items.append(.divider())
    items.append(AppMenuItem(title: "Select", systemImage: "checkmark.circle") {
        state.screen = .grid
        state.enterSelection(true); state.selection.insert(album.id)
    })
    items.append(AppMenuItem(title: "Remove from Library", systemImage: "trash", role: .destructive, holdToConfirm: true) {
        state.deleteAlbums([album.id])
    })
    return items
    #endif
}

#if os(iOS)
/// The iPhone's album long-press menu ("Sleeve first"): a quick row (Play · Play next ·
/// Favourite), then collecting, then sharing and editing, then the download and removal.
@MainActor
private func albumMenuItemsPhone(_ album: Album, state: AppState, player: PlayerEngine) -> [AppMenuItem] {
    var items: [AppMenuItem] = []
    let favourite = AppMenuItem(title: "Favourite", systemImage: album.isFavourite ? "heart.fill" : "heart") {
        state.toggleFavourite(album.id)
    }
    if album.isPlayable {
        items.append(.controlGroup([
            AppMenuItem(title: "Play", systemImage: "play.fill") { state.play(album, on: player) },
            AppMenuItem(title: "Play next", systemImage: "text.insert") { state.playNextAlbum(album, on: player) },
            favourite,
        ]))
        items.append(.divider())
        items.append(AppMenuItem(title: "Add to queue", systemImage: "text.append") { state.addAlbumToQueue(album, on: player) })
        items.append(AppMenuItem(title: "Add to playlist…", systemImage: "music.note.list") { state.showAddToPlaylistMenu(for: album) })
        items.append(AppMenuItem(title: "Add to set…", systemImage: "square.grid.2x2") { state.showAddToSetMenu(for: album) })
    } else {
        items.append(favourite)
    }
    items.append(.divider())
    items.append(AppMenuItem(title: "Share", systemImage: "square.and.arrow.up") {
        ShareCardPresenter.present(.album(album), state: state,
                                   palette: Palette(scheme: state.scheme, highContrast: UIAccessibility.isDarkerSystemColorsEnabled))
    })
    if album.canResetToOriginal {
        items.append(AppMenuItem(title: "Reset to original…", systemImage: "arrow.uturn.backward") {
            state.resetToOriginal(albumID: album.id)
        })
    }
    items.append(.divider())
    if album.isDownloaded {
        // Apple Music's "Remove Download": the files go, the album stays (and streams).
        items.append(AppMenuItem(title: "Remove Download", systemImage: "minus.circle") { state.askRemoveDownload(album) })
    } else if album.canDownload {
        items.append(AppMenuItem(title: "Download in FLAC", systemImage: "arrow.down") { state.download(album) })
    }
    // Confirmed by the root view's "Remove from Library?" alert (it names the download it removes).
    items.append(AppMenuItem(title: "Remove from Library", systemImage: "trash", role: .destructive) {
        state.removeFromLibraryAlbumID = album.id
    })
    return items
}
#endif

/// Actions for the now-playing bar: transport plus jumping to the current album.
@MainActor
func nowPlayingMenuItems(state: AppState, player: PlayerEngine) -> [AppMenuItem] {
    guard let track = player.current else { return [] }
    let album = track.albumID.flatMap { id in state.album(id: id) }

    var items: [AppMenuItem] = [
        AppMenuItem(title: player.isPlaying ? "Pause" : "Play",
                    systemImage: player.isPlaying ? "pause.fill" : "play.fill") { player.toggle() },
        AppMenuItem(title: "Next track", systemImage: "forward.fill") { player.next() },
        AppMenuItem(title: "Previous track", systemImage: "backward.fill") { player.prev() },
    ]
    // Liking is a library action — a not-owned preview offers "Buy on Bandcamp" instead.
    if track.isPreview {
        if let url = track.previewSourceURL.flatMap({ URL(string: $0) }) {
            items.append(AppMenuItem(title: "Buy on Bandcamp", systemImage: "bag.fill") { openExternalURL(url) })
        }
    } else {
        items.append(AppMenuItem(title: state.isLiked(track) ? "Unlike song" : "Like song",
                                 systemImage: state.isLiked(track) ? "heart.slash" : "heart") {
            state.toggleLikedSong(track)
        })
    }
    items.append(.divider())
    items.append(AppMenuItem(title: "View queue", systemImage: "list.bullet") { state.queueOpen = true })
    if let album {
        items.append(.divider())
        items.append(AppMenuItem(title: "Add to playlist…", systemImage: "music.note.list") {
            state.showAddToPlaylistMenu(for: album)
        })
        items.append(AppMenuItem(title: "Add to set…", systemImage: "square.grid.2x2") {
            state.showAddToSetMenu(for: album)
        })
        items.append(AppMenuItem(title: "Go to album", systemImage: "square.stack") {
            state.openedAlbumID = album.id
        })
        items.append(AppMenuItem(title: album.isFavourite ? "Remove favourite" : "Add to favourites",
                                 systemImage: album.isFavourite ? "heart.slash" : "heart") {
            state.toggleFavourite(album.id)
        })
    }
    return items
}

/// Actions when several albums are selected at once.
@MainActor
private func selectionMenuItems(_ ids: Set<UUID>, state: AppState) -> [AppMenuItem] {
    var items: [AppMenuItem] = []
    let members = state.albums.filter { ids.contains($0.id) }
    // Offer "combine" only when every pick is a plain single-file import.
    if members.count >= 2 && members.allSatisfy({ $0.isSingleLocalFile }) {
        items.append(AppMenuItem(title: "Combine into one album", systemImage: "square.stack") {
            state.combineIntoAlbum(ids)
        })
        items.append(.divider())
    }
    items.append(AppMenuItem(title: "Remove \(ids.count) from Library", systemImage: "trash", role: .destructive, holdToConfirm: true) {
        state.deleteAlbums(ids); state.enterSelection(false)
    })
    return items
}

// MARK: - Right-click capture

#if os(macOS)
/// A transparent overlay that reports right-clicks (in SwiftUI global coordinates)
/// while letting every other event fall through to the views behind it.
private struct RightClickCatcher: NSViewRepresentable {
    var onRightClick: (CGPoint) -> Void
    /// The view's frame in SwiftUI global space, so we can convert local → global.
    var globalFrame: CGRect

    func makeNSView(context: Context) -> CatcherView {
        let v = CatcherView()
        v.onRightClick = onRightClick
        v.globalFrame = { globalFrame }
        return v
    }
    func updateNSView(_ v: CatcherView, context: Context) {
        v.onRightClick = onRightClick
        v.globalFrame = { globalFrame }
    }

    final class CatcherView: NSView {
        var onRightClick: ((CGPoint) -> Void)?
        var globalFrame: (() -> CGRect)?

        // Only claim right mouse events; pass everything else through to the button behind.
        override func hitTest(_ point: NSPoint) -> NSView? {
            if let type = NSApp.currentEvent?.type, type == .rightMouseDown || type == .rightMouseUp {
                return super.hitTest(point)
            }
            return nil
        }

        override func rightMouseDown(with event: NSEvent) {
            let local = convert(event.locationInWindow, from: nil)          // bottom-left origin
            let flipped = CGPoint(x: local.x, y: bounds.height - local.y)   // → top-left origin
            let frame = globalFrame?() ?? .zero
            onRightClick?(CGPoint(x: frame.minX + flipped.x, y: frame.minY + flipped.y))
        }
    }
}
#endif

// MARK: - Attach a menu to any view

extension View {
    /// Right-click this view to open a custom, app-styled menu. Empty items → no menu.
    func appContextMenu(_ items: @escaping () -> [AppMenuItem]) -> some View {
        modifier(AppContextMenu(items: items))
    }
}

extension View {
    /// Native context menu (long-press on iOS, right-click on macOS), built from the same
    /// `[AppMenuItem]` model the custom menu uses (so callers share one action list).
    func nativeContextMenu(_ items: @escaping () -> [AppMenuItem]) -> some View {
        contextMenu { NativeMenuContent(items: items()) }
    }

    /// The same, with a custom lifted preview (`contextMenu(menuItems:preview:)`).
    func nativeContextMenu<Preview: View>(_ items: @escaping () -> [AppMenuItem],
                                          @ViewBuilder preview: @escaping () -> Preview) -> some View {
        contextMenu { NativeMenuContent(items: items()) } preview: { preview() }
    }
}

/// `[AppMenuItem]` as native menu content: dividers, submenus and the quick-action row.
struct NativeMenuContent: View {
    let items: [AppMenuItem]

    var body: some View {
        ForEach(items) { item in
            if item.isDivider {
                Divider()
            } else if let kids = item.children, item.isControlGroup {
                ControlGroup {
                    ForEach(kids) { k in button(k) }
                }
            } else if let kids = item.children {
                Menu {
                    ForEach(kids) { k in button(k) }
                } label: {
                    Label(item.title, systemImage: item.systemImage)
                }
            } else {
                button(item)
            }
        }
    }

    private func button(_ item: AppMenuItem) -> some View {
        Button(role: item.role == .destructive ? .destructive : nil, action: item.action) {
            Label(item.title, systemImage: item.systemImage)
        }
    }
}

private struct AppContextMenu: ViewModifier {
    let items: () -> [AppMenuItem]
    @EnvironmentObject private var state: AppState
    @State private var frame: CGRect = .zero

    func body(content: Content) -> some View {
        content
            .background(
                GeometryReader { geo in
                    Color.clear
                        .onAppear { frame = geo.frame(in: .global) }
                        .onChange(of: geo.frame(in: .global)) { _, f in frame = f }
                }
            )
            #if os(macOS)
            // macOS: right-click opens the app-styled menu.
            .overlay(
                RightClickCatcher(onRightClick: { point in
                    state.showMenu(items(), at: point)
                }, globalFrame: frame)
            )
            #else
            // iOS: long-press opens the same app-styled menu (rendered by ContextMenuLayer
            // in RootView_iOS), anchored near the pressed view.
            .onLongPressGesture(minimumDuration: 0.4) {
                let menu = items()
                guard !menu.isEmpty else { return }
                state.showMenu(menu, at: CGPoint(x: frame.midX, y: frame.minY + 24))
            }
            #endif
    }
}

// MARK: - The rendered menu (lives once, in RootView)

struct ContextMenuLayer: View {
    @EnvironmentObject var state: AppState
    @Environment(\.palette) private var p
    @State private var size: CGSize = .zero

    var body: some View {
        GeometryReader { geo in
            if let menu = state.activeMenu {
                let g = geo.frame(in: .global)
                let cursor = CGPoint(x: menu.location.x - g.minX, y: menu.location.y - g.minY)
                // Flip/clamp so the card always stays fully on screen — and clear of the
                // status bar / Dynamic Island (top) and home indicator (bottom), since the
                // ZStack ignores the safe area.
                let minY = geo.safeAreaInsets.top + 8
                let maxY = max(minY, geo.size.height - size.height - geo.safeAreaInsets.bottom - 8)
                let x = min(max(8, cursor.x), max(8, geo.size.width - size.width - 8))
                let y = min(max(minY, cursor.y), maxY)

                ZStack(alignment: .topLeading) {
                    // Click-away scrim (also catches the mouse so the app doesn't react underneath).
                    Color.black.opacity(0.001)
                        .contentShape(Rectangle())
                        .onTapGesture { state.dismissMenu() }

                    MenuCard(items: menu.items)
                        .fixedSize()
                        .background(
                            GeometryReader { g2 in
                                Color.clear
                                    .onAppear { size = g2.size }
                                    .onChange(of: g2.size) { _, s in size = s }
                            }
                        )
                        .offset(x: x, y: y)
                        .transition(.scale(scale: 0.94, anchor: .topLeading).combined(with: .opacity))
                }
                .ignoresSafeArea()
                .background(
                    // Escape closes the menu.
                    Button("") { state.dismissMenu() }
                        .keyboardShortcut(.escape, modifiers: [])
                        .hidden()
                )
            }
        }
    }
}

/// The floating rounded card — matches the app's glass/colours.
private struct MenuCard: View {
    let items: [AppMenuItem]
    @EnvironmentObject var state: AppState
    @Environment(\.palette) private var p

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            ForEach(items.flatMap { $0.isControlGroup ? ($0.children ?? []) : [$0] }) { item in
                if item.isDivider {
                    Divider().overlay(p.edgeSoft).padding(.vertical, 4)
                } else if item.role == .destructive && item.holdToConfirm {
                    HoldToConfirmRow(item: item) { fire(item) }
                } else {
                    MenuRow(item: item) { fire(item) }
                }
            }
        }
        .padding(6)
        .frame(minWidth: 200, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(p.page))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(p.edge, lineWidth: 1))
        .shadow(color: .black.opacity(0.45), radius: 30, y: 16)
    }

    private func fire(_ item: AppMenuItem) {
        state.dismissMenu()
        item.action()
    }
}

/// A normal menu row: icon + label, soft hover fill, fires on click.
private struct MenuRow: View {
    let item: AppMenuItem
    let onTap: () -> Void
    @Environment(\.palette) private var p
    @State private var hovering = false

    var body: some View {
        Button(action: onTap) {
            HStack(spacing: Space.s3) {
                Image(systemName: item.systemImage).scaledFont(13).frame(width: 18)
                Text(item.title).scaledFont(13, weight: .medium)
                Spacer(minLength: Space.s5)
            }
            .foregroundStyle(p.text)
            .padding(.vertical, 8).padding(.horizontal, 10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(p.glassFill).opacity(hovering ? 1 : 0))
            .contentShape(Rectangle())
        }
        .buttonStyle(.soft(hover: 1.0, press: Press.large, brighten: 0))
        .onHover { hovering = $0 }
    }
}

/// Destructive row: press and hold to confirm. A red fill sweeps across; releasing early cancels.
private struct HoldToConfirmRow: View {
    let item: AppMenuItem
    let onConfirm: () -> Void
    @Environment(\.palette) private var p
    @State private var progress: CGFloat = 0
    @State private var holding = false
    @State private var task: Task<Void, Never>?

    private let holdDuration: Double = 0.75
    private let danger = Color.red

    var body: some View {
        HStack(spacing: Space.s3) {
            Image(systemName: item.systemImage).scaledFont(13).frame(width: 18)
            Text(holding ? "Hold to confirm…" : item.title)
                .scaledFont(13, weight: .semibold)
            Spacer(minLength: Space.s5)
        }
        .foregroundStyle(danger)
        .padding(.vertical, 8).padding(.horizontal, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(danger.opacity(0.12))
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(danger.opacity(0.30))
                        .frame(width: geo.size.width * progress)
                }
            }
        )
        .contentShape(Rectangle())
        .modifier(LinkCursor())
        .gesture(
            DragGesture(minimumDistance: 0)
                .onChanged { _ in if !holding { start() } }
                .onEnded { _ in cancel() }
        )
    }

    private func start() {
        holding = true
        withAnimation(.linear(duration: holdDuration)) { progress = 1 }
        task = Task { @MainActor in
            try? await Task.sleep(nanoseconds: UInt64(holdDuration * 1_000_000_000))
            guard !Task.isCancelled else { return }
            onConfirm()
        }
    }

    private func cancel() {
        task?.cancel(); task = nil
        holding = false
        withAnimation(.easeOut(duration: 0.18)) { progress = 0 }
    }
}

// MARK: - Album long-press (iPhone)

#if os(iOS)
extension View {
    /// An album's long-press menu with the "Sleeve first" preview: the big cover (or, from the
    /// Library crate, the crate's own sleeve) over a caption strip on one card. `album` is read
    /// when the menu opens (the crate's front album changes as you flip).
    func albumContextMenu(sleeve: Bool = false, state: AppState, player: PlayerEngine,
                          _ album: @escaping () -> Album?) -> some View {
        nativeContextMenu {
            guard let a = album() else { return [] }
            return albumMenuItems(for: a, state: state, player: player)
        } preview: {
            if let a = album() { AlbumMenuPreview(album: a, sleeve: sleeve) }
        }
    }
}

/// The lifted preview: the cover about 272 pt wide (flat, or as the crate's sleeve with its spine
/// and 3 pt corners, drawn by the deck's own `SleeveCover`), with a caption strip under it: title,
/// artist and a format / offline tag.
struct AlbumMenuPreview: View {
    let album: Album
    var sleeve = false

    static let coverSide: CGFloat = 272

    var body: some View {
        // Drawn from pixels already decoded (or on disk): a preview is snapshotted as it opens.
        let image = ArtworkCache.immediateCover(album)
        VStack(spacing: 0) {
            if sleeve {
                SleeveCover(album: album, image: image)
                    .frame(width: Self.coverSide)
                    .padding(.horizontal, 14).padding(.top, 16).padding(.bottom, 4)
            } else {
                Group {
                    if let image { Image(uiImage: image).resizable().scaledToFill() } else { album.cover }
                }
                .frame(width: Self.coverSide, height: Self.coverSide)
                .clipped()
            }
            caption
        }
        .frame(width: sleeve ? Self.coverSide + 28 : Self.coverSide)
        .background(Color(uiColor: .secondarySystemBackground))
        .accessibilityElement(children: .combine)
    }

    private var caption: some View {
        HStack(alignment: .bottom, spacing: 8) {
            VStack(alignment: .leading, spacing: 1) {
                Text(album.title).font(.system(size: 17, weight: .semibold)).foregroundStyle(.primary)
                Text(album.artist).font(.system(size: 15)).foregroundStyle(.secondary)
            }
            .lineLimit(1)
            Spacer(minLength: 0)
            if let tag {
                Text(tag)
                    .font(.system(size: 10, weight: .semibold)).kerning(0.6)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 7).padding(.vertical, 4)
                    .overlay(Capsule().strokeBorder(Color.secondary.opacity(0.5), lineWidth: 1))
                    .fixedSize()
            }
        }
        .padding(.horizontal, 14).padding(.top, 11).padding(.bottom, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// "FLAC · OFFLINE" for albums on the phone, "STREAMING" for the rest.
    private var tag: String? {
        let offline = album.isDownloaded || album.source == .local
        var format = album.format.split(separator: "·").first
            .map { $0.trimmingCharacters(in: .whitespaces).uppercased() } ?? ""
        // Bandcamp albums say "Bandcamp" as their format; their downloads are FLAC.
        if album.source == .bandcamp { format = album.isDownloaded ? "FLAC" : "" }
        if offline { return format.isEmpty ? "OFFLINE" : "\(format) · OFFLINE" }
        return album.source == .bandcamp ? "STREAMING" : (format.isEmpty ? nil : format)
    }
}
#endif
