import SwiftUI
import AppKit
import CabinCore

/// A long-running thing the user started (a Bandcamp sync, an import, sending albums to iPhone),
/// shown as a ring of album covers orbiting the status while it runs. Started from the crate, the
/// covers on screen lift off into the ring and fly back into place at the end; elsewhere the ring
/// fades in and gathers into the middle when it's done.
/// Clicking it (or Esc) sends the work to the background; the result then arrives as a notice.
struct CoverActivity: Equatable {
    enum Kind { case bandcampSync, importing, sending }

    let id = UUID()
    let kind: Kind
    let startedAt = Date()
    /// Albums this activity is about (imported / sent), in arrival order; they lead the ring.
    var albumIDs: [UUID] = []
    /// Items still running / finished OK / failed (imports and sends run several at once).
    var inFlight = 0
    var succeeded = 0
    var failedCount = 0
    /// Set once the work is over and the result is on its way to the screen.
    var closing = false
    var result: String?
    var resultFailed = false
    var finishedAt: Date?
    /// Sent to the background by the user.
    var hidden = false
    /// The ring started from the covers on screen in the crate (they lift off and fly back).
    var fromCrate = false
    /// When the covers start flying back into the crate (crate-launched activities only).
    var returnStart: Date?

    /// Set once the overlay's copies of the crate covers have loaded on top of the originals.
    var handedOff = false

    /// The crate hides its own covers while the overlay is flying them.
    var hidesCrate: Bool { fromCrate && handedOff && !hidden }

    var title: String {
        switch kind {
        case .bandcampSync: "Syncing Bandcamp"
        case .importing:    "Importing"
        case .sending:      "Sending to iPhone"
        }
    }
}

extension AppState {
    /// Start (or join) the activity of `kind`. Returns false when another activity owns the
    /// overlay, in which case the caller keeps its usual notice.
    @discardableResult
    func beginActivity(_ kind: CoverActivity.Kind) -> Bool {
        if var a = coverActivity {
            guard a.kind == kind, !a.closing else { return false }
            a.inFlight += 1
            coverActivity = a
            return true
        }
        var a = CoverActivity(kind: kind)
        a.inFlight = 1
        // On the crate, the covers already on screen become the ring.
        if screen == .crate && !libraryCovered && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            let quads = CrateCoverSource.shared.snapshot()
            if !quads.isEmpty {
                a.fromCrate = true
                CrateCoverSource.shared.launch[a.id] = quads
            }
        }
        withAnimation(.easeOut(duration: 0.3)) { coverActivity = a }
        if a.fromCrate {
            // Give the overlay's covers a moment to decode on top of the crate's before the
            // crate hides its own (otherwise a blank square can flash in the hand-off).
            let token = a.id
            Task { @MainActor in
                try? await Task.sleep(for: .seconds(OrbitTiming.handoff))
                guard var cur = self.coverActivity, cur.id == token else { return }
                cur.handedOff = true
                self.coverActivity = cur
            }
        }
        return true
    }

    func activityAdd(_ id: UUID) {
        guard var a = coverActivity, !a.albumIDs.contains(id) else { return }
        a.albumIDs.append(id)
        coverActivity = a
    }

    /// One import/send finished. The last one closes the activity with a summary.
    func activityItemDone(success: Bool) {
        guard var a = coverActivity, !a.closing else { return }
        a.inFlight = max(0, a.inFlight - 1)
        if success { a.succeeded += 1 } else { a.failedCount += 1 }
        coverActivity = a
        guard a.inFlight == 0 else { return }
        let n = a.succeeded, total = a.succeeded + a.failedCount
        let albums = "album\(total == 1 ? "" : "s")"
        switch a.kind {
        case .importing:
            finishActivity(n == total ? "Imported \(n) \(albums)" : "Imported \(n) of \(total) \(albums)", failed: n == 0)
        case .sending:
            finishActivity(n == total ? "Sent \(n) \(albums) to iPhone" : "Sent \(n) of \(total) \(albums) to iPhone", failed: n == 0)
        case .bandcampSync:
            finishActivity("Synced", failed: n == 0)
        }
    }

    /// Show `message` as the result, then close. The ring always gets a moment on screen, so a
    /// quick import doesn't just flash. A crate-launched ring flies its covers back into the
    /// crate (which may have changed meanwhile: a new import lands in front).
    func finishActivity(_ message: String, failed: Bool = false) {
        guard var a = coverActivity else { showNotice(message); return }
        if a.hidden { endActivity(); showNotice(message); return }
        a.closing = true
        coverActivity = a
        let token = a.id
        let wait = max(0, (a.fromCrate ? OrbitTiming.minimum : 1.8) - Date().timeIntervalSince(a.startedAt))
        Task { @MainActor in
            if wait > 0 { try? await Task.sleep(for: .seconds(wait)) }
            guard var cur = self.coverActivity, cur.id == token else { return }
            if cur.hidden { self.endActivity(); self.showNotice(message); return }
            cur.result = message
            cur.resultFailed = failed
            cur.finishedAt = Date()
            withAnimation(.easeInOut(duration: 0.35)) { self.coverActivity = cur }
            if cur.fromCrate {
                try? await Task.sleep(for: .seconds(OrbitTiming.returnBeat(failed: failed)))
                guard var back = self.coverActivity, back.id == token, !back.hidden else { return }
                // Where the covers go now — read at this moment, after the crate settled.
                let landing = self.screen == .crate && !self.libraryCovered ? CrateCoverSource.shared.snapshot() : []
                CrateCoverSource.shared.landing[token] = landing
                back.returnStart = Date()
                self.coverActivity = back
                try? await Task.sleep(for: .seconds(OrbitTiming.landed(covers: landing.count)))
                // Landed: the crate shows its own covers again underneath, then the copies dissolve.
                guard var home = self.coverActivity, home.id == token, !home.hidden else { return }
                home.handedOff = false
                self.coverActivity = home
                try? await Task.sleep(for: .seconds(OrbitTiming.settle + 0.05))
            } else {
                try? await Task.sleep(for: .seconds(failed ? 2.6 : 1.8))
            }
            if self.coverActivity?.id == token { self.endActivity(animated: !cur.fromCrate) }
        }
    }

    private func endActivity(animated: Bool = true) {
        if let id = coverActivity?.id { CrateCoverSource.shared.clear(id) }
        if animated { withAnimation(.easeOut(duration: 0.35)) { coverActivity = nil } } else { coverActivity = nil }
    }

    func hideActivity() {
        guard var a = coverActivity else { return }
        // Already showing its result: just close.
        if a.result != nil { endActivity(); return }
        a.hidden = true
        withAnimation(.easeOut(duration: 0.25)) { coverActivity = a }
    }

    /// QA hook: CABIN_ACTIVITY=sync|import|send plays the overlay with made-up progress.
    func runActivityDemoIfRequested() {
        guard let k = ProcessInfo.processInfo.environment["CABIN_ACTIVITY"] else { return }
        let kind: CoverActivity.Kind = k == "import" ? .importing : k == "send" ? .sending : .bandcampSync
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(Double(ProcessInfo.processInfo.environment["CABIN_ACTIVITY_DELAY"] ?? "") ?? 1.5))
            switch kind {
            case .bandcampSync:
                guard self.beginActivity(.bandcampSync) else { return }
                QAFrameMeter.start("sync")
                self.syncTotal = self.albums.count
                for i in stride(from: 0, through: self.albums.count, by: max(1, self.albums.count / 20)) {
                    self.syncLoaded = i
                    try? await Task.sleep(for: .milliseconds(220))
                }
                self.finishActivity("Synced \(self.albums.count) albums from Bandcamp")
                if QAFrameMeter.enabled {
                    try? await Task.sleep(for: .seconds(3))   // include the flight home
                    QAFrameMeter.stop()
                }
            case .importing, .sending:
                let picks = Array(self.albums.shuffled().prefix(3))
                for a in picks { self.beginActivity(kind); self.activityAdd(a.id) }
                for _ in picks {
                    try? await Task.sleep(for: .seconds(1.4))
                    self.activityItemDone(success: true)
                }
            }
        }
    }
}

// MARK: - Timing

enum OrbitTiming {
    /// Copies of the crate covers fade in over the untouched originals, then the crate hides.
    /// Nothing else changes on screen until this is over.
    static let handoff = 0.2
    /// Lift-off from the crate into the ring (after the hand-off), the focused cover first.
    static let flight = 1.15, flightStagger = 0.045
    /// The rest of the ring joins once the crate's covers are well on their way.
    static let joinDelay = 0.6, joinStagger = 0.04
    /// The flight home.
    static let homeward = 1.1, homeStagger = 0.03
    /// The copies dissolve into the crate's own covers once they've landed on them.
    static let settle = 0.22
    /// A crate-launched ring stays at least this long, so lift-off always completes.
    static let minimum = 2.6
    /// How long the result reads before the covers head home.
    static func returnBeat(failed: Bool) -> Double { failed ? 1.7 : 0.9 }
    /// From the start of the flight home until the last of `covers` has landed.
    static func landed(covers: Int) -> Double { homeward + homeStagger * Double(max(0, min(16, covers) - 1)) }
}

// MARK: - Crate cover positions

/// One cover as it sits on screen in the crate: its four corners (top-left, top-right,
/// bottom-right, bottom-left) in the root coordinate space.
struct CoverQuad {
    let album: Album
    let corners: [CGPoint]
    /// Draw order (higher = in front).
    let depth: Double
    /// 0 = the focused cover, growing outward.
    let rank: Double
    /// Stack only: the spine along the sleeve's top edge (same corner order).
    var spine: [CGPoint]? = nil
    /// How much the crate darkens this sleeve, so the overlay's copy matches the original.
    var shade: Double = 0
    /// The sleeve exactly as its deck draws it (finish, ring wear, light, shadow, playing mark),
    /// `sleeveSide` points square before projection: a zoom's flying cover turns into it.
    var sleeve: AnyView? = nil
    var sleeveSide: CGFloat = 1
    /// Its corner radius, as a fraction of its side.
    var corner: CGFloat = 0.01
    var opacity: Double = 1
}

/// Where the crate's covers are on screen. The visible deck (Ring or Stack) registers a closure
/// that reports them; the activity overlay snapshots it when it starts and when it finishes.
@MainActor
final class CrateCoverSource {
    static let shared = CrateCoverSource()
    /// Named coordinate space on RootView's root stack, shared by the decks and the overlay.
    static let space = "cabin.root"

    private struct Deck {
        let id: UUID
        let wear: ((Album) -> Double)?
        let quads: () -> [CoverQuad]
    }
    /// Every deck on screen, newest last. While the window's layout changes, the old and the new
    /// deck overlap (and their appear / disappear can arrive in either order), so one leaving must
    /// never take the other's registration with it.
    private var decks: [Deck] = []
    /// The deck's sleeve ring wear per album (Ring with Listening marks on); nil = plain covers.
    var wear: ((Album) -> Double)? { decks.last?.wear }
    var launch: [UUID: [CoverQuad]] = [:]
    var landing: [UUID: [CoverQuad]] = [:]

    func register(_ id: UUID, wear: ((Album) -> Double)? = nil, _ p: @escaping () -> [CoverQuad]) {
        decks.removeAll { $0.id == id }
        decks.append(Deck(id: id, wear: wear, quads: p))
    }
    func unregister(_ id: UUID) { decks.removeAll { $0.id == id } }
    func snapshot() -> [CoverQuad] {
        for d in decks.reversed() {
            let q = d.quads()
            if !q.isEmpty { return q }
        }
        return []
    }
    func clear(_ activity: UUID) { launch[activity] = nil; landing[activity] = nil }
}

/// Small reference box a deck keeps its root-space frame in (no re-render on change).
final class DeckFrameBox {
    var frame: CGRect?
}

// MARK: - Overlay

struct CoverActivityOverlay: View {
    let activity: CoverActivity
    @EnvironmentObject var state: AppState
    @EnvironmentObject var progress: SyncProgress
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let pool = coverPool
        let launch = activity.fromCrate ? CrateCoverSource.shared.launch[activity.id] ?? [] : []
        let landing = activity.returnStart != nil ? CrateCoverSource.shared.landing[activity.id] ?? [] : []
        // Built once per update, not per frame: only its opacity follows the clock.
        let caption = self.caption
        let wear = sleeveWear(pool + launch.map(\.album) + landing.map(\.album))
        GeometryReader { geo in
            let origin = geo.frame(in: .named(CrateCoverSource.space)).origin
            TimelineView(.animation) { tl in
                let level = backdrop(at: tl.date)
                let words = captionLevel(at: tl.date)
                ZStack {
                    // Plain black, not a material: a live full-window blur under moving covers
                    // halved the frame rate, and barely showed through this much black.
                    Color.black.opacity(0.94 * level)
                    CoverOrbit(albums: pool, launch: launch, landing: landing, origin: origin, size: geo.size,
                               startedAt: activity.startedAt, finishedAt: activity.finishedAt,
                               returnStart: activity.returnStart, fromCrate: activity.fromCrate,
                               wear: wear, now: tl.date, reduceMotion: reduceMotion)
                        .allowsHitTesting(false)
                    caption.opacity(words)
                    if activity.result == nil {
                        Text("Click anywhere to keep working — it carries on in the background")
                            .font(.uiSubheadline).foregroundStyle(.white.opacity(0.35))
                            .padding(.bottom, Space.s6)
                            .frame(maxHeight: .infinity, alignment: .bottom)
                            .opacity(words)
                            .transition(.opacity)
                    }
                }
            }
        }
        .contentShape(Rectangle())
        .onTapGesture { state.hideActivity() }
        .background {
            Button("") { state.hideActivity() }.keyboardShortcut(.cancelAction).hidden()
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(activity.result ?? activity.title)
        .accessibilityValue(activity.result == nil ? detail : "")
        .accessibilityAddTraits(.updatesFrequently)
        .accessibilityAction(named: "Hide") { state.hideActivity() }
    }

    /// The dark backdrop. A crate-launched ring leaves the window alone until its copies sit on the
    /// crate's covers, then dims it as they lift off and brightens it as they fly home. Otherwise
    /// the overlay's own transition fades it.
    private func backdrop(at now: Date) -> Double {
        guard activity.fromCrate else { return 1 }
        let t = now.timeIntervalSince(activity.startedAt) - OrbitTiming.handoff
        let back = activity.returnStart.map { CoverOrbit.smooth(now.timeIntervalSince($0) / (OrbitTiming.homeward * 0.9)) } ?? 0
        return CoverOrbit.smooth(t / 0.75) * (1 - back)
    }

    /// The status text: in once the covers have cleared the middle, out before they come back.
    private func captionLevel(at now: Date) -> Double {
        guard activity.fromCrate else { return 1 }
        let t = now.timeIntervalSince(activity.startedAt) - OrbitTiming.handoff
        let back = activity.returnStart.map { CoverOrbit.smooth(now.timeIntervalSince($0) / 0.3) } ?? 0
        return CoverOrbit.smooth((t - 0.7) / 0.4) * (1 - back)
    }

    private var caption: some View {
        VStack(spacing: Space.s2) {
            if let result = activity.result {
                // Away from the crate, the ring gathers into the albums that just arrived.
                let landed = activity.resultFailed || activity.fromCrate ? [] : Array(ownAlbums.suffix(3))
                if landed.isEmpty {
                    Image(systemName: activity.resultFailed ? "exclamationmark.circle" : "checkmark.circle.fill")
                        .font(.system(size: 30, weight: .semibold))
                        .foregroundStyle(.white)
                        .transition(.scale(scale: 0.6).combined(with: .opacity))
                } else {
                    ZStack {
                        ForEach(Array(landed.enumerated()), id: \.element.id) { i, a in
                            let off = Double(i) - Double(landed.count - 1) / 2
                            AlbumArt(album: a, corner: 4)
                                .frame(width: 84, height: 84)
                                .shadow(color: .black.opacity(0.5), radius: 10, y: 5)
                                .rotationEffect(.degrees(off * 9), anchor: .bottom)
                                .offset(x: CGFloat(off) * 30, y: CGFloat(abs(off)) * 4)
                        }
                    }
                    .padding(.bottom, Space.s3)
                    .transition(.scale(scale: 0.3).combined(with: .opacity))
                }
                Text(result)
                    .font(.uiTitle2.weight(.semibold)).kerning(-0.2)
                    .foregroundStyle(.white)
                    .multilineTextAlignment(.center)
                    .transition(.blurReplace)
            } else {
                Text(activity.title)
                    .font(.uiTitle2.weight(.semibold)).kerning(-0.2)
                    .foregroundStyle(.white)
                    .transition(.blurReplace)
                Text(detail)
                    .font(.uiCallout).foregroundStyle(.white.opacity(0.55))
                    .contentTransition(.numericText())
                    .animation(.easeOut(duration: 0.2), value: detail)
            }
        }
        .frame(maxWidth: 260)
        .animation(.easeInOut(duration: 0.35), value: activity.result)
    }

    private var detail: String {
        switch activity.kind {
        case .bandcampSync:
            if progress.total > 0 { return "\(min(progress.loaded, progress.total)) of \(progress.total) albums" }
            return progress.loaded > 0 ? "\(progress.loaded) albums" : "Connecting…"
        case .importing, .sending:
            let done = activity.succeeded + activity.failedCount
            let total = done + activity.inFlight
            if total <= 1 { return latestTitle ?? (activity.kind == .importing ? "Reading files…" : "Uploading…") }
            return "\(done) of \(total) albums"
        }
    }

    /// Ring wear for every cover the orbit may draw, so sleeves keep their listening marks
    /// in flight instead of gaining them as they land. Empty unless the crate shows marks.
    private func sleeveWear(_ albums: [Album]) -> [UUID: Double] {
        guard let wearOf = CrateCoverSource.shared.wear else { return [:] }
        var out: [UUID: Double] = [:]
        for a in albums where out[a.id] == nil { out[a.id] = wearOf(a) }
        return out.filter { $0.value > 0 }
    }

    private var ownAlbums: [Album] {
        activity.albumIDs.compactMap { id in state.albums.first { $0.id == id } }
    }

    /// The album most recently added — named while a single import/send runs.
    private var latestTitle: String? {
        guard let id = activity.albumIDs.last, let a = state.albums.first(where: { $0.id == id }) else { return nil }
        return a.title
    }

    /// The covers on the ring: this activity's own albums first, topped up with covers from the
    /// library (Bandcamp ones for a sync) so the ring is never sparse. Stable per activity.
    private var coverPool: [Album] {
        let own = ownAlbums
        let hasArt: (Album) -> Bool = { $0.artworkURL != nil || $0.artworkData != nil }
        var rest = state.albums.filter { hasArt($0) && !activity.albumIDs.contains($0.id) }
        if activity.kind == .bandcampSync { rest = rest.filter { $0.source == .bandcamp } }
        var rng = SeededRandom(seed: UInt64(truncatingIfNeeded: activity.id.hashValue))
        rest.shuffle(using: &rng)
        return own + rest.prefix(max(0, 24 - own.count))
    }
}

// MARK: - Orbit

/// Covers orbiting a centre point, each tumbling in 3D and dragging a short motion trail. They
/// bunch and spread as they go round, fade in, live for a lap or so, and give way to the next
/// cover in the pool.
///
/// Every cover is drawn from its four on-screen corners (a projective map of a flat square), so a
/// cover can morph continuously between its perspective shape in the crate and its tumbling pose
/// on the ring: `launch` covers lift off from the crate, and from `returnStart` each slot flies to
/// a `landing` cover (cross-fading to that album if it changed). Without a landing the ring
/// gathers into the centre and fades.
struct CoverOrbit: View {
    let albums: [Album]
    let launch: [CoverQuad]
    let landing: [CoverQuad]
    /// The overlay's origin in the root space (quads are root-space).
    let origin: CGPoint
    let size: CGSize
    let startedAt: Date
    let finishedAt: Date?
    let returnStart: Date?
    let fromCrate: Bool
    /// Ring wear per album (absent = none), matching the crate's sleeves.
    let wear: [UUID: Double]
    let now: Date
    let reduceMotion: Bool

    private static let life = 3.4          // seconds a cover stays on the ring
    private static let speed = 0.75        // radians per second round the ring
    private static let renderSide: CGFloat = 160

    private struct Geo { let center: CGPoint; let radius: Double; let cover: CGFloat; let slots: Int }

    var body: some View {
        let side = min(size.width, size.height)
        let g = Geo(center: CGPoint(x: size.width / 2, y: size.height / 2),
                    radius: Double(side) * 0.3, cover: max(32, side * 0.11),
                    slots: max(12, min(16, launch.count)))
        let t = now.timeIntervalSince(startedAt)
        let lift = assign(launch, at: OrbitTiming.handoff + OrbitTiming.flight, g)
        let home = returnStart.map { assign(landing, at: $0.timeIntervalSince(startedAt), g) } ?? [:]
        // Landed copies dissolve into the crate's own covers, shown again underneath.
        let settled = returnStart.map {
            Self.smooth((now.timeIntervalSince($0) - OrbitTiming.landed(covers: landing.count) - 0.04) / (OrbitTiming.settle - 0.04))
        } ?? 0
        return ZStack(alignment: .topLeading) {
            ForEach(0..<g.slots, id: \.self) { i in
                slot(i, t: t, g, lift: lift[i], home: home[i])
            }
        }
        .frame(width: size.width, height: size.height, alignment: .topLeading)
        .drawingGroup()
        // Copies arrive over, and dissolve into, the crate as one layer: faded one by one, the
        // sleeves behind would ghost through the front one.
        .opacity(launch.isEmpty ? 1 : Self.smooth((t - 0.03) / (OrbitTiming.handoff - 0.05)))
        .opacity(landing.isEmpty ? 1 : 1 - settled)
    }

    // MARK: Slot

    private typealias Seat = (quad: CoverQuad, order: Int)

    /// Where slot `i`'s cover is at time `t`, anywhere along its life: in the crate, lifting off,
    /// on the ring, or flying home. One function of time, so motion trails follow the real path.
    private struct Place { var corners: [CGPoint]; var album: Album?; var fade: Double; var f: Double; var r: Double }

    private func place(_ i: Int, t: Double, _ g: Geo, lift: Seat?, home: Seat?) -> Place {
        let back = returnStart.map { $0.timeIntervalSince(startedAt) }
        // Heading home, a slot keeps the album, size and fade it left the ring with.
        let p = pose(i, t: t, life: min(t, back ?? t), g, source: lift?.quad.album)
        let f = lift.map { liftProgress(t, order: $0.order) } ?? 1
        var tumble = tumbleAngle(i, t: t, lift: lift)
        var r = 0.0
        if let home, let back {
            r = Self.glide((t - back - Double(home.order) * OrbitTiming.homeStagger) / OrbitTiming.homeward)
            // Come out of the spin flat: settle on the nearest whole turn, so the cover never
            // folds over on itself on its way into the crate.
            let flat = 360 * ((tumbleAngle(i, t: back, lift: lift) + 40) / 360).rounded()
            tumble += (flat - tumble) * r
        }
        var corners = Self.square(center: p.center, side: p.side, tumble: tumble, axis: p.axis)
        if let lift, f < 1 { corners = Self.morph(local(lift.quad.corners), corners, f) }
        if let home, r > 0 { corners = Self.morph(corners, local(home.quad.corners), r) }
        return Place(corners: corners, album: p.album, fade: p.fade, f: f, r: r)
    }

    private func liftProgress(_ t: Double, order: Int) -> Double {
        Self.glide((t - OrbitTiming.handoff - Double(order) * OrbitTiming.flightStagger) / OrbitTiming.flight)
    }

    /// Tumble in degrees. A cover from the crate starts flat and eases into its spin as it lifts
    /// off; the others are already turning when they fade in.
    private func tumbleAngle(_ i: Int, t: Double, lift: Seat?) -> Double {
        guard !reduceMotion else { return Double(i) * 37 }
        let rate = 50 + 30 * Self.hash(i, 7)
        guard let lift else { return t * rate + Double(i) * 37 }
        let tau = t - OrbitTiming.handoff - Double(lift.order) * OrbitTiming.flightStagger
        let ramp = OrbitTiming.flight
        return tau <= 0 ? 0 : rate * (tau < ramp ? tau * tau / (2 * ramp) : tau - ramp / 2)
    }

    @ViewBuilder
    private func slot(_ i: Int, t: Double, _ g: Geo, lift: Seat?, home: Seat?) -> some View {
        let now = place(i, t: t, g, lift: lift, home: home)
        if let album = now.album {
            let r = now.r
            // Nothing to fly home to: gather into the centre and fade.
            let gatherFrom = fromCrate ? returnStart : finishedAt
            let gather = home == nil ? gatherFrom.map { Self.smooth((self.now.timeIntervalSince($0)) / 0.7) } ?? 0 : 0
            let corners = gather > 0 ? Self.scaled(now.corners, about: g.center, by: CGFloat(1 - 0.85 * gather)) : now.corners
            let appear: Double = {
                // The rest of the ring waits for the crate's covers to clear the way.
                guard lift == nil, !launch.isEmpty else { return 1 }
                return Self.smooth((t - OrbitTiming.handoff - OrbitTiming.joinDelay - Double(i) * OrbitTiming.joinStagger) / 0.5)
            }()
            let opacity = (home != nil ? now.fade + (1 - now.fade) * r : now.fade * (1 - gather)) * appear
            let swap = home.map { $0.quad.album.id != album.id } ?? false
            let x = swap ? Self.smooth(r * 1.6) : 0
            // Trails only read at ring size; a full-size cover leaving the crate has none.
            let trail = reduceMotion ? 0 : pow(now.f, 4) * pow(1 - r, 4) * (1 - gather)
            // Keep the crate's stacking order through both flights (front cover stays on top).
            let depth = home.map { $0.quad.depth } ?? lift.map { $0.quad.depth } ?? 0
            // Drawn at the size it has in the crate, so it's as sharp there as the original.
            let render = max(Self.renderSide, Self.width(lift?.quad.corners), Self.width(home?.quad.corners))

            ZStack(alignment: .topLeading) {
                if trail > 0.02 {
                    ForEach(1..<4, id: \.self) { k in
                        let past = place(i, t: t - Double(k) * 0.11, g, lift: lift, home: home)
                        cover(album, Self.shrunk(past.corners, by: 1 - 0.06 * CGFloat(k)), render: Self.renderSide, marks: false)
                            .blur(radius: CGFloat(k) * 1.4)
                            .opacity(opacity * trail * [0, 0.3, 0.16, 0.07][k])
                    }
                }
                if let lift, now.f < 0.3 { spine(lift.quad, at: corners).opacity(opacity * (1 - now.f / 0.3)) }
                cover(album, corners, render: render, crate: lift?.quad, crateLook: 1 - now.f).opacity(opacity * (1 - x))
                if let home {
                    if r > 0.7 { spine(home.quad, at: corners).opacity((r - 0.7) / 0.3) }
                    if x > 0 || r > 0 { cover(home.quad.album, corners, render: render, crate: home.quad, crateLook: r).opacity(swap ? x : r) }
                }
            }
            .zIndex(depth)
        }
    }

    /// `crateLook` (0…1) brings in the crate's own lighting.
    private func cover(_ album: Album, _ corners: [CGPoint], render: CGFloat, marks: Bool = true,
                       crate: CoverQuad? = nil, crateLook: Double = 0) -> some View {
        // A Stack sleeve keeps its square top, where the spine rides, so no notch flashes as it lifts off.
        let stack = crate?.spine != nil
        let shape = stack ? AnyShape(StackDeck.faceShape) : AnyShape(RoundedRectangle(cornerRadius: 3, style: .continuous))
        return AlbumArt(album: album, corner: stack ? 0 : 3)
            .clipShape(shape)
            .overlay {
                if marks, let w = wear[album.id] {
                    SleeveWearMarks(album: album, wear: w, side: render)
                        .clipShape(shape)
                }
            }
            .overlay {
                if let crate, crateLook > 0.01, crate.spine != nil || crate.shade > 0 {
                    Group {
                        if crate.spine != nil { StackDeck.SleeveLight(shade: crate.shade) } else { Color.black.opacity(crate.shade) }
                    }
                    .opacity(crateLook)
                    .clipShape(shape)
                }
            }
            .frame(width: render, height: render)
            .projectionEffect(Self.squareToQuad(corners, side: render))
    }

    /// The sleeve's spine, riding along the cover's top edge as it leaves or lands.
    @ViewBuilder
    private func spine(_ q: CoverQuad, at corners: [CGPoint]) -> some View {
        if let s = q.spine {
            let k = Self.width(corners) / max(1, Self.width(q.corners))
            let w = Self.width(q.corners), h = w * StackDeck.spineRatio
            let tl = CGPoint(x: corners[0].x + (s[0].x - q.corners[0].x) * k, y: corners[0].y + (s[0].y - q.corners[0].y) * k)
            let tr = CGPoint(x: corners[1].x + (s[1].x - q.corners[1].x) * k, y: corners[1].y + (s[1].y - q.corners[1].y) * k)
            SleeveSpine(album: q.album)
                .frame(width: w, height: h)
                .projectionEffect(Self.rectToQuad([tl, tr, corners[1], corners[0]], width: w, height: h))
        }
    }

    private func local(_ pts: [CGPoint]) -> [CGPoint] { pts.map { CGPoint(x: $0.x - origin.x, y: $0.y - origin.y) } }

    // MARK: Pose on the ring

    private struct Pose {
        let center: CGPoint, side: CGFloat, axis: (Double, Double, Double)
        let album: Album?, fade: Double
    }

    private func angle(_ i: Int, t: Double, slots: Int) -> Double {
        let fi = Double(i)
        let speed = reduceMotion ? 0 : Self.speed
        return fi / Double(slots) * 2 * .pi + t * speed + 0.32 * sin(t * 0.7 + fi * 2.1)
    }

    /// `t` places the slot on the ring; `life` picks its album, fade and size.
    private func pose(_ i: Int, t ringTime: Double, life t: Double, _ g: Geo, source: Album?) -> Pose {
        let fi = Double(i)
        let a = angle(i, t: ringTime, slots: g.slots)
        let r = g.radius * (1 + 0.07 * sin(ringTime * 1.1 + fi * 1.3))
        let center = CGPoint(x: g.center.x + CGFloat(cos(a) * r), y: g.center.y + CGFloat(sin(a) * r))
        let axis = (sin(fi * 1.9), cos(fi * 1.3), 0.35)

        var album: Album?
        var fade = 1.0, grow = 1.0, sizeK = 1.0
        if let source {
            // A cover from the crate stays on the ring for its first lap, then gives way.
            let hold = OrbitTiming.handoff + OrbitTiming.flight + Self.life * 0.55 + 0.22 * fi
            if t < hold || albums.isEmpty {
                album = source
                fade = albums.isEmpty ? 1 : min(1, (hold - t) / (0.18 * Self.life))
            } else {
                let phase = (t - hold) / Self.life
                let cycle = Int(phase.rounded(.down))
                let u = phase - Double(cycle)
                album = albums[((i + (cycle + 1) * 5) % albums.count + albums.count) % albums.count]
                fade = min(1, u / 0.14) * min(1, (1 - u) / 0.18)
                grow = 0.55 + 0.45 * Self.ease(min(1, u / 0.2))
                sizeK = 0.8 + 0.4 * Self.hash(i, cycle + 1)
            }
        } else if !albums.isEmpty {
            let phase = (t + fi * Self.life / Double(g.slots) * 1.7) / Self.life
            let cycle = Int(phase.rounded(.down))
            let u = phase - Double(cycle)
            album = albums[((i + cycle * 5) % albums.count + albums.count) % albums.count]
            fade = min(1, u / 0.14) * min(1, (1 - u) / 0.18) * min(1, t / 0.5)
            grow = 0.55 + 0.45 * Self.ease(min(1, u / 0.2))
            sizeK = 0.8 + 0.4 * Self.hash(i, cycle)
        }
        return Pose(center: center, side: g.cover * CGFloat(sizeK * grow), axis: axis,
                    album: album, fade: max(0, fade))
    }

    /// Give each crate cover a ring slot: the focused cover takes the one nearest it (by angle
    /// round the centre), and the rest take slots spaced evenly from there, nearest first — so the
    /// crate opens out into the whole ring instead of landing in a bunch on one side.
    private func assign(_ quads: [CoverQuad], at t: Double, _ g: Geo) -> [Int: Seat] {
        let seated = quads.sorted { $0.rank < $1.rank }.prefix(g.slots)
        guard let first = seated.first else { return [:] }
        let slotAngles = (0..<g.slots).map { angle($0, t: t, slots: g.slots) }
        func bearing(_ q: CoverQuad) -> Double {
            let c = Self.centre(local(q.corners))
            return atan2(Double(c.y - g.center.y), Double(c.x - g.center.x))
        }
        func nearest(_ slots: [Int], to a: Double) -> Int {
            slots.min { Self.angularDistance(slotAngles[$0], a) < Self.angularDistance(slotAngles[$1], a) }!
        }
        let anchor = nearest(Array(0..<g.slots), to: bearing(first))
        var free = (0..<seated.count).map { (anchor + $0 * g.slots / seated.count) % g.slots }
        var out: [Int: Seat] = [:]
        for (order, q) in seated.enumerated() {
            let best = nearest(free, to: bearing(q))
            free.removeAll { $0 == best }
            out[best] = (q, order)
        }
        return out
    }

    // MARK: Geometry helpers

    /// A square of `side` centred at `center`, turned `tumble` degrees about `axis`, in perspective.
    static func square(center: CGPoint, side: CGFloat, tumble: Double, axis: (Double, Double, Double)) -> [CGPoint] {
        let h = Double(side) / 2
        let len = max(1e-6, sqrt(axis.0 * axis.0 + axis.1 * axis.1 + axis.2 * axis.2))
        let kx = axis.0 / len, ky = axis.1 / len, kz = axis.2 / len
        let a = tumble * .pi / 180, ca = cos(a), sa = sin(a)
        let d = Double(side) * 2.6
        return [(-h, -h), (h, -h), (h, h), (-h, h)].map { (x, y) in
            let dot = kx * x + ky * y
            let rx = x * ca + (-kz * y) * sa + kx * dot * (1 - ca)
            let ry = y * ca + (kz * x) * sa + ky * dot * (1 - ca)
            let rz = (kx * y - ky * x) * sa + kz * dot * (1 - ca)
            let s = d / (d - rz)
            return CGPoint(x: center.x + CGFloat(rx * s), y: center.y + CGFloat(ry * s))
        }
    }

    /// The projective map taking a `side`×`side` view onto the quad (TL, TR, BR, BL).
    static func squareToQuad(_ q: [CGPoint], side: CGFloat) -> ProjectionTransform {
        let x0 = Double(q[0].x), y0 = Double(q[0].y), x1 = Double(q[1].x), y1 = Double(q[1].y)
        let x2 = Double(q[2].x), y2 = Double(q[2].y), x3 = Double(q[3].x), y3 = Double(q[3].y)
        let dx1 = x1 - x2, dx2 = x3 - x2, dx3 = x0 - x1 + x2 - x3
        let dy1 = y1 - y2, dy2 = y3 - y2, dy3 = y0 - y1 + y2 - y3
        var gp = 0.0, hp = 0.0
        let det = dx1 * dy2 - dx2 * dy1
        if abs(dx3) > 1e-9 || abs(dy3) > 1e-9, abs(det) > 1e-9 {
            gp = (dx3 * dy2 - dx2 * dy3) / det
            hp = (dx1 * dy3 - dx3 * dy1) / det
        }
        let a = x1 - x0 + gp * x1, b = x3 - x0 + hp * x3
        let d = y1 - y0 + gp * y1, e = y3 - y0 + hp * y3
        let s = Double(side)
        var m = ProjectionTransform()
        m.m11 = CGFloat(a / s); m.m12 = CGFloat(d / s); m.m13 = CGFloat(gp / s)
        m.m21 = CGFloat(b / s); m.m22 = CGFloat(e / s); m.m23 = CGFloat(hp / s)
        m.m31 = CGFloat(x0);    m.m32 = CGFloat(y0);    m.m33 = 1
        return m
    }

    /// `squareToQuad` for a `width`×`height` view.
    static func rectToQuad(_ q: [CGPoint], width: CGFloat, height: CGFloat) -> ProjectionTransform {
        var m = squareToQuad(q, side: 1)
        m.m11 /= width; m.m12 /= width; m.m13 /= width
        m.m21 /= height; m.m22 /= height; m.m23 /= height
        return m
    }

    /// From quad `a` to quad `b`: the centre travels straight while the size changes by a constant
    /// ratio (a steady zoom — a linear one drops most of a big cover's size at once), and the shape
    /// blends between the two.
    static func morph(_ a: [CGPoint], _ b: [CGPoint], _ t: Double) -> [CGPoint] {
        let ca = centre(a), cb = centre(b), k = CGFloat(t)
        let sa = max(1, width(a)), sb = max(1, width(b))
        let s = CGFloat(Double(sa) * pow(Double(sb / sa), t))
        let c = CGPoint(x: ca.x + (cb.x - ca.x) * k, y: ca.y + (cb.y - ca.y) * k)
        return zip(a, b).map { p, q in
            let ox = (p.x - ca.x) / sa * (1 - k) + (q.x - cb.x) / sb * k
            let oy = (p.y - ca.y) / sa * (1 - k) + (q.y - cb.y) / sb * k
            return CGPoint(x: c.x + ox * s, y: c.y + oy * s)
        }
    }

    static func centre(_ q: [CGPoint]) -> CGPoint {
        CGPoint(x: q.map(\.x).reduce(0, +) / 4, y: q.map(\.y).reduce(0, +) / 4)
    }

    /// A quad's size: its longest side (steady while the cover tumbles edge-on).
    static func width(_ q: [CGPoint]?) -> CGFloat {
        guard let q, q.count == 4 else { return 0 }
        return (0..<4).map { hypot(q[($0 + 1) % 4].x - q[$0].x, q[($0 + 1) % 4].y - q[$0].y) }.max() ?? 0
    }

    static func shrunk(_ q: [CGPoint], by k: CGFloat) -> [CGPoint] {
        let c = centre(q)
        return q.map { CGPoint(x: c.x + ($0.x - c.x) * k, y: c.y + ($0.y - c.y) * k) }
    }

    static func scaled(_ pts: [CGPoint], about c: CGPoint, by k: CGFloat) -> [CGPoint] {
        let mx = pts.map(\.x).reduce(0, +) / 4, my = pts.map(\.y).reduce(0, +) / 4
        // Shrink toward the ring's centre: move the quad's centre in and scale it down.
        return pts.map { CGPoint(x: c.x + (mx - c.x) * k + ($0.x - mx) * k, y: c.y + (my - c.y) * k + ($0.y - my) * k) }
    }

    static func angularDistance(_ a: Double, _ b: Double) -> Double {
        abs(atan2(sin(a - b), cos(a - b)))
    }

    static func ease(_ u: Double) -> Double { 1 - pow(1 - u, 3) }
    /// Smoothstep, clamped: starts and ends at rest.
    static func smooth(_ u: Double) -> Double { let v = max(0, min(1, u)); return v * v * (3 - 2 * v) }
    /// The flights' curve: leaves from rest, gets going early, and settles long.
    static func glide(_ u: Double) -> Double { smooth(1 - pow(1 - max(0, min(1, u)), 1.6)) }

    /// 0…1, stable per (slot, cycle).
    private static func hash(_ a: Int, _ b: Int) -> Double {
        var x = UInt64(truncatingIfNeeded: a &* 73_856_093 ^ b &* 19_349_663)
        x ^= x >> 33; x = x &* 0xff51afd7ed558ccd; x ^= x >> 33
        return Double(x % 10_000) / 10_000
    }
}

/// Small deterministic RNG (SplitMix64) for stable shuffles.
struct SeededRandom: RandomNumberGenerator {
    private var state: UInt64
    init(seed: UInt64) { state = seed }
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}
