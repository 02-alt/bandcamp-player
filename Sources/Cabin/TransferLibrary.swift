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
    private let transcoder: TransferTranscoder
    /// Called as a file request starts, before any converting or hashing.
    private let preparing: @Sendable () -> Void
    private var files: [UUID: [URL]] = [:]
    private var covers: [UUID: Data] = [:]

    init(device: TransferDevice, hashes: FileHashCache, transcoder: TransferTranscoder = .shared,
         preparing: @escaping @Sendable () -> Void = {},
         snapshot: @escaping @MainActor @Sendable () -> Unchecked<([Album], [Playlist])>) {
        self.device = device
        self.hashes = hashes
        self.transcoder = transcoder
        self.preparing = preparing
        self.snapshot = snapshot
    }

    func manifest() async throws -> LibraryManifest {
        let (albums, playlists) = await refresh()
        var m = LibraryManifestBuilder(hashes: hashes, hashing: .ifCached)
            .manifest(device: device, albums: albums, playlists: playlists).manifest
        m.options = TransferHost.currentOptions
        return m
    }

    /// Originals as they are; conversions only from lossless sources (the rule in
    /// `FileEntry.encoding(for:)`), made and cached by the transcoder.
    func file(album: UUID, index: Int, encoding: TransferEncoding) async throws -> URL? {
        preparing()
        guard let url = await fileURL(album: album, index: index) else { return nil }
        guard encoding != .original else { return url }
        let format = AudioFormat(fileExtension: url.pathExtension)
        guard format.isLossless, encoding == .aac256 || format.isUncompressed else {
            throw TransferFailure(code: .unsupportedEncoding, message: "\(url.pathExtension.uppercased()) isn't converted.")
        }
        do {
            return try await transcoder.converted(url, to: encoding)
        } catch {
            throw TransferFailure(code: .internalError, message: "Couldn't convert \(url.lastPathComponent): \(error.localizedDescription)")
        }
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
        let (all, allPlaylists) = await snapshot().value
        let (albums, playlists) = Self.importedOnly(all, allPlaylists)
        var files: [UUID: [URL]] = [:], covers: [UUID: Data] = [:]
        for a in albums where LibraryManifestBuilder.isOffered(a) {
            files[a.id] = PortableAlbumCodec.audioURLs(of: a)
            if let d = a.artworkData { covers[a.id] = d }
        }
        self.files = files
        self.covers = covers
        return (albums.map(Self.slim), playlists)
    }

    /// Only what this Mac imported is offered: Bandcamp albums already reach the iPhone through
    /// Bandcamp. Playlists keep only the albums that remain, and go if none do (the iPhone
    /// applies the same filter).
    static func importedOnly(_ albums: [Album], _ playlists: [Playlist]) -> ([Album], [Playlist]) {
        let kept = albums.filter { $0.portableSource != .bandcamp }
        let ids = Set(kept.map(\.id))
        let lists = playlists.compactMap { p -> Playlist? in
            var p = p
            p.tracks.removeAll { !ids.contains($0.albumID) }
            p.albumRefs.removeAll { !ids.contains($0.id) }
            return p.referencedAlbumIDs.isEmpty ? nil : p
        }
        return (kept, lists)
    }

    /// Drops Mac-only bulk from what goes in the manifest, which must fit one 32 MB control
    /// frame: an album's edit `history` (revert snapshots). Playlist ref covers are stripped
    /// by CabinCore's `LibraryManifestBuilder`.
    static func slim(_ album: Album) -> Album {
        var a = album
        a.history = []
        return a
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
