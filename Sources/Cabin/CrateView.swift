import SwiftUI
import CabinCore

/// The 3D "record crate" — covers receding into depth, front cover = current album.
struct CrateView: View {
    @EnvironmentObject var state: AppState
    @EnvironmentObject var player: PlayerEngine
    @Environment(\.palette) private var p
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// Off by default: the deck is swipe/scroll/click/arrow-key navigable, so the on-screen ◀ ▶
    /// buttons are redundant clutter. Opt back in from Settings ▸ Accessibility for an explicit,
    /// always-visible target (keyboard/motor use, or anyone who prefers a button to a gesture).
    @AppStorage("crateArrows") private var crateArrows = false

    /// Smallest layout (a tiny, near-square window): the header is gone and the deck shows a single
    /// large focused cover with just a sliver of each neighbour. Set by MainPanel from the panel size.
    var solo: Bool = false

    // "Wall" style shows a deeper, wider spread of covers.
    /// How many covers the deck draws. The desktop-size pile shows a deeper stack behind the front one.
    /// Small window: the pointer is over the pile, so its details show.
    @State private var hoveringDeck = ProcessInfo.processInfo.environment["CABIN_HOVER"] == "1"   // QA hook

    /// The front album's details over the small-window pile: title, artist, Play and favourite.
    private var hoverDetails: some View {
        let a = state.current
        return HStack(spacing: Space.s4) {
            VStack(alignment: .leading, spacing: 2) {
                titleView(a).font(.uiTitle3.weight(.bold)).lineLimit(1)
                Text(a.year.isEmpty ? a.artist : "\(a.artist) · \(a.year)")
                    .font(.uiCallout).foregroundStyle(p.muted).lineLimit(1)
            }
            .frame(maxWidth: 320, alignment: .leading)
            let action = primaryAction(for: a, firstListen: false)
            Button(action: action.run) {
                Label(action.title, systemImage: action.icon).font(.uiBody.weight(.semibold))
                    .contentTransition(.symbolEffect(.replace))
            }
            .modifier(GlassButton(prominent: true))
            .disabled(!a.isPlayable)
            Button { state.toggleFavourite(a.id) } label: {
                Image(systemName: a.isFavourite ? "heart.fill" : "heart").font(.uiBody.weight(.semibold))
                    .frame(width: 18, height: 18)
            }
            .modifier(GlassButton(shape: .circle))
            .accessibilityLabel(a.isFavourite ? "Remove favourite" : "Favourite")
        }
        .padding(.leading, Space.s5).padding(.trailing, Space.s3).padding(.vertical, Space.s3)
        .glass(in: Capsule())
        .padding(.bottom, Space.s5)
        .id(a.id)
    }

    /// The album whose track is loaded in the player (nil when nothing is) — marked in the deck.
    private var playingID: UUID? { player.playingAlbumID(fallback: state.nowPlayingAlbumID) }

    /// The primary button under the front album: Pause/Play (resume) when it's the playing record,
    /// otherwise First Listen in the "new" shelf or Play.
    private struct PrimaryAction { let title: String; let icon: String; let tip: String; let run: () -> Void }
    private func primaryAction(for a: Album, firstListen: Bool) -> PrimaryAction {
        if playingID == a.id {
            return player.isPlaying
                ? PrimaryAction(title: "Pause", icon: "pause.fill", tip: "Pause") { player.toggle() }
                : PrimaryAction(title: "Play", icon: "play.fill", tip: "Resume") { player.toggle() }
        }
        if firstListen {
            return PrimaryAction(title: "First Listen", icon: "record.circle", tip: "Listen start to finish") { state.firstListenAlbum = a }
        }
        return PrimaryAction(title: "Play", icon: "play.fill", tip: "Play") { state.play(a, on: player) }
    }

    private var visible: Int { state.crateStyle == .spread ? 14 : (state.sizeBand == .desktop ? 16 : 9) }
    private let dragPerCard: CGFloat = 55   // px of horizontal drag per album step

    @State private var dragBaseFront: Int? = nil
    /// True during (and briefly after) a deck drag, so the card's tap-to-flip doesn't
    /// fire on release and yank the crate back to where it started.
    @State private var didDrag = false
    /// Accumulated trackpad swipe distance, so a smooth two-finger flick steps card-by-card.
    @State private var scrollAccum: CGFloat = 0
    /// Root-space frame + last layout of the classic deck, for the activity overlay's cover
    /// hand-off (CoverActivity.swift).
    @State private var deckFrame = DeckFrameBox()
    @State private var deckLayoutBox = ClassicDeckLayout()
    @State private var coverOwner = UUID()
    /// Launch intro for the classic decks: once per launch the covers rise into place from below,
    /// the back one first. False until the deck first appears (then animates to true).
    @State private var introDone = CrateView.didIntro && ProcessInfo.processInfo.environment["CABIN_INTRO"] != "1"
    private static var didIntro = false

    var body: some View {
        Group {
            if state.albums.isEmpty {
                CollectionEmptyState()
            } else {
                deckLayout
            }
        }
        // Detached Task so the ownership build (a slow per-friend fetch) isn't cancelled if this
        // view churns on launch — cancellation used to strand it and leave the badges empty.
        .task { if state.isConnected, !AppState.isScreenshotRun { Task { await state.buildFriendOwnership() } } }
        // ← / → flip through the crate (matching the ◀ ▶ buttons). Withdrawn while search, the
        // command palette or a playlist-name field is up so the text keeps the arrow keys.
        .background { crateKeyNav }
    }

    @ViewBuilder private var crateKeyNav: some View {
        if !state.textEntryActive && !state.libraryCovered && state.visibleAlbums.count > 1 {
            Button("") { state.flip(-1) }.keyboardShortcut(.leftArrow, modifiers: []).hidden()
            Button("") { state.flip(1) }.keyboardShortcut(.rightArrow, modifiers: []).hidden()
        }
    }

    private var deckLayout: some View {
        GeometryReader { geo in
            // Below this width the deck + side panel no longer fit side-by-side.
            let compact = geo.size.width < 820
            // How much of the feature panel the current height affords; below `.hidden` ONLY the
            // cover carousel remains (the player bar lives in RootView and is always present).
            let detail = Self.featureDetail(forHeight: geo.size.height)

            // Small height (feature panel gone) → a plain flat carousel: upright, evenly spaced,
            // filling the width. "Wall" keeps its signature spread even then.
            let flat = detail == .hidden && state.crateStyle != .spread
            // While there's still a little vertical room, tuck a title/artist label under each cover;
            // shrink further and the labels drop away, leaving just the covers.
            let flatTitles = flat && geo.size.height >= 250

            // Scale the front cover to fill as much of the deck area as fits. When the feature panel
            // is hidden the deck owns the whole height, so the cover can grow much larger — but leave
            // headroom for the label row when titles are shown.
            let flatHeightFactor: CGFloat = detail == .hidden ? (flatTitles ? 0.52 : 0.66) : 0.46
            let cardSize: CGFloat = compact
                ? min(min(max(geo.size.width * 0.62, 220), geo.size.height * flatHeightFactor), 480)
                : min(min(max(geo.size.width * 0.5, 240), geo.size.height * 0.82), 640)

            if state.crateStyle == .ring && !solo && state.sizeBand > .small {
                ringLayout(size: geo.size)
            } else if state.crateStyle == .stack && !solo && state.sizeBand > .small && geo.size.height >= 380 {
                stackLayout(size: geo.size)
            } else if state.sizeBand == .small && !solo {
                // Small window: just the pile, centred and filling the area. The album details
                // (title, artist, Play, favourite) appear over it on hover; filters live in the
                // header's "All ▾" menu.
                let card = min(geo.size.height * 0.86, geo.size.width * 0.42, 440)
                deck(cardSize: card, fanned: false, width: geo.size.width)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .overlay(alignment: .bottom) {
                        if hoveringDeck { hoverDetails.transition(.opacity.combined(with: .move(edge: .bottom))) }
                    }
                    .onHover { h in withAnimation(.easeInOut(duration: 0.2)) { hoveringDeck = h } }
            } else if solo {
                // A clearly taller-than-wide window → a vertical coverflow (focused cover big and
                // centred, neighbours receding up and down). Otherwise the horizontal single-cover
                // layout (one big cover, a sliver of each side neighbour).
                let portrait = geo.size.height > geo.size.width * 1.15
                if portrait {
                    let card = min(geo.size.width * 0.78, geo.size.height * 0.44)
                    deck(cardSize: card, fanned: false, width: geo.size.width,
                         solo: true, portrait: true, height: geo.size.height)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    let soloCard = min(geo.size.width * 0.72, geo.size.height * 0.92)
                    deck(cardSize: soloCard, fanned: false, width: geo.size.width, solo: true)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            } else if compact {
                VStack(spacing: Space.s5) {
                    deck(cardSize: cardSize, fanned: true, width: geo.size.width, flat: flat, flatTitles: flatTitles)
                        // With a panel below, cap the deck so a short window keeps room for it; once
                        // the panel is gone (very short window) let the carousel take the whole area.
                        .frame(maxWidth: .infinity, maxHeight: detail == .hidden ? .infinity : geo.size.height * 0.52)
                        .padding(.top, Space.s6)   // keep the fan clear of the header buttons
                    if detail != .hidden {
                        ScrollView(.vertical, showsIndicators: false) {
                            feature(compact: true, detail: detail)
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                }
            } else if detail == .hidden {
                // No room for the side panel — the carousel spans the full width.
                deck(cardSize: cardSize, fanned: state.crateStyle == .spread, width: geo.size.width, flat: flat, flatTitles: flatTitles)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                // Sized to the content, not the deck: the panel is right-anchored and its column is
                // left-aligned, so any width beyond what the text/controls need becomes dead space
                // between the column and the window's right border. 224 comfortably holds a two-line
                // title, the tag pills and the filter list without leaving the short Play+♥ row
                // stranded far from the edge.
                let featureWidth = min(224, geo.size.width * 0.26)
                let deckWidth = geo.size.width - featureWidth - Space.s6
                // The feature panel is up (medium/large window): keep the tight pile — a big hero
                // cover with the rest peeking behind. Only "Wall" fans its covers wide. (Short
                // windows drop the panel entirely and switch to the flat carousel above.)
                let fanned = state.crateStyle == .spread
                HStack(spacing: Space.s6) {
                    // The deck occupies the space left of the feature panel.
                    deck(cardSize: cardSize, fanned: fanned, width: deckWidth)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                    // Top-aligned with the front cover: the cover is centred in the deck, so its top
                    // edge sits (height − side) / 2 down; the tilt lifts its near (right) edge a bit
                    // higher, which `coverLift` accounts for.
                    let coverLift = cardSize * 0.06
                    feature(compact: false, detail: detail)
                        .frame(width: featureWidth)
                        .padding(.top, max(0, (geo.size.height - cardSize) / 2 - coverLift))
                        .frame(maxHeight: .infinity, alignment: .top)
                }
            }
        }
    }

    // MARK: Ring layout

    /// The Ring is a centred, full-width row, so its details sit centred beneath it as a caption
    /// (no side panel; the filters live in the header's "All ▾" menu, as on small windows).
    private func ringLayout(size: CGSize) -> some View {
        // The row only needs the height its covers use (the outer, nearer covers stand ~1.25× the
        // card, plus room for the pointer tilt) — not a fixed share of the window, which left a
        // wide gap above the caption. The block (row + caption) is centred vertically.
        let maxH = size.height * 0.56
        let w = RingDeck.cardWidth(for: CGSize(width: size.width, height: maxH))
        let deckH = min(maxH, w * 1.45)
        let detail = Self.ringCaptionDetail(forHeight: size.height - deckH - Space.s6 - Space.s4)
        return VStack(spacing: Space.s4) {
            if detail != .hidden { Spacer(minLength: 0) }
            deck(cardSize: 0, fanned: false, width: size.width)
                .frame(maxWidth: .infinity)
                .frame(height: detail == .hidden ? nil : deckH)
                .frame(maxHeight: detail == .hidden ? .infinity : nil)
                .padding(.top, Space.s6)
                .layoutPriority(1)
            if detail != .hidden {
                if !state.visibleAlbums.isEmpty {
                    ringCaption(detail: detail)
                        .frame(maxWidth: 640)
                        .frame(maxWidth: .infinity)
                }
                Spacer(minLength: 0)
            }
        }
    }

    // MARK: Stack layout

    /// Stack: editorial — a big title above the stack (artist in serif italic underneath), the
    /// buttons floating on a glass capsule over the bottom of the front sleeve. Filters live in
    /// the header menu, as for the Ring.
    private func stackLayout(size: CGSize) -> some View {
        let a = state.current
        let titleH: CGFloat = 112
        let deck = CGSize(width: size.width, height: size.height - titleH - Space.s4)
        let front = StackDeck.restingFaces(in: deck).first ?? .zero
        return VStack(spacing: Space.s4) {
            VStack(spacing: Space.s2) {
                NowPlayingLabel(on: playingID == a.id)
                titleView(a)
                    .font(.system(size: 34, weight: .bold)).kerning(-0.8)
                    .multilineTextAlignment(.center).lineLimit(1).truncationMode(.tail)
                Text(a.year.isEmpty ? a.artist : "\(a.artist), \(a.year)")
                    .font(.system(size: 17, design: .serif).italic())
                    .foregroundStyle(p.muted).lineLimit(1)
            }
            .frame(maxWidth: min(720, size.width - 2 * Space.s6))
            .frame(height: titleH, alignment: .bottom)
            .id(a.id)
            .transition(.blurReplace)
            ZStack(alignment: .topLeading) {
                StackDeck().frame(width: deck.width, height: deck.height)
                stackButtons(for: a)
                    .padding(.horizontal, Space.s3).padding(.vertical, Space.s2)
                    .glass(in: Capsule())
                    .frame(width: deck.width)
                    .offset(y: front.maxY - 64)
            }
            .frame(width: deck.width, height: deck.height)
        }
        .animation(.easeInOut(duration: 0.35), value: a.id)
    }

    private func stackButtons(for a: Album) -> some View {
        let firstListen = state.filter == .new && a.isPlayable && state.isNewArrival(a)
        return HStack(spacing: Space.s3) {
            primaryButton(for: a, firstListen: firstListen)
            flipButton(a.isFavourite ? "heart.fill" : "heart", tip: a.isFavourite ? "Remove favourite" : "Favourite", bounce: a.isFavourite) { state.toggleFavourite(a.id) }
            flipButton("ellipsis", tip: "More") {
                state.showMenu(albumMenuItems(for: a, state: state, player: player),
                               at: CGPoint(x: ringMoreFrame.minX, y: ringMoreFrame.maxY + 4))
            }
            .background(GeometryReader { g in
                Color.clear
                    .onAppear { ringMoreFrame = g.frame(in: .global) }
                    .onChange(of: g.frame(in: .global)) { _, f in ringMoreFrame = f }
            })
        }
    }

    /// How much of the caption fits under the Ring: tags/owners go first, then the buttons.
    static func ringCaptionDetail(forHeight h: CGFloat) -> FeatureDetail {
        switch h {
        case ..<96:  return .hidden
        case ..<160: return .title
        case ..<224: return .controls
        default:     return .tags
        }
    }

    @State private var ringMoreFrame: CGRect = .zero

    /// Caption under the Ring's front cover: NOW PLAYING (only when it is), title, artist · year, tags + owners,
    /// then Play / favourite / more — all on the row's centre line. The title block always
    /// reserves two lines so the buttons don't jump as you flip between short and long titles.
    private func ringCaption(detail: FeatureDetail) -> some View {
        let a = state.current
        let owners = state.owners(of: a)
        return VStack(spacing: 0) {
            NowPlayingLabel(on: playingID == a.id)
                .padding(.bottom, Space.s3)
            ZStack(alignment: .top) {
                // Two-line placeholder keeps the height fixed.
                Text("X\nX").font(.uiLargeTitle.weight(.bold)).hidden().accessibilityHidden(true)
                VStack(spacing: Space.s2) {
                    titleView(a)
                        .font(.uiLargeTitle.weight(.bold)).kerning(-0.5)
                        .multilineTextAlignment(.center)
                        .lineLimit(2).truncationMode(.tail)
                        .help(a.title)
                    Text(a.year.isEmpty ? a.artist : "\(a.artist) · \(a.year)")
                        .font(.system(size: 14)).foregroundStyle(p.muted)
                        .lineLimit(1).truncationMode(.tail)
                }
                .id(a.id)
                .transition(.blurReplace)
            }
            .padding(.bottom, Space.s2)
            .frame(maxWidth: .infinity)

            if detail >= .tags {
                // Tags + owners on one line; the owners note fades in/out in a fixed slot.
                HStack(spacing: Space.s2) {
                    if a.lossless && a.source != .bandcamp { Pill(text: "LOSSLESS", filled: true) }
                    Pill(text: a.format)
                    if let pre = a.preorder { Pill(text: "Out \(pre.shortDate)", filled: true).help("Pre-order — out \(pre.countdown)") }
                    if !owners.isEmpty {
                        FriendOwnersNote(owners: owners, size: 22).padding(.leading, Space.s2)
                    }
                }
                .frame(height: 24)
                .padding(.top, Space.s3)
            }

            if detail >= .controls {
                let firstListen = state.filter == .new && a.isPlayable && state.isNewArrival(a)
                // Favourite and More flank Play, so the row stays centred on the Play button.
                HStack(spacing: Space.s3) {
                    if crateArrows { flipButton("chevron.left", tip: "Previous album") { state.flip(-1) } }
                    flipButton(a.isFavourite ? "heart.fill" : "heart", tip: a.isFavourite ? "Remove favourite" : "Favourite", bounce: a.isFavourite) { state.toggleFavourite(a.id) }
                    primaryButton(for: a, firstListen: firstListen)
                    flipButton("ellipsis", tip: "More") {
                        state.showMenu(albumMenuItems(for: a, state: state, player: player),
                                       at: CGPoint(x: ringMoreFrame.minX, y: ringMoreFrame.maxY + 4))
                    }
                    .background(GeometryReader { g in
                        Color.clear
                            .onAppear { ringMoreFrame = g.frame(in: .global) }
                            .onChange(of: g.frame(in: .global)) { _, f in ringMoreFrame = f }
                    })
                    if crateArrows { flipButton("chevron.right", tip: "Next album") { state.flip(1) } }
                }
                .padding(.top, Space.s5)
            }
        }
        .animation(.easeInOut(duration: 0.35), value: a.id)
        .animation(.easeInOut(duration: 0.2), value: detail)
    }

    /// Progressive disclosure of the feature panel as the window height shrinks. Items drop from
    /// the bottom up (least essential first: filter list → tags/owners → controls → title), and
    /// below `.title` the panel disappears entirely, leaving just the cover carousel + player bar
    /// (the two non-negotiable elements at the minimum window size).
    enum FeatureDetail: Int, Comparable {
        case hidden = 0   // nothing — the carousel spans the whole content area
        case title        // NOW PLAYING slot + title + artist
        case controls     // + Play / favourite / prev-next row
        case tags         // + LOSSLESS/format pills + "owns this" note
        case full         // + filter list (all / favourites / …)
        static func < (a: Self, b: Self) -> Bool { a.rawValue < b.rawValue }
    }

    static func featureDetail(forHeight h: CGFloat) -> FeatureDetail {
        // Thresholds track the panel's actual stacked content height (title ~114, +controls,
        // +tags/owners ~100, +filter list ~176 → ~435 at full) plus a little slack — not a
        // generous reserve. Set too high, the filter list vanished on ordinary MacBook-sized
        // windows (the deck sits below the tab bar and above the docked player bar, so it only
        // clears ~660 on a very tall window); ~520 shows the full panel wherever it genuinely fits.
        switch h {
        case ..<300: return .hidden
        case ..<380: return .title
        case ..<450: return .controls
        case ..<520: return .tags
        default:     return .full
        }
    }

    // MARK: Deck

    /// The Ring style draws its own carousel (one shared 3D camera); every other style uses the
    /// classic per-card deck below. The solo layouts keep the classic deck.
    @ViewBuilder
    private func deck(cardSize: CGFloat, fanned: Bool, width: CGFloat, flat: Bool = false, flatTitles: Bool = false, solo: Bool = false, portrait: Bool = false, height: CGFloat = 0) -> some View {
        if state.crateStyle == .ring && !solo {
            RingDeck()
        } else if state.crateStyle == .stack && !solo && !flat {
            StackDeck()
        } else {
            classicDeck(cardSize: cardSize, fanned: fanned, width: width, flat: flat, flatTitles: flatTitles, solo: solo, portrait: portrait, height: height)
        }
    }

    private func classicDeck(cardSize: CGFloat, fanned: Bool, width: CGFloat, flat: Bool = false, flatTitles: Bool = false, solo: Bool = false, portrait: Bool = false, height: CGFloat = 0) -> some View {
        let albums = state.visibleAlbums
        // Flat mode fills the width with an even row, so show as many as fit (not the fan's fixed cap).
        let vis = flat ? min(albums.count, Int(width / (cardSize + flatGap(cardSize))) + 2) : visible
        // Flat mode centres the focused card and fans neighbours to both sides; how many fit per side.
        let flatHalf = flat ? Int(width / (2 * (cardSize + flatGap(cardSize)))) + 1 : 0
        // Portrait coverflow stacks covers vertically; how many fit above/below the focused one.
        let vHalf = portrait ? max(1, Int(height / (2 * coverflowVStep(cardSize))) + 1) : 0
        deckLayoutBox.params = .init(cardSize: cardSize, fanned: fanned, width: width, flat: flat,
                                     flatTitles: flatTitles, solo: solo, portrait: portrait, height: height)
        return ZStack {
            if albums.isEmpty {
                Text("Nothing here yet").font(.uiTitle3).foregroundStyle(p.muted)
            }
            // Only the cards that can be on screen — not a view per library album on every flip
            // and drag frame (the deck shows at most ~16).
            ForEach(cardWindow(count: albums.count, vis: vis,
                               reach: solo ? (portrait ? vHalf : 1) : (flat ? flatHalf : nil))
                        .map { (index: $0, album: albums[$0]) }, id: \.album.id) { index, album in
                let d = depth(of: index, count: albums.count)
                let n = albums.count
                // Signed distance from the focused card: negative = to its left, positive = right.
                let off = d <= n / 2 ? d : d - n
                if solo ? (portrait ? abs(off) <= vHalf : abs(off) <= 1) : (flat ? abs(off) <= flatHalf : d < vis) {
                    let g = portrait ? coverflowVTransform(off: off, cardSize: cardSize)
                                 : solo ? soloTransform(off: off, cardSize: cardSize, width: width)
                                 : flat ? flatTransform(off: off, cardSize: cardSize)
                                 : (fanned ? fanTransform(d, cardSize: cardSize, width: width)
                                           : stackTransform(d, cardSize: cardSize))
                    VStack(spacing: 6) {
                        Group {
                            // Vinyl style: the front album is a record pulled from its sleeve.
                            if state.crateStyle == .vinyl && d == 0 {
                                VinylFront(album: album, corner: 14,
                                           wear: VinylPatina.wear(forCount: state.playCount(forAlbum: album.id)))
                            } else {
                                AlbumArt(album: album, corner: 14)
                            }
                        }
                        .frame(width: cardSize, height: cardSize)
                        // Sink the receding tail into shadow so it doesn't show through the
                        // feature-panel text on the right (esp. bright covers). Front two stay clear.
                        // Flat carousel keeps every card evenly bright — no tail dimming.
                        .overlay {
                            RoundedRectangle(cornerRadius: 14, style: .continuous)
                                .fill(Color.black.opacity(flat ? 0 : min(0.6, max(0, Double(d) - 1) * 0.16)))
                        }
                        // The playing record, wherever it sits in the pile.
                        .modifier(PlayingCoverMark(active: album.id == playingID, side: cardSize))
                        .shadow(color: .black.opacity(0.45), radius: g.shadow, x: flat ? 0 : -14, y: flat ? 10 : 18)

                        // Flat carousel with room to spare: a title/artist label beneath each cover.
                        if flatTitles {
                            VStack(spacing: 1) {
                                Text(album.title).font(.uiCallout.weight(.semibold)).help(album.title)
                                    .foregroundStyle(p.text)
                                Text(album.artist).font(.uiSubheadline).help(album.artist)
                                    .foregroundStyle(p.muted)
                            }
                            .lineLimit(1)
                            .truncationMode(.tail)
                            .multilineTextAlignment(.center)
                            .frame(width: cardSize)
                        }
                    }
                        .scaleEffect(g.scale, anchor: g.scaleAnchor)
                        // Reduce Motion: same layout, no 3D swing.
                        .rotation3DEffect(.degrees(reduceMotion ? 0 : g.rotY), axis: (x: 0, y: 1, z: 0), anchor: g.rotAnchor, perspective: 0.6)
                        .rotation3DEffect(.degrees(reduceMotion ? 0 : g.rotX), axis: (x: 1, y: 0, z: 0))
                        .offset(x: g.x, y: g.y)
                        .opacity(g.op)
                        // Launch intro: rise from below the deck, back covers first.
                        .offset(y: introDone ? 0 : cardSize * 2.4)
                        .opacity(introDone ? 1 : 0)
                        .animation(.spring(response: 0.62, dampingFraction: 0.78)
                                       .delay(0.12 + Double(max(0, min(vis, 9) - 1 - d)) * 0.06),
                                   value: introDone)
                        // Portrait coverflow stacks overlap, so draw nearest-to-focus on top.
                        .zIndex(portrait ? Double(1000 - abs(off)) : Double(vis - d))
                        .animation(reduceMotion ? .easeOut(duration: 0.15) : Motion.flip, value: state.front)
                        .modifier(LinkCursor())
                        .onTapGesture {
                            if didDrag { return }   // ignore the tap that ends a drag
                            if d == 0 {
                                // Horizontal single-cover solo (short narrow window) has no room for
                                // the album screen, so its focused cover plays. The portrait coverflow
                                // (tall window) and the wider layouts open the album page instead.
                                if solo && !portrait { state.play(album, on: player) }
                                else { state.openedAlbumID = album.id }
                            } else { state.flip(d <= vis / 2 ? d : -(albums.count - d)) }
                        }
                        .appContextMenu { albumMenuItems(for: album, state: state, player: player) }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        // The orbiting-covers overlay is flying these covers: hide the originals meanwhile, and
        // swap instantly (the overlay draws the same covers in the same places).
        .opacity(state.coverActivity?.hidesCrate == true ? 0 : 1)
        .animation(nil, value: state.coverActivity?.hidesCrate)
        .background {
            Color.clear.onGeometryChange(for: CGRect.self) { $0.frame(in: .named(CrateCoverSource.space)) } action: { [deckFrame] in
                deckFrame.frame = $0
            }
        }
        .onAppear { CrateCoverSource.shared.register(coverOwner) { classicQuads() } }
        .onDisappear { CrateCoverSource.shared.unregister(coverOwner) }
        .onAppear(perform: startIntro)
        .contentShape(Rectangle())
        .gesture(
            DragGesture(minimumDistance: 6)
                .onChanged { value in
                    didDrag = true   // a real drag started (past minimumDistance)
                    let base = dragBaseFront ?? state.front
                    if dragBaseFront == nil { dragBaseFront = base }
                    // Horizontal layouts: drag left → forward. Portrait coverflow is vertical, so
                    // drag up → forward instead (the natural gesture for a tall window).
                    let travel = portrait ? -value.translation.height : -value.translation.width
                    let steps = Int((travel / dragPerCard).rounded())
                    let n = state.visibleAlbums.count
                    guard n > 0 else { return }
                    let target = ((base + steps) % n + n) % n
                    if target != state.front {
                        withAnimation(.spring(response: 0.3, dampingFraction: 0.85)) {
                            state.front = target
                        }
                    }
                }
                .onEnded { _ in
                    dragBaseFront = nil
                    // Clear shortly after so the release tap is swallowed, but real taps
                    // (a moment later) still work.
                    if didDrag {
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { didDrag = false }
                    }
                }
        )
        // Trackpad two-finger swipe (or mouse wheel) flips through the crate too.
        .onScrollWheel { dx, dy, precise, ended in
            if ended { scrollAccum = 0; return }
            // Use the dominant axis so a vertical-only wheel navigates as well.
            let raw = abs(dx) >= abs(dy) ? dx : dy
            scrollAccum += precise ? raw : raw * 8
            let threshold: CGFloat = 46   // swipe distance per card step
            let steps = Int(scrollAccum / threshold)
            guard steps != 0 else { return }
            scrollAccum -= CGFloat(steps) * threshold
            let n = state.visibleAlbums.count
            guard n > 0 else { return }
            // Swipe left / wheel down (negative delta) travels forward, matching the drag.
            let target = ((state.front - steps) % n + n) % n
            if target != state.front {
                withAnimation(.spring(response: 0.3, dampingFraction: 0.85)) { state.front = target }
            }
        }
    }

    /// Every cover the classic deck shows, as root-space corners: the same window and transforms
    /// as the deck (scale → Y swing → X tilt → offset), each rotation projected the way
    /// `rotation3DEffect` does (around its anchor, eye at size / perspective).
    private func classicQuads() -> [CoverQuad] {
        guard let f = deckFrame.frame, let P = deckLayoutBox.params, f.width > 1 else { return [] }
        let albums = state.visibleAlbums
        let n = albums.count
        guard n > 0 else { return [] }
        let s = P.cardSize
        let vis = P.flat ? min(n, Int(P.width / (s + flatGap(s))) + 2) : visible
        let flatHalf = P.flat ? Int(P.width / (2 * (s + flatGap(s)))) + 1 : 0
        let vHalf = P.portrait ? max(1, Int(P.height / (2 * coverflowVStep(s))) + 1) : 0
        // The card stack is centred in the deck; a title row under the cover pushes it up.
        let label: CGFloat = P.flatTitles ? 38 : 0
        let tl = CGPoint(x: f.midX - s / 2, y: f.midY - (s + label) / 2)
        var out: [CoverQuad] = []
        for index in cardWindow(count: n, vis: vis, reach: P.solo ? (P.portrait ? vHalf : 1) : (P.flat ? flatHalf : nil)) {
            let d = depth(of: index, count: n)
            let off = d <= n / 2 ? d : d - n
            let shown = P.solo ? (P.portrait ? abs(off) <= vHalf : abs(off) <= 1) : (P.flat ? abs(off) <= flatHalf : d < vis)
            guard shown else { continue }
            let g = P.portrait ? coverflowVTransform(off: off, cardSize: s)
                : P.solo ? soloTransform(off: off, cardSize: s, width: P.width)
                : P.flat ? flatTransform(off: off, cardSize: s)
                : (P.fanned ? fanTransform(d, cardSize: s, width: P.width) : stackTransform(d, cardSize: s))
            guard g.op > 0.05 else { continue }
            let box = CGSize(width: s, height: s + label)
            var pts = [CGPoint(x: 0, y: 0), CGPoint(x: s, y: 0), CGPoint(x: s, y: s), CGPoint(x: 0, y: s)]
            let sa = CGPoint(x: g.scaleAnchor.x * box.width, y: g.scaleAnchor.y * box.height)
            pts = pts.map { CGPoint(x: sa.x + ($0.x - sa.x) * g.scale, y: sa.y + ($0.y - sa.y) * g.scale) }
            if !reduceMotion {
                let ra = CGPoint(x: g.rotAnchor.x * box.width, y: g.rotAnchor.y * box.height)
                pts = Self.swing(pts, degrees: g.rotY, aboutY: true, anchor: ra, eye: max(box.width, box.height) / 0.6)
                pts = Self.swing(pts, degrees: g.rotX, aboutY: false,
                                 anchor: CGPoint(x: box.width / 2, y: box.height / 2), eye: max(box.width, box.height))
            }
            out.append(CoverQuad(album: albums[index],
                                 corners: pts.map { CGPoint(x: $0.x + tl.x + g.x, y: $0.y + tl.y + g.y) },
                                 depth: P.portrait ? Double(1000 - abs(off)) : Double(vis - d),
                                 rank: Double(P.flat || P.solo || P.portrait ? abs(off) : d)))
        }
        return out
    }

    /// A flat point set turned about the Y (or X) axis through `anchor`, seen from `eye` away.
    private static func swing(_ pts: [CGPoint], degrees: Double, aboutY: Bool, anchor a: CGPoint, eye: CGFloat) -> [CGPoint] {
        guard degrees != 0 else { return pts }
        let t = degrees * .pi / 180, c = CGFloat(cos(t)), sn = CGFloat(sin(t))
        return pts.map { p in
            let x = p.x - a.x, y = p.y - a.y
            if aboutY {
                let z = -x * sn
                let w = 1 - z / eye
                return CGPoint(x: a.x + x * c / w, y: a.y + y / w)
            } else {
                let z = y * sn
                let w = 1 - z / eye
                return CGPoint(x: a.x + x / w, y: a.y + y * c / w)
            }
        }
    }

    private func startIntro() {
        guard !introDone else { return }
        CrateView.didIntro = true
        if reduceMotion || state.visibleAlbums.isEmpty { introDone = true; return }
        Task { @MainActor in withAnimation { introDone = true } }
    }

    /// Library indices of the cards that can be visible around `state.front`: the first `vis` in
    /// stack order, or `reach` either side of the focused card (flat / solo / portrait layouts).
    private func cardWindow(count n: Int, vis: Int, reach: Int?) -> [Int] {
        guard n > 0 else { return [] }
        let front = ((state.front % n) + n) % n
        guard let reach else { return (0..<min(vis, n)).map { (front + $0) % n } }
        var seen = Set<Int>(), out: [Int] = []
        for off in -reach...reach {
            let i = ((front + off) % n + n) % n
            if seen.insert(i).inserted { out.append(i) }
        }
        return out
    }

    private func depth(of index: Int, count n: Int) -> Int {
        guard n > 0 else { return 0 }
        return (index - state.front + n) % n
    }

    private typealias CardGeometry = (x: CGFloat, y: CGFloat, scale: Double, rotY: Double, rotX: Double, op: Double, shadow: CGFloat, scaleAnchor: UnitPoint, rotAnchor: UnitPoint)

    /// Gap between cards in the flat carousel (a bit of breathing room, scaled to the cover size).
    private func flatGap(_ cardSize: CGFloat) -> CGFloat { cardSize * 0.24 }

    /// Short & wide windows: a plain horizontal carousel — cards upright (no tilt), same size, evenly
    /// spaced. The focused album sits centred and reads full-bright; its neighbours fan out to either
    /// side and dim slightly with distance. Flip/drag/scroll slide the row. `off` is the signed
    /// distance from the focused card (0 = centre, negative = left, positive = right).
    private func flatTransform(off: Int, cardSize: CGFloat) -> CardGeometry {
        let step = cardSize + flatGap(cardSize)
        return (
            x: CGFloat(off) * step,                        // 0 = centred in the deck
            y: 0,
            scale: 1,                                      // upright, uniform — a regular carousel
            rotY: 0,
            rotX: 0,
            op: off == 0 ? 1 : max(0.4, 1 - Double(abs(off)) * 0.16),
            shadow: off == 0 ? 22 : 12,
            scaleAnchor: .center,
            rotAnchor: .center
        )
    }

    /// Vertical spacing between stacked covers in the portrait coverflow (they overlap, so < card).
    private func coverflowVStep(_ cardSize: CGFloat) -> CGFloat { cardSize * 0.44 }

    /// Portrait coverflow: the focused cover sits big and centred, neighbours recede up and down,
    /// shrinking, dimming and tilting into depth like a vertical wheel. `off` is the signed distance
    /// from the focused cover (negative = above, positive = below).
    private func coverflowVTransform(off: Int, cardSize: CGFloat) -> CardGeometry {
        let d = abs(off)
        return (
            x: 0,
            y: CGFloat(off) * coverflowVStep(cardSize),
            scale: off == 0 ? 1 : max(0.5, 1 - CGFloat(d) * 0.13),
            rotY: 0,
            rotX: Double(off) * 20,                         // tilt neighbours away, curling the stack
            op: off == 0 ? 1 : max(0.32, 1 - Double(d) * 0.22),
            shadow: off == 0 ? 28 : 8,
            scaleAnchor: .center,
            rotAnchor: .center
        )
    }

    /// Solo layout: the focused cover fills the centre; each neighbour is pushed to the window edge
    /// so only a dim sliver peeks in. `off` is the signed distance (−1 = left, 0 = centre, +1 = right).
    private func soloTransform(off: Int, cardSize: CGFloat, width: CGFloat) -> CardGeometry {
        let sliver = cardSize * 0.14                        // how much of a neighbour stays visible
        let edge = width / 2 + cardSize / 2 - sliver        // centre of a neighbour, mostly off-screen
        return (
            x: CGFloat(off) * edge,                         // 0 = centred
            y: 0,
            scale: 1,
            rotY: 0,
            rotX: 0,
            op: off == 0 ? 1 : 0.4,
            shadow: off == 0 ? 26 : 8,
            scaleAnchor: .center,
            rotAnchor: .center
        )
    }

    /// Non-compact: covers stacked in a shallow pile behind the front cover. Offsets scale
    /// with the cover size so the pile keeps peeking out on big screens too.
    private func stackTransform(_ d: Int, cardSize: CGFloat) -> CardGeometry {
        let t = CGFloat(d)
        // The deeper desktop pile keeps shrinking all the way back (the default floor of 0.6 froze
        // the tail at one size while it kept rising, so the last covers looked bigger), and rises
        // less, so every cover's top edge stays below the one in front of it.
        let deep = visible > 9
        return (
            x: (t * 0.075 - 0.05) * cardSize,   // each cover behind peeks a little further right
            y: -t * (deep ? 0.01 : 0.018) * cardSize,
            scale: deep ? max(0.44, 1 - Double(d) * 0.035) : max(0.6, 1 - Double(d) * 0.04),
            rotY: -26,
            rotX: 6,
            op: max(0.28, 1 - Double(d) * 0.11),
            shadow: d == 0 ? 30 : 18,
            scaleAnchor: .center,
            rotAnchor: .center
        )
    }

    /// Compact: a coverflow "shelf" — front cover hugs the left, the rest recede
    /// across the card width toward a vanishing point on the right. Covers share a
    /// common baseline (bottom-anchored scaling) and pivot from their leading edge,
    /// so they read as records standing in a crate rather than a jagged pile.
    private func fanTransform(_ d: Int, cardSize: CGFloat, width: CGFloat) -> CardGeometry {
        let t = visible > 1 ? Double(d) / Double(visible - 1) : 0   // 0 (front) … 1 (deepest)
        let spread = state.crateStyle == .spread
        // Wall spaces covers evenly (linear) and keeps them large/visible; the others bunch
        // toward a vanishing point and dissolve the tail.
        let ease = spread ? t : 1 - pow(1 - t, 1.6)
        // Vinyl style pulls a record out to the left of the front sleeve — shift the whole
        // fan right so the disc has room and isn't clipped by the panel edge.
        let vinylInset: CGFloat = state.crateStyle == .vinyl ? cardSize * 0.42 : 0
        let leftPad = cardSize * 0.46 + vinylInset                  // front card hugs the left edge
        let reach = max(0, width - leftPad - cardSize * 0.2)        // travel to the right edge
        return (
            x: -width / 2 + leftPad + CGFloat(ease) * reach,
            y: -CGFloat(t) * cardSize * 0.03,                       // subtle rise toward the vanishing point
            scale: 1 - t * (spread ? 0.28 : 0.42),                  // Wall shrinks less → more visible
            rotY: (spread ? -24 : -34) - t * (spread ? 3 : 6),
            rotX: 0,
            op: max(spread ? 0.3 : 0, 1 - pow(t, spread ? 1.0 : 0.85) * (spread ? 0.8 : 1.2)),
            shadow: d == 0 ? 26 : max(3, 14 * (1 - CGFloat(t))),
            scaleAnchor: .bottom,                                   // common baseline → clean shelf line
            rotAnchor: .leading                                     // pivot the left edge → curls into depth
        )
    }

    // MARK: Feature panel

    private func feature(compact: Bool, detail: FeatureDetail) -> some View {
        let a = state.current
        let owners = state.owners(of: a)
        return VStack(alignment: .leading, spacing: 0) {
            // NOW PLAYING + title + artist + tags form one tight block, top-anchored so NOW PLAYING
            // sits level with the top of the front cover. The block always takes the height of the
            // LONGEST allowed title (a hidden placeholder with `titleLines` lines), so Play and
            // Favourite below stay FIXED as you flip albums — a shorter title just leaves slack under
            // the tags instead of pulling the buttons up (which misleads clicks).
            let titleLines = state.sizeBand >= .laptop ? 3 : 2
            ZStack(alignment: .topLeading) {
                VStack(alignment: .leading, spacing: 0) {
                    NowPlayingLabel(on: false)
                        .padding(.bottom, Space.s3)
                    Text(Array(repeating: "X", count: titleLines).joined(separator: "\n"))
                        .font(.uiLargeTitle.weight(.bold)).kerning(-0.5)
                        .fixedSize(horizontal: false, vertical: true)
                    Text("X").font(.system(size: 14)).padding(.top, Space.s2)
                    if detail >= .tags {
                        Pill(text: "X").padding(.top, Space.s4)
                        Color.clear.frame(height: 24).padding(.top, Space.s4)
                    }
                }
                .hidden()
                .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 0) {
                    NowPlayingLabel(on: playingID == a.id)
                        .padding(.bottom, Space.s3)
                    // Title + artist blur-swap as you flip albums (keyed on the album id so SwiftUI
                    // treats each album's text as a fresh view and runs the transition).
                    VStack(alignment: .leading, spacing: 0) {
                        titleView(a)
                            .font(.uiLargeTitle.weight(.bold)).kerning(-0.5)
                            .lineLimit(titleLines)   // laptop size and up: room for the full title
                            .truncationMode(.tail)
                            .fixedSize(horizontal: false, vertical: true)
                            .frame(maxWidth: .infinity, alignment: .topLeading)
                        Text(a.year.isEmpty ? a.artist : "\(a.artist) · \(a.year)")
                            .font(.system(size: 14)).foregroundStyle(p.muted)
                            .lineLimit(1).truncationMode(.tail)
                            .padding(.top, Space.s2)
                    }
                    .id(a.id)
                    .transition(.blurReplace)

                    // Tags + owners note follow the artist; the slack from a shorter title sits
                    // below them, above the (fixed) Play row.
                    if detail >= .tags {
                        HStack(spacing: Space.s2) {
                            // Every Bandcamp album is lossless — the tag only says something for
                            // imports, and in this narrow column it crowds the others.
                            if a.lossless && a.source != .bandcamp { Pill(text: "LOSSLESS", filled: true) }
                            Pill(text: a.format)
                            if let pre = a.preorder { Pill(text: "Out \(pre.shortDate)", filled: true).help("Pre-order — out \(pre.countdown)") }
                        }
                        .padding(.top, Space.s4)

                        // Owners note in a fixed-height slot — it just fades in/out as you flip
                        // between albums a friend owns and ones they don't.
                        HStack(spacing: Space.s2) {
                            if !owners.isEmpty {
                                FriendOwnersNote(owners: owners, size: 24)
                            }
                        }
                        .frame(height: 24)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.top, Space.s4)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .topLeading)
            .padding(.bottom, detail >= .tags ? Space.s5 : 0)
            .animation(.easeInOut(duration: 0.35), value: a.id)

            if detail >= .controls {
                // In the "new" shelf the primary action is First Listen (the ceremony); everywhere
                // else it's the normal Play. Keyed on the filter, not per-album, so the button is
                // identical across the shelf — no reflow while flipping.
                let firstListen = state.filter == .new && a.isPlayable && state.isNewArrival(a)
                HStack(spacing: Space.s2) {
                    primaryButton(for: a, firstListen: firstListen)

                    flipButton(a.isFavourite ? "heart.fill" : "heart", tip: a.isFavourite ? "Remove favourite" : "Favourite", bounce: a.isFavourite) { state.toggleFavourite(a.id) }
                    if crateArrows {
                        flipButton("chevron.left", tip: "Previous album") { state.flip(-1) }
                        flipButton("chevron.right", tip: "Next album") { state.flip(1) }
                    }
                }
                // When the tags/owners block above is hidden, restore the gap under the title.
                .padding(.top, detail >= .tags ? 0 : Space.s5)
            }

            // In a small window the filters live in the header's "All ▾" menu instead.
            if detail >= .full, state.sizeBand > .small {
                FilterList().padding(.top, compact ? Space.s4 : Space.s7)
            }
            // (No trailing Spacer: the caller centres the column vertically beside the deck.)
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .animation(.easeInOut(duration: 0.2), value: detail)
    }

    /// The now-spinning title. Special albums get a bespoke treatment (gold for "Forever Alone").
    @ViewBuilder private func titleView(_ a: Album) -> some View {
        if AlbumTheme.isForeverAlone(a) {
            Text(a.title)
                .foregroundStyle(AlbumTheme.gold)
                .shadow(color: Color(red: 0.85, green: 0.65, blue: 0.25).opacity(0.55), radius: 8, y: 1)
        } else {
            Text(a.title).foregroundStyle(p.text)
        }
    }

    private func primaryButton(for a: Album, firstListen: Bool) -> some View {
        let action = primaryAction(for: a, firstListen: firstListen)
        return Button(action: action.run) {
            Label(action.title, systemImage: action.icon)
                .font(.uiBody.weight(.bold)).lineLimit(1)
                .contentTransition(.symbolEffect(.replace))
                .frame(minWidth: 100)
        }
        .modifier(GlassButton(prominent: true)).controlSize(.extraLarge)
        .onHover { if $0 { state.prewarmStreams(for: a) } }
        .opacity(a.isPlayable ? 1 : 0.4)
        .disabled(!a.isPlayable)
        .tip(action.tip)
    }

    private func flipButton(_ system: String, tip: String, bounce: Bool = false, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: system).font(.uiTitle3.weight(.medium))
                .contentTransition(.symbolEffect(.replace))
                .bounceOnLike(bounce, item: state.visibleAlbums.indices.contains(state.front) ? state.visibleAlbums[state.front].id : nil)
                .frame(width: 22, height: 22)
        }
        .glassIconButton(side: 40)
        .tip(tip)
    }

}

/// The clickable filter list (all / favourites / downloaded / bandcamp / imported) with live counts.
struct FilterList: View {
    @EnvironmentObject var state: AppState
    @Environment(\.palette) private var p
    @Namespace private var ns

    static let rows: [(AppState.Filter, String)] = [
        (.all, "all"), (.new, "new"), (.favourites, "favourites"),
        (.downloaded, "downloaded"), (.bandcamp, "bandcamp"), (.imported, "imported")
    ]

    /// "new" only earns a row when there's actually something new to catch — hide it at 0 (but
    /// keep it while it's the active filter so you're never stranded on a hidden tab).
    private var visibleRows: [(AppState.Filter, String)] { Self.visibleRows(state) }

    static func visibleRows(_ state: AppState) -> [(AppState.Filter, String)] {
        rows.filter { $0.0 != .new || state.count(for: .new) > 0 || state.filter == .new }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            ForEach(Array(visibleRows.enumerated()), id: \.offset) { _, r in
                let on = state.filter == r.0
                Button {
                    state.filter = r.0
                } label: {
                    HStack(spacing: 8) {
                        // Active-row indicator that glides between rows.
                        Capsule()
                            .fill(on ? p.accent : .clear)
                            .frame(width: 3, height: 14)
                            .overlay {
                                if on { Capsule().fill(p.accent).matchedGeometryEffect(id: "filterBar", in: ns) }
                            }
                        HStack(spacing: 4) {
                            Text(r.1).font(.system(size: 13, weight: on ? .semibold : .regular))
                                .foregroundStyle(on ? p.text : p.muted)
                            Text("\(state.count(for: r.0))").font(.system(size: 9)).baselineOffset(6)
                                .foregroundStyle(p.muted2)
                        }
                    }
                    .padding(.vertical, 4).padding(.horizontal, 6)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                    .hoverHighlight(cornerRadius: 8, active: on)
                }
                .buttonStyle(.soft(hover: 1.0, press: Press.medium, brighten: 0))
            }
        }
    }
}

/// The cover-carousel looks the user can pick in Settings.
enum CrateStyle: String, CaseIterable, Identifiable {
    case coverflow, vinyl, spread, ring, stack
    var id: String { rawValue }
    var label: String {
        switch self {
        case .coverflow: "Coverflow"
        case .vinyl:     "Vinyl"
        case .spread:    "Wall"
        case .ring:      "Ring"
        case .stack:     "Stack"
        }
    }
    var blurb: String {
        switch self {
        case .coverflow: "Covers fanned in a shelf"
        case .vinyl:     "Front album pulled from its sleeve"
        case .spread:    "More covers, spread wide"
        case .ring:      "Record sleeves on a curved row"
        case .stack:     "Flip through a crate, front to back"
        }
    }
}

/// The front album rendered as a vinyl record slipped halfway out of its sleeve —
/// the sleeve is the cover art; the disc's centre label reuses the cover.
struct VinylFront: View {
    let album: Album
    var corner: CGFloat = 14
    /// Play-count wear on the pulled-out record (0 = mint).
    var wear: Double = 0
    @Environment(\.palette) private var p

    var body: some View {
        GeometryReader { geo in
            let s = min(geo.size.width, geo.size.height)
            ZStack(alignment: .leading) {
                // The record, pulled out to the left (drawn behind the sleeve).
                disc(s * 0.98).offset(x: -s * 0.5)
                // The sleeve = the album cover.
                AlbumArt(album: album, corner: corner)
                    .frame(width: s, height: s)
                    .shadow(color: .black.opacity(0.4), radius: 12, x: 6, y: 8)
            }
            .frame(width: geo.size.width, height: geo.size.height, alignment: .center)
        }
        .accessibilityElement()
        .accessibilityLabel("\(album.title) by \(album.artist)")
    }

    private func disc(_ diameter: CGFloat) -> some View {
        ZStack {
            Circle().fill(Color.black)
            // Grooves.
            ForEach(0..<6, id: \.self) { i in
                Circle().strokeBorder(Color.white.opacity(0.06), lineWidth: 1)
                    .padding(diameter * (0.07 + Double(i) * 0.058))
            }
            // Soft sheen sweeping across the vinyl.
            Circle().fill(AngularGradient(
                colors: [.white.opacity(0.12), .clear, .white.opacity(0.06), .clear, .white.opacity(0.10)],
                center: .center))
                .blendMode(.plusLighter)
            // Play-count patina.
            VinylPatina(wear: wear).clipShape(Circle())
            // Centre label = the cover art, clipped round.
            AlbumArt(album: album, corner: 0)
                .frame(width: diameter * 0.4, height: diameter * 0.4)
                .clipShape(Circle())
                .overlay(Circle().strokeBorder(.black.opacity(0.55), lineWidth: 1))
            // Spindle hole.
            Circle().fill(p.page).frame(width: diameter * 0.035)
        }
        .frame(width: diameter, height: diameter)
        .shadow(color: .black.opacity(0.5), radius: 22, x: -10, y: 14)
    }
}

// MARK: - Now-playing mark

/// The record that's actually playing is marked wherever it sits in the crate (a Dock-style light
/// under its cover), and the caption only says NOW PLAYING when that record
/// is the one in front — never just because a cover happens to be focused.
enum NowPlayingMark {
    /// The label's red in dark mode.
    static let red = Color(red: 1.0, green: 0.353, blue: 0.306)
    /// Caption text: the bright red is ~2.9:1 on the light page, so light mode uses a deeper red
    /// (≈5:1) to stay above WCAG AA.
    static func ink(_ p: Palette) -> Color {
        p.scheme == .dark ? red : Color(red: 0.74, green: 0.12, blue: 0.10)
    }
}

extension PlayerEngine {
    /// The library album the current track belongs to. Playlist, set and radio queues mix albums
    /// (they clear `nowPlayingAlbumID`), so the track's own album wins; nil when nothing's loaded.
    func playingAlbumID(fallback: UUID?) -> UUID? {
        guard let t = current else { return nil }
        return t.albumID ?? fallback
    }
}

/// A small light under the playing cover, like a running app's dot in the Dock: the artwork itself
/// is left untouched. It rides the card's own 3D transform, so it sits under the cover in every style.
struct PlayingCoverMark: ViewModifier {
    var active: Bool
    var side: CGFloat
    @Environment(\.palette) private var p

    func body(content: Content) -> some View {
        let dot = max(6, side * 0.02)
        content
            .overlay(alignment: .bottom) {
                if active {
                    Circle().fill(p.text.opacity(0.9))
                        .frame(width: dot, height: dot)
                        // A soft halo reads as a light in dark mode; in light mode the dot is dark ink.
                        .shadow(color: p.scheme == .dark ? .white.opacity(0.6) : .clear, radius: 5)
                        .offset(y: max(14, side * 0.06))
                        .transition(.opacity)
                        .accessibilityHidden(true)
                }
            }
            .animation(.easeInOut(duration: 0.25), value: active)
            .accessibilityValue(active ? "Now playing" : "")
    }
}

/// "▮▮▮ NOW PLAYING" over the caption — only when the front album is the one playing. Always
/// reserves its line so the title and buttons never jump as you flip on and off the playing record.
struct NowPlayingLabel: View {
    var on: Bool
    @Environment(\.palette) private var p

    var body: some View {
        ZStack(alignment: .leading) {
            Text("NOW PLAYING").font(.uiSubheadline.weight(.semibold)).kerning(1)
                .hidden().accessibilityHidden(true)
            if on {
                HStack(spacing: 6) {
                    NowPlayingBars(color: NowPlayingMark.ink(p))
                        .scaleEffect(0.85)
                    Text("NOW PLAYING").font(.uiSubheadline.weight(.semibold)).kerning(1)
                        .foregroundStyle(NowPlayingMark.ink(p))
                }
                .transition(.opacity)
                .accessibilityElement(children: .combine)
            }
        }
        .frame(height: 14)
        .animation(.easeInOut(duration: 0.25), value: on)
    }
}


/// The classic deck's last layout inputs (a reference, so recording them doesn't re-render).
final class ClassicDeckLayout {
    struct Params { let cardSize: CGFloat; let fanned: Bool; let width: CGFloat; let flat: Bool
                    let flatTitles: Bool; let solo: Bool; let portrait: Bool; let height: CGFloat }
    var params: Params?
}
