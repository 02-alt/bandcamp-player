#if os(iOS)
import SwiftUI
import UIKit
import CabinUI

// MARK: - Cover flight: a library cover turns into the album page's cover
//
// Tapping a crate cover (Ring or Stack) or a Search grid cover lifts that cover into a layer above
// the whole app and flies it, on one spring, to where the page's cover sits; its size, corners and
// shadow interpolate on the way. Under it the screen crossfades: a still of the library fades out
// while the real page (already pushed, without animation) slides up into place. Back runs the same
// flight in reverse into the exact spot it came from. Every leg is a spring on one `progress`
// value, so tapping Back mid-flight just retargets it: the cover turns round from where it is,
// keeping its speed (Apple's "interruptible, velocity-preserving" rule).
//
// Why not `.navigationTransition(.zoom)`: it scales a snapshot of the whole page out of the
// cover's rectangle, so the cover never travels as itself. Why a still of the library: the
// navigation stack removes the library once the page is pushed, and the page has to be live
// underneath (Back must work mid-flight).
//
// QA hooks (no synthetic input): CABIN_FLIGHT_OPEN=1 opens the crate's front album a few seconds
// after launch; CABIN_FLIGHT_FREEZE=<0…1> holds the flight at that point, for a screenshot.

@MainActor
final class CoverFlight: ObservableObject {
    /// What a cover looks like where it rests, so the flight starts (or ends) as that exact cover.
    struct Look: Sendable {
        var rect: CGRect
        var corner: CGFloat
        var sleeve: Bool             // the Stack crate's 3D sleeve (face + spine), not a flat square
        var shadow: Color
        var shadowRadius: CGFloat
        var shadowY: CGFloat
    }

    enum Mode { case opening, cancelling, closing, reopening }
    /// Which screen a cover sits on. Tabs stay alive offscreen, so the same album can be on the
    /// crate and in the Search grid at once: each opens from its own.
    enum Scope: Hashable { case library, search }

    struct Flight {
        let id: UUID
        let album: Album
        var from: Look
        var to: Look?
        /// A still of the screen being left: the library (opening) or the page (closing).
        var backdrop: UIView?
        var mode: Mode
    }

    @Published private(set) var flight: Flight?
    /// 0 = the cover sits in the library, 1 = it sits on the album page.
    @Published private(set) var progress: CGFloat = 0

    /// How far the page rises into place as it comes in.
    static let slide: CGFloat = 28
    private static let openSpring = Animation.spring(response: 0.46, dampingFraction: 0.86)
    private static let closeSpring = Animation.spring(response: 0.42, dampingFraction: 0.9)
    /// QA: "0.5" holds the opening flight there; "back:0.5" holds the flight home.
    private static let freeze: (back: Bool, at: CGFloat)? = {
        guard var v = ProcessInfo.processInfo.environment["CABIN_FLIGHT_FREEZE"] else { return nil }
        let back = v.hasPrefix("back:")
        if back { v.removeFirst(5) }
        return Double(v).map { (back, CGFloat($0)) }
    }()

    /// Where each visible library cover rests (window coordinates), reported by the covers.
    /// Not published: read only when a flight starts.
    private var sources: [Scope: [UUID: Look]] = [:]
    /// The page cover's latest frame (it scrolls), for flying back from wherever it is.
    private var pageRect: (id: UUID, rect: CGRect)?
    /// The cover the open page came out of, so Back can fly it home.
    private var origin: Look?
    private var originID: UUID?
    private var originScope: Scope = .library
    private var awaitingPage = false
    private var generation = 0
    private var palette = Palette(scheme: .dark)
    private var host: UIHostingController<CoverFlightLayer>?

    /// The cover hidden in place while its copy is in the air (library and page alike).
    var hiddenID: UUID? { flight?.id }

    // MARK: Reports from the views

    func reportSource(_ id: UUID, _ look: Look, scope: Scope) {
        sources[scope, default: [:]][id] = look
        latestSource[scope] = id
    }
    /// The cover that reported last on each screen (QA hook: the crate's front / centred cover).
    private(set) var latestSource: [Scope: UUID] = [:]

    func reportPage(_ id: UUID, scope: Scope?, rect: CGRect, look: (corner: CGFloat, sleeve: Bool, shadow: Color, radius: CGFloat, y: CGFloat)) {
        // The page is pushed on every tab's stack; only the one on the cover's screen counts.
        guard let scope, scope == originScope else { return }
        // The first report can come before the page is placed (centred on the origin): wait for
        // one that's on screen.
        let bounds = Self.window?.bounds ?? .zero
        guard rect.minX >= 0, rect.maxX <= bounds.width + 1, rect.width > 1 else { return }
        pageRect = (id, rect)
        guard awaitingPage, let f = flight, f.id == id, f.mode == .opening else { return }
        // The page settles over a frame or two (its width is measured after the first pass):
        // take off once its cover has stopped moving.
        landing?.cancel()
        let go = DispatchWorkItem { [weak self] in
            guard let self, self.awaitingPage, var f = self.flight, f.id == id, let page = self.pageRect else { return }
            self.awaitingPage = false
            // The page is in at progress 0, i.e. pushed down by `slide`: aim for where it settles.
            f.to = Look(rect: page.rect.offsetBy(dx: 0, dy: -Self.slide), corner: look.corner, sleeve: look.sleeve,
                        shadow: look.shadow, shadowRadius: look.radius, shadowY: look.y)
            self.flight = f
            self.run(to: 1, Self.openSpring)
        }
        landing = go
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.03, execute: go)
    }
    private var landing: DispatchWorkItem?

    // MARK: Open / close

    /// Fly `id`'s library cover into its page. False = no cover to fly from (open it plainly).
    func open(_ id: UUID, from scope: Scope, state: AppState) -> Bool {
        if let f = flight {
            // Tapped again while it's flying home: turn round and go back into the page.
            if f.id == id, f.mode == .closing {
                flight?.mode = .reopening
                run(to: 1, Self.openSpring)
            }
            return true
        }
        guard !UIAccessibility.isReduceMotionEnabled, let src = sources[scope]?[id],
              let album = state.albums.first(where: { $0.id == id }),
              let root = Self.window?.rootViewController?.view,
              root.bounds.intersects(src.rect) else { return false }
        palette = Palette(scheme: state.scheme)
        install()
        generation += 1
        let gen = generation
        progress = 0
        flight = Flight(id: id, album: album, from: src, to: nil, backdrop: nil, mode: .opening)
        origin = src
        originID = id
        originScope = scope
        stateRef = state
        // Next frame the library has drawn without its cover (the copy covers the spot, in the
        // layer above): take the still, then push the page under it without animation.
        DispatchQueue.main.async { [self] in
            guard generation == gen, flight?.id == id else { return }
            flight?.backdrop = root.snapshotView(afterScreenUpdates: true)
            awaitingPage = true
            Self.unanimated { state.openedAlbumID = id }
            // The page didn't report its cover (an odd layout): settle without the flight.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [self] in
                if generation == gen, awaitingPage { awaitingPage = false; finish() }
            }
        }
        return true
    }

    /// Back from the album page: fly the cover home. False = it didn't come from a cover.
    func close(state: AppState) -> Bool {
        if let f = flight {
            switch f.mode {
            case .opening:
                if awaitingPage { return false }
                flight?.mode = .cancelling        // turn round mid-flight
                run(to: 0, Self.closeSpring)
            case .reopening:
                flight?.mode = .closing
                run(to: 0, Self.closeSpring)
            case .cancelling, .closing: break
            }
            return true
        }
        guard !UIAccessibility.isReduceMotionEnabled, let id = state.openedAlbumID, id == originID,
              let home = sources[originScope]?[id] ?? origin, let page = pageRect, page.id == id,
              let album = state.albums.first(where: { $0.id == id }),
              let root = Self.window?.rootViewController?.view else { return false }
        install()
        generation += 1
        let gen = generation
        let to = Look(rect: page.rect, corner: Self.pageCorner(sleeve: state.crateStyle == .stack),
                      sleeve: state.crateStyle == .stack, shadow: palette.shadow(0.5), shadowRadius: 30, shadowY: 16)
        progress = 1
        flight = Flight(id: id, album: album, from: home, to: to, backdrop: nil, mode: .closing)
        // Next frame the page has drawn without its cover: take the still, pop under it.
        DispatchQueue.main.async { [self] in
            guard generation == gen, flight?.id == id else { return }
            flight?.backdrop = root.snapshotView(afterScreenUpdates: true)
            Self.unanimated { state.openedAlbumID = nil }
            run(to: 0, Self.closeSpring)
        }
        stateRef = state
        return true
    }
    private weak var stateRef: AppState?

    private func run(to target: CGFloat, _ spring: Animation) {
        generation += 1
        let gen = generation
        if let freeze = Self.freeze, freeze.back == (target == 0) {
            progress = freeze.at   // QA: hold mid-flight, never land
            return
        }
        withAnimation(spring, completionCriteria: .logicallyComplete) {
            progress = target
        } completion: { [weak self] in
            guard let self, self.generation == gen else { return }   // retargeted meanwhile
            self.finish()
        }
    }

    /// The spring settled: hand the cover back to the screen underneath and clear the layer.
    private func finish() {
        guard let f = flight else { return }
        switch f.mode {
        case .cancelling:
            // Back mid-open: the library still covers the page; pop it out from under.
            if let state = stateRef { Self.unanimated { state.openedAlbumID = nil } }
        case .reopening:
            // Turned round on the way home: put the page back under its still.
            if let state = stateRef { Self.unanimated { state.openedAlbumID = f.id } }
        case .opening, .closing: break
        }
        Self.unanimated {
            flight = nil
            progress = f.mode == .opening || f.mode == .reopening ? 1 : 0
        }
    }

    static func pageCorner(sleeve: Bool) -> CGFloat { sleeve ? StackDeck.corner : 22 }

    // MARK: Plumbing

    private static func unanimated(_ body: () -> Void) {
        var t = Transaction()
        t.disablesAnimations = true
        withTransaction(t, body)
    }

    private static var window: UIWindow? {
        UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first?.keyWindow
    }

    /// The layer the cover flies in: over everything (tab bar included), never touchable, and
    /// outside the root view so the stills don't catch it.
    private func install() {
        guard let window = Self.window else { return }
        if host == nil {
            let h = UIHostingController(rootView: CoverFlightLayer(flight: self))
            h.view.backgroundColor = .clear
            h.view.isUserInteractionEnabled = false
            h.view.frame = window.bounds
            h.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            h.safeAreaRegions = []
            host = h
        }
        if let v = host?.view, v.superview !== window { window.addSubview(v) }
        if let v = host?.view { window.bringSubviewToFront(v) }
    }

    fileprivate var layerPalette: Palette { palette }
}

// MARK: - The layer

struct CoverFlightLayer: View {
    @ObservedObject var flight: CoverFlight

    var body: some View {
        ZStack(alignment: .topLeading) {
            if let f = flight.flight {
                if let still = f.backdrop {
                    StillView(view: still)
                        .modifier(StillFade(progress: flight.progress, isPage: f.mode == .closing || f.mode == .reopening))
                }
                let path = FlightPath(from: f.from, to: f.to ?? f.from)
                if !path.from.sleeve || !path.to.sleeve {
                    AlbumArt(album: f.album, corner: 0)
                        .modifier(FlightFrame(progress: flight.progress, path: path, role: .flat))
                }
                if path.from.sleeve || path.to.sleeve {
                    SleeveCover(album: f.album)
                        .modifier(FlightFrame(progress: flight.progress, path: path, role: .sleeve))
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .ignoresSafeArea()
        .environment(\.palette, flight.layerPalette)
        .allowsHitTesting(false)
    }
}

struct FlightPath: Sendable {
    let from: CoverFlight.Look
    let to: CoverFlight.Look
}

/// Puts the flying cover on its way: frame, corners and shadow between the two ends. The flat
/// cover and the sleeve crossfade when one end is each (a grid cover opening in Stack mode).
private struct FlightFrame: ViewModifier, Animatable {
    enum Role: Sendable { case flat, sleeve }
    var progress: CGFloat
    let path: FlightPath
    let role: Role

    nonisolated var animatableData: CGFloat {
        get { progress }
        set { progress = newValue }
    }

    func body(content: Content) -> some View {
        let t = progress
        let a = path.from, b = path.to
        let r = CGRect(x: lerp(a.rect.minX, b.rect.minX, t), y: lerp(a.rect.minY, b.rect.minY, t),
                       width: max(1, lerp(a.rect.width, b.rect.width, t)),
                       height: max(1, lerp(a.rect.height, b.rect.height, t)))
        let u = min(1, max(0, t))
        // Share of this role: 1 when both ends are it, crossfading when only one is.
        let mine: (Bool) -> Bool = { role == .sleeve ? $0 : !$0 }
        let share: CGFloat = mine(a.sleeve) && mine(b.sleeve) ? 1 : (mine(b.sleeve) ? u : 1 - u)
        Group {
            switch role {
            case .flat:
                content
                    .frame(width: r.width, height: r.height)
                    .clipShape(RoundedRectangle(cornerRadius: max(0, lerp(a.corner, b.corner, u)), style: .continuous))
                    .shadow(color: a.shadow.mix(with: b.shadow, by: Double(u)),
                            radius: lerp(a.shadowRadius, b.shadowRadius, u), y: lerp(a.shadowY, b.shadowY, u))
            case .sleeve:
                content
                    .frame(width: r.width, height: r.width * SleeveCover.aspect)
                    .frame(width: r.width, height: r.height, alignment: .top)
            }
        }
        .opacity(share)
        .position(x: r.midX, y: r.midY)
    }

    private func lerp(_ a: CGFloat, _ b: CGFloat, _ t: CGFloat) -> CGFloat { a + (b - a) * t }
}

/// The still of the screen being left. Opening: the library fades out over the page coming in.
/// Closing: the page fades out over the library coming back. Fade only: the still holds the tab
/// bar too, so sliding it would show the bar twice.
private struct StillFade: ViewModifier, Animatable {
    var progress: CGFloat
    let isPage: Bool

    nonisolated var animatableData: CGFloat {
        get { progress }
        set { progress = newValue }
    }

    func body(content: Content) -> some View {
        let u = min(1, max(0, progress))
        content.opacity(isPage ? u : 1 - u)
    }
}

/// The page rising into place under the flying cover (its own cover hidden meanwhile).
struct PageReveal: ViewModifier, Animatable {
    var progress: CGFloat

    nonisolated var animatableData: CGFloat {
        get { progress }
        set { progress = newValue }
    }

    func body(content: Content) -> some View {
        content.offset(y: (1 - progress) * CoverFlight.slide)
    }
}

private struct StillView: UIViewRepresentable {
    let view: UIView
    func makeUIView(context: Context) -> UIView {
        let box = UIView()
        box.isUserInteractionEnabled = false
        box.addSubview(view)
        return box
    }
    func updateUIView(_ box: UIView, context: Context) {
        if view.superview !== box { box.subviews.forEach { $0.removeFromSuperview() }; box.addSubview(view) }
        view.frame = CGRect(origin: .zero, size: view.bounds.size)
    }
}

// MARK: - Sources and target

private struct CoverFlightTarget: ViewModifier {
    let id: UUID
    let flight: CoverFlight
    let sleeve: Bool
    let shadow: Color
    @Environment(\.coverFlightScope) private var scope
    func body(content: Content) -> some View {
        content.onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { r in
            flight.reportPage(id, scope: scope, rect: r, look: (CoverFlight.pageCorner(sleeve: sleeve), sleeve, shadow, 30, 16))
        }
    }
}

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
    /// This view is where `id`'s cover rests in the library: report it for the flight. `square`
    /// takes the top square of the frame (a grid cell's cover, above its title).
    func coverFlightSource(_ id: UUID?, scope: CoverFlight.Scope, flight: CoverFlight, corner: CGFloat, sleeve: Bool = false,
                           shadow: Color, radius: CGFloat, y: CGFloat, square: Bool = false) -> some View {
        onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { r in
            guard let id else { return }
            let rect = square ? CGRect(x: r.minX, y: r.minY, width: r.width, height: r.width) : r
            flight.reportSource(id, .init(rect: rect, corner: corner, sleeve: sleeve,
                                          shadow: shadow, shadowRadius: radius, shadowY: y), scope: scope)
        }
    }

    /// The album page's cover: where an opening flight lands and a closing one leaves from.
    func coverFlightTarget(_ id: UUID, flight: CoverFlight, sleeve: Bool, shadow: Color) -> some View {
        modifier(CoverFlightTarget(id: id, flight: flight, sleeve: sleeve, shadow: shadow))
    }
}

// MARK: - The sleeve as a cover (J)

/// The Stack crate's front sleeve, at rest, as a standalone cover: the same face and spine, with
/// the same fold, lean and perspective, so the album page (in Stack mode) holds the very object
/// the crate showed. Its frame is the face; the spine sits just above it, outside the frame.
struct SleeveCover: View {
    let album: Album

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
                StackDeck.sleeveFace(album: album, shade: 0)
                    .frame(width: W, height: W)
                    .projectionEffect(s.face)
            }
            .frame(width: W, height: W)
            .offset(x: -s.bbox.minX, y: -s.bbox.minY)
        }
        .aspectRatio(1 / Self.aspect, contentMode: .fit)
    }
}
#endif

#if os(iOS)
/// Hides, on this screen, the cover whose copy is in the air (one observer per screen).
private struct FlightHiding: ViewModifier {
    @ObservedObject var flight: CoverFlight
    func body(content: Content) -> some View { content.environment(\.hiddenCoverID, flight.hiddenID) }
}

extension View {
    func hidesFlyingCover(_ flight: CoverFlight) -> some View { modifier(FlightHiding(flight: flight)) }
}
#endif
