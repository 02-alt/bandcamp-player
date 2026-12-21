import SwiftUI

/// A section heading on a page, Apple Music style: title case, bold, primary text (the Playlists
/// rails' look). Use instead of tiny letter-spaced caps labels, which made pages hard to scan.
public struct SectionTitle: View {
    let text: String
    @Environment(\.palette) private var p

    public init(_ text: String) { self.text = text }

    public var body: some View {
        Text(text).font(.uiSection.weight(.bold)).kerning(-0.3)
            .foregroundStyle(p.text).lineLimit(1)
            .accessibilityAddTraits(.isHeader)
    }
}

/// A group heading inside a panel, sheet or settings card — smaller than `SectionTitle`, like a
/// grouped form's section header.
public struct GroupTitle: View {
    let text: String
    @Environment(\.palette) private var p

    public init(_ text: String) { self.text = text }

    public var body: some View {
        #if os(macOS)
        Text(text).font(.uiBody.weight(.semibold)).foregroundStyle(p.text).lineLimit(1)
            .accessibilityAddTraits(.isHeader)
        #else
        Text(text).font(.uiSubheadline.weight(.semibold)).foregroundStyle(p.text).lineLimit(1)
            .accessibilityAddTraits(.isHeader)
        #endif
    }
}

/// A wide card washed in its own covers, blurred. Dark mode dims them for white text; white mode is a
/// white card that only takes their colour (like the page, see `LitWall`), with dark text.
public struct CoverWashCard<Art: View, Content: View>: View {
    let width: CGFloat
    let height: CGFloat
    @ViewBuilder var art: () -> Art
    @ViewBuilder var content: () -> Content
    @Environment(\.palette) private var p

    public init(width: CGFloat, height: CGFloat,
                @ViewBuilder art: @escaping () -> Art, @ViewBuilder content: @escaping () -> Content) {
        self.width = width; self.height = height; self.art = art; self.content = content
    }

    public var body: some View {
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

/// Where each song's piece sits along the album line (2 pt apart, widths by song length).
/// Magnified (`mg` 1), the playing song takes 60 % of the line and the others share the rest.
public enum AlbumPieces {
    public static func layout(_ lengths: [CGFloat], current: Int, width: CGFloat, mg: CGFloat) -> [(x: CGFloat, w: CGFloat)] {
        let gap: CGFloat = 2
        let avail = max(1, width - gap * CGFloat(lengths.count - 1))
        let total = max(1, lengths.reduce(0, +))
        let curW = lengths.count == 1 ? avail : mix(lengths[current] / total * avail, avail * 0.6, mg)
        let others = max(1, total - lengths[current]), rest = avail - curW
        var x: CGFloat = 0
        return lengths.enumerated().map { i, d in
            let w = i == current ? curW : d / others * rest
            defer { x += w + gap }
            return (x, w)
        }
    }

    @inline(__always) private static func mix(_ a: CGFloat, _ b: CGFloat, _ t: CGFloat) -> CGFloat { a + (b - a) * t }
}
