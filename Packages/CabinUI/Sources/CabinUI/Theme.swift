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

/// Cabin's type scale: the macOS text-style sizes (Large Title 26, Title 22, Title 2 17, Title 3 15,
/// Body 13, Callout 12, Subheadline 11, Caption 10 — the floor). Set as plain system fonts rather
/// than `.body` etc. because on macOS the text styles add extra leading (Body lays out at 19pt vs
/// 16pt), which would loosen every tuned layout. Use these instead of `.system(size:)` literals;
/// add `.weight(_:)` / `.monospacedDigit()` as needed.
extension Font {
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
}

/// Monochrome palette resolved from the active color scheme. The two modes are two designs, not one
/// inverted: dark is glass over a near-black page; white is a soft grey wall lit from above, with
/// white objects raised off it by shadow (no outlines) and one black button.
public struct Palette: Sendable {
    public let scheme: ColorScheme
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

private struct PaletteKey: EnvironmentKey {
    static let defaultValue = Palette(scheme: .dark)
}

extension EnvironmentValues {
    public var palette: Palette {
        get { self[PaletteKey.self] }
        set { self[PaletteKey.self] = newValue }
    }
}
