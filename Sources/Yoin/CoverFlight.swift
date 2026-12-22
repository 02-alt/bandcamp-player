#if os(iOS)
import SwiftUI
import UIKit
import CabinUI

// MARK: - Cover flight: a library cover turns into the album page's cover, and back
//
// Tapping a crate cover (Ring or Stack) or a Search grid cover lifts that cover into a plain UIKit
// layer over the whole app and flies it to where the page's cover sits; going back flies it home
// into the exact spot. The flying cover is one image view moved by Core Animation on the render
// server (transform, corner radius, alpha and shadow only, never a relayout), so it holds the
// display's frame rate even while the main thread builds the page underneath.
//
// Opening: the cover starts moving on the tap (toward where the page cover landed last time; the
// very first flight waits for the page to lay out). Two frames later, once the library has drawn
// without its cover, a still of it is taken (a cheap render-server replicant), the page is pushed
// under the still without animation, and once the page is on screen the still fades away.
// The still is kept while the page is open. Going back (Back button, or a swipe right from
// anywhere, which the cover follows) fades it in over the page as the cover flies home, then pops
// the page out from under it. Springs both ways; interruptible; the finger's speed carries on.
//
// Measured on an iPhone 15 (CABIN_FLIGHT_PACE=1): the SwiftUI-driven flight this replaces dropped
// 10–18 frames on open (worst gap 144–255 ms): its per-frame work ran on the main thread, behind a
// 35–54 ms `snapshotView(afterScreenUpdates: true)` and the page's first render.
//
// QA hooks (no synthetic input): CABIN_FLIGHT_OPEN=<s> opens the crate's front album; then
// CABIN_FLIGHT_BACK=<s> goes back; CABIN_FLIGHT_FREEZE=<0…1> or back:<0…1> holds a flight there;
// CABIN_FLIGHT_PACE=1 logs frame pacing.

@MainActor
final class CoverFlight: ObservableObject {
    /// What a cover looks like where it rests (window coordinates), so a flight starts or ends as
    /// that exact cover.
    struct Look {
        var rect: CGRect
        var corner: CGFloat
        var sleeve: Bool             // the Stack crate's 3D sleeve (face + spine), not a flat square
        var shadowOpacity: Double    // black, as drawn
        var shadowRadius: CGFloat
        var shadowY: CGFloat
    }

    /// Which screen a cover sits on. Tabs stay alive offscreen, so the same album can be on the
    /// crate and in the Search grid at once: each opens from (and returns to) its own.
    enum Scope: Hashable { case library, search }

    /// The cover hidden in place while its copy is in the air (library and page alike).
    @Published private(set) var hiddenID: UUID?
    /// The album whose page is opening under a flight: it builds what's below the fold only once
    /// the cover has landed (`AfterLanding`), so the main thread stays free while it flies.
    @Published private(set) var landing: UUID?
    /// The album page whose text is held back (it comes in after the cover, and leaves first).
    @Published private(set) var veiled: UUID?
    /// This flight's length D (surface-morph: by distance), for the page's reveal timing.
    private(set) var duration: Double = 0.4
    /// The cover that reported last on each screen (QA hook: the crate's front / centred cover).
    private(set) var latestSource: [Scope: UUID] = [:]

    private enum Phase { case idle, opening, open, closing, dragging, settling }
    private var phase: Phase = .idle

    /// An album page that came out of a cover: everything needed to fly back into it.
    private struct Page {
        let id: UUID
        let scope: Scope
        var home: Look
        var still: UIView            // the library as it was, its cover hidden
        var look: Look               // the page cover (rect from the page's reports)
        let flat: UIImage?
        let sleeve: UIImage?
        let sleeveWidth: CGFloat     // the width `sleeve` was drawn at
    }
    private var page: Page?
    private weak var state: AppState?

    private var sources: [Scope: [UUID: Look]] = [:]
    /// The page cover's latest on-screen frame (it scrolls).
    private var pageRect: (id: UUID, rect: CGRect)?
    /// Where the page cover landed last time, per window size and cover kind: the next flight
    /// heads straight there from the tap instead of waiting for the page to lay out.
    /// Kept across launches (a layout cache, not a setting), so the first flight leaves on the tap too.
    private var landed: [String: CGRect] = (UserDefaults.standard.dictionary(forKey: "cabin.flightLanded") as? [String: String])?
        .compactMapValues { NSCoder.cgRect(for: $0) } ?? [:] {
        didSet { UserDefaults.standard.set(landed.mapValues { NSCoder.string(for: $0) }, forKey: "cabin.flightLanded") }
    }

    private var layer: FlightLayer?
    private var animator: UIViewPropertyAnimator?
    private var fade: UIViewPropertyAnimator?
    private var waitingForPage = false
    private var openedAt: CFTimeInterval = 0
    private var openParts = 0                // cover flight + still fade: both must land
    private var generation = 0

    /// surface-morph's length by distance: D = clamp(240, 160 + 7·√d, 520) ms, d = how far the
    /// centre moves plus half the change in width and height. Close = 0.7 D.
    static func length(_ a: CGRect, _ b: CGRect) -> Double {
        let d = hypot(b.midX - a.midX, b.midY - a.midY) + (abs(b.width - a.width) + abs(b.height - a.height)) / 2
        return min(0.52, max(0.24, (160 + 7 * sqrt(Double(d))) / 1000))
    }
    /// Opening: critically damped (never overshoots, half-way at about 18%).
    private static func openTiming() -> UITimingCurveProvider { UISpringTimingParameters(dampingRatio: 1) }
    /// Back by button: surface-morph's exit curve.
    private static let closeCurve = UICubicTimingParameters(controlPoint1: CGPoint(x: 0.4, y: 0), controlPoint2: CGPoint(x: 0.2, y: 1))
    private static let freeze: (back: Bool, at: CGFloat)? = {
        guard var v = ProcessInfo.processInfo.environment["CABIN_FLIGHT_FREEZE"] else { return nil }
        let back = v.hasPrefix("back:")
        if back { v.removeFirst(5) }
        return Double(v).map { (back, CGFloat($0)) }
    }()

    // MARK: Reports from the views

    func reportSource(_ id: UUID, _ look: Look, scope: Scope) {
        sources[scope, default: [:]][id] = look
        latestSource[scope] = id
    }

    func reportPage(_ id: UUID, scope: Scope?, rect: CGRect) {
        // The page is pushed on every tab's stack; only the one on the cover's screen counts.
        guard let scope, let p = page, p.scope == scope, p.id == id else { return }
        // The first report can come before the page is placed (centred on the origin).
        let bounds = Self.window?.bounds ?? .zero
        guard rect.minX >= 0, rect.maxX <= bounds.width + 1, rect.width > 1 else { return }
        pageRect = (id, rect)
        if waitingForPage, phase == .opening { pageLaidOut(rect) }
    }

    // MARK: Open

    /// Fly `id`'s cover from `scope` into its page. False = no cover to fly (open it plainly).
    func open(_ id: UUID, from scope: Scope, state: AppState) -> Bool {
        guard phase == .idle else { return true }            // one flight at a time
        guard !UIAccessibility.isReduceMotionEnabled, let src = sources[scope]?[id],
              let album = state.albums.first(where: { $0.id == id }),
              let window = Self.window, let root = window.rootViewController?.view,
              root.bounds.intersects(src.rect), let flat = ArtworkCache.loadedCover(album) else { return false }
        let sleeve = state.crateStyle == .stack
        let pal = Palette(scheme: state.scheme)
        let known = landed[Self.key(root, sleeve)]
        let dst = Look(rect: known ?? src.rect, corner: Self.pageCorner(sleeve: sleeve), sleeve: sleeve,
                       shadowOpacity: Self.opacity(0.5, pal), shadowRadius: 30, shadowY: 16)
        let width = dst.rect.width
        let sleeveImage = (sleeve || src.sleeve) ? Self.sleeveImage(album, flat, width: width) : nil

        self.state = state
        generation += 1
        let gen = generation
        phase = .opening
        pageRect = nil
        duration = Self.length(src.rect, known ?? src.rect.insetBy(dx: -40, dy: -40))
        openedAt = CACurrentMediaTime()
        veiled = id
        landing = id
        FramePacer.shared.start("open")
        let fl = FlightLayer(frame: window.bounds)
        window.addSubview(fl)
        layer = fl
        fl.setUp(bounds: dst.rect, flat: flat, sleeve: sleeveImage, sleeveWidth: width, page: dst)
        fl.place(at: src)
        page = Page(id: id, scope: scope, home: src, still: UIView(), look: dst, flat: flat,
                    sleeve: sleeveImage, sleeveWidth: width)
        hiddenID = id
        openParts = 2
        if known != nil { flyCover(to: dst, gen: gen) }      // straight from the tap

        // Two frames on, the library has drawn without its cover: take the still and push the
        // page under it (the cover is already on its way, on the render server).
        Self.afterFrames(2) { [self] in
            guard generation == gen, phase == .opening else { return }
            let t0 = CACurrentMediaTime()
            let still = root.snapshotView(afterScreenUpdates: false) ?? UIView()
            FramePacer.shared.mark("still", (CACurrentMediaTime() - t0) * 1000)
            fl.setStill(still, alpha: 1)
            page?.still = still
            waitingForPage = true
            // The push a frame after the still, so the two don't share one frame's budget.
            Self.afterFrames(1) { [self] in
                guard generation == gen, phase == .opening else { return }
                let t1 = CACurrentMediaTime()
                FramePacer.shared.note("push")
                Self.unanimated { state.openedAlbumID = id }
                FramePacer.shared.mark("push (sync part)", (CACurrentMediaTime() - t1) * 1000)
            }
            // The page never reported its cover (an odd layout): land without the flight.
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [self] in
                if generation == gen, waitingForPage { waitingForPage = false; finishOpen(gen: gen, force: true) }
            }
        }
        return true
    }

    /// The page has laid out under the still: aim the cover at its real spot, then fade the still.
    private func pageLaidOut(_ rect: CGRect) {
        guard let p = page, let fl = layer, let root = Self.window?.rootViewController?.view else { return }
        FramePacer.shared.note("laidOut")
        waitingForPage = false
        let gen = generation
        page?.look.rect = rect
        let look = page!.look
        if landed[Self.key(root, look.sleeve)] != rect { landed[Self.key(root, look.sleeve)] = rect }
        if let animator {
            // Already flying to where it landed last time: correct course if the page differs.
            if abs(animator.fractionComplete - 1) > 0.001, look.rect != fl.pageRect {
                animator.addAnimations { fl.place(at: look) }
            }
        } else {
            duration = Self.length(p.home.rect, rect)
            openedAt = CACurrentMediaTime()
            fl.reframe(to: rect, keeping: p.home)
            flyCover(to: look, gen: gen)
        }
        // A frame later, once the page's first frame is on screen beneath it: the library fades
        // over the rest of the move (surface-morph: the backdrop only fades, over the whole move),
        // and the page's text comes up, late and staggered.
        Self.afterFrames(1) { [self] in
            guard generation == gen, phase == .opening, let fl = layer else { return }
            if let f = Self.freeze, !f.back { fl.still?.alpha = 1 - f.at; return }
            veiled = nil
            FramePacer.shared.note("fade+reveal")
            let left = max(0.2, duration - (CACurrentMediaTime() - openedAt))
            let a = UIViewPropertyAnimator(duration: left, curve: .easeOut) { fl.still?.alpha = 0 }
            a.addCompletion { [self] _ in finishOpen(gen: gen) }
            fade = a
            a.startAnimation()
        }
    }

    private func flyCover(to look: Look, gen: Int) {
        guard let fl = layer, let home = page?.home else { return }
        if let f = Self.freeze, !f.back { fl.place(at: f.at, from: home, to: look); return }
        let a = UIViewPropertyAnimator(duration: duration, timingParameters: Self.openTiming())
        fl.animateShadow(to: look, duration: duration, curve: nil)
        a.addAnimations { fl.place(at: look) }
        a.addCompletion { [self] _ in finishOpen(gen: gen) }
        animator = a
        a.startAnimation()
    }

    /// Both halves of the opening have landed: hand the cover to the page, drop the layer.
    private func finishOpen(gen: Int, force: Bool = false) {
        guard generation == gen, phase == .opening else { return }
        openParts -= 1
        guard force || openParts <= 0 else { return }
        FramePacer.shared.stop()
        animator = nil
        fade = nil
        phase = .open
        hiddenID = nil
        veiled = nil
        // The page builds the rest a moment after the swap, not in the same frame.
        Self.afterFrames(3) { [self] in landing = nil }
        // Keep the layer two frames more, till the page has drawn its own cover under it.
        let fl = layer
        layer = nil
        Self.afterFrames(2) { fl?.still?.removeFromSuperview(); fl?.removeFromSuperview() }
    }

    // MARK: Back

    /// Back from the album page: fly the cover home. False = it didn't come from a cover.
    func close(state: AppState) -> Bool {
        switch phase {
        case .opening: return turnRound()
        case .closing, .settling, .dragging: return true
        case .idle: return false
        case .open:
            guard beginReturn(state: state) else { return false }
            settle(home: true, velocity: nil)
            return true
        }
    }

    /// Back pressed while the cover is still flying in: turn round from where it is.
    private func turnRound() -> Bool {
        guard let fl = layer, page != nil, !waitingForPage, pageRect != nil else { return true }
        phase = .dragging
        generation += 1                                     // the opening's completions are stale now
        let stillAlpha = fl.still?.layer.presentation().map { CGFloat($0.opacity) } ?? 1
        // surface-morph: a reversal starts from where it is and takes D × the share covered.
        let covered = min(1, (CACurrentMediaTime() - openedAt) / max(0.01, duration))
        turnLength = max(0.2 * duration, duration * covered)
        animator?.stopAnimation(false); animator?.finishAnimation(at: .current); animator = nil
        fade?.stopAnimation(true); fade = nil
        fl.still?.alpha = stillAlpha
        fl.freezeShadow()
        FramePacer.shared.stop()
        settle(home: true, velocity: nil)
        return true
    }
    private var turnLength: Double?

    /// Lay out the return: the library's still (clear) over the page, the cover over the page's.
    private func beginReturn(state: AppState) -> Bool {
        guard phase == .open, !UIAccessibility.isReduceMotionEnabled, var p = page,
              state.openedAlbumID == p.id, let r = pageRect, r.id == p.id,
              let window = Self.window else { return false }
        self.state = state
        generation += 1
        p.look.rect = r.rect
        p.home = sources[p.scope]?[p.id] ?? p.home
        // The spot it came from has to be on screen to fly into (surface-morph: never fly
        // somewhere stale); otherwise it's a plain Back.
        guard window.bounds.intersects(p.home.rect) else { return false }
        page = p
        duration = Self.length(p.look.rect, p.home.rect)
        let fl = FlightLayer(frame: window.bounds)
        window.addSubview(fl)
        layer = fl
        fl.setStill(p.still, alpha: 0)
        fl.setUp(bounds: p.look.rect, flat: p.flat, sleeve: p.sleeve, sleeveWidth: p.sleeveWidth, page: p.look)
        fl.place(at: p.look)
        hiddenID = p.id
        veiled = p.id                                       // the page's text leaves first
        phase = .dragging
        return true
    }

    // MARK: Swipe back

    func dragBegan(state: AppState) {
        guard phase == .open else { return }
        _ = beginReturn(state: state)
    }

    /// The cover follows the finger and shrinks toward its crate size; the library fades in.
    func dragChanged(_ t: CGSize) {
        guard phase == .dragging, let fl = layer, let p = page else { return }
        let u = min(1, max(0, t.width / (fl.bounds.width * 0.75)))
        let homeScale = p.home.rect.width / max(1, p.look.rect.width)
        fl.drag(translation: t, scale: 1 - (1 - max(0.45, min(1, homeScale))) * u)
        fl.still?.alpha = u * 0.85
    }

    func dragEnded(_ t: CGSize, velocity v: CGSize, state: AppState) {
        guard phase == .dragging, let fl = layer else {
            // A page that didn't come from a cover: a committed swipe is a plain Back.
            if phase == .open || phase == .idle, v.width > 500 || t.width > 120 { state.openedAlbumID = nil }
            return
        }
        let u = t.width / (fl.bounds.width * 0.75)
        settle(home: v.width > 500 || (u > 0.33 && v.width > -200), velocity: v)
    }

    /// Spring the cover home (and pop the page) or back onto the page, carrying the finger's speed.
    /// `velocity`: the finger's, on a release (a spring carries it on); nil = Back (the exit curve).
    private func settle(home: Bool, velocity v: CGSize?) {
        guard let fl = layer, let p = page else { return }
        phase = home ? .closing : .settling
        let gen = generation
        let target = home ? p.home : p.look
        if let f = Self.freeze, f.back, home {
            fl.place(at: 1 - f.at, from: p.home, to: p.look); fl.still?.alpha = f.at; return
        }
        FramePacer.shared.start(home ? "back" : "back cancelled")
        // UIKit's initial velocity is relative to the distance left.
        let length = turnLength ?? (home ? 0.7 * duration : duration)
        turnLength = nil
        let timing: UITimingCurveProvider
        if let v {
            let now = fl.coverCenter
            let dx = target.rect.midX - now.x, dy = target.rect.midY - now.y
            let rel = CGVector(dx: abs(dx) > 1 ? v.width / dx : 0, dy: abs(dy) > 1 ? v.height / dy : 0)
            timing = UISpringTimingParameters(dampingRatio: 1, initialVelocity: rel)
        } else {
            timing = Self.closeCurve
        }
        let a = UIViewPropertyAnimator(duration: length, timingParameters: timing)
        fl.animateShadow(to: target, duration: length, curve: v == nil ? Self.closeCurve : nil)
        if !home { veiled = nil }
        a.addAnimations { fl.place(at: target); fl.still?.alpha = home ? 1 : 0 }
        a.addCompletion { [self] _ in
            guard generation == gen else { return }
            FramePacer.shared.stop()
            animator = nil
            if home {
                // The library's still covers everything: pop the page out from under it, show
                // the library's own cover, then drop the layer once that has drawn.
                phase = .idle
                page = nil
                veiled = nil
                if let state { Self.unanimated { state.openedAlbumID = nil } }
                Self.afterFrames(1) { [self] in
                    hiddenID = nil
                    let gone = layer
                    layer = nil
                    Self.afterFrames(2) { gone?.removeFromSuperview() }
                }
            } else {
                phase = .open
                hiddenID = nil
                let gone = layer
                layer = nil
                Self.afterFrames(2) { gone?.still?.removeFromSuperview(); gone?.removeFromSuperview() }
            }
        }
        animator = a
        a.startAnimation()
    }

    /// The page went away some other way (a plain Back after a "More from" swap, a hook).
    func pageClosed() {
        landing = nil
        guard phase == .open else { return }
        page = nil
        phase = .idle
    }

    /// Pays the first-time costs of a flight ahead of the first tap (the still, the sleeve
    /// renderer), at idle after launch.
    func warmUp(_ album: Album) {
        _ = Self.window?.rootViewController?.view.snapshotView(afterScreenUpdates: false)
        if let art = ArtworkCache.loadedCover(album) { _ = Self.sleeveImage(album, art, width: 200) }
    }

    // MARK: Helpers

    static func pageCorner(sleeve: Bool) -> CGFloat { sleeve ? StackDeck.corner : 22 }
    /// `Palette.shadow`'s opacity as drawn (lighter on the white wall).
    static func opacity(_ o: Double, _ p: Palette) -> Double { p.scheme == .dark ? o : o * 0.62 }

    private static func key(_ root: UIView, _ sleeve: Bool) -> String {
        "\(Int(root.bounds.width))x\(Int(root.bounds.height))-\(sleeve)"
    }

    /// The crate's sleeve drawn once into an image (face, spine, its shadow), `width` wide plus a
    /// margin for the spine above and the shadow below.
    static let sleevePad: CGFloat = 24
    private static func sleeveImage(_ album: Album, _ art: UIImage?, width: CGFloat) -> UIImage? {
        let t0 = CACurrentMediaTime()
        let r = ImageRenderer(content: SleeveCover(album: album, image: art)
            .frame(width: width, height: width * SleeveCover.aspect)
            .padding(sleevePad))
        r.scale = window?.screen.scale ?? 3
        r.isOpaque = false
        let img = r.uiImage
        FramePacer.shared.mark("sleeve image", (CACurrentMediaTime() - t0) * 1000)
        return img
    }

    private static func unanimated(_ body: () -> Void) {
        var t = Transaction()
        t.disablesAnimations = true
        withTransaction(t, body)
    }

    fileprivate static var window: UIWindow? {
        UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first?.keyWindow
    }

    /// Run `body` after `n` display frames (so what SwiftUI just changed is on screen).
    static func afterFrames(_ n: Int, _ body: @escaping @MainActor () -> Void) {
        FrameWaiter(frames: n, body: body).start()
    }
}

/// Calls back after a number of display frames.
@MainActor
private final class FrameWaiter: NSObject {
    private var left: Int
    private let body: @MainActor () -> Void
    private var link: CADisplayLink?
    private var keepAlive: FrameWaiter?
    init(frames: Int, body: @escaping @MainActor () -> Void) { left = frames; self.body = body }
    func start() {
        keepAlive = self
        let l = CADisplayLink(target: self, selector: #selector(tick))
        l.add(to: .main, forMode: .common)
        link = l
    }
    @objc private func tick() {
        left -= 1
        guard left <= 0 else { return }
        link?.invalidate(); link = nil
        body()
        keepAlive = nil
    }
}

// MARK: - The layer

/// The flight's UIKit layer: the still of the screen left behind, and the cover. The cover view's
/// bounds are the page cover's size; every other spot is a transform of it, so the flight animates
/// transform, corner radius, alpha and shadow only, all on the render server.
@MainActor
private final class FlightLayer: UIView {
    private(set) var still: UIView?
    private let cover = UIView()
    private let shadow = UIView()
    private let flat = UIImageView()
    private let sleeve = UIImageView()
    private var page: CoverFlight.Look?
    private var sleeveWidth: CGFloat = 1

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        autoresizingMask = [.flexibleWidth, .flexibleHeight]
        shadow.layer.shadowColor = UIColor.black.cgColor
        flat.contentMode = .scaleAspectFill
        flat.clipsToBounds = true
        flat.layer.cornerCurve = .continuous
        cover.addSubview(shadow)
        cover.addSubview(flat)
        cover.addSubview(sleeve)
        addSubview(cover)
    }
    required init?(coder: NSCoder) { fatalError() }

    var pageRect: CGRect? { page?.rect }

    /// Where the cover's centre is on screen right now (mid-animation included).
    var coverCenter: CGPoint {
        let t = cover.layer.presentation()?.affineTransform() ?? cover.transform
        return CGPoint(x: cover.center.x + t.tx, y: cover.center.y + t.ty)
    }

    func setStill(_ v: UIView, alpha: CGFloat) {
        still?.removeFromSuperview()
        v.frame = bounds
        v.alpha = alpha
        insertSubview(v, at: 0)
        still = v
    }

    func setUp(bounds r: CGRect, flat image: UIImage?, sleeve sImage: UIImage?, sleeveWidth w: CGFloat, page look: CoverFlight.Look) {
        page = look
        flat.image = image
        sleeve.image = sImage
        sleeveWidth = w
        layoutCover(r)
    }

    private func layoutCover(_ r: CGRect) {
        cover.transform = .identity
        cover.bounds = CGRect(origin: .zero, size: r.size)
        cover.center = CGPoint(x: r.midX, y: r.midY)
        shadow.frame = cover.bounds
        flat.frame = CGRect(x: 0, y: 0, width: r.width, height: r.width)
        let pad = CoverFlight.sleevePad * r.width / max(1, sleeveWidth)
        sleeve.frame = CGRect(x: -pad, y: -pad, width: r.width + 2 * pad, height: r.width * SleeveCover.aspect + 2 * pad)
        if let page {
            shadow.layer.shadowPath = UIBezierPath(roundedRect: flat.frame, cornerRadius: page.corner).cgPath
        }
    }

    /// Re-base the cover on the page's real frame without moving it on screen.
    func reframe(to r: CGRect, keeping at: CoverFlight.Look) {
        page?.rect = r
        layoutCover(r)
        place(at: at)
    }

    /// Show the cover exactly as `look`; inside an animation block, animate there.
    func place(at look: CoverFlight.Look) {
        // Uniform scale; tops aligned (a flat square at one end and the slightly shorter sleeve at
        // the other share their top edge and width).
        let sx = look.rect.width / max(1, cover.bounds.width)
        cover.transform = CGAffineTransform(translationX: look.rect.midX - cover.center.x,
                                            y: look.rect.minY + cover.bounds.height * sx / 2 - cover.center.y)
            .scaledBy(x: sx, y: sx)
        // The transform scales the corner too: undo it, so the corner on screen is the look's.
        flat.layer.cornerRadius = look.corner / max(0.01, sx)
        flat.alpha = look.sleeve ? 0 : 1
        sleeve.alpha = look.sleeve ? 1 : 0
        setShadow(look, scale: sx)
    }

    /// A still point between two looks (QA freeze).
    func place(at t: CGFloat, from a: CoverFlight.Look, to b: CoverFlight.Look) {
        func l(_ x: CGFloat, _ y: CGFloat) -> CGFloat { x + (y - x) * t }
        var m = b
        m.rect = CGRect(x: l(a.rect.minX, b.rect.minX), y: l(a.rect.minY, b.rect.minY),
                        width: l(a.rect.width, b.rect.width), height: l(a.rect.height, b.rect.height))
        m.corner = l(a.corner, b.corner)
        m.shadowRadius = l(a.shadowRadius, b.shadowRadius)
        m.shadowY = l(a.shadowY, b.shadowY)
        m.shadowOpacity = Double(l(CGFloat(a.shadowOpacity), CGFloat(b.shadowOpacity)))
        place(at: m)
        if a.sleeve != b.sleeve { sleeve.alpha = b.sleeve ? t : 1 - t; flat.alpha = 1 - sleeve.alpha }
    }

    /// Follow the finger: the page cover moved by `t` and scaled by `k` about its centre.
    func drag(translation t: CGSize, scale k: CGFloat) {
        cover.transform = CGAffineTransform(translationX: t.width, y: t.height).scaledBy(x: k, y: k)
    }

    /// The shadow in the cover's own (page-sized) units: the transform scales it on screen.
    private func setShadow(_ look: CoverFlight.Look, scale s: CGFloat) {
        let l = shadow.layer
        l.shadowOpacity = Float(look.sleeve ? 0 : look.shadowOpacity)
        l.shadowRadius = look.shadowRadius / max(0.01, s)
        l.shadowOffset = CGSize(width: 0, height: look.shadowY / max(0.01, s))
    }

    /// Shadow properties aren't UIView-animatable: run them on the same spring, alongside.
    func animateShadow(to look: CoverFlight.Look, duration: Double, curve: UICubicTimingParameters?) {
        let s = look.rect.width / max(1, cover.bounds.width)
        let l = shadow.layer
        let from = l.presentation() ?? l
        let pairs: [(String, Any, Any)] = [
            ("shadowOpacity", from.shadowOpacity, Float(look.sleeve ? 0 : look.shadowOpacity)),
            ("shadowRadius", from.shadowRadius, look.shadowRadius / max(0.01, s)),
            ("shadowOffset", NSValue(cgSize: from.shadowOffset), NSValue(cgSize: CGSize(width: 0, height: look.shadowY / max(0.01, s)))),
        ]
        for (key, a, b) in pairs {
            let anim: CABasicAnimation
            if let curve {
                anim = CABasicAnimation(keyPath: key)
                anim.duration = duration
                anim.timingFunction = CAMediaTimingFunction(controlPoints: Float(curve.controlPoint1.x), Float(curve.controlPoint1.y),
                                                            Float(curve.controlPoint2.x), Float(curve.controlPoint2.y))
            } else {
                // UIKit's critically damped spring for this duration (same family as the cover's).
                let s = CASpringAnimation(perceptualDuration: duration, bounce: 0)
                s.keyPath = key
                s.duration = s.settlingDuration
                anim = s
            }
            anim.fromValue = a
            anim.toValue = b
            l.add(anim, forKey: key)
        }
    }

    /// Stop the shadow where it is (turning round mid-flight).
    func freezeShadow() {
        let l = shadow.layer
        if let p = l.presentation() {
            l.shadowOpacity = p.shadowOpacity; l.shadowRadius = p.shadowRadius; l.shadowOffset = p.shadowOffset
        }
        l.removeAllAnimations()
    }
}

// MARK: - Swipe right to go back

/// A pan from anywhere on the album page that only starts moving right, so it never fights the
/// page's vertical scroll (the scroll views wait for it to fail, which it does at once on a
/// vertical move), and not inside a strip that's scrolled sideways (that scrolls back first).
struct SwipeBack: UIGestureRecognizerRepresentable {
    var began: () -> Void
    var changed: (CGSize) -> Void
    var ended: (CGSize, CGSize) -> Void

    func makeUIGestureRecognizer(context: Context) -> UIPanGestureRecognizer {
        let g = UIPanGestureRecognizer()
        g.delegate = context.coordinator
        g.maximumNumberOfTouches = 1
        return g
    }

    func makeCoordinator(converter: CoordinateSpaceConverter) -> Coordinator { Coordinator() }

    func handleUIGestureRecognizerAction(_ g: UIPanGestureRecognizer, context: Context) {
        let t = g.translation(in: nil), v = g.velocity(in: nil)
        let ts = CGSize(width: t.x, height: t.y)
        switch g.state {
        case .began: began(); changed(ts)
        case .changed: changed(ts)
        case .ended: ended(ts, CGSize(width: v.x, height: v.y))
        case .cancelled, .failed: ended(.zero, .zero)
        default: break
        }
    }

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        func gestureRecognizerShouldBegin(_ g: UIGestureRecognizer) -> Bool {
            guard let pan = g as? UIPanGestureRecognizer else { return false }
            let v = pan.velocity(in: nil)
            guard v.x > 0, abs(v.x) > abs(v.y) * 1.2 else { return false }
            var view = pan.view?.hitTest(pan.location(in: pan.view), with: nil)
            while let v = view {
                if let s = v as? UIScrollView, s.contentSize.width > s.bounds.width + 1,
                   s.contentOffset.x > -s.adjustedContentInset.left + 1 { return false }
                view = v.superview
            }
            return true
        }
        func gestureRecognizer(_ g: UIGestureRecognizer, shouldBeRequiredToFailBy other: UIGestureRecognizer) -> Bool {
            other.view is UIScrollView
        }
    }
}

// MARK: - Sources and target

/// Which screen's stack an album page is on (set by its destination).
private struct CoverFlightScopeKey: EnvironmentKey { static let defaultValue: CoverFlight.Scope? = nil }
/// The cover hidden in place while its copy flies (set once per screen; covers read it).
private struct HiddenCoverKey: EnvironmentKey { static let defaultValue: UUID? = nil }
extension EnvironmentValues {
    var coverFlightScope: CoverFlight.Scope? {
        get { self[CoverFlightScopeKey.self] }
        set { self[CoverFlightScopeKey.self] = newValue }
    }
    var hiddenCoverID: UUID? {
        get { self[HiddenCoverKey.self] }
        set { self[HiddenCoverKey.self] = newValue }
    }
}

extension View {
    /// This view is where `id`'s cover rests on `scope`: report it for the flight. `square` takes
    /// the top square of the frame (a grid cell's cover, above its title).
    func coverFlightSource(_ id: UUID?, scope: CoverFlight.Scope, flight: CoverFlight, corner: CGFloat, sleeve: Bool = false,
                           shadowOpacity: Double, radius: CGFloat, y: CGFloat, square: Bool = false) -> some View {
        onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { r in
            guard let id else { return }
            let rect = square ? CGRect(x: r.minX, y: r.minY, width: r.width, height: r.width) : r
            flight.reportSource(id, .init(rect: rect, corner: corner, sleeve: sleeve, shadowOpacity: shadowOpacity,
                                          shadowRadius: radius, shadowY: y), scope: scope)
        }
    }

    /// The album page's cover: where an opening flight lands and a closing one leaves from.
    func coverFlightTarget(_ id: UUID, flight: CoverFlight) -> some View {
        modifier(CoverFlightTarget(id: id, flight: flight))
    }

    /// Hides, on this screen, the cover whose copy is in the air (one observer per screen).
    func hidesFlyingCover(_ flight: CoverFlight) -> some View { modifier(FlightHiding(flight: flight)) }
}

/// A part of the album page that comes up after the flying cover (surface-morph's reveal rows:
/// from about a quarter of the move, ~25 ms apart, each over half of it, with a small lift) and
/// leaves first when it flies home (within the first 35%). The Mac's `AlbumPageReveal`.
struct FlightReveal: ViewModifier {
    @ObservedObject var flight: CoverFlight
    let id: UUID
    /// 0 = title and buttons, 1 = the tracks below.
    let order: Double
    func body(content: Content) -> some View {
        let hidden = flight.veiled == id
        let d = flight.duration
        content
            .opacity(hidden ? 0 : 1)
            .offset(y: hidden ? 6 + 4 * order : 0)
            .animation(hidden ? .easeIn(duration: 0.35 * 0.7 * d)
                              : .easeOut(duration: 0.5 * d).delay(0.025 * order), value: hidden)
    }
}

/// Builds one album page, hidden behind everything, a few seconds after launch, then drops it:
/// the first real open then costs what later ones do (see `AlbumDetailView.warmup`).
struct PageWarmup: View {
    @EnvironmentObject var state: AppState
    @State private var album: Album?
    @State private var done = false

    var body: some View {
        ZStack {
            if let album, !done {
                AlbumDetailView(album: album, warmup: true)
                    .gesture(SwipeBack(began: {}, changed: { _ in }, ended: { _, _ in }))
                    .frame(width: 390, height: 844)
                    .opacity(0.01)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
        .task {
            try? await Task.sleep(for: .seconds(2.5))
            guard !state.visibleAlbums.isEmpty else { done = true; return }
            album = state.current
            try? await Task.sleep(for: .seconds(1))
            state.coverFlight.warmUp(state.current)
            done = true
        }
    }
}

/// Holds back part of the album page until its cover has landed, then fades it in.
struct AfterLanding<Content: View>: View {
    @ObservedObject var flight: CoverFlight
    let id: UUID
    var placeholder: CGFloat = 400
    @ViewBuilder var content: () -> Content
    var body: some View {
        if flight.landing == id {
            Color.clear.frame(height: placeholder)
        } else {
            content().transition(.opacity.animation(.easeOut(duration: 0.2)))
        }
    }
}

private struct FlightHiding: ViewModifier {
    @ObservedObject var flight: CoverFlight
    func body(content: Content) -> some View { content.environment(\.hiddenCoverID, flight.hiddenID) }
}

private struct CoverFlightTarget: ViewModifier {
    let id: UUID
    let flight: CoverFlight
    @Environment(\.coverFlightScope) private var scope
    func body(content: Content) -> some View {
        content.onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { r in
            flight.reportPage(id, scope: scope, rect: r)
        }
    }
}

// MARK: - The sleeve as a cover (J)

/// The Stack crate's front sleeve, at rest, as a standalone cover: the same face and spine, with
/// the same fold, lean and perspective, so the album page (in Stack mode) holds the very object
/// the crate showed. Its frame is the face; the spine sits just above it, outside the frame.
/// `image`: the art itself, for drawing it into an image synchronously (the flight).
struct SleeveCover: View {
    let album: Album
    var image: UIImage? = nil

    /// Face height ÷ width (the lean foreshortens it a touch).
    static let aspect: CGFloat = {
        let b = StackDeck.restingSleeve(W: 100).bbox
        return b.height / b.width
    }()
    private static let unitWidth: CGFloat = StackDeck.restingSleeve(W: 100).bbox.width / 100

    var body: some View {
        GeometryReader { geo in
            let W = geo.size.width / Self.unitWidth
            let s = StackDeck.restingSleeve(W: Double(W))
            ZStack {
                SleeveSpine(album: album)
                    .frame(width: W, height: W * StackDeck.boardShare)
                    .projectionEffect(s.top)
                StackDeck.sleeveFace(album: album, shade: 0, image: image)
                    .frame(width: W, height: W)
                    .projectionEffect(s.face)
            }
            .frame(width: W, height: W)
            .offset(x: -s.bbox.minX, y: -s.bbox.minY)
        }
        .aspectRatio(1 / Self.aspect, contentMode: .fit)
    }
}

/// QA (CABIN_FLIGHT_PACE=1): the main thread's frame pacing while a flight runs — frames, dropped
/// frames and the worst gap — printed to the console.
@MainActor
final class FramePacer: NSObject {
    static let shared = FramePacer()
    static let enabled = ProcessInfo.processInfo.environment["CABIN_FLIGHT_PACE"] != nil
    private var link: CADisplayLink?
    private var last: CFTimeInterval = 0
    private var gaps: [Double] = []
    private var label = ""

    func start(_ label: String) {
        guard Self.enabled else { return }
        stop()
        self.label = label
        gaps = []
        last = 0
        let l = CADisplayLink(target: self, selector: #selector(tick(_:)))
        l.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: 120, preferred: 120)
        l.add(to: .main, forMode: .common)
        link = l
    }

    func mark(_ what: String, _ ms: Double) {
        guard Self.enabled else { return }
        print("FLIGHTPACE \(what) \(String(format: "%.1f", ms)) ms")
        events.append("\(what)@\(gaps.count)")
    }
    /// A step of the flight, noted against the frame it happened in.
    func note(_ what: String) { if Self.enabled, link != nil { events.append("\(what)@\(gaps.count)") } }
    private var events: [String] = []

    @objc private func tick(_ l: CADisplayLink) {
        if last > 0 { gaps.append((l.timestamp - last) * 1000) }
        last = l.timestamp
    }

    func stop() {
        guard let link else { return }
        link.invalidate()
        self.link = nil
        guard !gaps.isEmpty else { return }
        let frame = gaps.sorted()[gaps.count / 2]
        let dropped = gaps.reduce(0) { $0 + max(0, Int(($1 / frame).rounded()) - 1) }
        print("FLIGHTPACE \(label) frames: " + gaps.map { String(format: "%.0f", $0) }.joined(separator: " ") + " | " + events.joined(separator: " "))
        events = []
        print("FLIGHTPACE \(label): \(gaps.count) frames, median \(String(format: "%.1f", frame)) ms, dropped \(dropped), worst \(String(format: "%.1f", gaps.max() ?? 0)) ms")
    }
}
#endif
