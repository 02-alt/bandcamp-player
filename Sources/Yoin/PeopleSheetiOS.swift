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
    /// Friends' own switch: the fans you follow, or the recaps people sent you.
    @State private var friendsSection: FriendsSection = .following
    /// A received recap pushed from Friends › Recaps (or a recap link).
    @State private var recapRoute: RecapRoute?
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
                case .friends: FriendsList(selectedFriend: $selectedFriend, section: $friendsSection,
                                           selectedRecap: $recapRoute)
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
            .navigationDestination(item: $recapRoute) { ReceivedRecapPage(id: $0.id) }
            .navigationDestination(isPresented: $qaSettings) { SettingsView() }
        }
        .environment(\.palette, p)
        .tint(p.accent)
        .onAppear(perform: takeRecapRequest)
        .onChange(of: state.recapRequest) { _, _ in takeRecapRequest() }
    }

    /// A recap link opened: land on it. A followed friend's recap opens on their page (which then
    /// pushes the recap, so Back goes to them, as on the Mac); anyone else's in Friends › Recaps.
    private func takeRecapRequest() {
        guard let id = state.recapRequest else { return }
        state.recapRequest = nil
        tab = .friends
        selectedFriend = nil
        recapRoute = nil
        guard let r = state.receivedRecap(id: id) else { return }
        // Let the stack pop to the root before the new push.
        DispatchQueue.main.async {
            if let f = state.friend(forRecap: r) {
                friendsSection = .following
                state.friendRecapRequest = id
                selectedFriend = f
            } else {
                friendsSection = .recaps
                recapRoute = RecapRoute(id: id)
            }
        }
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

/// "Profile" in the people sheet, as a native inset-grouped list (iOS 26 HIG) in Cabin's monochrome:
/// you (photo, name, albums) opening Edit Profile; your listening
/// (Recap with this month's listens and hours, Music Map); your library (On your Mac); and
/// Disconnect, alone, in red.
struct ProfileTab: View {
    let openRecap: () -> Void
    @EnvironmentObject var state: AppState
    @Environment(\.palette) private var p
    @State private var month: MonthSummary?
    @State private var confirmDisconnect = false
    @State private var macOpen = false

    var body: some View {
        Form {
            Section { header }

            Section {
                // Both close the sheet first (the root presents them as full-screen covers).
                Button(action: openRecap) {
                    ProfileLinkRow("Recap", systemImage: "sparkles", subtitle: listening,
                                   value: Date().formatted(.dateTime.month(.wide)))
                }
                Button { state.showCollectionMap = true } label: {
                    ProfileLinkRow("Music Map", systemImage: "map")
                }
            } header: { ProfileSectionHeader("Your listening") }

            Section {
                // "On your Mac" lives here (the Library card shows only the first time).
                OnYourMacProfileRow { macOpen = true }
            } header: { ProfileSectionHeader("Library") }

            if state.isConnected {
                Section {
                    Button("Disconnect Bandcamp", role: .destructive) { confirmDisconnect = true }
                        .foregroundStyle(.red)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
        .settingsForm()
        .tint(p.accent)
        .navigationDestination(isPresented: $macOpen) { OnYourMacPage() }
        .confirmationDialog("Disconnect Bandcamp?", isPresented: $confirmDisconnect, titleVisibility: .visible) {
            Button("Disconnect", role: .destructive) { state.disconnect() }
        } message: {
            Text("Your Bandcamp albums leave this library until you reconnect. Downloads, playlists and liked songs come back when you sign in again.")
        }
        // QA: CABIN_SCROLL_BOTTOM=1 opens Profile scrolled to the end (mini-player clearance).
        .defaultScrollAnchor(ProcessInfo.processInfo.environment["CABIN_SCROLL_BOTTOM"] != nil ? .bottom : .top)
        .task { await loadMonth() }
    }

    // MARK: Header

    /// You, as one row (like the account row at the top of iOS Settings): photo, name and album
    /// count. It opens Edit Profile; this month's listening sits on the Recap row.
    private var header: some View {
        NavigationLink { ProfileDetailView() } label: {
            HStack(spacing: 14) {
                avatar
                VStack(alignment: .leading, spacing: 2) {
                    Text(state.profile.hasName ? state.profile.name : "Your name")
                        .font(.uiTitle3.weight(.semibold))
                        .foregroundStyle(state.profile.hasName ? p.text : p.muted2)
                        .lineLimit(1)
                    Text(albumCount).font(.uiSubheadline).foregroundStyle(p.muted)
                }
            }
            .padding(.vertical, 2)
            .accessibilityElement(children: .combine)
        }
        .accessibilityHint("Edit Profile")
    }

    private var albumCount: String {
        state.albums.count == 1 ? "1 album" : "\(state.albums.count.formatted()) albums"
    }

    /// This month's listening for the Recap row, "476 listens · 24 h" (nil before the first listen).
    private var listening: String? {
        guard let m = month, m.plays > 0 else { return nil }
        return "\(m.plays == 1 ? "1 listen" : "\(m.plays.formatted()) listens") · \(hours(m.seconds))"
    }

    private var avatar: some View {
        ZStack {
            Circle().fill(p.glassFill)
            if let img = state.profile.avatarImage {
                Image(platformImage: img).resizable().scaledToFill().clipShape(Circle())
            } else {
                Image(systemName: "person.fill").scaledFont(24).foregroundStyle(p.muted2)
            }
            Circle().strokeBorder(p.edgeSoft, lineWidth: 1)
        }
        .frame(width: 60, height: 60)
        .accessibilityHidden(true)
    }

    // MARK: Data

    struct MonthSummary {
        var plays: Int
        var seconds: Double
    }

    /// This month's real listens, read off the main thread (the history log can be large).
    private func loadMonth() async {
        let events = await Task.detached { HistoryStore.load() }.value
        let cal = Calendar.current, now = Date()
        let mine = events.filter { $0.isRealListen && cal.isDate($0.date, equalTo: now, toGranularity: .month) }
        month = MonthSummary(plays: mine.count, seconds: mine.reduce(0) { $0 + $1.seconds })
    }

    private func hours(_ seconds: Double) -> String {
        let h = seconds / 3600
        if h >= 1 { return "\(Int(h.rounded())) h" }
        return "\(Int((seconds / 60).rounded())) min"
    }
}

/// A sentence-case section header for the Profile list (iOS 26 style), in Cabin's secondary grey.
struct ProfileSectionHeader: View {
    let title: String
    init(_ title: String) { self.title = title }
    @Environment(\.palette) private var p
    var body: some View {
        Text(title).font(.footnote.weight(.semibold)).foregroundStyle(p.muted).textCase(nil)
            .accessibilityAddTraits(.isHeader)
    }
}

/// A list row that opens something: symbol + title (with an optional secondary subtitle line, like
/// the system subtitle cell), an optional value, and the system chevron. For
/// Buttons that present (Recap, Music Map) so they read like the NavigationLink rows around them.
struct ProfileLinkRow: View {
    let title: String
    let systemImage: String
    var subtitle: String?
    var value: String?
    /// The trailing symbol: the chevron, or `arrow.up.right` for a link that leaves the app.
    var trailing: String
    @Environment(\.palette) private var p

    init(_ title: String, systemImage: String, subtitle: String? = nil, value: String? = nil,
         trailing: String = "chevron.right") {
        self.title = title; self.systemImage = systemImage; self.subtitle = subtitle; self.value = value
        self.trailing = trailing
    }

    var body: some View {
        HStack(spacing: Space.s2) {
            Label {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).foregroundStyle(p.text)
                    if let subtitle {
                        Text(subtitle).font(.uiSubheadline).foregroundStyle(p.muted).lineLimit(1)
                    }
                }
            } icon: {
                Image(systemName: systemImage).foregroundStyle(p.text)
            }
            Spacer(minLength: Space.s2)
            if let value { Text(value).foregroundStyle(p.muted).lineLimit(1) }
            Image(systemName: trailing)
                .font(.footnote.weight(.semibold))
                .foregroundStyle(p.muted2)
                .accessibilityHidden(true)
        }
        .contentShape(Rectangle())
    }
}
#endif
