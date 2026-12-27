// The shared packages, visible to every file in the app: CabinCore (Foundation-only services and
// models, the place caches and StatsSync) and CabinUI (design tokens, ambient colour, shared views,
// stats models).
@_exported import CabinCore
@_exported import CabinUI
import Foundation

// MARK: - Artist bios

extension ArtistBioService {
    /// CabinCore's bio lookup (Wikipedia via MusicBrainz) plus the iPhone's extra sources: the
    /// artist's own Bandcamp band-page bio (pass any owned album's Bandcamp URL + the signed-in
    /// identity), then Last.fm (needs the user's API key) last. Genius bios are retired.
    @MainActor
    static func bio(artist: String, ownedAlbumTitles: [String],
                    bandcampItemURL: String?, identity: String?) async -> ArtistBio? {
        var sources = BioSources()
        if let itemURL = bandcampItemURL, let identity {
            sources.own = {
                guard let text = await BandcampClient(identity: identity).artistBio(fromItemURL: itemURL) else { return nil }
                return ArtistBio(text: text, sourceName: "Bandcamp", sourceURL: itemURL)
            }
        }
        sources.lastResort = {
            guard let key = RadioPrefs.lastfmKey, let r = await LastFMClient.artistBio(artist, key: key) else { return nil }
            return ArtistBio(text: r.text, sourceName: "Last.fm", sourceURL: r.url)
        }
        return await bio(artist: artist, ownedAlbumTitles: ownedAlbumTitles, sources: sources)
    }
}

// MARK: - Stats sync

extension StatsSync {
    /// The app's one sync instance, over the local play log, in the shared iCloud container.
    static let shared = StatsSync(containerID: CloudSync.containerID, history: HistoryLog())
}

/// `HistoryStore` as StatsSync sees it.
private struct HistoryLog: StatsSyncHistory {
    func load() -> [PlayEvent] { HistoryStore.load() }
    func replaceRemote(device: String, day: String, with events: [PlayEvent]) {
        HistoryStore.replaceRemote(device: device, day: day, with: events)
    }
}
