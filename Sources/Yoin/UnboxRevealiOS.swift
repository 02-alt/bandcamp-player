#if os(iOS)
import SwiftUI

/// Full-screen "new album" celebration, fired after a sync brings in a just-bought record.
/// A staged entrance (header fades in, cover springs up as its glow blooms, buttons settle last),
/// then First Listen / thank-the-artist. Pages through multiple new arrivals. Reduce-Motion aware.
struct UnboxRevealView: View {
    let albums: [Album]
    @EnvironmentObject var state: AppState
    @EnvironmentObject var player: PlayerEngine
    @Environment(\.palette) private var p
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.openURL) private var openURL

    @State private var page = 0
    @State private var revealed = false

    private var shown: [Album] { albums.isEmpty ? Array(state.albums.prefix(3)) : albums }
    private var current: Album { shown.indices.contains(page) ? shown[page] : (shown.first ?? .placeholder) }

    var body: some View {
        VStack(spacing: 0) {
            header
                .padding(.horizontal, Space.s5)
                .padding(.top, Space.s4)
            TabView(selection: $page) {
                ForEach(Array(shown.enumerated()), id: \.element.id) { i, album in
                    card(album).tag(i)
                }
            }
            .tabViewStyle(.page(indexDisplayMode: shown.count > 1 ? .automatic : .never))
            .frame(maxHeight: .infinity)
            actions
                .padding(.horizontal, Space.s5)
                .padding(.bottom, Space.s6)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        // Ambient cover goes in the background so it can't inflate the foreground's width.
        .background { backdrop }
        .onAppear {
            if reduceMotion { revealed = true }
            else { withAnimation(.spring(response: 0.6, dampingFraction: 0.72).delay(0.15)) { revealed = true } }
        }
    }

    // MARK: Pieces

    private var backdrop: some View {
        ZStack {
            p.page
            AlbumArt(album: current, corner: 0)
                .scaledToFill()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .blur(radius: 90).opacity(0.5)
                .overlay(p.page.opacity(0.7))
                .animation(.easeInOut(duration: 0.5), value: current.id)
        }
        .clipped()
        .ignoresSafeArea()
    }

    private var header: some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(shown.count > 1 ? "NEW IN YOUR COLLECTION" : "JUST ADDED")
                    .font(.system(size: 12, weight: .bold)).kerning(1.5).foregroundStyle(p.accent)
                Text(shown.count > 1 ? "\(shown.count) new albums" : "A new record")
                    .font(.system(size: 22, weight: .bold)).kerning(-0.4).foregroundStyle(p.text)
            }
            Spacer()
            Button { dismiss() } label: {
                Image(systemName: "xmark").font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(p.text).frame(width: 36, height: 36)
                    .background(Circle().fill(p.glassFill))
            }.buttonStyle(.plain)
        }
        .opacity(revealed ? 1 : 0)
    }

    private func card(_ album: Album) -> some View {
        let side = min(UIScreen.main.bounds.width * 0.72, 340)
        return VStack(spacing: Space.s5) {
            AlbumArt(album: album, corner: 22)
                .frame(width: side, height: side)
                .shadow(color: .black.opacity(0.55), radius: revealed ? 40 : 0, y: 22)
                // Bloom: an accent glow blooms behind the cover as it springs in.
                .background(
                    RoundedRectangle(cornerRadius: 30).fill(p.accent)
                        .blur(radius: 60).opacity(revealed ? 0.35 : 0).scaleEffect(1.05)
                )
                .scaleEffect(revealed ? 1 : 0.8)
                .offset(y: revealed ? 0 : 40)
            VStack(spacing: Space.s2) {
                Text(album.title).font(.system(size: 24, weight: .bold)).kerning(-0.4)
                    .multilineTextAlignment(.center).lineLimit(3).foregroundStyle(p.text)
                Text(album.year.isEmpty ? album.artist : "\(album.artist) · \(album.year)")
                    .font(.system(size: 15, weight: .medium)).foregroundStyle(p.muted)
            }
            .opacity(revealed ? 1 : 0)
        }
        .frame(maxWidth: .infinity)
    }

    private var actions: some View {
        VStack(spacing: Space.s3) {
            Button {
                let album = current
                dismiss()
                state.firstListenAlbum = album
            } label: {
                HStack(spacing: Space.s2) {
                    Image(systemName: "record.circle").font(.system(size: 16, weight: .bold))
                    Text("First Listen").font(.system(size: 17, weight: .bold))
                }
                .foregroundStyle(p.accentInk)
                .frame(maxWidth: .infinity).padding(.vertical, 15)
                .background(Capsule().fill(p.accent))
            }
            .buttonStyle(.soft(press: Press.large))
            .opacity(current.isPlayable ? 1 : 0.4).disabled(!current.isPlayable)

            HStack(spacing: Space.s3) {
                Button { state.openedAlbumID = current.id; dismiss() } label: {
                    label("View album", "square.stack")
                }.buttonStyle(.soft)
                if let url = current.bandcampItemURL.flatMap(URL.init) {
                    Button { openURL(url) } label: { label("Thank the artist", "heart") }
                        .buttonStyle(.soft)
                }
            }
        }
        .opacity(revealed ? 1 : 0)
    }

    private func label(_ text: String, _ icon: String) -> some View {
        HStack(spacing: Space.s2) {
            Image(systemName: icon).font(.system(size: 14, weight: .semibold))
            Text(text).font(.system(size: 15, weight: .semibold))
        }
        .foregroundStyle(p.text)
        .frame(maxWidth: .infinity).padding(.vertical, 12)
        .background(Capsule().fill(p.glassFill))
        .overlay(Capsule().strokeBorder(p.edgeSoft, lineWidth: 1))
    }
}
#endif
