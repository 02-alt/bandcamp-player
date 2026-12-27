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
}
