import SwiftUI
import UniformTypeIdentifiers

/// Per-album "Music credits" — label / year / genre and the Tidal-style personnel list.
/// Reads the *live* album from state so it updates as enrichment lands.
struct AlbumCreditsView: View {
    let albumID: UUID
    /// Read-only shows just the credit list (for the album page's "Credits" button); the editable
    /// mode — fetch / edit / reset / re-match — lives behind the right-click "Manage" menu.
    var readOnly = false
    @EnvironmentObject var state: AppState
    @Environment(\.palette) private var p
    @State private var loading = false
    @State private var matchShown = false
    @State private var editShown = false

    private var album: Album? { state.album(id: albumID) }

    var body: some View {
        if let album {
            VStack(alignment: .leading, spacing: Space.s3) {
                HStack {
                    Text("CREDITS").scaledFont(11, weight: .bold).kerning(1)
                        .foregroundStyle(p.muted2)
                    Spacer()
                    if !readOnly {
                        if album.canResetToOriginal {
                            pillButton("arrow.uturn.backward", "Reset to original") {
                                state.resetToOriginal(albumID: albumID)
                            }
                        }
                        pillButton("pencil", "Edit") { editShown = true }
                        pillButton("magnifyingglass", "Wrong album?") { matchShown = true }
                    }
                }

                // Label · Year · Genre
                let meta = [album.label, album.year.isEmpty ? nil : album.year, album.genre]
                    .compactMap { $0 }.filter { !$0.isEmpty }
                if !meta.isEmpty {
                    Text(meta.joined(separator: "  ·  "))
                        .scaledFont(13).foregroundStyle(p.muted)
                }

                if let credits = album.credits, !credits.isEmpty {
                    VStack(spacing: 0) {
                        ForEach(credits) { c in
                            HStack(alignment: .top, spacing: Space.s4) {
                                Text(c.role).scaledFont(13).foregroundStyle(p.muted2)
                                    .frame(width: 130, alignment: .leading)
                                Text(c.name).scaledFont(13, weight: .medium)
                                    .foregroundStyle(p.text)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }
                            .padding(.vertical, 6)
                            Divider().overlay(p.edgeSoft)
                        }
                    }
                } else if readOnly {
                    Text("No credits yet — add them from the album's right-click menu ▸ Manage ▸ Album credits.")
                        .scaledFont(13).foregroundStyle(p.muted)
                        .fixedSize(horizontal: false, vertical: true)
                } else {
                    // No credits yet — offer to fetch, and nudge toward a token for depth.
                    VStack(alignment: .leading, spacing: Space.s2) {
                        Button {
                            Task { loading = true; await state.enrich(albumID: albumID, force: true); loading = false }
                        } label: {
                            HStack(spacing: 6) {
                                if loading { OrbLoader(size: 64) }
                                else { Image(systemName: "sparkles").scaledFont(12) }
                                Text(loading ? "Looking up…" : "Fetch credits").scaledFont(13, weight: .bold)
                            }
                            #if os(macOS)
                            .foregroundStyle(p.accentInk)
                            .padding(.vertical, 9).padding(.horizontal, Space.s4)
                            .background(Capsule().fill(p.accent))
                            #endif
                        }
                        #if os(iOS)
                        .buttonStyle(.glassProminent).tint(p.text).foregroundStyle(p.accentInk)
                        #else
                        .buttonStyle(.soft)
                        #endif
                        .disabled(loading)

                        if MetadataPrefs.creditsSource == .discogs && MetadataPrefs.discogsToken == nil {
                            Text("Discogs needs a token — or switch Credits source to MusicBrainz (no account) in Settings.")
                                .scaledFont(11).foregroundStyle(p.muted2)
                        }
                    }
                }

                if !readOnly, !album.history.isEmpty {
                    historySection(album.history)
                }
            }
            .sheet(isPresented: $matchShown) {
                AlbumMatchSheet(albumID: albumID,
                                initialQuery: initialQuery(for: album))
                    .environment(\.palette, p)
                    .environmentObject(state)
            }
            .sheet(isPresented: $editShown) {
                EditDetailsSheet(albumID: albumID)
                    .environment(\.palette, p)
                    .environmentObject(state)
            }
        }
    }

    /// Reversible edit log — pick any entry to restore the album to that state.
    private func historySection(_ history: [AlbumEdit]) -> some View {
        VStack(alignment: .leading, spacing: Space.s3) {
            Divider().overlay(p.edgeSoft).padding(.vertical, Space.s2)
            Text("HISTORY").scaledFont(11, weight: .bold).kerning(1)
                .foregroundStyle(p.muted2)
            Text("Restore an earlier version if a match or edit went wrong.")
                .scaledFont(11).foregroundStyle(p.muted2)
            VStack(spacing: 0) {
                ForEach(history) { edit in
                    HStack(alignment: .top, spacing: Space.s3) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(edit.summary).scaledFont(12, weight: .medium)
                                .foregroundStyle(p.text).lineLimit(1)
                            Text("was: \(edit.snapshot.title) — \(edit.snapshot.artist)")
                                .scaledFont(11).foregroundStyle(p.muted2).lineLimit(1)
                        }
                        Spacer()
                        Button { state.revert(albumID: albumID, to: edit.id) } label: {
                            Text("Revert").scaledFont(12, weight: .semibold)
                                .foregroundStyle(p.text)
                                .padding(.vertical, 5).padding(.horizontal, Space.s3)
                                .background(Capsule().fill(p.glassFill))
                                .overlay(Capsule().strokeBorder(p.edgeSoft, lineWidth: 1))
                        }.buttonStyle(.soft)
                    }
                    .padding(.vertical, 7)
                    Divider().overlay(p.edgeSoft)
                }
            }
        }
    }

    private func pillButton(_ icon: String, _ title: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Image(systemName: icon).scaledFont(11, weight: .semibold)
                Text(title).scaledFont(12, weight: .semibold)
            }
            #if os(macOS)
            .foregroundStyle(p.muted)
            .padding(.vertical, 6).padding(.horizontal, Space.s3)
            .background(Capsule().fill(p.glassFill))
            .overlay(Capsule().strokeBorder(p.edgeSoft, lineWidth: 1))
            #endif
        }
        #if os(iOS)
        .buttonStyle(.glass).foregroundStyle(p.text).controlSize(.small)
        #else
        .buttonStyle(.soft)
        #endif
    }

    private func initialQuery(for album: Album) -> String {
        let seed = state.seedQuery(for: album)
        return [seed.artist, seed.title].compactMap { $0 }.joined(separator: " ")
    }
}

/// Hand-edit an album's core metadata — a manual fallback when no online match fits.
struct EditDetailsSheet: View {
    let albumID: UUID
    @EnvironmentObject var state: AppState
    @Environment(\.palette) private var p
    @Environment(\.dismiss) private var dismiss

    @State private var title = ""
    @State private var artist = ""
    @State private var year = ""
    @State private var label = ""
    @State private var genre = ""
    @State private var coverURL = ""
    @State private var pickedImageData: Data?
    @State private var pickingImage = false
    @State private var loaded = false

    private var album: Album? { state.album(id: albumID) }

    var body: some View {
        VStack(alignment: .leading, spacing: Space.s4) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Edit details").scaledFont(15, weight: .bold)
                    Text("Type the correct info by hand. Credits are kept as-is.")
                        .scaledFont(12).foregroundStyle(p.muted)
                }
                Spacer()
                Button("Cancel") { dismiss() }.buttonStyle(.soft).foregroundStyle(p.muted)
            }

            ScrollView {
                VStack(alignment: .leading, spacing: Space.s3) {
                    field("Title", text: $title)
                    field("Artist", text: $artist)
                    field("Year", text: $year)
                    field("Label", text: $label)
                    field("Genre", text: $genre)
                    field("Cover image URL", text: $coverURL)
                    HStack(spacing: Space.s3) {
                        Button { pickImage() } label: {
                            HStack(spacing: 6) {
                                Image(systemName: "photo").scaledFont(11, weight: .semibold)
                                Text("Choose image file…").scaledFont(12, weight: .semibold)
                            }
                            #if os(macOS)
                            .foregroundStyle(p.text)
                            .padding(.vertical, 7).padding(.horizontal, Space.s3)
                            .background(Capsule().fill(p.glassFill))
                            .overlay(Capsule().strokeBorder(p.edgeSoft, lineWidth: 1))
                            #endif
                        }
                        #if os(iOS)
                        .buttonStyle(.glass).foregroundStyle(p.text)
                        #else
                        .buttonStyle(.soft)
                        #endif
                        if pickedImageData != nil {
                            HStack(spacing: 5) {
                                Image(systemName: "checkmark.circle.fill").foregroundStyle(p.text)
                                Text("New image selected").scaledFont(11).foregroundStyle(p.muted)
                            }
                        }
                    }
                    Text("Paste an image URL or choose a file to replace the cover. Otherwise it stays as-is.")
                        .scaledFont(11).foregroundStyle(p.muted2)
                }
            }.scrollIndicators(.hidden)

            Button { save() } label: {
                Text("Save changes").scaledFont(13, weight: .bold)
                    .frame(maxWidth: .infinity)
                    #if os(macOS)
                    .foregroundStyle(p.accentInk)
                    .padding(.vertical, 10)
                    .background(Capsule().fill(p.accent))
                    #endif
            }
            #if os(iOS)
            .buttonStyle(.glassProminent).tint(p.text).foregroundStyle(p.accentInk)
            .controlSize(.large)
            #else
            .buttonStyle(.soft)
            #endif
            .disabled(title.trimmingCharacters(in: .whitespaces).isEmpty)
        }
        .padding(Space.s5)
        .macFrame(width: 440, height: 520)
        .background(p.page)
        .onAppear(perform: prime)
        .fileImporter(isPresented: $pickingImage, allowedContentTypes: [.image]) { result in
            guard case let .success(url) = result else { return }
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            if let data = try? Data(contentsOf: url) { pickedImageData = data }
        }
    }

    private func field(_ label: String, text: Binding<String>) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label.uppercased()).scaledFont(11, weight: .bold).kerning(0.8)
                .foregroundStyle(p.muted2)
            TextField(label, text: text)
                .textFieldStyle(.plain)
                .scaledFont(14)
                .padding(.vertical, 9).padding(.horizontal, Space.s3)
                .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(p.glassFill))
                .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(p.edgeSoft, lineWidth: 1))
        }
    }

    /// Populate the fields from the album once (guarded so edits aren't overwritten).
    private func prime() {
        guard !loaded, let a = album else { return }
        title = a.title; artist = a.artist; year = a.year
        label = a.label ?? ""; genre = a.genre ?? ""
        coverURL = a.artworkURL?.absoluteString ?? ""
        loaded = true
    }

    private func save() {
        guard var meta = album?.metadata else { return }
        meta.title = title.trimmingCharacters(in: .whitespaces)
        meta.artist = artist.trimmingCharacters(in: .whitespaces)
        meta.year = year.trimmingCharacters(in: .whitespaces)
        meta.label = label.trimmingCharacters(in: .whitespaces).nilIfEmpty
        meta.genre = genre.trimmingCharacters(in: .whitespaces).nilIfEmpty
        if let picked = pickedImageData {
            // A chosen file wins — embed it directly (shows instantly, no download).
            meta.artworkData = picked
        } else {
            // Else, if the cover URL changed, clear the cache so the new one is fetched.
            let newCover = coverURL.trimmingCharacters(in: .whitespaces)
            if newCover != (album?.artworkURL?.absoluteString ?? "") {
                meta.artworkURL = newCover.isEmpty ? nil : URL(string: newCover)
                meta.artworkData = nil
            }
        }
        state.applyManualEdit(meta, to: albumID)
        dismiss()
    }

    private func pickImage() { pickingImage = true }
}

private extension String {
    var nilIfEmpty: String? { isEmpty ? nil : self }
}

/// Album-level credits in a sheet, opened by the "Credits" button.
struct CreditsSheet: View {
    let albumID: UUID
    var readOnly = false
    @EnvironmentObject var state: AppState
    @Environment(\.palette) private var p
    @Environment(\.dismiss) private var dismiss

    private var album: Album? { state.album(id: albumID) }

    var body: some View {
        VStack(alignment: .leading, spacing: Space.s4) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(album?.title ?? "Credits").scaledFont(16, weight: .bold).lineLimit(1)
                    Text(readOnly ? "Album credits" : "Edit album credits").scaledFont(12).foregroundStyle(p.muted)
                }
                Spacer()
                Button("Done") { dismiss() }.buttonStyle(.soft).foregroundStyle(p.muted)
            }
            ScrollView {
                if readOnly {
                    // The full picture: enrichment credits (if any), the album's Bandcamp credits,
                    // and the per-track Genius credits aggregated across the whole album.
                    AlbumAllCreditsView(albumID: albumID)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, Space.s2)
                } else {
                    AlbumCreditsView(albumID: albumID, readOnly: false)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        // Inset the content so hover-scaled buttons at the edges aren't clipped
                        // flat by the ScrollView's bounds. The header matches this inset above.
                        .padding(.horizontal, Space.s2)
                }
            }.scrollIndicators(.hidden)
        }
        .padding(Space.s5)
        .macFrame(width: 480, height: 560)
        .background(p.page)
    }
}

/// Read-only "all credits" for an album — the enrichment personnel, the artist's own Bandcamp
/// credits, and the per-track Genius credits gathered across every track, so you don't have to
/// right-click each one. Editing/fetch/reset lives in the right-click "Manage" menu.
struct AlbumAllCreditsView: View {
    let albumID: UUID
    @EnvironmentObject var state: AppState
    @Environment(\.palette) private var p

    @State private var tracks: [Track] = []
    @State private var genius: [UUID: [GeniusCredit]] = [:]   // track.id → its Genius credits
    @State private var loading = true

    private var album: Album? { state.album(id: albumID) }
    private var anyGenius: Bool { genius.values.contains { !$0.isEmpty } }

    var body: some View {
        VStack(alignment: .leading, spacing: Space.s7) {
            if let album {
                if !loading, (album.geniusCredits?.isEmpty == false) {
                    HStack {
                        Spacer()
                        Button { Task { await refresh() } } label: {
                            HStack(spacing: 5) {
                                Image(systemName: "arrow.clockwise").scaledFont(11)
                                Text("Refresh").scaledFont(12, weight: .medium)
                            }
                            .foregroundStyle(p.muted2)
                        }
                        .buttonStyle(.plain).help("Re-fetch credits from Genius")
                    }
                }
                // Album-wide personnel (enrichment) as its own group.
                if let credits = album.credits, !credits.isEmpty {
                    trackGroup(number: nil, title: "Album", artist: nil,
                               rows: credits.map { (role: $0.role, names: [$0.name]) })
                }
                // The artist's own free-form Bandcamp credits block.
                if let bc = album.bcCredits, !bc.isEmpty {
                    VStack(alignment: .leading, spacing: Space.s3) {
                        trackHeader(number: nil, title: "From the artist", artist: nil)
                        Text(bc).scaledFont(13).foregroundStyle(p.muted)
                            .frame(maxWidth: .infinity, alignment: .leading).textSelection(.enabled)
                        #if os(iOS)
                        // The people in the artist's own credits who have a profile, as links.
                        let people = Array(Set(CreditNames.parseBandcamp(bc).map(\.name)))
                            .filter { CreditIndex.shared.profile(for: $0) != nil }.sorted()
                        ForEach(people, id: \.self) { CreditName(name: $0, alignment: .leading) }
                        #endif
                    }
                }
                // Per-track credits — Tidal-style: role left, names stacked and right-aligned.
                ForEach(Array(tracks.enumerated()), id: \.element.id) { i, t in
                    if let cr = genius[t.id], !cr.isEmpty {
                        trackGroup(number: i + 1, title: t.title, artist: t.artist,
                                   rows: cr.map { (role: $0.role, names: splitNames($0.names)) })
                    }
                }
                if loading {
                    HStack(spacing: Space.s2) {
                        OrbLoader(size: 16)
                        Text("Gathering credits…").scaledFont(12).foregroundStyle(p.muted2)
                    }
                    .padding(.top, Space.s2)
                } else if (album.credits?.isEmpty != false), (album.bcCredits?.isEmpty != false), !anyGenius {
                    Text("No credits found for this album — try the right-click menu ▸ Manage ▸ Album credits to fetch them.")
                        .scaledFont(13).foregroundStyle(p.muted)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .task { await load() }
    }

    /// One track's block: a header, then its role → names rows.
    private func trackGroup(number: Int?, title: String, artist: String?,
                            rows: [(role: String, names: [String])]) -> some View {
        VStack(alignment: .leading, spacing: Space.s5) {
            trackHeader(number: number, title: title, artist: artist)
            VStack(alignment: .leading, spacing: Space.s5) {
                ForEach(Array(rows.enumerated()), id: \.offset) { _, r in
                    HStack(alignment: .top, spacing: Space.s5) {
                        Text(r.role).scaledFont(13).foregroundStyle(p.muted2)
                        Spacer(minLength: Space.s4)
                        VStack(alignment: .trailing, spacing: 4) {
                            ForEach(Array(r.names.enumerated()), id: \.offset) { _, name in
                                #if os(iOS)
                                CreditName(name: name)   // a link when they have a credit profile
                                #else
                                Text(name).scaledFont(15, weight: .medium).foregroundStyle(p.text)
                                    .multilineTextAlignment(.trailing)
                                #endif
                            }
                        }
                    }
                }
            }
        }
    }

    private func trackHeader(number: Int?, title: String, artist: String?) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: Space.s3) {
            if let number {
                Text("\(number)").scaledFont(13, design: .monospaced).foregroundStyle(p.muted2)
                    .frame(minWidth: 18, alignment: .leading)
            }
            VStack(alignment: .leading, spacing: 1) {
                Text(title).scaledFont(15, weight: .bold).foregroundStyle(p.text).lineLimit(2)
                if let artist { Text(artist).scaledFont(12).foregroundStyle(p.muted).lineLimit(1) }
            }
            Spacer(minLength: 0)
        }
    }

    private func splitNames(_ joined: String) -> [String] {
        joined.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }

    private func load() async {
        loading = true
        guard let album else { loading = false; return }
        tracks = await state.resolveTracks(for: album)
        for t in tracks {
            let key = t.title.lowercased()
            // Persisted cache first (survives relaunch; an empty entry = known "no match").
            if let saved = state.album(id: albumID)?.geniusCredits?[key] {
                if !saved.isEmpty { genius[t.id] = saved }
                continue
            }
            let c = await GeniusService.credits(artist: t.artist, title: t.title, album: album.title) ?? []
            state.cacheGeniusCredits(albumID: albumID, key: key, credits: c)
            if !c.isEmpty { genius[t.id] = c }   // pops in as each track resolves
        }
        loading = false
    }

    private func refresh() async {
        state.clearGeniusCredits(albumID: albumID)
        genius = [:]
        await load()
    }
}

/// Per-track personnel (producer, vocals, …), opened by right-clicking a track.
struct TrackCreditsSheet: View {
    let albumID: UUID
    let title: String
    let index: Int
    /// The album's track count, so per-track credits only fall back to position on a same-length release.
    var trackCount: Int? = nil
    @EnvironmentObject var state: AppState
    @Environment(\.palette) private var p
    @Environment(\.dismiss) private var dismiss

    @State private var credits: [Credit] = []
    @State private var loading = true

    private var album: Album? { state.album(id: albumID) }

    var body: some View {
        VStack(alignment: .leading, spacing: Space.s4) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).scaledFont(16, weight: .bold).lineLimit(1)
                    Text("Track credits").scaledFont(12).foregroundStyle(p.muted)
                }
                Spacer()
                Button("Done") { dismiss() }.buttonStyle(.soft).foregroundStyle(p.muted)
            }
            content
        }
        .padding(Space.s5)
        .macFrame(width: 440, height: 480)
        .background(p.page)
        .task { await load() }
    }

    @ViewBuilder private var content: some View {
        if loading {
            VStack(spacing: Space.s3) {
                OrbLoader(size: 64)
                Text("Loading credits…").scaledFont(13).foregroundStyle(p.muted)
            }.frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if !credits.isEmpty {
            ScrollView { creditRows(credits) }.scrollIndicators(.hidden)
        } else if album?.discogsReleaseID == nil && album?.musicbrainzID == nil {
            emptyState("No per-track credits yet.",
                       hint: "Open the album\u{2019}s Credits and use \u{201C}Wrong album?\u{201D} to match it, or pick a Credits source in Settings.")
        } else if let alb = album?.credits, !alb.isEmpty {
            VStack(alignment: .leading, spacing: Space.s2) {
                Text("No track-specific credits — showing album credits.")
                    .scaledFont(12).foregroundStyle(p.muted2)
                ScrollView { creditRows(alb) }.scrollIndicators(.hidden)
            }
        } else {
            emptyState("No credits found for this track.", hint: nil)
        }
    }

    private func creditRows(_ list: [Credit]) -> some View {
        VStack(spacing: 0) {
            ForEach(list) { c in
                HStack(alignment: .top, spacing: Space.s4) {
                    Text(c.role).scaledFont(13).foregroundStyle(p.muted2)
                        .frame(width: 130, alignment: .leading)
                    Text(c.name).scaledFont(13, weight: .medium).foregroundStyle(p.text)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .padding(.vertical, 6)
                Divider().overlay(p.edgeSoft)
            }
        }
    }

    private func emptyState(_ title: String, hint: String?) -> some View {
        VStack(spacing: Space.s2) {
            Text(title).scaledFont(13).foregroundStyle(p.muted)
            if let hint { Text(hint).scaledFont(11).foregroundStyle(p.muted2).multilineTextAlignment(.center) }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(.horizontal, Space.s5)
    }

    private var cacheKey: String { "\(index)|\(title)" }

    private func load() async {
        // Use the saved credits if we've fetched them before — no network, survives relaunch.
        if let cached = album?.trackCredits?[cacheKey], !cached.isEmpty {
            credits = cached
            loading = false
            return
        }
        loading = true
        if let album {
            let fetched = await MetadataService().trackCredits(for: album, index: index, title: title, trackCount: trackCount)
            credits = fetched
            state.cacheTrackCredits(albumID: albumID, key: cacheKey, credits: fetched)
        }
        loading = false
    }
}

/// Manual matcher: search Discogs/iTunes and pick the correct release.
struct AlbumMatchSheet: View {
    let albumID: UUID
    @EnvironmentObject var state: AppState
    @Environment(\.palette) private var p
    @Environment(\.dismiss) private var dismiss

    @State private var query: String
    @State private var results: [MatchCandidate] = []
    @State private var loading = false
    @State private var applyingID: UUID?

    init(albumID: UUID, initialQuery: String) {
        self.albumID = albumID
        _query = State(initialValue: initialQuery)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Space.s4) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Find the right album").scaledFont(15, weight: .bold)
                    Text("Search Discogs & iTunes, then pick the correct release.")
                        .scaledFont(12).foregroundStyle(p.muted)
                }
                Spacer()
                Button("Done") { dismiss() }.buttonStyle(.soft).foregroundStyle(p.muted)
            }

            HStack(spacing: Space.s2) {
                TextField("Artist – Album", text: $query)
                    .textFieldStyle(.plain)
                    .scaledFont(14)
                    .padding(.vertical, 9).padding(.horizontal, Space.s3)
                    .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(p.glassFill))
                    .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(p.edgeSoft, lineWidth: 1))
                    .onSubmit { search() }
                Button { search() } label: {
                    Text("Search").scaledFont(13, weight: .bold)
                        .foregroundStyle(p.accentInk)
                        .padding(.vertical, 9).padding(.horizontal, Space.s4)
                        .background(Capsule().fill(p.accent))
                }.buttonStyle(.soft)
            }

            if loading {
                OrbLoadingRow(text: "Searching…", size: 64)
            } else if results.isEmpty {
                Text("No results yet — try refining the search.")
                    .scaledFont(13).foregroundStyle(p.muted2)
                    .frame(maxWidth: .infinity, minHeight: 120)
            } else {
                ScrollView {
                    VStack(spacing: Space.s2) {
                        ForEach(results) { c in resultRow(c) }
                    }
                }.scrollIndicators(.hidden)
            }
        }
        .padding(Space.s5)
        .macFrame(width: 460, height: 520)
        .background(p.page)
        .task { if results.isEmpty { search() } }
    }

    private func resultRow(_ c: MatchCandidate) -> some View {
        Button {
            applyingID = c.id
            Task {
                await state.applyCandidate(c, to: albumID)
                applyingID = nil
                dismiss()
            }
        } label: {
            HStack(spacing: Space.s3) {
                AsyncImage(url: c.artworkURL) { img in
                    img.resizable().scaledToFill()
                } placeholder: {
                    RoundedRectangle(cornerRadius: 6).fill(p.glassFill)
                }
                .frame(width: 46, height: 46)
                .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))

                VStack(alignment: .leading, spacing: 2) {
                    Text(c.title.isEmpty ? "Unknown" : c.title)
                        .scaledFont(13, weight: .semibold).lineLimit(1)
                    Text(c.subtitle).scaledFont(12).foregroundStyle(p.muted).lineLimit(1)
                }
                Spacer()
                if applyingID == c.id { OrbLoader(size: 64) }
            }
            .padding(Space.s2)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
            .hoverHighlight(cornerRadius: 10)
        }
        .buttonStyle(.soft(hover: 1.0, press: Press.surface, brighten: 0))
    }

    private func search() {
        let q = query.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { return }
        loading = true
        Task {
            let artist = state.album(id: albumID).flatMap { state.seedQuery(for: $0).artist }
            let found = await MetadataService().candidates(query: q, artist: artist)
            results = found
            loading = false
        }
    }
}
