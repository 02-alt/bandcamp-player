import SwiftUI
import AppKit
import CabinCore

// MARK: - Model

/// A recap someone sent you (opened from a `cabin://recap#…` or recap web link), kept so it can be
/// reopened from Friends › Recaps.
struct ReceivedRecap: Codable, Identifiable, Equatable {
    /// The link fragment (`c<id>` / `z<data>`) — also what dedupes re-opening the same link.
    var id: String
    var card: RecapShare.Card
    var receivedAt: Date

    var senderName: String { card.nm?.trimmingCharacters(in: .whitespaces).nilIfEmpty ?? "A friend" }
    var firstName: String { String(senderName.split(separator: " ").first ?? Substring(senderName)) }
    var period: String { card.mo.map { "\(SmartRule.monthName($0)) \(card.y)" } ?? String(card.y) }
    var shortPeriod: String { card.mo.map { SmartRule.monthName($0) } ?? String(card.y) }

    /// The sender's listener type, worded in the first person ("The small hours were mine.").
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

private extension String {
    var nilIfEmpty: String? { isEmpty ? nil : self }
}

/// Received recaps, newest first, in UserDefaults (they're small: top 5 + a few numbers).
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
    /// Handle a recap link (`cabin://recap#c…`, or the web link): load it, remember it, and show
    /// the arrival card.
    func openRecapLink(_ url: URL) {
        guard let f = RecapShare.fragment(of: url) else {
            showNotice("That recap link looks incomplete.")
            return
        }
        loadFriendsCacheIfNeeded()   // so the arrival card knows if the sender is a friend
        if let known = receivedRecaps.first(where: { $0.id == f }) {
            incomingRecap = known
            return
        }
        Task { @MainActor in
            do {
                let card = try await RecapShare.card(fromFragment: f)
                let r = ReceivedRecap(id: f, card: card, receivedAt: Date())
                receivedRecaps.removeAll { $0.id == f }
                receivedRecaps.insert(r, at: 0)
                ReceivedRecapStore.save(receivedRecaps)
                incomingRecap = r
            } catch {
                showNotice("Couldn't open that recap. The link may be incomplete or expired.")
            }
        }
    }

    /// Show a received recap as a page (Back returns to wherever you were).
    func openReceivedRecap(_ id: String) {
        incomingRecap = nil
        friendsOpen = false
        openedFriend = nil
        if screen == .recap || screen == .settings { screen = .crate }
        detail.push(.receivedRecap(id))
    }

    func receivedRecap(id: String) -> ReceivedRecap? { receivedRecaps.first { $0.id == id } }

    /// Whether a recap was sent by this friend: by Bandcamp fan_id, or (older links without one)
    /// by display name.
    func recap(_ r: ReceivedRecap, isFrom friend: Friend) -> Bool {
        if let fid = r.card.fid { return fid == friend.id }
        return r.card.nm?.trimmingCharacters(in: .whitespaces).lowercased() == friend.name.lowercased()
    }

    /// Recaps this friend sent you, newest first — shown on their Recap tab.
    func recaps(from friend: Friend) -> [ReceivedRecap] { receivedRecaps.filter { recap($0, isFrom: friend) } }

    /// The fan you follow who sent this recap, if any (from the friends list, cached or live).
    func friend(forRecap r: ReceivedRecap) -> Friend? { friends.first { recap(r, isFrom: $0) } }

    /// Recaps from people you don't follow — they have no friend page, so Friends lists them.
    var recapsFromOthers: [ReceivedRecap] { receivedRecaps.filter { r in !friends.contains { recap(r, isFrom: $0) } } }

    /// Open a recap where it lives: on the sender's friend page (Recap tab) when you follow them,
    /// otherwise as its own page.
    func showReceivedRecap(_ r: ReceivedRecap) {
        loadFriendsCacheIfNeeded()
        guard let f = friend(forRecap: r) else { openReceivedRecap(r.id); return }
        incomingRecap = nil
        friendOpensOnRecap = true
        friendsOpen = true
        openFriend(f)
        Task { await syncFriends() }
    }

    /// Reply with your own recap for the same period, via the share picker at `anchor`.
    func shareRecapBack(_ r: ReceivedRecap, from anchor: NSView?) async {
        let mine = RecapBuilder.build(year: r.card.y, month: r.card.mo, albums: albums)
        guard let url = await RecapShare.link(for: mine, name: profile.name),
              let anchor, anchor.window != nil else { return }
        NSSharingServicePicker(items: [url]).show(relativeTo: anchor.bounds, of: anchor, preferredEdge: .minY)
    }

    func deleteReceivedRecap(_ id: String) {
        receivedRecaps.removeAll { $0.id == id }
        ReceivedRecapStore.save(receivedRecaps)
        detail.removeAll { $0 == .receivedRecap(id) }
    }

    /// An unowned album from someone's recap, as a streamable read-only album.
    func externalAlbum(from item: RecapShare.Card.Item) -> Album? {
        guard let url = RecapShare.albumURL(item.b) else { return nil }
        return Album(title: item.t, artist: item.a, year: "", format: "Bandcamp", lossless: true,
                     g0: 0.30, g1: 0.09, artworkURL: RecapShare.artURL(item.i), source: .bandcamp,
                     bandcampItemURL: url, bandcampDownloadURL: nil)
    }
}

// MARK: - Shared bits

/// A sender's monogram (recaps carry a name, not a photo).
struct RecapMonogram: View {
    let name: String
    var size: CGFloat = 44
    @Environment(\.palette) private var p
    var body: some View {
        Text(String(name.prefix(1)).uppercased())
            .font(.system(size: size * 0.42, weight: .bold))
            .foregroundStyle(p.page)
            .frame(width: size, height: size)
            .background(Circle().fill(p.text))
            .accessibilityHidden(true)
    }
}

/// A cover from a recap item (Bandcamp art id or URL).
struct RecapItemCover: View {
    let item: RecapShare.Card.Item
    var size: CGFloat
    var corner: CGFloat = 8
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

// MARK: - Arrival card

/// "Isaac sent you their 2026" — shown when a recap link opens in Cabin.
struct RecapArrivalCard: View {
    let recap: ReceivedRecap
    @EnvironmentObject var state: AppState
    @Environment(\.palette) private var p
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var spread = false

    var body: some View {
        let match = TasteMatch(card: recap.card, albums: state.albums)
        let covers = Array(recap.card.it.prefix(5))
        VStack(spacing: Space.s5) {
            RecapMonogram(name: recap.senderName, size: 64)
            VStack(spacing: 6) {
                Text("\(recap.senderName.uppercased()) SENT YOU THEIR \(recap.shortPeriod.uppercased())")
                    .font(.uiSubheadline.weight(.bold)).kerning(1.5).foregroundStyle(p.muted2)
                    .multilineTextAlignment(.center)
                Text("\(recap.period) in records")
                    .font(.system(size: 22, weight: .heavy)).foregroundStyle(p.text)
            }
            HStack(spacing: -30) {
                ForEach(Array(covers.enumerated()), id: \.offset) { i, item in
                    let off = Double(i) - Double(covers.count - 1) / 2
                    RecapItemCover(item: item, size: 92, corner: 12)
                        .rotationEffect(.degrees(spread ? off * 6 : 0))
                        .offset(y: spread ? abs(off) * 8 : 0)
                        .shadow(color: .black.opacity(0.45), radius: 10, y: 6)
                        .zIndex(-abs(off))
                }
            }
            .padding(.vertical, Space.s2)
            VStack(spacing: 3) {
                Label("\(match.percent)% taste match", systemImage: "person.2.fill")
                    .font(.uiCallout.weight(.semibold)).foregroundStyle(p.text)
                Text(match.summary(for: recap))
                    .font(.uiSubheadline).foregroundStyle(p.muted)
                    .multilineTextAlignment(.center)
            }
            .padding(.horizontal, 16).padding(.vertical, 9)
            .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(p.glassFill))
            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(p.edgeSoft, lineWidth: 1))
            .accessibilityElement(children: .combine)
            GlassGroup {
                HStack(spacing: Space.s3) {
                    Button("Later") { state.incomingRecap = nil }
                        .font(.uiBody.weight(.bold))
                        .modifier(GlassButton()).controlSize(.large)
                        .keyboardShortcut(.cancelAction)
                    Button { state.showReceivedRecap(recap) } label: {
                        Text("Open Their Recap").font(.uiBody.weight(.bold))
                    }
                    .modifier(GlassButton(prominent: true)).controlSize(.large)
                    .keyboardShortcut(.defaultAction)
                }
            }
            Text(state.friend(forRecap: recap).map { "Kept on \($0.name)'s page in Friends" } ?? "Kept in Friends")
                .font(.uiCaption).foregroundStyle(p.muted2)
        }
        .padding(Space.s6)
        .frame(width: 460)
        .onAppear {
            if reduceMotion { spread = true }
            else { withAnimation(.spring(response: 0.5, dampingFraction: 0.8).delay(0.1)) { spread = true } }
        }
    }
}

// MARK: - Their recap, as a page

struct ReceivedRecapView: View {
    let id: String
    @EnvironmentObject var state: AppState
    @EnvironmentObject var player: PlayerEngine
    @Environment(\.palette) private var p
    @StateObject private var shareAnchor = NSViewAnchor()
    @State private var sharing = false

    var body: some View {
        if let r = state.receivedRecap(id: id) {
            content(r)
        } else {
            Text("This recap is no longer saved.").font(.uiBody).foregroundStyle(p.muted)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func content(_ r: ReceivedRecap) -> some View {
        let match = TasteMatch(card: r.card, albums: state.albums)
        return ScrollView {
            HStack(spacing: 0) {
                Spacer(minLength: 0)
                VStack(spacing: Space.s5) {
                    header(r)
                    matchCard(r, match)
                    statRow(r)
                    topCard(r, match)
                    if r.persona != nil { listenerCard(r) }
                }
                .frame(maxWidth: 640)
                Spacer(minLength: 0)
            }
            .padding(.top, Space.s4)
            .padding(.horizontal, Space.s6)
            .padding(.bottom, state.playerBarHeight + Space.s6)
        }
        .scrollIndicators(.never)
    }

    // MARK: Header

    private func header(_ r: ReceivedRecap) -> some View {
        VStack(spacing: Space.s3) {
            RecapMonogram(name: r.senderName, size: 56)
            Text("\(r.senderName.uppercased())'S RECAP").font(.uiSubheadline.weight(.bold)).kerning(3).foregroundStyle(p.muted)
            Text(r.period).font(.system(size: 30, weight: .heavy)).foregroundStyle(p.text)
                .accessibilityAddTraits(.isHeader)
        }
        .frame(maxWidth: .infinity)
        .overlay(alignment: .topTrailing) {
            IconButton(system: "arrowshape.turn.up.left", tip: "Send your \(r.shortPeriod) back") { sendBack(r) }
                .background(NSViewAnchorRep(anchor: shareAnchor))
                .disabled(sharing)
        }
    }

    /// Reply with your own recap for the same period.
    private func sendBack(_ r: ReceivedRecap) {
        guard !sharing else { return }
        sharing = true
        Task {
            await state.shareRecapBack(r, from: shareAnchor.view)
            sharing = false
        }
    }

    // MARK: Taste match

    private func matchCard(_ r: ReceivedRecap, _ m: TasteMatch) -> some View {
        HStack(spacing: Space.s4) {
            HStack(spacing: -12) {
                Group {
                    if let img = state.profile.avatarImage {
                        Image(nsImage: img).resizable().scaledToFill()
                    } else {
                        RecapMonogram(name: state.profile.name.isEmpty ? "Me" : state.profile.name, size: 44)
                    }
                }
                .frame(width: 44, height: 44).clipShape(Circle())
                .overlay(Circle().strokeBorder(p.page, lineWidth: 3))
                RecapMonogram(name: r.senderName, size: 44)
                    .overlay(Circle().strokeBorder(p.page, lineWidth: 3))
            }
            VStack(alignment: .leading, spacing: 3) {
                Text("TASTE MATCH").font(.uiSubheadline.weight(.bold)).kerning(1.5).foregroundStyle(p.accent)
                Text("\(m.percent)%").font(.system(size: 26, weight: .heavy)).monospacedDigit().foregroundStyle(p.text)
                Text(m.summary(for: r)).font(.uiCallout).foregroundStyle(p.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .padding(Space.s5)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 18, style: .continuous).fill(p.accent.opacity(0.12)))
        .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(p.accent.opacity(0.5), lineWidth: 1))
        .accessibilityElement(children: .combine)
    }

    // MARK: Numbers

    private func statRow(_ r: ReceivedRecap) -> some View {
        let hours = r.card.mn >= 60 ? "\(Int((Double(r.card.mn) / 60).rounded()))" : "\(r.card.mn)"
        let unit = r.card.mn >= 60 ? "hours" : "minutes"
        return HStack(spacing: Space.s3) {
            tile(hours, unit, "clock")
            tile(r.card.n.formatted(), "albums", "square.stack")
            tile(r.card.ar.formatted(), "artists", "music.mic")
            tile(r.card.tp.formatted(), "plays", "play")
        }
    }

    private func tile(_ value: String, _ label: String, _ symbol: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Image(systemName: symbol).font(.uiCallout.weight(.semibold)).foregroundStyle(p.muted2)
            Text(value).font(.system(size: 22, weight: .heavy)).monospacedDigit().foregroundStyle(p.text)
                .lineLimit(1).minimumScaleFactor(0.7)
            Text(label).font(.uiCallout).foregroundStyle(p.muted)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(Space.s4)
        .background(RoundedRectangle(cornerRadius: 18, style: .continuous).fill(p.glassFill))
        .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(p.edgeSoft, lineWidth: 1))
        .accessibilityElement(children: .combine)
    }

    // MARK: Their top albums

    private func topCard(_ r: ReceivedRecap, _ m: TasteMatch) -> some View {
        card("Their top \(r.card.it.count)") {
            VStack(spacing: 0) {
                ForEach(Array(r.card.it.enumerated()), id: \.offset) { i, item in
                    TopRow(rank: i + 1, item: item, owned: i < m.owned.count ? m.owned[i] : nil, sender: r.firstName)
                    if i < r.card.it.count - 1 {
                        Rectangle().fill(p.edgeSoft).frame(height: 1).padding(.leading, 30 + 48 + Space.s3 * 2)
                    }
                }
            }
        }
    }

    // MARK: Listener

    private func listenerCard(_ r: ReceivedRecap) -> some View {
        card("What kind of listener") {
            VStack(alignment: .leading, spacing: Space.s3) {
                if let persona = r.persona {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(persona.title).font(.system(size: 20, weight: .heavy)).foregroundStyle(p.text)
                        Text(persona.line).font(.uiBody).foregroundStyle(p.muted)
                    }
                }
                VStack(spacing: 0) {
                    if let a = r.card.ta { fact("Top artist", a + (r.card.tap.map { "  ·  \($0) plays" } ?? "")) }
                    if let s = r.card.st { fact("Longest streak", "\(s) day\(s == 1 ? "" : "s")") }
                    if let h = r.card.hr, h >= 0 { fact("Favourite hour", "\(h % 12 == 0 ? 12 : h % 12) \(h < 12 ? "AM" : "PM")") }
                    if !r.card.g.isEmpty { fact("Mostly", r.card.g.prefix(2).map(\.capitalized).joined(separator: ", ")) }
                }
                .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(p.glassFill))
            }
        }
    }

    private func fact(_ label: String, _ value: String) -> some View {
        HStack(spacing: Space.s3) {
            Text(label).font(.uiCallout).foregroundStyle(p.muted2)
            Spacer(minLength: Space.s3)
            Text(value).font(.uiCallout.weight(.semibold)).foregroundStyle(p.text).lineLimit(1)
        }
        .padding(.horizontal, Space.s4).padding(.vertical, 10)
    }

    private func card<V: View>(_ title: String, @ViewBuilder content: () -> V) -> some View {
        VStack(alignment: .leading, spacing: Space.s3) {
            Text(title.uppercased()).font(.uiSubheadline.weight(.bold)).kerning(1.5).foregroundStyle(p.muted2)
                .accessibilityAddTraits(.isHeader)
            content()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(Space.s5)
        .background(RoundedRectangle(cornerRadius: 18, style: .continuous).fill(p.glassFill))
        .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(p.edgeSoft, lineWidth: 1))
    }
}

/// One album of their top 5: play it if it's yours; otherwise listen (Bandcamp stream) or buy.
private struct TopRow: View {
    let rank: Int
    let item: RecapShare.Card.Item
    let owned: Album?
    let sender: String
    @EnvironmentObject var state: AppState
    @EnvironmentObject var player: PlayerEngine
    @Environment(\.palette) private var p

    var body: some View {
        HStack(spacing: Space.s3) {
            Text("\(rank)").font(.uiCallout.weight(.bold).monospacedDigit()).foregroundStyle(p.muted2).frame(width: 18)
            RecapItemCover(item: item, size: 48, corner: 7)
            VStack(alignment: .leading, spacing: 2) {
                Text(item.t).font(.uiBody.weight(.semibold)).foregroundStyle(p.text).lineLimit(1)
                Text("\(item.a) · \(item.p) plays").font(.uiCallout).foregroundStyle(p.muted).lineLimit(1)
            }
            Spacer(minLength: Space.s3)
            trailing
        }
        .padding(.vertical, 8)
        .contentShape(Rectangle())
    }

    @ViewBuilder private var trailing: some View {
        if let owned {
            Label("In your library", systemImage: "checkmark").font(.uiCallout.weight(.semibold))
                .foregroundStyle(p.muted).labelStyle(.titleAndIcon)
            Button { state.play(owned, on: player) } label: {
                Image(systemName: "play.fill").font(.uiCallout)
            }
            .glassIconButton(side: 30)
            .tip("Play \(owned.title)")
        } else if let ext = state.externalAlbum(from: item) {
            Button { state.openExternalAlbum(ext, note: "In \(sender)'s top 5") } label: {
                Label("Listen", systemImage: "play.fill").font(.uiCallout.weight(.semibold))
            }
            .modifier(GlassButton())
            Button {
                if let u = ext.bandcampItemURL.flatMap(URL.init(string:)) { NSWorkspace.shared.open(u) }
            } label: {
                Text("Buy").font(.uiCallout.weight(.bold))
            }
            .modifier(GlassButton())
            .tip("Buy on Bandcamp")
        } else {
            Text("Not on Bandcamp").font(.uiCallout).foregroundStyle(p.muted2)
        }
    }
}
