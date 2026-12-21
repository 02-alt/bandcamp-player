import Foundation
import SwiftUI

/// The user's display identity for recaps/shares: a name and a (cropped) avatar.
struct Profile: Codable, Equatable {
    var name: String = ""
    /// Free-text "about" blurb shown on the profile screen.
    var about: String = ""
    /// Square PNG data for the avatar, already cropped. Nil = no photo set.
    var avatar: Data? = nil
    /// Last local edit — the profile syncs last-writer-wins across devices (StatsSync).
    var updatedAt: Date? = nil

    var avatarImage: PlatformImage? { avatar.flatMap { ArtworkCache.image(data: $0, maxPixel: 400) } }
    var hasName: Bool { !name.trimmingCharacters(in: .whitespaces).isEmpty }
    /// Nothing set yet (no name, no photo).
    var isBlank: Bool { !hasName && avatar == nil }

    init(name: String = "", about: String = "", avatar: Data? = nil) {
        self.name = name; self.about = about; self.avatar = avatar
    }

    // Tolerant decode so profiles saved before `about` existed still load.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? ""
        about = try c.decodeIfPresent(String.self, forKey: .about) ?? ""
        avatar = try c.decodeIfPresent(Data.self, forKey: .avatar)
        updatedAt = try c.decodeIfPresent(Date.self, forKey: .updatedAt)
    }
}

/// Persists the profile next to the library.
enum ProfileStore {
    private static var fileURL: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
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
