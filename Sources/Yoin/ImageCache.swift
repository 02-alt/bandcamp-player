import SwiftUI
import ImageIO

/// In-memory cache of decoded cover images, so scrolling the grid doesn't
/// re-decode `Data`/re-download URLs every frame.
enum ArtworkCache {
    /// Cap decoded covers so a full-res embedded JPEG (imported files can be 2000px+) doesn't
    /// decode to a giant bitmap for a small cell. Bandcamp art is ≤700px, so this never upscales
    /// or softens it. Points-ish; comfortably crisp for the full-width album-detail cover too.
    static let coverMaxPixel: CGFloat = 1200

    // NSCache is internally thread-safe.
    nonisolated(unsafe) private static let cache: NSCache<NSString, PlatformImage> = {
        let c = NSCache<NSString, PlatformImage>()
        c.countLimit = 600
        return c
    }()

    private static func cached(_ key: NSString) -> PlatformImage? { cache.object(forKey: key) }
    private static func put(_ img: PlatformImage, _ key: NSString) { cache.setObject(img, forKey: key) }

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
    static func remote(_ url: URL, maxPixel: CGFloat = coverMaxPixel) async -> PlatformImage? {
        let key = "\(url.absoluteString):\(Int(maxPixel))" as NSString
        if let hit = cached(key) { return hit }
        guard let (data, _) = try? await URLSession.shared.data(from: url) else { return nil }
        let img = await Task.detached(priority: .userInitiated) { downsample(data, maxPixel: maxPixel) }.value
        if let img { put(img, key) }
        return img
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
        kCGImageSourceThumbnailMaxPixelSize: Int(maxPixel * 3) // ~3x for retina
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

    var body: some View {
        Group {
            if let image {
                Image(platformImage: image).resizable().scaledToFill()
            } else {
                placeholder()
            }
        }
        .task(id: url) { await load() }
    }

    private func load() async {
        guard let url else { image = nil; return }
        image = await ArtworkCache.remote(url, maxPixel: maxPixel)
    }
}
