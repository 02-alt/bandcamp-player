import SwiftUI

/// Album cover (monochrome gradient placeholder; real artwork drops in later).
/// Artwork — embedded bytes or a remote URL — is decoded + downsampled OFF the main thread,
/// so scrolling a grid/wheel of fresh covers never hitches on a synchronous JPEG decode.
struct AlbumArt: View {
    let album: Album
    var corner: CGFloat = Radius.sm
    @Environment(\.palette) private var p
    @State private var image: PlatformImage?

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
            .task(id: artKey) {
                if let d = album.artworkData {
                    image = await ArtworkCache.embedded(id: album.id, data: d)
                } else if let remote = album.artworkURL {
                    image = await ArtworkCache.remote(remote)
                } else {
                    image = nil
                }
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
            .font(.system(size: 10, weight: .semibold)).kerning(0.6)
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
                .font(.system(size: 14))
                .foregroundStyle(p.text)
                .contentTransition(.symbolEffect(.replace))
                .frame(width: 36, height: 36)
                .glass(in: Circle(), interactive: true)
                .contentShape(Rectangle().inset(by: -4))   // 44 pt touch target, same look
        }
        // iOS: the interactive Liquid Glass IS the press feedback — stacking our shrink on top
        // made it press twice.
        #if os(iOS)
        .buttonStyle(.plain)
        #else
        .buttonStyle(.soft)
        #endif
        .symbolButtonAccessibility(system)
    }
}

