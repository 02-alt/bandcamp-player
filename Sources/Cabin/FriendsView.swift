import SwiftUI
import AppKit
import CabinCore

/// The "Friends" drawer: slides in from the right (like Up Next) over a scrim. Lists the fans
/// you follow on Bandcamp, and — once you pick one — their collection and wishlist with the
/// "why I love this" note they wrote on each owned album. Everything streams as a preview.
struct FriendsView: View {
    @EnvironmentObject var state: AppState
    @Environment(\.palette) private var p

    var body: some View {
        GeometryReader { geo in
        ZStack(alignment: .topTrailing) {
            // Scrim — tap to dismiss.
            Color.black.opacity(0.001)
                .contentShape(Rectangle())
                .onTapGesture { close() }

            panel
                // Never wider than the window: shrink with it instead of clipping past the edge.
                .frame(width: min(360, geo.size.width - Space.s4 * 2))
                .frame(maxHeight: .infinity)
                .padding(Space.s4)
                // Start below the title bar so the drawer never covers its toolbar buttons.
                .padding(.top, WindowSize.titlebarHeight - Space.s4)
        }
        .frame(width: geo.size.width, height: geo.size.height)
        }
        .ignoresSafeArea()
        .background(
            Button("") { close() }.keyboardShortcut(.escape, modifiers: []).hidden()
        )
    }

    @ViewBuilder private var panel: some View {
        VStack(alignment: .leading, spacing: Space.s4) {
            if let friend = state.openedFriend {
                // A friend's page has its own tabs and a back button, so the Profile | Friends
                // switch steps aside — only ever one row of tabs on screen.
                FriendDetail(friend: friend)
            } else {
                topBar
                switch state.peopleTab {
                case .profile: ProfileTab()
                case .friends: friendsList
                }
            }
        }
        .padding(Space.s5)
        .frame(maxHeight: .infinity, alignment: .top)
        // Plain native glass (no scrim, glow or shadow); the controls on it are bordered.
        .panelGlass(in: RoundedRectangle(cornerRadius: Radius.card, style: .continuous))
    }

    private func close() {
        if let f = state.openedFriend { state.markFriendSeen(f.id) }
        state.friendsOpen = false
    }

    // MARK: Profile | Friends

    private var topBar: some View {
        HStack(spacing: Space.s2) {
            tabButton("Profile", .profile)
            tabButton("Friends", .friends, news: state.isConnected ? state.friendsWithNews : 0)
            Button { close() } label: {
                Image(systemName: "xmark").font(.uiTitle3.weight(.medium)).frame(width: 22, height: 22)
            }
            .modifier(OnGlassButton(shape: .circle)).controlSize(.large)
            .tip("Close")
        }
    }

    private func tabButton(_ label: String, _ t: PeopleTab, news: Int = 0) -> some View {
        let on = state.peopleTab == t
        return Button {
            withAnimation(Motion.glide) { state.peopleTab = t }
            if t == .friends, state.isConnected { state.openFriends() }
        } label: {
            HStack(spacing: Space.s2) {
                Text(label).font(.uiCallout.weight(.semibold))
                if news > 0 {
                    // Same "new" dot as on a friend's photo: someone added music.
                    Circle().fill(on ? p.accentInk : p.accent).frame(width: 7, height: 7)
                        .accessibilityHidden(true)
                }
            }
            .frame(maxWidth: .infinity)
        }
        .modifier(OnGlassButton(prominent: on)).controlSize(.large)
        .accessibilityLabel(news > 0 ? "\(label), \(news) with new music" : label)
        .accessibilityAddTraits(on ? [.isSelected] : [])
    }

    // MARK: Friends list

    private var friendsList: some View {
        VStack(alignment: .leading, spacing: Space.s4) {
            if !state.recapsFromOthers.isEmpty { recapsSection }

            switch state.friendsLoad {
            case _ where !state.isConnected:
                note("Connect your Bandcamp account to see the fans you follow.", systemImage: "person.2")
            case .loading where state.friends.isEmpty:
                OrbLoadingRow(text: "Loading the fans you follow…", size: 56)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            case .failed(let msg):
                note(msg, systemImage: "exclamationmark.triangle")
            case .loaded where state.friends.isEmpty:
                note("You're not following any Bandcamp fans yet.", systemImage: "person.2")
            default:
                // Fans with something new first, under their own heading; the rest below.
                let fresh = state.friends.filter { state.friendHasNew($0.id) }
                let rest = state.friends.filter { !state.friendHasNew($0.id) }
                ScrollView {
                    VStack(alignment: .leading, spacing: Space.s2) {
                        if !fresh.isEmpty && !rest.isEmpty { listHeader("With New Music") }
                        ForEach(fresh) { friend in
                            FriendRow(friend: friend) { state.openFriend(friend) }
                        }
                        if !fresh.isEmpty && !rest.isEmpty { listHeader("Up to Date").padding(.top, Space.s2) }
                        ForEach(rest) { friend in
                            FriendRow(friend: friend) { state.openFriend(friend) }
                        }
                    }
                }
                .scrollIndicators(.never)
            }
        }
    }

    /// Recaps from people you don't follow (newest first) — reopen one as a page. Friends' recaps
    /// live on their own page, under the Recap tab.
    private var recapsSection: some View {
        VStack(alignment: .leading, spacing: Space.s2) {
            GroupTitle("Recaps")
            ForEach(state.recapsFromOthers.prefix(3)) { r in
                Button { state.openReceivedRecap(r.id) } label: {
                    HStack(spacing: Space.s3) {
                        RecapMonogram(name: r.senderName, size: 40)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(r.senderName).font(.uiBody.weight(.semibold)).foregroundStyle(p.text).lineLimit(1)
                            Text("\(r.period) recap · \(r.receivedAt.formatted(.relative(presentation: .named)))")
                                .font(.uiCallout).foregroundStyle(p.muted).lineLimit(1)
                        }
                        Spacer(minLength: 0)
                        Image(systemName: "chevron.right").font(.uiCallout.weight(.semibold)).foregroundStyle(p.muted2)
                    }
                    .padding(Space.s2)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.soft(hover: 1.0, press: Press.medium, brighten: 0))
                .contextMenu {
                    Button("Remove Recap", role: .destructive) { state.deleteReceivedRecap(r.id) }
                }
            }
            Divider().overlay(p.edgeSoft).padding(.top, Space.s1)
        }
    }

    private func listHeader(_ title: String) -> some View {
        Text(title).font(.uiSubheadline.weight(.semibold)).foregroundStyle(p.muted2)
            .padding(.horizontal, Space.s3)
            .accessibilityAddTraits(.isHeader)
    }

    private func note(_ text: String, systemImage: String) -> some View {
        VStack(spacing: Space.s3) {
            Image(systemName: systemImage).font(.system(size: 24)).foregroundStyle(p.muted2).accessibilityHidden(true)
            Text(text).font(.uiBody).foregroundStyle(p.muted).multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// One friend row in the drawer: avatar + name + location.
private struct FriendRow: View {
    let friend: Friend
    let open: () -> Void
    @EnvironmentObject var state: AppState
    @Environment(\.palette) private var p
    @State private var hovering = false

    var body: some View {
        let newCount = state.friendNewKeys(friend.id).count
        return Button(action: open) {
            HStack(spacing: Space.s3) {
                Avatar(friend: friend, size: 40)
                    .overlay(alignment: .topTrailing) {
                        if newCount > 0 {   // added something since you last looked
                            Circle().fill(p.accent)
                                .frame(width: 10, height: 10)
                                .overlay(Circle().strokeBorder(p.page, lineWidth: 2))
                                .offset(x: 2, y: -2)
                        }
                    }
                VStack(alignment: .leading, spacing: 1) {
                    Text(friend.name).font(.uiBody.weight(.semibold)).lineLimit(1).foregroundStyle(p.text)
                    if newCount > 0 {
                        Text(newCount == 1 ? "1 new record" : "\(newCount) new records")
                            .font(.uiSubheadline.weight(.semibold)).foregroundStyle(p.accent).lineLimit(1)
                    } else if let r = state.recaps(from: friend).first,
                              r.receivedAt > Date().addingTimeInterval(-7 * 86_400) {
                        Text("Sent you their \(r.period) recap")
                            .font(.uiSubheadline.weight(.semibold)).foregroundStyle(p.accent).lineLimit(1)
                    } else if let loc = friend.location {
                        Text(loc).font(.uiSubheadline).foregroundStyle(p.muted).lineLimit(1)
                    }
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.right").font(.uiSubheadline.weight(.semibold)).foregroundStyle(p.muted2)
            }
            .padding(.vertical, Space.s2).padding(.horizontal, Space.s3)
            .background(RoundedRectangle(cornerRadius: Radius.sm, style: .continuous)
                .fill(hovering ? p.glassFill : .clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.soft(hover: 1.0, press: Press.medium, brighten: 0))
        .onHover { hovering = $0 }
    }
}

/// A circular Bandcamp fan avatar, falling back to a monogram when there's no photo.
struct Avatar: View {
    let friend: Friend
    var size: CGFloat = 44
    @Environment(\.palette) private var p

    var body: some View {
        Circle()
            .fill(p.glassFill)
            .overlay {
                if let url = friend.avatarURL {
                    CachedRemoteImage(url: url) { monogram }
                } else {
                    monogram
                }
            }
            .frame(width: size, height: size)
            .clipShape(Circle())
            .overlay(Circle().strokeBorder(p.edgeSoft, lineWidth: 1))
    }

    private var monogram: some View {
        Text(String(friend.name.prefix(1)).uppercased())
            .font(.system(size: size * 0.42, weight: .bold))
            .foregroundStyle(p.muted)
    }
}

/// The "macaron": overlapping circular avatars of followed friends who own an album —
/// "people you follow own this." Shows up to 3, then "+N".
struct OwnersMacaron: View {
    let owners: [Friend]
    var size: CGFloat = 24
    /// Off where a richer hover (FriendOwnersNote's card) already names them.
    var tooltip = true

    var body: some View {
        let shown = Array(owners.prefix(3))
        let extra = owners.count - shown.count
        HStack(spacing: -size * 0.42) {
            ForEach(shown) { f in
                Avatar(friend: f, size: size)
                    .overlay(Circle().strokeBorder(.white.opacity(0.9), lineWidth: 1.5))
            }
            if extra > 0 {
                Text("+\(extra)")
                    .font(.system(size: size * 0.4, weight: .bold))
                    .foregroundStyle(.white)
                    .frame(width: size, height: size)
                    .background(Circle().fill(.black.opacity(0.7)))
                    .overlay(Circle().strokeBorder(.white.opacity(0.9), lineWidth: 1.5))
            }
        }
        .shadow(color: .black.opacity(0.45), radius: 4, y: 2)
        .help(tooltip ? helpText : "")
        .accessibilityLabel(helpText)
    }

    var helpText: String {
        let names = owners.map(\.name)
        let list: String
        switch names.count {
        case 0: return ""
        case 1: list = names[0]
        case 2: list = "\(names[0]) and \(names[1])"
        default: list = names.dropLast().joined(separator: ", ") + ", and \(names.last!)"
        }
        return "People you follow own this: \(list)"
    }
}

/// "Someone you follow owns this" with the avatar stack. Hovering it (or the card itself) opens a
/// small card above listing each friend — avatar, name, city — and clicking one opens their page.
/// A native popover, so Esc and clicking elsewhere close it too.
struct FriendOwnersNote: View {
    let owners: [Friend]
    var size: CGFloat = 24
    @EnvironmentObject var state: AppState
    @Environment(\.palette) private var p
    @State private var overSource = false
    @State private var overCard = false
    @State private var shown = false
    @State private var pending: Task<Void, Never>?

    var body: some View {
        HStack(spacing: Space.s2) {
            OwnersMacaron(owners: owners, size: size, tooltip: false)
            Text(owners.count == 1 ? "Someone you follow owns this"
                                   : "\(owners.count) people you follow own this")
                .font(.uiCallout).foregroundStyle(p.muted).lineLimit(1)
        }
        .contentShape(Rectangle())
        .onHover { overSource = $0; settle() }
        .popover(isPresented: $shown, arrowEdge: .top) {
            card.onHover { overCard = $0; settle() }
                // Solid, not the default clear glass: over the big title the glass let the
                // letters show through the names.
                .presentationBackground(p.scheme == .dark ? Color(white: 0.14) : Color(white: 0.98))
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(OwnersMacaron(owners: owners).helpText)
        .accessibilityHint("Shows who they are")
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { shown = true }
        // QA hook: CABIN_OWNERS_CARD=1 opens the card a few seconds after launch (screenshots
        // without pointer input).
        .task {
            guard ProcessInfo.processInfo.environment["CABIN_OWNERS_CARD"] == "1" else { return }
            try? await Task.sleep(for: .seconds(4))
            shown = true
        }
    }

    /// Open after a short dwell (so sweeping past doesn't pop it), close a beat after the pointer
    /// leaves both the note and the card (so it survives the trip from one to the other).
    private func settle() {
        pending?.cancel()
        let want = overSource || overCard
        guard want != shown else { return }
        pending = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(want ? 300 : 250))
            guard !Task.isCancelled else { return }
            shown = want
        }
    }

    private var card: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("In their collections").font(.uiSubheadline).foregroundStyle(p.muted2)
                .padding(.horizontal, Space.s2).padding(.bottom, 2)
                .accessibilityAddTraits(.isHeader)
            ScrollView {
                VStack(spacing: 2) {
                    ForEach(owners) { f in
                        Button { open(f) } label: { row(f) }
                            .buttonStyle(.plain)
                            .hoverHighlight(cornerRadius: Radius.row)
                            .help("Open \(f.name)")
                    }
                }
            }
            .scrollIndicators(.never)
            .frame(maxHeight: 6 * 42)
            .fixedSize(horizontal: false, vertical: owners.count <= 6)
        }
        .padding(Space.s2)
        .frame(width: 240)
    }

    private func row(_ f: Friend) -> some View {
        HStack(spacing: Space.s3) {
            Avatar(friend: f, size: 28)
            VStack(alignment: .leading, spacing: 0) {
                Text(f.name).font(.uiBody.weight(.semibold)).foregroundStyle(p.text).lineLimit(1)
                if let loc = f.location, !loc.isEmpty {
                    Text(loc).font(.uiSubheadline).foregroundStyle(p.muted2).lineLimit(1)
                }
            }
            Spacer(minLength: 0)
            Image(systemName: "chevron.right").font(.uiSubheadline.weight(.semibold))
                .foregroundStyle(p.muted2).accessibilityHidden(true)
        }
        .padding(.horizontal, Space.s2).padding(.vertical, 5)
        .contentShape(Rectangle())
    }

    private func open(_ f: Friend) {
        pending?.cancel()
        shown = false
        state.openFriends()
        state.openFriend(f)
    }
}

// MARK: - Friend detail (collection / wishlist tabs)

private struct FriendDetail: View {
    let friend: Friend
    @EnvironmentObject var state: AppState
    @Environment(\.palette) private var p
    @State private var tab: Tab = .collection

    private enum Tab { case collection, wishlist, recap }

    var body: some View {
        VStack(alignment: .leading, spacing: Space.s4) {
            header
            tabs
            content
        }
        .task(id: friend.id) { await state.startFriendList(friend, wishlist: false) }
        .onAppear(perform: takeRecapRequest)
        .onChange(of: state.friendOpensOnRecap) { _, _ in takeRecapRequest() }
    }

    /// Opened from a recap's arrival card → land on the Recap tab.
    private func takeRecapRequest() {
        guard state.friendOpensOnRecap else { return }
        state.friendOpensOnRecap = false
        if !state.recaps(from: friend).isEmpty { tab = .recap }
    }

    private var header: some View {
        HStack(spacing: Space.s3) {
            Button {
                state.markFriendSeen(friend.id)
                withAnimation(.easeInOut(duration: 0.15)) { state.openedFriend = nil }
            } label: {
                Image(systemName: "chevron.left").font(.system(size: 14, weight: .semibold))
                    .frame(width: 20, height: 20)
            }
            .modifier(OnGlassButton(shape: .circle))
            .tip("Back to friends")

            Avatar(friend: friend, size: 34)
            VStack(alignment: .leading, spacing: 0) {
                Text(friend.name).font(.uiTitle3.weight(.bold)).foregroundStyle(p.text).lineLimit(1)
                if let loc = friend.location {
                    Text(loc).font(.uiSubheadline).foregroundStyle(p.muted).lineLimit(1)
                }
            }
            Spacer(minLength: 0)
            Button {
                state.markFriendSeen(friend.id)
                state.friendsOpen = false
            } label: {
                Image(systemName: "xmark").font(.uiTitle3.weight(.medium)).frame(width: 22, height: 22)
            }
            .modifier(OnGlassButton(shape: .circle)).controlSize(.large)
            .tip("Close friends")
        }
    }

    private var tabs: some View {
        HStack(spacing: Space.s2) {
            tabButton("Collection", .collection)
            tabButton("Wishlist", .wishlist)
            if !state.recaps(from: friend).isEmpty { tabButton("Recap", .recap) }
        }
    }

    private func tabButton(_ label: String, _ t: Tab) -> some View {
        let on = tab == t
        return Button {
            withAnimation(Motion.glide) { tab = t }
            if t != .recap { Task { await state.startFriendList(friend, wishlist: t == .wishlist) } }
        } label: {
            Text(label).font(.uiCallout.weight(.semibold))
                .frame(maxWidth: .infinity)
        }
        .modifier(OnGlassButton(prominent: on))
        .accessibilityAddTraits(on ? [.isSelected] : [])
    }

    @ViewBuilder private var content: some View {
        let recaps = state.recaps(from: friend)
        if tab == .recap, !recaps.isEmpty {
            FriendRecapTab(friend: friend, recaps: recaps)
        } else {
            listContent
        }
    }

    @ViewBuilder private var listContent: some View {
        let wishlist = tab == .wishlist
        let items = state.friendItems(friend.id, wishlist: wishlist)

        if let msg = items.failed, items.albums.isEmpty {
            centered(msg, systemImage: "exclamationmark.triangle")
        } else if items.albums.isEmpty && (items.loading || !items.started) {
            // Preview the incoming rows with shimmering skeletons instead of a blank wait.
            ScrollView {
                LazyVStack(spacing: Space.s2) {
                    ForEach(0..<8, id: \.self) { _ in
                        SkeletonRow().padding(.vertical, Space.s2)
                    }
                }
            }
            .scrollDisabled(true)
            .scrollIndicators(.never)
        } else if items.albums.isEmpty {
            centered(wishlist ? "Their wishlist is empty." : "Nothing in their collection.",
                     systemImage: wishlist ? "heart" : "square.stack")
        } else {
            ScrollView {
                LazyVStack(spacing: Space.s2) {
                    // Surface what this friend added since you last looked in a "Recently added"
                    // section, the rest below its own header. (Wishlist stays a flat list.)
                    // Single partition pass (one albumIsNew lookup per album) into recent / rest.
                    let (recent, rest) = partitionRecent(items.albums, wishlist: wishlist)
                    if !recent.isEmpty {
                        sectionHeader("Recently Added")
                        ForEach(recent) { albumRow($0, wishlist: wishlist) }
                        if !rest.isEmpty {
                            sectionHeader("Rest of the Collection")
                            ForEach(rest) { albumRow($0, wishlist: wishlist) }
                        }
                    } else {
                        ForEach(items.albums) { albumRow($0, wishlist: wishlist) }
                    }

                    if !items.reachedEnd {
                        Button {
                            Task { await state.loadMoreFriend(friend, wishlist: wishlist) }
                        } label: {
                            HStack(spacing: Space.s2) {
                                if items.loading { OrbLoader(size: 16) }
                                Text(items.loading ? "Loading…" : "Load more")
                                    .font(.uiCallout.weight(.semibold))
                            }
                            .frame(maxWidth: .infinity)
                        }
                        .modifier(OnGlassButton())
                        .controlSize(.large)
                        .disabled(items.loading)
                        .padding(.top, Space.s3)
                    }
                }
            }
            .scrollIndicators(.never)
        }
    }

    /// Split a friend's collection into recently-added vs the rest in one pass (one `albumIsNew`
    /// lookup per album). Wishlist isn't split, so it all goes to `rest`.
    private func partitionRecent(_ albums: [Album], wishlist: Bool) -> ([Album], [Album]) {
        guard !wishlist else { return ([], albums) }
        var recent: [Album] = [], rest: [Album] = []
        for a in albums {
            if state.albumIsNew(a, friendID: friend.id) { recent.append(a) } else { rest.append(a) }
        }
        return (recent, rest)
    }

    @ViewBuilder private func albumRow(_ album: Album, wishlist: Bool) -> some View {
        // The section header now carries "new"-ness, so the per-row NEW badge is dropped here.
        FriendAlbumRow(album: album, isNew: false,
                       note: "In \(friend.name)'s \(wishlist ? "wishlist" : "library")")
    }

    private func sectionHeader(_ title: String) -> some View {
        GroupTitle(title)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.top, Space.s3).padding(.bottom, 2)
    }

    private func centered(_ text: String, systemImage: String) -> some View {
        VStack(spacing: Space.s3) {
            Image(systemName: systemImage).font(.system(size: 24)).foregroundStyle(p.muted2).accessibilityHidden(true)
            Text(text).font(.uiBody).foregroundStyle(p.muted).multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// A friend's album as a compact row: cover + title/artist, their "why" note, tap to preview.
private struct FriendAlbumRow: View {
    let album: Album
    var isNew: Bool = false
    var note: String = "In their library"
    /// Your copy when it was matched some other way than its Bandcamp URL (e.g. title + artist).
    var ownedOverride: Album? = nil
    /// Replaces the artist line (e.g. "Artist · 42 plays").
    var subtitle: String? = nil
    @EnvironmentObject var state: AppState
    @EnvironmentObject var player: PlayerEngine
    @Environment(\.palette) private var p
    @State private var hovering = false
    @State private var noteExpanded = false

    /// The user's own copy of this album, if they own it too.
    private var owned: Album? { ownedOverride ?? state.libraryAlbum(forBandcampURL: album.bandcampItemURL) }

    private var newBadge: some View {
        Text("NEW")
            .font(.system(size: 8, weight: .bold)).kerning(0.5)
            .foregroundStyle(p.accent)
            .padding(.vertical, 2).padding(.horizontal, 5)
            .background(Capsule().fill(p.accent.opacity(0.16)))
            .overlay(Capsule().strokeBorder(p.accent.opacity(0.5), lineWidth: 1))
            .fixedSize()
            .accessibilityLabel("Added since you last looked")
    }

    private var ownedBadge: some View {
        Text("OWNED")
            .font(.system(size: 8, weight: .bold)).kerning(0.5)
            .foregroundStyle(p.accentInk)
            .padding(.vertical, 2).padding(.horizontal, 5)
            .background(Capsule().fill(p.accent))
            .fixedSize()
            .accessibilityLabel("You own this album")
    }

    var body: some View {
        Button { open() } label: {
            HStack(alignment: .top, spacing: Space.s3) {
                AlbumArt(album: album, corner: Radius.row)
                    .frame(width: 52, height: 52)
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: Space.s2) {
                        if isNew { newBadge }
                        Text(album.title).font(.uiBody.weight(.semibold)).lineLimit(1).foregroundStyle(p.text)
                        if owned != nil { ownedBadge }
                    }
                    Text(subtitle ?? album.artist).font(.uiCallout).foregroundStyle(p.muted).lineLimit(1)
                    if let why = album.friendReview, !why.isEmpty {
                        Text("“\(why)”")
                            .font(.uiSubheadline.italic()).foregroundStyle(p.muted)
                            .lineLimit(noteExpanded ? nil : 3)
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(.top, 1)
                            .help(why)
                    }
                }
                Spacer(minLength: 0)
                if album.bandcampItemURL != nil {
                    Button { buy() } label: {
                        Image(systemName: "bag").font(.uiSubheadline.weight(.semibold))
                            .frame(width: 16, height: 16)
                    }
                    .modifier(OnGlassButton(shape: .circle))
                    .controlSize(.small)
                    .tip("Open on Bandcamp")
                }
            }
            .padding(Space.s2)
            .background(RoundedRectangle(cornerRadius: Radius.sm, style: .continuous)
                .fill(hovering ? p.glassFill : .clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.soft(hover: 1.0, press: Press.large, brighten: 0))
        .onHover { hovering = $0 }
        .appContextMenu { menu }
    }

    /// Owned → open my own library album page; otherwise the read-only external album page.
    private func open() {
        if let mine = owned { state.goToLibraryAlbum(mine.id) }
        else { state.openExternalAlbum(album, note: note) }
    }

    private var menu: [AppMenuItem] {
        var items: [AppMenuItem] = []
        if let mine = owned {
            items.append(AppMenuItem(title: "Go to Album in Library", systemImage: "square.stack") {
                state.goToLibraryAlbum(mine.id)
            })
        } else {
            items.append(AppMenuItem(title: "Open Details", systemImage: "square.stack") {
                state.openExternalAlbum(album, note: note)
            })
        }
        if album.isPlayable {
            items.append(AppMenuItem(title: "Play Preview", systemImage: "play.fill") { state.play(album, on: player) })
        }
        if let why = album.friendReview, !why.isEmpty {
            items.append(AppMenuItem(title: noteExpanded ? "Collapse Note" : "Read Full Note",
                                     systemImage: "text.quote") { noteExpanded.toggle() })
            items.append(AppMenuItem(title: "Copy Note", systemImage: "doc.on.doc") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(why, forType: .string)
            })
        }
        if album.bandcampItemURL != nil {
            items.append(AppMenuItem(title: "Open on Bandcamp", systemImage: "safari") { buy() })
        }
        return items
    }

    private func buy() {
        guard let s = album.bandcampItemURL, let url = URL(string: s) else { return }
        NSWorkspace.shared.open(url)
    }
}

/// A friend's recap, on their page: what you share, their numbers, their top 5 (each one opens
/// like any album of theirs), and what kind of listener they were.
private struct FriendRecapTab: View {
    let friend: Friend
    let recaps: [ReceivedRecap]
    @EnvironmentObject var state: AppState
    @Environment(\.palette) private var p
    @State private var selectedID: String?
    @State private var sharing = false
    @StateObject private var replyAnchor = NSViewAnchor()

    private var recap: ReceivedRecap { recaps.first { $0.id == selectedID } ?? recaps[0] }

    var body: some View {
        let r = recap
        let match = TasteMatch(card: r.card, albums: state.albums)
        ScrollView {
            VStack(alignment: .leading, spacing: Space.s4) {
                header(r)
                matchCard(r, match)
                stats(r)
                VStack(spacing: Space.s1) {
                    sectionHeader("Their top \(r.card.it.count)")
                    ForEach(Array(r.card.it.enumerated()), id: \.offset) { i, item in
                        row(item, owned: i < match.owned.count ? match.owned[i] : nil)
                    }
                }
                if let persona = r.persona { listener(persona) }
            }
            .padding(.bottom, Space.s4)
        }
        .scrollIndicators(.never)
    }

    // MARK: Pieces

    private func header(_ r: ReceivedRecap) -> some View {
        HStack(spacing: Space.s2) {
            if recaps.count > 1 {
                Menu {
                    ForEach(recaps) { x in
                        Button(x.period) { selectedID = x.id }
                    }
                } label: {
                    Text("\(r.period) recap").font(.uiBody.weight(.semibold))
                }
                .menuStyle(.button).buttonStyle(.borderless).fixedSize()
                .foregroundStyle(p.text)
            } else {
                Text("\(r.period) recap").font(.uiBody.weight(.semibold)).foregroundStyle(p.text)
            }
            Text(r.receivedAt.formatted(.relative(presentation: .named)))
                .font(.uiCallout).foregroundStyle(p.muted2).lineLimit(1)
            Spacer(minLength: 0)
            Button {
                guard !sharing else { return }
                sharing = true
                Task { await state.shareRecapBack(r, from: replyAnchor.view); sharing = false }
            } label: {
                Image(systemName: "arrowshape.turn.up.left").font(.uiTitle3.weight(.medium)).frame(width: 22, height: 22)
            }
            .modifier(OnGlassButton(shape: .circle)).controlSize(.large)
            .tip("Send your \(r.shortPeriod) back")
            .background(NSViewAnchorRep(anchor: replyAnchor))
            .disabled(sharing)
        }
        .contextMenu {
            Button("Remove Recap", role: .destructive) { state.deleteReceivedRecap(r.id) }
        }
    }

    private func matchCard(_ r: ReceivedRecap, _ m: TasteMatch) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(alignment: .firstTextBaseline, spacing: Space.s2) {
                Text("\(m.percent)%").font(.system(size: 24, weight: .heavy)).monospacedDigit().foregroundStyle(p.text)
                Text("TASTE MATCH").font(.uiSubheadline.weight(.bold)).kerning(1.5).foregroundStyle(p.accent)
            }
            Text(m.summary(for: r)).font(.uiCallout).foregroundStyle(p.muted)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(Space.s4)
        .frame(maxWidth: .infinity, alignment: .leading)
        .cardSurface(emphasized: true)
        .accessibilityElement(children: .combine)
    }

    private func stats(_ r: ReceivedRecap) -> some View {
        let long = r.card.mn >= 60
        return HStack(spacing: 0) {
            stat(long ? "\(Int((Double(r.card.mn) / 60).rounded()))" : "\(r.card.mn)", long ? "hours" : "min")
            stat(r.card.n.formatted(), "albums")
            stat(r.card.ar.formatted(), "artists")
            stat(r.card.tp.formatted(), "plays")
        }
        .padding(.vertical, Space.s3)
        .cardSurface()
    }

    private func stat(_ value: String, _ label: String) -> some View {
        VStack(spacing: 2) {
            Text(value).font(.uiTitle3.weight(.heavy)).monospacedDigit().foregroundStyle(p.text)
                .lineLimit(1).minimumScaleFactor(0.7)
            Text(label).font(.uiSubheadline).foregroundStyle(p.muted)
        }
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder private func row(_ item: RecapShare.Card.Item, owned: Album?) -> some View {
        let sub = "\(item.a) · \(item.p) play\(item.p == 1 ? "" : "s")"
        let note = "In \(friend.name)'s top 5"
        if let ext = state.externalAlbum(from: item) {
            FriendAlbumRow(album: ext, note: note, ownedOverride: owned, subtitle: sub)
        } else if let owned {
            FriendAlbumRow(album: owned, note: note, ownedOverride: owned, subtitle: sub)
        } else {
            HStack(spacing: Space.s3) {
                RecapItemCover(item: item, size: 52, corner: Radius.row)
                VStack(alignment: .leading, spacing: 2) {
                    Text(item.t).font(.uiBody.weight(.semibold)).foregroundStyle(p.text).lineLimit(1)
                    Text(sub).font(.uiCallout).foregroundStyle(p.muted).lineLimit(1)
                }
                Spacer(minLength: 0)
            }
            .padding(Space.s2)
        }
    }

    private func listener(_ persona: (title: String, line: String)) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(persona.title).font(.uiTitle3.weight(.bold)).foregroundStyle(p.text)
            Text(persona.line).font(.uiCallout).foregroundStyle(p.muted)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(Space.s4)
        .frame(maxWidth: .infinity, alignment: .leading)
        .cardSurface()
        .accessibilityElement(children: .combine)
    }

    private func sectionHeader(_ title: String) -> some View {
        GroupTitle(title)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.top, Space.s2).padding(.bottom, 2)
    }
}
