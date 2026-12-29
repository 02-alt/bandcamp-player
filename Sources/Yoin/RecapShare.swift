import CloudKit
import Compression
import Foundation
import CabinUI

/// Builds and reads the link you send someone to show them your recap — the same links, card and
/// iCloud record as Cabin for Mac (ported from its RecapShare.swift; keep the two in step).
/// The page at `SiteURL.recap`
/// (GitHub Pages, gh-pages branch: r/index.html) renders it as four story screens. There's no
/// server of ours anywhere:
///
/// - **Short link** `…/r/?c=<id>` (older links: `#c<id>`): the recap is saved in iCloud (CloudKit *public* database,
///   record type `SharedRecap`, random unguessable id). The page reads it with CloudKit's web
///   API; Cabin reads it natively. Needs an iCloud account and `cloudReady`.
/// - **Fallback** `…/r/#z<data>`: the recap is compressed into the URL *fragment* (after `#`,
///   so it never reaches a server). Works everywhere, offline, forever — just longer (~400 chars).
enum RecapShare {
    static let base = SiteURL.recap

    /// Flip on once the `SharedRecap` schema is deployed to Production and the page has its
    /// CloudKit API token — until then every link uses the fragment fallback.
    static let cloudReady = true

    /// CloudKit record type + fields for a shared recap (public database).
    static let recordType = "SharedRecap"
    enum Key {
        static let payload = "payload"   // String — the Card as JSON
        static let version = "v"         // Int64 — Card.v
    }

    // MARK: The card — only what the four screens show

    struct Card: Codable, Equatable {
        var v = 1
        var nm: String?        // sender's display name
        var fid: Int?          // sender's Bandcamp fan_id — files the recap under them in Friends
        var bu: String?        // sender's Bandcamp username (their page: bandcamp.com/<bu>)
        var bo: Int?           // albums bought on Bandcamp in the period
        var bt: [Item]?        // those albums, newest first (≤ 30; dropped from #z links)
        var y: Int             // year
        var mo: Int?           // month 1…12 for a month recap
        var mn: Int            // total minutes listened
        var n: Int             // albums
        var ar: Int            // artists
        var tp: Int            // plays
        var ta: String?        // top artist
        var tap: Int?          // top artist plays
        var st: Int?           // longest streak (days)
        var hr: Int?           // favourite hour 0…23
        var pk: String         // persona key (the page words it in the first person)
        var px: Int?           // persona number (discoveries / genres)
        var g: [String]        // top genres (≤ 3)
        var am: [Month]        // album of the month (last ≤ 4)
        var it: [Item]         // top albums (≤ 5)
        var tr: [Artist]?      // top artists (≤ 5)
        var ts: [Item]?        // top songs (≤ 5): t = song, a = artist, al = album

        struct Item: Codable, Equatable {
            var t: String      // title
            var a: String      // artist
            var p: Int         // plays
            var m: Int         // minutes
            var i: String?     // cover: Bandcamp art id ("a123…") or a full https URL
            var b: String?     // Bandcamp album: "sub/slug" or a full https URL
            var al: String? = nil  // album title (songs only)
        }
        struct Artist: Codable, Equatable {
            var n: String      // name
            var p: Int         // plays
            var i: String?     // cover of their most-played album
            var b: String?     // that album on Bandcamp
        }
        struct Month: Codable, Equatable {
            var m: Int
            var i: String?
            var t: [Item]? = nil   // that month's top 5 (dropped from #z links)
        }
    }

    /// The account's own Bandcamp fan_id, remembered at sync so a recap can say who sent it.
    static let ownFanIDKey = "cabin.ownFanID"
    static let ownUsernameKey = "cabin.ownBandcampUsername"

    static func card(for r: Recap, name: String) -> Card {
        let persona: (String, Int?) = {
            switch r.persona.title {
            case "The Explorer": return ("explorer", r.discoveryCount)
            case "One-Artist Devotee": return ("devotee", nil)
            case "Genre Nomad": return ("nomad", r.genreCount)
            case "Early Bird": return ("early", nil)
            case "Daylight Spinner": return ("day", nil)
            case "Evening Listener": return ("evening", nil)
            default: return ("night", nil)
            }
        }()
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        return Card(
            nm: trimmed.isEmpty ? nil : trimmed,
            fid: UserDefaults.standard.object(forKey: ownFanIDKey) as? Int,
            bu: UserDefaults.standard.string(forKey: ownUsernameKey),
            bo: r.bought.isEmpty ? nil : r.bought.count,
            bt: r.bought.isEmpty ? nil : r.bought.prefix(30).map {
                Card.Item(t: $0.item.title, a: $0.item.artist, p: $0.item.plays, m: Int(($0.item.seconds / 60).rounded()),
                          i: compactArt($0.item.artworkURL), b: compactAlbum($0.item.bandcampURL))
            },
            y: r.year, mo: r.month,
            mn: Int((r.totalSeconds / 60).rounded()),
            n: r.albumCount, ar: r.distinctArtists, tp: r.totalPlays,
            ta: r.topArtist, tap: r.topArtist == nil ? nil : r.topArtistPlays,
            st: r.longestStreak > 0 ? r.longestStreak : nil, hr: r.peakHour,
            pk: persona.0, px: persona.1,
            g: Array(r.topGenres.prefix(3).map(\.name)),
            am: (r.month == nil ? r.months : Array(r.months.suffix(4))).map { mt in
                Card.Month(m: mt.month, i: compactArt(mt.item.artworkURL),
                           t: r.month == nil ? mt.top.map {
                               Card.Item(t: $0.title, a: $0.artist, p: $0.plays, m: 0,
                                         i: compactArt($0.artworkURL), b: compactAlbum($0.bandcampURL))
                           } : nil)
            },
            it: r.top(5).map {
                Card.Item(t: $0.title, a: $0.artist, p: $0.plays, m: Int(($0.seconds / 60).rounded()),
                          i: compactArt($0.artworkURL), b: compactAlbum($0.bandcampURL))
            },
            tr: r.topArtists.isEmpty ? nil : r.topArtists.map {
                Card.Artist(n: $0.name, p: $0.plays, i: compactArt($0.item.artworkURL), b: compactAlbum($0.item.bandcampURL))
            },
            ts: r.topTracks.isEmpty ? nil : r.topTracks.map {
                Card.Item(t: $0.title, a: $0.artist, p: $0.plays, m: Int(($0.seconds / 60).rounded()),
                          i: compactArt($0.album.artworkURL), b: compactAlbum($0.album.bandcampURL), al: $0.album.title)
            })
    }

    /// `https://f4.bcbits.com/img/a123_16.jpg` → `a123` (the page rebuilds it at its own size).
    static func compactArt(_ url: URL?) -> String? {
        guard let s = url?.absoluteString, s.hasPrefix("https://") else { return nil }
        if let r = s.range(of: #"bcbits\.com/img/(a?\d+)_\d+\."#, options: .regularExpression) {
            let m = s[r]
            let id = m[m.index(m.startIndex, offsetBy: 15)...].prefix { $0 != "_" }
            return id.hasPrefix("a") ? String(id) : "a" + id
        }
        return s
    }

    /// `https://sub.bandcamp.com/album/slug` → `sub/slug`.
    static func compactAlbum(_ s: String?) -> String? {
        guard let s, s.hasPrefix("https://") else { return nil }
        let parts = s.dropFirst("https://".count).split(separator: "/", omittingEmptySubsequences: true)
        if parts.count == 3, parts[0].hasSuffix(".bandcamp.com"), parts[1] == "album" {
            return String(parts[0].dropLast(".bandcamp.com".count)) + "/" + String(parts[2])
        }
        return s
    }

    // MARK: Links

    /// The share link: short (iCloud) when possible, otherwise the self-contained fragment link.
    static func link(for r: Recap, name: String) async -> URL? {
        let card = card(for: r, name: name)
        if cloudReady, CloudSync.isAvailable, let id = try? await publish(card) {
            // Query, not fragment: chat previews (Discord's title link) drop the `#…` part.
            return URL(string: "\(base)?c=\(id)")
        }
        return fragmentURL(card)
    }

    /// `…/r/#z<base64url(deflate(json))>` — everything in the link, nothing stored anywhere.
    static func fragmentURL(_ card: Card) -> URL? {
        var c = card
        // Long non-Bandcamp cover URLs (Apple, Cover Art Archive…) would double the link, so
        // only the #1 keeps its cover (it fills a whole screen); the rest get a lettered tile.
        c.it = c.it.enumerated().map { k, x in var x = x; if k > 0, x.i?.hasPrefix("https://") == true { x.i = nil }; return x }
        c.am = c.am.map { var x = $0; x.t = nil; if x.i?.hasPrefix("https://") == true { x.i = nil }; return x }
        // Artists and songs keep Bandcamp covers only (short ids); album titles on songs go.
        c.tr = c.tr?.map { var x = $0; if x.i?.hasPrefix("https://") == true { x.i = nil }; return x }
        c.ts = c.ts?.map { var x = $0; x.al = nil; if x.i?.hasPrefix("https://") == true { x.i = nil }; return x }
        c.bt = nil   // the count stays; the list would make the link several times longer
        guard let json = try? JSONEncoder().encode(c), let z = deflate(json) else { return nil }
        return URL(string: "\(base)#z\(base64url(z))")
    }

    /// Save the card to the public database under a fresh random id; returns the id.
    static func publish(_ card: Card) async throws -> String {
        let id = randomID()
        let record = CKRecord(recordType: recordType, recordID: CKRecord.ID(recordName: id))
        record[Key.payload] = String(data: try JSONEncoder().encode(card), encoding: .utf8)
        record[Key.version] = Int64(card.v)
        _ = try await CKContainer(identifier: CloudSync.containerID).publicCloudDatabase.save(record)
        return id
    }

    /// Read a shared recap back (Cabin opening a `#c` link).
    static func fetch(id: String) async throws -> Card {
        let rec = try await CKContainer(identifier: CloudSync.containerID).publicCloudDatabase
            .record(for: CKRecord.ID(recordName: id))
        guard let s = rec[Key.payload] as? String, let d = s.data(using: .utf8) else {
            throw CocoaError(.coderReadCorrupt)
        }
        return try JSONDecoder().decode(Card.self, from: d)
    }

    /// 10 base-62 characters ≈ 59 bits — not guessable, short enough to type.
    static func randomID() -> String {
        let chars = Array("0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz")
        var g = SystemRandomNumberGenerator()
        return String((0..<10).map { _ in chars[Int.random(in: 0..<chars.count, using: &g)] })
    }

    /// Settings' "Share top 10": the self-contained `#z` link, copied straight away. Without the
    /// name opt-in, nothing in it says who sent it (no name, fan id or username).
    static func url(for r: Recap, name: String) -> URL? {
        var c = card(for: r, name: name)
        if c.nm == nil { c.fid = nil; c.bu = nil }
        return fragmentURL(c)
    }

    // MARK: Reading a link back (Cabin opening a recap someone sent)

    /// Whether a URL is a recap link: `cabin://recap…`, or the recap web page (`…/r/?c=` / `#c` / `#z`).
    static func isRecapLink(_ url: URL) -> Bool {
        if url.scheme == "cabin" { return url.host == "recap" }
        guard url.scheme == "https", url.absoluteString.hasPrefix(base) else { return false }
        return fragment(of: url) != nil
    }

    /// A recap link's key — `c<id>` or `z<data>` — from `?c=<id>`, the part after `#` in the web
    /// URL, or `cabin://recap#…`.
    static func fragment(of url: URL) -> String? {
        if let c = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?
            .first(where: { $0.name == "c" })?.value?.filter({ $0.isLetter || $0.isNumber }), !c.isEmpty {
            return "c" + c
        }
        guard let f = url.fragment, let first = f.first, first == "c" || first == "z", f.count > 1 else { return nil }
        return f
    }

    /// Load the card a link points at: fetched from iCloud for `c`, decoded in place for `z`.
    static func card(fromFragment f: String) async throws -> Card {
        if f.hasPrefix("c") {
            let id = String(f.dropFirst().filter { $0.isLetter || $0.isNumber })
            guard CloudSync.isAvailable else { throw CocoaError(.featureUnsupported) }
            return try await fetch(id: id)
        }
        var b = String(f.dropFirst()).replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        while b.count % 4 != 0 { b += "=" }
        guard let z = Data(base64Encoded: b), let json = inflate(z) else { throw CocoaError(.coderReadCorrupt) }
        return try JSONDecoder().decode(Card.self, from: json)
    }

    /// `a123` → Bandcamp's 700px cover; full https URLs pass through.
    static func artURL(_ i: String?) -> URL? {
        guard let i, !i.isEmpty else { return nil }
        if i.allSatisfy({ $0.isNumber || $0 == "a" }) {
            return URL(string: "https://f4.bcbits.com/img/\(i.hasPrefix("a") ? i : "a" + i)_16.jpg")
        }
        return i.hasPrefix("https://") ? URL(string: i) : nil
    }

    /// `sub/slug` → `https://sub.bandcamp.com/album/slug`; full https URLs pass through.
    static func albumURL(_ b: String?) -> String? {
        guard let b, !b.isEmpty else { return nil }
        if b.hasPrefix("https://") { return b }
        let parts = b.split(separator: "/", maxSplits: 1)
        guard parts.count == 2 else { return nil }
        return "https://\(parts[0]).bandcamp.com/album/\(parts[1])"
    }

    // MARK: Encoding helpers

    static func base64url(_ d: Data) -> String {
        d.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    /// Inverse of `deflate` (raw DEFLATE); recaps are small, so a generous fixed buffer is fine.
    static func inflate(_ data: Data) -> Data? {
        let cap = max(64 * 1024, data.count * 20)
        var out = Data(count: cap)
        let n = out.withUnsafeMutableBytes { dst in
            data.withUnsafeBytes { src in
                compression_decode_buffer(dst.bindMemory(to: UInt8.self).baseAddress!, cap,
                                          src.bindMemory(to: UInt8.self).baseAddress!, data.count,
                                          nil, COMPRESSION_ZLIB)
            }
        }
        guard n > 0 else { return nil }
        return out.prefix(n)
    }

    /// Raw DEFLATE (RFC 1951) — what browsers' `DecompressionStream('deflate-raw')` reads.
    static func deflate(_ data: Data) -> Data? {
        let cap = max(64, data.count + 64)
        var out = Data(count: cap)
        let n = out.withUnsafeMutableBytes { dst in
            data.withUnsafeBytes { src in
                compression_encode_buffer(dst.bindMemory(to: UInt8.self).baseAddress!, cap,
                                          src.bindMemory(to: UInt8.self).baseAddress!, data.count,
                                          nil, COMPRESSION_ZLIB)
            }
        }
        guard n > 0 else { return nil }
        return out.prefix(n)
    }
}

/// Cabin's public pages, served by GitHub Pages from the repo's `gh-pages` branch. (cabin.fm is an
/// unrelated radio station — never link there.) Swap `root` if Cabin gets its own domain.
enum SiteURL {
    static let root = "https://02-alt.github.io/bandcamp-player"
    static let recap = root + "/r/"
    static let support = root + "/support/"
    static let privacy = root + "/privacy/"
}
