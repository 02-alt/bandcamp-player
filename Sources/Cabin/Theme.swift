import SwiftUI
import CabinCore

/// Spacing scale (base 4), mirrors the prototype.
/// Use these steps only — never arbitrary values — so padding/stacks share one rhythm.
/// Intent: s1 hairline gaps · s2/s3 within a tight group · s4/s5 between related blocks ·
/// s6/s7 between distinct sections · s8 page-scale breathing room.
enum Space {
    static let s1: CGFloat = 4
    static let s2: CGFloat = 8
    static let s3: CGFloat = 12
    static let s4: CGFloat = 16
    static let s5: CGFloat = 24
    static let s6: CGFloat = 32
    static let s7: CGFloat = 48
    static let s8: CGFloat = 64
    /// The window's side margin, for the header, every page and the player bar alike, so they share
    /// one left and one right edge. Pages don't pick their own.
    static let page: CGFloat = s5
}

/// Corner radii. By where a thing sits: floating above the page `card`, on the page `sm`, a row or
/// field `row`, a small thumbnail in a row `thumb`.
enum Radius {
    static let card: CGFloat = 26
    static let sm: CGFloat = 16
    static let row: CGFloat = 10
    static let thumb: CGFloat = 6
    static let pill: CGFloat = 999
}

/// Cabin's type scale: the macOS text-style sizes (Large Title 26, Title 22, Title 2 17, Title 3 15,
/// Body 13, Callout 12, Subheadline 11, Caption 10 — the floor). Set as plain system fonts rather
/// than `.body` etc. because on macOS the text styles add extra leading (Body lays out at 19pt vs
/// 16pt), which would loosen every tuned layout. Use these instead of `.system(size:)` literals;
/// add `.weight(_:)` / `.monospacedDigit()` as needed.
extension Font {
    /// The title at the top of a page (Playlists, Wishlist, Settings, an album, an artist).
    static let uiPageTitle = Font.system(size: 34)
    static let uiLargeTitle = Font.system(size: 26)
    static let uiTitle = Font.system(size: 22)
    static let uiTitle2 = Font.system(size: 17)
    static let uiTitle3 = Font.system(size: 15)
    static let uiBody = Font.system(size: 13)
    static let uiCallout = Font.system(size: 12)
    static let uiSubheadline = Font.system(size: 11)
    static let uiCaption = Font.system(size: 10)
}

/// Monochrome palette resolved from the active color scheme. The two modes are two designs, not one
/// inverted: dark is glass over a near-black page; white is a soft grey wall lit from above, with
/// white objects raised off it by shadow (no outlines) and one black button.
struct Palette {
    let scheme: ColorScheme
    /// System "Increase contrast": full-strength text, one muted tier, and visible hairlines.
    var highContrast: Bool = false

    var text: Color      {
        if highContrast { return scheme == .dark ? .white : .black }
        return scheme == .dark ? Color(white: 0.96) : Color(white: 0.07)
    }
    var muted: Color     {
        if highContrast { return scheme == .dark ? Color(white: 0.84) : Color(white: 0.20) }
        return scheme == .dark ? Color(white: 0.74) : Color(white: 0.28)
    }
    // Faintest text tier (section headers, captions, subtitles). Content sits on the cover-tinted
    // ambient (no glass scrim), which shifts the background luminance — so the tiers keep headroom
    // above WCAG AA on the plain page (light: muted 7.8:1, muted2 6.1:1; dark ≈ 9:1) to
    // stay ≥4.5:1 over that wash.
    var muted2: Color    {
        if highContrast { return muted }
        return scheme == .dark ? Color(white: 0.70) : Color(white: 0.34)
    }
    var page: Color      { scheme == .dark ? Color(white: 0.047) : Color(white: 0.925) }
    /// A card, tile or field lying on the page.
    var card: Color { scheme == .dark ? glassFill : .white }
    var accent: Color    { text }
    var accentInk: Color { scheme == .dark ? page : .white }

    var edge: Color      {
        if highContrast { return scheme == .dark ? Color.white.opacity(0.55) : Color.black.opacity(0.55) }
        return scheme == .dark ? Color.white.opacity(0.14) : Color.black.opacity(0.08)
    }
    var edgeSoft: Color  {
        if highContrast { return scheme == .dark ? Color.white.opacity(0.32) : Color.black.opacity(0.32) }
        return scheme == .dark ? Color.white.opacity(0.06) : Color.black.opacity(0.05)
    }
    var glassFill: Color {
        if highContrast { return scheme == .dark ? Color.white.opacity(0.16) : Color.black.opacity(0.08) }
        return scheme == .dark ? Color.white.opacity(0.06) : Color.white.opacity(0.75)
    }

    var blob1: Color     { scheme == .dark ? Color.white.opacity(0.10) : .clear }
    var blob2: Color     { scheme == .dark ? Color.white.opacity(0.05) : .clear }

    /// Text on a `CoverWashCard`: its title, and the quieter lines.
    var washText: Color  { scheme == .dark ? .white : text }
    var washMuted: Color { scheme == .dark ? .white.opacity(0.8) : muted }

    /// A cover's drop shadow: the same cast reads much heavier on white than on near-black.
    func shadow(_ opacity: Double) -> Color { .black.opacity(scheme == .dark ? opacity : opacity * 0.62) }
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
    /// Pure system Liquid Glass: drop the darkening scrim and heavy drop shadow so the real
    /// `.glassEffect` refraction reads clean (like the native tab-bar pill), instead of being
    /// muted by a smoked-black fill. Only affects macOS 26 with transparency on; the material
    /// fallback and Reduce-Transparency substitute are unchanged.
    var pure: Bool = false
    /// Cover-derived colour to bleed through the glass. When set, the darkening scrim is
    /// lightened and tinted so the ambient wash behind the panel reads through the frost.
    var tint: Color? = nil
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparencySetting
    @Environment(\.colorSchemeContrast) private var contrast
    /// Reduce Transparency or Increase Contrast → the opaque surface, so text never sits on frost.
    private var reduceTransparency: Bool { reduceTransparencySetting || contrast == .increased }

    private var scrim: Color {
        // A tinted panel keeps a thinner scrim so the colour behind shows; untinted keeps
        // the original smoked-black darkness.
        let dark = tint == nil ? 0.55 : 0.40
        let light = tint == nil ? 0.50 : 0.38
        return scheme == .dark ? Color.black.opacity(dark) : Color.white.opacity(light + 0.2)
    }
    private var rim: LinearGradient {
        // On white the edge has to be a grey line; a white one vanishes.
        let edge = scheme == .dark ? Color.white : Color.black
        let top = scheme == .dark ? 0.18 : 0.08
        return LinearGradient(
            colors: [edge.opacity(top), edge.opacity(scheme == .dark ? top * 0.35 : 0.12)],
            startPoint: .top, endPoint: .bottom
        )
    }

    // True when real Liquid Glass is drawn (macOS 26, transparency on). System glass brings its
    // own specular edge and depth, so the painted rim/shadow (which only made sense over the old
    // material) are dropped there — stacking them doubled the edge and muted the refraction.
    private var realGlass: Bool {
        guard !reduceTransparency else { return false }
        if #available(macOS 26.0, *) { return true }
        return false
    }
    // Real glass with `pure` — the case where the scrim can go too without losing legibility.
    private var pureGlass: Bool { pure && realGlass }

    func body(content: Content) -> some View {
        content
            .background {
                if reduceTransparency {
                    // Opaque substitute so the frost never shows through when the user asks
                    // for reduced transparency — this is the surface that keeps text legible.
                    shape.fill(scheme == .dark ? Color(white: 0.13) : Color(white: 0.97))
                    if let tint { shape.fill(tint.opacity(scheme == .dark ? 0.28 : 0.20)) }
                } else if pureGlass {
                    // No scrim: let the system glass refract cleanly. Only an optional tint bleeds.
                    if let tint {
                        shape.fill(tint.opacity(scheme == .dark ? 0.14 : 0.10))
                            .blendMode(.plusLighter)
                    }
                } else {
                    shape.fill(scrim)
                    if let tint {
                        shape.fill(tint.opacity(scheme == .dark ? 0.22 : 0.16))
                            .blendMode(.plusLighter)
                    }
                }
            }
            .modifier(RealGlass(shape: shape, interactive: interactive, disabled: reduceTransparency))
            .overlay { if !realGlass { shape.stroke(rim, lineWidth: 1) } }
            // Floating drawers/panels (`glow`) keep a soft lift off the page on real glass; chips
            // and bars rely on the system's own depth.
            .shadow(color: .black.opacity(realGlass ? (glow ? 0.22 : 0) : (glow ? 0.5 : 0.28)),
                    radius: realGlass ? 18 : (glow ? 26 : 20), x: 0, y: realGlass ? 8 : (glow ? 16 : 12))
    }
}

/// Uses Apple's Liquid Glass on macOS 26+, falling back to a material on older systems.
private struct RealGlass<S: Shape>: ViewModifier {
    let shape: S
    var interactive: Bool = false
    /// When true (Reduce Transparency), skip the frosting entirely — the caller has already
    /// supplied an opaque background.
    var disabled: Bool = false
    func body(content: Content) -> some View {
        if disabled {
            content
        } else if #available(macOS 26.0, *) {
            content.glassEffect(interactive ? .regular.interactive() : .regular, in: shape)
        } else {
            content.background(.ultraThinMaterial, in: shape)
        }
    }
}

extension View {
    /// A rounded-rectangle Liquid Glass panel. Pass `tint` to bleed the ambient cover
    /// colour through the frost.
    func glass(radius: CGFloat = Radius.card, glow: Bool = false, tint: Color? = nil) -> some View {
        modifier(GlassSurface(shape: RoundedRectangle(cornerRadius: radius, style: .continuous), glow: glow, tint: tint))
    }
    /// Liquid Glass over an arbitrary shape — for circular / capsule controls.
    func glass<S: Shape>(in shape: S, interactive: Bool = false, glow: Bool = false, tint: Color? = nil, pure: Bool = false) -> some View {
        modifier(GlassSurface(shape: shape, interactive: interactive, glow: glow, pure: pure, tint: tint))
    }
}

// MARK: - Shared page pieces

extension View {
    /// A card or tile sitting on the page: flat fill, one hairline. `emphasized` for the one card on
    /// a page that asks for something.
    func cardSurface(_ radius: CGFloat = Radius.sm, emphasized: Bool = false) -> some View {
        modifier(CardSurface(radius: radius, emphasized: emphasized))
    }
    /// The shadow of a cover in a grid or shelf; deeper while `lifted` toward the pointer.
    func tileShadow(lifted: Bool = false) -> some View { modifier(CoverShadow(opacity: lifted ? 0.5 : 0.3, radius: lifted ? 22 : 14, y: lifted ? 16 : 10)) }
    /// The shadow of the big cover at the top of a page.
    func heroShadow() -> some View { modifier(CoverShadow(opacity: 0.5, radius: 30, y: 16)) }
    /// Content fades out as it scrolls up under a pinned title instead of being cut. The fade is the
    /// height of the gap above the content (`Space.s4`), so nothing is faded at rest.
    func dissolveTop() -> some View {
        mask(VStack(spacing: 0) {
            LinearGradient(colors: [.clear, .black], startPoint: .top, endPoint: .bottom).frame(height: Space.s4)
            Color.black
        }
        // The mask lays out inside the safe area, so without this it ends at the floating player's
        // top and cuts off a page that runs on under the player (`runsUnderPlayer()`).
        .ignoresSafeArea(.container, edges: .bottom))
    }
    /// For a scroll view inside a page's side margins: it runs to the window's edges, with its
    /// content still on the margins, so nothing (a cover's shadow, a shelf) is cut off at them.
    func pageBleed(_ margin: CGFloat = Space.page) -> some View {
        contentMargins(.horizontal, margin, for: .scrollContent).padding(.horizontal, -margin)
    }
}

private struct CardSurface: ViewModifier {
    let radius: CGFloat
    let emphasized: Bool
    @Environment(\.palette) private var p
    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        if p.scheme == .light {
            content
                .background(shape.fill(p.card)
                    .shadow(color: .black.opacity(0.07), radius: 1, y: 1)
                    .shadow(color: .black.opacity(emphasized ? 0.12 : 0.07), radius: emphasized ? 20 : 14, y: emphasized ? 10 : 6))
                .overlay { if p.highContrast { shape.strokeBorder(p.edge, lineWidth: 1).allowsHitTesting(false) } }
        } else {
            content
                .background(shape.fill(emphasized ? p.accent.opacity(0.10) : p.glassFill))
                .overlay(shape.strokeBorder(emphasized ? p.edge : p.edgeSoft, lineWidth: 1).allowsHitTesting(false))
        }
    }
}

private struct CoverShadow: ViewModifier {
    let opacity: Double, radius: CGFloat, y: CGFloat
    @Environment(\.palette) private var p
    func body(content: Content) -> some View { content.shadow(color: p.shadow(opacity), radius: radius, y: y) }
}

/// The row at the top of a page: its title, a quiet detail beside it, and buttons on the right. One
/// height with or without buttons, so titles sit at the same spot on every page.
struct PageTitle<Detail: View, Trailing: View>: View {
    let text: String
    @ViewBuilder var detail: () -> Detail
    @ViewBuilder var trailing: () -> Trailing
    @Environment(\.palette) private var p

    var body: some View {
        HStack(spacing: Space.s3) {
            HStack(alignment: .firstTextBaseline, spacing: Space.s3) {
                Text(text).font(.uiPageTitle.weight(.bold)).kerning(-0.6).foregroundStyle(p.text)
                    .lineLimit(1).accessibilityAddTraits(.isHeader)
                detail()
            }
            Spacer(minLength: Space.s3)
            trailing()
        }
        .frame(height: 44)
    }
}

/// The sliding selection in a tab bar or segmented control, in white mode: a raised white key.
struct LightPill: View {
    var body: some View {
        Capsule().fill(LinearGradient(colors: [.white, Color(white: 0.965)], startPoint: .top, endPoint: .bottom))
            .shadow(color: .black.opacity(0.16), radius: 1, y: 1)
            .shadow(color: .black.opacity(0.10), radius: 6, y: 3)
    }
}

/// The gap after a scrolling page's last row. Space in the content, not a bottom `contentMargins`:
/// with a margin the system draws its scroll edge that much above the player bar, as a hard line.
extension View {
    /// A page's scroll view runs on under the floating player to the window's edge (the player is a
    /// plain bottom inset, so a scroll view otherwise stops at its top). Give the content's end
    /// `state.playerBarHeight` of extra room so the last row still scrolls clear of the capsule.
    func runsUnderPlayer() -> some View { ignoresSafeArea(.container, edges: .bottom) }
}

struct BottomRoom: View {
    var height: CGFloat
    var body: some View { Color.clear.frame(height: height) }
}

/// A wide card washed in its own covers, blurred. Dark mode dims them for white text; white mode is a
/// white card that only takes their colour (like the page, see `LitWall`), with dark text.
struct CoverWashCard<Art: View, Content: View>: View {
    let width: CGFloat
    let height: CGFloat
    @ViewBuilder var art: () -> Art
    @ViewBuilder var content: () -> Content
    @Environment(\.palette) private var p

    var body: some View {
        let light = p.scheme == .light
        let shape = RoundedRectangle(cornerRadius: Radius.sm, style: .continuous)
        ZStack(alignment: .bottomLeading) {
            ZStack {
                if light { Color(white: 0.97) }
                art()
                    .frame(width: width, height: height).clipped()
                    .blur(radius: 26).scaleEffect(1.25)
                    .saturation(light ? 1.5 : 1)
                    .blendMode(light ? .color : .normal)
                    .opacity(light ? 0.7 : 1)
                if !light {
                    LinearGradient(colors: [.black.opacity(0.25), .black.opacity(0.05), .black.opacity(0.7)],
                                   startPoint: .top, endPoint: .bottom)
                }
            }
            .frame(width: width, height: height)
            .compositingGroup()
            content()
        }
        .frame(width: width, height: height)
        .clipShape(shape)
        .background { if light { shape.fill(.white).shadow(color: .black.opacity(0.09), radius: 14, y: 6) } }
        .contentShape(shape)
    }
}
