import SwiftUI
import CabinCore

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

    // MARK: Bandcamp liner notes (album description + free-text credits)
    var about: String? = nil
    var bcCredits: String? = nil
    /// Set once we've fetched the notes, so an album with none isn't re-scraped every open.
    var notesLoaded: Bool = false

    /// When this album first appeared in the collection during a Bandcamp sync. `nil` for albums
    /// that predate this being tracked (unknown) — the recap's "added this year" counts only
    /// albums with a known date, so first-sync backfill can't inflate it.
    var dateAdded: Date? = nil

    /// A followed fan's "why I love this" note, when this album is shown in a friend's
    /// collection. Transient (not persisted) — only ever set on friend-browsing albums.
    var friendReview: String? = nil

    // MARK: Bandcamp availability (dead-album detector)
    /// Whether this album's Bandcamp page still exists, per the last health scan. `nil` = never
    /// checked. Only ever set for `.bandcamp` albums that have a `bandcampItemURL`.
    var availability: Availability? = nil
    /// When availability was last confirmed (alive or removed), for a "checked N ago" hint.
    var availabilityCheckedAt: Date? = nil
    /// Set while a Bandcamp album is a pre-order: its release date and full tracklist (only
    /// some tracks are out). Cleared once it's released. nil for everything else.
    var preorder: Preorder? = nil

    enum Availability: String, Codable { case ok, removed }

    /// Removed from Bandcamp but we still hold the downloaded files — safe, just archived.
    var isArchived: Bool { availability == .removed && isDownloaded }
    /// Removed from Bandcamp and never downloaded — the stream is gone for good.
    var isLost: Bool { availability == .removed && !isDownloaded }

    private enum CodingKeys: String, CodingKey {
        case id, title, artist, year, format, lossless, g0, g1
        case url, artworkData, artworkURL, source, bandcampItemURL, bandcampDownloadURL, localTracks, isFavourite
        case label, genre, credits, trackCredits, geniusCredits, discogsReleaseID, musicbrainzID, history
        case origTitle, origArtist, origArtworkURL
        case about, bcCredits, notesLoaded, dateAdded
        case availability, availabilityCheckedAt
        case preorder   // NB: a new stored field must be listed here or it isn't saved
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

    var artwork: NSImage? {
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

    /// Newest release year first; within a year, newest added first, so imports interleave with
    /// Bandcamp purchases instead of always trailing them (the stored order puts imports last).
    static func sortedByYear(_ list: [Album]) -> [Album] {
        sortedByDateAdded(list).enumerated().sorted {
            $0.element.year != $1.element.year ? $0.element.year > $1.element.year : $0.offset < $1.offset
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

/// One personnel credit — e.g. role "Producer", name "Rick Rubin".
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
struct Track: Identifiable, Sendable {
    var id = UUID()
    let title: String
    let artist: String
    let streamURL: URL
    var artworkURL: URL? = nil
    var artworkData: Data? = nil
    /// The album this track was resolved from — lets history & Now Playing attribute a
    /// track to its album even during playlist playback (where the queue mixes albums).
    var albumID: UUID? = nil
    /// This track's position within its source album — so a single now-playing track can be
    /// added to a playlist and re-resolved to the right stream later.
    var trackIndex: Int? = nil
    /// Track length in seconds, when known (from Bandcamp's `trackinfo`). `nil` for sources that
    /// don't report it. Used by the unbox card's tracklist / total-length line.
    var duration: TimeInterval? = nil
    // Gradient fallback for the mini cover.
    var g0: Double = 0.28
    var g1: Double = 0.08

    /// The same track under a fresh id — for queueing a track that may already be in the queue,
    /// since duplicate ids break Up Next's `ForEach` (missing rows, broken reorder).
    var reissued: Track { var t = self; t.id = UUID(); return t }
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
