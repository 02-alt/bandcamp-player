import Foundation

/// Persists the user's library (imported files + Bandcamp albums & download state) to disk.
enum Library {
    private static var fileURL: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        let dir = base.appendingPathComponent("Vinyl", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("library.json")
    }

    static func save(_ albums: [Album]) {
        // Only real content — skip the built-in sample placeholders.
        let real = albums.filter { $0.source == .bandcamp || $0.url != nil || $0.localTracks != nil }
        DiskWriter.write(real, to: fileURL)   // off-main, coalesced
    }

    /// iOS re-roots the app's data container (a new UUID in the path) on some reinstalls /
    /// restores, which strands absolute file URLs saved earlier — the files are still on disk
    /// under the *current* container, just at a different prefix. Re-root any stored path onto
    /// the current Documents dir so imported/downloaded songs survive app updates. No-op on
    /// macOS (paths live under ~/Music, not /Documents/).
    private static func rebased(_ url: URL) -> URL {
        #if os(iOS)
        let p = url.path
        guard let r = p.range(of: "/Documents/") else { return url }
        guard let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first else { return url }
        return docs.appendingPathComponent(String(p[r.upperBound...]))
        #else
        return url
        #endif
    }

    static func load() -> [Album] {
        guard let data = try? Data(contentsOf: fileURL) else { return [] }
        guard var albums = try? JSONDecoder().decode([Album].self, from: data) else {
            // Exists but won't decode: keep it (set aside) rather than letting the next save
            // overwrite the whole library with an empty list.
            PersistenceSafety.quarantine(fileURL)
            return []
        }
        // Re-root stored file URLs onto the current container (see `rebased`) BEFORE the
        // existence checks, so a container change doesn't wrongly drop everything local.
        for i in albums.indices {
            if let u = albums[i].url { albums[i].url = rebased(u) }
            if let tracks = albums[i].localTracks { albums[i].localTracks = tracks.map(rebased) }
        }
        // Drop download links to files that no longer exist on disk.
        for i in albums.indices {
            if let tracks = albums[i].localTracks {
                let present = tracks.filter { FileManager.default.fileExists(atPath: $0.path) }
                albums[i].localTracks = present.isEmpty ? nil : present
            }
        }
        // Drop imported entries whose source file is gone.
        albums.removeAll { $0.source == .local && $0.url != nil && !FileManager.default.fileExists(atPath: $0.url!.path) }
        // Collapse any duplicates left by earlier re-syncs (keep the first occurrence).
        var seen = Set<String>()
        albums = albums.filter { seen.insert($0.dedupeKey).inserted }
        // Older imports have no dateAdded → recover it so they sort among the Bandcamp albums.
        Album.backfillImportDates(&albums)
        return albums
    }
}
