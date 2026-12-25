import CloudKit
import Compression
import Foundation
#if canImport(UIKit)
import LinkPresentation
import UIKit
#endif

/// Builds the link you send someone to show them your recap — the same page the Mac app links to
/// (`SiteURL.recap`, GitHub Pages, gh-pages branch: r/index.html). Ported 1:1 from the Mac's
/// `Sources/Cabin/RecapShare.swift` (send side only); keep the two in step. No server of ours:
///
/// - **Short link** `…/r/?c=<id>`: the recap is saved in iCloud (CloudKit *public* database,
///   record type `SharedRecap`, random unguessable id). The page reads it with CloudKit's web API.
/// - **Fallback** `…/r/#z<data>`: the recap is compressed into the URL *fragment* (after `#`, so it
///   never reaches a server). Works everywhere, offline, forever — just longer.
enum RecapShare {
    static let base = SiteURL.recap

    /// The `SharedRecap` schema is deployed to Production (and the page has its CloudKit token).
    static let cloudReady = true

    /// CloudKit record type + fields for a shared recap (public database).
    static let recordType = "SharedRecap"
    enum Key {
        static let payload = "payload"   // String — the Card as JSON
        static let version = "v"         // Int64 — Card.v
    }

    // MARK: The card — what the web page shows (same wire format as the Mac)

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
        func item(_ x: RecapItem) -> Card.Item {
            Card.Item(t: x.title, a: x.artist, p: x.plays, m: Int((x.seconds / 60).rounded()),
                      i: compactArt(x.artworkURL), b: compactAlbum(x.bandcampURL))
        }
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        return Card(
            nm: trimmed.isEmpty ? nil : trimmed,
            fid: UserDefaults.standard.object(forKey: ownFanIDKey) as? Int,
            bu: UserDefaults.standard.string(forKey: ownUsernameKey),
            bo: r.bought.isEmpty ? nil : r.bought.count,
            bt: r.bought.isEmpty ? nil : r.bought.prefix(30).map { item($0.item) },
            y: r.year, mo: r.month,
            mn: Int((r.totalSeconds / 60).rounded()),
            n: r.albumCount, ar: r.distinctArtists, tp: r.totalPlays,
            ta: r.topArtist, tap: r.topArtist == nil ? nil : r.topArtistPlays,
            st: r.longestStreak > 0 ? r.longestStreak : nil, hr: r.peakHour,
            pk: persona.0, px: persona.1,
            g: Array(r.topGenres.prefix(3).map(\.name)),
            am: (r.month == nil ? r.months : Array(r.months.suffix(4))).map { mt in
                // The iOS builder doesn't fill each month's top 5 yet — send nil, not [].
                Card.Month(m: mt.month, i: compactArt(mt.item.artworkURL),
                           t: r.month == nil && !mt.top.isEmpty ? mt.top.map {
                               Card.Item(t: $0.title, a: $0.artist, p: $0.plays, m: 0,
                                         i: compactArt($0.artworkURL), b: compactAlbum($0.bandcampURL))
                           } : nil)
            },
            it: r.top(5).map(item),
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
    /// The upload is capped so a slow or offline iCloud never leaves the Share button spinning.
    static func link(for r: Recap, name: String) async -> URL? {
        let card = card(for: r, name: name)
        if cloudReady, let id = await publishWithin(seconds: 8, card) {
            // Query, not fragment: chat previews (Discord's title link) drop the `#…` part.
            return URL(string: "\(base)?c=\(id)")
        }
        return fragmentURL(card)
    }

    /// The fragment link only — nothing is uploaded anywhere.
    static func offlineLink(for r: Recap, name: String) -> URL? {
        fragmentURL(card(for: r, name: name))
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

    /// `publish`, or nil if it fails or takes longer than `seconds`.
    private static func publishWithin(seconds: Double, _ card: Card) async -> String? {
        await withTaskGroup(of: String?.self) { group in
            group.addTask { try? await publish(card) }
            group.addTask { try? await Task.sleep(for: .seconds(seconds)); return nil }
            let first = await group.next() ?? nil
            group.cancelAll()
            return first
        }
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

    /// 10 base-62 characters ≈ 59 bits — not guessable, short enough to type.
    static func randomID() -> String {
        let chars = Array("0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz")
        var g = SystemRandomNumberGenerator()
        return String((0..<10).map { _ in chars[Int.random(in: 0..<chars.count, using: &g)] })
    }

    // MARK: Encoding helpers

    static func base64url(_ d: Data) -> String {
        d.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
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

#if canImport(UIKit)
/// The recap link as the share sheet's one item, with the rendered poster as its rich preview
/// (share-sheet header + Messages bubble) — so you send the web page, not a picture.
final class RecapLinkItem: NSObject, UIActivityItemSource {
    private let url: URL
    private let metadata: LPLinkMetadata

    init(url: URL, title: String, poster: UIImage?) {
        self.url = url
        let md = LPLinkMetadata()
        md.originalURL = url
        md.url = url
        md.title = title
        if let poster {
            md.imageProvider = NSItemProvider(object: poster)
            md.iconProvider = NSItemProvider(object: poster)
        }
        metadata = md
    }

    func activityViewControllerPlaceholderItem(_ c: UIActivityViewController) -> Any { url }
    func activityViewController(_ c: UIActivityViewController, itemForActivityType t: UIActivity.ActivityType?) -> Any? { url }
    func activityViewController(_ c: UIActivityViewController, subjectForActivityType t: UIActivity.ActivityType?) -> String {
        metadata.title ?? ""
    }
    func activityViewControllerLinkMetadata(_ c: UIActivityViewController) -> LPLinkMetadata? { metadata }
}
#endif

/// Cabin's public pages, served by GitHub Pages from the repo's `gh-pages` branch. (cabin.fm is an
/// unrelated radio station — never link there.) Swap `root` if Cabin gets its own domain.
enum SiteURL {
    static let root = "https://02-alt.github.io/bandcamp-player"
    static let recap = root + "/r/"
    static let support = root + "/support/"
    static let privacy = root + "/privacy/"
}
