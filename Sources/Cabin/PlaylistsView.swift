import SwiftUI
import AppKit
import AVFoundation
import UniformTypeIdentifiers
import CabinCore

/// The Playlists screen: a hub ("Playlists" — Made for You mixes, Radio station cards, your
/// playlists, your Sets) whose cards open pages on top of it — playlist / set pages in the album
/// page's design, and the Radio page — with the title-bar Back returning to the hub. The cards,
/// mosaics, set sleeves and station art are the iOS app's components, so both platforms share one look.
struct PlaylistsView: View {
    @EnvironmentObject var state: AppState
    @EnvironmentObject var player: PlayerEngine
    @Environment(\.palette) private var p
    /// Global frame of the "+" button, so the create menu anchors under it.
    @State private var plusFrame: CGRect = .zero
    /// The set whose Edit Cover sheet is open from its card's menu.
    @State private var setCover: SetCoverTarget?

    /// The record whose page is open over the hub, if any (Liked Songs / Liked Albums are virtual).
    private var opened: Playlist? {
        guard let id = state.selectedPlaylistID else { return nil }
        if id == AppState.likedSongsID { return state.likedSongsPlaylist }
        if id == AppState.likedAlbumsID { return state.likedAlbumsSet }
        return state.playlists.first { $0.id == id }
    }

    var body: some View {
        // Home is the hub of the tab: every card opens a page on top of it, and the title-bar
        // Back (RootView), Esc, or clicking the Playlists tab again returns here.
        Group {
            if state.playlistsShowStations {
                RadioStationsView()
            } else if let pl = opened {
                PlaylistDetail(playlist: pl).id(pl.id)
            } else {
                home
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onExitCommand { if state.playlistPageOpen { state.closePlaylistPage() } }
        .task { await state.rebuildSmartPlaylistsIfStale() }
        .task(id: state.albums.count) { await state.refreshRadioSuggestions() }
        .task {
            // Screenshot/QA hook: CABIN_PLAYLIST=<name> opens that playlist / set ("stations" → Radio).
            guard let q = ProcessInfo.processInfo.environment["CABIN_PLAYLIST"] else { return }
            try? await Task.sleep(for: .milliseconds(600))
            if q == "stations" { state.playlistsShowStations = true; return }
            let all = [state.likedSongsPlaylist, state.likedAlbumsSet] + state.playlists
            state.selectedPlaylistID = all.first { $0.name.localizedCaseInsensitiveContains(q) }?.id
        }
        .task {
            // QA hook: CABIN_SET_COVER=<name> opens that set's Edit Cover sheet.
            guard let q = ProcessInfo.processInfo.environment["CABIN_SET_COVER"] else { return }
            try? await Task.sleep(for: .milliseconds(1400))
            let sets = [state.likedAlbumsSet] + state.playlists.filter { $0.kind == .set }
            if let id = sets.first(where: { $0.name.localizedCaseInsensitiveContains(q) })?.id {
                setCover = SetCoverTarget(id: id)
            }
        }
        .sheet(item: $setCover) { t in
            SetCoverSheet(playlistID: t.id).environmentObject(state).environment(\.palette, p)
        }
    }

    private func select(_ id: UUID?) {
        withAnimation(Motion.glide) { state.playlistsShowStations = false; state.selectedPlaylistID = id }
    }

    // MARK: Home

    @State private var homeWidth: CGFloat = 1084

    /// The hub: everything in the tab, as covers.
    private var home: some View {
        let made = state.playlists.filter { $0.isSmart }
        let mine = state.playlists.filter { !$0.isSmart && $0.kind == .playlist }
        let sets = state.playlists.filter { $0.kind == .set }
        // The album grid's own columns, so every page's covers line up.
        let (cell, gap) = CoverGrid.tile(for: homeWidth)
        let mix = cell * 2 + gap   // a mix card spans two of them
        let grid = [GridItem(.adaptive(minimum: cell, maximum: cell), spacing: gap, alignment: .topLeading)]
        return VStack(alignment: .leading, spacing: 0) {
            // Pinned: the title and "+" stay put while the sections scroll under them.
            PageTitle(text: "Playlists") { } trailing: {
                Button {
                    state.showMenu(createMenuItems(), at: CGPoint(x: plusFrame.minX, y: plusFrame.maxY + 4))
                } label: {
                    Image(systemName: "plus").font(.system(size: 14)).frame(width: 22, height: 22)
                }
                .glassIconButton(side: 40).tip("New playlist, set or mix")
                .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { plusFrame = $0 }
            }
        ScrollViewReader { proxy in
        ScrollView {
            VStack(alignment: .leading, spacing: Space.s7) {
                if !made.isEmpty {
                    VStack(alignment: .leading, spacing: Space.s3) {
                        railHeader("Made for You")
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: mix, maximum: mix), spacing: gap, alignment: .topLeading)],
                                  alignment: .leading, spacing: gap) {
                            ForEach(made) { mixCard($0, width: mix) }
                        }
                    }
                }

                VStack(alignment: .leading, spacing: Space.s3) {
                    railHeader("Radio") {
                        Button { withAnimation(Motion.glide) { state.playlistsShowStations = true } } label: {
                            HStack(spacing: 3) {
                                Text("See All").font(.uiBody.weight(.semibold))
                                Image(systemName: "chevron.right").font(.uiCaption.weight(.bold))
                            }
                            .foregroundStyle(p.muted)
                        }
                        .buttonStyle(.soft).modifier(LinkCursor())
                    }
                    stationCards(side: cell, gap: gap)
                }

                VStack(alignment: .leading, spacing: Space.s3) {
                    railHeader("Playlists")
                    LazyVGrid(columns: grid, alignment: .leading, spacing: gap) {
                        likedCard(side: cell)
                        ForEach(mine) { coverCard($0, side: cell) }
                        if mine.isEmpty { newPlaylistCard(side: cell) }
                    }
                }

                VStack(alignment: .leading, spacing: Space.s3) {
                    railHeader("Sets").id("sets")
                    LazyVGrid(columns: grid, alignment: .leading, spacing: gap) {
                        // A card's spines are the crate's shrunk to the card: the same board
                        // share of its width as a crate sleeve's spine is of the sleeve's.
                        let spine = StackDeck.boardShare * cell
                        setCard(state.likedAlbumsSet, side: cell, spine: spine)
                        ForEach(sets) { setCard($0, side: cell, spine: spine) }
                        if sets.isEmpty { newSetCard(side: cell) }
                    }
                }
            }
            .padding(.top, Space.s4)
            .padding(.bottom, Space.s5 + state.playerBarHeight)
        }
        .runsUnderPlayer()
        .scrollIndicators(.never)
        .pageBleed()
        .measureWidth { homeWidth = $0 }
        .dissolveTop()   // under the pinned title
        .task {
            // QA hook: CABIN_PLAYLISTS_SCROLL=sets scrolls the hub to the Sets row (as on iPhone).
            guard ProcessInfo.processInfo.environment["CABIN_PLAYLISTS_SCROLL"] == "sets" else { return }
            try? await Task.sleep(for: .milliseconds(800))
            proxy.scrollTo("sets", anchor: .top)
        }
        }
        }
    }

    private func railHeader(_ title: String) -> some View { railHeader(title) { EmptyView() } }

    private func railHeader<Trailing: View>(_ title: String, @ViewBuilder trailing: () -> Trailing) -> some View {
        HStack(alignment: .firstTextBaseline) {
            SectionTitle(title)
            Spacer()
            trailing()
        }
    }

    // MARK: Cards

    /// Liked Songs as a regular grid tile: a quiet heart cover, name and count, ▶ to play.
    private func likedCard(side: CGFloat) -> some View {
        let count = state.likedTracks.count
        return VStack(alignment: .leading, spacing: Space.s3) {
            Button { open(AppState.likedSongsID) } label: {
                RoundedRectangle(cornerRadius: Radius.sm, style: .continuous).fill(p.glassFill)
                    .overlay {
                        Image(systemName: "heart.fill").font(.system(size: side * 0.26, weight: .semibold))
                            .foregroundStyle(p.muted)
                    }
                    .overlay(RoundedRectangle(cornerRadius: Radius.sm, style: .continuous).strokeBorder(p.edgeSoft, lineWidth: 1))
                    .frame(width: side, height: side)
            }
            .buttonStyle(.soft(hover: 1.0, press: Press.medium, brighten: 0))
            .modifier(HoverOverlay(alignment: .bottomTrailing) {
                if count > 0 {
                    playBubble(dark: true) { player.shuffle = false; state.playPlaylist(state.likedSongsPlaylist, on: player) }
                        .padding(Space.s2)
                }
            })
            VStack(alignment: .leading, spacing: 2) {
                Text("Liked Songs").font(.uiBody.weight(.semibold)).foregroundStyle(p.text).lineLimit(1)
                Text(count == 0 ? "Click ♥ on a song" : "\(count) song\(count == 1 ? "" : "s")")
                    .font(.uiCallout).foregroundStyle(p.muted).lineLimit(1)
            }
        }
        .frame(width: side, alignment: .leading)
    }

    /// Dashed "New set" tile shown beside Liked Albums while you have no sets of your own.
    private func newSetCard(side: CGFloat) -> some View {
        dashedCard(title: "New set", detail: "A box of whole albums", side: side) {
            let s = state.createSet()
            state.selectedPlaylistID = s.id
            state.renamingPlaylistID = s.id
        }
    }

    /// Dashed "New playlist" tile shown in the grid while you have no playlists yet.
    private func newPlaylistCard(side: CGFloat) -> some View {
        dashedCard(title: "New playlist", detail: "Or right-click any song", side: side) {
            let pl = state.createPlaylist()
            state.selectedPlaylistID = pl.id
            state.renamingPlaylistID = pl.id
        }
    }

    private func dashedCard(title: String, detail: String, side: CGFloat, _ action: @escaping () -> Void) -> some View {
        VStack(alignment: .leading, spacing: Space.s3) {
            Button(action: action) {
                RoundedRectangle(cornerRadius: Radius.sm, style: .continuous)
                    .strokeBorder(p.edgeSoft, style: StrokeStyle(lineWidth: 1.5, dash: [6, 5]))
                    .overlay {
                        Image(systemName: "plus").font(.system(size: 28, weight: .semibold)).foregroundStyle(p.muted)
                    }
                    .frame(width: side, height: side)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.soft(hover: 1.0, press: Press.medium, brighten: 0))
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.uiBody.weight(.semibold)).foregroundStyle(p.text)
                Text(detail).font(.uiCallout).foregroundStyle(p.muted).lineLimit(1)
            }
        }
        .frame(width: side, alignment: .leading)
    }

    /// Radio as cover cards — each station shows albums it will actually play and the plain fact
    /// behind it. Until there's history to build on, a single Library radio card stands in.
    private func stationCards(side: CGFloat, gap: CGFloat) -> some View {
        ScrollView(.horizontal) {
            HStack(alignment: .top, spacing: gap) {
                if state.radioSuggestionsLoaded && state.radioSuggestions.isEmpty {
                    emptyCard("Library radio", detail: "Endless mix from everything you own",
                              symbol: "antenna.radiowaves.left.and.right") { state.startLibraryRadio(on: player) }
                        .frame(width: 320)
                }
                ForEach(state.radioSuggestions) { stationCard($0, side: side) }
            }
        }
        .scrollIndicators(.never)
        .scrollClipDisabled()   // the covers' shadows reach past the shelf
        .pageBleed()
    }

    private func stationCard(_ s: RadioSuggestion, side: CGFloat) -> some View {
        let live = state.radioActive && state.currentRadioSeed == s.seed
        return Button { live ? state.openRadioQueue() : state.startStation(s.seed, on: player) } label: {
            VStack(alignment: .leading, spacing: Space.s3) {
                StationArt(covers: s.covers, side: side, live: live, starting: state.radioStarting == s.seed)
                    .tileShadow()
                VStack(alignment: .leading, spacing: 2) {
                    Text(s.title).font(.uiBody.weight(.semibold)).foregroundStyle(p.text).lineLimit(1)
                    Text(s.subtitle).font(.uiCallout).foregroundStyle(p.muted)
                        .lineLimit(2, reservesSpace: true).multilineTextAlignment(.leading)
                }
            }
            .frame(width: side, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.soft(hover: 1.0, press: Press.medium, brighten: 0))
        .appContextMenu {
            var items = [AppMenuItem(title: "Play", systemImage: "play.fill") { state.startStation(s.seed, on: player) }]
            if !state.isStationSaved(s.seed) {
                items.append(AppMenuItem(title: "Save Station", systemImage: "plus") { state.saveStation(s.seed, name: s.savedName) })
            }
            return items
        }
        .accessibilityLabel("\(s.title) radio, \(s.subtitle)\(live ? ", on air" : "")")
    }

    /// A "Made for you" smart mix: its covers blurred into a wash behind the title and blurb.
    private func mixCard(_ pl: Playlist, width: CGFloat) -> some View {
        let h: CGFloat = 156
        return Button { open(pl.id) } label: {
            CoverWashCard(width: width, height: h) {
                PlaylistMosaic(tracks: pl.coverTracks, side: width, custom: pl.coverImageData)
            } content: {
                if let rule = pl.smart {
                    Label(rule.blurb, systemImage: rule.symbol)
                        .font(.uiCallout.weight(.semibold)).foregroundStyle(p.washMuted)
                        .lineLimit(1)
                        .padding(Space.s4)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                }
                HStack(alignment: .bottom, spacing: Space.s3) {
                    PlaylistMosaic(tracks: pl.coverTracks, side: 64, custom: pl.coverImageData)
                        .clipShape(RoundedRectangle(cornerRadius: Radius.row, style: .continuous))
                        .shadow(color: .black.opacity(0.4), radius: 8, y: 4)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(pl.name).font(.system(size: 18, weight: .bold)).foregroundStyle(p.washText)
                            .lineLimit(2).multilineTextAlignment(.leading)
                        Text(pl.itemCountLabel).font(.uiCallout.weight(.medium)).foregroundStyle(p.washMuted)
                    }
                    Spacer(minLength: 44)
                }
                .padding(Space.s4)
            }
        }
        .buttonStyle(.soft(hover: 1.0, press: Press.large, brighten: 0))
        .modifier(HoverOverlay(alignment: .bottomTrailing) {
            if !pl.isEmpty { playBubble(dark: false) { play(pl) }.padding(Space.s3) }
        })
        .appContextMenu { cardMenu(pl) }
    }

    /// A playlist as a big square cover with its name and count underneath.
    private func coverCard(_ pl: Playlist, side: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: Space.s3) {
            Button { open(pl.id) } label: {
                PlaylistMosaic(tracks: pl.coverTracks, side: side, custom: pl.coverImageData)
                    .clipShape(RoundedRectangle(cornerRadius: Radius.sm, style: .continuous))
                    .tileShadow()
            }
            .buttonStyle(.soft(hover: 1.0, press: Press.medium, brighten: 0))
            .modifier(HoverOverlay(alignment: .bottomTrailing) {
                if !pl.isEmpty { playBubble(dark: true) { play(pl) }.padding(Space.s2) }
            })
            .appContextMenu { cardMenu(pl) }
            cardCaption(pl)
        }
        .frame(width: side, alignment: .leading)
    }

    /// A set's card: the cover you chose for it, like a playlist's, or by default its records'
    /// spines piled up from the bottom of the card (`SetSpineCard`).
    private func setCard(_ pl: Playlist, side: CGFloat, spine: CGFloat) -> some View {
        let fit = SetSpineCard.lines(side: side, spine: spine)
        return VStack(alignment: .leading, spacing: Space.s3) {
            Button { open(pl.id) } label: {
                if let custom = pl.coverImageData {
                    PlaylistMosaic(tracks: [], side: side, custom: custom)
                        .clipShape(RoundedRectangle(cornerRadius: Radius.sm, style: .continuous))
                        .tileShadow()
                } else {
                    SetSpineCard(name: pl.name,
                                 albums: pl.albumRefs.prefix(fit).map(spineAlbum),
                                 count: pl.albumRefs.count,
                                 liked: pl.id == AppState.likedAlbumsID,
                                 backdrop: state.setBackdrop(of: pl),
                                 side: side, spine: spine)
                }
            }
            .buttonStyle(.soft(hover: 1.0, press: Press.medium, brighten: 0))
            .accessibilityLabel("\(pl.name), \(pl.itemCountLabel)")
            .modifier(HoverOverlay(alignment: .bottomTrailing) {
                if !pl.isEmpty { playBubble(dark: true) { play(pl) }.padding(Space.s2) }
            })
            .appContextMenu { cardMenu(pl) }
            cardCaption(pl)
        }
        .frame(width: side, alignment: .leading)
    }

    /// A set's record as a library album for its spine: the live album, or (if a re-sync orphaned
    /// the reference) one rebuilt from what the set stored, so the spine still has its cover colour.
    private func spineAlbum(_ ref: SetAlbum) -> Album {
        if let live = state.album(id: ref.id) { return live }
        var a = Album(title: ref.title, artist: ref.artist, year: "", format: "", lossless: false, g0: ref.g0, g1: ref.g1)
        a.id = ref.id
        a.artworkURL = ref.artworkURL
        a.artworkData = ref.artworkData
        return a
    }

    private func cardCaption(_ pl: Playlist) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(pl.name).font(.uiBody.weight(.semibold)).foregroundStyle(p.text).lineLimit(1)
            Text(pl.itemCountLabel).font(.uiCallout).foregroundStyle(p.muted).lineLimit(1)
        }
    }

    /// Round ▶ that plays a record without opening it.
    private func playBubble(dark: Bool, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: "play.fill").font(.system(size: 14, weight: .bold))
                .foregroundStyle(dark ? .white : .black)
                .frame(width: 38, height: 38)
                // The material follows the window's scheme, not `dark` — pin it dark so a Light
                // app doesn't put a white glyph on white frost over the cover.
                .background(Circle().fill(dark ? AnyShapeStyle(.ultraThinMaterial) : AnyShapeStyle(Color.white))
                    .environment(\.colorScheme, .dark))
                .overlay(Circle().strokeBorder(.white.opacity(dark ? 0.25 : 0), lineWidth: 1))
                .shadow(color: .black.opacity(0.3), radius: 6, y: 3)
        }
        .buttonStyle(.soft(hover: 1.06, press: Press.small, brighten: 0))
        .tip("Play")
        .accessibilityLabel("Play")
    }

    private func emptyCard(_ title: String, detail: String, symbol: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: Space.s4) {
                Image(systemName: symbol).font(.uiTitle.weight(.semibold)).foregroundStyle(p.accent)
                    .frame(width: 52, height: 52)
                    .background(RoundedRectangle(cornerRadius: Radius.sm, style: .continuous).fill(p.accent.opacity(0.14)))
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.system(size: 16, weight: .semibold)).foregroundStyle(p.text)
                    Text(detail).font(.uiBody).foregroundStyle(p.muted)
                        .fixedSize(horizontal: false, vertical: true).multilineTextAlignment(.leading)
                }
                Spacer(minLength: 0)
                Image(systemName: "plus").font(.uiTitle3.weight(.bold)).foregroundStyle(p.muted2)
            }
            .padding(Space.s4)
            .background(RoundedRectangle(cornerRadius: Radius.sm, style: .continuous)
                .strokeBorder(p.edgeSoft, style: StrokeStyle(lineWidth: 1.5, dash: [6, 5])))
            .contentShape(Rectangle())
        }
        .buttonStyle(.soft(hover: 1.0, press: Press.large, brighten: 0))
    }

    private func open(_ id: UUID) { select(id) }

    private func play(_ pl: Playlist, shuffled: Bool = false) {
        player.shuffle = false
        if pl.kind == .set { state.playSet(pl, on: player, shuffled: shuffled) }
        else { state.playPlaylist(pl, on: player, shuffled: shuffled) }
    }

    private func cardMenu(_ pl: Playlist) -> [AppMenuItem] {
        var items: [AppMenuItem] = []
        if !pl.isEmpty {
            items.append(AppMenuItem(title: "Play", systemImage: "play.fill") { play(pl) })
            items.append(AppMenuItem(title: "Shuffle", systemImage: "shuffle") { play(pl, shuffled: true) })
            items.append(.divider())
        }
        if pl.kind == .set {
            items.append(AppMenuItem(title: "Change Cover…", systemImage: "photo") { setCover = SetCoverTarget(id: pl.id) })
        }
        if pl.id == AppState.likedAlbumsID { return items }   // virtual: nothing to rename/delete
        if !pl.isSmart {
            items.append(AppMenuItem(title: "Rename", systemImage: "pencil") {
                state.renamingPlaylistID = pl.id; state.selectedPlaylistID = pl.id
            })
        }
        items.append(AppMenuItem(title: pl.kind == .set ? "Delete Set" : "Delete Playlist", systemImage: "trash",
                                 role: .destructive, holdToConfirm: true) {
            state.deletePlaylist(pl.id)
        })
        return items
    }

    // MARK: New menu (playlist / set / smart mixes)

    private func createMenuItems() -> [AppMenuItem] {
        var items: [AppMenuItem] = [
            AppMenuItem(title: "New Playlist", systemImage: "music.note.list") {
                let pl = state.createPlaylist()
                state.selectedPlaylistID = pl.id
                state.renamingPlaylistID = pl.id
            },
            AppMenuItem(title: "New Set", systemImage: "square.stack.3d.up") {
                let s = state.createSet()
                state.selectedPlaylistID = s.id
                state.renamingPlaylistID = s.id
            },
            .divider(),
        ]
        let (months, years) = periodMenuItems()
        var month = AppMenuItem(title: "Best of Month…", systemImage: "trophy") {}
        month.submenu = months
        items.append(month)
        var year = AppMenuItem(title: "Best of Year…", systemImage: "trophy.fill") {}
        year.submenu = years
        items.append(year)
        return items
    }

    /// Every month / year you've actually listened in (most recent first), plus the current
    /// period so the menu is never empty on a fresh library.
    private func periodMenuItems() -> (months: [AppMenuItem], years: [AppMenuItem]) {
        let cal = Calendar.current
        var monthKeys = Set<Int>()   // year * 100 + month
        var yearKeys = Set<Int>()
        for e in HistoryStore.load() where e.isRealListen {
            let c = cal.dateComponents([.year, .month], from: e.date)
            if let y = c.year, let m = c.month { monthKeys.insert(y * 100 + m); yearKeys.insert(y) }
        }
        let nowC = cal.dateComponents([.year, .month], from: Date())
        if let y = nowC.year, let m = nowC.month { monthKeys.insert(y * 100 + m); yearKeys.insert(y) }
        let months = monthKeys.sorted(by: >).map { key -> AppMenuItem in
            let y = key / 100, m = key % 100
            return AppMenuItem(title: "\(SmartRule.monthName(m)) \(y)", systemImage: "calendar") {
                state.createSmartPlaylist(.bestOf(year: y, month: m))
            }
        }
        let years = yearKeys.sorted(by: >).map { y in
            AppMenuItem(title: "\(y)", systemImage: "calendar") { state.createSmartPlaylist(.bestOf(year: y, month: nil)) }
        }
        return (months, years)
    }
}

/// A page over the Playlists hub sits like an album page: no tab header, content starting just
/// below the title bar (Back is in the title bar), dissolving as it scrolls up under it.
struct PageUnderTitlebar: ViewModifier {
    /// Top inset for the page's first content: the title-bar strip + a little clearance.
    static let top: CGFloat = WindowSize.titlebarHeight + Space.s4

    func body(content: Content) -> some View {
        content
            // Measure from the window's top edge like the album page — otherwise the title-bar
            // inset was added twice (safe area + `top`), leaving a big gap above the cover.
            .ignoresSafeArea(.container, edges: .top)
            .modifier(TopScrollEdge(hiddenHeight: WindowSize.titlebarHeight - Space.s3))
    }
}

/// Shows `overlay` only while the pointer is over the view — Mac covers reveal their ▶ on hover.
struct HoverOverlay<O: View>: ViewModifier {
    var alignment: Alignment
    @ViewBuilder var overlay: () -> O
    @State private var hovering = false

    func body(content: Content) -> some View {
        content
            .onHover { h in withAnimation(Motion.hover) { hovering = h } }
            .overlay(alignment: alignment) {
                overlay().opacity(hovering ? 1 : 0).allowsHitTesting(hovering)
            }
    }
}

// MARK: - Playlist / set page

/// Which set's Edit Cover sheet is open.
private struct SetCoverTarget: Identifiable { let id: UUID }

/// Wraps a picked image for the cover crop sheet so `.sheet(item:)` always has content.
private struct CoverCropRequest: Identifiable {
    let id = UUID()
    let image: NSImage
}

private struct PlaylistDetail: View {
    let playlist: Playlist
    @EnvironmentObject var state: AppState
    @EnvironmentObject var player: PlayerEngine
    @Environment(\.palette) private var p
    @FocusState private var nameFocused: Bool
    @State private var draftName = ""
    @State private var coverCrop: CoverCropRequest?
    @State private var setCover: SetCoverTarget?
    @State private var addAlbumsShown = false
    @State private var moreFrame: CGRect = .zero
    /// Lengths read from local files (imports, downloads) that no tracklist cache knows.
    @State private var fileDurations: [URL: TimeInterval] = [:]
    /// Bumped after a background Bandcamp resolve fills `TracklistCache` (it isn't observable).
    @State private var cacheTick = 0

    private var isRenaming: Bool { state.renamingPlaylistID == playlist.id }
    private var isLikedList: Bool { playlist.id == AppState.likedSongsID }
    private var isLikedAlbums: Bool { playlist.id == AppState.likedAlbumsID }
    /// Liked Songs / Liked Albums / smart playlists aren't hand-editable (no rename/cover/reorder).
    private var isReadOnly: Bool { isLikedList || isLikedAlbums || playlist.isSmart }

    /// The record currently spinning, if it belongs to this set — drives the header takeover.
    private var nowSpinning: SetAlbum? {
        let id = state.nowPlayingAlbumID ?? player.current?.albumID
        return playlist.albumRefs.first { $0.id == id }
    }

    var body: some View {
        Group {
            if playlist.isEmpty {
                VStack(alignment: .leading, spacing: Space.s6) {
                    header
                    VStack(spacing: Space.s2) {
                        Text(isLikedList ? "No liked songs yet"
                             : isLikedAlbums ? "No liked albums yet"
                             : playlist.isSmart ? "Nothing here yet"
                             : playlist.kind == .set ? "This set is empty" : "This playlist is empty")
                            .font(.uiTitle3.weight(.medium)).foregroundStyle(p.muted)
                        Text(isLikedList ? "Click the heart on any song to save it here."
                             : isLikedAlbums ? "Click the heart on any album to save it here."
                             : playlist.isSmart ? "It fills in automatically as you listen."
                             : playlist.kind == .set ? "Right-click an album → “Add to set”." : "Right-click an album → “Add to playlist”.")
                            .font(.uiBody).foregroundStyle(p.muted2)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                .padding(.horizontal, Space.page).padding(.top, PageUnderTitlebar.top)
            } else if playlist.kind == .set {
                // The header rides inside the grid's scroll view so the whole page scrolls.
                SetGrid(playlist: playlist, onAdd: isReadOnly ? nil : { addAlbumsShown = true },
                        header: AnyView(header.padding(.top, PageUnderTitlebar.top).padding(.bottom, Space.s6)))
                    .padding(.horizontal, Space.page)
            } else {
                trackList
            }
        }
        .modifier(PageUnderTitlebar())
        .sheet(item: $coverCrop) { req in
            ProfileCropSheet(image: req.image, square: true, title: "Crop cover",
                             onCancel: { coverCrop = nil },
                             onCrop: { data in
                state.setPlaylistCover(playlist.id, data: data)
                coverCrop = nil
            })
            .environment(\.palette, p)
        }
        .sheet(isPresented: $addAlbumsShown) {
            AddAlbumsToSetSheet(setID: playlist.id).environmentObject(state).environment(\.palette, p)
        }
        .sheet(item: $setCover) { t in
            SetCoverSheet(playlistID: t.id).environmentObject(state).environment(\.palette, p)
        }
    }

    private func moreItems() -> [AppMenuItem] {
        var items: [AppMenuItem] = []
        if playlist.isSmart {
            if case .bestOf(let y, let m?)? = playlist.smart {
                items.append(AppMenuItem(title: "Show Receipt for \(SmartRule.monthName(m))", systemImage: "ticket") {
                    state.receiptMonth = ReceiptMonth(year: y, month: m)
                })
            }
            items.append(AppMenuItem(title: "Refresh", systemImage: "arrow.clockwise") {
                Task { await state.rebuildSmartPlaylist(playlist.id) }
            })
            items.append(.divider())
            items.append(AppMenuItem(title: "Delete Playlist", systemImage: "trash", role: .destructive, holdToConfirm: true) {
                state.deletePlaylist(playlist.id); state.selectedPlaylistID = nil
            })
            return items
        }
        guard !isLikedList && !isLikedAlbums else { return [] }
        items.append(AppMenuItem(title: "Rename", systemImage: "pencil") { state.renamingPlaylistID = playlist.id })
        items.append(AppMenuItem(title: "Change Cover…", systemImage: "photo") { editCover() })
        if playlist.coverImageData != nil {
            items.append(AppMenuItem(title: "Remove Custom Cover", systemImage: "photo.badge.arrow.down") {
                state.setPlaylistCover(playlist.id, data: nil)
            })
        }
        if playlist.kind == .set {
            items.append(AppMenuItem(title: "Add Albums…", systemImage: "plus") { addAlbumsShown = true })
            var sort = AppMenuItem(title: "Sort By", systemImage: "arrow.up.arrow.down") {}
            sort.submenu = [AppMenuItem(title: "Artist", systemImage: "music.mic") { state.sortSet(playlist.id, by: .artist) },
                            AppMenuItem(title: "Album Title", systemImage: "textformat") { state.sortSet(playlist.id, by: .album) }]
            items.append(sort)
        }
        items.append(.divider())
        items.append(AppMenuItem(title: playlist.kind == .set ? "Delete Set" : "Delete Playlist", systemImage: "trash",
                                 role: .destructive, holdToConfirm: true) {
            state.deletePlaylist(playlist.id); state.selectedPlaylistID = nil
        })
        return items
    }

    private func pickCover() {
        pickImageFile { img in coverCrop = CoverCropRequest(image: img) }
    }

    /// A set opens Edit Cover (background + photo); a playlist goes straight to its photo.
    private func editCover() {
        if playlist.kind == .set { setCover = SetCoverTarget(id: playlist.id) } else { pickCover() }
    }

    /// Play this record, dispatching to the set or playlist queue builder.
    private func play(shuffled: Bool = false) {
        player.shuffle = false   // the queue itself is shuffled; skips then walk it in order
        if playlist.kind == .set { state.playSet(playlist, on: player, shuffled: shuffled) }
        else { state.playPlaylist(playlist, on: player, shuffled: shuffled) }
    }

    /// Length of one playlist song: the album's cached Bandcamp tracklist, else the local file's
    /// own length (nil until `loadMissingDurations` has found it).
    private func duration(_ t: PlaylistTrack) -> TimeInterval? {
        _ = cacheTick
        guard let album = state.album(id: t.albumID) else { return nil }
        if let tracks = TracklistCache.shared.displayTracks(for: album),
           tracks.indices.contains(t.trackIndex), let d = tracks[t.trackIndex].duration { return d }
        return localFile(t, in: album).flatMap { fileDurations[$0] }
    }

    /// The file a song plays from when its album lives on disk (same mapping as `resolveTracks`).
    private func localFile(_ t: PlaylistTrack, in album: Album) -> URL? {
        if let locals = album.localTracks, !locals.isEmpty {
            return locals.indices.contains(t.trackIndex) ? locals[t.trackIndex] : nil
        }
        if let url = album.url, url.isFileURL { return url }
        return nil
    }

    /// Fills in lengths the rows can't show yet: reads local files' durations, and resolves (once
    /// per album, quietly) Bandcamp albums whose tracklist was never cached.
    private func loadMissingDurations() async {
        var resolved = Set<UUID>()
        for t in playlist.tracks where duration(t) == nil {
            if Task.isCancelled { return }
            guard let album = state.album(id: t.albumID) else { continue }
            if let file = localFile(t, in: album) {
                guard fileDurations[file] == nil,
                      let d = try? await AVURLAsset(url: file).load(.duration),
                      d.seconds.isFinite, d.seconds > 0 else { continue }
                fileDurations[file] = d.seconds
            } else if album.source == .bandcamp, album.bandcampItemURL != nil,
                      TracklistCache.shared.displayTracks(for: album) == nil,
                      resolved.insert(album.id).inserted {
                _ = await state.resolveTracks(for: album, announce: false)
                cacheTick += 1
            }
        }
    }

    /// "6 tracks · 24 min" (sets: "5 albums"); smart lists add their blurb.
    private var subtitle: String {
        var parts = [playlist.itemCountLabel]
        if playlist.kind == .playlist {
            let total = playlist.tracks.compactMap(duration).reduce(0, +)
            if total > 0 {
                let m = Int((total / 60).rounded())
                parts.append(m >= 60 ? "\(m / 60) h \(m % 60) min" : "\(m) min")
            }
        }
        return parts.joined(separator: " · ")
    }

    /// A set's card artwork at `side`: the same view as its grid card.
    @ViewBuilder private func setArtwork(side: CGFloat) -> some View {
        if let custom = playlist.coverImageData {
            PlaylistMosaic(tracks: [], side: side, custom: custom)
        } else {
            let spine = StackDeck.boardShare * side
            SetSpineCard(name: playlist.name,
                         albums: playlist.albumRefs.prefix(SetSpineCard.lines(side: side, spine: spine)).map(spineAlbum),
                         count: playlist.albumRefs.count,
                         liked: isLikedAlbums,
                         backdrop: state.setBackdrop(of: playlist),
                         side: side, spine: spine)
        }
    }

    /// A set's record as a library album (the live one, or rebuilt from what the set stored).
    private func spineAlbum(_ ref: SetAlbum) -> Album {
        if let live = state.album(id: ref.id) { return live }
        var a = Album(title: ref.title, artist: ref.artist, year: "", format: "", lossless: false, g0: ref.g0, g1: ref.g1)
        a.id = ref.id
        a.artworkURL = ref.artworkURL
        a.artworkData = ref.artworkData
        return a
    }

    private var kindLabel: String {
        if isLikedList || isLikedAlbums { return "LIKED" }
        if playlist.isSmart { return "MADE FOR YOU" }
        return playlist.kind == .set ? "SET" : "PLAYLIST"
    }

    /// The album page's header (same design system): big rounded cover with the deep shadow, a
    /// quiet eyebrow, the bold title, a details line, tags, then glass Play / Shuffle and round
    /// glass buttons.
    private var header: some View {
        HStack(alignment: .bottom, spacing: Space.s6) {
            Group {
                if playlist.kind == .set {
                    // A set shows its own card, as in the grid: its photo, or the sky + spine pile
                    // + name. A spinning record just badges it.
                    setArtwork(side: 220)
                        .overlay(alignment: .bottomLeading) {
                            if nowSpinning != nil {
                                NowPlayingBars(color: .white).padding(8)
                                    .background(Circle().fill(.black.opacity(0.55))).padding(8)
                            }
                        }
                } else if let cur = nowSpinning {
                    // While a record from this box is spinning, the header features it.
                    recordCover(cur, side: 220)
                        .overlay(alignment: .bottomLeading) {
                            NowPlayingBars(color: .white).padding(8)
                                .background(Circle().fill(.black.opacity(0.55))).padding(8)
                        }
                } else {
                    PlaylistMosaic(tracks: playlist.coverTracks, side: 220, custom: playlist.coverImageData,
                                   symbol: isLikedList || isLikedAlbums ? "heart.fill" : playlist.smart?.symbol)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: Radius.sm, style: .continuous))
            .heroShadow()
            .animation(.easeInOut(duration: 0.3), value: nowSpinning?.id)
            .appContextMenu {
                guard !isReadOnly else { return [] }
                var items = [AppMenuItem(title: "Change Cover…", systemImage: "photo") { editCover() }]
                if playlist.coverImageData != nil {
                    items.append(AppMenuItem(title: "Remove Custom Cover", systemImage: "photo.badge.arrow.down") {
                        state.setPlaylistCover(playlist.id, data: nil)
                    })
                }
                return items
            }

            VStack(alignment: .leading, spacing: Space.s3) {
                Text(kindLabel).font(.uiSubheadline).kerning(1).foregroundStyle(p.muted2)
                Group {
                    if isRenaming && !isReadOnly {
                        TextField("Name", text: $draftName)
                            .textFieldStyle(.plain)
                            .focused($nameFocused)
                            .onSubmit { commitName() }
                            .onAppear { draftName = playlist.name; nameFocused = true }
                            .onChange(of: nameFocused) { _, focused in if !focused { commitName() } }
                    } else {
                        Text(playlist.name)
                            .lineLimit(2).truncationMode(.tail)
                            .onTapGesture(count: 2) { if !isReadOnly { state.renamingPlaylistID = playlist.id } }
                            .help(isReadOnly ? "" : "Double-click to rename")
                    }
                }
                .font(.uiPageTitle.weight(.bold)).kerning(-0.6)
                .foregroundStyle(p.text)

                if let cur = nowSpinning {
                    Label("\(cur.title) · \(cur.artist)", systemImage: "music.note")
                        .font(.uiTitle3.weight(.semibold)).foregroundStyle(p.accent).lineLimit(1)
                } else {
                    Text(subtitle).font(.uiTitle3.weight(.semibold)).foregroundStyle(p.text.opacity(0.9))
                }

                if let rule = playlist.smart {
                    HStack(spacing: Space.s2) { Pill(text: rule.blurb, filled: true) }.padding(.top, 2)
                }

                HStack(spacing: Space.s3) {
                    Button { play() } label: {
                        Label("Play", systemImage: "play.fill").font(.uiBody.weight(.bold))
                            .padding(.horizontal, Space.s2)
                    }
                    .modifier(GlassButton(prominent: true)).controlSize(.extraLarge)
                    .disabled(playlist.isEmpty)
                    .onHover { if $0, playlist.kind == .playlist { state.prewarmPlaylist(playlist) } }

                    Button { play(shuffled: true) } label: {
                        Label("Shuffle", systemImage: "shuffle").font(.uiBody.weight(.semibold))
                    }
                    .modifier(GlassButton()).controlSize(.extraLarge)
                    .disabled(playlist.isEmpty)

                    let items = moreItems()
                    if !items.isEmpty {
                        Button { state.showMenu(items, at: CGPoint(x: moreFrame.minX, y: moreFrame.maxY + 4)) } label: {
                            Image(systemName: "ellipsis").font(.system(size: 14)).frame(width: 22, height: 22)
                        }
                        .glassIconButton(side: 40).accessibilityLabel("More").tip("More")
                        .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { moreFrame = $0 }
                    }
                }
                .padding(.top, Space.s3)
            }
            Spacer(minLength: 0)
        }
    }

    private func recordCover(_ ref: SetAlbum, side: CGFloat) -> some View {
        let gradient = LinearGradient(colors: [Color(white: ref.g0), Color(white: ref.g1)],
                                      startPoint: .topLeading, endPoint: .bottomTrailing)
        return RoundedRectangle(cornerRadius: Radius.card, style: .continuous)
            .fill(gradient)
            .frame(width: side, height: side)
            .overlay {
                if let data = ref.artworkData, let img = ArtworkCache.image(data: data) {
                    Image(nsImage: img).resizable().scaledToFill()
                } else if let url = ref.artworkURL {
                    CachedRemoteImage(url: url) { Color.clear }
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: Radius.card, style: .continuous))
    }

    // Manual drag-gesture reorder (SwiftUI's .onDrag/.onDrop don't fire reliably for rows inside a
    // ScrollView on macOS). draggingID = row in flight; dragY = its live vertical offset.
    @State private var draggingID: UUID?
    @State private var dragY: CGFloat = 0
    @State private var lastTranslation: CGFloat = 0
    /// One row's on-screen height — the step size for index math.
    private let rowH: CGFloat = 58

    /// The album page's tracklist: a "TRACKS" heading, then rows in the same style (number ↔ ▶ on
    /// hover, title, heart and ••• on hover, soft highlight) — plus the song's cover and artist ·
    /// album, since a playlist mixes albums. Click plays; drag ≡ to reorder. The header scrolls with it.
    private var trackList: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Space.s7) {
                header.padding(.top, PageUnderTitlebar.top)
                VStack(alignment: .leading, spacing: Space.s3) {
                    HStack {
                        SectionTitle("Tracks")
                        Spacer()
                        Text(isReadOnly ? "Right-click a track for more" : "Drag ≡ to reorder · right-click for more")
                            .font(.uiSubheadline).foregroundStyle(p.muted2)
                    }
                    LazyVStack(spacing: 0) {
                        ForEach(Array(playlist.tracks.enumerated()), id: \.element.id) { i, track in
                            PlaylistTrackRow(
                                index: i, track: track,
                                duration: duration(track),
                                playing: player.current?.albumID == track.albumID && player.current?.trackIndex == track.trackIndex,
                                liked: state.isLiked(track),
                                reorderable: !isReadOnly,
                                dragging: draggingID == track.id,
                                menuItems: { trackMenu(track, at: i) },
                                onPlay: { state.playPlaylist(playlist, on: player, startAt: i) },
                                onLike: { state.toggleLikedSong(track) },
                                dragOffsetY: draggingID == track.id ? dragY : 0,
                                onDragChanged: isReadOnly ? nil : { th in dragChanged(track, translationY: th) },
                                onDragEnded: isReadOnly ? nil : { dragEnded() })
                            .zIndex(draggingID == track.id ? 1 : 0)
                        }
                    }
                }
            }
            .padding(.horizontal, Space.page)
            .padding(.bottom, Space.s7 + state.playerBarHeight)
        }
        .runsUnderPlayer()
        .scrollIndicators(.never)
        .task(id: playlist.tracks.map(\.id)) { await loadMissingDurations() }
    }

    private func trackMenu(_ track: PlaylistTrack, at i: Int) -> [AppMenuItem] {
        var items = [AppMenuItem(title: "Play", systemImage: "play.fill") { state.playPlaylist(playlist, on: player, startAt: i) }]
        if state.album(id: track.albumID) != nil {
            items.append(AppMenuItem(title: "Go to Album", systemImage: "square.stack") { state.openedAlbumID = track.albumID })
        }
        if isLikedList || !playlist.isSmart {
            items.append(.divider())
            items.append(AppMenuItem(title: isLikedList ? "Unlike Song" : "Remove From Playlist",
                                     systemImage: isLikedList ? "heart.slash" : "minus.circle", role: .destructive) {
                deleteTrack(track, at: i)
            })
        }
        return items
    }

    /// Live reorder: accumulate the handle's drag, and each time it crosses a row height, move the
    /// dragged track one slot and subtract that height back out so it stays under the cursor.
    private func dragChanged(_ track: PlaylistTrack, translationY: CGFloat) {
        if draggingID != track.id { draggingID = track.id; dragY = 0; lastTranslation = 0 }
        dragY += translationY - lastTranslation
        lastTranslation = translationY
        guard let cur = playlist.tracks.firstIndex(where: { $0.id == track.id }) else { return }
        let steps = Int((dragY / rowH).rounded())
        guard steps != 0 else { return }
        let target = max(0, min(playlist.tracks.count - 1, cur + steps))
        if target != cur {
            state.reorderPlaylistTrack(playlist.id, from: cur, to: target)
            dragY -= CGFloat(target - cur) * rowH
        }
    }

    private func dragEnded() {
        withAnimation(.spring(response: 0.3, dampingFraction: 0.85)) {
            draggingID = nil; dragY = 0; lastTranslation = 0
        }
    }

    /// Remove one track: unlike for the Liked list, plain remove for an ordinary playlist.
    private func deleteTrack(_ track: PlaylistTrack, at i: Int) {
        if isLikedList { state.unlikeSongs(at: IndexSet(integer: i)) }
        else if !playlist.isSmart { state.removeTrackFromPlaylist(playlist.id, trackID: track.id) }
    }

    private func commitName() {
        if !draftName.trimmingCharacters(in: .whitespaces).isEmpty {
            state.renamePlaylist(playlist.id, to: draftName)
        }
        state.renamingPlaylistID = nil
    }
}

/// One playlist song, styled like the album page's `AlbumTrackRow`: number ↔ ▶ cross-fade on
/// hover (bars while playing), title, then heart and ••• that fade in on hover. Adds the song's
/// cover and artist · album (a playlist mixes albums), its length, and a drag handle.
private struct PlaylistTrackRow: View {
    let index: Int
    let track: PlaylistTrack
    var duration: TimeInterval?
    var playing = false
    var liked = false
    var reorderable = false
    var dragging = false
    let menuItems: () -> [AppMenuItem]
    let onPlay: () -> Void
    let onLike: () -> Void
    var dragOffsetY: CGFloat = 0
    /// Non-nil when reorderable — the handle drives these with its DragGesture (kept off the
    /// play Button, which would swallow the gesture on macOS).
    var onDragChanged: ((CGFloat) -> Void)? = nil
    var onDragEnded: (() -> Void)? = nil
    @EnvironmentObject var state: AppState
    @EnvironmentObject var player: PlayerEngine
    @Environment(\.palette) private var p
    @State private var hovering = false
    @State private var moreFrame: CGRect = .zero

    private var time: String {
        guard let d = duration, d > 0 else { return "" }
        let s = Int(d.rounded())
        return "\(s / 60):" + String(format: "%02d", s % 60)
    }

    var body: some View {
        HStack(spacing: Space.s3) {
            Button(action: onPlay) {
                HStack(spacing: Space.s4) {
                    ZStack {
                        if playing && player.isPlaying {
                            NowPlayingBars(color: p.accent)
                        } else if playing {
                            Image(systemName: "pause.fill").font(.uiSubheadline).foregroundStyle(p.accent)
                        } else {
                            // Number ↔ play button cross-fade on hover.
                            Text("\(index + 1)").font(.uiBody.monospacedDigit())
                                .foregroundStyle(p.muted2).opacity(hovering ? 0 : 1)
                            Image(systemName: "play.fill").font(.uiSubheadline)
                                .foregroundStyle(p.text).opacity(hovering ? 1 : 0)
                        }
                    }
                    .frame(width: 26)
                    .animation(.easeInOut(duration: 0.12), value: hovering)

                    PlaylistMosaic(tracks: [track], side: 34)
                        .clipShape(RoundedRectangle(cornerRadius: Radius.thumb, style: .continuous))
                    VStack(alignment: .leading, spacing: 1) {
                        Text(track.title).font(.system(size: 14, weight: playing ? .semibold : .regular)).help(track.title)
                            .foregroundStyle(playing ? p.accent : p.text.opacity(0.85)).lineLimit(1)
                        Text("\(track.artist) · \(track.albumTitle)")
                            .font(.uiCallout).foregroundStyle(p.muted).lineLimit(1)
                    }
                    Spacer(minLength: Space.s3)
                    Text(time).font(.uiCallout.monospacedDigit()).foregroundStyle(p.muted2)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.soft(hover: 1.0, press: Press.surface, brighten: 0))

            // Like this song.
            Button(action: onLike) {
                Image(systemName: liked ? "heart.fill" : "heart").font(.uiBody)
                    .foregroundStyle(liked ? p.accent : p.muted2)
                    .frame(width: 26, height: 26).contentShape(Rectangle())
            }
            .buttonStyle(.soft)
            .opacity(liked || hovering ? 1 : 0.35)
            .tip(liked ? "Unfavourite song" : "Favourite song")

            // More actions (app-styled menu, anchored under the button).
            Button {
                state.showMenu(menuItems(), at: CGPoint(x: moreFrame.minX, y: moreFrame.maxY + 4))
            } label: {
                Image(systemName: "ellipsis").font(.system(size: 14)).foregroundStyle(p.muted)
                    .frame(width: 26, height: 26).contentShape(Rectangle())
            }
            .buttonStyle(.soft)
            .opacity(hovering ? 1 : 0.35)
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { moreFrame = $0 }
            .tip("More")

            if reorderable, let onDragChanged, let onDragEnded {
                Image(systemName: "line.3.horizontal").font(.uiBody)
                    .foregroundStyle(dragging ? p.text : p.muted)
                    .opacity(hovering || dragging ? 1 : 0.35)
                    .frame(width: 22, height: 26).contentShape(Rectangle())
                    .gesture(
                        DragGesture(minimumDistance: 2)
                            .onChanged { onDragChanged($0.translation.height) }
                            .onEnded { _ in onDragEnded() }
                    )
                    .help("Drag to reorder")
                    .accessibilityHidden(true)
            }
        }
        .padding(.vertical, Space.s3).padding(.horizontal, Space.s3)
        .background(RoundedRectangle(cornerRadius: Radius.row, style: .continuous).fill(playing || dragging ? p.glassFill : .clear))
        .contentShape(Rectangle())
        .hoverHighlight(cornerRadius: Radius.row, active: playing)
        .scaleEffect(dragging ? 1.01 : 1)
        .shadow(color: .black.opacity(dragging ? 0.35 : 0), radius: dragging ? 10 : 0, y: dragging ? 5 : 0)
        .offset(y: dragOffsetY)
        .onHover { hovering = $0 }
        .appContextMenu(menuItems)
    }
}

// MARK: - Set (vinyl-box) grid

/// A set's page body: a grid of whole-album covers you flip through, click to open, drag to
/// reorder, and right-click to play-from-here or remove.
private struct SetGrid: View {
    let playlist: Playlist
    var onAdd: (() -> Void)? = nil
    /// Page header scrolled with the grid, so the whole page scrolls together.
    var header: AnyView? = nil
    @EnvironmentObject var state: AppState
    @EnvironmentObject var player: PlayerEngine
    @Environment(\.palette) private var p

    @State private var width: CGFloat = 1084

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                if let header { header }
                LazyVGrid(columns: CoverGrid.columns(for: width).columns, alignment: .leading, spacing: CoverGrid.columns(for: width).spacing) {
                    ForEach(playlist.albumRefs) { ref in
                        cover(ref).id(ref.id)
                    }
                    if let onAdd {
                        Button(action: onAdd) {
                            RoundedRectangle(cornerRadius: Radius.row, style: .continuous)
                                .strokeBorder(p.edgeSoft, style: StrokeStyle(lineWidth: 2, dash: [6, 5]))
                                .aspectRatio(1, contentMode: .fit)
                                .overlay {
                                    Image(systemName: "plus").font(.uiLargeTitle.weight(.semibold))
                                        .foregroundStyle(p.muted)
                                }
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Add albums to set")
                    }
                }
                .padding(.top, Space.s2)
                .padding(.bottom, Space.s6 + state.playerBarHeight)
            }
            .runsUnderPlayer()
            .scrollIndicators(.never)
            .pageBleed()
            .measureWidth { width = $0 }
            .onAppear { state.repairSet(playlist.id) }
            // Follow playback: scroll the now-playing record into view.
            .onChange(of: currentAlbumID) { _, id in
                guard let id, playlist.albumRefs.contains(where: { $0.id == id }) else { return }
                withAnimation(.easeInOut(duration: 0.35)) { proxy.scrollTo(id, anchor: .center) }
            }
        }
    }

    /// The album currently sounding, from single-album play or set/playlist play.
    private var currentAlbumID: UUID? { state.nowPlayingAlbumID ?? player.current?.albumID }

    /// Resolve a set's stored record to the live library album (by id, else title+artist).
    private func liveAlbum(_ ref: SetAlbum) -> Album? {
        state.albums.first { $0.id == ref.id }
            ?? state.albums.first {
                $0.title.localizedCaseInsensitiveCompare(ref.title) == .orderedSame
                    && $0.artist.localizedCaseInsensitiveCompare(ref.artist) == .orderedSame
            }
    }

    private func openAlbum(_ ref: SetAlbum) {
        if let a = liveAlbum(ref) { state.openedAlbumID = a.id }
    }

    private func playAlbum(_ ref: SetAlbum) {
        guard let album = liveAlbum(ref) else { return }
        player.shuffle = false
        state.play(album, on: player)
    }

    private func cover(_ ref: SetAlbum) -> some View {
        SetCover(ref: ref, nowPlaying: currentAlbumID == ref.id)
            .contentShape(Rectangle())
            .onTapGesture { openAlbum(ref) }
            .modifier(LinkCursor())
            .draggable(ref.id.uuidString)
            .dropDestination(for: String.self) { items, _ in reorder(items, before: ref) }
            .appContextMenu { menu(ref) }
    }

    /// `.move(to:)` inserts *before* the destination offset.
    private func reorder(_ items: [String], before ref: SetAlbum) -> Bool {
        guard playlist.id != AppState.likedAlbumsID,
              let src = items.first,
              let from = playlist.albumRefs.firstIndex(where: { $0.id.uuidString == src }),
              let toIdx = playlist.albumRefs.firstIndex(where: { $0.id == ref.id }),
              from != toIdx else { return false }
        state.moveInSet(playlist.id, from: IndexSet(integer: from), to: from < toIdx ? toIdx + 1 : toIdx)
        return true
    }

    private func menu(_ ref: SetAlbum) -> [AppMenuItem] {
        [AppMenuItem(title: "Play Album", systemImage: "play.fill") { playAlbum(ref) },
         AppMenuItem(title: "Play From Here", systemImage: "play.square.stack") { player.shuffle = false; state.playSet(playlist, on: player, startAtAlbum: ref.id) },
         playlist.id == AppState.likedAlbumsID
            ? AppMenuItem(title: "Remove From Liked Albums", systemImage: "heart.slash", role: .destructive) { state.toggleFavourite(ref.id) }
            : AppMenuItem(title: "Remove From Set", systemImage: "trash", role: .destructive) { state.removeFromSet(playlist.id, albumID: ref.id) }]
    }
}

/// One album in a set: a square cover that fills its grid cell, with title/artist below. The
/// currently-playing record gets an accent ring + a live equalizer badge.
private struct SetCover: View {
    let ref: SetAlbum
    var nowPlaying: Bool = false
    @Environment(\.palette) private var p

    var body: some View {
        VStack(alignment: .leading, spacing: Space.s3) {
            let gradient = LinearGradient(colors: [Color(white: ref.g0), Color(white: ref.g1)],
                                          startPoint: .topLeading, endPoint: .bottomTrailing)
            RoundedRectangle(cornerRadius: Radius.sm, style: .continuous)
                .fill(gradient)
                .aspectRatio(1, contentMode: .fit)
                .overlay {
                    if let data = ref.artworkData, let img = ArtworkCache.image(data: data) {
                        Image(nsImage: img).resizable().scaledToFill()
                    } else if let url = ref.artworkURL {
                        CachedRemoteImage(url: url) { Color.clear }
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: Radius.sm, style: .continuous))
                .overlay {
                    if nowPlaying {
                        RoundedRectangle(cornerRadius: Radius.sm, style: .continuous)
                            .strokeBorder(p.accent, lineWidth: 3)
                    }
                }
                .overlay(alignment: .bottomLeading) {
                    if nowPlaying {
                        NowPlayingBars(color: .white)
                            .padding(6)
                            .background(Circle().fill(.black.opacity(0.55)))
                            .padding(6)
                    }
                }
                .tileShadow(lifted: nowPlaying)
            VStack(alignment: .leading, spacing: 2) {
                Text(ref.title).font(.uiBody.weight(.semibold)).foregroundStyle(p.text).lineLimit(1)
                Text(ref.artist).font(.uiCallout).foregroundStyle(p.muted).lineLimit(1)
            }
        }
        .animation(.easeInOut(duration: 0.25), value: nowPlaying)
    }
}

/// Pick albums from the library to add to a Set — click toggles membership (checkmark = in the set).
private struct AddAlbumsToSetSheet: View {
    let setID: UUID
    @EnvironmentObject var state: AppState
    @Environment(\.palette) private var p
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""

    private var inSet: Set<UUID> {
        Set(state.playlists.first { $0.id == setID }?.albumRefs.map(\.id) ?? [])
    }
    private var albums: [Album] {
        let all = state.albums
        guard !query.isEmpty else { return all }
        return all.filter { $0.title.localizedCaseInsensitiveContains(query)
            || $0.artist.localizedCaseInsensitiveContains(query) }
    }
    private let cols = [GridItem(.adaptive(minimum: 120, maximum: 160), spacing: Space.s4)]

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: Space.s3) {
                Text("Add to set").font(.system(size: 16, weight: .bold)).foregroundStyle(p.text)
                TextField("Albums & artists", text: $query)
                    .textFieldStyle(.roundedBorder)
                    .frame(maxWidth: 260)
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            }
            .padding(Space.s5)
            Divider().overlay(p.edgeSoft)
            ScrollView {
                LazyVGrid(columns: cols, alignment: .leading, spacing: Space.s4) {
                    ForEach(albums) { album in
                        let added = inSet.contains(album.id)
                        Button {
                            if added { state.removeFromSet(setID, albumID: album.id) }
                            else { state.addAlbum(album, toSet: setID) }
                        } label: {
                            VStack(alignment: .leading, spacing: 6) {
                                AlbumArt(album: album, corner: Radius.row)
                                    .aspectRatio(1, contentMode: .fit)
                                    .overlay {
                                        if added {
                                            RoundedRectangle(cornerRadius: Radius.row, style: .continuous)
                                                .strokeBorder(p.accent, lineWidth: 3)
                                        }
                                    }
                                    .overlay(alignment: .topTrailing) {
                                        Image(systemName: added ? "checkmark.circle.fill" : "plus.circle.fill")
                                            .font(.uiTitle).symbolRenderingMode(.palette)
                                            .foregroundStyle(.white, added ? p.accent : Color.black.opacity(0.5))
                                            .padding(6)
                                    }
                                    .opacity(added ? 0.7 : 1)
                                Text(album.title).font(.uiCallout.weight(.semibold)).help(album.title)
                                    .foregroundStyle(p.text).lineLimit(1)
                                Text(album.artist).font(.uiSubheadline).help(album.artist)
                                    .foregroundStyle(p.muted).lineLimit(1)
                            }
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(Space.s5)
            }
            .scrollIndicators(.never)
        }
        .frame(minWidth: 640, idealWidth: 760, minHeight: 520, idealHeight: 640)
        .background(p.page)
    }
}

// MARK: - Cover mosaic

/// A stacked 1–4 cover mosaic that stands in for a playlist's artwork.
struct PlaylistMosaic: View {
    let tracks: [PlaylistTrack]
    let side: CGFloat
    var custom: Data? = nil
    /// When set (smart playlist / liked songs), the empty state uses this SF Symbol and a
    /// matching badge is stamped in the corner once there are covers.
    var symbol: String? = nil
    @Environment(\.palette) private var p

    var body: some View {
        let covers = Array(tracks.prefix(4))
        RoundedRectangle(cornerRadius: Radius.thumb, style: .continuous)
            .fill(p.glassFill)
            .frame(width: side, height: side)
            .overlay {
                if let custom, let img = ArtworkCache.image(data: custom) {
                    Image(nsImage: img).resizable().scaledToFill().frame(width: side, height: side)
                } else if covers.isEmpty {
                    Image(systemName: symbol ?? "music.note")
                        .font(.system(size: side * 0.3)).foregroundStyle(p.muted2)
                } else if covers.count < 4 {
                    cover(covers[0])
                } else {
                    let cols = [GridItem(.fixed(side / 2), spacing: 0), GridItem(.fixed(side / 2), spacing: 0)]
                    LazyVGrid(columns: cols, spacing: 0) {
                        ForEach(covers) { t in cover(t).frame(width: side / 2, height: side / 2) }
                    }
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: Radius.thumb, style: .continuous))
    }

    @ViewBuilder
    private func cover(_ t: PlaylistTrack) -> some View {
        let gradient = LinearGradient(colors: [Color(white: t.g0), Color(white: t.g1)],
                                      startPoint: .topLeading, endPoint: .bottomTrailing)
        Rectangle().fill(gradient)
            .overlay {
                if let data = t.artworkData, let img = ArtworkCache.image(for: t.id, data: data) {
                    Image(nsImage: img).resizable().scaledToFill()
                } else if let url = t.artworkURL {
                    CachedRemoteImage(url: url) { Color.clear }
                }
            }
            .clipped()
    }
}

/// A Set's card in Playlists (the iPhone's, ported): its records as the Library crate's spines
/// (`SleeveSpine`, in the crate's proportion: as thick, against the card's width, as a crate spine
/// is against its sleeve), lying one above the other from the bottom of the card like a pile of
/// records. Every spine runs the card's full width. When they don't all fit, the top line says how
/// many more. Room left above the pile carries the set's name in big condensed type, on a soft tint
/// of the top record's spine colour; less than that is shared out between the spines, so the card
/// never ends in a blank strip. An empty set shows its name, how to fill it, and one dashed spine.
struct SetSpineCard: View {
    let name: String
    /// The records that can show (at most `lines` of them), first record at the bottom.
    let albums: [Album]
    /// All the records in the set.
    let count: Int
    var liked = false
    /// The sky behind the name (Edit Cover › Background, shared with the iPhone via CabinCore).
    var backdrop: SetBackdrop = .standard
    let side: CGFloat
    let spine: CGFloat
    @Environment(\.palette) private var p
    /// The pile's spine colours, for the Auto backdrop.
    @State private var tones: [SetBackdrop.RGB] = []

    private static let gap: CGFloat = 0.5
    /// The shortest strip that still carries the set's name; less is shared out between the spines.
    private static let nameMinimum: CGFloat = 10
    /// Height of the "+N more" line, set in type you can read.
    private static let moreHeight: CGFloat = 13

    /// The spines' back corners, in the crate's proportion (its 3 pt on an ~11 pt spine).
    private var corner: CGFloat { spine * 0.25 }
    private var spineShape: UnevenRoundedRectangle {
        UnevenRoundedRectangle(topLeadingRadius: corner, topTrailingRadius: corner, style: .continuous)
    }

    /// How many spines fit in a card.
    static func lines(side: CGFloat, spine: CGFloat) -> Int {
        max(1, Int((side + gap) / (spine + gap)))
    }

    var body: some View {
        let fit = Self.lines(side: side, spine: spine)
        let overflow = count > fit
        let more = max(spine, Self.moreHeight)
        let shown = overflow ? max(0, Int((side - more) / (spine + Self.gap))) : min(count, fit)
        let pile = Array(albums.prefix(shown))
        let rows = max(1, pile.count + (overflow ? 1 : 0))
        let used = CGFloat(pile.count) * (spine + Self.gap) + (overflow ? more + Self.gap : 0)
                 + (count == 0 ? spine + Self.gap : 0)
        let room = side - used
        let named = room >= Self.nameMinimum
        // Too little room for the name: spread it between the spines so the pile reaches the top.
        let gap = Self.gap + (named ? 0 : max(0, room) / CGFloat(rows))
        ZStack(alignment: .bottom) {
            // The sky, down to the top of the pile (the horizon): the records are its ground.
            SetBackdropView(backdrop: backdrop, horizon: max(0, room) / side, tones: tones)
            if named {
                label(room: room)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            }
            VStack(spacing: gap) {
                if overflow { moreLine(count - pile.count) }
                ForEach(pile.reversed()) { album in
                    SleeveSpine(album: album, corner: corner)
                        .frame(width: side, height: spine)
                }
                if count == 0 {
                    spineShape
                        .strokeBorder(.white.opacity(0.45), style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
                        .frame(width: side, height: spine)
                }
            }
        }
        .frame(width: side, height: side)
        .clipShape(RoundedRectangle(cornerRadius: Radius.sm, style: .continuous))
        // The sky and the spines don't hit-test, so the card's whole square is its hit area
        // (otherwise only the name's text opens the set).
        .contentShape(RoundedRectangle(cornerRadius: Radius.sm, style: .continuous))
        .task(id: backdrop == .auto ? pile.map(\.id) : []) {
            guard backdrop == .auto else { return }
            tones = await SetBackdrop.tones(of: pile)
        }
    }

    @ViewBuilder private func label(room: CGFloat) -> some View {
        if room < side * 0.32 {
            // A big set's last strip of room: the name alone, on one line, centred in it.
            Text(name.uppercased())
                .font(.system(size: min(side * 0.16, room * 0.62), weight: .heavy).width(.condensed))
                .foregroundStyle(.white.opacity(0.94))
                .shadow(color: .black.opacity(0.22), radius: 6, y: 1)
                .lineLimit(1).minimumScaleFactor(0.6)
                .padding(.horizontal, side * 0.08)
                .frame(maxWidth: .infinity, alignment: .leading)
                .frame(height: room)
        } else {
            VStack(alignment: .leading, spacing: side * 0.02) {
                Text(name.uppercased())
                    .font(.system(size: min(side * 0.16, room * 0.3), weight: .heavy).width(.condensed))
                    .foregroundStyle(.white.opacity(0.94))
                    .shadow(color: .black.opacity(0.22), radius: 6, y: 1)
                    .lineLimit(2).minimumScaleFactor(0.6)
                    .lineSpacing(-2)
                Text(count == 0 ? (liked ? "Heart an album to add it" : "+ Add albums")
                                : (count == 1 ? "1 album" : "\(count) albums"))
                    .font(.system(size: side * 0.065))
                    .foregroundStyle(.white.opacity(0.75))
                    .lineLimit(1)
            }
            .padding(side * 0.08)
            .frame(maxHeight: room, alignment: .topLeading)
            .clipped()
        }
    }

    /// The top line when the set is bigger than the card: how many records aren't showing.
    private func moreLine(_ n: Int) -> some View {
        Text("+\(n) more")
            .font(.system(size: 8, weight: .bold).width(.condensed))
            .foregroundStyle(.white.opacity(0.75))
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 6)
            .frame(width: side, height: max(spine, Self.moreHeight))
            .background(spineShape.fill(.white.opacity(0.1)))
    }
}
