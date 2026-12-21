import Foundation

/// A fetched artist description with its provenance (for attribution).
struct ArtistBio: Codable, Equatable {
    let text: String
    let sourceName: String    // e.g. "Wikipedia"
    let sourceURL: String?
}

/// Disk-cached artist descriptions.
///
/// The hard part is making sure we surface the *right* entity, not a namesake or an unrelated
/// "Chanel Beads" product page. Two tiers:
///   1. Authoritative — resolve via MusicBrainz → Wikidata/Wikipedia ID links (only trusted when
///      the artist name matches exactly). No ambiguity when the link exists.
///   2. Guarded name lookup — fetch Wikipedia by name, and accept only if the page is a real
///      article (not a disambiguation) AND is clearly about a musical act: its description/extract
///      contains music words, or it mentions an album the user actually owns by that artist.
///      That album-title corroboration is what rules out a same-named non-music page.
/// If neither passes we return nil (a caller can fall back to the Bandcamp band-page bio).
enum ArtistBioService {
    private static let ua = "Cabin (+https://github.com/02-alt/bandcamp-player)"
    private static let musicWords = ["musician", "band", "singer", "rapper", "producer", "dj",
        "musical", "songwriter", "record producer", "duo", "composer", "instrumentalist",
        "recording artist", "girl group", "boy band", "rock group"]

    /// Cached-or-fetched bio for an artist. `ownedAlbumTitles` are album titles the user owns by
    /// this artist — used to corroborate a name-based Wikipedia match.
    /// `bandcampItemURL`/`identity`: pass any owned album's Bandcamp URL + the signed-in identity so
    /// the artist's own Bandcamp band-page bio can be used (best source for self-released artists).
    @MainActor
    static func bio(artist: String, ownedAlbumTitles: [String],
                    bandcampItemURL: String? = nil, identity: String? = nil) async -> ArtistBio? {
        let key = artist.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else { return nil }
        if let hit = BioStore.shared.cached(key) {
            if !hit.text.isEmpty { return hit }
            // Cached miss. Earlier lookups may have run without a Bandcamp URL (e.g. the artist page
            // opened before we knew one) and cached an empty result. If we now have a URL to try,
            // fetch just the band-page bio rather than trusting the stale miss.
            if let itemURL = bandcampItemURL, let identity,
               let text = await BandcampClient(identity: identity).artistBio(fromItemURL: itemURL) {
                let b = ArtistBio(text: text, sourceName: "Bandcamp", sourceURL: itemURL)
                BioStore.shared.store(b, for: key)
                return b
            }
            return nil
        }
        let bio = await fetch(artist: artist, owned: ownedAlbumTitles,
                              bandcampItemURL: bandcampItemURL, identity: identity)
        BioStore.shared.store(bio ?? ArtistBio(text: "", sourceName: "", sourceURL: nil), for: key)
        return bio
    }

    // MARK: Fetch pipeline

    private static func fetch(artist: String, owned: [String],
                             bandcampItemURL: String?, identity: String?) async -> ArtistBio? {
        // 1. Wikipedia — MusicBrainz-verified, then guarded by-name.
        if let b = await resolveOne(artist, owned: owned) { return b }
        // Collaboration string ("A & B", "A, B x C") → try each member; return the first notable one.
        let parts = splitArtists(artist)
        if parts.count > 1 {
            for name in parts { if let b = await resolveOne(name, owned: owned) { return b } }
        }
        // 2. Bandcamp — the artist's own bio on their band page (best for underground/self-released).
        if let itemURL = bandcampItemURL, let identity,
           let text = await BandcampClient(identity: identity).artistBio(fromItemURL: itemURL) {
            return ArtistBio(text: text, sourceName: "Bandcamp", sourceURL: itemURL)
        }
        // 3. Genius artist description.
        if let g = await GeniusService.artistDescription(artist: artist) { return g }
        // 4. Last.fm — strong indie/underground coverage (needs the user's API key).
        if let lfmKey = RadioPrefs.lastfmKey,
           let r = await LastFMClient.artistBio(artist, key: lfmKey) {
            return ArtistBio(text: r.text, sourceName: "Last.fm", sourceURL: r.url)
        }
        return nil
    }

    /// Resolve a single artist name via the two Wikipedia tiers.
    private static func resolveOne(_ artist: String, owned: [String]) async -> ArtistBio? {
        // Tier 1: authoritative ID chain.
        if let title = await wikipediaTitleViaMusicBrainz(artist),
           let s = await summary(title: title), s.type != "disambiguation", !s.extract.isEmpty {
            return ArtistBio(text: s.extract, sourceName: "Wikipedia", sourceURL: s.page)
        }
        // Tier 2: guarded name lookup.
        if let s = await summary(title: artist), s.type == "standard", !s.extract.isEmpty {
            let hay = (s.description + " " + s.extract).lowercased()
            let isMusic = musicWords.contains { hay.contains($0) }
            let mentionsOwned = owned.contains { !$0.isEmpty && s.extract.localizedCaseInsensitiveContains($0) }
            if isMusic || mentionsOwned {
                return ArtistBio(text: s.extract, sourceName: "Wikipedia", sourceURL: s.page)
            }
        }
        return nil
    }

    /// Break a collaboration credit into individual artist names.
    private static func splitArtists(_ s: String) -> [String] {
        let seps = [" & ", ", ", " x ", " × ", " vs. ", " vs ", " feat. ", " feat ", " featuring ", " with "]
        var parts = [s]
        for sep in seps { parts = parts.flatMap { $0.components(separatedBy: sep) } }
        return parts.map { $0.trimmingCharacters(in: .whitespaces) }.filter { $0.count > 1 }
    }

    // MARK: Wikipedia

    private struct Summary { let type: String; let description: String; let extract: String; let page: String? }

    private static func summary(title: String) async -> Summary? {
        guard let enc = title.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed),
              let j = await getJSON("https://en.wikipedia.org/api/rest_v1/page/summary/\(enc)") as? [String: Any]
        else { return nil }
        let page = ((j["content_urls"] as? [String: Any])?["desktop"] as? [String: Any])?["page"] as? String
        return Summary(type: j["type"] as? String ?? "",
                       description: j["description"] as? String ?? "",
                       extract: j["extract"] as? String ?? "",
                       page: page)
    }

    /// The exact enwiki article title for an artist, resolved through MusicBrainz's ID links.
    private static func wikipediaTitleViaMusicBrainz(_ artist: String) async -> String? {
        guard let q = artist.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed),
              let j = await getJSON("https://musicbrainz.org/ws/2/artist/?query=artist:%22\(q)%22&fmt=json") as? [String: Any],
              let artists = j["artists"] as? [[String: Any]] else { return nil }
        // Only trust the ID link when the name matches exactly (avoids linking a namesake).
        guard let match = artists.first(where: { ($0["name"] as? String)?.caseInsensitiveCompare(artist) == .orderedSame }),
              let id = match["id"] as? String,
              let a = await getJSON("https://musicbrainz.org/ws/2/artist/\(id)?inc=url-rels&fmt=json") as? [String: Any],
              let rels = a["relations"] as? [[String: Any]] else { return nil }

        for r in rels where (r["type"] as? String) == "wikipedia" {
            if let res = (r["url"] as? [String: Any])?["resource"] as? String, let t = wikiTitle(from: res) { return t }
        }
        for r in rels where (r["type"] as? String) == "wikidata" {
            if let res = (r["url"] as? [String: Any])?["resource"] as? String,
               let qid = res.split(separator: "/").last.map(String.init),
               let t = await enwikiTitle(fromWikidata: qid) { return t }
        }
        return nil
    }

    private static func enwikiTitle(fromWikidata qid: String) async -> String? {
        guard let j = await getJSON("https://www.wikidata.org/wiki/Special:EntityData/\(qid).json") as? [String: Any],
              let entities = j["entities"] as? [String: Any],
              let entity = entities[qid] as? [String: Any],
              let sitelinks = entity["sitelinks"] as? [String: Any],
              let enwiki = sitelinks["enwiki"] as? [String: Any] else { return nil }
        return enwiki["title"] as? String
    }

    private static func wikiTitle(from resource: String) -> String? {
        guard let range = resource.range(of: "/wiki/") else { return nil }
        let slug = String(resource[range.upperBound...])
        return slug.removingPercentEncoding?.replacingOccurrences(of: "_", with: " ")
    }

    private static func getJSON(_ urlStr: String) async -> Any? {
        guard let url = URL(string: urlStr) else { return nil }
        var req = URLRequest(url: url)
        req.setValue(ua, forHTTPHeaderField: "User-Agent")
        guard let (data, _) = try? await URLSession.shared.data(for: req) else { return nil }
        return try? JSONSerialization.jsonObject(with: data)
    }
}

/// UserDefaults-backed cache of artist bios. Stores misses (empty text) too, so a fruitless
/// lookup isn't repeated every time.
@MainActor
final class BioStore {
    static let shared = BioStore()
    private var map: [String: ArtistBio]
    private let key = "yoin.artistBios.v2"

    init() {
        if let d = UserDefaults.standard.data(forKey: key),
           let m = try? JSONDecoder().decode([String: ArtistBio].self, from: d) {
            map = m
        } else if let d = UserDefaults.standard.data(forKey: "yoin.artistBios.v1"),
                  let m = try? JSONDecoder().decode([String: ArtistBio].self, from: d) {
            // v1 Genius bios were name-matched by substring ("Ciarán" got Ciara's bio) — drop them
            // (and cached misses) so they're re-resolved with the strict matcher; keep the rest.
            map = m.filter { $0.value.sourceName != "Genius" && !$0.value.text.isEmpty }
            if let d = try? JSONEncoder().encode(map) { UserDefaults.standard.set(d, forKey: key) }
            UserDefaults.standard.removeObject(forKey: "yoin.artistBios.v1")
        } else { map = [:] }
    }

    func cached(_ k: String) -> ArtistBio? { map[k] }

    func store(_ bio: ArtistBio, for k: String) {
        map[k] = bio
        if let d = try? JSONEncoder().encode(map) { UserDefaults.standard.set(d, forKey: key) }
    }
}
