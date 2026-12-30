import SwiftUI

/// Album cover (monochrome gradient placeholder; real artwork drops in later).
/// Artwork — embedded bytes or a remote URL — is decoded + downsampled OFF the main thread,
/// so scrolling a grid/wheel of fresh covers never hitches on a synchronous JPEG decode.
struct AlbumArt: View {
    let album: Album
    var corner: CGFloat
    @Environment(\.palette) private var p
    @Environment(\.displayScale) private var displayScale
    @State private var image: PlatformImage?
    /// The decode size for this cover's on-screen size (an `ArtworkCache` bucket). Only ever
    /// grows, so a cover that's been big doesn't drop to a softer bitmap. 0 until laid out.
    @State private var decodePixels: CGFloat = 0
    /// Takes the art synchronously (memory, then disk) so it never shows the bare gradient.
    private let eager: Bool

    /// `image`: the art, when it's already decoded, drawn from the first frame instead of the
    /// placeholder (a cover that's moving can't wait a frame for it).
    /// `eager`: for a single cover that appears suddenly (the mini player, Now Playing): no image
    /// passed → take any size already decoded, or the copy on disk, on the first frame
    /// (`ArtworkCache.immediateCover`). Leave it off in grids and lists.
    init(album: Album, corner: CGFloat = Radius.sm, image: PlatformImage? = nil, eager: Bool = false) {
        self.album = album
        self.corner = corner
        self.eager = eager
        _image = State(initialValue: image ?? (eager ? ArtworkCache.immediateCover(album) : nil))
    }

    /// Re-load only when the actual artwork source changes, not on every unrelated album mutation.
    private var artKey: String {
        if let d = album.artworkData { return "d:\(album.id.uuidString):\(d.count)" }
        return album.artworkURL?.absoluteString ?? "none"
    }

    var body: some View {
        RoundedRectangle(cornerRadius: corner, style: .continuous)
            .fill(album.cover)
            .overlay {
                if let image {
                    Image(platformImage: image)
                        .resizable().scaledToFill()
                }
            }
            // Clip to the square cover: `scaledToFill` overflows for a non-square (imported)
            // image, and `.overlay` doesn't clip that overflow — so clip the whole cover here.
            .clipShape(RoundedRectangle(cornerRadius: corner, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: corner, style: .continuous)
                    .strokeBorder(p.edgeSoft, lineWidth: 1)
            )
            .onGeometryChange(for: CGFloat.self) { max($0.size.width, $0.size.height) } action: { side in
                let px = ArtworkCache.bucket(forPoints: side, scale: displayScale)
                if px > decodePixels { decodePixels = px }
            }
            // Another album in the same place (the player's next song): show its art at once.
            .onChange(of: artKey) { _, _ in
                if eager { image = ArtworkCache.immediateCover(album) }
            }
            .task(id: "\(artKey)|\(Int(decodePixels))") {
                guard decodePixels > 0 else { return }
                let loaded: PlatformImage?
                if let d = album.artworkData {
                    loaded = await ArtworkCache.embedded(id: album.id, data: d, maxPixel: decodePixels)
                } else if let remote = album.artworkURL {
                    loaded = await ArtworkCache.remote(remote, maxPixel: decodePixels)
                } else {
                    loaded = nil
                }
                // An eager cover keeps what it showed if the fetch fails (offline).
                if loaded != nil || !eager { image = loaded }
            }
    }
}

/// A passive metadata tag (LOSSLESS, format, source) — read-only, not a button.
/// Styled as a subtle outlined chip so it doesn't invite a click. `filled` just
/// nudges emphasis (brighter text + faint fill) for the quality badge.
struct Pill: View {
    let text: String
    var filled: Bool = false
    @Environment(\.palette) private var p

    var body: some View {
        Text(text)
            .scaledFont(11, weight: .semibold).kerning(0.6)
            .textCase(.uppercase)
            .padding(.vertical, 3).padding(.horizontal, 8)
            .foregroundStyle(filled ? p.text : p.muted2)
            .background(
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .fill(filled ? p.text.opacity(0.10) : .clear)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .strokeBorder(p.edgeSoft, lineWidth: 1)
            )
            .accessibilityAddTraits(.isStaticText)
    }
}

struct IconButton: View {
    let system: String
    var action: () -> Void = {}
    @Environment(\.palette) private var p

    var body: some View {
        Button(action: action) {
            Image(systemName: system)
                .scaledFont(14)
                .foregroundStyle(p.text)
                .contentTransition(.symbolEffect(.replace))
                #if os(iOS)
                .frame(width: 22, height: 22)
                #else
                .frame(width: 36, height: 36)
                .glass(in: Circle(), interactive: true)
                .contentShape(Rectangle().inset(by: -4))   // 44 pt touch target, same look
                #endif
        }
        // iOS: the system's circular Liquid Glass button (its own press and 44 pt hit area).
        #if os(iOS)
        .buttonStyle(.glass)
        .buttonBorderShape(.circle)
        .controlSize(.large)
        #else
        .buttonStyle(.soft)
        #endif
        .symbolButtonAccessibility(system)
    }
}


/// A cover in a page's grid (search, wishlist, an artist's albums): the shared corner and shadow,
/// title and artist below in Dynamic Type. `owners` puts the friends-who-own-it macaron on the cover.
struct GridCover<Badge: View>: View {
    let album: Album
    var subtitle: String? = nil
    @ViewBuilder var badge: () -> Badge
    @Environment(\.palette) private var p
    #if os(iOS)
    @Environment(\.hiddenCoverID) private var hiddenCoverID
    #else
    private let hiddenCoverID: UUID? = nil
    #endif

    var body: some View {
        VStack(alignment: .leading, spacing: Space.s2) {
            AlbumArt(album: album, corner: CoverGrid.corner)
                .aspectRatio(1, contentMode: .fit)
                .overlay(alignment: .bottomTrailing) { badge() }
                // Its copy is flying to (or from) the album page.
                .opacity(album.id == hiddenCoverID ? 0 : 1)
                .tileShadow()
            VStack(alignment: .leading, spacing: 2) {
                Text(album.title).font(.uiSubheadline.weight(.semibold)).foregroundStyle(p.text).lineLimit(1)
                Text(subtitle ?? album.artist).font(.uiSubheadline).foregroundStyle(p.muted).lineLimit(1)
            }
        }
        .contentShape(Rectangle())
    }
}

extension GridCover where Badge == EmptyView {
    init(album: Album, subtitle: String? = nil) {
        self.init(album: album, subtitle: subtitle, badge: { EmptyView() })
    }
}

extension GridCover where Badge == AnyView {
    /// With the macaron of friends who also own it, when there are any.
    init(album: Album, owners: [Friend], subtitle: String? = nil) {
        self.init(album: album, subtitle: subtitle) {
            AnyView(Group { if !owners.isEmpty { OwnersMacaron(friends: owners, size: 33).padding(Space.s2) } })
        }
    }
}
