#if os(iOS)
import CabinCore
import Foundation
import Network

// The seam between "On your Mac" (UI, queue, library merge, all in Sources/Yoin) and CabinCore's
// Wi-Fi transfer (TLS-PSK wire, pairing, manifest, resumable files). The views and the queue only
// see this protocol: `LiveMacLibraryService` (MacLibraryLive.swift) runs it on CabinCore's
// `TransferClient`, and `CABIN_ONMAC=mock` runs everything on mock data in the simulator.

/// What the transfer core does for the app.
protocol MacLibraryService: AnyObject, Sendable {
    /// Whether this Apple Account already shares a library with a Mac: Cabin on the Mac creates
    /// the iCloud Keychain secret when sharing is turned on, and code pairings live on the phone.
    /// Gates browsing (and so the Local Network prompt) until the person asks for it.
    func accountAlreadyShares() -> Bool

    /// Open a trusted connection: the same-account key first, then a code pairing. `.needsCode`
    /// when neither works (the Mac then shows a 6-digit code).
    func connect(to mac: NearbyMac) async throws -> MacConnection

    /// Pair with the code the Mac shows, over its pairing listener (`TransferTLS.pairingServiceType`),
    /// and keep the device key. Throws `MacTransferError.wrongCode` for a wrong code.
    func pair(with mac: NearbyMac, code: String) async throws

    /// The Mac's library (its manifest), on the trusted connection.
    func library(of mac: NearbyMac) async throws -> MacLibrary

    /// An album's inline cover. Bandcamp albums have none: their `artworkURL` loads like any other.
    func cover(of album: UUID, from mac: NearbyMac) async throws -> Data

    /// Where each album of the Mac's last `library(of:)` stands on this phone, and the phone's own
    /// album for the ones it has (CabinCore's `AlbumMatcher`: Bandcamp key, UUID, earlier
    /// transfer, title+artist).
    func matches(on mac: NearbyMac, local: [LocalAlbumInfo]) -> [UUID: MacAlbumMatch]

    /// Download an album's files (and cover) into `folder`, on a connection of its own. Each file
    /// goes to `<name>.partial` and only moves into place once its SHA-256 matches, so calling it
    /// again after a pause, a dropped connection or a relaunch resumes where it stopped.
    /// Cancelling the task stops it and keeps the partials.
    func download(_ album: UUID, from mac: NearbyMac, into folder: URL,
                  progress: @escaping @Sendable (_ received: Int64, _ total: Int64) -> Void) async throws -> MacDownload

    // MARK: Push ("Send to iPhone" on the Mac)

    /// Whether this phone holds a key for the Mac (same Apple Account, or paired by code), so it
    /// can open a push connection without asking for a code.
    func isTrusted(_ mac: NearbyMac) -> Bool

    /// Open the push connection: connect, then `subscribe()`. Throws
    /// `MacTransferError.pushUnsupported` for a Mac whose Cabin can't push.
    func subscribe(to mac: NearbyMac) async throws -> any MacPushChannel

    /// Download an album the Mac pushed (its entry is self-contained), in the format `options`
    /// asks for, on a connection of its own. Same resume rules as `download(_:from:into:progress:)`.
    func download(_ entry: AlbumEntry, options: TransferOptions, from mac: NearbyMac, into folder: URL,
                  progress: @escaping @Sendable (_ received: Int64, _ total: Int64) -> Void) async throws -> MacDownload
}

/// The push connection to a Mac: offers and cancels come in on it, replies and progress go out.
/// It carries nothing else (downloads use connections of their own).
protocol MacPushChannel: AnyObject, Sendable {
    /// The next offer or cancel. Throws when the connection ends.
    func nextPush() async throws -> PushEvent
    func reply(_ reply: PushReply) async throws
    func report(_ progress: PushProgress) async throws
    func cancelPush(_ offerID: UUID) async throws
    func close()
}

extension TransferClient: MacPushChannel {}

/// An album downloaded into its staging folder, ready to merge into the library.
struct MacDownload: Sendable {
    /// The album, its files pointing into the staging folder.
    var album: Album
    var folder: URL
    /// The Mac's content hash, kept so a later change on the Mac shows as Newer on Mac.
    var contentHash: String
}

/// One of the Mac's albums, as the page shows it.
struct MacAlbum: Identifiable, Hashable, Sendable {
    let id: UUID
    var title: String
    var artist: String
    var year: String
    var isBandcamp: Bool
    /// A Bandcamp cover (loaded through the image cache like everywhere else).
    var artworkURL: URL?
    /// The cover travels inline (`cover(of:from:)`).
    var hasInlineCover: Bool
    var fileCount: Int
    /// Bytes of the original files.
    var totalBytes: Int64
    /// The placeholder cover's two greys.
    var g0: Double
    var g1: Double

    /// The album as the shared cover views draw it.
    func preview(cover: Data?) -> Album {
        var a = Album(id: id, title: title, artist: artist, year: year, format: "", lossless: false, g0: g0, g1: g1)
        a.artworkURL = artworkURL
        a.artworkData = cover
        a.source = isBandcamp ? .bandcamp : .local
        return a
    }
}

struct MacPlaylist: Identifiable, Hashable, Sendable {
    let id: UUID
    var name: String
    var isSet: Bool
    /// Recomputed on each device from its own history: listed, never sent.
    var isSmart: Bool
    var itemCount: Int
    /// The albums it points at, first-seen order.
    var albumIDs: [UUID]
}

struct MacLibrary: Sendable, Equatable {
    var albums: [MacAlbum]
    var playlists: [MacPlaylist]

    func album(_ id: UUID) -> MacAlbum? { albums.first { $0.id == id } }
}

/// What matching needs to know about one of the phone's own albums.
struct LocalAlbumInfo: Sendable, Hashable {
    var id: UUID
    var dedupeKey: String
    /// It has audio files (an import, or a downloaded Bandcamp album).
    var hasFiles: Bool
    /// The content hash of the copy that came from the Mac, if it did.
    var receivedContentHash: String?
}

/// The four states (plus "the Mac has no files either").
enum MacAlbumState: Sendable, Equatable {
    /// Not on the phone: Get.
    case get
    /// Already here with files: ✓.
    case onPhone
    /// Here as a Bandcamp stream only: Download attaches the Mac's files.
    case streamingOnly
    /// Here, but the Mac's files changed since: Newer on Mac.
    case newer
    /// Not here, and the Mac hasn't downloaded it either.
    case unavailable

    /// Whether downloading it does something.
    var isDownloadable: Bool { self == .get || self == .streamingOnly || self == .newer }
}

struct MacAlbumMatch: Sendable, Equatable {
    var state: MacAlbumState
    /// The phone's own copy, when it has one.
    var localID: UUID?
}

enum MacConnection: Equatable, Sendable {
    case trusted
    case needsCode
}

enum MacTransferError: LocalizedError, Equatable {
    case wrongCode
    /// The Mac isn't showing a code (Settings › iPhone › Pair iPhone).
    case pairingClosed
    case unreachable
    /// The Mac turned this phone down mid-session (it was removed on the Mac): pair again.
    case notTrusted
    /// The Mac's library listing came in over the 32 MB frame cap (an older Cabin on the Mac).
    case listingTooLarge
    /// The Mac answered, but not with what was asked (the detail is for the logs and the page).
    case failed(String)
    /// The Mac's Cabin is older than "Send to iPhone".
    case pushUnsupported

    var errorDescription: String? {
        switch self {
        case .wrongCode: "That code didn’t work. Check the code on your Mac and try again."
        case .pairingClosed: "Your Mac isn’t showing a code. On your Mac, open Settings › iPhone and choose Pair iPhone."
        case .unreachable: "Can’t reach your Mac. Make sure Cabin is open on it and both are on the same Wi-Fi."
        case .notTrusted: "Your Mac doesn’t trust this iPhone anymore. Pair again with the code on your Mac."
        case .listingTooLarge: "Your Mac’s library listing is too large for this iPhone to read. Update Cabin on your Mac, then try again."
        case .failed(let detail): "Your Mac couldn’t send its library. (\(detail))"
        case .pushUnsupported: "Update Cabin on your Mac to send albums from it."
        }
    }
}

enum MacLibraryServices {
    /// The service the app uses: mock data under `CABIN_ONMAC=mock`, else CabinCore's transfer.
    static let current: any MacLibraryService = {
        if ProcessInfo.processInfo.environment["CABIN_ONMAC"] == "mock" { return MockMacLibraryService() }
        return LiveMacLibraryService()
    }()

    static var isMock: Bool { current is MockMacLibraryService }
}

/// Mock data for the simulator and screenshots (`CABIN_ONMAC=mock`).
final class MockMacLibraryService: MacLibraryService, @unchecked Sendable {
    static let macID = UUID(uuidString: "0D15EA5E-CAB1-4000-8000-00000000A11E")!
    static let mac = NearbyMac(id: macID, name: "MacBook Pro", endpoint: .hostPort(host: "127.0.0.1", port: 1))

    /// `CABIN_ONMAC_PAIR=1`: start untrusted, so the code sheet shows (the code is 123456).
    private let lock = NSLock()
    private var paired = ProcessInfo.processInfo.environment["CABIN_ONMAC_PAIR"] == nil

    func accountAlreadyShares() -> Bool { true }

    func connect(to mac: NearbyMac) async throws -> MacConnection {
        try await Task.sleep(for: .milliseconds(500))
        return lock.withLock { paired } ? .trusted : .needsCode
    }

    func pair(with mac: NearbyMac, code: String) async throws {
        try await Task.sleep(for: .milliseconds(700))
        guard code == "123456" else { throw MacTransferError.wrongCode }
        lock.withLock { paired = true }
    }

    // The Mac's mock library: the seeded phone library (`YOIN_SEED`: same albums, same ids, so
    // they match as ✓) plus albums the phone doesn't have, a streaming-only Bandcamp album, one
    // that's newer on the Mac and one the Mac hasn't downloaded.
    static let extras: [Album] = [
        .init(title: "Low Tide Hymns", artist: "Marrow & Pine", year: "2024", format: "FLAC", lossless: true, g0: 0.62, g1: 0.20),
        .init(title: "Field Recordings Vol. 2", artist: "Oda Lune", year: "2023", format: "WAV", lossless: true, g0: 0.18, g1: 0.40),
        .init(title: "Glasshouse", artist: "The Quiet Hours", year: "2025", format: "FLAC", lossless: true, g0: 0.85, g1: 0.35),
        .init(title: "Northbound", artist: "Saltwater Choir", year: "2022", format: "ALAC", lossless: true, g0: 0.30, g1: 0.62),
        .init(title: "Paper Lanterns", artist: "Hana Ito", year: "2021", format: "FLAC", lossless: true, g0: 0.55, g1: 0.10),
        .init(title: "Slow Static", artist: "Vela", year: "2024", format: "MP3 320", lossless: false, g0: 0.12, g1: 0.22),
    ]
    private static let streamingOnlyTitle = "Northbound"
    private static let newerTitle = "In Rainbows"
    private static let notDownloadedTitle = "Slow Static"

    func library(of mac: NearbyMac) async throws -> MacLibrary {
        try await Task.sleep(for: .milliseconds(600))
        let all = Album.sample + Self.extras
        let albums = all.enumerated().map { i, a in
            let files = a.title == Self.notDownloadedTitle ? 0 : 8 + (i * 5) % 9
            return MacAlbum(id: a.id, title: a.title, artist: a.artist, year: a.year,
                            isBandcamp: a.title == Self.streamingOnlyTitle || a.title == Self.notDownloadedTitle,
                            artworkURL: nil, hasInlineCover: false, fileCount: files,
                            totalBytes: Int64(files) * Int64(28_000_000 + (i * 7_300_000) % 30_000_000),
                            g0: a.g0, g1: a.g1)
        }
        let pick = { (n: Int) in all.prefix(n).map(\.id) }
        let playlists = [
            MacPlaylist(id: UUID(), name: "Sunday Morning", isSet: false, isSmart: false, itemCount: 24, albumIDs: pick(6) + Self.extras.prefix(3).map(\.id)),
            MacPlaylist(id: UUID(), name: "Road Trip", isSet: false, isSmart: false, itemCount: 41, albumIDs: Self.extras.map(\.id)),
            MacPlaylist(id: UUID(), name: "Late Night Box", isSet: true, isSmart: false, itemCount: 5, albumIDs: pick(5)),
        ]
        let library = MacLibrary(albums: albums, playlists: playlists)
        lock.withLock { lastLibrary = library }
        return library
    }
    private var lastLibrary: MacLibrary?

    func cover(of album: UUID, from mac: NearbyMac) async throws -> Data { throw MacTransferError.unreachable }

    func matches(on mac: NearbyMac, local: [LocalAlbumInfo]) -> [UUID: MacAlbumMatch] {
        guard let library = lock.withLock({ lastLibrary }) else { return [:] }
        let byID = Dictionary(local.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        var out: [UUID: MacAlbumMatch] = [:]
        for album in library.albums {
            let mine = byID[album.id]
            let state: MacAlbumState
            if album.title == Self.streamingOnlyTitle { state = .streamingOnly }
            else if album.fileCount == 0 { state = .unavailable }
            else if let mine {   // the seeded albums have no files: ✓ all the same
                state = album.title == Self.newerTitle && mine.receivedContentHash == nil ? .newer : .onPhone
            } else { state = .get }
            out[album.id] = MacAlbumMatch(state: state, localID: mine?.id)
        }
        return out
    }

    /// A few seconds of progress, then real (silent) files, so the merge runs for real.
    func download(_ album: UUID, from mac: NearbyMac, into folder: URL,
                  progress: @escaping @Sendable (Int64, Int64) -> Void) async throws -> MacDownload {
        guard let entry = lock.withLock({ lastLibrary?.album(album) }) else { throw MacTransferError.unreachable }
        let total = entry.totalBytes
        let steps = 40
        for i in 1...steps {
            try await Task.sleep(for: .milliseconds(Int(ProcessInfo.processInfo.environment["CABIN_ONMAC_STEP_MS"] ?? "100") ?? 100))
            progress(total * Int64(i) / Int64(steps), total)
        }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let files = (1...min(3, max(1, entry.fileCount))).map { folder.appendingPathComponent(String(format: "%02d Track.wav", $0)) }
        for f in files { try Self.silentWAV.write(to: f) }
        var a = entry.preview(cover: nil)
        a.localTracks = files
        return MacDownload(album: a, folder: folder, contentHash: "mock-\(album)")
    }

    // MARK: Push (`CABIN_ONMAC_PUSH=<seconds>`: the Mac offers `CABIN_ONMAC_PUSH_N` albums then)

    func isTrusted(_ mac: NearbyMac) -> Bool { lock.withLock { paired } }

    func subscribe(to mac: NearbyMac) async throws -> any MacPushChannel {
        let env = ProcessInfo.processInfo.environment
        guard let delay = env["CABIN_ONMAC_PUSH"].flatMap(Double.init) else { throw MacTransferError.pushUnsupported }
        try await Task.sleep(for: .milliseconds(300))
        let count = env["CABIN_ONMAC_PUSH_N"].flatMap(Int.init) ?? 3
        let entries = Self.extras.prefix(max(1, min(count, Self.extras.count - 1))).enumerated().map { i, a in
            Self.entry(for: a, files: 6 + i * 2)
        }
        return MockPushChannel(offer: PushOffer(from: TransferDevice(id: Self.macID, name: Self.mac.name), albums: entries),
                               delay: delay)
    }

    func download(_ entry: AlbumEntry, options: TransferOptions, from mac: NearbyMac, into folder: URL,
                  progress: @escaping @Sendable (Int64, Int64) -> Void) async throws -> MacDownload {
        let total = AlbumFetch.expectedBytes(of: entry, options: options)
        let steps = 40
        for i in 1...steps {
            try await Task.sleep(for: .milliseconds(Int(ProcessInfo.processInfo.environment["CABIN_ONMAC_STEP_MS"] ?? "100") ?? 100))
            progress(total * Int64(i) / Int64(steps), total)
        }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let files = (1...min(3, max(1, entry.files.count))).map { folder.appendingPathComponent(String(format: "%02d Track.wav", $0)) }
        for f in files { try Self.silentWAV.write(to: f) }
        guard var a = CloudSync.decodeAlbum(entry.metadata) else { throw MacTransferError.unreachable }
        a.id = entry.id
        a.source = .local
        a.localTracks = files
        return MacDownload(album: a, folder: folder, contentHash: entry.contentHash)
    }

    private static func entry(for album: Album, files: Int) -> AlbumEntry {
        let list = (0..<files).map { i in
            FileEntry(index: i, name: String(format: "%02d Track.flac", i + 1), size: 31_000_000 + Int64(i) * 1_700_000,
                      sha256: "", format: .flac)
        }
        return AlbumEntry(id: album.id, source: .imported, title: album.title, artist: album.artist,
                          dedupeKey: album.dedupeKey, metadata: (try? JSONEncoder().encode(album)) ?? Data(),
                          cover: nil, files: list, singleFile: false, contentHash: "mock-push-\(album.id)")
    }

    /// One second of 8 kHz mono silence.
    private static let silentWAV: Data = {
        let rate: UInt32 = 8000, samples = 8000
        var d = Data("RIFF".utf8)
        func le<T: FixedWidthInteger>(_ v: T) { withUnsafeBytes(of: v.littleEndian) { d.append(contentsOf: $0) } }
        le(UInt32(36 + samples * 2)); d.append(contentsOf: Array("WAVEfmt ".utf8))
        le(UInt32(16)); le(UInt16(1)); le(UInt16(1)); le(rate); le(rate * 2); le(UInt16(2)); le(UInt16(16))
        d.append(contentsOf: Array("data".utf8)); le(UInt32(samples * 2))
        d.append(Data(count: samples * 2))
        return d
    }()
}
/// A Mac that offers one batch after a delay, then stays quiet until closed.
final class MockPushChannel: MacPushChannel, @unchecked Sendable {
    private let offer: PushOffer
    private let delay: Double
    private let lock = NSLock()
    private var sent = false
    private var closed = false

    init(offer: PushOffer, delay: Double) { self.offer = offer; self.delay = delay }

    func nextPush() async throws -> PushEvent {
        let first = lock.withLock { () -> Bool in defer { sent = true }; return !sent }
        if first {
            try await Task.sleep(for: .seconds(delay))
            return .offer(offer)
        }
        while !lock.withLock({ closed }) { try await Task.sleep(for: .seconds(1)) }
        throw MacTransferError.unreachable
    }
    func reply(_ reply: PushReply) async throws { TransferLog.info("mock reply \(reply)") }
    func report(_ progress: PushProgress) async throws {
        TransferLog.info("mock report \(progress.state.rawValue) \(progress.received)/\(progress.total)")
    }
    func cancelPush(_ offerID: UUID) async throws { TransferLog.info("mock cancelPush \(offerID)") }
    func close() { lock.withLock { closed = true } }
}
#endif
