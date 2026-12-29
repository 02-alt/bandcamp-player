import SwiftUI
import CoreText
#if canImport(UIKit)
import UIKit
#else
import AppKit
#endif

// The three share cards (Album "Back of the sleeve", Track "Exhibition", Artist "Sequel"), drawn
// at their real pixel size (1080 wide) for `ImageRenderer` at scale 1. Pure SwiftUI + CoreText,
// with every image already decoded (ImageRenderer can't wait on loads), so it renders the same on
// iOS and macOS. Layout values are the approved v6 mockup's (share-concepts `card5.html`): text is
// measured and fitted here before rendering, with the mockup's rules.

/// Story (Instagram/Snapchat story, 9:16) or post (feed, 4:5).
enum ShareCardSize: String, CaseIterable, Identifiable, Sendable {
    case story, post
    var id: String { rawValue }
    var height: CGFloat { self == .story ? 1920 : 1350 }
    var pixelSize: CGSize { CGSize(width: ShareCardMetrics.width, height: height) }
    var label: String { self == .story ? "Story" : "Post" }
}

enum ShareCardMetrics {
    static let width: CGFloat = 1080
    /// Bottom inset: Stories keep clear of the reply bar.
    static func bottom(_ s: ShareCardSize) -> CGFloat { s == .story ? 230 : 64 }
}

// MARK: - Data

/// Everything the album card prints. Built by the app (`AppState.albumCardData`).
struct AlbumCardData {
    var title: String
    var artist: String
    var year: String?
    /// "LP", "EP" or "Single".
    var kind: String
    var tracks: [(title: String, duration: String)]
    var totalMinutes: Int
    /// Bandcamp host ("artist.bandcamp.com"); nil = not on Bandcamp.
    var host: String?
    var cover: CGImage?
    var background: ShareCardBackground
}

/// The album card's backdrop, decided once per cover (`ShareCardPalette`).
enum ShareCardBackground: Equatable {
    /// The cover's own colours, blurred (a tiny copy of the cover, stretched).
    case coverBlur(CGImage)
    /// Mostly light covers: their most vivid colour, darkened (centre, edge).
    case vivid(Color, Color)
    case black

    static func == (a: Self, b: Self) -> Bool {
        switch (a, b) {
        case (.black, .black): return true
        case let (.vivid(x, y), .vivid(z, w)): return x == z && y == w
        case let (.coverBlur(x), .coverBlur(y)): return x === y
        default: return false
        }
    }
}

struct TrackCardData {
    var title: String
    var artist: String
    var album: String
    var year: String?
    var number: Int
    var count: Int
    var duration: TimeInterval
    /// "MP3 · 192 kbps", "FLAC · 1,024 kbps" or "Streaming · Bandcamp".
    var format: String
    var host: String?
    /// Imported file (no Bandcamp page): the credit says so.
    var isLocalFile: Bool
    var cover: CGImage?
}

struct ArtistCardData {
    var name: String
    var location: String?
    var tags: [String]
    /// Newest first: (title, year).
    var releases: [(title: String, year: String?)]
    var releaseCount: Int
    var plays: Int
    var host: String?
    /// The Bandcamp bio photo; nil → `fallbackCover` (the newest cover).
    var photo: CGImage?
    var fallbackCover: CGImage?
}

// MARK: - Type (measured with CoreText, drawn with SwiftUI's matching fonts)

enum CardType {
    case sans(CGFloat, Font.Weight, italic: Bool = false)
    case mono(CGFloat, Font.Weight = .regular)
    /// Times New Roman Bold — the artist card's condensed serif capitals.
    case serif(CGFloat)

    static let serifName = "TimesNewRomanPS-BoldMT"

    var size: CGFloat {
        switch self { case .sans(let s, _, _), .mono(let s, _), .serif(let s): return s }
    }

    var font: Font {
        switch self {
        case let .sans(s, w, italic):
            let f = Font.system(size: s, weight: w)
            return italic ? f.italic() : f
        case let .mono(s, w): return .system(size: s, weight: w, design: .monospaced)
        case let .serif(s): return .custom(Self.serifName, fixedSize: s)
        }
    }

    var ctFont: CTFont {
        switch self {
        case let .sans(s, w, italic):
            #if canImport(UIKit)
            var f = UIFont.systemFont(ofSize: s, weight: w.platform)
            if italic, let d = f.fontDescriptor.withSymbolicTraits(.traitItalic) { f = UIFont(descriptor: d, size: s) }
            return f as CTFont
            #else
            var f = NSFont.systemFont(ofSize: s, weight: w.platform)
            if italic { f = NSFontManager.shared.convert(f, toHaveTrait: .italicFontMask) }
            return f as CTFont
            #endif
        case let .mono(s, w):
            #if canImport(UIKit)
            return UIFont.monospacedSystemFont(ofSize: s, weight: w.platform) as CTFont
            #else
            return NSFont.monospacedSystemFont(ofSize: s, weight: w.platform) as CTFont
            #endif
        case let .serif(s):
            return CTFontCreateWithName(Self.serifName as CFString, s, nil)
        }
    }

    /// Advance width of a single line.
    func width(_ text: String, kern: CGFloat = 0) -> CGFloat {
        var attrs: [NSAttributedString.Key: Any] = [.font: ctFont]
        if kern != 0 { attrs[.kern] = kern }
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: attrs))
        return CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil))
    }

    /// The height SwiftUI gives one line of this font.
    var naturalLineHeight: CGFloat {
        let f = ctFont
        return CTFontGetAscent(f) + CTFontGetDescent(f) + CTFontGetLeading(f)
    }

    /// CSS places a line's glyphs centred in its line box; SwiftUI draws them at the top of a
    /// natural-height box. Add this to a CSS `top` to put the text where the mockup has it.
    func cssShift(lineHeight: CGFloat) -> CGFloat { (lineHeight - naturalLineHeight) / 2 }

    /// Greedy word wrap, with a different width for the first line (the mockup's `wrap`).
    func wrap(_ text: String, first w1: CGFloat, rest w2: CGFloat, kern: CGFloat = 0) -> [String] {
        var lines = [""]
        for word in text.split(separator: " ", omittingEmptySubsequences: true).map(String.init) {
            let i = lines.count - 1
            let cand = lines[i].isEmpty ? word : lines[i] + " " + word
            if width(cand, kern: kern) <= (i == 0 ? w1 : w2) || lines[i].isEmpty { lines[i] = cand }
            else { lines.append(word) }
        }
        return lines
    }
}

private extension Font.Weight {
    #if canImport(UIKit)
    var platform: UIFont.Weight {
        switch self {
        case .light: return .light
        case .medium: return .medium
        case .semibold: return .semibold
        case .bold: return .bold
        case .heavy: return .heavy
        default: return .regular
        }
    }
    #else
    var platform: NSFont.Weight {
        switch self {
        case .light: return .light
        case .medium: return .medium
        case .semibold: return .semibold
        case .bold: return .bold
        case .heavy: return .heavy
        default: return .regular
        }
    }
    #endif
}

private extension Text {
    func type(_ t: CardType, kern: CGFloat = 0) -> some View {
        self.font(t.font).kerning(kern)
    }
}

/// "4:07"
func cardClock(_ seconds: TimeInterval) -> String {
    let s = max(0, Int(seconds.rounded()))
    return s >= 3600 ? String(format: "%d:%02d:%02d", s / 3600, s / 60 % 60, s % 60)
                     : String(format: "%d:%02d", s / 60, s % 60)
}

// MARK: - Shared pieces

private let cardInk = Color(red: 0.957, green: 0.949, blue: 0.933)   // #f4f2ee

/// Film grain over the colour fields (fine noise, not a dot pattern): a seeded noise tile.
struct ShareCardGrain: View {
    static let tile: CGImage? = {
        let n = 256
        var px = [UInt8](repeating: 0, count: n * n)
        var seed: UInt64 = 0x9E3779B97F4A7C15
        for i in px.indices {
            seed = seed &* 6364136223846793005 &+ 1442695040888963407
            px[i] = UInt8(truncatingIfNeeded: seed >> 56)
        }
        guard let provider = CGDataProvider(data: Data(px) as CFData) else { return nil }
        return CGImage(width: n, height: n, bitsPerComponent: 8, bitsPerPixel: 8, bytesPerRow: n,
                       space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGBitmapInfo(rawValue: 0),
                       provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
    }()

    var body: some View {
        if let tile = Self.tile {
            Image(decorative: tile, scale: 1).resizable(resizingMode: .tile)
                .blendMode(.overlay).opacity(0.10)
        }
    }
}

/// The bottom row on every card: the credit on the left, the plain lowercase "cabin" on the right.
struct CardFooter: View {
    let title: String
    var detail: String?
    var ink: Color = cardInk
    let size: ShareCardSize

    var body: some View {
        HStack(alignment: .bottom, spacing: 40) {
            VStack(alignment: .leading, spacing: 8) {
                Text(title).type(.sans(30, .semibold), kern: -0.3)
                if let detail, !detail.isEmpty {
                    Text(detail).type(.mono(24), kern: 0.24).opacity(0.55)
                        .lineLimit(1).truncationMode(.tail)
                }
            }
            Spacer(minLength: 0)
            Text("cabin").type(.sans(30, .semibold), kern: -0.3).opacity(0.62)
                .fixedSize()
        }
        .foregroundStyle(ink)
        .frame(width: ShareCardMetrics.width - 160)
        .frame(width: ShareCardMetrics.width, height: size.height - ShareCardMetrics.bottom(size), alignment: .bottom)
    }
}

/// A CGImage drawn like CSS `background: url() <x> <y>% / cover` in a w×h box.
struct CoverFill: View {
    let image: CGImage
    let width: CGFloat
    let height: CGFloat
    /// Vertical focus (CSS background-position-y), 0…1.
    var focusY: CGFloat = 0.5

    var body: some View {
        let iw = CGFloat(image.width), ih = CGFloat(image.height)
        let scale = max(width / iw, height / ih)
        let dw = iw * scale, dh = ih * scale
        Image(decorative: image, scale: 1).resizable().interpolation(.high)
            .frame(width: dw, height: dh)
            .offset(x: (width - dw) / 2, y: (height - dh) * focusY)
            .frame(width: width, height: height, alignment: .topLeading)
            .clipped()
    }
}

private extension View {
    /// Absolute position (CSS left/top) inside a top-leading ZStack.
    func at(_ x: CGFloat, _ y: CGFloat) -> some View { offset(x: x, y: y) }
}

// MARK: - Album · Back of the sleeve

struct AlbumShareCard: View {
    let data: AlbumCardData
    let size: ShareCardSize

    private var story: Bool { size == .story }
    private let maxShown = 10
    private var shown: [(title: String, duration: String)] { Array(data.tracks.prefix(maxShown)) }
    private var more: Int { data.tracks.count - shown.count }

    private static let corner = CardType.mono(22)
    private static let cornerKern: CGFloat = 1.76   // .08em
    private static let cornerLH: CGFloat = 22 * 1.45

    /// Extra room when the artist's name wraps onto a second line in the top-left corner.
    private var capH: CGFloat {
        Self.corner.wrap(data.artist.uppercased(), first: 560, rest: 560, kern: Self.cornerKern).count > 1 ? 56 : 0
    }

    var body: some View {
        let H = size.height
        ZStack(alignment: .topLeading) {
            background
            corners
            if story { storyBody } else { postBody }
            CardFooter(title: data.host == nil ? "From my library" : "Out now on Bandcamp",
                       detail: data.host ?? "Not on Bandcamp · local file", size: size)
        }
        .frame(width: ShareCardMetrics.width, height: H, alignment: .topLeading)
        .background(Color(white: 0.04))
        .clipped()
        .foregroundStyle(cardInk)
    }

    @ViewBuilder private var background: some View {
        let W = ShareCardMetrics.width, H = size.height
        switch data.background {
        case .black:
            Color(white: 0.04).frame(width: W, height: H)
        case let .vivid(centre, edge):
            ZStack {
                EllipticalGradient(colors: [centre, edge], center: UnitPoint(x: 0.5, y: 0.35),
                                   startRadiusFraction: 0, endRadiusFraction: 1.15)
                ShareCardGrain()
            }
            .frame(width: W, height: H)
        case let .coverBlur(tiny):
            ZStack {
                // CSS: the cover at inset -300, blur(160px) saturate(1.5), under a 46% dark veil.
                CoverFill(image: tiny, width: W + 600, height: H + 600, focusY: 0.3)
                    .blur(radius: 70, opaque: true)
                    .saturation(1.5)
                    .offset(x: -300, y: -300)
                    .frame(width: W, height: H, alignment: .topLeading)
                    .clipped()
                Color(red: 16 / 255, green: 10 / 255, blue: 14 / 255).opacity(0.46)
                ShareCardGrain()
            }
            .frame(width: W, height: H)
        }
    }

    private var corners: some View {
        let t = Self.corner, k = Self.cornerKern, lh = Self.cornerLH
        let spacing = lh - t.naturalLineHeight
        let top = (story ? 250 : 72) + t.cssShift(lineHeight: lh)
        var right = [data.year.map { "\(data.kind) · \($0)" } ?? data.kind]
        right.append("\(data.tracks.count) track\(data.tracks.count == 1 ? "" : "s") · \(data.totalMinutes) min")
        return ZStack(alignment: .topLeading) {
            VStack(alignment: .leading, spacing: spacing) {
                Text(data.artist.uppercased()).type(t, kern: k).lineSpacing(spacing).lineLimit(2)
                Text(data.title.uppercased()).type(t, kern: k).lineLimit(1).opacity(0.55)
            }
            .frame(width: 560, alignment: .leading)
            .at(80, top)

            VStack(alignment: .trailing, spacing: spacing) {
                Text(right[0].uppercased()).type(t, kern: k)
                Text(right[1].uppercased()).type(t, kern: k).opacity(0.55)
                if more > 0 && story {
                    Text("Showing \(shown.count) of \(data.tracks.count)".uppercased()).type(t, kern: k).opacity(0.4)
                }
            }
            .lineLimit(1)
            .frame(width: ShareCardMetrics.width - 80, alignment: .trailing)
            .at(0, top)
        }
    }

    private func sleeve(_ side: CGFloat) -> some View {
        ZStack {
            if let c = data.cover { CoverFill(image: c, width: side, height: side) }
            else { Color(white: 0.2) }
            LinearGradient(stops: [.init(color: .white.opacity(0.10), location: 0),
                                   .init(color: .clear, location: 0.4)],
                           startPoint: UnitPoint(x: 0.1, y: 0.1), endPoint: UnitPoint(x: 0.9, y: 0.9))
        }
        .frame(width: side, height: side)
        .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(.white.opacity(0.10), lineWidth: 1))
        .shadow(color: .black.opacity(0.45), radius: 50, y: 50)
    }

    private func row(_ t: (title: String, duration: String), _ i: Int) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 22) {
            Text(String(format: "%02d", i + 1)).type(.mono(22), kern: 0.44).opacity(0.45)
                .frame(width: 34, alignment: .leading)
            Text(t.title).type(.sans(story ? 30 : 25, .medium), kern: story ? -0.3 : -0.25)
                .lineLimit(1).truncationMode(.tail)
                .frame(maxWidth: .infinity, alignment: .leading)
            Text(t.duration).type(.mono(22), kern: 0.44).opacity(0.55).fixedSize()
        }
        .padding(.vertical, story ? 15 : 10)
        .overlay(alignment: .top) { Rectangle().fill(.white.opacity(0.14)).frame(height: 1) }
    }

    @ViewBuilder private var storyBody: some View {
        let sz: CGFloat = shown.count > 8 ? 740 : 780
        let y = 370 + capH
        let half = (shown.count + 1) / 2
        sleeve(sz).at((ShareCardMetrics.width - sz) / 2, y)
        HStack(alignment: .top, spacing: 44) {
            VStack(spacing: 0) { ForEach(0..<half, id: \.self) { i in row(shown[i], i) } }
                .frame(maxWidth: .infinity)
            VStack(spacing: 0) { ForEach(half..<shown.count, id: \.self) { i in row(shown[i], i) } }
                .frame(maxWidth: .infinity)
        }
        .frame(width: ShareCardMetrics.width - 160)
        .at(80, y + sz + 56)
    }

    @ViewBuilder private var postBody: some View {
        let sz: CGFloat = 480
        let y = 210 + capH
        sleeve(sz).at(80, y)
        VStack(spacing: 0) {
            ForEach(Array(shown.enumerated()), id: \.offset) { i, t in row(t, i) }
            if more > 0 {
                Text("+ \(more) more tracks").type(.mono(22), kern: 0.44).opacity(0.5)
                    .padding(.leading, 56).padding(.top, 10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .overlay(alignment: .top) { Rectangle().fill(.white.opacity(0.14)).frame(height: 1) }
            }
        }
        .frame(width: ShareCardMetrics.width - 80 - (80 + sz + 48))
        .at(80 + sz + 48, y - 10)
        let title = CardType.sans(60, .bold), sub = CardType.sans(30, .regular)
        VStack(alignment: .leading, spacing: 10 + sub.cssShift(lineHeight: 30 * 1.25) + title.cssShift(lineHeight: 61.2)) {
            Text(data.title).type(title, kern: -2.1)
                .lineSpacing(61.2 - title.naturalLineHeight).lineLimit(3).minimumScaleFactor(0.6)
            Text(data.artist).type(sub)
                .lineSpacing(37.5 - sub.naturalLineHeight).lineLimit(3).opacity(0.72)
        }
        .frame(width: sz, alignment: .leading)
        .at(80, y + sz + 40 + title.cssShift(lineHeight: 61.2))
    }
}

// MARK: - Track · Exhibition

struct TrackShareCard: View {
    let data: TrackCardData
    let size: ShareCardSize

    private var story: Bool { size == .story }
    private static let page = Color(red: 0.953, green: 0.949, blue: 0.933)   // #f3f2ee
    private static let ink = Color(red: 0.078, green: 0.078, blue: 0.078)    // #141414

    /// The fitted title: font size, lines, and whether "04/64" fits on the last line.
    private struct Fit { var size: CGFloat; var lines: [String?]; var editionInline: Bool }

    private var edition: String {
        String(format: "%02d/%02d", data.number, max(data.count, data.number))
    }

    private var x1: CGFloat { story ? 300 : 380 }
    private let x2: CGFloat = 64
    private var coverH: CGFloat { story ? 1040 : 640 }

    private var fit: Fit {
        let W = ShareCardMetrics.width
        var ts: CGFloat = story ? 150 : 116
        let minSize: CGFloat = story ? 80 : 66
        while true {
            let t = CardType.sans(ts, .semibold)
            let lines = t.wrap(data.title, first: W - x1 - 56, rest: W - x2 - 56)
            let last = lines.last ?? ""
            let lastW = lines.count > 1 ? W - x2 - 56 : W - x1 - 56
            let inline = t.width(last) + ts * 0.3 + CardType.sans(ts, .light).width(edition) <= lastW
            if lines.count + (inline ? 0 : 1) <= 3 || ts <= minSize {
                return Fit(size: ts, lines: inline ? lines : lines + [nil], editionInline: inline)
            }
            ts -= 6
        }
    }

    var body: some View {
        let W = ShareCardMetrics.width, H = size.height
        let f = fit
        let ts = f.size, lh = ts
        let tTop = coverH - lh
        let t = CardType.sans(ts, .semibold), light = CardType.sans(ts, .light)
        let kern = -0.05 * ts
        ZStack(alignment: .topLeading) {
            Self.page
            if let c = data.cover { CoverFill(image: c, width: W, height: coverH, focusY: 0.4) }
            else { Color(white: 0.75).frame(width: W, height: coverH) }
            // The white step cut into the cover, holding the first title line.
            Self.page.frame(width: W - x1, height: lh + 1).at(x1, tTop)

            ForEach(Array(f.lines.enumerated()), id: \.offset) { i, line in
                let isLast = i == f.lines.count - 1
                HStack(alignment: .firstTextBaseline, spacing: 0) {
                    if let line { Text(line).type(t, kern: kern) }
                    if isLast {
                        Text(edition).type(light, kern: kern)
                            .padding(.leading, line == nil ? 0 : ts * 0.3)
                    }
                }
                .lineLimit(1).fixedSize()
                .at((i == 0 ? x1 : x2) + 16, tTop + CGFloat(i) * lh + lh * 0.02 + t.cssShift(lineHeight: lh))
            }

            captions
                .frame(width: W - 160, alignment: .leading)
                .at(80, tTop + CGFloat(f.lines.count) * lh + (story ? 54 : 30))

            CardFooter(title: data.isLocalFile ? "From my library" : "Listen on Bandcamp",
                       detail: data.host ?? (data.isLocalFile ? "Not on Bandcamp · local file" : nil),
                       ink: Self.ink, size: size)
        }
        .frame(width: W, height: H, alignment: .topLeading)
        .clipped()
        .foregroundStyle(Self.ink)
    }

    /// Artist / From / Track / Length, then Year (when known) / Format.
    private var captions: some View {
        let gap: CGFloat = 28
        let avail = ShareCardMetrics.width - 160 - 3 * gap
        let fr: [CGFloat] = [1.25, 1.6, 0.85, 0.75]
        let col = fr.map { avail * $0 / fr.reduce(0, +) }
        return VStack(alignment: .leading, spacing: story ? 22 : 14) {
            HStack(alignment: .top, spacing: gap) {
                cell("Artist", Text(data.artist), col[0])
                cell("From", Text(data.album).italic(), col[1])
                cell("Track", Text("\(data.number) of \(max(data.count, data.number))"), col[2])
                cell("Length", Text(cardClock(data.duration)), col[3])
            }
            HStack(alignment: .top, spacing: gap) {
                if let year = data.year {
                    cell("Year", Text(year), col[0])
                    cell("Format", Text(data.format), col[1] + col[2] + col[3] + 2 * gap)
                } else {
                    cell("Format", Text(data.format), col.reduce(0, +) + 3 * gap)
                }
            }
        }
    }

    private func cell(_ key: String, _ value: Text, _ width: CGFloat) -> some View {
        let v = CardType.sans(story ? 28 : 24, .medium)
        let lh = v.size * 1.25
        return VStack(alignment: .leading, spacing: story ? 6 : 4) {
            Text(key.uppercased()).type(.mono(story ? 19 : 17), kern: (story ? 19 : 17) * 0.08).opacity(0.5)
            value.font(v.font).kerning(-0.01 * v.size)
                .lineSpacing(lh - v.naturalLineHeight).lineLimit(3)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.top, story ? 12 : 9)
        .frame(width: width, alignment: .topLeading)
        .overlay(alignment: .top) { Rectangle().fill(.black.opacity(0.18)).frame(height: 1) }
    }
}

// MARK: - Artist · Sequel, top fade

struct ArtistShareCard: View {
    let data: ArtistCardData
    let size: ShareCardSize

    private var story: Bool { size == .story }
    private static let page = Color(white: 3 / 255)
    private static let sx: CGFloat = 0.74
    private static let maxW = (ShareCardMetrics.width - 160) / sx * 0.94

    private struct Layout {
        var nameSize: CGFloat
        var nameLines: [String]
        var rowSize: CGFloat
        var rows: [(title: String, year: String?)]
        var top: CGFloat
        var rowsTop: CGFloat
    }

    private var layout: Layout {
        var nameFs: CGFloat = story ? 250 : 190
        var lines: [String]
        while true {
            lines = CardType.serif(nameFs).wrap(data.name.uppercased(), first: Self.maxW, rest: Self.maxW)
            if lines.count <= 2 || nameFs <= 110 { break }
            nameFs -= 10
        }
        let rows = Array(data.releases.prefix(4))
        var fs: CGFloat = story ? 118 : 92
        func rowW(_ r: (title: String, year: String?)) -> CGFloat {
            (r.year.map { CardType.serif(fs * 0.42).width(":" + $0) + fs * 0.12 } ?? 0)
                + CardType.serif(fs).width(r.title.uppercased())
        }
        while fs > (story ? 44 : 36), (rows.map(rowW).max() ?? 0) > Self.maxW { fs -= 4 }
        let top: CGFloat = story ? (lines.count > 1 ? 560 : 640) : (lines.count > 1 ? 300 : 380)
        let rowsTop = top + 44 + CGFloat(lines.count) * nameFs * 0.9 + (story ? 36 : 20)
        return Layout(nameSize: nameFs, nameLines: lines, rowSize: fs, rows: rows, top: top,
                      rowsTop: rowsTop)
    }

    var body: some View {
        let W = ShareCardMetrics.width, H = size.height
        let L = layout
        let photoH: CGFloat = story ? 960 : 640
        let fallback = data.photo == nil
        ZStack(alignment: .topLeading) {
            Self.page
            if let img = data.photo ?? data.fallbackCover {
                CoverFill(image: img, width: W, height: photoH, focusY: fallback ? 0.5 : 0.18)
                    .grayscale(1).contrast(1.08)
                    .colorMultiply(Color(white: fallback ? 0.8 : 0.92))
            }
            LinearGradient(stops: [.init(color: Self.page.opacity(0.15), location: 0),
                                   .init(color: Self.page.opacity(0), location: 0.25),
                                   .init(color: Self.page.opacity(0.6), location: 0.66),
                                   .init(color: Self.page, location: 1)],
                           startPoint: .top, endPoint: .bottom)
                .frame(width: W, height: photoH)

            let label = ([data.location] + data.tags.map(Optional.some)).compactMap { $0 }
                .filter { !$0.isEmpty }.joined(separator: " · ")
            if !label.isEmpty {
                Text(label.uppercased()).type(.mono(22, .medium), kern: 1.32).opacity(0.7)
                    .lineLimit(1).frame(width: W - 160, alignment: .leading)
                    .at(80, L.top + CardType.mono(22).cssShift(lineHeight: 22 * 1.2))
            }

            let name = CardType.serif(L.nameSize)
            ForEach(Array(L.nameLines.enumerated()), id: \.offset) { i, line in
                Text(line).type(name, kern: -0.02 * L.nameSize)
                    .lineLimit(1).fixedSize()
                    .scaleEffect(x: Self.sx, y: 1, anchor: .leading)
                    .frame(width: W, alignment: .leading)
                    .at(76, L.top + 44 + CGFloat(i) * L.nameSize * 0.9 + name.cssShift(lineHeight: L.nameSize * 0.9))
            }

            let fs = L.rowSize, rowT = CardType.serif(fs)
            ForEach(Array(L.rows.enumerated()), id: \.offset) { i, r in
                HStack(alignment: .firstTextBaseline, spacing: fs * 0.12) {
                    if let y = r.year { Text(":" + y).type(.serif(fs * 0.42)).opacity(0.9) }
                    Text(r.title.uppercased()).type(rowT, kern: -0.01 * fs)
                        .lineLimit(1).truncationMode(.tail)
                }
                .frame(width: Self.maxW / 0.94, alignment: .leading)
                .scaleEffect(x: Self.sx, y: 1, anchor: .leading)
                .frame(width: W, alignment: .leading)
                .at(76, L.rowsTop + CGFloat(i) * fs * 0.98 + rowT.cssShift(lineHeight: fs * 0.98))
            }

            // The billing block under a hairline, bottom left, level with the signature.
            ArtistCardClosing(releaseCount: data.releaseCount, plays: data.plays, host: data.host, size: size)
                .frame(width: W - 80, height: H - ShareCardMetrics.bottom(size), alignment: .bottomLeading)
                .at(80, 0)
            CardSignature(size: size)
        }
        .frame(width: W, height: H, alignment: .topLeading)
        .clipped()
        .foregroundStyle(cardInk)
    }
}

/// The artist card's closing block — "Credits", a film poster's billing block: under a hairline,
/// "IN MY LIBRARY 8 RELEASES  PLAYED 155 TIMES / SUPPORT THEM AT MAKALA.BANDCAMP.COM", small
/// raised labels before condensed serif capitals. Only the address line shrinks to fit. Artists
/// not on Bandcamp get one grey line instead. It is the card's only credit (no footer credit).
struct ArtistCardClosing: View {
    let releaseCount: Int
    let plays: Int
    /// Bandcamp address; nil for artists not on Bandcamp.
    let host: String?
    let size: ShareCardSize

    private var story: Bool { size == .story }
    private var boxWidth: CGFloat { story ? 800 : 780 }
    private static let sx: CGFloat = 0.74
    private var releases: String { "\(releaseCount) release\(releaseCount == 1 ? "" : "s")" }

    var body: some View {
        if let host { billing(host) } else { notOnBandcamp }
    }

    private var notOnBandcamp: some View {
        let fs: CGFloat = story ? 19 : 17
        return Text("\(releases) in my library · not on Bandcamp".uppercased())
            .font(CardType.mono(fs).font).kerning(fs * 0.12).opacity(0.55)
            .lineLimit(1).minimumScaleFactor(0.7)
            .frame(width: boxWidth, alignment: .leading)
    }

    private func billing(_ host: String) -> some View {
        let big: CGFloat = story ? 54 : 46
        let small: CGFloat = story ? 21 : 19
        let address = host.uppercased()
        // Shrink the address line (label included, as one measure) until it fits the box.
        var big2 = big
        let room = boxWidth / Self.sx * 0.92
        while big2 > 30, CardType.serif(big2).width("SUPPORT THEM AT " + address) > room { big2 -= 1 }
        return VStack(alignment: .leading, spacing: 0) {
            Rectangle().fill(.white.opacity(0.28)).frame(width: boxWidth, height: 1)
                .padding(.bottom, story ? 20 : 14)
            VStack(alignment: .leading, spacing: 0) {
                HStack(alignment: .firstTextBaseline, spacing: 0) {
                    credit("IN MY LIBRARY", releases.uppercased(), size: big, small: small)
                    credit("PLAYED", "\(plays) TIME\(plays == 1 ? "" : "S")", size: big, small: small)
                }
                .frame(height: big * 1.08)
                HStack(alignment: .firstTextBaseline, spacing: 0) {
                    credit("SUPPORT THEM AT", address, size: big2, small: small)
                }
                .frame(height: big2 * 1.08)
            }
            .fixedSize()
            .scaleEffect(x: Self.sx, y: 1, anchor: .leading)
            .frame(width: boxWidth, alignment: .leading)
        }
    }

    /// A small raised label, then the billed value in capitals.
    private func credit(_ label: String, _ value: String, size: CGFloat, small: CGFloat) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 0) {
            Text(label).font(CardType.serif(small).font).kerning(small * 0.08)
                .baselineOffset(small * 0.32)
                .padding(.trailing, small * 0.35)
            Text(value).font(CardType.serif(size).font).kerning(size * 0.01)
                .padding(.trailing, size * 0.5)
        }
        .lineLimit(1).fixedSize()
    }
}

/// The plain lowercase "cabin" signature alone, bottom right (cards whose credit sits elsewhere).
struct CardSignature: View {
    var ink: Color = cardInk
    let size: ShareCardSize

    var body: some View {
        Text("cabin").font(CardType.sans(30, .semibold).font).kerning(-0.3).opacity(0.62)
            .foregroundStyle(ink)
            .frame(width: ShareCardMetrics.width - 80, height: size.height - ShareCardMetrics.bottom(size),
                   alignment: .bottomTrailing)
    }
}

// MARK: - Album backdrop (decided once per cover; the app caches the result with the artwork)

/// What the album card's backdrop needs from a cover: whether it's mostly light, and its most
/// vivid colour. Pure pixel work on a 96×96 copy: call it off the main actor.
struct ShareCardPalette: Codable, Equatable, Sendable {
    /// Mean luminance, 0…1.
    var lightness: Double
    /// The most vivid colour's hue and saturation (HSB), nil when the cover has none (greys).
    var vividHue: Double?
    var vividSaturation: Double?

    /// Mostly light covers wash out when blurred (white text on a pale field), so they sit on
    /// their most vivid colour, darkened, instead.
    static let lightThreshold = 0.62

    var isLight: Bool { lightness >= Self.lightThreshold }

    init(lightness: Double, vividHue: Double?, vividSaturation: Double?) {
        self.lightness = lightness; self.vividHue = vividHue; self.vividSaturation = vividSaturation
    }

    init?(cover cg: CGImage) {
        guard let px = Self.pixels(cg, side: 96) else { return nil }
        var lumSum = 0.0
        // Chroma-weighted hue buckets: the bucket with the most colour wins.
        var buckets = [(w: Double, r: Double, g: Double, b: Double)](repeating: (0, 0, 0, 0), count: 12)
        let n = px.count / 4
        for i in 0..<n {
            let r = Double(px[i * 4]) / 255, g = Double(px[i * 4 + 1]) / 255, b = Double(px[i * 4 + 2]) / 255
            lumSum += 0.2126 * r + 0.7152 * g + 0.0722 * b
            let mx = max(r, g, b), mn = min(r, g, b), chroma = mx - mn
            guard chroma > 0.12 else { continue }
            let h = Self.hue(r, g, b, mx, chroma)
            let k = min(11, Int(h * 12))
            let w = chroma * chroma
            buckets[k].w += w; buckets[k].r += r * w; buckets[k].g += g * w; buckets[k].b += b * w
        }
        lightness = lumSum / Double(n)
        if let best = buckets.max(by: { $0.w < $1.w }), best.w > Double(n) * 0.0002 {
            let r = best.r / best.w, g = best.g / best.w, b = best.b / best.w
            let mx = max(r, g, b), mn = min(r, g, b)
            vividHue = Self.hue(r, g, b, mx, mx - mn)
            vividSaturation = mx > 0 ? (mx - mn) / mx : 0
        } else {
            vividHue = nil; vividSaturation = nil
        }
    }

    /// The card backdrop for this cover. `tiny` is the cover's blur source (`blurSource`).
    func background(tiny: CGImage?) -> ShareCardBackground {
        if isLight {
            guard let h = vividHue else { return .black }
            let s = min(max(vividSaturation ?? 0.7, 0.68), 0.85)
            return .vivid(Color(hue: h, saturation: s, brightness: 0.48),
                          Color(hue: h, saturation: s, brightness: 0.23))
        }
        return tiny.map { .coverBlur($0) } ?? .black
    }

    /// A 12×12 copy of the cover: stretched and blurred, it's the "blurred cover colours" field,
    /// far cheaper than blurring the full-size cover.
    static func blurSource(_ cg: CGImage) -> CGImage? {
        guard let ctx = context(side: 12) else { return nil }
        ctx.interpolationQuality = .high
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: 12, height: 12))
        return ctx.makeImage()
    }

    private static func context(side: Int) -> CGContext? {
        CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side * 4,
                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
    }

    private static func pixels(_ cg: CGImage, side: Int) -> [UInt8]? {
        guard let ctx = context(side: side) else { return nil }
        ctx.interpolationQuality = .medium
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: side, height: side))
        guard let data = ctx.data else { return nil }
        let p = data.bindMemory(to: UInt8.self, capacity: side * side * 4)
        return Array(UnsafeBufferPointer(start: p, count: side * side * 4))
    }

    private static func hue(_ r: Double, _ g: Double, _ b: Double, _ mx: Double, _ c: Double) -> Double {
        guard c > 0 else { return 0 }
        var h: Double
        if mx == r { h = ((g - b) / c).truncatingRemainder(dividingBy: 6) }
        else if mx == g { h = (b - r) / c + 2 }
        else { h = (r - g) / c + 4 }
        h /= 6
        return h < 0 ? h + 1 : h
    }
}
