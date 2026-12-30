import Foundation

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
    var review: String? = nil
    /// When the fan bought this item (Bandcamp's `purchased` date).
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

enum BandcampError: LocalizedError {
    case notAuthenticated
    case badResponse(Int)
    case decode

    var errorDescription: String? {
        switch self {
        case .notAuthenticated: return "Not connected to Bandcamp. Please connect your account."
        case .badResponse(let code): return "Bandcamp returned an error (\(code)). Your session may have expired — reconnect."
        case .decode: return "Couldn't read your collection from Bandcamp."
        }
    }
}

/// Talks to Bandcamp's (undocumented) fan-collection endpoints using the session `identity` cookie.
/// Legitimate for reading *your own* purchases; endpoints are unofficial so this is isolated here.
struct BandcampClient {
    let identity: String

    /// Dedicated session for everything that carries the Bandcamp cookie: ephemeral (nothing is
    /// written to the shared cookie jar or disk cache, so Disconnect leaves no session behind) and
    /// guarded so the cookie header is dropped if a response redirects to a non-Bandcamp host.
    static let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        return URLSession(configuration: config, delegate: BandcampRedirectGuard(), delegateQueue: nil)
    }()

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
    func fanID() async throws -> Int {
        let url = URL(string: "https://bandcamp.com/api/fan/2/collection_summary")!
        let (data, resp) = try await Self.session.data(for: request(url))
        try Self.check(resp)
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            if Self.looksLikeLoginPage(data) { throw BandcampError.notAuthenticated }
            throw BandcampError.decode
        }
        if let fid = obj["fan_id"] as? Int { return fid }
        if let summary = obj["collection_summary"] as? [String: Any],
           let fid = summary["fan_id"] as? Int { return fid }
        throw BandcampError.decode
    }

    /// Pages through the entire purchased collection.
    func collection(fanID: Int) async throws -> [BCItem] {
        let url = URL(string: "https://bandcamp.com/api/fancollection/1/collection_items")!
        var token = "\(Int(Date().timeIntervalSince1970))::a::"
        var out: [BCItem] = []
        // Bandcamp's paging can repeat an item across page boundaries — dedupe by
        // item URL (falling back to id) so the collection never lists the same album twice.
        var seen = Set<String>()

        for _ in 0..<200 { // hard safety cap on pages
            let payload: [String: Any] = ["fan_id": fanID, "older_than_token": token, "count": 100]
            let body = try JSONSerialization.data(withJSONObject: payload)
            let (data, resp) = try await Self.session.data(for: request(url, method: "POST", body: body))
            try Self.check(resp)
            guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let items = obj["items"] as? [[String: Any]] else {
                if Self.looksLikeLoginPage(data) { throw BandcampError.notAuthenticated }
                NSLog("Bandcamp collection_items decode failed (\(data.count) bytes)")
                throw BandcampError.decode
            }
            let redownload = obj["redownload_urls"] as? [String: String] ?? [:]
            for item in items.compactMap({ Self.parse($0, redownload: redownload) }) {
                let key = item.itemURL ?? "id:\(item.id)"
                if seen.insert(key).inserted { out.append(item) }
            }

            let more = (obj["more_available"] as? Bool) ?? false
            guard more, let last = obj["last_token"] as? String, !last.isEmpty else { break }
            token = last
        }
        return out
    }

    // MARK: - Friends (followed fans + their collections)

    /// The logged-in account's username (for building its public profile URL).
    func username() async throws -> String {
        let url = URL(string: "https://bandcamp.com/api/fan/2/collection_summary")!
        let (data, resp) = try await Self.session.data(for: request(url))
        try Self.check(resp)
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let summary = obj["collection_summary"] as? [String: Any],
              let name = summary["username"] as? String, !name.isEmpty else {
            if Self.looksLikeLoginPage(data) { throw BandcampError.notAuthenticated }
            throw BandcampError.decode
        }
        return name
    }

    /// The fans this account follows — the app's "friends". No clean JSON endpoint, so we read the
    /// public profile page's embedded data-blob (`item_cache.following_fans`). Returns the first
    /// batch Bandcamp inlines (~20); deeper paging isn't wired up.
    func followingFans() async throws -> [Friend] {
        let name = try await username()
        guard let url = URL(string: "https://bandcamp.com/\(name)") else { throw BandcampError.decode }
        let (data, resp) = try await Self.session.data(for: request(url))
        try Self.check(resp)
        // Don't run looksLikeLoginPage here — a real HTML profile page legitimately contains
        // "/login" links; username() already guarded a dead session.
        guard let blob = Self.extractPageBlob(String(decoding: data, as: UTF8.self)),
              let cache = blob["item_cache"] as? [String: Any],
              let fans = cache["following_fans"] as? [String: Any] else { return [] }
        let meta = blob["following_fans_data"] as? [String: Any]
        func seq(_ key: String) -> [String] { ((meta?[key] as? [Any]) ?? []).map { "\($0)" } }
        var order: [String] = []
        var seen = Set<String>()
        for k in seq("sequence") + seq("pending_sequence") + Array(fans.keys)
            where seen.insert(k).inserted { order.append(k) }
        return order.compactMap { (fans[$0] as? [String: Any]).flatMap(Friend.parse) }
    }

    /// One page of a fan's collection — items plus the token for the next page (nil at the end).
    func collectionPage(fanID: Int, olderThan token: String?, count: Int = 20) async throws -> (items: [BCItem], next: String?) {
        try await itemsPage(endpoint: "collection_items", category: "a", fanID: fanID, token: token, count: count)
    }
    /// One page of a fan's wishlist.
    func wishlistPage(fanID: Int, olderThan token: String?, count: Int = 20) async throws -> (items: [BCItem], next: String?) {
        try await itemsPage(endpoint: "wishlist_items", category: "w", fanID: fanID, token: token, count: count)
    }

    private func itemsPage(endpoint: String, category: String, fanID: Int,
                           token: String?, count: Int) async throws -> (items: [BCItem], next: String?) {
        let url = URL(string: "https://bandcamp.com/api/fancollection/1/\(endpoint)")!
        let tok = token ?? "\(Int(Date().timeIntervalSince1970))::\(category)::"
        let payload: [String: Any] = ["fan_id": fanID, "older_than_token": tok, "count": count]
        let body = try JSONSerialization.data(withJSONObject: payload)
        let (data, resp) = try await Self.session.data(for: request(url, method: "POST", body: body))
        try Self.check(resp)
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let items = obj["items"] as? [[String: Any]] else {
            if Self.looksLikeLoginPage(data) { throw BandcampError.notAuthenticated }
            throw BandcampError.decode
        }
        let redownload = obj["redownload_urls"] as? [String: String] ?? [:]
        let parsed = items.compactMap { Self.parse($0, redownload: redownload) }
        let more = (obj["more_available"] as? Bool) ?? false
        let last = obj["last_token"] as? String
        let next = (more && (last?.isEmpty == false)) ? last : nil
        return (parsed, next)
    }

    /// Pulls the `data-blob` JSON out of a Bandcamp profile page's `#pagedata` element.
    static func extractPageBlob(_ html: String) -> [String: Any]? {
        guard let id = html.range(of: "id=\"pagedata\"") else { return nil }
        let tail = html[id.upperBound...]
        guard let db = tail.range(of: "data-blob=\"") else { return nil }
        let after = tail[db.upperBound...]
        guard let end = after.firstIndex(of: "\"") else { return nil }
        let json = htmlUnescape(String(after[..<end]))
        return (try? JSONSerialization.jsonObject(with: Data(json.utf8))) as? [String: Any]
    }

    /// Defensive parse — Bandcamp's item field names vary.
    private static func parse(_ item: [String: Any], redownload: [String: String]) -> BCItem? {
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
    ) async throws -> (url: URL, format: String, bytes: Int64?) {
        let downloads = try await downloadsTable(pageURL: pageURL)
        var picked: (String, String)? = nil
        for f in formats {
            if let d = downloads[f] as? [String: Any], let u = d["url"] as? String { picked = (u, f); break }
        }
        guard let (dl, fmt) = picked else { throw BandcampError.decode }
        let bytes = Self.sizeBytes(downloads[fmt])

        // The download URL must be "activated" via the statdownload endpoint to get the real file URL.
        let statStr = dl.replacingOccurrences(of: "/download/", with: "/statdownload/") + "&.vrs=1"
        if let statURL = URL(string: statStr),
           let (sdata, sresp) = try? await Self.session.data(for: request(statURL)),
           ((sresp as? HTTPURLResponse).map { (200..<300).contains($0.statusCode) } ?? false),
           let final = Self.parseFinalURL(sdata) {
            return (final, fmt, bytes)
        }
        // Fallback: hit the download URL directly (it often 302s to the file).
        guard let direct = URL(string: dl) else { throw BandcampError.decode }
        return (direct, fmt, bytes)
    }

    /// The download size Bandcamp lists for the format we'd download (nil when it isn't given).
    func downloadSize(pageURL: String,
                      formats: [String] = ["flac", "alac", "wav", "aiff-lossless", "mp3-320"]) async throws -> Int64? {
        let downloads = try await downloadsTable(pageURL: pageURL)
        guard let f = formats.first(where: { (downloads[$0] as? [String: Any])?["url"] != nil }) else { return nil }
        return Self.sizeBytes(downloads[f])
    }

    private func downloadsTable(pageURL: String) async throws -> [String: Any] {
        guard let url = URL(string: pageURL) else { throw BandcampError.decode }
        let (data, resp) = try await Self.session.data(for: request(url))
        try Self.check(resp)
        guard let html = String(data: data, encoding: .utf8),
              let blob = Self.extractPagedata(html),
              let items = blob["download_items"] as? [[String: Any]],
              let downloads = items.first?["downloads"] as? [String: Any] else {
            if Self.looksLikeLoginPage(data) { throw BandcampError.notAuthenticated }
            NSLog("Bandcamp: couldn't parse a download page")   // the URL is signed — don't log it
            throw BandcampError.decode
        }
        return downloads
    }

    /// "412.3MB" / "1.1GB" / "850KB" → bytes.
    static func sizeBytes(_ entry: Any?) -> Int64? {
        guard let s = ((entry as? [String: Any])?["size_mb"] as? String)?.uppercased()
                .replacingOccurrences(of: " ", with: "") else { return nil }
        let units: [(String, Double)] = [("GB", 1_000_000_000), ("MB", 1_000_000), ("KB", 1_000)]
        for (u, m) in units where s.hasSuffix(u) {
            if let v = Double(s.dropLast(u.count)), v > 0 { return Int64(v * m) }
        }
        return nil
    }

    /// Extract the `#pagedata` data-blob JSON from a Bandcamp page.
    private static func extractPagedata(_ html: String) -> [String: Any]? {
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
    private static func parseFinalURL(_ data: Data) -> URL? {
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

    /// Resolves the streamable tracks for an owned album by parsing its public page.
    func tracks(forItemURL itemURL: String) async throws -> [Track] {
        guard let url = URL(string: itemURL) else { return [] }
        let (data, resp) = try await Self.session.data(for: request(url))
        try Self.check(resp)
        guard let html = String(data: data, encoding: .utf8),
              let blob = Self.extractTralbum(html) else {
            if Self.looksLikeLoginPage(data) { throw BandcampError.notAuthenticated }
            NSLog("Bandcamp: couldn't find data-tralbum on \(itemURL)")
            throw BandcampError.decode
        }
        guard blob["trackinfo"] is [[String: Any]] else { throw BandcampError.decode }
        return Self.mapTracks(blob)
    }

    /// Like `tracks(forItemURL:)`, plus the album's pre-order state from the same page (nil once
    /// it's released) — so a play can also notice that a pre-order has come out.
    func tracksAndPreorder(forItemURL itemURL: String) async throws -> (tracks: [Track], preorder: Preorder?) {
        guard let url = URL(string: itemURL) else { return ([], nil) }
        let (data, resp) = try await Self.session.data(for: request(url))
        try Self.check(resp)
        guard let html = String(data: data, encoding: .utf8),
              let blob = Self.extractTralbum(html) else {
            if Self.looksLikeLoginPage(data) { throw BandcampError.notAuthenticated }
            throw BandcampError.decode
        }
        guard blob["trackinfo"] is [[String: Any]] else { throw BandcampError.decode }
        return (Self.mapTracks(blob), Self.preorder(fromTralbum: blob))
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

    /// Fetch the album page ONCE and parse BOTH the streamable tracks and the presentation
    /// Extras — so opening an album doesn't download the same HTML twice (tracks + extras).
    /// Best-effort: returns whatever parsed (empty tracks / nil fields) rather than throwing on
    /// a soft parse miss, so a missing "about" never blocks the tracklist.
    func albumPage(forItemURL itemURL: String) async throws -> (tracks: [Track], extras: Extras, preorder: Preorder?) {
        guard let url = URL(string: itemURL) else { return ([], Extras(), nil) }
        let (data, resp) = try await Self.session.data(for: request(url))
        try Self.check(resp)
        guard let html = String(data: data, encoding: .utf8) else {
            if Self.looksLikeLoginPage(data) { throw BandcampError.notAuthenticated }
            throw BandcampError.decode
        }
        let blob = Self.extractTralbum(html)
        if blob == nil, Self.looksLikeLoginPage(data) { throw BandcampError.notAuthenticated }
        return (blob.map(Self.mapTracks) ?? [], Self.parseExtras(html, blob), blob.flatMap(Self.preorder(fromTralbum:)))
    }

    /// Map a parsed `data-tralbum` blob to streamable tracks.
    private static func mapTracks(_ blob: [String: Any]) -> [Track] {
        let albumArtist = (blob["artist"] as? String) ?? "Unknown Artist"
        let artId = blob["art_id"] as? Int
        let artURL = artId.map { URL(string: "https://f4.bcbits.com/img/a\($0)_16.jpg")! }
        guard let trackInfo = blob["trackinfo"] as? [[String: Any]] else { return [] }
        return trackInfo.compactMap { t in
            guard let files = t["file"] as? [String: Any],
                  var stream = files["mp3-128"] as? String else { return nil }
            if stream.hasPrefix("//") { stream = "https:" + stream }
            guard let streamURL = URL(string: stream) else { return nil }
            let title = (t["title"] as? String) ?? "Untitled"
            var track = Track(title: title, artist: albumArtist, streamURL: streamURL, artworkURL: artURL)
            track.duration = (t["duration"] as? Double).flatMap { $0 > 0 ? $0 : nil }
            return track
        }
    }

    /// Album "presentation" text + credits from the album page, and the artist's
    /// location + bio from the band page. All best-effort — any field may be nil.
    struct Extras: Sendable, Codable {
        var about: String?
        var credits: String?
        var location: String?
        var label: String?
        /// Release year ("2023"), for credit-profile timelines. Optional so saved pages still decode.
        var year: String?
    }

    func albumExtras(forItemURL itemURL: String) async throws -> Extras {
        guard let url = URL(string: itemURL) else { return Extras() }
        let (data, resp) = try await Self.session.data(for: request(url))
        try Self.check(resp)
        guard let html = String(data: data, encoding: .utf8) else { return Extras() }
        return Self.parseExtras(html, Self.extractTralbum(html))
    }

    /// Parse the presentation Extras (about/credits/label/location) from an album page's HTML
    /// and its already-extracted `data-tralbum` blob.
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

    private static func parseExtras(_ html: String, _ blob: [String: Any]?) -> Extras {
        var extras = Extras()
        if let cur = blob?["current"] as? [String: Any] {
            extras.about = (cur["about"] as? String)?.trimmedNonEmpty
            extras.credits = (cur["credits"] as? String)?.trimmedNonEmpty
            extras.label = (cur["label"] as? String)?.trimmedNonEmpty
        }
        if let blob { extras.year = releaseYear(fromTralbum: blob) }
        // The band's stated location line on the album page: <span class="location …">City</span>.
        extras.location = extractLocation(html)
        // Fall back to the page's description blurb when the artist wrote no "about" text.
        if extras.about == nil { extras.about = extractOGDescription(html) }
        return extras
    }

    /// The artist's own biography from their Bandcamp band page (best-effort). Derives the band
    /// root (e.g. `https://jawnino.bandcamp.com`) from any of their item URLs, then reads the
    /// `#bio-text` block the artist wrote.
    func artistBio(fromItemURL itemURL: String) async -> String? {
        guard let u = URL(string: itemURL), let scheme = u.scheme, let host = u.host,
              let bandURL = URL(string: "\(scheme)://\(host)") else { return nil }
        guard let (data, resp) = try? await Self.session.data(for: request(bandURL)),
              ((try? Self.check(resp)) != nil),
              let html = String(data: data, encoding: .utf8) else { return nil }
        return Self.extractBandBio(html)
    }

    /// The artist's photo (the "bio pic") on their band page, `https://<host>/music`, as a 1200 px
    /// CDN URL. `reached` is false when the page couldn't be loaded (offline), so a miss isn't
    /// remembered then. Public page: no session cookie.
    static func artistPhoto(host: String) async -> (reached: Bool, url: URL?) {
        guard let page = URL(string: "https://\(host)/music") else { return (false, nil) }
        var r = URLRequest(url: page)
        r.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        r.timeoutInterval = 12
        guard let (data, resp) = try? await session.data(for: r),
              (resp as? HTTPURLResponse)?.statusCode == 200,
              let html = String(data: data, encoding: .utf8) else { return (false, nil) }
        return (true, extractBioPhoto(html))
    }

    /// `<div class="artists-bio-pic"><a class="popupImage" href="…_10.jpg"><img class="band-photo" src="…">`
    static func extractBioPhoto(_ html: String) -> URL? {
        let found = firstGroup(#"artists-bio-pic[\s\S]{0,600}?href="(https://f4\.bcbits\.com/img/[^"]+)""#, html)
            ?? firstGroup(#"<img src="(https://f4\.bcbits\.com/img/[^"]+)"[^>]*class="band-photo""#, html)
            ?? firstGroup(#"class="band-photo"[^>]*src="(https://f4\.bcbits\.com/img/[^"]+)""#, html)
        guard let raw = found else { return nil }
        return URL(string: raw.replacingOccurrences(of: #"_\d+\.jpg$"#, with: "_10.jpg", options: .regularExpression))
    }

    /// One release in an artist's Bandcamp discography (from their band page music grid).
    struct BandRelease: Sendable { let title: String; let url: String; let artURL: String? }

    /// The artist's full discography, read from their Bandcamp band page's music grid. Best-effort;
    /// returns [] if the page can't be fetched/parsed. Derives the band root from any item URL.
    func discography(fromItemURL itemURL: String) async -> [BandRelease] {
        guard let u = URL(string: itemURL), let scheme = u.scheme, let host = u.host,
              let bandURL = URL(string: "\(scheme)://\(host)/music") else { return [] }
        guard let (data, resp) = try? await Self.session.data(for: request(bandURL)),
              ((try? Self.check(resp)) != nil),
              let html = String(data: data, encoding: .utf8) else { return [] }
        return Self.parseDiscography(html, host: host, scheme: scheme)
    }

    /// Parse the `music-grid` on a band page. Prefers its `data-client-items` JSON (present only on
    /// some layouts); otherwise walks each rendered `<li class="music-grid-item">` for its link,
    /// title, and cover (the common case — the grid art lives in each item's `<img>`).
    static func parseDiscography(_ html: String, host: String, scheme: String) -> [BandRelease] {
        func absolute(_ path: String) -> String { path.hasPrefix("http") ? path : "\(scheme)://\(host)\(path)" }
        let ns = html as NSString
        var out: [BandRelease] = []
        var seen = Set<String>()

        // Preferred: the JSON blob some layouts ship with (art via art_id).
        if let re = try? NSRegularExpression(pattern: #"id="music-grid"[^>]*data-client-items="([^"]*)""#),
           let m = re.firstMatch(in: html, range: NSRange(location: 0, length: ns.length)),
           let data = htmlUnescape(ns.substring(with: m.range(at: 1))).data(using: .utf8),
           let arr = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] {
            for item in arr {
                guard let page = item["page_url"] as? String, seen.insert(page).inserted else { continue }
                let title = (item["title"] as? String)?.trimmedNonEmpty ?? "Untitled"
                let art = (item["art_id"] as? Int).map { "https://f4.bcbits.com/img/a\($0)_16.jpg" }
                out.append(BandRelease(title: title, url: absolute(page), artURL: art))
            }
        }

        // The rendered grid items (usual case): pull link, title, and cover from each <li>.
        if let re = try? NSRegularExpression(pattern: #"<li[^>]*music-grid-item[\s\S]*?</li>"#) {
            for m in re.matches(in: html, range: NSRange(location: 0, length: ns.length)) {
                let block = ns.substring(with: m.range)
                guard let href = firstGroup(#"href="(/(?:album|track)/[^"]+)""#, block),
                      seen.insert(href).inserted else { continue }
                let title = firstGroup(#"<p class="title">([\s\S]*?)</p>"#, block).map {
                    htmlUnescape($0.replacingOccurrences(of: "<[^>]+>", with: " ", options: .regularExpression))
                        .trimmedNonEmpty ?? "Untitled"
                } ?? "Untitled"
                // Prefer a lazy-load data-original; else the <img src>; skip blank.gif placeholders.
                let art = firstGroup(#"data-original="(https://f4\.bcbits\.com/img/[^"]+)""#, block)
                    ?? firstGroup(#"src="(https://f4\.bcbits\.com/img/(?!blank)[^"]+)""#, block)
                out.append(BandRelease(title: title, url: absolute(href), artURL: art.map(upsizeArt)))
            }
        }
        return out
    }

    /// First capture group of `pattern` in `s`, or nil.
    private static func firstGroup(_ pattern: String, _ s: String) -> String? {
        guard let re = try? NSRegularExpression(pattern: pattern) else { return nil }
        let ns = s as NSString
        guard let m = re.firstMatch(in: s, range: NSRange(location: 0, length: ns.length)),
              m.numberOfRanges > 1 else { return nil }
        return ns.substring(with: m.range(at: 1))
    }

    /// Upscale a Bandcamp art URL to a crisp size (grid ships `_2` ≈ 350px; `_16` ≈ 700px).
    private static func upsizeArt(_ url: String) -> String {
        url.replacingOccurrences(of: #"_\d+\.jpg$"#, with: "_16.jpg", options: .regularExpression)
    }

    /// The `#bio-text` block on a Bandcamp band page — the artist's self-written bio.
    static func extractBandBio(_ html: String) -> String? {
        guard let re = try? NSRegularExpression(pattern: #"id="bio-text"[^>]*>([\s\S]*?)</p>"#) else { return nil }
        let ns = html as NSString
        guard let m = re.firstMatch(in: html, range: NSRange(location: 0, length: ns.length)) else { return nil }
        let raw = ns.substring(with: m.range(at: 1))
            .replacingOccurrences(of: "<br[^>]*>", with: "\n", options: .regularExpression)
            .replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
        return htmlUnescape(raw).trimmedNonEmpty
    }

    /// The album page's `og:description` — a fallback "presentation" blurb (release date + tracklist)
    /// when the artist didn't write an explicit about text.
    static func extractOGDescription(_ html: String) -> String? {
        guard let re = try? NSRegularExpression(pattern: #"<meta property="og:description" content="([^"]*)""#) else { return nil }
        let ns = html as NSString
        guard let m = re.firstMatch(in: html, range: NSRange(location: 0, length: ns.length)) else { return nil }
        return htmlUnescape(ns.substring(with: m.range(at: 1))).trimmedNonEmpty
    }

    /// The band's location line on an album/band page: `<span class="location …">City, Country</span>`.
    /// The artist's self-stated origin — reliable, no scraping guesswork.
    static func extractLocation(_ html: String) -> String? {
        guard let re = try? NSRegularExpression(pattern: #"class="location[^"]*"[^>]*>([^<]+)</span>"#) else { return nil }
        let ns = html as NSString
        guard let m = re.firstMatch(in: html, range: NSRange(location: 0, length: ns.length)) else { return nil }
        return htmlUnescape(ns.substring(with: m.range(at: 1))).trimmedNonEmpty
    }

    /// Pulls the `data-tralbum` JSON blob out of an album page.
    private static func extractTralbum(_ html: String) -> [String: Any]? {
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

    private static func htmlUnescape(_ s: String) -> String {
        s.replacingOccurrences(of: "&quot;", with: "\"")
         .replacingOccurrences(of: "&#39;", with: "'")
         .replacingOccurrences(of: "&#039;", with: "'")
         .replacingOccurrences(of: "&gt;", with: ">")
         .replacingOccurrences(of: "&lt;", with: "<")
         .replacingOccurrences(of: "&amp;", with: "&")
    }

    private static func check(_ resp: URLResponse) throws {
        guard let http = resp as? HTTPURLResponse else { return }
        guard (200..<300).contains(http.statusCode) else {
            if http.statusCode == 401 || http.statusCode == 403 { throw BandcampError.notAuthenticated }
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
    static func looksLikeLoginPage(_ data: Data) -> Bool {
        guard let s = String(data: data.prefix(4000), encoding: .utf8)?.lowercased() else { return false }
        guard s.contains("<html") || s.contains("<!doctype") else { return false }
        // A real login form — not just any page with a "/login" link (every Bandcamp page has
        // one in its header), which used to read as "signed out" and end the session.
        return s.contains("name=\"password\"") || s.contains("type=\"password\"")
            || s.contains("log in to bandcamp")
    }
}

private extension String {
    /// Trimmed of surrounding whitespace/newlines; nil if that leaves it empty.
    var trimmedNonEmpty: String? {
        let t = trimmingCharacters(in: .whitespacesAndNewlines)
        return t.isEmpty ? nil : t
    }
}

/// Strips the session cookie from any redirect that leaves Bandcamp (e.g. the download link's
/// 302 to the CDN) — the cookie must only ever reach bandcamp.com and its subdomains.
final class BandcampRedirectGuard: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest) async -> URLRequest? {
        var next = request
        let host = request.url?.host?.lowercased() ?? ""
        if !(host == "bandcamp.com" || host.hasSuffix(".bandcamp.com")) {
            next.setValue(nil, forHTTPHeaderField: "Cookie")
        }
        return next
    }
}
