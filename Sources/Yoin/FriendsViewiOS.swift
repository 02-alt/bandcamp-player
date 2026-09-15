#if os(iOS)
import SwiftUI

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

struct FriendsRootView: View {
    @EnvironmentObject var state: AppState
    @Environment(\.palette) private var p
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            content
                .navigationTitle("Friends")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar { ToolbarItem(placement: .topBarTrailing) { Button("Done") { dismiss() } } }
                .navigationDestination(for: Friend.self) { FriendDetailView(friend: $0) }
                .task { await state.syncFriends() }
        }
        .environment(\.palette, p)
    }

    @ViewBuilder private var content: some View {
        if state.friends.isEmpty {
            switch state.friendsLoad {
            case .loading:
                ProgressView().controlSize(.large).frame(maxWidth: .infinity, maxHeight: .infinity)
            case .failed(let msg):
                ContentUnavailableView("Couldn’t load friends", systemImage: "person.2.slash",
                                       description: Text(msg))
            default:
                ContentUnavailableView("No friends yet", systemImage: "person.2",
                                       description: Text("Follow fans on Bandcamp to see their collections here."))
            }
        } else {
            List(state.friends) { friend in
                NavigationLink(value: friend) {
                    HStack(spacing: Space.s4) {
                        Avatar(friend: friend, size: 48)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(friend.name).font(.system(size: 17, weight: .semibold))
                                .foregroundStyle(p.text).lineLimit(1)
                            if let loc = friend.location {
                                Text(loc).font(.system(size: 14)).foregroundStyle(p.muted).lineLimit(1)
                            }
                        }
                    }
                    .padding(.vertical, 2)
                }
                .listRowBackground(Color.clear)
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
        }
    }
}

struct FriendDetailView: View {
    let friend: Friend
    @EnvironmentObject var state: AppState
    @EnvironmentObject var player: PlayerEngine
    @Environment(\.palette) private var p
    @Environment(\.openURL) private var openURL
    @State private var wishlist = false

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
                HStack { Spacer(); ProgressView(); Spacer() }.listRowBackground(Color.clear)
            } else if items.albums.isEmpty {
                Text(wishlist ? "No wishlist items." : "No collection items.")
                    .font(.system(size: 14)).foregroundStyle(p.muted).listRowBackground(Color.clear)
            } else {
                ForEach(items.albums) { album in
                    row(album)
                        .listRowBackground(Color.clear)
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
                }
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .navigationTitle(friend.name)
        .navigationBarTitleDisplayMode(.inline)
        .task(id: wishlist) { state.startFriendList(friend, wishlist: wishlist) }
    }

    @ViewBuilder private func row(_ album: Album) -> some View {
        let owned = state.libraryAlbum(forBandcampURL: album.bandcampItemURL)
        Button {
            if let owned { state.openedAlbumID = owned.id }
            else { state.play(album, on: player) }
        } label: {
            HStack(alignment: .top, spacing: Space.s3) {
                AlbumArt(album: album, corner: 8).frame(width: 52, height: 52)
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: Space.s2) {
                        Text(album.title).font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(p.text).lineLimit(1)
                        if owned != nil {
                            Text("OWNED").font(.system(size: 9, weight: .bold)).kerning(0.5)
                                .foregroundStyle(p.accentInk)
                                .padding(.horizontal, 5).padding(.vertical, 2)
                                .background(Capsule().fill(p.accent))
                        }
                    }
                    Text(album.artist).font(.system(size: 13)).foregroundStyle(p.muted).lineLimit(1)
                    if let why = album.friendReview, !why.isEmpty {
                        Text("“\(why)”").font(.system(size: 13)).italic().foregroundStyle(p.muted2)
                            .lineLimit(3).padding(.top, 1)
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(.vertical, 4).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .contextMenu {
            Button { state.play(album, on: player) } label: { Label("Play", systemImage: "play.fill") }
            if let owned { Button { state.openedAlbumID = owned.id } label: { Label("Go to album", systemImage: "square.stack") } }
            if let s = album.bandcampItemURL, let url = URL(string: s) {
                Button { openURL(url) } label: { Label("Open on Bandcamp", systemImage: "safari") }
            }
        }
    }
}
#endif
