import AppKit
import Foundation
import CabinCore

/// Hands the app's value models (not `Sendable`: they carry SwiftUI/AppKit-facing bits) to a
/// background actor. Safe because they're copied value types and never mutated after.
struct Unchecked<T>: @unchecked Sendable { let value: T }

/// The Mac library as CabinCore's `TransferLibrary`: a snapshot of `AppState.albums` and
/// `playlists`, built into a manifest off the main thread. Files are only ever looked up by
/// album id + index from that snapshot, never by a path the iPhone sends.
actor AppTransferLibrary: TransferLibrary {
    nonisolated let hashes: FileHashCache
    private let device: TransferDevice
    private let snapshot: @MainActor @Sendable () -> Unchecked<([Album], [Playlist])>
    private var files: [UUID: [URL]] = [:]
    private var covers: [UUID: Data] = [:]

    init(device: TransferDevice, hashes: FileHashCache,
         snapshot: @escaping @MainActor @Sendable () -> Unchecked<([Album], [Playlist])>) {
        self.device = device
        self.hashes = hashes
        self.snapshot = snapshot
    }

    func manifest() async throws -> LibraryManifest {
        let (albums, playlists) = await refresh()
        return LibraryManifestBuilder(hashes: hashes, hashing: .ifCached)
            .manifest(device: device, albums: albums, playlists: playlists).manifest
    }

    func fileURL(album: UUID, index: Int) async -> URL? {
        if files[album] == nil { _ = await refresh() }
        guard let urls = files[album], urls.indices.contains(index) else { return nil }
        return urls[index]
    }

    func cover(album: UUID) async -> Data? {
        if files[album] == nil { _ = await refresh() }
        return covers[album]
    }

    @discardableResult
    private func refresh() async -> ([Album], [Playlist]) {
        let (albums, playlists) = await snapshot().value
        var files: [UUID: [URL]] = [:], covers: [UUID: Data] = [:]
        for a in albums where LibraryManifestBuilder.isOffered(a) {
            files[a.id] = PortableAlbumCodec.audioURLs(of: a)
            if let d = a.artworkData { covers[a.id] = d }
        }
        self.files = files
        self.covers = covers
        return (albums.map(Self.slim), playlists.map(Self.slim))
    }

    /// Drops Mac-only bulk from what goes in the manifest, which must fit one 32 MB control
    /// frame: an album's edit `history` (revert snapshots), and the cover snapshot every
    /// playlist track/album ref carries. The iPhone gets covers from the album entries.
    static func slim(_ album: Album) -> Album {
        var a = album
        a.history = []
        return a
    }

    static func slim(_ playlist: Playlist) -> Playlist {
        var p = playlist
        for i in p.tracks.indices { p.tracks[i].artworkData = nil }
        for i in p.albumRefs.indices { p.albumRefs[i].artworkData = nil }
        return p
    }

    /// Every audio file in the library, for warming the hash cache.
    func allFiles() async -> [URL] {
        await refresh()
        return files.values.flatMap { $0 }
    }
}

/// Keeps the Mac awake while files are going out: one `.idleSystemSleepDisabled` activity
/// spans all transfers in flight. (A closed laptop lid still sleeps.)
@MainActor
final class TransferSleepAssertion {
    private var count = 0
    private var activity: NSObjectProtocol?

    var isHeld: Bool { activity != nil }

    func begin() {
        count += 1
        guard activity == nil else { return }
        activity = ProcessInfo.processInfo.beginActivity(
            options: [.idleSystemSleepDisabled, .suddenTerminationDisabled, .automaticTerminationDisabled],
            reason: "Sending music to iPhone")
    }

    func end() {
        count = max(0, count - 1)
        guard count == 0, let a = activity else { return }
        ProcessInfo.processInfo.endActivity(a)
        activity = nil
    }

    func reset() {
        count = 0
        if let a = activity { ProcessInfo.processInfo.endActivity(a) }
        activity = nil
    }
}

/// Where the transfer's hash cache lives between launches.
enum TransferPaths {
    static var hashCache: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        let dir = base.appendingPathComponent("Vinyl", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("transfer-hashes.json")
    }
}
