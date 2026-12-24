import SwiftUI

/// Scrolling time-synced lyrics. The line for the current playback position is bolded and kept
/// centred; tapping any line seeks to it. A tiny child (`LyricsLineWatcher`) follows the playhead
/// and hands over the line only when it changes, so the panel itself redraws once per line rather
/// than on every position tick (it also stays alive, unseen, beside the cover in Now Playing).
struct LyricsPanel: View {
    let lyrics: SyncedLyrics
    /// Seek to a timestamp (seconds) when a line is tapped.
    let onSeek: (Double) -> Void
    /// Line size — smaller where the panel stands in for the cover (First Listen).
    var fontSize: CGFloat = 28

    @Environment(\.palette) private var p
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// The current line (nil before the first), set by `LyricsLineWatcher`.
    @State private var active: Int?
    /// The watcher has reported at least once (the first report positions without animating).
    @State private var synced = false

    var body: some View {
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
            .onChange(of: synced) { _, ok in
                if ok, let a = active { proxy.scrollTo(a, anchor: .center) }
            }
        }
        .background {
            LyricsLineWatcher(lyrics: lyrics) { i in
                if !synced {
                    // The first report stands in for the old appear-time read: set it without the
                    // highlight / scroll animations, then position.
                    var t = Transaction(); t.disablesAnimations = true
                    withTransaction(t) { active = i }
                    synced = true
                } else if i != active {
                    active = i
                }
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

/// Follows the playhead (re-evaluating at the clock's tick rate, cheaply: one index lookup) and
/// reports the lyric line only when it changes.
private struct LyricsLineWatcher: View {
    @EnvironmentObject private var clock: PlaybackClock
    let lyrics: SyncedLyrics
    let onLine: (Int?) -> Void

    var body: some View {
        let i = lyrics.activeIndex(at: clock.time)
        Color.clear
            .frame(width: 0, height: 0)
            .accessibilityHidden(true)
            .onChange(of: i, initial: true) { _, new in onLine(new) }
    }
}
