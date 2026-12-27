import SwiftUI
import CabinCore

/// "Fix Match": pick the release an album really is. Opens from the album's Needs Match tag,
/// Manage ▸ Fix Match…, and the Album Credits panel. Results come from MusicBrainz and iTunes
/// (plus Discogs with the user's token), scored against the album's own tags, track count and
/// running time. Every change is recorded in the album's history, so it can be undone.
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

    private var album: Album? { state.albums.first { $0.id == albumID } }
    private var parts: AppState.MatchParts {
        var s: AppState.MatchParts = []
        if useName { s.insert(.name) }
        if useCover { s.insert(.cover) }
        if useCredits { s.insert(.credits) }
        return s
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header.padding([.horizontal, .top], Space.s5).padding(.bottom, Space.s3)
            searchField.padding(.horizontal, Space.s5).padding(.bottom, Space.s3)
            results
            Divider()
            footer.padding(Space.s4)
        }
        .frame(width: 560, height: 580)
        .tint(p.text)
        .task { await start() }
    }

    // MARK: Parts

    private var header: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Fix Match").font(.headline)
            if let album {
                Text(summary(album)).font(.subheadline).foregroundStyle(.secondary)
                    .lineLimit(2).fixedSize(horizontal: false, vertical: true)
            }
        }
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

    private var searchField: some View {
        HStack(spacing: Space.s2) {
            TextField("Artist and album", text: $query)
                .textFieldStyle(.roundedBorder)
                .onSubmit { Task { await search() } }
            Button("Search") { Task { await search() } }
                .disabled(query.trimmingCharacters(in: .whitespaces).isEmpty || searching)
        }
    }

    private var results: some View {
        List {
            ForEach(options) { o in
                FixMatchRow(option: o, selected: o.id == selected)
                    .contentShape(Rectangle())
                    .onTapGesture { selected = o.id }
                    .simultaneousGesture(TapGesture(count: 2).onEnded { selected = o.id; Task { await apply() } })
                    .listRowBackground(o.id == selected ? p.text.opacity(0.10) : Color.clear)
                    .accessibilityAddTraits(o.id == selected ? [.isButton, .isSelected] : .isButton)
                    .accessibilityAction { selected = o.id }
            }
        }
        .listStyle(.inset)
        .scrollContentBackground(.hidden)
        .overlay {
            if searching {
                ProgressView().controlSize(.small)
            } else if options.isEmpty {
                ContentUnavailableView("No Results", systemImage: "magnifyingglass",
                                       description: Text("Try the artist and album name as they appear on the release."))
            }
        }
    }

    private var footer: some View {
        VStack(alignment: .leading, spacing: Space.s3) {
            HStack(spacing: Space.s4) {
                Text("Replace:").foregroundStyle(.secondary)
                Toggle("Name", isOn: $useName)
                Toggle("Cover", isOn: $useCover)
                Toggle("Credits", isOn: $useCredits)
            }
            .toggleStyle(.checkbox)
            HStack(spacing: Space.s2) {
                if album?.canResetToFileTags == true {
                    Button("Reset to File Tags") {
                        state.resetToFileTags(albumID: albumID)
                        dismiss()
                    }
                    .help("Go back to the album\u{2019}s own tags and cover, and remove matched credits")
                }
                Spacer()
                if applying { ProgressView().controlSize(.small) }
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Use Match") { Task { await apply() } }
                    .keyboardShortcut(.defaultAction)
                    .modifier(GlassButton(prominent: true))
                    .disabled(selected == nil || parts.isEmpty || applying)
            }
        }
    }

    // MARK: Actions

    private func start() async {
        guard let album else { return }
        let seed = state.seedQuery(for: album)
        query = [seed.artist, seed.title].compactMap { $0 }.joined(separator: " ")
        // A cover read from the files is the right one; one fetched by an earlier match may not be.
        useCover = album.artworkData == nil || album.artworkURL != nil
        if album.source == .bandcamp { useCover = false }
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
        var out = scored.map(FixMatchOption.init(scored:))
        out += (await discogs).map(FixMatchOption.init(discogs:))
        options = out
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
                        RoundedRectangle(cornerRadius: Radius.thumb, style: .continuous).fill(p.text.opacity(0.06))
                        Image(systemName: "music.note").foregroundStyle(.tertiary)
                    }
                }
            }
            .frame(width: 44, height: 44)
            .clipShape(RoundedRectangle(cornerRadius: Radius.thumb, style: .continuous))
            .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 2) {
                Text(option.title.isEmpty ? "Untitled" : option.title).fontWeight(.semibold).lineLimit(1)
                Text(option.detail).font(.callout).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: Space.s2)
            VStack(alignment: .trailing, spacing: 2) {
                if let c = option.confidence { Text(c).font(.caption.weight(.semibold)) }
                Text(option.source).font(.caption).foregroundStyle(.secondary)
            }
            Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                .foregroundStyle(selected ? AnyShapeStyle(p.text) : AnyShapeStyle(.tertiary))
                .accessibilityHidden(true)
        }
        .padding(.vertical, 3)
        .accessibilityElement(children: .combine)
    }
}
