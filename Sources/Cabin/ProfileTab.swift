import SwiftUI
import AppKit
import CabinCore

/// The two halves of the drawer behind your photo in the header: you, and the fans you follow.
enum PeopleTab: String { case profile, friends }

/// "Profile" in the people drawer: who you are (photo, name, Edit Profile), this month's listening
/// in plain numbers, your most-played albums, and the ways out to the full Recap and the Music Map. Your purchases and wishlist aren't repeated here — they're the library.
struct ProfileTab: View {
    @EnvironmentObject var state: AppState
    @Environment(\.palette) private var p

    @State private var month: MonthSummary?
    @State private var editing = false
    @State private var cropTarget: CropTarget?
    @State private var shareCopied = false
    @FocusState private var nameFocused: Bool

    var body: some View {
        VStack(spacing: Space.s4) {
            ScrollView {
                VStack(alignment: .leading, spacing: Space.s5) {
                    header
                    thisMonth
                    links
                }
                .padding(.bottom, Space.s2)
            }
            .scrollIndicators(.never)

            Button { copyRecapLink() } label: {
                Label(shareCopied ? "Link Copied" : "Copy Recap Link",
                      systemImage: shareCopied ? "checkmark" : "link")
                    .font(.uiBody.weight(.semibold))
                    .contentTransition(.symbolEffect(.replace))
                    .frame(maxWidth: .infinity)
            }
            .modifier(OnGlassButton(prominent: true)).controlSize(.large)
            .tip("Copies a link to your \(String(year)) recap that anyone can open, no app needed")
        }
        .task { await loadMonth() }
        .sheet(item: $cropTarget) { target in
            ProfileCropSheet(image: target.image,
                             onCancel: { cropTarget = nil },
                             onCrop: { data in
                state.profile.avatar = data
                state.saveProfile()
                cropTarget = nil
            })
        }
    }

    private var year: Int { Calendar.current.component(.year, from: Date()) }

    // MARK: Header

    private var header: some View {
        VStack(spacing: Space.s2) {
            avatar
            if editing {
                TextField("Your name", text: $state.profile.name)
                    .textFieldStyle(.plain)
                    .font(.uiTitle2.weight(.bold))
                    .multilineTextAlignment(.center)
                    .focused($nameFocused)
                    .onSubmit { finishEditing() }
                    .padding(.vertical, Space.s1).padding(.horizontal, Space.s3)
                    .background(RoundedRectangle(cornerRadius: Radius.sm, style: .continuous).fill(p.glassFill))
                    .accessibilityLabel("Your display name")
                HStack(spacing: Space.s2) {
                    Button(state.profile.avatar == nil ? "Add Photo…" : "Change Photo…") {
                        pickImageFile { img in cropTarget = CropTarget(image: img) }
                    }
                    .modifier(OnGlassButton())
                    if state.profile.avatar != nil {
                        Button("Remove Photo") { state.profile.avatar = nil; state.saveProfile() }
                            .modifier(OnGlassButton())
                    }
                    Button("Done") { finishEditing() }
                        .modifier(OnGlassButton(prominent: true))
                        .keyboardShortcut(.defaultAction)
                }
                .font(.uiCallout.weight(.semibold))
            } else {
                Text(state.profile.hasName ? state.profile.name : "Your name")
                    .font(.uiTitle2.weight(.bold)).kerning(-0.3)
                    .foregroundStyle(state.profile.hasName ? p.text : p.muted2)
                    .lineLimit(1)
                Text(state.albums.count == 1 ? "1 album" : "\(state.albums.count) albums")
                    .font(.uiCallout).foregroundStyle(p.muted)
                Button("Edit Profile") {
                    withAnimation(.easeInOut(duration: 0.18)) { editing = true }
                    nameFocused = true
                }
                .modifier(OnGlassButton())
                .font(.uiCallout.weight(.semibold))
                .padding(.top, Space.s1)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.top, Space.s2)
    }

    private var avatar: some View {
        ZStack {
            Circle().fill(p.glassFill)
            if let img = state.profile.avatarImage {
                Image(nsImage: img).resizable().scaledToFill().clipShape(Circle())
            } else {
                Image(systemName: "person.fill").font(.uiLargeTitle).foregroundStyle(p.muted2)
            }
            Circle().strokeBorder(p.edgeSoft, lineWidth: 1)
        }
        .frame(width: 72, height: 72)
        .accessibilityHidden(true)
    }

    private func finishEditing() {
        state.saveProfile()
        nameFocused = false
        withAnimation(.easeInOut(duration: 0.18)) { editing = false }
    }

    // MARK: This month

    @ViewBuilder private var thisMonth: some View {
        VStack(alignment: .leading, spacing: Space.s3) {
            HStack(alignment: .firstTextBaseline) {
                GroupTitle("\(Date().formatted(.dateTime.month(.wide))) so far")
                Spacer()
                Button {
                    state.friendsOpen = false
                    withAnimation(.easeInOut(duration: 0.15)) { state.goTo(.recap) }
                } label: {
                    HStack(spacing: 2) {
                        Text("Full Recap")
                        Image(systemName: "chevron.right").font(.uiSubheadline.weight(.semibold))
                    }
                    .font(.uiCallout.weight(.semibold)).foregroundStyle(p.muted)
                }
                .buttonStyle(.plain).modifier(LinkCursor())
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
        .background(RoundedRectangle(cornerRadius: Radius.sm, style: .continuous).fill(p.glassFill))
        .accessibilityElement(children: .combine)
    }

    private func albumRow(rank: Int, _ album: Album, plays: Int) -> some View {
        Button { state.goToLibraryAlbum(album.id) } label: {
            HStack(spacing: Space.s3) {
                Text("\(rank)").font(.uiCallout.weight(.semibold)).foregroundStyle(p.muted2)
                    .frame(width: 14, alignment: .trailing)
                AlbumArt(album: album, corner: Radius.thumb).frame(width: 36, height: 36)
                VStack(alignment: .leading, spacing: 1) {
                    Text(album.title).font(.uiBody.weight(.semibold)).foregroundStyle(p.text).lineLimit(1)
                    Text(album.artist).font(.uiCallout).foregroundStyle(p.muted).lineLimit(1)
                }
                Spacer(minLength: Space.s2)
                Text(plays == 1 ? "1 play" : "\(plays) plays").font(.uiCallout).foregroundStyle(p.muted2)
            }
            .padding(.vertical, Space.s1).padding(.horizontal, Space.s1)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .hoverHighlight(cornerRadius: Radius.row)
        .help("Open \(album.title)")
    }

    // MARK: Links

    private var links: some View {
        Button {
            state.friendsOpen = false
            state.mapOpen = true
        } label: {
            Label("Music Map", systemImage: "map").frame(maxWidth: .infinity)
        }
        .modifier(OnGlassButton())
        .font(.uiCallout.weight(.semibold))
        .controlSize(.large)
        .tip("Where the music you own comes from")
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
        let byID = Dictionary(albums.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let top = albumPlays
            .compactMap { id, n in byID[id].map { (album: $0, plays: n) } }
            .sorted { $0.plays != $1.plays ? $0.plays > $1.plays : $0.album.title < $1.album.title }
            .prefix(3)
        month = MonthSummary(
            plays: mine.count,
            seconds: mine.reduce(0) { $0 + $1.seconds },
            topArtist: artists.max { $0.value != $1.value ? $0.value < $1.value : $0.key > $1.key }?.key,
            topAlbums: Array(top))
    }

    private func hours(_ seconds: Double) -> String {
        let h = seconds / 3600
        if h >= 1 { return "\(Int(h.rounded())) h" }
        return "\(Int((seconds / 60).rounded())) min"
    }

    private func copyRecapLink() {
        let recap = RecapBuilder.build(year: year, albums: state.albums)
        Task {
            guard let url = await RecapShare.link(for: recap, name: state.profile.name) else { return }
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(url.absoluteString, forType: .string)
            withAnimation(.easeOut(duration: 0.15)) { shareCopied = true }
            try? await Task.sleep(nanoseconds: 1_800_000_000)
            withAnimation(.easeOut(duration: 0.2)) { shareCopied = false }
        }
    }
}
