import SwiftUI
#if os(iOS)
import Network
import SafariServices
#endif

// MARK: - Model
//
// Ported from the Mac app (CreditPeople.swift on macos---yoin): everyone credited across your
// library, so a credited name can open a page of everything they worked on that you own.

/// One credit a person holds in the library: a role on a song (or on the whole album when the
/// source isn't per-track, e.g. the artist's Bandcamp credits).
struct PersonCredit: Hashable, Sendable {
    let albumID: UUID
    /// Song title (lowercased), or nil for an album-wide credit.
    let track: String?
    let role: String
}

/// Everyone credited across the library, keyed by a normalised name.
struct CreditPerson: Identifiable, Sendable {
    let key: String
    var name: String
    var credits: [PersonCredit]
    var id: String { key }

    /// Distinct songs (album-wide credits count once per album).
    var songCount: Int { Set(credits.map { "\($0.albumID)|\($0.track ?? "")" }).count }
    var albumIDs: [UUID] {
        var seen = Set<UUID>(), out: [UUID] = []
        for c in credits where seen.insert(c.albumID).inserted { out.append(c.albumID) }
        return out
    }
    /// Most frequent roles first.
    var topRoles: [String] {
        var counts: [String: Int] = [:]
        for c in credits { counts[c.role, default: 0] += 1 }
        return counts.sorted { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key }.map(\.key)
    }
}

/// Name handling shared by the index and the views.
enum CreditNames {
    /// Normalised identity: case/diacritic-folded, Discogs "(2)" suffixes dropped, spaces collapsed.
    static func key(_ name: String) -> String {
        var s = name.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
        s = s.replacingOccurrences(of: #"\s*\(\d+\)$"#, with: "", options: .regularExpression)
        s = s.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
        return s.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Split a joined list ("A, B & C") into names.
    static func split(_ joined: String) -> [String] {
        joined.replacingOccurrences(of: " & ", with: ", ")
            .replacingOccurrences(of: " and ", with: ", ")
            .split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }

    private static let companyRoles = ["label", "copyright", "phonographic", "distribut", "publish",
                                       "marketing", "management", "a&r administration", "licens"]
    private static let companyWords = ["records", "recordings", "music group", "entertainment", " ltd",
                                       " llc", " inc", "gmbh", "publishing", "music publishing", "label",
                                       " studios", " studio", "mastering", "productions"]

    /// Labels, publishers and other companies don't get a profile — they're not collaborators.
    static func isCompany(role: String, name: String) -> Bool {
        let r = role.lowercased(), n = " " + name.lowercased()
        return companyRoles.contains { r.contains($0) } || companyWords.contains { n.contains($0) }
            || n.contains("℗") || n.contains("©")
    }

    /// People out of the artist's free-text Bandcamp credits. Only the common, unambiguous shapes:
    /// "Role: Name, Name" and "Role by Name (at Place)". Lines that don't match are skipped.
    static func parseBandcamp(_ text: String) -> [(role: String, name: String)] {
        var out: [(String, String)] = []
        for raw in text.components(separatedBy: .newlines) {
            let line = raw.trimmingCharacters(in: .whitespaces).trimmingCharacters(in: CharacterSet(charactersIn: ".;"))
            guard !line.isEmpty, line.count < 160 else { continue }
            var role: String?, names: String?
            if let r = line.range(of: " by:? ", options: [.regularExpression, .caseInsensitive]) {
                role = String(line[..<r.lowerBound]); names = String(line[r.upperBound...])
            } else if let c = line.firstIndex(of: ":") {
                role = String(line[..<c]); names = String(line[line.index(after: c)...])
            }
            guard var role = role?.trimmingCharacters(in: .whitespaces), let names,
                  !role.isEmpty, role.count <= 50, role.rangeOfCharacter(from: .decimalDigits) == nil else { continue }
            role = role.prefix(1).uppercased() + role.dropFirst()
            // Drop trailing places / platforms: "Bo Kondren at Calyx Mastering, Berlin".
            let cleaned = names.replacingOccurrences(of: #"\s+(at|on|for|in|with|@)\s.*$"#, with: "",
                                                     options: [.regularExpression, .caseInsensitive])
            for n in split(cleaned) where looksLikeName(n) { out.append((role, n)) }
        }
        return out
    }

    private static func looksLikeName(_ s: String) -> Bool {
        let words = s.split(separator: " ")
        guard (1...4).contains(words.count), s.count <= 40,
              s.rangeOfCharacter(from: .decimalDigits) == nil,
              s.first?.isLetter == true else { return false }
        return !["the", "a", "an"].contains(s.lowercased())
    }

    static func initials(_ name: String) -> String {
        name.split(separator: " ").prefix(2).compactMap { $0.first.map(String.init) }.joined().uppercased()
    }
}

// MARK: - Index

/// Everyone credited across the owned library, rebuilt off the main thread whenever the library
/// changes. Separate from AppState so only views that show credit names observe it.
@MainActor
final class CreditIndex: ObservableObject {
    static let shared = CreditIndex()

    @Published private(set) var people: [String: CreditPerson] = [:]
    /// Library artists (normalised) — for "also an artist" links.
    private(set) var artistKeys: [String: String] = [:]   // key → display name
    /// Album artist per album (normalised), to separate someone's own records from guest credits.
    private(set) var albumArtistKey: [UUID: String] = [:]
    private var generation = 0
    private var pending: Task<Void, Never>?

    /// A person's credits on *other* artists' records (their own albums live on the artist page).
    func guestCredits(_ p: CreditPerson) -> [PersonCredit] {
        p.credits.filter { albumArtistKey[$0.albumID].map { !artistMatches($0, p.key) } ?? true }
    }
    private func artistMatches(_ albumArtist: String, _ person: String) -> Bool {
        albumArtist == person || albumArtist.components(separatedBy: ", ").contains(person)
    }

    /// The person behind a credited name when they're worth a profile: credited on 2+ songs of
    /// other artists' records in the library.
    func profile(for name: String) -> CreditPerson? {
        guard let p = people[CreditNames.key(name)] else { return nil }
        let guest = guestCredits(p)
        return Set(guest.map { "\($0.albumID)|\($0.track ?? "")" }).count >= 2 ? p : nil
    }

    func artistName(for key: String) -> String? { artistKeys[key] }

    /// People with a profile whose name contains `query` (search).
    func search(_ query: String, limit: Int = 6) -> [CreditPerson] {
        let q = CreditNames.key(query)
        guard q.count >= 2 else { return [] }
        return people.values
            .filter { $0.key.contains(q) && profile(for: $0.name) != nil }
            .sorted { $0.songCount != $1.songCount ? $0.songCount > $1.songCount : $0.name < $1.name }
            .prefix(limit).map { $0 }
    }

    /// The people who share the most songs with `p`.
    func collaborators(of p: CreditPerson, limit: Int = 12) -> [(person: CreditPerson, shared: Int)] {
        let mine = Set(p.credits.map { "\($0.albumID)|\($0.track ?? "")" })
        var counts: [String: Int] = [:]
        for (k, other) in people where k != p.key {
            let n = Set(other.credits.map { "\($0.albumID)|\($0.track ?? "")" }).intersection(mine).count
            if n > 0 { counts[k] = n }
        }
        return counts.sorted { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key }
            .prefix(limit).compactMap { k, n in people[k].map { ($0, n) } }
    }

    private struct Snapshot: Sendable {
        let id: UUID, artist: String
        let genius: [String: [GeniusCredit]]
        let track: [String: [Credit]]
        let album: [Credit]
        let bandcamp: String?
    }

    /// Coalesced rebuild: the library changes in bursts (a sync, an enrichment pass) — wait for it
    /// to settle, then build once off the main thread.
    func scheduleRebuild(from albums: [Album]) {
        pending?.cancel()
        let snaps = albums.map {
            Snapshot(id: $0.id, artist: $0.artist, genius: $0.geniusCredits ?? [:], track: $0.trackCredits ?? [:],
                     album: $0.credits ?? [], bandcamp: $0.bcCredits)
        }
        generation += 1
        let gen = generation
        pending = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 600_000_000)
            guard !Task.isCancelled else { return }
            let built = await Task.detached(priority: .utility) { Self.build(snaps) }.value
            guard let self, gen == self.generation else { return }
            self.artistKeys = built.artists
            self.albumArtistKey = built.albumArtist
            self.people = built.people
        }
    }

    nonisolated private static func build(_ snaps: [Snapshot])
        -> (people: [String: CreditPerson], artists: [String: String], albumArtist: [UUID: String]) {
        var people: [String: CreditPerson] = [:]
        var nameVotes: [String: [String: Int]] = [:]
        var artists: [String: String] = [:], albumArtist: [UUID: String] = [:]
        func add(_ name: String, _ role: String, _ album: UUID, _ track: String?) {
            let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty, !CreditNames.isCompany(role: role, name: name) else { return }
            let k = CreditNames.key(name)
            guard !k.isEmpty else { return }
            let c = PersonCredit(albumID: album, track: track, role: role)
            people[k, default: CreditPerson(key: k, name: name, credits: [])].credits.append(c)
            nameVotes[k, default: [:]][name, default: 0] += 1
        }
        for s in snaps {
            let ak = CreditNames.key(s.artist)
            albumArtist[s.id] = ak
            for part in CreditNames.split(s.artist) { artists[CreditNames.key(part)] = part }
            artists[ak] = s.artist
            for (title, list) in s.genius {
                for g in list { for n in CreditNames.split(g.names) { add(n, g.role, s.id, title.lowercased()) } }
            }
            for (key, list) in s.track {
                let title = key.split(separator: "|", maxSplits: 1).last.map(String.init) ?? key
                for c in list { add(c.name, c.role, s.id, title.lowercased()) }
            }
            for c in s.album { add(c.name, c.role, s.id, nil) }
            if let bc = s.bandcamp { for (r, n) in CreditNames.parseBandcamp(bc) { add(n, r, s.id, nil) } }
        }
        // De-duplicate identical credits and settle on the most common spelling.
        for (k, var p) in people {
            var seen = Set<PersonCredit>()
            p.credits = p.credits.filter { seen.insert($0).inserted }
            if let best = nameVotes[k]?.max(by: { $0.value < $1.value })?.key { p.name = best }
            people[k] = p
        }
        return (people, artists, albumArtist)
    }
}

#if os(iOS)
// MARK: - Background fill-in (iOS)

/// Fills in missing credits for the library, slowly, once: each Bandcamp album's own credits
/// (from its page) and — with a Genius token — per-song Genius credits. iPhone rules: only while
/// the app is open, never in Low Power Mode, and on Wi-Fi unless cellular is allowed in Settings.
@MainActor
enum CreditBackfill {
    private static let doneKey = "cabin.creditsBackfilled"
    static let cellularKey = "cabin.creditsOnCellular"
    private static var running = false
    private static let monitor: NWPathMonitor = {
        let m = NWPathMonitor(); m.start(queue: DispatchQueue(label: "cabin.credit-backfill.net")); return m
    }()

    private static var canWork: Bool {
        guard UIApplication.shared.applicationState == .active,
              !ProcessInfo.processInfo.isLowPowerModeEnabled else { return false }
        let path = monitor.currentPath
        guard path.status == .satisfied else { return false }
        return !path.isExpensive || UserDefaults.standard.bool(forKey: cellularKey)
    }

    static func start(state: AppState) {
        guard !running else { return }
        running = true
        Task { @MainActor in
            defer { running = false }
            try? await Task.sleep(nanoseconds: 45_000_000_000)   // let launch + sync settle first
            var done = Set(UserDefaults.standard.stringArray(forKey: doneKey) ?? [])
            for album in state.albums where !done.contains(album.id.uuidString) && state.ownsAlbum(album) {
                // Wait (don't skip) while the app is in the background, on cellular, or in Low Power.
                while !canWork {
                    try? await Task.sleep(nanoseconds: 20_000_000_000)
                    if Task.isCancelled { return }
                }
                // The album's own Bandcamp credits come with its page (saved by resolveAlbumPage).
                if album.source == .bandcamp, state.album(id: album.id)?.bcCredits == nil {
                    _ = await state.resolveAlbumPage(for: album)
                    try? await Task.sleep(nanoseconds: 2_000_000_000)
                }
                if MetadataPrefs.geniusToken != nil {
                    var tracks = state.cachedTracks(for: album) ?? []
                    if tracks.isEmpty, album.isPlayable {
                        tracks = await state.resolveTracks(for: album)
                        try? await Task.sleep(nanoseconds: 2_000_000_000)
                    }
                    for t in tracks {
                        guard canWork else { break }
                        let key = t.title.lowercased()
                        if state.album(id: album.id)?.geniusCredits?[key] != nil { continue }
                        if let c = await GeniusService.credits(artist: t.artist, title: t.title, album: album.title) {
                            state.cacheGeniusCredits(albumID: album.id, key: key, credits: c)
                        } else {
                            state.cacheGeniusCredits(albumID: album.id, key: key, credits: [])   // "looked, none"
                        }
                        try? await Task.sleep(nanoseconds: 1_200_000_000)
                    }
                    if !tracks.isEmpty, canWork { done.insert(album.id.uuidString) }
                } else {
                    done.insert(album.id.uuidString)
                }
                UserDefaults.standard.set(Array(done), forKey: doneKey)
            }
        }
    }
}

// MARK: - Tappable credited names

/// A credited name. People worth a profile (2+ songs on others' records in your library) are
/// links — full ink with a chevron, a 44 pt target — that push their credit profile. Everyone
/// else is plain text. (The Mac's hover underline / tooltip have no touch equivalent.)
struct CreditName: View {
    let name: String
    var font: Font = .subheadline.weight(.medium)
    var alignment: Alignment = .trailing
    /// Where there's no NavigationStack (the Now Playing panel), open the profile this way instead
    /// of pushing it.
    var onSelect: ((CreditPersonRoute) -> Void)? = nil
    @ObservedObject private var index = CreditIndex.shared
    @Environment(\.palette) private var p

    var body: some View {
        if let person = index.profile(for: name) {
            let route = CreditPersonRoute(key: person.key)
            Group {
                if let onSelect {
                    Button { onSelect(route) } label: { linkLabel }
                } else {
                    NavigationLink(value: route) { linkLabel }
                }
            }
            .buttonStyle(.plain)
            .accessibilityHint("\(person.songCount) credits in your library. Opens their page.")
        } else {
            Text(name).font(font).foregroundStyle(p.text).multilineTextAlignment(.trailing)
        }
    }

    private var linkLabel: some View {
        HStack(spacing: 4) {
            Text(name).foregroundStyle(p.text).multilineTextAlignment(.trailing)
            Image(systemName: "chevron.right").font(.caption2.weight(.bold)).foregroundStyle(p.muted2)
        }
        .font(font)
        .frame(minHeight: 32, alignment: alignment)
        .contentShape(Rectangle().inset(by: -6))
    }
}

// MARK: - Credit profile

/// A person's credits across your library — pushed like an album page. Header (monogram, roles,
/// Play / Shuffle), their songs, the records they're on, Over the Years and Worked With.
struct CreditProfileView: View {
    let key: String
    @EnvironmentObject private var state: AppState
    @EnvironmentObject private var player: PlayerEngine
    @ObservedObject private var index = CreditIndex.shared
    @Environment(\.palette) private var p
    @Environment(\.creditLeave) private var leave
    @State private var showAllSongs = false
    @State private var bandcampSearch: URL?

    var body: some View {
        Group {
            if let person = index.people[key] {
                let guest = index.guestCredits(person)
                ScrollView {
                    VStack(alignment: .leading, spacing: Space.s6) {
                        header(person, guest: guest)
                        songsSection(guest)
                        albumsSection(guest)
                        timelineSection(guest)
                        collaboratorsSection(person)
                    }
                    .padding(.horizontal, Space.s5)
                    .padding(.top, Space.s2)
                    .padding(.bottom, 120)
                }
                .scrollIndicators(.hidden)
                .toolbar { toolbar(person, guest: guest) }
                .navigationTitle(person.name)
            } else {
                ContentUnavailableView("No Credits", systemImage: "person.crop.circle.badge.questionmark",
                                       description: Text("This person isn't credited in your library anymore."))
            }
        }
        .navigationBarTitleDisplayMode(.inline)
        .background(p.page.ignoresSafeArea())
        .sheet(item: $bandcampSearch) { url in SafariView(url: url).ignoresSafeArea() }
    }

    // MARK: Header

    private func header(_ person: CreditPerson, guest: [PersonCredit]) -> some View {
        let songs = Set(guest.map { "\($0.albumID)|\($0.track ?? "")" }).count
        let records = Set(guest.map(\.albumID)).count
        return VStack(spacing: Space.s3) {
            Text(CreditNames.initials(person.name))
                .font(.system(size: 34, weight: .semibold, design: .rounded)).foregroundStyle(p.text)
                .frame(width: 96, height: 96)
                .background(Circle().fill(p.glassFill))
                .overlay(Circle().strokeBorder(p.edgeSoft, lineWidth: 1))
                .accessibilityHidden(true)
            VStack(spacing: 4) {
                Text(person.name).font(.title.bold()).foregroundStyle(p.text).multilineTextAlignment(.center)
                    .accessibilityAddTraits(.isHeader)
                Text(person.topRoles.prefix(3).joined(separator: " · "))
                    .font(.subheadline).foregroundStyle(p.muted).multilineTextAlignment(.center)
                Text("\(songs) song\(songs == 1 ? "" : "s") on \(records) record\(records == 1 ? "" : "s") in your library")
                    .font(.footnote).foregroundStyle(p.muted2)
            }
            HStack(spacing: Space.s3) {
                Button { playAll(guest, shuffled: false) } label: {
                    Label("Play", systemImage: "play.fill").frame(maxWidth: .infinity)
                }
                .buttonStyle(.glassProminent).tint(p.accent).foregroundStyle(p.accentInk)
                Button { playAll(guest, shuffled: true) } label: {
                    Label("Shuffle", systemImage: "shuffle").frame(maxWidth: .infinity)
                }
                .buttonStyle(.glass).tint(p.text)
            }
            .controlSize(.large)
            .padding(.top, Space.s2)
        }
        .frame(maxWidth: .infinity)
    }

    @ToolbarContentBuilder
    private func toolbar(_ person: CreditPerson, guest: [PersonCredit]) -> some ToolbarContent {
        ToolbarItem(placement: .topBarTrailing) {
            Menu {
                ShareLink(item: shareText(person, guest: guest)) {
                    Label("Share", systemImage: "square.and.arrow.up")
                }
                if let artist = index.artistName(for: person.key) {
                    Button { go { state.openedArtist = artist } } label: {
                        Label("Artist Page", systemImage: "person.crop.circle")
                    }
                }
                Button { bandcampSearch = bandcampSearchURL(person.name) } label: {
                    Label("Find on Bandcamp", systemImage: "magnifyingglass")
                }
            } label: { Image(systemName: "ellipsis") }
            .accessibilityLabel("More")
        }
    }

    // MARK: Songs

    private struct SongEntry: Identifiable {
        let album: Album, title: String?, roles: [String]
        var id: String { "\(album.id)|\(title ?? "")" }
    }

    private func songEntries(_ guest: [PersonCredit]) -> [SongEntry] {
        var grouped: [String: (album: Album, title: String?, roles: [String])] = [:]
        var order: [String] = []
        for c in guest {
            guard let album = state.album(id: c.albumID) else { continue }
            let k = "\(c.albumID)|\(c.track ?? "")"
            if grouped[k] == nil { grouped[k] = (album, c.track, []); order.append(k) }
            if !grouped[k]!.roles.contains(c.role) { grouped[k]!.roles.append(c.role) }
        }
        // Per-song credits first (most specific), album-wide ones after; then by album.
        return order.compactMap { grouped[$0] }
            .sorted { ($0.title == nil ? 1 : 0, $0.album.title) < ($1.title == nil ? 1 : 0, $1.album.title) }
            .map { SongEntry(album: $0.album, title: $0.title, roles: $0.roles) }
    }

    @ViewBuilder private func songsSection(_ guest: [PersonCredit]) -> some View {
        let entries = songEntries(guest)
        if !entries.isEmpty {
            VStack(alignment: .leading, spacing: Space.s2) {
                sectionTitle("Songs")
                let shown = showAllSongs ? entries : Array(entries.prefix(8))
                VStack(spacing: 0) {
                    ForEach(shown) { e in songRow(e) }
                }
                if entries.count > 8 {
                    Button(showAllSongs ? "Show Less" : "Show All \(entries.count)") {
                        withAnimation(Motion.settle) { showAllSongs.toggle() }
                    }
                    .font(.subheadline.weight(.semibold)).foregroundStyle(p.text)
                    .frame(minHeight: 44)
                }
            }
        }
    }

    private func songRow(_ e: SongEntry) -> some View {
        Button { play(e.album, title: e.title) } label: {
            HStack(spacing: Space.s3) {
                AlbumArt(album: e.album, corner: 6).frame(width: 48, height: 48).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(displayTitle(e)).font(.body.weight(.semibold)).foregroundStyle(p.text).lineLimit(1)
                    // Their role first — it's why the song is on this page; the artist can truncate.
                    Text("\(e.roles.joined(separator: ", ")) · \(e.album.artist)")
                        .font(.subheadline).foregroundStyle(p.muted).lineLimit(1)
                }
                Spacer(minLength: 0)
            }
            .padding(.vertical, Space.s2)
            .contentShape(Rectangle())
        }
        .buttonStyle(RowPressStyle())
        .accessibilityHint("Plays it")
        .contextMenu {
            Button { play(e.album, title: e.title) } label: { Label("Play", systemImage: "play.fill") }
            Button { open(e.album.id) } label: { Label("Go to Album", systemImage: "square.stack") }
        }
    }

    /// The song's real title from its tracklist when we have it (credits store it lowercased).
    private func displayTitle(_ e: SongEntry) -> String {
        guard let t = e.title else { return e.album.title }
        if let match = state.cachedTracks(for: e.album)?.first(where: { $0.title.lowercased() == t }) { return match.title }
        return t.capitalized
    }

    // MARK: Records

    @ViewBuilder private func albumsSection(_ guest: [PersonCredit]) -> some View {
        let albums = orderedAlbums(guest)
        if !albums.isEmpty {
            VStack(alignment: .leading, spacing: Space.s3) {
                sectionTitle("On These Records")
                ScrollView(.horizontal) {
                    HStack(alignment: .top, spacing: Space.s4) {
                        ForEach(albums) { a in
                            let roles = Array(Set(guest.filter { $0.albumID == a.id }.map(\.role))).sorted()
                            Button { open(a.id) } label: {
                                VStack(alignment: .leading, spacing: 4) {
                                    AlbumArt(album: a, corner: 10).frame(width: 140, height: 140)
                                    Text(a.title).font(.subheadline.weight(.semibold)).foregroundStyle(p.text).lineLimit(1)
                                    Text(a.artist).font(.footnote).foregroundStyle(p.muted).lineLimit(1)
                                    Text(roles.joined(separator: ", ")).font(.caption).foregroundStyle(p.muted2).lineLimit(1)
                                }
                                .frame(width: 140, alignment: .leading)
                            }
                            .buttonStyle(.soft(press: Press.large))
                            .accessibilityElement(children: .combine)
                        }
                    }
                }
                .scrollIndicators(.hidden)
                .scrollClipDisabled()
            }
        }
    }

    // MARK: Over the years

    @ViewBuilder private func timelineSection(_ guest: [PersonCredit]) -> some View {
        let byYear = Dictionary(grouping: orderedAlbums(guest).filter { Int($0.year) != nil }, by: \.year)
        if byYear.count >= 2 {
            VStack(alignment: .leading, spacing: Space.s3) {
                sectionTitle("Over the Years")
                ForEach(byYear.keys.sorted(by: >), id: \.self) { year in
                    let albums = byYear[year] ?? []
                    let roles = Array(Set(guest.filter { c in albums.contains { $0.id == c.albumID } }.map(\.role))).sorted()
                    HStack(alignment: .top, spacing: Space.s4) {
                        Text(year).font(.headline.monospacedDigit()).foregroundStyle(p.text)
                            .frame(width: 52, alignment: .leading)
                        VStack(alignment: .leading, spacing: Space.s2) {
                            Text(roles.joined(separator: ", ")).font(.subheadline).foregroundStyle(p.muted)
                            ScrollView(.horizontal) {
                                HStack(spacing: Space.s2) {
                                    ForEach(albums) { a in
                                        Button { open(a.id) } label: {
                                            AlbumArt(album: a, corner: 6).frame(width: 52, height: 52)
                                        }
                                        .buttonStyle(.soft(press: Press.small))
                                        .accessibilityLabel("\(a.title), \(a.artist)")
                                    }
                                }
                            }
                            .scrollIndicators(.hidden)
                        }
                    }
                    .padding(.vertical, 4)
                }
            }
        }
    }

    // MARK: Worked with

    @ViewBuilder private func collaboratorsSection(_ person: CreditPerson) -> some View {
        let others = index.collaborators(of: person).filter { index.profile(for: $0.person.name) != nil }
        if !others.isEmpty {
            VStack(alignment: .leading, spacing: Space.s3) {
                sectionTitle("Worked With")
                ScrollView(.horizontal) {
                    HStack(alignment: .top, spacing: Space.s4) {
                        ForEach(others, id: \.person.key) { o in
                            NavigationLink(value: CreditPersonRoute(key: o.person.key)) {
                                VStack(spacing: 6) {
                                    Text(CreditNames.initials(o.person.name))
                                        .font(.system(size: 22, weight: .semibold, design: .rounded)).foregroundStyle(p.text)
                                        .frame(width: 68, height: 68)
                                        .background(Circle().fill(p.glassFill))
                                        .overlay(Circle().strokeBorder(p.edgeSoft, lineWidth: 1))
                                    Text(o.person.name).font(.footnote.weight(.semibold)).foregroundStyle(p.text)
                                        .lineLimit(2).multilineTextAlignment(.center)
                                    Text("\(o.shared) song\(o.shared == 1 ? "" : "s")").font(.caption).foregroundStyle(p.muted2)
                                }
                                .frame(width: 84)
                            }
                            .buttonStyle(.soft(press: Press.large))
                            .accessibilityElement(children: .combine)
                        }
                    }
                }
                .scrollIndicators(.hidden)
                .scrollClipDisabled()
            }
        }
    }

    // MARK: Actions

    private func sectionTitle(_ text: String) -> some View {
        Text(text).font(.title3.bold()).foregroundStyle(p.text).accessibilityAddTraits(.isHeader)
    }

    /// Leave the profile for an album page — closing the hosting sheet first when there is one.
    private func open(_ albumID: UUID) { go { state.openedAlbumID = albumID } }

    private func go(_ action: @escaping () -> Void) {
        if let leave { leave(action) } else { action() }
    }

    private func play(_ album: Album, title: String?) {
        guard let title else { state.play(album, on: player); return }
        state.nowPlayingAlbumID = album.id
        Task {
            let tracks = await state.resolveTracks(for: album)
            let i = tracks.firstIndex { $0.title.lowercased() == title } ?? 0
            if !tracks.isEmpty { player.play(tracks, startAt: i) }
        }
    }

    /// Queue every song they're credited on (whole albums for album-wide credits).
    private func playAll(_ guest: [PersonCredit], shuffled: Bool) {
        let albums = orderedAlbums(guest)
        Task {
            let byAlbum = await state.resolveTracksParallel(albums.map(\.id))
            var queue: [Track] = []
            for album in albums {
                let tracks = byAlbum[album.id] ?? []
                let titles = Set(guest.filter { $0.albumID == album.id }.compactMap(\.track))
                queue += titles.isEmpty ? tracks : tracks.filter { titles.contains($0.title.lowercased()) }
            }
            guard !queue.isEmpty else { state.showNotice("Couldn't load their songs."); return }
            state.nowPlayingAlbumID = nil
            player.shuffle = false
            player.play(shuffled ? queue.shuffled() : queue)
        }
    }

    private func orderedAlbums(_ credits: [PersonCredit]) -> [Album] {
        var counts: [UUID: Int] = [:]
        for c in credits { counts[c.albumID, default: 0] += 1 }
        return counts.keys.compactMap { state.album(id: $0) }.sorted {
            let a = counts[$0.id] ?? 0, b = counts[$1.id] ?? 0
            return a != b ? a > b : $0.title < $1.title
        }
    }

    private func bandcampSearchURL(_ name: String) -> URL? {
        var c = URLComponents(string: "https://bandcamp.com/search")
        c?.queryItems = [URLQueryItem(name: "q", value: name)]
        return c?.url
    }

    private func shareText(_ person: CreditPerson, guest: [PersonCredit]) -> String {
        let albums = orderedAlbums(guest).prefix(3).map { "\($0.title) — \($0.artist)" }
        let roles = person.topRoles.prefix(2).joined(separator: " & ").lowercased()
        return "\(person.name): \(roles) on \(Set(guest.map(\.albumID)).count) records in my collection, incl. "
            + albums.joined(separator: "; ")
    }
}

extension URL: @retroactive Identifiable { public var id: String { absoluteString } }

/// In-app Safari (Find on Bandcamp) — you stay in Cabin.
struct SafariView: UIViewControllerRepresentable {
    let url: URL
    func makeUIViewController(context: Context) -> SFSafariViewController { SFSafariViewController(url: url) }
    func updateUIViewController(_ vc: SFSafariViewController, context: Context) {}
}

// MARK: - People in search

/// "People" results above albums in Search — credited people with a profile matching the query.
struct CreditPeopleSearchSection: View {
    let query: String
    @ObservedObject private var index = CreditIndex.shared
    @Environment(\.palette) private var p

    var body: some View {
        let people = index.search(query)
        if !people.isEmpty {
            VStack(alignment: .leading, spacing: Space.s2) {
                Text("People in Your Credits").font(.title3.bold()).foregroundStyle(p.text)
                    .accessibilityAddTraits(.isHeader)
                ForEach(people) { person in
                    NavigationLink(value: CreditPersonRoute(key: person.key)) {
                        HStack(spacing: Space.s3) {
                            Text(CreditNames.initials(person.name))
                                .font(.system(size: 17, weight: .semibold, design: .rounded)).foregroundStyle(p.text)
                                .frame(width: 48, height: 48)
                                .background(Circle().fill(p.glassFill))
                                .accessibilityHidden(true)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(person.name).font(.body.weight(.semibold)).foregroundStyle(p.text).lineLimit(1)
                                Text("\(person.topRoles.first ?? "Credited") · \(person.songCount) song\(person.songCount == 1 ? "" : "s")")
                                    .font(.subheadline).foregroundStyle(p.muted).lineLimit(1)
                            }
                            Spacer(minLength: 0)
                            Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(p.muted2)
                        }
                        .padding(.vertical, 4)
                        .frame(minHeight: 56)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(RowPressStyle())
                    .accessibilityElement(children: .combine)
                }
            }
        }
    }
}
#endif

// MARK: - Navigation

/// Push a person's credit profile onto the current NavigationStack.
struct CreditPersonRoute: Hashable, Identifiable { let key: String; var id: String { key } }

private struct CreditLeaveKey: EnvironmentKey {
    static var defaultValue: ((@escaping () -> Void) -> Void)? { nil }
}
extension EnvironmentValues {
    /// Set by a sheet that hosts credit profiles: closes the sheet (and anything under it that
    /// must go), then runs the follow-up — opening an album or artist page from inside a profile.
    var creditLeave: ((@escaping () -> Void) -> Void)? {
        get { self[CreditLeaveKey.self] }
        set { self[CreditLeaveKey.self] = newValue }
    }
}

extension View {
    /// Register the credit-profile destination on a NavigationStack (iOS; a no-op on the Mac
    /// build of this branch, whose shipping app lives on macos---yoin).
    @ViewBuilder func creditDestinations() -> some View {
        #if os(iOS)
        navigationDestination(for: CreditPersonRoute.self) { r in CreditProfileView(key: r.key) }
        #else
        self
        #endif
    }
}


#if !os(iOS)
/// Mac stand-in: plain text (the Mac app's linked names live on macos---yoin).
struct CreditName: View {
    let name: String
    var font: Font = .subheadline.weight(.medium)
    var alignment: Alignment = .trailing
    var onSelect: ((CreditPersonRoute) -> Void)? = nil
    var body: some View { Text(name).font(font) }
}
#endif
