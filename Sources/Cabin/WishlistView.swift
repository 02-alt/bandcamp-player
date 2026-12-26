import SwiftUI
import AppKit
import CabinCore

/// The account's Bandcamp wishlist — saved-but-not-bought items. They stream (Bandcamp serves
/// public previews / full streams for freely-streamable tracks) and each links straight out to
/// buy. Kept separate from the owned library so they never touch stats/radio/health.
struct WishlistView: View {
    @EnvironmentObject var state: AppState
    @EnvironmentObject var player: PlayerEngine
    @Environment(\.palette) private var p

    @State private var gridWidth: CGFloat = 800
    private var layout: (columns: [GridItem], spacing: CGFloat) { CoverGrid.columns(for: gridWidth) }
    private let pageSize = 20
    /// How many items are currently rendered. Wishlists can be huge (hundreds of items), and
    /// each cover is a remote image — so reveal them in pages instead of loading all at once.
    @State private var shown = 20

    var body: some View {
        // No page title: the toolbar's tab switch already says Wishlist.
        VStack(spacing: Space.s4) {
            if BandcampFriday.isToday() { bandcampFridayBanner }
            content
        }
        // Unstructured so a view churn mid-load can't cancel it — a cancelled load fell back to
        // .idle with nothing on screen and nothing retrying (the "blank Wishlist" bug).
        .task { Task { await state.syncWishlist() } }
    }

    /// Shown only on Bandcamp Friday — a nudge to buy today, when the artist keeps ~100%.
    private var bandcampFridayBanner: some View {
        HStack(spacing: Space.s3) {
            Image(systemName: "tag.fill").font(.system(size: 14, weight: .bold))
            VStack(alignment: .leading, spacing: 1) {
                Text("It's Bandcamp Friday").font(.uiBody.weight(.bold))
                Text("Buy today — Bandcamp waives its cut, so the artist keeps ~100%.")
                    .font(.uiSubheadline).opacity(0.85)
            }
            Spacer()
        }
        .foregroundStyle(p.accentInk)
        .padding(.vertical, Space.s3).padding(.horizontal, Space.s4)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: Radius.sm, style: .continuous).fill(p.accent))
        .accessibilityElement(children: .combine)
        .accessibilityLabel("It's Bandcamp Friday. Buy today and the artist keeps about 100 percent.")
    }

    /// The count, small and quiet above the grid (the page has no title). Refresh lives in
    /// View ▸ Refresh Wishlist (⌘R); a refresh over an existing list shows its loader here, since
    /// the full-screen loader only shows on the very first (empty) load.
    private var countLine: some View {
        HStack(spacing: Space.s2) {
            Text(state.wishlist.count == 1 ? "1 album" : "\(state.wishlist.count) albums")
                .font(.uiSubheadline.weight(.medium)).foregroundStyle(p.muted)
            if case .loading = state.wishlistLoad { OrbLoader(size: 12) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder private var content: some View {
        switch state.wishlistLoad {
        // Not loaded yet counts as loading: the load starts as the page appears.
        case .idle where state.wishlist.isEmpty, .loading where state.wishlist.isEmpty:
            OrbLoadingRow(text: "Loading your wishlist…", size: 64)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        case .failed where state.wishlist.isEmpty && state.bandcampSessionExpired:
            ContentUnavailableView {
                Label("Bandcamp Session Expired", systemImage: "person.crop.circle.badge.exclamationmark")
            } description: {
                Text("Sign in to Bandcamp again to see your wishlist. Your library stays as it is.")
            } actions: {
                Button("Reconnect…") { state.connect() }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        case .failed(let msg) where state.wishlist.isEmpty:
            ContentUnavailableView {
                Label("Couldn't Load Your Wishlist", systemImage: "exclamationmark.triangle")
            } description: {
                Text(msg)
            } actions: {
                Button("Try Again") { Task { await state.syncWishlist(force: true) } }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        case .loaded where state.wishlist.isEmpty:
            ContentUnavailableView {
                Label("No Wishlist Albums", systemImage: "heart")
            } description: {
                Text("Albums you save on Bandcamp appear here.")
            } actions: {
                Button("Open Bandcamp") { NSWorkspace.shared.open(URL(string: "https://bandcamp.com")!) }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        default:
            grid
        }
    }

    private var grid: some View {
        ScrollView {
            countLine
                .padding(.top, Space.s4)
                .padding(.bottom, Space.s3)
            LazyVGrid(columns: layout.columns, alignment: .leading, spacing: layout.spacing) {
                ForEach(state.wishlist.prefix(shown)) { album in
                    WishlistCard(album: album)
                }
            }
            // Cells report their cover frames, so a cover can fly to its album page (AlbumFlight).
            .modifier(ZoomGridSpace(source: .wishlist))

            if state.wishlist.count > shown {
                Button {
                    withAnimation(.easeInOut(duration: 0.2)) {
                        shown = min(shown + pageSize, state.wishlist.count)
                    }
                } label: {
                    Text("Load more (\(state.wishlist.count - shown) left)")
                        .font(.uiBody.weight(.semibold))
                }
                .modifier(GlassButton()).controlSize(.large)
                .frame(maxWidth: .infinity)
                .padding(.top, Space.s5)
            }
            BottomRoom(height: Space.s5 + state.playerBarHeight)
        }
        .runsUnderPlayer()
        .scrollIndicators(.never)
        .pageBleed()
        .dissolveTop()   // under the toolbar, like Playlists
        .measureWidth { gridWidth = $0 }
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(CrateCoverSource.space)) } action: {
            GridCoverSource.wishlist.viewport = $0
        }
        // A refresh (or first load) resets paging back to the first page.
        .onChange(of: state.wishlist.count) { _, _ in shown = pageSize }
    }
}

/// A wishlist cover: hover to stream-preview it, with an always-visible "buy on Bandcamp" badge.
struct WishlistCard: View {
    let album: Album
    @EnvironmentObject var state: AppState
    @EnvironmentObject var player: PlayerEngine
    @Environment(\.palette) private var p
    @State private var hovering = false

    var body: some View {
        VStack(alignment: .leading, spacing: Space.s3) {
            AlbumArt(album: album)
                .accessibilityHidden(true)
                .aspectRatio(1, contentMode: .fit)
                .gridCoverFrame(album.id, enabled: true, in: .wishlist)
                .overlay { hoverOverlay }
                .overlay(alignment: .topLeading) { bandcampFridayBadge }
                .overlay(alignment: .topTrailing) { buyBadge }
                .scaleEffect(hovering ? 1.035 : 1)
                .tileShadow(lifted: hovering)
                .animation(Motion.lift, value: hovering)
                // Out on its way to (or back from) its album page.
                .liftsOff(album.id, state.flights)
            AlbumCaption(album: album)
        }
        // Click anywhere on the card to open its read-only detail page (the small badges and the
        // hover-preview button intercept their own clicks first).
        .contentShape(Rectangle())
        .onTapGesture { state.openExternalAlbum(album) }
        .onHover { hovering = $0 }
        .accessibilityAddTraits(.isButton)
        .accessibilityLabel("\(album.title) by \(album.artist)")
        .accessibilityHint("Opens the album details")
        .appContextMenu { menu }
    }

    /// A soft dim + "open details" affordance on hover — the whole cover opens the detail page.
    @ViewBuilder private var hoverOverlay: some View {
        RoundedRectangle(cornerRadius: Radius.sm, style: .continuous)
            .fill(.black.opacity(hovering ? 0.18 : 0))
            .animation(.easeInOut(duration: 0.15), value: hovering)
            .allowsHitTesting(false)
    }

    /// A small tag hinting the item is best bought on Bandcamp Friday — subtle most days,
    /// accent-highlighted when today actually is one.
    @ViewBuilder private var bandcampFridayBadge: some View {
        if album.bandcampItemURL != nil {
            let today = BandcampFriday.isToday()
            CoverChip(system: "tag.fill", lit: today)
                .accessibilityHidden(true)
                .help(today ? "It's Bandcamp Friday — the artist keeps ~100% today"
                            : "Tip: buy on Bandcamp Friday and the artist keeps ~100%"
                              + (BandcampFriday.nextLabel().map { " (next: \($0))" } ?? ""))
        }
    }

    /// Always-visible "open on Bandcamp to buy" badge.
    @ViewBuilder private var buyBadge: some View {
        if album.bandcampItemURL != nil {
            // Flat at rest, glass only under the pointer — glass on every cover made grids stutter.
            if hovering {
                Button { buy() } label: {
                    Image(systemName: "bag").font(.uiCallout).frame(width: 16, height: 16)
                }
                .modifier(GlassButton(shape: .circle))
                .padding(Space.s2)
                .tip("Buy on Bandcamp")
            } else {
                CoverChip(system: "bag")
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("Buy on Bandcamp")
                    .accessibilityAddTraits(.isButton)
                    .accessibilityAction { buy() }
            }
        }
    }

    private var menu: [AppMenuItem] {
        var items: [AppMenuItem] = [
            AppMenuItem(title: "Open Details", systemImage: "square.stack") { state.openExternalAlbum(album) }
        ]
        if album.isPlayable {
            items.append(AppMenuItem(title: "Play Preview", systemImage: "play.fill") {
                state.play(album, on: player)
            })
        }
        if album.bandcampItemURL != nil {
            items.append(AppMenuItem(title: "Buy on Bandcamp", systemImage: "bag") { buy() })
        }
        return items
    }

    private func buy() {
        guard let s = album.bandcampItemURL, let url = URL(string: s) else { return }
        NSWorkspace.shared.open(url)
    }
}
