#if os(iOS)
import SwiftUI
import UIKit

/// A self-contained, shareable "now playing" poster rendered to an image via `ImageRenderer` —
/// the iPhone port of the Mac's share card. Takes a resolved cover image because ImageRenderer
/// runs outside the SwiftUI environment and can't wait on async remote-image loads.
struct NowPlayingCard: View {
    let title: String
    let artist: String
    let cover: UIImage?
    let coverFallback: LinearGradient
    /// The cover's main colour, washed behind the art (nil → a neutral grey).
    var glow: Color? = nil
    /// Short Bandcamp link (host, e.g. "artist.bandcamp.com") printed on the card so it stays
    /// discoverable even when the image is re-shared without the attached URL.
    var link: String? = nil

    // Portrait "poster", the same size as the Mac's.
    static let size = CGSize(width: 1080, height: 1350)
    private static let corner: CGFloat = 60

    var body: some View {
        // Always a dark poster (independent of the app's light/dark) so white text stays legible
        // and the card looks the same wherever it's shared.
        let wash = glow ?? Color(white: 0.16)
        ZStack {
            RoundedRectangle(cornerRadius: Self.corner, style: .continuous)
                .fill(Color(white: 0.055))
                .overlay {
                    coverArt.scaledToFill()
                        .blur(radius: 90).opacity(0.55)
                        .overlay(Rectangle().fill(wash.opacity(0.30)).blendMode(.plusLighter))
                }
                .overlay(LinearGradient(colors: [.black.opacity(0.15), .black.opacity(0.72)],
                                        startPoint: .top, endPoint: .bottom))
                .clipShape(RoundedRectangle(cornerRadius: Self.corner, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: Self.corner, style: .continuous)
                    .strokeBorder(.white.opacity(0.10), lineWidth: 1.5))
                .padding(34)

            VStack(spacing: 40) {
                Text("Cabin")
                    .font(.system(size: 28, weight: .heavy)).kerning(1)
                    .foregroundStyle(.white.opacity(0.75))
                coverArt
                    .frame(width: 640, height: 640)
                    .clipShape(RoundedRectangle(cornerRadius: 28, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 28, style: .continuous)
                        .strokeBorder(.white.opacity(0.12), lineWidth: 1))
                    .shadow(color: .black.opacity(0.6), radius: 60, y: 30)
                VStack(spacing: 13) {
                    Text("NOW PLAYING")
                        .font(.system(size: 19, weight: .bold)).kerning(4)
                        .foregroundStyle(.white.opacity(0.5))
                    Text(title)
                        .font(.system(size: 54, weight: .bold)).kerning(-0.6)
                        .foregroundStyle(.white)
                        .lineLimit(2).multilineTextAlignment(.center).minimumScaleFactor(0.55)
                    Text(artist)
                        .font(.system(size: 30)).foregroundStyle(.white.opacity(0.72)).lineLimit(1)
                }
                .frame(maxWidth: 860)
            }
            .padding(.horizontal, 80).padding(.vertical, 90)

            if let link {
                VStack {
                    Spacer()
                    HStack(spacing: 8) {
                        Image(systemName: "bag.fill").font(.system(size: 15))
                        Text(link).font(.system(size: 19, weight: .semibold))
                    }
                    .foregroundStyle(.white.opacity(0.6))
                    .padding(.bottom, 82)
                }
            }
        }
        .frame(width: Self.size.width, height: Self.size.height)
    }

    @ViewBuilder private var coverArt: some View {
        if let cover { Image(uiImage: cover).resizable().scaledToFill() } else { coverFallback }
    }
}

extension AppState {
    /// Render a "now playing" poster for the current song and open the share sheet with it and the
    /// album's Bandcamp link. Resolves the cover to real image data first.
    @MainActor func shareNowPlaying(_ track: Track, album: Album) {
        let glow = coverWash?.glow
        Task { @MainActor in
            var img: UIImage? = (track.artworkData ?? album.artworkData)
                .flatMap { ArtworkCache.image(for: track.albumID ?? album.id, data: $0) }
            if img == nil, let url = track.artworkURL ?? album.artworkURL {
                if let (data, _) = try? await URLSession.shared.data(from: url) { img = UIImage(data: data) }
            }
            let bcURL = (track.previewSourceURL ?? album.bandcampItemURL).flatMap { URL(string: $0) }
            let card = NowPlayingCard(title: track.title, artist: track.artist, cover: img,
                                      coverFallback: album.cover, glow: glow, link: bcURL?.host)
            let renderer = ImageRenderer(content: card)
            renderer.scale = 2
            guard let image = renderer.uiImage else {
                showNotice("Couldn't create the share image.")
                return
            }
            PlatformShare.present(bcURL.map { [image, $0] } ?? [image])
        }
    }
}
#endif
