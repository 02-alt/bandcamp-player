import Foundation

/// One album's standing in a year-end recap: how much it was played, plus the
/// live artwork / Bandcamp link joined back from the current library.
public struct RecapItem: Identifiable, Sendable {
    public var albumID: UUID?
    public var title: String
    public var artist: String
    /// Number of real listens (skips excluded).
    public var plays: Int
    /// Total seconds spent on this album across the year (partial plays included).
    public var seconds: Double
    public var artworkURL: URL?
    /// Embedded artwork from imported/local files (which have no artworkURL).
    public var artworkData: Data?
    /// Bandcamp public album page — powers the "Buy on Bandcamp" link in shares.
    public var bandcampURL: String?
    /// Bought on Bandcamp (vs imported files) — the Most-played "Bandcamp" filter.
    public var owned = false

    public var id: String { albumID?.uuidString ?? "\(title)|\(artist)" }

    public init(albumID: UUID? = nil, title: String, artist: String, plays: Int, seconds: Double,
                artworkURL: URL? = nil, artworkData: Data? = nil, bandcampURL: String? = nil, owned: Bool = false) {
        self.albumID = albumID; self.title = title; self.artist = artist; self.plays = plays
        self.seconds = seconds; self.artworkURL = artworkURL; self.artworkData = artworkData
        self.bandcampURL = bandcampURL; self.owned = owned
    }
}

/// The top album of a single month — powers the "your year, month by month" filmstrip.
public struct MonthTop: Identifiable, Sendable {
    public var month: Int          // 1…12
    public var item: RecapItem
    /// That month's most-played albums (≤ 5), `plays` counted within the month.
    public var top: [RecapItem] = []
    public var id: Int { month }

    public init(month: Int, item: RecapItem, top: [RecapItem] = []) {
        self.month = month; self.item = item; self.top = top
    }
}

/// An artist's standing in a recap — `item` is their most-played album (for the cover / link).
public struct RecapArtist: Identifiable, Sendable {
    public var name: String
    public var plays: Int
    public var item: RecapItem
    public var id: String { name }

    public init(name: String, plays: Int, item: RecapItem) {
        self.name = name; self.plays = plays; self.item = item
    }
}

/// A song's standing in a recap — `album` is the album it was played from.
public struct RecapTrack: Identifiable, Sendable {
    public var title: String
    public var artist: String
    public var plays: Int
    public var seconds: Double
    public var album: RecapItem
    public var id: String { "\(album.id)|\(title)" }

    public init(title: String, artist: String, plays: Int, seconds: Double, album: RecapItem) {
        self.title = title; self.artist = artist; self.plays = plays; self.seconds = seconds; self.album = album
    }
}

/// One album listened to on a given day, with how long — for the month calendar's day detail.
public struct DayAlbum: Identifiable, Sendable {
    public var item: RecapItem
    public var minutes: Double
    public var id: String { item.id }

    public init(item: RecapItem, minutes: Double) { self.item = item; self.minutes = minutes }
}

/// An album bought on Bandcamp during the period — `item.plays` is its plays in that period.
public struct BoughtAlbum: Identifiable, Sendable {
    public var item: RecapItem
    public var date: Date
    public var id: String { item.id }

    public init(item: RecapItem, date: Date) { self.item = item; self.date = date }
}

/// An artist you own music by and played this year — for the "who you backed" list.
public struct SupportedArtist: Identifiable, Sendable {
    public var name: String
    public var plays: Int
    public var albumsOwned: Int
    public var artworkData: Data?
    public var artworkURL: URL?
    public var bandcampURL: String?
    public var id: String { name.lowercased() }

    public init(name: String, plays: Int, albumsOwned: Int, artworkData: Data? = nil,
                artworkURL: URL? = nil, bandcampURL: String? = nil) {
        self.name = name; self.plays = plays; self.albumsOwned = albumsOwned
        self.artworkData = artworkData; self.artworkURL = artworkURL; self.bandcampURL = bandcampURL
    }
}

/// A playful archetype summarising the year, derived from the listening shape.
public struct Persona: Sendable {
    public var title: String
    public var blurb: String
    public var symbol: String

    public init(title: String, blurb: String, symbol: String) {
        self.title = title; self.blurb = blurb; self.symbol = symbol
    }
}

/// "How you listened to this album" — per-album detail shown when you tap a cover/row.
public struct AlbumInsight: Identifiable, Sendable {
    public var id: String
    public var title: String
    public var artist: String
    public var albumID: UUID?
    public var artworkData: Data?
    public var artworkURL: URL?
    public var plays: Int
    public var minutes: Int
    public var topTrack: String?
    public var topTrackPlays: Int
    public var peakMonth: Int?          // 1…12
    public var longestStreak: Int
    public var firstListen: Date?
    public var lastListen: Date?

    public init(id: String, title: String, artist: String, albumID: UUID?, artworkData: Data?, artworkURL: URL?,
                plays: Int, minutes: Int, topTrack: String?, topTrackPlays: Int, peakMonth: Int?,
                longestStreak: Int, firstListen: Date?, lastListen: Date?) {
        self.id = id; self.title = title; self.artist = artist; self.albumID = albumID
        self.artworkData = artworkData; self.artworkURL = artworkURL; self.plays = plays
        self.minutes = minutes; self.topTrack = topTrack; self.topTrackPlays = topTrackPlays
        self.peakMonth = peakMonth; self.longestStreak = longestStreak
        self.firstListen = firstListen; self.lastListen = lastListen
    }

    public var asRecapItem: RecapItem {
        RecapItem(albumID: albumID, title: title, artist: artist, plays: plays,
                  seconds: 0, artworkURL: artworkURL, artworkData: artworkData)
    }
}

/// A year's (or one month's) listening recap: albums ranked by plays, plus headline stats.
public struct Recap: Sendable {
    public var year: Int
    /// 1…12 for a monthly recap, nil for the whole year.
    public var month: Int? = nil
    /// Albums with ≥1 real listen, sorted by plays (then time) descending.
    public var items: [RecapItem]
    public var totalSeconds: Double
    public var albumCount: Int
    public var topArtist: String?
    /// Most-played artists (≤ 5), plays summed over their albums.
    public var topArtists: [RecapArtist] = []
    /// Most-played songs (≤ 5), real listens only.
    public var topTracks: [RecapTrack] = []

    // MARK: Year-in-review stats (all default to empty so partial builds/older call sites work)
    public var totalPlays: Int = 0
    public var topArtistPlays: Int = 0
    public var distinctArtists: Int = 0
    /// Albums whose first-ever listen (across all history) landed in this year.
    public var discoveryCount: Int = 0
    /// Longest run of consecutive calendar days with a real listen.
    public var longestStreak: Int = 0
    /// Hour of day (0…23) you played most, or nil if unknown.
    public var peakHour: Int? = nil
    public var topGenres: [NamedCount] = []
    public var genreCount: Int = 0
    public var months: [MonthTop] = []
    // Support angle (Bandcamp is owned music, not streams):
    public var ownedArtists: Int = 0        // distinct owned artists you played this year
    public var ownedAlbums: Int = 0         // owned albums you played this year
    public var collectionSize: Int = 0      // total Bandcamp albums in the library
    public var percentOwned: Int = 0        // % of this year's plays that were music you own (0…100)
    /// Owned artists you played, most-played first — the iPhone recap's "who you backed" list.
    public var topSupportedArtists: [SupportedArtist] = []
    /// Bandcamp albums whose purchase date (dateAdded) is in the period, newest first.
    public var bought: [BoughtAlbum] = []
    public var labelCount: Int = 0          // distinct labels in the owned collection
    public var topLabel: String? = nil      // label you own the most from
    public var albumsAddedThisYear: Int = 0 // owned albums whose dateAdded is in this year (needs data)
    public var newlySupportedArtists: Int = 0 // artists whose whole owned catalogue was added this year
    /// Minutes listened per day of the month (1…31) — the monthly calendar. Empty for years.
    public var dailyMinutes: [Int: Double] = [:]
    /// The day's most-listened albums (top 3, by minutes), per day of the month.
    public var dailyTop: [Int: [DayAlbum]] = [:]

    public init(year: Int, month: Int? = nil, items: [RecapItem], totalSeconds: Double, albumCount: Int,
                topArtist: String?, topArtists: [RecapArtist] = [], topTracks: [RecapTrack] = [],
                totalPlays: Int = 0, topArtistPlays: Int = 0, distinctArtists: Int = 0,
                discoveryCount: Int = 0, longestStreak: Int = 0, peakHour: Int? = nil,
                topGenres: [NamedCount] = [], genreCount: Int = 0, months: [MonthTop] = [],
                ownedArtists: Int = 0, ownedAlbums: Int = 0, collectionSize: Int = 0, percentOwned: Int = 0,
                topSupportedArtists: [SupportedArtist] = [], bought: [BoughtAlbum] = [],
                labelCount: Int = 0, topLabel: String? = nil, albumsAddedThisYear: Int = 0,
                newlySupportedArtists: Int = 0, dailyMinutes: [Int: Double] = [:], dailyTop: [Int: [DayAlbum]] = [:]) {
        self.year = year; self.month = month; self.items = items; self.totalSeconds = totalSeconds
        self.albumCount = albumCount; self.topArtist = topArtist; self.topArtists = topArtists
        self.topTracks = topTracks; self.totalPlays = totalPlays; self.topArtistPlays = topArtistPlays
        self.distinctArtists = distinctArtists; self.discoveryCount = discoveryCount
        self.longestStreak = longestStreak; self.peakHour = peakHour; self.topGenres = topGenres
        self.genreCount = genreCount; self.months = months; self.ownedArtists = ownedArtists
        self.ownedAlbums = ownedAlbums; self.collectionSize = collectionSize; self.percentOwned = percentOwned
        self.topSupportedArtists = topSupportedArtists; self.bought = bought; self.labelCount = labelCount
        self.topLabel = topLabel; self.albumsAddedThisYear = albumsAddedThisYear
        self.newlySupportedArtists = newlySupportedArtists; self.dailyMinutes = dailyMinutes
        self.dailyTop = dailyTop
    }

    /// "October 2026" / "2026".
    public var periodName: String { month.map { "\(Self.monthName($0)) \(year)" } ?? String(year) }
    /// "October" / "2026" — for "in …" phrases inside the recap.
    public var shortPeriod: String { month.map { Self.monthName($0) } ?? String(year) }
    /// "this month" / "this year".
    public var thisPeriod: String { month == nil ? "this year" : "this month" }
    /// Back-compat alias — older iOS call sites used `totalListens` for the play count.
    public var totalListens: Int { totalPlays }

    public var isEmpty: Bool { items.isEmpty }
    public var totalHours: Double { totalSeconds / 3600 }
    public var totalMinutes: Int { max(0, Int((totalSeconds / 60).rounded())) }
    public var topArtistShare: Double { totalPlays > 0 ? Double(topArtistPlays) / Double(totalPlays) : 0 }

    /// The N most-played albums — for the spiral centre and the share link.
    public func top(_ n: Int) -> [RecapItem] { Array(items.prefix(n)) }

    /// A fun archetype for the year, picked from the strongest signal.
    public var persona: Persona {
        if discoveryCount >= max(12, albumCount / 2), discoveryCount > 0 {
            return Persona(title: "The Explorer", blurb: "You chased down \(discoveryCount) records you'd never heard before.", symbol: "safari")
        }
        if let a = topArtist, topArtistShare >= 0.35 {
            return Persona(title: "One-Artist Devotee", blurb: "This year your ears belonged to \(a).", symbol: "heart.circle")
        }
        if genreCount >= 6 {
            return Persona(title: "Genre Nomad", blurb: "You roamed across \(genreCount) different genres.", symbol: "shuffle")
        }
        switch peakHour ?? 20 {
        case 5..<11:  return Persona(title: "Early Bird", blurb: "Mornings were your soundtrack.", symbol: "sunrise")
        case 11..<17: return Persona(title: "Daylight Spinner", blurb: "You kept the day moving to music.", symbol: "sun.max")
        case 17..<23: return Persona(title: "Evening Listener", blurb: "The night drew in with a record on.", symbol: "sunset")
        default:      return Persona(title: "Night Owl", blurb: "The small hours were yours.", symbol: "moon.stars")
        }
    }

    /// "1 AM", "9 PM" … for the peak-hour card.
    public var peakHourLabel: String? {
        guard let h = peakHour else { return nil }
        let am = h < 12
        let twelve = h % 12 == 0 ? 12 : h % 12
        return "\(twelve) \(am ? "AM" : "PM")"
    }

    /// The month's standalone name ("October"), or "—" outside 1…12. Same as the apps'
    /// `SmartRule.monthName`.
    public static func monthName(_ m: Int) -> String {
        let symbols = DateFormatter().standaloneMonthSymbols ?? []
        return symbols.indices.contains(m - 1) ? symbols[m - 1].capitalized : "—"
    }
}

/// A calendar month, orderable — the Recap's month navigator steps through these.
public struct YearMonth: Hashable, Comparable, Sendable {
    public let year: Int
    public let month: Int
    public init(year: Int, month: Int) { self.year = year; self.month = month }
    public static func < (a: YearMonth, b: YearMonth) -> Bool { (a.year, a.month) < (b.year, b.month) }
}

/// Identifies the month a listening receipt summarises (used to drive the sheet).
public struct ReceiptMonth: Identifiable, Equatable, Sendable {
    public let year: Int
    public let month: Int
    public init(year: Int, month: Int) { self.year = year; self.month = month }
    public var id: Int { year * 100 + month }
    public var name: String { "\(Recap.monthName(month)) \(year)" }
}
