#if os(iOS)
import SwiftUI

/// iOS Library crate — the Ring style: a vertical "cover wheel". Covers are mapped onto a rotating cylinder —
/// the centred one is flat and large, and neighbours rotate toward edge-on, foreshortening
/// into thin strips. Positioned by angle (y = R·sinθ with R chosen so covers touch), so
/// they stack into one continuous, gapless column instead of spaced cards.
struct LibraryWheel: View {
    @EnvironmentObject var state: AppState
    @EnvironmentObject var player: PlayerEngine
    @Environment(\.palette) private var p
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// Over-dragging past the first album = pull to re-sync with Bandcamp.
    @EnvironmentObject var pull: CratePull
    @Environment(\.hiddenCoverID) private var hiddenCoverID
    /// Compact height = iPhone landscape, where the crate is the fanned shelf whatever the style.
    @Environment(\.verticalSizeClass) private var vSize
    /// Shared namespace so a tapped cover zooms into the album detail (Apple-Music hero).
    var coverNS: Namespace.ID? = nil

    /// Fractional index at the centre of the wheel; integer = an album snapped to centre.
    @State private var pos: CGFloat = 0
    @State private var drag: CGFloat = 0        // in-flight drag, in index units
    @State private var started = false
    @State private var settleTask: Task<Void, Never>?

    private let anglePerItem: Double = 20        // degrees between adjacent covers on the sphere
    private var albums: [Album] { state.visibleAlbums }
    /// Guarded so a transient non-finite `pos`/`drag` (e.g. a 0-height geometry making `ppi` 0 →
    /// division by zero during a re-layout) can never reach `Int(_:)`, which traps on NaN/infinity.
    private var live: CGFloat { let v = pos + drag; return v.isFinite ? v : 0 }
    private var focusIndex: Int { Int(live.rounded()) }
    private var centered: Album? { albums.indices.contains(focusIndex) ? albums[focusIndex] : nil }
    /// The album whose track is in the player — it gets the Mac's light under its cover.
    private var playingID: UUID? { player.playingAlbumID(fallback: state.nowPlayingAlbumID) }

    var body: some View {
        // Capped: a dense row / fixed layout that breaks past this text size.
        wheelBody.dynamicTypeSize(...DynamicTypeSize.accessibility1)
    }

    @ViewBuilder private var wheelBody: some View {
        content
            // A new filter is a new list: start it from the top, like the first open. Without this
            // `pos` kept the old list's index (e.g. #40 of All → Imported has 5) and every cover was
            // laid out off-screen until a drag pulled the wheel back into range.
            .onChange(of: state.filter) { _, _ in
                settleTask?.cancel()
                drag = 0
                pos = startPos
                commitFront(startPos)
            }
            // A new order is a new list too (the Sort menu).
            .onChange(of: state.sort) { _, _ in
                settleTask?.cancel()
                drag = 0
                pos = startPos
                commitFront(startPos)
            }
            // Something else moved the front album (the Stack style, a sync): follow it, so the
            // album you're on stays the album you're on across styles.
            .onChange(of: state.front) { _, f in
                guard settleTask?.isCancelled ?? true, drag == 0, abs(CGFloat(f) - pos) > 0.5 else { return }
                pos = CGFloat(f)
            }
            // A light tick each time the finger brings a new album to the centre (not during the
            // glide after release, which would rattle).
            .onChange(of: focusIndex) { _, _ in if drag != 0 { Haptics.selection() } }
            // The list shrank under us (sync, delete, un-favourite) — keep the focus on a real cover.
            .onChange(of: albums.count) { _, n in
                let maxIndex = CGFloat(max(0, n - 1))
                if pos > maxIndex { settleTask?.cancel(); drag = 0; pos = maxIndex }
            }
    }

    /// Open a few covers in so the wheel shows albums above *and* below the focus.
    private var startPos: CGFloat { albums.count > 3 ? CGFloat(min(3, albums.count - 1)) : 0 }

    @ViewBuilder private var content: some View {
        if albums.isEmpty {
            emptyState
        } else {
            // Portrait: the vertical cover wheel. Landscape (horizontal): the same
            // fanned "record crate" the Mac shows on its main screen — a wide shelf of
            // covers receding to the right beside a Now Spinning panel.
            GeometryReader { geo in
                Group {
                    // Landscape disabled for now
                    if LandscapeLayouts.enabled && geo.size.width > geo.size.height && vSize == .compact {
                        // Deck on the left, a dedicated info column on the right — the fan
                        // spans only the space it's given, so the carousel shrinks to make
                        // room and the title/artist read cleanly off the artwork.
                        HStack(spacing: Space.s5) {
                            CrateView()
                                .frame(maxWidth: .infinity, maxHeight: .infinity)
                            landscapeInfo
                                .frame(width: min(300, geo.size.width * 0.30))
                        }
                        .padding(.trailing, Space.s6)
                        // Lift the shelf above the native mini-player accessory so the covers
                        // sit higher and don't crowd the player bar. Offset (not padding) so the
                        // covers keep their full size — padding would shrink the deck's height.
                        .offset(y: -6)
                    } else if state.crateStyle == .stack {
                        StackCrate(coverNS: coverNS)
                    } else {
                        wheel
                    }
                }
                .frame(width: geo.size.width, height: geo.size.height)
            }
            // Prefetch the album the wheel settles on, so tapping it opens instantly. `.task(id:)`
            // cancels while you scroll; the short sleep debounces to a stable centre.
            .task(id: centered?.id) {
                try? await Task.sleep(nanoseconds: 350_000_000)
                if !Task.isCancelled { state.prefetchAlbumPage(centered) }
            }
        }
    }

    /// Friendly first-run state: nothing in the library yet. Invites the user to log in to
    /// Bandcamp (or, once connected, explains that their collection will show up here).
    private var emptyState: some View {
        VStack(spacing: Space.s4) {
            Spacer()
            Image(systemName: state.isConnected ? "square.stack" : "square.grid.2x2")
                .scaledFont(46, weight: .light)
                .foregroundStyle(p.muted2)
            VStack(spacing: Space.s2) {
                Text(state.isConnected ? "No music yet" : "Your library lives here")
                    .scaledFont(22, weight: .bold).kerning(-0.4)
                    .foregroundStyle(p.text)
                Text(state.isConnected
                     ? "Albums from your Bandcamp collection will appear here once they sync."
                     : "Log in to Bandcamp to bring in the music you own.")
                    .scaledFont(15)
                    .foregroundStyle(p.muted)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.horizontal, Space.s6)
            if !state.isConnected {
                Button { state.connect() } label: {
                    Text("Log in to Bandcamp")
                        .scaledFont(16, weight: .semibold)
                        .foregroundStyle(p.accentInk)
                        .padding(.horizontal, Space.s6)
                        .padding(.vertical, Space.s3)
                        .background(Capsule().fill(p.accent))
                }
                .buttonStyle(.plain)
                .padding(.top, Space.s2)
            }
            Spacer()
            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    /// Info column for the crate's front album, shown to the right of the landscape shelf.
    /// The fanned deck has no side panel of its own, so this gives the title/artist their
    /// own space (off the artwork) instead of floating over the front cover.
    private var landscapeInfo: some View {
        let album = state.current
        return VStack(alignment: .leading, spacing: Space.s2) {
            Text("IN THE CRATE").scaledFont(11).kerning(1)
                .foregroundStyle(p.muted2)
                .padding(.bottom, Space.s2)
            Text(album.title).scaledFont(24, weight: .bold).kerning(-0.4)
                .lineLimit(3).foregroundStyle(p.text)
            Text(album.year.isEmpty ? album.artist : "\(album.artist) · \(album.year)")
                .scaledFont(15)
                .lineLimit(2).foregroundStyle(p.muted)

            // Format / genre pills.
            HStack(spacing: Space.s2) {
                if album.lossless { Pill(text: "LOSSLESS", filled: true) }
                Pill(text: album.format)
                if let g = album.genre?.split(separator: ",").first.map(String.init) {
                    Pill(text: g.trimmingCharacters(in: .whitespaces))
                }
            }
            .padding(.top, Space.s3)
            if let pre = album.preorder { preorderPill(pre).padding(.top, Space.s2) }

            // Play / shuffle / favourite.
            HStack(spacing: Space.s3) {
                CratePlayButton(album: album, compact: true)

                infoIcon("shuffle") { player.shuffle = true; state.play(album, on: player) }
                infoIcon(album.isFavourite ? "heart.fill" : "heart") { state.toggleFavourite(album.id) }
            }
            .padding(.top, Space.s4)

            Spacer(minLength: 0)
        }
        // Top-align with the covers rather than centring in the tall column.
        .padding(.top, Space.s6)
        .frame(maxWidth: .infinity, alignment: .leading)
        .animation(.easeOut(duration: 0.2), value: album.id)
    }

    /// "Out 6 Nov" for a pre-order — only its singles are out, so it isn't a full album yet.
    private func preorderPill(_ pre: Preorder) -> some View {
        Label("Pre-order · Out \(pre.shortDate)", systemImage: "clock.fill")
            .scaledFont(11, weight: .bold)
            .labelStyle(.titleAndIcon)
            .foregroundStyle(p.text)
            .padding(.horizontal, 10).padding(.vertical, 4)
            .background(Capsule().fill(p.accent.opacity(0.18)))
            .overlay(Capsule().strokeBorder(p.accent.opacity(0.45), lineWidth: 1))
            .accessibilityLabel("Pre-order, out \(pre.countdown)")
    }

    /// Small circular control used in the landscape info column.
    private func infoIcon(_ system: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: system).scaledFont(15, weight: .medium)
                .foregroundStyle(p.text)
                .contentTransition(.symbolEffect(.replace))
                .frame(width: 38, height: 38)
                .background(Circle().fill(p.text.opacity(0.08)))
                .contentShape(Rectangle().inset(by: -3))   // 44 pt touch target
        }
        .buttonStyle(.soft(press: Press.small))
        .symbolButtonAccessibility(system)
    }

    private var wheel: some View {
        VStack(spacing: 0) {
            if let album = centered {
                // Follows the wheel live (it reads the in-flight position): a quick, light
                // crossfade per album so a fast drag doesn't flicker.
                ZStack {
                    VStack(spacing: 2) {
                        Text(album.title).scaledFont(18, weight: .bold).kerning(-0.3)
                            .lineLimit(1).foregroundStyle(p.text)
                        Text(album.artist).scaledFont(14)
                            .lineLimit(1).foregroundStyle(p.muted)
                        if let pre = album.preorder { preorderPill(pre).padding(.top, 4) }
                    }
                    .id(album.id)
                    .transition(.opacity.combined(with: .offset(y: 3)))
                }
                .frame(maxWidth: .infinity)
                .padding(.horizontal, Space.s5)
                .padding(.top, Space.s3)
                .padding(.bottom, Space.s2)
                .animation(.easeOut(duration: 0.16), value: album.id)
            }
            // The cover wheel fills the rest, as before the redesign: no Play / Shuffle /
            // Favourite row under it (tap the cover for the album, long-press for its menu).
            wheelArea
        }
    }

    private var wheelArea: some View {
        Group {
            GeometryReader { geo in
                // Sphere: covers scale by cos(θ) so they shrink toward the poles, and sit at
                // y = R·sinθ so they bunch together near the top/bottom (sinθ flattens) while
                // shrinking — the big centre cover with small covers stacking away from it.
                let big = min(geo.size.width * 0.68, geo.size.height * 0.52)
                let radius = big * 1.15
                let ppi = max(1, big * 0.7)                      // drag pixels per index step (never 0 → no ÷0)
                ZStack {
                    ForEach(visibleIndices(count: albums.count), id: \.self) { i in
                        let rel = Double(i) - Double(live)
                        let angle = rel * anglePerItem
                        let rad = angle * .pi / 180
                        let s = cos(rad)                          // sphere size falloff
                        cover(albums[i], side: big, focused: i == focusIndex)
                            // Flatten each cover to one GPU layer first, so the scale/3D/opacity
                            // below composite in a single pass instead of re-blending sub-layers.
                            .compositingGroup()
                            // Width shrinks by cosθ; height by cos²θ so covers flatten into
                            // thin ellipses toward the poles instead of overlapping as cards.
                            .scaleEffect(x: max(0.05, s), y: max(0.02, s * s))
                            .rotation3DEffect(.degrees(angle * 0.35), axis: (x: 1, y: 0, z: 0),
                                              anchor: .center, perspective: 0.5)
                            .opacity(min(1, s * 1.6 + 0.08))
                            // Shallow depth-of-field: covers soften as they recede toward the
                            // top/bottom ends; the centred one (rel≈0) stays crisp.
                            .blur(radius: CGFloat(min(1.6, abs(rel) * 0.6)))
                            .offset(y: radius * sin(rad))
                            .zIndex(-abs(rel))
                    }
                    // Fixed, invisible marker of where the centred cover rests: the cover that
                    // flies into the album page starts here. Off the moving covers, so reporting
                    // it doesn't touch them mid-scroll.
                    if coverNS != nil, let centered {
                        Color.clear.frame(width: big, height: big)
                            .allowsHitTesting(false)
                            .albumMorphSource(centered.id, scope: .library, morph: state.albumMorph, corner: 14,
                                               shadowOpacity: 0.55, radius: 20, y: 12)
                    }
                }
                // The pull moves the whole wheel down, like a scroll view's overscroll.
                .offset(y: pull.shown)
                .frame(width: geo.size.width, height: geo.size.height)
                .clipped()                       // keep the column inside the wheel area
                // At the first album the space above the centred cover is empty: the pull's ring
                // and words appear there, riding down a little with it.
                .overlay(alignment: .top) {
                    CratePullIndicator(pull: pull)
                        .padding(.top, Space.s3)
                        .offset(y: pull.shown * 0.35)
                }
                .contentShape(Rectangle())
                // VoiceOver: the wheel is ONE adjustable element — the centred album is read out,
                // swipe up/down moves one cover, double-tap opens it, and the rotor's actions play
                // or like it. (Before, each cover was an unlabelled "Button" and only the ~10 near
                // the start were ever reachable.)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(centered.map { "\($0.title), \($0.artist)" } ?? "Library")
                .accessibilityValue(albums.isEmpty ? "" : "\(focusIndex + 1) of \(albums.count)")
                .accessibilityHint("Swipe up or down to browse your albums.")
                .accessibilityAddTraits(.isButton)
                .accessibilityAdjustableAction { direction in
                    let target = min(max(0, CGFloat(focusIndex) + (direction == .increment ? 1 : -1)),
                                     CGFloat(max(0, albums.count - 1)))
                    settleTask?.cancel()
                    startSettle(to: target, velocity: 0)
                }
                .accessibilityAction { if let centered { state.openAlbumFromCover(centered.id) } }
                .accessibilityAction(named: "Play") { if let centered { state.play(centered, on: player) } }
                .accessibilityAction(named: centered?.isFavourite == true ? "Unlike" : "Like") {
                    if let centered { state.toggleFavourite(centered.id) }
                }
                // High-priority so a drag (finger movement) is claimed by the wheel and the
                // cover's tap is cancelled — a scroll never opens an album. A pure tap (no
                // movement past the threshold) still falls through to the cover Button.
                .highPriorityGesture(
                    DragGesture(minimumDistance: 10)
                        .onChanged { v in
                            settleTask?.cancel()
                            let raw = pos - v.translation.height / ppi
                            let last = CGFloat(max(0, albums.count - 1))
                            if raw < 0 {
                                // Past the first album: the wheel stays on it and the over-drag
                                // becomes the pull to sync (rubber-banded, so covers never shrink away).
                                drag = -pos
                                pull.drag(over: -raw * ppi, dim: geo.size.height, connected: state.isConnected)
                            } else if raw > last {
                                // Past the last: just a rubber band.
                                drag = last + CratePull.rubber((raw - last) * ppi, dim: geo.size.height) / ppi - pos
                            } else {
                                drag = raw - pos
                                if pull.phase == .pulling {
                                    pull.drag(over: 0, dim: geo.size.height, connected: state.isConnected)
                                }
                            }
                        }
                        .onEnded { v in
                            if pull.phase == .pulling {
                                drag = 0
                                pos = 0
                                pull.release(velocity: v.velocity.height, dim: geo.size.height, state: state)
                                commitFront(0)
                                return
                            }
                            let landed = pos + drag
                            drag = 0
                            pos = landed
                            let extra = -(v.predictedEndTranslation.height - v.translation.height) / ppi
                            let target = min(max(0, (landed + extra).rounded()), CGFloat(max(0, albums.count - 1)))
                            startSettle(to: target, velocity: extra * 6)
                        }
                )
                .onAppear {
                    if !started {
                        started = true
                        // Back on the album you were on (the Stack style), else a few in.
                        pos = state.front > 0 && state.front < albums.count ? CGFloat(state.front) : startPos
                        // Test hook: YOIN_WHEEL_REPRO=imported scrolls deep, then switches filter.
                        if let f = ProcessInfo.processInfo.environment["YOIN_WHEEL_REPRO"] {
                            pos = CGFloat(max(0, albums.count - 1))
                            DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
                                state.filter = f == "imported" ? .imported : .favourites
                            }
                        }
                    }
                }
            }
        }
    }

    /// Indices whose covers are within the visible half-cylinder (|angle| < 90°).
    private func visibleIndices(count: Int) -> [Int] {
        guard count > 0 else { return [] }
        let span = Int((90.0 / anglePerItem).rounded(.up)) + 1
        // Clamp the focus into range: `pos` can be stale relative to the current album count
        // (a filter change, a re-layout on rotation / when a cover presents), and an out-of-range
        // focus makes `lo > hi` → `Array(lo...hi)` traps with an invalid range. This was the crash
        // wrongly blamed on opening the map (the map present just re-lays-out the library).
        let focus = min(max(0, focusIndexApprox()), count - 1)
        let lo = max(0, focus - span)
        let hi = min(count - 1, focus + span)
        guard lo <= hi else { return [] }
        return Array(lo...hi)
    }
    private func focusIndexApprox() -> Int { Int(live.rounded()) }

    /// Per-frame spring settle. Driving `pos` frame-by-frame (rather than one `withAnimation`)
    /// keeps `zIndex` correct throughout — otherwise SwiftUI applies the target's z-order at the
    /// start of the animation and the landed cover pops on top while it's still sliding in.
    private func startSettle(to target: CGFloat, velocity: CGFloat) {
        settleTask?.cancel()
        let maxIndex = CGFloat(max(0, albums.count - 1))
        // Reduce Motion: snap straight to the landed cover instead of a momentum glide/overshoot.
        if reduceMotion {
            pos = min(max(0, target), maxIndex)
            commitFront(pos)
            return
        }
        settleTask = Task { @MainActor in
            var p = pos
            var v = velocity
            let stiffness: CGFloat = 130    // ω₀ ≈ 11.4 rad/s → ~0.55s settle
            let damping: CGFloat = 17       // ζ ≈ 0.75 → loose, a touch of glide
            let dt: CGFloat = 1.0 / 120.0
            while !Task.isCancelled {
                v += (-stiffness * (p - target) - damping * v) * dt
                p = min(max(0, p + v * dt), maxIndex)
                pos = p
                if abs(p - target) < 0.001 && abs(v) < 0.02 { break }
                try? await Task.sleep(nanoseconds: 8_000_000)
            }
            if !Task.isCancelled {
                pos = target
                settleTask = nil
                commitFront(target)
            }
        }
    }

    /// The landed album becomes the Library's front album (shared with the Stack).
    private func commitFront(_ at: CGFloat) {
        let n = albums.count
        guard n > 0, at.isFinite else { return }
        let i = min(max(0, Int(at.rounded())), n - 1)
        if state.front != i { state.front = i }
    }

    private func cover(_ album: Album, side: CGFloat, focused: Bool) -> some View {
        Button {
            // The centred cover is the page's zoom source; one tapped off-centre opens with a push.
            if focused { state.openAlbumFromCover(album.id) } else { state.openedAlbumID = album.id }
        } label: {
            AlbumArt(album: album, corner: 14)
                .frame(width: side, height: side)
                // Its copy is flying to (or from) the album page.
                .opacity(focused && album.id == hiddenCoverID ? 0 : 1)
                .modifier(PlayingCoverMark(active: album.id == playingID, side: side))
                // Only the focused cover casts a (blurred, expensive) shadow — the squished
                // off-centre covers are mostly hidden behind it, so skip theirs entirely.
                .shadow(color: .black.opacity(focused ? 0.55 : 0), radius: focused ? 20 : 0,
                        y: focused ? 12 : 0)
                .overlay(alignment: .bottomTrailing) {
                    // Only on the focused cover — off-centre covers are foreshortened/hidden.
                    if focused {
                        let owners = state.owners(of: album)
                        if !owners.isEmpty { OwnersMacaron(friends: owners, size: 39).padding(Space.s3) }
                    }
                }
        }
        .buttonStyle(.plain)
        // Native long-press menu, only on the focused (centred) cover.
        .nativeContextMenu { focused ? albumMenuItems(for: album, state: state, player: player) : [] }
    }
}
#endif
