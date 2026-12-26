import SwiftUI
import CabinCore

/// Album metadata enrichment (covers, clean names, Tidal-style credits).
extension AppState {

    /// Auto-match an album after import (or "Fetch credits"). Exact ids from the files first,
    /// then a scored search; only an exact id or a confident score is applied, and only into
    /// blanks. Otherwise an imported album is marked "Needs match". No-ops if it already has
    /// credits (unless forced).
    func enrich(albumID: UUID, force: Bool = false) async {
        guard let album = albums.first(where: { $0.id == albumID }) else { return }
        if !force && album.enriched { return }
        if !force && !MetadataPrefs.autoEnrich { return }
        let outcome = await matchJob(for: album).run()
        if await !applyOutcome(outcome, to: albumID), force {
            showNotice("No sure match for \u{201C}\(album.title)\u{201D}. Use Fix Match to pick the release.")
        }
    }

    /// Enrich several albums at once — the multi-select "Find credits" action, so the user
    /// doesn't have to open each album and hit "Fetch credits" one by one. Force-fetches
    /// (like the per-album button), runs a few lookups in parallel, and reports via a notice.
    func enrichSelection(_ ids: Set<UUID>) {
        // Snapshot each pick now (on the main actor) so the parallel tasks don't touch `self`;
        // results are applied back here as they land.
        let jobs = ids.compactMap { id in albums.first { $0.id == id }.map(matchJob(for:)) }
        guard !jobs.isEmpty else { return }
        let total = jobs.count
        showNotice("Finding credits for \(total) album\(total == 1 ? "" : "s")…")
        Task { @MainActor in
            var applied = 0
            // Bounded fan-out; MusicBrainz calls queue on the shared throttle anyway.
            let maxConcurrent = min(4, jobs.count)
            var iterator = jobs.makeIterator()
            await withTaskGroup(of: (UUID, AlbumMatchOutcome).self) { group in
                func addNext() {
                    guard let job = iterator.next() else { return }
                    group.addTask { (job.albumID, await job.run()) }
                }
                for _ in 0..<maxConcurrent { addNext() }
                for await (id, outcome) in group {
                    if await applyOutcome(outcome, to: id) { applied += 1 }
                    addNext()
                }
            }
            let missed = total - applied
            showNotice("Added credits to \(applied) of \(total) album\(total == 1 ? "" : "s")."
                       + (missed > 0 ? " \(missed) need\(missed == 1 ? "s" : "") a match." : ""))
        }
    }

    /// Save a snapshot of the album's current metadata so a later change can be undone.
    /// Newest first; older entries drop off after a small cap to keep the library light.
    func recordHistory(_ summary: String, forAlbumAt i: Int) {
        let edit = AlbumEdit(date: Date(), summary: summary, snapshot: albums[i].metadata)
        albums[i].history.insert(edit, at: 0)
        if albums[i].history.count > 10 { albums[i].history.removeLast(albums[i].history.count - 10) }
    }

    /// Restore an earlier snapshot from the album's history (recording the current
    /// state first, so the revert itself can be undone).
    func revert(albumID: UUID, to editID: UUID) {
        guard let i = albums.firstIndex(where: { $0.id == albumID }),
              let edit = albums[i].history.first(where: { $0.id == editID }) else { return }
        recordHistory("Before revert", forAlbumAt: i)
        albums[i].metadata = edit.snapshot
        albums[i].history.removeAll { $0.id == editID }
        persist()
        // Re-fetch a remote cover if the restored state had no embedded artwork.
        if let art = albums[i].artworkURL, albums[i].artworkData == nil {
            Task { await self.cacheCover(art, for: albumID) }
        }
    }

    /// Restore a Bandcamp album's original title/artist/cover, clearing enrichment
    /// overrides. Works even with no edit history (the original is captured at sync).
    func resetToOriginal(albumID: UUID) {
        guard let i = albums.firstIndex(where: { $0.id == albumID }), albums[i].canResetToOriginal else { return }
        recordHistory("Reset to Bandcamp original", forAlbumAt: i)
        // Mutate a copy and assign once: each `albums[i].x =` re-sorted/re-indexed the library and
        // re-rendered every observer.
        var a = albums[i]
        if let t = a.origTitle { a.title = t }
        if let ar = a.origArtist { a.artist = ar }
        a.artworkURL = a.origArtworkURL
        a.artworkData = nil
        a.year = ""
        a.label = nil
        a.genre = nil
        a.credits = nil
        a.discogsReleaseID = nil
        a.musicbrainzID = nil
        albums[i] = a
        persist()
        if let art = albums[i].artworkURL {
            Task { await self.cacheCover(art, for: albumID) }
        }
    }

    /// Apply hand-typed metadata from the "Edit details" sheet, preserving credits/IDs.
    /// The sheet clears `artworkData` when the cover URL is changed, so a nil here with
    /// a URL means "fetch the new cover".
    func applyManualEdit(_ meta: AlbumMetadata, to albumID: UUID) {
        guard let i = albums.firstIndex(where: { $0.id == albumID }) else { return }
        recordHistory("Manual edit", forAlbumAt: i)
        albums[i].metadata = meta
        persist()
        if let art = meta.artworkURL, meta.artworkData == nil {
            Task { await self.cacheCover(art, for: albumID) }
        }
    }

    /// Cache per-track personnel so the credits panel doesn't refetch on every open.
    func cacheTrackCredits(albumID: UUID, key: String, credits: [Credit]) {
        guard !credits.isEmpty,
              let i = albums.firstIndex(where: { $0.id == albumID }) else { return }
        var map = albums[i].trackCredits ?? [:]
        map[key] = credits
        albums[i].trackCredits = map
        persist()
    }

    /// Cache per-track Genius credits across launches. An empty array is stored too — it means
    /// "resolved, no match", so we don't keep re-asking Genius for tracks that have nothing.
    /// Save several songs' Genius credits for one album in a single library write.
    func cacheGeniusCredits(albumID: UUID, merging found: [String: [GeniusCredit]]) {
        guard !found.isEmpty, let i = albums.firstIndex(where: { $0.id == albumID }) else { return }
        var a = albums[i]
        a.geniusCredits = (a.geniusCredits ?? [:]).merging(found) { _, new in new }
        albums[i] = a
        persist()
    }

    func cacheGeniusCredits(albumID: UUID, key: String, credits: [GeniusCredit]) {
        guard let i = albums.firstIndex(where: { $0.id == albumID }) else { return }
        var map = albums[i].geniusCredits ?? [:]
        map[key] = credits
        albums[i].geniusCredits = map
        persist()
    }

    /// Drop the cached Genius credits for an album so the next open re-fetches (the "refresh").
    func clearGeniusCredits(albumID: UUID) {
        guard let i = albums.firstIndex(where: { $0.id == albumID }) else { return }
        albums[i].geniusCredits = nil
        persist()
    }

    /// The best guess we can feed the lookup: explicit tags, else a cleaned filename.
    func seedQuery(for album: Album) -> (artist: String?, title: String) {
        if album.artist != "Unknown Artist" && !album.artist.isEmpty {
            return (album.artist, album.title)
        }
        let base = album.url?.deletingPathExtension().lastPathComponent ?? album.title
        return FilenameCleaner.parse(base)
    }

    /// An automatic match (import, "Fetch credits", multi-select "Find credits"). Always
    /// undoable. For imported albums it only fills blanks: the file's own title, artist and
    /// cover are never replaced, so a near-miss match can't rename the album.
    private func applyAutoMatch(_ meta: EnrichedMeta, to albumID: UUID) {
        guard let i = albums.firstIndex(where: { $0.id == albumID }) else { return }
        let name = meta.title.isEmpty ? "release" : meta.title
        let summary = "Auto-match \u{201C}\(name)\u{201D}"
        guard albums[i].source == .local else { applyMeta(meta, to: albumID, summary: summary); return }

        recordHistory(summary, forAlbumAt: i)
        var a = albums[i]
        if a.year.isEmpty, !meta.year.isEmpty { a.year = meta.year }
        if a.label == nil { a.label = meta.label }
        if a.genre?.isEmpty ?? true, let g = meta.genre, !g.isEmpty { a.genre = g }
        // Credits and the release ids travel together, so per-track credits keep resolving
        // against the release the album credits came from.
        if a.discogsReleaseID == nil && a.musicbrainzID == nil && (a.credits?.isEmpty ?? true) {
            if !meta.credits.isEmpty { a.credits = meta.credits }
            a.discogsReleaseID = meta.discogsReleaseID
            a.musicbrainzID = meta.musicbrainzID
        }
        // A cover only when the album has no image at all (see applyMeta for the dead-URL case).
        let fetchCover = a.artworkData == nil ? meta.artworkURL : nil
        if let art = fetchCover { a.artworkURL = art }
        albums[i] = a
        if let art = fetchCover { Task { await self.cacheCover(art, for: albumID) } }
        persist()
    }

    private func applyMeta(_ meta: EnrichedMeta, to albumID: UUID, summary: String) {
        guard let i = albums.firstIndex(where: { $0.id == albumID }) else { return }
        // Snapshot the pre-change metadata so the user can undo this match.
        recordHistory(summary, forAlbumAt: i)
        // One assignment (see resetToOriginal) instead of a library rebuild per field.
        var a = albums[i]
        if !meta.title.isEmpty { a.title = meta.title }
        if !meta.artist.isEmpty { a.artist = meta.artist }
        if !meta.year.isEmpty { a.year = meta.year }
        a.label = meta.label
        // Keep any existing genre (e.g. read from the file's own tags) when the web match has
        // none — otherwise an iTunes/tagless match would wipe it and re-lock mood radio.
        if let g = meta.genre, !g.isEmpty { a.genre = g }
        if !meta.credits.isEmpty { a.credits = meta.credits }
        a.discogsReleaseID = meta.discogsReleaseID
        a.musicbrainzID = meta.musicbrainzID
        // Only adopt the match's cover when the album has none — never replace an existing
        // one. Changing artwork is an explicit action (Edit details), not a side effect.
        // For local imports "has a cover" means real cached image data: a bare `artworkURL`
        // with no data is a pointer that never resolved (e.g. a dead Cover Art Archive link),
        // so we still let a re-enrich replace it rather than leaving the album blank.
        let hasCover = a.source == .local
            ? a.artworkData != nil
            : (a.artworkData != nil || a.artworkURL != nil)
        let fetchCover = !hasCover ? meta.artworkURL : nil
        if let art = fetchCover { a.artworkURL = art }
        albums[i] = a
        if let art = fetchCover { Task { await self.cacheCover(art, for: albumID) } }
        persist()
    }

    /// Download the cover so it persists offline and shows in the crate/grid.
    private func cacheCover(_ url: URL, for albumID: UUID) async {
        guard let (data, _) = try? await URLSession.shared.data(from: url),
              NSImage(data: data) != nil else { return }
        if let i = albums.firstIndex(where: { $0.id == albumID }) {
            albums[i].artworkData = data
            persist()
        }
    }
}

// MARK: - Matching v2: applying

extension AppState {

    /// Apply the matcher's decision. An exact or confident release goes through the auto path
    /// (fill blanks, undoable). Anything else marks an imported album "Needs match".
    /// Returns true when something was applied.
    @discardableResult
    func applyOutcome(_ outcome: AlbumMatchOutcome, to albumID: UUID) async -> Bool {
        if outcome.shouldApply, let r = outcome.release, let meta = await MetadataService().details(for: r) {
            applyAutoMatch(meta, to: albumID)
            setNeedsMatch(false, albumID)
            return true
        }
        if albums.first(where: { $0.id == albumID })?.source == .local { setNeedsMatch(true, albumID) }
        return false
    }

    private func setNeedsMatch(_ on: Bool, _ albumID: UUID) {
        guard let i = albums.firstIndex(where: { $0.id == albumID }), (albums[i].needsMatch ?? false) != on else { return }
        albums[i].needsMatch = on ? true : nil
        persist()
    }

    /// What a Fix Match pick replaces.
    struct MatchParts: OptionSet, Sendable {
        let rawValue: Int
        /// Title, artist and year.
        static let name = MatchParts(rawValue: 1)
        static let cover = MatchParts(rawValue: 2)
        /// Credits, label, genre and the release ids (per-track credits follow the release).
        static let credits = MatchParts(rawValue: 4)
    }

    /// The release the user picked in Fix Match. Replaces the chosen parts, records history.
    func applyPick(_ meta: EnrichedMeta, source: String, parts: MatchParts, to albumID: UUID) {
        guard let i = albums.firstIndex(where: { $0.id == albumID }), !parts.isEmpty else { return }
        let name = meta.title.isEmpty ? "release" : meta.title
        recordHistory("Matched \u{201C}\(name)\u{201D} · \(source)", forAlbumAt: i)
        var a = albums[i]
        if parts.contains(.name) {
            if !meta.title.isEmpty { a.title = meta.title }
            if !meta.artist.isEmpty { a.artist = meta.artist }
            if !meta.year.isEmpty { a.year = meta.year }
        }
        if parts.contains(.credits) {
            a.label = meta.label
            if let g = meta.genre, !g.isEmpty { a.genre = g }
            a.credits = meta.credits.isEmpty ? nil : meta.credits
            a.discogsReleaseID = meta.discogsReleaseID
            a.musicbrainzID = meta.musicbrainzID
            a.trackCredits = nil   // cached for the previous release
        }
        let fetchCover = parts.contains(.cover) ? meta.artworkURL : nil
        if let art = fetchCover { a.artworkURL = art; a.artworkData = nil }
        a.needsMatch = nil
        albums[i] = a
        if let art = fetchCover { Task { await self.cacheCover(art, for: albumID) } }
        persist()
    }
}
