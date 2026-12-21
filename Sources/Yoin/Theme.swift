import SwiftUI

// Space, Radius, Palette, `\.palette`, the page pieces (cardSurface, PageTitle, CoverGrid) and the
// ambient background come from CabinUI (shared with the Mac); the app-side wiring is at the bottom.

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
        tint ?? (scheme == .dark ? Color.black.opacity(0.55) : Color.white.opacity(0.70))
    }
    private var rim: LinearGradient {
        // White mode is its own design (white objects on a grey wall): the edge has to be a faint
        // grey line there, since a white one vanishes against the white glass.
        let edge = scheme == .dark ? Color.white : Color.black
        let top = scheme == .dark ? 0.18 : 0.08
        return LinearGradient(
            colors: [edge.opacity(top), edge.opacity(scheme == .dark ? top * 0.35 : 0.12)],
            startPoint: .top, endPoint: .bottom
        )
    }

    func body(content: Content) -> some View {
        content
            .background { shape.fill(scrim) }
            .modifier(RealGlass(shape: shape, interactive: interactive))
            .overlay { shape.stroke(rim, lineWidth: 1) }
            // The same cast reads much heavier on the light wall than on near-black.
            .shadow(color: .black.opacity((glow ? 0.5 : 0.28) * (scheme == .dark ? 1 : 0.5)),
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
    @State private var ownWash: CoverWash?

    var body: some View {
        let subject = album ?? state.nowPlayingAlbum
        let followsPlayer = album == nil || album?.id == state.nowPlayingAlbumID
        let wash = followsPlayer ? state.coverWash : ownWash
        AmbientBackground(palette: p, wash: wash, themed: themed,
                          showsSkin: AlbumTheme.hasBackground(subject)) {
            if let subject { AlbumArt(album: subject, corner: 0) }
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
