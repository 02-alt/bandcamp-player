import SwiftUI

/// Scrolling time-synced lyrics. The line for the current playback position is bolded and kept
/// centred; tapping any line seeks to it. Driven by `PlayerEngine.currentTime`, so it re-highlights
/// at the player's tick rate.
struct LyricsPanel: View {
    /// Shows the playhead — re-renders on position ticks (nothing else in the tree does).
    @EnvironmentObject private var clock: PlaybackClock
    let lyrics: SyncedLyrics
    /// Seek to a timestamp (seconds) when a line is tapped.
    let onSeek: (Double) -> Void
    /// Line size — smaller where the panel stands in for the cover (First Listen).
    var fontSize: CGFloat = 28

    @EnvironmentObject var player: PlayerEngine
    @Environment(\.palette) private var p
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let active = lyrics.activeIndex(at: player.currentTime)
        ScrollViewReader { proxy in
            ScrollView(.vertical, showsIndicators: false) {
                VStack(alignment: .leading, spacing: 24) {
                    ForEach(Array(lyrics.lines.enumerated()), id: \.offset) { i, line in
                        Text(line.text.isEmpty ? "• • •" : line.text)
                            .font(.system(size: fontSize, weight: .bold))
                            .kerning(-0.4)
                            .foregroundStyle(p.text)
                            // Tidal look: one cream colour throughout, the current line full-bright,
                            // everything else softly dimmed.
                            .opacity(i == active ? 1 : 0.42)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .contentShape(Rectangle())
                            .onTapGesture { onSeek(line.time) }
                            .accessibilityAddTraits(.isButton)
                            .accessibilityHint("Plays from this line")
                            .id(i)
                    }
                }
                // Pad top/bottom by half the viewport so the first and last lines can still
                // settle at the vertical centre when highlighted.
                .padding(.vertical, 120)
                .padding(.horizontal, 4)
                .animation(reduceMotion ? nil : .easeInOut(duration: 0.25), value: active)
            }
            .onChange(of: active) { _, new in
                guard let new else { return }
                withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.4)) {
                    proxy.scrollTo(new, anchor: .center)
                }
            }
            .onAppear {
                if let a = active { proxy.scrollTo(a, anchor: .center) }
            }
        }
        // Fade the lyrics out toward the top and bottom edges so scrolling reads softly.
        .mask(
            LinearGradient(stops: [
                .init(color: .clear, location: 0),
                .init(color: .black, location: 0.14),
                .init(color: .black, location: 0.86),
                .init(color: .clear, location: 1),
            ], startPoint: .top, endPoint: .bottom)
        )
        .accessibilityLabel("Lyrics")
    }
}
