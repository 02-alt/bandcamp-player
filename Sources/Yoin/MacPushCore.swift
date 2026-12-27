#if os(iOS) || CABIN_PUSH_LOOPBACK
import CabinCore
import Foundation

// The transfer half of receiving from the Mac, in CabinCore terms only (no app types), so it runs
// in the loopback tests too (`.context/tmp/push-loopback`). Pulls ("On your Mac") and pushes
// ("Send to iPhone" on the Mac) fetch albums the same way: `AlbumFetch`.

/// Fetch one album's files on a download connection, in the format the Mac's options ask for.
enum AlbumFetch {
    /// What to ask for when the Mac didn't say: senders before CabinCore 0.2.0 have no options
    /// and serve originals only.
    static let originalsOnly = TransferOptions(saveSpace: false, convertUncompressedToALAC: false)

    /// The options a manifest asks for.
    static func options(of manifest: LibraryManifest?) -> TransferOptions { manifest?.options ?? originalsOnly }

    /// Bytes expected on the wire (conversions are estimates; the exact size comes with each file).
    static func expectedBytes(of entry: AlbumEntry, options: TransferOptions) -> Int64 {
        entry.files.reduce(0) { $0 + $1.estimatedSize(for: $1.encoding(for: options)) }
    }

    /// Download every file of `entry` into `folder` and return them in play order. Each file lands
    /// under its delivered name (`.m4a` for a converted one) only once its SHA-256 checks out, so
    /// calling this again resumes: finished originals are kept, partials continue. Cancelling the
    /// task closes nothing — the caller owns `client` and closes it to stop a file in flight.
    static func files(of entry: AlbumEntry, options: TransferOptions, client: TransferClient, into folder: URL,
                      progress: @escaping @Sendable (_ received: Int64, _ total: Int64) -> Void) async throws -> [URL] {
        let fm = FileManager.default
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        var total = expectedBytes(of: entry, options: options)
        var done: Int64 = 0
        var urls: [URL] = []
        for file in entry.files {
            try Task.checkCancellation()
            let encoding = file.encoding(for: options)
            let dest = folder.appendingPathComponent(safeName(file.deliveredName(for: encoding), index: file.index))
            let estimate = file.estimatedSize(for: encoding)
            if encoding == .original, size(of: dest) == file.size {
                // Finished by an earlier attempt.
            } else {
                // A converted copy's size isn't known up front, so an earlier one can't be told
                // from a stale one (the other "Save space" setting): fetch it again.
                if encoding != .original { try? fm.removeItem(at: dest) }
                let base = done
                let running = total
                try await client.download(album: entry.id, fileIndex: file.index, encoding: encoding, to: dest) { received, size in
                    progress(base + received, max(running - estimate + size, base + received))
                }
            }
            let actual = size(of: dest) ?? estimate
            total += actual - estimate   // the real size replaces the estimate
            done += actual
            progress(done, max(total, done))
            urls.append(dest)
        }
        return urls
    }

    static func size(of url: URL) -> Int64? {
        ((try? FileManager.default.attributesOfItem(atPath: url.path))?[.size] as? NSNumber)?.int64Value
    }

    /// The Mac's file name, as a plain name inside the folder (never a path).
    static func safeName(_ name: String, index: Int) -> String {
        let plain = (name as NSString).lastPathComponent
        return plain.isEmpty || plain.hasPrefix(".") ? String(format: "%02d.audio", index + 1) : plain
    }
}

/// What to do with each album of a push offer, decided once against the phone's library.
struct PushPlan: Sendable {
    enum Action: Sendable, Equatable {
        /// Already here with files: report `.alreadyOnDevice`, fetch nothing.
        case skip(localID: UUID)
        /// Fetch it. `target` is the phone's album it lands on (a streaming-only Bandcamp album,
        /// an older copy); `replacing` swaps an older copy's files.
        case fetch(target: UUID?, replacing: Bool)
        /// The Mac offered an album without files (shouldn't happen: offers follow the pull rules).
        case unavailable
    }
    struct Item: Sendable {
        var entry: AlbumEntry
        var action: Action
    }
    var items: [Item]

    init(_ offer: PushOffer, local: [LocalAlbumRef]) {
        let matcher = AlbumMatcher(local: local)
        items = offer.albums.map { entry in
            let local = matcher.match(entry)
            let action: Action = switch matcher.state(of: entry) {
            case .get: .fetch(target: nil, replacing: false)
            case .streamingOnly: .fetch(target: local?.id, replacing: false)
            case .newer: .fetch(target: local?.id, replacing: true)
            case .onDevice: local.map { .skip(localID: $0.id) } ?? .fetch(target: nil, replacing: false)
            case .unavailable: .unavailable
            }
            return Item(entry: entry, action: action)
        }
    }

    /// Bytes the albums to fetch will take on the phone.
    func bytesNeeded(options: TransferOptions) -> Int64 {
        items.reduce(0) { sum, item in
            guard case .fetch = item.action else { return sum }
            return sum + AlbumFetch.expectedBytes(of: item.entry, options: options)
        }
    }

    /// Whether `needed` fits in `available`, keeping some room for the system and the library.
    static func fits(_ needed: Int64, available: Int64?) -> Bool {
        guard let available else { return true }   // unknown: let the download find out
        let margin: Int64 = 500_000_000
        return needed + margin <= available
    }

    static let noSpaceMessage = "Not enough space on iPhone"
    static let busyMessage = "iPhone is already receiving from a Mac"
}

/// Turns per-chunk progress into a `.receiving` report about once a second per album.
final class PushReportThrottle: @unchecked Sendable {
    private let lock = NSLock()
    private var last = Date.distantPast
    private let interval: TimeInterval
    init(interval: TimeInterval = 1) { self.interval = interval }

    func shouldReport(now: Date = Date()) -> Bool {
        lock.withLock {
            guard now.timeIntervalSince(last) >= interval else { return false }
            last = now
            return true
        }
    }
}
#endif
