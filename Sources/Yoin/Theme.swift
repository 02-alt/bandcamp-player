import SwiftUI

/// Spacing scale (base 4), mirrors the prototype.
enum Space {
    static let s2: CGFloat = 8
    static let s3: CGFloat = 12
    static let s4: CGFloat = 16
    static let s5: CGFloat = 24
    static let s6: CGFloat = 32
    static let s7: CGFloat = 48
}

enum Radius {
    static let card: CGFloat = 26
    static let sm: CGFloat = 16
    static let pill: CGFloat = 999
}

/// Monochrome palette resolved from the active color scheme.
struct Palette {
    let scheme: ColorScheme
    /// Optional per-context ink overrides. A bespoke album skin (teal/ocean wash) drowns the
    /// normal muted greys, so it swaps in high-contrast inks without changing anything else.
    var textOverride: Color? = nil
    var mutedOverride: Color? = nil
    var muted2Override: Color? = nil
    /// Ink on accent-filled buttons. Defaults to `page`, but a bespoke skin can override it — a
    /// light skin's accent is dark (accent == text == navy), so `page` (near-black) has no contrast.
    var accentInkOverride: Color? = nil
    /// Settings › Accessibility › Increase Contrast: darker/lighter greys and visible edges.
    var highContrast: Bool = false

    var text: Color      { textOverride ?? (scheme == .dark ? Color(white: 0.96) : Color(white: 0.09)) }
    // Light-mode greys were 0.42 / 0.50 — muted2 failed 4.5:1 on the 0.965 page (3.7:1) for the
    // 10–13 pt captions it's used on. Now ≈6.2:1 / 4.6:1, and stronger still with Increase Contrast.
    var muted: Color {
        mutedOverride ?? (scheme == .dark ? Color(white: highContrast ? 0.80 : 0.63)
                                          : Color(white: highContrast ? 0.24 : 0.36))
    }
    var muted2: Color {
        muted2Override ?? (scheme == .dark ? Color(white: highContrast ? 0.70 : 0.52)
                                           : Color(white: highContrast ? 0.30 : 0.44))
    }
    var page: Color      { scheme == .dark ? Color(white: 0.047) : Color(white: 0.965) }
    var accent: Color    { text }
    var accentInk: Color { accentInkOverride ?? page }

    var edge: Color      { scheme == .dark ? Color.white.opacity(0.14) : Color.white.opacity(0.90) }
    var edgeSoft: Color {
        scheme == .dark ? Color.white.opacity(highContrast ? 0.28 : 0.06) : Color.black.opacity(highContrast ? 0.30 : 0.06)
    }
    // Light chips were white@45% on a near-white page — nearly invisible. A faint grey fill reads.
    var glassFill: Color {
        scheme == .dark ? Color.white.opacity(highContrast ? 0.14 : 0.06)
                        : Color.black.opacity(highContrast ? 0.10 : 0.05)
    }

    var blob1: Color     { scheme == .dark ? Color.white.opacity(0.10) : Color.white.opacity(0.80) }
    var blob2: Color     { scheme == .dark ? Color.white.opacity(0.05) : Color.black.opacity(0.04) }
}

private struct PaletteKey: EnvironmentKey {
    static let defaultValue = Palette(scheme: .dark)
}

extension EnvironmentValues {
    var palette: Palette {
        get { self[PaletteKey.self] }
        set { self[PaletteKey.self] = newValue }
    }
}

// MARK: - Liquid Glass surface (ported from the notch app's "black glass")

/// The signature surface: real `.glassEffect(.regular)` frosting + refraction, with a
/// size-independent scrim for the smoked-black darkness (a glass *tint* is dropped by the
/// system above ~65pt, so the darkness lives in a scrim over the glass, behind content),
/// and a manual top-lit gradient rim that restores the light-catching edge.
struct GlassSurface<S: Shape>: ViewModifier {
    let shape: S
    var interactive: Bool = false
    var glow: Bool = false
    /// Override the smoked backing entirely (colour + opacity). nil = the default per-scheme scrim.
    /// A light, low-opacity tint gives a see-through glass that reads on bright backgrounds.
    var tint: Color? = nil
    @Environment(\.colorScheme) private var scheme

    private var scrim: Color {
        tint ?? (scheme == .dark ? Color.black.opacity(0.55) : Color.white.opacity(0.50))
    }
    private var rim: LinearGradient {
        let top = scheme == .dark ? 0.18 : 0.90
        return LinearGradient(
            colors: [Color.white.opacity(top), Color.white.opacity(top * 0.35)],
            startPoint: .top, endPoint: .bottom
        )
    }

    func body(content: Content) -> some View {
        content
            .background { shape.fill(scrim) }
            .modifier(RealGlass(shape: shape, interactive: interactive))
            .overlay { shape.stroke(rim, lineWidth: 1) }
            .shadow(color: .black.opacity(glow ? 0.5 : 0.28),
                    radius: glow ? 26 : 20, x: 0, y: glow ? 16 : 12)
    }
}

/// Uses Apple's Liquid Glass on macOS 26+, falling back to a material on older systems.
private struct RealGlass<S: Shape>: ViewModifier {
    let shape: S
    var interactive: Bool = false
    func body(content: Content) -> some View {
        if #available(macOS 26.0, *) {
            content.glassEffect(interactive ? .regular.interactive() : .regular, in: shape)
        } else {
            content.background(.ultraThinMaterial, in: shape)
        }
    }
}

extension View {
    /// A rounded-rectangle Liquid Glass panel.
    func glass(radius: CGFloat = Radius.card, glow: Bool = false) -> some View {
        modifier(GlassSurface(shape: RoundedRectangle(cornerRadius: radius, style: .continuous), glow: glow))
    }
    /// Liquid Glass over an arbitrary shape — for circular / capsule controls. `tint` overrides the
    /// smoked backing (e.g. a light low-opacity tint for see-through glass on bright backgrounds).
    func glass<S: Shape>(in shape: S, interactive: Bool = false, glow: Bool = false, tint: Color? = nil) -> some View {
        modifier(GlassSurface(shape: shape, interactive: interactive, glow: glow, tint: tint))
    }
}
