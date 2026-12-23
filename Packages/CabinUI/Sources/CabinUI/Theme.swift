import SwiftUI

/// Spacing scale (base 4), mirrors the prototype.
/// Use these steps only — never arbitrary values — so padding/stacks share one rhythm.
/// Intent: s1 hairline gaps · s2/s3 within a tight group · s4/s5 between related blocks ·
/// s6/s7 between distinct sections · s8 page-scale breathing room.
public enum Space {
    public static let s1: CGFloat = 4
    public static let s2: CGFloat = 8
    public static let s3: CGFloat = 12
    public static let s4: CGFloat = 16
    public static let s5: CGFloat = 24
    public static let s6: CGFloat = 32
    public static let s7: CGFloat = 48
    public static let s8: CGFloat = 64
    /// The window's side margin, for the header, every page and the player bar alike, so they share
    /// one left and one right edge. Pages don't pick their own.
    public static let page: CGFloat = s5
}

/// Corner radii. By where a thing sits: floating above the page `card`, on the page `sm`, a row or
/// field `row`, a small thumbnail in a row `thumb`.
public enum Radius {
    public static let card: CGFloat = 26
    public static let sm: CGFloat = 16
    public static let row: CGFloat = 10
    public static let thumb: CGFloat = 6
    public static let pill: CGFloat = 999
}

/// Cabin's type scale. On the Mac: the macOS text-style sizes (Large Title 26, Title 22, Title 2 17,
/// Title 3 15, Body 13, Callout 12, Subheadline 11, Caption 10 — the floor), set as plain system fonts
/// rather than `.body` etc. because on macOS the text styles add extra leading (Body lays out at 19pt
/// vs 16pt), which would loosen every tuned layout. On iPhone and iPad the same roles are the system
/// text styles, so every token follows Dynamic Type. Use these instead of `.system(size:)` literals;
/// add `.weight(_:)` / `.monospacedDigit()` as needed.
extension Font {
    #if os(macOS)
    /// The title at the top of a page (Playlists, Wishlist, Settings, an album, an artist).
    public static let uiPageTitle = Font.system(size: 34)
    public static let uiLargeTitle = Font.system(size: 26)
    public static let uiTitle = Font.system(size: 22)
    public static let uiTitle2 = Font.system(size: 17)
    public static let uiTitle3 = Font.system(size: 15)
    public static let uiBody = Font.system(size: 13)
    public static let uiCallout = Font.system(size: 12)
    public static let uiSubheadline = Font.system(size: 11)
    public static let uiCaption = Font.system(size: 10)
    /// A section heading on a page (`SectionTitle`).
    public static let uiSection = Font.system(size: 18)
    #else
    /// The title at the top of a page (Playlists, Wishlist, Settings, an album, an artist).
    public static let uiPageTitle = Font.largeTitle
    public static let uiLargeTitle = Font.title
    public static let uiTitle = Font.title2
    public static let uiTitle2 = Font.title3
    public static let uiTitle3 = Font.headline.weight(.regular)
    public static let uiBody = Font.body
    public static let uiCallout = Font.callout
    public static let uiSubheadline = Font.subheadline
    public static let uiCaption = Font.caption
    /// A section heading on a page (`SectionTitle`).
    public static let uiSection = Font.title3
    #endif
}

/// Monochrome palette resolved from the active color scheme. The two modes are two designs, not one
/// inverted: dark is glass over a near-black page; white is a soft grey wall lit from above, with
/// white objects raised off it by shadow (no outlines) and one black button.
public struct Palette: Sendable {
    public var scheme: ColorScheme
    /// System "Increase contrast": full-strength text, one muted tier, and visible hairlines.
    public var highContrast: Bool = false
    /// Optional per-context ink overrides. A bespoke album skin (teal/ocean wash, a bright sky)
    /// drowns the normal greys, so it swaps in high-contrast inks without changing anything else.
    public var textOverride: Color? = nil
    public var mutedOverride: Color? = nil
    public var muted2Override: Color? = nil
    /// Ink on accent-filled buttons. Defaults to the scheme's, but a light skin's accent is dark
    /// (accent == text == navy), so it can swap in white.
    public var accentInkOverride: Color? = nil

    public init(scheme: ColorScheme, highContrast: Bool = false) {
        self.scheme = scheme
        self.highContrast = highContrast
    }

    public var text: Color {
        if let textOverride { return textOverride }
        if highContrast { return scheme == .dark ? .white : .black }
        return scheme == .dark ? Color(white: 0.96) : Color(white: 0.07)
    }
    public var muted: Color {
        if let mutedOverride { return mutedOverride }
        if highContrast { return scheme == .dark ? Color(white: 0.84) : Color(white: 0.20) }
        return scheme == .dark ? Color(white: 0.74) : Color(white: 0.28)
    }
    // Faintest text tier (section headers, captions, subtitles). Content sits on the cover-tinted
    // ambient (no glass scrim), which shifts the background luminance — so the tiers keep headroom
    // above WCAG AA on the plain page (light: muted 7.8:1, muted2 6.1:1; dark ≈ 9:1) to
    // stay ≥4.5:1 over that wash.
    public var muted2: Color {
        if let muted2Override { return muted2Override }
        if highContrast { return muted }
        return scheme == .dark ? Color(white: 0.70) : Color(white: 0.34)
    }
    public var page: Color      { scheme == .dark ? Color(white: 0.047) : Color(white: 0.925) }
    /// A card, tile or field lying on the page.
    public var card: Color { scheme == .dark ? glassFill : .white }
    public var accent: Color    { text }
    public var accentInk: Color { accentInkOverride ?? (scheme == .dark ? page : .white) }

    public var edge: Color {
        if highContrast { return scheme == .dark ? Color.white.opacity(0.55) : Color.black.opacity(0.55) }
        return scheme == .dark ? Color.white.opacity(0.14) : Color.black.opacity(0.08)
    }
    public var edgeSoft: Color {
        if highContrast { return scheme == .dark ? Color.white.opacity(0.32) : Color.black.opacity(0.32) }
        return scheme == .dark ? Color.white.opacity(0.06) : Color.black.opacity(0.05)
    }
    public var glassFill: Color {
        if highContrast { return scheme == .dark ? Color.white.opacity(0.16) : Color.black.opacity(0.08) }
        return scheme == .dark ? Color.white.opacity(0.06) : Color.white.opacity(0.75)
    }

    public var blob1: Color     { scheme == .dark ? Color.white.opacity(0.10) : .clear }
    public var blob2: Color     { scheme == .dark ? Color.white.opacity(0.05) : .clear }

    /// Text on a `CoverWashCard`: its title, and the quieter lines.
    public var washText: Color  { scheme == .dark ? .white : text }
    public var washMuted: Color { scheme == .dark ? .white.opacity(0.8) : muted }

    /// A cover's drop shadow: the same cast reads much heavier on white than on near-black.
    public func shadow(_ opacity: Double) -> Color { .black.opacity(scheme == .dark ? opacity : opacity * 0.62) }
}

extension Palette {
    /// QA only (`YOIN_PALETTE_STALE=1`): turn off the live-scheme read to reproduce the old bug.
    nonisolated(unsafe) public static var followsLiveScheme = true
}

private struct PaletteKey: EnvironmentKey {
    static let defaultValue = Palette(scheme: .dark)
}

extension EnvironmentValues {
    /// The injected palette, but its light/dark scheme and contrast always come from the LIVE
    /// environment (`colorScheme` / `colorSchemeContrast`), never from the value captured where it
    /// was injected. UIKit-hosted surfaces (toolbar items, the tab bar's bottom accessory, sheet and
    /// full-screen-cover content) don't reliably receive a re-injected custom value when the app
    /// switches appearance, but they DO get the trait-driven `colorScheme` — so reading through it
    /// makes every control follow the Light/Dark toggle immediately. Per-context ink overrides
    /// (album skins) are kept as injected.
    public var palette: Palette {
        get {
            var p = self[PaletteKey.self]
            guard Palette.followsLiveScheme else { return p }
            p.scheme = colorScheme
            p.highContrast = colorSchemeContrast == .increased
            return p
        }
        set { self[PaletteKey.self] = newValue }
    }
}

// MARK: - Page margin

private struct PageMarginKey: EnvironmentKey {
    static let defaultValue: CGFloat = Space.page
}

extension EnvironmentValues {
    /// The side margin every page lays its content on. The Mac uses `Space.page` (24); the iPhone
    /// app sets 20 at compact width and the Mac's 24 at regular width (iPad), once, at the root.
    public var pageMargin: CGFloat {
        get { self[PageMarginKey.self] }
        set { self[PageMarginKey.self] = newValue }
    }
}

extension Space {
    /// The page margin for a width class: 20 on a phone (`compact`), the Mac's 24 otherwise.
    public static func page(compact: Bool) -> CGFloat { compact ? 20 : page }
}

// MARK: - Shared page pieces

extension View {
    /// A card or tile sitting on the page. White mode: a white card raised off the wall by shadow, no
    /// outline. Dark: a faint glass fill with one hairline. `emphasized` for the one card on a page
    /// that asks for something.
    public func cardSurface(_ radius: CGFloat = Radius.sm, emphasized: Bool = false) -> some View {
        modifier(CardSurface(radius: radius, emphasized: emphasized))
    }
    /// The shadow of a cover in a grid or shelf; deeper while `lifted`.
    public func tileShadow(lifted: Bool = false) -> some View {
        modifier(CoverShadow(opacity: lifted ? 0.5 : 0.3, radius: lifted ? 22 : 14, y: lifted ? 16 : 10))
    }
    /// The shadow of the big cover at the top of a page.
    public func heroShadow() -> some View { modifier(CoverShadow(opacity: 0.5, radius: 30, y: 16)) }
    /// For a scroll view inside a page's side margins: it runs to the screen's edges, with its
    /// content still on the margins, so nothing (a cover's shadow, a shelf) is cut off at them.
    public func pageBleed(_ margin: CGFloat = Space.page) -> some View {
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
public struct PageTitle<Detail: View, Trailing: View>: View {
    let text: String
    @ViewBuilder var detail: () -> Detail
    @ViewBuilder var trailing: () -> Trailing
    @Environment(\.palette) private var p

    public init(_ text: String, @ViewBuilder detail: @escaping () -> Detail, @ViewBuilder trailing: @escaping () -> Trailing) {
        self.text = text; self.detail = detail; self.trailing = trailing
    }

    public var body: some View {
        HStack(spacing: Space.s3) {
            HStack(alignment: .firstTextBaseline, spacing: Space.s3) {
                Text(text).font(.uiPageTitle.weight(.bold)).kerning(-0.6).foregroundStyle(p.text)
                    .lineLimit(1).minimumScaleFactor(0.7).accessibilityAddTraits(.isHeader)
                detail()
            }
            Spacer(minLength: Space.s3)
            trailing()
        }
        .frame(minHeight: 44)
    }
}

extension PageTitle where Detail == EmptyView, Trailing == EmptyView {
    public init(_ text: String) { self.init(text, detail: { EmptyView() }, trailing: { EmptyView() }) }
}

extension PageTitle where Detail == EmptyView {
    public init(_ text: String, @ViewBuilder trailing: @escaping () -> Trailing) {
        self.init(text, detail: { EmptyView() }, trailing: trailing)
    }
}

/// The sliding selection in a tab bar or segmented control, in white mode: a raised white key.
public struct LightPill: View {
    public init() {}
    public var body: some View {
        Capsule().fill(LinearGradient(colors: [.white, Color(white: 0.965)], startPoint: .top, endPoint: .bottom))
            .shadow(color: .black.opacity(0.16), radius: 1, y: 1)
            .shadow(color: .black.opacity(0.10), radius: 6, y: 3)
    }
}
