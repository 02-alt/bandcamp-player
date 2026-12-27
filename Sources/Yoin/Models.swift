import SwiftUI

struct Album: Identifiable, Codable {
    var id = UUID()
    var title: String
    var artist: String
    var year: String
    var format: String
    var lossless: Bool
    /// Two greyscale levels for the monochrome placeholder cover.
    var g0: Double
    var g1: Double
    /// Set for imported/downloaded files that can actually play.
    var url: URL? = nil
    /// Real embedded artwork, when available.
    var artworkData: Data? = nil
    /// Remote cover art (e.g. from Bandcamp).
    var artworkURL: URL? = nil
    /// Where this album came from.
    var source: Source = .local
    /// Bandcamp public album page, used to resolve stream URLs.
    var bandcampItemURL: String? = nil
    /// Bandcamp download page, used to fetch the lossless file(s).
    var bandcampDownloadURL: String? = nil
    /// Local audio files after a download — lossless & offline.
    var localTracks: [URL]? = nil
    var isFavourite: Bool = false
    /// When this album entered the library (Bandcamp purchase date, else first-seen). Drives
    /// "new arrival" detection + the unbox reveal.
    var dateAdded: Date? = nil
    /// Set while a Bandcamp album is a pre-order: its release date and full tracklist (only some
    /// tracks — the singles — are out). Cleared once it's released. nil for everything else.
    var preorder: Preorder? = nil
    /// A followed fan's "why I love this" note on their copy of the album. Encoded so the friends
    /// cache keeps it — it used to be left out of CodingKeys, so after a relaunch every cached
    /// friend album came back without its note until the 24 h cache expired. (Always nil for your
    /// own library albums.)
    var friendReview: String? = nil

    // MARK: Enriched metadata (Discogs / iTunes)
    /// Record label, when known.
    var label: String? = nil
    /// Genre(s), comma-joined.
    var genre: String? = nil
    /// Personnel credits (role → name), Tidal-style.
    var credits: [Credit]? = nil
    /// Per-track personnel, cached so the track-credits panel doesn't refetch every open.
    /// Keyed by "<index>|<track title>".
    var trackCredits: [String: [Credit]]? = nil
    /// Per-track Genius credits, cached across launches (keyed by the lowercased track title).
    /// An empty array means "resolved, no Genius match" — so we don't ask again.
    var geniusCredits: [String: [GeniusCredit]]? = nil
    /// The artist's own free-form credits block scraped from the Bandcamp album page.
    var bcCredits: String? = nil
    /// The confirmed Discogs release, so we can re-open the exact match.
    var discogsReleaseID: Int? = nil
    /// The confirmed MusicBrainz release id (keyless credits source).
    var musicbrainzID: String? = nil

    /// Snapshots of earlier metadata, newest first — lets the user undo a bad match/edit.
    var history: [AlbumEdit] = []

    /// The pristine Bandcamp title/artist/cover captured at sync, so a bad match or edit
    /// can always be reset to the original — even when there's no edit history yet.
    var origTitle: String? = nil
    var origArtist: String? = nil
    var origArtworkURL: URL? = nil

    /// True when we have a pristine Bandcamp original to reset back to.
    var canResetToOriginal: Bool {
        source == .bandcamp && (origTitle != nil || origArtist != nil || origArtworkURL != nil)
    }

    /// True once we've attached external credits/label metadata.
    var enriched: Bool {
        credits?.isEmpty == false || label != nil || discogsReleaseID != nil || musicbrainzID != nil
    }

    /// The editable/enrichable subset — captured for history and restored on revert.
    var metadata: AlbumMetadata {
        get {
            AlbumMetadata(title: title, artist: artist, year: year, label: label, genre: genre,
                          credits: credits, artworkURL: artworkURL, artworkData: artworkData,
                          discogsReleaseID: discogsReleaseID, musicbrainzID: musicbrainzID)
        }
        set {
            title = newValue.title; artist = newValue.artist; year = newValue.year
            label = newValue.label; genre = newValue.genre; credits = newValue.credits
            artworkURL = newValue.artworkURL; artworkData = newValue.artworkData
            discogsReleaseID = newValue.discogsReleaseID; musicbrainzID = newValue.musicbrainzID
        }
    }

    enum Source: String, Codable { case local, bandcamp }

    private enum CodingKeys: String, CodingKey {
        case id, title, artist, year, format, lossless, g0, g1
        case url, artworkData, artworkURL, source, bandcampItemURL, bandcampDownloadURL, localTracks, isFavourite, dateAdded
        case preorder
        case label, genre, credits, trackCredits, geniusCredits, bcCredits, discogsReleaseID, musicbrainzID, history
        case origTitle, origArtist, origArtworkURL
        case friendReview
    }

    /// Stable identity for collapsing duplicates: the source URL when we have one,
    /// else the title+artist pair. (A Bandcamp re-sync can list the same album twice.)
    var dedupeKey: String {
        if let u = bandcampItemURL, !u.isEmpty { return "bc:\(u)" }
        if let u = url { return "file:\(u.path)" }
        return "ta:\(title.lowercased())|\(artist.lowercased())"
    }

    /// Local audio files backing this album (a merged import, or a Bandcamp download).
    var hasLocalFiles: Bool { localTracks?.isEmpty == false }
    /// "Downloaded" specifically means an offline Bandcamp album (drives that filter/badge).
    var isDownloaded: Bool { source == .bandcamp && hasLocalFiles }
    var canDownload: Bool { source == .bandcamp && bandcampDownloadURL != nil && !isDownloaded }
    var isPlayable: Bool {
        url != nil || hasLocalFiles || (source == .bandcamp && bandcampItemURL != nil)
    }
    /// A plain single-file import — the kind that can be merged into an album.
    var isSingleLocalFile: Bool { source == .local && url != nil }

    var artwork: PlatformImage? {
        guard let d = artworkData else { return nil }
        return ArtworkCache.image(for: id, data: d)
    }

    var cover: LinearGradient {
        LinearGradient(
            colors: [Color(white: g0), Color(white: g1)],
            startPoint: .topLeading, endPoint: .bottomTrailing
        )
    }

    static let placeholder = Album(title: "Nothing here", artist: "", year: "", format: "", lossless: false, g0: 0.2, g1: 0.08)

    static let sample: [Album] = [
        .init(title: "Highest in the Room", artist: "Travis Scott", year: "2019", format: "FLAC · 24/44", lossless: true,  g0: 0.23, g1: 0.05),
        .init(title: "Blond",               artist: "Frank Ocean",  year: "2016", format: "FLAC",        lossless: true,  g0: 0.79, g1: 0.43),
        .init(title: "DAMN.",               artist: "Kendrick Lamar", year: "2017", format: "ALAC",      lossless: true,  g0: 0.36, g1: 0.09),
        .init(title: "Igor",                artist: "Tyler, the Creator", year: "2019", format: "WAV",   lossless: true,  g0: 0.90, g1: 0.56),
        .init(title: "Ctrl",                artist: "SZA",          year: "2017", format: "FLAC",        lossless: true,  g0: 0.14, g1: 0.32),
        .init(title: "After Hours",         artist: "The Weeknd",   year: "2020", format: "MP3 320",     lossless: false, g0: 0.65, g1: 0.17),
        .init(title: "In Rainbows",         artist: "Radiohead",    year: "2007", format: "FLAC · 24/96", lossless: true, g0: 0.46, g1: 0.07),
        .init(title: "Currents",            artist: "Tame Impala",  year: "2015", format: "FLAC",        lossless: true,  g0: 0.82, g1: 0.29),
        .init(title: "Melodrama",           artist: "Lorde",        year: "2017", format: "ALAC",        lossless: true,  g0: 0.20, g1: 0.49),
        .init(title: "Channel Orange",      artist: "Frank Ocean",  year: "2012", format: "FLAC",        lossless: true,  g0: 0.10, g1: 0.56),
        .init(title: "Blue",                artist: "Joni Mitchell", year: "1971", format: "WAV",        lossless: true,  g0: 0.72, g1: 0.24),
        .init(title: "The OOZ",             artist: "King Krule",   year: "2017", format: "FLAC",        lossless: true,  g0: 0.31, g1: 0.04)
    ]
}

// Credit (a personnel credit, role → name) comes from CabinCore.

/// A pre-ordered album that isn't out yet: when it lands and every track it will have, with
/// the ones already released (the singles) marked.
struct Preorder: Codable, Hashable {
    struct ListedTrack: Codable, Hashable {
        var title: String
        var duration: TimeInterval?
        var released: Bool
    }
    var releaseDate: Date
    var tracks: [ListedTrack]

    var releasedCount: Int { tracks.filter(\.released).count }
    var isOutByNow: Bool { releaseDate <= Date() }
    /// "6 Nov" (or "6 Nov 2027" when it's not this year).
    var shortDate: String {
        let sameYear = Calendar.current.isDate(releaseDate, equalTo: Date(), toGranularity: .year)
        return releaseDate.formatted(sameYear ? .dateTime.day().month(.abbreviated)
                                              : .dateTime.day().month(.abbreviated).year())
    }
    /// "in 32 days" / "tomorrow" / "today".
    var countdown: String {
        let days = Calendar.current.dateComponents([.day], from: Calendar.current.startOfDay(for: Date()),
                                                   to: Calendar.current.startOfDay(for: releaseDate)).day ?? 0
        switch days {
        case ..<1: return "today"
        case 1: return "tomorrow"
        default: return "in \(days) days"
        }
    }
}

/// The metadata fields an enrich/match/manual-edit can change. Stored in history so
/// each change is reversible (including the cover, which a wrong match can wipe).
struct AlbumMetadata: Codable {
    var title: String
    var artist: String
    var year: String
    var label: String?
    var genre: String?
    var credits: [Credit]?
    var artworkURL: URL?
    var artworkData: Data?
    var discogsReleaseID: Int?
    var musicbrainzID: String?
}

/// A restorable point in an album's edit history: the metadata *before* one change.
struct AlbumEdit: Codable, Identifiable {
    var id = UUID()
    var date: Date
    /// What the change that replaced this snapshot was, e.g. "Matched via iTunes".
    var summary: String
    /// The metadata as it stood before that change — restored on revert.
    var snapshot: AlbumMetadata
}

/// A single playable track (a local file, or a Bandcamp stream URL).
struct Track: Identifiable, Sendable, Codable {
    let id = UUID()
    let title: String
    let artist: String
    var streamURL: URL
    var artworkURL: URL? = nil
    var artworkData: Data? = nil
    /// The album this track was resolved from — lets history & Now Playing attribute a
    /// track to its album even during playlist playback (where the queue mixes albums).
    var albumID: UUID? = nil
    /// Position within its album's resolved track list — lets Liked Songs key a track
    /// (albumID + trackIndex) from the now-playing/queue context, not just the album page.
    var trackIndex: Int? = nil
    /// True when this track streams from music the user does NOT own (a friend's collection /
    /// external Bandcamp album). Drives preview-mode: capped playback + hidden library actions.
    var isPreview: Bool = false
    /// The Bandcamp album page for a preview track — the Buy destination + stable preview key.
    var previewSourceURL: String? = nil
    /// Length in seconds, when the source says (Bandcamp's tralbum `duration`); imported files
    /// don't carry one — the album page reads theirs from the file.
    var duration: TimeInterval? = nil
    // Gradient fallback for the mini cover.
    var g0: Double = 0.28
    var g1: Double = 0.08
}

extension Track {
    /// The same song even across re-resolves: `id` is minted fresh every time a Track is built
    /// (local/downloaded albums rebuild theirs on every call), so match on album + position.
    func isSameSong(as other: Track) -> Bool {
        if let a = albumID, let i = trackIndex, let b = other.albumID, let j = other.trackIndex {
            return a == b && i == j
        }
        return id == other.id
    }
}

/// Pseudo-random but stable waveform for the scrubber.
enum Waveform {
    static let bars: [CGFloat] = (0..<100).map { i in
        let base = abs(sin(Double(i) * 0.6))
        let jitter = Double((i * 37) % 100) / 100.0
        return CGFloat(min(1.0, 0.2 + base * 0.7 * jitter + 0.1))
    }
    static let progress = 0.51
}

// MARK: - Radio (endless station over the user's own library)

import Foundation

/// Retired: mood stations guessed a mood from genre tags, which was too unreliable to trust.
/// Kept only so stations saved back then still decode (they're dropped on load).
enum Mood: String, Codable {
    case chill, energetic, focus, party, latenight
    case melancholy, dreamy, groovy, heavy, global, uplifting
}

/// Radio's optional Last.fm boost. The engine works fully without a key.
enum RadioPrefs {
    static let lastfmAccount = "lastfm_api_key"
    static var lastfmKey: String? {
        get { Keychain.get(account: lastfmAccount).flatMap { $0.isEmpty ? nil : $0 } }
        set {
            if let v = newValue, !v.isEmpty { Keychain.set(v, account: lastfmAccount) }
            else { Keychain.delete(account: lastfmAccount) }
        }
    }
}

/// Thin, read-only Last.fm client. Every path swallows errors and returns empty, so a missing
/// key, offline device, or bad response silently degrades to local-only radio.
enum LastFMClient {
    private struct SimilarResponse: Decodable {
        struct Wrapper: Decodable { let artist: [Artist]? }
        struct Artist: Decodable { let name: String; let match: String }
        let similarartists: Wrapper?
    }
    static func similarArtists(to artist: String, key: String, limit: Int = 60) async -> [String: Double] {
        guard !artist.isEmpty, var comps = URLComponents(string: "https://ws.audioscrobbler.com/2.0/") else { return [:] }
        comps.queryItems = [
            .init(name: "method", value: "artist.getsimilar"),
            .init(name: "artist", value: artist),
            .init(name: "api_key", value: key),
            .init(name: "autocorrect", value: "1"),
            .init(name: "limit", value: String(limit)),
            .init(name: "format", value: "json")
        ]
        guard let url = comps.url else { return [:] }
        var req = URLRequest(url: url); req.timeoutInterval = 8
        do {
            let (data, resp) = try await URLSession.shared.data(for: req)
            guard (resp as? HTTPURLResponse)?.statusCode == 200 else { return [:] }
            let decoded = try JSONDecoder().decode(SimilarResponse.self, from: data)
            var out: [String: Double] = [:]
            for a in decoded.similarartists?.artist ?? [] {
                if let m = Double(a.match) { out[a.name.lowercased()] = m }
            }
            return out
        } catch { return [:] }
    }
    private struct ArtistInfoResponse: Decodable {
        struct A: Decodable {
            struct Bio: Decodable { let summary: String?; let content: String? }
            let bio: Bio?
            let url: String?
        }
        let artist: A?
    }
    /// The artist's Last.fm biography (great indie/underground coverage). Needs the user's key.
    static func artistBio(_ artist: String, key: String) async -> (text: String, url: String?)? {
        guard !artist.isEmpty, var comps = URLComponents(string: "https://ws.audioscrobbler.com/2.0/") else { return nil }
        comps.queryItems = [
            .init(name: "method", value: "artist.getinfo"),
            .init(name: "artist", value: artist),
            .init(name: "api_key", value: key),
            .init(name: "autocorrect", value: "1"),
            .init(name: "format", value: "json")
        ]
        guard let url = comps.url else { return nil }
        var req = URLRequest(url: url); req.timeoutInterval = 8
        guard let (data, resp) = try? await URLSession.shared.data(for: req),
              (resp as? HTTPURLResponse)?.statusCode == 200,
              let decoded = try? JSONDecoder().decode(ArtistInfoResponse.self, from: data),
              let raw = (decoded.artist?.bio?.content ?? decoded.artist?.bio?.summary) else { return nil }
        // Cut Last.fm's trailing "Read more on Last.fm" link, strip tags, unescape entities.
        var s = raw
        if let r = s.range(of: "<a href=") { s = String(s[..<r.lowerBound]) }
        let text = s.replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
            .replacingOccurrences(of: "&amp;", with: "&")
            .replacingOccurrences(of: "&quot;", with: "\"")
            .replacingOccurrences(of: "&#39;", with: "'")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        // Last.fm returns a boilerplate line for unknown artists — reject it and empties.
        guard text.count > 40, !text.hasPrefix("This artist") else { return nil }
        return (text, decoded.artist?.url)
    }
}

/// What a saved radio station is seeded from — a recipe, regenerated fresh on play.
enum RadioSeed: Codable, Equatable {
    /// Retired (see `Mood`) — still decodes, never offered.
    case mood(Mood)
    case artist(String)
    case album(title: String, artist: String)
    case place(String)
    /// Albums you've played before but not in the last few months.
    case rediscovery
    /// Albums you own but have never really listened to.
    case neverPlayed
    /// Your most-played albums of the last 30 days.
    case heavyRotation
    /// What you were playing in this calendar month, a year ago.
    case lastYear

    var icon: String {
        switch self {
        case .mood: return "dot.radiowaves.left.and.right"
        case .artist: return "person.fill"
        case .album: return "square.stack"
        case .place: return "mappin.and.ellipse"
        case .rediscovery: return "sparkles"
        case .neverPlayed: return "shippingbox"
        case .heavyRotation: return "flame"
        case .lastYear: return "calendar"
        }
    }
    var kindLabel: String {
        switch self {
        case .mood: return "Mix"
        case .artist: return "Artist"
        case .album: return "Album"
        case .place: return "Place"
        case .rediscovery: return "Rediscovery"
        case .neverPlayed: return "Never played"
        case .heavyRotation: return "Heavy rotation"
        case .lastYear: return "A year ago"
        }
    }
}

/// A ready-to-play station on the Radio row: what it's seeded from, the plain fact that explains
/// it ("12 albums you haven't heard yet"), and a few covers from the albums it will actually play.
struct RadioSuggestion: Identifiable {
    let seed: RadioSeed
    let title: String
    let subtitle: String
    let covers: [Album]
    var id: String { seed.kindLabel + "|" + title }
    /// Name to save it under — "A year ago" rather than a month that will roll over.
    var savedName: String { seed == .lastYear ? seed.kindLabel : title }
}

/// The pools behind the history stations. Each is a plain rule over your own listening history
/// (no guessing), so a station's subtitle is something you can check — and the station only ever
/// plays from inside its pool. `albums` is expected to be the playable library.
enum RadioPools {
    /// Fewest albums a pool needs before it's offered as a station.
    static let minPool = 3
    static let rediscoveryAfter: TimeInterval = 90 * 86_400
    static let heavyWindow: TimeInterval = 30 * 86_400
    static let heavyCap = 25

    struct Stats {
        var plays: [UUID: Int] = [:]
        var last: [UUID: Date] = [:]
    }

    static func stats(_ history: [PlayEvent]) -> Stats {
        var s = Stats()
        for e in history where e.isRealListen {
            guard let id = e.albumID else { continue }
            s.plays[id, default: 0] += 1
            if e.date > s.last[id] ?? .distantPast { s.last[id] = e.date }
        }
        return s
    }

    /// Played before, but not in the last 3 months — longest-forgotten first.
    static func rediscovery(_ albums: [Album], _ s: Stats, now: Date = Date()) -> [Album] {
        albums.filter { a in s.last[a.id].map { now.timeIntervalSince($0) >= rediscoveryAfter } ?? false }
            .sorted { s.last[$0.id]! < s.last[$1.id]! }
    }

    /// Owned but never really listened to — most recently bought first.
    static func neverPlayed(_ albums: [Album], _ s: Stats) -> [Album] {
        albums.filter { s.plays[$0.id] == nil }
            .sorted { ($0.dateAdded ?? .distantPast) > ($1.dateAdded ?? .distantPast) }
    }

    /// Most-played albums of the last 30 days.
    static func heavyRotation(_ albums: [Album], history: [PlayEvent], now: Date = Date()) -> [Album] {
        ranked(albums, history.filter { now.timeIntervalSince($0.date) <= heavyWindow }, cap: heavyCap)
    }

    /// Albums you played during this calendar month, one year ago — most-played first.
    static func lastYear(_ albums: [Album], history: [PlayEvent], now: Date = Date()) -> [Album] {
        let cal = Calendar.current
        guard let then = cal.date(byAdding: .year, value: -1, to: now),
              let month = cal.dateInterval(of: .month, for: then) else { return [] }
        return ranked(albums, history.filter { month.contains($0.date) }, cap: nil)
    }

    /// "October 2025" — the month the `lastYear` pool covers.
    static func lastYearTitle(now: Date = Date()) -> String {
        let then = Calendar.current.date(byAdding: .year, value: -1, to: now) ?? now
        let f = DateFormatter(); f.setLocalizedDateFormatFromTemplate("MMMMyyyy")
        return f.string(from: then)
    }

    private static func ranked(_ albums: [Album], _ events: [PlayEvent], cap: Int?) -> [Album] {
        let plays = stats(events).plays
        let hit = albums.filter { plays[$0.id] != nil }.sorted { plays[$0.id]! > plays[$1.id]! }
        return cap.map { Array(hit.prefix($0)) } ?? hit
    }
}

struct SavedRadio: Identifiable, Codable, Equatable {
    var id = UUID()
    var name: String
    var seed: RadioSeed
    var createdAt = Date()
}

enum SavedRadioStore {
    private static var fileURL: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        let dir = base.appendingPathComponent("Vinyl", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("radios.json")
    }
    static func load() -> [SavedRadio] {
        guard let data = try? Data(contentsOf: fileURL),
              let list = try? JSONDecoder().decode([SavedRadio].self, from: data) else { return [] }
        // Mood stations were retired — drop any saved before then.
        return list.filter { if case .mood = $0.seed { return false } else { return true } }
    }
    static func save(_ list: [SavedRadio]) {
        guard let data = try? JSONEncoder().encode(list) else { return }
        try? data.write(to: fileURL, options: .atomic)
    }
}

/// The endless-queue engine. Seeded from albums, it scores the user's own library against a
/// rolling context of recent picks, balancing similarity, taste, diversity, and exploration.
@MainActor
final class RadioStation {
    private let library: () -> [Album]
    private let resolve: (Album) async -> [Track]
    private let history: () -> [PlayEvent]

    private var context: [Album] = []
    private var usedTrackKeys: Set<String> = []
    private var skips: [String: Double] = [:]
    private var similar: [String: Double] = [:]
    private var fetchedSimilarFor: Set<String> = []
    private var resolveCache: [UUID: [Track]] = [:]
    private var restrictTo: ((Album) -> Bool)?

    private let contextDepth = 6
    private let explorationRate = 0.10

    init(library: @escaping () -> [Album],
         resolve: @escaping (Album) async -> [Track],
         history: @escaping () -> [PlayEvent]) {
        self.library = library
        self.resolve = resolve
        self.history = history
    }

    func start(seeds: [Album], seedTrack: Track? = nil, batch: Int = 8,
               restrictTo: ((Album) -> Bool)? = nil, artistBoost: [String: Double] = [:]) async -> [Track] {
        context = seeds
        usedTrackKeys = []; skips = [:]; similar = artistBoost; fetchedSimilarFor = []
        self.restrictTo = restrictTo
        for a in seeds.prefix(3) { maybeFetchSimilar(for: a.artist) }
        var lead: [Track] = []
        if let seedTrack {
            lead = [seedTrack]; usedTrackKeys.insert(key(for: seedTrack))
        } else if seeds.count == 1, let only = seeds.first {
            for t in await resolveCached(only).prefix(3) {
                lead.append(t); usedTrackKeys.insert(key(for: t))
            }
        }
        return lead + (await generate(count: batch))
    }

    func stop() { context = []; restrictTo = nil }
    func topUp(count: Int = 8) async -> [Track] { await generate(count: count) }

    func recordFeedback(artist: String, liked: Bool) {
        let k = artist.lowercased()
        if liked { skips[k] = max(0, (skips[k] ?? 0) - 0.5) }
        else { skips[k] = (skips[k] ?? 0) + 1 }
    }

    private func generate(count: Int) async -> [Track] {
        let pool = library().filter { $0.isPlayable }
        guard !pool.isEmpty else { return [] }
        let trackPlays = perTrackPlays()
        let albumPlays = perAlbumPlays()
        var out: [Track] = []
        var exhausted: Set<UUID> = []
        var lastArtist = context.last?.artist.lowercased()
        var attempts = 0
        while out.count < count && attempts < count * 8 {
            attempts += 1
            guard let album = chooseAlbum(from: pool, excludingArtist: lastArtist,
                                          exhausted: exhausted, albumPlays: albumPlays) else { break }
            let tracks = await resolveCached(album)
            guard let pick = pickTrack(tracks, trackPlays: trackPlays) else {
                exhausted.insert(album.id); continue
            }
            out.append(pick)
            usedTrackKeys.insert(key(for: pick))
            pushContext(album)
            lastArtist = album.artist.lowercased()
            maybeFetchSimilar(for: album.artist)
        }
        return out
    }

    private func chooseAlbum(from pool: [Album], excludingArtist: String?,
                             exhausted: Set<UUID>, albumPlays: [UUID: Int]) -> Album? {
        let eligible = pool.filter { !exhausted.contains($0.id) && (restrictTo?($0) ?? true) }
        guard !eligible.isEmpty else { return nil }
        let diverse = eligible.filter { $0.artist.lowercased() != excludingArtist }
        let candidates = diverse.isEmpty ? eligible : diverse
        if Double.random(in: 0..<1) < explorationRate { return candidates.randomElement() }
        let ranked = candidates.map { ($0, score($0, albumPlays: albumPlays)) }.sorted { $0.1 > $1.1 }
        return ranked.prefix(3).map(\.0).randomElement() ?? ranked.first?.0
    }

    private func score(_ candidate: Album, albumPlays: [UUID: Int]) -> Double {
        var s = 0.0
        for (i, ctx) in context.reversed().prefix(4).enumerated() {
            s += pow(0.6, Double(i)) * pairSimilarity(ctx, candidate)
        }
        s += log(1 + Double(albumPlays[candidate.id] ?? 0)) * 0.4
        if candidate.isFavourite { s += 0.6 }
        if let m = similar[candidate.artist.lowercased()] { s += m * 2.0 }
        s -= (skips[candidate.artist.lowercased()] ?? 0) * 1.5
        return s
    }

    private func pairSimilarity(_ a: Album, _ b: Album) -> Double {
        var s = 0.0
        if a.artist.caseInsensitiveCompare(b.artist) == .orderedSame { s += 3 }
        s += Double(overlap(genres(a), genres(b))) * 1.0
        if let la = a.label, let lb = b.label, !la.isEmpty, la.caseInsensitiveCompare(lb) == .orderedSame { s += 1 }
        s += Double(min(3, overlap(creditNames(a), creditNames(b)))) * 0.7
        if let ya = Int(a.year), let yb = Int(b.year), ya > 0, yb > 0 {
            s += max(0, 1 - Double(abs(ya - yb)) / 15) * 0.5
        }
        return s
    }

    private func pickTrack(_ tracks: [Track], trackPlays: [String: Int]) -> Track? {
        let unused = tracks.filter { !usedTrackKeys.contains(key(for: $0)) }
        guard !unused.isEmpty else { return nil }
        return unused.max { plays($0, trackPlays) < plays($1, trackPlays) }
    }

    private func maybeFetchSimilar(for artist: String) {
        let k = artist.lowercased()
        guard !k.isEmpty, !fetchedSimilarFor.contains(k), let key = RadioPrefs.lastfmKey else { return }
        fetchedSimilarFor.insert(k)
        Task { [weak self] in
            let result = await LastFMClient.similarArtists(to: artist, key: key)
            guard !result.isEmpty else { return }
            self?.similar.merge(result) { old, new in max(old, new) }
        }
    }

    private func resolveCached(_ album: Album) async -> [Track] {
        if let c = resolveCache[album.id] { return c }
        let t = await resolve(album); resolveCache[album.id] = t; return t
    }
    private func pushContext(_ album: Album) {
        context.append(album)
        if context.count > contextDepth { context.removeFirst() }
    }
    private func key(for t: Track) -> String { "\(t.albumID?.uuidString ?? "-")|\(t.trackIndex ?? -1)" }
    private func plays(_ t: Track, _ tp: [String: Int]) -> Int {
        tp["\(t.albumID?.uuidString ?? "-")|\(t.title.lowercased())"] ?? 0
    }
    private func genres(_ a: Album) -> Set<String> {
        Set((a.genre ?? "").split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces).lowercased() }.filter { !$0.isEmpty })
    }
    private func creditNames(_ a: Album) -> Set<String> {
        Set((a.credits ?? []).map { $0.name.lowercased() }.filter { !$0.isEmpty })
    }
    private func overlap(_ a: Set<String>, _ b: Set<String>) -> Int { a.intersection(b).count }
    private func perAlbumPlays() -> [UUID: Int] {
        var m: [UUID: Int] = [:]
        for e in history() where e.isRealListen { if let id = e.albumID { m[id, default: 0] += 1 } }
        return m
    }
    private func perTrackPlays() -> [String: Int] {
        var m: [String: Int] = [:]
        for e in history() where e.isRealListen {
            guard let id = e.albumID, !e.trackTitle.isEmpty else { continue }
            m["\(id.uuidString)|\(e.trackTitle.lowercased())", default: 0] += 1
        }
        return m
    }
}

// MARK: - Network reachability, trip prep, Bandcamp Friday, library health

import Network

/// Watches real network reachability (Wi-Fi / cellular up or down), so the UI can show an
/// "Offline" indicator on a plane rather than only reflecting Bandcamp-login state.
final class NetworkMonitor: @unchecked Sendable {
    private let monitor = NWPathMonitor()
    private let queue = DispatchQueue(label: "app.yoin.network-monitor")
    private var started = false
    /// (online, on cellular) — cellular = the path runs over a cellular interface (not Wi-Fi).
    var onChange: ((Bool, Bool) -> Void)?

    func start() {
        guard !started else { return }
        started = true
        monitor.pathUpdateHandler = { [weak self] path in
            let online = path.status == .satisfied
            let cellular = online && path.usesInterfaceType(.cellular) && !path.usesInterfaceType(.wifi)
            DispatchQueue.main.async { self?.onChange?(online, cellular) }
        }
        monitor.start(queue: queue)
    }
}

/// Tiny deterministic PRNG (xorshift64) so a trip's discovery picks are stable across recomputes.
struct SeededRNG: RandomNumberGenerator {
    private var state: UInt64
    init(seed: UInt64) { state = seed == 0 ? 0x9E3779B97F4A7C15 : seed }
    mutating func next() -> UInt64 {
        state ^= state << 13
        state ^= state >> 7
        state ^= state << 17
        return state
    }
}

/// Bandcamp Friday — the recurring day (first Friday of the month) when Bandcamp waives its
/// revenue share, so ~100% of a purchase reaches the artist. First-Friday heuristic.
enum BandcampFriday {
    static func isToday(_ date: Date = Date(), calendar: Calendar = .current) -> Bool {
        let c = calendar.dateComponents([.weekday, .day], from: date)
        return c.weekday == 6 && (c.day ?? 99) <= 7
    }
    static func next(after date: Date = Date(), calendar: Calendar = .current) -> Date? {
        var day = calendar.startOfDay(for: date)
        for _ in 0..<45 {
            if isToday(day, calendar: calendar) { return day }
            guard let n = calendar.date(byAdding: .day, value: 1, to: day) else { return nil }
            day = n
        }
        return nil
    }
    static func nextLabel(from date: Date = Date(), calendar: Calendar = .current) -> String? {
        guard let d = next(after: date, calendar: calendar) else { return nil }
        let f = DateFormatter()
        f.calendar = calendar
        f.setLocalizedDateFormatFromTemplate("EEEddMMM")
        return f.string(from: d)
    }
}

/// One album flagged by the local library-health scan, with a human reason.
struct LibraryIssue: Identifiable, Equatable {
    enum Kind: Equatable { case missingFile, noSource }
    let id: UUID
    let title: String
    let artist: String
    let reason: String
    let canRedownload: Bool
    var kind: Kind = .noSource
}


/// A file download with real byte progress: a delegate-based download task on its own session
/// (same configuration as `BandcampClient.session`, same cookie-stripping redirect guard), so
/// `didWriteData` reports every chunk. `total` is -1 when the server sends no Content-Length.
final class ProgressDownload: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    private let onProgress: @Sendable (Int64, Int64) -> Void
    private let redirectGuard = BandcampRedirectGuard()
    private var continuation: CheckedContinuation<(URL, URLResponse), Error>?
    private var kept: URL?
    private var logged = false

    private init(_ onProgress: @escaping @Sendable (Int64, Int64) -> Void) { self.onProgress = onProgress }

    static func run(_ request: URLRequest, progress: @escaping @Sendable (Int64, Int64) -> Void) async throws -> (URL, URLResponse) {
        let d = ProgressDownload(progress)
        let session = URLSession(configuration: BandcampClient.session.configuration, delegate: d, delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { c in
                d.continuation = c
                session.downloadTask(with: request).resume()
            }
        } onCancel: { session.invalidateAndCancel() }
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64,
                    totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        if !logged { logged = true; NSLog("Cabin download: first bytes, expected total \(totalBytesExpectedToWrite)") }
        onProgress(totalBytesWritten, totalBytesExpectedToWrite)
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        // The system deletes `location` when this returns: keep it.
        let keep = FileManager.default.temporaryDirectory.appendingPathComponent("cabin-dl-\(UUID().uuidString)")
        if (try? FileManager.default.moveItem(at: location, to: keep)) != nil { kept = keep }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        if let error { continuation?.resume(throwing: error) }
        else if let kept, let resp = task.response { continuation?.resume(returning: (kept, resp)) }
        else { continuation?.resume(throwing: URLError(.cannotCreateFile)) }
        continuation = nil
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest) async -> URLRequest? {
        await redirectGuard.urlSession(session, task: task, willPerformHTTPRedirection: response, newRequest: request)
    }
}

// MARK: Date-added ordering
extension Album {
    /// Newest first, for the "Added" sort: Bandcamp purchases and Mac imports interleave by their
    /// `dateAdded` (purchase date / import date). Albums with no known date go after the dated ones
    /// and keep their relative order, as do albums added at the same moment.
    static func sortedByDateAdded(_ list: [Album]) -> [Album] {
        list.enumerated().sorted { l, r in
            switch (l.element.dateAdded, r.element.dateAdded) {
            case let (a?, b?) where a != b: return a > b
            case (_?, nil): return true
            case (nil, _?): return false
            default: return l.offset < r.offset
            }
        }.map(\.element)
    }

    /// Imports made before `dateAdded` was set on import have none, so they all sorted to the end.
    /// Recover the import date from the copied file: when it landed in the library folder (else its
    /// creation date). Only `.local` albums with no date are touched.
    static func backfillImportDates(_ albums: inout [Album]) {
        for i in albums.indices where albums[i].source == .local && albums[i].dateAdded == nil {
            guard let file = albums[i].url ?? albums[i].localTracks?.first,
                  let v = try? file.resourceValues(forKeys: [.addedToDirectoryDateKey, .creationDateKey])
            else { continue }
            albums[i].dateAdded = v.addedToDirectoryDate ?? v.creationDate
        }
    }
}
