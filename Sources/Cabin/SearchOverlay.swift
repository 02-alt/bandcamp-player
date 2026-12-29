import SwiftUI
import CabinCore

/// Full-panel search — emulator-style: centered pill, round close, count, monospace grid.
struct SearchOverlay: View {
    @EnvironmentObject var state: AppState
    @EnvironmentObject var player: PlayerEngine
    @Environment(\.palette) private var p
    private var query: String { state.searchQuery }

    // Reflow the results to the window width instead of a fixed 5 columns.
    @State private var gridWidth: CGFloat = 1084
    private var grid: (columns: [GridItem], spacing: CGFloat) { CoverGrid.columns(for: gridWidth) }

    /// Computed off the render path: re-filtering the whole library twice per body, on every
    /// keystroke, made typing lag on big libraries. Debounced slightly while typing.
    @State private var computed: [Album]?
    /// The covers fly in with the page, so its first frame needs its results.
    private var results: [Album] { computed ?? Self.filter(state, query) }
    /// People from the credits (those with a profile) whose name matches.
    @State private var people: [CreditPerson] = []

    private static func matchPeople(_ query: String) -> [CreditPerson] {
        let q = query.trimmingCharacters(in: .whitespaces)
        guard q.count >= 2 else { return [] }
        let index = CreditIndex.shared
        return index.people.values
            .filter { $0.hasProfile && $0.name.localizedStandardContains(q) }
            .sorted { $0.guestSongCount != $1.guestSongCount ? $0.guestSongCount > $1.guestSongCount : $0.name < $1.name }
            .prefix(8).map { $0 }
    }

    private static func filter(_ state: AppState, _ query: String) -> [Album] {
        let q = query.trimmingCharacters(in: .whitespaces)
        // In the Library's own order, so the covers around you stay around you.
        let albums = state.sortedForDisplay(state.albums)
        let base = q.isEmpty ? albums : albums.filter {
            $0.title.localizedStandardContains(q) || $0.artist.localizedStandardContains(q)
        }
        // Collapse duplicates (same album can arrive twice from a Bandcamp re-sync).
        var seen = Set<String>()
        return base.filter { seen.insert($0.dedupeKey).inserted }
    }

    /// Credited people matching the query — a monogram + name chip each, opening their credit
    /// profile.
    private var peopleRow: some View {
        VStack(alignment: .leading, spacing: Space.s3) {
            SectionTitle("People in Your Credits")
            WrapLayout(spacing: Space.s3, lineSpacing: Space.s3) {
                ForEach(people) { person in
                    Button { state.openCreditProfile(person.key, player: player) } label: {
                        HStack(spacing: Space.s2) {
                            Text(person.name.split(separator: " ").prefix(2).compactMap { $0.first.map(String.init) }.joined().uppercased())
                                .font(.uiCaption.weight(.bold)).foregroundStyle(p.text)
                                .frame(width: 26, height: 26)
                                .background(Circle().fill(p.glassFill))
                                .overlay(Circle().strokeBorder(p.edgeSoft, lineWidth: 1))
                                .accessibilityHidden(true)
                            VStack(alignment: .leading, spacing: 0) {
                                Text(person.name).font(.uiCallout.weight(.semibold)).foregroundStyle(p.text)
                                    .lineLimit(1)
                                let count = CreditNames.count(person.guestSongCount, "song")
                                Text(person.guestRoles.first.map { "\($0) · \(count)" } ?? count)
                                    .font(.uiSubheadline).foregroundStyle(p.muted2).lineLimit(1)
                            }
                        }
                        .padding(.vertical, Space.s1).padding(.leading, Space.s1).padding(.trailing, Space.s3)
                        .contentShape(Capsule())
                        .hoverHighlight()
                    }
                    .buttonStyle(.soft(press: Press.small, brighten: 0))
                    .help("Open \(person.name)'s credits")
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.bottom, Space.s5)
    }

    /// Open an album's detail page and dismiss the search overlay.
    private func open(_ album: Album) {
        let origin = state.currentOrigin()   // Back reopens search, with this query
        state.endSearchFlight()
        state.detail.push(.album(album.id), id: state.reopeningEntry(album.id), origin: origin)
        // (While its cover flies out, the flight fades this page; else it just fades.)
        if state.albumFlight != nil { state.searchOpen = false }
        else { withAnimation(.easeInOut(duration: 0.2)) { state.searchOpen = false } }
    }

    var body: some View {
        content
            .task(id: query) {
                if !results.isEmpty, !query.isEmpty { try? await Task.sleep(for: .milliseconds(120)) }
                // (Closing clears the query: the page leaves with the results it had.)
                guard !Task.isCancelled, state.searchOpen else { return }
                if !query.isEmpty { state.endSearchFlight() }
                computed = Self.filter(state, query)
                people = Self.matchPeople(query)
            }
            .onChange(of: state.albums.count) { _, _ in computed = Self.filter(state, query) }
            // Reopened while it was still closing: the query was cleared, so show everything again.
            .onChange(of: state.searchOpen) { _, open in if open { computed = Self.filter(state, query) } }
            // The credits index builds in the background — refresh the people once it lands.
            .onReceive(CreditIndex.shared.$people.dropFirst()) { _ in people = Self.matchPeople(query) }
    }

    private static let top = "cabin.searchTop"
    /// The page's own titles fade with a flight, like the crate's and the grid's.
    private var chrome: ZoomLayer { ZoomLayer(layout: .search, flight: state.zoomFlight, driver: state.zoom) }

    private var content: some View {
        ZStack(alignment: .top) {
            // Transparent so RootView's ambient shows through (no black block). MainPanel hides the
            // content below while search is open.
            Color.clear.ignoresSafeArea()

            VStack(spacing: 0) {
                // (The search field lives in the window's title bar — see RootView.)
                // Results: matching people first, then the album count heading the album grid.
                ScrollViewReader { proxy in
                ScrollView {
                    if !people.isEmpty { peopleRow.padding(.top, Space.s5).modifier(chrome).id(Self.top) }
                    SectionTitle(results.count == 1 ? "1 Album" : "\(results.count) Albums")
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.vertical, Space.s5)
                        .modifier(chrome)
                        .id(people.isEmpty ? Self.top : "cabin.searchAlbums")
                    LazyVGrid(columns: grid.columns, alignment: .leading, spacing: grid.spacing) {
                        ForEach(results) { album in
                            Button { open(album) } label: {
                                VStack(alignment: .leading, spacing: Space.s3) {
                                    AlbumArt(album: album, corner: LibraryZoom.gridRadius)
                                        .aspectRatio(1, contentMode: .fit)
                                        .gridCoverFrame(album.id, enabled: true, in: .search)
                                        .tileShadow()
                                        .liftsOff(album.id, state.flights)
                                    AlbumCaption(album: album)
                                }
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.soft(hover: 1.0, press: Press.medium, brighten: 0))
                            .appContextMenu { albumMenuItems(for: album, state: state, player: player) }
                        }
                    }
                    .modifier(ZoomGridSpace(source: .search))
                    // While covers fly in or out the overlay draws them, titles and all; the real
                    // ones come up beneath it as it lands.
                    .opacity(state.searchFlying ? 0 : 1)
                    .animation(state.searchFlying ? nil : .easeOut(duration: 0.15), value: state.searchFlying)
                    BottomRoom(height: Space.s7 + state.playerBarHeight)
                }
                .runsUnderPlayer()
                .scrollIndicators(.never)
                .pageBleed()
                .dissolveTop()   // under the toolbar, like Playlists and Wishlist
                .measureWidth { gridWidth = $0 }
                .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(CrateCoverSource.space)) } action: {
                    GridCoverSource.search.viewport = $0
                }
                .onAppear { GridCoverSource.search.scroll = { proxy.scrollTo($0, anchor: .center) } }
                // A new query starts from its first result, not from wherever the last one was.
                .onChange(of: query) { _, _ in if state.searchOpen { proxy.scrollTo(Self.top, anchor: .top) } }
                }
            }
            // Runs to the player bar, like the Library's grid, so the covers scroll up behind it.
            .padding(.horizontal, Space.page).padding(.top, Space.s5)

        }
        // (No clip here: a clip lays out inside the safe area, so it ended the results at the
        // floating player's top, over a bare strip that looked like the old docked bar.)
        // Escape closes search even when the title-bar field doesn't have focus.
        .background(
            Button("") { state.closeSearch() }
                .keyboardShortcut(.escape, modifiers: []).hidden()
        )
    }
}
