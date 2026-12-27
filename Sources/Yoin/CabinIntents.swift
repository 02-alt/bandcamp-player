#if os(iOS)
import AppIntents
import Combine
import CoreSpotlight
import Foundation

// Shortcuts / Siri / Spotlight actions — the iPhone's match for the Mac's CabinIntents.swift.
// Every audio action runs in the background (AudioPlaybackIntent: the system keeps Cabin alive to
// start playback without opening it) and drives the one shared engine in `CabinRuntime`. Only
// "Open Album" brings the app forward. Strings are plain literals (LocalizedStringResource), the
// same way the rest of the app writes its copy.

// MARK: - Entities

/// An album in your Cabin library.
struct AlbumEntity: AppEntity, IndexedEntity {
    static let typeDisplayRepresentation = TypeDisplayRepresentation(name: "Album", numericFormat: "\(placeholder: .int) albums")
    static let defaultQuery = AlbumEntityQuery()

    let id: UUID
    let title: String
    let artist: String
    let artworkURL: URL?

    var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(title: "\(title)", subtitle: "\(artist)",
                              image: artworkURL.map { DisplayRepresentation.Image(url: $0) })
    }

    @MainActor init(_ album: Album) {
        id = album.id
        title = album.title
        artist = album.artist
        artworkURL = album.artworkURL
    }
}

struct AlbumEntityQuery: EntityStringQuery {
    func entities(for identifiers: [UUID]) async throws -> [AlbumEntity] {
        await MainActor.run {
            identifiers.compactMap { CabinRuntime.state.album(id: $0) }.map(AlbumEntity.init)
        }
    }

    /// Title or artist, any case; titles that start with the words rank first.
    func entities(matching string: String) async throws -> [AlbumEntity] {
        let q = string.trimmingCharacters(in: .whitespacesAndNewlines)
        return await MainActor.run {
            let albums = CabinRuntime.state.albums
            guard !q.isEmpty else { return albums.prefix(50).map(AlbumEntity.init) }
            let hits = albums.filter {
                $0.title.localizedStandardContains(q) || $0.artist.localizedStandardContains(q)
            }
            let ranked = hits.filter { $0.title.lowercased().hasPrefix(q.lowercased()) }
                + hits.filter { !$0.title.lowercased().hasPrefix(q.lowercased()) }
            return ranked.prefix(50).map(AlbumEntity.init)
        }
    }

    /// Recently added first — the same order the library opens in.
    func suggestedEntities() async throws -> [AlbumEntity] {
        await MainActor.run {
            CabinRuntime.state.albums
                .sorted { ($0.dateAdded ?? .distantPast) > ($1.dateAdded ?? .distantPast) }
                .prefix(100).map(AlbumEntity.init)
        }
    }
}

/// A playlist or a set (a box of whole albums).
struct PlaylistEntity: AppEntity {
    static let typeDisplayRepresentation = TypeDisplayRepresentation(name: "Playlist or Set")
    static let defaultQuery = PlaylistEntityQuery()

    let id: UUID
    let name: String
    let isSet: Bool
    let countLabel: String

    var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(title: "\(name)", subtitle: "\(countLabel)",
                              image: .init(systemName: isSet ? "square.stack" : "music.note.list"))
    }

    @MainActor init(_ playlist: Playlist) {
        id = playlist.id
        name = playlist.name
        isSet = playlist.kind == .set
        countLabel = playlist.itemCountLabel
    }
}

struct PlaylistEntityQuery: EntityStringQuery {
    func entities(for identifiers: [UUID]) async throws -> [PlaylistEntity] {
        await MainActor.run {
            let all = CabinRuntime.state.playlists
            return identifiers.compactMap { id in all.first { $0.id == id } }.map(PlaylistEntity.init)
        }
    }

    func entities(matching string: String) async throws -> [PlaylistEntity] {
        let q = string.trimmingCharacters(in: .whitespacesAndNewlines)
        return await MainActor.run {
            CabinRuntime.state.playlists
                .filter { !$0.isEmpty && (q.isEmpty || $0.name.localizedStandardContains(q)) }
                .map(PlaylistEntity.init)
        }
    }

    func suggestedEntities() async throws -> [PlaylistEntity] {
        await MainActor.run { CabinRuntime.state.playlists.filter { !$0.isEmpty }.map(PlaylistEntity.init) }
    }
}

// MARK: - Errors

enum CabinIntentError: Error, CustomLocalizedStringResourceConvertible {
    case albumMissing, playlistMissing, emptyLibrary, nothingToResume

    var localizedStringResource: LocalizedStringResource {
        switch self {
        case .albumMissing:    return "That album isn't in your Cabin library any more."
        case .playlistMissing: return "That playlist isn't in Cabin any more."
        case .emptyLibrary:    return "There's nothing in your Cabin library to play yet."
        case .nothingToResume: return "There's nothing to resume yet. Play something in Cabin first."
        }
    }
}

// MARK: - Playback helpers

@MainActor
private enum IntentPlayback {
    /// Wire the engine (the UI may not have launched) and hand back the shared pair.
    static func ready() -> (AppState, PlayerEngine) {
        CabinRuntime.configurePlayback()
        return (CabinRuntime.state, CabinRuntime.player)
    }

    /// Fingerprint of what's queued, to tell when a new queue has started.
    static func queueKey(_ player: PlayerEngine) -> [UUID] { player.queue.map(\.id) }

    /// Albums resolve their streams asynchronously (Bandcamp fetches). Stay in `perform` until
    /// the new queue is actually playing — or a timeout — so the system doesn't suspend Cabin
    /// before the audio starts.
    static func waitUntilPlaying(_ player: PlayerEngine, changedFrom before: [UUID]? = nil,
                                 timeout: Duration = .seconds(15)) async {
        let deadline = ContinuousClock.now + timeout
        while ContinuousClock.now < deadline {
            let started = player.isPlaying && (before == nil || queueKey(player) != before)
            if started { return }
            try? await Task.sleep(for: .milliseconds(150))
        }
    }

    /// Resume: un-pause what's queued, or on a cold launch (nothing queued yet) start the last
    /// song played on this iPhone, from its album.
    static func resume() async throws {
        let (state, player) = ready()
        if player.current != nil {
            if !player.isPlaying { player.toggle() }
            return
        }
        let last = HistoryStore.load()
            .filter { $0.device == nil && $0.albumID != nil }
            .max { $0.date < $1.date }
        guard let event = last, let album = state.album(id: event.albumID) else {
            throw CabinIntentError.nothingToResume
        }
        let tracks = await state.resolveTracks(for: album)
        guard !tracks.isEmpty else { throw CabinIntentError.nothingToResume }
        let start = tracks.firstIndex { $0.title == event.trackTitle } ?? 0
        state.nowPlayingAlbumID = album.id
        player.play(tracks, startAt: start)
        await waitUntilPlaying(player)
    }
}

// MARK: - Intents

struct PlayAlbumIntent: AudioPlaybackIntent {
    static let title: LocalizedStringResource = "Play Album"
    static let description = IntentDescription("Play an album from your Cabin library.")

    @Parameter(title: "Album") var album: AlbumEntity
    @Parameter(title: "Shuffle", default: false) var shuffle: Bool

    static var parameterSummary: some ParameterSummary {
        Summary("Play \(\.$album)") { \.$shuffle }
    }

    init() {}
    init(album: AlbumEntity) { self.album = album }

    @MainActor func perform() async throws -> some IntentResult {
        let (state, player) = IntentPlayback.ready()
        guard let a = state.album(id: album.id) else { throw CabinIntentError.albumMissing }
        let before = IntentPlayback.queueKey(player)
        state.play(a, on: player, shuffled: shuffle)
        await IntentPlayback.waitUntilPlaying(player, changedFrom: before)
        return .result()
    }
}

struct PlayPlaylistIntent: AudioPlaybackIntent {
    static let title: LocalizedStringResource = "Play Playlist or Set"
    static let description = IntentDescription("Play one of your Cabin playlists or sets.")

    @Parameter(title: "Playlist or Set") var playlist: PlaylistEntity
    @Parameter(title: "Shuffle", default: false) var shuffle: Bool

    static var parameterSummary: some ParameterSummary {
        Summary("Play \(\.$playlist)") { \.$shuffle }
    }

    @MainActor func perform() async throws -> some IntentResult {
        let (state, player) = IntentPlayback.ready()
        guard let pl = state.playlists.first(where: { $0.id == playlist.id }), !pl.isEmpty else {
            throw CabinIntentError.playlistMissing
        }
        let before = IntentPlayback.queueKey(player)
        if pl.kind == .set { state.playSet(pl, on: player, shuffled: shuffle) }
        else { state.playPlaylist(pl, on: player, shuffled: shuffle) }
        await IntentPlayback.waitUntilPlaying(player, changedFrom: before)
        return .result()
    }
}

struct ResumeIntent: AudioPlaybackIntent {
    static let title: LocalizedStringResource = "Resume"
    static let description = IntentDescription("Pick up where you left off in Cabin.")

    @MainActor func perform() async throws -> some IntentResult {
        try await IntentPlayback.resume()
        return .result()
    }
}

struct ShuffleLibraryIntent: AudioPlaybackIntent {
    static let title: LocalizedStringResource = "Shuffle Library"
    static let description = IntentDescription("Shuffle songs from across your Cabin library.")

    /// Albums drawn per shuffle — songs come from a random handful, not every album at once
    /// (each Bandcamp album is a fetch).
    private static let albumCount = 24

    @MainActor func perform() async throws -> some IntentResult {
        let (state, player) = IntentPlayback.ready()
        let picks = state.albums.filter(\.isPlayable).shuffled().prefix(Self.albumCount)
        guard !picks.isEmpty else { throw CabinIntentError.emptyLibrary }
        var mix = Playlist(name: "Library", kind: .set)
        mix.albumRefs = picks.map { SetAlbum(id: $0.id, title: $0.title, artist: $0.artist,
                                             artworkURL: $0.artworkURL) }
        let before = IntentPlayback.queueKey(player)
        state.playSet(mix, on: player, shuffled: true)
        await IntentPlayback.waitUntilPlaying(player, changedFrom: before)
        return .result()
    }
}

struct PlayPauseIntent: AudioPlaybackIntent {
    static let title: LocalizedStringResource = "Play or Pause"
    static let description = IntentDescription("Toggle playback in Cabin.")

    @MainActor func perform() async throws -> some IntentResult {
        let (_, player) = IntentPlayback.ready()
        if player.current == nil { try await IntentPlayback.resume() } else { player.toggle() }
        return .result()
    }
}

struct NextTrackIntent: AudioPlaybackIntent {
    static let title: LocalizedStringResource = "Next Track"
    static let description = IntentDescription("Skip to the next song in Cabin.")

    @MainActor func perform() async throws -> some IntentResult {
        IntentPlayback.ready().1.next()
        return .result()
    }
}

struct PreviousTrackIntent: AudioPlaybackIntent {
    static let title: LocalizedStringResource = "Previous Track"
    static let description = IntentDescription("Go back a song in Cabin.")

    @MainActor func perform() async throws -> some IntentResult {
        IntentPlayback.ready().1.prev()
        return .result()
    }
}

struct StartRadioIntent: AudioPlaybackIntent {
    static let title: LocalizedStringResource = "Start Radio"
    static let description = IntentDescription("Start an endless radio station from your Cabin library.")

    @MainActor func perform() async throws -> some IntentResult {
        let (state, player) = IntentPlayback.ready()
        guard state.albums.contains(where: \.isPlayable) else { throw CabinIntentError.emptyLibrary }
        let before = IntentPlayback.queueKey(player)
        if let album = state.nowPlayingAlbum { state.startRadio(album: album, on: player) }
        else { state.startLibraryRadio(on: player) }
        await IntentPlayback.waitUntilPlaying(player, changedFrom: before)
        return .result()
    }
}

struct WhatsPlayingIntent: AppIntent {
    static let title: LocalizedStringResource = "What's Playing"
    static let description = IntentDescription("Return the song playing in Cabin.")
    static let supportedModes: IntentModes = .background

    @MainActor func perform() async throws -> some IntentResult & ReturnsValue<String> & ProvidesDialog {
        let text = CabinRuntime.player.current.map { "\($0.title) — \($0.artist)" } ?? "Nothing is playing"
        return .result(value: text, dialog: IntentDialog(stringLiteral: text))
    }
}

/// Opens Cabin on the album's page — the one action that brings the app forward.
struct OpenAlbumIntent: OpenIntent {
    static let title: LocalizedStringResource = "Open Album"
    static let description = IntentDescription("Open an album's page in Cabin.")

    @Parameter(title: "Album") var target: AlbumEntity

    static var parameterSummary: some ParameterSummary { Summary("Open \(\.$target)") }

    @MainActor func perform() async throws -> some IntentResult {
        let state = CabinRuntime.state
        guard state.album(id: target.id) != nil else { throw CabinIntentError.albumMissing }
        state.openedAlbumID = target.id
        return .result()
    }
}

// MARK: - App Shortcuts (Siri phrases, Spotlight, the Shortcuts gallery)

struct CabinShortcuts: AppShortcutsProvider {
    static let shortcutTileColor: ShortcutTileColor = .grayBlue

    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: PlayAlbumIntent(),
                    phrases: ["Play \(\.$album) in \(.applicationName)",
                              "Put on \(\.$album) in \(.applicationName)"],
                    shortTitle: "Play Album", systemImageName: "play.square.stack")
        AppShortcut(intent: PlayPlaylistIntent(),
                    phrases: ["Play \(\.$playlist) playlist in \(.applicationName)",
                              "Play my \(\.$playlist) set in \(.applicationName)"],
                    shortTitle: "Play Playlist", systemImageName: "music.note.list")
        AppShortcut(intent: ResumeIntent(),
                    phrases: ["Resume \(.applicationName)",
                              "Resume playing in \(.applicationName)",
                              "Continue \(.applicationName)"],
                    shortTitle: "Resume", systemImageName: "play.fill")
        AppShortcut(intent: ShuffleLibraryIntent(),
                    phrases: ["Shuffle my \(.applicationName) library",
                              "Shuffle \(.applicationName)"],
                    shortTitle: "Shuffle Library", systemImageName: "shuffle")
        AppShortcut(intent: PlayPauseIntent(),
                    phrases: ["Play or pause \(.applicationName)",
                              "Pause \(.applicationName)"],
                    shortTitle: "Play/Pause", systemImageName: "playpause.fill")
        AppShortcut(intent: NextTrackIntent(),
                    phrases: ["Next track in \(.applicationName)",
                              "Skip in \(.applicationName)"],
                    shortTitle: "Next Track", systemImageName: "forward.fill")
        AppShortcut(intent: StartRadioIntent(),
                    phrases: ["Start radio in \(.applicationName)"],
                    shortTitle: "Start Radio", systemImageName: "dot.radiowaves.left.and.right")
        AppShortcut(intent: OpenAlbumIntent(),
                    phrases: ["Open \(\.$target) in \(.applicationName)",
                              "Show \(\.$target) in \(.applicationName)"],
                    shortTitle: "Open Album", systemImageName: "square.stack")
        AppShortcut(intent: WhatsPlayingIntent(),
                    phrases: ["What's playing in \(.applicationName)"],
                    shortTitle: "What's Playing", systemImageName: "music.note")
    }
}

// MARK: - Keeping Siri + Spotlight in step with the library

@MainActor
enum IntentLibrarySync {
    private static var cancellable: AnyCancellable?
    private static var indexedIDs: Set<UUID> = []

    /// Whenever the album list settles (launch load, Bandcamp sync, imports), refresh the album
    /// names Siri listens for and the albums Spotlight shows (tapping one runs Open Album).
    static func start(_ state: AppState) {
        guard cancellable == nil else { return }
        cancellable = state.$albums
            .debounce(for: .seconds(3), scheduler: DispatchQueue.main)
            .sink { albums in
                MainActor.assumeIsolated { refresh(albums) }
            }
    }

    private static func refresh(_ albums: [Album]) {
        CabinShortcuts.updateAppShortcutParameters()
        let ids = Set(albums.map(\.id))
        guard ids != indexedIDs else { return }
        let removed = indexedIDs.subtracting(ids)
        indexedIDs = ids
        let entities = albums.map(AlbumEntity.init)
        Task {
            let index = CSSearchableIndex.default()
            if !removed.isEmpty { try? await index.deleteAppEntities(identifiedBy: Array(removed), ofType: AlbumEntity.self) }
            try? await index.indexAppEntities(entities)
        }
    }
}
#endif
