import SwiftUI
import CabinCore

#if canImport(AppKit)
import AppKit
#endif
import AVFoundation
import CloudKit
import UniformTypeIdentifiers
import WebKit
#if canImport(ZIPFoundation)
import ZIPFoundation
#endif
#if os(iOS)
import TipKit
#endif

/// Landscape disabled for now: the app is portrait-locked (Info-iOS.plist) until the landscape
/// layouts are redone. The landscape code stays in place behind this flag — flip it (and restore
/// the landscape orientations in Info-iOS.plist) to bring it back.
enum LandscapeLayouts {
    static let enabled = false
}

#if os(macOS)
/// Forces the SPM executable to behave like a normal foreground app (window + Dock icon).
final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
        // The Dock/Finder icon comes from AppIcon.icns via Info.plist's CFBundleIconFile.
        // Don't touch Bundle.module here: in a hand-packaged .app the SPM resource bundle
        // isn't reliably resolvable, and its accessor fatal-errors on launch if it isn't.
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        // While the mini player is up we hide the main window on purpose — don't quit.
        !MainActor.assumeIsolated { MiniPlayerController.shared.isOpen }
    }
}

@main
struct YoinApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @StateObject private var state = AppState()
    @StateObject private var player = PlayerEngine()
    @StateObject private var updater = UpdaterModel()

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(state)
                .environmentObject(player)
                .environmentObject(player.clock)
                .environmentObject(player.fx)
                .environmentObject(updater)
                .preferredColorScheme(state.scheme)
                .frame(minWidth: 720, idealWidth: 1180, minHeight: 540, idealHeight: 760)
                .onAppear {
                    // Expose the live engine/state to AppleScript (see Scripting.swift),
                    // so external players like NotchGlass can read now-playing state.
                    ScriptingBridge.shared.player = player
                    ScriptingBridge.shared.state = state
                    // Wire up the floating mini-player panel.
                    MiniPlayerController.shared.configure(player: player, state: state)
                    // Wire the system Now Playing panel + media keys (F7–F9 / Control Center).
                    NowPlayingCenter.shared.configure(player: player, state: state)
                    // Log every finished track to listening history for the recap.
                    player.trackFinished = { [weak state] track, elapsed, duration in
                        state?.recordPlay(track, elapsed: elapsed, duration: duration)
                        // A preview played (nearly) to the end used up its one free full listen.
                        if track.isPreview, duration > 0, elapsed >= duration * 0.9 { state?.markSampled(track) }
                    }
                    // Preview cap: uncapped first listen, then 30s + a buy wall on later plays.
                    player.previewCap = { [weak state] track in state?.previewCap(for: track) }
                    player.previewCapReached = { [weak state] track in state?.showPreviewWall(for: track) }
                    // Feed the now-playing album's genre to the EQ "Auto" preset.
                    player.currentGenre = { [weak state] in state?.nowPlayingAlbum?.genre }
                    // Show the "What's New" card once on the first launch after an update.
                    if WhatsNew.shouldAutoShow() { state.showWhatsNew = true }
                }
        }
        .windowStyle(.hiddenTitleBar)
        .windowResizability(.contentMinSize)
        .commands {
            // Standard "Check for Updates…" item in the app menu, next to About.
            CommandGroup(after: .appInfo) {
                Button("Check for Updates…") { updater.checkForUpdates() }
                    .disabled(!updater.canCheckForUpdates)
            }
            CommandGroup(after: .toolbar) {
                Button("Mini Player") { MiniPlayerController.shared.toggle() }
                    .keyboardShortcut("m", modifiers: [.command, .option])
            }
        }
    }
}
#endif

#if os(iOS)
@main
struct YoinApp: App {
    @UIApplicationDelegateAdaptor(CloudPushDelegate.self) private var cloudDelegate
    @StateObject private var state = AppState()
    @StateObject private var player = PlayerEngine()

    init() {
        // Route audio through the playback category so it keeps playing in the
        // background and drives the lock screen / Control Center transport.
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.playback, mode: .default)
        try? session.setActive(true)
        Self.configureTips()
    }

    /// TipKit, for the one-time hints. QA: CABIN_TIPS=reset forgets every tip shown; =show shows
    /// them all regardless of their rules (screenshots).
    @MainActor private static func configureTips() {
        let hook = ProcessInfo.processInfo.environment["CABIN_TIPS"]
        if hook == "reset" || hook == "show" { try? Tips.resetDatastore() }
        if hook == "show" { Tips.showAllTipsForTesting() }
        try? Tips.configure([.displayFrequency(.immediate)])
        OnYourMacCard.migrate()
    }

    var body: some Scene {
        WindowGroup {
            RootView_iOS()
                .environmentObject(state)
                .environmentObject(player)
                .environmentObject(player.clock)
                .environmentObject(player.fx)
                .preferredColorScheme(state.scheme)
                // A .cabinalbum sent from the Mac (AirDrop, Files, Share sheet).
                .onOpenURL { url in
                    // The downloads Live Activity → Settings ▸ Downloads.
                    if url.scheme == "cabin", url.host == "downloads" { state.downloadsOpen = true; return }
                    state.openIncomingAlbum(url)
                }
                .onAppear {
                    // System Now Playing panel + remote controls (lock screen / Control Center).
                    NowPlayingCenter.shared.configure(player: player, state: state)
                    // A finished download moves a playing stream of that album onto its files.
                    state.onAlbumDownloaded = { [weak player] id, files in player?.adoptLocalFiles(albumID: id, files: files) }
                    state.onDownloadRemoved = { [weak player] id, streams in player?.releaseLocalFiles(albumID: id, streams: streams) }
                    // Log every finished track to listening history for the recap.
                    player.trackFinished = { [weak state] track, elapsed, duration in
                        state?.recordPlay(track, elapsed: elapsed, duration: duration)
                        // A preview played (nearly) to the end used up its one free full listen.
                        if track.isPreview, duration > 0, elapsed >= duration * 0.9 { state?.markSampled(track) }
                    }
                    // Preview cap: uncapped first listen, then 30s + a buy wall on later plays.
                    player.previewCap = { [weak state] track in state?.previewCap(for: track) }
                    player.previewCapReached = { [weak state] track in state?.showPreviewWall(for: track) }
                    // Feed the now-playing album's genre to the EQ "Auto" preset.
                    player.currentGenre = { [weak state] in state?.nowPlayingAlbum?.genre }
                    if player.vinylCrackle { player.applyCrackle() }
                    // Pick up where you left off: last queue, paused at the saved moment.
                    state.restoreResumePoint(on: player)
                    if WhatsNew.shouldAutoShow() { state.showWhatsNew = true }
                    // Show last month's listening receipt once, at the start of a new month.
                    else if let m = MonthlyReceipt.shouldAutoShow() { state.receiptMonth = m }
                    // Pull imported songs the Mac uploaded to iCloud (+ register for push).
                    state.cloudSyncStartup()
                    // Share stats + profile with your Macs (and keep pulling theirs).
                    Task {
                        try? await Task.sleep(for: .seconds(4))
                        while !Task.isCancelled {
                            state.syncStats()
                            try? await Task.sleep(for: .seconds(600))
                        }
                    }
                    // Test affordance: `SIMCTL_CHILD_YOIN_SCREEN=settings simctl launch …`
                    // jumps straight to a screen so simulator screenshots can verify it.
                    if let s = ProcessInfo.processInfo.environment["YOIN_SCREEN"],
                       let screen = AppState.Screen(debugName: s) {
                        state.screen = screen
                    }
                    if ProcessInfo.processInfo.environment["YOIN_LOGIN"] != nil {
                        state.showLogin = true
                    }
                }
        }
    }
}
#endif

/// App-wide UI state.
@MainActor
final class AppState: ObservableObject {
    enum Screen: Hashable {
        case crate, grid, artists, playlists, recap, settings
        /// Map a lowercase name (used by the YOIN_SCREEN test hook) to a screen.
        init?(debugName: String) {
            switch debugName.lowercased() {
            case "crate": self = .crate
            case "grid": self = .grid
            case "artists": self = .artists
            case "playlists": self = .playlists
            case "recap": self = .recap
            case "settings": self = .settings
            default: return nil
            }
        }
    }
    enum Filter: Hashable { case all, new, favourites, downloaded, bandcamp, imported }
    /// Library ordering (the Mac's). `.artist` also groups the grid into per-artist sections —
    /// it replaces the old standalone Artists view.
    enum Sort: String, CaseIterable, Hashable {
        case added, artist, title, year
        var label: String {
            switch self {
            case .added:  return "Added"
            case .artist: return "Artist"
            case .title:  return "Title"
            case .year:   return "Year"
            }
        }
        var icon: String {
            switch self {
            case .added:  return "clock"
            case .artist: return "person"
            case .title:  return "textformat"
            case .year:   return "calendar"
            }
        }
    }

    @Published var screen: Screen = .crate
    @Published var filter: Filter = .all { didSet { front = 0; rebuildVisible() } }
    @Published var sort: Sort = Sort(rawValue: UserDefaults.standard.string(forKey: "cabin.sort") ?? "") ?? .added {
        didSet { UserDefaults.standard.set(sort.rawValue, forKey: "cabin.sort"); front = 0; rebuildVisible() }
    }
    /// Which cover carousel the crate shows. Persisted. QA hook: CABIN_CRATE=ring|stack.
    @Published var crateStyle: CrateStyle =
        CrateStyle(rawValue: ProcessInfo.processInfo.environment["CABIN_CRATE"]
                   ?? UserDefaults.standard.string(forKey: "cabin.crateStyle") ?? "") ?? .ring {
        didSet { UserDefaults.standard.set(crateStyle.rawValue, forKey: "cabin.crateStyle") }
    }
    #if os(iOS)
    /// Library covers turning into album pages (and back). See AlbumMorph.swift.
    let albumMorph = AlbumMorph()
    #endif
    /// Open an album from a library cover (crate front, grid cell): the cover becomes the page,
    /// over the screen it's on. Without a cover to morph from (or with Reduce Motion), the plain push.
    func openAlbumFromCover(_ id: UUID, from scope: AlbumMorph.Scope = .library) {
        #if os(iOS)
        if albumMorph.open(id, from: scope, state: self) { return }
        #endif
        openedAlbumID = id
    }
    @Published var nowPlayingAlbumID: UUID? {
        didSet {
            // Playback moved to a different album → the First Listen session is over.
            if let s = firstListenSession, s.id != nowPlayingAlbumID { endFirstListen() }
            if nowPlayingAlbumID != oldValue { refreshCoverWash() }
        }
    }
    /// The colours the shared background takes from the now-playing cover (dark mode's glow, white
    /// mode's wall, a skin's palette). Nil when nothing is playing or the cover hasn't loaded.
    @Published var coverWash: CoverWash?

    /// Re-read the now-playing cover's colours, off the main thread, and cross-fade to them. A result
    /// for an album that's no longer playing (skipped on meanwhile) is dropped.
    private func refreshCoverWash() {
        let forID = nowPlayingAlbumID
        guard let album = nowPlayingAlbum else {
            withAnimation(.easeInOut(duration: 0.6)) { coverWash = nil }
            return
        }
        Task { [weak self] in
            let wash = await CoverWash.load(album)
            guard let self, self.nowPlayingAlbumID == forID else { return }   // skipped on meanwhile
            withAnimation(.easeInOut(duration: 0.6)) { self.coverWash = wash }
        }
    }
    /// The open album page. Not one of AppState's published values: it lives in `albumRoute`, so
    /// opening a page re-renders only what shows it (the destinations, a few observers) instead
    /// of every view on AppState. That whole-app pass cost ~45 ms on an iPhone 15, mid-flight.
    var openedAlbumID: UUID? {
        get { albumRoute.id }
        set {
            #if os(iOS)
            if albumMorph.page == nil, albumRoute.overlay { albumRoute.overlay = false }
            #endif
            albumRoute.id = newValue
            #if os(iOS)
            albumMorph.routeChanged(to: newValue)
            #endif
        }
    }
    let albumRoute = AlbumRoute()
    /// When set, the artist page opens for this artist name (from the Now Playing artist tap, the
    /// Artists grid, etc.). Presented as a full-screen cover in RootView_iOS.
    @Published var openedArtist: String?
    /// A Bandcamp album URL for the opened artist, when the entry point knows one (an external
    /// album page, a preview track). Lets the artist page fetch their discography + band bio even
    /// when nothing by them is owned/playing. Nil for owned-artist entry points (Artists grid).
    @Published var openedArtistSourceURL: String?
    /// When set, the collection map opens pre-flown to this location string (from an album's origin row).
    @Published var mapFocusLocation: String? = nil
    /// Set true to request the collection map open (from anywhere: the album origin row, stat card).
    @Published var showCollectionMap = false
    @Published var searchOpen = false
    @Published var front = 0

    // MARK: - Preview mode (music you don't own)
    /// Persisted keys of preview tracks that already had their one free full listen. Keyed by
    /// normalized Bandcamp album URL + track index, so it survives re-resolves and relaunches.
    @Published private(set) var sampledPreviews: Set<String> = AppState.loadSampledPreviews()
    /// When set, the "Buy to hear the rest" wall is shown (a preview hit its cap).
    @Published var previewWall: PreviewWall?
    /// Seconds of a capped preview the listener hears before the buy wall.
    static let previewCapSeconds: Double = 30

    struct PreviewWall: Identifiable {
        let id = UUID()
        let title: String
        let artist: String
        let url: URL?
    }

    // Liked songs (individual tracks, distinct from whole-album favourites)
    /// Sentinel id for the virtual "Liked Songs" playlist shown in the Playlists tab.
    static let likedSongsID = UUID(uuidString: "00000000-0000-0000-0000-000000000001")!
    @Published var likedTracks: [PlaylistTrack] = LikedSongsStore.load()

    /// The liked songs presented as a (virtual, non-persisted) playlist so the Playlists
    /// screen can render/play them with the existing UI.
    var likedSongsPlaylist: Playlist {
        var pl = Playlist(name: "Liked Songs", tracks: likedTracks)
        pl.id = Self.likedSongsID
        return pl
    }

    /// Sentinel id for the virtual "Liked Albums" set — every album you've hearted, as a set.
    static let likedAlbumsID = UUID(uuidString: "00000000-0000-0000-0000-000000000002")!

    /// Your favourite (hearted) albums presented as a virtual, non-persisted Set so the Sets row
    /// and set detail can show/play them with the existing UI. Newest-added first.
    var likedAlbumsSet: Playlist {
        var pl = Playlist(name: "Liked Albums", kind: .set)
        pl.id = Self.likedAlbumsID
        pl.albumRefs = albums.filter(\.isFavourite)
            .sorted { ($0.dateAdded ?? .distantPast) > ($1.dateAdded ?? .distantPast) }
            .map { SetAlbum(id: $0.id, title: $0.title, artist: $0.artist,
                            artworkURL: $0.artworkURL, artworkData: $0.artworkData, g0: $0.g0, g1: $0.g1) }
        return pl
    }

    func isLiked(_ track: Track) -> Bool {
        guard let id = track.albumID, let idx = track.trackIndex else { return false }
        return likedTracks.contains { $0.albumID == id && $0.trackIndex == idx }
    }

    /// Like / unlike the given song, persisting immediately.
    func toggleLikedSong(_ track: Track) {
        guard let id = track.albumID, let idx = track.trackIndex else {
            showNotice("Can't favourite this song."); return
        }
        if let existing = likedTracks.firstIndex(where: { $0.albumID == id && $0.trackIndex == idx }) {
            likedTracks.remove(at: existing)
            showNotice("Removed from Liked Songs")
        } else if let entry = likedEntry(for: track) {
            likedTracks.insert(entry, at: 0)   // newest first
            Haptics.like()
            showNotice("Added to Liked Songs")
        }
        LikedSongsStore.save(likedTracks)
    }

    func unlikeSongs(at offsets: IndexSet) {
        likedTracks.remove(atOffsets: offsets)
        LikedSongsStore.save(likedTracks)
    }

    /// Build a Liked-Songs entry for a single (usually now-playing) track.
    private func likedEntry(for track: Track) -> PlaylistTrack? {
        guard let albumID = track.albumID, let index = track.trackIndex else { return nil }
        let album = self.album(id: albumID)
        return PlaylistTrack(albumID: albumID,
                             albumTitle: album?.title ?? track.title,
                             artist: track.artist,
                             title: track.title,
                             trackIndex: index,
                             artworkURL: track.artworkURL ?? album?.artworkURL,
                             artworkData: track.artworkData ?? album?.artworkData,
                             g0: track.g0, g1: track.g1)
    }

    // Smart playlists (auto-generated from a rule)
    @Published var rebuildingSmart: Set<UUID> = []
    private var smartRebuildPending: Set<UUID> = []
    private var lastSmartRebuild: Date = .distantPast

    /// Create (or re-select) an auto-generated playlist for a rule, open it, and build it.
    func createSmartPlaylist(_ rule: SmartRule) {
        if let existing = playlists.first(where: { $0.smart == rule }) {
            selectedPlaylistID = existing.id
            Task { await rebuildSmartPlaylist(existing.id) }
            return
        }
        let pl = createPlaylist(named: rule.defaultName)
        if let i = playlists.firstIndex(where: { $0.id == pl.id }) {
            playlists[i].smart = rule
            persistPlaylists()
        }
        selectedPlaylistID = pl.id
        Task { await rebuildSmartPlaylist(pl.id) }
    }

    /// Recompute one smart playlist's tracks from current history + library.
    func rebuildSmartPlaylist(_ id: UUID) async {
        guard playlists.first(where: { $0.id == id })?.smart != nil else { return }
        if rebuildingSmart.contains(id) { smartRebuildPending.insert(id); return }
        rebuildingSmart.insert(id)
        defer { rebuildingSmart.remove(id) }
        repeat {
            smartRebuildPending.remove(id)
            guard let rule = playlists.first(where: { $0.id == id })?.smart else { return }
            let snapshot = albums
            let history = HistoryStore.load()
            let tracks = await SmartPlaylistBuilder.build(rule, albums: snapshot, history: history) { album in
                await self.resolveTracks(for: album)
            }
            guard let i = playlists.firstIndex(where: { $0.id == id }) else { return }
            playlists[i].tracks = tracks
            persistPlaylists()
        } while smartRebuildPending.contains(id)
    }

    /// Refresh every smart playlist (called on launch, after a Bandcamp sync, and on demand).
    func rebuildSmartPlaylists() async {
        lastSmartRebuild = Date()
        for id in playlists.filter({ $0.isSmart }).map(\.id) {
            await rebuildSmartPlaylist(id)
        }
    }

    /// Throttled variant for the Playlists tab `.task` (which re-fires on every visit).
    func rebuildSmartPlaylistsIfStale(minInterval: TimeInterval = 90) async {
        guard playlists.contains(where: { $0.isSmart }),
              Date().timeIntervalSince(lastSmartRebuild) >= minInterval else { return }
        await rebuildSmartPlaylists()
    }

    // Playlists
    /// "Rarely played" was retired in favour of the Rediscovery / Never played radio stations.
    @Published var playlists: [Playlist] = PlaylistStore.load().filter { $0.smart != .rarelyPlayed }
    /// Which playlist the Playlists screen is showing in its detail pane.
    @Published var selectedPlaylistID: UUID?
    /// A freshly-created playlist whose name should open in inline-rename mode.
    @Published var renamingPlaylistID: UUID?
    /// Whether the "Up Next" queue panel is open.
    @Published var queueOpen = false
    /// Light ("white") mode is switched off until its redesign: the app always runs dark, and
    /// the Appearance setting is hidden. The light palette is all still there — flip this to bring
    /// it back (Settings' Appearance rows and `toggleScheme` follow it).
    static let lightModeEnabled = false
    @Published var scheme: ColorScheme = .dark {
        // Whatever asks for light (a QA hook, a stale caller) gets dark while it's off.
        didSet { if !Self.lightModeEnabled, scheme != .dark { scheme = .dark } }
    }
    // Start empty; the saved library loads in init() and Bandcamp sync fills it.
    // (Album.sample is demo data only — seeding it left fake "Imported" albums behind.)
    @Published var albums: [Album] = [] { didSet { rebuildAlbumIndexes() } }

    /// O(1) album lookup by id — replaces the `albums.first { $0.id == … }` scans that view bodies
    /// ran dozens of times per render (the album page alone did ~165 per pass).
    private(set) var albumIndex: [UUID: Album] = [:]
    func album(id: UUID?) -> Album? { id.flatMap { albumIndex[$0] } }
    /// Bandcamp page URL (normalised) → owned album, for friend/wishlist/map "owned?" checks.
    private(set) var bandcampURLIndex: [String: Album] = [:]
    /// Albums shown by the active filter. Cached: recomputed when `albums` or `filter` change,
    /// not on every read (the library wheel read it 15–20 times per body).
    private(set) var visibleAlbums: [Album] = []

    private func rebuildAlbumIndexes() {
        albumIndex = Dictionary(albums.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var bc: [String: Album] = [:]
        for a in albums { if let u = a.bandcampItemURL, !u.isEmpty { bc[Self.normalizeBCURL(u)] = bc[Self.normalizeBCURL(u)] ?? a } }
        bandcampURLIndex = bc
        rebuildVisible()
        CreditIndex.shared.scheduleRebuild(from: albums)   // credited people (debounced, off-main)
    }

    private func rebuildVisible() {
        sortedLibraryCache = nil
        let filtered: [Album]
        switch filter {
        case .all:        filtered = albums
        case .new:        filtered = albums.filter { isNewArrival($0) }
        case .favourites: filtered = albums.filter { $0.isFavourite }
        case .downloaded: filtered = albums.filter { $0.isDownloaded }
        case .bandcamp:   filtered = albums.filter { $0.source == .bandcamp }
        case .imported:   filtered = albums.filter { $0.source == .local }
        }
        visibleAlbums = sortedForDisplay(filtered)
    }

    /// The whole library in the display sort, for the Search grid: sorted once per change of the
    /// albums or the sort (`rebuildVisible` clears it), not on every redraw.
    private var sortedLibraryCache: [Album]?
    var sortedLibrary: [Album] {
        if let cached = sortedLibraryCache { return cached }
        let sorted = sortedForDisplay(albums)
        sortedLibraryCache = sorted
        return sorted
    }

    func sortedForDisplay(_ list: [Album]) -> [Album] {
        switch sort {
        case .added:
            // By date, not insertion order: a Bandcamp sync re-inserts every Bandcamp album at the
            // front, which used to push all imports to the end.
            return Album.sortedByDateAdded(list)
        case .artist:
            return list.sorted {
                let byArtist = $0.artist.localizedCaseInsensitiveCompare($1.artist)
                if byArtist != .orderedSame { return byArtist == .orderedAscending }
                if $0.year != $1.year { return $0.year < $1.year }   // oldest first within an artist
                return $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending
            }
        case .title:
            return list.sorted { $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending }
        case .year:
            // Newest release first; within a year, newest added first, so imports interleave with
            // Bandcamp purchases instead of always trailing them (the stored order puts imports last).
            return Album.sortedByDateAdded(list).enumerated().sorted {
                $0.element.year != $1.element.year ? $0.element.year > $1.element.year : $0.offset < $1.offset
            }.map(\.element)
        }
    }

    /// Which floating mini-player look to use. Persisted.
    @Published var miniPlayerStyle: MiniPlayerStyle =
        MiniPlayerStyle(rawValue: UserDefaults.standard.string(forKey: "yoin.miniStyle") ?? "") ?? .cover {
        didSet {
            UserDefaults.standard.set(miniPlayerStyle.rawValue, forKey: "yoin.miniStyle")
            #if os(macOS)
            MiniPlayerController.shared.restyle()
            #endif
        }
    }


    /// Apple-Music-style ambient player background: layered, slowly orbiting copies of the
    /// cover, heavily blurred + oversaturated. When off (or under Reduce Motion) the Now
    /// Playing screen falls back to a single static blurred cover. Persisted. Default on.
    @Published var ambientPlayerBG: Bool =
        UserDefaults.standard.object(forKey: "yoin.ambientPlayerBG") as? Bool ?? true {
        didSet { UserDefaults.standard.set(ambientPlayerBG, forKey: "yoin.ambientPlayerBG") }
    }

    /// The user's display identity (name + avatar) for recaps and shares.
    @Published var profile: Profile = ProfileStore.load()
    func saveProfile() {
        profile.updatedAt = Date()
        ProfileStore.save(profile)
        let p = profile
        Task.detached { await StatsSync.shared.pushProfile(p) }
    }

    /// Pull the Macs' plays + profile, push ours (launch, every 10 min, a little after new plays).
    func syncStats() {
        let local = profile
        Task {
            let r = await StatsSync.shared.sync(localProfile: local)
            if let p = r.profile {
                var merged = p
                merged.about = profile.about   // "about" is iOS-only, not synced
                profile = merged; ProfileStore.save(merged)
            }
            if r.history { objectWillChange.send(); await refreshRadioSuggestions() }
        }
    }
    private var statsSyncPending = false
    /// Debounced push after a play is logged.
    func scheduleStatsSync() {
        guard !statsSyncPending else { return }
        statsSyncPending = true
        Task { try? await Task.sleep(for: .seconds(90)); statsSyncPending = false; syncStats() }
    }

    /// Transient, user-facing error/status message (auto-clears). Rendered as a banner in RootView.
    @Published var notice: String?

    // MARK: Cloud sync (imported songs received from the Mac)
    /// Imported albums available in iCloud (metadata only — no audio until downloaded).
    @Published var cloudCatalog: [CloudSync.CatalogItem] = []
    /// Ids currently being downloaded from iCloud (drives per-row progress).
    @Published var cloudDownloading: Set<UUID> = []
    /// Whether the "Songs from your Mac" picker sheet is open (iOS).
    @Published var cloudSyncOpen = false
    /// Guard so overlapping catalog refreshes don't stack.
    var cloudCatalogLoading = false
    /// Result of the last iCloud check, shown in "Songs from your Mac" when the list is empty.
    @Published var cloudStatus: String? = nil
    func showNotice(_ message: String) {
        notice = message
        let token = message
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 4_000_000_000)
            if self.notice == token { self.notice = nil }
        }
    }

    // Bandcamp connection
    enum SyncState: Equatable { case idle, syncing, done(Int), failed(String) }
    @Published var showLogin = false
    @Published var showWhatsNew = false
    /// The month whose listening receipt is being shown (nil = hidden).
    @Published var receiptMonth: ReceiptMonth?
    /// Set to open the Recap screen on one month (from the monthly receipt); consumed by RecapView.
    @Published var recapFocusMonth: ReceiptMonth?
    /// The Recap screen is on screen (iOS) — it hosts Now Playing itself while it's up.
    @Published var recapOpen = false
    @Published var identity: String? = Keychain.get(account: "identity")
    @Published var sync: SyncState = .idle
    var isConnected: Bool { identity != nil }

    // Downloads
    enum DownloadState: Equatable { case downloading, done, failed(String) }
    @Published var downloads: [UUID: DownloadState] = [:]
    /// Bytes received / expected for a running album download (URLSession task progress).
    struct DownloadProgress: Equatable { var received: Int64; var total: Int64 }
    /// Live byte progress lives in its own small observable (see `DownloadProgressStore`): it ticks
    /// many times a second, and on AppState every tick re-rendered every view observing the app.
    let downloadProgressStore = DownloadProgressStore()
    var downloadProgress: [UUID: DownloadProgress] { downloadProgressStore.progress }
    /// An album's download size from Bandcamp's download page (`size_mb`). Absent = unknown.
    @Published var downloadSizes: [UUID: Int64] = [:]
    private var progressPublishes = 0
    /// Called when an album finishes downloading, so the player can move a playing stream onto
    /// the new local files (wired to `PlayerEngine.adoptLocalFiles`).
    var onAlbumDownloaded: ((UUID, [URL]) -> Void)?

    // Multi-select (for bulk delete from the grid)
    @Published var selecting = false
    @Published var selection: Set<UUID> = []

    /// Set to an album id to auto-open its "Edit details" sheet (e.g. after combining).
    @Published var editRequestID: UUID?

    // Custom right-click menu currently on screen (see ContextMenu.swift).
    @Published var activeMenu: AppMenuState?
    /// Anchor of the most recent menu — reused to re-anchor a follow-up menu (e.g. the
    /// "Add to playlist…" submenu) after the first one is dismissed on selection.
    var lastMenuLocation: CGPoint = .zero
    func showMenu(_ items: [AppMenuItem], at point: CGPoint) {
        guard !items.isEmpty else { return }
        lastMenuLocation = point
        withAnimation(.spring(response: 0.28, dampingFraction: 0.8)) { activeMenu = AppMenuState(location: point, items: items) }
    }
    func dismissMenu() {
        withAnimation(.easeOut(duration: 0.12)) { activeMenu = nil }
    }

    /// The "Add to playlist/set" chooser (a bottom sheet on iOS; also used by Now Playing on
    /// macOS). Cross-platform because NowPlayingView references it on both platforms.
    struct AddToChooser: Identifiable {
        let id = UUID()
        let album: Album
        let kind: PlaylistKind
    }
    #if os(iOS)
    @Published var addToChooser: AddToChooser?
    #endif

    /// Bandcamp album URLs the user removed — filtered out on re-sync so they stay gone.
    private static let hiddenKey = "yoin.hiddenBandcamp"
    static var hiddenBandcamp: Set<String> {
        get { Set(UserDefaults.standard.stringArray(forKey: hiddenKey) ?? []) }
        set { UserDefaults.standard.set(Array(newValue), forKey: hiddenKey) }
    }

    /// Where downloaded music lives.
    nonisolated static let libraryFolder: URL = {
        #if os(macOS)
        let base = FileManager.default.urls(for: .musicDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser
        #else
        // iOS: the app-sandboxed Documents dir. Made Files.app/iCloud-visible via
        // LSSupportsOpeningDocumentsInPlace + UIFileSharingEnabled in the iOS Info.plist.
        let base = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        #endif
        return base.appendingPathComponent("Vinyl", isDirectory: true)
    }()

    init() {
        Self.dropRetiredSettings()
        // Restore the saved library (imported files + downloaded Bandcamp albums).
        let saved = Library.load()
        if !saved.isEmpty { albums = saved }
        rebuildAlbumIndexes()   // didSet doesn't fire inside init — seed the lookups now
        hydrateAlbumPages()   // so a cold-launch album open shows its tracklist + About instantly
        refreshCloudUploadedState()   // seed which imported albums are already on iCloud
        // If we already have a saved session, refresh the collection on launch.
        if identity != nil { Task { await syncBandcamp() } }
        #if os(iOS)
        attachBackgroundDownloads()
        // A CloudKit silent push (relayed by CloudPushDelegate) → refresh what's available.
        NotificationCenter.default.addObserver(forName: .cloudSyncShouldPull, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.refreshCloudCatalog(announce: true) }
        }
        #endif
    }

    /// Settings whose screens are gone (Disc/Panels Now Playing style, its corner button, the
    /// Wall/Vinyl crate styles). Clearing them means everyone gets the one remaining look.
    private static func dropRetiredSettings() {
        for key in ["yoin.nowPlayingStyle", "yoin.npCornerAction", "yoin.crateStyle"] {
            UserDefaults.standard.removeObject(forKey: key)
        }
    }

    // MARK: - Persisted album pages (instant album-page opens across launches)

    /// Disk mirror of resolved pages, keyed by Bandcamp item URL (stable across album-id churn).
    private var pageDisk: [String: AlbumPageStore.Entry] = [:]
    /// Albums whose cached tracks came from disk — their stream URLs may have expired, so they're
    /// shown for display but re-resolved before playback.
    private var stalePageIDs: Set<UUID> = []

    /// Load persisted pages and seed the in-memory caches for the albums we currently own.
    private func hydrateAlbumPages() {
        pageDisk = AlbumPageStore.load()
        guard !pageDisk.isEmpty else { return }
        var filled = albums, didFill = false
        for (i, album) in albums.enumerated() where album.source == .bandcamp {
            guard let url = album.bandcampItemURL, let entry = pageDisk[url] else { continue }
            trackCache[album.id] = entry.tracks.map { var t = $0; t.albumID = album.id; return t }
            extrasCache[album.id] = entry.extras
            stalePageIDs.insert(album.id)   // display-only until re-resolved (tokens expire)
            // Pages saved before credits/years were kept: fill those gaps from the saved page.
            if filled[i].bcCredits == nil, let c = entry.extras.credits { filled[i].bcCredits = c; didFill = true }
            if filled[i].year.isEmpty, let y = entry.extras.year { filled[i].year = y; didFill = true }
        }
        if didFill { albums = filled; persist() }
    }

    /// Keep what an album page tells us that the library uses: the artist's own credits (credit
    /// profiles) and the release year (their Over the Years timeline). Fills gaps only — never
    /// overwrites a year or credits the user edited.
    func absorbPageFacts(_ albumID: UUID, _ extras: BandcampClient.Extras) {
        guard let i = albums.firstIndex(where: { $0.id == albumID }) else { return }
        var a = albums[i]
        var changed = false
        if a.bcCredits == nil {
            a.bcCredits = extras.credits ?? ""   // "" = looked, none (stops the backfill re-asking)
            changed = true
        }
        if a.year.isEmpty, let y = extras.year { a.year = y; changed = true }
        if changed { albums[i] = a; persist() }
    }

    /// Persist a freshly-resolved page so the next launch opens it instantly.
    private func persistAlbumPage(_ album: Album, tracks: [Track], extras: BandcampClient.Extras) {
        guard let url = album.bandcampItemURL else { return }
        pageDisk[url] = AlbumPageStore.Entry(tracks: tracks, extras: extras, savedAt: Date())
        AlbumPageStore.save(pageDisk)
    }

    /// Write the current library to disk.
    func persist() { Library.save(albums) }

    // MARK: - Cloud sync (imported songs → iCloud → iPhone)

    /// Whether the Mac "Send to iPhone" picker sheet is open.
    @Published var cloudSendOpen = false
    /// Imported albums that have been sent to iCloud (drives the picker's per-album state).
    @Published var cloudUploadedIDs: Set<UUID> = []
    /// Imported albums currently uploading (drives per-row progress in the picker).
    @Published var cloudUploadingIDs: Set<UUID> = []

    /// Seed `cloudUploadedIDs` from what's already on record. Call once at launch.
    func refreshCloudUploadedState() {
        cloudUploadedIDs = Set(albums.filter { CloudUploader.isUploaded($0.id) }.map { $0.id })
    }

    /// Imported (local) albums eligible to send, newest first.
    var sendableAlbums: [Album] { albums.filter { CloudSync.isSyncable($0) } }

    /// Send one imported album to iCloud (user-chosen). Shows progress + a notice.
    func cloudSend(_ album: Album) {
        guard CloudUploader.isEnabled, !cloudUploadingIDs.contains(album.id) else { return }
        cloudUploadingIDs.insert(album.id)
        Task { @MainActor in
            await CloudUploader.shared.upload(album)
            self.cloudUploadingIDs.remove(album.id)
            if CloudUploader.isUploaded(album.id) {
                self.cloudUploadedIDs.insert(album.id)
                self.showNotice("Sent “\(album.title)” to iPhone")
            } else {
                self.showNotice("Couldn't send “\(album.title)”.")
            }
        }
    }

    /// Remove one album from iCloud (un-send).
    func cloudUnsend(_ id: UUID) {
        Task { @MainActor in
            await CloudUploader.shared.delete(id: id)
            self.cloudUploadedIDs.remove(id)
        }
    }

    /// Send every imported album not yet on iCloud.
    func cloudSendAll() { for a in sendableAlbums where !cloudUploadedIDs.contains(a.id) { cloudSend(a) } }

    /// Upload every eligible imported album — used by the "Send all" affordance.
    func cloudBackfill() {
        let snapshot = albums
        Task.detached { await CloudUploader.shared.uploadAll(snapshot) }
    }

    /// Start cloud sync on the iOS app: register for push and load the catalog of what's
    /// available (metadata only — no songs are downloaded until the user picks them).
    func cloudSyncStartup() {
        guard CloudUploader.isEnabled else { return }
        Task { await CloudDownloader.shared.ensureSubscription() }
        refreshCloudCatalog(announce: false)
    }

    /// Load the list of imported albums available in iCloud (metadata only). When `announce`
    /// is true, shows a notice if new (not-yet-downloaded) songs are available.
    func refreshCloudCatalog(announce: Bool = true) {
        guard CloudUploader.isEnabled, !cloudCatalogLoading else { return }
        cloudCatalogLoading = true
        Task { @MainActor in
            defer { self.cloudCatalogLoading = false }
            do {
                let (items, found) = try await CloudDownloader.shared.fetchCatalog()
                self.cloudStatus = found == items.count ? nil
                    : "\(found - items.count) album\(found - items.count == 1 ? "" : "s") in iCloud couldn't be read — update Cabin on your Mac and iPhone."
                // iCloud is only a transfer buffer: purge anything already on this phone so it
                // stops using cloud space (covers a delete that didn't land after a download).
                for it in items where self.cloudAlreadyHave(it.id) {
                    await CloudDownloader.shared.delete(id: it.id)
                }
                let pending = items.filter { !self.cloudAlreadyHave($0.id) }
                self.cloudCatalog = pending
                if announce, !pending.isEmpty {
                    self.showNotice("\(pending.count) song\(pending.count == 1 ? "" : "s") available from your Mac")
                }
            } catch {
                NSLog("refreshCloudCatalog failed: \(error)")
                let code = (error as? CKError).map { " (CloudKit \($0.code.rawValue))" } ?? ""
                self.cloudStatus = "Couldn't reach iCloud: \(error.localizedDescription)\(code)"
                if announce { self.showNotice("Couldn't reach iCloud.") }
            }
        }
    }

    /// Whether an available cloud album has already been downloaded into the library.
    func cloudAlreadyHave(_ id: UUID) -> Bool { albums.contains { $0.id == id } }

    /// Download one chosen album from iCloud and add it to the library. Shows progress via
    /// `cloudDownloading` and a notice on completion.
    func downloadCloudAlbum(_ item: CloudSync.CatalogItem) {
        guard !cloudDownloading.contains(item.id), !cloudAlreadyHave(item.id) else { return }
        cloudDownloading.insert(item.id)
        let dir = Self.libraryFolder.appendingPathComponent("Cloud", isDirectory: true)
        Task { @MainActor in
            defer { self.cloudDownloading.remove(item.id) }
            do {
                var album = try await CloudDownloader.shared.download(id: item.id, writingFilesTo: dir)
                if album.dateAdded == nil { album.dateAdded = Date() }   // older Mac imports carry none
                if let idx = self.albums.firstIndex(where: { $0.id == album.id }) {
                    self.albums[idx] = album
                } else {
                    self.albums.insert(album, at: 0)
                }
                self.persist()
                // Received → free the iCloud copy and drop it from the available list.
                self.cloudCatalog.removeAll { $0.id == album.id }
                await CloudDownloader.shared.delete(id: album.id)
                self.showNotice("Added “\(album.title)”")
            } catch {
                NSLog("downloadCloudAlbum failed: \(error.localizedDescription)")
                self.showNotice("Couldn't download “\(item.title)”.")
            }
        }
    }

    /// Download every available album not already in the library.
    func downloadAllCloud() {
        for item in cloudCatalog where !cloudAlreadyHave(item.id) { downloadCloudAlbum(item) }
    }


    /// Log a finished track to listening history (feeds the year-end recap).
    /// Called by PlayerEngine whenever a track stops being active.
    func recordPlay(_ track: Track, elapsed: Double, duration: Double) {
        guard elapsed >= 5 else { return }   // ignore instant skips / accidental taps
        // Prefer the track's own album (correct even in playlist playback), else the album screen.
        let album = track.albumID.flatMap { id in self.album(id: id) } ?? nowPlayingAlbum
        let event = PlayEvent(
            albumID: album?.id,
            albumTitle: album?.title ?? track.title,
            // Album artist (stable) rather than the track's — featured tracks vary, which
            // would otherwise split one album across several recap groups.
            artist: album?.artist ?? track.artist,
            trackTitle: track.title,
            date: Date(),
            seconds: elapsed,
            duration: duration
        )
        HistoryStore.append(event)
        scheduleStatsSync()
    }

    func flip(_ delta: Int) {
        let n = visibleAlbums.count
        guard n > 0 else { return }
        withAnimation(.spring(response: 0.45, dampingFraction: 0.82)) {
            front = (front + delta + n) % n
        }
    }

    func count(for f: Filter) -> Int {
        switch f {
        case .all:        return albums.count
        case .new:        return albums.filter { isNewArrival($0) }.count
        case .favourites: return albums.filter { $0.isFavourite }.count
        case .downloaded: return albums.filter { $0.isDownloaded }.count
        case .bandcamp:   return albums.filter { $0.source == .bandcamp }.count
        case .imported:   return albums.filter { $0.source == .local }.count
        }
    }

    // MARK: - New arrivals + unbox reveal
    static let newArrivalWindow: TimeInterval = 30 * 24 * 3600
    /// Bought/added within the last 30 days.
    func isNewArrival(_ a: Album) -> Bool {
        guard a.isPlayable, let d = a.dateAdded else { return false }
        return Date().timeIntervalSince(d) <= Self.newArrivalWindow
    }

    @Published var showNewAlbumReveal = false
    /// The just-arrived albums to unbox (empty → show the whole recent set as a demo).
    @Published var unboxAlbums: [Album] = []
    /// Set to open (present) the focused "First Listen" screen for an album. Cleared when the
    /// ceremony is dismissed/minimised — the session itself lives in `firstListenSession`.
    @Published var firstListenAlbum: Album?
    /// The album whose First Listen session is in progress — stays set while minimised so the mini
    /// player can show first-listen mode; nil = no session. Tapping the mini player reopens it.
    @Published var firstListenSession: Album? {
        didSet { if firstListenSession == nil { firstListenDone = false } }
    }
    /// True once the session's album has played to the end — the mini player then invites the user
    /// to thank the artist on Bandcamp.
    @Published var firstListenDone = false

    /// Begin a First Listen: opens the ceremony and marks the session active.
    func startFirstListen(_ album: Album) {
        firstListenSession = album
        firstListenDone = false
        firstListenAlbum = album
    }
    /// Re-present the ceremony from a minimised session (mini-player tap).
    func reopenFirstListen() { if let a = firstListenSession { firstListenAlbum = a } }
    /// End the session entirely (Done, or playback moved to another album).
    func endFirstListen() {
        firstListenSession = nil
        firstListenAlbum = nil
    }

    private static let celebratedKey = "yoin.celebratedAlbums"
    private static let unboxInitKey = "yoin.unboxInitialized"
    private static var celebratedAlbums: Set<String> {
        get { Set(UserDefaults.standard.stringArray(forKey: celebratedKey) ?? []) }
        set { UserDefaults.standard.set(Array(newValue), forKey: celebratedKey) }
    }

    /// After a sync, fire the unbox reveal for genuinely-new purchases (not seen last sync).
    private func celebrateNewArrivals(in synced: [Album], previousURLs: Set<String>) {
        var celebrated = Self.celebratedAlbums
        // First run: seed every current new-arrival as already-seen so a backlog doesn't all unbox.
        if !UserDefaults.standard.bool(forKey: Self.unboxInitKey) {
            for a in synced where isNewArrival(a) { celebrated.insert(a.dedupeKey) }
            Self.celebratedAlbums = celebrated
            UserDefaults.standard.set(true, forKey: Self.unboxInitKey)
            return
        }
        let fresh = synced.filter { a in
            guard let url = a.bandcampItemURL, !previousURLs.contains(url) else { return false }
            return isNewArrival(a) && !celebrated.contains(a.dedupeKey)
        }
        guard !fresh.isEmpty else { return }
        fresh.forEach { celebrated.insert($0.dedupeKey) }
        Self.celebratedAlbums = celebrated
        unboxAlbums = fresh
        withAnimation(.easeInOut(duration: 0.35)) { showNewAlbumReveal = true }
    }

    var nowPlayingAlbum: Album? { album(id: nowPlayingAlbumID) }
    var openedAlbum: Album? { album(id: openedAlbumID) }

    // MARK: - Preview mode helpers
    /// Whether an album is in the user's own library (owned) vs an external/preview album.
    func ownsAlbum(_ album: Album) -> Bool { albumIndex[album.id] != nil }

    /// A stable key for a preview track, or nil if it isn't a keyable preview.
    func previewKey(_ t: Track) -> String? {
        guard t.isPreview, let src = t.previewSourceURL else { return nil }
        return Self.normalizeBCURL(src) + "|" + String(t.trackIndex ?? -1)
    }

    /// The playback cap (seconds) for a track: nil = uncapped. A preview track plays in full for
    /// its first listen, then is capped to `previewCapSeconds` on every later play.
    func previewCap(for t: Track) -> Double? {
        guard let key = previewKey(t) else { return nil }
        return sampledPreviews.contains(key) ? Self.previewCapSeconds : nil
    }

    /// Record that a preview track had its one free full listen.
    func markSampled(_ t: Track) {
        guard let key = previewKey(t), !sampledPreviews.contains(key) else { return }
        sampledPreviews.insert(key)
        Self.saveSampledPreviews(sampledPreviews)
    }

    /// Raise the buy wall for a preview track that hit its cap.
    func showPreviewWall(for t: Track) {
        previewWall = PreviewWall(title: t.title, artist: t.artist,
                                  url: t.previewSourceURL.flatMap { URL(string: $0) })
    }

    private static let sampledDefaultsKey = "yoin.sampledPreviews.v1"
    private static func loadSampledPreviews() -> Set<String> {
        Set(UserDefaults.standard.stringArray(forKey: sampledDefaultsKey) ?? [])
    }
    private static func saveSampledPreviews(_ s: Set<String>) {
        UserDefaults.standard.set(Array(s), forKey: sampledDefaultsKey)
    }

    func toggleFavourite(_ id: UUID) {
        guard let i = albums.firstIndex(where: { $0.id == id }) else { return }
        albums[i].isFavourite.toggle()
        if albums[i].isFavourite { Haptics.like() }   // every heart in the app, one feel
        persist()
    }

    // MARK: - Multi-select & delete

    func enterSelection(_ on: Bool) {
        withAnimation(.easeInOut(duration: 0.15)) {
            selecting = on
            if !on { selection.removeAll() }
        }
    }

    func toggleSelect(_ id: UUID) {
        if selection.contains(id) { selection.remove(id) } else { selection.insert(id) }
    }

    /// Select every album currently shown by the active filter.
    func selectAllVisible() { selection = Set(visibleAlbums.map { $0.id }) }

    /// Remove the selected albums from the library. Bandcamp albums are also remembered
    /// as hidden so a re-sync won't bring them back. Local audio files are left on disk.
    func deleteSelected() {
        deleteAlbums(selection)
        enterSelection(false)
    }

    func deleteAlbums(_ ids: Set<UUID>) {
        guard !ids.isEmpty else { return }
        #if os(iOS)
        // Their downloads go too (like Apple Music's Delete from Library): left behind, the files
        // filled the phone with no way to reach them. Also stops a download still running.
        removeDownloads(ids, notice: false)
        #endif
        let removed = albums.filter { ids.contains($0.id) }
        var hidden = Self.hiddenBandcamp
        for a in removed where a.source == .bandcamp {
            if let url = a.bandcampItemURL { hidden.insert(url) }
        }
        Self.hiddenBandcamp = hidden
        albums.removeAll { ids.contains($0.id) }
        if let opened = openedAlbumID, ids.contains(opened) { openedAlbumID = nil }
        persist()
    }

    /// Merge several single-file local imports into one multi-track album.
    /// Files stay on disk; the separate entries are replaced by a single album.
    func combineIntoAlbum(_ ids: Set<UUID>) {
        let members = albums.filter { ids.contains($0.id) && $0.isSingleLocalFile }
        guard members.count >= 2 else { return }
        // Track order follows the filenames (natural/numeric sort).
        let ordered = members.sorted {
            ($0.url?.lastPathComponent ?? $0.title).localizedStandardCompare($1.url?.lastPathComponent ?? $1.title) == .orderedAscending
        }
        let urls = ordered.compactMap { $0.url }
        let artists = Set(ordered.map { $0.artist })
        let artist = artists.count == 1 ? (artists.first ?? "Unknown Artist") : "Various Artists"

        // Name from a shared parent folder, unless it's a generic download location.
        let generic: Set<String> = ["Downloads", "Desktop", "Music", "Documents"]
        let parents = Set(ordered.compactMap { $0.url?.deletingLastPathComponent().lastPathComponent })
        let folder = parents.count == 1 ? parents.first : nil
        let title = (folder.map { generic.contains($0) ? nil : $0 } ?? nil) ?? "Untitled Album"

        var merged = Album(
            title: title,
            artist: artist,
            year: ordered.first(where: { !$0.year.isEmpty })?.year ?? "",
            format: "\(urls.count) tracks",
            lossless: ordered.allSatisfy { $0.lossless },
            g0: ordered.first?.g0 ?? 0.28, g1: ordered.first?.g1 ?? 0.08
        )
        merged.localTracks = urls
        merged.source = .local
        merged.artworkData = ordered.first(where: { $0.artworkData != nil })?.artworkData
        merged.artworkURL = ordered.first(where: { $0.artworkURL != nil })?.artworkURL
        merged.isFavourite = ordered.contains { $0.isFavourite }
        merged.dateAdded = ordered.compactMap(\.dateAdded).min() ?? Date()   // when it first came in

        // Replace the first member in place (keeps grid position); drop the rest.
        guard let firstID = ordered.first?.id, let idx = albums.firstIndex(where: { $0.id == firstID }) else { return }
        albums[idx] = merged
        let remove = Set(ordered.dropFirst().map { $0.id })
        albums.removeAll { remove.contains($0.id) }

        enterSelection(false)
        openedAlbumID = merged.id
        editRequestID = merged.id   // open Edit so the user can name it right away
        persist()
    }

    /// Un-hide previously removed Bandcamp albums and re-sync to bring them back.
    func restoreRemovedBandcamp() {
        Self.hiddenBandcamp = []
        Task { await syncBandcamp() }
    }

    /// Start playing an album (resolves its tracks), remembering which album it is.
    /// Play an album front to back — or, `shuffled`, in a random order starting on a random song.
    /// `startAt` begins on that track (a song picked from Library search).
    func play(_ album: Album, on player: PlayerEngine, shuffled: Bool = false, startAt: Int = 0) {
        nowPlayingAlbumID = album.id
        // Already fetching this album (a second tap while Bandcamp is slow): keep waiting.
        guard player.loadingAlbumID != album.id else { return }
        player.loadingAlbumID = album.id
        Task {
            let tracks = await resolveTracks(for: album)
            guard player.loadingAlbumID == album.id else { return }   // something else was played meanwhile
            player.loadingAlbumID = nil
            if shuffled {
                player.shuffle = false   // the order itself is shuffled; don't randomise twice
                player.play(tracks.shuffled())
            } else {
                player.play(tracks, startAt: min(max(0, startAt), max(0, tracks.count - 1)))
            }
        }
    }

    // MARK: - Resume (pick up where you left off)

    /// An album a saved queue can come back to: the library, or the wishlist (previews).
    private func resumableAlbum(_ id: UUID) -> Album? {
        album(id: id) ?? wishlist.first { $0.id == id }
    }

    /// On launch: put last session's queue back in the player, paused at the saved moment, so
    /// the mini player shows it and Play picks up there. Never plays on its own. Songs from
    /// albums that are gone are dropped; if nothing playable is left, the saved point is cleared.
    func restoreResumePoint(on player: PlayerEngine) {
        player.resumeContextAlbumID = { [weak self] in self?.nowPlayingAlbumID }
        player.refreshRestoredQueue = { [weak self] queue in await self?.refreshedLinks(queue) ?? queue }
        guard let point = ResumePoint.load() else { return }
        Task {
            // Saved pages / local files are instant; an album with nothing saved is fetched.
            var lists: [UUID: [Track]] = [:]
            var missing: [Album] = []
            for id in Set(point.queue.map(\.albumID)) {
                guard let a = resumableAlbum(id) else { continue }
                if let t = cachedTracks(for: a), !t.isEmpty { lists[id] = t } else { missing.append(a) }
            }
            for a in missing { let t = await resolveTracks(for: a); if !t.isEmpty { lists[a.id] = t } }
            // The user started something meanwhile: theirs wins.
            guard player.queue.isEmpty, player.loadingAlbumID == nil else { return }
            guard let r = point.restore(tracks: { lists[$0] }, title: { $0.title }) else {
                ResumePoint.clear(); return
            }
            if let ctx = point.contextAlbumID, resumableAlbum(ctx) != nil { nowPlayingAlbumID = ctx }
            else if nowPlayingAlbumID == nil { nowPlayingAlbumID = r.queue[r.index].albumID }
            player.restore(r.queue, at: r.index, time: r.time, stale: true)
        }
    }

    /// Fresh stream links for a restored queue: albums whose page came from disk are re-resolved
    /// (in parallel); everything else is returned as is. Same tracks, same ids.
    private func refreshedLinks(_ queue: [Track]) async -> [Track] {
        let stale = Set(queue.compactMap(\.albumID)).compactMap(resumableAlbum).filter(isStalePage)
        guard !stale.isEmpty else { return queue }
        var fresh: [UUID: [Track]] = [:]
        await withTaskGroup(of: (UUID, [Track]).self) { group in
            for a in stale { group.addTask { (a.id, await self.resolveTracks(for: a)) } }
            for await (id, tracks) in group { fresh[id] = tracks }
        }
        return queue.map { t in
            guard let a = t.albumID, let i = t.trackIndex, let list = fresh[a],
                  list.indices.contains(i), list[i].title == t.title else { return t }
            var n = t; n.streamURL = list[i].streamURL; return n
        }
    }

    // MARK: - Queue (play next / add to queue)

    func playNextAlbum(_ album: Album, on player: PlayerEngine) {
        Task {
            let tracks = await resolveTracks(for: album)
            guard !tracks.isEmpty else { return }
            if player.queue.isEmpty { nowPlayingAlbumID = album.id }
            player.playNext(tracks)
            showNotice("Playing next: \(album.title)")
        }
    }

    func addAlbumToQueue(_ album: Album, on player: PlayerEngine) {
        Task {
            let tracks = await resolveTracks(for: album)
            guard !tracks.isEmpty else { return }
            if player.queue.isEmpty { nowPlayingAlbumID = album.id }
            player.addToQueue(tracks)
            showNotice("Added to queue: \(album.title)")
        }
    }

    // MARK: - Playlists

    func persistPlaylists() { PlaylistStore.save(playlists) }

    @discardableResult
    func createPlaylist(named name: String = "New Playlist") -> Playlist {
        // Keep the default name unique so several fresh playlists don't collide.
        var candidate = name
        var n = 2
        while playlists.contains(where: { $0.name == candidate }) { candidate = "\(name) \(n)"; n += 1 }
        let pl = Playlist(name: candidate)
        playlists.insert(pl, at: 0)
        persistPlaylists()
        return pl
    }

    func renamePlaylist(_ id: UUID, to name: String) {
        guard let i = playlists.firstIndex(where: { $0.id == id }) else { return }
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        playlists[i].name = trimmed.isEmpty ? "Untitled Playlist" : trimmed
        persistPlaylists()
    }

    func deletePlaylist(_ id: UUID) {
        playlists.removeAll { $0.id == id }
        if selectedPlaylistID == id { selectedPlaylistID = playlists.first?.id }
        persistPlaylists()
    }

    func setPlaylistCover(_ id: UUID, data: Data?) {
        guard let i = playlists.firstIndex(where: { $0.id == id }) else { return }
        playlists[i].coverImageData = data
        persistPlaylists()
    }

    /// A set's card background (Edit Cover › Background). The virtual Liked Albums set keeps its
    /// choice in the defaults, as it has no stored record.
    func setSetBackdrop(_ id: UUID, _ backdrop: SetBackdrop) {
        if id == AppState.likedAlbumsID {
            UserDefaults.standard.set(backdrop.rawValue, forKey: "cabin.likedAlbumsBackground")
            objectWillChange.send()
            return
        }
        guard let i = playlists.firstIndex(where: { $0.id == id }) else { return }
        playlists[i].setBackground = backdrop == .standard ? nil : backdrop.rawValue
        persistPlaylists()
    }

    /// The background a set's card shows.
    func setBackdrop(of pl: Playlist) -> SetBackdrop {
        if pl.id == AppState.likedAlbumsID {
            return SetBackdrop.resolve(UserDefaults.standard.string(forKey: "cabin.likedAlbumsBackground"))
        }
        return SetBackdrop.resolve(playlists.first { $0.id == pl.id }?.setBackground ?? pl.setBackground)
    }

    /// Add every track of an album to a playlist (resolving titles/order).
    func addAlbum(_ album: Album, toPlaylist id: UUID) {
        Task {
            let tracks = await resolveTracks(for: album)
            guard let i = playlists.firstIndex(where: { $0.id == id }) else { return }
            guard !tracks.isEmpty else { showNotice("Couldn't load “\(album.title)”."); return }
            let entries = tracks.enumerated().map { idx, t in
                PlaylistTrack(albumID: album.id, albumTitle: album.title, artist: album.artist,
                              title: t.title, trackIndex: idx,
                              artworkURL: album.artworkURL, artworkData: album.artworkData,
                              g0: album.g0, g1: album.g1)
            }
            playlists[i].tracks.append(contentsOf: entries)
            persistPlaylists()
            showNotice("Added \(entries.count) track\(entries.count == 1 ? "" : "s") to \(playlists[i].name)")
        }
    }

    /// Create a new playlist, drop this album in, and jump to it in rename mode.
    func createPlaylistAndAdd(_ album: Album) {
        let pl = createPlaylist()
        addAlbum(album, toPlaylist: pl.id)
        selectedPlaylistID = pl.id
        renamingPlaylistID = pl.id
        withAnimation(Motion.glide) { screen = .playlists }
    }

    /// Add a single track (from an album's resolved tracklist) to a playlist.
    func addTrack(_ track: Track, index: Int, of album: Album, toPlaylist id: UUID) {
        guard let i = playlists.firstIndex(where: { $0.id == id }) else { return }
        let entry = PlaylistTrack(albumID: album.id, albumTitle: album.title,
                                  artist: track.artist.isEmpty ? album.artist : track.artist,
                                  title: track.title, trackIndex: index,
                                  artworkURL: album.artworkURL, artworkData: album.artworkData,
                                  g0: album.g0, g1: album.g1)
        playlists[i].tracks.append(entry)
        persistPlaylists()
        showNotice("Added “\(track.title)” to \(playlists[i].name)")
    }

    /// Create a new playlist and drop a single track into it.
    func createPlaylistAndAdd(track: Track, index: Int, of album: Album) {
        let pl = createPlaylist()
        addTrack(track, index: index, of: album, toPlaylist: pl.id)
    }

    func removeFromPlaylist(_ id: UUID, at offsets: IndexSet) {
        guard let i = playlists.firstIndex(where: { $0.id == id }) else { return }
        playlists[i].tracks.remove(atOffsets: offsets)
        persistPlaylists()
    }

    func moveInPlaylist(_ id: UUID, from offsets: IndexSet, to dest: Int) {
        guard let i = playlists.firstIndex(where: { $0.id == id }) else { return }
        playlists[i].tracks.move(fromOffsets: offsets, toOffset: dest)
        persistPlaylists()
    }

    /// Present the "Add to playlist…" chooser (a follow-up menu re-anchored at the last spot).
    func showAddToPlaylistMenu(for album: Album) {
        #if os(iOS)
        addToChooser = AddToChooser(album: album, kind: .playlist)
        return
        #else
        var items: [AppMenuItem] = [
            AppMenuItem(title: "New playlist…", systemImage: "plus") { self.createPlaylistAndAdd(album) }
        ]
        let lists = playlists.filter { $0.kind == .playlist }
        if !lists.isEmpty {
            items.append(.divider())
            for pl in lists {
                items.append(AppMenuItem(title: pl.name, systemImage: "music.note.list") {
                    self.addAlbum(album, toPlaylist: pl.id)
                })
            }
        }
        showMenu(items, at: lastMenuLocation)
        #endif
    }

    // MARK: - Sets (vinyl boxes of whole albums)

    @discardableResult
    func createSet(named name: String = "New Set") -> Playlist {
        var candidate = name
        var n = 2
        while playlists.contains(where: { $0.name == candidate }) { candidate = "\(name) \(n)"; n += 1 }
        let s = Playlist(name: candidate, kind: .set)
        playlists.insert(s, at: 0)
        persistPlaylists()
        return s
    }

    /// Add a whole album to a set (no-op if it's already in there).
    func addAlbum(_ album: Album, toSet id: UUID) {
        guard let i = playlists.firstIndex(where: { $0.id == id }), playlists[i].kind == .set else { return }
        guard !playlists[i].albumRefs.contains(where: { $0.id == album.id }) else {
            showNotice("Already in \(playlists[i].name)"); return
        }
        playlists[i].albumRefs.append(SetAlbum(id: album.id, title: album.title, artist: album.artist,
                                               artworkURL: album.artworkURL, artworkData: album.artworkData,
                                               g0: album.g0, g1: album.g1))
        persistPlaylists()
        showNotice("Added to \(playlists[i].name)")
    }

    /// Create a new set, drop this album in, and jump to it in rename mode.
    func createSetAndAdd(_ album: Album) {
        let s = createSet()
        addAlbum(album, toSet: s.id)
        selectedPlaylistID = s.id
        renamingPlaylistID = s.id
        withAnimation(Motion.glide) { screen = .playlists }
    }

    func removeFromSet(_ id: UUID, albumID: UUID) {
        guard let i = playlists.firstIndex(where: { $0.id == id }) else { return }
        playlists[i].albumRefs.removeAll { $0.id == albumID }
        persistPlaylists()
    }

    func moveInSet(_ id: UUID, from offsets: IndexSet, to dest: Int) {
        guard let i = playlists.firstIndex(where: { $0.id == id }) else { return }
        playlists[i].albumRefs.move(fromOffsets: offsets, toOffset: dest)
        persistPlaylists()
    }

    /// Re-point a Set's records to current library album ids by title+artist, in case a re-sync
    /// handed albums fresh ids and orphaned the saved refs. Idempotent; call when a Set opens.
    func repairSet(_ id: UUID) {
        guard let i = playlists.firstIndex(where: { $0.id == id }) else { return }
        var changed = false
        for j in playlists[i].albumRefs.indices {
            let ref = playlists[i].albumRefs[j]
            guard !albums.contains(where: { $0.id == ref.id }),
                  let live = albums.first(where: {
                      $0.title.localizedCaseInsensitiveCompare(ref.title) == .orderedSame
                          && $0.artist.localizedCaseInsensitiveCompare(ref.artist) == .orderedSame
                  }) else { continue }
            playlists[i].albumRefs[j].id = live.id
            changed = true
        }
        if changed { persistPlaylists() }
    }

    enum SetSort { case artist, album }

    /// One-shot reorder of a Set's records by artist or album title.
    func sortSet(_ id: UUID, by key: SetSort) {
        guard let i = playlists.firstIndex(where: { $0.id == id }) else { return }
        playlists[i].albumRefs.sort { a, b in
            switch key {
            case .album: return a.title.localizedCaseInsensitiveCompare(b.title) == .orderedAscending
            case .artist:
                let c = a.artist.localizedCaseInsensitiveCompare(b.artist)
                return c == .orderedSame
                    ? a.title.localizedCaseInsensitiveCompare(b.title) == .orderedAscending
                    : c == .orderedAscending
            }
        }
        persistPlaylists()
    }

    /// Present the "Add to set…" chooser (a follow-up menu re-anchored at the last spot).
    func showAddToSetMenu(for album: Album) {
        #if os(iOS)
        addToChooser = AddToChooser(album: album, kind: .set)
        return
        #else
        var items: [AppMenuItem] = [
            AppMenuItem(title: "New set…", systemImage: "plus") { self.createSetAndAdd(album) }
        ]
        let sets = playlists.filter { $0.kind == .set }
        if !sets.isEmpty {
            items.append(.divider())
            for s in sets {
                items.append(AppMenuItem(title: s.name, systemImage: "square.grid.2x2") {
                    self.addAlbum(album, toSet: s.id)
                })
            }
        }
        showMenu(items, at: lastMenuLocation)
        #endif
    }

    /// Resolve several albums' tracklists concurrently — the per-album Bandcamp page fetches
    /// overlap on the network instead of running one-after-another, so a playlist/set/mix starts
    /// after ~one round-trip of latency rather than N. Order is reassembled by the caller.
    func resolveTracksParallel(_ albumIDs: [UUID]) async -> [UUID: [Track]] {
        var out: [UUID: [Track]] = [:]
        await withTaskGroup(of: (UUID, [Track]).self) { group in
            for id in Set(albumIDs) {
                if let album = self.album(id: id) {
                    group.addTask { (id, await self.resolveTracks(for: album)) }
                } else {
                    out[id] = []
                }
            }
            for await (id, tracks) in group { out[id] = tracks }
        }
        return out
    }

    /// Play a set. Starts as soon as the FIRST album's tracks are in (one fetch, often cached),
    /// then queues the rest once they've resolved concurrently — instead of waiting on every album.
    /// `shuffled` plays random songs from across all the albums (not whole albums in a row).
    func playSet(_ set: Playlist, on player: PlayerEngine, startAtAlbum albumID: UUID? = nil,
                 shuffled: Bool = false) {
        var refs = set.albumRefs
        if shuffled { refs.shuffle() }
        // Start on the requested album (whole set still queued, so ⏮ can go back) or the first.
        guard let first = refs.first(where: { $0.id == albumID }) ?? refs.first else { return }
        Task {
            let firstTracks = await resolveTracksParallel([first.id])[first.id] ?? []
            // Shuffle: a random song from that album; otherwise the album from its first track.
            let opening: [Track] = shuffled ? (firstTracks.randomElement().map { [$0] } ?? []) : firstTracks
            if !opening.isEmpty {
                nowPlayingAlbumID = nil    // set context — per-track album lives on each Track
                player.play(opening, startAt: 0)
            }
            let byAlbum = await resolveTracksParallel(refs.map(\.id))
            var tracks = refs.flatMap { byAlbum[$0.id] ?? [] }
            guard !tracks.isEmpty else { showNotice("Couldn't load “\(set.name)”."); return }
            if shuffled {
                // Song-level shuffle across every album, keeping the already-playing song first.
                if let start = opening.first {
                    tracks = tracks.filter { !$0.isSameSong(as: start) }.shuffled()
                    tracks.insert(start, at: 0)
                } else {
                    tracks.shuffle()
                }
            }
            if opening.isEmpty {
                nowPlayingAlbumID = nil
                let startAt = shuffled ? 0
                    : refs.prefix { $0.id != first.id }.reduce(0) { $0 + (byAlbum[$1.id]?.count ?? 0) }
                player.play(tracks, startAt: min(startAt, tracks.count - 1))
            } else if let cur = player.current, let i = tracks.firstIndex(where: { $0.isSameSong(as: cur) }) {
                player.replaceQueue(tracks, currentAt: i)
            }
        }
    }

    /// Resolve a playlist into a playable queue — member albums resolved concurrently, then each
    /// stored track picked by index (so cross-album reordering plays in the right order).
    func resolvePlaylistTracks(_ playlist: Playlist) async -> [Track] {
        let byAlbum = await resolveTracksParallel(playlist.tracks.map(\.albumID))
        return playlist.tracks.compactMap { entry in
            let resolved = byAlbum[entry.albumID] ?? []
            return resolved.indices.contains(entry.trackIndex) ? resolved[entry.trackIndex] : nil
        }
    }

    /// Play a playlist. Resolves only the starting track's album first and plays it right away,
    /// then fills in the full queue once every member album has resolved (concurrently) — so the
    /// wait is one album fetch (often cached), not the slowest of N. `shuffled` plays the
    /// entries in a random order, starting from a random one.
    func playPlaylist(_ playlist: Playlist, on player: PlayerEngine, startAt index: Int = 0,
                      shuffled: Bool = false) {
        var entries = playlist.tracks
        guard !entries.isEmpty else { return }
        var start = min(max(0, index), entries.count - 1)
        if shuffled { entries.shuffle(); start = 0 }
        let startEntry = entries[start]
        Task {
            // 1. Just the album holding the first track → play it immediately.
            let firstAlbum = await resolveTracksParallel([startEntry.albumID])[startEntry.albumID] ?? []
            let startTrack = firstAlbum.indices.contains(startEntry.trackIndex) ? firstAlbum[startEntry.trackIndex] : nil
            if let startTrack {
                nowPlayingAlbumID = nil    // playlist context — per-track album lives on each Track
                player.play([startTrack], startAt: 0)
            }
            // 2. Everything else, concurrently; then rebuild the queue around the playing track.
            let byAlbum = await resolveTracksParallel(entries.map(\.albumID))
            var tracks: [Track] = []
            var startPos = 0
            for (n, entry) in entries.enumerated() {
                let resolved = byAlbum[entry.albumID] ?? []
                guard resolved.indices.contains(entry.trackIndex) else { continue }
                if n == start { startPos = tracks.count }
                tracks.append(resolved[entry.trackIndex])
            }
            guard !tracks.isEmpty else { showNotice("Couldn't load “\(playlist.name)”."); return }
            if startTrack == nil {
                nowPlayingAlbumID = nil
                player.play(tracks, startAt: min(startPos, tracks.count - 1))
            } else if let cur = player.current, let i = tracks.firstIndex(where: { $0.isSameSong(as: cur) }) {
                player.replaceQueue(tracks, currentAt: i)
            }
        }
    }

    func toggleScheme() {
        guard Self.lightModeEnabled else { return }
        withAnimation(.easeInOut(duration: 0.25)) {
            scheme = (scheme == .dark) ? .light : .dark
        }
    }

    var current: Album {
        let v = visibleAlbums
        guard !v.isEmpty else { return albums.first ?? Album.placeholder }
        return v[max(0, min(front, v.count - 1))]
    }

    // MARK: - Bandcamp

    func connect() { showLogin = true }

    /// Called by the login sheet once it captures the session cookie.
    func finishConnect(identity: String) {
        Keychain.set(identity, account: "identity")
        self.identity = identity
        showLogin = false
        Task { await syncBandcamp() }
    }

    /// Sign out on purpose (Settings › Disconnect). Removes the Bandcamp albums from the library,
    /// but remembers each one's id by page URL so reconnecting the same account lands on the SAME
    /// albums — playlists, liked songs and sets point at those ids and would otherwise go dead.
    func disconnect() {
        let ids = Dictionary(albums.filter { $0.source == .bandcamp }
                                .compactMap { a in a.bandcampItemURL.map { ($0, a.id.uuidString) } },
                             uniquingKeysWith: { a, _ in a })
        if !ids.isEmpty { UserDefaults.standard.set(ids, forKey: Self.rememberedIDsKey) }
        Keychain.delete(account: "identity")
        identity = nil
        sync = .idle
        albums.removeAll { $0.source == .bandcamp }
        wishlist = []          // the signed-out account's wishlist and friends shouldn't linger
        friends = []
        Self.clearBandcampWebData()   // actually log out — drop any residual WebKit session cookies
        persist()
    }

    /// The Bandcamp session stopped working (expired cookie, or Bandcamp answered with a login
    /// page). Sign out, but KEEP the library — albums, downloads, edits, favourites and the ids
    /// everything else points at. This used to call `disconnect()`, so one 401/403 (even a rate
    /// limit) wiped the library and reconnecting orphaned every playlist and liked song.
    func sessionExpired() {
        guard identity != nil else { return }
        Keychain.delete(account: "identity")
        identity = nil
        sync = .idle
        Self.clearBandcampWebData()
        showNotice("Your Bandcamp session expired — reconnect in Settings. Your library is safe.")
    }

    private static let rememberedIDsKey = "cabin.bandcampAlbumIDs"

    /// Remove any Bandcamp cookies/data left in WebKit's shared store (older builds used a
    /// persistent login store). Without this, "Disconnect" wouldn't truly log the user out.
    private static func clearBandcampWebData() {
        let store = WKWebsiteDataStore.default()
        let types = WKWebsiteDataStore.allWebsiteDataTypes()
        store.fetchDataRecords(ofTypes: types) { records in
            let bc = records.filter { $0.displayName.contains("bandcamp") }
            guard !bc.isEmpty else { return }
            store.removeData(ofTypes: types, for: bc) {}
        }
    }

    /// Pull to sync (the crate's over-drag, the Search grid's pull): the normal sync, held long
    /// enough to read, then a notice saying what changed. Rides along a sync already running
    /// rather than starting a second. Failures raise their own notice (and Reconnect).
    func pullSyncBandcamp() async {
        guard isConnected else { return }
        let started = Date()
        var new: Int?
        if case .syncing = sync {
            while case .syncing = sync { try? await Task.sleep(for: .milliseconds(200)) }
            if case .done = sync { new = -1 }
        } else {
            new = await syncBandcamp()
        }
        // A sub-second flash of "Syncing…" reads as a glitch.
        let elapsed = Date().timeIntervalSince(started)
        if elapsed < 0.8 { try? await Task.sleep(for: .seconds(0.8 - elapsed)) }
        guard let new else { return }
        switch new {
        case -1: showNotice("Synced with Bandcamp")
        case 0: showNotice("Up to date with Bandcamp")
        case 1: showNotice("1 new album from Bandcamp"); Haptics.success()
        default: showNotice("\(new) new albums from Bandcamp"); Haptics.success()
        }
    }

    /// Returns how many albums are new since the last sync (nil if it couldn't sync).
    @discardableResult
    func syncBandcamp(announce: Bool = false) async -> Int? {
        guard let identity else { return nil }
        sync = .syncing
        do {
            let client = BandcampClient(identity: identity)
            let fanID = try await client.fanID()
            // Shared recaps carry it, so the Mac files them under you in Friends.
            UserDefaults.standard.set(fanID, forKey: RecapShare.ownFanIDKey)
            let items = try await client.collection(fanID: fanID)

            // Keep any already-downloaded files across a re-sync (matched by album page URL).
            let downloadedByURL = Dictionary(
                albums.filter { $0.source == .bandcamp && $0.localTracks != nil }
                    .compactMap { a in a.bandcampItemURL.map { ($0, a.localTracks!) } },
                uniquingKeysWith: { a, _ in a }
            )

            // Preserve any local metadata edits (title/artist/cover/credits/history) across
            // a re-sync, matched by album page URL — a sync shouldn't wipe the user's work.
            let existingByURL = Dictionary(
                albums.filter { $0.source == .bandcamp }
                    .compactMap { a in a.bandcampItemURL.map { ($0, a) } },
                uniquingKeysWith: { a, _ in a }
            )

            let hidden = Self.hiddenBandcamp
            // The folders Cabin would have downloaded the removed albums into: what Settings ▸
            // Downloads may clean up as leftovers (see `orphanedDownloadFolders`).
            Self.removedDownloadFolderNames = Set(items.filter { $0.itemURL.map(hidden.contains) ?? false }
                .map { Self.downloadFolderName(artist: $0.artist, title: $0.title) })
            let remembered = UserDefaults.standard.dictionary(forKey: Self.rememberedIDsKey) as? [String: String] ?? [:]
            let bandcampAlbums = items.filter { item in
                // Skip albums the user has deleted from the library.
                item.itemURL.map { !hidden.contains($0) } ?? true
            }.map { item -> Album in
                var a = Album(title: item.title, artist: item.artist, year: "",
                      format: "Bandcamp", lossless: true, g0: 0.30, g1: 0.09,
                      artworkURL: item.artworkURL, source: .bandcamp,
                      bandcampItemURL: item.itemURL,
                      bandcampDownloadURL: item.downloadPageURL)
                // Remember the pristine Bandcamp values so "Reset to original" always works.
                a.origTitle = item.title
                a.origArtist = item.artist
                a.origArtworkURL = item.artworkURL
                // Carry over the user's edits/enrichment if we already had this album.
                // Reconnecting after a Disconnect: reuse the album's old id (see `disconnect`).
                if existingByURL[item.itemURL ?? ""] == nil, let url = item.itemURL,
                   let old = remembered[url], let id = UUID(uuidString: old) {
                    a.id = id
                }
                if let url = item.itemURL, let prev = existingByURL[url] {
                    // Preserve the stable identity — a fresh UUID here would strand every
                    // reference to this album (openedAlbumID, nowPlayingAlbumID, playlist tracks),
                    // so e.g. tapping a cover after an auto-sync would open nothing.
                    a.id = prev.id
                    a.title = prev.title
                    a.artist = prev.artist
                    a.year = prev.year
                    a.artworkURL = prev.artworkURL
                    a.artworkData = prev.artworkData
                    a.label = prev.label
                    a.genre = prev.genre
                    a.credits = prev.credits
                    a.trackCredits = prev.trackCredits
                    a.discogsReleaseID = prev.discogsReleaseID
                    a.musicbrainzID = prev.musicbrainzID
                    a.history = prev.history
                    a.isFavourite = prev.isFavourite
                    // Pre-order state (release date + full tracklist) — only an album-page fetch
                    // knows it, so a sync must not wipe it.
                    a.preorder = prev.preorder
                }
                if let url = item.itemURL, let local = downloadedByURL[url] {
                    a.localTracks = local
                    a.format = "FLAC (offline)"
                }
                // Purchase date (else keep the prior/first-seen date) — drives new-arrival detection.
                a.dateAdded = item.purchased ?? item.itemURL.flatMap { existingByURL[$0]?.dateAdded } ?? Date()
                return a
            }
            let previousURLs = Set(existingByURL.keys)
            albums.removeAll { $0.source == .bandcamp }
            albums.insert(contentsOf: bandcampAlbums, at: 0)
            front = 0
            sync = .done(bandcampAlbums.count)
            persist()
            celebrateNewArrivals(in: bandcampAlbums, previousURLs: previousURLs)
            if announce {
                showNotice("Synced \(bandcampAlbums.count) album\(bandcampAlbums.count == 1 ? "" : "s") from Bandcamp")
            }
            // Refresh "owned by friends" badges in the background (cheap when the 24h cache is warm).
            Task { await buildFriendOwnership() }
            // Spot pre-orders (and pre-orders that came out) without waiting for each page to open.
            Task { await scanPreorders() }
            return bandcampAlbums.filter { a in a.bandcampItemURL.map { !previousURLs.contains($0) } ?? false }.count
        } catch {
            let msg = (error as? BandcampError)?.errorDescription ?? error.localizedDescription
            sync = .failed(msg)
            showNotice(msg)
            // A stale cookie means we're effectively logged out.
            if case BandcampError.notAuthenticated = error { sessionExpired() }
            return nil
        }
    }

    /// Resolves an album into a playable track queue (downloaded files, local file, or Bandcamp streams).
    /// Lightweight "radio": build an endless-feeling station from your own library, seeded by the
    /// currently-playing album's genre (same-genre albums first, then the rest shuffled). Starts the
    /// first album immediately, then resolves & appends the others in the background so the queue
    /// keeps filling. Replaces the current queue.
    func startLibraryRadio(on player: PlayerEngine) {
        let seed = nowPlayingAlbum ?? self.album(id: player.current?.albumID)
        let seedGenre = seed?.genre?.trimmingCharacters(in: .whitespaces)
        var pool = albums.filter { $0.isPlayable && $0.id != seed?.id }
        guard !pool.isEmpty else { showNotice("Add or download music to start radio."); return }
        pool.shuffle()
        if let g = seedGenre, !g.isEmpty {
            // Same-genre albums first (stable within each group so the shuffle is preserved).
            pool.sort { a, _ in a.genre?.localizedCaseInsensitiveContains(g) ?? false }
        }
        let picks = Array(pool.prefix(12))
        Task { @MainActor in
            guard let first = picks.first else { return }
            let firstTracks = await resolveTracks(for: first)
            guard !firstTracks.isEmpty else { return }
            nowPlayingAlbumID = first.id
            player.play(firstTracks)
            showNotice("Radio — from your library")
            let anchor = firstTracks.first?.id
            for a in picks.dropFirst() {
                let t = await resolveTracks(for: a)
                // Stop filling if the user has since played something else.
                guard player.queue.contains(where: { $0.id == anchor }) else { break }
                if !t.isEmpty { player.addToQueue(t) }
            }
        }
    }

    // MARK: - Friends (followed fans, their collections, and "owned by friends" badges)

    enum FriendsLoad: Equatable { case idle, loading, loaded, failed(String) }

    struct FriendItems {
        var albums: [Album] = []
        var next: String? = nil
        var started = false
        var loading = false
        var reachedEnd = false
        var failed: String? = nil
        var seen = Set<String>()
    }

    @Published var friends: [Friend] = []
    @Published var friendsLoad: FriendsLoad = .idle
    @Published var friendColl: [Int: FriendItems] = [:]
    @Published var friendWish: [Int: FriendItems] = [:]
    /// friends-who-own, keyed by album id, for O(1) badge lookups.
    @Published private(set) var ownersByAlbumID: [UUID: [Friend]] = [:]
    /// normalized Bandcamp URL → friends who own it (source of truth; persisted).
    private var friendOwners: [String: [Friend]] = [:]

    // MARK: "What's new since you last looked"
    /// Newest collection item keys per friend (Bandcamp item URLs), refreshed on open/scan.
    @Published var friendRecent: [Int: Set<String>] = [:]
    /// Keys already looked at per friend — never expires. Drives the "new" dot and per-album tag.
    @Published var friendSeen: [Int: Set<String>] = [:]
    /// When we first observed each newly-added key — drives the "Recently added" section, which
    /// stays put for a couple of days regardless of whether you've opened the friend's page.
    @Published var friendFirstSeen: [Int: [String: Date]] = [:]
    /// How long an album stays in a friend's "Recently added" section after we first see it.
    static let recentlyAddedWindow: TimeInterval = 2 * 24 * 3600
    private var friendsCacheLoaded = false
    private var friendsCacheDate: Date?
    private var friendCollRefreshed: Set<Int> = []   // page-1 re-fetched this session (collection)
    private var friendWishRefreshed: Set<Int> = []   // page-1 re-fetched this session (wishlist)

    /// The key a friend-collection album is tracked by (its Bandcamp URL). URL-less items opt out.
    static func friendItemKey(_ album: Album) -> String? { album.bandcampItemURL }

    /// New (unseen) collection keys for a friend — empty until we have a prior baseline for them.
    func friendNewKeys(_ id: Int) -> Set<String> {
        guard let seen = friendSeen[id] else { return [] }   // no baseline yet → nothing is "new"
        return (friendRecent[id] ?? []).subtracting(seen)
    }
    func friendHasNew(_ id: Int) -> Bool { !friendNewKeys(id).isEmpty }
    func albumIsNew(_ album: Album, friendID: Int) -> Bool {
        guard let key = Self.friendItemKey(album) else { return false }
        return friendNewKeys(friendID).contains(key)
    }

    /// Keys added within the last couple of days — the "Recently added" section (time-based, so it
    /// doesn't vanish the moment you view the page, unlike the seen-based `friendNewKeys`).
    func friendRecentlyAddedKeys(_ id: Int) -> Set<String> {
        guard let stamps = friendFirstSeen[id] else { return [] }
        let cutoff = Date().addingTimeInterval(-Self.recentlyAddedWindow)
        return Set(stamps.filter { $0.value >= cutoff }.keys)
    }
    func albumRecentlyAdded(_ album: Album, friendID: Int) -> Bool {
        guard let key = Self.friendItemKey(album) else { return false }
        return friendRecentlyAddedKeys(friendID).contains(key)
    }

    /// Record a friend's newest keys, establishing a silent baseline the first time we see them.
    private func noteFriendRecent(_ id: Int, _ keys: Set<String>, persist: Bool = true) {
        guard !keys.isEmpty else { return }
        // Once a baseline exists, start a "recently added" clock for keys that just appeared
        // (new since the last sync) or are still unseen — the very first sync is the friend's
        // existing catalogue and gets no stamps.
        if friendSeen[id] != nil {
            let prevRecent = friendRecent[id] ?? []
            let seen = friendSeen[id] ?? []
            var stamps = friendFirstSeen[id] ?? [:]
            let now = Date()
            for k in keys where stamps[k] == nil && (!prevRecent.contains(k) || !seen.contains(k)) {
                stamps[k] = now
            }
            // Keep the map small: forget keys no longer on the newest page.
            friendFirstSeen[id] = stamps.filter { keys.contains($0.key) }
        }
        friendRecent[id] = keys
        if friendSeen[id] == nil { friendSeen[id] = keys }   // baseline — nothing flagged new first time
        if persist { saveFriendsCache() }
    }

    /// Mark everything currently known for a friend as seen (called when you leave their page).
    func markFriendSeen(_ id: Int) {
        guard let recent = friendRecent[id], friendSeen[id] != recent else { return }
        friendSeen[id] = recent
        saveFriendsCache()
    }

    /// Populate the browser from disk once, so it opens instantly. The TTL only decides whether to
    /// refresh in the background — the cached data is always shown.
    func loadFriendsCacheIfNeeded() {
        guard !friendsCacheLoaded else { return }
        friendsCacheLoaded = true
        guard let snap = FriendsCache.load() else { return }
        friendsCacheDate = snap.date
        if !snap.friends.isEmpty, friends.isEmpty { friends = snap.friends; friendsLoad = .loaded }
        func hydrate(_ albums: [Album]) -> FriendItems {
            var s = FriendItems()
            s.albums = albums; s.started = true
            s.seen = Set(albums.compactMap { $0.bandcampItemURL })
            return s
        }
        for (id, albums) in snap.coll where friendColl[id] == nil { friendColl[id] = hydrate(albums) }
        for (id, albums) in snap.wish where friendWish[id] == nil { friendWish[id] = hydrate(albums) }
        friendRecent = snap.recent.mapValues(Set.init)
        friendSeen = snap.seen.mapValues(Set.init)
        friendFirstSeen = snap.firstSeen ?? [:]
    }

    private func saveFriendsCache() {
        let cap = 40
        let coll = friendColl.compactMapValues { $0.albums.isEmpty ? nil : Array($0.albums.prefix(cap)) }
        let wish = friendWish.compactMapValues { $0.albums.isEmpty ? nil : Array($0.albums.prefix(cap)) }
        FriendsCache.save(.init(date: friendsCacheDate ?? Date(), friends: friends,
                                coll: coll, wish: wish,
                                recent: friendRecent.mapValues(Array.init),
                                seen: friendSeen.mapValues(Array.init),
                                firstSeen: friendFirstSeen))
    }

    /// True for a cancelled network request or a cancelled Task — work torn down, not a failure.
    nonisolated static func isCancellation(_ error: Error) -> Bool {
        error is CancellationError || (error as? URLError)?.code == .cancelled
    }

    func friendItems(_ friend: Friend, wishlist: Bool) -> FriendItems {
        (wishlist ? friendWish[friend.id] : friendColl[friend.id]) ?? FriendItems()
    }
    private func storeFriendItems(_ items: FriendItems, for friend: Friend, wishlist: Bool) {
        if wishlist { friendWish[friend.id] = items } else { friendColl[friend.id] = items }
    }

    /// Load the list of fans this account follows. Shows the disk cache first; only hits the network
    /// when the cache is missing, empty, or older than the TTL (or forced).
    func syncFriends(force: Bool = false) async {
        guard let identity else { friendsLoad = .failed("Not connected to Bandcamp."); return }
        loadFriendsCacheIfNeeded()
        if friendsLoad == .loading { return }
        let stale = friendsCacheDate.map { Date().timeIntervalSince($0) > FriendsCache.ttl } ?? true
        if !force, !stale, friendsLoad == .loaded, !friends.isEmpty { return }
        friendsLoad = .loading
        do {
            friends = try await BandcampClient(identity: identity).followingFans()
            friendsLoad = .loaded
            friendsCacheDate = Date()
            saveFriendsCache()
        } catch {
            if Self.isCancellation(error) { if friendsLoad == .loading { friendsLoad = .idle }; return }
            if !friends.isEmpty { friendsLoad = .loaded; return }   // a cached list beats an error
            if case BandcampError.notAuthenticated = error { sessionExpired() }
            friendsLoad = .failed((error as? LocalizedError)?.errorDescription ?? "Couldn't load friends.")
        }
    }

    /// First page of a friend's list. Shows the cache instantly, then refreshes page 1 once per
    /// session so the newest additions (and the "new" tags) are current.
    func startFriendList(_ friend: Friend, wishlist: Bool = false) {
        var items = friendItems(friend, wishlist: wishlist)
        if items.started {
            let refreshed = wishlist ? friendWishRefreshed.contains(friend.id) : friendCollRefreshed.contains(friend.id)
            if !refreshed { Task { await refreshFriendFirstPage(friend, wishlist: wishlist) } }
            return
        }
        items.started = true
        storeFriendItems(items, for: friend, wishlist: wishlist)
        Task { await loadMoreFriend(friend, wishlist: wishlist) }
    }

    /// Re-fetch a friend's first (newest) page and replace it, fixing the paging cursor and
    /// surfacing anything added since the cache was written.
    private func refreshFriendFirstPage(_ friend: Friend, wishlist: Bool) async {
        guard let identity else { return }
        if wishlist { friendWishRefreshed.insert(friend.id) } else { friendCollRefreshed.insert(friend.id) }
        do {
            let client = BandcampClient(identity: identity)
            let page = wishlist
                ? try await client.wishlistPage(fanID: friend.id, olderThan: nil)
                : try await client.collectionPage(fanID: friend.id, olderThan: nil)
            var t = friendItems(friend, wishlist: wishlist)
            var albums: [Album] = []
            var seen: Set<String> = []
            for item in page.items {
                let key = item.itemURL ?? "id:\(item.id)"
                if seen.insert(key).inserted { albums.append(friendAlbum(from: item)) }
            }
            let extra = t.albums.filter { a in !seen.contains(a.bandcampItemURL ?? "") }
            t.albums = albums + extra
            t.seen = Set(t.albums.compactMap { $0.bandcampItemURL })
            t.next = page.next
            t.reachedEnd = (page.next == nil) && extra.isEmpty
            t.started = true
            storeFriendItems(t, for: friend, wishlist: wishlist)
            if !wishlist { noteFriendRecent(friend.id, Set(page.items.compactMap { $0.itemURL })) }
        } catch { /* keep the cached page on a failed refresh */ }
    }

    func loadMoreFriend(_ friend: Friend, wishlist: Bool = false) async {
        var items = friendItems(friend, wishlist: wishlist)
        guard !items.loading, !items.reachedEnd, let identity else { return }
        let isFirstPage = items.next == nil && items.albums.isEmpty
        items.loading = true; items.started = true; items.failed = nil
        storeFriendItems(items, for: friend, wishlist: wishlist)
        do {
            let client = BandcampClient(identity: identity)
            let page = wishlist
                ? try await client.wishlistPage(fanID: friend.id, olderThan: items.next)
                : try await client.collectionPage(fanID: friend.id, olderThan: items.next)
            var t = friendItems(friend, wishlist: wishlist)
            for bc in page.items {
                let key = bc.itemURL ?? "id:\(bc.id)"
                if t.seen.insert(key).inserted { t.albums.append(friendAlbum(from: bc)) }
            }
            t.next = page.next
            t.reachedEnd = (page.next == nil)
            t.loading = false
            storeFriendItems(t, for: friend, wishlist: wishlist)
            if isFirstPage, !wishlist { noteFriendRecent(friend.id, Set(page.items.compactMap { $0.itemURL })) }
            else { saveFriendsCache() }
        } catch {
            var t = friendItems(friend, wishlist: wishlist)
            t.loading = false
            if Self.isCancellation(error) {
                if t.albums.isEmpty { t.started = false }   // let the next appearance refetch
            } else {
                t.failed = "Couldn't load this list."
            }
            storeFriendItems(t, for: friend, wishlist: wishlist)
        }
    }

    // MARK: - Recap mix (soundtrack the year-in-review) + save-as-playlist

    /// One representative track per top album of the year — the track you played most on it,
    /// falling back to the opener. Ranked by the album's plays. `limit` caps how many albums
    /// we resolve (each may be a network fetch).
    private func recapTopTracks(_ recap: Recap, limit: Int) async -> [(album: Album, track: Track, index: Int)] {
        func nt(_ s: String) -> String { s.lowercased().trimmingCharacters(in: .whitespaces) }
        // Most-played track title per album, for the recap's year (or month).
        let cal = Calendar.current
        let hist = HistoryStore.load().filter {
            cal.component(.year, from: $0.date) == recap.year && $0.isRealListen
                && (recap.month == nil || cal.component(.month, from: $0.date) == recap.month)
        }
        var perAlbum: [String: [String: Int]] = [:]
        for e in hist { perAlbum[nt(e.albumTitle), default: [:]][e.trackTitle, default: 0] += 1 }

        // Resolve all the candidate albums' tracklists concurrently, then pick in ranked order.
        let items = Array(recap.items.prefix(limit))
        let byAlbum = await resolveTracksParallel(items.compactMap(\.albumID))
        var out: [(Album, Track, Int)] = []
        for item in items {
            guard let id = item.albumID, let album = self.album(id: id) else { continue }
            let tracks = byAlbum[id] ?? []
            guard !tracks.isEmpty else { continue }
            let wanted = perAlbum[nt(item.title)]?.max { $0.value < $1.value }?.key
            let idx = wanted.flatMap { w in tracks.firstIndex { nt($0.title) == nt(w) } } ?? 0
            out.append((album, tracks[idx], idx))
        }
        return out
    }

    /// Play a mix of the year's most-listened tracks — the recap's soundtrack.
    func playRecapMix(_ recap: Recap, on player: PlayerEngine, completion: @escaping () -> Void = {}) {
        Task {
            let picks = await recapTopTracks(recap, limit: 20)
            let queue = picks.map(\.track)
            guard !queue.isEmpty else { completion(); return }
            nowPlayingAlbumID = nil          // mix context — album lives on each Track
            player.play(queue)
            showNotice("Playing your \(recap.periodName) mix")
            completion()
        }
    }

    /// Save the year's most-listened tracks as an ordinary, editable playlist.
    func saveRecapPlaylist(_ recap: Recap) {
        Task {
            let picks = await recapTopTracks(recap, limit: 30)
            guard !picks.isEmpty else { showNotice("Couldn't build the \(recap.periodName) playlist."); return }
            let tracks = picks.map { p in
                PlaylistTrack(albumID: p.album.id, albumTitle: p.album.title, artist: p.album.artist,
                              title: p.track.title, trackIndex: p.index,
                              artworkURL: p.album.artworkURL, artworkData: p.album.artworkData,
                              g0: p.album.g0, g1: p.album.g1)
            }
            let base = "\(recap.periodName) Recap"
            var name = base, n = 2
            while playlists.contains(where: { $0.name == name }) { name = "\(base) \(n)"; n += 1 }
            playlists.insert(Playlist(name: name, tracks: tracks), at: 0)
            persistPlaylists()
            showNotice("Saved “\(name)” · \(tracks.count) track\(tracks.count == 1 ? "" : "s")")
        }
    }

    // MARK: - Your Bandcamp wishlist (saved-but-not-bought items)

    /// Wishlist items, modelled as streamable/buyable albums but kept OUT of `albums` so they never
    /// count toward the owned library, stats, or radio. Not persisted — always fresh from Bandcamp.
    @Published var wishlist: [Album] = []
    enum WishlistLoad: Equatable { case idle, loading, loaded, failed(String) }
    @Published var wishlistLoad: WishlistLoad = .idle
    private var wishlistRefreshed = false   // network-refreshed at least once this session

    /// Fetch the account's own Bandcamp wishlist (a few pages), for the collection map's Wishlist layer.
    func syncWishlist(force: Bool = false) async {
        guard let identity else { wishlistLoad = .failed("Connect your Bandcamp account to see your wishlist."); return }
        if wishlistLoad == .loading { return }
        // Show the last disk snapshot instantly on cold launch, then refresh in the background.
        if wishlist.isEmpty, let cached = WishlistCache.load(), !cached.isEmpty {
            wishlist = cached
            wishlistLoad = .loaded
        }
        if !force, wishlistRefreshed { return }   // already refreshed from the network this session
        wishlistLoad = wishlist.isEmpty ? .loading : .loaded   // keep showing cached while refreshing
        do {
            let client = BandcampClient(identity: identity)
            let fanID = try await client.fanID()
            var out: [Album] = []
            var seen = Set<String>()
            var token: String? = nil
            // Keep each item's id across a refresh (matched by its Bandcamp page): a page that's open
            // (the cover morph's overlay looks its album up by id) must not lose it when the list lands.
            var previousIDs: [String: UUID] = [:]
            for a in wishlist { if let u = a.bandcampItemURL { previousIDs[u] = a.id } }
            for _ in 0..<10 {   // cap the pull so a huge wishlist doesn't page forever
                let page = try await client.wishlistPage(fanID: fanID, olderThan: token)
                for bc in page.items {
                    let key = bc.itemURL ?? "id:\(bc.id)"
                    if seen.insert(key).inserted {
                        var a = friendAlbum(from: bc)
                        if let u = a.bandcampItemURL, let id = previousIDs[u] { a.id = id }
                        a.format = "Wishlist"
                        out.append(a)
                    }
                }
                token = page.next
                if token == nil { break }
            }
            wishlist = out
            wishlistLoad = .loaded
            wishlistRefreshed = true
            WishlistCache.save(out)
        } catch {
            if Self.isCancellation(error) { if wishlistLoad == .loading { wishlistLoad = .idle }; return }
            if case BandcampError.notAuthenticated = error { sessionExpired() }
            wishlistLoad = .failed((error as? LocalizedError)?.errorDescription ?? "Couldn't load your wishlist.")
        }
    }

    // MARK: - Network reachability (Offline pill)

    @Published var isOnline = true
    /// On a cellular connection (asks before a big download).
    @Published var isCellular = false
    let networkMonitor = NetworkMonitor()

    func startNetworkMonitoring() {
        networkMonitor.onChange = { [weak self] online, cellular in
            guard let self else { return }
            // Back online (or onto Wi-Fi): batches waiting for the network carry on.
            let resume = (online && !self.isOnline) || (self.isCellular && !cellular && online)
            if self.isOnline != online { self.isOnline = online }
            if self.isCellular != cellular { self.isCellular = cellular }
            if resume { BackgroundDownloads.shared.kick() }
        }
        networkMonitor.start()
    }

    // MARK: - Trip prep (bulk offline download)

    struct TripPrepState: Equatable { var done: Int; var total: Int }
    @Published var tripPrep: TripPrepState? = nil

    static let avgFlacTrackBytes: Int64 = 35 * 1024 * 1024

    /// Bandcamp albums currently saved offline — the "trip" library.
    var offlineAlbums: [Album] { albums.filter { $0.isDownloaded } }

    /// Real listens for an album, from history (by album id).
    func playCount(for album: Album) -> Int {
        HistoryStore.load().reduce(0) { $0 + (($1.albumID == album.id && $1.isRealListen) ? 1 : 0) }
    }

    /// Count + first/last real listen for an album, in a single pass (file read). Compute once on
    /// album open and cache — don't call from a SwiftUI body.
    func albumHistory(for album: Album) -> AlbumHistory {
        var h = AlbumHistory()
        for e in HistoryStore.load() where e.albumID == album.id && e.isRealListen {
            h.count += 1
            if h.first == nil || e.date < h.first! { h.first = e.date }
            if h.last == nil || e.date > h.last! { h.last = e.date }
        }
        return h
    }

    func estimatedTrackCount(_ album: Album) -> Int {
        if let n = album.localTracks?.count, n > 0 { return n }
        let digits = album.format.prefix { $0.isNumber }
        if let n = Int(digits), n > 0 { return n }
        return 10
    }
    func estimatedSizeBytes(_ album: Album) -> Int64 {
        Int64(estimatedTrackCount(album)) * Self.avgFlacTrackBytes
    }

    /// The albums "Prep for trip" would download: a blend of most-listened, recently-played and a
    /// few never-heard records, from not-yet-downloaded Bandcamp albums, capped at `count` (~5:3:2).
    func tripPrepCandidates(count: Int) -> [Album] {
        tripPrepCandidates(count: count, excluding: [])
    }

    /// Same, skipping `excluded` albums (a Trip Mix's current picks, when topping up or swapping).
    func tripPrepCandidates(count: Int, excluding excluded: Set<UUID>) -> [Album] {
        let pool = albums.filter { $0.canDownload && !excluded.contains($0.id) }
        guard count > 0, !pool.isEmpty else { return [] }
        var lastPlayed: [UUID: Date] = [:]
        let history = HistoryStore.load()
        for e in history {
            guard let id = e.albumID else { continue }
            if let cur = lastPlayed[id] { if e.date > cur { lastPlayed[id] = e.date } } else { lastPlayed[id] = e.date }
        }
        var plays: [UUID: Int] = [:]
        for e in history where e.isRealListen { if let id = e.albumID { plays[id, default: 0] += 1 } }
        let played = pool.filter { (plays[$0.id] ?? 0) > 0 }
        let never = pool.filter { (plays[$0.id] ?? 0) == 0 }
        let mostListened = played.sorted { (plays[$0.id] ?? 0) > (plays[$1.id] ?? 0) }
        let recent = played.sorted { (lastPlayed[$0.id] ?? .distantPast) > (lastPlayed[$1.id] ?? .distantPast) }
        var rng = SeededRNG(seed: UInt64(max(0, Int(Date().timeIntervalSince1970) / 86_400)))
        let discovery = never.shuffled(using: &rng)
        var chosen: [Album] = []
        var seen = Set<UUID>()
        var i = 0, j = 0, k = 0
        func take(_ list: [Album], _ idx: inout Int) {
            while idx < list.count {
                let a = list[idx]; idx += 1
                if seen.insert(a.id).inserted { chosen.append(a); return }
            }
        }
        while chosen.count < count {
            let before = chosen.count
            for _ in 0..<5 where chosen.count < count { take(mostListened, &i) }
            for _ in 0..<3 where chosen.count < count { take(recent, &j) }
            for _ in 0..<2 where chosen.count < count { take(discovery, &k) }
            if chosen.count == before { break }
        }
        return chosen
    }

    // MARK: - Trip set (what a clean-up may remove)

    /// Two weeks: the default trip length when none is given (Trip Mix passes its own).
    static let defaultTripLength: TimeInterval = 14 * 86_400
    private let tripStore = TripStore()
    /// The albums Cabin picked for the current trip and when it ends — this device only.
    @Published private(set) var trip = TripStore().load()

    private func saveTrip(_ new: TripSet) {
        guard new != trip else { return }
        trip = new
        tripStore.save(new)
    }

    /// The user downloaded these themselves: they leave the trip and survive its clean-up.
    func claimFromTrip(_ ids: some Sequence<UUID>) {
        var t = trip
        for id in ids { t.claim(id) }
        saveTrip(t)
    }

    /// Trip albums saved on this device (what `clearTrip` would remove).
    var tripAlbumsOnDevice: [Album] {
        let ids = trip.cleanupTargets(downloaded: Set(offlineAlbums.map(\.id)))
        return albums.filter { ids.contains($0.id) }
    }

    /// End the trip: delete the downloads Cabin picked for it — never the ones the user made —
    /// and drop its unfinished downloads. Returns how many albums were removed.
    @discardableResult
    func clearTrip(notice: Bool = true) -> Int {
        let targets = tripAlbumsOnDevice
        // The same safe deletion as Remove Download (own folder only, never Cloud/Imports);
        // unfinished trip downloads are cancelled with it.
        removeDownloads(trip.albumIDs, notice: false)
        var t = trip; t.end(); saveTrip(t)
        tripPrep = nil
        if !targets.isEmpty { persist() }
        let n = targets.count
        if notice, n > 0 { showNotice("Cleared \(n) trip download\(n == 1 ? "" : "s") — space reclaimed.") }
        return n
    }

    // MARK: - Remove downloads (keep the album, free the space)
    // Same rules as Yukon's (#140), so the two match when Yukon is carried forward.

    /// Called when an album's download is removed, with its streaming tracks, so the player's
    /// queue stops pointing at the deleted files (wired to `PlayerEngine.releaseLocalFiles`).
    var onDownloadRemoved: ((UUID, [Track]) -> Void)?
    /// Running single-album downloads, so Remove Download can cancel one mid-transfer.
    private var downloadJobs: [UUID: Task<[URL], Error>] = [:]

    /// A pending "Remove Download?" question (album menus, the album page): shown at the root.
    struct RemoveDownloadAsk: Identifiable {
        let id = UUID()
        let albumIDs: Set<UUID>
        let title: String
        let bytes: Int64
    }
    @Published var removeDownloadAsk: RemoveDownloadAsk?

    /// Path of a file relative to the library folder, split into components (nil when outside it).
    private static func libraryRelativeParts(_ u: URL) -> [Substring]? {
        let root = libraryFolder.standardizedFileURL.path + "/"
        let path = u.standardizedFileURL.path
        guard path.hasPrefix(root) else { return nil }
        return path.dropFirst(root.count).split(separator: "/")
    }

    /// The album folder (a direct child of the library folder) a file sits in, if any.
    /// "Cloud" and "Imports" hold many albums' files, so they never count as one album's folder.
    private static func albumFolderName(_ u: URL) -> String? {
        guard let parts = libraryRelativeParts(u), parts.count >= 2, let first = parts.first,
              !["Cloud", "Imports"].contains(first) else { return nil }
        return String(first)
    }

    /// Which albums have files in each album folder.
    private func folderOwners() -> [String: Set<UUID>] {
        var owners: [String: Set<UUID>] = [:]
        for a in albums {
            for u in (a.localTracks ?? []) + (a.url.map { [$0] } ?? []) {
                if let f = Self.albumFolderName(u) { owners[f, default: []].insert(a.id) }
            }
        }
        return owners
    }

    /// What deleting an album's download removes on disk: its own folder under the library folder
    /// (the unpacked download, cover and extras included), or only its track files when they live
    /// elsewhere or share the folder with an album that keeps its files. `removing`: albums whose
    /// files go in the same pass.
    private func downloadFootprint(_ album: Album, owners: [String: Set<UUID>], removing: Set<UUID>) -> [URL] {
        guard album.isDownloaded, let tracks = album.localTracks else { return [] }
        var out: [URL] = [], seen = Set<String>()
        for t in tracks {
            if let f = Self.albumFolderName(t), owners[f, default: []].isSubset(of: removing) {
                if seen.insert(f).inserted { out.append(Self.libraryFolder.appendingPathComponent(f, isDirectory: true)) }
            } else {
                out.append(t)
            }
        }
        return out
    }

    /// What removing each album's download (on its own) deletes, keyed by album.
    func downloadFootprints(_ albums: [Album]) -> [UUID: [URL]] {
        let owners = folderOwners()
        var out: [UUID: [URL]] = [:]
        for a in albums { out[a.id] = downloadFootprint(a, owners: owners, removing: [a.id]) }
        return out
    }

    /// Bytes on disk an album's download takes (what removing it frees).
    func downloadedBytes(_ album: Album) -> Int64 { Self.bytesOnDisk(downloadFootprints([album])[album.id] ?? []) }

    nonisolated static func bytesOnDisk(_ urls: [URL]) -> Int64 {
        let keys: Set<URLResourceKey> = [.totalFileAllocatedSizeKey, .fileSizeKey, .isDirectoryKey]
        func size(_ u: URL) -> Int64 {
            let v = try? u.resourceValues(forKeys: keys)
            return Int64(v?.totalFileAllocatedSize ?? v?.fileSize ?? 0)
        }
        var total: Int64 = 0
        for u in urls {
            if (try? u.resourceValues(forKeys: keys))?.isDirectory == true {
                let e = FileManager.default.enumerator(at: u, includingPropertiesForKeys: Array(keys))
                while let f = e?.nextObject() as? URL { total += size(f) }
            } else {
                total += size(u)
            }
        }
        return total
    }

    /// Ask before removing one album's download (the confirmation shows the space it frees).
    func askRemoveDownload(_ album: Album) {
        guard album.isDownloaded else { return }
        removeDownloadAsk = RemoveDownloadAsk(albumIDs: [album.id], title: album.title,
                                              bytes: downloadedBytes(album))
    }

    /// Delete these albums' downloaded files and stop any download of them still running (single
    /// or batch). The albums stay in the library and stream again; Saved offline, the trip set
    /// and the album pages update at once. Returns the bytes freed.
    @discardableResult
    func removeDownloads(_ ids: Set<UUID>, notice: Bool = true) -> Int64 {
        guard !ids.isEmpty else { return 0 }
        for id in ids { downloadJobs[id]?.cancel() }
        BackgroundDownloads.shared.cancel(ids.intersection(BackgroundDownloads.shared.pendingAlbumIDs))
        let owners = folderOwners()
        var doomed: [URL] = [], removed: [UUID] = []
        for i in albums.indices where ids.contains(albums[i].id) {
            downloads[albums[i].id] = nil
            downloadProgressStore.set(albums[i].id, nil)
            guard albums[i].isDownloaded else { continue }
            doomed += downloadFootprint(albums[i], owners: owners, removing: ids)
            albums[i].localTracks = nil
            albums[i].format = "Bandcamp"
            removed.append(albums[i].id)
        }
        let freed = Self.bytesOnDisk(doomed)
        Self.discard(doomed)
        claimFromTrip(ids)   // out of the trip set too: nothing left for its clean-up to do
        if !removed.isEmpty { persist() }
        refreshTripProgress()
        refreshBatchStatus()
        // Re-point a queue that still holds these files at the streams (fetched if not cached).
        for id in removed {
            Task { [weak self] in
                // Looked up when the task runs: a Remove from Library has taken it out by then.
                guard let self, let album = self.album(id: id) else { return }
                let tracks = await self.resolveTracks(for: album)
                if !tracks.isEmpty { self.onDownloadRemoved?(id, tracks) }
            }
        }
        if notice, !removed.isEmpty {
            let size = ByteCountFormatter.string(fromByteCount: freed, countStyle: .file)
            showNotice(removed.count == 1 ? "Download removed — \(size) freed." : "\(removed.count) downloads removed — \(size) freed.")
        }
        return freed
    }

    /// Delete every download (leftovers of removed albums included) and stop unfinished ones.
    func removeAllDownloads() {
        if batchStatus.map({ !$0.phase.isFinal }) == true { cancelBatch() }
        let ids = Set(offlineAlbums.map(\.id)).union(downloadJobs.keys)
        removeDownloads(ids)
        removeOrphanedDownloads()
    }

    /// The folder Cabin downloads an album into, under the library folder.
    nonisolated static func downloadFolderName(artist: String, title: String) -> String {
        "\(safeName(artist)) - \(safeName(title))"
    }

    /// Download folder names of Bandcamp albums the user removed from the library, learned at
    /// each sync (from the collection, matched against the removed list).
    private static let removedFoldersKey = "cabin.removedDownloadFolders"
    static var removedDownloadFolderNames: Set<String> {
        get { Set(UserDefaults.standard.stringArray(forKey: removedFoldersKey) ?? []) }
        set { UserDefaults.standard.set(Array(newValue), forKey: removedFoldersKey) }
    }

    /// Leftover downloads: folders Cabin downloaded for Bandcamp albums since removed from the
    /// library (older builds' "Remove from library" left the files). Same rule as Yukon (#140) —
    /// deliberately narrow, when in doubt a folder stays:
    /// - a direct child of the library folder, never `Cloud`/`Imports` (Mac transfers, imports);
    /// - no album in the library has a file in it, and no library album would download into it;
    /// - its name is exactly where Cabin downloads a Bandcamp album you removed (learned at sync)
    ///   — an imported folder is only ever named after the folder you imported;
    /// - it looks like an unpacked Bandcamp download: no subfolders, at least one audio file,
    ///   and every audio file named the Bandcamp way ("<Artist> - <Album> - 01 …"), or one
    ///   "<Album>.flac" for a single.
    func orphanedDownloadFolders() -> [URL] {
        guard isConnected else { return [] }   // signed out: the Bandcamp albums are just away
        var keep = Set(folderOwners().keys)
        for a in albums { keep.insert(Self.downloadFolderName(artist: a.artist, title: a.title)) }
        return Self.findOrphanedDownloads(candidates: Self.removedDownloadFolderNames.subtracting(keep))
    }

    nonisolated private static func findOrphanedDownloads(candidates: Set<String>) -> [URL] {
        let fm = FileManager.default
        var out: [URL] = []
        for name in candidates where !["Cloud", "Imports", "", ".", ".."].contains(name) && !name.contains("/") {
            let dir = libraryFolder.appendingPathComponent(name, isDirectory: true)
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: dir.path, isDirectory: &isDir), isDir.boolValue,
                  let items = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.isDirectoryKey])
            else { continue }
            if items.contains(where: { (try? $0.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true }) { continue }
            let audio = items.filter { audioExtensions.contains($0.pathExtension.lowercased()) }
            guard !audio.isEmpty else { continue }
            let bandcampNamed = audio.allSatisfy { $0.lastPathComponent.hasPrefix(name + " - ") }
            let single = audio.count == 1 && name.hasSuffix(" - " + audio[0].deletingPathExtension().lastPathComponent)
            if bandcampNamed || single { out.append(dir) }
        }
        return out
    }

    /// Delete the leftover downloads of removed albums (see `orphanedDownloadFolders`).
    func removeOrphanedDownloads() {
        Self.discard(orphanedDownloadFolders())
    }

    /// The album waiting on the "Remove from Library?" confirmation (presented by the root view).
    @Published var removeFromLibraryAlbumID: UUID?

    /// Move the files out of the library right away (a rename — instant, and a re-download into
    /// the same folder can't race with it), then delete them in the background.
    nonisolated static func discard(_ urls: [URL]) {
        guard !urls.isEmpty else { return }
        let fm = FileManager.default
        let bin = fm.temporaryDirectory.appendingPathComponent("cabin-removed-\(UUID().uuidString)", isDirectory: true)
        try? fm.createDirectory(at: bin, withIntermediateDirectories: true)
        for (i, u) in urls.enumerated() {
            if (try? fm.moveItem(at: u, to: bin.appendingPathComponent("\(i)-\(u.lastPathComponent)"))) == nil {
                try? fm.removeItem(at: u)
            }
        }
        Task.detached(priority: .utility) { try? FileManager.default.removeItem(at: bin) }
    }

    // MARK: - Trip Mix (a smart playlist that downloads itself, sized in hours of music)

    /// Hours a Trip Mix can hold (the Pile control's range).
    static let tripMixHourRange = 1...24
    /// Fill rules: whole albums until the runtime reaches the target, up to this far over…
    static let tripMixOvershoot: TimeInterval = 15 * 60
    /// …and an album that would go further over than this is skipped for the next one.
    static let tripMixSkipOver: TimeInterval = 30 * 60
    /// Runtime assumed for one song when an album's tracklist isn't cached (library average).
    static let tripMixSongSeconds: TimeInterval = 224
    /// The gentle "Back from the trip?" reminder (never an automatic clear). Not confirmed by the
    /// user yet: keep them here, easy to change.
    static let tripMixRemindAfterLastPlay: TimeInterval = 3 * 86_400
    static let tripMixRemindAfterCreated: TimeInterval = 14 * 86_400
    static let tripMixSnooze: TimeInterval = 14 * 86_400

    private static let tripMixHoursKey = "cabin.tripMix.hours"
    private static let tripMixLegacyLengthKey = "cabin.tripMix.length"
    private static let tripMixOrderKey = "cabin.tripMix.order"
    private static let tripMixIntroKey = "cabin.tripMix.introSeen"
    private static let tripMixCreatedKey = "cabin.tripMix.created"
    private static let tripMixSnoozeKey = "cabin.tripMix.snoozedUntil"

    /// The Trip Mix's size in hours; nil = there's no Trip Mix (it exists only once added).
    /// Mixes made with the old lengths carry over: Weekend 6, Week 12, 2 Weeks 20, Always 12.
    @Published private(set) var tripMixHours: Int? = AppState.loadTripMixHours()
    /// The mix's albums in Cabin's order (the trip set itself is unordered).
    @Published private(set) var tripMixOrder: [UUID] =
        (UserDefaults.standard.stringArray(forKey: AppState.tripMixOrderKey) ?? []).compactMap(UUID.init(uuidString:))

    private static func loadTripMixHours() -> Int? {
        let d = UserDefaults.standard
        if d.object(forKey: tripMixHoursKey) != nil { return d.integer(forKey: tripMixHoursKey) }
        guard let legacy = d.string(forKey: tripMixLegacyLengthKey) else { return nil }
        let hours = ["weekend": 6, "week": 12, "twoWeeks": 20, "always": 12][legacy] ?? 12
        d.set(hours, forKey: tripMixHoursKey)
        d.removeObject(forKey: tripMixLegacyLengthKey)
        if d.object(forKey: tripMixCreatedKey) == nil { d.set(Date(), forKey: tripMixCreatedKey) }
        return hours
    }

    /// The first Add Trip Mix plays the intro; after that it opens the hours question directly.
    var tripMixIntroSeen: Bool {
        get { UserDefaults.standard.bool(forKey: Self.tripMixIntroKey) }
        set { UserDefaults.standard.set(newValue, forKey: Self.tripMixIntroKey); objectWillChange.send() }
    }

    private func saveTripMix(hours: Int?, order: [UUID]) {
        tripMixHours = hours
        tripMixOrder = order
        let d = UserDefaults.standard
        if let hours { d.set(hours, forKey: Self.tripMixHoursKey) } else {
            d.removeObject(forKey: Self.tripMixHoursKey)
            d.removeObject(forKey: Self.tripMixCreatedKey)
            d.removeObject(forKey: Self.tripMixSnoozeKey)
        }
        if order.isEmpty { d.removeObject(forKey: Self.tripMixOrderKey) } else { d.set(order.map(\.uuidString), forKey: Self.tripMixOrderKey) }
    }

    var hasTripMix: Bool { tripMixHours != nil }

    /// The mix's albums, in order: Cabin's picks still in the trip (an album you download or
    /// remove yourself leaves it).
    var tripMixAlbums: [Album] {
        tripMixOrder.filter(trip.contains).compactMap { album(id: $0) }
    }

    /// Real listens per album (one history read): "you love" vs "new to you".
    func albumPlayCounts() -> [UUID: Int] {
        var plays: [UUID: Int] = [:]
        for e in HistoryStore.load() where e.isRealListen { if let id = e.albumID { plays[id, default: 0] += 1 } }
        return plays
    }

    /// An album's runtime: its cached tracklist, else its track count × the average song.
    func tripRuntime(_ album: Album) -> TimeInterval {
        if let tracks = cachedTracks(for: album) {
            let total = tracks.reduce(0) { $0 + ($1.duration ?? 0) }
            if total > 0 { return total }
        }
        return Double(estimatedTrackCount(album)) * Self.tripMixSongSeconds
    }

    /// Whole albums from `pool`, in order, until their runtime reaches `seconds`: up to
    /// `tripMixOvershoot` over is fine; an album that would go more than `tripMixSkipOver` over
    /// is skipped; one in between is taken only if it lands closer to the target than stopping.
    func tripMixFill(_ pool: [Album], seconds: TimeInterval) -> [Album] {
        var out: [Album] = []
        var total: TimeInterval = 0
        for a in pool {
            if total >= seconds - 5 * 60 { break }
            let rt = tripRuntime(a)
            let after = total + rt
            if after <= seconds + Self.tripMixOvershoot {
                out.append(a); total = after
            } else if after <= seconds + Self.tripMixSkipOver, after - seconds < seconds - total {
                out.append(a); total = after
                break
            }
        }
        return out
    }

    /// Cabin's candidate order for a new or topped-up mix (mostly loved, a few new).
    func tripMixCandidates(excluding excluded: Set<UUID> = []) -> [Album] {
        tripPrepCandidates(count: 120, excluding: excluded)
    }

    /// What the mix would hold at `hours`: the current picks trimmed from the end, or topped up
    /// from `candidates` (the same rules `setTripMixHours` applies).
    func tripMixPreview(hours: Int, candidates: [Album]) -> [Album] {
        let target = TimeInterval(hours) * 3600
        var mix = tripMixAlbums
        var total = mix.reduce(0) { $0 + tripRuntime($1) }
        if total > target {
            while let last = mix.last, total - tripRuntime(last) >= target - Self.tripMixOvershoot, mix.count > 1 {
                total -= tripRuntime(last); mix.removeLast()
            }
            return mix
        }
        let taken = Set(mix.map(\.id))
        return mix + tripMixFill(candidates.filter { !taken.contains($0.id) }, seconds: target - total)
    }

    /// Add the Trip Mix: Cabin fills `hours` of music (mostly loved, a few new) and downloads it
    /// in the background as a trip. No end date: it stays until you clear it.
    func createTripMix(hours: Int) {
        let picks = tripMixFill(tripMixCandidates(), seconds: TimeInterval(hours) * 3600)
        saveTripMix(hours: hours, order: picks.map(\.id))
        UserDefaults.standard.set(Date(), forKey: Self.tripMixCreatedKey)
        tripMixIntroSeen = true
        TripMixTip.created = true
        guard !picks.isEmpty else { showNotice("Everything's already downloaded — you're trip-ready."); return }
        requestBatchDownload(picks, trip: true, ends: .distantFuture)
    }

    /// New hours: top up (new picks download) or trim from the end (Cabin's picks and their
    /// downloads only; your own downloads are never in the mix).
    func setTripMixHours(_ hours: Int) {
        guard let current = tripMixHours, current != hours else { return }
        let before = Set(tripMixAlbums.map(\.id))
        let next = tripMixPreview(hours: hours, candidates: tripMixCandidates(excluding: Set(tripMixOrder)))
        let nextIDs = Set(next.map(\.id))
        let dropped = before.subtracting(nextIDs)
        if !dropped.isEmpty { removeDownloads(dropped, notice: false) }
        saveTripMix(hours: hours, order: next.map(\.id))
        let added = next.filter { !before.contains($0.id) }
        if !added.isEmpty { requestBatchDownload(added, trip: true, ends: .distantFuture) }
    }

    /// Swap one pick for the next from the same group (loved stays loved, new stays new).
    func swapTripMixAlbum(_ id: UUID) {
        guard hasTripMix, let i = tripMixOrder.firstIndex(of: id) else { return }
        let plays = albumPlayCounts()
        let loved = (plays[id] ?? 0) > 0
        let pool = tripPrepCandidates(count: tripMixOrder.count + 30, excluding: Set(tripMixOrder))
        guard let next = pool.first(where: { ((plays[$0.id] ?? 0) > 0) == loved }) ?? pool.first else {
            showNotice("No other album to swap in.")
            return
        }
        removeDownloads([id], notice: false)
        var order = tripMixOrder
        order[i] = next.id
        saveTripMix(hours: tripMixHours, order: order)
        requestBatchDownload([next], trip: true, ends: .distantFuture)
    }

    /// Drop one pick (and its download, if Cabin made it for the trip).
    func removeTripMixAlbum(_ id: UUID) {
        removeDownloads([id], notice: false)
        saveTripMix(hours: tripMixHours, order: tripMixOrder.filter { $0 != id })
    }

    /// Bytes the mix's saved albums take (what Clear frees).
    func tripMixBytes() -> Int64 {
        downloadFootprints(tripAlbumsOnDevice).values.reduce(Int64(0)) { $0 + Self.bytesOnDisk($1) }
    }

    /// Back from the trip: clear what Cabin saved for it (`clearTrip`) and retire the mix —
    /// next time Cabin picks fresh. Also "Remove Trip Mix". Never runs on its own.
    func clearTripMix() {
        let freed = tripMixBytes()
        let n = clearTrip(notice: false)
        saveTripMix(hours: nil, order: [])
        if n > 0 {
            showNotice("Trip Mix cleared — \(ByteCountFormatter.string(fromByteCount: freed, countStyle: .file)) freed.")
        }
    }

    /// "Back from the trip?" is due: 3 days after the last Trip Mix play (once you've played
    /// from it), or 14 days after it was made — unless Keep snoozed it.
    func tripMixReminderDue(now: Date = Date()) -> Bool {
        guard hasTripMix, !tripMixAlbums.isEmpty else { return false }
        let d = UserDefaults.standard
        if let until = d.object(forKey: Self.tripMixSnoozeKey) as? Date, now < until { return false }
        let ids = Set(tripMixOrder)
        let lastPlay = HistoryStore.load().lazy.filter { $0.albumID.map(ids.contains) ?? false }.map(\.date).max()
        if let lastPlay, now.timeIntervalSince(lastPlay) >= Self.tripMixRemindAfterLastPlay { return true }
        if let made = d.object(forKey: Self.tripMixCreatedKey) as? Date,
           now.timeIntervalSince(made) >= Self.tripMixRemindAfterCreated { return true }
        return false
    }

    /// Keep: hide the reminder for a while.
    func snoozeTripMixReminder() {
        UserDefaults.standard.set(Date().addingTimeInterval(Self.tripMixSnooze), forKey: Self.tripMixSnoozeKey)
        objectWillChange.send()
    }

    // MARK: - Batch downloads (background session)

    /// A question before a batch starts, shown as a system alert (`BatchDownloadPrompts`).
    struct BatchDownloadAsk: Identifiable {
        enum Kind { case cellular, noSpace }
        let id = UUID()
        let kind: Kind
        let albums: [Album]
        let trip: Bool
        let ends: Date?
        let bytes: Int64
        /// Free space (noSpace) and how many of `albums`, from the front, fit in it.
        var freeBytes: Int64 = 0
        var fitting: Int = 0
        /// Nothing fits: how much more space the first album needs.
        var shortForOne: Int64 = 0
    }
    @Published var batchAsk: BatchDownloadAsk?

    /// Free space for the downloads (what the system would make available for them).
    nonisolated static func freeBytes() -> Int64? {
        let base = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
        return (try? base?.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]))?
            .volumeAvailableCapacityForImportantUsage
    }

    private func batchSizes(_ list: [Album]) -> [Int64] {
        list.map { downloadSizes[$0.id] ?? estimatedSizeBytes($0) }
    }

    /// Start a batch after the checks: not enough space → offer the ones that fit; on cellular →
    /// ask first (or wait for Wi-Fi). On Wi-Fi with room, it just starts.
    func requestBatchDownload(_ list: [Album], trip isTrip: Bool, ends: Date? = nil, spaceChecked: Bool = false) {
        let list = list.filter { $0.canDownload && downloads[$0.id] != .downloading }
        guard !list.isEmpty else { return }
        let sizes = batchSizes(list)
        let bytes = sizes.reduce(0, +)
        // The same budget the batch itself uses: sizes + one album's unzip overhead + a small
        // reserve for iOS. Whatever fits from the front can start.
        let reserve = BackgroundDownloads.batchReserve
        if !spaceChecked, let free = Self.freeBytes(), DownloadBudget.bytesNeeded(sizes, reserve: reserve) > free {
            let one = DownloadBudget.bytesNeeded([sizes[0]], reserve: reserve)
            batchAsk = BatchDownloadAsk(kind: .noSpace, albums: list, trip: isTrip, ends: ends, bytes: bytes,
                                        freeBytes: free,
                                        fitting: DownloadBudget.fittingCount(sizes, free: free, reserve: reserve),
                                        shortForOne: max(0, one - free))
            return
        }
        if isCellular {
            batchAsk = BatchDownloadAsk(kind: .cellular, albums: list, trip: isTrip, ends: ends, bytes: bytes)
            return
        }
        startBatch(list, trip: isTrip, ends: ends, allowCellular: false)
    }

    /// The user's answer to `batchAsk`.
    func answerBatchAsk(_ ask: BatchDownloadAsk, download: Bool, allowCellular: Bool = false) {
        batchAsk = nil
        guard download else { return }
        switch ask.kind {
        case .noSpace:
            let subset = Array(ask.albums.prefix(ask.fitting))
            guard !subset.isEmpty else { return }
            // The cellular question may follow: let this alert finish closing first.
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(400))
                self.requestBatchDownload(subset, trip: ask.trip, ends: ask.ends, spaceChecked: true)
            }
        case .cellular:
            startBatch(ask.albums, trip: ask.trip, ends: ask.ends, allowCellular: allowCellular)
        }
    }

    /// Queue albums on the background session. Trip picks join the trip set; anything else is
    /// the user's own download and leaves it.
    private func startBatch(_ list: [Album], trip isTrip: Bool, ends: Date?, allowCellular: Bool) {
        if isTrip {
            var t = trip
            t.add(list.map(\.id), alreadyDownloaded: Set(offlineAlbums.map(\.id)), ends: ends)
            saveTrip(t)
        } else {
            claimFromTrip(list.map(\.id))
        }
        // Listed size, else the same estimate the space check used (so the batch's own space
        // checks and "MB left" agree with it).
        let jobs = list.compactMap { a -> BatchDownloadJob? in
            guard let page = a.bandcampDownloadURL else { return nil }
            return BatchDownloadJob(id: a.id, pageURL: page, artist: a.artist, title: a.title,
                                    allowsCellular: allowCellular, isTrip: isTrip,
                                    expectedBytes: downloadSizes[a.id] ?? estimatedSizeBytes(a))
        }
        let artwork = Dictionary(list.compactMap { a in a.artworkURL.map { (a.id, $0) } }, uniquingKeysWith: { a, _ in a })
        // Trip picks carry their runtimes: the card and the Live Activity count hours saved.
        let runtimes = isTrip ? Dictionary(list.map { ($0.id, tripRuntime($0)) }, uniquingKeysWith: { a, _ in a }) : [:]
        for j in BackgroundDownloads.shared.enqueue(jobs, artwork: artwork, runtimes: runtimes) {
            downloads[j.id] = .downloading
            downloadProgressStore.set(j.id, DownloadProgress(received: 0, total: downloadSizes[j.id] ?? 0))
        }
        if isTrip { tripBatchActive = true }
        refreshTripProgress()
        if !allowCellular && isCellular {
            showNotice("Downloads will start on Wi-Fi.")
        }
    }

    /// The batch the Downloads progress card shows (nil = nothing running or left to dismiss).
    /// Album-level only; byte progress for the current album lives in `downloadProgressStore`.
    @Published private(set) var batchStatus: BackgroundDownloads.BatchStatus?

    /// QA (CABIN_TRIPMIX_CARD): a Trip Mix batch mid-download, for screenshots of the card.
    func qaSeedTripMix() {
        // Sample albums get fresh ids each launch: always re-seed (no downloads).
        let ids = albums.prefix(3).map(\.id)
        var t = trip
        t.add(ids, alreadyDownloaded: [], ends: .distantFuture)
        saveTrip(t)
        saveTripMix(hours: 2, order: ids)
    }

    func qaFakeTripBatch() {
        let mix = tripMixAlbums
        guard let first = mix.first else { return }
        batchStatus = .init(phase: .downloading, done: 0, total: mix.count, failed: 0, isTrip: true,
                            remainingIDs: Set(mix.map(\.id)), currentID: first.id,
                            currentTitle: first.title, currentArtist: first.artist, currentArtwork: first.artworkURL,
                            bytesLeft: 900_000_000, progress: 0.62, hoursText: "1.2 of 2 hours saved")
    }
    /// Settings ▸ Downloads opened from the Live Activity.
    @Published var downloadsOpen = false

    func refreshBatchStatus() {
        let s = BackgroundDownloads.shared.status
        if s != batchStatus { batchStatus = s }
    }

    /// Bytes still to fetch for the batch: listed (or estimated) sizes of the albums left, minus
    /// what the running ones already have.
    func batchBytesLeft(_ status: BackgroundDownloads.BatchStatus, progress: [UUID: DownloadProgress]) -> Int64 {
        status.remainingIDs.reduce(Int64(0)) { sum, id in
            let size = downloadSizes[id] ?? album(id: id).map(estimatedSizeBytes) ?? BackgroundDownloads.fallbackAlbumBytes
            return sum + max(0, size - (progress[id]?.received ?? 0))
        }
    }

    func pauseBatch() { BackgroundDownloads.shared.pause() }
    func resumeBatch() { BackgroundDownloads.shared.resume() }
    /// Held for space: check again. Returns how much more is still needed (nil once it's going).
    func retryBatchSpace() async -> Int64? {
        let short = await BackgroundDownloads.shared.retrySpace()
        refreshBatchStatus()
        return short
    }
    func dismissBatch() { BackgroundDownloads.shared.dismissFinished(); refreshBatchStatus() }
    /// Stop the rest of the batch; albums already saved stay.
    func cancelBatch() {
        for id in BackgroundDownloads.shared.cancelAll() {
            if downloads[id] == .downloading { downloads[id] = nil }
            downloadProgressStore.set(id, nil)
        }
        refreshTripProgress()
        refreshBatchStatus()
    }

    /// A trip batch is (or was, at launch) in flight — so its end gets a "trip-ready" notice.
    private var tripBatchActive = false

    /// `tripPrep` from the queue: done = trip albums on disk, total = those + still on the way.
    private func refreshTripProgress() {
        let pending = trip.albumIDs.intersection(BackgroundDownloads.shared.pendingAlbumIDs)
        if pending.isEmpty {
            if tripBatchActive {
                tripBatchActive = false
                tripPrep = nil
                let n = tripAlbumsOnDevice.count
                if n > 0 { showNotice("Trip-ready — \(n) album\(n == 1 ? "" : "s") saved offline.") }
            }
            return
        }
        tripBatchActive = true
        let done = tripAlbumsOnDevice.count
        let st = TripPrepState(done: done, total: done + pending.count)
        if tripPrep != st { tripPrep = st }
    }

    /// Wire up the background session at launch: show what's still downloading, pick up albums
    /// installed while the app was away, and carry on with the queue.
    private func attachBackgroundDownloads() {
        let bg = BackgroundDownloads.shared
        bg.delegate = self
        for id in bg.transferringAlbumIDs where downloads[id] == nil { downloads[id] = .downloading }
        // Albums deleted from the library meanwhile: stop downloading them.
        let known = Set(albums.map(\.id))
        bg.cancel(bg.pendingAlbumIDs.subtracting(known))
        bg.fillArtwork { [albumIndex] id in albumIndex[id]?.artworkURL }
        pickUpInstalledDownloads()
        if !trip.isEmpty && !trip.albumIDs.intersection(bg.pendingAlbumIDs).isEmpty { tripBatchActive = true }
        refreshTripProgress()
        refreshBatchStatus()
        bg.kick()
    }

    /// Move albums the background batch installed onto their files.
    private func pickUpInstalledDownloads() {
        let done = BackgroundDownloads.shared.takeInstalled()
        guard !done.isEmpty else { return }
        var picked = Set<UUID>()
        for d in done {
            picked.insert(d.albumID)
            guard let idx = albums.firstIndex(where: { $0.id == d.albumID }) else { continue }
            albums[idx].localTracks = d.files
            albums[idx].format = "FLAC (offline)"
            downloads[d.albumID] = .done
            downloadProgressStore.set(d.albumID, nil)
            onAlbumDownloaded?(d.albumID, d.files)
        }
        persist()
        BackgroundDownloads.shared.markPickedUp(picked)
    }

    // MARK: - Library health (local scan: missing files / no source)

    enum HealthState: Equatable {
        case idle
        case done([LibraryIssue])
    }
    @Published var health: HealthState = .idle

    /// Check every album for a playable source on disk. (The online "dead album" detector — which
    /// probes Bandcamp pages — isn't ported to iOS yet; this covers local/missing-source problems.)
    func scanLibraryHealth() {
        let fm = FileManager.default
        var issues: [LibraryIssue] = []
        for a in albums {
            let localMissing: Bool = {
                if let u = a.url, !fm.fileExists(atPath: u.path) { return true }
                if let ts = a.localTracks, ts.contains(where: { !fm.fileExists(atPath: $0.path) }) { return true }
                return false
            }()
            if a.source == .local {
                if a.url == nil && !a.hasLocalFiles {
                    issues.append(LibraryIssue(id: a.id, title: a.title, artist: a.artist, reason: "No audio file", canRedownload: false, kind: .noSource))
                } else if localMissing {
                    issues.append(LibraryIssue(id: a.id, title: a.title, artist: a.artist, reason: "Audio file missing on disk", canRedownload: false, kind: .missingFile))
                }
            } else {   // bandcamp
                if a.bandcampItemURL == nil && !a.hasLocalFiles {
                    issues.append(LibraryIssue(id: a.id, title: a.title, artist: a.artist, reason: "No streamable source", canRedownload: a.bandcampDownloadURL != nil, kind: .noSource))
                } else if a.hasLocalFiles && localMissing {
                    issues.append(LibraryIssue(id: a.id, title: a.title, artist: a.artist, reason: "Downloaded files missing on disk", canRedownload: a.bandcampDownloadURL != nil, kind: .missingFile))
                }
            }
        }
        health = .done(issues)
    }

    // MARK: - Radio (endless station over the user's own library)

    @Published var radioActive = false
    @Published var currentRadioLabel: String?
    @Published private(set) var currentRadioSeed: RadioSeed?
    @Published var radioStarting: RadioSeed?
    /// The Radio row's stations, recomputed from library + history by `refreshRadioSuggestions`.
    @Published private(set) var radioSuggestions: [RadioSuggestion] = []
    /// False until the first refresh lands, so the row doesn't flash its empty-state card.
    @Published private(set) var radioSuggestionsLoaded = false
    /// One station per place with enough albums, for the All Stations screen.
    @Published private(set) var placeStations: [RadioSuggestion] = []
    @Published var savedRadios: [SavedRadio] = SavedRadioStore.load()
    private var radioRefilling = false
    /// Tracks the current station queued — anything else playing means the station has ended.
    private var radioTrackIDs: Set<UUID> = []
    private var radioGeneration = 0
    lazy var radio = RadioStation(
        library: { [weak self] in self?.albums ?? [] },
        resolve: { [weak self] album in await self?.resolveTracks(for: album) ?? [] },
        history: { HistoryStore.load() }
    )

    /// Start an endless station seeded from an album (optionally a specific track within it).
    func startRadio(album: Album, track: Track? = nil, on player: PlayerEngine) {
        startRadio(seeds: [album], seedTrack: track, nowPlayingID: track == nil ? album.id : nil,
                   seed: .album(title: album.title, artist: album.artist),
                   label: album.artist.isEmpty ? album.title : album.artist, on: player)
    }

    /// Start a station seeded from a whole artist's catalogue.
    func startRadioForArtist(_ name: String, on player: PlayerEngine) {
        let seeds = albums.filter { $0.isPlayable && $0.artist.caseInsensitiveCompare(name) == .orderedSame }
        guard !seeds.isEmpty else { showNotice("No playable music by \(name)."); return }
        startRadio(seeds: seeds, seed: .artist(name), label: name, on: player)
    }

    /// Start an endless station from one spot on the collection map. With enough albums it stays
    /// inside the place; a place with only one or two lets the station drift to similar records.
    func startRadioForPlace(_ name: String, albums placeAlbums: [Album], on player: PlayerEngine) {
        var seen = Set<UUID>()
        let seeds = placeAlbums.compactMap { a -> Album? in
            let owned = a.isPlayable ? a : libraryAlbum(forBandcampURL: a.bandcampItemURL)
            guard let owned, owned.isPlayable, seen.insert(owned.id).inserted else { return nil }
            return owned
        }
        guard !seeds.isEmpty else { showNotice("No playable music from \(name)."); return }
        let restrict: ((Album) -> Bool)? = seeds.count >= RadioPools.minPool ? { seen.contains($0.id) } : nil
        startRadio(seeds: Array(seeds.shuffled().prefix(4)), restrictTo: restrict,
                   seed: .place(name), label: name, on: player)
    }

    /// Start a history station (rediscovery, never played, heavy rotation, a year ago). History is
    /// read off-main; the station then plays only from inside its pool.
    private func startHistoryStation(_ seed: RadioSeed, on player: PlayerEngine) {
        radioGeneration &+= 1; radioRefilling = false
        let generation = radioGeneration
        radioStarting = seed
        Task {
            let history = await Task.detached { HistoryStore.load() }.value
            guard generation == radioGeneration else { return }
            let playable = albums.filter(\.isPlayable)
            let pool: [Album]
            switch seed {
            case .rediscovery: pool = RadioPools.rediscovery(playable, RadioPools.stats(history))
            case .neverPlayed: pool = RadioPools.neverPlayed(playable, RadioPools.stats(history))
            case .heavyRotation: pool = RadioPools.heavyRotation(playable, history: history)
            case .lastYear: pool = RadioPools.lastYear(playable, history: history)
            default: pool = []
            }
            guard !pool.isEmpty else {
                radioStarting = nil
                switch seed {
                case .rediscovery: showNotice("Nothing to rediscover — everything's had a spin lately.")
                case .neverPlayed: showNotice("You've played everything you own.")
                case .lastYear: showNotice("No listening history from a year ago.")
                default: showNotice("Play some music first.")
                }
                return
            }
            let ids = Set(pool.map(\.id))
            startRadio(seeds: Array(pool.prefix(8).shuffled().prefix(4)), restrictTo: { ids.contains($0.id) },
                       generation: generation, seed: seed, label: seed.kindLabel, on: player)
        }
    }

    /// Shared radio launcher: reset any current station, build the opening tracks, play.
    private func startRadio(seeds: [Album], seedTrack: Track? = nil, nowPlayingID: UUID? = nil,
                            restrictTo: ((Album) -> Bool)? = nil, artistBoost: [String: Double] = [:],
                            generation: Int? = nil, seed: RadioSeed, label: String, on player: PlayerEngine) {
        if generation == nil { radioGeneration &+= 1; radioRefilling = false }
        let generation = generation ?? radioGeneration
        if generation == radioGeneration { radioStarting = seed }
        Task {
            let opening = await radio.start(seeds: seeds, seedTrack: seedTrack,
                                            restrictTo: restrictTo, artistBoost: artistBoost)
            guard generation == radioGeneration else { return }
            radioStarting = nil
            guard !opening.isEmpty else { showNotice("Couldn't start radio."); return }
            nowPlayingAlbumID = nowPlayingID
            radioActive = true
            currentRadioSeed = seed
            currentRadioLabel = label
            radioTrackIDs = Set(opening.map(\.id))
            player.play(opening)
            showNotice("Radio: \(label)")
        }
    }

    func stopRadio(on player: PlayerEngine? = nil) {
        radioStarting = nil
        guard radioActive else { return }
        radioGeneration &+= 1
        radioRefilling = false
        radioActive = false
        currentRadioSeed = nil
        currentRadioLabel = nil
        radioTrackIDs = []
        radio.stop()
    }

    /// Called as the playhead advances — refills the station before the queue runs dry.
    func radioTopUpIfNeeded(on player: PlayerEngine) {
        guard radioActive else { return }
        // The station hands over the moment something else plays (an album, a playlist…): if the
        // current track isn't one the station queued, stop it — otherwise it kept appending radio
        // picks to every album played afterwards and the station stayed "ON AIR" forever.
        if let cur = player.current, !radioTrackIDs.contains(cur.id) { stopRadio(on: player); return }
        guard !radioRefilling else { return }
        guard player.queue.count - player.index <= 5 else { return }
        radioRefilling = true
        let generation = radioGeneration
        Task {
            let more = await radio.topUp()
            guard generation == radioGeneration else { return }
            radioRefilling = false
            if radioActive, !more.isEmpty {
                radioTrackIDs.formUnion(more.map(\.id))
                player.addToQueue(more)
            }
        }
    }

    // MARK: Saved radio stations

    func persistRadios() { SavedRadioStore.save(savedRadios) }

    var isCurrentRadioSaved: Bool { currentRadioSeed.map(isStationSaved) ?? false }

    func isStationSaved(_ seed: RadioSeed) -> Bool { savedRadios.contains { $0.seed == seed } }

    func saveCurrentRadio() {
        guard let seed = currentRadioSeed, let name = currentRadioLabel else { return }
        saveStation(seed, name: name)
    }

    func saveStation(_ seed: RadioSeed, name: String) {
        guard !isStationSaved(seed) else { showNotice("Already saved"); return }
        withAnimation(Motion.settle) { savedRadios.insert(SavedRadio(name: name, seed: seed), at: 0) }
        Haptics.success()
        persistRadios()
        showNotice("Saved “\(name)” to Radio")
    }

    func deleteSavedRadio(_ id: UUID) {
        savedRadios.removeAll { $0.id == id }
        persistRadios()
    }

    /// A representative library album for an album/artist station seed.
    private func radioSeedAlbum(for seed: RadioSeed) -> Album? {
        func withArt(_ list: [Album]) -> Album? { list.first { $0.artwork != nil || $0.artworkURL != nil } ?? list.first }
        func byArtist(_ name: String) -> [Album] { albums.filter { $0.artist.caseInsensitiveCompare(name) == .orderedSame } }
        switch seed {
        case .artist(let name): return withArt(byArtist(name))
        case .album(let title, let artist):
            let t = title.lowercased()
            return albums.first { $0.artist.caseInsensitiveCompare(artist) == .orderedSame && $0.title.lowercased() == t }
                ?? withArt(byArtist(artist))
        default: return nil
        }
    }

    /// Playable owned albums whose artist origin resolves to `name` — the pool behind a place station.
    private func albumsLocated(at name: String) -> [Album] {
        let store = ArtistLocationStore.shared
        return albums.filter { $0.isPlayable && store.location(forArtist: $0.artist) == name }
    }

    /// Play any station from its seed — the Radio row, All Stations, and saved stations all land
    /// here. Regenerates fresh from the current library each time.
    func startStation(_ seed: RadioSeed, on player: PlayerEngine) {
        switch seed {
        case .mood: startLibraryRadio(on: player)
        case .artist(let name): startRadioForArtist(name, on: player)
        case .album(_, let artist):
            if let a = radioSeedAlbum(for: seed) { startRadio(album: a, on: player) }
            else { startRadioForArtist(artist, on: player) }
        case .place(let name):
            let here = albumsLocated(at: name)
            if here.isEmpty { showNotice("No music from \(name) in your library anymore.") }
            else { startRadioForPlace(name, albums: here, on: player) }
        case .rediscovery, .neverPlayed, .heavyRotation, .lastYear:
            startHistoryStation(seed, on: player)
        }
    }

    func playSavedRadio(_ saved: SavedRadio, on player: PlayerEngine) { startStation(saved.seed, on: player) }

    /// Covers for a saved station's tile: the live suggestion's when there is one, else its seed album.
    func stationCovers(for seed: RadioSeed) -> [Album] {
        if let s = (radioSuggestions + placeStations).first(where: { $0.seed == seed }) { return s.covers }
        return radioSeedAlbum(for: seed).map { [$0] } ?? []
    }

    /// Recompute the Radio row from the library + listening history (history is read off-main).
    /// Every station is built on something you can check: your last album, your most-played
    /// artist, history windows, or where the artists are from. Pools under `minPool` aren't offered.
    func refreshRadioSuggestions() async {
        let history = await Task.detached { HistoryStore.load() }.value
        let playable = albums.filter(\.isPlayable)
        let byID = Dictionary(playable.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let stats = RadioPools.stats(history)
        let now = Date()
        var out: [RadioSuggestion] = []
        func plural(_ n: Int) -> String { "\(n) album\(n == 1 ? "" : "s")" }

        // More like the album you played last.
        let lastAlbum = history.reversed().first { $0.isRealListen && $0.albumID.flatMap { byID[$0] } != nil }
            .flatMap { $0.albumID.flatMap { byID[$0] } }
        if let a = lastAlbum {
            out.append(RadioSuggestion(seed: .album(title: a.title, artist: a.artist), title: "More like \(a.title)",
                                       subtitle: "Your last album · similar artists, labels, tags",
                                       covers: [a]))
        }
        let rediscover = RadioPools.rediscovery(playable, stats, now: now)
        if rediscover.count >= RadioPools.minPool {
            out.append(RadioSuggestion(seed: .rediscovery, title: "Rediscovery",
                                       subtitle: "\(plural(rediscover.count)) not played in 3+ months",
                                       covers: Array(rediscover.prefix(4))))
        }
        let unheard = RadioPools.neverPlayed(playable, stats)
        if unheard.count >= RadioPools.minPool {
            out.append(RadioSuggestion(seed: .neverPlayed, title: "Never played",
                                       subtitle: "\(plural(unheard.count)) you haven't heard yet",
                                       covers: Array(unheard.prefix(4))))
        }
        let heavy = RadioPools.heavyRotation(playable, history: history, now: now)
        if heavy.count >= RadioPools.minPool {
            out.append(RadioSuggestion(seed: .heavyRotation, title: "Heavy rotation",
                                       subtitle: "Your most-played, last 30 days",
                                       covers: Array(heavy.prefix(4))))
        }
        let yearAgo = RadioPools.lastYear(playable, history: history, now: now)
        if yearAgo.count >= RadioPools.minPool {
            out.append(RadioSuggestion(seed: .lastYear, title: RadioPools.lastYearTitle(now: now),
                                       subtitle: "What you played a year ago",
                                       covers: Array(yearAgo.prefix(4))))
        }
        // Places: every artist origin with enough albums, biggest first; the top one joins the row.
        let store = ArtistLocationStore.shared
        var byPlace: [String: [Album]] = [:]
        for a in playable { if let loc = store.location(forArtist: a.artist) { byPlace[loc, default: []].append(a) } }
        let places = byPlace.filter { $0.value.count >= RadioPools.minPool }
            .sorted { $0.value.count != $1.value.count ? $0.value.count > $1.value.count : $0.key < $1.key }
            .map { name, list in
                RadioSuggestion(seed: .place(name),
                                title: "From \(name.components(separatedBy: ",").first ?? name)",
                                subtitle: "\(plural(list.count)) by artists from \(name)",
                                covers: Array(list.prefix(4)))
            }
        if let top = places.first { out.append(top) }
        // Your most-played artist over the last 3 months (other than the last album's).
        var artistPlays: [String: (name: String, n: Int)] = [:]
        for e in history where e.isRealListen && now.timeIntervalSince(e.date) <= 90 * 86_400 {
            guard let a = e.albumID.flatMap({ byID[$0] }) else { continue }
            artistPlays[a.artist.lowercased(), default: (a.artist, 0)].n += 1
        }
        if let top = artistPlays.filter({ $0.key != lastAlbum?.artist.lowercased() }).max(by: { $0.value.n < $1.value.n })?.value {
            let theirs = playable.filter { $0.artist.caseInsensitiveCompare(top.name) == .orderedSame }
            out.append(RadioSuggestion(seed: .artist(top.name), title: "\(top.name) radio",
                                       subtitle: "Your most-played artist lately",
                                       covers: Array(theirs.prefix(4))))
        }
        radioSuggestions = out
        placeStations = places
        radioSuggestionsLoaded = true
    }

    /// A streamable, non-persisted `Album` built from a friend's collection item.
    /// The artist's Bandcamp discography as external (not-owned) albums, for the artist page when
    /// the user owns nothing by them. Any release already in the library is dropped (it's shown in
    /// the owned grid instead). Best-effort; returns [] without a session or on failure.
    func artistDiscography(fromItemURL url: String, artist: String) async -> [Album] {
        guard let identity else { return [] }
        let releases = await BandcampClient(identity: identity).discography(fromItemURL: url)
        let ownedURLs = Set(albums.compactMap { $0.bandcampItemURL.map(Self.normalizeBCURL) })
        return releases.compactMap { r in
            guard !ownedURLs.contains(Self.normalizeBCURL(r.url)) else { return nil }
            var a = Album(title: r.title, artist: artist, year: "", format: "Bandcamp",
                          lossless: false, g0: 0.3, g1: 0.08)
            a.source = .bandcamp
            a.bandcampItemURL = r.url
            a.artworkURL = r.artURL.flatMap { URL(string: $0) }
            return a
        }
    }

    func friendAlbum(from item: BCItem) -> Album {
        var a = Album(title: item.title, artist: item.artist, year: "", format: "Bandcamp",
                      lossless: false, g0: 0.3, g1: 0.08)
        a.source = .bandcamp
        a.artworkURL = item.artworkURL
        a.bandcampItemURL = item.itemURL
        a.friendReview = item.review
        return a
    }

    // MARK: Friends who own an album (the macaron badge)

    func owners(of album: Album) -> [Friend] { ownersByAlbumID[album.id] ?? [] }

    /// Friends who own the album at a given Bandcamp URL — for non-library albums (wishlist,
    /// friends' picks) whose local id won't match `ownersByAlbumID`.
    func owners(forBandcampURL url: String?) -> [Friend] {
        guard let url, !url.isEmpty else { return [] }
        return friendOwners[Self.normalizeBCURL(url)] ?? []
    }

    func libraryAlbum(forBandcampURL url: String?) -> Album? {
        guard let url, !url.isEmpty else { return nil }
        return bandcampURLIndex[Self.normalizeBCURL(url)]   // O(1); was a scan + normalise per album
    }

    nonisolated static func normalizeBCURL(_ s: String) -> String {
        var t = s.lowercased()
        if let q = t.firstIndex(of: "?") { t = String(t[..<q]) }
        if let h = t.firstIndex(of: "#") { t = String(t[..<h]) }
        while t.hasSuffix("/") { t.removeLast() }
        return t
    }
    nonisolated static func taKey(_ title: String, _ artist: String) -> String {
        "\(title)\u{1}\(artist)".lowercased()
    }

    private func rebuildOwners() {
        guard !friendOwners.isEmpty else { ownersByAlbumID = [:]; return }
        var byID: [UUID: [Friend]] = [:]
        for a in albums {
            guard let url = a.bandcampItemURL else { continue }
            if let fs = friendOwners[Self.normalizeBCURL(url)], !fs.isEmpty { byID[a.id] = fs }
        }
        ownersByAlbumID = byID
    }

    /// Scan each followed friend's collection and record which of your Bandcamp albums they own.
    /// 24h disk cache for instant badges; pages a bounded number per friend; reveals progressively.
    func buildFriendOwnership(force: Bool = false) async {
        if let snap = FriendOwnersCache.load() {
            friendOwners = snap.index
            rebuildOwners()
            if !force, Date().timeIntervalSince(snap.date) < FriendOwnersCache.ttl { return }
        }
        guard let identity else { return }
        await syncFriends()
        guard !friends.isEmpty else { return }
        var mineByURL: [String: Bool] = [:]
        var mineByTA: [String: String] = [:]   // taKey → normalized URL of my album
        for a in albums where a.source == .bandcamp {
            guard let u = a.bandcampItemURL else { continue }
            let k = Self.normalizeBCURL(u)
            mineByURL[k] = true
            mineByTA[Self.taKey(a.title, a.artist)] = k
        }
        guard !mineByURL.isEmpty || !mineByTA.isEmpty else { return }
        let client = BandcampClient(identity: identity)
        var index: [String: [Friend]] = [:]
        for friend in friends {
            if Task.isCancelled { break }
            var token: String? = nil
            for _ in 0..<8 {   // bounded pages per friend
                guard let page = try? await client.collectionPage(fanID: friend.id, olderThan: token, count: 50)
                else { break }
                for bc in page.items {
                    var matchKey: String? = nil
                    if let u = bc.itemURL, mineByURL[Self.normalizeBCURL(u)] == true {
                        matchKey = Self.normalizeBCURL(u)
                    } else if let k = mineByTA[Self.taKey(bc.title, bc.artist)] {
                        matchKey = k
                    }
                    if let matchKey, !(index[matchKey]?.contains(friend) ?? false) {
                        index[matchKey, default: []].append(friend)
                    }
                }
                token = page.next
                if token == nil { break }
            }
            friendOwners = index
            rebuildOwners()   // progressive reveal after each friend
        }
        FriendOwnersCache.save(index)
    }

    /// Resolve each not-yet-known artist's place of origin (MusicBrainz) into the persistent
    /// `ArtistLocationStore`, for the collection map. Rate-limited & cancellation-safe; `onResolved`
    /// fires per hit so geocoding can start immediately.
    func resolveArtistLocations(for source: [Album], onResolved: (String) async -> Void = { _ in }) async {
        let store = ArtistLocationStore.shared
        let artists = Set(source.map { $0.artist.trimmingCharacters(in: .whitespaces) })
            .filter { !$0.isEmpty && !store.resolved($0) }
        guard !artists.isEmpty else { return }
        var processed = 0
        for artist in artists {
            if Task.isCancelled { break }
            let area = await MetadataService.artistArea(artist)
            store.store(area ?? "", for: artist)
            if let area, !area.isEmpty { await onResolved(area) }
            processed += 1
            if processed % 10 == 0 { store.save() }
        }
        store.save()
    }

    /// Session cache of resolved Bandcamp tracklists, so re-opening an album is instant
    /// instead of re-fetching the page from Bandcamp every time.
    private var trackCache: [UUID: [Track]] = [:]

    /// Synchronously returns already-resolved tracks for an album, if we have them —
    /// lets the album screen render its tracklist with no loading flash on revisit.
    func cachedTracks(for album: Album) -> [Track]? {
        if let locals = album.localTracks, !locals.isEmpty {
            return locals.enumerated().map { i, fileURL in
                Track(title: FilenameCleaner.trackTitle(fileURL.deletingPathExtension().lastPathComponent),
                      artist: album.artist, streamURL: fileURL,
                      artworkURL: album.artworkURL, albumID: album.id, trackIndex: i, g0: album.g0, g1: album.g1)
            }
        }
        if let url = album.url {
            return [Track(title: album.title, artist: album.artist, streamURL: url,
                          artworkData: album.artworkData, albumID: album.id, trackIndex: 0, g0: album.g0, g1: album.g1)]
        }
        return trackCache[album.id]
    }

    /// Library search's songs: tracks we already know (imported files, and the tracklists of
    /// albums whose Bandcamp page has been loaded — persisted across launches) whose title
    /// matches. No network: it searches only what's on this phone.
    func librarySongs(matching query: String, limit: Int = 40) -> [(album: Album, index: Int, track: Track)] {
        let q = query.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { return [] }
        var out: [(album: Album, index: Int, track: Track)] = []
        var seen = Set<String>()
        for album in albums where seen.insert(album.dedupeKey).inserted {
            let tracks: [Track]
            if let locals = album.localTracks, !locals.isEmpty, let t = cachedTracks(for: album) { tracks = t }
            else if let t = trackCache[album.id] { tracks = t }
            else { continue }
            for (i, t) in tracks.enumerated() where t.title.localizedCaseInsensitiveContains(q) {
                out.append((album, i, t))
                if out.count >= limit { return out }
            }
        }
        return out
    }

    /// Record an album's pre-order state. When a pre-order turns into a release, say so — the
    /// full album is now playable and downloadable.
    func updatePreorder(_ id: UUID, _ preorder: Preorder?) {
        guard let i = albums.firstIndex(where: { $0.id == id }), albums[i].preorder != preorder else { return }
        let wasPreorder = albums[i].preorder != nil
        albums[i].preorder = preorder
        persist()
        if wasPreorder, preorder == nil {
            showNotice("“\(albums[i].title)” is out — the full album is now available.")
        }
    }

    private static let preorderScanKey = "cabin.preorderScan.v1"
    private var preorderScanRunning = false

    /// Quietly checks album pages for pre-order state, so the library can flag pre-orders before
    /// you open them: once over recent purchases (pre-orders are recent buys), and on every run
    /// for known pre-orders past their release date (to pick up the full album). One page every
    /// ~2 s — well under Bandcamp's rate limit; stops on a dead session.
    func scanPreorders() async {
        guard let identity, !preorderScanRunning else { return }
        preorderScanRunning = true
        defer { preorderScanRunning = false }
        let firstPass = !UserDefaults.standard.bool(forKey: Self.preorderScanKey)
        let cutoff = Date().addingTimeInterval(-180 * 86_400)
        let targets = albums.filter { a in
            a.source == .bandcamp && a.bandcampItemURL != nil
                && ((a.preorder?.isOutByNow ?? false)
                    || (firstPass && (a.dateAdded ?? .distantPast) > cutoff))
        }.map(\.id)
        let client = BandcampClient(identity: identity)
        var completed = true
        for id in targets {
            guard self.identity == identity else { completed = false; break }
            guard let album = self.album(id: id), let url = album.bandcampItemURL else { continue }
            do {
                let page = try await client.tracksAndPreorder(forItemURL: url)
                updatePreorder(id, page.preorder)
            } catch BandcampError.notAuthenticated {
                completed = false; break
            } catch {
                // odd/removed page: skip it
            }
            try? await Task.sleep(nanoseconds: 2_000_000_000)
        }
        if completed { UserDefaults.standard.set(true, forKey: Self.preorderScanKey) }
    }

    func resolveTracks(for album: Album) async -> [Track] {
        // A disk-hydrated (stale) page has expired stream URLs — re-resolve before playing it.
        // (A pre-order past its release date skips the cache too: fetch the full album now.)
        let releasedPreorder = album.preorder?.isOutByNow ?? false
        if !stalePageIDs.contains(album.id), !releasedPreorder, let cached = cachedTracks(for: album) { return cached }
        if album.source == .bandcamp, let identity, let itemURL = album.bandcampItemURL {
            do {
                let page = try await BandcampClient(identity: identity).tracksAndPreorder(forItemURL: itemURL)
                var tracks = page.tracks
                if ownsAlbum(album) { updatePreorder(album.id, page.preorder) }
                let preview = !ownsAlbum(album)
                for i in tracks.indices {
                    tracks[i].albumID = album.id; tracks[i].trackIndex = i
                    tracks[i].isPreview = preview
                    tracks[i].previewSourceURL = preview ? album.bandcampItemURL : nil
                    // Carry the album cover so Now Playing / mini-player show the right art even
                    // when the album isn't in the library (friend previews have no local artwork).
                    if tracks[i].artworkURL == nil { tracks[i].artworkURL = album.artworkURL }
                }
                trackCache[album.id] = tracks
                stalePageIDs.remove(album.id)
                persistAlbumPage(album, tracks: tracks, extras: extrasCache[album.id] ?? BandcampClient.Extras())
                return tracks
            } catch {
                // Passive helper: called for track lists, radio, friend albums and ownership too —
                // so don't pop a global banner on a generic failure (it fired spuriously while a
                // song was already playing). Only a dead session is worth surfacing here.
                NSLog("Bandcamp track resolve failed: \(logSafe(error))")
                // Only your OWN album's page refusing you means the session is dead — a friend's or
                // wishlist album can 403 on its own.
                if case BandcampError.notAuthenticated = error, ownsAlbum(album) {
                    sessionExpired()
                }
                return cachedTracks(for: album) ?? []   // fall back to stale display tracks if any
            }
        }
        return cachedTracks(for: album) ?? []
    }

    /// Album presentation Extras, cached across opens (mirrors `trackCache` — was refetched on
    /// every open even though the tracklist came back instantly from cache).
    private var extrasCache: [UUID: BandcampClient.Extras] = [:]
    func cachedExtras(for album: Album) -> BandcampClient.Extras? { extrasCache[album.id] }
    /// True when the album's cached tracks came from disk (stream URLs may have expired) — the
    /// detail view shows them instantly but should refresh in the background before playback.
    func isStalePage(_ album: Album) -> Bool { stalePageIDs.contains(album.id) }

    /// Warm the album page (tracks + Extras) in the background — e.g. for the album the library
    /// wheel is currently centred on — so opening it is instant. No-op if already cached or
    /// in flight, or not a Bandcamp album.
    private var prefetchingPages: Set<UUID> = []
    func prefetchAlbumPage(_ album: Album?) {
        guard let album, album.source == .bandcamp, identity != nil, album.bandcampItemURL != nil else { return }
        // Warm if not cached yet, OR if only a stale disk copy exists (refresh its stream URLs).
        let warm = cachedTracks(for: album) != nil && cachedExtras(for: album) != nil && !stalePageIDs.contains(album.id)
        if warm { return }
        guard prefetchingPages.insert(album.id).inserted else { return }                  // already fetching
        Task {
            _ = await resolveAlbumPage(for: album)
            prefetchingPages.remove(album.id)
        }
    }

    /// Resolve the album detail page in ONE network fetch: tracks *and* Extras. Uses the caches
    /// when present (a reopen hits neither the network nor the old double download), otherwise
    /// fetches the page a single time and populates both `trackCache` and `extrasCache`.
    func resolveAlbumPage(for album: Album) async -> (tracks: [Track], extras: BandcampClient.Extras) {
        let tracks = cachedTracks(for: album)
        let extras = extrasCache[album.id]
        // Fully cached AND session-fresh → no fetch. A stale (disk-hydrated) page still fetches to
        // refresh its stream URLs, but its display already showed instantly from the cache.
        let releasedPreorder = album.preorder?.isOutByNow ?? false
        if !stalePageIDs.contains(album.id), !releasedPreorder, let tracks, let extras { return (tracks, extras) }
        guard album.source == .bandcamp, let identity, let itemURL = album.bandcampItemURL else {
            return (tracks ?? [], extras ?? BandcampClient.Extras())
        }
        do {
            var page = try await BandcampClient(identity: identity).albumPage(forItemURL: itemURL)
            let preview = !ownsAlbum(album)
            for i in page.tracks.indices {
                page.tracks[i].albumID = album.id; page.tracks[i].trackIndex = i
                page.tracks[i].isPreview = preview
                page.tracks[i].previewSourceURL = preview ? album.bandcampItemURL : nil
                if page.tracks[i].artworkURL == nil { page.tracks[i].artworkURL = album.artworkURL }
            }
            if !page.tracks.isEmpty { trackCache[album.id] = page.tracks }
            extrasCache[album.id] = page.extras
            stalePageIDs.remove(album.id)
            if !preview {
                updatePreorder(album.id, page.preorder)
                absorbPageFacts(album.id, page.extras)
            }
            persistAlbumPage(album, tracks: page.tracks, extras: page.extras)
            return (cachedTracks(for: album) ?? page.tracks, page.extras)
        } catch {
            NSLog("Bandcamp album page resolve failed: \(logSafe(error))")
            if case BandcampError.notAuthenticated = error, ownsAlbum(album) {
                sessionExpired()
            }
            return (tracks ?? [], extras ?? BandcampClient.Extras())
        }
    }

    // MARK: - Bandcamp download (lossless, offline)

    /// Look up an album's download size on its Bandcamp download page (once), for "Download · 412 MB".
    func fetchDownloadSize(_ album: Album) async {
        guard downloadSizes[album.id] == nil, isOnline, let identity, let page = album.bandcampDownloadURL else { return }
        if let bytes = try? await BandcampClient(identity: identity).downloadSize(pageURL: page) {
            downloadSizes[album.id] = bytes
        }
    }

    /// One album, the user's own choice: a foreground download with live progress (the callers
    /// ask about cellular first). If Cabin had picked it for a trip, it's the user's now.
    /// One album, on the background session like Download All: it keeps going when the phone
    /// locks, shows the progress card and the Lock Screen Live Activity, and its space check holds
    /// it (with the reason) instead of failing. Callers have already asked about cellular.
    func download(_ album: Album) {
        guard album.canDownload, downloads[album.id] != .downloading else { return }
        startBatch([album], trip: false, ends: nil, allowCellular: true)
    }

    /// Download every not-yet-downloaded Bandcamp album — as a background batch, after the
    /// space and cellular checks (`requestBatchDownload`).
    func downloadAll() {
        requestBatchDownload(albums.filter { $0.canDownload }, trip: false)
    }

    private func downloadOne(_ album: Album) async {
        guard let identity, let page = album.bandcampDownloadURL,
              downloads[album.id] != .downloading else { return }
        downloads[album.id] = .downloading
        let id = album.id
        let store = downloadProgressStore
        store.set(id, DownloadProgress(received: 0, total: downloadSizes[id] ?? 0))
        defer { store.set(id, nil) }
        var running: Task<[URL], Error>?
        do {
            let job = Task { try await Self.performDownload(identity: identity, pageURL: page,
                                                       artist: album.artist, title: album.title,
                                                       size: { [weak self] bytes in
                Task { @MainActor in if self?.downloadSizes[id] == nil { self?.downloadSizes[id] = bytes } }
            }, progress: { [weak self] got, total in
                Task { @MainActor in
                    guard let self, self.downloads[id] == .downloading else { return }
                    // No Content-Length: fall back to the size Bandcamp listed; neither → 0 (unknown).
                    let t = total > 0 ? total : (self.downloadSizes[id] ?? 0)
                    let old = store.progress[id]
                    // Publish in ~0.5 % steps (or every 256 KB when the total is unknown), at most
                    // ~10 times a second; the first bytes and the last always show.
                    let step = t > 0 ? Double(t) * 0.005 : 262_144
                    let first = old == nil || old?.received == 0, last = t > 0 && got >= t
                    if first || last || (abs(Double(got - (old?.received ?? 0))) >= step && store.mayPublish(id)) {
                        self.progressPublishes += 1
                        store.set(id, DownloadProgress(received: got, total: t))
                    }
                }
            }) }
            running = job
            downloadJobs[id] = job
            defer { downloadJobs[id] = nil }
            let files = try await job.value
            // Removed while the files were being unpacked: throw them away rather than keep them.
            if job.isCancelled {
                if let dir = files.first?.deletingLastPathComponent() { Self.discard([dir]) }
                throw CancellationError()
            }
            guard !files.isEmpty else { throw BandcampError.decode }
            if let idx = albums.firstIndex(where: { $0.id == album.id }) {
                albums[idx].localTracks = files
                albums[idx].format = "FLAC (offline)"
            }
            downloads[album.id] = .done
            NSLog("Cabin download: done, \(progressPublishes) progress updates shown")
            progressPublishes = 0
            persist()
            onAlbumDownloaded?(album.id, files)
        } catch {
            if running?.isCancelled == true || error is CancellationError {
                downloads[album.id] = nil   // cancelled by Remove Download: not a failure
                return
            }
            NSLog("Bandcamp download failed: \(logSafe(error))")
            downloads[album.id] = .failed(error.localizedDescription)
            if case BandcampError.notAuthenticated = error {
                sessionExpired()
            } else {
                showNotice("Couldn't download “\(album.title)”.")
            }
        }
    }

    /// `nonisolated`: AppState is @MainActor, so as a plain static this ran the whole download
    /// tail — unzipping hundreds of MB, moving and listing files — on the main thread, freezing
    /// the UI for seconds per album. Off-main it only hops back for the state update.
    nonisolated private static func performDownload(identity: String, pageURL: String,
                                        artist: String, title: String,
                                        size: (@Sendable (Int64) -> Void)? = nil,
                                        progress: (@Sendable (Int64, Int64) -> Void)? = nil) async throws -> [URL] {
        let client = BandcampClient(identity: identity)
        let resolved = try await client.resolveDownloadURL(pageURL: pageURL)
        let fileURL = resolved.url
        if let bytes = resolved.bytes { size?(bytes) }

        let (tmp, resp) = try await ProgressDownload.run(client.authorizedRequest(fileURL)) { got, total in
            progress?(got, total)
        }
        defer { try? FileManager.default.removeItem(at: tmp) }
        if let http = resp as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            throw BandcampError.badResponse(http.statusCode)
        }
        return try installDownloadedFile(tmp, mimeType: (resp as? HTTPURLResponse)?.value(forHTTPHeaderField: "Content-Type"),
                                         artist: artist, title: title)
    }

    /// Put a downloaded file in the library: a zip (album) is unzipped into its own
    /// "Artist - Title" folder, a single track is moved there. Returns the audio files in track
    /// order. Shared by single downloads and background batches (`BackgroundDownloads`); the
    /// caller deletes `file` afterwards if it's still there.
    nonisolated static func installDownloadedFile(_ tmp: URL, mimeType: String?,
                                                  artist: String, title: String) throws -> [URL] {
        let fm = FileManager.default
        let safe = { (s: String) in s.replacingOccurrences(of: "/", with: "-")
            .replacingOccurrences(of: ":", with: "-").trimmingCharacters(in: .whitespaces) }
        let dest = libraryFolder.appendingPathComponent(downloadFolderName(artist: artist, title: title), isDirectory: true)
        try? fm.removeItem(at: dest)
        try fm.createDirectory(at: dest, withIntermediateDirectories: true)

        // Detect a zip (album) by its magic bytes; otherwise it's a single track file.
        let handle = try FileHandle(forReadingFrom: tmp)
        let magic = try handle.read(upToCount: 8) ?? Data()
        try? handle.close()
        let isZip = (magic.prefix(2) == Data([0x50, 0x4B]))   // "PK"

        if isZip {
            do { try unzip(tmp, to: dest) } catch { try? fm.removeItem(at: dest); throw error }
        } else {
            // Guard against Bandcamp answering with a 200 HTML/JSON error page (e.g. an
            // expired session) — don't save that verbatim as a ".flac" that won't play.
            let mime = mimeType?.lowercased() ?? ""
            let looksLikeText = magic.first == 0x3C          // '<' → HTML/XML
                || magic.first == 0x7B                       // '{' → JSON
                || mime.contains("text/") || mime.contains("json")
            if looksLikeText { try? fm.removeItem(at: dest); throw BandcampError.decode }
            let file = dest.appendingPathComponent("\(safe(title)).flac")
            try fm.moveItem(at: tmp, to: file)
        }

        // Collect audio files, sorted (track order).
        let audio = (try? fm.contentsOfDirectory(at: dest, includingPropertiesForKeys: nil))?
            .filter { audioExtensions.contains($0.pathExtension.lowercased()) }
            .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending } ?? []
        return audio
    }

    nonisolated private static func unzip(_ zip: URL, to dest: URL) throws {
        #if os(macOS)
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        p.arguments = ["-x", "-k", zip.path, dest.path]
        try p.run()
        p.waitUntilExit()
        if p.terminationStatus != 0 { throw BandcampError.decode }
        #elseif canImport(ZIPFoundation)
        // iOS: Process/ditto is unavailable — extract with ZIPFoundation.
        try FileManager.default.unzipItem(at: zip, to: dest)
        #else
        throw BandcampError.decode   // no zip backend available
        #endif
    }

    // MARK: - Drag & drop import

    nonisolated static let audioExtensions: Set<String> = ["mp3", "m4a", "aac", "wav", "aif", "aiff", "flac", "alac", "caf", "aifc"]

    private static func lossless(_ ext: String) -> Bool {
        ["FLAC", "ALAC", "WAV", "AIF", "AIFF", "AIFC"].contains(ext.uppercased())
    }

    /// Handle files/folders dropped anywhere on the window. Audio files import as singles;
    /// folders import as one album (their audio files become the tracks).
    func handleDrop(_ providers: [NSItemProvider]) -> Bool {
        let items = providers.filter { $0.canLoadObject(ofClass: URL.self) }
        guard !items.isEmpty else { return false }
        Task { @MainActor in
            for provider in items {
                guard let url = await Self.loadURL(from: provider) else { continue }
                self.importAny(url)
            }
        }
        return true
    }

    /// Import a picked/dropped URL: a folder becomes an album, an audio file a single.
    @MainActor
    func importAny(_ url: URL) {
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir) else { return }
        if isDir.boolValue {
            importFolder(url)
        } else if Self.audioExtensions.contains(url.pathExtension.lowercased()) {
            importFile(url)
        }
    }

    /// iOS: import a security-scoped URL from the document picker. The picked file
    /// lives outside our sandbox and is only readable while the security scope is
    /// held, so copy it into a sandbox staging area *under scope* first, then import
    /// from there (the later library copy runs against our own container).
    func importSecurityScoped(_ url: URL) {
        let scoped = url.startAccessingSecurityScopedResource()
        Task { @MainActor in
            let staged = await Self.stageIntoInbox(url)
            if scoped { url.stopAccessingSecurityScopedResource() }
            if let staged { importAny(staged) }
        }
    }

    /// Copy a picked file/folder into a sandbox inbox; returns the staged URL.
    private static func stageIntoInbox(_ url: URL) async -> URL? {
        await Task.detached(priority: .utility) {
            let fm = FileManager.default
            let inbox = fm.temporaryDirectory.appendingPathComponent("Inbox", isDirectory: true)
            try? fm.createDirectory(at: inbox, withIntermediateDirectories: true)
            let dest = inbox.appendingPathComponent(url.lastPathComponent)
            try? fm.removeItem(at: dest)
            do { try fm.copyItem(at: url, to: dest); return dest } catch { return nil }
        }.value
    }

    #if os(macOS)
    /// Show an open panel and import whatever the user picks (files or album folders).
    /// iOS uses `.fileImporter` + `importAny(_:)` / `importTree(_:)` instead (Phase 3).
    @MainActor
    func pickAndImport() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = true
        panel.allowedContentTypes = [.audio, .folder]
        panel.prompt = "Import"
        panel.message = "Choose audio files, or a folder to import as an album."
        guard panel.runModal() == .OK else { return }
        for url in panel.urls { importAny(url) }
    }

    // MARK: Apple Music

    /// The Apple Music / iTunes "Music" media folder, if present (modern first, legacy last).
    /// macOS-only — iOS apps cannot read another app's media library from disk.
    nonisolated static var appleMusicMusicFolder: URL? {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let candidates = [
            "Music/Music/Media.localized/Music",
            "Music/Music/Media/Music",
            "Music/iTunes/iTunes Media/Music",
        ].map { home.appendingPathComponent($0) }
        return candidates.first { FileManager.default.fileExists(atPath: $0.path) }
    }

    /// Import albums you own in the Apple Music app. Opens a panel at the Music
    /// media folder so the user grants access; whole-library, per-artist, or
    /// per-album selections all work (each album folder becomes one album).
    @MainActor
    func importFromAppleMusic() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = true
        panel.allowedContentTypes = [.folder]
        panel.prompt = "Import"
        panel.message = "Choose your Apple Music library, an artist, or an album folder."
        panel.directoryURL = Self.appleMusicMusicFolder
        guard panel.runModal() == .OK else { return }
        for url in panel.urls { importTree(url) }
    }
    #endif

    /// Import a directory tree: a folder with audio files becomes one album,
    /// otherwise recurse into subfolders (Artist/Album/tracks, whole libraries).
    @MainActor
    func importTree(_ url: URL) {
        let fm = FileManager.default
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: url.path, isDirectory: &isDir) else { return }
        guard isDir.boolValue else {
            if Self.audioExtensions.contains(url.pathExtension.lowercased()) { importFile(url) }
            return
        }
        let contents = ((try? fm.contentsOfDirectory(at: url, includingPropertiesForKeys: [.isDirectoryKey],
                                                     options: [.skipsHiddenFiles])) ?? [])
            .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
        if contents.contains(where: { Self.audioExtensions.contains($0.pathExtension.lowercased()) }) {
            importFolder(url)
        } else {
            for sub in contents {
                var subIsDir: ObjCBool = false
                if fm.fileExists(atPath: sub.path, isDirectory: &subIsDir), subIsDir.boolValue {
                    importTree(sub)
                }
            }
        }
    }

    /// Bridge NSItemProvider's callback API to async, capturing only the continuation.
    private static func loadURL(from provider: NSItemProvider) async -> URL? {
        await withCheckedContinuation { cont in
            _ = provider.loadObject(ofClass: URL.self) { url, _ in
                cont.resume(returning: url)
            }
        }
    }

    // MARK: Managed-library copies

    /// The app's own music folder for imported singles.
    nonisolated private static var importsFolder: URL { libraryFolder.appendingPathComponent("Imports", isDirectory: true) }

    nonisolated private static func safeName(_ s: String) -> String {
        s.replacingOccurrences(of: "/", with: "-")
            .replacingOccurrences(of: ":", with: "-")
            .trimmingCharacters(in: .whitespaces)
    }

    /// A library subfolder that doesn't collide with an existing one.
    nonisolated static func uniqueDir(_ parent: URL, named name: String) -> URL {
        let fm = FileManager.default
        let base = safeName(name).isEmpty ? "Album" : safeName(name)
        var dir = parent.appendingPathComponent(base, isDirectory: true)
        var n = 2
        while fm.fileExists(atPath: dir.path) {
            dir = parent.appendingPathComponent("\(base) (\(n))", isDirectory: true); n += 1
        }
        return dir
    }

    /// Copy a single audio file into the app's Imports folder; returns the managed URL.
    private static func copyFileIntoLibrary(_ url: URL) async -> URL? {
        await Task.detached(priority: .utility) {
            let fm = FileManager.default
            try? fm.createDirectory(at: importsFolder, withIntermediateDirectories: true)
            let ext = url.pathExtension
            let base = url.deletingPathExtension().lastPathComponent
            var dest = importsFolder.appendingPathComponent(url.lastPathComponent)
            var n = 2
            while fm.fileExists(atPath: dest.path) {
                dest = importsFolder.appendingPathComponent("\(base) (\(n)).\(ext)"); n += 1
            }
            do { try fm.copyItem(at: url, to: dest); return dest } catch { return nil }
        }.value
    }

    /// Copy a folder's audio files into a new managed album folder; returns them in track order.
    private static func copyFolderIntoLibrary(_ folder: URL) async -> [URL]? {
        await Task.detached(priority: .utility) {
            let fm = FileManager.default
            let audio = ((try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? [])
                .filter { audioExtensions.contains($0.pathExtension.lowercased()) }
                .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
            guard !audio.isEmpty else { return nil }
            let dest = uniqueDir(libraryFolder, named: folder.lastPathComponent)
            try? fm.createDirectory(at: dest, withIntermediateDirectories: true)
            var copied: [URL] = []
            for src in audio {
                let d = dest.appendingPathComponent(src.lastPathComponent)
                if (try? fm.copyItem(at: src, to: d)) != nil { copied.append(d) }
            }
            return copied.isEmpty ? nil : copied
        }.value
    }

    @MainActor
    private func importFile(_ url: URL) {
        Task { @MainActor in
            // Copy into the app's library so the entry doesn't depend on the source file.
            guard let local = await Self.copyFileIntoLibrary(url) else { return }
            let ext = local.pathExtension.uppercased()
            // Clean up messy download filenames (track numbers, underscores, junk).
            let parsed = FilenameCleaner.parse(local.deletingPathExtension().lastPathComponent)
            let album = Album(
                title: parsed.title,
                artist: parsed.artist ?? "Unknown Artist",
                year: "",
                format: ext,
                lossless: Self.lossless(ext),
                g0: 0.28, g1: 0.08,
                url: local,
                dateAdded: Date()
            )
            self.albums.insert(album, at: 0)
            self.front = 0
            self.screen = .grid
            self.persist()

            // Enrich from embedded metadata, then from the web (cover + name + credits).
            let meta = await Self.loadMetadata(url: local)
            if let idx = self.albums.firstIndex(where: { $0.id == album.id }) {
                if let t = meta.title  { self.albums[idx].title = t }
                if let a = meta.artist { self.albums[idx].artist = a }
                if let art = meta.artwork { self.albums[idx].artworkData = art }
                self.persist()
            }
            await self.enrich(albumID: album.id)
        }
    }

    /// Import a folder as a single multi-track album (its audio files, copied into the library).
    @MainActor
    private func importFolder(_ folder: URL) {
        Task { @MainActor in
            guard let tracks = await Self.copyFolderIntoLibrary(folder) else { return }
            let exts = tracks.map { $0.pathExtension.uppercased() }
            var album = Album(
                title: folder.lastPathComponent,
                artist: "Unknown Artist",
                year: "",
                format: "\(tracks.count) track\(tracks.count == 1 ? "" : "s")",
                lossless: exts.allSatisfy { Self.lossless($0) },
                g0: 0.28, g1: 0.08
            )
            album.source = .local
            album.localTracks = tracks
            album.dateAdded = Date()
            self.albums.insert(album, at: 0)
            self.front = 0
            self.screen = .grid
            self.persist()

            // Pull artist/cover from the first track, then enrich from the web.
            if let first = tracks.first {
                let meta = await Self.loadMetadata(url: first)
                if let idx = self.albums.firstIndex(where: { $0.id == album.id }) {
                    // The album and album-artist tags, not the folder name (Apple Music swaps
                    // ":" for "_" and truncates) or track 1's artist (a "feat." guest, or one
                    // artist of a compilation). Those stay only as fallbacks.
                    if let t = meta.album { self.albums[idx].title = t }
                    if let a = meta.albumArtist ?? meta.artist { self.albums[idx].artist = a }
                    if let art = meta.artwork { self.albums[idx].artworkData = art }
                    self.persist()
                }
            }
            await self.enrich(albumID: album.id)
        }
    }

    private struct TrackMeta {
        var title: String?; var artist: String?; var artwork: Data?
        var album: String? = nil; var albumArtist: String? = nil
    }

    private static func loadMetadata(url: URL) async -> TrackMeta {
        let asset = AVURLAsset(url: url)
        let items = (try? await asset.load(.commonMetadata)) ?? []
        func str(_ key: AVMetadataKey) -> String? {
            AVMetadataItem.metadataItems(from: items, withKey: key, keySpace: .common).first?.stringValue
        }
        let artwork = AVMetadataItem.metadataItems(from: items, withKey: AVMetadataKey.commonKeyArtwork, keySpace: .common).first?.dataValue
        // Album artist: iTunes `aART` (.m4a) or ID3 `TPE2` (.mp3). Not in `.commonMetadata`.
        var albumArtist: String?
        if let iTunes = try? await asset.loadMetadata(for: .iTunesMetadata) {
            albumArtist = AVMetadataItem.metadataItems(from: iTunes, filteredByIdentifier: .iTunesMetadataAlbumArtist).first?.stringValue
        }
        if albumArtist == nil, let id3 = try? await asset.loadMetadata(for: .id3Metadata) {
            albumArtist = AVMetadataItem.metadataItems(from: id3, filteredByIdentifier: .id3MetadataBand).first?.stringValue
        }
        func clean(_ s: String?) -> String? {
            s.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.flatMap { $0.isEmpty ? nil : $0 }
        }
        return TrackMeta(title: str(.commonKeyTitle), artist: str(.commonKeyArtist), artwork: artwork,
                         album: clean(str(.commonKeyAlbumName)), albumArtist: clean(albumArtist))
    }
}

/// An error for the system log without its URL: a URLError's description embeds the failing URL,
/// and Bandcamp download links are signed — logs end up in sysdiagnoses and Console exports.
func logSafe(_ error: Error) -> String {
    let ns = error as NSError
    if let e = error as? BandcampError { return "BandcampError.\(e)" }
    return "\(ns.domain) \(ns.code)"
}


/// Which album page is open (see `AppState.openedAlbumID`). Observe it where a view has to react.
@MainActor
final class AlbumRoute: ObservableObject {
    @Published var id: UUID?
    /// The open album is on a tab's overlay (it came out of a cover, see `AlbumMorph`): not pushed.
    @Published var overlay = false
}

#if os(iOS)
extension AppState: BackgroundDownloadsDelegate {
    func batchDownloadStarted(_ albumID: UUID, bytes: Int64?) {
        if let bytes, downloadSizes[albumID] == nil { downloadSizes[albumID] = bytes }
        downloads[albumID] = .downloading
    }

    func batchDownload(_ albumID: UUID, received: Int64, total: Int64) {
        let store = downloadProgressStore
        let t = total > 0 ? total : (downloadSizes[albumID] ?? 0)
        let old = store.progress[albumID]
        let step = t > 0 ? Double(t) * 0.005 : 262_144
        let first = old == nil || old?.received == 0, last = t > 0 && received >= t
        if first || last || (abs(Double(received - (old?.received ?? 0))) >= step && store.mayPublish(albumID)) {
            store.set(albumID, DownloadProgress(received: received, total: t))
        }
    }

    func batchDownloadsInstalled() {
        pickUpInstalledDownloads()
        refreshTripProgress()
    }

    func batchDownloadFailed(_ job: BatchDownloadJob, error: Error) {
        downloadProgressStore.set(job.id, nil)
        if case BandcampError.notAuthenticated = error {
            downloads[job.id] = nil
        } else {
            downloads[job.id] = .failed(error.localizedDescription)
            showNotice("Couldn't download “\(job.title)”.")
        }
        refreshTripProgress()
    }

    func batchDownloadsNeedSignIn() {
        refreshTripProgress()
        sessionExpired()
    }

    func batchDownloadsChanged() {
        refreshTripProgress()
        refreshBatchStatus()
    }
}
#endif

/// Live byte progress of running album downloads (album page, Effects "Hear it now"). Only the
/// progress UI observes it, so its frequent updates don't re-render the rest of the app.
@MainActor
final class DownloadProgressStore: ObservableObject {
    @Published private(set) var progress: [UUID: AppState.DownloadProgress] = [:]
    private var lastPublish: [UUID: CFTimeInterval] = [:]
    /// At most ~10 updates a second per download.
    private static let minInterval: CFTimeInterval = 0.1

    func set(_ id: UUID, _ value: AppState.DownloadProgress?) {
        progress[id] = value
        if value == nil { lastPublish[id] = nil } else { lastPublish[id] = CACurrentMediaTime() }
    }

    func mayPublish(_ id: UUID) -> Bool {
        CACurrentMediaTime() - (lastPublish[id] ?? 0) >= Self.minInterval
    }
}
