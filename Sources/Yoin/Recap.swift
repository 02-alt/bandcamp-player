import Foundation

// The recap models (RecapItem, Recap, MonthTop, …) come from CabinUI (shared with the Mac).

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
                    bandcampURL: live.bandcampItemURL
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
            months.append(MonthTop(month: m, item: item))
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

        // Who you backed: owned artists you played this year, ranked by plays, with a cover +
        // buy link + how many of their albums you own overall.
        var supPlays: [String: Int] = [:]
        var supMeta: [String: (name: String, url: URL?, data: Data?, bc: String?)] = [:]
        for it in items where !it.artist.isEmpty && live(it)?.source == .bandcamp {
            let key = it.artist.lowercased()
            supPlays[key, default: 0] += it.plays
            if supMeta[key] == nil { supMeta[key] = (it.artist, it.artworkURL, it.artworkData, it.bandcampURL) }
        }
        var ownedByArtist: [String: Int] = [:]
        for a in albums where a.source == .bandcamp && !a.artist.isEmpty {
            ownedByArtist[a.artist.lowercased(), default: 0] += 1
        }
        let topSupportedArtists: [SupportedArtist] = supPlays
            .sorted { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key }
            .prefix(6)
            .compactMap { key, plays in
                guard let m = supMeta[key] else { return nil }
                return SupportedArtist(name: m.name, plays: plays, albumsOwned: ownedByArtist[key] ?? 1,
                                       artworkData: m.data, artworkURL: m.url, bandcampURL: m.bc)
            }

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
                     topSupportedArtists: topSupportedArtists,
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
