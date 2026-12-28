import SwiftUI
import AppKit
import CabinCore

/// Shared motion vocabulary so every interaction across the app feels like one system.
enum Motion {
    /// Press is asymmetric: in = instant and critically damped (no dip below the target),
    /// out = a gentle settle back. Never bounce on a press.
    static let pressIn = Animation.spring(response: 0.16, dampingFraction: 1.0)
    static let pressOut = Animation.spring(response: 0.30, dampingFraction: 0.86)
    /// Calm hover fade — no bounce, just a gentle settle.
    static let hover = Animation.easeOut(duration: 0.16)
    /// Springy travel for sliding selections (segmented controls, chips).
    static let glide = Animation.spring(response: 0.34, dampingFraction: 0.78)
    /// Apple's "move / reposition" morph — critically damped (no overshoot), response ~0.4.
    /// For tap-driven selections that slide *and* resize, where bounce would feel wrong.
    static let fluid = Animation.spring(response: 0.4, dampingFraction: 1.0)
    /// The floating player shrinking on scroll and coming back: SwiftUI's system spring (`.smooth`,
    /// 0.5 s, no bounce) — the one the system's own Liquid Glass placement changes use.
    static let minimize = Animation.smooth
    /// Crate cover flip / swipe — the one spring every flip path uses.
    static let flip = Animation.spring(response: 0.35, dampingFraction: 0.86)
    /// Soft lift for cards raising toward the cursor.
    static let lift = Animation.spring(response: 0.34, dampingFraction: 0.72)
}

/// Bounces a symbol only when it becomes "on" for the same item — a like, not an unlike, and not
/// because playback moved to a track (or the crate to an album) that happens to be liked.
struct BounceOnLike: ViewModifier {
    let liked: Bool
    let item: AnyHashable?
    @State private var bursts = 0

    private struct Key: Equatable { let item: AnyHashable?; let liked: Bool }

    func body(content: Content) -> some View {
        content
            .symbolEffect(.bounce, value: bursts)
            .onChange(of: Key(item: item, liked: liked)) { old, new in
                if old.item == new.item && !old.liked && new.liked { bursts += 1 }
            }
    }
}

extension View {
    func bounceOnLike(_ liked: Bool, item: AnyHashable?) -> some View {
        modifier(BounceOnLike(liked: liked, item: item))
    }
}

/// Press-depth tokens — the only scales a press may use (no raw literals).
enum Press {
    /// Icons, pills, small chips.
    static let small: CGFloat = 0.94
    /// The default.
    static let medium: CGFloat = 0.96
    /// Full-width buttons and cards.
    static let large: CGFloat = 0.98
    /// Hero art and big surfaces.
    static let surface: CGFloat = 0.99
}

// MARK: - Universal button feel

/// One button style for the whole app: a hint of brightness on hover (Mac controls don't grow),
/// an asymmetric scale-in on press, and a link cursor. Replaces bare `.buttonStyle(.plain)`.
struct SoftButtonStyle: ButtonStyle {
    var hoverScale: CGFloat = 1.0
    var pressScale: CGFloat = Press.medium
    var brighten: Double = 0.06

    func makeBody(configuration: Configuration) -> some View {
        SoftButton(configuration: configuration,
                   hoverScale: hoverScale, pressScale: pressScale, brighten: brighten)
    }

    private struct SoftButton: View {
        let configuration: Configuration
        let hoverScale: CGFloat
        let pressScale: CGFloat
        let brighten: Double
        @State private var hovering = false

        /// Most call sites pass `hover: 1.0, brighten: 0` (cards and rows that draw their own hover),
        /// where tracking hover changes nothing visible. Skipping it there drops a hover region per
        /// row/card — SwiftUI re-hit-tests every hover region on each frame of a scroll.
        private var tracksHover: Bool { hoverScale != 1 || brighten != 0 }

        var body: some View {
            if tracksHover {
                configuration.label
                    .brightness(hovering && !configuration.isPressed ? brighten : 0)
                    .scaleEffect(configuration.isPressed ? pressScale : (hovering ? hoverScale : 1))
                    .opacity(configuration.isPressed ? 0.92 : 1)
                    .animation(configuration.isPressed ? Motion.pressIn : Motion.pressOut, value: configuration.isPressed)
                    .animation(Motion.hover, value: hovering)
                    .onHover { hovering = $0 }
                    .modifier(LinkCursor())
            } else {
                configuration.label
                    .scaleEffect(configuration.isPressed ? pressScale : 1)
                    .opacity(configuration.isPressed ? 0.92 : 1)
                    .animation(configuration.isPressed ? Motion.pressIn : Motion.pressOut, value: configuration.isPressed)
                    .modifier(LinkCursor())
            }
        }
    }
}

extension ButtonStyle where Self == SoftButtonStyle {
    /// Default app button feel.
    static var soft: SoftButtonStyle { .init() }
    /// Tune the feel per-control (e.g. large cards want a smaller grow).
    static func soft(hover: CGFloat = 1.0, press: CGFloat = Press.medium, brighten: Double = 0.06) -> SoftButtonStyle {
        .init(hoverScale: hover, pressScale: press, brighten: brighten)
    }
}

/// Native Liquid Glass button (macOS 26+): `.glass`, or `.glassProminent` for the primary action.
/// Falls back to the soft press style on older systems, where the label keeps its own look.
/// Tints are explicit because RootView sets a white `.tint` app-wide, which would otherwise fill
/// every glass button solid white.
struct GlassButton: ViewModifier {
    var prominent = false
    var shape: ButtonBorderShape = .capsule
    @Environment(\.palette) private var p
    @Environment(\.controlActiveState) private var activeState

    func body(content: Content) -> some View {
        if #available(macOS 26.0, *) {
            if prominent {
                // macOS drops the prominent tint in a background window, leaving plain light glass —
                // the page-coloured ink then vanished (white on white in Light mode). Switch the
                // ink to the text colour while inactive so the label stays legible.
                content.buttonStyle(.glassProminent).buttonBorderShape(shape)
                    .tint(p.accent).foregroundStyle(activeState == .inactive ? p.text : p.accentInk)
            } else if p.scheme == .light {
                // White mode: a raised white key, not grey glass.
                content.buttonStyle(.glass).buttonBorderShape(shape)
                    .tint(nil).foregroundStyle(p.text)
                    .background(shape.fill(.white).shadow(color: .black.opacity(0.14), radius: 1, y: 0.5)
                        .shadow(color: .black.opacity(0.09), radius: 6, y: 3))
            } else {
                content.buttonStyle(.glass).buttonBorderShape(shape)
                    .tint(nil).foregroundStyle(p.text)
            }
        } else if prominent {
            // macOS 14/15: the native bordered styles (they honour control size, Increase Contrast
            // and Reduce Transparency) — the old 6%-white chip read as floating text.
            content.buttonStyle(.borderedProminent).buttonBorderShape(shape)
                .tint(p.accent).foregroundStyle(p.accentInk)
        } else {
            content.buttonStyle(.bordered).buttonBorderShape(shape).foregroundStyle(p.text)
        }
    }
}

/// A button that sits on a glass panel (toast, map panels, Crate caption, select bar). Glass on glass
/// is out, so these use the system bordered styles on every macOS: `.borderedProminent` in the
/// monochrome accent for the panel's main action, `.bordered` otherwise. `destructive` fills red.
struct OnGlassButton: ViewModifier {
    var prominent = false
    var destructive = false
    var shape: ButtonBorderShape = .capsule
    @Environment(\.palette) private var p
    @Environment(\.controlActiveState) private var activeState

    func body(content: Content) -> some View {
        if destructive {
            content.buttonStyle(.borderedProminent).buttonBorderShape(shape)
                .tint(.red).foregroundStyle(.white)
        } else if prominent {
            content.buttonStyle(.borderedProminent).buttonBorderShape(shape)
                .tint(p.accent).foregroundStyle(activeState == .inactive ? p.text : p.accentInk)
        } else {
            content.buttonStyle(.bordered).buttonBorderShape(shape).foregroundStyle(p.text)
        }
    }
}

extension View {
    /// Native Liquid Glass for a floating panel, nothing painted around it: `.glassEffect(.regular)`
    /// on macOS 26, the old material + hairline + shadow before it, an opaque fill under Reduce
    /// Transparency (see GlassSurface `pure`).
    func panelGlass<S: Shape>(in shape: S) -> some View {
        glass(in: shape, pure: true)
    }
}

/// Groups neighbouring glass controls in one `GlassEffectContainer` (macOS 26) so they sample and
/// render as a set — consistent blending, cheaper. `blend` is the gap below which shapes start to
/// merge; keep it under the row's spacing so buttons stay distinct. A no-op before macOS 26.
struct GlassGroup<Content: View>: View {
    var blend: CGFloat = 4
    @ViewBuilder var content: Content
    var body: some View {
        if #available(macOS 26.0, *) { GlassEffectContainer(spacing: blend) { content } } else { content }
    }
}

/// Pre–macOS 26 stand-in for the glass button styles: the app's flat chip look (padding + filled
/// capsule/circle), since `.soft` alone draws no chrome and the converted labels carry none.
struct LegacyGlassChrome: ViewModifier {
    let fill: Color
    let ink: Color
    var stroke: Color = .clear
    var shape: ButtonBorderShape = .capsule

    func body(content: Content) -> some View {
        content
            .foregroundStyle(ink)
            .padding(.vertical, 8)
            .padding(.horizontal, shape == .circle ? 8 : 14)
            .background(shape.fill(fill))
            .overlay(shape.stroke(stroke, lineWidth: 1))
            .buttonStyle(.soft)
    }
}

extension View {
    /// A round, icon-only native glass button (see GlassButton), sized by `side`.
    func glassIconButton(side: CGFloat = 36) -> some View {
        modifier(GlassButton(shape: .circle)).controlSize(side >= 40 ? .extraLarge : .large)
    }
}

/// Shows the pointing-hand cursor over interactive elements (macOS 15+).
struct LinkCursor: ViewModifier {
    func body(content: Content) -> some View {
        if #available(macOS 15.0, *) { content.pointerStyle(.link) } else { content }
    }
}

// MARK: - Custom hover tooltip

/// A styled hover tooltip — the app's own take on a "what does this do" hint, replacing the
/// system `.help()` tooltip on icon-only controls. Fades a small glass chip in above the
/// control after a short dwell, draws outside the layout (no reflow, ignores hits), and also
/// serves as the VoiceOver label so it doubles as accessibility text.
struct Tooltip: ViewModifier {
    let text: String
    /// Dwell before the tip appears, matching the native tooltip's "settled cursor" feel.
    var delay: Duration = .milliseconds(500)
    @Environment(\.palette) private var p
    @Environment(\.colorScheme) private var scheme
    @State private var hovering = false
    @State private var show = false

    private var chipFill: Color { scheme == .dark ? Color(white: 0.16) : Color(white: 1.0) }

    func body(content: Content) -> some View {
        content
            .onHover { hovering = $0 }
            .task(id: hovering) {
                guard hovering, !text.isEmpty else { show = false; return }
                try? await Task.sleep(for: delay)
                guard !Task.isCancelled else { return }
                withAnimation(Motion.hover) { show = true }
            }
            .onChange(of: hovering) { _, now in
                if !now { withAnimation(Motion.hover) { show = false } }
            }
            .overlay(alignment: .top) {
                if show {
                    Text(text)
                        .font(.uiSubheadline.weight(.medium))
                        .foregroundStyle(p.text)
                        .lineLimit(1)
                        .fixedSize()
                        .padding(.vertical, 4).padding(.horizontal, 8)
                        .background(
                            RoundedRectangle(cornerRadius: Radius.row, style: .continuous)
                                .fill(chipFill)
                                .overlay(RoundedRectangle(cornerRadius: Radius.row, style: .continuous)
                                    .strokeBorder(p.edgeSoft, lineWidth: 1))
                                .shadow(color: .black.opacity(0.28), radius: 8, x: 0, y: 4)
                        )
                        // Redefine this overlay's own top guide to its bottom-edge + gap, so the
                        // chip sits fully above the control (8pt clearance) with no measuring.
                        .alignmentGuide(.top) { d in d[.bottom] + 8 }
                        .allowsHitTesting(false)
                        .transition(.opacity.combined(with: .offset(y: 4)))
                        .zIndex(1)
                }
            }
            .accessibilityLabel(text)
    }
}

extension View {
    /// Show a styled hover tooltip (see `Tooltip`) — use on icon-only controls in place of
    /// the system `.help()`. Also sets the accessibility label.
    func tip(_ text: String) -> some View { modifier(Tooltip(text: text)) }

    /// Grow a glyph-sized button's click area by `inset` on every side (a 14pt symbol → ~28pt, the
    /// macOS control size) without changing its layout footprint, so tight toolbars keep their
    /// spacing. Apply to the button's label.
    func hitPadding(_ inset: CGFloat = 7) -> some View {
        padding(inset).contentShape(Rectangle()).padding(-inset)
    }
}

// MARK: - Hover modifiers for non-button surfaces

/// Fades a soft fill in behind a row/chip on hover (used for inactive nav items).
struct HoverHighlight: ViewModifier {
    var cornerRadius: CGFloat = Radius.pill
    var active: Bool = false
    @Environment(\.palette) private var p
    @State private var hovering = false

    func body(content: Content) -> some View {
        content
            .background(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .fill(p.glassFill)
                    .opacity(!active && hovering ? 1 : 0)
            )
            .animation(Motion.hover, value: hovering)
            .onHover { hovering = $0 }
    }
}

extension View {
    func hoverHighlight(cornerRadius: CGFloat = Radius.pill, active: Bool = false) -> some View {
        modifier(HoverHighlight(cornerRadius: cornerRadius, active: active))
    }
}

// MARK: - Trackpad scroll / two-finger swipe

/// Delivers trackpad two-finger swipe (and mouse-wheel) scroll to any SwiftUI view
/// without stealing clicks or drags. Only `.scrollWheel` events hit the overlay —
/// every other event passes straight through to the gestures beneath it, matching the
/// hit-test trick used by the right-click catcher.
struct ScrollWheelHandler: ViewModifier {
    /// `dx`/`dy` are scroll deltas in points (natural: swipe left → dx < 0, wheel down → dy < 0).
    /// `precise` is true for trackpad / Magic Mouse pixel deltas, false for a notched wheel.
    /// `ended` marks the end of a gesture / momentum so callers can reset accumulators.
    let onScroll: (_ dx: CGFloat, _ dy: CGFloat, _ precise: Bool, _ ended: Bool) -> Void

    func body(content: Content) -> some View {
        content.overlay(ScrollWheelRep(onScroll: onScroll))
    }

    private struct ScrollWheelRep: NSViewRepresentable {
        let onScroll: (CGFloat, CGFloat, Bool, Bool) -> Void
        func makeNSView(context: Context) -> Catcher { let v = Catcher(); v.onScroll = onScroll; return v }
        func updateNSView(_ v: Catcher, context: Context) { v.onScroll = onScroll }

        final class Catcher: NSView {
            var onScroll: ((CGFloat, CGFloat, Bool, Bool) -> Void)?

            // Only claim scroll-wheel events; pass clicks/drags through to SwiftUI below.
            override func hitTest(_ point: NSPoint) -> NSView? {
                NSApp.currentEvent?.type == .scrollWheel ? super.hitTest(point) : nil
            }

            override func scrollWheel(with event: NSEvent) {
                let precise = event.hasPreciseScrollingDeltas
                let dx = precise ? event.scrollingDeltaX : event.deltaX
                let dy = precise ? event.scrollingDeltaY : event.deltaY
                let ended = event.phase == .ended || event.momentumPhase == .ended
                onScroll?(dx, dy, precise, ended)
            }
        }
    }
}

extension View {
    /// Handle trackpad two-finger swipes / scroll-wheel over this view. See `ScrollWheelHandler`.
    func onScrollWheel(_ handler: @escaping (_ dx: CGFloat, _ dy: CGFloat, _ precise: Bool, _ ended: Bool) -> Void) -> some View {
        modifier(ScrollWheelHandler(onScroll: handler))
    }
}
