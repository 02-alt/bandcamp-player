import SwiftUI

// Space, Radius, Palette, `\.palette`, the page pieces (cardSurface, PageTitle, CoverGrid) and the
// ambient background come from CabinUI (shared with the Mac); the app-side wiring is at the bottom.

// MARK: - Liquid Glass surface

/// The shared surface: plain native `.glassEffect(.regular)`, with nothing painted around it.
/// The system draws the frosting, refraction, rim light and depth (and handles Reduce
/// Transparency), so there's no scrim, gradient rim or drop shadow here any more — the Mac
/// already dropped them on real glass. `tint` tints the glass itself (`.regular.tint`).
struct GlassSurface<S: Shape>: ViewModifier {
    let shape: S
    var interactive: Bool = false
    /// Kept so call sites read the same; native glass draws its own depth, so it's a no-op now.
    var glow: Bool = false
    var tint: Color? = nil

    @available(macOS 26.0, *)
    private var style: Glass {
        var g = Glass.regular
        if let tint { g = g.tint(tint) }
        return g.interactive(interactive)
    }

    func body(content: Content) -> some View {
        if #available(macOS 26.0, *) {
            content.glassEffect(style, in: shape)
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
    /// Liquid Glass over an arbitrary shape — for circular / capsule controls. `tint` tints the
    /// glass (e.g. a light low-opacity tint for see-through glass on bright backgrounds).
    func glass<S: Shape>(in shape: S, interactive: Bool = false, glow: Bool = false, tint: Color? = nil) -> some View {
        modifier(GlassSurface(shape: shape, interactive: interactive, glow: glow, tint: tint))
    }
}

// MARK: - The shared background

extension CoverWash {
    /// The colours of an album's cover (embedded artwork, else the cached / downloaded remote cover).
    /// Nil when it has no artwork or it can't be loaded.
    static func load(_ album: Album) async -> CoverWash? {
        var image: PlatformImage?
        if let d = album.artworkData {
            image = await ArtworkCache.embedded(id: album.id, data: d)
        } else if let url = album.artworkURL {
            image = await ArtworkCache.remote(url)
        }
        #if canImport(UIKit)
        guard let cg = image?.cgImage else { return nil }
        #else
        guard let cg = image?.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return nil }
        #endif
        return await CoverWash.read(cg)
    }
}

/// Every screen's background: CabinUI's `AmbientBackground`, fed by the app. It follows the playing
/// album (the dark glow / white wall take its cover's colour, its bespoke skin shows when it has
/// one); pass `album` for a page about one album (the album page), which takes that cover instead.
/// `themed: false` gives the plain page (the Recap).
struct CabinBackground: View {
    @EnvironmentObject private var state: AppState
    @Environment(\.palette) private var p
    var album: Album? = nil
    var themed: Bool = true
    /// Already read (Received loads both before it shows): drawn from the first frame.
    var wash: CoverWash? = nil
    var art: PlatformImage? = nil
    @State private var ownWash: CoverWash?

    var body: some View {
        let subject = album ?? state.nowPlayingAlbum
        let followsPlayer = album == nil || album?.id == state.nowPlayingAlbumID
        let wash = followsPlayer ? state.coverWash : (ownWash ?? self.wash)
        AmbientBackground(palette: p, wash: wash, themed: themed,
                          showsSkin: AlbumTheme.hasBackground(subject)) {
            if let subject { AlbumArt(album: subject, corner: 0, image: art) }
        } skin: {
            AlbumTheme.background(for: subject, colors: wash?.skin ?? [])
        }
        .task(id: followsPlayer ? nil : album?.id) {
            guard !followsPlayer, let album else { return }
            let w = await CoverWash.load(album)
            withAnimation(.easeInOut(duration: 0.4)) { ownWash = w }
        }
    }
}

extension View {
    /// Puts a page on the shared background: `CabinBackground` behind it, and any List / Form's own
    /// opaque background hidden so the wall or the glow shows through.
    func cabinPage(album: Album? = nil, themed: Bool = true) -> some View {
        scrollContentBackground(.hidden)
            .background { CabinBackground(album: album, themed: themed) }
    }
}

// MARK: - Dynamic Type for Cabin's fixed point sizes

extension View {
    /// `.scaledFont(weight:design:)` that follows the user's text size: exactly `size` at
    /// the default (Large) setting, and grows or shrinks with it like the iOS text style of that
    /// size (17 → Body, 15 → Subheadline, 11 → Caption 2…; pass `relativeTo` to choose).
    nonisolated func scaledFont(_ size: CGFloat, weight: Font.Weight? = nil, design: Font.Design? = nil,
                    relativeTo style: Font.TextStyle? = nil) -> some View {
        modifier(ScaledSystemFont(size: size, weight: weight, design: design,
                                  style: style ?? ScaledSystemFont.style(for: size)))
    }
}

struct ScaledSystemFont: ViewModifier {
    let size: CGFloat
    let weight: Font.Weight?
    let design: Font.Design?
    let style: Font.TextStyle
    @Environment(\.dynamicTypeSize) private var typeSize

    func body(content: Content) -> some View {
        content.font(.system(size: Self.scaled(size, style, typeSize), weight: weight, design: design))
    }

    /// The iOS text style whose default size is closest at or below `size`.
    nonisolated static func style(for size: CGFloat) -> Font.TextStyle {
        switch size {
        case 34...:     return .largeTitle
        case 28..<34:   return .title
        case 22..<28:   return .title2
        case 20..<22:   return .title3
        case 17..<20:   return .body
        case 16..<17:   return .callout
        case 14..<16:   return .subheadline
        case 13..<14:   return .footnote
        case 12..<13:   return .caption
        default:        return .caption2
        }
    }

    /// `size` at the default text size, scaled with `style` otherwise.
    @MainActor static func scaled(_ size: CGFloat, _ style: Font.TextStyle, _ typeSize: DynamicTypeSize) -> CGFloat {
        guard typeSize != .large else { return size }
        #if os(iOS)
        return (size * factor(style, typeSize) * 2).rounded() / 2   // to the half point
        #else
        return size
        #endif
    }

    #if os(iOS)
    @MainActor private static var factors: [String: CGFloat] = [:]

    /// How much `style` grows at `typeSize` (UIFontMetrics), cached.
    @MainActor private static func factor(_ style: Font.TextStyle, _ typeSize: DynamicTypeSize) -> CGFloat {
        let key = "\(style)|\(typeSize)"
        if let f = factors[key] { return f }
        let metrics = UIFontMetrics(forTextStyle: uiStyle(style))
        let traits = UITraitCollection(preferredContentSizeCategory: UIContentSizeCategory(typeSize))
        let f = metrics.scaledValue(for: 1000, compatibleWith: traits) / 1000
        factors[key] = f
        return f
    }

    private static func uiStyle(_ s: Font.TextStyle) -> UIFont.TextStyle {
        switch s {
        case .largeTitle:  return .largeTitle
        case .title:       return .title1
        case .title2:      return .title2
        case .title3:      return .title3
        case .headline:    return .headline
        case .subheadline: return .subheadline
        case .callout:     return .callout
        case .footnote:    return .footnote
        case .caption:     return .caption1
        case .caption2:    return .caption2
        default:           return .body
        }
    }
    #endif
}
