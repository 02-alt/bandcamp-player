import SwiftUI
import CabinCore

/// "Fix Match": pick the release an album really is. Opens from the album's Needs Match tag,
/// Manage ▸ Fix Match…, and the Album Credits panel. Results come from MusicBrainz and Apple
/// Music (plus Discogs with the user's token), scored against the album's own tags, track count
/// and running time. Every change is recorded in the album's history, so it can be undone.
struct FixMatchSheet: View {
    let albumID: UUID
    @EnvironmentObject var state: AppState
    @Environment(\.palette) private var p
    @Environment(\.dismiss) private var dismiss

    @State private var query = ""
    @State private var options: [FixMatchOption] = []
    @State private var selected: FixMatchOption.ID?
    @State private var searching = false
    @State private var applying = false
    @State private var local: AlbumFingerprint?
    @State private var useName = true
    @State private var useCover = false
    @State private var useCredits = true

    private var album: Album? { state.album(id: albumID) }
    private var parts: AppState.MatchParts {
        var s: AppState.MatchParts = []
        if useName { s.insert(.name) }
        if useCover { s.insert(.cover) }
        if useCredits { s.insert(.credits) }
        return s
    }

    var body: some View {
        NavigationStack {
            List {
                if let album {
                    Section {
                        Text(summary(album)).font(.subheadline).foregroundStyle(.secondary)
                    }
                }
                Section {
                    ForEach(options) { o in
                        Button { selected = o.id } label: { FixMatchRow(option: o, selected: o.id == selected) }
                            .buttonStyle(.plain)
                            .accessibilityAddTraits(o.id == selected ? [.isSelected] : [])
                    }
                } header: {
                    if !options.isEmpty { Text("Results") }
                }
                Section {
                    Toggle("Name", isOn: $useName)
                    Toggle("Cover", isOn: $useCover)
                    Toggle("Credits", isOn: $useCredits)
                } header: {
                    Text("Replace")
                }
                if album?.canResetToFileTags == true {
                    Section {
                        Button("Reset to File Tags") {
                            state.resetToFileTags(albumID: albumID)
                            dismiss()
                        }
                    } footer: {
                        Text("Go back to the album\u{2019}s own tags and cover, and remove matched credits.")
                    }
                }
            }
            .overlay {
                if searching && options.isEmpty {
                    ProgressView()
                } else if !searching && options.isEmpty && !query.isEmpty {
                    ContentUnavailableView("No Results", systemImage: "magnifyingglass",
                                           description: Text("Try the artist and album name as they appear on the release."))
                }
            }
            .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: "Artist and album")
            .onSubmit(of: .search) { Task { await search() } }
            .navigationTitle("Fix Match")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    if applying {
                        ProgressView()
                    } else {
                        Button("Use Match") { Task { await apply() } }
                            .fontWeight(.semibold)
                            .disabled(selected == nil || parts.isEmpty)
                    }
                }
            }
        }
        .tint(p.text)
        .task { await start() }
    }

    private func summary(_ album: Album) -> String {
        var shape: [String] = []
        if let n = local?.trackCount { shape.append("\(n) track\(n == 1 ? "" : "s")") }
        if let d = local?.duration { shape.append("\(Int((d / 60).rounded())) min") }
        let what = "\u{201C}\(album.title)\u{201D}" + (shape.isEmpty ? "" : " (\(shape.joined(separator: ", ")))")
        return album.needsMatch == true
            ? "Cabin wasn\u{2019}t sure which release \(what) is, so nothing was changed. Pick the right one."
            : "Pick the release that matches \(what)."
    }

    // MARK: Actions

    private func start() async {
        guard let album else { return }
        let seed = state.seedQuery(for: album)
        query = [seed.artist, seed.title].compactMap { $0 }.joined(separator: " ")
        // A cover read from the files is the right one; one fetched by an earlier match may not be.
        useCover = album.source == .local && (album.artworkData == nil || album.artworkURL != nil)
        local = await state.matchFingerprint(for: album)
        await search()
    }

    private func search() async {
        let q = query.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { return }
        searching = true
        async let discogs = MetadataService().discogsCandidates(q)
        let scored = await ReleaseMatcher().candidates(query: q, local: local,
                                                       ids: album?.matchIDs ?? AlbumIdentifiers())
        options = scored.map(FixMatchOption.init(scored:)) + (await discogs).map(FixMatchOption.init(discogs:))
        // Preselect a close match; otherwise make the user choose.
        selected = scored.first.flatMap { $0.score.score >= MatchScore.suggest && local != nil ? $0.id : nil }
        searching = false
    }

    private func apply() async {
        guard let o = options.first(where: { $0.id == selected }), !parts.isEmpty, !applying else { return }
        applying = true
        let service = MetadataService()
        let meta: EnrichedMeta?
        switch o.pick {
        case .release(let r): meta = await service.details(for: r)
        case .discogs(let c): meta = await service.details(for: c)
        }
        applying = false
        guard let meta else { return }
        state.applyPick(meta, source: o.source, parts: parts, to: albumID)
        dismiss()
    }
}

/// One search result: what the user needs to recognise the right release.
struct FixMatchOption: Identifiable {
    enum Pick { case release(CatalogRelease), discogs(MatchCandidate) }
    let id: String
    let title: String
    let artist: String
    let year: String
    let trackCount: Int?
    let artworkURL: URL?
    let source: String
    let score: Double?
    let pick: Pick

    init(scored s: ScoredRelease) {
        let r = s.release
        id = r.id; title = r.title; artist = r.artist; year = r.year
        trackCount = r.trackCount; artworkURL = r.artworkURL
        source = r.source == .apple ? "Apple Music" : "MusicBrainz"
        score = s.score.score
        pick = .release(r)
    }

    init(discogs c: MatchCandidate) {
        id = "discogs:\(c.discogsReleaseID ?? 0):\(c.title)"; title = c.title; artist = c.artist; year = c.year
        trackCount = nil; artworkURL = c.artworkURL; source = "Discogs"; score = nil
        pick = .discogs(c)
    }

    var detail: String {
        var bits = [artist, year]
        if let n = trackCount { bits.append("\(n) track\(n == 1 ? "" : "s")") }
        return bits.filter { !$0.isEmpty }.joined(separator: " · ")
    }

    var confidence: String? {
        guard let score else { return nil }
        return score >= MatchScore.autoApply ? "Best match" : score >= MatchScore.suggest ? "Close match" : nil
    }
}

private struct FixMatchRow: View {
    let option: FixMatchOption
    let selected: Bool
    @Environment(\.palette) private var p

    var body: some View {
        HStack(spacing: Space.s3) {
            AsyncImage(url: option.artworkURL) { phase in
                if let img = phase.image {
                    img.resizable().scaledToFill()
                } else {
                    ZStack {
                        RoundedRectangle(cornerRadius: 6, style: .continuous).fill(p.text.opacity(0.06))
                        Image(systemName: "music.note").foregroundStyle(.tertiary)
                    }
                }
            }
            .frame(width: 48, height: 48)
            .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
            .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 2) {
                Text(option.title.isEmpty ? "Untitled" : option.title).font(.body.weight(.semibold)).lineLimit(2)
                Text(option.detail).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                HStack(spacing: 6) {
                    if let c = option.confidence { Text(c).fontWeight(.semibold) }
                    Text(option.source).foregroundStyle(.secondary)
                }
                .font(.caption)
            }
            Spacer(minLength: Space.s2)
            Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                .font(.title3)
                .foregroundStyle(selected ? AnyShapeStyle(p.text) : AnyShapeStyle(.tertiary))
                .accessibilityHidden(true)
        }
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }
}
