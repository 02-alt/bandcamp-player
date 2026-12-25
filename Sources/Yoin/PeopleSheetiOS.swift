#if os(iOS)
import SwiftUI

/// The two halves of the sheet behind your profile photo: you, and the fans you follow.
enum PeopleTab: String, Hashable { case profile, friends }

/// The sheet behind the profile-photo toolbar button (the Mac's people drawer, as an iPhone sheet):
/// a Profile | Friends switch, and the way into Settings.
struct PeopleSheet: View {
    @Binding var tab: PeopleTab
    /// Opens the full Recap. It's a full-screen cover on the root, so the root closes this sheet first.
    let openRecap: () -> Void
    @EnvironmentObject var state: AppState
    @Environment(\.palette) private var p
    @Environment(\.dismiss) private var dismiss
    @State private var selectedFriend: Friend?
    /// QA hook (YOIN_TAB=settings-page|settings-about): push Settings (and About) as the sheet
    /// opens, for screenshots.
    @State private var qaSettings = ProcessInfo.processInfo.environment["YOIN_TAB"]?.hasPrefix("settings-") == true

    private var friendsWithNews: Int {
        state.isConnected ? state.friends.filter { state.friendHasNew($0.id) }.count : 0
    }

    var body: some View {
        NavigationStack {
            Group {
                switch tab {
                case .profile: ProfileTab(openRecap: openRecap)
                case .friends: FriendsList(selectedFriend: $selectedFriend)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .previewWallHost(state, active: true)
            .cabinPage()
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    NavigationLink { SettingsView() } label: { Image(systemName: "gearshape") }
                        .accessibilityLabel("Settings")
                }
                ToolbarItem(placement: .principal) {
                    Picker("", selection: $tab) {
                        Text("Profile").tag(PeopleTab.profile)
                        Text(friendsWithNews > 0 ? "Friends •" : "Friends").tag(PeopleTab.friends)
                    }
                    .pickerStyle(.segmented)
                    .frame(width: 220)
                    .accessibilityLabel(friendsWithNews > 0 ? "Profile or Friends, \(friendsWithNews) with new music" : "Profile or Friends")
                }
                ToolbarItem(placement: .topBarTrailing) { Button("Done") { dismiss() } }
            }
            .navigationDestination(item: $selectedFriend) { FriendDetailView(friend: $0) }
            .navigationDestination(isPresented: $qaSettings) { SettingsView() }
        }
        .environment(\.palette, p)
    }
}

/// The toolbar button that opens the people sheet: your photo (or a person glyph), with the
/// accent "new" dot when a friend has added music since you last looked.
struct ProfilePhotoButton: View {
    let action: () -> Void
    @EnvironmentObject var state: AppState
    @Environment(\.palette) private var p

    private var hasNews: Bool {
        state.isConnected && state.friends.contains { state.friendHasNew($0.id) }
    }

    var body: some View {
        Button(action: action) {
            Group {
                if let img = state.profile.avatarImage {
                    Image(platformImage: img).resizable().scaledToFill()
                        .frame(width: 30, height: 30).clipShape(Circle())
                } else {
                    Image(systemName: "person.crop.circle").scaledFont(20, weight: .regular)
                }
            }
            .overlay(alignment: .topTrailing) {
                if hasNews {
                    Circle().fill(p.accent).frame(width: 9, height: 9)
                        .overlay(Circle().strokeBorder(p.page, lineWidth: 1.5))
                        .offset(x: 2, y: -2)
                }
            }
        }
        .accessibilityLabel(hasNews ? "Profile and Friends, new music from friends" : "Profile and Friends")
    }
}

/// "Profile" in the people sheet: who you are (photo, name, Edit Profile), this month's listening in
/// plain numbers, your most-played albums, and the ways out to the full Recap and the Music Map.
struct ProfileTab: View {
    let openRecap: () -> Void
    @EnvironmentObject var state: AppState
    @Environment(\.palette) private var p
    @Environment(\.pageMargin) private var pageMargin
    @State private var month: MonthSummary?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Space.s5) {
                header
                thisMonth
                links
            }
            .padding(.horizontal, pageMargin)
            .padding(.top, Space.s3)
            .padding(.bottom, Space.s5)
            .frame(maxWidth: 560)              // a readable column in the iPad form sheet
            .frame(maxWidth: .infinity)
        }
        .scrollIndicators(.hidden)
        // QA: CABIN_SCROLL_BOTTOM=1 opens Profile scrolled to the end (mini-player clearance).
        .defaultScrollAnchor(ProcessInfo.processInfo.environment["CABIN_SCROLL_BOTTOM"] != nil ? .bottom : .top)
        .task { await loadMonth() }
    }

    // MARK: Header

    /// You, as one row across the width (like the account row at the top of iOS Settings): photo,
    /// name over the album count, and a chevron; the whole row opens Edit Profile.
    private var header: some View {
        NavigationLink { ProfileDetailView() } label: {
            HStack(spacing: Space.s3) {
                avatar
                VStack(alignment: .leading, spacing: 2) {
                    Text(state.profile.hasName ? state.profile.name : "Your name")
                        .font(.uiTitle3.weight(.semibold))
                        .foregroundStyle(state.profile.hasName ? p.text : p.muted2)
                        .lineLimit(1)
                    Text(state.albums.count == 1 ? "1 album" : "\(state.albums.count) albums")
                        .font(.uiSubheadline).foregroundStyle(p.muted)
                }
                Spacer(minLength: Space.s2)
                Image(systemName: "chevron.right")
                    .font(.uiSubheadline.weight(.semibold)).foregroundStyle(p.muted2)
            }
            .padding(Space.s3)
            .contentShape(.rect(cornerRadius: Radius.sm))
            .cardSurface(Radius.sm)
        }
        .buttonStyle(RowPressStyle())
        .accessibilityHint("Edit Profile")
    }

    private var avatar: some View {
        ZStack {
            Circle().fill(p.glassFill)
            if let img = state.profile.avatarImage {
                Image(platformImage: img).resizable().scaledToFill().clipShape(Circle())
            } else {
                Image(systemName: "person.fill").scaledFont(26).foregroundStyle(p.muted2)
            }
            Circle().strokeBorder(p.edgeSoft, lineWidth: 1)
        }
        .frame(width: 68, height: 68)
        .accessibilityHidden(true)
    }

    // MARK: This month

    private var thisMonth: some View {
        VStack(alignment: .leading, spacing: Space.s3) {
            HStack(alignment: .firstTextBaseline) {
                GroupTitle("\(Date().formatted(.dateTime.month(.wide))) so far")
                Spacer()
                Button(action: openRecap) {
                    HStack(spacing: 2) {
                        Text("Full Recap")
                        Image(systemName: "chevron.right").font(.uiSubheadline.weight(.semibold))
                    }
                    .font(.uiCallout.weight(.semibold)).foregroundStyle(p.muted)
                }
                .buttonStyle(.plain)
            }

            if let m = month, m.plays > 0 {
                HStack(spacing: Space.s2) {
                    tile("\(m.plays)", m.plays == 1 ? "song played" : "songs played")
                    tile(hours(m.seconds), "listening")
                    tile(m.topArtist ?? "—", "top artist")
                }
                if !m.topAlbums.isEmpty {
                    Text("Most played").font(.uiSubheadline.weight(.semibold)).foregroundStyle(p.muted2)
                        .padding(.top, Space.s1)
                        .accessibilityAddTraits(.isHeader)
                    VStack(spacing: Space.s1) {
                        ForEach(Array(m.topAlbums.enumerated()), id: \.element.album.id) { i, entry in
                            albumRow(rank: i + 1, entry.album, plays: entry.plays)
                        }
                    }
                }
            } else if month != nil {
                Text("Play some music and your month will show up here.")
                    .font(.uiCallout).foregroundStyle(p.muted2)
            }
        }
    }

    private func tile(_ value: String, _ caption: String) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(value).font(.uiTitle3.weight(.bold)).foregroundStyle(p.text)
                .lineLimit(1).minimumScaleFactor(0.7)
            Text(caption).font(.uiSubheadline).foregroundStyle(p.muted).lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, Space.s2).padding(.horizontal, Space.s3)
        .cardSurface(Radius.sm)
        .accessibilityElement(children: .combine)
    }

    private func albumRow(rank: Int, _ album: Album, plays: Int) -> some View {
        // Opening an album closes the sheet (the root does that) and pushes it in the current tab.
        Button { state.openedAlbumID = album.id } label: {
            HStack(spacing: Space.s3) {
                Text("\(rank)").font(.uiCallout.weight(.semibold)).foregroundStyle(p.muted2)
                    .frame(width: 14, alignment: .trailing)
                AlbumArt(album: album, corner: Radius.thumb).frame(width: 44, height: 44)
                VStack(alignment: .leading, spacing: 1) {
                    Text(album.title).font(.uiBody.weight(.semibold)).foregroundStyle(p.text).lineLimit(1)
                    Text(album.artist).font(.uiCallout).foregroundStyle(p.muted).lineLimit(1)
                }
                Spacer(minLength: Space.s2)
                Text(plays == 1 ? "1 play" : "\(plays) plays").font(.uiCallout).foregroundStyle(p.muted2)
            }
            .padding(.vertical, Space.s1)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityHint("Opens the album")
    }

    // MARK: Links

    private var links: some View {
        VStack(spacing: Space.s3) {
            // "On your Mac" lives here (the Library card shows only the first time).
            OnYourMacProfileRow()
            // The root closes this sheet, then opens the map (two covers can't stack).
            musicMap
        }
    }

    private var musicMap: some View {
        Button { state.showCollectionMap = true } label: {
            Label("Music Map", systemImage: "map")
                .font(.uiCallout.weight(.semibold))
                .frame(maxWidth: .infinity)
        }
        .buttonStyle(.glass).tint(p.text)
        .controlSize(.large)
    }

    // MARK: Data

    struct MonthSummary {
        var plays: Int
        var seconds: Double
        var topArtist: String?
        var topAlbums: [(album: Album, plays: Int)]
    }

    /// This month's real listens, read off the main thread (the history log can be large).
    private func loadMonth() async {
        let albums = state.albums
        let events = await Task.detached { HistoryStore.load() }.value
        let cal = Calendar.current, now = Date()
        let mine = events.filter { $0.isRealListen && cal.isDate($0.date, equalTo: now, toGranularity: .month) }

        var artists: [String: Int] = [:], albumPlays: [UUID: Int] = [:]
        for e in mine {
            if !e.artist.isEmpty { artists[e.artist, default: 0] += 1 }
            if let id = e.albumID { albumPlays[id, default: 0] += 1 }
        }
        let byID: [UUID: Album] = Dictionary(albums.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        var ranked: [(album: Album, plays: Int)] = []
        for (id, n) in albumPlays {
            if let album = byID[id] { ranked.append((album: album, plays: n)) }
        }
        ranked.sort { (l: (album: Album, plays: Int), r: (album: Album, plays: Int)) -> Bool in
            l.plays != r.plays ? l.plays > r.plays : l.album.title < r.album.title
        }
        let seconds: Double = mine.reduce(0) { (sum: Double, e: PlayEvent) -> Double in sum + e.seconds }
        let topArtist: String? = artists.max { (l: (key: String, value: Int), r: (key: String, value: Int)) -> Bool in
            l.value != r.value ? l.value < r.value : l.key > r.key
        }?.key
        month = MonthSummary(plays: mine.count, seconds: seconds, topArtist: topArtist,
                             topAlbums: Array(ranked.prefix(3)))
    }

    private func hours(_ seconds: Double) -> String {
        let h = seconds / 3600
        if h >= 1 { return "\(Int(h.rounded())) h" }
        return "\(Int((seconds / 60).rounded())) min"
    }
}
#endif
