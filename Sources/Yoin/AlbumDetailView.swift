import SwiftUI

/// Full album screen — cover, info, actions, and the tracklist.
struct AlbumDetailView: View {
    let album: Album
    @EnvironmentObject var state: AppState
    @EnvironmentObject var player: PlayerEngine
    @Environment(\.palette) private var p
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    #if os(iOS)
    /// Compact height = iPhone landscape. Drives the two-column layout — reliably, unlike a
    /// GeometryReader width/height check which reports stale sizes mid-rotation.
    @Environment(\.verticalSizeClass) private var vSize
    #endif

    @State private var tracks: [Track] = []
    @State private var loading = true
    @State private var creditsShown = false          // read-only album-wide credits
    @State private var editCreditsShown = false      // editable credits (Manage ▸ Album credits…)
    @State private var editShown = false
    @State private var trackRef: TrackRef?
    @State private var coverZoomed = false
    @State private var extras: BandcampClient.Extras?
    @State private var showArtist = false
    @Namespace private var coverNS

    /// Other albums by this artist already in the library.
    private var moreByArtist: [Album] {
        var seen = Set<String>()
        return state.albums
            .filter { $0.id != album.id && $0.artist.caseInsensitiveCompare(live.artist) == .orderedSame }
            .filter { seen.insert($0.dedupeKey).inserted }
    }

    /// Identifies a track for the per-track credits sheet.
    private struct TrackRef: Identifiable { let id = UUID(); let title: String; let index: Int }

    private var isCurrentAlbum: Bool { state.nowPlayingAlbumID == album.id }
    /// The live album from state, so cover/title/credits update as enrichment lands.
    private var live: Album { state.albums.first { $0.id == album.id } ?? album }
    /// Public Bandcamp page to share (nil for imported albums with no online page).
    private var shareURL: URL? { live.bandcampItemURL.flatMap { URL(string: $0) } }

    var body: some View {
        ZStack(alignment: .top) {
            // Ambient cover wash (the Apple Music look), shared with Now Playing. Stronger page
            // tint here so the tracklist stays readable. Falls back to a flat page when off.
            AmbientBackdrop(
                active: state.ambientPlayerBG && !reduceMotion && scenePhase == .active,
                page: p.page,
                wash: 0.72
            ) { AlbumArt(album: live, corner: 0) }
            .ignoresSafeArea()

            content

            // Tap-to-zoom cover lightbox.
            if coverZoomed { lightbox }
        }
        #if os(macOS)
        .clipShape(RoundedRectangle(cornerRadius: Radius.card, style: .continuous))
        #endif
        .task(id: album.id) { await load() }
        .sheet(isPresented: $creditsShown) {
            CreditsSheet(albumID: album.id, readOnly: true)
                .environment(\.palette, p).environmentObject(state)
        }
        .sheet(isPresented: $editCreditsShown) {
            CreditsSheet(albumID: album.id, readOnly: false)
                .environment(\.palette, p).environmentObject(state)
        }
        .sheet(item: $trackRef) { ref in
            TrackCreditsSheet(albumID: album.id, title: ref.title, index: ref.index)
                .environment(\.palette, p).environmentObject(state)
        }
        .sheet(isPresented: $editShown) {
            EditDetailsSheet(albumID: album.id)
                .environment(\.palette, p).environmentObject(state)
        }
        #if os(iOS)
        .sheet(isPresented: $showArtist) {
            // The full artist page (avatar, Play, bio, discography) as a bottom sheet.
            ArtistDetailView(artist: live.artist)
                .environment(\.palette, p)
                .presentationDetents([.large])
                .presentationDragIndicator(.visible)
        }
        #endif
        .onAppear { consumeEditRequest() }
        .onChange(of: state.editRequestID) { _, _ in consumeEditRequest() }
    }

    // MARK: - Composed content

    @ViewBuilder private var content: some View {
        #if os(iOS)
        // Landscape gets a two-column "poster" layout; portrait stacks vertically. Decide by
        // size class (updates cleanly on rotation) but size the landscape columns off geometry.
        GeometryReader { geo in
            if vSize == .compact {
                landscapeContent(size: geo.size)
            } else {
                portraitContent
            }
        }
        #else
        VStack(alignment: .leading, spacing: Space.s6) {
            header
            coverInfo
            Divider().overlay(p.edgeSoft)
            ScrollView { trackListContent }.scrollIndicators(.hidden)
        }
        .padding(Space.s7)
        #endif
    }

    @ViewBuilder private var header: some View {
        #if os(iOS)
        HStack {
            Button { state.openedAlbumID = nil } label: {
                Image(systemName: "chevron.left").font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(p.text)
                    .frame(width: 40, height: 40)
                    .background(Circle().fill(p.glassFill))
                    .overlay(Circle().strokeBorder(p.edgeSoft, lineWidth: 1))
            }.buttonStyle(.soft)
            Spacer()
            headerActions
        }
        #else
        HStack {
            Button { state.openedAlbumID = nil } label: {
                HStack(spacing: 6) {
                    Image(systemName: "chevron.left").font(.system(size: 13, weight: .semibold))
                    Text("Back").font(.system(size: 13, weight: .semibold))
                }.foregroundStyle(p.muted)
            }.buttonStyle(.soft)
            Spacer()
        }
        #endif
    }

    @ViewBuilder private var coverInfo: some View {
                #if os(iOS)
                VStack(spacing: Space.s5) {
                    if !coverZoomed { iosCover(size: UIScreen.main.bounds.width * 0.74) }
                    iosMeta
                    iosActions
                }
                .frame(maxWidth: .infinity)
                #else
                HStack(alignment: .bottom, spacing: Space.s6) {
                    ZStack {
                        Color.clear.frame(width: 220, height: 220)   // reserves layout while zoomed
                        if !coverZoomed {
                            AlbumArt(album: live, corner: 18)
                                .frame(width: 220, height: 220)
                                .matchedGeometryEffect(id: "albumCover", in: coverNS)
                                .shadow(color: .black.opacity(0.16), radius: 14, y: 5)
                                .modifier(LinkCursor())
                                .onTapGesture {
                                    withAnimation(Motion.zoom) {
                                        coverZoomed = true
                                    }
                                }
                        }
                    }

                    VStack(alignment: .leading, spacing: Space.s3) {
                        Text(live.source == .bandcamp ? "BANDCAMP ALBUM" : "IN YOUR LIBRARY")
                            .font(.system(size: 11)).kerning(1).foregroundStyle(p.muted2)
                        Text(live.title).font(.system(size: 34, weight: .bold)).kerning(-0.6)
                            .lineLimit(2).truncationMode(.tail)
                        Text(live.year.isEmpty ? live.artist : "\(live.artist) · \(live.year)")
                            .font(.system(size: 15)).foregroundStyle(p.muted)

                        HStack(spacing: Space.s2) {
                            if live.lossless { Pill(text: live.isDownloaded ? "FLAC · OFFLINE" : "LOSSLESS", filled: true) }
                            Pill(text: live.format)
                        }.padding(.top, 2)

                        HStack(spacing: Space.s3) {
                            Button { state.play(live, on: player) } label: {
                                HStack(spacing: Space.s2) {
                                    Image(systemName: "play.fill").font(.system(size: 12))
                                    Text("Play").font(.system(size: 13, weight: .bold))
                                }
                                .foregroundStyle(p.accentInk)
                                .padding(.vertical, 11).padding(.horizontal, Space.s5)
                                .background(Capsule().fill(p.accent))
                            }
                            .buttonStyle(.soft)
                            .opacity(live.isPlayable ? 1 : 0.4).disabled(!live.isPlayable)

                            circleButton(live.isFavourite ? "heart.fill" : "heart", bounce: live.isFavourite) { state.toggleFavourite(live.id) }
                            downloadButton()

                            Button { creditsShown = true } label: {
                                HStack(spacing: Space.s2) {
                                    Image(systemName: "person.2.fill").font(.system(size: 12))
                                    Text("Credits").font(.system(size: 13, weight: .semibold))
                                }
                                .foregroundStyle(p.text)
                                .padding(.vertical, 11).padding(.horizontal, Space.s4)
                                .background(Capsule().fill(p.glassFill))
                                .overlay(Capsule().strokeBorder(p.edgeSoft, lineWidth: 1))
                            }
                            .buttonStyle(.soft)
                        }.padding(.top, Space.s3)
                    }
                    Spacer()
                }
                #endif
    }

    #if os(iOS)
    // MARK: - iOS layouts (portrait stack / landscape poster columns)

    /// Vertical stack: header pinned, cover + tracks + extras scroll below.
    private var portraitContent: some View {
        VStack(spacing: 0) {
            header
                .padding(.horizontal, Space.s4)
                .padding(.top, Space.s2)
                .padding(.bottom, Space.s3)
            ScrollView {
                VStack(alignment: .leading, spacing: Space.s6) {
                    coverInfo
                    Divider().overlay(p.edgeSoft)
                    trackListContent
                    extrasSection
                }
                .padding(.horizontal, Space.s4)
                .padding(.bottom, 48)
            }
            .scrollIndicators(.hidden)
        }
    }

    /// Two columns: a fixed-width cover/info "poster" on the left, the tracklist
    /// (and extras) scrolling independently on the right.
    private func landscapeContent(size: CGSize) -> some View {
        // Small inset for the native mini-player accessory (it minimizes on scroll, so the
        // tracklist is free to scroll under it — no big reserved band needed).
        // The poster clears the floating mini-player + tab bar; the tracklist just scrolls
        // under them (Apple-Music style), so it can use the whole height.
        let posterReserve: CGFloat = 104
        let colWidth = min(size.width * 0.40, 380)
        let availH = size.height - 56 - posterReserve   // minus the header
        let coverSize = max(160, min(colWidth, availH - 60))
        return VStack(spacing: 0) {
            landscapeHeader
                .padding(.horizontal, Space.s5)
                .padding(.top, Space.s2)
                .padding(.bottom, Space.s3)
            HStack(alignment: .top, spacing: Space.s6) {
                // Left poster: vertically centred within the space above the mini-player.
                VStack(spacing: 0) {
                    Spacer(minLength: 0)
                    heroColumn(colWidth: colWidth, coverSize: coverSize)
                    Spacer(minLength: 0)
                }
                .frame(width: colWidth).frame(maxHeight: .infinity)
                .padding(.bottom, posterReserve)

                ScrollView {
                    VStack(alignment: .leading, spacing: Space.s6) {
                        trackListContent
                        extrasSection
                    }
                    .padding(.trailing, Space.s5)
                    .padding(.bottom, 96)   // last tracks clear the mini-player when scrolled up
                }
                .scrollIndicators(.hidden)
                .frame(maxHeight: .infinity)
            }
            .padding(.leading, Space.s5)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    /// Landscape header: back button, the Credits·Play·Download actions (which have no room in
    /// the short left column), and the favourite + overflow menu.
    private var landscapeHeader: some View {
        HStack(spacing: Space.s4) {
            Button { state.openedAlbumID = nil } label: {
                Image(systemName: "chevron.left").font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(p.text)
                    .frame(width: 40, height: 40)
                    .background(Circle().fill(p.glassFill))
                    .overlay(Circle().strokeBorder(p.edgeSoft, lineWidth: 1))
            }.buttonStyle(.soft)
            Spacer()
            circleButton("person.2.fill", size: 44) { creditsShown = true }
            Button { state.play(live, on: player) } label: {
                HStack(spacing: Space.s2) {
                    Image(systemName: "play.fill").font(.system(size: 14, weight: .bold))
                    Text("Play").font(.system(size: 16, weight: .bold))
                }
                .foregroundStyle(p.accentInk)
                .padding(.vertical, 12).padding(.horizontal, Space.s6)
                .background(Capsule().fill(p.accent))
            }
            .buttonStyle(.soft)
            .opacity(live.isPlayable ? 1 : 0.4).disabled(!live.isPlayable)
            circleButton(live.isFavourite ? "heart.fill" : "heart",
                         bounce: live.isFavourite, size: 44) { state.toggleFavourite(live.id) }
            Spacer()
            headerActions
        }
    }

    /// The left poster in landscape: a large cover with the title/artist centred beneath it.
    private func heroColumn(colWidth: CGFloat, coverSize: CGFloat) -> some View {
        VStack(spacing: Space.s4) {
            if !coverZoomed {
                iosCover(size: coverSize)
            } else {
                Color.clear.frame(width: coverSize, height: coverSize)   // reserve layout while zoomed
            }
            VStack(spacing: 4) {
                Text(live.title).font(.system(size: 20, weight: .bold)).kerning(-0.3)
                    .lineLimit(2).multilineTextAlignment(.center).foregroundStyle(p.text)
                Button { showArtist = true } label: {
                    Text(live.year.isEmpty ? live.artist : "\(live.artist) · \(live.year)")
                        .font(.system(size: 14, weight: .medium)).foregroundStyle(p.muted)
                }.buttonStyle(.plain)
                let owners = state.owners(of: live)
                if !owners.isEmpty {
                    HStack(spacing: Space.s2) {
                        OwnersMacaron(friends: owners, size: 20)
                        Text("\(owners.count) friend\(owners.count == 1 ? "" : "s") own this")
                            .font(.system(size: 11)).foregroundStyle(p.muted2)
                    }
                    .padding(.top, 2)
                }
            }
        }
        .frame(width: colWidth)
    }

    /// Tappable album cover (shared by both iOS layouts) — drives the zoom lightbox.
    private func iosCover(size: CGFloat) -> some View {
        AlbumArt(album: live, corner: 22)
            .frame(width: size, height: size)
            .matchedGeometryEffect(id: "albumCover", in: coverNS)
            .shadow(color: .black.opacity(0.16), radius: 14, y: 5)
            .onTapGesture {
                withAnimation(Motion.zoom) { coverZoomed = true }
            }
    }

    /// Title, artist/year, and the "friends own this" line — centred.
    private var iosMeta: some View {
        VStack(spacing: Space.s2) {
            Text(live.title).font(.system(size: 26, weight: .bold)).kerning(-0.4)
                .multilineTextAlignment(.center).lineLimit(3)
            Button { showArtist = true } label: {
                Text(live.year.isEmpty ? live.artist : "\(live.artist) · \(live.year)")
                    .font(.system(size: 15, weight: .medium)).foregroundStyle(p.muted)
            }.buttonStyle(.plain)
            let owners = state.owners(of: live)
            if !owners.isEmpty {
                HStack(spacing: Space.s2) {
                    OwnersMacaron(friends: owners, size: 22)
                    Text("\(owners.count) friend\(owners.count == 1 ? "" : "s") you follow own this")
                        .font(.system(size: 12)).foregroundStyle(p.muted2)
                }
                .padding(.top, 2)
            }
        }
    }

    /// Apple-Music-style action row: Credits · big Play pill · Download.
    private var iosActions: some View {
        HStack(spacing: Space.s4) {
            circleButton("person.2.fill", size: 52) { creditsShown = true }

            Button { state.play(live, on: player) } label: {
                HStack(spacing: Space.s2) {
                    Image(systemName: "play.fill").font(.system(size: 15, weight: .bold))
                    Text("Play").font(.system(size: 17, weight: .bold))
                }
                .foregroundStyle(p.accentInk)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 15)
                .background(Capsule().fill(p.accent))
            }
            .buttonStyle(.soft)
            .opacity(live.isPlayable ? 1 : 0.4).disabled(!live.isPlayable)

            circleButton(live.isFavourite ? "heart.fill" : "heart",
                         bounce: live.isFavourite, size: 52) { state.toggleFavourite(live.id) }
        }
        .padding(.top, Space.s2)
    }
    #endif

    @ViewBuilder private var lightbox: some View {
        GeometryReader { geo in
            let side = min(min(geo.size.width, geo.size.height) - 120, 640)
            ZStack {
                Rectangle().fill(.black.opacity(0.82)).ignoresSafeArea()
                    .transition(.opacity)
                AlbumArt(album: live, corner: 28)
                    .frame(width: max(side, 200), height: max(side, 200))
                    .matchedGeometryEffect(id: "albumCover", in: coverNS)
                    .shadow(color: .black.opacity(0.6), radius: 50, y: 24)
                    .modifier(LinkCursor())
            }
            .frame(width: geo.size.width, height: geo.size.height)
            .contentShape(Rectangle())
            .onTapGesture {
                withAnimation(Motion.zoom) { coverZoomed = false }
            }
        }
        .zIndex(10)
    }

    /// Auto-open the Edit sheet when something (e.g. Combine) requested it for this album.
    private func consumeEditRequest() {
        if state.editRequestID == album.id {
            state.editRequestID = nil
            editShown = true
        }
    }

    #if os(iOS)
    /// Shared action list for a track, used by both the row's "…" menu and its long-press menu.
    private func trackMenuItems(_ i: Int, _ track: Track) -> [AppMenuItem] {
        [
            AppMenuItem(title: "Play", systemImage: "play.fill") {
                state.nowPlayingAlbumID = album.id; player.play(tracks, startAt: i)
            },
            AppMenuItem(title: "Play next", systemImage: "text.insert") { player.playNext([track]) },
            AppMenuItem(title: "Add to queue", systemImage: "text.append") { player.addToQueue([track]) },
            AppMenuItem(title: state.isLiked(track) ? "Unlike" : "Like",
                        systemImage: state.isLiked(track) ? "heart.slash" : "heart") {
                state.toggleLikedSong(track)
            },
            AppMenuItem(title: "Add to playlist", systemImage: "music.note.list",
                        children: playlistChildren(i, track)),
            AppMenuItem(title: "Start radio", systemImage: "antenna.radiowaves.left.and.right") {
                state.startRadio(album: live, track: track, on: player)
            },
            .divider(),
            AppMenuItem(title: "View credits", systemImage: "person.2.fill") {
                trackRef = TrackRef(title: track.title, index: i)
            },
        ]
    }

    /// The "Add to playlist" submenu for a track: a new playlist, or any existing one.
    private func playlistChildren(_ i: Int, _ track: Track) -> [AppMenuItem] {
        var kids: [AppMenuItem] = [
            AppMenuItem(title: "New playlist…", systemImage: "plus") {
                state.createPlaylistAndAdd(track: track, index: i, of: live)
            }
        ]
        for pl in state.playlists.filter({ $0.kind == .playlist }) {
            kids.append(AppMenuItem(title: pl.name, systemImage: "music.note.list") {
                state.addTrack(track, index: i, of: live, toPlaylist: pl.id)
            })
        }
        return kids
    }
    #endif

    private func trackRow(_ i: Int, _ track: Track) -> some View {
        // Match on identity OR title/index — the detail list and the player queue are
        // resolved separately, so their Track UUIDs differ even for the same song.
        let isCurrentTrack = player.current?.id == track.id
            || player.current?.title == track.title
            || (player.current != nil && player.index == i)
        let playing = isCurrentAlbum && isCurrentTrack
        #if os(iOS)
        return HStack(spacing: Space.s4) {
            ZStack {
                if playing && player.isPlaying {
                    NowPlayingBars(color: p.accent)
                } else if playing {
                    Image(systemName: "pause.fill").font(.system(size: 12)).foregroundStyle(p.accent)
                } else {
                    Text("\(i + 1)").font(.system(size: 15)).foregroundStyle(p.muted2)
                }
            }.frame(width: 24)
            VStack(alignment: .leading, spacing: 2) {
                Text(track.title).font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(playing ? p.accent : p.text).lineLimit(1)
                Text(track.artist).font(.system(size: 14))
                    .foregroundStyle(p.muted).lineLimit(1)
            }
            Spacer(minLength: Space.s2)
            Menu {
                ForEach(trackMenuItems(i, track)) { item in
                    if item.isDivider {
                        Divider()
                    } else if let kids = item.children {
                        Menu {
                            ForEach(kids) { k in
                                Button(action: k.action) { Label(k.title, systemImage: k.systemImage) }
                            }
                        } label: { Label(item.title, systemImage: item.systemImage) }
                    } else {
                        Button(action: item.action) { Label(item.title, systemImage: item.systemImage) }
                    }
                }
                if let url = shareURL {
                    Divider()
                    ShareLink(item: url, subject: Text(track.title),
                              message: Text("\(track.title) — \(track.artist)")) {
                        Label("Share", systemImage: "square.and.arrow.up")
                    }
                }
            } label: {
                Image(systemName: "ellipsis").font(.system(size: 17)).foregroundStyle(p.muted)
                    .frame(width: 40, height: 44).contentShape(Rectangle())
            }
        }
        .padding(.vertical, Space.s3)
        .contentShape(Rectangle())
        .onTapGesture { state.nowPlayingAlbumID = album.id; player.play(tracks, startAt: i) }
        .nativeContextMenu { trackMenuItems(i, track) }
        #else
        return Button {
            state.nowPlayingAlbumID = album.id
            player.play(tracks, startAt: i)
        } label: {
            HStack(spacing: Space.s4) {
                ZStack {
                    if playing && player.isPlaying {
                        NowPlayingBars(color: p.accent)
                    } else if playing {
                        Image(systemName: "pause.fill").font(.system(size: 11)).foregroundStyle(p.accent)
                    } else {
                        Text("\(i + 1)").font(.system(size: 13, design: .monospaced)).foregroundStyle(p.muted2)
                    }
                }.frame(width: 26)
                Text(track.title).font(.system(size: 14, weight: playing ? .semibold : .regular))
                    .foregroundStyle(playing ? p.accent : p.text.opacity(0.85)).lineLimit(1)
                Spacer()
            }
            .padding(.vertical, Space.s3).padding(.horizontal, Space.s3)
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(playing ? p.glassFill : .clear))
            .contentShape(Rectangle())
            .hoverHighlight(cornerRadius: 10, active: playing)
        }
        .buttonStyle(.soft(hover: 1.0, press: 0.995, brighten: 0))
        .appContextMenu {
            [
                AppMenuItem(title: "Play", systemImage: "play.fill") {
                    state.nowPlayingAlbumID = album.id; player.play(tracks, startAt: i)
                },
                AppMenuItem(title: "View credits", systemImage: "person.2.fill") {
                    trackRef = TrackRef(title: track.title, index: i)
                }
            ]
        }
        #endif
    }

    @ViewBuilder
    private var trackListContent: some View {
        VStack(alignment: .leading, spacing: Space.s3) {
            HStack {
                Text("TRACKS").font(.system(size: 11, weight: .bold)).kerning(1).foregroundStyle(p.muted2)
                Spacer()
                #if os(macOS)
                Text("Right-click a track for its credits")
                    .font(.system(size: 11)).foregroundStyle(p.muted2)
                #endif
            }
            if loading {
                OrbLoadingRow(text: "Loading tracks…", size: 64)
            } else if tracks.isEmpty {
                Text("Couldn't load tracks for this album.")
                    .font(.system(size: 13)).foregroundStyle(p.muted)
                    .frame(maxWidth: .infinity, minHeight: 120)
            } else {
                VStack(spacing: 0) {
                    ForEach(Array(tracks.enumerated()), id: \.element.id) { i, track in
                        trackRow(i, track)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    #if os(iOS)
    /// Top-right actions: download + an "…" menu, as separate native glass circles
    /// (matching the back button) rather than a grouped capsule.
    private var headerActions: some View {
        HStack(spacing: Space.s2) {
            downloadButton(size: 40)
            Menu {
                Button { creditsShown = true } label: { Label("Credits", systemImage: "person.2.fill") }
                if let url = shareURL {
                    ShareLink(item: url, subject: Text(live.title),
                              message: Text("\(live.title) — \(live.artist)")) {
                        Label("Share", systemImage: "square.and.arrow.up")
                    }
                }
                Menu {
                    Button { state.createPlaylistAndAdd(live) } label: { Label("New playlist…", systemImage: "plus") }
                    ForEach(state.playlists.filter { $0.kind == .playlist }) { pl in
                        Button { state.addAlbum(live, toPlaylist: pl.id) } label: { Text(pl.name) }
                    }
                } label: { Label("Add to playlist", systemImage: "music.note.list") }
                Divider()
                // Maintenance actions — editing details, credits fetch/edit/reset — under Manage.
                Menu {
                    Button { editShown = true } label: { Label("Edit details", systemImage: "pencil") }
                    Button { editCreditsShown = true } label: { Label("Album credits…", systemImage: "square.and.pencil") }
                    if live.canResetToOriginal {
                        Button { state.resetToOriginal(albumID: live.id) } label: {
                            Label("Reset to original", systemImage: "arrow.uturn.backward")
                        }
                    }
                } label: { Label("Manage", systemImage: "slider.horizontal.3") }
                Divider()
                Button(role: .destructive) {
                    state.deleteAlbums([live.id]); state.openedAlbumID = nil
                } label: { Label("Remove from library", systemImage: "trash") }
            } label: {
                Image(systemName: "ellipsis").font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(p.text)
                    .frame(width: 40, height: 40)
                    .background(Circle().fill(p.glassFill))
                    .overlay(Circle().strokeBorder(p.edgeSoft, lineWidth: 1))
            }
        }
    }
    #endif

    @ViewBuilder
    private func downloadButton(size: CGFloat = 40) -> some View {
        if album.canDownload, state.downloads[album.id] != .done {
            if state.downloads[album.id] == .downloading {
                circleProgress(size: size)
            } else {
                circleButton("arrow.down", size: size) { state.download(album) }
            }
        } else if album.isDownloaded {
            circleButton("checkmark", size: size) {}
        }
    }

    private func circleProgress(size: CGFloat = 40) -> some View {
        ZStack { Circle().fill(p.glassFill); OrbLoader(size: 64) }
            .frame(width: size, height: size)
            .overlay(Circle().strokeBorder(p.edgeSoft, lineWidth: 1))
    }

    private func circleButton(_ system: String, bounce: Bool = false, size: CGFloat = 40, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: system).font(.system(size: size * 0.36)).foregroundStyle(p.text)
                .contentTransition(.symbolEffect(.replace))
                .symbolEffect(.bounce, value: bounce)
                .frame(width: size, height: size)
                .background(Circle().fill(p.glassFill))
                .overlay(Circle().strokeBorder(p.edgeSoft, lineWidth: 1))
        }.buttonStyle(.soft)
    }

    private func load() async {
        // Show a cached tracklist immediately (offline, single-track, a prior visit, or a persisted
        // page from a previous launch) — no spinner.
        if let cached = state.cachedTracks(for: album) {
            tracks = cached
            if extras == nil { extras = state.cachedExtras(for: album) }
            loading = false
            // A persisted (stale) page has expired stream URLs, and extras may still be missing —
            // refresh in the background. The display already showed instantly above.
            if state.isStalePage(album) || extras == nil {
                let page = await state.resolveAlbumPage(for: album)
                tracks = page.tracks
                extras = page.extras
            }
        } else {
            loading = true
            // One fetch for both the tracklist and the About/extras (previously two downloads).
            let page = await state.resolveAlbumPage(for: album)
            tracks = page.tracks
            extras = page.extras
            loading = false
        }
    }

    #if os(iOS)
    /// Below the tracks: the album presentation text and other albums by the artist.
    private var hasExtras: Bool {
        extras?.about != nil || extras?.location != nil
            || (extras?.label ?? live.label) != nil || !moreByArtist.isEmpty
    }

    @ViewBuilder
    private var extrasSection: some View {
        if hasExtras {
        VStack(alignment: .leading, spacing: Space.s6) {
            Divider().overlay(p.edgeSoft)
            if let about = extras?.about {
                VStack(alignment: .leading, spacing: Space.s2) {
                    Text("ABOUT").font(.system(size: 11, weight: .bold)).kerning(1).foregroundStyle(p.muted2)
                    ExpandableText(text: about, lineLimit: 5)
                }
            }
            // Place + record label.
            let label = extras?.label ?? live.label
            if extras?.location != nil || label != nil {
                VStack(alignment: .leading, spacing: 8) {
                    if let loc = extras?.location {
                        // Tap the origin → open the collection map flown to this place (macOS parity).
                        Button { state.mapFocusLocation = loc; state.showCollectionMap = true } label: {
                            Label(loc, systemImage: "mappin.and.ellipse")
                                .font(.system(size: 13, weight: .medium)).foregroundStyle(p.muted)
                        }.buttonStyle(.plain)
                    }
                    if let label {
                        Label(label, systemImage: "tag")
                            .font(.system(size: 13, weight: .medium)).foregroundStyle(p.muted)
                    }
                }
            }
            if !moreByArtist.isEmpty {
                VStack(alignment: .leading, spacing: Space.s3) {
                    Text("MORE BY \(live.artist.uppercased())")
                        .font(.system(size: 11, weight: .bold)).kerning(1).foregroundStyle(p.muted2).lineLimit(1)
                    ScrollView(.horizontal) {
                        HStack(spacing: Space.s4) {
                            ForEach(moreByArtist) { a in
                                Button { state.openedAlbumID = a.id } label: {
                                    VStack(alignment: .leading, spacing: 6) {
                                        AlbumArt(album: a, corner: 10).frame(width: 132, height: 132)
                                        Text(a.title).font(.system(size: 12, weight: .semibold))
                                            .lineLimit(1).frame(width: 132, alignment: .leading)
                                    }
                                }.buttonStyle(.plain)
                            }
                        }
                    }
                    .scrollIndicators(.hidden)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.top, Space.s5)
        }
    }
    #endif
}

#if os(iOS)
/// Text clamped to `lineLimit` lines with a "More"/"Show less" toggle — shown only when the
/// text actually overflows (measured by comparing the clamped vs full rendered height).
private struct ExpandableText: View {
    let text: String
    let lineLimit: Int
    @Environment(\.palette) private var p
    @State private var expanded = false
    @State private var truncated = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(text)
                .font(.system(size: 14)).foregroundStyle(p.text.opacity(0.85))
                .lineLimit(expanded ? nil : lineLimit)
                .fixedSize(horizontal: false, vertical: true)
                .background(
                    Text(text).font(.system(size: 14)).lineLimit(lineLimit)
                        .fixedSize(horizontal: false, vertical: true).hidden()
                        .overlay(GeometryReader { clamped in
                            Text(text).font(.system(size: 14))
                                .fixedSize(horizontal: false, vertical: true).hidden()
                                .background(GeometryReader { full in
                                    Color.clear.onAppear {
                                        truncated = full.size.height > clamped.size.height + 1
                                    }
                                })
                        })
                )
            if truncated {
                Button(expanded ? "Show less" : "More") {
                    withAnimation(Motion.screen) { expanded.toggle() }
                }
                .font(.system(size: 13, weight: .semibold)).foregroundStyle(p.accent)
            }
        }
    }
}

/// Bottom sheet with the artist's location + bio. Location comes from Bandcamp
/// (the album page); the bio is fetched + cached by ArtistBioService
/// (MusicBrainz → Wikipedia, then Genius), the same source the macOS app uses.
private struct ArtistSheet: View {
    let artist: String
    let location: String?
    let ownedTitles: [String]
    var bandcampItemURL: String? = nil
    var identity: String? = nil
    @Environment(\.palette) private var p
    @Environment(\.dismiss) private var dismiss

    @State private var bio: ArtistBio?
    @State private var loading = true

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Space.s4) {
                HStack {
                    Text(artist).font(.system(size: 24, weight: .bold)).kerning(-0.4)
                    Spacer()
                    Button { dismiss() } label: {
                        Image(systemName: "xmark").font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(p.text).frame(width: 32, height: 32)
                            .background(Circle().fill(p.glassFill))
                    }.buttonStyle(.plain)
                }
                if let loc = location {
                    Label(loc, systemImage: "mappin.and.ellipse")
                        .font(.system(size: 14)).foregroundStyle(p.muted)
                }
                if let bio, !bio.text.isEmpty {
                    Text(bio.text).font(.system(size: 15)).foregroundStyle(p.text.opacity(0.9))
                        .fixedSize(horizontal: false, vertical: true)
                    if let src = bio.sourceURL, let url = URL(string: src) {
                        Link("Read more on \(bio.sourceName)", destination: url)
                            .font(.system(size: 13)).foregroundStyle(p.accent)
                    } else {
                        Text("Source: \(bio.sourceName)").font(.system(size: 12)).foregroundStyle(p.muted2)
                    }
                } else if loading {
                    HStack(spacing: Space.s2) { OrbLoader(size: 48); Text("Looking up…").font(.system(size: 13)).foregroundStyle(p.muted) }
                } else {
                    Text("No artist bio found.").font(.system(size: 14)).foregroundStyle(p.muted2)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(Space.s5)
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
        .background(p.page)
        .task {
            bio = await ArtistBioService.bio(artist: artist, ownedAlbumTitles: ownedTitles,
                                             bandcampItemURL: bandcampItemURL, identity: identity)
            loading = false
        }
    }
}
#endif

/// Wraps content in a vertical ScrollView on iOS (so the whole album page scrolls),
/// and leaves it untouched on macOS (which scrolls the tracklist independently).
private struct ScrollIfIOS: ViewModifier {
    func body(content: Content) -> some View {
        #if os(iOS)
        ScrollView { content }.scrollIndicators(.hidden)
        #else
        content
        #endif
    }
}

/// A tiny animated equalizer shown next to the currently-playing track.
struct NowPlayingBars: View {
    var color: Color
    @State private var animating = false

    var body: some View {
        HStack(spacing: 2) {
            ForEach(0..<3) { i in
                Capsule().fill(color)
                    .frame(width: 3, height: 13)
                    // Animate a transform (scaleY), not the frame height — a height change
                    // re-lays-out every frame; a scale runs on the GPU.
                    .scaleEffect(y: animating ? 1 : 0.3, anchor: .bottom)
                    .animation(.easeInOut(duration: 0.5).repeatForever().delay(Double(i) * 0.15), value: animating)
            }
        }
        .frame(height: 13)
        .onAppear { animating = true }
    }
}
