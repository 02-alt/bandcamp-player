import SwiftUI

/// Shared sizing for the cover grids (library, wishlist, artist pages, playlists), so every page's
/// covers sit in the same columns with the same gaps and corners.
///
/// `GridItem(.adaptive(minimum:))` already reflows the *number* of columns to fit, but with a single
/// fixed minimum a narrow width collapses to one enormous cover while a wide one keeps tiles smaller
/// than they could be. So the minimum tile and the gap follow the measured content width: tighter
/// when cramped, roomy at desk sizes. On a phone the grid is always two covers across (Apple Music's
/// look); from about a small iPad window up it is the Mac's columns.
public enum CoverGrid {
    /// The corner of a cover in a grid or shelf.
    public static let corner: CGFloat = Radius.sm

    /// Minimum tile side and gap for a content width.
    public static func metrics(for width: CGFloat) -> (minTile: CGFloat, spacing: CGFloat) {
        #if os(iOS)
        // A phone (and an iPad's narrowest split): two covers across, 16 pt apart.
        if width < 500 { return (max(100, (width - Space.s4) / 2 - 1), Space.s4) }
        #endif
        switch width {
        case ..<380: return (108, Space.s3)   // very narrow: two small covers rather than one giant one
        case ..<620: return (140, Space.s4)
        default:     return (170, Space.s6)   // roomy: the original feel
        }
    }

    public static func columns(for width: CGFloat) -> (columns: [GridItem], spacing: CGFloat) {
        let m = metrics(for: width)
        return ([GridItem(.adaptive(minimum: m.minTile), spacing: m.spacing, alignment: .top)], m.spacing)
    }

    /// The same columns as a fixed tile side, for pages whose cards are drawn at a given size, so
    /// playlists, sets and stations line up with the album grids.
    public static func tile(for width: CGFloat) -> (side: CGFloat, spacing: CGFloat, count: Int) {
        let m = metrics(for: width)
        let n = max(1, ((width + m.spacing) / (m.minTile + m.spacing)).rounded(.down))
        // (To a quarter point: whole points left the row short of the right margin.)
        return (((width - (n - 1) * m.spacing) / n * 4).rounded(.down) / 4, m.spacing, Int(n))
    }

    /// The vertical gap between grid rows (room for each cover's title and artist).
    public static func rowSpacing(for width: CGFloat) -> CGFloat { metrics(for: width).spacing < Space.s6 ? Space.s5 : Space.s6 }

    /// Covers on a sideways shelf (an album or artist page's "more" rows).
    public static let shelfTile: CGFloat = 170
}

extension View {
    /// Reports this view's width, de-bounced to meaningful (>0.5 pt) changes. A background
    /// `GeometryReader`, so it composes inside a ScrollView.
    public func measureWidth(_ onChange: @escaping (CGFloat) -> Void) -> some View {
        background(
            GeometryReader { g in
                Color.clear
                    .onAppear { onChange(g.size.width) }
                    .onChange(of: g.size.width) { old, w in if abs(old - w) > 0.5 { onChange(w) } }
            }
        )
    }
}

/// A grid of covers on the shared columns. Measures its own width, so callers just hand it items.
public struct CoverGridStack<Item: Identifiable, Cell: View>: View {
    let items: [Item]
    @ViewBuilder var cell: (Item) -> Cell
    @State private var width: CGFloat = 0

    public init(_ items: [Item], @ViewBuilder cell: @escaping (Item) -> Cell) {
        self.items = items; self.cell = cell
    }

    public var body: some View {
        let g = CoverGrid.columns(for: width)
        LazyVGrid(columns: g.columns, alignment: .leading, spacing: CoverGrid.rowSpacing(for: width)) {
            ForEach(items) { cell($0) }
        }
        .measureWidth { width = $0 }
    }
}
