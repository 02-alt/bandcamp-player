import SwiftUI
import ImageIO
import CryptoKit

/// In-memory cache of decoded cover images, so scrolling the grid doesn't
/// re-decode `Data`/re-download URLs every frame.
enum ArtworkCache {
    /// Cap decoded covers so a full-res embedded JPEG (imported files can be 2000px+) doesn't
    /// decode to a giant bitmap for a small cell. Bandcamp art is ≤700px, so this never upscales
    /// or softens it. Points-ish; comfortably crisp for the full-width album-detail cover too.
    static let coverMaxPixel: CGFloat = 1200

    /// Decode sizes (longest edge, px). A cover on screen decodes at the smallest bucket that's at
    /// least its displayed size × the screen scale (+10 % headroom for perspective/rounding), so it
    /// is never shown below its pixel size and looks exactly as before — a 40 pt row thumbnail no
    /// longer holds a 1200 px bitmap. Anything bigger than 800 px gets the full `coverMaxPixel`.
    static let buckets: [CGFloat] = [160, 320, 480, 640, 800, coverMaxPixel]
    static func bucket(forPoints side: CGFloat, scale: CGFloat) -> CGFloat {
        let px = side * scale * 1.1
        return buckets.first { $0 >= px } ?? coverMaxPixel
    }

    // NSCache is internally thread-safe.
    nonisolated(unsafe) private static let cache: NSCache<NSString, PlatformImage> = {
        let c = NSCache<NSString, PlatformImage>()
        c.countLimit = 600
        c.totalCostLimit = 150 * 1024 * 1024   // decoded bytes, not just a count
        return c
    }()

    private static func cached(_ key: NSString) -> PlatformImage? { cache.object(forKey: key) }
    private static func put(_ img: PlatformImage, _ key: NSString) {
        #if os(iOS)
        let px = img.size.width * img.scale * img.size.height * img.scale
        #else
        let px = img.size.width * img.size.height
        #endif
        cache.setObject(img, forKey: key, cost: Int(px * 4))
    }

    /// Synchronous, cached decode of raw image bytes (embedded art, custom playlist covers,
    /// avatars) for places that render straight from `Data`. The first call decodes (downsampled
    /// to `maxPixel` px); every later render is a cache hit — instead of a full JPEG decode on the
    /// main thread on every body pass.
    static func image(data: Data, maxPixel: CGFloat) -> PlatformImage? {
        let key = rawKey(data, maxPixel)
        if let hit = cached(key) { return hit }
        guard let img = downsample(data, maxPixel: maxPixel) else { return nil }
        put(img, key)
        return img
    }

    private static func rawKey(_ data: Data, _ maxPixel: CGFloat) -> NSString {
        let head = data.prefix(64).base64EncodedString(), tail = data.suffix(64).base64EncodedString()
        return "raw:\(data.count):\(head):\(tail):\(Int(maxPixel))" as NSString
    }

    /// Decodes raw image bytes OFF the main thread into the cache `image(data:maxPixel:)` reads,
    /// so a page that is about to show them finds them decoded (same key, same pixels).
    static func prewarm(data: Data, maxPixel: CGFloat) async {
        let key = rawKey(data, maxPixel)
        guard cached(key) == nil else { return }
        if let img = await Task.detached(priority: .utility, operation: { downsample(data, maxPixel: maxPixel) }).value {
            put(img, key)
        }
    }

    /// Decoded + downsampled embedded artwork, cached by album id + a cheap fingerprint of the
    /// bytes. The decode runs OFF the main thread so scrolling a grid of fresh covers never hitches.
    static func embedded(id: UUID, data: Data, maxPixel: CGFloat = coverMaxPixel) async -> PlatformImage? {
        let fp = "\(data.count):\(data.first ?? 0):\(data.last ?? 0)"
        let key = "id:\(id.uuidString):\(fp):\(Int(maxPixel))" as NSString
        if let hit = cached(key) { return hit }
        let img = await Task.detached(priority: .userInitiated) { downsample(data, maxPixel: maxPixel) }.value
        if let img { put(img, key) }
        return img
    }

    /// Downloaded + downsampled remote artwork, decoded OFF the main thread and cached by URL.
    /// The bytes come from `CoverStore` (disk cache, one download per URL however many ask).
    static func remote(_ url: URL, maxPixel: CGFloat = coverMaxPixel) async -> PlatformImage? {
        let key = "\(url.absoluteString):\(Int(maxPixel))" as NSString
        if let hit = cached(key) { return hit }
        guard let data = await CoverStore.shared.data(for: url) else { return nil }
        let img = await Task.detached(priority: .userInitiated) { downsample(data, maxPixel: maxPixel) }.value
        if let img { put(img, key) }
        return img
    }

    /// The cover an `AlbumArt` on screen has already loaded, without decoding or downloading
    /// anything (nil if it hasn't loaded yet). For the cover flight's still image.
    /// The sharpest size already decoded wins.
    static func loadedCover(_ album: Album) -> PlatformImage? {
        for px in buckets.reversed() {
            if let d = album.artworkData {
                let fp = "\(d.count):\(d.first ?? 0):\(d.last ?? 0)"
                if let hit = cached("id:\(album.id.uuidString):\(fp):\(Int(px))" as NSString) { return hit }
            } else if let url = album.artworkURL {
                if let hit = cached("\(url.absoluteString):\(Int(px))" as NSString) { return hit }
            }
        }
        return nil
    }

    /// This URL's art at any size already decoded in memory: the smallest at least `px`, else the
    /// sharpest smaller one (drawn briefly upscaled until the right size loads). No decode.
    static func cachedAny(_ url: URL, atLeast px: CGFloat = 0) -> PlatformImage? {
        let s = url.absoluteString
        for b in buckets where b >= px { if let hit = cached("\(s):\(Int(b))" as NSString) { return hit } }
        for b in buckets.reversed() where b < px { if let hit = cached("\(s):\(Int(b))" as NSString) { return hit } }
        return nil
    }

    /// A cover RIGHT NOW, for a single cover that must not flash empty when it appears (the mini
    /// player, Now Playing): any size already in memory, else the downloaded copy on disk decoded
    /// on the spot. Never touches the network (nil → the caller loads as usual).
    static func immediate(_ url: URL, maxPixel: CGFloat = coverMaxPixel) -> PlatformImage? {
        if let hit = cachedAny(url, atLeast: maxPixel) { return hit }
        guard let data = CoverStore.diskData(for: url), let img = downsample(data, maxPixel: maxPixel) else { return nil }
        put(img, "\(url.absoluteString):\(Int(maxPixel))" as NSString)
        return img
    }

    /// `immediate` for an album: its embedded art (cached or decoded now) or its remote cover.
    static func immediateCover(_ album: Album) -> PlatformImage? {
        if let hit = loadedCover(album) { return hit }
        if let d = album.artworkData { return image(for: album.id, data: d) }
        if let url = album.artworkURL { return immediate(url) }
        return nil
    }

    /// Synchronous embedded decode — used by single-cover consumers (mini-players, Now Playing)
    /// where a one-off decode is fine. Returns a cache hit instantly; otherwise decodes on the
    /// caller's thread (downsampled). Scrolling surfaces should use the async `embedded(...)`.
    static func image(for id: UUID, data: Data, maxPixel: CGFloat = coverMaxPixel) -> PlatformImage? {
        let fp = "\(data.count):\(data.first ?? 0):\(data.last ?? 0)"
        let key = "id:\(id.uuidString):\(fp):\(Int(maxPixel))" as NSString
        if let hit = cached(key) { return hit }
        guard let img = downsample(data, maxPixel: maxPixel) else { return nil }
        put(img, key)
        return img
    }
}

/// Downloaded cover bytes: kept on disk (Caches/Covers, so a relaunch or an evicted bitmap doesn't
/// download again) and fetched once per URL, however many views ask for it at the same moment.
actor CoverStore {
    static let shared = CoverStore()
    private var inFlight: [URL: Task<Data?, Never>] = [:]
    private var trimmed = false
    private static let directory: URL = {
        let d = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Covers", isDirectory: true)
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }()
    private var dir: URL { Self.directory }

    /// The bytes already on this device (a local file, or a cover downloaded before), read
    /// synchronously; nil if it would need the network.
    nonisolated static func diskData(for url: URL) -> Data? {
        let file = url.isFileURL ? url : directory.appendingPathComponent(fileName(url))
        guard let d = try? Data(contentsOf: file), !d.isEmpty else { return nil }
        return d
    }
    /// Disk budget; past it the least recently written covers go first (checked once a launch).
    private static let maxBytes = 300 * 1024 * 1024

    func data(for url: URL) async -> Data? {
        if url.isFileURL { return try? Data(contentsOf: url) }
        if !trimmed { trimmed = true; let d = dir; Task.detached(priority: .utility) { Self.trim(d) } }
        if let running = inFlight[url] { return await running.value }
        let file = dir.appendingPathComponent(Self.fileName(url))
        let task = Task<Data?, Never>(priority: .userInitiated) {
            if let d = try? Data(contentsOf: file), !d.isEmpty { return d }
            guard let (d, response) = try? await URLSession.shared.data(from: url), !d.isEmpty else { return nil }
            if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) { return d }  // decode as before, don't keep
            try? d.write(to: file, options: .atomic)
            return d
        }
        inFlight[url] = task
        let d = await task.value
        inFlight[url] = nil
        return d
    }

    nonisolated private static func fileName(_ url: URL) -> String {
        SHA256.hash(data: Data(url.absoluteString.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    private static func trim(_ dir: URL) {
        let keys: [URLResourceKey] = [.fileSizeKey, .contentModificationDateKey]
        guard let files = try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: keys) else { return }
        var items = files.compactMap { f -> (URL, Int, Date)? in
            guard let v = try? f.resourceValues(forKeys: Set(keys)) else { return nil }
            return (f, v.fileSize ?? 0, v.contentModificationDate ?? .distantPast)
        }
        var total = items.reduce(0) { $0 + $1.1 }
        guard total > maxBytes else { return }
        items.sort { $0.2 < $1.2 }
        for (f, size, _) in items where total > maxBytes * 3 / 4 {
            try? FileManager.default.removeItem(at: f)
            total -= size
        }
    }
}

/// ImageIO thumbnail decode capped at `maxPixel` (longest edge). Off-main-safe (pure CPU, no
/// UIKit). Never upscales a smaller source. Falls back to a plain decode if ImageIO can't read it.
func downsample(_ data: Data, maxPixel: CGFloat) -> PlatformImage? {
    guard let src = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary) else {
        return PlatformImage(data: data)
    }
    let opts: [CFString: Any] = [
        kCGImageSourceCreateThumbnailFromImageAlways: true,
        kCGImageSourceShouldCacheImmediately: true,          // decode now, on this background thread
        kCGImageSourceCreateThumbnailWithTransform: true,
        // `maxPixel` is already in pixels (longest edge). It used to be ×3 here, so the default
        // 1200 became 3600 px — effectively no downsampling for 700–1200 px Bandcamp art.
        kCGImageSourceThumbnailMaxPixelSize: Int(maxPixel)
    ]
    guard let cg = CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary) else {
        return PlatformImage(data: data)
    }
    #if os(iOS)
    return UIImage(cgImage: cg)
    #else
    return NSImage(cgImage: cg, size: .zero)
    #endif
}

/// Remote image that caches the decoded result, so reused cells show instantly
/// and don't re-decode on scroll (unlike `AsyncImage`). Decoding is off-main.
struct CachedRemoteImage<Placeholder: View>: View {
    let url: URL?
    var maxPixel: CGFloat = ArtworkCache.coverMaxPixel
    @ViewBuilder var placeholder: () -> Placeholder
    @State private var image: PlatformImage?
    private let eager: Bool

    /// `eager`: a single cover that must not flash its placeholder — take the art from memory or
    /// disk synchronously on the first frame (`ArtworkCache.immediate`); the network still loads
    /// asynchronously. Leave it off in grids and lists.
    init(url: URL?, maxPixel: CGFloat = ArtworkCache.coverMaxPixel, eager: Bool = false,
         @ViewBuilder placeholder: @escaping () -> Placeholder) {
        self.url = url
        self.maxPixel = maxPixel
        self.placeholder = placeholder
        self.eager = eager
        _image = State(initialValue: eager ? url.flatMap { ArtworkCache.immediate($0, maxPixel: maxPixel) } : nil)
    }

    var body: some View {
        Group {
            if let image {
                Image(platformImage: image).resizable().scaledToFill()
            } else {
                placeholder()
            }
        }
        .onChange(of: url) { _, new in
            if eager { image = new.flatMap { ArtworkCache.immediate($0, maxPixel: maxPixel) } }
        }
        .task(id: url) { await load() }
    }

    private func load() async {
        guard let url else { image = nil; return }
        let img = await ArtworkCache.remote(url, maxPixel: maxPixel)
        if img != nil || image == nil { image = img }   // a failed fetch doesn't blank art already shown
    }
}
