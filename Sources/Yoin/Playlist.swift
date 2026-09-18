import Foundation

/// One track inside a playlist. Denormalised (title/artist/cover) so a playlist stays
/// readable even if the album is later removed, but keyed by `albumID` + `trackIndex`
/// so playback can re-resolve fresh stream URLs (Bandcamp links expire).
struct PlaylistTrack: Identifiable, Codable, Equatable {
    var id = UUID()
    var albumID: UUID
    var albumTitle: String
    var artist: String
    var title: String
    /// Position of this track within its album's resolved track list.
    var trackIndex: Int
    var artworkURL: URL?
    var artworkData: Data?
    var g0: Double = 0.28
    var g1: Double = 0.08
}

/// One album inside a Set — a "vinyl box" of whole albums you flip through and reorder.
/// Denormalised (title/artist/cover) so the box still renders if the album is later removed,
/// but `id` matches the album's id so tapping a cover can open the real album page.
struct SetAlbum: Identifiable, Codable, Equatable {
    var id: UUID
    var title: String
    var artist: String
    var artworkURL: URL?
    var artworkData: Data?
    var g0: Double = 0.28
    var g1: Double = 0.08
}

/// What a `Playlist` record actually is: a track list (playlist) or a box of whole albums (set).
enum PlaylistKind: String, Codable { case playlist, set }

/// A user-built, ordered collection — either of tracks (`.playlist`) or whole albums (`.set`).
struct Playlist: Identifiable, Codable, Equatable {
    var id = UUID()
    var name: String
    /// Defaulted so existing on-disk records (written before Sets) decode as plain playlists.
    var kind: PlaylistKind = .playlist
    var tracks: [PlaylistTrack] = []
    /// Ordered whole-album members; only used when `kind == .set`.
    var albumRefs: [SetAlbum] = []
    var createdAt: Date = Date()
    /// A user-chosen cover image (PNG), overriding the auto-generated cover mosaic.
    var coverImageData: Data?
    /// When set, this is a smart playlist whose tracks are recomputed from a rule (read-only).
    /// Optional so existing on-disk records decode unchanged.
    var smart: SmartRule?
    var isSmart: Bool { smart != nil }

    var isEmpty: Bool { kind == .set ? albumRefs.isEmpty : tracks.isEmpty }

    /// Number of members, kind-aware (albums for a set, tracks for a playlist).
    var itemCount: Int { kind == .set ? albumRefs.count : tracks.count }
    var itemCountLabel: String {
        let noun = kind == .set ? "album" : "track"
        return "\(itemCount) \(noun)\(itemCount == 1 ? "" : "s")"
    }

    /// Distinct album covers (front of the list first) for the stacked mosaic thumbnail.
    /// Sets map their album members through the same `PlaylistTrack` cover shape so the
    /// mosaic/rail rows work unchanged.
    var coverTracks: [PlaylistTrack] {
        if kind == .set {
            return albumRefs.map {
                PlaylistTrack(albumID: $0.id, albumTitle: $0.title, artist: $0.artist,
                              title: $0.title, trackIndex: 0,
                              artworkURL: $0.artworkURL, artworkData: $0.artworkData,
                              g0: $0.g0, g1: $0.g1)
            }
        }
        var seen = Set<UUID>()
        return tracks.filter { seen.insert($0.albumID).inserted }
    }
}

/// Persists playlists next to the library / history, in the app-support "Vinyl" folder.
enum PlaylistStore {
    private static var fileURL: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        let dir = base.appendingPathComponent("Vinyl", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("playlists.json")
    }

    static func load() -> [Playlist] {
        guard let data = try? Data(contentsOf: fileURL),
              let lists = try? JSONDecoder().decode([Playlist].self, from: data) else { return [] }
        return lists
    }

    static func save(_ lists: [Playlist]) {
        guard let data = try? JSONEncoder().encode(lists) else { return }
        try? data.write(to: fileURL, options: .atomic)
    }
}

/// The recipe behind an auto-generated ("smart") playlist: its track list is recomputed from
/// listening history + the library instead of being hand-curated. (The macOS `.tempo` rule is
/// omitted on iOS — it needs the BPM/tempo analyzers, which aren't ported yet.)
enum SmartRule: Codable, Equatable {
    /// Tracks from the albums you've played the least (never-played first) — buried treasure.
    case rarelyPlayed
    /// The most-played tracks in a calendar period. `month == nil` means the whole year.
    case bestOf(year: Int, month: Int?)

    var defaultName: String {
        switch self {
        case .rarelyPlayed: return "Rarely played"
        case .bestOf(let year, let month):
            if let month { return "Best of \(SmartRule.monthName(month)) \(year)" }
            return "Best of \(year)"
        }
    }

    var blurb: String {
        switch self {
        case .rarelyPlayed: return "Albums you've been neglecting"
        case .bestOf(_, let month):
            return month == nil ? "Your most-played tracks this year" : "Your most-played tracks this month"
        }
    }

    var symbol: String {
        switch self {
        case .rarelyPlayed: return "sparkles"
        case .bestOf: return "trophy.fill"
        }
    }

    static func monthName(_ m: Int) -> String {
        let symbols = DateFormatter().standaloneMonthSymbols ?? []
        return symbols.indices.contains(m - 1) ? symbols[m - 1].capitalized : "—"
    }
}

/// Turns a `SmartRule` into an ordered track list. `resolve` maps an album to its playable tracks.
@MainActor
enum SmartPlaylistBuilder {
    static let trackLimit = 40
    static let perAlbum = 3

    static func build(_ rule: SmartRule,
                      albums: [Album],
                      history: [PlayEvent],
                      resolve: (Album) async -> [Track]) async -> [PlaylistTrack] {
        switch rule {
        case .rarelyPlayed:
            return await rarelyPlayed(albums: albums, history: history, resolve: resolve)
        case .bestOf(let year, let month):
            return await bestOf(year: year, month: month, albums: albums, history: history, resolve: resolve)
        }
    }

    private static func rarelyPlayed(albums: [Album],
                                     history: [PlayEvent],
                                     resolve: (Album) async -> [Track]) async -> [PlaylistTrack] {
        var plays: [UUID: Int] = [:]
        for e in history where e.isRealListen {
            if let id = e.albumID { plays[id, default: 0] += 1 }
        }
        let ranked = albums.filter { $0.isPlayable }.sorted {
            let a = plays[$0.id] ?? 0, b = plays[$1.id] ?? 0
            if a != b { return a < b }
            return $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending
        }
        var result: [PlaylistTrack] = []
        for album in ranked {
            if result.count >= trackLimit { break }
            let tracks = await resolve(album)
            for (i, t) in tracks.prefix(perAlbum).enumerated() {
                result.append(entry(album: album, index: i, title: t.title))
                if result.count >= trackLimit { break }
            }
        }
        return result
    }

    private static func bestOf(year: Int, month: Int?,
                               albums: [Album],
                               history: [PlayEvent],
                               resolve: (Album) async -> [Track]) async -> [PlaylistTrack] {
        let calendar = Calendar.current
        let inPeriod = history.filter { e in
            guard e.isRealListen else { return false }
            let c = calendar.dateComponents([.year, .month], from: e.date)
            guard c.year == year else { return false }
            return month == nil || c.month == month
        }
        struct Key: Hashable { let album: UUID; let title: String }
        var counts: [Key: Int] = [:]
        var order: [Key] = []
        var firstSeen: [Key: Int] = [:]
        for e in inPeriod {
            guard let id = e.albumID, !e.trackTitle.isEmpty else { continue }
            let k = Key(album: id, title: e.trackTitle.lowercased())
            if counts[k] == nil { firstSeen[k] = order.count; order.append(k) }
            counts[k, default: 0] += 1
        }
        let ranked = order.sorted {
            let ca = counts[$0] ?? 0, cb = counts[$1] ?? 0
            return ca != cb ? ca > cb : (firstSeen[$0] ?? 0) < (firstSeen[$1] ?? 0)
        }
        var resolvedCache: [UUID: [Track]] = [:]
        var result: [PlaylistTrack] = []
        for k in ranked {
            if result.count >= trackLimit { break }
            guard let album = albums.first(where: { $0.id == k.album }) else { continue }
            let tracks: [Track]
            if let c = resolvedCache[k.album] { tracks = c }
            else { tracks = await resolve(album); resolvedCache[k.album] = tracks }
            let want = normalize(k.title)
            let index = tracks.firstIndex { $0.title.lowercased() == k.title }
                ?? tracks.firstIndex { normalize($0.title) == want }
                ?? tracks.firstIndex { let n = normalize($0.title); return n.hasPrefix(want) || want.hasPrefix(n) }
            guard let index else { continue }
            result.append(entry(album: album, index: index, title: tracks[index].title))
        }
        return result
    }

    private static func normalize(_ s: String) -> String {
        let cleaned = s.lowercased().unicodeScalars.map {
            CharacterSet.alphanumerics.contains($0) ? Character($0) : " "
        }
        return String(cleaned).split(separator: " ").joined(separator: " ")
    }

    private static func entry(album: Album, index: Int, title: String) -> PlaylistTrack {
        PlaylistTrack(albumID: album.id, albumTitle: album.title, artist: album.artist,
                      title: title, trackIndex: index,
                      artworkURL: album.artworkURL, artworkData: album.artworkData,
                      g0: album.g0, g1: album.g1)
    }
}

/// Persists individually-liked tracks (distinct from whole-album favourites), in the same
/// "Vinyl" folder. A liked song is a `PlaylistTrack` keyed by albumID + trackIndex.
enum LikedSongsStore {
    private static var fileURL: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        let dir = base.appendingPathComponent("Vinyl", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("liked.json")
    }

    static func load() -> [PlaylistTrack] {
        guard let data = try? Data(contentsOf: fileURL),
              let list = try? JSONDecoder().decode([PlaylistTrack].self, from: data) else { return [] }
        return list
    }

    static func save(_ list: [PlaylistTrack]) {
        guard let data = try? JSONEncoder().encode(list) else { return }
        try? data.write(to: fileURL, options: .atomic)
    }
}
