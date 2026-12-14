import Foundation
import CabinCore

/// One purchased item from a Bandcamp fan collection.
struct BCItem: Sendable, Identifiable {
    let id: Int          // item_id
    let title: String
    let artist: String
    let artId: Int?
    let itemURL: String?
    let type: String     // "album" | "track"
    var downloadPageURL: String? = nil
    /// The fan's own "why I love this" note on a collection item (Bandcamp's `why` field).
    /// Present on owned items; usually empty on wishlist items.
    var review: String? = nil
    /// When the fan bought this item (Bandcamp's `purchased` date), for "new arrivals".
    var purchased: Date? = nil

    /// High-res cover from Bandcamp's image CDN.
    var artworkURL: URL? {
        guard let artId else { return nil }
        return URL(string: "https://f4.bcbits.com/img/a\(artId)_16.jpg")
    }
}

/// A Bandcamp fan the account follows — the app's "friends". Public profile info only.
struct Friend: Identifiable, Sendable, Hashable, Codable {
    let id: Int          // fan_id
    let name: String
    let imageID: Int?
    let profileURL: String?
    let location: String?

    /// Circular avatar from Bandcamp's image CDN. Fan photo ids are zero-padded to 10 digits.
    var avatarURL: URL? {
        guard let imageID, imageID > 0 else { return nil }
        return URL(string: String(format: "https://f4.bcbits.com/img/%010d_50.jpg", imageID))
    }

    static func parse(_ d: [String: Any]) -> Friend? {
        guard let id = d["fan_id"] as? Int else { return nil }
        return Friend(id: id,
                      name: (d["name"] as? String) ?? "Bandcamp fan",
                      imageID: d["image_id"] as? Int,
                      profileURL: d["trackpipe_url"] as? String,
                      location: (d["location"] as? String).flatMap { $0.isEmpty ? nil : $0 })
    }
}

/// One release from an artist's public Bandcamp discography (the `/music` grid). Public data —
/// used to surface an artist's catalogue you don't own yet, so it can be previewed + bought.
struct BCDiscographyItem: Sendable, Identifiable, Hashable {
    let id: Int          // tralbum id
    let title: String
    let artist: String
    let artId: Int?
    let pageURL: String  // absolute album/track page URL
    let type: String     // "album" | "track"

    var artworkURL: URL? {
        guard let artId else { return nil }
        return URL(string: "https://f4.bcbits.com/img/a\(artId)_16.jpg")
    }
}

enum BandcampError: LocalizedError {
    case notAuthenticated
    /// Bandcamp's API answered "must be logged in": the saved session is stale. Unlike
    /// `notAuthenticated` this never triggers `disconnect()` (which drops every Bandcamp album) —
    /// the library stays and the user is asked to reconnect, which replaces the cookie in place.
    case sessionExpired
    case rateLimited
    case badResponse(Int)
    case decode

    var errorDescription: String? {
        switch self {
        case .notAuthenticated: return "Not connected to Bandcamp. Please connect your account."
        case .sessionExpired: return "Your Bandcamp session has expired. Reconnect to keep syncing."
        // 429 is rate limiting (too many requests), not a session problem — don't tell the user to
        // reconnect; it clears on its own after a short wait.
        case .rateLimited: return "Bandcamp is busy (too many requests). Give it a moment and try again."
        case .badResponse(let code): return "Bandcamp returned an error (\(code)). Your session may have expired — reconnect."
        case .decode: return "Couldn't read your collection from Bandcamp."
        }
    }
}

/// Talks to Bandcamp's (undocumented) fan-collection endpoints using the session `identity` cookie.
/// Legitimate for reading *your own* purchases; endpoints are unofficial so this is isolated here.
struct BandcampClient {
    let identity: String
    /// Transport seam. Defaults to the real `URLSession` adapter, so every existing
    /// `BandcampClient(identity:)` call site is unchanged; tests inject a fixture-backed fake.
    var http: HTTP = URLSessionHTTP()

    private static let userAgent =
        "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Safari/605.1.15"

    /// A request carrying the session cookie + browser UA (used for downloads too).
    func authorizedRequest(_ url: URL) -> URLRequest { request(url) }

    private func request(_ url: URL, method: String = "GET", body: Data? = nil) -> URLRequest {
        var r = URLRequest(url: url)
        r.httpMethod = method
        // Only ever send the session cookie to Bandcamp itself — never to a CDN (bcbits) or
        // any host a tampered response might redirect us to. Signed CDN file URLs don't need it.
        if Self.isBandcampHost(url) {
            r.setValue("identity=\(identity)", forHTTPHeaderField: "Cookie")
        }
        r.setValue(Self.userAgent, forHTTPHeaderField: "User-Agent")
        if let body {
            r.httpBody = body
            r.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        return r
    }

    /// Returns the fan_id for the logged-in account.
    func fanID() async throws -> Int { try await collectionSummary().fanID }

    /// The account's fan_id plus, when Bandcamp reports it, the total number of owned items —
    /// used to drive a real launch progress bar. `total` is nil if the summary omits it.
    func collectionSummary() async throws -> (fanID: Int, total: Int?, username: String?) {
        let url = URL(string: "https://bandcamp.com/api/fan/2/collection_summary")!
        let (data, resp) = try await http.data(for: request(url))
        try Self.check(resp)
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            if Self.looksLikeLoginPage(data) { throw BandcampError.notAuthenticated }
            throw BandcampError.decode
        }
        if let e = Self.apiError(obj) { throw e }
        let summary = obj["collection_summary"] as? [String: Any]
        guard let fid = (obj["fan_id"] as? Int) ?? (summary?["fan_id"] as? Int) else {
            throw BandcampError.decode
        }
        // `tralbum_lookup` is a map of every owned tralbum → the count is the collection size.
        let total = (summary?["tralbum_lookup"] as? [String: Any])?.count
        return (fid, (total ?? 0) > 0 ? total : nil, summary?["username"] as? String)
    }

    /// Pages through the entire purchased collection. `onProgress` reports the running number
    /// of items fetched after each page, for a launch progress indicator.
    func collection(fanID: Int, onProgress: (@Sendable (Int) -> Void)? = nil) async throws -> [BCItem] {
        try await pagedItems(endpoint: "collection_items", category: "a", fanID: fanID, onProgress: onProgress)
    }

    /// The account's *wishlist* — albums/tracks the user saved but hasn't bought. Same fan
    /// collection API, different endpoint; items carry a public `item_url` we can stream + buy.
    func wishlist(fanID: Int, onProgress: (@Sendable (Int) -> Void)? = nil) async throws -> [BCItem] {
        try await pagedItems(endpoint: "wishlist_items", category: "w", fanID: fanID, onProgress: onProgress)
    }

    /// One page of a fan-collection endpoint: the items plus the `older_than_token` to fetch the
    /// next page (nil when there are no more). Lets the UI reveal a friend's collection 20 at a
    /// time instead of pulling their whole library up front.
    func collectionPage(fanID: Int, olderThan token: String?, count: Int = 20) async throws -> (items: [BCItem], next: String?) {
        try await itemsPage(endpoint: "collection_items", category: "a", fanID: fanID, token: token, count: count)
    }
    func wishlistPage(fanID: Int, olderThan token: String?, count: Int = 20) async throws -> (items: [BCItem], next: String?) {
        try await itemsPage(endpoint: "wishlist_items", category: "w", fanID: fanID, token: token, count: count)
    }

    private func itemsPage(endpoint: String, category: String, fanID: Int,
                           token: String?, count: Int) async throws -> (items: [BCItem], next: String?) {
        let url = URL(string: "https://bandcamp.com/api/fancollection/1/\(endpoint)")!
        let tok = token ?? "\(Int(Date().timeIntervalSince1970))::\(category)::"
        let payload: [String: Any] = ["fan_id": fanID, "older_than_token": tok, "count": count]
        let body = try JSONSerialization.data(withJSONObject: payload)
        let (data, resp) = try await http.data(for: request(url, method: "POST", body: body))
        try Self.check(resp)
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let items = obj["items"] as? [[String: Any]] else {
            if Self.looksLikeLoginPage(data) { throw BandcampError.notAuthenticated }
            if let e = Self.apiError(data) { throw e }
            throw BandcampError.decode
        }
        let redownload = obj["redownload_urls"] as? [String: String] ?? [:]
        let parsed = items.compactMap { Self.parse($0, redownload: redownload) }
        let more = (obj["more_available"] as? Bool) ?? false
        let last = obj["last_token"] as? String
        let next = (more && (last?.isEmpty == false)) ? last : nil
        return (parsed, next)
    }

    /// The account's public profile username (needed to load the profile page).
    func username() async throws -> String {
        let url = URL(string: "https://bandcamp.com/api/fan/2/collection_summary")!
        let (data, resp) = try await http.data(for: request(url))
        try Self.check(resp)
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let summary = obj["collection_summary"] as? [String: Any],
              let name = summary["username"] as? String, !name.isEmpty else {
            if Self.looksLikeLoginPage(data) { throw BandcampError.notAuthenticated }
            if let e = Self.apiError(data) { throw e }
            throw BandcampError.decode
        }
        return name
    }

    /// The fans this account follows — the app's "friends". There's no clean JSON endpoint, so
    /// we read the same public profile page the website renders and pull its embedded data-blob
    /// (`item_cache.following_fans`). Returns the first batch Bandcamp inlines (~20); deeper
    /// paging would need a follow-up request and isn't wired up yet.
    func followingFans() async throws -> [Friend] {
        let name = try await username()
        guard let url = URL(string: "https://bandcamp.com/\(name)") else { throw BandcampError.decode }
        let (data, resp) = try await http.data(for: request(url))
        try Self.check(resp)
        // NB: don't run `looksLikeLoginPage` here — this is a full HTML profile page (not a JSON
        // API response), and its markup legitimately contains "/login" links, which would
        // false-positive and wrongly sign the user out. `username()` above already guards a dead
        // session (its JSON call throws notAuthenticated); a missing blob here just means no data.
        guard let blob = Self.extractPageBlob(String(decoding: data, as: UTF8.self)),
              let cache = blob["item_cache"] as? [String: Any],
              let fans = cache["following_fans"] as? [String: Any] else { return [] }

        // Preserve Bandcamp's own ordering (newest-followed first) when it gives us a sequence.
        let meta = blob["following_fans_data"] as? [String: Any]
        func seq(_ key: String) -> [String] {
            ((meta?[key] as? [Any]) ?? []).map { "\($0)" }
        }
        // Dedupe as we build the order: `sequence` and `pending_sequence` can list the same fan
        // (and either can repeat an id), which would otherwise emit duplicate `Friend`s — a crash
        // for any `ForEach(id: \.id)` that renders them (e.g. the collection map's friends list).
        var order: [String] = []
        var seen = Set<String>()
        for k in seq("sequence") + seq("pending_sequence") + Array(fans.keys)
            where seen.insert(k).inserted { order.append(k) }

        return order.compactMap { (fans[$0] as? [String: Any]).flatMap(Friend.parse) }
    }

    /// Shared pager for the fan-collection endpoints (collection + wishlist). `category` is the
    /// token's list letter (`a` = collection, `w` = wishlist).
    private func pagedItems(endpoint: String, category: String, fanID: Int,
                            onProgress: (@Sendable (Int) -> Void)? = nil) async throws -> [BCItem] {
        let url = URL(string: "https://bandcamp.com/api/fancollection/1/\(endpoint)")!
        var token = "\(Int(Date().timeIntervalSince1970))::\(category)::"
        var out: [BCItem] = []
        // Bandcamp's paging can repeat an item across page boundaries — dedupe by
        // item URL (falling back to id) so the collection never lists the same album twice.
        var seen = Set<String>()

        for _ in 0..<200 { // hard safety cap on pages
            let payload: [String: Any] = ["fan_id": fanID, "older_than_token": token, "count": 100]
            let body = try JSONSerialization.data(withJSONObject: payload)
            let (data, resp) = try await http.data(for: request(url, method: "POST", body: body))
            try Self.check(resp)
            guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let items = obj["items"] as? [[String: Any]] else {
                if Self.looksLikeLoginPage(data) { throw BandcampError.notAuthenticated }
                if let e = Self.apiError(data) { throw e }
                NSLog("Bandcamp collection_items decode failed (\(data.count) bytes)")
                throw BandcampError.decode
            }
            let redownload = obj["redownload_urls"] as? [String: String] ?? [:]
            for item in items.compactMap({ Self.parse($0, redownload: redownload) }) {
                let key = item.itemURL ?? "id:\(item.id)"
                if seen.insert(key).inserted { out.append(item) }
            }
            onProgress?(out.count)

            let more = (obj["more_available"] as? Bool) ?? false
            guard more, let last = obj["last_token"] as? String, !last.isEmpty else { break }
            token = last
        }
        return out
    }

    /// Defensive parse — Bandcamp's item field names vary.
    static func parse(_ item: [String: Any], redownload: [String: String]) -> BCItem? {
        func str(_ keys: [String]) -> String? {
            for k in keys { if let v = item[k] as? String, !v.isEmpty { return v } }
            return nil
        }
        func int(_ keys: [String]) -> Int? {
            for k in keys { if let v = item[k] as? Int { return v } }
            return nil
        }
        let title = str(["item_title", "album_title", "title"]) ?? "Untitled"
        let artist = str(["band_name", "artist"]) ?? "Unknown Artist"
        let itemID = int(["item_id", "tralbum_id"]) ?? Int.random(in: 1...Int.max)

        // Download page URL lives in redownload_urls keyed by sale_item_type+sale_item_id.
        var downloadPage: String? = nil
        if let saleID = int(["sale_item_id"]) {
            let type = str(["sale_item_type"]) ?? "p"
            downloadPage = redownload["\(type)\(saleID)"]
        }

        return BCItem(
            id: itemID,
            title: title,
            artist: artist,
            artId: int(["item_art_id", "art_id"]),
            itemURL: str(["item_url"]),
            type: str(["item_type"]) ?? "album",
            downloadPageURL: downloadPage,
            review: str(["why"]),
            purchased: str(["purchased"]).flatMap(parsePurchaseDate)
        )
    }

    /// Bandcamp reports `purchased` like "07 Aug 2024 12:34:56 GMT".
    private static let purchaseFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "dd MMM yyyy HH:mm:ss zzz"
        return f
    }()
    private static func parsePurchaseDate(_ s: String) -> Date? { purchaseFormatter.date(from: s) }

    // MARK: - High-quality download

    /// Resolves the actual downloadable file URL (a zip for albums) in the best available format.
    func resolveDownloadURL(pageURL: String,
                            formats: [String] = ["flac", "alac", "wav", "aiff-lossless", "mp3-320"]
    ) async throws -> (url: URL, format: String) {
        guard let url = URL(string: pageURL) else { throw BandcampError.decode }
        let (data, resp) = try await http.data(for: request(url))
        try Self.check(resp)
        guard let html = String(data: data, encoding: .utf8),
              let blob = Self.extractPagedata(html),
              let items = blob["download_items"] as? [[String: Any]],
              let downloads = items.first?["downloads"] as? [String: Any] else {
            if Self.looksLikeLoginPage(data) { throw BandcampError.notAuthenticated }
            NSLog("Bandcamp: couldn't parse download page \(pageURL)")
            throw BandcampError.decode
        }

        var picked: (String, String)? = nil
        for f in formats {
            if let d = downloads[f] as? [String: Any], let u = d["url"] as? String { picked = (u, f); break }
        }
        guard let (dl, fmt) = picked else { throw BandcampError.decode }

        // The download URL must be "activated" via the statdownload endpoint to get the real file URL.
        let statStr = dl.replacingOccurrences(of: "/download/", with: "/statdownload/") + "&.vrs=1"
        if let statURL = URL(string: statStr),
           let (sdata, sresp) = try? await http.data(for: request(statURL)),
           ((sresp as? HTTPURLResponse).map { (200..<300).contains($0.statusCode) } ?? false),
           let final = Self.parseFinalURL(sdata) {
            return (final, fmt)
        }
        // Fallback: hit the download URL directly (it often 302s to the file).
        guard let direct = URL(string: dl) else { throw BandcampError.decode }
        return (direct, fmt)
    }

    /// Extract the `#pagedata` data-blob JSON from a Bandcamp page.
    static func extractPagedata(_ html: String) -> [String: Any]? {
        let search: Substring
        if let anchor = html.range(of: "id=\"pagedata\"") { search = html[anchor.upperBound...] }
        else { search = html[...] }
        guard let start = search.range(of: "data-blob=\"") else { return nil }
        let rest = search[start.upperBound...]
        guard let end = rest.range(of: "\"") else { return nil }
        let raw = htmlUnescape(String(rest[..<end.lowerBound]))
        guard let d = raw.data(using: .utf8) else { return nil }
        return try? JSONSerialization.jsonObject(with: d) as? [String: Any]
    }

    /// The statdownload response is JSONP-ish; pull out download_url.
    static func parseFinalURL(_ data: Data) -> URL? {
        if let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let s = obj["download_url"] as? String { return URL(string: s) }
        guard let text = String(data: data, encoding: .utf8) else { return nil }
        if let r = text.range(of: "\"download_url\"\\s*:\\s*\"([^\"]+)\"", options: .regularExpression) {
            let match = String(text[r])
            if let q = match.range(of: ":") {
                let urlPart = match[q.upperBound...]
                    .trimmingCharacters(in: CharacterSet(charactersIn: " \"\t"))
                    .replacingOccurrences(of: "\\/", with: "/")
                return URL(string: urlPart)
            }
        }
        return nil
    }

    /// Resolves the streamable tracks for an owned album by parsing its public page. Retries a
    /// couple of times on transient failures (a network blip, or Bandcamp briefly returning a
    /// non-album page so `data-tralbum` is missing) so one bad fetch doesn't surface as an error.
    func tracks(forItemURL itemURL: String) async throws -> [Track] {
        guard let url = URL(string: itemURL) else { return [] }
        return try await Self.retrying { try await self.fetchTracks(url: url, itemURL: itemURL) }
    }

    private func fetchTracks(url: URL, itemURL: String) async throws -> [Track] {
        try Self.tracks(fromTralbum: try await fetchTralbum(url: url, itemURL: itemURL))
    }

    /// Like `tracks(forItemURL:)`, plus the album's pre-order state from the same page (nil
    /// once it's released) — so a play can also notice that a pre-order has come out.
    func tracksAndPreorder(forItemURL itemURL: String) async throws -> (tracks: [Track], preorder: Preorder?) {
        guard let url = URL(string: itemURL) else { return ([], nil) }
        return try await Self.retrying {
            let blob = try await self.fetchTralbum(url: url, itemURL: itemURL)
            return (try Self.tracks(fromTralbum: blob), Self.preorder(fromTralbum: blob))
        }
    }

    private static let releaseDateFormat: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "dd MMM yyyy HH:mm:ss zzz"   // "06 Nov 2026 00:00:00 GMT"
        return f
    }()

    /// The pre-order state on an album page: `is_preorder` with a future release date, plus the
    /// whole tracklist — unreleased tracks are listed but carry no stream `file`.
    static func preorder(fromTralbum blob: [String: Any]) -> Preorder? {
        let current = blob["current"] as? [String: Any]
        guard (blob["is_preorder"] as? Bool) == true || (blob["album_is_preorder"] as? Bool) == true,
              let raw = (blob["album_release_date"] as? String) ?? (current?["release_date"] as? String),
              let date = releaseDateFormat.date(from: raw), date > Date() else { return nil }
        let listed = (blob["trackinfo"] as? [[String: Any]] ?? []).map { t in
            Preorder.ListedTrack(title: (t["title"] as? String) ?? "Untitled",
                                 duration: (t["duration"] as? Double).flatMap { $0 > 0 ? $0 : nil },
                                 released: (t["file"] as? [String: Any])?["mp3-128"] is String)
        }
        return listed.isEmpty ? nil : Preorder(releaseDate: date, tracks: listed)
    }

    /// One album page, parsed once: its tracklist plus the liner notes (about / credits) — so the
    /// background cache warm-up costs a single request per album.
    func albumPage(forItemURL itemURL: String) async throws -> (tracks: [Track], about: String?, credits: String?, preorder: Preorder?, year: String?) {
        guard let url = URL(string: itemURL) else { return ([], nil, nil, nil, nil) }
        let blob = try await fetchTralbum(url: url, itemURL: itemURL)
        let current = blob["current"] as? [String: Any]
        func clean(_ v: Any?) -> String? {
            guard let s = v as? String else { return nil }
            let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
            return t.isEmpty ? nil : t
        }
        return (try Self.tracks(fromTralbum: blob), clean(current?["about"]), clean(current?["credits"]),
                Self.preorder(fromTralbum: blob), Self.releaseYear(fromTralbum: blob))
    }

    /// The release year ("05 Oct 2023 00:00:00 GMT" → "2023"), from the album's release date.
    static func releaseYear(fromTralbum blob: [String: Any]) -> String? {
        let current = blob["current"] as? [String: Any]
        for v in [blob["album_release_date"], current?["release_date"], current?["publish_date"]] {
            if let s = v as? String, let r = s.range(of: #"\b(19|20)\d{2}\b"#, options: .regularExpression) {
                return String(s[r])
            }
        }
        return nil
    }

    private func fetchTralbum(url: URL, itemURL: String) async throws -> [String: Any] {
        let (data, resp) = try await http.data(for: request(url))
        try Self.check(resp)
        guard let html = String(data: data, encoding: .utf8),
              let blob = Self.extractTralbum(html) else {
            if Self.looksLikeLoginPage(data) { throw BandcampError.notAuthenticated }
            NSLog("Bandcamp: couldn't find data-tralbum on \(itemURL)")
            throw BandcampError.decode
        }
        return blob
    }

    private static func tracks(fromTralbum blob: [String: Any]) throws -> [Track] {
        let albumArtist = (blob["artist"] as? String) ?? "Unknown Artist"
        let artId = blob["art_id"] as? Int
        let artURL = artId.map { URL(string: "https://f4.bcbits.com/img/a\($0)_16.jpg")! }
        guard let trackInfo = blob["trackinfo"] as? [[String: Any]] else { throw BandcampError.decode }

        return trackInfo.compactMap { t in
            guard let files = t["file"] as? [String: Any],
                  var stream = files["mp3-128"] as? String else { return nil }
            if stream.hasPrefix("//") { stream = "https:" + stream }
            guard let streamURL = URL(string: stream) else { return nil }
            let title = (t["title"] as? String) ?? "Untitled"
            let duration = (t["duration"] as? Double).flatMap { $0 > 0 ? $0 : nil }
            return Track(title: title, artist: albumArtist, streamURL: streamURL, artworkURL: artURL, duration: duration)
        }
    }

    /// Whether an owned album's public page still exists on Bandcamp, from `probe(forItemURL:)`.
    /// The point is to tell a genuine removal apart from a transient failure so the dead-album
    /// detector never flags an album just because Bandcamp rate-limited or the network blipped.
    enum AlbumProbe: Sendable, Equatable {
        case alive(trackCount: Int)   // page resolves ≥1 streamable track
        case removed                  // 404/410, or a page with no playable album — it's gone
        case unavailable              // transient: rate-limited, offline, timeout — verdict unknown
        case needsAuth                // session expired
    }

    /// Single-shot probe of an owned album's public page to decide whether it still exists.
    /// Unlike `tracks(forItemURL:)` this never retries and never throws — it maps the outcome to
    /// an `AlbumProbe` so the caller can treat "removed" and "couldn't tell" very differently.
    func probe(forItemURL itemURL: String) async -> AlbumProbe {
        guard let url = URL(string: itemURL) else { return .removed }
        do {
            let (data, resp) = try await http.data(for: request(url))
            if let http = resp as? HTTPURLResponse {
                let code = http.statusCode
                if code == 404 || code == 410 { return .removed }
                if code == 401 || code == 403 { return .needsAuth }
                if !(200..<300).contains(code) { return .unavailable }   // 429 & other 5xx: unknown
            }
            if Self.looksLikeLoginPage(data) { return .needsAuth }
            guard let html = String(data: data, encoding: .utf8),
                  let blob = Self.extractTralbum(html) else {
                // A 200 with no album data-blob is Bandcamp's generic/redirect page for a pulled item.
                return .removed
            }
            let trackInfo = blob["trackinfo"] as? [[String: Any]] ?? []
            let playable = trackInfo.contains { ($0["file"] as? [String: Any])?["mp3-128"] is String }
            return playable ? .alive(trackCount: trackInfo.count) : .removed
        } catch {
            return .unavailable   // network error / timeout — can't verify, don't flag
        }
    }

    /// Runs `op`, retrying up to `attempts` times on *transient* failures with a short backoff.
    /// A dead session (`notAuthenticated`) is not transient — it's rethrown immediately so the
    /// caller can prompt a reconnect instead of stalling on doomed retries.
    private static func retrying<T>(attempts: Int = 3, delay: TimeInterval = 0.4,
                                    _ op: () async throws -> T) async throws -> T {
        var lastError: Error?
        for attempt in 0..<attempts {
            do { return try await op() }
            catch BandcampError.notAuthenticated { throw BandcampError.notAuthenticated }
            catch {
                lastError = error
                if attempt < attempts - 1 {
                    try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
                }
            }
        }
        throw lastError ?? BandcampError.decode
    }

    /// The album's free-text liner notes from its Bandcamp page: the "about" description and
    /// the artist's "credits" block, when present.
    func notes(forItemURL itemURL: String) async throws -> (about: String?, credits: String?) {
        guard let url = URL(string: itemURL) else { return (nil, nil) }
        let (data, resp) = try await http.data(for: request(url))
        try Self.check(resp)
        guard let html = String(data: data, encoding: .utf8),
              let blob = Self.extractTralbum(html) else { return (nil, nil) }
        let current = blob["current"] as? [String: Any]
        func clean(_ v: Any?) -> String? {
            guard let s = v as? String else { return nil }
            let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
            return t.isEmpty ? nil : t
        }
        return (clean(current?["about"]), clean(current?["credits"]))
    }

    /// Fetch an album page once and return both its tags *and* the band's stated location, so the
    /// genre + collection-map backfills share a single request — no per-artist MusicBrainz lookup.
    func tagsAndLocation(forItemURL itemURL: String) async throws -> (tags: [String], location: String?) {
        guard let url = URL(string: itemURL) else { return ([], nil) }
        let (data, resp) = try await http.data(for: request(url))
        try Self.check(resp)
        guard let html = String(data: data, encoding: .utf8) else { return ([], nil) }
        return (Self.extractTags(html), Self.extractLocation(html))
    }

    // MARK: - Artist discography

    /// The artist's public discography, scraped from their Bandcamp `/music` grid. Best-effort:
    /// returns [] when the band URL is unusable or the page has no grid. `fallbackArtist` names the
    /// band for single-artist pages (whose grid items omit an artist), while a label page's items
    /// carry their own `artist-override`. This is public data; the session cookie ride-along is
    /// harmless and lets private/pre-release items the fan owns resolve too.
    func discography(forBandURL bandURL: String, fallbackArtist: String) async throws -> [BCDiscographyItem] {
        guard var comps = URLComponents(string: bandURL) else { return [] }
        comps.path = "/music"
        comps.query = nil
        comps.fragment = nil
        guard let url = comps.url,
              let scheme = comps.scheme, let host = comps.host else { return [] }
        let root = "\(scheme)://\(host)"
        let (data, resp) = try await http.data(for: request(url))
        try Self.check(resp)
        guard let html = String(data: data, encoding: .utf8) else { return [] }
        return Self.parseDiscography(html, root: root, fallbackArtist: fallbackArtist)
    }

    /// Merges the two places Bandcamp lists grid items — the `<li>`s it renders on first paint and
    /// the `data-client-items` JSON it lazy-loads for the rest — deduped by tralbum id, in page order.
    static func parseDiscography(_ html: String, root: String, fallbackArtist: String) -> [BCDiscographyItem] {
        var out: [BCDiscographyItem] = []
        var seen = Set<Int>()
        for item in parseGridLIs(html, root: root, fallbackArtist: fallbackArtist)
            where seen.insert(item.id).inserted { out.append(item) }
        if let json = extractClientItems(html) {
            for o in json {
                if let item = parseDiscoItem(o, root: root, fallbackArtist: fallbackArtist),
                   seen.insert(item.id).inserted { out.append(item) }
            }
        }
        return out
    }

    /// The JSON array Bandcamp embeds on `<ol id="music-grid" data-client-items="[…]">` for the
    /// items past the first paint. HTML-escaped like the other data-blobs.
    static func extractClientItems(_ html: String) -> [[String: Any]]? {
        guard let start = html.range(of: "data-client-items=\"") else { return nil }
        let rest = html[start.upperBound...]
        guard let end = rest.range(of: "\"") else { return nil }
        let raw = htmlUnescape(String(rest[..<end.lowerBound]))
        guard let d = raw.data(using: .utf8) else { return nil }
        return try? JSONSerialization.jsonObject(with: d) as? [[String: Any]]
    }

    private static func parseDiscoItem(_ o: [String: Any], root: String, fallbackArtist: String) -> BCDiscographyItem? {
        guard let title = (o["title"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
              !title.isEmpty else { return nil }
        let id = (o["id"] as? Int) ?? (o["item_id"] as? Int) ?? (o["tralbum_id"] as? Int) ?? Int.random(in: 1...Int.max)
        var page = (o["page_url"] as? String) ?? (o["title_link"] as? String) ?? ""
        if page.hasPrefix("/") { page = root + page }
        guard page.hasPrefix("http") else { return nil }
        let type = (o["type"] as? String) ?? (page.contains("/track/") ? "track" : "album")
        let artist = (o["artist"] as? String).flatMap { $0.isEmpty ? nil : $0 }
            ?? (o["band_name"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? fallbackArtist
        return BCDiscographyItem(id: id, title: htmlUnescape(title), artist: artist,
                                 artId: o["art_id"] as? Int, pageURL: page, type: type)
    }

    /// Parses the statically-rendered `<li … data-item-id="album-123">` grid tiles.
    private static func parseGridLIs(_ html: String, root: String, fallbackArtist: String) -> [BCDiscographyItem] {
        guard let liRE = try? NSRegularExpression(
            pattern: #"<li[^>]*\bdata-item-id="(?:album|track)-(\d+)"[^>]*>([\s\S]*?)</li>"#) else { return [] }
        let ns = html as NSString
        var out: [BCDiscographyItem] = []
        for m in liRE.matches(in: html, range: NSRange(location: 0, length: ns.length)) {
            guard let id = Int(ns.substring(with: m.range(at: 1))) else { continue }
            let inner = ns.substring(with: m.range(at: 2))
            guard var href = firstGroup(inner, #"href="([^"]+)""#) else { continue }
            if href.hasPrefix("/") { href = root + href }
            guard href.hasPrefix("http") else { continue }
            let title = firstGroup(inner, #"class="title"[^>]*>\s*([^<]+)"#)?
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard let title, !title.isEmpty else { continue }
            let artId = firstGroup(inner, #"a(\d+)_\d+\.jpg"#).flatMap { Int($0) }
            let override = firstGroup(inner, #"class="artist-override"[^>]*>\s*([^<]+)"#)?
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let artist = (override?.isEmpty == false) ? override! : fallbackArtist
            out.append(BCDiscographyItem(id: id, title: htmlUnescape(title), artist: artist,
                                         artId: artId, pageURL: href,
                                         type: href.contains("/track/") ? "track" : "album"))
        }
        return out
    }

    /// First capture group of `pattern` in `s`, or nil.
    private static func firstGroup(_ s: String, _ pattern: String) -> String? {
        guard let re = try? NSRegularExpression(pattern: pattern) else { return nil }
        let ns = s as NSString
        guard let m = re.firstMatch(in: s, range: NSRange(location: 0, length: ns.length)),
              m.numberOfRanges > 1 else { return nil }
        return ns.substring(with: m.range(at: 1))
    }

    /// The band's location line on an album page: `<span class="location …">City, Country</span>`.
    /// It's the artist's self-stated origin — better for the map than a MusicBrainz best-guess.
    static func extractLocation(_ html: String) -> String? {
        guard let re = try? NSRegularExpression(pattern: #"class="location[^"]*"[^>]*>([^<]+)</span>"#) else { return nil }
        let ns = html as NSString
        guard let m = re.firstMatch(in: html, range: NSRange(location: 0, length: ns.length)) else { return nil }
        let loc = Self.htmlUnescape(ns.substring(with: m.range(at: 1)))
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return loc.isEmpty ? nil : loc
    }

    /// Bandcamp renders each tag as `<a class="tag" href="/tag/…">name</a>`.
    static func extractTags(_ html: String) -> [String] {
        var out: [String] = []
        var seen = Set<String>()
        guard let re = try? NSRegularExpression(pattern: #"class="tag"[^>]*>([^<]+)</a>"#) else { return [] }
        let ns = html as NSString
        for m in re.matches(in: html, range: NSRange(location: 0, length: ns.length)) {
            let tag = ns.substring(with: m.range(at: 1))
                .trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if !tag.isEmpty, seen.insert(tag).inserted { out.append(tag) }
        }
        return out
    }

    /// Pulls the `data-tralbum` JSON blob out of an album page.
    static func extractTralbum(_ html: String) -> [String: Any]? {
        for delimiter in ["\"", "'"] {
            let marker = "data-tralbum=\(delimiter)"
            guard let start = html.range(of: marker) else { continue }
            let rest = html[start.upperBound...]
            guard let end = rest.range(of: delimiter) else { continue }
            var raw = String(rest[..<end.lowerBound])
            if delimiter == "\"" { raw = htmlUnescape(raw) }
            if let d = raw.data(using: .utf8),
               let obj = try? JSONSerialization.jsonObject(with: d) as? [String: Any] {
                return obj
            }
        }
        return nil
    }

    static func htmlUnescape(_ s: String) -> String {
        s.replacingOccurrences(of: "&quot;", with: "\"")
         .replacingOccurrences(of: "&#39;", with: "'")
         .replacingOccurrences(of: "&#039;", with: "'")
         .replacingOccurrences(of: "&gt;", with: ">")
         .replacingOccurrences(of: "&lt;", with: "<")
         .replacingOccurrences(of: "&amp;", with: "&")
    }

    /// Parses the `<div id="pagedata" data-blob="{…}">` JSON that Bandcamp embeds in profile
    /// pages. The blob is HTML-escaped (internal quotes are `&quot;`), so the first raw `"`
    /// after `data-blob="` is the closing attribute delimiter.
    static func extractPageBlob(_ html: String) -> [String: Any]? {
        guard let id = html.range(of: "id=\"pagedata\"") else { return nil }
        let tail = html[id.upperBound...]
        guard let db = tail.range(of: "data-blob=\"") else { return nil }
        let after = tail[db.upperBound...]
        guard let end = after.firstIndex(of: "\"") else { return nil }
        let json = htmlUnescape(String(after[..<end]))
        return (try? JSONSerialization.jsonObject(with: Data(json.utf8))) as? [String: Any]
    }

    private static func check(_ resp: URLResponse) throws {
        guard let http = resp as? HTTPURLResponse else { return }
        guard (200..<300).contains(http.statusCode) else {
            if http.statusCode == 401 || http.statusCode == 403 { throw BandcampError.notAuthenticated }
            if http.statusCode == 429 { throw BandcampError.rateLimited }
            throw BandcampError.badResponse(http.statusCode)
        }
    }

    private static func isBandcampHost(_ url: URL) -> Bool {
        guard let host = url.host?.lowercased() else { return false }
        return host == "bandcamp.com" || host.hasSuffix(".bandcamp.com")
    }

    /// Bandcamp answers an expired `identity` cookie with HTTP 200 + a login/redirect page
    /// rather than a 401. Detect that so callers can clear the dead session instead of
    /// surfacing a generic "couldn't read your collection" decode error.
    /// Bandcamp's JSON APIs report failures in-band with HTTP 200:
    /// `{"error":true,"error_message":"must be logged in"}`. Maps the stale-session one to
    /// `.sessionExpired`; other in-band errors are left to the caller (nil).
    static func apiError(_ obj: [String: Any]) -> BandcampError? {
        guard (obj["error"] as? Bool) == true else { return nil }
        let msg = (obj["error_message"] as? String ?? "").lowercased()
        return msg.contains("logged in") || msg.contains("log in") ? .sessionExpired : nil
    }

    static func apiError(_ data: Data) -> BandcampError? {
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        return apiError(obj)
    }

    static func looksLikeLoginPage(_ data: Data) -> Bool {
        guard let s = String(data: data.prefix(4000), encoding: .utf8)?.lowercased() else { return false }
        guard s.contains("<html") || s.contains("<!doctype") else { return false }
        return s.contains("/login") || s.contains("name=\"password\"") || s.contains("log in to bandcamp")
    }
}

