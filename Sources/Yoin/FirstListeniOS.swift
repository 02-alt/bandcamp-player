#if os(iOS)
import SwiftUI

/// A focused "listen start to finish" screen for a whole album — the mobile take on the macOS
/// First Listen. Big cover, the album laid out as a tappable track ruler showing where you are,
/// clean transport. Opens on `state.firstListenAlbum`; plays the album from the top on appear.
struct FirstListenView: View {
    let album: Album
    @EnvironmentObject var state: AppState
    @EnvironmentObject var player: PlayerEngine
    @Environment(\.palette) private var p
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var appeared = false

    private var tracks: [Track] { player.queue }
    private var currentTitle: String { player.current?.title ?? album.title }

    var body: some View {
        VStack(spacing: 0) {
            header
            Spacer(minLength: 0)
            cover
            Spacer(minLength: Space.s4)
            info
            ruler
            Spacer(minLength: Space.s4)
            transport
            Spacer(minLength: 0)
        }
        .padding(.horizontal, Space.s5)
        .padding(.top, Space.s4)
        .padding(.bottom, Space.s6)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background { backdrop }
        .task {
            // Start the album from the top for a real first listen (unless it's already the one playing).
            if state.nowPlayingAlbumID != album.id || player.queue.isEmpty {
                state.nowPlayingAlbumID = album.id
                state.play(album, on: player)
            }
            withAnimation(reduceMotion ? nil : .spring(response: 0.6, dampingFraction: 0.78).delay(0.1)) { appeared = true }
        }
    }

    // MARK: Pieces

    private var backdrop: some View {
        ZStack {
            p.page
            AlbumArt(album: album, corner: 0)
                .scaledToFill().frame(maxWidth: .infinity, maxHeight: .infinity)
                .blur(radius: 90).opacity(0.45).overlay(p.page.opacity(0.72))
        }
        .clipped().ignoresSafeArea()
    }

    private var header: some View {
        HStack {
            Text("FIRST LISTEN").font(.system(size: 12, weight: .bold)).kerning(1.5).foregroundStyle(p.accent)
            Spacer()
            Button { dismiss() } label: {
                Image(systemName: "chevron.down").font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(p.text).frame(width: 36, height: 36)
                    .background(Circle().fill(p.glassFill))
            }.buttonStyle(.plain)
        }
    }

    private var cover: some View {
        let side = min(UIScreen.main.bounds.width * 0.72, 340)
        return AlbumArt(album: album, corner: 22)
            .frame(width: side, height: side)
            .shadow(color: .black.opacity(0.55), radius: 34, y: 20)
            .scaleEffect(appeared ? 1 : 0.9)
            .opacity(appeared ? 1 : 0)
    }

    private var info: some View {
        VStack(spacing: Space.s2) {
            Text(album.title).font(.system(size: 24, weight: .bold)).kerning(-0.4)
                .multilineTextAlignment(.center).lineLimit(2).foregroundStyle(p.text)
            Text(album.artist).font(.system(size: 15, weight: .medium)).foregroundStyle(p.muted)
            if !tracks.isEmpty {
                Text("Track \(player.index + 1) of \(tracks.count) · \(currentTitle)")
                    .font(.system(size: 13)).foregroundStyle(p.muted2).lineLimit(1)
                    .padding(.top, 2)
            }
        }
        .padding(.bottom, Space.s4)
    }

    /// The album as a row of segments — filled for played tracks, the current one filling live.
    /// Tap a segment to jump to that track.
    private var ruler: some View {
        HStack(spacing: 3) {
            ForEach(tracks.indices, id: \.self) { i in
                let fill: Double = i < player.index ? 1 : (i == player.index ? player.progress : 0)
                Capsule().fill(p.text.opacity(0.15))
                    .overlay(alignment: .leading) {
                        GeometryReader { g in
                            Capsule().fill(i == player.index ? p.accent : p.text.opacity(0.6))
                                .frame(width: g.size.width * fill)
                        }
                    }
                    .frame(height: 5)
                    .contentShape(Rectangle())
                    .onTapGesture { player.jump(to: i) }
            }
        }
        .animation(.linear(duration: 0.25), value: player.progress)
        .padding(.horizontal, Space.s2)
    }

    private var transport: some View {
        HStack(spacing: Space.s7) {
            Button { player.prev() } label: {
                Image(systemName: "backward.fill").font(.system(size: 22)).foregroundStyle(p.text)
            }
            Button { player.toggle() } label: {
                Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                    .font(.system(size: 26, weight: .bold)).foregroundStyle(p.accentInk)
                    .frame(width: 74, height: 74).background(Circle().fill(p.text))
            }.buttonStyle(.soft)
            Button { player.next() } label: {
                Image(systemName: "forward.fill").font(.system(size: 22)).foregroundStyle(p.text)
            }
        }
    }
}
#endif
