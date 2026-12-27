import CloudKit
import Foundation

/// CloudKit schema + record mapping for syncing IMPORTED (`.local`) albums between the
/// macOS and iOS apps through the user's private iCloud database. Both apps share ONE
/// container (see `containerID`); Bandcamp albums are excluded because they re-download
/// per device from the user's account.
///
/// This file defines the *schema and mapping only*. The upload engine (macOS) and download
/// engine (iOS) are built on top of `makeRecord`/`album(from:)` — nothing here performs any
/// network operation until an engine calls it.
///
/// NOTE: CloudKit only functions once the app is signed with a provisioning profile that
/// carries this container. The unsigned local `package.sh` build compiles this fine but
/// cannot talk to CloudKit at runtime.
enum CloudSync {
    /// Shared container across both bundle ids (`com.yoin.player`, `com.yoin.player.ios`).
    /// Must exactly match the `com.apple.developer.icloud-container-identifiers`
    /// entitlement on BOTH targets, and be created in the Apple Developer portal.
    static let containerID = "iCloud.com.yoin.shared"

    /// Whether this build can reach the container. Always on iPhone (every iOS build is signed with
    /// the iCloud entitlement); kept so shared code (RecapShare) reads the same as on the Mac.
    static let isAvailable = true

    /// CKRecord type name for one imported album.
    static let recordType = "ImportedAlbum"

    /// Custom zone (in the private DB) holding the imported-album records. A dedicated zone
    /// lets the downloader fetch deltas with a server change token.
    static let zoneName = "ImportedAlbums"

    /// Field keys on an `ImportedAlbum` record.
    enum Key {
        /// JSON-encoded `Album` with local file URLs stripped (paths differ per device).
        static let metadata = "metadata"
        /// Embedded cover bytes, when present.
        static let cover = "cover"
        /// The album's audio files, in track order.
        static let audio = "audio"
        /// File name for each `audio` asset, so the downloader can restore them on disk.
        static let fileNames = "fileNames"
        /// True when this is a single-file import (`url`) rather than a multi-track folder.
        static let singleFile = "singleFile"
        /// Content fingerprint — lets the uploader skip re-uploading unchanged albums.
        static let contentHash = "contentHash"
        /// Last local change, for conflict resolution / a "synced N ago" hint.
        static let updatedAt = "updatedAt"
        /// Number of audio files — shown in the catalog without downloading the audio.
        static let trackCount = "trackCount"
        /// Total bytes of the audio files — shown in the catalog so the user sees the size.
        static let sizeBytes = "sizeBytes"
    }

    /// Metadata-only fields — everything except the heavy `audio` assets. The catalog fetch
    /// requests exactly these so listing what's available never downloads any song.
    static var catalogKeys: [CKRecord.FieldKey] {
        [Key.metadata, Key.cover, Key.trackCount, Key.sizeBytes, Key.updatedAt]
    }

    /// A lightweight listing of one imported album available in iCloud — enough to show it
    /// in the "Songs from your Mac" picker without downloading any audio.
    struct CatalogItem: Sendable, Identifiable {
        var id: UUID
        var title: String
        var artist: String
        var coverData: Data?
        var trackCount: Int
        var sizeBytes: Int64
    }

    /// Build a catalog item from a metadata-only record (no audio assets fetched). Returns
    /// nil if the record can't be decoded.
    static func catalogItem(from record: CKRecord) -> CatalogItem? {
        guard let blob = record[Key.metadata] as? Data,
              let album = decodeAlbum(blob),
              let id = UUID(uuidString: record.recordID.recordName) else { return nil }
        var cover: Data? = nil
        if let asset = record[Key.cover] as? CKAsset, let f = asset.fileURL { cover = try? Data(contentsOf: f) }
        let count = (record[Key.trackCount] as? Int) ?? 0
        let size = (record[Key.sizeBytes] as? Int64) ?? Int64((record[Key.sizeBytes] as? Int) ?? 0)
        return CatalogItem(id: id, title: album.title, artist: album.artist,
                           coverData: cover ?? album.artworkData, trackCount: count, sizeBytes: size)
    }

    /// Decode the metadata blob. The Mac and iPhone apps live on separate branches, so their
    /// `Album` shapes drift; if the full decode fails, fall back to the few fields every
    /// version has rather than silently dropping the album.
    static func decodeAlbum(_ blob: Data) -> Album? {
        if let a = try? JSONDecoder().decode(Album.self, from: blob) { return a }
        struct Minimal: Decodable {
            var title: String; var artist: String
            var year: String?; var format: String?; var lossless: Bool?
            var artworkData: Data?; var genre: String?; var label: String?
        }
        guard let m = try? JSONDecoder().decode(Minimal.self, from: blob) else { return nil }
        var a = Album(title: m.title, artist: m.artist, year: m.year ?? "",
                      format: m.format ?? "", lossless: m.lossless ?? false, g0: 0.2, g1: 0.08)
        a.artworkData = m.artworkData
        a.genre = m.genre
        a.label = m.label
        return a
    }

    /// Only imported content with backing files is eligible to sync.
    static func isSyncable(_ album: Album) -> Bool {
        album.source == .local && (album.url != nil || album.hasLocalFiles)
    }

    /// The audio files backing an imported album, in play order.
    static func audioURLs(of album: Album) -> [URL] {
        if let tracks = album.localTracks, !tracks.isEmpty { return tracks }
        if let u = album.url { return [u] }
        return []
    }

    /// Whether an imported album is a plain single-file import.
    static func isSingleFile(_ album: Album) -> Bool {
        album.url != nil && (album.localTracks?.isEmpty ?? true)
    }

    // MARK: - Upload (macOS)

    /// Build the CKRecord for an imported album. The record id reuses the album's stable
    /// UUID, so re-uploads update the same record and the id survives round-trips (matching
    /// the id-preservation rule the rest of sync relies on).
    static func makeRecord(from album: Album, in zoneID: CKRecordZone.ID) throws -> CKRecord {
        let recordID = CKRecord.ID(recordName: album.id.uuidString, zoneID: zoneID)
        let record = CKRecord(recordType: recordType, recordID: recordID)

        // Portable metadata: strip device-specific file URLs; the downloader re-points them.
        var portable = album
        portable.url = nil
        portable.localTracks = nil
        // The cover travels as its own asset: inline it would count against CloudKit's 1 MB
        // limit for a record's non-asset fields ("record too large" on big covers).
        if let art = album.artworkData {
            record[Key.cover] = try tempAsset(for: art, ext: "img")
            portable.artworkData = nil
        }
        let blob = try JSONEncoder().encode(portable)
        record[Key.metadata] = blob as NSData

        let urls = audioURLs(of: album)
        record[Key.singleFile] = isSingleFile(album) as NSNumber
        record[Key.fileNames] = urls.map(\.lastPathComponent) as NSArray
        record[Key.audio] = urls.map { CKAsset(fileURL: $0) } as NSArray
        record[Key.contentHash] = contentHash(for: album, urls: urls) as NSString
        record[Key.updatedAt] = Date() as NSDate
        record[Key.trackCount] = urls.count as NSNumber
        record[Key.sizeBytes] = totalBytes(of: urls) as NSNumber
        return record
    }

    // MARK: - Download (iOS)

    /// Rebuild an `Album` from a fetched record, writing its audio (and cover) into `dir`.
    /// Preserves the album's id so `openedAlbumID` / now-playing / playlist refs stay valid.
    static func album(from record: CKRecord, writingFilesTo dir: URL) throws -> Album {
        guard let blob = record[Key.metadata] as? Data else {
            throw CloudSyncError.malformedRecord
        }
        guard var album = decodeAlbum(blob) else { throw CloudSyncError.malformedRecord }
        if let id = UUID(uuidString: record.recordID.recordName) { album.id = id }

        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

        // The metadata blob already carries the cover bytes; only replace them if the cover
        // asset actually reads back (never wipe a good cover on a failed asset read).
        if let cover = record[Key.cover] as? CKAsset, let f = cover.fileURL, let d = try? Data(contentsOf: f) {
            album.artworkData = d
        }

        let assets = (record[Key.audio] as? [CKAsset]) ?? []
        let names = (record[Key.fileNames] as? [String]) ?? []
        var written: [URL] = []
        for (i, asset) in assets.enumerated() {
            guard let src = asset.fileURL else { continue }
            let fallback = "\(album.id.uuidString)-\(i)"
            // The name comes from the iCloud record — keep only a plain file name so it can never
            // point outside this album's folder ("../../library.json").
            let raw = i < names.count ? (names[i] as NSString).lastPathComponent : fallback
            let name = (raw.isEmpty || raw == "." || raw == ".." || raw.hasPrefix(".")) ? fallback : raw
            let dest = dir.appendingPathComponent(name)
            guard dest.standardizedFileURL.path.hasPrefix(dir.standardizedFileURL.path + "/") else { continue }
            if FileManager.default.fileExists(atPath: dest.path) {
                try? FileManager.default.removeItem(at: dest)
            }
            try FileManager.default.copyItem(at: src, to: dest)
            written.append(dest)
        }

        let single = (record[Key.singleFile] as? Bool) ?? (written.count == 1)
        if single, let only = written.first {
            album.url = only
            album.localTracks = nil
        } else {
            album.url = nil
            album.localTracks = written.isEmpty ? nil : written
        }
        album.source = .local
        return album
    }

    // MARK: - Helpers

    private static func tempAsset(for data: Data, ext: String) throws -> CKAsset {
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString)
            .appendingPathExtension(ext)
        try data.write(to: tmp)
        return CKAsset(fileURL: tmp)
    }

    /// Cheap fingerprint: file sizes + mtimes + title/artist. Enough to detect that an
    /// album's bytes changed without hashing whole audio files on every sync pass.
    static func contentHash(for album: Album, urls: [URL]) -> String {
        var parts: [String] = ["\(album.title)|\(album.artist)"]
        let fm = FileManager.default
        for u in urls {
            let attrs = try? fm.attributesOfItem(atPath: u.path)
            let size = (attrs?[.size] as? Int) ?? 0
            let mod = (attrs?[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
            parts.append("\(u.lastPathComponent):\(size):\(Int(mod))")
        }
        return parts.joined(separator: "\n")
    }

    /// Total size in bytes of a set of files (for the catalog "12.3 MB" hint).
    static func totalBytes(of urls: [URL]) -> Int64 {
        let fm = FileManager.default
        return urls.reduce(0) { acc, u in
            acc + Int64((try? fm.attributesOfItem(atPath: u.path))?[.size] as? Int ?? 0)
        }
    }
}

enum CloudSyncError: Error { case malformedRecord }
