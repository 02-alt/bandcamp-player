import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

// MARK: Pausing the skins under a covering screen

extension EnvironmentValues {
    /// Something fully covers this screen (a full-height sheet, the full-screen Now Playing): the
    /// animated skins hold still instead of redrawing unseen at 24–30 fps.
    @Entry var skinPaused = false
}

/// A skin's animation clock: `TimelineView(.animation(minimumInterval:))`, but it holds still while
/// `skinPaused` and picks up where it stopped (the paused stretch is skipped), so the drift never
/// jumps when the covering screen goes away.
struct SkinTimeline<Content: View>: View {
    let interval: Double
    @ViewBuilder let content: (Double) -> Content
    @Environment(\.skinPaused) private var paused
    /// When the current pause began.
    @State private var pausedAt: Date?
    /// Total time spent paused, taken off the clock.
    @State private var lag: TimeInterval = 0

    var body: some View {
        TimelineView(.animation(minimumInterval: interval, paused: paused)) { tl in
            content((pausedAt ?? tl.date).timeIntervalSinceReferenceDate - lag)
        }
        .onChange(of: paused) { _, now in
            if now {
                pausedAt = .now
            } else if let at = pausedAt {
                lag += Date.now.timeIntervalSince(at)
                pausedAt = nil
            }
        }
    }
}

/// Bespoke per-album skins — a specific record overrides the ambient look with its own
/// background and title treatment. Matched by title + artist so it survives re-imports.
/// (iOS port of the macOS AlbumTheme; the chrome skin uses the app's default Metal library.)
enum AlbumTheme {
    /// Ray Webster — "Forever Alone": black sand + ocean, gold title.
    static func isForeverAlone(_ album: Album?) -> Bool {
        guard let album else { return false }
        return album.title.localizedCaseInsensitiveCompare("Forever Alone") == .orderedSame
            && album.artist.localizedCaseInsensitiveContains("Ray Webster")
    }

    /// Drake — "Honestly, Nevermind": holographic liquid-chrome on black.
    static func isHonestlyNevermind(_ album: Album?) -> Bool {
        guard let album else { return false }
        return album.title.localizedCaseInsensitiveContains("Honestly, Nevermind")
            && album.artist.localizedCaseInsensitiveContains("Drake")
    }

    /// Kanye West — "Yeezus": artwork-less statement, stark black + a whisper of grain.
    static func isYeezus(_ album: Album?) -> Bool {
        guard let album else { return false }
        return album.title.localizedCaseInsensitiveContains("Yeezus")
            && album.artist.localizedCaseInsensitiveContains("Kanye")
    }

    /// Sun Kil Moon / Mark Kozelek — "Admiral Fell Promises": a warm candle-lit nocturne.
    static func isAdmiralFellPromises(_ album: Album?) -> Bool {
        guard let album else { return false }
        return album.title.localizedCaseInsensitiveContains("Admiral Fell Promises")
    }

    /// ptite soeur, neophron & FEMTOGO — "Pretty Dollcorpse": beauty-meets-decay. Gothic pastel
    /// rotting into horror — creeping veins, a heartbeat pulse, failing light and doll eyes.
    static func isPrettyDollcorpse(_ album: Album?) -> Bool {
        guard let album else { return false }
        return album.title.localizedCaseInsensitiveContains("Dollcorpse")
    }

    /// Stardust — "Music Sounds Better with You": the video's endless blue sky + drifting clouds.
    static func isMusicSoundsBetter(_ album: Album?) -> Bool {
        guard let album else { return false }
        return album.title.localizedCaseInsensitiveContains("Music Sounds Better")
    }

    /// A skin whose background is *light* (bright sky) rather than dark — needs dark inks/rules.
    static func isLightSkin(_ album: Album?) -> Bool { isMusicSoundsBetter(album) }

    /// Memoized skin match, keyed on the album id + its current title/artist (so it re-checks after
    /// an edit). Avoids running six localized string comparisons on every `p`/`themedControls`
    /// access — the album page reads those dozens of times per body pass. Locked: it's read from
    /// view bodies on the main thread AND from `palette(for:)`, which runs off-main — an unguarded
    /// dictionary written from both could corrupt memory and crash.
    private static let skinCacheLock = NSLock()
    nonisolated(unsafe) private static var skinCache: [UUID: (title: String, artist: String, has: Bool)] = [:]

    /// Whether *any* special background skin applies to the album.
    static func hasBackground(_ album: Album?) -> Bool {
        guard let album else { return false }
        skinCacheLock.lock()
        let cached = skinCache[album.id]
        skinCacheLock.unlock()
        if let c = cached, c.title == album.title, c.artist == album.artist { return c.has }
        let has = isForeverAlone(album) || isHonestlyNevermind(album)
            || isYeezus(album) || isAdmiralFellPromises(album) || isPrettyDollcorpse(album)
            || isMusicSoundsBetter(album)
        skinCacheLock.lock()
        skinCache[album.id] = (album.title, album.artist, has)
        skinCacheLock.unlock()
        return has
    }

    /// High-contrast text inks for the album-detail screen when a bespoke skin is active. Every
    /// skin is dark-toned (teal, ocean, black, dim paper), so the app's muted greys — tuned for
    /// the plain dark background — wash out; swap in bright, lightly translucent inks. Returns
    /// nil when no skin applies (→ the caller keeps the normal palette).
    static func ink(over base: Palette, for album: Album?) -> Palette? {
        guard hasBackground(album) else { return nil }
        var p = base
        if isLightSkin(album) {
            // Bright sky → deep navy inks so text stays legible.
            p.textOverride   = Color(red: 0.06, green: 0.11, blue: 0.24)
            p.mutedOverride  = Color(red: 0.09, green: 0.15, blue: 0.30).opacity(0.85)
            p.muted2Override = Color(red: 0.10, green: 0.17, blue: 0.32).opacity(0.62)
            // Accent is now that dark navy → white icon on accent-filled buttons (e.g. play/pause).
            p.accentInkOverride = .white
        } else {
            p.textOverride   = Color(white: 0.98)
            p.mutedOverride  = Color.white.opacity(0.82)
            p.muted2Override = Color.white.opacity(0.58)
        }
        return p
    }

    /// Special title colour/gradient for an album, if any (else nil → the normal style).
    static func titleStyle(for album: Album?) -> AnyShapeStyle? {
        if isForeverAlone(album)        { return AnyShapeStyle(gold) }
        if isHonestlyNevermind(album)   { return AnyShapeStyle(chrome) }
        if isYeezus(album)              { return AnyShapeStyle(crimsonTape) }
        if isAdmiralFellPromises(album) { return AnyShapeStyle(silver) }
        if isPrettyDollcorpse(album)    { return AnyShapeStyle(roseRot) }
        if isMusicSoundsBetter(album)   { return AnyShapeStyle(skyTitle) }
        return nil
    }

    /// Simple deep-blue → light-blue (left to right) for the Music Sounds Better title — the summer
    /// sky. Ends at a light blue, not white, so the right edge keeps contrast on the white halo.
    static let skyTitle = LinearGradient(
        colors: [Color(red: 0.11, green: 0.30, blue: 0.68), Color(red: 0.42, green: 0.60, blue: 0.88)],
        startPoint: .leading, endPoint: .trailing)

    /// Animated title-sheen colours for a skin, or nil for a static title. Honestly, Nevermind
    /// gets holographic pastels; Music Sounds Better gets bright cloud-white/sky glints.
    static func titleShimmer(for album: Album?) -> [Color]? {
        if isHonestlyNevermind(album) {
            return [Color(red: 1.00, green: 0.72, blue: 0.86), Color(red: 0.72, green: 1.00, blue: 0.86),
                    Color(red: 0.72, green: 0.86, blue: 1.00)]
        }
        return nil
    }

    /// Special fill for the album's Play button, if any (else nil → the normal accent capsule).
    static func playFill(for album: Album?) -> AnyShapeStyle? {
        if isHonestlyNevermind(album) { return AnyShapeStyle(chrome) }
        return nil
    }
    /// Ink (icon + label) to pair with `playFill` — dark, so it reads on the bright metal.
    static func playInk(for album: Album?) -> Color? {
        if isHonestlyNevermind(album) { return Color(white: 0.10) }
        return nil
    }

    /// Pearlescent white — the melted-chrome whites of the Honestly, Nevermind cover, with only a
    /// whisper of holographic lilac/mint so it stays bright and readable (title + Play button).
    static let chrome = LinearGradient(
        colors: [
            Color(white: 1.00),
            Color(red: 0.93, green: 0.96, blue: 0.99),   // pale cool white
            Color(red: 0.97, green: 0.93, blue: 0.98),   // faint lilac sheen
            Color(red: 0.91, green: 0.97, blue: 0.95),   // faint mint sheen
        ],
        startPoint: .topLeading, endPoint: .bottomTrailing)

    /// Sickly rose→bruise for a horror-pastel title (Pretty Dollcorpse).
    static let roseRot = LinearGradient(
        colors: [Color(red: 0.93, green: 0.74, blue: 0.80), Color(red: 0.70, green: 0.30, blue: 0.42),
                 Color(red: 0.40, green: 0.10, blue: 0.20)],
        startPoint: .topLeading, endPoint: .bottomTrailing)

    /// Red-tape crimson→blood for the stark Yeezus title.
    static let crimsonTape = LinearGradient(
        colors: [Color(red: 0.95, green: 0.20, blue: 0.16), Color(red: 0.78, green: 0.08, blue: 0.08),
                 Color(red: 0.52, green: 0.03, blue: 0.05)],
        startPoint: .topLeading, endPoint: .bottomTrailing)

    /// Soft silver→grey for a quiet monochrome title (Admiral Fell Promises).
    static let silver = LinearGradient(
        colors: [Color(white: 0.95), Color(white: 0.80), Color(white: 0.62)],
        startPoint: .topLeading, endPoint: .bottomTrailing)

    /// Deep-teal → jade ramp for "Honestly, Nevermind" (darkest → brightest), matching the
    /// cover's blue-green wash. iOS has no cover-derived palette, so this is fixed by hand.
    static let honestlyNevermindRamp: [Color] = [
        Color(red: 0.10, green: 0.25, blue: 0.31),   // deep teal
        Color(red: 0.18, green: 0.46, blue: 0.49),   // teal
        Color(red: 0.44, green: 0.75, blue: 0.64),   // bright jade glow
    ]

    /// The bespoke background view for an album (call only when `hasBackground` is true).
    @ViewBuilder static func background(for album: Album?, colors: [Color] = []) -> some View {
        if isHonestlyNevermind(album) {
            LiquidChromeBackground(colors: colors.isEmpty ? honestlyNevermindRamp : colors)
        } else if isYeezus(album) {
            YeezusBackground()
        } else if isAdmiralFellPromises(album) {
            OldPaperBackground()
        } else if isPrettyDollcorpse(album) {
            DollcorpseBackground()
        } else if isMusicSoundsBetter(album) {
            SkyBackground()
        } else {
            OceanWaveBackground()
        }
    }

    /// The cover-derived ramp for a special album (darkest → brightest), matching macOS's ambient
    /// extraction so the chrome tints to the cover's own colours. Empty when the album isn't
    /// special or its cover isn't available yet (callers then fall back to `honestlyNevermindRamp`).
    static func palette(for album: Album?) async -> [Color] {
        guard let album, hasBackground(album) else { return [] }
        var image: PlatformImage?
        if let d = album.artworkData {
            image = await ArtworkCache.embedded(id: album.id, data: d)
        } else if let url = album.artworkURL {
            image = await ArtworkCache.remote(url)
        }
        #if canImport(UIKit)
        guard let cg = image?.cgImage else { return [] }
        #else
        guard let cg = image?.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return [] }
        #endif
        let box = CGImageBox(cg)
        return await Task.detached(priority: .userInitiated) { AmbientColor.palette(from: box.image) }.value
    }

    /// Brushed-gold gradient for a special album title.
    static let gold = LinearGradient(
        colors: [
            Color(red: 1.00, green: 0.93, blue: 0.66),
            Color(red: 0.90, green: 0.72, blue: 0.30),
            Color(red: 0.98, green: 0.86, blue: 0.52),
            Color(red: 0.78, green: 0.56, blue: 0.18)
        ],
        startPoint: .topLeading, endPoint: .bottomTrailing)
}

/// Black ocean: a black base with soft blue/black wave bands drifting horizontally, echoing
/// the "Forever Alone" cover (black beach, blue sea).
struct OceanWaveBackground: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private struct Band {
        let color: Color
        let amp: CGFloat
        let speed: Double
        let yFrac: CGFloat
        let wavelength: CGFloat
        /// A faint white foam line along this wave's crest (0 = none).
        let foam: Double
    }

    private let bands: [Band] = [
        Band(color: Color(red: 0.03, green: 0.11, blue: 0.24), amp: 26, speed: 0.35, yFrac: 0.34, wavelength: 540, foam: 0.28),
        Band(color: Color(red: 0.05, green: 0.24, blue: 0.44), amp: 34, speed: -0.55, yFrac: 0.50, wavelength: 660, foam: 0.38),
        Band(color: Color(red: 0.10, green: 0.42, blue: 0.64), amp: 28, speed: 0.75, yFrac: 0.66, wavelength: 470, foam: 0.42),
        Band(color: Color(red: 0.01, green: 0.05, blue: 0.11), amp: 42, speed: -0.45, yFrac: 0.82, wavelength: 760, foam: 0.0)
    ]

    var body: some View {
        if reduceMotion {
            waves(t: 0)
        } else {
            // ~24fps — the full-screen Canvas rebuild + blur(24) is heavy and drift reads fine slower.
            SkinTimeline(interval: 1.0 / 24.0) { now in
                waves(t: now)
            }
        }
    }

    @ViewBuilder private func waves(t: Double) -> some View {
        Canvas { ctx, size in
            ctx.fill(Path(CGRect(origin: .zero, size: size)), with: .color(.black))
            for band in bands {
                let baseY = size.height * band.yFrac
                var crest = Path()
                var x: CGFloat = 0
                crest.move(to: CGPoint(x: 0, y: baseY + CGFloat(sin(t * band.speed)) * band.amp))
                while x <= size.width {
                    let phase = Double(x / band.wavelength) * 2 * .pi + t * band.speed
                    crest.addLine(to: CGPoint(x: x, y: baseY + CGFloat(sin(phase)) * band.amp))
                    x += 8
                }
                var fill = crest
                fill.addLine(to: CGPoint(x: size.width, y: size.height))
                fill.addLine(to: CGPoint(x: 0, y: size.height))
                fill.closeSubpath()
                ctx.fill(fill, with: .color(band.color))

                if band.foam > 0 {
                    ctx.stroke(crest, with: .color(.white.opacity(band.foam)), lineWidth: 5)
                }
            }
        }
        .blur(radius: 24)
        .drawingGroup()
    }
}

/// Liquid-chrome / oil-slick: a near-black base with slow iridescent sheens drifting and
/// hue-shifting like oil on water. Echoes the holographic cover of "Honestly, Nevermind".
struct LiquidChromeBackground: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    /// Cover-derived ramp colours. Empty → the default trio.
    var colors: [Color] = []

    /// Default ramp if the cover yields nothing usable.
    static let defaultRamp: [Color] = [
        Color(red: 0.16, green: 0.13, blue: 0.45),
        Color(red: 0.62, green: 0.26, blue: 0.72),
        Color(red: 1.00, green: 0.52, blue: 0.22),
    ]

    /// Three ramp colours (darkest → brightest) as RGB tuples for the shader.
    private var ramp: [(Float, Float, Float)] {
        var src = colors.isEmpty ? Self.defaultRamp : colors
        while src.count < 3 { src.append(src.last ?? .gray) }
        return src.prefix(3).map { c -> (Float, Float, Float) in
            #if canImport(UIKit)
            var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
            UIColor(c).getRed(&r, green: &g, blue: &b, alpha: &a)
            return (Float(r), Float(g), Float(b))
            #else
            return (0.5, 0.5, 0.5)
            #endif
        }
    }

    var body: some View {
        let r = ramp
        if reduceMotion {
            slick(ramp: r, t: 0)
        } else {
            // ~30fps: the shader + blur(40) is GPU-heavy and the "breathing" reads fine slower.
            SkinTimeline(interval: 1.0 / 30.0) { now in
                slick(ramp: r, t: Float(now.truncatingRemainder(dividingBy: 3600)))
            }
        }
    }

    @ViewBuilder private func slick(ramp r: [(Float, Float, Float)], t: Float) -> some View {
        GeometryReader { geo in
            Rectangle()
                .colorEffect(ShaderLibrary.default.oilSlick(
                    .float2(Float(geo.size.width), Float(geo.size.height)),
                    .float(t),
                    .float3(r[0].0, r[0].1, r[0].2),
                    .float3(r[1].0, r[1].1, r[1].2),
                    .float3(r[2].0, r[2].1, r[2].2)))
                .blur(radius: 32)
                .scaleEffect(1.18)
                .overlay(Rectangle().colorEffect(ShaderLibrary.default.filmGrain(.float(t)))
                    .blendMode(.overlay).opacity(0.06))
                // Keep foreground legible without dulling the colour: a light scrim only.
                .overlay(reduceTransparency
                         ? AnyView(Rectangle().fill(Color.black.opacity(0.35)))
                         : AnyView(Rectangle().fill(.ultraThinMaterial).opacity(0.12)))
                .overlay(LinearGradient(colors: [.clear, .black.opacity(0.10)],
                                        startPoint: .top, endPoint: .bottom))
                .clipped()
        }
    }
}

/// Static film grain drawn with Canvas.
struct CardGrain: View {
    var body: some View {
        Canvas { ctx, size in
            var seed: UInt64 = 0x9E3779B97F4A7C15
            func rnd() -> Double {   // fast deterministic LCG
                seed = seed &* 6364136223846793005 &+ 1442695040888963407
                return Double(seed >> 33) / Double(UInt64(1) << 31)
            }
            let count = 14000
            for _ in 0..<count {
                let x = rnd() * size.width, y = rnd() * size.height
                let v = rnd()
                ctx.fill(Path(CGRect(x: x, y: y, width: 1.4, height: 1.4)),
                         with: .color(.white.opacity(v * 0.5)))
            }
        }
        .blendMode(.overlay)
    }
}

/// "Yeezus" skin — total restraint: pure black with only a whisper of film grain. The album
/// stripped everything away to focus on the music; so does this.
struct YeezusBackground: View {
    var body: some View {
        ZStack {
            Color.black
            CardGrain().opacity(0.06)
        }
        .ignoresSafeArea()
    }
}

/// "Admiral Fell Promises" skin: a faded photograph / old letter — dim warm paper with soft
/// foxing stains, a darkened vignette and heavy grain, plus drifting dust, self-writing cursive,
/// film scratches and a slow light leak. Kept dark-toned so light text stays legible.
struct OldPaperBackground: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private func rnd(_ i: Int, _ k: Int) -> CGFloat {
        let x = sin(Double(i) * 12.9898 + Double(k) * 78.233) * 43_758.5453
        return CGFloat(x - floor(x))
    }

    @ViewBuilder private func content(_ t: Double) -> some View {
        ZStack {
            LinearGradient(colors: [Color(white: 0.11), Color(white: 0.06)],
                           startPoint: .top, endPoint: .bottom)
            // Foxing / age stains — soft irregular blotches, blurred and low-contrast.
            Canvas { ctx, size in
                for i in 0..<14 {
                    let x = rnd(i, 1) * size.width
                    let y = rnd(i, 2) * size.height
                    let d = 40 + rnd(i, 3) * 170
                    let dark = rnd(i, 4) > 0.5
                    let c = dark ? Color(white: 0.16) : Color(white: 0.55)
                    ctx.fill(Path(ellipseIn: CGRect(x: x - d/2, y: y - d/2, width: d, height: d)),
                             with: .color(c.opacity(0.08 + rnd(i, 5) * 0.10)))
                }
            }
            .blur(radius: 34)
            .blendMode(.softLight)
            DustMotes(t: t)
            Handwriting(t: t)
            FilmScratches(t: t)
            RadialGradient(colors: [.clear, Color(white: 0.02).opacity(0.75)],
                           center: .center, startRadius: 260, endRadius: 780)
            LightLeak(t: t)
            CardGrain().opacity(0.20 + 0.05 * sin(t * 2.3))
        }
    }

    var body: some View {
        Group {
            if reduceMotion {
                content(0)
            } else {
                // 30fps like the other skins — it's slow drift; uncapped it redrew blurred
                // full-screen layers at up to 120Hz.
                SkinTimeline(interval: 1.0 / 30.0) { now in
                    content(now)
                }
            }
        }
        .ignoresSafeArea()
    }
}

/// Faint dust specks drifting slowly upward through lamp light. `t` in seconds.
struct DustMotes: View {
    var t: Double
    private func rnd(_ i: Int, _ k: Int) -> CGFloat {
        let x = sin(Double(i) * 12.9898 + Double(k) * 78.233) * 43_758.5453
        return CGFloat(x - floor(x))
    }
    var body: some View {
        Canvas { ctx, size in
            let w = size.width, h = size.height
            for i in 0..<46 {
                let speed = 4 + rnd(i, 2) * 11
                let phase = rnd(i, 3) * h
                let y = h - (phase + CGFloat(t) * speed).truncatingRemainder(dividingBy: h)
                let sway = CGFloat(sin(t * 0.3 + Double(i))) * (4 + rnd(i, 5) * 9)
                let x = rnd(i, 1) * w + sway
                let d = 1 + rnd(i, 4) * 2.2
                let op = 0.04 + rnd(i, 6) * 0.09
                ctx.fill(Path(ellipseIn: CGRect(x: x, y: y, width: d, height: d)),
                         with: .color(Color(white: 0.85).opacity(op)))
            }
        }
        .blendMode(.plusLighter)
        .allowsHitTesting(false)
    }
}

/// Faint cursive ink that writes itself on left→right, holds, then erases in a slow loop.
struct Handwriting: View {
    var t: Double
    private var progress: Double {
        let period = 18.0
        let ph = t.truncatingRemainder(dividingBy: period) / period
        if ph < 0.50 { return ph / 0.50 }
        if ph < 0.62 { return 1 }
        if ph < 0.95 { return 1 - (ph - 0.62) / 0.33 }
        return 0
    }
    var body: some View {
        Text("Admiral Fell Promises")
            .font(.custom("Snell Roundhand", size: 38))
            .italic()
            .fixedSize()
            .foregroundStyle(Color.white.opacity(0.22))
            .shadow(color: .white.opacity(0.10), radius: 2)
            .mask(
                LinearGradient(stops: [
                    .init(color: .black, location: 0),
                    .init(color: .black, location: max(0, progress - 0.04)),
                    .init(color: .clear, location: min(1, progress)),
                    .init(color: .clear, location: 1)
                ], startPoint: .leading, endPoint: .trailing)
            )
            .rotationEffect(.degrees(-3), anchor: .leading)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .padding(.top, 48).padding(.leading, 44)
            .allowsHitTesting(false)
    }
}

/// Thin white film scratches that flash vertically now and then. `t` in seconds.
struct FilmScratches: View {
    var t: Double
    private func rnd(_ i: Int, _ k: Int) -> CGFloat {
        let x = sin(Double(i) * 12.9898 + Double(k) * 78.233) * 43_758.5453
        return CGFloat(x - floor(x))
    }
    var body: some View {
        Canvas { ctx, size in
            for i in 0..<7 {
                let cycle = 3.0 + Double(rnd(i, 1)) * 6
                let ph = (t + Double(rnd(i, 2)) * cycle).truncatingRemainder(dividingBy: cycle) / cycle
                let vis = ph < 0.08 ? (1 - ph / 0.08) : 0
                if vis <= 0 { continue }
                let x = rnd(i, 3) * size.width + CGFloat(sin(t * 13 + Double(i))) * 2
                var p = Path()
                p.move(to: CGPoint(x: x, y: 0))
                p.addLine(to: CGPoint(x: x + (rnd(i, 4) - 0.5) * 8, y: size.height))
                ctx.stroke(p, with: .color(.white.opacity(0.05 + 0.11 * vis)),
                           lineWidth: 0.6 + rnd(i, 5) * 0.8)
            }
        }
        .blendMode(.plusLighter)
        .allowsHitTesting(false)
    }
}

/// A soft bright band that sweeps across the frame periodically, like a light leak on film.
struct LightLeak: View {
    var t: Double
    var body: some View {
        GeometryReader { geo in
            let period = 22.0
            let ph = t.truncatingRemainder(dividingBy: period) / period
            let x = -0.3 + (ph / 0.4) * 1.6
            let env = ph < 0.4 ? sin(.pi * ph / 0.4) : 0
            Rectangle()
                .fill(LinearGradient(colors: [.clear, .white.opacity(0.5), .clear],
                                     startPoint: .leading, endPoint: .trailing))
                .frame(width: geo.size.width * 0.35, height: geo.size.height * 1.7)
                .rotationEffect(.degrees(18))
                .position(x: geo.size.width * CGFloat(x), y: geo.size.height * 0.5)
                .blendMode(.screen)
                .opacity(0.18 * env)
        }
        .allowsHitTesting(false)
    }
}

/// "Music Sounds Better with You" skin — Stardust's endless summer sky: a blue gradient warming
/// to a hazy gold horizon, a soft sun glow, and fluffy clouds drifting slowly across in two
/// parallax layers. Kept bright (light skin → dark inks) to match the video.
struct SkyBackground: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private func rnd(_ i: Int, _ k: Int) -> CGFloat {
        let x = sin(Double(i) * 12.9898 + Double(k) * 78.233) * 43_758.5453
        return CGFloat(x - floor(x))
    }

    @ViewBuilder private func content(_ t: Double) -> some View {
        GeometryReader { geo in
            let w = geo.size.width, h = geo.size.height
            ZStack {
                LinearGradient(colors: [Color(red: 0.24, green: 0.46, blue: 0.80),
                                        Color(red: 0.50, green: 0.70, blue: 0.89),
                                        Color(red: 0.80, green: 0.86, blue: 0.76)],
                               startPoint: .top, endPoint: .bottom)
                // Warm sun haze low on the right, like the screenshot.
                RadialGradient(colors: [Color(red: 0.99, green: 0.96, blue: 0.80).opacity(0.55), .clear],
                               center: .init(x: 0.82, y: 0.92), startRadius: 0, endRadius: h * 0.75)
                    .blendMode(.screen)
                clouds(t: t, w: w, h: h, count: 5, yFrac: 0.30, speed: 11, sizeF: 1.0, alpha: 0.92, seed: 10)
                    .blur(radius: 15)
                clouds(t: t, w: w, h: h, count: 4, yFrac: 0.60, speed: 6, sizeF: 1.5, alpha: 0.72, seed: 40)
                    .blur(radius: 26)
            }
            .frame(width: w, height: h)
        }
    }

    /// One drifting layer of clouds, wrapping around a band ~1.6× the width.
    @ViewBuilder private func clouds(t: Double, w: CGFloat, h: CGFloat, count: Int,
                                     yFrac: CGFloat, speed: Double, sizeF: CGFloat,
                                     alpha: Double, seed: Int) -> some View {
        Canvas { ctx, _ in
            let span = w * 1.6
            let drift = CGFloat(t * speed).truncatingRemainder(dividingBy: span)
            for i in 0..<count {
                let base = CGFloat(i) / CGFloat(count) * span + rnd(seed + i, 1) * 60
                var x = base - drift
                if x < -w * 0.4 { x += span }
                let y = h * yFrac + (rnd(seed + i, 2) - 0.5) * h * 0.12
                let s = (0.8 + rnd(seed + i, 3) * 0.6) * sizeF
                drawCloud(ctx, center: CGPoint(x: x, y: y), scale: s, alpha: alpha, seed: seed + i * 7)
            }
        }
    }

    /// A puffy cloud built from a handful of overlapping soft white ellipses.
    private func drawCloud(_ ctx: GraphicsContext, center: CGPoint, scale: CGFloat,
                           alpha: Double, seed: Int) {
        for j in 0..<6 {
            let dx = (rnd(seed, j * 2) - 0.5) * 220 * scale
            let dy = (rnd(seed, j * 2 + 1) - 0.5) * 44 * scale
            let d = (60 + rnd(seed, j + 30) * 90) * scale
            let rect = CGRect(x: center.x + dx - d / 2, y: center.y + dy - d * 0.35,
                              width: d, height: d * 0.7)
            ctx.fill(Path(ellipseIn: rect),
                     with: .color(.white.opacity(alpha * (0.5 + rnd(seed, j + 50) * 0.5))))
        }
    }

    var body: some View {
        Group {
            if reduceMotion { content(0) }
            else { SkinTimeline(interval: 1.0 / 30.0) { now in content(now) } }
        }
        .ignoresSafeArea()
    }
}

/// A title that shimmers with a slow iridescent sheen sweeping across it (Honestly, Nevermind).
/// The letters keep their base colour for legibility; only a moving holographic highlight band
/// adds glints, clipped to the glyphs. Falls back to the plain label under Reduce Motion.
struct ShimmerTitle<Label: View>: View {
    var active: Bool
    /// Pastel holographic trio (pink · mint · sky) — the cover's faint rainbow drips.
    var colors: [Color] = [Color(red: 1.00, green: 0.72, blue: 0.86),
                           Color(red: 0.72, green: 1.00, blue: 0.86),
                           Color(red: 0.72, green: 0.86, blue: 1.00)]
    @ViewBuilder var label: () -> Label
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        if active && !reduceMotion {
            ZStack {
                label()
                SkinTimeline(interval: 1.0 / 30.0) { now in
                    sheen(t: now)
                }
                .mask(label())
                .allowsHitTesting(false)
            }
        } else {
            label()
        }
    }

    @ViewBuilder private func sheen(t: Double) -> some View {
        GeometryReader { geo in
            let w = max(1, geo.size.width), h = geo.size.height
            let period = 4.5
            let phase = CGFloat((t.truncatingRemainder(dividingBy: period)) / period)
            LinearGradient(colors: [.clear] + colors + [.clear],
                           startPoint: .leading, endPoint: .trailing)
                .frame(width: w * 0.7, height: h)
                .position(x: w * (-0.35 + 1.7 * phase), y: h / 2)
                .blendMode(.plusLighter)
                .opacity(0.9)
        }
    }
}

/// "Pretty Dollcorpse" skin — gothic pastel rotting into horror: a sickly rose base with a
/// dark-red heartbeat pulse and failing light that flickers and dips like a dying bulb.
struct DollcorpseBackground: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// Failing-light brightness multiplier: gentle shimmer + occasional strong dip.
    private func flicker(_ t: Double) -> Double {
        let shimmer = 0.04 * sin(t * 20)
        let dip = (sin(t * 3.1) * sin(t * 7.3) > 0.9) ? -0.42 : 0
        return max(0.35, 1.0 + shimmer + dip)
    }
    /// Heartbeat envelope (a double thump), ~0…1.6.
    private func heartbeat(_ t: Double) -> Double {
        let x = (t / 1.15).truncatingRemainder(dividingBy: 1)
        func thump(_ c: Double, _ wdt: Double) -> Double { exp(-pow((x - c) / wdt, 2)) }
        return thump(0.02, 0.05) + 0.7 * thump(0.20, 0.05)
    }

    @ViewBuilder private func content(_ t: Double) -> some View {
        GeometryReader { geo in
            let w = geo.size.width, h = geo.size.height
            let beat = heartbeat(t)
            ZStack {
                // Gothic pastel base — sickly rose/lilac fading into dark plum.
                LinearGradient(colors: [Color(red: 0.16, green: 0.10, blue: 0.14),
                                        Color(red: 0.05, green: 0.03, blue: 0.06)],
                               startPoint: .top, endPoint: .bottom)
                RadialGradient(colors: [Color(red: 0.55, green: 0.34, blue: 0.42).opacity(0.22), .clear],
                               center: .init(x: 0.5, y: 0.4), startRadius: 0, endRadius: h * 0.8)
                    .blendMode(.screen)
                // Blood seeping from the top.
                LinearGradient(colors: [Color(red: 0.22, green: 0.01, blue: 0.02).opacity(0.5), .clear],
                               startPoint: .top, endPoint: .center)
                    .blendMode(.multiply)
                // Heartbeat: a dark-red vignette pulsing inward.
                RadialGradient(colors: [.clear, Color(red: 0.32, green: 0.02, blue: 0.04).opacity(0.5 + 0.35 * beat)],
                               center: .center, startRadius: h * (0.34 - 0.06 * beat), endRadius: h * 0.9)
                CardGrain().opacity(0.10)
                // Failing light: darken everything on the flicker dips.
                Color.black.opacity(max(0, 1 - flicker(t)))
            }
            .frame(width: w, height: h)
        }
    }

    var body: some View {
        Group {
            if reduceMotion { content(0) }
            else { SkinTimeline(interval: 1.0 / 30.0) { now in content(now) } }
        }
        .ignoresSafeArea()
    }
}
