import SwiftUI
import CabinCore

// MARK: - Detail pages

/// A full-page detail shown over the library: an album, an artist, an album you don't own, or a
/// credit profile.
enum DetailPage: Equatable, Sendable {
    case album(UUID)
    case artist(String)
    case external(ExternalAlbum)
    case credit(String)
    /// A recap someone sent you, by its link fragment (see ReceivedRecap).
    case receivedRecap(String)

    enum Kind: Sendable { case album, artist, external, credit, receivedRecap }
    var kind: Kind {
        switch self {
        case .album: .album
        case .artist: .artist
        case .external: .external
        case .credit: .credit
        case .receivedRecap: .receivedRecap
        }
    }
}

/// An unowned album (wishlist / a friend's pick) plus the line explaining why it's here.
/// Equal by album id — `Album` itself isn't Equatable.
struct ExternalAlbum: Equatable, @unchecked Sendable {
    let album: Album
    let note: String
    static func == (a: Self, b: Self) -> Bool { a.album.id == b.album.id && a.note == b.note }
}

/// What covered the library when a page was opened from it — Now Playing (with its open panel),
/// Art mode, First Listen, search, Up Next, the friends drawer or the map. Those close so the page shows;
/// Back puts them back, so you land where you clicked, not on the main feed.
struct DetailOrigin: Equatable, Sendable {
    var nowPlaying = false
    var artMode = false
    var firstListen: UUID? = nil
    var search: String? = nil      // search was open, with this query
    var queue = false
    var friends = false
    var friend: Friend? = nil
    var map = false
    var isEmpty: Bool { self == DetailOrigin() }
}

/// The pages stacked over the library, bottom → top. Only the top one is visible and
/// interactive; the ones beneath stay alive (scroll position, loaded data) for Back.
///
/// One ordered stack replaces four independent "is X open" switches, whose hand-maintained
/// layering let a page open *behind* another (e.g. an album under a credit profile).
struct DetailStack: Equatable, Sendable {
    struct Entry: Equatable, Identifiable, Sendable {
        let id: UUID
        var page: DetailPage
        /// Where Back returns once this page closes (nil: just the page beneath).
        var origin: DetailOrigin? = nil
    }

    private(set) var entries: [Entry] = []

    var top: DetailPage? { entries.last?.page }
    var isEmpty: Bool { entries.isEmpty }
    var depth: Int { entries.count }

    /// Show `page` on top. Re-opening the page that's already on top does nothing; opening an
    /// album while an album is on top *replaces* it (stepping between albums doesn't build up a
    /// pile of pages to Back through).
    /// `id` puts back a page that was on its way out (see AlbumFlight) as the same page.
    /// `origin` is what the page covered (see DetailOrigin); a replaced album keeps the old one.
    mutating func push(_ page: DetailPage, id: UUID? = nil, origin: DetailOrigin? = nil) {
        guard page != top else { return }
        let origin = origin.flatMap { $0.isEmpty ? nil : $0 }
        if case .album = page, case .album = top {
            entries[entries.count - 1] = Entry(id: UUID(), page: page, origin: origin ?? entries.last?.origin)
        } else {
            entries.append(Entry(id: id ?? UUID(), page: page, origin: origin))
        }
    }

    /// Back: close the page on top.
    mutating func pop() { if !entries.isEmpty { entries.removeLast() } }

    /// Where Back from the top page returns to, beyond the page beneath.
    var topOrigin: DetailOrigin? { entries.last?.origin }

    /// Close the top-most page of a kind (wherever it sits).
    mutating func removeLast(_ kind: DetailPage.Kind) {
        if let i = entries.lastIndex(where: { $0.page.kind == kind }) { entries.remove(at: i) }
    }

    /// Close every page matching `predicate` (e.g. albums that were just deleted).
    mutating func removeAll(where predicate: (DetailPage) -> Bool) {
        entries.removeAll { predicate($0.page) }
    }

    mutating func clear() { entries.removeAll() }

    /// The top-most page of each kind (nil if none is open).
    var lastAlbum: UUID? {
        for e in entries.reversed() { if case .album(let id) = e.page { return id } }
        return nil
    }
    var lastArtist: String? {
        for e in entries.reversed() { if case .artist(let n) = e.page { return n } }
        return nil
    }
    var lastExternal: ExternalAlbum? {
        for e in entries.reversed() { if case .external(let x) = e.page { return x } }
        return nil
    }
    var lastCredit: String? {
        for e in entries.reversed() { if case .credit(let k) = e.page { return k } }
        return nil
    }
}

// MARK: - Is this page on top?

private struct IsTopDetailKey: EnvironmentKey { static let defaultValue = true }
extension EnvironmentValues {
    /// False for a detail page that's covered by another one in the stack — it stays alive but
    /// must not put toolbar items or keyboard shortcuts in play.
    var isTopDetail: Bool {
        get { self[IsTopDetailKey.self] }
        set { self[IsTopDetailKey.self] = newValue }
    }
}

// MARK: - AppState navigation (views onto `detail`, plus the open… entry points)

extension AppState {
    var openedAlbumID: UUID? {
        get { detail.lastAlbum }
        set { if let id = newValue { detail.push(.album(id), id: reopeningEntry(id)) } else { detail.removeLast(.album) } }
    }
    /// The artist whose (zero-scrape) page is open, by display name. `nil` when closed.
    var openedArtist: String? {
        get { detail.lastArtist }
        set { if let n = newValue { detail.push(.artist(n)) } else { detail.removeLast(.artist) } }
    }

    var openedAlbum: Album? { openedAlbumID.flatMap { album(id: $0) } }

    var openedExternalAlbum: Album? {
        get { detail.lastExternal?.album }
        set {
            if let a = newValue { detail.push(.external(ExternalAlbum(album: a, note: openedExternalNote))) }
            else { detail.removeLast(.external) }
        }
    }
    /// The pill under the title on that page, e.g. "In your wishlist" or "In Alice's library".
    var openedExternalNote: String { detail.lastExternal?.note ?? "In your wishlist" }

    /// Open the read-only detail page for an unowned album (wishlist / friend's pick), on top of
    /// whatever page you're on (Back returns to it).
    func openExternalAlbum(_ album: Album, note: String = "In your wishlist") {
        let origin = currentOrigin()
        searchOpen = false
        friendsOpen = false
        openedFriend = nil
        detail.push(.external(ExternalAlbum(album: album, note: note)), origin: origin)
    }

    /// Open the artist page for a display name, on top of the page you're on (Back returns to it).
    func openArtist(_ name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let origin = currentOrigin()
        friendsOpen = false
        openedFriend = nil
        detail.push(.artist(trimmed), origin: origin)
    }

    /// The credit profile on top (a person's credits across the library), by normalised name.
    var openedCreditPerson: String? {
        get { detail.lastCredit }
        set { if let k = newValue { detail.push(.credit(k)) } else { detail.removeLast(.credit) } }
    }
    /// Open a credit profile from anywhere a credited name shows — closes the full-screen player
    /// layers and any credits sheet so the page is visible.
    func openCreditProfile(_ key: String, player: PlayerEngine) {
        let origin = currentOrigin(player: player)
        if player.expanded { player.expanded = false }
        if player.artMode { player.artMode = false }
        firstListenAlbum = nil
        if showNewAlbumReveal { showNewAlbumReveal = false; unboxAlbums = [] }
        queueOpen = false; searchOpen = false; paletteOpen = false
        detail.push(.credit(key), origin: origin)
    }

    /// Open an owned album's page from over the library (Now Playing, Up Next, search, friends),
    /// closing what covers it; Back brings that back.
    func openAlbum(_ id: UUID, player: PlayerEngine? = nil) {
        let origin = currentOrigin(player: player)
        if let player {
            if player.expanded { player.expanded = false }
            if player.artMode { player.artMode = false }
        }
        firstListenAlbum = nil
        queueOpen = false
        friendsOpen = false
        openedFriend = nil
        detail.push(.album(id), id: reopeningEntry(id), origin: origin)
    }

    /// What's over the library right now (nil: nothing). `player` adds Now Playing / Art mode.
    func currentOrigin(player: PlayerEngine? = nil) -> DetailOrigin? {
        var o = DetailOrigin()
        if let player { o.nowPlaying = player.expanded; o.artMode = player.artMode }
        o.firstListen = firstListenAlbum?.id
        if searchOpen { o.search = searchQuery }
        o.queue = queueOpen
        o.friends = friendsOpen
        o.friend = friendsOpen ? openedFriend : nil
        o.map = mapOpen
        return o.isEmpty ? nil : o
    }

    /// Back: close the top page and put back whatever it was opened from.
    func goBack(player: PlayerEngine) {
        guard let origin = detail.topOrigin else { detail.pop(); return }
        // Put the layers back first, so the page closes underneath them.
        if let q = origin.search { searchOpen = true; searchQuery = q }
        if origin.queue { queueOpen = true }
        if origin.friends { friendsOpen = true; openedFriend = origin.friend }
        if let id = origin.firstListen, let a = album(id: id) { firstListenAlbum = a }
        if origin.nowPlaying { NowPlayingMemory.restorePending = true; player.expanded = true }
        if origin.artMode { player.artMode = true }
        if origin.map { mapOpen = true }
        detail.pop()
    }

    /// A full-page detail is up: an album, artist, unowned album or credit profile.
    var anyDetailOpen: Bool { !detail.isEmpty }
}

// MARK: - Now Playing, as you left it

/// Now Playing's side panels and scroll offsets, kept across the page you opened from it (a
/// credited name → their profile) so Back reopens it exactly as it was. The screen is rebuilt
/// when it comes back, so its own @State can't carry this.
@MainActor enum NowPlayingMemory {
    /// Set by Back just before Now Playing reopens; the screen applies `panels` / `offsets`.
    static var restorePending = false
    static var panels: Panels? = nil
    static var offsets: [String: CGFloat] = [:]

    struct Panels {
        var open: String?          // the small player's side panel
        var landscape: String      // the two-column layout's right-hand tab
        var editorial: String      // the editorial layout's lower section
        var notesTab: String
        var showNotes: Bool
        var showLyrics: Bool
    }
}

/// Remembers a Now Playing scroll view's offset under `key` and puts it back when Back reopens
/// Now Playing (macOS 15+; earlier systems open at the top).
struct RememberedNowPlayingScroll: ViewModifier {
    let key: String
    func body(content: Content) -> some View {
        if #available(macOS 15.0, *) { Remembering(key: key, content: content) } else { content }
    }

    @available(macOS 15.0, *)
    private struct Remembering<C: View>: View {
        let key: String
        let content: C
        @State private var position = ScrollPosition(edge: .top)
        var body: some View {
            content
                .scrollPosition($position)
                .onScrollGeometryChange(for: CGFloat.self, of: { $0.contentOffset.y }) { _, y in
                    NowPlayingMemory.offsets[key] = y
                }
                .onAppear {
                    guard NowPlayingMemory.restorePending, let y = NowPlayingMemory.offsets[key], y > 0 else { return }
                    // After the panel's content has laid out, or the offset clamps to nothing.
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { position.scrollTo(y: y) }
                }
        }
    }
}
