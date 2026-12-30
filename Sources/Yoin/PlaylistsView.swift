import SwiftUI
import UniformTypeIdentifiers
import CabinCore
#if os(iOS)
import PhotosUI
import TipKit
#endif

/// The Playlists screen: a rail of playlists on the left, the selected playlist's
/// ordered tracks (drag to reorder, swipe/⌫ to remove) on the right.
struct PlaylistsView: View {
    /// Test-hook latch (YOIN_PLAYLIST): fire once per launch, not on every return to the list.
    private static var playlistHookFired = false
    private static var benchFired = false
    private static var hubBenchFired = false
    @EnvironmentObject var state: AppState
    @EnvironmentObject var player: PlayerEngine
    @Environment(\.palette) private var p
    @Environment(\.pageMargin) private var pageMargin
    @Namespace private var albumNS
    @Environment(\.displayScale) private var displayScale

    private var selected: Playlist? {
        state.playlists.first { $0.id == state.selectedPlaylistID } ?? state.playlists.first
    }

    #if os(iOS)
    @State private var newPlaylistShown = false
    @State private var newPlaylistName = ""
    @State private var newKind: PlaylistKind = .playlist
    /// Trip Mix: its first-time intro, and its page.
    @State private var tripIntroShown = false
    @State private var tripMixShown = false
    private let tripTip = TripMixTip()
    #endif

    var body: some View {
        #if os(macOS)
        HStack(spacing: 0) {
            rail
                .frame(width: 260)
            Divider().overlay(p.edgeSoft)
            Group {
                if let pl = selected {
                    PlaylistDetail(playlist: pl)
                } else {
                    emptyDetail
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .onAppear {
            if state.selectedPlaylistID == nil { state.selectedPlaylistID = state.playlists.first?.id }
        }
        #else
        // iOS: single column — a native list; tapping a row pushes its detail.
        iosRail
            .task {
                // Test hook: YOIN_PLAYLIST=<name> opens that playlist; YOIN_PLAYLIST_SHUFFLE also shuffles it.
                // Once per launch — this list's .task re-runs every time you navigate back to it.
                let env = ProcessInfo.processInfo.environment
                guard !Self.playlistHookFired, let q = env["YOIN_PLAYLIST"],
                      let pl = state.playlists.first(where: { $0.name.localizedCaseInsensitiveContains(q) }) else { return }
                Self.playlistHookFired = true
                try? await Task.sleep(nanoseconds: 600_000_000)
                state.selectedPlaylistID = pl.id
                if env["YOIN_PLAYLIST_SHUFFLE"] != nil { state.playPlaylist(pl, on: player, shuffled: true) }
            }
            .navigationDestination(item: $state.selectedPlaylistID) { id in
                Group {
                    if id == AppState.likedSongsID {
                        PlaylistDetail(playlist: state.likedSongsPlaylist)
                    } else if id == AppState.likedAlbumsID {
                        PlaylistDetail(playlist: state.likedAlbumsSet)
                    } else if let pl = state.playlists.first(where: { $0.id == id }) {
                        PlaylistDetail(playlist: pl)
                    }
                }
                // Opening an album from a Set pushes it on top of this detail (not from the root,
                // which would clash with this playlist destination and bounce to the list).
                .albumDetailDestination(p, ns: albumNS)
            }
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        Button { newKind = .playlist; newPlaylistName = ""; newPlaylistShown = true } label: {
                            Label("New playlist", systemImage: "music.note.list")
                        }
                        Button { newKind = .set; newPlaylistName = ""; newPlaylistShown = true } label: {
                            Label("New set", systemImage: "square.grid.2x2")
                        }
                        // Trip Mix: the intro the first time, then the lengths (hidden once one exists).
                        AddTripMixMenuItem(showIntro: { tripIntroShown = true })
                        Divider()
                        // Smart playlists — auto-generated, kept fresh as you listen.
                        Menu {
                            let cal = Calendar.current, now = Date()
                            let y = cal.component(.year, from: now), m = cal.component(.month, from: now)
                            Button("Best of \(SmartRule.monthName(m))") { state.createSmartPlaylist(.bestOf(year: y, month: m)) }
                            ForEach(RecapBuilder.years(), id: \.self) { yr in
                                Button("Best of \(String(yr))") { state.createSmartPlaylist(.bestOf(year: yr, month: nil)) }
                            }
                        } label: { Label("Best of…", systemImage: "trophy") }
                    } label: { Image(systemName: "plus") }
                }
            }
            .sheet(isPresented: $tripIntroShown) {
                TripMixIntro { tripMixShown = true }
                    .environment(\.palette, p)
            }
            .navigationDestination(isPresented: $tripMixShown) {
                TripMixPage(store: state.downloadProgressStore)
                    .albumDetailDestination(p, ns: albumNS)
            }
            .task(id: state.albums.count) {
                TripMixTip.libraryCount = state.albums.count
                if state.hasTripMix { TripMixTip.created = true }
            }
            .task {
                // QA hook: CABIN_TRIPMIX=page|hours opens the Trip Mix page (making a 2-hour mix
                // from the first albums if none, never downloading); =hours also opens Change
                // Hours. CABIN_TRIPMIX_CARD=1 shows a fake download card on it.
                guard let q = ProcessInfo.processInfo.environment["CABIN_TRIPMIX"], q == "page" || q == "hours" else { return }
                for _ in 0..<20 where state.albums.isEmpty { try? await Task.sleep(for: .milliseconds(250)) }
                try? await Task.sleep(for: .milliseconds(500))
                state.qaSeedTripMix()
                if ProcessInfo.processInfo.environment["CABIN_TRIPMIX_CARD"] != nil { state.qaFakeTripBatch() }
                tripMixShown = true
            }
            .alert(newKind == .set ? "New Set" : "New Playlist", isPresented: $newPlaylistShown) {
                TextField(newKind == .set ? "Set name" : "Playlist name", text: $newPlaylistName)
                Button("Create") {
                    let name = newPlaylistName.trimmingCharacters(in: .whitespaces)
                    let pl = newKind == .set
                        ? state.createSet(named: name.isEmpty ? "New Set" : name)
                        : state.createPlaylist(named: name.isEmpty ? "New Playlist" : name)
                    state.selectedPlaylistID = pl.id
                }
                Button("Cancel", role: .cancel) { }
            } message: {
                Text(newKind == .set ? "A box of whole albums you flip through." : "Name your playlist.")
            }
        #endif
    }

    #if os(iOS)
    /// Cover-led playlists home: "Made for you" mixes, Radio as station cards, then the user's
    /// records grouped by kind — "Made for you" (smart mixes) as wide cards, playlists as a cover
    /// grid, and Sets as fanned record sleeves. Every card plays in place (▶) or long-presses for
    /// Shuffle / Rename / Delete; tapping opens it.
    private var iosRail: some View {
        GeometryReader { geo in
            // The shared page margin and cover columns: two across on a phone, the Mac's on iPad.
            let pad = pageMargin
            let tile = CoverGrid.tile(for: geo.size.width - pad * 2)
            let cell = max(100, tile.side)
            let gridCols = Array(repeating: GridItem(.fixed(cell), spacing: tile.spacing, alignment: .top), count: tile.count)
            let made = state.playlists.filter { $0.isSmart }
            let mine = state.playlists.filter { !$0.isSmart && $0.kind == .playlist }
            let sets = state.playlists.filter { $0.kind == .set }
            ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: Space.s6) {
                    // Trip Mix: the small row once it exists; until then, a one-time tip pointing at +.
                    if state.hasTripMix {
                        TripMixRow { tripMixShown = true }
                    } else {
                        TipView(tripTip) { action in
                            if action.id == "add" { tripIntroShown = true }
                        }
                        .tipViewStyle(TripTipStyle())
                        .tipCornerRadius(24)
                        .tint(p.text)
                    }
                    if !made.isEmpty {
                        VStack(alignment: .leading, spacing: Space.s3) {
                            railHeader("Made for you")
                            ScrollView(.horizontal) {
                                HStack(spacing: Space.s3) {
                                    ForEach(made) { mixCard($0, width: min(geo.size.width * 0.72, 300)) }
                                }
                            }
                            .scrollIndicators(.hidden)
                            // Cards scroll out to the screen edges without widening the page
                            // (a negative-padding bleed let the whole page drag sideways).
                            .scrollClipDisabled()
                        }
                    }

                    VStack(alignment: .leading, spacing: Space.s3) {
                        railHeader("Radio") {
                            NavigationLink { RadioView().environment(\.palette, p) } label: {
                                Text("All stations").font(.uiSubheadline.weight(.semibold)).foregroundStyle(p.accent)
                            }
                        }
                        stationCards
                    }

                    VStack(alignment: .leading, spacing: Space.s3) {
                        railHeader("Your playlists")
                        // Liked Songs leads the grid as an ordinary tile (not a hero) — then your
                        // playlists, or a "New playlist" tile while you have none.
                        LazyVGrid(columns: gridCols, alignment: .leading, spacing: Space.s5) {
                            likedCard(side: cell)
                            ForEach(mine) { coverCard($0, side: cell) }
                            if mine.isEmpty { newPlaylistCard(side: cell) }
                        }
                    }

                    VStack(alignment: .leading, spacing: Space.s3) {
                        railHeader("Sets").id("sets")
                        // Liked Albums (every hearted album) leads the row, then your own sets.
                        LazyVGrid(columns: gridCols, alignment: .leading, spacing: Space.s5) {
                            // A card's spines are the crate's shrunk to the card: the same board
                            // share of its width as a crate sleeve's spine is of the sleeve's.
                            let spine = StackDeck.boardShare * cell
                            setCard(state.likedAlbumsSet, side: cell, spine: spine)
                            ForEach(sets) { setCard($0, side: cell, spine: spine) }
                            if sets.isEmpty { newSetCard(side: cell) }
                        }
                    }
                    // Draw each set card's pile of spines once, while the home sits idle, so
                    // scrolling down to the Sets doesn't build ~30 spines per card mid-scroll.
                    .task(id: pilePrerenderID([state.likedAlbumsSet] + sets, side: cell)) {
                        await prerenderPiles([state.likedAlbumsSet] + sets, side: cell)
                    }
                }
                .padding(.horizontal, pad)
                .padding(.top, Space.s2)
                .padding(.bottom, 120)   // clear the floating mini-player + tab bar
                .id("top")   // scroll anchor (a zero-height spacer row would add a section gap)
            }
            .scrollIndicators(.hidden)
            // Content fades under the floating controls (no solid band), like Search and Wishlist.
            .scrollEdgeEffectStyle(.soft, for: .top)
            .task {
                // Test hook: YOIN_PLAYLISTS_SCROLL=sets scrolls the home to the Sets row.
                guard let target = ProcessInfo.processInfo.environment["YOIN_PLAYLISTS_SCROLL"], !Self.playlistHookFired else { return }
                Self.playlistHookFired = true
                state.selectedPlaylistID = nil   // stay on the home, not a restored playlist
                try? await Task.sleep(nanoseconds: 800_000_000)
                proxy.scrollTo(target == "sets" ? "sets" : "top", anchor: .top)
            }
            .task {
                // QA: CABIN_HUB_SCROLLBENCH=<passes> scrolls the Playlists home down to the bottom and
                // back up, like a steady drag, and logs the frame pacing as "[hubscroll] …".
                guard let n = ProcessInfo.processInfo.environment["CABIN_HUB_SCROLLBENCH"].flatMap(Int.init),
                      !Self.hubBenchFired else { return }
                Self.hubBenchFired = true
                state.selectedPlaylistID = nil
                Task { @MainActor in
                    try? await Task.sleep(for: .seconds(4))
                    HubScrollBench.shared.run(passes: n)
                }
            }
            .task {
                // QA: CABIN_SET_BENCH=auto|<name>,<name> opens sets the way a card tap does and logs
                // the frame pacing of each open as "[setbench] …" (read via devicectl --console).
                guard let spec = ProcessInfo.processInfo.environment["CABIN_SET_BENCH"], !Self.benchFired else { return }
                Self.benchFired = true
                let rounds = ProcessInfo.processInfo.environment["CABIN_SET_BENCH_ROUNDS"].flatMap(Int.init) ?? 2
                let all = [state.likedAlbumsSet] + state.playlists.filter { $0.kind == .set }
                var picks: [Playlist] = []
                if spec == "auto" {
                    if let big = all.max(by: { $0.albumRefs.count < $1.albumRefs.count }) { picks.append(big) }
                    if let custom = all.first(where: { $0.coverImageData != nil }) { picks.append(custom) }
                    if let plain = all.first(where: { s in s.coverImageData == nil && !picks.contains { $0.id == s.id } && !s.isEmpty }) { picks.append(plain) }
                } else {
                    picks = spec.split(separator: ",").compactMap { q in all.first { $0.name.localizedCaseInsensitiveContains(q) } }
                }
                state.selectedPlaylistID = nil
                // Unstructured: pushing a set ends this view's .task (it would cancel the sleeps).
                Task { @MainActor in
                try? await Task.sleep(for: .seconds(3))
                proxy.scrollTo("sets", anchor: .top)
                try? await Task.sleep(for: .seconds(2))
                for round in 1...rounds {
                    for pl in picks {
                        let label = "r\(round) \(pl.name) (\(pl.albumRefs.count) albums\(pl.coverImageData != nil ? ", custom cover" : ""))"
                        SetOpenBench.shared.start(seconds: 1.5, label: "open " + label)
                        state.selectedPlaylistID = pl.id
                        try? await Task.sleep(for: .seconds(2.5))
                        SetOpenBench.shared.start(seconds: 1.5, label: "back " + label)
                        state.selectedPlaylistID = nil
                        try? await Task.sleep(for: .seconds(2.5))
                    }
                }
                }
            }
            }
        }
        .task { await state.rebuildSmartPlaylistsIfStale() }
        .task(id: state.albums.count) { await state.refreshRadioSuggestions() }
    }

    private func railHeader(_ title: String) -> some View { railHeader(title) { EmptyView() } }

    private func railHeader<Trailing: View>(_ title: String, @ViewBuilder trailing: () -> Trailing) -> some View {
        HStack(alignment: .firstTextBaseline) {
            SectionTitle(title)
            Spacer()
            trailing()
        }
    }

    /// Liked Songs as a regular grid tile: a quiet heart cover, name and count, ▶ to play.
    private func likedCard(side: CGFloat) -> some View {
        let count = state.likedTracks.count
        return VStack(alignment: .leading, spacing: Space.s2) {
            Button { state.selectedPlaylistID = AppState.likedSongsID } label: {
                RoundedRectangle(cornerRadius: CoverGrid.corner, style: .continuous).fill(p.glassFill)
                    .overlay {
                        Image(systemName: "heart.fill").scaledFont(side * 0.26, weight: .semibold)
                            .foregroundStyle(p.muted)
                    }
                    .overlay(RoundedRectangle(cornerRadius: CoverGrid.corner, style: .continuous).strokeBorder(p.edgeSoft, lineWidth: 1))
                    .frame(width: side, height: side)
            }
            .buttonStyle(.soft(hover: 1.0, press: Press.large, brighten: 0))
            .overlay(alignment: .bottomTrailing) {
                if count > 0 {
                    playBubble(dark: true) { player.shuffle = false; state.playPlaylist(state.likedSongsPlaylist, on: player) }
                        .padding(Space.s2)
                }
            }
            VStack(alignment: .leading, spacing: 1) {
                Text("Liked Songs").font(.uiSubheadline.weight(.semibold)).foregroundStyle(p.text).lineLimit(1)
                Text(count == 0 ? "Tap ♥ on a song" : "\(count) song\(count == 1 ? "" : "s")")
                    .font(.uiSubheadline).foregroundStyle(p.muted).lineLimit(1)
            }
        }
        .frame(width: side, alignment: .leading)
    }

    /// Dashed "New set" tile shown beside Liked Albums while you have no sets of your own.
    private func newSetCard(side: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: Space.s2) {
            Button { newKind = .set; newPlaylistName = ""; newPlaylistShown = true } label: {
                RoundedRectangle(cornerRadius: CoverGrid.corner, style: .continuous)
                    .strokeBorder(p.edgeSoft, style: StrokeStyle(lineWidth: 1.5, dash: [6, 5]))
                    .overlay {
                        Image(systemName: "plus").scaledFont(28, weight: .semibold).foregroundStyle(p.muted)
                    }
                    .frame(width: side, height: side)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.soft(hover: 1.0, press: Press.large, brighten: 0))
            VStack(alignment: .leading, spacing: 1) {
                Text("New set").scaledFont(15, weight: .semibold).foregroundStyle(p.text)
                Text("A box of whole albums").scaledFont(13).foregroundStyle(p.muted).lineLimit(1)
            }
        }
        .frame(width: side, alignment: .leading)
    }

    /// Dashed "New playlist" tile shown in the grid while you have no playlists yet.
    private func newPlaylistCard(side: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: Space.s2) {
            Button { newKind = .playlist; newPlaylistName = ""; newPlaylistShown = true } label: {
                RoundedRectangle(cornerRadius: CoverGrid.corner, style: .continuous)
                    .strokeBorder(p.edgeSoft, style: StrokeStyle(lineWidth: 1.5, dash: [6, 5]))
                    .overlay {
                        Image(systemName: "plus").scaledFont(28, weight: .semibold).foregroundStyle(p.muted)
                    }
                    .frame(width: side, height: side)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.soft(hover: 1.0, press: Press.large, brighten: 0))
            VStack(alignment: .leading, spacing: 1) {
                Text("New playlist").scaledFont(15, weight: .semibold).foregroundStyle(p.text)
                Text("Or long-press any song").scaledFont(13).foregroundStyle(p.muted).lineLimit(1)
            }
        }
        .frame(width: side, alignment: .leading)
    }

    /// Radio as cover cards — each station shows albums it will actually play and the plain fact
    /// behind it. Until there's history to build on, a single Library radio card stands in.
    private var stationCards: some View {
        ScrollView(.horizontal) {
            HStack(alignment: .top, spacing: Space.s3) {
                if state.radioSuggestionsLoaded && state.radioSuggestions.isEmpty {
                    emptyCard("Library radio", detail: "Endless mix from everything you own",
                              symbol: "antenna.radiowaves.left.and.right") { state.startLibraryRadio(on: player) }
                        .frame(width: 300)
                }
                ForEach(state.radioSuggestions) { stationCard($0, side: 148) }
            }
        }
        .scrollIndicators(.hidden)
        .scrollClipDisabled()   // cards reach the screen edges without widening the page
    }

    private func stationCard(_ s: RadioSuggestion, side: CGFloat) -> some View {
        let live = state.radioActive && state.currentRadioSeed == s.seed
        return Button { state.startStation(s.seed, on: player) } label: {
            VStack(alignment: .leading, spacing: Space.s2) {
                StationArt(covers: s.covers, side: side, live: live, starting: state.radioStarting == s.seed)
                VStack(alignment: .leading, spacing: 1) {
                    Text(s.title).scaledFont(15, weight: .semibold).foregroundStyle(p.text).lineLimit(1)
                    Text(s.subtitle).scaledFont(12).foregroundStyle(p.muted)
                        .lineLimit(2, reservesSpace: true).multilineTextAlignment(.leading)
                }
            }
            .frame(width: side, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.soft(hover: 1.0, press: Press.large, brighten: 0))
        .contextMenu {
            Button { state.startStation(s.seed, on: player) } label: { Label("Play", systemImage: "play.fill") }
            if !state.isStationSaved(s.seed) {
                Button { state.saveStation(s.seed, name: s.savedName) } label: { Label("Save station", systemImage: "plus") }
            }
        }
        .accessibilityLabel("\(s.title) radio, \(s.subtitle)\(live ? ", on air" : "")")
    }

    /// A "Made for you" smart mix: its covers blurred into a wash behind the title and blurb.
    private func mixCard(_ pl: Playlist, width: CGFloat) -> some View {
        let h: CGFloat = 150
        return Button { state.selectedPlaylistID = pl.id } label: {
            ZStack(alignment: .bottomLeading) {
                PlaylistMosaic(tracks: pl.coverTracks, side: width, custom: pl.coverImageData)
                    .frame(width: width, height: h).clipped()
                    .blur(radius: 26).scaleEffect(1.25)
                LinearGradient(colors: [.black.opacity(0.25), .black.opacity(0.05), .black.opacity(0.7)],
                               startPoint: .top, endPoint: .bottom)
                if let rule = pl.smart {
                    Label(rule.blurb, systemImage: rule.symbol)
                        .scaledFont(12, weight: .semibold).foregroundStyle(.white.opacity(0.85))
                        .lineLimit(1)
                        .padding(Space.s4)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                }
                HStack(alignment: .bottom, spacing: Space.s3) {
                    PlaylistMosaic(tracks: pl.coverTracks, side: 64, custom: pl.coverImageData)
                        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                        .shadow(color: .black.opacity(0.4), radius: 8, y: 4)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(pl.name).scaledFont(18, weight: .bold).foregroundStyle(.white)
                            .lineLimit(2).multilineTextAlignment(.leading)
                        Text(pl.itemCountLabel).scaledFont(12, weight: .medium).foregroundStyle(.white.opacity(0.7))
                    }
                    Spacer(minLength: 44)
                }
                .padding(Space.s4)
            }
            .frame(width: width, height: h)
            .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
            .contentShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
        }
        .buttonStyle(.soft(hover: 1.0, press: Press.large, brighten: 0))
        .overlay(alignment: .bottomTrailing) {
            if !pl.isEmpty { playBubble(dark: false) { play(pl) }.padding(Space.s3) }
        }
        .nativeContextMenu { cardMenu(pl) }
    }

    /// A playlist as a big square cover with its name and count underneath.
    private func coverCard(_ pl: Playlist, side: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: Space.s2) {
            Button { state.selectedPlaylistID = pl.id } label: {
                PlaylistMosaic(tracks: pl.coverTracks, side: side, custom: pl.coverImageData)
                    .clipShape(RoundedRectangle(cornerRadius: CoverGrid.corner, style: .continuous))
                    .shadow(color: .black.opacity(0.3), radius: 10, y: 6)
            }
            .buttonStyle(.soft(hover: 1.0, press: Press.large, brighten: 0))
            .overlay(alignment: .bottomTrailing) {
                if !pl.isEmpty { playBubble(dark: true) { play(pl) }.padding(Space.s2) }
            }
            .nativeContextMenu { cardMenu(pl) }
            cardCaption(pl)
        }
        .frame(width: side, alignment: .leading)
    }

    /// A set's card: the cover you chose for it, like a playlist's, or by default its records'
    /// spines piled up from the bottom of the card (`SetSpineCard`).
    private func setCard(_ pl: Playlist, side: CGFloat, spine: CGFloat) -> some View {
        let fit = SetSpineCard.lines(side: side, spine: spine)
        return VStack(alignment: .leading, spacing: Space.s2) {
            Button { state.selectedPlaylistID = pl.id } label: {
                if let custom = pl.coverImageData {
                    PlaylistMosaic(tracks: [], side: side, custom: custom)
                        .clipShape(RoundedRectangle(cornerRadius: CoverGrid.corner, style: .continuous))
                        .shadow(color: .black.opacity(0.3), radius: 10, y: 6)
                } else {
                    SetSpineCard(name: pl.name,
                                 albums: pl.albumRefs.prefix(fit).map(spineAlbum),
                                 count: pl.albumRefs.count,
                                 liked: pl.id == AppState.likedAlbumsID,
                                 backdrop: state.setBackdrop(of: pl),
                                 side: side, spine: spine)
                }
            }
            .buttonStyle(.soft(hover: 1.0, press: Press.large, brighten: 0))
            .accessibilityLabel("\(pl.name), \(pl.itemCountLabel)")
            .overlay(alignment: .bottomTrailing) {
                if !pl.isEmpty { playBubble(dark: true) { play(pl) }.padding(Space.s2) }
            }
            .nativeContextMenu { cardMenu(pl) }
            cardCaption(pl)
        }
        .frame(width: side, alignment: .leading)
        // Ready the page's first covers while the card is on screen, before it's tapped.
        .task(id: pl.albumRefs.prefix(SetCover.aboveTheFold).map(\.id)) {
            await SetCover.prewarm(pl.albumRefs.prefix(SetCover.aboveTheFold))
        }
    }

    /// What the set cards' piles show (which records, how many, at what size).
    private func pilePrerenderID(_ sets: [Playlist], side: CGFloat) -> [String] {
        let fit = SetSpineCard.lines(side: side, spine: StackDeck.boardShare * side)
        return sets.filter { $0.coverImageData == nil }.map { pl in
            "\(side)|\(pl.albumRefs.count)|" + pl.albumRefs.prefix(fit).map(\.id.uuidString).joined(separator: ",")
        }
    }

    /// Renders the set cards' piles one at a time, a few frames apart (see `SetSpineCard.prerender`).
    private func prerenderPiles(_ sets: [Playlist], side: CGFloat) async {
        let spine = StackDeck.boardShare * side
        let fit = SetSpineCard.lines(side: side, spine: spine)
        try? await Task.sleep(for: .milliseconds(300))   // after the home has appeared
        let t0 = CACurrentMediaTime()
        for pl in sets where pl.coverImageData == nil {
            guard !Task.isCancelled else { return }
            await SetSpineCard.prerender(albums: pl.albumRefs.prefix(fit).map(spineAlbum), count: pl.albumRefs.count,
                                         side: side, spine: spine, scale: displayScale)
            try? await Task.sleep(for: .milliseconds(50))
        }
        if HubScrollBench.enabled {
            NSLog("[hubscroll] piles ready after %.0f ms", (CACurrentMediaTime() - t0) * 1000)
        }
    }

    /// A set's record as a library album for its spine: the live album, or (if a re-sync orphaned
    /// the reference) one rebuilt from what the set stored, so the spine still has its cover colour.
    private func spineAlbum(_ ref: SetAlbum) -> Album {
        if let live = state.album(id: ref.id) { return live }
        var a = Album(title: ref.title, artist: ref.artist, year: "", format: "", lossless: false, g0: ref.g0, g1: ref.g1)
        a.id = ref.id
        a.artworkURL = ref.artworkURL
        a.artworkData = ref.artworkData
        return a
    }

    private func cardCaption(_ pl: Playlist) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(pl.name).font(.uiSubheadline.weight(.semibold)).foregroundStyle(p.text).lineLimit(1)
            Text(pl.itemCountLabel).font(.uiSubheadline).foregroundStyle(p.muted).lineLimit(1)
        }
    }

    /// Round ▶ that plays a record without opening it.
    private func playBubble(dark: Bool, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: "play.fill").scaledFont(14, weight: .bold)
                .foregroundStyle(dark ? .white : .black)
                .frame(width: 38, height: 38)
                .background(Circle().fill(dark ? AnyShapeStyle(.ultraThinMaterial) : AnyShapeStyle(Color.white)))
                .overlay(Circle().strokeBorder(.white.opacity(dark ? 0.25 : 0), lineWidth: 1))
                .shadow(color: .black.opacity(0.3), radius: 6, y: 3)
        }
        .buttonStyle(.soft(hover: 1.0, press: Press.small, brighten: 0))
        .accessibilityLabel("Play")
    }

    private func emptyCard(_ title: String, detail: String, symbol: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: Space.s4) {
                Image(systemName: symbol).scaledFont(22, weight: .semibold).foregroundStyle(p.accent)
                    .frame(width: 52, height: 52)
                    .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(p.accent.opacity(0.14)))
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).scaledFont(16, weight: .semibold).foregroundStyle(p.text)
                    Text(detail).scaledFont(13).foregroundStyle(p.muted)
                        .fixedSize(horizontal: false, vertical: true).multilineTextAlignment(.leading)
                }
                Spacer(minLength: 0)
                Image(systemName: "plus").scaledFont(15, weight: .bold).foregroundStyle(p.muted2)
            }
            .padding(Space.s4)
            .background(RoundedRectangle(cornerRadius: 18, style: .continuous)
                .strokeBorder(p.edgeSoft, style: StrokeStyle(lineWidth: 1.5, dash: [6, 5])))
            .contentShape(Rectangle())
        }
        .buttonStyle(.soft(hover: 1.0, press: Press.large, brighten: 0))
    }

    private func play(_ pl: Playlist, shuffled: Bool = false) {
        player.shuffle = false
        if pl.kind == .set { state.playSet(pl, on: player, shuffled: shuffled) }
        else { state.playPlaylist(pl, on: player, shuffled: shuffled) }
    }

    private func cardMenu(_ pl: Playlist) -> [AppMenuItem] {
        var items: [AppMenuItem] = []
        if !pl.isEmpty {
            items.append(AppMenuItem(title: "Play", systemImage: "play.fill") { play(pl) })
            items.append(AppMenuItem(title: "Shuffle", systemImage: "shuffle") { play(pl, shuffled: true) })
            items.append(.divider())
        }
        if pl.id == AppState.likedAlbumsID { return items.dropLast() }   // virtual: nothing to rename/delete
        if !pl.isSmart {
            items.append(AppMenuItem(title: "Rename", systemImage: "pencil") {
                state.renamingPlaylistID = pl.id; state.selectedPlaylistID = pl.id
            })
        }
        items.append(AppMenuItem(title: pl.kind == .set ? "Delete set" : "Delete playlist", systemImage: "trash", role: .destructive) {
            state.deletePlaylist(pl.id)
        })
        return items
    }
    #endif

    // MARK: Left rail

    private var rail: some View {
        VStack(alignment: .leading, spacing: Space.s3) {
            HStack {
                Text("Playlists").scaledFont(18, weight: .bold).kerning(-0.3)
                Spacer()
                Menu {
                    Button {
                        let pl = state.createPlaylist()
                        state.selectedPlaylistID = pl.id
                        state.renamingPlaylistID = pl.id
                    } label: { Label("New playlist", systemImage: "music.note.list") }
                    Button {
                        let s = state.createSet()
                        state.selectedPlaylistID = s.id
                        state.renamingPlaylistID = s.id
                    } label: { Label("New set", systemImage: "square.grid.2x2") }
                } label: {
                    Image(systemName: "plus").scaledFont(13, weight: .semibold)
                        .foregroundStyle(p.text).frame(width: 30, height: 30)
                        .glass(in: Circle(), interactive: true)
                }
                .menuStyle(.button).buttonStyle(.soft).menuIndicator(.hidden)
                .fixedSize().help("New playlist or set")
            }
            .padding(.horizontal, Space.s2)

            if state.playlists.isEmpty {
                #if os(macOS)
                let gesture = "Right-click"
                #else
                let gesture = "Long-press"
                #endif
                Text("No playlists yet.\n\(gesture) any album →\n“Add to playlist”.")
                    .scaledFont(12).foregroundStyle(p.muted2)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, Space.s2).padding(.top, Space.s3)
                Spacer()
            } else {
                ScrollView {
                    VStack(spacing: 2) {
                        ForEach(state.playlists) { pl in
                            PlaylistRailRow(playlist: pl,
                                            selected: pl.id == (selected?.id))
                        }
                    }
                }
                .scrollIndicators(.hidden)
            }
        }
        .padding(Space.s4)
    }

    private var emptyDetail: some View {
        VStack(spacing: Space.s3) {
            Image(systemName: "music.note.list").scaledFont(34).foregroundStyle(p.muted2)
            Text("Create a playlist to get started")
                .scaledFont(14, weight: .medium).foregroundStyle(p.muted)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

// MARK: - Rail row

private struct PlaylistRailRow: View {
    let playlist: Playlist
    let selected: Bool
    @EnvironmentObject var state: AppState
    @Environment(\.palette) private var p
    @State private var hovering = false

    var body: some View {
        Button { state.selectedPlaylistID = playlist.id } label: {
            HStack(spacing: Space.s3) {
                PlaylistMosaic(tracks: playlist.coverTracks, side: 40, custom: playlist.coverImageData)
                VStack(alignment: .leading, spacing: 1) {
                    Text(playlist.name).scaledFont(13, weight: .semibold)
                        .foregroundStyle(p.text).lineLimit(1)
                    HStack(spacing: 4) {
                        Image(systemName: playlist.kind == .set ? "square.grid.2x2" : "music.note.list")
                            .scaledFont(9, weight: .semibold).foregroundStyle(p.muted2)
                        Text(playlist.itemCountLabel)
                            .scaledFont(11).foregroundStyle(p.muted2)
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(.vertical, 6).padding(.horizontal, Space.s2)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(p.glassFill).opacity(selected ? 1 : (hovering ? 0.5 : 0)))
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(selected ? p.edge : .clear, lineWidth: 1))
            .contentShape(Rectangle())
        }
        .buttonStyle(.soft(hover: 1.0, press: Press.large, brighten: 0))
        .onHover { hovering = $0 }
        .appContextMenu {
            [AppMenuItem(title: "Rename", systemImage: "pencil") { state.renamingPlaylistID = playlist.id; state.selectedPlaylistID = playlist.id },
             AppMenuItem(title: playlist.kind == .set ? "Delete set" : "Delete playlist", systemImage: "trash", role: .destructive, holdToConfirm: true) { state.deletePlaylist(playlist.id) }]
        }
    }
}

// MARK: - Detail pane

/// Wraps a picked image for the cover crop sheet so `.sheet(item:)` always has content.
private struct CoverCropRequest: Identifiable {
    let id = UUID()
    let image: PlatformImage
}

private struct PlaylistDetail: View {
    let playlist: Playlist
    @EnvironmentObject var state: AppState
    @EnvironmentObject var player: PlayerEngine
    @Environment(\.pageMargin) private var pageMargin
    @Environment(\.palette) private var p
    @State private var coverCrop: CoverCropRequest?
    @State private var pickingCover = false

    #if os(macOS)
    @FocusState private var nameFocused: Bool
    @State private var draftName = ""
    private var isRenaming: Bool { state.renamingPlaylistID == playlist.id }
    #endif

    /// The virtual Liked Songs list is read-only (edit via the heart on tracks).
    private var isLikedList: Bool { playlist.id == AppState.likedSongsID }
    /// Smart playlists are auto-generated, so they're read-only too.
    /// The virtual Liked Albums set (hearted albums) — edit via the heart on albums.
    private var isLikedAlbums: Bool { playlist.id == AppState.likedAlbumsID }
    private var isReadOnly: Bool { isLikedList || isLikedAlbums || playlist.isSmart }

    #if os(iOS)
    @State private var renameShown = false
    @State private var renameDraft = ""
    @State private var coverPhotoItem: PhotosPickerItem?
    @State private var addAlbumsShown = false
    /// A set's Edit Cover sheet (background + photo). QA hook: YOIN_SET_COVER=1 opens it.
    @State private var setCoverShown = false

    /// The record currently spinning, if it belongs to this set — drives the header takeover.
    private var nowSpinning: SetAlbum? {
        let id = state.nowPlayingAlbumID ?? player.current?.albumID
        return playlist.albumRefs.first { $0.id == id }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Space.s5) {
            if playlist.isEmpty {
                iosHeader
                VStack(spacing: Space.s2) {
                    Text(isLikedList ? "No liked songs yet"
                         : isLikedAlbums ? "No liked albums yet"
                         : playlist.isSmart ? "Nothing here yet"
                         : playlist.kind == .set ? "This set is empty" : "This playlist is empty")
                        .scaledFont(15, weight: .medium).foregroundStyle(p.muted)
                    Text(isLikedList ? "Tap the heart on any song to save it here."
                         : isLikedAlbums ? "Tap the heart on any album to save it here."
                         : playlist.isSmart ? "It fills in automatically as you listen."
                         : playlist.kind == .set ? "Long-press an album → “Add to set”." : "Long-press an album → “Add to playlist”.")
                        .scaledFont(13).foregroundStyle(p.muted2)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if playlist.kind == .set {
                // The header rides inside the grid's scroll view so the whole page scrolls
                // (like the album page), not just the covers under a pinned header.
                SetGrid(playlist: playlist, onAdd: isReadOnly ? nil : { addAlbumsShown = true },
                        header: AnyView(iosHeader.padding(.bottom, Space.s3)),
                        initialWidth: SetGrid.windowWidth - pageMargin * 2)
            } else {
                trackList { iosHeader.padding(.bottom, Space.s3) }
            }
        }
        .padding(.horizontal, pageMargin)
        .padding(.top, Space.s3)
        .cabinPage()
        .navigationTitle(playlist.name)
        .navigationBarTitleDisplayMode(.inline)
        .sheet(isPresented: $addAlbumsShown) {
            AddAlbumsToSetSheet(setID: playlist.id)
                .environmentObject(state).environment(\.palette, p)
        }
        .toolbar {
            if playlist.isSmart {
                // "Best of <month>" playlists can re-open that month's listening receipt.
                if case .bestOf(let y, let m?)? = playlist.smart {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button { state.receiptMonth = ReceiptMonth(year: y, month: m) } label: {
                            Image(systemName: "ticket")
                        }
                        .accessibilityLabel("Show the receipt for \(SmartRule.monthName(m)) \(y)")
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button { Task { await state.rebuildSmartPlaylist(playlist.id) } } label: {
                        if state.rebuildingSmart.contains(playlist.id) { ProgressView() }
                        else { Image(systemName: "arrow.clockwise") }
                    }
                    .disabled(state.rebuildingSmart.contains(playlist.id))
                }
            } else if !isLikedList && !isLikedAlbums {
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        Button { renameDraft = playlist.name; renameShown = true } label: {
                            Label("Rename", systemImage: "pencil")
                        }
                        Button { editCover() } label: { Label("Change cover…", systemImage: "photo") }
                        if playlist.coverImageData != nil {
                            Button { state.setPlaylistCover(playlist.id, data: nil) } label: {
                                Label("Remove custom cover", systemImage: "photo.badge.arrow.down")
                            }
                        }
                        if playlist.kind == .set {
                            Button { addAlbumsShown = true } label: { Label("Add albums…", systemImage: "plus") }
                            Menu {
                                Button { state.sortSet(playlist.id, by: .artist) } label: { Label("Artist", systemImage: "music.mic") }
                                Button { state.sortSet(playlist.id, by: .album) } label: { Label("Album title", systemImage: "textformat") }
                            } label: { Label("Sort by", systemImage: "arrow.up.arrow.down") }
                        }
                        Divider()
                        Button(role: .destructive) {
                            state.deletePlaylist(playlist.id); state.selectedPlaylistID = nil
                        } label: { Label(playlist.kind == .set ? "Delete set" : "Delete playlist", systemImage: "trash") }
                    } label: { Image(systemName: "ellipsis.circle") }
                }
            }
        }
        .alert(playlist.kind == .set ? "Rename Set" : "Rename Playlist", isPresented: $renameShown) {
            TextField("Playlist name", text: $renameDraft)
            Button("Save") {
                let n = renameDraft.trimmingCharacters(in: .whitespaces)
                if !n.isEmpty { state.renamePlaylist(playlist.id, to: n) }
            }
            Button("Cancel", role: .cancel) { }
        }
        .sheet(item: $coverCrop) { req in
            ProfileCropSheet(image: req.image, square: true, title: "Crop cover",
                             onCancel: { coverCrop = nil },
                             onCrop: { data in
                state.setPlaylistCover(playlist.id, data: data)
                coverCrop = nil
            })
            .environment(\.palette, p)
        }
        .sheet(isPresented: $setCoverShown) {
            SetCoverSheet(playlistID: playlist.id, onChoosePhoto: {
                // Let the sheet go down before the photo picker comes up.
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) { pickingCover = true }
            })
            .environmentObject(state)
            .environment(\.palette, p)
        }
        .task {
            guard ProcessInfo.processInfo.environment["YOIN_SET_COVER"] != nil, playlist.kind == .set,
                  !Self.setCoverHookFired else { return }
            Self.setCoverHookFired = true
            try? await Task.sleep(for: .milliseconds(700))
            setCoverShown = true
        }
        // Pick playlist covers from the Photos library (not the Files app).
        .photosPicker(isPresented: $pickingCover, selection: $coverPhotoItem, matching: .images, photoLibrary: .shared())
        .onChange(of: coverPhotoItem) { _, item in
            guard let item else { return }
            Task {
                if let data = try? await item.loadTransferable(type: Data.self),
                   let img = ArtworkCache.image(data: data, maxPixel: 600) {
                    coverCrop = CoverCropRequest(image: img)
                }
                coverPhotoItem = nil
            }
        }
    }

    /// Apple Music-style vertical header: centred cover, name, count, then Play / Shuffle.
    private var iosHeader: some View {
        VStack(spacing: Space.s4) {
            Group {
                if playlist.kind == .set {
                    // A set shows its own card, as in the grid: its photo, or the sky + spine pile
                    // + name. A spinning record just badges it (its title shows under the name).
                    setArtwork(side: 200)
                        .overlay(alignment: .bottomLeading) {
                            if nowSpinning != nil {
                                NowPlayingBars(color: .white).padding(8)
                                    .background(Circle().fill(.black.opacity(0.55))).padding(8)
                            }
                        }
                        .onTapGesture { editCover() }
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel("Set cover")
                        .accessibilityHint("Change the cover")
                        .accessibilityAddTraits(.isButton)
                } else if let cur = nowSpinning {
                    // While a record from this box is spinning, the header features it.
                    recordCover(cur, side: 200)
                        .overlay(alignment: .bottomLeading) {
                            NowPlayingBars(color: .white).padding(8)
                                .background(Circle().fill(.black.opacity(0.55))).padding(8)
                        }
                } else {
                    PlaylistMosaic(tracks: playlist.coverTracks, side: 200, custom: playlist.coverImageData)
                        .onTapGesture { editCover() }
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel("Playlist cover")
                        .accessibilityHint("Choose a photo for the cover")
                        .accessibilityAddTraits(.isButton)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: playlist.kind == .set ? CoverGrid.corner : Radius.card,
                                        style: .continuous))
            .shadow(color: .black.opacity(0.4), radius: 20, y: 10)
            .animation(.easeInOut(duration: 0.3), value: nowSpinning?.id)

            VStack(spacing: 4) {
                Text(playlist.name).scaledFont(24, weight: .bold).kerning(-0.4)
                    .foregroundStyle(p.text).multilineTextAlignment(.center).lineLimit(2)
                if let cur = nowSpinning {
                    Label("\(cur.title) · \(cur.artist)", systemImage: "music.note")
                        .scaledFont(13, weight: .semibold).foregroundStyle(p.accent)
                        .lineLimit(1)
                } else {
                    Text(playlist.itemCountLabel)
                        .scaledFont(14).foregroundStyle(p.muted)
                }
            }
            HStack(spacing: Space.s3) {
                Button { play() } label: {
                    Label("Play", systemImage: "play.fill")
                        .scaledFont(17, weight: .bold)
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.glassProminent).tint(p.text).foregroundStyle(p.accentInk)
                .disabled(playlist.isEmpty)
                Button { play(shuffled: true) } label: {
                    Image(systemName: "shuffle")
                        .scaledFont(17, weight: .bold)
                }
                .buttonStyle(.glass).buttonBorderShape(.circle).foregroundStyle(p.text)
                .disabled(playlist.isEmpty)
                .accessibilityLabel("Shuffle")
            }
            .controlSize(.extraLarge)
        }
        .frame(maxWidth: .infinity)
        .padding(.top, Space.s2)
    }

    /// A set's card artwork at `side`: the same view as its grid card.
    @ViewBuilder private func setArtwork(side: CGFloat) -> some View {
        if let custom = playlist.coverImageData {
            PlaylistMosaic(tracks: [], side: side, custom: custom)
        } else {
            let spine = StackDeck.boardShare * side
            SetSpineCard(name: playlist.name,
                         albums: playlist.albumRefs.prefix(SetSpineCard.lines(side: side, spine: spine)).map(spineAlbum),
                         count: playlist.albumRefs.count,
                         liked: playlist.id == AppState.likedAlbumsID,
                         backdrop: state.setBackdrop(of: playlist),
                         side: side, spine: spine)
        }
    }

    /// A set's record as a library album (the live one, or rebuilt from what the set stored).
    private func spineAlbum(_ ref: SetAlbum) -> Album {
        if let live = state.album(id: ref.id) { return live }
        var a = Album(title: ref.title, artist: ref.artist, year: "", format: "", lossless: false, g0: ref.g0, g1: ref.g1)
        a.id = ref.id
        a.artworkURL = ref.artworkURL
        a.artworkData = ref.artworkData
        return a
    }

    private func recordCover(_ ref: SetAlbum, side: CGFloat) -> some View {
        let gradient = LinearGradient(colors: [Color(white: ref.g0), Color(white: ref.g1)],
                                      startPoint: .topLeading, endPoint: .bottomTrailing)
        return RoundedRectangle(cornerRadius: Radius.card, style: .continuous)
            .fill(gradient)
            .frame(width: side, height: side)
            .overlay {
                if let data = ref.artworkData, let img = ArtworkCache.image(data: data, maxPixel: 600) {
                    Image(platformImage: img).resizable().scaledToFill()
                } else if let url = ref.artworkURL {
                    CachedRemoteImage(url: url) { Color.clear }
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: Radius.card, style: .continuous))
    }
    #else
    var body: some View {
        VStack(alignment: .leading, spacing: Space.s5) {
            header
            if playlist.isEmpty {
                VStack(spacing: Space.s2) {
                    Text(playlist.kind == .set ? "This set is empty" : "This playlist is empty")
                        .scaledFont(14, weight: .medium).foregroundStyle(p.muted)
                    Text(playlist.kind == .set ? "Right-click an album → “Add to set”." : "Right-click an album → “Add to playlist”.")
                        .scaledFont(12).foregroundStyle(p.muted2)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if playlist.kind == .set {
                SetGrid(playlist: playlist)
            } else {
                trackList
            }
        }
        .padding(Space.s6)
        .sheet(item: $coverCrop) { req in
            ProfileCropSheet(image: req.image, square: true, title: "Crop cover",
                             onCancel: { coverCrop = nil },
                             onCrop: { data in
                state.setPlaylistCover(playlist.id, data: data)
                coverCrop = nil
            })
            .environment(\.palette, p)
        }
        .fileImporter(isPresented: $pickingCover, allowedContentTypes: [.image]) { result in
            guard case let .success(url) = result else { return }
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            if let img = PlatformImage.load(contentsOf: url) {
                coverCrop = CoverCropRequest(image: img)
            }
        }
    }
    #endif

    private func pickCover() { pickingCover = true }

    #if os(iOS)
    nonisolated(unsafe) private static var setCoverHookFired = false
    /// A set's cover opens Edit Cover (background swatches + photo); a playlist's goes straight to
    /// the photo picker.
    private func editCover() {
        if playlist.kind == .set { setCoverShown = true } else { pickCover() }
    }
    #endif

    /// Play this record, dispatching to the set or playlist queue builder.
    /// Play this record, dispatching to the set or playlist queue builder. `shuffled` starts at a
    /// random point with the order mixed up (sets shuffle their albums, keeping each album intact).
    private func play(shuffled: Bool = false) {
        player.shuffle = false   // the queue itself is shuffled; skips then walk it in order
        if playlist.kind == .set { state.playSet(playlist, on: player, shuffled: shuffled) }
        else { state.playPlaylist(playlist, on: player, shuffled: shuffled) }
    }

    #if os(macOS)
    private var header: some View {
        HStack(alignment: .bottom, spacing: Space.s5) {
            PlaylistMosaic(tracks: playlist.coverTracks, side: 116, custom: playlist.coverImageData)
                .clipShape(RoundedRectangle(cornerRadius: Radius.sm, style: .continuous))
                .shadow(color: .black.opacity(0.4), radius: 16, y: 8)
                .overlay(alignment: .bottomTrailing) {
                    Button { pickCover() } label: {
                        Image(systemName: "camera.fill").scaledFont(11)
                            .foregroundStyle(p.accentInk)
                            .frame(width: 26, height: 26)
                            .background(Circle().fill(p.accent))
                            .overlay(Circle().strokeBorder(p.page, lineWidth: 2))
                    }
                    .buttonStyle(.soft).offset(x: 4, y: 4)
                    .help("Change cover")
                }
                .contextMenu {
                    Button("Change cover…") { pickCover() }
                    if playlist.coverImageData != nil {
                        Button("Remove custom cover") { state.setPlaylistCover(playlist.id, data: nil) }
                    }
                }
            VStack(alignment: .leading, spacing: Space.s2) {
                Text(playlist.kind == .set ? "SET" : "PLAYLIST")
                    .scaledFont(11, weight: .bold).kerning(1.5).foregroundStyle(p.muted2)
                if isRenaming {
                    TextField("Playlist name", text: $draftName)
                        .textFieldStyle(.plain)
                        .scaledFont(30, weight: .bold).kerning(-0.5)
                        .foregroundStyle(p.text)
                        .focused($nameFocused)
                        .onSubmit { commitName() }
                        .onAppear { draftName = playlist.name; nameFocused = true }
                        .onChange(of: nameFocused) { _, focused in if !focused { commitName() } }
                } else {
                    Text(playlist.name).scaledFont(30, weight: .bold).kerning(-0.5)
                        .foregroundStyle(p.text).lineLimit(2)
                        .onTapGesture(count: 2) { state.renamingPlaylistID = playlist.id }
                        .accessibilityAction(named: "Rename") { state.renamingPlaylistID = playlist.id }
                }
                Text(playlist.itemCountLabel)
                    .scaledFont(13).foregroundStyle(p.muted)

                HStack(spacing: Space.s3) {
                    Button { play() } label: {
                        HStack(spacing: 6) {
                            Image(systemName: "play.fill").scaledFont(12)
                            Text("Play").scaledFont(13, weight: .bold)
                        }
                        .foregroundStyle(p.accentInk)
                        .padding(.vertical, 9).padding(.horizontal, Space.s5)
                        .background(Capsule().fill(p.accent))
                    }
                    .buttonStyle(.soft).disabled(playlist.isEmpty)

                    Button {
                        play(shuffled: true)
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: "shuffle").scaledFont(12)
                            Text("Shuffle").scaledFont(13, weight: .bold)
                        }
                        .foregroundStyle(p.muted)
                        .padding(.vertical, 9).padding(.horizontal, Space.s4)
                        .background(Capsule().fill(p.glassFill))
                        .overlay(Capsule().strokeBorder(p.edgeSoft, lineWidth: 1))
                    }
                    .buttonStyle(.soft).disabled(playlist.isEmpty)
                }
                .padding(.top, Space.s2)
            }
            Spacer()
        }
    }
    #endif

    private func playlistTrackMenu(_ i: Int, _ track: PlaylistTrack) -> [AppMenuItem] {
        var items: [AppMenuItem] = [
            AppMenuItem(title: "Play from here", systemImage: "play.fill") {
                state.playPlaylist(playlist, on: player, startAt: i)
            }
        ]
        if let album = state.album(id: track.albumID) {
            items.append(AppMenuItem(title: "Go to album", systemImage: "square.stack") {
                state.openedAlbumID = album.id
            })
        }
        if isLikedList {
            items.append(.divider())
            items.append(AppMenuItem(title: "Unlike song", systemImage: "heart.slash", role: .destructive) {
                state.unlikeSongs(at: IndexSet(integer: i))
            })
        } else if !isReadOnly && !playlist.isSmart {
            items.append(.divider())
            items.append(AppMenuItem(title: "Remove from playlist", systemImage: "minus.circle", role: .destructive) {
                state.removeFromPlaylist(playlist.id, at: IndexSet(integer: i))
            })
        }
        return items
    }

    private var trackList: some View { trackList { EmptyView() } }

    /// The track list, with an optional header as its first row so it scrolls with the tracks.
    private func trackList<Header: View>(@ViewBuilder header: () -> Header) -> some View {
        List {
            header()
                .listRowInsets(EdgeInsets())
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
            ForEach(Array(playlist.tracks.enumerated()), id: \.element.id) { i, track in
                PlaylistTrackRow(index: i, track: track) {
                    state.playPlaylist(playlist, on: player, startAt: i)
                }
                .nativeContextMenu { playlistTrackMenu(i, track) }
                .listRowInsets(EdgeInsets(top: 2, leading: 0, bottom: 2, trailing: 0))
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
            }
            .onMove { from, to in
                guard !isReadOnly else { return }
                state.moveInPlaylist(playlist.id, from: from, to: to)
            }
            .onDelete { offsets in
                if isLikedList { state.unlikeSongs(at: offsets) }
                else if !playlist.isSmart { state.removeFromPlaylist(playlist.id, at: offsets) }
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .scrollIndicators(.hidden)
    }

    #if os(macOS)
    private func commitName() {
        if !draftName.trimmingCharacters(in: .whitespaces).isEmpty {
            state.renamePlaylist(playlist.id, to: draftName)
        }
        state.renamingPlaylistID = nil
    }
    #endif
}

private struct PlaylistTrackRow: View {
    let index: Int
    let track: PlaylistTrack
    let onPlay: () -> Void
    @Environment(\.palette) private var p
    @State private var hovering = false

    var body: some View {
        Button(action: onPlay) {
            HStack(spacing: Space.s3) {
                ZStack {
                    Text("\(index + 1)").scaledFont(12, design: .monospaced)
                        .foregroundStyle(p.muted2).opacity(hovering ? 0 : 1)
                    Image(systemName: "play.fill").scaledFont(11)
                        .foregroundStyle(p.text).opacity(hovering ? 1 : 0)
                }
                .frame(width: 22)
                PlaylistMosaic(tracks: [track], side: 34)
                VStack(alignment: .leading, spacing: 1) {
                    Text(track.title).scaledFont(13, weight: .medium)
                        .foregroundStyle(p.text).lineLimit(1)
                    Text("\(track.artist) · \(track.albumTitle)")
                        .scaledFont(11).foregroundStyle(p.muted).lineLimit(1)
                    if let reason = track.reason {
                        Label(reason, systemImage: "sparkles")
                            .scaledFont(10, weight: .medium).foregroundStyle(p.accent)
                            .labelStyle(.titleAndIcon).lineLimit(1)
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(.vertical, 5).padding(.horizontal, Space.s2)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(p.glassFill).opacity(hovering ? 1 : 0))
            .contentShape(Rectangle())
        }
        .buttonStyle(.soft(hover: 1.0, press: Press.large, brighten: 0))
        .onHover { hovering = $0 }
    }
}

// MARK: - Set (vinyl-box) grid

/// A set's detail body: a grid of whole-album covers you flip through, tap to open,
/// drag to reorder, and right-click / long-press to play-from-here or remove.
private struct SetGrid: View {
    let playlist: Playlist
    var onAdd: (() -> Void)? = nil
    /// Optional page header scrolled with the grid (iOS) so the whole page scrolls together.
    var header: AnyView? = nil
    @EnvironmentObject var state: AppState
    @EnvironmentObject var player: PlayerEngine
    @Environment(\.palette) private var p

    #if os(macOS)
    private let cols = [GridItem(.adaptive(minimum: 130, maximum: 190), spacing: Space.s4)]
    #else
    /// The shared cover columns (two across on a phone, the Mac's on iPad).
    @State private var gridWidth: CGFloat = 0
    private var cols: [GridItem] { CoverGrid.columns(for: gridWidth).columns }
    #endif

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                if let header { header }
                LazyVGrid(columns: cols, alignment: .leading, spacing: Space.s4) {
                    ForEach(playlist.albumRefs) { ref in
                        cover(ref).id(ref.id)
                    }
                    if let onAdd {
                        Button(action: onAdd) {
                            RoundedRectangle(cornerRadius: CoverGrid.corner, style: .continuous)
                                .strokeBorder(p.edgeSoft, style: StrokeStyle(lineWidth: 2, dash: [6, 5]))
                                .aspectRatio(1, contentMode: .fit)
                                .overlay {
                                    Image(systemName: "plus").scaledFont(26, weight: .semibold)
                                        .foregroundStyle(p.muted)
                                }
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Add albums to set")
                    }
                }
                .padding(.top, Space.s2)
                .padding(.bottom, Space.s6)
                #if os(iOS)
                // (Starts at the window's content width, so the first layout already has the
                // right columns; this only corrects it, e.g. in landscape or an iPad split.)
                .measureWidth { w in if abs(w - gridWidth) > 0.5 { gridWidth = w } }
                #endif
            }
            .scrollIndicators(.hidden)
            .onAppear { state.repairSet(playlist.id) }
            // Follow playback: scroll the now-playing record into view.
            .onChange(of: currentAlbumID) { _, id in
                guard let id, playlist.albumRefs.contains(where: { $0.id == id }) else { return }
                withAnimation(.easeInOut(duration: 0.35)) { proxy.scrollTo(id, anchor: .center) }
            }
        }
    }

    /// The album currently sounding, whether from single-album play (`nowPlayingAlbumID`) or set/
    /// playlist play (the current track's `albumID`).
    private var currentAlbumID: UUID? { state.nowPlayingAlbumID ?? player.current?.albumID }

    /// Resolve a set's stored record to the *live* library album. Matches by id, falling back to
    /// title+artist — a re-sync can hand albums fresh ids, orphaning the set's saved refs (their
    /// covers still show from denormalized data, but the id no longer maps to a library album).
    private func liveAlbum(_ ref: SetAlbum) -> Album? {
        state.album(id: ref.id)
            ?? state.albums.first {
                $0.title.localizedCaseInsensitiveCompare(ref.title) == .orderedSame
                    && $0.artist.localizedCaseInsensitiveCompare(ref.artist) == .orderedSame
            }
    }

    private func openAlbum(_ ref: SetAlbum) {
        if let a = liveAlbum(ref) { state.openedAlbumID = a.id }
    }

    /// Play just this album — the same reliable path as the album page's Play button. (Continuous
    /// "play the rest of the set from here" lives in the long-press menu.)
    private func playAlbum(_ ref: SetAlbum) {
        guard let album = liveAlbum(ref) else { return }
        player.shuffle = false
        state.play(album, on: player)
    }

    @ViewBuilder
    private func cover(_ ref: SetAlbum) -> some View {
        let base = SetCover(ref: ref, nowPlaying: currentAlbumID == ref.id)
        #if os(iOS)
        base
            .contentShape(Rectangle())
            .onTapGesture { openAlbum(ref) }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("\(ref.title), \(ref.artist)")
            .accessibilityAddTraits(.isButton)
            .nativeContextMenu { menu(ref) }
        #else
        base
            .contentShape(Rectangle())
            .onTapGesture { openAlbum(ref) }
            .draggable(ref.id.uuidString)
            .dropDestination(for: String.self) { items, _ in reorder(items, before: ref) }
            .appContextMenu { menu(ref) }
        #endif
    }

    /// `.move(to:)` inserts *before* the destination offset.
    private func reorder(_ items: [String], before ref: SetAlbum) -> Bool {
        guard let src = items.first,
              let from = playlist.albumRefs.firstIndex(where: { $0.id.uuidString == src }),
              let toIdx = playlist.albumRefs.firstIndex(where: { $0.id == ref.id }),
              from != toIdx else { return false }
        state.moveInSet(playlist.id, from: IndexSet(integer: from), to: from < toIdx ? toIdx + 1 : toIdx)
        return true
    }

    private func menu(_ ref: SetAlbum) -> [AppMenuItem] {
        [AppMenuItem(title: "Play album", systemImage: "play.fill") { playAlbum(ref) },
         AppMenuItem(title: "Play from here", systemImage: "play.square.stack") { player.shuffle = false; state.playSet(playlist, on: player, startAtAlbum: ref.id) },
         playlist.id == AppState.likedAlbumsID
            ? AppMenuItem(title: "Remove from Liked Albums", systemImage: "heart.slash", role: .destructive) { state.toggleFavourite(ref.id) }
            : AppMenuItem(title: "Remove from set", systemImage: "trash", role: .destructive) { state.removeFromSet(playlist.id, albumID: ref.id) }]
    }
}

#if os(iOS)
extension SetGrid {
    init(playlist: Playlist, onAdd: (() -> Void)?, header: AnyView?, initialWidth: CGFloat) {
        self.init(playlist: playlist, onAdd: onAdd, header: header)
        _gridWidth = State(initialValue: max(0, initialWidth))
    }

    /// The key window's width: the set page's width before it has been laid out.
    static var windowWidth: CGFloat {
        UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first?.keyWindow?.bounds.width ?? 0
    }
}
#endif

/// One album spine in a set: a square cover that fills its grid cell, with title/artist below.
/// The currently-playing record gets an accent ring + a live equalizer badge.
private struct SetCover: View {
    let ref: SetAlbum
    var nowPlaying: Bool = false
    @Environment(\.palette) private var p

    /// The size a set's stored cover bytes decode to (the cache key `prewarm` fills).
    static let decodePixel: CGFloat = 600
    /// How many records a set page shows before you scroll (header + about two rows), and so
    /// how many covers the Playlists home decodes ahead of a tap.
    static let aboveTheFold = 6

    /// Decodes the first covers a set page shows, off the main thread, so opening it doesn't
    /// decode them while the push starts. Same bytes, same size: the page looks exactly the same.
    static func prewarm(_ refs: ArraySlice<SetAlbum>) async {
        for ref in refs {
            guard !Task.isCancelled else { return }
            if let data = ref.artworkData { await ArtworkCache.prewarm(data: data, maxPixel: decodePixel) }
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            let gradient = LinearGradient(colors: [Color(white: ref.g0), Color(white: ref.g1)],
                                          startPoint: .topLeading, endPoint: .bottomTrailing)
            RoundedRectangle(cornerRadius: CoverGrid.corner, style: .continuous)
                .fill(gradient)
                .aspectRatio(1, contentMode: .fit)
                .overlay {
                    if let data = ref.artworkData, let img = ArtworkCache.image(data: data, maxPixel: Self.decodePixel) {
                        Image(platformImage: img).resizable().scaledToFill()
                    } else if let url = ref.artworkURL {
                        CachedRemoteImage(url: url) { Color.clear }
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: CoverGrid.corner, style: .continuous))
                .overlay {
                    if nowPlaying {
                        RoundedRectangle(cornerRadius: CoverGrid.corner, style: .continuous)
                            .strokeBorder(p.accent, lineWidth: 3)
                    }
                }
                .overlay(alignment: .bottomLeading) {
                    if nowPlaying {
                        NowPlayingBars(color: .white)
                            .padding(6)
                            .background(Circle().fill(.black.opacity(0.55)))
                            .padding(6)
                    }
                }
                .shadow(color: nowPlaying ? p.accent.opacity(0.45) : p.shadow(0.3),
                        radius: nowPlaying ? 12 : 14, y: nowPlaying ? 4 : 10)
            Text(ref.title).font(.uiSubheadline.weight(.semibold))
                .foregroundStyle(nowPlaying ? p.accent : p.text).lineLimit(1)
            Text(ref.artist).font(.uiSubheadline)
                .foregroundStyle(p.muted).lineLimit(1)
        }
        .animation(.easeInOut(duration: 0.25), value: nowPlaying)
    }
}

#if os(iOS)
/// Pick albums from the library to add to a Set — tap toggles membership (checkmark = in the set).
private struct AddAlbumsToSetSheet: View {
    let setID: UUID
    @EnvironmentObject var state: AppState
    @Environment(\.palette) private var p
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""

    private var inSet: Set<UUID> {
        Set(state.playlists.first { $0.id == setID }?.albumRefs.map(\.id) ?? [])
    }
    private var albums: [Album] {
        let all = state.albums
        guard !query.isEmpty else { return all }
        return all.filter { $0.title.localizedCaseInsensitiveContains(query)
            || $0.artist.localizedCaseInsensitiveContains(query) }
    }
    private let cols = [GridItem(.adaptive(minimum: 104, maximum: 150), spacing: Space.s4)]

    var body: some View {
        NavigationStack {
            ScrollView {
                LazyVGrid(columns: cols, alignment: .leading, spacing: Space.s4) {
                    ForEach(albums) { album in
                        let added = inSet.contains(album.id)
                        Button {
                            if added { state.removeFromSet(setID, albumID: album.id) }
                            else { state.addAlbum(album, toSet: setID) }
                            UIImpactFeedbackGenerator(style: .light).impactOccurred()
                        } label: {
                            VStack(alignment: .leading, spacing: 6) {
                                AlbumArt(album: album, corner: 8)
                                    .aspectRatio(1, contentMode: .fit)
                                    .overlay {
                                        if added {
                                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                                .strokeBorder(p.accent, lineWidth: 3)
                                        }
                                    }
                                    .overlay(alignment: .topTrailing) {
                                        Image(systemName: added ? "checkmark.circle.fill" : "plus.circle.fill")
                                            .scaledFont(22).symbolRenderingMode(.palette)
                                            .foregroundStyle(.white, added ? p.accent : Color.black.opacity(0.5))
                                            .padding(6)
                                    }
                                    .opacity(added ? 0.7 : 1)
                                Text(album.title).scaledFont(12, weight: .semibold)
                                    .foregroundStyle(p.text).lineLimit(1)
                                Text(album.artist).scaledFont(11)
                                    .foregroundStyle(p.muted).lineLimit(1)
                            }
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(Space.s4)
            }
            .scrollIndicators(.hidden)
            .cabinPage()
            .navigationTitle("Add to set")
            .navigationBarTitleDisplayMode(.inline)
            .searchable(text: $query, prompt: "Albums & artists")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) { Button("Done") { dismiss() } }
            }
        }
        .presentationDetents([.large])
        .presentationDragIndicator(.visible)
    }
}
#endif


// MARK: - Cover mosaic

/// A stacked 1–4 cover mosaic that stands in for a playlist's artwork.
struct PlaylistMosaic: View {
    let tracks: [PlaylistTrack]
    let side: CGFloat
    var custom: Data? = nil
    @Environment(\.palette) private var p

    var body: some View {
        let covers = Array(tracks.prefix(4))
        RoundedRectangle(cornerRadius: 6, style: .continuous)
            .fill(p.glassFill)
            .frame(width: side, height: side)
            .overlay {
                if let custom, let img = ArtworkCache.image(data: custom, maxPixel: 600) {
                    Image(platformImage: img).resizable().scaledToFill().frame(width: side, height: side)
                } else if covers.isEmpty {
                    Image(systemName: "music.note").scaledFont(side * 0.34).foregroundStyle(p.muted2)
                } else if covers.count < 4 {
                    cover(covers[0])
                } else {
                    let cols = [GridItem(.fixed(side / 2), spacing: 0), GridItem(.fixed(side / 2), spacing: 0)]
                    LazyVGrid(columns: cols, spacing: 0) {
                        ForEach(covers) { t in cover(t).frame(width: side / 2, height: side / 2) }
                    }
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
    }

    @ViewBuilder
    private func cover(_ t: PlaylistTrack) -> some View {
        let gradient = LinearGradient(colors: [Color(white: t.g0), Color(white: t.g1)],
                                      startPoint: .topLeading, endPoint: .bottomTrailing)
        Rectangle().fill(gradient)
            .overlay {
                if let data = t.artworkData, let img = ArtworkCache.image(data: data, maxPixel: 600) {
                    Image(platformImage: img).resizable().scaledToFill()
                } else if let url = t.artworkURL {
                    CachedRemoteImage(url: url) { Color.clear }
                }
            }
            .clipped()
    }
}

// MARK: - Add-to chooser (bottom sheet on iOS; standard sheet on macOS)

/// "Add to playlist" / "Add to set": a New row plus your existing records of that kind.
/// Tapping any option adds the album and dismisses.
struct AddToChooserSheet: View {
    let chooser: AppState.AddToChooser
    @EnvironmentObject var state: AppState
    @Environment(\.palette) private var p
    @Environment(\.dismiss) private var dismiss

    private var isSet: Bool { chooser.kind == .set }
    private var lists: [Playlist] { state.playlists.filter { $0.kind == chooser.kind } }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Button {
                        let created = isSet ? state.createSet() : state.createPlaylist()
                        add(to: created.id)
                    } label: {
                        HStack(spacing: Space.s4) {
                            Image(systemName: isSet ? "square.grid.2x2" : "music.note.list")
                                .scaledFont(20, weight: .semibold).foregroundStyle(p.accentInk)
                                .frame(width: 56, height: 56)
                                .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(p.accent))
                            Text(isSet ? "New set" : "New playlist")
                                .scaledFont(17, weight: .semibold).foregroundStyle(p.text)
                            Spacer(minLength: 0)
                        }
                        .padding(.vertical, 4).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain).listRowBackground(Color.clear)
                }

                if !lists.isEmpty {
                    Section(isSet ? "Your sets" : "Your playlists") {
                        ForEach(lists) { pl in
                            Button { add(to: pl.id) } label: {
                                HStack(spacing: Space.s4) {
                                    PlaylistMosaic(tracks: pl.coverTracks, side: 56, custom: pl.coverImageData)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(pl.name).scaledFont(17, weight: .semibold)
                                            .foregroundStyle(p.text).lineLimit(1)
                                        Text(pl.itemCountLabel).scaledFont(14).foregroundStyle(p.muted)
                                    }
                                    Spacer(minLength: 0)
                                }
                                .padding(.vertical, 4).contentShape(Rectangle())
                            }
                            .buttonStyle(.plain).listRowBackground(Color.clear)
                        }
                    }
                }
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .navigationTitle(isSet ? "Add to set" : "Add to playlist")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) { Button("Cancel") { dismiss() } }
            }
        }
        .presentationDetents([.medium, .large])
        .presentationBackground(p.page)
    }

    private func add(to id: UUID) {
        if isSet { state.addAlbum(chooser.album, toSet: id) }
        else { state.addAlbum(chooser.album, toPlaylist: id) }
        dismiss()
    }
}

#if os(iOS)
/// Up to four covers from a station's pool (one fills the tile, four make a 2×2), with a radio
/// badge that turns into ON AIR while the station plays.
struct StationArt: View {
    let covers: [Album]
    let side: CGFloat
    var live = false
    var starting = false
    var corner: CGFloat = 14
    @Environment(\.palette) private var p

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: corner, style: .continuous)
        Group {
            if covers.count >= 4 {
                VStack(spacing: 0) {
                    ForEach(0..<2, id: \.self) { r in
                        HStack(spacing: 0) {
                            ForEach(0..<2, id: \.self) { c in AlbumArt(album: covers[r * 2 + c], corner: 0) }
                        }
                    }
                }
            } else if let lead = covers.first {
                AlbumArt(album: lead, corner: 0)
            } else {
                shape.fill(p.glassFill)
            }
        }
        .frame(width: side, height: side)
        .clipShape(shape)
        .overlay(shape.strokeBorder(live ? p.accent : p.edgeSoft, lineWidth: live ? 2 : 1))
        .overlay(alignment: .topLeading) {
            if side >= 80 {
                HStack(spacing: 4) {
                    Image(systemName: "dot.radiowaves.left.and.right").scaledFont(10, weight: .bold)
                        .symbolEffect(.variableColor.iterative, isActive: live)
                    if live { Text("ON AIR").scaledFont(10, weight: .heavy).kerning(0.6) }
                }
                .foregroundStyle(.white)
                .padding(.horizontal, 7).padding(.vertical, 5)
                .background(Capsule().fill(live ? AnyShapeStyle(p.accent) : AnyShapeStyle(.ultraThinMaterial)))
                .padding(Space.s2)
            }
        }
        .overlay {
            if starting {
                ZStack {
                    shape.fill(.black.opacity(0.35))
                    ProgressView().tint(.white)
                }
                .transition(.opacity)
            }
        }
        // Going on air is the payoff after a wait: badge, ring and dimming settle together.
        .animation(Motion.settle, value: live)
        .animation(.easeOut(duration: 0.2), value: starting)
    }
}

/// All stations: what's on air (save it), library radio, the history stations, every place in
/// your collection, and the stations you've saved.
struct RadioView: View {
    @EnvironmentObject var state: AppState
    @EnvironmentObject var player: PlayerEngine
    @Environment(\.pageMargin) private var pageMargin
    @Environment(\.palette) private var p

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Space.s6) {
                // Now-playing station: save it.
                if state.radioActive, let label = state.currentRadioLabel {
                    HStack(spacing: Space.s3) {
                        Image(systemName: "dot.radiowaves.left.and.right").foregroundStyle(p.accent)
                            .symbolEffect(.variableColor.iterative)
                        Text("On air: \(label)").scaledFont(14, weight: .semibold).foregroundStyle(p.text).lineLimit(1)
                        Spacer(minLength: 0)
                        Button { state.saveCurrentRadio() } label: {
                            Label(state.isCurrentRadioSaved ? "Saved" : "Save", systemImage: state.isCurrentRadioSaved ? "checkmark" : "plus")
                                .scaledFont(13, weight: .semibold)
                        }.buttonStyle(.soft).disabled(state.isCurrentRadioSaved)
                    }
                    .padding(.horizontal, Space.s2)
                }

                // Library radio — one tap, endless mix from everything you own.
                Button { state.startLibraryRadio(on: player) } label: {
                    HStack(spacing: Space.s4) {
                        Image(systemName: "antenna.radiowaves.left.and.right")
                            .scaledFont(22, weight: .semibold).foregroundStyle(p.accentInk)
                            .frame(width: 52, height: 52)
                            .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(p.accent))
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Library radio").scaledFont(17, weight: .semibold).foregroundStyle(p.text)
                            Text("Endless mix from your whole library").scaledFont(13).foregroundStyle(p.muted)
                        }
                        Spacer(minLength: 0)
                        Image(systemName: "play.fill").scaledFont(15).foregroundStyle(p.muted2)
                    }
                    .padding(Space.s4)
                    .cardSurface()
                }.buttonStyle(.plain)

                if !state.savedRadios.isEmpty {
                    section("Your stations") {
                        ForEach(state.savedRadios) { r in
                            row(seed: r.seed, title: r.name, subtitle: r.seed.kindLabel, covers: state.stationCovers(for: r.seed))
                                .contextMenu {
                                    Button { state.playSavedRadio(r, on: player) } label: { Label("Play", systemImage: "play.fill") }
                                    Divider()
                                    Button(role: .destructive) { state.deleteSavedRadio(r.id) } label: { Label("Delete", systemImage: "trash") }
                                }
                        }
                    }
                }

                let history = state.radioSuggestions.filter { if case .place = $0.seed { return false } else { return true } }
                if !history.isEmpty {
                    section("From your listening") {
                        ForEach(history) { s in stationRow(s) }
                    }
                }

                if !state.placeStations.isEmpty {
                    section("Places") {
                        ForEach(state.placeStations) { s in stationRow(s) }
                    }
                }
            }
            .padding(.horizontal, pageMargin)
            .padding(.vertical, Space.s4)
        }
        .cabinPage()
        .navigationTitle("Radio")
        .navigationBarTitleDisplayMode(.inline)
        .tint(p.accent)
        .task { await state.refreshRadioSuggestions() }
    }

    private func section<Content: View>(_ title: String, @ViewBuilder _ content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: Space.s3) {
            SectionTitle(title)
            content()
        }
    }

    private func stationRow(_ s: RadioSuggestion) -> some View {
        row(seed: s.seed, title: s.title, subtitle: s.subtitle, covers: s.covers)
            .contextMenu {
                Button { state.startStation(s.seed, on: player) } label: { Label("Play", systemImage: "play.fill") }
                if !state.isStationSaved(s.seed) {
                    Button { state.saveStation(s.seed, name: s.savedName) } label: { Label("Save station", systemImage: "plus") }
                }
            }
    }

    private func row(seed: RadioSeed, title: String, subtitle: String, covers: [Album]) -> some View {
        let live = state.radioActive && state.currentRadioSeed == seed
        return Button { state.startStation(seed, on: player) } label: {
            HStack(spacing: Space.s3) {
                if covers.isEmpty {
                    Image(systemName: seed.icon).scaledFont(16)
                        .foregroundStyle(p.text).frame(width: 48, height: 48)
                        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(p.glassFill))
                } else {
                    StationArt(covers: covers, side: 48, live: live, corner: 10)
                }
                VStack(alignment: .leading, spacing: 1) {
                    Text(title).scaledFont(15, weight: .semibold).foregroundStyle(live ? p.accent : p.text).lineLimit(1)
                    Text(subtitle).scaledFont(12).foregroundStyle(p.muted).lineLimit(1)
                }
                Spacer(minLength: 0)
                if state.radioStarting == seed { ProgressView() }
                else if live {
                    Image(systemName: "dot.radiowaves.left.and.right").scaledFont(13).foregroundStyle(p.accent)
                        .symbolEffect(.variableColor.iterative)
                } else { Image(systemName: "play.fill").scaledFont(13).foregroundStyle(p.muted2) }
            }
            .padding(.vertical, 4).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}
#endif

#if os(iOS)
/// A Set's card in Playlists: its records as the Library crate's spines (`SleeveSpine`, in the
/// crate's proportion: as thick, against the card's width, as a crate spine is against its sleeve),
/// lying one above the other from the bottom of the card like a pile of records.
/// Every spine runs the card's full width, edge to edge. When they don't all fit, the top line says
/// how many more. Room left above the pile carries the set's name in big condensed type, on a soft
/// tint of the top record's spine colour; less than a line and a half of room is shared out between
/// the spines instead, so the card never ends in a blank strip. An empty set shows its name, how to
/// fill it, and one dashed spine where the first goes.
struct SetSpineCard: View {
    let name: String
    /// The records that can show (at most `lines` of them), first record at the bottom.
    let albums: [Album]
    /// All the records in the set.
    let count: Int
    var liked = false
    /// The sky behind the name (Edit Cover › Background).
    var backdrop: SetBackdrop = .standard
    let side: CGFloat
    let spine: CGFloat
    @Environment(\.palette) private var p
    /// The pile's spine colours, for the Auto backdrop.
    @State private var tones: [SetBackdrop.RGB] = []

    private static let gap: CGFloat = 0.5

    /// The spines' back corners, in the crate's proportion: its 3 pt radius on a spine 0.035 of a
    /// 312 pt sleeve is about a quarter of the spine's thickness.
    /// The shortest strip that still carries the set's name; less is shared out between the spines.
    private static let nameMinimum: CGFloat = 10
    /// Height of the "+N more" line.
    private static let moreHeight: CGFloat = 13

    /// How many spines fit in a card.
    static func lines(side: CGFloat, spine: CGFloat) -> Int {
        max(1, Int((side + gap) / (spine + gap)))
    }

    /// Where everything goes in a card of `count` records.
    struct Layout {
        let shown: Int, overflow: Bool, room: CGFloat, named: Bool, gap: CGFloat
    }

    static func layout(count: Int, side: CGFloat, spine: CGFloat) -> Layout {
        let fit = lines(side: side, spine: spine)
        let overflow = count > fit
        // The "+N more" line is set in type you can read, so it's taller than a spine.
        let more = max(spine, moreHeight)
        let shown = overflow ? max(0, Int((side - more) / (spine + gap))) : min(count, fit)
        let rows = max(1, shown + (overflow ? 1 : 0))
        let used = CGFloat(shown) * (spine + gap) + (overflow ? more + gap : 0)
                 + (count == 0 ? spine + gap : 0)
        let room = side - used
        let named = room >= nameMinimum
        // Too little room for the name: spread it between the spines so the pile reaches the top.
        return Layout(shown: shown, overflow: overflow, room: room, named: named,
                      gap: gap + (named ? 0 : max(0, room) / CGFloat(rows)))
    }

    @Environment(\.displayScale) private var displayScale

    var body: some View {
        let l = Self.layout(count: count, side: side, spine: spine)
        let pile = Array(albums.prefix(l.shown))
        let room = l.room
        ZStack(alignment: .bottom) {
            // The sky, down to the top of the pile (the horizon): the records are its ground.
            SetBackdropView(backdrop: backdrop, horizon: max(0, room) / side, tones: tones)
            if l.named {
                label(room: room)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            }
            // The pile, drawn once as a picture when it's been rendered ahead (SetPileRaster), so
            // scrolling a card in doesn't build ~30 spines; otherwise the live spines.
            if let still = SetPileRaster.image(Self.pileKey(pile, count: count, side: side, spine: spine, scale: displayScale)) {
                Image(uiImage: still)
                    .frame(width: side, height: side, alignment: .topLeading)
            } else {
                Self.pileView(pile, count: count, layout: l, side: side, spine: spine)
            }
        }
        .frame(width: side, height: side)
        .clipShape(RoundedRectangle(cornerRadius: CoverGrid.corner, style: .continuous))
        // The sky and the spines don't take touches, so the card's whole square is its hit area
        // (otherwise only the name's text opens the set).
        .contentShape(RoundedRectangle(cornerRadius: CoverGrid.corner, style: .continuous))
        .task(id: backdrop == .auto ? pile.map(\.id) : []) {
            guard backdrop == .auto else { return }
            var out: [SetBackdrop.RGB] = []
            for album in pile {
                let tone: SleeveTone.Tone?
                if let cached = SleeveTone.cached(album) { tone = cached } else { tone = await SleeveTone.top(of: album) }
                if let c = tone?.color { out.append(SetBackdrop.RGB(color: c)) }
            }
            tones = out
        }
    }

    @ViewBuilder private func label(room: CGFloat) -> some View {
        if room < side * 0.32 {
            // A big set's last strip of room: the name alone, on one line, centred in it.
            Text(name.uppercased())
                .font(.system(size: min(side * 0.16, room * 0.62), weight: .heavy).width(.condensed))
                .foregroundStyle(.white.opacity(0.94))
                .shadow(color: .black.opacity(0.22), radius: 6, y: 1)
                .lineLimit(1).minimumScaleFactor(0.6)
                .padding(.horizontal, side * 0.08)
                .frame(maxWidth: .infinity, alignment: .leading)
                .frame(height: room)
        } else {
            fullLabel(room: room)
        }
    }

    private func fullLabel(room: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: side * 0.02) {
            Text(name.uppercased())
                .font(.system(size: min(side * 0.16, room * 0.3), weight: .heavy).width(.condensed))
                .foregroundStyle(.white.opacity(0.94))
                .shadow(color: .black.opacity(0.22), radius: 6, y: 1)
                .lineLimit(2).minimumScaleFactor(0.6)
                .lineSpacing(-2)
            Text(count == 0 ? (liked ? "Heart an album to add it" : "+ Add albums")
                            : (count == 1 ? "1 album" : "\(count) albums"))
                .font(.system(size: side * 0.065))
                .foregroundStyle(.white.opacity(0.75))
                .lineLimit(1)
        }
        .padding(side * 0.08)
        .frame(maxHeight: room, alignment: .topLeading)
        .clipped()
    }

    /// The pile of spines (and the "+N more" line), bottom up.
    @ViewBuilder
    static func pileView(_ pile: [Album], count: Int, layout l: Layout, side: CGFloat, spine: CGFloat) -> some View {
        let corner = spine * 0.25
        let shape = UnevenRoundedRectangle(topLeadingRadius: corner, topTrailingRadius: corner, style: .continuous)
        VStack(spacing: l.gap) {
            if l.overflow { moreLine(count - pile.count, side: side, spine: spine, shape: shape) }
            ForEach(pile.reversed()) { album in
                SleeveSpine(album: album, corner: corner)
                    .frame(width: side, height: spine)
            }
            if count == 0 {
                shape
                    .strokeBorder(.white.opacity(0.45), style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
                    .frame(width: side, height: spine)
            }
        }
    }

    /// The top line when the set is bigger than the card: how many records aren't showing.
    private static func moreLine(_ n: Int, side: CGFloat, spine: CGFloat, shape: UnevenRoundedRectangle) -> some View {
        Text("+\(n) more")
            .font(.system(size: 11, weight: .bold).width(.condensed))
            .foregroundStyle(.white.opacity(0.75))
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 6)
            .frame(width: side, height: max(spine, moreHeight))
            .background(shape.fill(.white.opacity(0.1)))
    }

    /// What the pile's picture depends on. Each album's spine colour is fixed once sampled
    /// (`SleeveTone` caches it per album), so its id, plus whether it's been sampled yet (else
    /// the spine shows the fallback), stands for it.
    static func pileKey(_ pile: [Album], count: Int, side: CGFloat, spine: CGFloat, scale: CGFloat) -> String {
        var k = "\(side)|\(spine)|\(count)|\(scale)"
        for a in pile {
            k += "|\(a.id.uuidString)\u{1}\(a.title)\u{1}\(a.artist)\u{1}\(SleeveTone.cached(a) == nil ? "f" : "t")"
        }
        return k
    }

    /// Renders a card's pile into `SetPileRaster` ahead of time, once every spine's colour is
    /// final (sampled, or an album with no cover that keeps the fallback), so the picture is
    /// exactly what the live spines draw. The Playlists home calls it for its set cards.
    static func prerender(albums: [Album], count: Int, side: CGFloat, spine: CGFloat, scale: CGFloat) async {
        let l = layout(count: count, side: side, spine: spine)
        let pile = Array(albums.prefix(l.shown))
        // Sample every spine's colour first (what each live spine does on appear), so the picture
        // shows the colours the live spines would. One that can't be sampled (no cover, offline)
        // keeps the fallback, as a live spine does; the key notes it, so once it's sampled later
        // the card draws live again until it's re-rendered.
        for album in pile where SleeveTone.cached(album) == nil {
            _ = await SleeveTone.top(of: album)
        }
        let key = pileKey(pile, count: count, side: side, spine: spine, scale: scale)
        guard SetPileRaster.image(key) == nil, !Task.isCancelled else { return }
        SetPileRaster.render(pileView(pile, count: count, layout: l, side: side, spine: spine),
                             side: side, scale: scale, key: key)
    }
}

/// Set-card piles rendered once as pictures (see `SetSpineCard.prerender`). Observable: a card
/// that's already built (the home builds them up front) swaps to its picture when it's ready,
/// while it's still off screen, so its first draw on screen is one image, not ~30 spines.
@MainActor @Observable
final class SetPileRaster {
    private static let shared = SetPileRaster()
    private var images: [String: UIImage] = [:]

    static func image(_ key: String) -> UIImage? { shared.images[key] }

    private static func put(_ img: UIImage, _ key: String) {
        if shared.images.count >= 32 { shared.images.removeAll() }   // ~1 MB each; a few sets × sizes
        shared.images[key] = img
    }

    /// The pile at the bottom of a transparent card-sized picture, so it lands exactly where the
    /// live pile sits (the card's top-left corner is the picture's).
    static func render<V: View>(_ pile: V, side: CGFloat, scale: CGFloat, key: String) {
        // (displayScale too, so the layout rounds to the screen's pixels exactly as on screen.)
        let r = ImageRenderer(content: pile.frame(width: side, height: side, alignment: .bottom)
            .environment(\.displayScale, scale))
        r.scale = scale
        r.isOpaque = false
        if let img = r.uiImage { put(img, key) }
    }
}
#endif

#if os(iOS)
// MARK: - Set card backgrounds (Edit Cover › Background)

extension SetBackdrop.RGB {
    var swiftUI: Color { Color(.sRGB, red: r, green: g, blue: b, opacity: 1) }
    init(color: Color) {
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        UIColor(color).getRed(&r, green: &g, blue: &b, alpha: &a)
        self.init(Double(r), Double(g), Double(b))
    }
}

/// Draws a `SetBackdrop` (CabinCore): the sky from the top of the card down to `horizon` (a share of
/// the height, where the pile starts), the ground below it, its lights, and a light film grain.
/// Auto blends the set's own spine colours (`tones`).
struct SetBackdropView: View {
    let backdrop: SetBackdrop
    let horizon: CGFloat
    var tones: [SetBackdrop.RGB] = []

    var body: some View {
        GeometryReader { g in
            let w = g.size.width, h = g.size.height
            let hz = min(1, max(0.08, horizon))
            ZStack(alignment: .topLeading) {
                if backdrop == .auto {
                    autoSky(w: w, h: h)
                } else {
                    LinearGradient(stops: backdrop.sky.map { .init(color: $0.color.swiftUI, location: $0.at * hz) }
                                   + [.init(color: backdrop.ground.swiftUI, location: min(1, hz + 0.001))],
                                   startPoint: .top, endPoint: .bottom)
                }
                ForEach(Array(backdrop.glows.enumerated()), id: \.offset) { _, light in
                    EllipticalGradient(colors: [light.color.swiftUI.opacity(light.opacity), .clear])
                        .frame(width: w * light.width, height: h * light.height)
                        .position(x: w * light.x, y: h * (hz - light.dy))
                }
                FilmGrain().opacity(backdrop.grain).blendMode(.overlay)
            }
            .frame(width: w, height: h)
            .clipped()
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    /// Three soft lights in the set's most colourful spine tones, over a dark base.
    private func autoSky(w: CGFloat, h: CGFloat) -> some View {
        let c = SetBackdrop.autoPalette(tones).map(\.swiftUI)
        return ZStack {
            LinearGradient(colors: [SetBackdrop.RGB(26, 26, 32).swiftUI, backdrop.ground.swiftUI],
                           startPoint: .top, endPoint: .bottom)
            EllipticalGradient(colors: [c[0], .clear]).frame(width: w * 1.6, height: h * 1.3).position(x: w * 0.12, y: h * 0.08)
            EllipticalGradient(colors: [c[1], .clear]).frame(width: w * 1.4, height: h * 1.2).position(x: w * 0.95, y: h * 0.32)
            EllipticalGradient(colors: [c[2], .clear]).frame(width: w * 1.6, height: h * 1.0).position(x: w * 0.5, y: h * 0.88)
        }
    }
}

/// A light, static film grain (one tiled noise texture, made once).
struct FilmGrain: View {
    nonisolated(unsafe) private static let tile: CGImage? = {
        let n = 128
        var px = [UInt8](repeating: 0, count: n * n * 4)
        for i in 0..<(n * n) {
            let v = UInt8.random(in: 0...255)
            px[i * 4] = v; px[i * 4 + 1] = v; px[i * 4 + 2] = v; px[i * 4 + 3] = 255
        }
        return px.withUnsafeMutableBytes { buf in
            CGContext(data: buf.baseAddress, width: n, height: n, bitsPerComponent: 8, bytesPerRow: n * 4,
                      space: CGColorSpaceCreateDeviceRGB(),
                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)?.makeImage()
        }
    }()

    var body: some View {
        if let t = Self.tile {
            Image(decorative: t, scale: 2).resizable(resizingMode: .tile)
        }
    }
}

/// Edit Cover for a set: a live preview of the card, the Background swatches (Dusk by default),
/// then Choose Photo… / Remove Photo. A photo replaces the spines, as before. Picking a background
/// saves it for the set at once; Done closes.
struct SetCoverSheet: View {
    let playlistID: UUID
    /// Close the sheet and open the photo picker (the page's existing crop flow).
    let onChoosePhoto: () -> Void
    @EnvironmentObject var state: AppState
    @Environment(\.palette) private var p
    @Environment(\.dismiss) private var dismiss
    @State private var tones: [SetBackdrop.RGB] = []

    private var playlist: Playlist? {
        playlistID == AppState.likedAlbumsID ? state.likedAlbumsSet : state.playlists.first { $0.id == playlistID }
    }

    var body: some View {
        NavigationStack {
            Form {
                if let pl = playlist {
                    Section {
                        preview(pl)
                            .frame(maxWidth: .infinity)
                            .listRowBackground(Color.clear)
                    }
                    Section {
                        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: 4), spacing: 16) {
                            ForEach(SetBackdrop.allCases) { swatch($0, pl) }
                        }
                        .padding(.vertical, 8)
                    } header: {
                        Text("Background")
                    } footer: {
                        if pl.coverImageData != nil {
                            Text("Your photo shows instead. Remove it to use a background.")
                        } else {
                            Text("Auto mixes the colours of the set’s own records.")
                        }
                    }
                    if pl.id != AppState.likedAlbumsID {
                        Section {
                            Button { dismiss(); onChoosePhoto() } label: {
                                Label("Choose Photo…", systemImage: "photo")
                            }
                            if pl.coverImageData != nil {
                                Button(role: .destructive) {
                                    withAnimation { state.setPlaylistCover(pl.id, data: nil) }
                                } label: {
                                    Label("Remove Photo", systemImage: "trash")
                                }
                            }
                        } footer: {
                            Text("A photo replaces the spines.")
                        }
                    }
                }
            }
            .navigationTitle("Edit Cover")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done", systemImage: "checkmark", role: .confirm) { dismiss() }
                }
            }
        }
        .tint(p.accent)
        .task(id: playlist?.albumRefs.map(\.id) ?? []) {
            guard let pl = playlist else { return }
            var out: [SetBackdrop.RGB] = []
            for ref in pl.albumRefs.prefix(13) {
                let a = album(ref)
                let tone: SleeveTone.Tone?
                if let cached = SleeveTone.cached(a) { tone = cached } else { tone = await SleeveTone.top(of: a) }
                if let c = tone?.color { out.append(SetBackdrop.RGB(color: c)) }
            }
            tones = out
        }
    }

    private func preview(_ pl: Playlist) -> some View {
        let side: CGFloat = 210
        let spine = StackDeck.boardShare * side
        return Group {
            if let custom = pl.coverImageData {
                PlaylistMosaic(tracks: [], side: side, custom: custom)
            } else {
                SetSpineCard(name: pl.name,
                             albums: pl.albumRefs.prefix(SetSpineCard.lines(side: side, spine: spine)).map(album),
                             count: pl.albumRefs.count,
                             liked: pl.id == AppState.likedAlbumsID,
                             backdrop: state.setBackdrop(of: pl),
                             side: side, spine: spine)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: CoverGrid.corner, style: .continuous))
        .shadow(color: .black.opacity(0.35), radius: 16, y: 8)
        .padding(.vertical, Space.s2)
        .animation(.easeInOut(duration: 0.25), value: state.setBackdrop(of: pl))
    }

    private func swatch(_ b: SetBackdrop, _ pl: Playlist) -> some View {
        let on = state.setBackdrop(of: pl) == b
        return Button {
            Haptics.selection()
            state.setSetBackdrop(pl.id, b)
        } label: {
            VStack(spacing: 6) {
                SetBackdropView(backdrop: b, horizon: 0.78, tones: tones)
                    .frame(width: 54, height: 54)
                    .clipShape(Circle())
                    .overlay(Circle().strokeBorder(.white.opacity(0.14), lineWidth: 1))
                    .padding(4)
                    .overlay(Circle().strokeBorder(p.text, lineWidth: 2).opacity(on ? 1 : 0))
                Text(b.name)
                    .font(.caption.weight(on ? .semibold : .regular))
                    .foregroundStyle(on ? p.text : p.muted)
                    .lineLimit(1).minimumScaleFactor(0.8)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(b.name)
        .accessibilityAddTraits(on ? [.isSelected] : [])
    }

    /// A set's record as a library album (the live one, or rebuilt from what the set stored).
    private func album(_ ref: SetAlbum) -> Album {
        if let live = state.album(id: ref.id) { return live }
        var a = Album(title: ref.title, artist: ref.artist, year: "", format: "", lossless: false, g0: ref.g0, g1: ref.g1)
        a.id = ref.id
        a.artworkURL = ref.artworkURL
        a.artworkData = ref.artworkData
        return a
    }
}
#endif

#if os(iOS)
/// QA: frame pacing over one set open (CADisplayLink), logged as "[setbench] …": frames, hitches
/// (a frame later than 1.5 intervals), missed frames, the worst frame and each hitch's offset.
@MainActor
final class SetOpenBench: NSObject {
    static let shared = SetOpenBench()
    private var link: CADisplayLink?
    private var start: CFTimeInterval = 0, last: CFTimeInterval = 0, end: CFTimeInterval = 0
    private var frames = 0, hitches = 0, missed = 0
    private var worst: CFTimeInterval = 0
    private var label = ""
    private var marks: [String] = []

    func start(seconds: Double, label: String) {
        link?.invalidate()
        frames = 0; hitches = 0; missed = 0; worst = 0; marks = []
        self.label = label
        start = CACurrentMediaTime()
        // The tap itself counts: a page that holds the main thread delays the very first frame.
        last = start
        end = start + seconds
        let l = CADisplayLink(target: self, selector: #selector(tick(_:)))
        l.preferredFrameRateRange = CAFrameRateRange(minimum: 80, maximum: 120, preferred: 120)
        l.add(to: .main, forMode: .common)
        link = l
    }

    @objc private func tick(_ l: CADisplayLink) {
        let expected = l.targetTimestamp - l.timestamp
        let dt = l.timestamp - last
        frames += 1
        worst = max(worst, dt)
        if dt > expected * 1.5 {
            hitches += 1; missed += max(1, Int((dt / expected).rounded()) - 1)
            marks.append(String(format: "%.0f:%.0f", (last - start) * 1000, dt * 1000))
        }
        last = l.timestamp
        if l.timestamp >= end {
            l.invalidate(); link = nil
            let line = String(format: "[setbench] %@: %d frames, %d hitches, %d missed, worst %.1f ms, interval %.1f ms [%@]",
                              label, frames, hitches, missed, worst * 1000, expected * 1000, marks.joined(separator: " "))
            NSLog("%@", line)
        }
    }
}
#endif

#if os(iOS)
/// QA: drives the Playlists home's scroll view at a steady speed (down to the bottom, back to the
/// top, `passes` times) from a CADisplayLink and logs frames, hitches (a frame later than 1.5
/// intervals), missed frames, the worst frame and where each hitch happened (content offset).
@MainActor
final class HubScrollBench: NSObject {
    static let shared = HubScrollBench()
    static let enabled = ProcessInfo.processInfo.environment["CABIN_HUB_SCROLLBENCH"] != nil
    private weak var scroll: UIScrollView?
    private var link: CADisplayLink?
    private var last: CFTimeInterval = 0
    private var dir: CGFloat = 1
    private var passesLeft = 0
    private var frames = 0, hitches = 0, missed = 0
    private var worst: CFTimeInterval = 0
    private var marks: [String] = []
    private let speed: CGFloat = {
        CGFloat(ProcessInfo.processInfo.environment["CABIN_HUB_SCROLL_SPEED"].flatMap(Double.init) ?? 1400)
    }()

    func run(passes: Int) {
        guard let window = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first?.keyWindow,
              let sv = Self.biggestVerticalScroll(in: window) else {
            NSLog("[hubscroll] no scroll view"); return
        }
        scroll = sv
        passesLeft = passes * 2; dir = 1
        frames = 0; hitches = 0; missed = 0; worst = 0; marks = []; last = 0
        sv.setContentOffset(CGPoint(x: 0, y: -sv.adjustedContentInset.top), animated: false)
        let l = CADisplayLink(target: self, selector: #selector(tick(_:)))
        l.add(to: .main, forMode: .common)
        link = l
    }

    private static func biggestVerticalScroll(in view: UIView) -> UIScrollView? {
        var best: UIScrollView?
        func walk(_ v: UIView) {
            guard !v.isHidden, v.alpha > 0.01 else { return }
            if let s = v as? UIScrollView, s.contentSize.height > s.bounds.height * 1.2,
               s.bounds.width > 200, s.window != nil,
               s.convert(s.bounds, to: nil).intersects(UIScreen.main.bounds),
               s.contentSize.height > (best?.contentSize.height ?? 0) { best = s }
            v.subviews.forEach(walk)
        }
        walk(view)
        return best
    }

    @objc private func tick(_ l: CADisplayLink) {
        guard let sv = scroll else { l.invalidate(); return }
        let expected = l.targetTimestamp - l.timestamp
        if last > 0 {
            let dt = l.timestamp - last
            frames += 1
            worst = max(worst, dt)
            if dt > expected * 1.5 {
                hitches += 1; missed += max(1, Int((dt / expected).rounded()) - 1)
                marks.append(String(format: "%.0f@%.0f", dt * 1000, sv.contentOffset.y))
            }
        }
        let step = speed * CGFloat(last > 0 ? min(l.timestamp - last, 0.05) : expected)
        last = l.timestamp
        let top = -sv.adjustedContentInset.top
        let bottom = max(top, sv.contentSize.height + sv.adjustedContentInset.bottom - sv.bounds.height)
        var y = sv.contentOffset.y + dir * step
        if y >= bottom { y = bottom; dir = -1; passesLeft -= 1 }
        if y <= top && dir < 0 { y = top; dir = 1; passesLeft -= 1 }
        sv.contentOffset.y = y
        if passesLeft <= 0 {
            l.invalidate(); link = nil
            NSLog("%@", String(format: "[hubscroll] %d frames, %d hitches, %d missed, worst %.1f ms, interval %.1f ms, content %.0f pt [%@]",
                               frames, hitches, missed, worst * 1000, expected * 1000, sv.contentSize.height,
                               marks.joined(separator: " ")))
        }
    }
}
#endif
