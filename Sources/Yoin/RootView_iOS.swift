#if os(iOS)
import SwiftUI
import TipKit

/// Native iOS shell. A `TabView` — Library (the crate) · Playlists · Wishlist, plus the round Search
/// button beside them (your library as a cover grid, searchable) — each in its own `NavigationStack`, with album, artist and credit pages
/// pushed onto it. Your profile photo (top trailing) opens the Profile | Friends sheet, which is
/// also the way into Settings. Now Playing is a cover; the mini-player rides in the iOS 26
/// tab-bar bottom accessory.
struct RootView_iOS: View {
    @EnvironmentObject var state: AppState
    @EnvironmentObject var player: PlayerEngine
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.horizontalSizeClass) private var sizeClass

    /// Every page's side margin: 20 on a phone, the Mac's 24 at iPad (regular) width.
    private var pageMargin: CGFloat { Space.page(compact: sizeClass != .regular) }

    enum TabID: Hashable { case library, search, playlists, wishlist }
    @State private var tab: TabID = .library
    /// The Search tab's query (your own library only).
    @State private var query = ""
    @State private var wishlistQuery = ""
    /// QA hook (YOIN_WISH_OPEN=<title substring>|1): push a wishlist album page for screenshots.
    @State private var qaWishAlbum: Album?
    /// Whether each tab's search field is active. Opening a result deactivates it (the query
    /// stays): an active search keeps its bar's height reserved, which pushed pages that hide the
    /// navigation bar (album pages) showed as a big empty band at the top.
    @State private var searchActive = false
    /// QA hook target (YOIN_CREDIT): a credit profile pushed on the Search tab.
    @State private var creditHookRoute: CreditPersonRoute?
    @State private var wishlistSearchActive = false
    @Environment(\.openURL) private var openURL
    @State private var mapShown = false
    @State private var recapShown = false
    /// The Profile | Friends sheet behind the profile-photo toolbar button (and its open half).
    @State private var peopleShown = false
    @State private var peopleTab: PeopleTab = .profile
    /// "On your Mac now lives in your Profile", once, after the Library card is gone.
    private let macTip = OnYourMacMovedTip()
    /// The artist page pushed on a tab's stack (Now Playing, credit, wishlist and friend album pages
    /// ask for it through `state.openedArtist`).
    @State private var artistRoute: ArtistRoute?
    /// Shared namespace so the mini-player pill zooms into the Now Playing screen (Apple Music-style).
    @Namespace private var zoomNS
    /// The Search grid's album-page zoom (separate from the Library crate's).
    @Namespace private var searchNS

    var body: some View {
        let p = Palette(scheme: state.scheme, highContrast: contrast == .increased)
        // The presentation chain is split across small `coverLayer` helpers so the Swift
        // type-checker isn't asked to infer one enormous modifier chain (it times out past a
        // certain length — even a dozen chained covers/sheets can trip it).
        // Under the full-screen Now Playing the tabs can't be seen: their animated album skins hold
        // still (set on the tabs alone, so the covers presented below don't inherit it).
        coverLayerC(coverLayerB(coverLayerA(
            tabs(p).environment(\.skinPaused, player.expanded || state.firstListenAlbum != nil), p), p), p)
        // Text grows with the user's size up to here; the largest two sizes break most layouts.
        .dynamicTypeSize(...DynamicTypeSize.accessibility3)
        // QA hook: YOIN_TYPESIZE=xLarge | xxxLarge | accessibility1… forces a text size (screenshots).
        .modifier(QATypeSize())
        // "Received": albums from the Mac, once the whole batch is in.
        .modifier(ReceivedPresenter(p: p))
        // "Receiving from Mac…" while an offer from the Mac comes in.
        .modifier(MacPushBanner(p: p))
        .sheet(isPresented: $state.queueOpen) {
            QueueView().environment(\.palette, p)
        }
        .sheet(isPresented: $state.showLogin) {
            BandcampLoginSheet().environment(\.palette, p)
        }
        .sheet(isPresented: $state.showWhatsNew) {
            // A full-height sheet in the page colour, like the Mac's (WhatsNewView sets the background).
            WhatsNewView { state.showWhatsNew = false }
                .environment(\.palette, p)
        }
        .sheet(item: $state.addToChooser) { chooser in
            AddToChooserSheet(chooser: chooser).environment(\.palette, p)
        }
        // The buy wall presents from whatever screen is on top: the root only when nothing covers
        // it; Now Playing, the people sheet, the recap and the map host their own (a sheet can't
        // present from beneath a cover, so the 30s cap used to stop silently).
        .previewWallHost(state, active: !player.expanded && !mapShown && !recapShown
                                        && !peopleShown && !state.recapOpen)
        // Settings ▸ Downloads, from the downloads Live Activity.
        .sheet(isPresented: $state.downloadsOpen) {
            NavigationStack {
                DownloadsPage()
                    .toolbar {
                        ToolbarItem(placement: .confirmationAction) {
                            Button("Done") { state.downloadsOpen = false }
                        }
                    }
            }
            .environmentObject(state)
        }
        .onChange(of: state.downloadsOpen) { _, open in
            guard open, peopleShown || recapShown || mapShown else { return }
            state.downloadsOpen = false
            closeCoveringScreens()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) { state.downloadsOpen = true }
        }
        .sheet(isPresented: $state.cloudSyncOpen) {
            CloudSyncView().environmentObject(state).environment(\.palette, p)
        }
        // "Connect Bandcamp" / "What's New" can be requested from inside the people sheet, but
        // they present from the root, which can't present while a sheet is up — the flag stuck
        // and the button did nothing. Close the covering sheet first, then present.
        .onChange(of: state.showLogin) { _, open in
            guard open, peopleShown || recapShown || mapShown else { return }
            state.showLogin = false
            closeCoveringScreens()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) { state.showLogin = true }
        }
        .onChange(of: state.showWhatsNew) { _, open in
            guard open, peopleShown || recapShown || mapShown else { return }
            state.showWhatsNew = false
            closeCoveringScreens()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) { state.showWhatsNew = true }
        }
        .overlay(alignment: .top) { noticeBanner(p) }
        .overlay { ContextMenuLayer().environment(\.palette, p) }
        // "Remove Download?" / "Remove from Library?" for an album's context menu and its page's ••• menu.
        .modifier(RemoveDownloadConfirmation())
        // One hidden album page, built and dropped after launch, so the first cover morph
        // doesn't pay SwiftUI's first-time setup.
        .background { PageWarmup().environment(\.palette, p) }
        .environment(\.pageMargin, pageMargin)
        .task { if state.isConnected { await state.buildFriendOwnership() } }
        // Fill in missing credits (credit profiles) slowly — foreground, Wi-Fi, not Low Power.
        .task { CreditBackfill.start(state: state) }
        .onAppear {
            state.startNetworkMonitoring()
            // One-time cleanup: drop the retired Apple Music metadata import (no playable files).
            if !UserDefaults.standard.bool(forKey: "yoinCleanedAppleMusic") {
                UserDefaults.standard.set(true, forKey: "yoinCleanedAppleMusic")
                if state.albums.contains(where: { $0.format == "Apple Music" }) {
                    state.albums.removeAll { $0.format == "Apple Music" }
                    state.persist()
                }
            }
            // Test hook: YOIN_SCHEME=light|dark forces the appearance for screenshots.
            switch ProcessInfo.processInfo.environment["YOIN_SCHEME"] {
            case "light": state.scheme = .light
            case "dark": state.scheme = .dark
            default: break
            }
            // Test hook: YOIN_SCHEME_FLIP=<seconds> toggles Light/Dark once while running, to check
            // every surface follows a live switch (YOIN_PALETTE_STALE=1 reproduces the old bug).
            if ProcessInfo.processInfo.environment["YOIN_PALETTE_STALE"] != nil { Palette.followsLiveScheme = false }
            if let s = ProcessInfo.processInfo.environment["YOIN_SCHEME_FLIP"].flatMap(Double.init) {
                DispatchQueue.main.asyncAfter(deadline: .now() + s) { state.toggleScheme() }
                // …then YOIN_FLIP_THEN=library|close shows what was off screen during the switch.
                DispatchQueue.main.asyncAfter(deadline: .now() + s + 2) {
                    switch ProcessInfo.processInfo.environment["YOIN_FLIP_THEN"] {
                    case "library": tab = .library
                    case "close": peopleShown = false
                    default: break
                    }
                }
            }
            // Test hook: SIMCTL_CHILD_YOIN_TAB=search jumps to a tab for screenshots.
            switch ProcessInfo.processInfo.environment["YOIN_TAB"] {
            case "search": tab = .search
            case "playlists": tab = .playlists
            case "wishlist": tab = .wishlist
            case "profile", "settings", "settings-page", "settings-about": peopleTab = .profile; peopleShown = true
            case "friends": peopleTab = .friends; peopleShown = true
            default: break
            }
            // Test hook: YOIN_TAB_SWITCH=playlists|wishlist|library switches tab 3 s after launch, the
            // way a tap would (checks the tab-switch fade ends fully shown).
            if let t = ProcessInfo.processInfo.environment["YOIN_TAB_SWITCH"] {
                let target: TabID? = ["library": .library, "playlists": .playlists, "wishlist": .wishlist, "search": .search][t]
                if let target { DispatchQueue.main.asyncAfter(deadline: .now() + 3) { tab = target } }
            }
            // Test hook: YOIN_CREDIT=1 opens the most-credited person's profile; =search shows them
            // in Search's People section.
            if let mode = ProcessInfo.processInfo.environment["YOIN_CREDIT"] {
                tab = .search
                DispatchQueue.main.asyncAfter(deadline: .now() + 4) {
                    let index = CreditIndex.shared
                    let top = index.people.values
                        .filter { index.profile(for: $0.name) != nil }
                        .max { index.guestCredits($0).count < index.guestCredits($1).count }
                    guard let top else { return }
                    if mode == "search" { searchActive = true; query = String(top.name.prefix(5)) }
                    else { creditHookRoute = CreditPersonRoute(key: top.key) }
                }
            }
            // Test hook: YOIN_SEARCH=<text> types into Search, then (unless YOIN_SEARCH_STAY) opens
            // the first matching album.
            if let q = ProcessInfo.processInfo.environment["YOIN_SEARCH"] {
                tab = .search
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { searchActive = true; query = q }
                if ProcessInfo.processInfo.environment["YOIN_SEARCH_STAY"] == nil {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 2.2) {
                        state.openedAlbumID = state.albums.first { $0.title.localizedCaseInsensitiveContains(q) }?.id
                    }
                }
            }
            if ProcessInfo.processInfo.environment["YOIN_SEED"] != nil, state.albums.isEmpty {
                state.albums = Album.sample
            }
            // One-time seed of the Genius token from a launch env var (avoids typing it on device).
            if let tok = ProcessInfo.processInfo.environment["YOIN_GENIUS_TOKEN"], !tok.isEmpty {
                MetadataPrefs.geniusToken = tok
            }
            // YOIN_PLAY=real plays a real album (a downloaded one first: instant, no network), so the
            // audio path runs for real (EQ tap, spectrum); the other values seed a silent fake track.
            if ProcessInfo.processInfo.environment["YOIN_PLAY"] == "real",
               let a = state.albums.first(where: \.hasLocalFiles) ?? state.albums.first(where: \.isPlayable) {
                state.play(a, on: player)
                if ProcessInfo.processInfo.environment["YOIN_NP"] != nil {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { player.expanded = true }
                }
            } else if let hook = ProcessInfo.processInfo.environment["YOIN_PLAY"],
               let a = hook == "small"
                   ? state.albums.filter(\.canDownload).min(by: { (state.cachedTracks(for: $0)?.count ?? 99) < (state.cachedTracks(for: $1)?.count ?? 99) })
                   : state.albums.first {
                // CABIN_MINI_TITLE overrides the song title (to see the mini player's marquee).
                let title = ProcessInfo.processInfo.environment["CABIN_MINI_TITLE"] ?? a.title
                player.queue = [Track(title: title, artist: a.artist,
                                      streamURL: URL(string: "https://example.com/x.mp3")!,
                                      artworkURL: a.artworkURL, albumID: a.id, g0: a.g0, g1: a.g1)]
                player.index = 0
                player.isPlaying = true
                // Test hook: also expand the full Now Playing screen for screenshots.
                if ProcessInfo.processInfo.environment["YOIN_NP"] != nil {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { player.expanded = true }
                }
            }
            if let a = ProcessInfo.processInfo.environment["YOIN_ARTIST"] {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) {
                    state.openedArtistSourceURL = ProcessInfo.processInfo.environment["YOIN_ARTIST_URL"]
                    state.openedArtist = a.isEmpty ? state.albums.first?.artist : a
                }
            }
            if let q = ProcessInfo.processInfo.environment["YOIN_OPEN"] {
                // Delay so the library has loaded (onAppear can fire before albums populate).
                // YOIN_OPEN=1 opens the first album; any other value opens the first title match.
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
                    let match = q == "1" ? nil : state.albums.first { $0.title.localizedCaseInsensitiveContains(q) }
                    state.openedAlbumID = (match ?? state.albums.first)?.id
                }
            }
            // QA hook: CABIN_FRONT=<n> moves the crate (Ring or Stack) to album n first, so a flight
            // starts from a cover that wasn't the one shown at launch.
            if let n = ProcessInfo.processInfo.environment["CABIN_FRONT"].flatMap(Int.init) {
                DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
                    state.front = min(max(0, n), max(0, state.visibleAlbums.count - 1))
                }
            }
            if let d = ProcessInfo.processInfo.environment["CABIN_FLIGHT_OPEN"] {
                // Fly the crate's front cover into its page, as a tap would (CABIN_FLIGHT_OPEN=<s>
                // delay, default 4 s). Pair with CABIN_FLIGHT_FREEZE=0.5 for a mid-morph still.
                DispatchQueue.main.asyncAfter(deadline: .now() + (Double(d) ?? 4)) {
                    if let id = state.albumMorph.latestSource[.library] ?? state.visibleAlbums.first.map({ _ in state.current.id }) {
                        state.openAlbumFromCover(id)
                    }
                }
                // CABIN_FLIGHT_PLAY=<s>: then press the page's Play (the player changes under the page).
                if let b = ProcessInfo.processInfo.environment["CABIN_FLIGHT_PLAY"].flatMap(Double.init) {
                    DispatchQueue.main.asyncAfter(deadline: .now() + (Double(d) ?? 4) + b) {
                        if let id = state.albumMorph.page?.id, let a = state.album(id: id) { state.play(a, on: player) }
                    }
                }
                // CABIN_FLIGHT_SWIPE=<s>: then a scripted swipe right (the swipe-back code path,
                // fed a 0.3 s finger track instead of touches), released fast. CABIN_FLIGHT_SWIPE_MODE:
                // `short` = a fifth of the way, released still (springs back); `cancel` = cancelled
                // half-way by the system (springs back). MORPHSTATE lines show where it ended.
                if let b = ProcessInfo.processInfo.environment["CABIN_FLIGHT_SWIPE"].flatMap(Double.init) {
                    let mode = ProcessInfo.processInfo.environment["CABIN_FLIGHT_SWIPE_MODE"] ?? ""
                    let step: CGFloat = mode == "short" ? 2.2 : mode == "cancel" ? 10 : 7
                    DispatchQueue.main.asyncAfter(deadline: .now() + (Double(d) ?? 4) + b) {
                        state.albumMorph.dragBegan()
                        for i in 1...18 {
                            DispatchQueue.main.asyncAfter(deadline: .now() + Double(i) / 60) {
                                let size = CGSize(width: CGFloat(i) * step, height: CGFloat(i) * 2)
                                guard i == 18 else { state.albumMorph.dragChanged(size); return }
                                switch mode {
                                case "cancel": state.albumMorph.dragCancelled()
                                case "short": state.albumMorph.dragEnded(size, velocity: .zero)
                                default: state.albumMorph.dragEnded(size, velocity: CGSize(width: 900, height: 200))
                                }
                                for w in [0.1, 1.5] {
                                    DispatchQueue.main.asyncAfter(deadline: .now() + w) { print("MORPHSTATE +\(w)s \(state.albumMorph.debugState)") }
                                }
                            }
                        }
                    }
                }
                // CABIN_FLIGHT_REOPEN=<s>: and open it again that long after (a warm second open).
                if let r = ProcessInfo.processInfo.environment["CABIN_FLIGHT_REOPEN"].flatMap(Double.init) {
                    DispatchQueue.main.asyncAfter(deadline: .now() + (Double(d) ?? 4) + r) {
                        if let id = state.albumMorph.latestSource[.library] { state.openAlbumFromCover(id) }
                    }
                }
                // CABIN_FLIGHT_BACK=<s>: then fly back home, as the page's Back button does.
                if let b = ProcessInfo.processInfo.environment["CABIN_FLIGHT_BACK"].flatMap(Double.init) {
                    DispatchQueue.main.asyncAfter(deadline: .now() + (Double(d) ?? 4) + b) {
                        if state.albumMorph.page != nil { state.albumMorph.close() } else { state.openedAlbumID = nil }
                        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { print("MORPHSTATE back +1.5s \(state.albumMorph.debugState)") }
                    }
                }
            }
            if ProcessInfo.processInfo.environment["YOIN_UNBOX"] != nil {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
                    state.unboxAlbums = Array(state.albums.prefix(2))
                    state.showNewAlbumReveal = true
                }
            }
            if ProcessInfo.processInfo.environment["YOIN_FIRSTLISTEN"] != nil {
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                    state.firstListenAlbum = state.albums.first { $0.isPlayable } ?? state.albums.first
                }
            }
            // Test hooks: minimised First Listen mini-player (=1) and its end-of-record invite (=2).
            if let m = ProcessInfo.processInfo.environment["YOIN_FL_MINI"] {
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                    guard let a = state.albums.first(where: { $0.isPlayable }) ?? state.albums.first else { return }
                    state.firstListenSession = a
                    state.nowPlayingAlbumID = a.id
                    state.play(a, on: player)
                    if m == "2" { DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { state.firstListenDone = true } }
                }
            }
            if ProcessInfo.processInfo.environment["YOIN_MAP"] != nil {
                let delay = Double(ProcessInfo.processInfo.environment["YOIN_MAP"] ?? "0.5") ?? 0.5
                DispatchQueue.main.asyncAfter(deadline: .now() + delay) { mapShown = true }
            }
            if ProcessInfo.processInfo.environment["YOIN_RECAP"] != nil {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { recapShown = true }
            }
            // Test hook: seed last month's plays and show the monthly listening receipt.
            if ProcessInfo.processInfo.environment["YOIN_RECEIPT"] != nil {
                let cal = Calendar.current
                if let prev = cal.date(byAdding: .month, value: -1, to: Date()) {
                    let y = cal.component(.year, from: prev), m = cal.component(.month, from: prev)
                    // Only seed synthetic data when explicitly asked (never pollute a real
                    // device's library/history — YOIN_RECEIPT alone shows real prev-month data).
                    let seed = ProcessInfo.processInfo.environment["YOIN_RECEIPT_SEED"] != nil
                    if seed, state.albums.isEmpty { state.albums = Album.sample; state.persist() }
                    let already = HistoryStore.load().contains {
                        cal.component(.year, from: $0.date) == y && cal.component(.month, from: $0.date) == m
                    }
                    if seed, !already {
                        var comps = DateComponents(); comps.year = y; comps.month = m; comps.day = 12; comps.hour = 21
                        let when = cal.date(from: comps) ?? prev
                        for (i, a) in state.albums.prefix(6).enumerated() {
                            for _ in 0..<max(3, 24 - i * 4) {
                                HistoryStore.append(PlayEvent(albumID: a.id, albumTitle: a.title, artist: a.artist,
                                                              trackTitle: a.title, date: when, seconds: 200, duration: 220))
                            }
                        }
                    }
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                        state.receiptMonth = ReceiptMonth(year: y, month: m)
                    }
                }
            }
            if let np = ProcessInfo.processInfo.environment["YOIN_NP"] {
                // Defer so the accessory's zoom source is laid out first (mimics a real tap).
                // A number delays it further (e.g. YOIN_NP=3 to expand over the recap/map).
                DispatchQueue.main.asyncAfter(deadline: .now() + (Double(np) ?? 0.6)) { player.expanded = true }
            }
            // Test hook: CABIN_MINI_INLINE=1 scrolls the visible list down, which minimises the tab
            // bar so the mini player sits inline (screenshots of that state; no synthetic touches).
            if ProcessInfo.processInfo.environment["CABIN_MINI_INLINE"] != nil {
                DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) { scrollVisibleListDown() }
            }
            if ProcessInfo.processInfo.environment["YOIN_WHATSNEW"] != nil {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { state.showWhatsNew = true }
            }
            if ProcessInfo.processInfo.environment["YOIN_QUEUE"] != nil {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
                    if let a = state.albums.first(where: { $0.isPlayable }) { state.play(a, on: player) }
                }
                DispatchQueue.main.asyncAfter(deadline: .now() + 3.5) { state.queueOpen = true }
            }
        }
    }

    /// Force the light/dark toggle onto every window (so the native tab bar + accessory glass and
    /// any UIKit-backed surface follow it, which `preferredColorScheme` alone doesn't guarantee).
    /// When `animated`, cross-dissolve the whole window: snapshot the old appearance, flip the real
    /// one underneath, then fade the snapshot out — a clean full-app fade between light and dark.
    private func applyInterfaceStyle(_ scheme: ColorScheme, animated: Bool) {
        let style: UIUserInterfaceStyle = scheme == .light ? .light : .dark
        let windows = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }.flatMap(\.windows)

        // Set the style on every window AND on the presented-controller chain — a SwiftUI `.sheet`
        // is a presented VC that does NOT inherit the window's override, so it would otherwise stay
        // in the old appearance while it's open.
        let apply = {
            for w in windows {
                w.overrideUserInterfaceStyle = style
                var vc = w.rootViewController
                while let presented = vc?.presentedViewController {
                    presented.overrideUserInterfaceStyle = style
                    vc = presented
                }
            }
        }

        // Cross-dissolve the whole app: snapshot the old appearance, flip the real one underneath,
        // then fade the snapshot out.
        if animated, let key = windows.first(where: \.isKeyWindow) ?? windows.first,
           let snap = key.snapshotView(afterScreenUpdates: false) {
            key.addSubview(snap)
            apply()
            UIView.animate(withDuration: 0.4, delay: 0, options: [.curveEaseInOut]) {
                snap.alpha = 0
            } completion: { _ in snap.removeFromSuperview() }
        } else {
            apply()
        }
    }

    // The presentation chain, split into small chunks. Each returns `some View` so the
    // type-checker infers a few modifiers at a time instead of one giant chain (which times out).

    private func coverLayerA<V: View>(_ base: V, _ p: Palette) -> some View {
        base
        // While the map (or the recap) is up, Now Playing presents from that screen instead (a full-screen
        // cover can't stack on another from the root), so the map stays where you left it.
        .fullScreenCover(isPresented: Binding(get: { player.expanded && !mapShown && !state.recapOpen },
                                              set: { player.expanded = $0 })) {
            NowPlayingView().environment(\.palette, p)
                .navigationTransition(.zoom(sourceID: "nowplaying", in: zoomNS))
        }
        .fullScreenCover(isPresented: $mapShown) {
            CollectionMapView().environment(\.palette, p)
                // The cover hides the tab bar's mini-player, so pin one over the map.
                .safeAreaInset(edge: .bottom) { pinnedMiniBar }
                .fullScreenCover(isPresented: $player.expanded) {
                    NowPlayingView().environment(\.palette, p)
                }
                .previewWallHost(state, active: !player.expanded)
        }
        // Any screen can request the map (album origin row, top-country stat card): dismiss a
        // presented album first, then open the map so the two full-screen covers don't clash.
        .onChange(of: state.showCollectionMap) { _, open in
            guard open else { return }
            state.showCollectionMap = false
            state.openedAlbumID = nil
            // Requested from the people sheet (or the recap): close that first, or the cover can't
            // present and `mapShown` sticks — which also blocked the mini-player.
            peopleShown = false
            recapShown = false
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { mapShown = true }
        }
    }

    private func coverLayerB<V: View>(_ base: V, _ p: Palette) -> some View {
        base
        // The artist page can be requested from anywhere (Now Playing artist tap, external album
        // page, credit profile): close Now Playing, any pushed album and the covering sheets, then
        // push the artist onto the current tab's stack. The request is consumed (set back to nil)
        // so asking for the same artist again still fires.
        .onChange(of: state.openedArtist) { _, name in
            guard let name else { return }
            let source = state.openedArtistSourceURL
            state.openedArtist = nil
            state.openedArtistSourceURL = nil
            player.expanded = false
            state.openedAlbumID = nil
            artistRoute = nil
            closeCoveringScreens()   // Now Playing may be open over the map or the recap
            let target = tab
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
                artistRoute = ArtistRoute(name: name, sourceURL: source, tab: target)
            }
        }
        // Keep an endless radio station fed as the queue advances.
        .onChange(of: player.index) { _, _ in state.radioTopUpIfNeeded(on: player) }
        // A new queue can start at the same index (0 → 0): check on the track, too.
        .onChange(of: player.current?.id) { _, _ in state.radioTopUpIfNeeded(on: player) }
        .sheet(isPresented: $peopleShown) {
            // The sheet covers the tab bar's mini-player, so pin one inside it too: under the
            // sheet's NavigationStack, not over it. A safe-area inset outside the stack never
            // reached the pages inside, so the bar hid the Profile buttons, scroll ends and
            // pushed pages' bottom bars; stacked, nothing can sit behind it.
            VStack(spacing: 0) {
                PeopleSheet(tab: $peopleTab, openRecap: openRecapFromSheet)
                pinnedMiniBar
            }
                .environment(\.palette, p)
                .cabinPage()
                .preferredColorScheme(state.scheme)   // sheets don't inherit the app appearance — force it
        }
        // Opening an album from inside a sheet (a most-played row, a friend-album row) closes the
        // sheet so the album page pushed in the tab beneath is visible.
        .modifier(OnAlbumRoute(route: state.albumRoute) { id in
            guard id != nil else { return }
            closeCoveringScreens()   // people sheet, recap, map — the album is pushed beneath
        })
        // Expanding Now Playing from the sheet's mini-player: close the sheet so the full-screen
        // player can present cleanly (you can't stack a full-screen cover over a sheet).
        .onChange(of: player.expanded) { _, exp in
            if exp, peopleShown { peopleShown = false }
        }
    }

    private func coverLayerC<V: View>(_ base: V, _ p: Palette) -> some View {
        base
        .fullScreenCover(isPresented: $recapShown) {
            RecapView().environment(\.palette, p)
        }
        // The monthly receipt's "Full recap": once the receipt cover is gone, open the recap
        // (RecapView consumes `recapFocusMonth` and lands on that month).
        .onChange(of: state.recapFocusMonth) { _, focus in
            guard focus != nil, !recapShown else { return }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.7) { recapShown = true }
        }
        .fullScreenCover(isPresented: $state.showNewAlbumReveal) {
            UnboxRevealView(albums: state.unboxAlbums).environment(\.palette, p)
        }
        .fullScreenCover(item: $state.receiptMonth) { month in
            ReceiptView(month: month).environment(\.palette, p)
        }
        .fullScreenCover(item: $state.firstListenAlbum) { album in
            FirstListenView(album: album).environment(\.palette, p)
        }
    }

    /// Dismiss every screen that covers the tabs (sheets and full-screen covers), so something
    /// presented from the root — or pushed in a tab — is actually visible.
    private func closeCoveringScreens() {
        if peopleShown { peopleShown = false }
        if recapShown { recapShown = false }
        if mapShown { mapShown = false }
        state.recapOpen = false
    }

    /// The people sheet's "Full Recap": the recap is a full-screen cover on the root, so close the
    /// sheet first and present once it's gone.
    private func openRecapFromSheet() {
        peopleShown = false
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) { recapShown = true }
    }

    /// The profile-photo button every tab carries (top trailing): opens the Profile | Friends sheet.
    @ToolbarContentBuilder
    private var profileToolbarItem: some ToolbarContent {
        ToolbarItem(placement: .topBarTrailing) {
            ProfilePhotoButton { peopleShown = true }
        }
    }

    /// The Library's profile button also carries the one-time "On your Mac moved here" tip (one
    /// anchor only, so the tip can't show on two tabs).
    @ToolbarContentBuilder
    private var libraryProfileToolbarItem: some ToolbarContent {
        ToolbarItem(placement: .topBarTrailing) {
            ProfilePhotoButton {
                macTip.invalidate(reason: .actionPerformed)
                peopleShown = true
            }
            .popoverTip(macTip, arrowEdge: .top)
            .tint(pal.text)
        }
    }

    /// This tab's artist push: only the tab that asked for the artist shows it.
    private func artistBinding(_ t: TabID) -> Binding<ArtistRoute?> {
        Binding(get: { artistRoute?.tab == t ? artistRoute : nil },
                set: { if $0 == nil, artistRoute?.tab == t { artistRoute = nil } })
    }

    /// Mini-player pinned inside screens that cover the tab bar's own accessory (people sheet, map).
    private var pinnedMiniBar: some View { PinnedMiniPlayer().environment(\.palette, pal) }

    /// The Mac's three tabs (Library · Playlists · Wishlist) plus the system Search tab, with the
    /// native tab bar; the mini-player rides in the iOS 26 bottom accessory (its own Liquid-Glass
    /// pill above the tab bar, Apple Music-style).
    /// iOS 27 draws the round Search button beside the tab bar for the `.prominent` role (`.search`
    /// sits inline there); iOS 26 detaches `.search` itself.
    private static var searchTabRole: TabRole {
        if #available(iOS 27.0, *) { return .prominent }
        return .search
    }

    @ViewBuilder
    private func tabs(_ p: Palette) -> some View {
        TabView(selection: $tab) {
            Tab("Library", systemImage: "square.grid.2x2.fill", value: TabID.library) {
                ZStack {
                    NavigationStack {
                        // The crate (Ring or Stack); the grid of every cover is the Search tab.
                        LibraryView(coverNS: zoomNS).underAlbumOverlay(state.albumMorph, scope: .library)
                            .tabEntrance(.library, selected: tab)
                            .cabinPage()
                            .modifier(LibraryFilterTitle())
                            .navigationBarTitleDisplayMode(.inline)
                            // iPad/Files: drop audio files or folders onto the library to import them,
                            // routing through the same security-scoped sink as the file picker.
                            .dropDestination(for: URL.self) { urls, _ in
                                var imported = false
                                for url in urls { state.importSecurityScoped(url); imported = true }
                                return imported
                            }
                            .toolbar {
                                libraryProfileToolbarItem
                                connectToolbarItem
                            }
                            .albumDetailDestination(p, ns: zoomNS)
                            .artistDestination(artistBinding(.library))
                    }
                    // The front cover's album page: over the crate, which stays live under it.
                    AlbumOverlay(scope: .library)
                }
            }
            Tab("Playlists", systemImage: "music.note.list", value: TabID.playlists) {
                NavigationStack {
                    PlaylistsView()
                        .tabEntrance(.playlists, selected: tab)
                        .cabinPage()
                        .navigationTitle("Playlists")
                        .navigationBarTitleDisplayMode(.inline)   // centred, like Search + Wishlist
                        .toolbar { profileToolbarItem }
                        .artistDestination(artistBinding(.playlists))
                    // NOTE: albumDetailDestination is applied *inside* the playlist/set detail
                    // (PlaylistsView), not here — at the root it would compete with the
                    // selectedPlaylistID destination and pop back to the list.
                }
            }
            Tab("Wishlist", systemImage: "heart", value: TabID.wishlist) {
              ZStack {
                NavigationStack {
                    wishlistBrowser(wishlistQuery)
                        .navigationTitle("Wishlist")
                        .navigationBarTitleDisplayMode(.inline)
                        .onDisappear { wishlistSearchActive = false }   // a wishlist album was pushed
                        .searchable(text: $wishlistQuery, isPresented: $wishlistSearchActive,
                                    placement: .navigationBarDrawer(displayMode: .always),
                                    prompt: "Your wishlist")
                        .task { await state.syncWishlist() }
                        .toolbar {
                            ToolbarItem(placement: .topBarLeading) {
                                Button { mapShown = true } label: { Image(systemName: "map") }
                                    .accessibilityLabel("Collection map")
                            }
                            profileToolbarItem
                        }
                        .artistDestination(artistBinding(.wishlist))
                }
                // A wishlist cover's album page: over the grid, which stays live under it.
                AlbumOverlay(scope: .wishlist)
              }
            }
            // The iOS 26 search tab: on iPhone it's the round button beside the tab bar, and its
            // field sits at the bottom, Apple Music-style. It searches only your own collection
            // (artists, albums, songs on the phone, people in your credits): no catalog.
            Tab("Search", systemImage: "magnifyingglass", value: TabID.search, role: Self.searchTabRole) {
                ZStack {
                    NavigationStack {
                        // Your whole library as a cover grid; typing narrows it to your own artists,
                        // albums, songs and credited people.
                        SearchGrid(query: query, coverNS: searchNS).underAlbumOverlay(state.albumMorph, scope: .search)
                        .tabEntrance(.search, selected: tab)
                        .cabinPage()
                        .creditDestinations()
                        .navigationDestination(item: $creditHookRoute) { CreditProfileView(key: $0.key) }
                        .navigationTitle("Search")
                        .navigationBarTitleDisplayMode(.inline)
                        // The field is always there at the top, not hidden until you scroll.
                        .searchable(text: $query, isPresented: $searchActive,
                                    placement: .navigationBarDrawer(displayMode: .always),
                                    prompt: "Albums, artists, songs")
                        // Opening a result deactivates the field (the query stays): an active search
                        // keeps its bar's height reserved over the pushed page.
                        .modifier(OnAlbumRoute(route: state.albumRoute) { id in if id != nil { searchActive = false } })
                        .onDisappear { searchActive = false }   // any other push (artist, person)
                        .toolbar {
                            if !state.albums.isEmpty {
                                ToolbarItem(placement: .topBarLeading) { LibrarySortMenu(showsCrateStyle: false) }
                            }
                            profileToolbarItem
                        }
                        // Its own zoom namespace: the crate's front cover shares album ids with the
                        // grid, and duplicate zoom sources across tabs misfire.
                        .albumDetailDestination(p, ns: searchNS)
                        .artistDestination(artistBinding(.search))
                    }
                    // A grid cover's album page: over the grid (and its search field), live under it.
                    AlbumOverlay(scope: .search)
                }
            }
        }
        .tint(p.text)
        .environment(\.palette, p)
        // `preferredColorScheme` alone doesn't reliably re-tint the iOS 26 native tab bar + its
        // bottom-accessory glass, so drive the window's interface style directly — every UIKit
        // surface (tab bar, accessory, sheets) then follows the light/dark toggle.
        .onChange(of: state.scheme) { _, s in applyInterfaceStyle(s, animated: true) }
        .onAppear { applyInterfaceStyle(state.scheme, animated: false) }
        // Album detail is pushed inside the active tab (not presented), so the native tab
        // bar + mini-player accessory stay on screen. Clear it (and a pushed artist) when
        // switching tabs so a stale push doesn't ride along to another tab.
        .onChange(of: tab) { _, new in
            TabSwitch.arriving = new   // a tab built for the first time fades in on appear
            state.albumMorph.drop()
            if state.openedAlbumID != nil { state.openedAlbumID = nil }
            if artistRoute != nil { artistRoute = nil }
        }
        // Native iOS 26 mini-player: the bar rides in the system bottom accessory (so it's the
        // same size as the tab bar) and, with `.tabBarMinimizeBehavior(.onScrollDown)`, the tab
        // bar shrinks on scroll and the player inlines between the tab icons — Apple Music-style.
        .tabBarMinimizeBehavior(.onScrollDown)
        .playerAccessory(show: player.current != nil || player.loadingAlbumID != nil || state.firstListenSession != nil) {
            MiniNowPlayingBar(inTabBar: true).environment(\.palette, p)
                .matchedTransitionSource(id: "nowplaying", in: zoomNS)
        }
    }

    @ToolbarContentBuilder
    private var connectToolbarItem: some ToolbarContent {
        ToolbarItem(placement: .topBarTrailing) {
            if !state.isConnected {
                Button("Connect") { state.connect() }
            }
        }
    }

    /// Your Bandcamp wishlist — support the artists who made them. Tap to preview, buy on Bandcamp.
    @ViewBuilder
    private func wishlistBrowser(_ filter: String) -> some View {
        let q = filter.trimmingCharacters(in: .whitespaces).lowercased()
        let items = q.isEmpty ? state.wishlist : state.wishlist.filter {
            $0.title.lowercased().contains(q) || $0.artist.lowercased().contains(q)
        }
        ScrollView {
            if BandcampFriday.isToday() { bandcampFridayBanner }
            if state.wishlist.isEmpty {
                switch state.wishlistLoad {
                case .loading:
                    ProgressView().controlSize(.large).frame(maxWidth: .infinity).padding(.top, Space.s7)
                case .failed(let msg):
                    ContentUnavailableView("Couldn’t load wishlist", systemImage: "heart.slash", description: Text(msg))
                        .padding(.top, Space.s6)
                default:
                    ContentUnavailableView("Your wishlist is empty", systemImage: "heart",
                                           description: Text("Save albums on Bandcamp and they'll show up here."))
                        .padding(.top, Space.s6)
                }
            } else {
                CoverGridStack(items) { album in
                        // The cover morphs into the page, as from the Library and Search; a plain push
                        // when it can't (Reduce Motion, cover not measured).
                        Button {
                            if !state.albumMorph.open(album.id, from: .wishlist, state: state) { qaWishAlbum = album }
                        } label: {
                            GridCover(album: album, owners: state.owners(forBandcampURL: album.bandcampItemURL))
                        }
                        .buttonStyle(.plain)
                        .albumMorphSource(album.id, scope: .wishlist, morph: state.albumMorph, corner: CoverGrid.corner,
                                          shadowOpacity: AlbumMorph.opacity(0.3, pal), radius: 14, y: 10, square: true)
                        .contextMenu {
                            Button { state.play(album, on: player) } label: { Label("Play", systemImage: "play.fill") }
                            if let s = album.bandcampItemURL, let url = URL(string: s) {
                                Button { openURL(url) } label: { Label("Buy on Bandcamp", systemImage: "bag") }
                            }
                        }
                }
                .padding(.horizontal, pageMargin)
                .padding(.top, Space.s4)
                .padding(.bottom, Space.s6)
            }
        }
        .scrollIndicators(.hidden)
        .underAlbumOverlay(state.albumMorph, scope: .wishlist)
        .refreshable { await state.syncWishlist(force: true) }
        .tabEntrance(.wishlist, selected: tab)
        .cabinPage()
        .navigationDestination(isPresented: Binding(get: { qaWishAlbum != nil }, set: { if !$0 { qaWishAlbum = nil } })) {
            if let a = qaWishAlbum { ExternalAlbumDetailView(album: a, note: "In your wishlist").environment(\.palette, pal) }
        }
        .task(id: state.wishlist.count) {
            guard let q = ProcessInfo.processInfo.environment["YOIN_WISH_OPEN"], qaWishAlbum == nil,
                  !state.wishlist.isEmpty, !Self.qaWishOpened else { return }
            Self.qaWishOpened = true
            try? await Task.sleep(for: .seconds(1))
            let pick = state.wishlist.first { $0.title.lowercased().contains(q.lowercased()) } ?? state.wishlist.first
            // YOIN_WISH_MORPH=1: open it the way a tap does (the cover morph; pair with
            // CABIN_FLIGHT_FREEZE=0.5 for a mid-morph still).
            if ProcessInfo.processInfo.environment["YOIN_WISH_MORPH"] != nil, let pick,
               state.albumMorph.open(pick.id, from: .wishlist, state: state) { return }
            qaWishAlbum = pick
        }
    }
    nonisolated(unsafe) private static var qaWishOpened = false

    private var pal: Palette { Palette(scheme: state.scheme, highContrast: contrast == .increased) }

    /// Bandcamp Friday banner — shown atop the wishlist on the first Friday of the month.
    private var bandcampFridayBanner: some View {
        HStack(spacing: Space.s3) {
            Image(systemName: "party.popper.fill").scaledFont(20).foregroundStyle(pal.accent)
            VStack(alignment: .leading, spacing: 2) {
                Text("It's Bandcamp Friday").font(.uiTitle3.weight(.bold)).foregroundStyle(pal.text)
                Text("Bandcamp waives its cut today — ~100% goes to the artists.")
                    .font(.uiSubheadline).foregroundStyle(pal.muted).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .padding(Space.s4)
        .cardSurface(Radius.sm, emphasized: true)
        .padding(.horizontal, pageMargin).padding(.top, Space.s2)
    }

    /// The toast. Its spring lives on this container — not on the whole app, where it used to
    /// animate anything else that changed in the same update. Tap or swipe up to dismiss.
    private func noticeBanner(_ p: Palette) -> some View {
        VStack {
            if let notice = state.notice {
                Text(notice)
                    .scaledFont(13, weight: .semibold)
                    .foregroundStyle(p.text)
                    .padding(.horizontal, Space.s4).padding(.vertical, Space.s3)
                    .glassEffect(.regular.interactive(), in: .capsule)
                    .padding(.top, Space.s3)
                    .onTapGesture { state.notice = nil }
                    .gesture(DragGesture(minimumDistance: 8).onEnded { v in
                        if v.predictedEndTranslation.height < -20 { state.notice = nil }
                    })
                    // It lives at the top, so it arrives from and leaves to the top (a fade
                    // under Reduce Motion).
                    .transition(reduceMotion ? .opacity : .move(edge: .top).combined(with: .opacity))
            }
        }
        .animation(.spring(response: 0.35, dampingFraction: 0.85), value: state.notice)
        // VoiceOver users never saw toasts ("Added to queue", "Session expired…"): speak them.
        .onChange(of: state.notice) { _, n in
            if let n { AccessibilityNotification.Announcement(n).post() }
        }
    }
}

/// Open Now Playing. If `expanded` is somehow already true (a presentation that never happened),
/// flip it off first so the tap still opens the player instead of being a no-op.
/// Test hook helper: scroll the tallest on-screen scroll view down, as a user's swipe would.
@MainActor private func scrollVisibleListDown() {
    guard let window = (UIApplication.shared.connectedScenes.first as? UIWindowScene)?.keyWindow else { return }
    func all(_ v: UIView) -> [UIScrollView] {
        let own: [UIScrollView] = (v as? UIScrollView).map { [$0] } ?? []
        return own + v.subviews.flatMap(all)
    }
    func visible(_ v: UIView) -> Bool {
        var cur: UIView? = v
        while let c = cur { if c.isHidden || c.alpha < 0.01 { return false }; cur = c.superview }
        return true
    }
    func onScreen(_ v: UIView) -> CGFloat {
        let r = v.convert(v.bounds, to: window).intersection(window.bounds)
        return r.isNull ? 0 : r.width * r.height
    }
    let candidates = all(window).filter {
        $0.contentSize.height > $0.bounds.height + 200 && visible($0) && onScreen($0) > 0
    }
    guard let sv = candidates.max(by: { onScreen($0) < onScreen($1) }) else { return }
    let maxY = sv.contentSize.height - sv.bounds.height + sv.adjustedContentInset.bottom
    // Frame by frame, like a finger's scroll (a single jump doesn't minimise the tab bar).
    Task { @MainActor in
        for _ in 0..<40 {
            sv.contentOffset.y = min(maxY, sv.contentOffset.y + 12)
            try? await Task.sleep(for: .milliseconds(16))
        }
    }
}

@MainActor func expandNowPlaying(_ player: PlayerEngine) {
    guard player.expanded else { player.expanded = true; return }
    player.expanded = false
    DispatchQueue.main.async { player.expanded = true }
}

/// The mini-player as a floating glass bar, for full-screen covers and sheets that hide the tab
/// bar's own accessory (map, recap, friends). Empty when nothing is loaded.
struct PinnedMiniPlayer: View {
    @EnvironmentObject var player: PlayerEngine

    var body: some View {
        // QA: CABIN_FAKE_MINI=1 shows the bar with nothing playing (layout screenshots).
        if player.current != nil || ProcessInfo.processInfo.environment["CABIN_FAKE_MINI"] != nil {
            // Same shape as the native tab-bar accessory: a 48pt Liquid Glass capsule inset like
            // the tab bar.
            MiniNowPlayingBar()
                .frame(height: 48)
                // Whole capsule taps through to Now Playing (the play/next buttons still win).
                // Not `.interactive()` glass: that grabs the touch for its own press effect.
                .contentShape(Capsule())
                .onTapGesture { expandNowPlaying(player) }
                .glassEffect(.regular, in: .capsule)
                .padding(.horizontal, 20)
                .padding(.bottom, 4)
        }
    }
}

/// Compact now-playing bar for the native iOS 26 tab-bar bottom accessory (so it's sized like the
/// tab bar and inlines with it when the bar minimizes on scroll). Laid out like the system's own
/// (Apple Music): a small rounded cover, the song over its artist, then the controls. Inline
/// (between the minimised tab buttons) it keeps only Play/Pause; expanded it adds Next and the
/// song's progress line. Tap to expand to Now Playing.
private struct MiniNowPlayingBar: View {
    /// Shows the playhead — re-renders on position ticks (nothing else in the tree does).
    @EnvironmentObject private var clock: PlaybackClock
    /// The tab-bar accessory instance (vs. a pinned copy inside the map / recap / friends).
    var inTabBar = false
    @State private var localQueueShown = false
    @EnvironmentObject var player: PlayerEngine
    @EnvironmentObject var state: AppState
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.palette) private var p
    @Environment(\.openURL) private var openURL
    /// `.inline` when the tab bar has minimised on scroll and the bar sits between the tab icons.
    @Environment(\.tabViewBottomAccessoryPlacement) private var placement

    private var track: Track? { player.current }
    /// An album that was asked to play and is still fetching its tracks: the bar shows it (with a
    /// spinner on Play) instead of the song it's about to replace.
    private var loadingAlbum: Album? { player.loadingAlbumID.flatMap { state.album(id: $0) } }
    private var barTitle: String { loadingAlbum?.title ?? track?.title ?? "" }
    private var barArtist: String { loadingAlbum?.artist ?? track?.artist ?? "" }
    /// Room for the progress line: not while minimised into the tab bar, nor while an album loads.
    private var showsProgress: Bool { !isInline && loadingAlbum == nil && track != nil }
    /// Minimised into the tab bar, sitting between its buttons (narrow: cover, titles, Play/Pause).
    private var isInline: Bool { placement == .inline }
    /// The cover tile: 32 pt inline like Apple Music's, a touch larger in the full-width bar.
    private var artSize: CGFloat { isInline ? 32 : 36 }

    // Continuous rotation baked into `baseAngle` on pause so resuming doesn't jump; the live
    // offset is driven off `spinStart` by the timeline. Mirrors the Now Playing disc.
    @State private var baseAngle = 0.0
    @State private var spinStart: Date?
    private let degPerSecond = 12.0   // ~30s per revolution, matching the Now Playing disc

    var body: some View {
        Group {
            if let session = state.firstListenSession, state.firstListenDone {
                feedbackBar(session)
            } else if let session = state.firstListenSession {
                firstListenBar(session)
            } else {
                normalBar
            }
        }
        // The cover sits as far in from the glass edge as it does from the top and bottom; the
        // trailing button's own 44 pt target supplies the space on the right.
        .padding(.leading, 12)
        .padding(.trailing, isInline ? 6 : 8)
        // A fixed-height accessory: let the type grow, but not past what two lines can hold.
        .dynamicTypeSize(...DynamicTypeSize.xLarge)
        .contentShape(Rectangle())
        .onAppear { if player.isPlaying, spinStart == nil { spinStart = Date() } }
        .onChange(of: player.isPlaying) { _, playing in
            if playing {
                if spinStart == nil { spinStart = Date() }
            } else if let s = spinStart {
                baseAngle += Date().timeIntervalSince(s) * degPerSecond
                spinStart = nil
            }
        }
        .onChange(of: track?.id) { _, _ in
            // New track: start each song from upright.
            baseAngle = 0
            spinStart = player.isPlaying ? Date() : nil
        }
    }

    private func expand() {
        // The tab bar is only reachable when no cover/sheet is over the root, so the root must
        // host Now Playing — clear a recap flag a dismissed sheet may have left set.
        if inTabBar { state.recapOpen = false }
        expandNowPlaying(player)
    }

    /// Standard now-playing bar. Tap grows to Now Playing; long-press opens the queue.
    private var normalBar: some View {
        HStack(spacing: 0) {
            HStack(spacing: isInline ? 8 : 10) {
                coverTile(artSize)
                VStack(alignment: .leading, spacing: 0) {
                    MarqueeText(text: barTitle, font: .subheadline.weight(.semibold), color: p.text)
                    Text(barArtist).font(.footnote)
                        .lineLimit(1).foregroundStyle(p.muted)
                    if showsProgress {
                        MiniProgressLine().padding(.top, 4)
                    }
                }
            }
            // VoiceOver: "Song, Artist — button: opens Now Playing", with Up Next as an action
            // (the long-press that opens the queue has no other spoken route).
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isButton)
            .accessibilityHint("Opens Now Playing")
            .accessibilityAction { expand() }
            .accessibilityAction(named: "Show Up Next") {
                if inTabBar { state.queueOpen = true } else { localQueueShown = true }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .layoutPriority(1)   // the titles get the room; the buttons keep their fixed targets
            playPauseButton
            if !isInline {
                Button { player.next() } label: {
                    Image(systemName: "forward.fill")
                        .font(.title3.weight(.semibold))
                        .foregroundStyle(player.hasNext ? p.text : p.muted2)
                        .frame(width: 44, height: 44).contentShape(Rectangle())
                }
                .disabled(!player.hasNext)
                .accessibilityLabel("Next track")
            }
        }
        // The whole bar is the tap target — not just the disc/labels — including the gap
        // between the title and the buttons and the bar's full height.
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .contentShape(Rectangle())
        .onTapGesture { expand() }
        .onLongPressGesture(minimumDuration: 0.35) {
            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
            // A pinned bar (map, recap, friends) sits inside a cover the root can't present over —
            // show the queue from the bar itself there.
            if inTabBar { state.queueOpen = true } else { localQueueShown = true }
        }
        .sheet(isPresented: $localQueueShown) { QueueView() }
    }

    /// Play / Pause for the playing album; a spinner while an album's tracks resolve or the stream
    /// buffers, so a slow Bandcamp doesn't look like a dead button.
    private var playPauseButton: some View {
        Button { player.toggle() } label: {
            ZStack {
                if player.isLoading {
                    ProgressView().controlSize(.small).tint(p.text)
                } else {
                    Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                        .font(.title3.weight(.semibold)).foregroundStyle(p.text)
                        .contentTransition(.symbolEffect(.replace))
                }
            }
            .frame(width: 44, height: 44).contentShape(Rectangle())
        }
        .disabled(player.loadingAlbumID != nil)
        .accessibilityLabel(player.isLoading ? "Loading" : (player.isPlaying ? "Pause" : "Play"))
    }

    /// A minimised First Listen — same clean single row as the normal bar (so it fits the compact
    /// accessory), but the disc carries an accent album-progress ring, the second line is a
    /// sparkles "First listen · Track N of M" kicker, and there's no skip (commit-to-it rule).
    /// Tapping reopens the ceremony.
    private func firstListenBar(_ session: Album) -> some View {
        HStack(spacing: isInline ? 10 : 12) {
            firstListenDisc(isInline ? 32 : 38)
            VStack(alignment: .leading, spacing: 0) {
                MarqueeText(text: track?.title ?? session.title, font: .subheadline.weight(.semibold),
                            color: p.text)
                HStack(spacing: 4) {
                    Image(systemName: "sparkles").font(.caption2.weight(.bold))
                        .foregroundStyle(p.accent)
                    Text(isInline ? "Track \(player.index + 1) of \(max(1, player.queue.count))"
                                  : "First listen · Track \(player.index + 1) of \(max(1, player.queue.count))")
                        .font(.footnote).foregroundStyle(p.muted)
                }
                .lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .layoutPriority(1)
            playPauseButton
        }
        .onTapGesture { state.reopenFirstListen() }
    }

    /// The spinning disc framed by a static album-progress ring (accent, filling clockwise).
    private func firstListenDisc(_ size: CGFloat) -> some View {
        ZStack {
            spinningDisc(size - 6)
            Circle().stroke(p.text.opacity(0.18), lineWidth: 2.5)
            Circle().trim(from: 0, to: albumProgress)
                .stroke(p.accent, style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
                .rotationEffect(.degrees(-90))
                .animation(.linear(duration: 0.3), value: albumProgress)
        }
        .frame(width: size, height: size)
    }

    /// After the record finishes: invite the listener to thank the artist on Bandcamp. Tap opens
    /// the album's Bandcamp page; the ✕ ends the session.
    private func feedbackBar(_ session: Album) -> some View {
        HStack(spacing: isInline ? 10 : 12) {
            ZStack {
                RoundedRectangle(cornerRadius: artSize * 0.19, style: .continuous).fill(.pink.opacity(0.18))
                Image(systemName: "heart.fill").font(.subheadline).foregroundStyle(.pink)
            }
            .frame(width: artSize, height: artSize)
            VStack(alignment: .leading, spacing: 0) {
                Text("That's the record").font(.subheadline.weight(.semibold))
                    .lineLimit(1).foregroundStyle(p.text)
                Text("Thank \(session.artist) on Bandcamp")
                    .font(.footnote).lineLimit(1).foregroundStyle(p.muted)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .layoutPriority(1)
            Button { state.endFirstListen() } label: {
                Image(systemName: "xmark").font(.body.weight(.semibold)).foregroundStyle(p.muted)
                    .frame(width: 44, height: 44).contentShape(Rectangle())
            }
            .accessibilityLabel("End First Listen")
        }
        .onTapGesture {
            if let url = session.bandcampItemURL.flatMap(URL.init) { openURL(url) }
        }
    }

    private var albumProgress: Double {
        let n = player.queue.count
        guard n > 0 else { return 0 }
        return (Double(player.index) + player.progress) / Double(n)
    }

    /// The cover as a small rounded square (continuous corners), like the system's mini players.
    private func coverTile(_ size: CGFloat) -> some View {
        let shape = RoundedRectangle(cornerRadius: size * 0.19, style: .continuous)
        return artwork
            .frame(width: size, height: size)
            .clipShape(shape)
            .overlay(shape.strokeBorder(.white.opacity(0.1), lineWidth: 0.5))
            .accessibilityHidden(true)
    }

    /// Circular album disc that turns slowly while playing (paused when stopped/scrubbing away).
    private func spinningDisc(_ size: CGFloat) -> some View {
        // A small, slow disc: 30fps is indistinguishable; Reduce Motion holds it still.
        TimelineView(.animation(minimumInterval: 1.0 / 30.0, paused: !player.isPlaying || reduceMotion)) { tl in
            let live = reduceMotion ? 0 : (spinStart.map { tl.date.timeIntervalSince($0) * degPerSecond } ?? 0)
            artwork
                .frame(width: size, height: size)
                .clipShape(Circle())
                .overlay(Circle().strokeBorder(.white.opacity(0.08), lineWidth: 1))
                .overlay(Circle().fill(p.page).frame(width: size * 0.14)) // spindle
                .rotationEffect(.degrees(baseAngle + live))
        }
    }

    @ViewBuilder
    private var artwork: some View {
        // Cached, downsampled decode — this is drawn inside the disc's per-frame timeline.
        if let a = loadingAlbum {
            AlbumArt(album: a, corner: 0, eager: true)
        } else if let t = track, let data = t.artworkData,
           let img = ArtworkCache.image(for: t.albumID ?? t.id, data: data, maxPixel: 240) {
            Image(platformImage: img).resizable().scaledToFill()
        } else if let url = track?.artworkURL {
            CachedRemoteImage(url: url, eager: true) { coverFallback }
        } else {
            coverFallback
        }
    }

    private var coverFallback: some View {
        LinearGradient(colors: [Color(white: track?.g0 ?? 0.28), Color(white: track?.g1 ?? 0.08)],
                       startPoint: .topLeading, endPoint: .bottomTrailing)
    }
}

/// One line of text that, when it doesn't fit, scrolls sideways like the system's mini player:
/// it waits, glides left at a reading pace until the start comes round again, then waits again.
/// The edges fade instead of cutting. Reduce Motion: it holds still with the trailing fade.
private struct MarqueeText: View {
    let text: String
    let font: Font
    let color: Color
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var textWidth: CGFloat = 0
    @State private var boxWidth: CGFloat = 0
    @State private var offset: CGFloat = 0

    private let gap: CGFloat = 32       // space before the text comes round again
    private let fade: CGFloat = 12      // width of the edge fades
    private let speed: CGFloat = 30     // points per second
    private var overflows: Bool { textWidth > boxWidth + 0.5 && boxWidth > 0 }

    var body: some View {
        // The hidden copy gives the line its height and takes whatever width it's offered.
        Text(text).font(font).lineLimit(1).hidden()
            .frame(maxWidth: .infinity, alignment: .leading)
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { boxWidth = $0 }
            .overlay(alignment: .leading) {
                HStack(spacing: gap) {
                    label
                        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { textWidth = $0 }
                    if overflows && !reduceMotion { label }
                }
                .offset(x: offset)
            }
            .clipped()
            .mask { edgeMask }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(text)
            .task(id: "\(text)|\(overflows)|\(reduceMotion)") { await run() }
    }

    private var label: some View {
        Text(text).font(font).foregroundStyle(color).lineLimit(1).fixedSize()
    }

    /// Fade only the edges text actually runs past: the trailing one while it overflows, the
    /// leading one while it's moving.
    private var edgeMask: some View {
        let lead = (overflows && offset < 0) ? fade : 0
        let trail = overflows ? fade : 0
        return HStack(spacing: 0) {
            LinearGradient(colors: [.clear, .black], startPoint: .leading, endPoint: .trailing)
                .frame(width: lead)
            Rectangle()
            LinearGradient(colors: [.black, .clear], startPoint: .leading, endPoint: .trailing)
                .frame(width: trail)
        }
    }

    private func run() async {
        offset = 0
        guard overflows, !reduceMotion else { return }
        let distance = textWidth + gap
        let duration = Double(distance / speed)
        while !Task.isCancelled {
            try? await Task.sleep(for: .seconds(2.5))
            guard !Task.isCancelled else { return }
            withAnimation(.linear(duration: duration)) { offset = -distance }
            try? await Task.sleep(for: .seconds(duration))
            guard !Task.isCancelled else { return }
            offset = 0   // the second copy is now exactly where the first started: a seamless reset
        }
    }
}

/// The current song's progress: one thin line under the artist, filling as it plays.
private struct MiniProgressLine: View {
    @EnvironmentObject private var clock: PlaybackClock
    @Environment(\.palette) private var p

    var body: some View {
        let f = clock.duration > 0 ? min(1, max(0, clock.time / clock.duration)) : 0
        GeometryReader { g in
            Capsule().fill(p.text.opacity(0.18))
                .overlay(alignment: .leading) {
                    Capsule().fill(p.text.opacity(0.85)).frame(width: g.size.width * f)
                }
        }
        .frame(height: 3)
        .accessibilityHidden(true)   // the bar reads as "song, artist"; Now Playing has the seek bar
    }
}

/// The library filter as the native title menu: the nav title shows the current filter and
/// tapping it opens the system menu to change it (replaces the old filter chips). An empty
/// library has nothing to filter, so it gets no title and no menu.
private struct LibraryFilterTitle: ViewModifier {
    @EnvironmentObject var state: AppState

    private let filters: [(AppState.Filter, String)] = [
        (.all, "All"), (.new, "New"), (.favourites, "Favourites"), (.downloaded, "Downloaded"),
        (.bandcamp, "Bandcamp"), (.imported, "Imported"),
    ]
    private var currentLabel: String { filters.first { $0.0 == state.filter }?.1 ?? "All" }

    func body(content: Content) -> some View {
        if state.albums.isEmpty {
            content
        } else {
            content
                .navigationTitle(currentLabel)
                .toolbarTitleMenu {
                    Picker("Filter", selection: $state.filter) {
                        ForEach(filters, id: \.0) { f in
                            Text("\(f.1)   \(state.count(for: f.0))").tag(f.0)
                        }
                    }
                }
        }
    }
}

/// An artist page pushed on one tab's stack: who, a Bandcamp album URL to find their bio and
/// discography from (the album page or track you came from), and the tab that asked.
struct ArtistRoute: Hashable, Identifiable {
    let name: String
    let sourceURL: String?
    let tab: RootView_iOS.TabID
    var id: String { name }
}

/// Pushes `AlbumDetailView` onto the current tab's navigation stack when an album is opened,
/// so the native tab bar + mini-player accessory stay visible (vs. a full-screen cover that
/// would hide them). Driven by the shared `openedAlbumID` so every entry point keeps working.
/// An album that came out of a Library or Search cover isn't pushed: it's on that tab's overlay
/// (`AlbumOverlay`).
private struct AlbumDetailDestination: ViewModifier {
    @EnvironmentObject var state: AppState
    let p: Palette
    let ns: Namespace.ID

    func body(content: Content) -> some View {
        content.modifier(RoutedAlbumDestination(route: state.albumRoute, p: p, ns: ns) {
            state.openedAlbumID = nil
        })
    }
}

/// (Its own modifier so only it re-renders when the open album changes, not the screen around.)
private struct RoutedAlbumDestination: ViewModifier {
    @ObservedObject var route: AlbumRoute
    let p: Palette
    let ns: Namespace.ID
    let close: () -> Void

    func body(content: Content) -> some View {
        content.navigationDestination(isPresented: Binding(
            get: { route.id != nil && !route.overlay },
            set: { if !$0, !route.overlay { close() } }
        )) {
            // Resolve the album reactively inside the destination — a plain
            // `openedAlbum ?? .placeholder` is captured once at push time, so any moment
            // where the lookup is briefly nil locks in the "Nothing here" placeholder.
            AlbumDetailHost(route: route, p: p, ns: ns)
        }
    }
}

/// Runs `action` when the open album changes, without re-rendering the view it's attached to.
private struct OnAlbumRoute: ViewModifier {
    @ObservedObject var route: AlbumRoute
    let action: (UUID?) -> Void
    func body(content: Content) -> some View {
        content.onChange(of: route.id) { _, id in action(id) }
    }
}

/// Renders the opened album, re-resolving it from state each update; auto-dismisses if the id
/// no longer maps to a library album (e.g. an external/removed album) rather than showing a blank.
private struct AlbumDetailHost: View {
    @EnvironmentObject var state: AppState
    @ObservedObject var route: AlbumRoute
    let p: Palette
    let ns: Namespace.ID

    var body: some View {
        Group {
            if let album = state.openedAlbum {
                AlbumDetailView(album: album)
                    .environment(\.palette, p)
                    .albumPageChrome()
                    // The back button is hidden, and the system's edge swipe with it: a swipe right
                    // from anywhere goes back, as on a page that came out of a cover.
                    .gesture(SwipeBack(began: { _ in }, changed: { _ in }, ended: { t, v in
                        if v.width > 500 || t.width > 120 { state.openedAlbumID = nil }
                    }))
            } else {
                Color.clear.onAppear { state.openedAlbumID = nil }
            }
        }
    }
}

extension View {
    /// Host the preview "buy" wall here while `active` (this screen is the one on top).
    func previewWallHost(_ state: AppState, active: Bool) -> some View {
        sheet(item: Binding(get: { active ? state.previewWall : nil },
                            set: { if $0 == nil { state.previewWall = nil } })) { wall in
            PreviewWallView(wall: wall)
        }
    }

    func albumDetailDestination(_ p: Palette, ns: Namespace.ID) -> some View {
        modifier(AlbumDetailDestination(p: p, ns: ns))
    }

    /// Push the artist page onto this tab's stack while `route` is set.
    func artistDestination(_ route: Binding<ArtistRoute?>) -> some View {
        navigationDestination(item: route) { r in
            ArtistDetailView(artist: r.name, sourceURL: r.sourceURL)
        }
    }

    /// Attach the mini-player bottom accessory only when `show` is true. Toggling the modifier
    /// itself (rather than its content) fully removes the accessory pill when nothing plays —
    /// a conditionally *empty* accessory otherwise leaves a blank pill on iOS 26.
    /// On iOS 26.1+ it's switched in place, so the tab view stays the same view when the player
    /// comes and goes: as a conditional modifier, tapping Play rebuilt the whole tab view, every
    /// tab's screens with it (an open album page and a swipe under the finger included).
    @ViewBuilder
    func playerAccessory<C: View>(show: Bool, @ViewBuilder _ content: () -> C) -> some View {
        if #available(iOS 26.1, *) {
            tabViewBottomAccessory(isEnabled: show) { content().dynamicTypeSize(...DynamicTypeSize.xxxLarge) }
        } else if show {
            tabViewBottomAccessory { content().dynamicTypeSize(...DynamicTypeSize.xxxLarge) }
        } else {
            self
        }
    }
}

/// A detail page for an album you don't own (a wishlist item, or a friend's pick): cover, buy
/// button, a streamable (greyed) tracklist, album + artist info, who of your friends owns it, and
/// more by the artist. Reuses the same Bandcamp/track/bio services the owned-album page uses.
struct ExternalAlbumDetailView: View {
    let album: Album
    /// Small pill under the title, e.g. "In your wishlist" or "In Alice's collection".
    var note: String = "In your wishlist"
    @EnvironmentObject var state: AppState
    @EnvironmentObject var player: PlayerEngine
    @Environment(\.palette) private var p
    @Environment(\.openURL) private var openURL

    @State private var tracks: [Track] = []
    @State private var loadingTracks = true
    @State private var extras: BandcampClient.Extras?
    @State private var bio: ArtistBio?
    /// On the Wishlist's overlay (it morphed out of a grid cover), not pushed.
    @Environment(\.albumOverlay) private var inOverlay
    /// The artist page, pushed on the overlay's own stack (the tab's stack is under it).
    @State private var showArtist = false
    /// The floating back button's size (the album page's, Apple's 44 pt minimum).
    private static let topControl: CGFloat = 44
    /// The inline navigation bar's height on iOS 26 (measured: the pushed page's content starts
    /// 54 pt below the status bar), so the overlay page lines up with the pushed one exactly.
    private static let barHeight: CGFloat = 54

    private var moreByArtist: [Album] {
        var seen = Set<UUID>()
        return state.albums
            .filter { $0.artist.caseInsensitiveCompare(album.artist) == .orderedSame && $0.id != album.id }
            .filter { seen.insert($0.id).inserted }
    }
    private var buyURL: URL? { album.bandcampItemURL.flatMap(URL.init(string:)) }
    private var owners: [Friend] { state.owners(forBandcampURL: album.bandcampItemURL) }
    @Environment(\.pageMargin) private var pageMargin

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Space.s5) {
                header
                buyRow.modifier(MorphReveal(id: album.id, order: 0.5, morph: state.albumMorph))
                Group {
                    trackSection
                    infoSection
                    if let bio, !bio.text.isEmpty { bioSection(bio) }
                    if !moreByArtist.isEmpty { moreSection }
                }
                .modifier(MorphReveal(id: album.id, order: 1, morph: state.albumMorph))
            }
            .padding(.horizontal, pageMargin)
            // On the overlay there's no navigation bar: the back button floats in its place, so the
            // page sits exactly where the pushed one does.
            .padding(.top, inOverlay ? Self.barHeight + Space.s4 : Space.s4)
            .padding(.bottom, Space.s7)
        }
        .scrollIndicators(.hidden)
        // `cabinPage(album:)`, with the backdrop fading in over the grid as the cover morphs.
        .scrollContentBackground(.hidden)
        .background {
            CabinBackground(album: album).modifier(MorphBackdrop(id: album.id, morph: state.albumMorph))
        }
        .overlay(alignment: .topLeading) {
            if inOverlay {
                Button { state.albumMorph.close() } label: {
                    Image(systemName: "chevron.left").scaledFont(17, weight: .semibold)
                        .foregroundStyle(p.text)
                        .frame(width: Self.topControl, height: Self.topControl)
                        .glass(in: Circle(), interactive: true)
                }
                .pressStyle(onInteractiveGlass: true)
                .accessibilityLabel("Back")
                .padding(.leading, pageMargin)
                .frame(height: Self.barHeight)   // centred in the bar's band, like the system back button
                .modifier(MorphReveal(id: album.id, order: 0, morph: state.albumMorph))
            }
        }
        .navigationDestination(isPresented: $showArtist) {
            ArtistDetailView(artist: album.artist, sourceURL: album.bandcampItemURL)
        }
        .navigationTitle(album.title)
        .navigationBarTitleDisplayMode(.inline)
        .task {
            // Bio is independent of the page — resolve it concurrently instead of after tracks/extras.
            async let bioTask = ArtistBioService.bio(artist: album.artist, ownedAlbumTitles: moreByArtist.map(\.title),
                                                     bandcampItemURL: album.bandcampItemURL, identity: state.identity)
            // One fetch for tracks + extras (was two downloads of the same page).
            let page = await state.resolveAlbumPage(for: album)
            tracks = page.tracks
            extras = page.extras
            loadingTracks = false
            bio = await bioTask
        }
    }

    private var header: some View {
        VStack(spacing: Space.s4) {
            // Square first, then capped: the other way round, the cap narrowed a square proposal
            // to 280 wide but kept its full height, so the cover came out a tall rectangle.
            // The page cover: on the Wishlist's overlay it's the grid cover, flying in (`AlbumPageCover`).
            Color.clear
                .aspectRatio(1, contentMode: .fit).frame(maxWidth: 280)
                .overlay {
                    GeometryReader { g in
                        AlbumPageCover(album: album, size: g.size.width, sleeve: false,
                                       morph: state.albumMorph, corner: Radius.card)
                    }
                }
                .overlay(alignment: .bottomTrailing) {
                    if !owners.isEmpty {
                        OwnersMacaron(friends: owners, size: 40).padding(Space.s3)
                            .modifier(MorphReveal(id: album.id, order: 0, morph: state.albumMorph))
                    }
                }
            VStack(spacing: 4) {
                Text(album.title).scaledFont(22, weight: .bold).kerning(-0.3)
                    .multilineTextAlignment(.center).foregroundStyle(p.text)
                Button {
                    if inOverlay { showArtist = true }
                    else { state.openedArtistSourceURL = album.bandcampItemURL; state.openedArtist = album.artist }
                } label: {
                    Text(album.artist).scaledFont(15).foregroundStyle(p.muted)
                }.buttonStyle(.plain)
                Text(note).scaledFont(11, weight: .semibold).kerning(0.5)
                    .foregroundStyle(p.muted2)
                    .padding(.horizontal, 8).padding(.vertical, 3)
                    .background(Capsule().fill(p.glassFill))
                    .padding(.top, 2)
            }
            .modifier(MorphReveal(id: album.id, order: 0, morph: state.albumMorph))
        }
        .frame(maxWidth: .infinity)
    }

    /// Play + Buy: two equal capsules, same height, real inner padding, one gap. The Buy label
    /// shortens to "Buy" (bag icon kept) before it would ever touch the edge.
    private var buyRow: some View {
        HStack(spacing: Space.s3) {
            Button { if tracks.isEmpty { state.play(album, on: player) } else { player.play(tracks) } } label: {
                pairLabel { Label("Play", systemImage: "play.fill") }
            }
            .buttonStyle(.glass).foregroundStyle(p.text)
            if let url = buyURL {
                Button { openURL(url) } label: {
                    pairLabel {
                        ViewThatFits(in: .horizontal) {
                            Label("Buy on Bandcamp", systemImage: "bag.fill")
                            Label("Buy", systemImage: "bag.fill")
                        }
                    }
                }
                .buttonStyle(.glassProminent).tint(p.text).foregroundStyle(p.accentInk)
                .accessibilityLabel("Buy on Bandcamp")
            }
        }
        .controlSize(.extraLarge)
    }

    private func pairLabel<L: View>(@ViewBuilder _ label: () -> L) -> some View {
        label()
            .scaledFont(16, weight: .bold)
            .lineLimit(1).minimumScaleFactor(0.8)
            .frame(maxWidth: .infinity)
    }

    /// The owned album page's tracklist (`AlbumTrackRow`): same rows, type, playing bars and
    /// menus — minus the library-only actions (like, playlists, radio, credits) for a preview.
    private var trackSection: some View {
        VStack(alignment: .leading, spacing: Space.s3) {
            SectionTitle("Tracks")
            if loadingTracks {
                OrbLoadingRow(text: "Loading tracks…", size: 64)
            } else if tracks.isEmpty {
                Text("Couldn't load tracks for this album.")
                    .scaledFont(13).foregroundStyle(p.muted)
                    .frame(maxWidth: .infinity, minHeight: 120)
            } else {
                VStack(spacing: 0) {
                    ForEach(Array(tracks.enumerated()), id: \.element.id) { i, t in
                        AlbumTrackRow(number: i + 1, track: t, playing: isPlaying(t),
                                      isPlaying: player.isPlaying, duration: t.duration, p: p,
                                      shareURL: buyURL, menuItems: { trackMenuItems(i, t) }) {
                            player.play(tracks, startAt: i)
                        }
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .animation(.easeOut(duration: 0.22), value: loadingTracks)
    }

    /// The player is on this song: the same track, or the same song of this page's album
    /// (a re-resolve mints new track ids).
    private func isPlaying(_ t: Track) -> Bool {
        guard let c = player.current else { return false }
        if c.id == t.id { return true }
        guard let src = c.previewSourceURL, src == album.bandcampItemURL else { return false }
        if let a = c.trackIndex, let b = t.trackIndex { return a == b }
        return c.title == t.title
    }

    private func trackMenuItems(_ i: Int, _ t: Track) -> [AppMenuItem] {
        [
            AppMenuItem(title: "Play", systemImage: "play.fill") { player.play(tracks, startAt: i) },
            AppMenuItem(title: "Play next", systemImage: "text.insert") { player.playNext([t]) },
            AppMenuItem(title: "Add to queue", systemImage: "text.append") { player.addToQueue([t]) },
        ]
    }

    @ViewBuilder private var infoSection: some View {
        let meta = [album.year, album.genre, extras?.label ?? album.label, extras?.location]
            .compactMap { ($0?.isEmpty == false) ? $0 : nil }
        if !meta.isEmpty || (extras?.about?.isEmpty == false) {
            VStack(alignment: .leading, spacing: Space.s2) {
                if !meta.isEmpty {
                    Text(meta.joined(separator: " · ")).scaledFont(13).foregroundStyle(p.muted)
                }
                if let about = extras?.about, !about.isEmpty {
                    Text(about).scaledFont(13).foregroundStyle(p.text.opacity(0.9))
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func bioSection(_ bio: ArtistBio) -> some View {
        VStack(alignment: .leading, spacing: Space.s2) {
            SectionTitle(album.artist)
            Text(bio.text).scaledFont(13).foregroundStyle(p.text)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var moreSection: some View {
        VStack(alignment: .leading, spacing: Space.s3) {
            SectionTitle("More by \(album.artist)")
            ScrollView(.horizontal) {
                HStack(spacing: Space.s4) {
                    ForEach(moreByArtist) { a in
                        Button { state.openedAlbumID = a.id } label: {
                            VStack(alignment: .leading, spacing: 6) {
                                AlbumArt(album: a, corner: CoverGrid.corner).frame(width: 132, height: 132).tileShadow()
                                Text(a.title).font(.uiSubheadline.weight(.semibold)).foregroundStyle(p.text)
                                    .lineLimit(1).frame(width: 132, alignment: .leading)
                            }
                        }.buttonStyle(.plain)
                    }
                }
                .padding(.vertical, Space.s4)   // room for the covers' shadows
            }
            .scrollIndicators(.hidden)
            .pageBleed(pageMargin)
        }
    }
}

/// The buy wall shown when a not-owned preview track reaches its 30-second sample cap. Nudges
/// the listener to support the artist on Bandcamp rather than stream the rest for free.
struct PreviewWallView: View {
    let wall: AppState.PreviewWall
    @Environment(\.palette) private var p
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL

    var body: some View {
        VStack(spacing: Space.s5) {
            Image(systemName: "headphones")
                .scaledFont(34, weight: .semibold).foregroundStyle(p.accent)
                .padding(.top, Space.s6)
            VStack(spacing: Space.s2) {
                Text("That's the preview").scaledFont(22, weight: .bold).kerning(-0.3)
                Text("You've heard a 30-second sample of “\(wall.title)”. Buy it on Bandcamp to hear the whole thing — almost all of it goes straight to \(wall.artist).")
                    .scaledFont(15).foregroundStyle(p.muted)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.horizontal, Space.s5)

            VStack(spacing: Space.s3) {
                if let url = wall.url {
                    Button { openURL(url); dismiss() } label: {
                        Label("Buy on Bandcamp", systemImage: "bag.fill")
                            .scaledFont(16, weight: .bold)
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.glassProminent).tint(p.text).foregroundStyle(p.accentInk)
                    .controlSize(.extraLarge)
                }
                Button { dismiss() } label: {
                    Text("Maybe later").scaledFont(15, weight: .semibold)
                        .foregroundStyle(p.muted).frame(maxWidth: .infinity).padding(.vertical, 12)
                }.buttonStyle(.plain)
            }
            .padding(.horizontal, Space.s5)
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity)
        .background(p.page)
        .presentationDetents([.height(360)])
        .presentationDragIndicator(.visible)
    }
}

// MARK: - Tab switch fade (experiment)

/// Switching tabs: the incoming tab's screen fades in (and rises a few points) instead of
/// appearing at once. Apple's own apps swap tab content instantly — this is a deliberate, subtle
/// experiment. Only the screen's content moves: its background, toolbar, the tab bar and the
/// mini player stay put, and each tab keeps its scroll position and state (it's an opacity and
/// offset change, never a rebuild). Reduce Motion: a plain fade.
enum TabSwitch {
    /// Seconds. 0 turns it off (the instant system swap).
    static let duration: Double = 0.18
    /// How far the incoming screen rises into place, in points.
    static let rise: CGFloat = 6
    /// The tab just switched to, for a tab whose screen is built on that switch (first visit).
    nonisolated(unsafe) static var arriving: RootView_iOS.TabID?
}

private struct TabEntrance: ViewModifier {
    let value: RootView_iOS.TabID
    let selected: RootView_iOS.TabID
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var settled = true

    func body(content: Content) -> some View {
        content
            .opacity(settled ? 1 : 0)
            .offset(y: settled || reduceMotion ? 0 : TabSwitch.rise)
            .onChange(of: selected) { old, new in
                if new == value, old != value { enter() }
            }
            .onAppear {
                guard TabSwitch.arriving == value else { return }
                TabSwitch.arriving = nil
                enter()
            }
    }

    private func enter() {
        guard TabSwitch.duration > 0 else { return }
        var still = Transaction()
        still.disablesAnimations = true
        withTransaction(still) { settled = false }
        // Next runloop turn, so the hidden frame is drawn before the fade starts.
        DispatchQueue.main.async {
            withAnimation(.easeOut(duration: TabSwitch.duration)) { settled = true }
        }
    }
}

extension View {
    /// Fades this tab's screen in when `selected` switches to `value` (see `TabSwitch`).
    func tabEntrance(_ value: RootView_iOS.TabID, selected: RootView_iOS.TabID) -> some View {
        modifier(TabEntrance(value: value, selected: selected))
    }
}

#endif

#if os(iOS)
/// QA hook (YOIN_TYPESIZE): force a text size for screenshots, as if set in Settings — a trait
/// override on the window scene, so sheets and full-screen covers follow it too.
private struct QATypeSize: ViewModifier {
    private static let category: UIContentSizeCategory? = {
        switch ProcessInfo.processInfo.environment["YOIN_TYPESIZE"] {
        case "xSmall": .extraSmall
        case "small": .small
        case "medium": .medium
        case "large": .large
        case "xLarge": .extraLarge
        case "xxLarge": .extraExtraLarge
        case "xxxLarge": .extraExtraExtraLarge
        case "accessibility1": .accessibilityMedium
        case "accessibility2": .accessibilityLarge
        case "accessibility3": .accessibilityExtraLarge
        default: nil
        }
    }()
    func body(content: Content) -> some View {
        content.onAppear {
            guard let c = Self.category else { return }
            for case let scene as UIWindowScene in UIApplication.shared.connectedScenes {
                scene.traitOverrides.preferredContentSizeCategory = c
            }
        }
    }
}
/// The "Remove Download?" alert, asked for through `state.removeDownloadAlbumID`: names the space it
/// frees, deletes only the album's files, and keeps the album in the library (it streams again).
/// Also "Remove from Library?" (`state.removeFromLibraryAlbumID`), which takes the download with it.
struct RemoveDownloadConfirmation: ViewModifier {
    @EnvironmentObject var state: AppState

    private var album: Album? { state.removeDownloadAlbumID.flatMap { state.album(id: $0) } }

    func body(content: Content) -> some View {
        content
            .alert("Remove from Library?", isPresented: Binding(
                get: { state.removeFromLibraryAlbumID != nil },
                set: { if !$0 { state.removeFromLibraryAlbumID = nil } }
            ), presenting: state.removeFromLibraryAlbumID.flatMap { state.album(id: $0) }) { album in
                Button("Remove from Library", role: .destructive) {
                    state.deleteAlbums([album.id])
                }
                Button("Cancel", role: .cancel) {}
            } message: { album in
                if album.isDownloaded {
                    let bytes = state.downloadedBytes(album)
                    Text(bytes > 0
                         ? "“\(album.title)” leaves your library. Also removes its download (\(ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)))."
                         : "“\(album.title)” leaves your library. Also removes its download.")
                } else {
                    Text("“\(album.title)” leaves your library.")
                }
            }
            .alert("Remove Download?", isPresented: Binding(
                get: { state.removeDownloadAlbumID != nil },
                set: { if !$0 { state.removeDownloadAlbumID = nil } }
            ), presenting: album) { album in
                Button("Remove Download", role: .destructive) {
                    state.removeDownloads([album.id])
                }
                Button("Cancel", role: .cancel) {}
            } message: { album in
                let bytes = state.downloadedBytes(album)
                Text(bytes > 0
                     ? "Frees \(ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)). “\(album.title)” stays in your library and streams."
                     : "“\(album.title)” stays in your library and streams.")
            }
    }
}
#endif
