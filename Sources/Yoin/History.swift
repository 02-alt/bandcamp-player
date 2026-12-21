import Foundation

/// One logged listen: a track that was played, and for how long. The append-only
/// stream of these feeds the year-end "recap" (top albums, covers, share link).
struct PlayEvent: Codable {
    /// The album this track belonged to, when known — used to join back to live
    /// artwork and Bandcamp links at recap time.
    var albumID: UUID?
    /// Denormalised so the log stays human-readable even if the album is later removed.
    var albumTitle: String
    var artist: String
    var trackTitle: String
    var date: Date
    /// Seconds actually elapsed on this track before moving on / stopping.
    var seconds: Double
    /// Track length when known (0 if the stream never reported one).
    var duration: Double
    /// The device that played it (`StatsSync.deviceID`). nil = this device. Optional, so older
    /// logs decode unchanged. Shared with the Mac app's PlayEvent (keep the same shape).
    var device: String? = nil

    /// A play counts as a real listen (not a skip) once it ran ≥30s or ≥half the track.
    var isRealListen: Bool {
        seconds >= 30 || (duration > 0 && seconds / duration >= 0.5)
    }
}

/// A per-album rollup of the listening history — count of real listens, and the first/last
/// time this album was played. Powers the album page's "your history" row and anniversary.
struct AlbumHistory {
    var count: Int = 0
    var first: Date? = nil
    var last: Date? = nil
    var hasPlayed: Bool { count > 0 }
}

/// Append-only listening history, persisted next to the library. Feeds the recap.
///
/// Thread-safe: the main actor appends a play at every track end while `StatsSync` (its own
/// actor) merges other devices' plays — both go through one lock, so neither can write back a
/// copy that's missing the other's events. The decoded log is kept in memory (a load is a copy,
/// not a disk read + JSON decode), and the file is rewritten on a serial background queue.
enum HistoryStore {
    private static var fileURL: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        let dir = base.appendingPathComponent("Vinyl", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("history.json")
    }

    private static let lock = NSLock()
    nonisolated(unsafe) private static var cache: [PlayEvent]?     // guarded by `lock`
    private static let writer = DispatchQueue(label: "cabin.history.write", qos: .utility)

    static func load() -> [PlayEvent] {
        lock.lock(); defer { lock.unlock() }
        return loadLocked()
    }

    /// Append one event (persisted right away, so history survives a crash/quit).
    static func append(_ event: PlayEvent) {
        lock.lock()
        var all = loadLocked()
        all.append(event)
        cache = all
        lock.unlock()
        persist(all)
    }

    /// Replace another device's plays for one UTC day with the copy pulled from iCloud.
    static func replaceRemote(device: String, day: String, with events: [PlayEvent]) {
        lock.lock()
        var all = loadLocked()
        all.removeAll { $0.device == device && StatsSync.day($0.date) == day }
        all.append(contentsOf: events)
        all.sort { $0.date < $1.date }
        cache = all
        lock.unlock()
        persist(all)
    }

    private static func loadLocked() -> [PlayEvent] {
        if let cache { return cache }
        let url = fileURL
        var events: [PlayEvent] = []
        if let data = try? Data(contentsOf: url) {
            if let decoded = try? JSONDecoder().decode([PlayEvent].self, from: data) {
                events = decoded
            } else {
                // Unreadable (corrupt/partial) — set it aside instead of letting the next
                // append overwrite the user's whole listening history with one event.
                PersistenceSafety.quarantine(url)
            }
        }
        cache = events
        return events
    }

    private static func persist(_ events: [PlayEvent]) {
        let url = fileURL
        writer.async {
            guard let data = try? JSONEncoder().encode(events) else { return }
            try? data.write(to: url, options: .atomic)
        }
    }
}

/// Shared guard for JSON stores: a file that exists but won't decode is moved aside
/// ("name.corrupt-<timestamp>.json") rather than silently treated as empty and overwritten.
enum PersistenceSafety {
    static func quarantine(_ url: URL) {
        let stamp = Int(Date().timeIntervalSince1970)
        let dest = url.deletingPathExtension()
            .appendingPathExtension("corrupt-\(stamp)").appendingPathExtension(url.pathExtension)
        try? FileManager.default.moveItem(at: url, to: dest)
        NSLog("Cabin: moved unreadable \(url.lastPathComponent) aside to \(dest.lastPathComponent)")
    }
}

/// Encodes + writes JSON snapshots off the main thread. Saves to the same file coalesce: only the
/// newest snapshot is written, so a burst (an enrichment pass touching every album) costs one
/// encode instead of one per change — and none of it runs on the main thread.
enum DiskWriter {
    private static let queue = DispatchQueue(label: "cabin.disk-writer", qos: .utility)
    private static let lock = NSLock()
    nonisolated(unsafe) private static var latest: [URL: Int] = [:]   // guarded by `lock`

    private struct Box<T>: @unchecked Sendable { let value: T }

    static func write<T: Encodable>(_ value: T, to url: URL) {
        lock.lock()
        let gen = (latest[url] ?? 0) &+ 1
        latest[url] = gen
        lock.unlock()
        let box = Box(value: value)
        queue.async {
            lock.lock(); let newest = latest[url]; lock.unlock()
            guard newest == gen else { return }   // a newer snapshot is already queued
            guard let data = try? JSONEncoder().encode(box.value) else { return }
            try? data.write(to: url, options: .atomic)
        }
    }
}
