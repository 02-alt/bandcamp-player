import SwiftUI

// Space, Radius, Palette and `\.palette` come from CabinUI (shared with the Mac).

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
