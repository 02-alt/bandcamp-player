import Foundation
import AppKit
import CabinCore

/// The user's display identity for recaps/shares: a name and a (cropped) avatar.
struct Profile: Codable, Equatable {
    var name: String = ""
    /// Square PNG data for the avatar, already cropped. Nil = no photo set.
    var avatar: Data? = nil
    /// Last local edit — the profile syncs last-writer-wins across devices (StatsSync).
    var updatedAt: Date? = nil

    /// (Kept: the header asks on every redraw, and a new image each time is decoded each time.)
    var avatarImage: NSImage? {
        guard let avatar else { return nil }
        if let kept = Self.kept, kept.data == avatar { return kept.image }
        let image = NSImage(data: avatar)
        Self.kept = image.map { (avatar, $0) }
        return image
    }
    nonisolated(unsafe) private static var kept: (data: Data, image: NSImage)?
    var hasName: Bool { !name.trimmingCharacters(in: .whitespaces).isEmpty }
    /// Nothing set yet (no name, no photo).
    var isBlank: Bool { !hasName && avatar == nil }
}

/// Persists the profile next to the library.
enum ProfileStore {
    private static var fileURL: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser
        let dir = base.appendingPathComponent("Vinyl", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("profile.json")
    }

    static func load() -> Profile {
        guard let data = try? Data(contentsOf: fileURL),
              let profile = try? JSONDecoder().decode(Profile.self, from: data) else { return Profile() }
        return profile
    }

    static func save(_ profile: Profile) {
        guard let data = try? JSONEncoder().encode(profile) else { return }
        try? data.write(to: fileURL, options: .atomic)
    }
}
