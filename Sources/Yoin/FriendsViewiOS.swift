#if os(iOS)
import SwiftUI
import UIKit

// MARK: - Avatar + owners macaron (shared by Friends UI and album badges)

/// Circular fan avatar with a monogram fallback.
struct Avatar: View {
    let friend: Friend
    var size: CGFloat = 40
    @Environment(\.palette) private var p

    var body: some View {
        Group {
            if let url = friend.avatarURL {
                CachedRemoteImage(url: url) { monogram }
            } else { monogram }
        }
        .frame(width: size, height: size)
        .clipShape(Circle())
        .overlay(Circle().strokeBorder(p.edgeSoft, lineWidth: 1))
    }

    private var monogram: some View {
        ZStack {
            Circle().fill(p.glassFill)
            Text(String(friend.name.prefix(1)).uppercased())
                .scaledFont(size * 0.42, weight: .bold).foregroundStyle(p.muted)
        }
    }
}

/// Overlapping avatars of the followed fans who own an album (+N chip when more).
struct OwnersMacaron: View {
    let friends: [Friend]
    var size: CGFloat = 24
    @Environment(\.palette) private var p

    var body: some View {
        let shown = Array(friends.prefix(3))
        HStack(spacing: -size * 0.42) {
            ForEach(shown) { f in
                Avatar(friend: f, size: size)
                    .overlay(Circle().strokeBorder(p.page, lineWidth: 2))
            }
            if friends.count > shown.count {
                Text("+\(friends.count - shown.count)")
                    .scaledFont(size * 0.42, weight: .bold).foregroundStyle(p.accentInk)
                    .frame(width: size, height: size)
                    .background(Circle().fill(p.accent))
                    .overlay(Circle().strokeBorder(p.page, lineWidth: 2))
            }
        }
        .accessibilityLabel("Owned by \(friends.map(\.name).joined(separator: ", "))")
    }
}

// MARK: - Friends browser

/// Friends' two halves, switched by a system segmented control under the sheet's own.
enum FriendsSection: Hashable { case following, recaps }

/// The Friends half of the people sheet: a Following | Recaps switch over a native inset-grouped
/// list. Following = the fans you follow (those with new music first, in their own group), a system
/// search field, and clear empty states; pushes a friend's page onto the sheet's navigation stack.
/// Recaps = the recaps people sent you (ReceivedRecapsList).
struct FriendsList: View {
    @Binding var selectedFriend: Friend?
    @Binding var section: FriendsSection
    @Binding var selectedRecap: RecapRoute?
    @EnvironmentObject var state: AppState
    @Environment(\.palette) private var p
    @State private var query = ""

    var body: some View {
        Group {
            switch section {
            case .following: content
            case .recaps: ReceivedRecapsList(selected: $selectedRecap)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        // Pinned under the navigation bar; the list scrolls beneath it with the system edge effect.
        .safeAreaBar(edge: .top) { sectionPicker }
        .task { if state.isConnected { await state.syncFriends() } }
    }

    private var sectionPicker: some View {
        Picker("Friends", selection: $section) {
            Text("Following").tag(FriendsSection.following)
            Text("Recaps").tag(FriendsSection.recaps)
        }
        .pickerStyle(.segmented)
        .padding(.horizontal, 20)
        .padding(.bottom, Space.s2)
    }

    @ViewBuilder private var content: some View {
        if !state.isConnected {
            ContentUnavailableView {
                Label("Friends", systemImage: "person.2")
            } description: {
                Text("Connect your Bandcamp account to see the fans you follow.")
            } actions: {
                Button("Connect Bandcamp") { state.connect() }
                    .buttonStyle(.glassProminent).tint(p.accent).foregroundStyle(p.accentInk)
            }
        } else if state.friends.isEmpty {
            switch state.friendsLoad {
            case .loading:
                List {
                    Section { ForEach(0..<6, id: \.self) { _ in FriendSkeletonRow() } }
                }
                .listStyle(.insetGrouped).scrollContentBackground(.hidden)
            case .failed(let msg):
                ContentUnavailableView("Couldn’t load friends", systemImage: "person.2.slash",
                                       description: Text(msg))
            default:
                ContentUnavailableView("No friends yet", systemImage: "person.2",
                                       description: Text("Follow fans on Bandcamp to see their collections here."))
            }
        } else {
            let shown = filtered
            let fresh = shown.filter { state.friendHasNew($0.id) }
            let rest = shown.filter { !state.friendHasNew($0.id) }
            List {
                // No headers: the list starts clean. Friends with new music come first, in their
                // own group (their rows say "N new records").
                if !fresh.isEmpty { Section { rows(fresh) } }
                if !rest.isEmpty { Section { rows(rest) } }
            }
            .listStyle(.insetGrouped)
            .scrollContentBackground(.hidden)
            .tint(p.accent)
            .searchable(text: $query, prompt: "Search friends")
            .overlay {
                if shown.isEmpty { ContentUnavailableView.search(text: query) }
            }
            .refreshable { await state.syncFriends(force: true) }
        }
    }

    private var filtered: [Friend] {
        let q = query.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { return state.friends }
        return state.friends.filter {
            $0.name.localizedCaseInsensitiveContains(q) || ($0.location?.localizedCaseInsensitiveContains(q) ?? false)
        }
    }

    private func rows(_ friends: [Friend]) -> some View {
        ForEach(friends) { friend in
            // A Button (programmatic push) so the whole row is the tap target, with the row's own
            // system highlight.
            Button { selectedFriend = friend } label: { friendRow(friend) }
        }
    }

    @ViewBuilder private func friendRow(_ friend: Friend) -> some View {
        let newCount = state.friendNewKeys(friend.id).count
        HStack(spacing: 12) {
            Avatar(friend: friend, size: 40)
                // A dot (the accent, which is the text colour) when they've added music.
                .overlay(alignment: .topTrailing) {
                    if newCount > 0 {
                        Circle().fill(p.accent).frame(width: 11, height: 11)
                            .overlay(Circle().strokeBorder(p.page, lineWidth: 2))
                            .offset(x: 2, y: -2)
                    }
                }
            VStack(alignment: .leading, spacing: 2) {
                Text(friend.name).font(.uiBody).foregroundStyle(p.text).lineLimit(1)
                if newCount > 0 {
                    Text(newCount == 1 ? "1 new record" : "\(newCount) new records")
                        .font(.uiSubheadline.weight(.semibold)).foregroundStyle(p.text).lineLimit(1)
                } else if let r = state.recaps(from: friend).first,
                          r.receivedAt > Date().addingTimeInterval(-7 * 86_400) {
                    // A recap they sent this week (as on the Mac).
                    Text("Sent you their \(r.period) recap")
                        .font(.uiSubheadline.weight(.semibold)).foregroundStyle(p.text).lineLimit(1)
                } else if let loc = friend.location {
                    Text(loc).font(.uiSubheadline).foregroundStyle(p.muted).lineLimit(1)
                }
            }
            Spacer(minLength: Space.s2)
            Image(systemName: "chevron.right")
                .font(.footnote.weight(.semibold)).foregroundStyle(p.muted2)
                .accessibilityHidden(true)
        }
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityHint("Opens their profile")
    }
}

/// Shimmering placeholder row shown while the friends list loads.
struct FriendSkeletonRow: View {
    @Environment(\.palette) private var p
    @State private var shimmer = false
    var body: some View {
        HStack(spacing: Space.s4) {
            Circle().fill(p.glassFill).frame(width: 48, height: 48)
            VStack(alignment: .leading, spacing: 6) {
                Capsule().fill(p.glassFill).frame(width: 140, height: 13)
                Capsule().fill(p.glassFill).frame(width: 90, height: 11)
            }
            Spacer()
        }
        .padding(.vertical, 2)
        .opacity(shimmer ? 0.45 : 0.9)
        .animation(.easeInOut(duration: 0.9).repeatForever(autoreverses: true), value: shimmer)
        .onAppear { shimmer = true }
    }
}

/// A friend's profile, the same shape as yours: the horizontal header (photo, name, where they are and
/// how many albums), their music (Collection with what you share, Wishlist), what they added lately
/// as a grid, and the way out to their Bandcamp page on its own.
struct FriendDetailView: View {
    let friend: Friend
    @EnvironmentObject var state: AppState
    @EnvironmentObject var player: PlayerEngine
    @Environment(\.palette) private var p
    @Environment(\.openURL) private var openURL
    /// Collection or Wishlist, pushed programmatically (so leaving the page, not drilling in, is
    /// what marks their new music as seen).
    @State private var list: FriendList?
    /// External (not-owned) album to push.
    @State private var route: ExternalRoute?
    /// A recap they sent you, pushed from "Their listening".
    @State private var recapRoute: RecapRoute?

    enum FriendList: String, Identifiable, Hashable { case collection, wishlist; var id: String { rawValue } }

    private var collection: AppState.FriendItems { state.friendItems(friend, wishlist: false) }
    private var wishlist: AppState.FriendItems { state.friendItems(friend, wishlist: true) }

    var body: some View {
        List {
            Section { header }

            Section {
                Button { list = .collection } label: {
                    ProfileLinkRow("Collection", systemImage: "square.stack", subtitle: collectionStats,
                                   value: newCount > 0 ? "\(newCount) new" : nil)
                }
                Button { list = .wishlist } label: {
                    ProfileLinkRow("Wishlist", systemImage: "heart", subtitle: count(wishlist))
                }
            } header: { ProfileSectionHeader("Their music") }

            recapsSection

            latest

            if let url = friend.profileURL.flatMap(URL.init(string:)) {
                Section {
                    Button { openURL(url) } label: {
                        ProfileLinkRow("View on Bandcamp", systemImage: "safari", trailing: "arrow.up.right")
                    }
                } footer: {
                    Text("Follow or unfollow \(friend.name) on their Bandcamp page.")
                }
            }
        }
        .listStyle(.insetGrouped)
        .scrollContentBackground(.hidden)
        .tint(p.accent)
        .cabinPage()
        .navigationTitle(friend.name)
        .navigationBarTitleDisplayMode(.inline)
        .navigationDestination(item: $list) { kind in
            FriendAlbumsPage(friend: friend, wishlist: kind == .wishlist).environment(\.palette, p)
        }
        .navigationDestination(item: $route) { r in
            ExternalAlbumDetailView(album: r.album, note: "In \(friend.name)'s library")
                .environment(\.palette, p)
        }
        .navigationDestination(item: $recapRoute) { ReceivedRecapPage(id: $0.id).environment(\.palette, p) }
        .task {
            state.startFriendList(friend, wishlist: false)
            state.startFriendList(friend, wishlist: true)
        }
        .onAppear(perform: takeRecapRequest)
        .onDisappear {   // shown = seen
            if list == nil, route == nil, recapRoute == nil { state.markFriendSeen(friend.id) }
        }
    }

    // MARK: Recaps

    /// The recaps they sent you, newest first (the Mac's Recap tab on a friend's page).
    @ViewBuilder private var recapsSection: some View {
        let recaps = state.recaps(from: friend)
        if !recaps.isEmpty {
            Section {
                ForEach(recaps) { r in
                    Button { recapRoute = RecapRoute(id: r.id) } label: {
                        ProfileLinkRow("\(r.period) Recap", systemImage: "sparkles",
                                       subtitle: "Sent \(r.receivedAt.formatted(.relative(presentation: .named)))")
                    }
                }
            } header: { ProfileSectionHeader("Their listening") }
        }
    }

    /// Opened from a recap link they sent: go straight on to that recap.
    private func takeRecapRequest() {
        guard let id = state.friendRecapRequest else { return }
        state.friendRecapRequest = nil
        guard state.recaps(from: friend).contains(where: { $0.id == id }) else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { recapRoute = RecapRoute(id: id) }
    }

    // MARK: Header

    private var header: some View {
        HStack(spacing: 14) {
            Avatar(friend: friend, size: 60).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(friend.name).font(.uiTitle3.weight(.semibold)).foregroundStyle(p.text).lineLimit(1)
                ViewThatFits(in: .horizontal) {
                    Text(([friend.location] + [albumsStat]).compactMap { $0 }.joined(separator: " · ")).lineLimit(1)
                    if let albumsStat { Text(albumsStat) }
                }
                .font(.uiSubheadline).foregroundStyle(p.muted)
            }
        }
        .padding(.vertical, 2)
        .accessibilityElement(children: .combine)
    }

    private var albumsStat: String? { count(collection) }

    // MARK: Stats

    /// "20 albums", "20+ albums" while there are more pages, nil before the first page.
    private func count(_ items: AppState.FriendItems) -> String? {
        guard !items.albums.isEmpty else { return nil }
        let n = items.albums.count
        return "\(n.formatted())\(items.reachedEnd ? "" : "+") \(n == 1 && items.reachedEnd ? "album" : "albums")"
    }

    private var common: Int {
        collection.albums.filter { state.libraryAlbum(forBandcampURL: $0.bandcampItemURL) != nil }.count
    }
    private var newCount: Int { state.friendNewKeys(friend.id).count }

    /// The Collection row's subtitle: what you share with them.
    private var collectionStats: String? {
        guard !collection.albums.isEmpty else { return nil }
        let c = common
        return c == 0 ? "None in common yet" : "\(c.formatted()) in common"
    }

    // MARK: Latest

    /// What they added in the last couple of days, else their newest six, as a cover grid.
    @ViewBuilder private var latest: some View {
        let recent = collection.albums.filter { state.albumRecentlyAdded($0, friendID: friend.id) }
        let shown = Array((recent.isEmpty ? collection.albums : recent).prefix(6))
        if !shown.isEmpty {
            Section {
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 12, alignment: .top), count: 3),
                          spacing: 14) {
                    ForEach(shown) { album in
                        FriendAlbumTile(album: album, friend: friend, open: { open(album) })
                    }
                }
                .padding(.vertical, 6)
            } header: { ProfileSectionHeader(recent.isEmpty ? "Latest" : "Recently added") }
        } else if collection.loading || !collection.started {
            Section { ProgressView().frame(maxWidth: .infinity).padding(.vertical, Space.s3) }
        } else if let msg = collection.failed {
            Section { Text(msg).font(.uiSubheadline).foregroundStyle(p.muted) }
        }
    }

    private func open(_ album: Album) {
        if let owned = state.libraryAlbum(forBandcampURL: album.bandcampItemURL) {
            state.openedAlbumID = owned.id   // opens under the sheet, which closes itself
        } else {
            route = ExternalRoute(album: album)
        }
    }
}

/// One cover in a friend's "Recently added" grid: square art, title, artist.
private struct FriendAlbumTile: View {
    let album: Album
    let friend: Friend
    let open: () -> Void
    @EnvironmentObject var state: AppState
    @EnvironmentObject var player: PlayerEngine
    @Environment(\.palette) private var p
    @Environment(\.openURL) private var openURL

    var body: some View {
        Button(action: open) {
            VStack(alignment: .leading, spacing: 4) {
                AlbumArt(album: album, corner: Radius.thumb)
                    .aspectRatio(1, contentMode: .fit)
                Text(album.title).font(.uiCaption.weight(.semibold)).foregroundStyle(p.text).lineLimit(1)
                Text(album.artist).font(.uiCaption).foregroundStyle(p.muted).lineLimit(1)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(album.title), \(album.artist)")
        .contextMenu {
            Button { state.play(album, on: player) } label: { Label("Play", systemImage: "play.fill") }
            if let u = album.bandcampItemURL.flatMap(URL.init(string:)) {
                Button { openURL(u) } label: { Label("Open on Bandcamp", systemImage: "safari") }
            }
        }
    }
}

/// A friend's whole Collection or Wishlist: a searchable inset-grouped list, recent additions first.
struct FriendAlbumsPage: View {
    let friend: Friend
    let wishlist: Bool
    @EnvironmentObject var state: AppState
    @Environment(\.palette) private var p
    @State private var query = ""
    @State private var route: ExternalRoute?

    private var items: AppState.FriendItems { state.friendItems(friend, wishlist: wishlist) }

    private var shown: [Album] {
        let q = query.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { return items.albums }
        return items.albums.filter { $0.title.localizedCaseInsensitiveContains(q) || $0.artist.localizedCaseInsensitiveContains(q) }
    }

    var body: some View {
        List {
            if let msg = items.failed, items.albums.isEmpty {
                Section { Text(msg).font(.uiSubheadline).foregroundStyle(p.muted) }
            } else if items.albums.isEmpty && (items.loading || !items.started) {
                Section { ForEach(0..<6, id: \.self) { _ in AlbumSkeletonRow() } }
            } else {
                let all = shown
                let recent = wishlist ? [] : all.filter { state.albumRecentlyAdded($0, friendID: friend.id) }
                let rest = all.filter { a in !recent.contains { $0.id == a.id } }
                if !recent.isEmpty {
                    Section { ForEach(recent) { row($0) } } header: { ProfileSectionHeader("Recently added") }
                }
                if !rest.isEmpty {
                    Section { ForEach(rest) { row($0) } } header: {
                        if !recent.isEmpty { ProfileSectionHeader("Rest of the collection") }
                    }
                }
                if query.isEmpty, !items.reachedEnd {
                    Section {
                        Button {
                            Task { await state.loadMoreFriend(friend, wishlist: wishlist) }
                        } label: {
                            HStack {
                                Text("Load more").foregroundStyle(p.text)
                                Spacer()
                                if items.loading { ProgressView() }
                            }
                        }
                        .disabled(items.loading)
                    }
                }
            }
        }
        .listStyle(.insetGrouped)
        .scrollContentBackground(.hidden)
        .tint(p.accent)
        .cabinPage()
        .searchable(text: $query, prompt: wishlist ? "Search wishlist" : "Search collection")
        .overlay {
            if !items.albums.isEmpty, shown.isEmpty { ContentUnavailableView.search(text: query) }
            else if items.started, !items.loading, items.failed == nil, items.albums.isEmpty, items.reachedEnd {
                ContentUnavailableView(wishlist ? "No wishlist items" : "No collection items",
                                       systemImage: wishlist ? "heart" : "square.stack")
            }
        }
        .navigationTitle(wishlist ? "Wishlist" : "Collection")
        .navigationSubtitle(friend.name)
        .navigationBarTitleDisplayMode(.inline)
        .navigationDestination(item: $route) { r in
            ExternalAlbumDetailView(album: r.album, note: "In \(friend.name)'s library")
                .environment(\.palette, p)
        }
        .task { state.startFriendList(friend, wishlist: wishlist) }
    }

    private func row(_ album: Album) -> some View {
        FriendAlbumRow(album: album, friend: friend, onOpenExternal: { route = ExternalRoute(album: $0) })
    }
}

/// A pushable external-album route (Album isn't Hashable, so wrap it for `navigationDestination`).
struct ExternalRoute: Identifiable, Hashable {
    let album: Album
    var id: UUID { album.id }
    static func == (l: ExternalRoute, r: ExternalRoute) -> Bool { l.id == r.id }
    func hash(into h: inout Hasher) { h.combine(id) }
}

/// One album in a friend's collection/wishlist, as a standard list row: cover, title (+ Owned / New),
/// artist, their "why I love this" note, and a chevron; Bandcamp and the rest live in the context menu.
struct FriendAlbumRow: View {
    let album: Album
    let friend: Friend
    /// Called for a not-owned album: the parent pushes the external detail page.
    var onOpenExternal: (Album) -> Void
    @EnvironmentObject var state: AppState
    @EnvironmentObject var player: PlayerEngine
    @Environment(\.palette) private var p
    @Environment(\.openURL) private var openURL
    @State private var noteExpanded = false

    private var owned: Album? { state.libraryAlbum(forBandcampURL: album.bandcampItemURL) }
    private var bandcampURL: URL? { album.bandcampItemURL.flatMap(URL.init(string:)) }

    var body: some View {
        let owned = owned
        let isNew = state.albumIsNew(album, friendID: friend.id)
        Button { open() } label: {
            HStack(spacing: 12) {
                AlbumArt(album: album, corner: Radius.thumb).frame(width: 52, height: 52)
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: Space.s2) {
                        Text(album.title).font(.uiBody.weight(.semibold)).foregroundStyle(p.text).lineLimit(1)
                        if owned != nil { tag("Owned") } else if isNew { tag("New") }
                    }
                    Text(album.artist).font(.uiSubheadline).foregroundStyle(p.muted).lineLimit(1)
                    if let why = album.friendReview, !why.isEmpty {
                        Text("“\(why)”").font(.uiSubheadline).italic().foregroundStyle(p.muted2)
                            .lineLimit(noteExpanded ? nil : 2)
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(.top, 1)
                    }
                }
                Spacer(minLength: Space.s2)
                Image(systemName: "chevron.right")
                    .font(.footnote.weight(.semibold)).foregroundStyle(p.muted2)
                    .accessibilityHidden(true)
            }
            .contentShape(Rectangle())
        }
        .contextMenu {
            Button { state.play(album, on: player) } label: { Label("Play", systemImage: "play.fill") }
            if let owned { Button { state.openedAlbumID = owned.id } label: { Label("Go to album", systemImage: "square.stack") } }
            if let why = album.friendReview, !why.isEmpty {
                Button { withAnimation(Motion.settle) { noteExpanded.toggle() } } label: {
                    Label(noteExpanded ? "Collapse note" : "Read full note",
                          systemImage: noteExpanded ? "chevron.up" : "text.quote")
                }
                Button { UIPasteboard.general.string = why } label: { Label("Copy note", systemImage: "doc.on.doc") }
            }
            if let u = bandcampURL {
                Button { openURL(u) } label: { Label("Open on Bandcamp", systemImage: "safari") }
            }
        }
    }

    private func open() {
        if let owned {
            state.openedAlbumID = owned.id   // opens under the sheet, which closes itself
        } else {
            onOpenExternal(album)
        }
    }

    /// A small monochrome tag (the accent is the text colour).
    private func tag(_ text: String) -> some View {
        Text(text).font(.uiCaption.weight(.semibold)).foregroundStyle(p.accentInk)
            .padding(.horizontal, 6).padding(.vertical, 1)
            .background(Capsule().fill(p.accent))
    }
}

/// Shimmering placeholder row while a friend's collection loads.
struct AlbumSkeletonRow: View {
    @Environment(\.palette) private var p
    @State private var shimmer = false
    var body: some View {
        HStack(spacing: Space.s3) {
            RoundedRectangle(cornerRadius: 8, style: .continuous).fill(p.glassFill).frame(width: 52, height: 52)
            VStack(alignment: .leading, spacing: 6) {
                Capsule().fill(p.glassFill).frame(width: 160, height: 13)
                Capsule().fill(p.glassFill).frame(width: 100, height: 11)
            }
            Spacer()
        }
        .padding(.vertical, 4)
        .opacity(shimmer ? 0.45 : 0.9)
        .animation(.easeInOut(duration: 0.9).repeatForever(autoreverses: true), value: shimmer)
        .onAppear { shimmer = true }
    }
}
#endif
