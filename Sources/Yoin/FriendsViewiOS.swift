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
                .font(.system(size: size * 0.42, weight: .bold)).foregroundStyle(p.muted)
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
                    .font(.system(size: size * 0.42, weight: .bold)).foregroundStyle(p.accentInk)
                    .frame(width: size, height: size)
                    .background(Circle().fill(p.accent))
                    .overlay(Circle().strokeBorder(p.page, lineWidth: 2))
            }
        }
        .accessibilityLabel("Owned by \(friends.map(\.name).joined(separator: ", "))")
    }
}

// MARK: - Friends browser

/// The Friends half of the people sheet: the fans you follow, those with new music first (under
/// their own heading), the rest below. Pushes a friend's page onto the sheet's navigation stack.
struct FriendsList: View {
    @Binding var selectedFriend: Friend?
    @EnvironmentObject var state: AppState
    @Environment(\.palette) private var p

    var body: some View {
        content
            .task { if state.isConnected { await state.syncFriends() } }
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
                List(0..<8, id: \.self) { _ in
                    FriendSkeletonRow().listRowBackground(Color.clear).listRowSeparator(.hidden)
                }
                .listStyle(.plain).scrollContentBackground(.hidden)
            case .failed(let msg):
                ContentUnavailableView("Couldn’t load friends", systemImage: "person.2.slash",
                                       description: Text(msg))
            default:
                ContentUnavailableView("No friends yet", systemImage: "person.2",
                                       description: Text("Follow fans on Bandcamp to see their collections here."))
            }
        } else {
            let fresh = state.friends.filter { state.friendHasNew($0.id) }
            let rest = state.friends.filter { !state.friendHasNew($0.id) }
            List {
                if !fresh.isEmpty {
                    Section { rows(fresh) } header: { if !rest.isEmpty { header("With New Music") } }
                }
                Section { rows(rest) } header: { if !fresh.isEmpty, !rest.isEmpty { header("Up to Date") } }
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            // Clear the mini-player pinned at the sheet's bottom edge so the last row isn't hidden.
            .contentMargins(.bottom, Space.s7 * 2, for: .scrollContent)
            .refreshable { await state.syncFriends(force: true) }
        }
    }

    private func header(_ title: String) -> some View {
        Text(title).font(.uiSubheadline.weight(.semibold)).foregroundStyle(p.muted2)
            .textCase(nil)
            .accessibilityAddTraits(.isHeader)
    }

    private func rows(_ friends: [Friend]) -> some View {
        ForEach(friends) { friend in
            // Programmatic push so the whole card (chevron included) is one tap target,
            // instead of a NavigationLink whose disclosure arrow sits outside the card.
            Button { selectedFriend = friend } label: { friendRow(friend) }
                .buttonStyle(.plain)
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
                .listRowInsets(EdgeInsets(top: 4, leading: Space.s4, bottom: 4, trailing: Space.s4))
        }
    }

    @ViewBuilder private func friendRow(_ friend: Friend) -> some View {
        let newCount = state.friendNewKeys(friend.id).count
        HStack(spacing: Space.s4) {
            Avatar(friend: friend, size: 48)
                // Accent dot when this friend has added music since you last looked.
                .overlay(alignment: .topTrailing) {
                    if newCount > 0 {
                        Circle().fill(p.accent).frame(width: 13, height: 13)
                            .overlay(Circle().strokeBorder(p.page, lineWidth: 2))
                            .offset(x: 2, y: -2)
                    }
                }
            VStack(alignment: .leading, spacing: 2) {
                Text(friend.name).font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(p.text).lineLimit(1)
                if newCount > 0 {
                    Text("\(newCount) new record\(newCount == 1 ? "" : "s")")
                        .font(.system(size: 14, weight: .medium)).foregroundStyle(p.accent).lineLimit(1)
                } else if let loc = friend.location {
                    Text(loc).font(.system(size: 14)).foregroundStyle(p.muted).lineLimit(1)
                }
            }
            Spacer(minLength: 0)
            Image(systemName: "chevron.right").font(.system(size: 14, weight: .semibold))
                .foregroundStyle(p.muted2)
        }
        .padding(Space.s3)
        .contentShape(Rectangle())
        .cardSurface(18)   // the shared page card (raised white in white mode), matching the album rows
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

struct FriendDetailView: View {
    let friend: Friend
    @EnvironmentObject var state: AppState
    @EnvironmentObject var player: PlayerEngine
    @Environment(\.palette) private var p
    @Environment(\.openURL) private var openURL
    @State private var wishlist = false
    /// External (not-owned) album to push. Driven programmatically so the *whole* row is one tap
    /// target — a NavigationLink-in-label inside a List only navigates from the disclosure arrow.
    @State private var route: ExternalRoute?

    private var items: AppState.FriendItems { state.friendItems(friend, wishlist: wishlist) }

    var body: some View {
        List {
            Section {
                VStack(spacing: Space.s3) {
                    Avatar(friend: friend, size: 88)
                    Text(friend.name).font(.system(size: 22, weight: .bold)).foregroundStyle(p.text)
                    if let loc = friend.location {
                        Text(loc).font(.system(size: 14)).foregroundStyle(p.muted)
                    }
                    Picker("", selection: $wishlist) {
                        Text("Collection").tag(false)
                        Text("Wishlist").tag(true)
                    }
                    .pickerStyle(.segmented)
                    .padding(.top, Space.s2)
                }
                .frame(maxWidth: .infinity)
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
            }

            if let msg = items.failed, items.albums.isEmpty {
                Text(msg).font(.system(size: 14)).foregroundStyle(p.muted).listRowBackground(Color.clear)
            } else if items.albums.isEmpty && (items.loading || !items.started) {
                ForEach(0..<6, id: \.self) { _ in
                    AlbumSkeletonRow().listRowBackground(Color.clear).listRowSeparator(.hidden)
                }
            } else if items.albums.isEmpty {
                ContentUnavailableView(wishlist ? "No wishlist items" : "No collection items",
                                       systemImage: wishlist ? "heart" : "square.stack")
                    .listRowBackground(Color.clear)
            } else {
                // Collection: surface what this friend added since you last looked in a
                // "Recently added" section, then the rest below a header. (Wishlist stays flat.)
                let recent = wishlist ? [] : items.albums.filter { state.albumRecentlyAdded($0, friendID: friend.id) }
                if !recent.isEmpty {
                    let rest = items.albums.filter { !state.albumRecentlyAdded($0, friendID: friend.id) }
                    Section { ForEach(recent) { albumRow($0) } }
                        header: { sectionHeader("Recently added") }
                    if !rest.isEmpty {
                        Section { ForEach(rest) { albumRow($0) } }
                            header: { sectionHeader("Rest of the collection") }
                    }
                } else {
                    ForEach(items.albums) { albumRow($0) }
                }
                if !items.reachedEnd {
                    Button {
                        Task { await state.loadMoreFriend(friend, wishlist: wishlist) }
                    } label: {
                        HStack { Spacer()
                            if items.loading { ProgressView() } else { Text("Load more").font(.system(size: 15, weight: .semibold)) }
                            Spacer() }
                    }
                    .disabled(items.loading)
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
                }
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        // Clear the mini-player pinned at the sheet's bottom edge so the last row isn't hidden.
        .contentMargins(.bottom, Space.s7 * 2, for: .scrollContent)
        .cabinPage()
        .navigationTitle(friend.name)
        .navigationBarTitleDisplayMode(.inline)
        .navigationDestination(item: $route) { r in
            ExternalAlbumDetailView(album: r.album, note: "In \(friend.name)'s library")
                .environment(\.palette, p)
        }
        .task(id: wishlist) { state.startFriendList(friend, wishlist: wishlist) }
        .onDisappear { state.markFriendSeen(friend.id) }   // everything shown is now "seen"
    }

    @ViewBuilder private func albumRow(_ album: Album) -> some View {
        FriendAlbumRow(album: album, friend: friend,
                       onOpenExternal: { route = ExternalRoute(album: $0) })
            .listRowBackground(Color.clear)
            .listRowSeparator(.hidden)
            .listRowInsets(EdgeInsets(top: 4, leading: Space.s4, bottom: 4, trailing: Space.s4))
    }

    private func sectionHeader(_ title: String) -> some View {
        SectionTitle(title)
            .textCase(nil)
            .listRowInsets(EdgeInsets(top: Space.s4, leading: Space.s4, bottom: 4, trailing: Space.s4))
    }
}

/// A pushable external-album route (Album isn't Hashable, so wrap it for `navigationDestination`).
struct ExternalRoute: Identifiable, Hashable {
    let album: Album
    var id: UUID { album.id }
    static func == (l: ExternalRoute, r: ExternalRoute) -> Bool { l.id == r.id }
    func hash(into h: inout Hasher) { h.combine(id) }
}

/// One album in a friend's collection/wishlist: cover, title (+ OWNED / NEW tags), artist, an
/// expandable "why I love this" note, an inline Bandcamp button, and a rich context menu.
struct FriendAlbumRow: View {
    let album: Album
    let friend: Friend
    /// Called for a not-owned album — the parent pushes the external detail page. Passing this up
    /// (instead of a NavigationLink here) is what makes the whole card, not just an arrow, tappable.
    var onOpenExternal: (Album) -> Void
    @EnvironmentObject var state: AppState
    @EnvironmentObject var player: PlayerEngine
    @Environment(\.palette) private var p
    @Environment(\.openURL) private var openURL
    @State private var noteExpanded = false

    private var owned: Album? { state.libraryAlbum(forBandcampURL: album.bandcampItemURL) }
    private var bandcampURL: URL? { album.bandcampItemURL.flatMap(URL.init(string:)) }

    @ViewBuilder private var rowContent: some View {
        let owned = owned
        let isNew = state.albumIsNew(album, friendID: friend.id)
        HStack(alignment: .top, spacing: Space.s3) {
            AlbumArt(album: album, corner: 8).frame(width: 52, height: 52)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: Space.s2) {
                    Text(album.title).font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(p.text).lineLimit(1)
                    if owned != nil { tag("OWNED", bg: p.accent, fg: p.accentInk) }
                    else if isNew { tag("NEW", bg: p.accent.opacity(0.9), fg: p.accentInk) }
                }
                Text(album.artist).font(.system(size: 13)).foregroundStyle(p.muted).lineLimit(1)
                if let why = album.friendReview, !why.isEmpty {
                    Text("“\(why)”").font(.system(size: 13)).italic().foregroundStyle(p.muted2)
                        .lineLimit(noteExpanded ? nil : 3)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.top, 1)
                }
            }
            Spacer(minLength: 0)
            if bandcampURL != nil {
                Button { if let u = bandcampURL { openURL(u) } } label: {
                    Image(systemName: "bag").font(.system(size: 15)).foregroundStyle(p.muted)
                        .frame(width: 40, height: 40)
                }
                .buttonStyle(.plain)
                .glass(in: Circle(), interactive: true)   // native Liquid Glass secondary control
            }
        }
        .padding(Space.s3)
        .contentShape(Rectangle())
    }

    var body: some View {
        // One Button = one tap target across the whole card. The nested bag button keeps its own
        // (smaller) hit region, and long-press still opens the context menu.
        Button { open() } label: { rowContent }
        .buttonStyle(.plain)
        .cardSurface(18)   // the shared page card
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

    private func tag(_ text: String, bg: Color, fg: Color) -> some View {
        Text(text).font(.system(size: 9, weight: .bold)).kerning(0.5).foregroundStyle(fg)
            .padding(.horizontal, 5).padding(.vertical, 2)
            .background(Capsule().fill(bg))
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
