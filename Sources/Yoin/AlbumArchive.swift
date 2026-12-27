#if os(iOS)
import Foundation
import UniformTypeIdentifiers
#if canImport(ZIPFoundation)
import ZIPFoundation
#endif

extension UTType {
    /// One Cabin album in a single flat file (`.cabinalbum`), declared and owned by the app so an
    /// AirDropped album opens in Cabin rather than landing in Files.
    static let cabinAlbum = UTType(exportedAs: "com.cabin.album")
}

/// A `.cabinalbum` file: an uncompressed zip (FLAC doesn't shrink further) holding
///
///     manifest.json   { "version": 1, "album": <portable Album>, "files": [...], "cover": "cover.jpg" }
///     cover.jpg       optional
///     <audio files>   in play order, as listed in "files"
///
/// The album is the same portable shape the CloudKit sync sends: file URLs stripped, UUID kept.
/// The type doesn't conform to `public.zip-archive`, so Files can't claim it.
enum AlbumArchive {
    static let manifestName = "manifest.json"
    static let currentVersion = 1

    struct Manifest: Decodable {
        var version: Int
        var files: [String]
        var cover: String?
    }

    enum ArchiveError: Error { case unreadable, badManifest, noAudio }

    /// Unpack an archive into a new album folder under `library`. Returns the album, its files
    /// pointing at their new home. Runs off the main actor (large audio files).
    nonisolated static func unpack(_ archive: URL, into library: URL) throws -> Album {
        let fm = FileManager.default
        let staging = fm.temporaryDirectory.appendingPathComponent("AlbumArchive-\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: staging) }
        try fm.createDirectory(at: staging, withIntermediateDirectories: true)
        #if canImport(ZIPFoundation)
        do { try fm.unzipItem(at: archive, to: staging) } catch { throw ArchiveError.unreadable }
        #else
        throw ArchiveError.unreadable
        #endif

        guard let data = try? Data(contentsOf: staging.appendingPathComponent(manifestName)),
              let manifest = try? JSONDecoder().decode(Manifest.self, from: data),
              manifest.version <= currentVersion,
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let albumJSON = object["album"],
              let albumBlob = try? JSONSerialization.data(withJSONObject: albumJSON),
              var album = CloudSync.decodeAlbum(albumBlob)
        else { throw ArchiveError.badManifest }

        // Names come from the file: keep only plain names inside the staging folder, so a
        // crafted manifest can never reach outside it ("../../library.json").
        func member(_ name: String) -> URL? {
            let plain = (name as NSString).lastPathComponent
            guard !plain.isEmpty, !plain.hasPrefix("."), plain == name else { return nil }
            let url = staging.appendingPathComponent(plain)
            return fm.fileExists(atPath: url.path) ? url : nil
        }
        let audio = manifest.files.compactMap(member)
            .filter { AppState.audioExtensions.contains($0.pathExtension.lowercased()) }
        guard !audio.isEmpty else { throw ArchiveError.noAudio }

        if let cover = manifest.cover.flatMap(member), let d = try? Data(contentsOf: cover) {
            album.artworkData = d
        }

        let folderName = "\(album.artist) - \(album.title)".replacingOccurrences(of: "/", with: "-")
            .replacingOccurrences(of: ":", with: "-")
        let dest = AppState.uniqueDir(library, named: folderName)
        try fm.createDirectory(at: dest, withIntermediateDirectories: true)
        var moved: [URL] = []
        for src in audio {
            let d = dest.appendingPathComponent(src.lastPathComponent)
            try fm.moveItem(at: src, to: d)
            moved.append(d)
        }

        album.source = .local
        if moved.count == 1 {
            album.url = moved[0]
            album.localTracks = nil
        } else {
            album.url = nil
            album.localTracks = moved
        }
        return album
    }
}

extension AppState {
    /// An album file opened from outside the app (AirDrop, Files, Share sheet): copy it out,
    /// unpack it into the library, delete the incoming copy and confirm.
    ///
    /// AirDrop and Share-sheet files arrive as a system copy in our Inbox. With
    /// `LSSupportsOpeningDocumentsInPlace` on (the library stays visible in Files), a file tapped
    /// in Files arrives in place instead: a security-scoped URL to the user's own file, which is
    /// read under coordination (it may be an iCloud placeholder) and never deleted.
    func openIncomingAlbum(_ url: URL) {
        guard UTType(filenameExtension: url.pathExtension)?.conforms(to: .cabinAlbum) == true else { return }
        let viaInbox = Self.isSystemInboxCopy(url)
        IncomingAlbumBatch.shared.begin()
        Task { @MainActor in
            defer { IncomingAlbumBatch.shared.end() }
            let library = Self.libraryFolder
            let result: Result<Album, Error> = await Task.detached(priority: .userInitiated) {
                let fm = FileManager.default
                let scoped = url.startAccessingSecurityScopedResource()
                defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                let local = fm.temporaryDirectory.appendingPathComponent("Incoming-\(UUID().uuidString).cabinalbum")
                defer {
                    try? fm.removeItem(at: local)
                    if Self.isSystemInboxCopy(url) { Self.removeIncoming(url) }
                }
                do {
                    try Self.coordinatedCopy(url, to: local)
                    return .success(try AlbumArchive.unpack(local, into: library))
                } catch {
                    return .failure(error)
                }
            }.value

            switch result {
            case .success(let album):
                addIncomingAlbum(album, viaInbox: viaInbox)
            case .failure(let error):
                NSLog("openIncomingAlbum failed: \(error)")
                showNotice("Couldn't add this album.")
            }
        }
    }

    /// Merge an unpacked album: a copy you already have isn't added twice (a notice says so); a
    /// streaming-only Bandcamp album gets the files (it becomes downloaded, same entry). What
    /// landed joins the "Received" moment, the same one as a Wi-Fi transfer from the Mac.
    private func addIncomingAlbum(_ incoming: Album, viaInbox: Bool) {
        // Read before the merge: a duplicate's files are discarded.
        let files = incoming.localTracks ?? incoming.url.map { [$0] } ?? []
        let bytes = files.reduce(Int64(0)) {
            $0 + (((try? FileManager.default.attributesOfItem(atPath: $1.path))?[.size] as? NSNumber)?.int64Value ?? 0)
        }
        switch mergeIncomingAlbum(incoming) {
        case .duplicate(let title): showNotice("“\(title)” is already in your Library")
        case .added, .attached, .replaced:
            guard let landed = albums.first(where: { $0.id == incoming.id })
                    ?? albums.first(where: { $0.dedupeKey == incoming.dedupeKey }) else { return }
            IncomingAlbumBatch.shared.add(landed.id, facts: ReceivedFacts.read(landed, bytes: bytes), viaInbox: viaInbox)
        }
    }

    enum IncomingMerge: Equatable {
        /// A new album in the library.
        case added
        /// Files attached to an album that had none (a streaming-only Bandcamp album).
        case attached
        /// Newer files replaced the album's older ones.
        case replaced
        /// Already here with files; the incoming files were discarded.
        case duplicate(title: String)
    }

    /// Put an album that arrived with its files (AirDrop archive, Wi-Fi from the Mac) into the
    /// library, without notices. Matches `target` (the transfer matcher's pick), else the same id,
    /// else the same `dedupeKey`. `replacingFiles` swaps an existing copy's files for these
    /// ("Newer on Mac") and deletes the old ones.
    @discardableResult
    func mergeIncomingAlbum(_ incoming: Album, into target: UUID? = nil, replacingFiles: Bool = false) -> IncomingMerge {
        let match = target.flatMap { t in albums.firstIndex { $0.id == t } }
            ?? albums.firstIndex { $0.id == incoming.id }
            ?? albums.firstIndex { $0.dedupeKey == incoming.dedupeKey }
        let result: IncomingMerge
        if let i = match {
            let hasFiles = albums[i].hasLocalFiles || albums[i].url != nil
            if hasFiles && !replacingFiles {
                Self.discardFiles(of: incoming)
                return .duplicate(title: albums[i].title)
            }
            if hasFiles { Self.removeFiles(of: albums[i]) }
            if albums[i].source == .bandcamp {
                // A Bandcamp album keeps its entry and stream links; the files make it offline.
                albums[i].localTracks = incoming.localTracks ?? incoming.url.map { [$0] }
                albums[i].url = nil
            } else {
                albums[i].url = incoming.url
                albums[i].localTracks = incoming.localTracks
            }
            if albums[i].artworkData == nil { albums[i].artworkData = incoming.artworkData }
            result = hasFiles ? .replaced : .attached
        } else {
            albums.insert(incoming, at: 0)
            front = 0
            result = .added
        }
        persist()
        return result
    }

    /// Copy a file that may be in place elsewhere (iCloud Drive, another app's folder) under a
    /// file coordinator, which also downloads an iCloud placeholder first.
    nonisolated private static func coordinatedCopy(_ url: URL, to dest: URL) throws {
        var coordinationError: NSError?
        var copyError: Error?
        NSFileCoordinator().coordinate(readingItemAt: url, options: [], error: &coordinationError) { readable in
            do { try FileManager.default.copyItem(at: readable, to: dest) } catch { copyError = error }
        }
        if let e = coordinationError ?? copyError { throw e }
    }

    /// Whether `url` is the system's own copy in our container's Inbox (AirDrop, Share sheet,
    /// Open In) rather than the user's file opened in place — only that copy is ours to delete.
    nonisolated private static func isSystemInboxCopy(_ url: URL) -> Bool {
        let home = URL(fileURLWithPath: NSHomeDirectory()).resolvingSymlinksInPath().path + "/"
        let file = url.resolvingSymlinksInPath()
        return file.path.hasPrefix(home) && file.deletingLastPathComponent().lastPathComponent.hasSuffix("Inbox")
    }

    /// Delete the system's incoming copy, and its Inbox folder once empty, so nothing is left in Files.
    nonisolated private static func removeIncoming(_ url: URL) {
        let fm = FileManager.default
        try? fm.removeItem(at: url)
        let parent = url.deletingLastPathComponent()
        if (try? fm.contentsOfDirectory(atPath: parent.path))?.isEmpty == true {
            try? fm.removeItem(at: parent)
        }
    }

    /// Delete an existing album's own files, and their folder once it's empty. (Never the whole
    /// folder: single imports share Vinyl/Imports.)
    nonisolated static func removeFiles(of album: Album) {
        let fm = FileManager.default
        let files = album.localTracks ?? album.url.map { [$0] } ?? []
        for f in files { try? fm.removeItem(at: f) }
        for dir in Set(files.map { $0.deletingLastPathComponent() })
        where (try? fm.contentsOfDirectory(atPath: dir.path))?.isEmpty == true {
            try? fm.removeItem(at: dir)
        }
    }

    /// Delete an incoming album's folder (it was unpacked into a folder of its own).
    nonisolated static func discardFiles(of album: Album) {
        let files = album.localTracks ?? album.url.map { [$0] } ?? []
        guard let folder = files.first?.deletingLastPathComponent() else { return }
        try? FileManager.default.removeItem(at: folder)
    }
}
/// Albums opened from `.cabinalbum` files, gathered into one "Received" moment: AirDropping
/// several files opens them one after another, and they arrive together.
@MainActor
final class IncomingAlbumBatch {
    static let shared = IncomingAlbumBatch()

    /// Files still being unpacked.
    private var pending = 0
    private var added: [UUID] = []
    private var facts: [UUID: ReceivedFacts] = [:]
    private var anyViaFiles = false
    private var flush: Task<Void, Never>?

    func begin() {
        pending += 1
        flush?.cancel()
    }

    func add(_ id: UUID, facts f: ReceivedFacts, viaInbox: Bool) {
        if !added.contains(id) { added.append(id) }
        facts[id] = f
        if !viaInbox { anyViaFiles = true }
    }

    /// One file is done. Once none are left, wait a moment for the next one AirDrop hands over,
    /// then show what arrived.
    func end() {
        pending = max(0, pending - 1)
        guard pending == 0 else { return }
        flush?.cancel()
        flush = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(700))
            guard !Task.isCancelled, let self, self.pending == 0 else { return }
            self.present()
        }
    }

    private func present() {
        defer { added = []; facts = [:]; anyViaFiles = false }
        guard !added.isEmpty else { return }
        // AirDrop and the Share sheet hand over a copy in the Inbox; Files opens the file in place.
        MacDownloads.shared.received = anyViaFiles
            ? ReceivedBatch(albumIDs: added, macName: "Files", facts: facts, symbol: "folder")
            : ReceivedBatch(albumIDs: added, macName: "AirDrop", facts: facts, symbol: "square.and.arrow.down")
    }
}
#endif
