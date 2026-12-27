#if os(iOS)
import CabinCore
import Foundation
import Network
import os

/// "On your Mac" on CabinCore's transfer: `TransferTrust` for keys (same Apple Account through
/// iCloud Keychain, else a code pairing), `TransferClient` for the connection, `TransferPairing`
/// for the code.
final class LiveMacLibraryService: MacLibraryService, @unchecked Sendable {
    let trust: TransferTrust
    private let lock = NSLock()
    /// The connection the page browses on (manifest, covers), per Mac. `TransferClient` runs one
    /// request at a time, so covers asked for by many cells at once queue on `gate`.
    private var browseClient: (mac: UUID, client: TransferClient)?
    private let gate = RequestGate()
    /// The last manifest per Mac: matching and downloads need the full entries.
    private var manifests: [UUID: LibraryManifest] = [:]

    init(trust: TransferTrust = TransferTrust()) {
        self.trust = trust
    }

    /// This phone as the Mac sees it: its random transfer id. (iOS only reports "iPhone" as the
    /// device name to apps without an entitlement, so that's the name.)
    var me: TransferDevice { TransferDevice(id: trust.pairing.localDeviceID(), name: "iPhone") }

    func accountAlreadyShares() -> Bool {
        trust.account.secret(create: false) != nil || !trust.pairing.trustedDevices().isEmpty
    }

    // MARK: Trust

    func connect(to mac: NearbyMac) async throws -> MacConnection {
        let keys = trust.clientKeys(server: mac.id)
        TransferLog.info("connect \(mac.name) [\(mac.id)] keys: \(keys.map(\.identity))")
        guard !keys.isEmpty else { return .needsCode }
        do {
            let client = try await TransferClient.connect(to: mac.endpoint, keys: keys, me: me)
            let old = lock.withLock { () -> TransferClient? in
                defer { browseClient = (mac.id, client) }
                return browseClient?.client
            }
            old?.close()
            TransferLog.info("connected to \(client.server.name)")
            return .trusted
        } catch {
            TransferLog.error("connect failed: \(String(reflecting: error))")
            if Self.isTrustFailure(error) { return .needsCode }
            throw MacTransferError.unreachable
        }
    }

    func pair(with mac: NearbyMac, code: String) async throws {
        let endpoint = try await Self.pairingEndpoint(of: mac.id)
        do {
            let device = try await TransferPairing.pair(endpoint: endpoint, code: code, server: mac.id, me: me, store: trust.pairing)
            TransferLog.info("paired with \(device.name) [\(device.id)]")
        } catch {
            TransferLog.error("pair failed: \(String(reflecting: error))")
            // The code is the TLS key: a wrong one fails the handshake.
            if Self.isTrustFailure(error) { throw MacTransferError.wrongCode }
            throw MacTransferError.unreachable
        }
    }

    // MARK: Browse

    private func client(for mac: NearbyMac) throws -> TransferClient {
        guard let c = lock.withLock({ browseClient?.mac == mac.id ? browseClient?.client : nil }) else {
            throw MacTransferError.unreachable
        }
        return c
    }

    func manifest(of mac: UUID) -> LibraryManifest? { lock.withLock { manifests[mac] } }

    func library(of mac: NearbyMac) async throws -> MacLibrary {
        let client = try client(for: mac)
        let manifest: LibraryManifest
        do {
            manifest = try await gate.run { try await client.manifest() }
        } catch {
            if Self.isOversizedFrame(error) {
                TransferLog.error("manifest dropped: a frame over the \(TransferFrameHeader.maxControlLength >> 20) MB control cap (EBADMSG)")
            } else {
                TransferLog.error("manifest failed: \(String(reflecting: error))")
            }
            // A failed frame kills the connection: drop it so the retry connects afresh.
            lock.withLock { if browseClient?.client === client { browseClient = nil } }
            client.close()
            if Self.isTrustFailure(error) { throw MacTransferError.notTrusted }
            if Self.isOversizedFrame(error) { throw MacTransferError.listingTooLarge }
            throw MacTransferError.failed(error.localizedDescription)
        }
        TransferLog.info("manifest: \(manifest.albums.count) albums, \(manifest.playlists.count) playlists")
        lock.withLock { manifests[mac.id] = manifest }
        return Self.library(from: manifest)
    }

    func cover(of album: UUID, from mac: NearbyMac) async throws -> Data {
        let client = try client(for: mac)
        return try await gate.run { try await client.cover(album: album) }
    }

    func matches(on mac: NearbyMac, local: [LocalAlbumInfo]) -> [UUID: MacAlbumMatch] {
        let entries = manifest(of: mac.id)?.albums ?? []
        let matcher = AlbumMatcher(local: local.map {
            LocalAlbumRef(id: $0.id, dedupeKey: $0.dedupeKey, hasFiles: $0.hasFiles, receivedContentHash: $0.receivedContentHash)
        })
        var out: [UUID: MacAlbumMatch] = [:]
        for entry in entries {
            let state: MacAlbumState = switch matcher.state(of: entry) {
            case .get: .get
            case .onDevice: .onPhone
            case .streamingOnly: .streamingOnly
            case .newer: .newer
            case .unavailable: .unavailable
            }
            out[entry.id] = MacAlbumMatch(state: state, localID: matcher.match(entry)?.id)
        }
        return out
    }

    // MARK: Download

    func download(_ album: UUID, from mac: NearbyMac, into folder: URL,
                  progress: @escaping @Sendable (Int64, Int64) -> Void) async throws -> MacDownload {
        let manifest = manifest(of: mac.id)
        guard let entry = manifest?.album(album), entry.isTransferable else { throw MacTransferError.unreachable }
        return try await download(entry, options: AlbumFetch.options(of: manifest), from: mac, into: folder, progress: progress)
    }

    func download(_ entry: AlbumEntry, options: TransferOptions, from mac: NearbyMac, into folder: URL,
                  progress: @escaping @Sendable (Int64, Int64) -> Void) async throws -> MacDownload {
        guard entry.isTransferable else { throw MacTransferError.unreachable }
        let client = try await downloadClient(for: mac)
        defer { client.close() }

        // Closing the connection is what stops a transfer in flight (a receive doesn't watch
        // for task cancellation); the partial stays for the next attempt.
        return try await withTaskCancellationHandler {
            let urls: [URL]
            do {
                urls = try await AlbumFetch.files(of: entry, options: options, client: client, into: folder, progress: progress)
            } catch {
                TransferLog.error("download \(entry.title) failed: \(String(reflecting: error))")
                throw error
            }
            let cover = entry.cover == nil ? nil : try? await client.cover(album: entry.id)
            let album = try Self.album(from: entry, artwork: cover, files: urls)
            return MacDownload(album: album, folder: folder, contentHash: entry.contentHash)
        } onCancel: {
            client.close()
        }
    }

    /// A trusted connection of its own, for one album's files (or the push connection).
    private func downloadClient(for mac: NearbyMac) async throws -> TransferClient {
        let keys = trust.clientKeys(server: mac.id)
        guard !keys.isEmpty else { throw MacTransferError.unreachable }
        do {
            return try await TransferClient.connect(to: mac.endpoint, keys: keys, me: me)
        } catch {
            TransferLog.error("connect failed: \(String(reflecting: error))")
            throw Self.isTrustFailure(error) ? MacTransferError.notTrusted : MacTransferError.unreachable
        }
    }

    // MARK: Push

    func isTrusted(_ mac: NearbyMac) -> Bool { !trust.clientKeys(server: mac.id).isEmpty }

    func subscribe(to mac: NearbyMac) async throws -> any MacPushChannel {
        let client = try await downloadClient(for: mac)
        do {
            try await client.subscribe()
        } catch {
            client.close()
            TransferLog.error("subscribe to \(mac.name) failed: \(String(reflecting: error))")
            if case TransferClient.ClientError.pushUnsupported = error { throw MacTransferError.pushUnsupported }
            if Self.isTrustFailure(error) { throw MacTransferError.notTrusted }
            throw MacTransferError.unreachable
        }
        TransferLog.info("subscribed to pushes from \(client.server.name)")
        return client
    }

    /// The album rebuilt around the downloaded files, keeping the Mac's id. The two apps' album
    /// shapes can drift, so a strict decode falls back to the fields every version has.
    private static func album(from entry: AlbumEntry, artwork: Data?, files: [URL]) throws -> Album {
        var album: Album
        if let a = try? PortableAlbumCodec.decode(Album.self, metadata: entry.metadata, artwork: artwork,
                                                  files: files, singleFile: entry.singleFile) {
            album = a
        } else if var a = CloudSync.decodeAlbum(entry.metadata) {
            if let artwork { a.artworkData = artwork }
            PortableAlbumCodec.attach(files, singleFile: entry.singleFile, to: &a)
            album = a
        } else {
            throw MacTransferError.unreachable
        }
        album.id = entry.id
        return album
    }

    /// The page's view of a manifest. The year, Bandcamp cover and placeholder greys come from the
    /// album's own metadata (the Mac's album JSON).
    static func library(from m: LibraryManifest) -> MacLibrary {
        let albums = m.albums.map { e in
            let meta = CloudSync.decodeAlbum(e.metadata)
            return MacAlbum(id: e.id, title: e.title, artist: e.artist, year: meta?.year ?? "",
                            isBandcamp: e.source == .bandcamp, artworkURL: meta?.artworkURL,
                            hasInlineCover: e.cover != nil, fileCount: e.files.count, totalBytes: e.totalBytes,
                            g0: meta?.g0 ?? 0.3, g1: meta?.g1 ?? 0.1)
        }
        let playlists = m.playlists.map {
            MacPlaylist(id: $0.id, name: $0.name, isSet: $0.kind == .set, isSmart: $0.isSmart,
                        itemCount: $0.itemCount, albumIDs: $0.albumIDs)
        }
        return MacLibrary(albums: albums, playlists: playlists)
    }

    /// Whether the Mac turned the keys down rather than being out of reach. The Mac is on Bonjour
    /// right now, so a handshake that fails any way but a timeout is a refusal: a PSK the Mac
    /// doesn't know shows up as a TLS alert or as the Mac resetting the connection (POSIX
    /// ECONNRESET), depending on timing. Either way the answer is the pairing code, never a
    /// dead end.
    /// The framer fails the connection with EBADMSG when a frame header announces more than the
    /// cap (or garbage): in practice, a manifest over 32 MB.
    static func isOversizedFrame(_ error: Error) -> Bool {
        if let nw = error as? NWError, case .posix(.EBADMSG) = nw { return true }
        if let posix = error as? POSIXError, posix.code == .EBADMSG { return true }
        return (error as NSError).domain == NSPOSIXErrorDomain && (error as NSError).code == Int(EBADMSG)
    }

    static func isTrustFailure(_ error: Error) -> Bool {
        switch error {
        case let failure as TransferFailure:
            return failure.code == .notTrusted
        case TransferConnectionError.handshakeFailed(let why):
            return !why.lowercased().contains("timed out")
        case TransferConnectionError.insecureCipherSuite:
            return true
        default:
            return false
        }
    }

    /// The Mac's pairing listener (up only while it shows a code), found by its TXT id.
    private static func pairingEndpoint(of server: UUID, timeout: TimeInterval = 6) async throws -> NWEndpoint {
        let params = NWParameters()
        params.includePeerToPeer = true
        let browser = NWBrowser(for: .bonjourWithTXTRecord(type: TransferTLS.pairingServiceType, domain: nil), using: params)
        let queue = DispatchQueue(label: "cabin.transfer.pairing-browser")
        let gate = ResumeOnce()
        defer { browser.cancel() }
        return try await withCheckedThrowingContinuation { (cont: CheckedContinuation<NWEndpoint, Error>) in
            browser.browseResultsChangedHandler = { results, _ in
                if let hit = results.first(where: { TransferTXT.parse($0)?.id == server }) {
                    gate.run { cont.resume(returning: hit.endpoint) }
                }
            }
            browser.stateUpdateHandler = { state in
                if case .failed = state { gate.run { cont.resume(throwing: MacTransferError.unreachable) } }
            }
            browser.start(queue: queue)
            queue.asyncAfter(deadline: .now() + timeout) {
                gate.run { cont.resume(throwing: MacTransferError.pairingClosed) }
            }
        }
    }
}

/// What the transfer did, in the unified log (subsystem com.cabin.transfer) and on stderr (so
/// `devicectl device process launch --console` shows it during device tests).
enum TransferLog {
    private static let logger = Logger(subsystem: "com.cabin.transfer", category: "iphone")
    static func info(_ message: String) {
        logger.info("\(message, privacy: .public)")
        FileHandle.standardError.write(Data("[transfer] \(message)\n".utf8))
    }
    static func error(_ message: String) {
        logger.error("\(message, privacy: .public)")
        FileHandle.standardError.write(Data("[transfer] ERROR \(message)\n".utf8))
    }
}

/// One request at a time on a connection, in arrival order.
actor RequestGate {
    private var busy = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func run<T: Sendable>(_ body: @Sendable () async throws -> T) async throws -> T {
        while busy { await withCheckedContinuation { waiters.append($0) } }
        busy = true
        defer {
            busy = false
            if !waiters.isEmpty { waiters.removeFirst().resume() }
        }
        return try await body()
    }
}

/// Runs a block at most once, from any thread (continuation resumes).
final class ResumeOnce: @unchecked Sendable {
    private let lock = NSLock()
    private var done = false
    func run(_ body: () -> Void) {
        let first = lock.withLock { () -> Bool in defer { done = true }; return !done }
        if first { body() }
    }
}
#endif
