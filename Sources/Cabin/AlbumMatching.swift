import Foundation
import AVFoundation
import CabinCore

/// Matching v2: exact catalogue ids from the files first, then a scored search (CabinCore's
/// `ReleaseMatcher`). Anything short of an exact id or a ≥ .85 score is never applied on its own;
/// the album is marked "Needs match" and waits for the user in the Fix Match sheet.

/// Everything the matcher needs about one album, snapshotted on the main actor so lookups can
/// run in parallel (multi-select "Find credits").
struct MatchJob: Sendable {
    let albumID: UUID
    let title: String
    let artist: String?
    let files: [URL]
    let knownTrackCount: Int?
    let knownDuration: TimeInterval?
    let year: Int?
    let ids: AlbumIdentifiers

    /// The album as the matcher compares it: its tags, plus its files' count and running time
    /// (a Bandcamp album uses its cached tracklist instead).
    func fingerprint() async -> AlbumFingerprint {
        var duration = knownDuration
        if duration == nil, !files.isEmpty { duration = await AppState.totalDuration(of: files) }
        return AlbumFingerprint(title: title, artist: artist,
                                trackCount: files.isEmpty ? knownTrackCount : files.count,
                                duration: duration, year: year)
    }

    func run() async -> AlbumMatchOutcome {
        await ReleaseMatcher().match(local: await fingerprint(), ids: ids)
    }
}

/// Opens the Fix Match sheet (presented from RootView) for one album.
struct FixMatchRequest: Identifiable, Equatable { let id: UUID }

extension AppState {

    func matchJob(for album: Album) -> MatchJob {
        let seed = seedQuery(for: album)
        let files = album.localTracks ?? album.url.map { [$0] } ?? []
        var count: Int?, duration: TimeInterval?
        if files.isEmpty, let cached = TracklistCache.shared.displayTracks(for: album), !cached.isEmpty {
            count = cached.count
            let lengths = cached.compactMap(\.duration)
            if lengths.count == cached.count { duration = lengths.reduce(0, +) }
        }
        return MatchJob(albumID: album.id, title: seed.title, artist: seed.artist, files: files,
                        knownTrackCount: count, knownDuration: duration,
                        year: AlbumFingerprint.year(from: album.year), ids: album.matchIDs ?? AlbumIdentifiers())
    }

    /// The album's own fingerprint, for scoring Fix Match results.
    func matchFingerprint(for album: Album) async -> AlbumFingerprint {
        await matchJob(for: album).fingerprint()
    }

    func openFixMatch(_ albumID: UUID) { fixMatchRequest = FixMatchRequest(id: albumID) }

    // MARK: Tags

    /// Read the exact ids from the first two files (two ISRCs let MusicBrainz tell the album
    /// from a single) and keep them on the album.
    func captureMatchIDs(albumID: UUID, files: [URL]) async {
        var ids = AlbumIdentifiers()
        for f in files.prefix(2) { ids.merge(await Self.loadIdentifiers(url: f)) }
        guard !ids.isEmpty, let i = albums.firstIndex(where: { $0.id == albumID }) else { return }
        albums[i].matchIDs = ids
        persist()
    }

    /// Catalogue ids in one file's tags:
    /// - iTunes atoms: `plID` (Apple album id), `sfID` (storefront), `xid ` (provider:isrc:CODE),
    ///   freeform `BARCODE`/`UPC`/`ISRC`/`MusicBrainz Album Id`.
    /// - ID3: `TSRC` (ISRC) and `TXXX` BARCODE / MusicBrainz Album Id.
    /// The purchaser fields (`apID`, `ownr`) are never read.
    nonisolated static func loadIdentifiers(url: URL) async -> AlbumIdentifiers {
        let asset = AVURLAsset(url: url)
        var apple: String?, store: String?, upc: String?, mbid: String?, isrcs: [String] = []

        func value(_ item: AVMetadataItem) async -> String? {
            if let s = try? await item.load(.stringValue), !s.isEmpty { return s }
            if let n = try? await item.load(.numberValue) { return n.stringValue }
            return nil
        }
        func freeform(_ name: String, _ v: String) {
            switch name {
            case "barcode", "upc", "ean": upc = upc ?? v
            case "isrc": isrcs.append(v)
            case "musicbrainz album id", "musicbrainz_albumid": mbid = mbid ?? v
            default: break
            }
        }

        if let items = try? await asset.loadMetadata(for: .iTunesMetadata) {
            for it in items {
                guard let raw = it.identifier?.rawValue.removingPercentEncoding?.lowercased(),
                      let v = await value(it) else { continue }
                switch raw {
                case "itsk/plid": apple = v
                case "itsk/sfid": store = v
                case "itsk/xid ": if let i = AlbumIdentifiers.isrc(fromXID: v) { isrcs.append(i) }
                default:
                    if raw.hasPrefix("itlk/com.apple.itunes.") { freeform(String(raw.dropFirst(22)), v) }
                }
            }
        }
        if let items = try? await asset.loadMetadata(for: .id3Metadata) {
            for it in items {
                guard let raw = it.identifier?.rawValue, let v = await value(it) else { continue }
                if raw == AVMetadataIdentifier.id3MetadataInternationalStandardRecordingCode.rawValue {
                    isrcs.append(v)
                } else if raw == AVMetadataIdentifier.id3MetadataUserText.rawValue,
                          let info = (try? await it.load(.extraAttributes))?[.info] as? String {
                    freeform(info.lowercased(), v)
                }
            }
        }
        return AlbumIdentifiers(appleAlbumID: apple, storefront: store, upc: upc, isrcs: isrcs, musicbrainzAlbumID: mbid)
    }

    /// Sum of the files' running times, or nil if any can't be read.
    nonisolated static func totalDuration(of files: [URL]) async -> TimeInterval? {
        var total: TimeInterval = 0
        for f in files {
            guard let d = try? await AVURLAsset(url: f).load(.duration), d.seconds.isFinite, d.seconds > 0 else { return nil }
            total += d.seconds
        }
        return total
    }
}

extension MetadataService {

    /// Full metadata for a catalogue release: MusicBrainz credits, label and genre when it has
    /// an MBID, the iTunes cover when there is one, and Discogs credits for the same release
    /// when the user has a Discogs token (optional).
    func details(for r: CatalogRelease) async -> EnrichedMeta? {
        var meta: EnrichedMeta
        if let mbid = r.musicbrainzID,
           let m = await musicbrainzRelease(id: mbid, fallback: MatchCandidate(
               source: .musicbrainz, title: r.title, artist: r.artist, year: r.year,
               artworkURL: r.artworkURL, musicbrainzID: mbid)) {
            meta = m
            // An exact Apple album keeps the store's names (MusicBrainz may add a disambiguation).
            if r.source == .apple { meta.title = r.title; meta.artist = r.artist }
        } else {
            meta = EnrichedMeta(title: r.title, artist: r.artist, year: r.year, label: r.label, genre: r.genre,
                                credits: [], artworkURL: r.artworkURL, discogsReleaseID: nil, musicbrainzID: nil)
        }
        if let art = r.artworkURL { meta.artworkURL = art }
        if meta.label == nil { meta.label = r.label }
        if meta.genre == nil { meta.genre = r.genre }
        if token != nil, MetadataPrefs.creditsSource != .musicbrainz,
           let d = await enrich(artist: r.artist, title: r.title), d.discogsReleaseID != nil, !d.credits.isEmpty {
            meta.credits = d.credits
            meta.discogsReleaseID = d.discogsReleaseID
        }
        return meta
    }

    /// Discogs search hits for the Fix Match sheet (only with the user's token).
    func discogsCandidates(_ query: String) async -> [MatchCandidate] {
        guard token != nil else { return [] }
        return await candidates(query: query).filter { $0.source == .discogs }
    }
}
