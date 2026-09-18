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
    /// A followed fan's "why I love this" note — set only for non-persisted friend-collection
    /// albums (never encoded; not in CodingKeys).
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
        case label, genre, credits, trackCredits, geniusCredits, bcCredits, discogsReleaseID, musicbrainzID, history
        case origTitle, origArtist, origArtworkURL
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

/// One personnel credit — e.g. role "Producer", name "Rick Rubin".
struct Credit: Codable, Hashable, Identifiable {
    var role: String
    var name: String
    var id: String { "\(role)—\(name)" }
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
    let streamURL: URL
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
    // Gradient fallback for the mini cover.
    var g0: Double = 0.28
    var g1: Double = 0.08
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

/// A listening "mood" for radio, mapped to genre-tag keywords (no audio features, so mood is
/// inferred from the genres enriched onto albums).
enum Mood: String, CaseIterable, Identifiable, Codable {
    case chill, energetic, focus, party, latenight
    case melancholy, dreamy, groovy, heavy, global, uplifting

    var id: String { rawValue }

    var label: String {
        switch self {
        case .chill: return "Chill"
        case .energetic: return "Energetic"
        case .focus: return "Focus"
        case .party: return "Party"
        case .latenight: return "Late night"
        case .melancholy: return "Melancholy"
        case .dreamy: return "Dreamy"
        case .groovy: return "Groovy"
        case .heavy: return "Heavy"
        case .global: return "Global"
        case .uplifting: return "Uplifting"
        }
    }

    var symbol: String {
        switch self {
        case .chill: return "cloud.moon"
        case .energetic: return "bolt.fill"
        case .focus: return "brain.head.profile"
        case .party: return "figure.dance"
        case .latenight: return "moon.stars.fill"
        case .melancholy: return "cloud.rain"
        case .dreamy: return "sparkles"
        case .groovy: return "music.quarternote.3"
        case .heavy: return "flame.fill"
        case .global: return "globe"
        case .uplifting: return "sun.max.fill"
        }
    }

    var keywords: [String] {
        switch self {
        case .chill:
            return ["ambient", "downtempo", "chill", "chillout", "chillwave", "lo-fi", "lofi",
                    "dream", "folk", "acoustic", "singer-songwriter", "soul", "jazz", "blues",
                    "new age", "world", "reggae", "dub", "bossa", "mellow", "soft", "balearic",
                    "field recording", "nature", "meditation", "relax", "calm", "shoegaze", "slowcore"]
        case .energetic:
            return ["techno", "house", "drum", "dnb", "d&b", "jungle", "punk", "rock", "metal",
                    "hardcore", "hardstyle", "hard techno", "dance", "edm", "electro", "electronic",
                    "breakbeat", "breaks", "dubstep", "bass", "trance", "garage", "grunge", "thrash",
                    "indie", "alternative", "big beat", "gabber", "rave", "industrial", "noise",
                    "speedcore", "acid", "footwork", "juke"]
        case .focus:
            return ["ambient", "classical", "modern classical", "contemporary classical", "neo-classical",
                    "instrumental", "piano", "minimal", "drone", "post-rock", "soundtrack", "score",
                    "stage & screen", "study", "meditation", "new age", "field recording", "generative",
                    "idm", "glitch", "spacemusic", "textures"]
        case .party:
            return ["house", "disco", "funk", "pop", "hip hop", "hip-hop", "hiphop", "rap", "trap",
                    "dance", "afro", "afrobeat", "reggaeton", "latin", "dancehall", "ska", "soca",
                    "grime", "r&b", "rnb", "boogie", "electro-pop", "electropop", "synth-pop",
                    "synthpop", "k-pop", "club", "party", "groove", "nu-disco"]
        case .latenight:
            return ["r&b", "rnb", "soul", "neo-soul", "jazz", "trip hop", "trip-hop",
                    "downtempo", "ambient", "synth", "synthwave", "chillout", "smooth", "dub",
                    "dream pop", "quiet storm", "lo-fi", "lofi", "sensual", "late night", "nocturnal",
                    "slow", "sultry"]
        case .melancholy:
            return ["sad", "melancholy", "melancholic", "emo", "slowcore", "shoegaze", "doom",
                    "dark", "darkwave", "post-punk", "gothic", "goth", "mournful", "sorrow",
                    "somber", "blues", "drone", "ambient", "lament", "elegy", "ethereal wave",
                    "coldwave", "dark ambient", "post-rock"]
        case .dreamy:
            return ["dream pop", "dreampop", "shoegaze", "ethereal", "ambient", "chillwave",
                    "vaporwave", "dreamy", "atmospheric", "hypnagogic", "psychedelic", "space",
                    "spacemusic", "gaze", "washed out", "hazy", "dream"]
        case .groovy:
            return ["funk", "disco", "groove", "groovy", "soul", "boogie", "nu-disco", "nu disco",
                    "jazz-funk", "jazz funk", "acid jazz", "afrobeat", "funky", "g-funk", "neo-soul",
                    "rare groove", "breaks", "beats", "hip hop", "hip-hop"]
        case .heavy:
            return ["metal", "hardcore", "punk", "thrash", "doom", "sludge", "death metal",
                    "black metal", "grindcore", "noise", "industrial", "hard rock", "heavy",
                    "metalcore", "post-hardcore", "screamo", "crust", "powerviolence", "gabber",
                    "speedcore", "hard techno"]
        case .global:
            return ["afrobeat", "afro", "afrobeats", "latin", "reggae", "dub", "dancehall",
                    "reggaeton", "cumbia", "highlife", "world", "bossa", "samba", "soca",
                    "amapiano", "k-pop", "j-pop", "flamenco", "balkan", "gqom", "world music",
                    "tropical", "salsa", "mbalax", "desert blues"]
        case .uplifting:
            return ["pop", "indie pop", "sunshine", "happy", "feel-good", "feelgood", "uplifting",
                    "tropical", "sunny", "power pop", "jangle pop", "twee", "bubblegum",
                    "surf", "indie", "summer", "joyful", "bright", "anthemic"]
        }
    }

    func matches(_ genre: String?) -> Bool {
        guard let g = genre?.lowercased(), !g.isEmpty else { return false }
        return keywords.contains { g.contains($0) }
    }

    var lastfmTag: String {
        switch self {
        case .chill: return "chillout"
        case .energetic: return "energetic"
        case .focus: return "instrumental"
        case .party: return "party"
        case .latenight: return "late night"
        case .melancholy: return "melancholy"
        case .dreamy: return "dreamy"
        case .groovy: return "funk"
        case .heavy: return "heavy"
        case .global: return "world"
        case .uplifting: return "feel good"
        }
    }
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
    static var moodOnline: Bool {
        get { UserDefaults.standard.bool(forKey: "yoin.moodOnline") }
        set { UserDefaults.standard.set(newValue, forKey: "yoin.moodOnline") }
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

    private struct TagArtistsResponse: Decodable {
        struct Wrapper: Decodable { let artist: [Artist]? }
        struct Artist: Decodable { let name: String }
        let topartists: Wrapper?
    }
    static func topArtists(forTag tag: String, key: String, limit: Int = 200) async -> [String: Double] {
        guard !tag.isEmpty, var comps = URLComponents(string: "https://ws.audioscrobbler.com/2.0/") else { return [:] }
        comps.queryItems = [
            .init(name: "method", value: "tag.gettopartists"),
            .init(name: "tag", value: tag),
            .init(name: "api_key", value: key),
            .init(name: "limit", value: String(limit)),
            .init(name: "format", value: "json")
        ]
        guard let url = comps.url else { return [:] }
        var req = URLRequest(url: url); req.timeoutInterval = 8
        do {
            let (data, resp) = try await URLSession.shared.data(for: req)
            guard (resp as? HTTPURLResponse)?.statusCode == 200 else { return [:] }
            let decoded = try JSONDecoder().decode(TagArtistsResponse.self, from: data)
            let names = decoded.topartists?.artist ?? []
            var out: [String: Double] = [:]
            for (i, a) in names.enumerated() {
                out[a.name.lowercased()] = 1 - Double(i) / Double(max(1, names.count))
            }
            return out
        } catch { return [:] }
    }
}

/// What a saved radio station is seeded from — a recipe, regenerated fresh on play.
enum RadioSeed: Codable, Equatable {
    case mood(Mood)
    case artist(String)
    case album(title: String, artist: String)
    case place(String)

    var icon: String {
        switch self {
        case .mood(let m): return m.symbol
        case .artist: return "person.fill"
        case .album: return "square.stack"
        case .place: return "mappin.and.ellipse"
        }
    }
    var kindLabel: String {
        switch self {
        case .mood: return "Mix"
        case .artist: return "Artist"
        case .album: return "Album"
        case .place: return "Place"
        }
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
        return list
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
    var onChange: ((Bool) -> Void)?

    func start() {
        guard !started else { return }
        started = true
        monitor.pathUpdateHandler = { [weak self] path in
            let online = path.status == .satisfied
            DispatchQueue.main.async { self?.onChange?(online) }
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
