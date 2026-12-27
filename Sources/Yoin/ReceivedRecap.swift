import SwiftUI

// Recaps people send you: a `cabin://recap#…` link (from the recap web page's "Open in Cabin") or
// the web link itself. Same model, store key, taste match and friend matching as Cabin for Mac
// (its ReceivedRecap.swift), so the two read the same links the same way. On iPhone a recap lives
// in Friends: the Recaps segment lists every one, and a followed friend's page shows theirs too.

// MARK: - Model

/// A recap someone sent you, kept so it can be reopened from Friends › Recaps.
struct ReceivedRecap: Codable, Identifiable, Equatable {
    /// The link fragment (`c<id>` / `z<data>`) — also what dedupes re-opening the same link.
    var id: String
    var card: RecapShare.Card
    var receivedAt: Date

    var senderName: String {
        let n = card.nm?.trimmingCharacters(in: .whitespaces) ?? ""
        return n.isEmpty ? "A friend" : n
    }
    var firstName: String { String(senderName.split(separator: " ").first ?? Substring(senderName)) }
    var period: String { card.mo.map { "\(Recap.monthName($0)) \(card.y)" } ?? String(card.y) }
    var shortPeriod: String { card.mo.map { Recap.monthName($0) } ?? String(card.y) }

    /// The sender's listener type, worded about them ("The small hours were theirs.").
    var persona: (title: String, line: String)? {
        let px = card.px ?? 0
        switch card.pk {
        case "explorer": return ("The Explorer", "Chased down \(px) records they'd never heard before.")
        case "devotee":  return ("One-Artist Devotee", "Their \(card.mo == nil ? "year" : "month") belonged to \(card.ta ?? "one artist").")
        case "nomad":    return ("Genre Nomad", "Wandered across \(px) different genres.")
        case "early":    return ("Early Bird", "Mornings were their soundtrack.")
        case "day":      return ("Daylight Spinner", "Kept the day moving to music.")
        case "evening":  return ("Evening Listener", "The night drew in with a record on.")
        case "night":    return ("Night Owl", "The small hours were theirs.")
        default:         return nil
        }
    }
}

/// Received recaps, newest first, in UserDefaults (they're small: top 5 + a few numbers).
/// Same key as the Mac (`cabin.receivedRecaps`).
enum ReceivedRecapStore {
    private static let key = "cabin.receivedRecaps"
    private static let cap = 30

    static func load() -> [ReceivedRecap] {
        guard let d = UserDefaults.standard.data(forKey: key),
              let list = try? JSONDecoder().decode([ReceivedRecap].self, from: d) else { return [] }
        return list
    }

    static func save(_ list: [ReceivedRecap]) {
        if let d = try? JSONEncoder().encode(Array(list.prefix(cap))) {
            UserDefaults.standard.set(d, forKey: key)
        }
    }
}

/// A pushable recap (by its id) for `navigationDestination(item:)`.
struct RecapRoute: Identifiable, Hashable {
    let id: String
}

// MARK: - Taste match (their recap against your library)

struct TasteMatch {
    /// For each of their top albums: the album in your library, if you own it.
    var owned: [Album?]
    var ownedCount: Int { owned.compactMap { $0 }.count }
    var topArtistInLibrary: Bool
    var sharedGenres: [String]
    /// 0…100 — mostly "do you own their favourites", plus their top artist and genres.
    var percent: Int

    init(card: RecapShare.Card, albums: [Album]) {
        func key(_ t: String, _ a: String) -> String {
            t.lowercased().trimmingCharacters(in: .whitespaces) + "|" + a.lowercased().trimmingCharacters(in: .whitespaces)
        }
        let byKey = Dictionary(albums.map { (key($0.title, $0.artist), $0) }, uniquingKeysWith: { a, _ in a })
        let byURL = Dictionary(albums.compactMap { a in RecapShare.compactAlbum(a.bandcampItemURL).map { ($0, a) } },
                               uniquingKeysWith: { a, _ in a })
        owned = card.it.map { item in item.b.flatMap { byURL[$0] } ?? byKey[key(item.t, item.a)] }

        let artists = Set(albums.map { $0.artist.lowercased() })
        topArtistInLibrary = card.ta.map { artists.contains($0.lowercased()) } ?? false

        let mine = Set(albums.compactMap { $0.genre?.lowercased() })
        sharedGenres = card.g.filter { mine.contains($0.lowercased()) }

        let ownedFrac = card.it.isEmpty ? 0 : Double(owned.compactMap { $0 }.count) / Double(card.it.count)
        let genreFrac = card.g.isEmpty ? 0 : Double(sharedGenres.count) / Double(card.g.count)
        let raw = 0.6 * ownedFrac + 0.2 * (topArtistInLibrary ? 1 : 0) + 0.2 * genreFrac
        percent = max(1, min(99, Int((raw * 100).rounded())))
    }

    /// One plain sentence: what you actually have in common.
    func summary(for r: ReceivedRecap) -> String {
        var parts: [String] = []
        let n = r.card.it.count
        parts.append(ownedCount == 0 ? "You don't own any of their top \(n) yet"
                                     : "You own \(ownedCount) of their top \(n)")
        if topArtistInLibrary, let a = r.card.ta { parts.append("you both have \(a)") }
        else if let g = sharedGenres.first { parts.append("you both play a lot of \(g.capitalized)") }
        return parts.joined(separator: " · ")
    }
}

// MARK: - Opening links

extension AppState {
    /// Handle a recap link (`cabin://recap#c…`, or the web link): load it, remember it, and ask the
    /// root to show it in Friends. Never opens the web page.
    func openRecapLink(_ url: URL) {
        guard let f = RecapShare.fragment(of: url) else {
            showNotice("That recap link looks incomplete.")
            return
        }
        loadFriendsCacheIfNeeded()   // so it can land on the sender's page if you follow them
        if receivedRecaps.contains(where: { $0.id == f }) {
            recapRequest = f
            return
        }
        Task { @MainActor in
            do {
                let card = try await RecapShare.card(fromFragment: f)
                let r = ReceivedRecap(id: f, card: card, receivedAt: Date())
                receivedRecaps.removeAll { $0.id == f }
                receivedRecaps.insert(r, at: 0)
                ReceivedRecapStore.save(receivedRecaps)
                recapRequest = f
            } catch {
                showNotice("Couldn't open that recap. The link may be incomplete or expired.")
            }
        }
    }

    func receivedRecap(id: String) -> ReceivedRecap? { receivedRecaps.first { $0.id == id } }

    /// Whether a recap was sent by this friend: by Bandcamp fan_id, or (links without one) by name.
    func recap(_ r: ReceivedRecap, isFrom friend: Friend) -> Bool {
        if let fid = r.card.fid { return fid == friend.id }
        return r.card.nm?.trimmingCharacters(in: .whitespaces).lowercased() == friend.name.lowercased()
    }

    /// Recaps this friend sent you, newest first — shown on their page.
    func recaps(from friend: Friend) -> [ReceivedRecap] { receivedRecaps.filter { recap($0, isFrom: friend) } }

    /// The fan you follow who sent this recap, if any.
    func friend(forRecap r: ReceivedRecap) -> Friend? { friends.first { recap(r, isFrom: $0) } }

    func deleteReceivedRecap(_ id: String) {
        receivedRecaps.removeAll { $0.id == id }
        ReceivedRecapStore.save(receivedRecaps)
    }

    /// An unowned album from someone's recap, as a streamable read-only album (opened in Cabin).
    func externalAlbum(from item: RecapShare.Card.Item) -> Album? {
        guard let url = RecapShare.albumURL(item.b) else { return nil }
        return Album(title: item.t, artist: item.a, year: "", format: "Bandcamp", lossless: true,
                     g0: 0.30, g1: 0.09, artworkURL: RecapShare.artURL(item.i), source: .bandcamp,
                     bandcampItemURL: url, bandcampDownloadURL: nil)
    }

    /// Reply with your own recap for the same period, through the share sheet.
    func shareRecapBack(_ r: ReceivedRecap) async {
        let mine = RecapBuilder.build(year: r.card.y, month: r.card.mo, albums: albums)
        guard let url = await RecapShare.link(for: mine, name: profile.name) else {
            showNotice("Couldn't make your recap link.")
            return
        }
        PlatformShare.present([url])
    }
}

#if os(iOS)

// MARK: - Shared bits

/// A sender's monogram (recaps carry a name, not a photo).
struct RecapMonogram: View {
    let name: String
    var size: CGFloat = 40
    @Environment(\.palette) private var p
    var body: some View {
        ZStack {
            Circle().fill(p.glassFill)
            Text(String(name.prefix(1)).uppercased())
                .scaledFont(size * 0.42, weight: .bold).foregroundStyle(p.muted)
        }
        .frame(width: size, height: size)
        .overlay(Circle().strokeBorder(p.edgeSoft, lineWidth: 1))
        .accessibilityHidden(true)
    }
}

/// Who sent a recap: the friend's photo when you follow them, else their monogram.
struct RecapSenderAvatar: View {
    let recap: ReceivedRecap
    var size: CGFloat = 40
    @EnvironmentObject var state: AppState
    var body: some View {
        if let f = state.friend(forRecap: recap) {
            Avatar(friend: f, size: size).accessibilityHidden(true)
        } else {
            RecapMonogram(name: recap.senderName, size: size)
        }
    }
}

/// A cover from a recap item (Bandcamp art id or URL).
struct RecapItemCover: View {
    let item: RecapShare.Card.Item
    var size: CGFloat
    var corner: CGFloat = Radius.thumb
    @Environment(\.palette) private var p
    var body: some View {
        RoundedRectangle(cornerRadius: corner, style: .continuous)
            .fill(p.glassFill)
            .overlay {
                if let u = RecapShare.artURL(item.i) {
                    CachedRemoteImage(url: u) { Color.clear }
                } else {
                    Image(systemName: "music.note").font(.system(size: size * 0.3)).foregroundStyle(p.muted2)
                }
            }
            .frame(width: size, height: size)
            .clipShape(RoundedRectangle(cornerRadius: corner, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: corner, style: .continuous).strokeBorder(p.edgeSoft, lineWidth: 1))
            .accessibilityHidden(true)
    }
}

// MARK: - Friends › Recaps

/// The Recaps segment of Friends: every recap sent to you, newest first, as a native inset-grouped
/// list (swipe to remove). Empty, it explains how one arrives and offers to open a copied link.
struct ReceivedRecapsList: View {
    @Binding var selected: RecapRoute?
    @EnvironmentObject var state: AppState
    @Environment(\.palette) private var p

    var body: some View {
        if state.receivedRecaps.isEmpty {
            ContentUnavailableView {
                Label("No Recaps Yet", systemImage: "sparkles")
            } description: {
                Text("When a friend sends you their Cabin recap, open the link and it’s kept here.")
            } actions: {
                pasteButton
            }
        } else {
            List {
                Section {
                    ForEach(state.receivedRecaps) { r in
                        Button { selected = RecapRoute(id: r.id) } label: { row(r) }
                            .swipeActions {
                                Button(role: .destructive) { state.deleteReceivedRecap(r.id) } label: {
                                    Label("Remove", systemImage: "trash")
                                }
                            }
                            .contextMenu {
                                Button(role: .destructive) { state.deleteReceivedRecap(r.id) } label: {
                                    Label("Remove Recap", systemImage: "trash")
                                }
                            }
                    }
                }
                Section { pasteRow }
            }
            .listStyle(.insetGrouped)
            .scrollContentBackground(.hidden)
            .tint(p.accent)
        }
    }

    private func row(_ r: ReceivedRecap) -> some View {
        HStack(spacing: 12) {
            RecapSenderAvatar(recap: r, size: 40)
            VStack(alignment: .leading, spacing: 2) {
                Text(r.senderName).font(.uiBody).foregroundStyle(p.text).lineLimit(1)
                Text("\(r.period) recap · \(r.receivedAt.formatted(.relative(presentation: .named)))")
                    .font(.uiSubheadline).foregroundStyle(p.muted).lineLimit(1)
            }
            Spacer(minLength: Space.s2)
            Image(systemName: "chevron.right")
                .font(.footnote.weight(.semibold)).foregroundStyle(p.muted2)
                .accessibilityHidden(true)
        }
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityHint("Opens their recap")
    }

    /// A recap link copied from Messages, Mail or Safari: open it here instead of in the browser.
    private var pasteButton: some View {
        Button(action: openCopiedLink) {
            Label("Open Copied Link", systemImage: "doc.on.clipboard")
        }
        .buttonStyle(.glassProminent).tint(p.accent).foregroundStyle(p.accentInk)
    }

    private var pasteRow: some View {
        Button(action: openCopiedLink) {
            ProfileLinkRow("Open Copied Recap Link", systemImage: "doc.on.clipboard")
        }
    }

    private func openCopiedLink() {
        let pb = UIPasteboard.general
        let url = pb.url ?? pb.string.flatMap { URL(string: $0.trimmingCharacters(in: .whitespacesAndNewlines)) }
        guard let url, RecapShare.isRecapLink(url) else {
            state.showNotice("Copy a Cabin recap link first.")
            return
        }
        state.openRecapLink(url)
    }
}

// MARK: - Their recap, as a page

/// A received recap, pushed in the people sheet: who sent it, your taste match, their numbers,
/// their top 5 (yours open in your library, the rest as an in-app album page), what kind of listener
/// they were, and a way to send yours back. A native inset-grouped list, like a friend's profile.
struct ReceivedRecapPage: View {
    let id: String
    @EnvironmentObject var state: AppState
    @EnvironmentObject var player: PlayerEngine
    @Environment(\.palette) private var p
    @Environment(\.dismiss) private var dismiss
    @State private var route: ExternalRoute?
    @State private var confirmRemove = false
    @State private var sharing = false

    var body: some View {
        Group {
            if let r = state.receivedRecap(id: id) {
                content(r)
            } else {
                ContentUnavailableView("Recap Removed", systemImage: "sparkles",
                                       description: Text("This recap is no longer saved."))
            }
        }
        .cabinPage()
        .navigationBarTitleDisplayMode(.inline)
    }

    private func content(_ r: ReceivedRecap) -> some View {
        let match = TasteMatch(card: r.card, albums: state.albums)
        return List {
            Section { header(r) }

            Section {
                matchRow(r, match)
            } header: { ProfileSectionHeader("Taste match") }

            Section { stats(r) }

            if !r.card.it.isEmpty {
                Section {
                    ForEach(Array(r.card.it.enumerated()), id: \.offset) { i, item in
                        topRow(rank: i + 1, item: item, owned: i < match.owned.count ? match.owned[i] : nil, sender: r.firstName)
                    }
                } header: { ProfileSectionHeader("Their top \(r.card.it.count)") }
            }

            listener(r)

            Section {
                Button { sendBack(r) } label: {
                    ProfileLinkRow("Send Your \(r.shortPeriod) Back", systemImage: "arrowshape.turn.up.left")
                }
                .disabled(sharing)
            } footer: {
                Text("Shares a link to your own \(r.period) recap.")
            }
        }
        .listStyle(.insetGrouped)
        .scrollContentBackground(.hidden)
        .tint(p.accent)
        .navigationTitle(r.period)
        .navigationSubtitle("\(r.senderName)’s recap")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Button(role: .destructive) { confirmRemove = true } label: {
                        Label("Remove Recap", systemImage: "trash")
                    }
                } label: {
                    Image(systemName: "ellipsis")
                }
                .accessibilityLabel("More")
            }
        }
        .confirmationDialog("Remove \(r.senderName)’s recap?", isPresented: $confirmRemove, titleVisibility: .visible) {
            Button("Remove Recap", role: .destructive) {
                dismiss()
                state.deleteReceivedRecap(r.id)
            }
        }
        .navigationDestination(item: $route) { x in
            ExternalAlbumDetailView(album: x.album, note: "In \(r.firstName)’s top \(r.card.it.count)", showsBuy: false)
                .environment(\.palette, p)
        }
    }

    // MARK: Header

    private func header(_ r: ReceivedRecap) -> some View {
        HStack(spacing: 14) {
            RecapSenderAvatar(recap: r, size: 60)
            VStack(alignment: .leading, spacing: 2) {
                Text(r.senderName).font(.uiTitle3.weight(.semibold)).foregroundStyle(p.text).lineLimit(1)
                Text("\(r.period) recap · sent \(r.receivedAt.formatted(.relative(presentation: .named)))")
                    .font(.uiSubheadline).foregroundStyle(p.muted).lineLimit(1)
            }
        }
        .padding(.vertical, 2)
        .accessibilityElement(children: .combine)
    }

    // MARK: Taste match

    private func matchRow(_ r: ReceivedRecap, _ m: TasteMatch) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("\(m.percent)%").font(.system(.largeTitle, weight: .heavy)).monospacedDigit().foregroundStyle(p.text)
            Text(m.summary(for: r)).font(.uiSubheadline).foregroundStyle(p.muted)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(m.percent) percent taste match. \(m.summary(for: r))")
    }

    // MARK: Numbers

    private func stats(_ r: ReceivedRecap) -> some View {
        let long = r.card.mn >= 60
        return HStack(spacing: 0) {
            stat(long ? "\(Int((Double(r.card.mn) / 60).rounded()))" : "\(r.card.mn)", long ? "hours" : "min")
            stat(r.card.n.formatted(), r.card.n == 1 ? "album" : "albums")
            stat(r.card.ar.formatted(), r.card.ar == 1 ? "artist" : "artists")
            stat(r.card.tp.formatted(), r.card.tp == 1 ? "play" : "plays")
        }
        .padding(.vertical, 4)
    }

    private func stat(_ value: String, _ label: String) -> some View {
        VStack(spacing: 2) {
            Text(value).font(.uiTitle3.weight(.bold)).monospacedDigit().foregroundStyle(p.text)
                .lineLimit(1).minimumScaleFactor(0.7)
            Text(label).font(.uiSubheadline).foregroundStyle(p.muted)
        }
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .combine)
    }

    // MARK: Their top albums

    /// Yours open your album page; one on Bandcamp opens as an in-app album page (preview
    /// streaming); anything else is just shown.
    @ViewBuilder
    private func topRow(rank: Int, item: RecapShare.Card.Item, owned: Album?, sender: String) -> some View {
        let label = topLabel(rank: rank, item: item, owned: owned != nil)
        if let owned {
            Button { state.openedAlbumID = owned.id } label: { label }   // the sheet closes itself
                .contextMenu {
                    Button { state.play(owned, on: player) } label: { Label("Play", systemImage: "play.fill") }
                }
        } else if let ext = state.externalAlbum(from: item) {
            Button { route = ExternalRoute(album: ext) } label: { label }
        } else {
            label
        }
    }

    private func topLabel(rank: Int, item: RecapShare.Card.Item, owned: Bool) -> some View {
        HStack(spacing: 12) {
            Text("\(rank)").font(.uiSubheadline.weight(.semibold)).monospacedDigit()
                .foregroundStyle(p.muted2).frame(minWidth: 16)
            RecapItemCover(item: item, size: 48)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: Space.s2) {
                    Text(item.t).font(.uiBody.weight(.semibold)).foregroundStyle(p.text).lineLimit(1)
                    if owned { tag("Owned") }
                }
                Text("\(item.a) · \(item.p) play\(item.p == 1 ? "" : "s")")
                    .font(.uiSubheadline).foregroundStyle(p.muted).lineLimit(1)
            }
            Spacer(minLength: Space.s2)
            if owned || item.b != nil {
                Image(systemName: "chevron.right")
                    .font(.footnote.weight(.semibold)).foregroundStyle(p.muted2)
                    .accessibilityHidden(true)
            }
        }
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }

    /// A small monochrome tag (the accent is the text colour), like a friend's album row.
    private func tag(_ text: String) -> some View {
        Text(text).font(.uiCaption.weight(.semibold)).foregroundStyle(p.accentInk)
            .padding(.horizontal, 6).padding(.vertical, 1)
            .background(Capsule().fill(p.accent))
    }

    // MARK: Listener

    @ViewBuilder private func listener(_ r: ReceivedRecap) -> some View {
        let facts = facts(r)
        if r.persona != nil || !facts.isEmpty {
            Section {
                if let persona = r.persona {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(persona.title).font(.uiTitle3.weight(.semibold)).foregroundStyle(p.text)
                        Text(persona.line).font(.uiSubheadline).foregroundStyle(p.muted)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(.vertical, 2)
                    .accessibilityElement(children: .combine)
                }
                ForEach(facts, id: \.0) { label, value in
                    LabeledContent(label) {
                        Text(value).foregroundStyle(p.text).lineLimit(1)
                    }
                    .foregroundStyle(p.muted)
                }
            } header: { ProfileSectionHeader("What kind of listener") }
        }
    }

    private func facts(_ r: ReceivedRecap) -> [(String, String)] {
        var out: [(String, String)] = []
        if let a = r.card.ta { out.append(("Top artist", a + (r.card.tap.map { " · \($0) plays" } ?? ""))) }
        if let s = r.card.st { out.append(("Longest streak", "\(s) day\(s == 1 ? "" : "s")")) }
        if let h = r.card.hr, h >= 0 { out.append(("Favourite hour", "\(h % 12 == 0 ? 12 : h % 12) \(h < 12 ? "AM" : "PM")")) }
        if !r.card.g.isEmpty { out.append(("Mostly", r.card.g.prefix(2).map(\.capitalized).joined(separator: ", "))) }
        if let b = r.card.bo { out.append(("Bought on Bandcamp", "\(b) album\(b == 1 ? "" : "s")")) }
        return out
    }

    private func sendBack(_ r: ReceivedRecap) {
        guard !sharing else { return }
        sharing = true
        Task {
            await state.shareRecapBack(r)
            sharing = false
        }
    }
}
#endif
