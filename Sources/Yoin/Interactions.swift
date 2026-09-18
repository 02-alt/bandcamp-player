import SwiftUI

/// Shared motion vocabulary so every interaction across the app feels like one system.
enum Motion {
    /// Firm, quick press-in with a touch of overshoot on release.
    static let press = Animation.spring(response: 0.26, dampingFraction: 0.6)
    /// Calm hover fade — no bounce, just a gentle settle.
    static let hover = Animation.easeOut(duration: 0.16)
    /// Springy travel for sliding selections (segmented controls, chips).
    static let glide = Animation.spring(response: 0.34, dampingFraction: 0.78)
    /// Soft lift for cards raising toward the cursor.
    static let lift = Animation.spring(response: 0.34, dampingFraction: 0.72)
    /// Medium settle for content that eases into place (drag-cancel, crossfades, list swaps).
    static let settle = Animation.spring(response: 0.35, dampingFraction: 0.82)
    /// Hero grow/shrink for zoom lightboxes and cover transitions.
    static let zoom = Animation.spring(response: 0.42, dampingFraction: 0.84)
    /// Screen / overlay / panel toggles — a low-bounce spring replacing fixed easeInOut swaps.
    static let screen = Animation.spring(response: 0.4, dampingFraction: 0.9)
}

// MARK: - Universal button feel

/// One button style for the whole app: subtle grow on hover, firm scale-in on press,
/// a hint of brightness, and a link cursor. Replaces bare `.buttonStyle(.plain)`.
struct SoftButtonStyle: ButtonStyle {
    var hoverScale: CGFloat = 1.04
    var pressScale: CGFloat = 0.93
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

        var body: some View {
            configuration.label
                .brightness(hovering && !configuration.isPressed ? brighten : 0)
                .scaleEffect(configuration.isPressed ? pressScale : (hovering ? hoverScale : 1))
                .opacity(configuration.isPressed ? 0.92 : 1)
                .animation(Motion.press, value: configuration.isPressed)
                .animation(Motion.hover, value: hovering)
                .onHover { hovering = $0 }
                .modifier(LinkCursor())
        }
    }
}

extension ButtonStyle where Self == SoftButtonStyle {
    /// Default app button feel.
    static var soft: SoftButtonStyle { .init() }
    /// Tune the feel per-control (e.g. large cards want a smaller grow).
    static func soft(hover: CGFloat = 1.04, press: CGFloat = 0.93, brighten: Double = 0.06) -> SoftButtonStyle {
        .init(hoverScale: hover, pressScale: press, brighten: brighten)
    }
}

/// Shows the pointing-hand cursor over interactive elements (macOS 15+).
/// No-op on iOS (touch has no hover cursor).
struct LinkCursor: ViewModifier {
    func body(content: Content) -> some View {
        #if os(macOS)
        if #available(macOS 15.0, *) { content.pointerStyle(.link) } else { content }
        #else
        content
        #endif
    }
}

// MARK: - Hover modifiers for non-button surfaces

/// Raises a surface toward the cursor with a soft shadow — for cards and covers.
struct HoverLift: ViewModifier {
    var lift: CGFloat = 6
    var scale: CGFloat = 1.03
    var shadow: CGFloat = 22
    @State private var hovering = false

    func body(content: Content) -> some View {
        content
            .scaleEffect(hovering ? scale : 1)
            .offset(y: hovering ? -lift : 0)
            .shadow(color: .black.opacity(hovering ? 0.38 : 0),
                    radius: hovering ? shadow : 0, y: hovering ? lift * 1.6 : 0)
            .animation(Motion.lift, value: hovering)
            .onHover { hovering = $0 }
    }
}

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
    func hoverLift(lift: CGFloat = 6, scale: CGFloat = 1.03, shadow: CGFloat = 22) -> some View {
        modifier(HoverLift(lift: lift, scale: scale, shadow: shadow))
    }
    func hoverHighlight(cornerRadius: CGFloat = Radius.pill, active: Bool = false) -> some View {
        modifier(HoverHighlight(cornerRadius: cornerRadius, active: active))
    }
}
