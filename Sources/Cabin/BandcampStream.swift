import AVFoundation

/// Opens Bandcamp stream links as the signed-in fan.
///
/// An owned album's page lists a `stream_redirect` link for every track, but Bandcamp only
/// honours the ones the artist made public (singles/previews) without a session — the rest 404
/// unless the `identity` cookie comes along. AVPlayer sends no cookies by default, so most tracks
/// of albums whose artist streams only a couple of singles were unplayable.
///
/// The cookie is attached as a domain-scoped `HTTPCookie` (bandcamp.com only), so it never goes
/// to the CDN host the redirect lands on.
enum BandcampStream {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var _identity: String?

    /// The signed-in session; kept in sync by `AppState.identity`.
    static var identity: String? {
        get { lock.withLock { _identity } }
        set { lock.withLock { _identity = newValue } }
    }

    static func isBandcampHost(_ url: URL) -> Bool {
        guard url.scheme == "https", let host = url.host?.lowercased() else { return false }
        return host == "bandcamp.com" || host.hasSuffix(".bandcamp.com")
    }

    private static func cookie(_ identity: String) -> HTTPCookie? {
        HTTPCookie(properties: [.domain: ".bandcamp.com", .path: "/", .name: "identity",
                                .value: identity, .secure: "TRUE"])
    }

    /// An asset for `url` that carries the session cookie when it's a Bandcamp link.
    static func asset(for url: URL) -> AVURLAsset {
        guard isBandcampHost(url), let id = identity, let c = cookie(id) else { return AVURLAsset(url: url) }
        return AVURLAsset(url: url, options: [AVURLAssetHTTPCookiesKey: [c]])
    }

    static func playerItem(for url: URL) -> AVPlayerItem { AVPlayerItem(asset: asset(for: url)) }

    /// Follows a Bandcamp `stream_redirect` (with the cookie) to the CDN file URL, for plain
    /// URLSession downloads. Non-Bandcamp URLs, or a failed lookup, come back unchanged.
    static func resolve(_ url: URL) async -> URL {
        guard isBandcampHost(url), let id = identity else { return url }
        var r = URLRequest(url: url)
        r.httpMethod = "HEAD"
        r.setValue("identity=\(id)", forHTTPHeaderField: "Cookie")
        let session = URLSession(configuration: .ephemeral, delegate: NoRedirect.shared, delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        guard let (_, resp) = try? await session.data(for: r),
              let http = resp as? HTTPURLResponse, (300..<400).contains(http.statusCode),
              let loc = http.value(forHTTPHeaderField: "Location"),
              let next = URL(string: loc, relativeTo: url)?.absoluteURL else { return url }
        return next
    }

    private final class NoRedirect: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
        static let shared = NoRedirect()
        func urlSession(_ session: URLSession, task: URLSessionTask,
                        willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest) async -> URLRequest? { nil }
    }
}
