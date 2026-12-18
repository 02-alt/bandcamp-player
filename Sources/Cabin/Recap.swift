import Foundation
import CabinCore

/// One album's standing in a year-end recap: how much it was played, plus the
/// live artwork / Bandcamp link joined back from the current library.
struct RecapItem: Identifiable {
    var albumID: UUID?
    var title: String
    var artist: String
    /// Number of real listens (skips excluded).
    var plays: Int
    /// Total seconds spent on this album across the year (partial plays included).
    var seconds: Double
    var artworkURL: URL?
    /// Embedded artwork from imported/local files (which have no artworkURL).
    var artworkData: Data?
    /// Bandcamp public album page — powers the "Buy on Bandcamp" link in shares.
    var bandcampURL: String?
    /// Bought on Bandcamp (vs imported files) — the Most-played "Bandcamp" filter.
    var owned = false

    var id: String { albumID?.uuidString ?? "\(title)|\(artist)" }
}

/// The top album of a single month — powers the "your year, month by month" filmstrip.
struct MonthTop: Identifiable {
    var month: Int          // 1…12
    var item: RecapItem
    /// That month's most-played albums (≤ 5), `plays` counted within the month.
    var top: [RecapItem] = []
    var id: Int { month }
}

/// An artist's standing in a recap — `item` is their most-played album (for the cover / link).
struct RecapArtist: Identifiable {
    var name: String
    var plays: Int
    var item: RecapItem
    var id: String { name }
}

/// A song's standing in a recap — `album` is the album it was played from.
struct RecapTrack: Identifiable {
    var title: String
    var artist: String
    var plays: Int
    var seconds: Double
    var album: RecapItem
    var id: String { "\(album.id)|\(title)" }
}

/// One album's share of a single day — the calendar's day detail.
struct DayAlbum: Identifiable {
    var item: RecapItem
    var minutes: Double
    var id: String { item.id }
}

/// An album bought on Bandcamp during the period — `item.plays` is its plays in that period.
struct BoughtAlbum: Identifiable {
    var item: RecapItem
    var date: Date
    var id: String { item.id }
}

/// A playful archetype summarising the year, derived from the listening shape.
struct Persona {
    var title: String
    var blurb: String
    var symbol: String
}

/// "How you listened to this album" — per-album detail shown when you tap a cover/row.
struct AlbumInsight: Identifiable {
    var id: String
    var title: String
    var artist: String
    var albumID: UUID?
    var artworkData: Data?
    var artworkURL: URL?
    var plays: Int
    var minutes: Int
    var topTrack: String?
    var topTrackPlays: Int
    var peakMonth: Int?          // 1…12
    var longestStreak: Int
    var firstListen: Date?
    var lastListen: Date?

    var asRecapItem: RecapItem {
        RecapItem(albumID: albumID, title: title, artist: artist, plays: plays,
                  seconds: 0, artworkURL: artworkURL, artworkData: artworkData)
    }
}

/// A year's (or one month's) listening recap: albums ranked by plays, plus headline stats.
struct Recap {
    var year: Int
    /// 1…12 for a monthly recap, nil for the whole year.
    var month: Int? = nil
    /// Albums with ≥1 real listen, sorted by plays (then time) descending.
    var items: [RecapItem]
    var totalSeconds: Double
    var albumCount: Int
    var topArtist: String?
    /// Most-played artists (≤ 5), plays summed over their albums.
    var topArtists: [RecapArtist] = []
    /// Most-played songs (≤ 5), real listens only.
    var topTracks: [RecapTrack] = []

    // MARK: Year-in-review stats (all default to empty so partial builds/older call sites work)
    var totalPlays: Int = 0
    var topArtistPlays: Int = 0
    var distinctArtists: Int = 0
    /// Albums whose first-ever listen (across all history) landed in this year.
    var discoveryCount: Int = 0
    /// Longest run of consecutive calendar days with a real listen.
    var longestStreak: Int = 0
    /// Hour of day (0…23) you played most, or nil if unknown.
    var peakHour: Int? = nil
    var topGenres: [NamedCount] = []
    var genreCount: Int = 0
    var months: [MonthTop] = []
    // Support angle (Bandcamp is owned music, not streams):
    var ownedArtists: Int = 0        // distinct owned artists you played this year
    var ownedAlbums: Int = 0         // owned albums you played this year
    var collectionSize: Int = 0      // total Bandcamp albums in the library
    var percentOwned: Int = 0        // % of this year's plays that were music you own (0…100)
    /// Bandcamp albums whose purchase date (dateAdded) is in the period, newest first.
    var bought: [BoughtAlbum] = []
    var labelCount: Int = 0          // distinct labels in the owned collection
    var topLabel: String? = nil      // label you own the most from
    var albumsAddedThisYear: Int = 0 // owned albums whose dateAdded is in this year (needs data)
    var newlySupportedArtists: Int = 0 // artists whose whole owned catalogue was added this year
    /// Minutes listened per day of the month (1…31) — the monthly calendar. Empty for years.
    var dailyMinutes: [Int: Double] = [:]
    /// The day's most-listened albums (top 3, by minutes), per day of the month.
    var dailyTop: [Int: [DayAlbum]] = [:]

    /// "October 2026" / "2026".
    var periodName: String { month.map { "\(SmartRule.monthName($0)) \(year)" } ?? String(year) }
    /// "October" / "2026" — for "in …" phrases inside the recap.
    var shortPeriod: String { month.map { SmartRule.monthName($0) } ?? String(year) }
    /// "this month" / "this year".
    var thisPeriod: String { month == nil ? "this year" : "this month" }

    var isEmpty: Bool { items.isEmpty }
    var totalHours: Double { totalSeconds / 3600 }
    var totalMinutes: Int { max(0, Int((totalSeconds / 60).rounded())) }
    var topArtistShare: Double { totalPlays > 0 ? Double(topArtistPlays) / Double(totalPlays) : 0 }

    /// The N most-played albums — for the spiral centre and the share link.
    func top(_ n: Int) -> [RecapItem] { Array(items.prefix(n)) }

    /// A fun archetype for the year, picked from the strongest signal.
    var persona: Persona {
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
    var peakHourLabel: String? {
        guard let h = peakHour else { return nil }
        let am = h < 12
        let twelve = h % 12 == 0 ? 12 : h % 12
        return "\(twelve) \(am ? "AM" : "PM")"
    }
}

/// A calendar month, orderable — the Recap's month navigator steps through these.
struct YearMonth: Hashable, Comparable {
    let year: Int
    let month: Int
    static func < (a: YearMonth, b: YearMonth) -> Bool { (a.year, a.month) < (b.year, b.month) }
}

/// Builds a `Recap` from the raw play log. Pure — pass albums/history/calendar in.
enum RecapBuilder {
    private struct Agg {
        var title: String
        var artist: String
        var albumID: UUID?
        var plays = 0
        var seconds = 0.0
    }

    static func build(year: Int,
                      month: Int? = nil,
                      albums: [Album],
                      history: [PlayEvent] = HistoryStore.load(),
                      calendar: Calendar = .current) -> Recap {
        // `month == nil` → the whole year; otherwise just that calendar month.
        func inPeriod(_ d: Date) -> Bool {
            calendar.component(.year, from: d) == year
                && (month == nil || calendar.component(.month, from: d) == month)
        }
        let inYear = history.filter { inPeriod($0.date) }

        // Live library, indexed for joining current artwork + Bandcamp links. We key on
        // title+artist because Bandcamp albums get fresh UUIDs on every re-sync, so the
        // albumID stored at play-time goes stale — title+artist stays stable across syncs.
        func norm(_ title: String, _ artist: String) -> String {
            "\(title.lowercased().trimmingCharacters(in: .whitespaces))|\(artist.lowercased().trimmingCharacters(in: .whitespaces))"
        }
        func normT(_ title: String) -> String { title.lowercased().trimmingCharacters(in: .whitespaces) }

        var byID: [UUID: Album] = [:]
        var byTA: [String: Album] = [:]
        var byTitle: [String: Album] = [:]
        for a in albums {
            byID[a.id] = a
            byTA[norm(a.title, a.artist)] = a
            byTitle[normT(a.title)] = a
        }
        // Resolve a logged play to the current library album — title+artist first, then
        // title alone (featured-track artists vary, and old events used the track artist).
        func resolve(_ title: String, _ artist: String) -> Album? {
            byTA[norm(title, artist)] ?? byTitle[normT(title)]
        }

        // Group plays by the resolved album id (collapses re-syncs & featured-track splits),
        // falling back to title+artist when the album isn't in the library anymore.
        var groups: [String: Agg] = [:]
        for e in inYear {
            let live = resolve(e.albumTitle, e.artist)
            let key = live?.id.uuidString ?? "ta:\(norm(e.albumTitle, e.artist))"
            var g = groups[key] ?? Agg(title: live?.title ?? e.albumTitle,
                                       artist: live?.artist ?? e.artist,
                                       albumID: live?.id ?? e.albumID)
            g.seconds += e.seconds
            if e.isRealListen { g.plays += 1 }
            groups[key] = g
        }

        // Merge groups that land on the same visible album (e.g. a duplicate library entry —
        // an imported folder + the Bandcamp copy — or events resolving via different keys),
        // so one album can never appear twice in the top list.
        var merged: [String: RecapItem] = [:]
        for g in groups.values where g.plays > 0 {   // pure-skip albums don't make the recap
            // Only albums still in the library count — a removed/imported album that's no longer
            // in the app shouldn't linger in the recap (it renders as a blank, art-less tile).
            guard let live = g.albumID.flatMap({ byID[$0] }) ?? resolve(g.title, g.artist) else { continue }
            let title = live.title
            let artist = live.artist
            let key = norm(title, artist)
            if var existing = merged[key] {
                existing.plays += g.plays
                existing.seconds += g.seconds
                merged[key] = existing
            } else {
                merged[key] = RecapItem(
                    albumID: live.id,
                    title: title,
                    artist: artist,
                    plays: g.plays,
                    seconds: g.seconds,
                    artworkURL: live.artworkURL,
                    artworkData: live.artworkData,
                    bandcampURL: live.bandcampItemURL,
                    owned: live.source == .bandcamp
                )
            }
        }
        let items: [RecapItem] = merged.values
            .sorted { $0.plays != $1.plays ? $0.plays > $1.plays : $0.seconds > $1.seconds }

        // Totals come from every play in the period, not just the albums that resolve in THIS
        // device's library — libraries differ between Macs and iPhone (imports, removed albums),
        // and the synced history is the same everywhere, so this keeps the numbers identical.
        let totalSeconds = inYear.reduce(0) { $0 + $1.seconds }

        var byArtist: [String: Int] = [:]
        for it in items where !it.artist.isEmpty { byArtist[it.artist, default: 0] += it.plays }
        let topArtist = byArtist.max { $0.value < $1.value }?.key
        // Items are sorted by plays, so the first item per artist is their most-played album.
        var artistTopItem: [String: RecapItem] = [:]
        for it in items where !it.artist.isEmpty && artistTopItem[it.artist] == nil { artistTopItem[it.artist] = it }
        let topArtists: [RecapArtist] = byArtist
            .sorted { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key }
            .prefix(5).compactMap { kv in
                artistTopItem[kv.key].map { RecapArtist(name: kv.key, plays: kv.value, item: $0) }
            }

        // Songs: real listens per (album, track title), joined to the albums that made the recap.
        struct TrackAgg { var title: String; var artist: String; var plays = 0; var seconds = 0.0 }
        var byTrack: [String: TrackAgg] = [:]
        for e in inYear where e.isRealListen && !e.trackTitle.isEmpty {
            let l = resolve(e.albumTitle, e.artist)
            let albumKey = norm(l?.title ?? e.albumTitle, l?.artist ?? e.artist)
            guard merged[albumKey] != nil else { continue }
            let key = albumKey + "|" + normT(e.trackTitle)
            var t = byTrack[key] ?? TrackAgg(title: e.trackTitle, artist: e.artist.isEmpty ? (l?.artist ?? "") : e.artist)
            t.plays += 1
            t.seconds += e.seconds
            byTrack[key] = t
        }
        let topTracks: [RecapTrack] = byTrack
            .sorted { $0.value.plays != $1.value.plays ? $0.value.plays > $1.value.plays
                      : $0.value.seconds != $1.value.seconds ? $0.value.seconds > $1.value.seconds : $0.key < $1.key }
            .prefix(5).compactMap { key, t in
                let albumKey = String(key[..<key.lastIndex(of: "|")!])
                return merged[albumKey].map {
                    RecapTrack(title: t.title, artist: t.artist, plays: t.plays, seconds: t.seconds, album: $0)
                }
            }

        // Live album for an item, for source/genre lookups.
        func live(_ it: RecapItem) -> Album? { it.albumID.flatMap { byID[$0] } ?? resolve(it.title, it.artist) }

        let totalPlays = inYear.filter(\.isRealListen).count

        // Discovery: albums whose earliest real listen across ALL history is in this period.
        var firstListen: [String: Date] = [:]
        for e in history where e.isRealListen {
            let l = resolve(e.albumTitle, e.artist)
            let key = norm(l?.title ?? e.albumTitle, l?.artist ?? e.artist)
            firstListen[key] = min(firstListen[key] ?? e.date, e.date)
        }
        let discoveryCount = merged.keys.filter { firstListen[$0].map(inPeriod) ?? false }.count

        // Longest consecutive-day listening streak within the year.
        var days = Set<Date>()
        for e in inYear where e.isRealListen { days.insert(calendar.startOfDay(for: e.date)) }
        var longestStreak = 0, run = 0
        var prev: Date?
        for d in days.sorted() {
            if let p = prev, let next = calendar.date(byAdding: .day, value: 1, to: p),
               calendar.isDate(next, inSameDayAs: d) { run += 1 } else { run = 1 }
            longestStreak = max(longestStreak, run); prev = d
        }

        // Peak listening hour.
        var hourCounts: [Int: Int] = [:]
        for e in inYear where e.isRealListen { hourCounts[calendar.component(.hour, from: e.date), default: 0] += 1 }
        let peakHour = hourCounts.max { $0.value < $1.value }?.key

        // Genres, weighted by plays.
        var genreCounts: [String: Int] = [:]
        for it in items {
            guard let g = live(it)?.genre, !g.isEmpty else { continue }
            for part in g.split(separator: ",") {
                let name = part.trimmingCharacters(in: .whitespaces)
                if !name.isEmpty { genreCounts[name, default: 0] += it.plays }
            }
        }
        let topGenres = genreCounts.sorted { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key }
            .prefix(5).map { NamedCount(name: $0.key, plays: $0.value) }

        // Month-by-month top album.
        var perMonth: [Int: [String: Int]] = [:]
        for e in inYear where e.isRealListen {
            let l = resolve(e.albumTitle, e.artist)
            let key = norm(l?.title ?? e.albumTitle, l?.artist ?? e.artist)
            let m = calendar.component(.month, from: e.date)
            perMonth[m, default: [:]][key, default: 0] += 1
        }
        var months: [MonthTop] = []
        for m in 1...12 {
            guard let counts = perMonth[m],
                  let best = counts.max(by: { $0.value != $1.value ? $0.value < $1.value : $0.key > $1.key }),
                  let item = merged[best.key] else { continue }
            let top = counts.sorted { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key }
                .prefix(5).compactMap { kv -> RecapItem? in
                    guard var x = merged[kv.key] else { return nil }
                    x.plays = kv.value
                    x.seconds = 0
                    return x
                }
            months.append(MonthTop(month: m, item: item, top: top))
        }

        // Support angle — owned (Bandcamp) music you actually played this year.
        var ownedArtistsSet = Set<String>()
        var ownedAlbums = 0
        for it in items where live(it)?.source == .bandcamp {
            ownedAlbums += 1
            if !it.artist.isEmpty { ownedArtistsSet.insert(it.artist.lowercased()) }
        }
        let collectionSize = albums.filter { $0.source == .bandcamp }.count

        // % of this year's plays that were music you own.
        let ownedPlays = items.filter { live($0)?.source == .bandcamp }.reduce(0) { $0 + $1.plays }
        let percentOwned = totalPlays > 0 ? Int((Double(ownedPlays) / Double(totalPlays) * 100).rounded()) : 0

        // Labels you back (across the owned collection).
        var labelCounts: [String: Int] = [:]
        for a in albums where a.source == .bandcamp {
            guard let l = a.label?.trimmingCharacters(in: .whitespaces), !l.isEmpty else { continue }
            labelCounts[l, default: 0] += 1
        }
        let topLabel = labelCounts.max { $0.value != $1.value ? $0.value < $1.value : $0.key > $1.key }?.key

        // Collection growth in the period (dateAdded — nil on pre-tracking albums, so no false
        // spike). An artist is "newly supported" when every album you own by them landed in it.
        var albumsAddedThisYear = 0
        var artistAddedOutside = Set<String>()
        var artistAddedInside = Set<String>()
        for a in albums where a.source == .bandcamp && !a.artist.isEmpty {
            let k = a.artist.lowercased()
            if let d = a.dateAdded, inPeriod(d) {
                albumsAddedThisYear += 1
                artistAddedInside.insert(k)
            } else {
                artistAddedOutside.insert(k)
            }
        }
        let newlySupportedArtists = artistAddedInside.subtracting(artistAddedOutside).count

        // What you bought in the period, with how much you've played it since.
        let bought: [BoughtAlbum] = albums
            .compactMap { a -> BoughtAlbum? in
                guard a.source == .bandcamp, let d = a.dateAdded, inPeriod(d) else { return nil }
                let item = merged[norm(a.title, a.artist)] ?? RecapItem(
                    albumID: a.id, title: a.title, artist: a.artist, plays: 0, seconds: 0,
                    artworkURL: a.artworkURL, artworkData: a.artworkData,
                    bandcampURL: a.bandcampItemURL, owned: true)
                return BoughtAlbum(item: item, date: d)
            }
            .sorted { $0.date > $1.date }

        // Day-by-day minutes, for the monthly calendar.
        var dailyMinutes: [Int: Double] = [:]
        var dailyTop: [Int: [DayAlbum]] = [:]
        if month != nil {
            var perDay: [Int: [String: Double]] = [:]   // day → album key → minutes
            for e in inYear {
                let day = calendar.component(.day, from: e.date)
                dailyMinutes[day, default: 0] += e.seconds / 60
                let l = resolve(e.albumTitle, e.artist)
                perDay[day, default: [:]][norm(l?.title ?? e.albumTitle, l?.artist ?? e.artist), default: 0] += e.seconds / 60
            }
            for (day, albums) in perDay {
                dailyTop[day] = albums
                    .compactMap { key, mins in merged[key].map { DayAlbum(item: $0, minutes: mins) } }
                    .sorted { $0.minutes > $1.minutes }
                    .prefix(3).map { $0 }
            }
        }

        return Recap(year: year, month: month, items: items, totalSeconds: totalSeconds,
                     albumCount: items.count, topArtist: topArtist,
                     topArtists: topArtists, topTracks: topTracks,
                     totalPlays: totalPlays,
                     topArtistPlays: topArtist.flatMap { byArtist[$0] } ?? 0,
                     distinctArtists: byArtist.count,
                     discoveryCount: discoveryCount,
                     longestStreak: longestStreak,
                     peakHour: peakHour,
                     topGenres: topGenres,
                     genreCount: genreCounts.count,
                     months: months,
                     ownedArtists: ownedArtistsSet.count,
                     ownedAlbums: ownedAlbums,
                     collectionSize: collectionSize,
                     percentOwned: percentOwned,
                     bought: bought,
                     labelCount: labelCounts.count,
                     topLabel: topLabel,
                     albumsAddedThisYear: albumsAddedThisYear,
                     newlySupportedArtists: newlySupportedArtists,
                     dailyMinutes: dailyMinutes,
                     dailyTop: dailyTop)
    }

    /// Per-album listening detail for a given year — favourite track, busiest month, streak, etc.
    static func insight(for item: RecapItem, year: Int, month: Int? = nil,
                        history: [PlayEvent] = HistoryStore.load(),
                        calendar: Calendar = .current) -> AlbumInsight {
        func normT(_ s: String) -> String { s.lowercased().trimmingCharacters(in: .whitespaces) }
        let title = normT(item.title)
        // Match by album title (the event's artist is often the track artist, so title is the
        // stable key — same reasoning as RecapBuilder's resolve).
        let events = history.filter {
            calendar.component(.year, from: $0.date) == year
                && (month == nil || calendar.component(.month, from: $0.date) == month)
                && normT($0.albumTitle) == title
        }
        let real = events.filter { $0.isRealListen }

        var trackCounts: [String: Int] = [:]
        for e in real where !e.trackTitle.isEmpty { trackCounts[e.trackTitle, default: 0] += 1 }
        let top = trackCounts.max { $0.value != $1.value ? $0.value < $1.value : $0.key > $1.key }

        var monthCounts: [Int: Int] = [:]
        for e in real { monthCounts[calendar.component(.month, from: e.date), default: 0] += 1 }
        let peakMonth = monthCounts.max { $0.value < $1.value }?.key

        var days = Set<Date>()
        for e in real { days.insert(calendar.startOfDay(for: e.date)) }
        var longest = 0, run = 0
        var prev: Date?
        for d in days.sorted() {
            if let p = prev, let next = calendar.date(byAdding: .day, value: 1, to: p),
               calendar.isDate(next, inSameDayAs: d) { run += 1 } else { run = 1 }
            longest = max(longest, run); prev = d
        }

        let dates = events.map(\.date)
        return AlbumInsight(
            id: item.id, title: item.title, artist: item.artist, albumID: item.albumID,
            artworkData: item.artworkData, artworkURL: item.artworkURL,
            plays: real.count,
            minutes: max(0, Int((events.reduce(0) { $0 + $1.seconds } / 60).rounded())),
            topTrack: top?.key, topTrackPlays: top?.value ?? 0,
            peakMonth: peakMonth, longestStreak: longest,
            firstListen: dates.min(), lastListen: dates.max())
    }

    /// Every (year, month) with at least one real listen, oldest first — for stepping through
    /// months across years.
    static func allMonths(history: [PlayEvent] = HistoryStore.load(),
                          calendar: Calendar = .current) -> [YearMonth] {
        var s = Set<YearMonth>()
        for e in history where e.isRealListen {
            s.insert(YearMonth(year: calendar.component(.year, from: e.date),
                               month: calendar.component(.month, from: e.date)))
        }
        return s.sorted()
    }

    /// Distinct years that have at least one real listen, newest first — for the year picker.
    static func years(history: [PlayEvent] = HistoryStore.load(), calendar: Calendar = .current) -> [Int] {
        var s = Set<Int>()
        for e in history where e.isRealListen { s.insert(calendar.component(.year, from: e.date)) }
        return s.sorted(by: >)
    }
}
