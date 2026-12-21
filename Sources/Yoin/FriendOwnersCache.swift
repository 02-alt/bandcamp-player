import Foundation

/// Persists the "owned by friends" index (normalized album URL → friends who own it) so the badges
/// show instantly on launch instead of waiting on a full per-friend collection scan. Refreshed in
/// the background once the snapshot is older than `ttl`.
enum FriendOwnersCache {
    static let ttl: TimeInterval = 24 * 3600

    struct Snapshot: Codable {
        let date: Date
        let index: [String: [Friend]]
    }

    private static var fileURL: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        let dir = base.appendingPathComponent("Vinyl", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("friend-owners.json")
    }

    static func load() -> Snapshot? {
        guard let data = try? Data(contentsOf: fileURL) else { return nil }
        return try? JSONDecoder().decode(Snapshot.self, from: data)
    }

    static func save(_ index: [String: [Friend]]) {
        let snapshot = Snapshot(date: Date(), index: index)
        DispatchQueue.global(qos: .utility).async {
            guard let data = try? JSONEncoder().encode(snapshot) else { return }
            try? data.write(to: fileURL, options: .atomic)
        }
    }
}

/// Persists the friends browser so it opens instantly on launch instead of showing the loader:
/// the followed-fans list, the first page of each opened friend's collection/wishlist, and the
/// "what's new since you last looked" bookkeeping (`recent` = newest keys per friend, compared
/// against `seen` = keys already looked at, which never expires with the TTL). The TTL only
/// governs whether to refresh in the background — the cached data is always shown first.
/// Disk snapshot of the account's own Bandcamp wishlist, so the Wishlist surface shows instantly
/// on cold launch (covers use remote `artworkURL` — no expiring stream tokens, safe to persist)
/// while a fresh copy loads in the background.
enum WishlistCache {
    struct Snapshot: Codable { var date: Date; var items: [Album] }

    private static var fileURL: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        let dir = base.appendingPathComponent("Vinyl", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("wishlist.json")
    }

    static func load() -> [Album]? {
        guard let data = try? Data(contentsOf: fileURL),
              let snap = try? JSONDecoder().decode(Snapshot.self, from: data) else { return nil }
        return snap.items
    }

    static func save(_ items: [Album]) {
        DispatchQueue.global(qos: .utility).async {
            guard let data = try? JSONEncoder().encode(Snapshot(date: Date(), items: items)) else { return }
            try? data.write(to: fileURL, options: .atomic)
        }
    }
}

/// Disk snapshot of resolved album pages (tracklist + Extras), keyed by Bandcamp item URL (stable
/// across album-id churn), so opening ANY album — even from a cold launch, search, or the artist
/// page — shows its full info instantly. Stream URLs inside carry expiring tokens, so hydrated
/// pages are treated as display-only and re-resolved before playback.
enum AlbumPageStore {
    struct Entry: Codable { var tracks: [Track]; var extras: BandcampClient.Extras; var savedAt: Date }

    private static var fileURL: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        let dir = base.appendingPathComponent("Vinyl", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("album-pages.json")
    }

    static func load() -> [String: Entry] {
        guard let data = try? Data(contentsOf: fileURL),
              let map = try? JSONDecoder().decode([String: Entry].self, from: data) else { return [:] }
        return map
    }

    static func save(_ map: [String: Entry]) {
        DispatchQueue.global(qos: .utility).async {
            guard let data = try? JSONEncoder().encode(map) else { return }
            try? data.write(to: fileURL, options: .atomic)
        }
    }
}

enum FriendsCache {
    static let ttl: TimeInterval = 24 * 3600

    struct Snapshot: Codable {
        var date: Date
        var friends: [Friend]
        var coll: [Int: [Album]]        // fan_id → first page of their collection
        var wish: [Int: [Album]]        // fan_id → first page of their wishlist
        var recent: [Int: [String]]     // fan_id → newest collection item keys
        var seen: [Int: [String]]       // fan_id → keys already looked at (no TTL)
        // fan_id → item key → when we first saw it added (drives the "Recently added" window).
        // Optional so caches written before this field still decode.
        var firstSeen: [Int: [String: Date]]?
    }

    private static var fileURL: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        let dir = base.appendingPathComponent("Vinyl", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        // v2: albums now carry friends' notes — older caches dropped them, so start fresh.
        return dir.appendingPathComponent("friends-v2.json")
    }

    static func load() -> Snapshot? {
        guard let data = try? Data(contentsOf: fileURL) else { return nil }
        return try? JSONDecoder().decode(Snapshot.self, from: data)
    }

    static func save(_ snapshot: Snapshot) {
        DispatchQueue.global(qos: .utility).async {
            guard let data = try? JSONEncoder().encode(snapshot) else { return }
            try? data.write(to: fileURL, options: .atomic)
        }
    }
}
