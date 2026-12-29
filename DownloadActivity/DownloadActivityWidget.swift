import ActivityKit
import SwiftUI
import UIKit
import WidgetKit

/// Cabin's only widget-extension content: the batch-download Live Activity, laid out like the
/// system's Now Playing activity — the album's cover on the left, title and artist, "1 of 3 albums
/// · 240 MB left", a progress bar. Monochrome (white on the dark Live Activity material); tapping
/// anywhere opens Settings ▸ Downloads.
@main
struct CabinDownloadWidgets: WidgetBundle {
    var body: some Widget { DownloadActivityWidget() }
}

struct DownloadActivityWidget: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: DownloadActivityAttributes.self) { context in
            LockScreenDownloadView(state: context.state)
                .activityBackgroundTint(Color.black.opacity(0.55))
                .activitySystemActionForegroundColor(.white)
                .widgetURL(DownloadActivityLink.url)
        } dynamicIsland: { context in
            let s = context.state
            return DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    CoverView(data: s.cover, symbol: s.phase.symbol, side: 52, radius: 10)
                        .padding(.leading, 4)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    StateBadge(state: s)
                        .padding(.trailing, 4)
                }
                DynamicIslandExpandedRegion(.center) {
                    TitleBlock(state: s)
                }
                DynamicIslandExpandedRegion(.bottom) {
                    VStack(alignment: .leading, spacing: 6) {
                        DownloadBar(state: s)
                        Text(s.detailText)
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.white.opacity(0.7))
                            .contentTransition(.numericText())
                    }
                    .padding(.horizontal, 4)
                }
            } compactLeading: {
                CoverView(data: s.cover, symbol: s.phase.symbol, side: 22, radius: 5)
                    .accessibilityLabel(s.currentTitle ?? s.phase.title(failed: s.failed))
            } compactTrailing: {
                ProgressRing(state: s)
                    .frame(width: 20, height: 20)
            } minimal: {
                ProgressRing(state: s)
                    .frame(width: 20, height: 20)
            }
            .widgetURL(DownloadActivityLink.url)
            .keylineTint(.white)
        }
    }
}

private struct LockScreenDownloadView: View {
    let state: DownloadActivityAttributes.ContentState

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 14) {
                CoverView(data: state.cover, symbol: state.phase.symbol, side: 60, radius: 12)
                TitleBlock(state: state)
                Spacer(minLength: 0)
                StateBadge(state: state)
            }
            VStack(alignment: .leading, spacing: 6) {
                DownloadBar(state: state)
                Text(state.detailText)
                    .font(.footnote.monospacedDigit())
                    .foregroundStyle(.white.opacity(0.7))
                    .contentTransition(.numericText())
            }
        }
        .foregroundStyle(.white)
        .padding(16)
    }
}

/// The album's cover (rounded, a soft shadow), or the state symbol on a quiet tile when there's
/// no cover (finished, or not loaded yet).
private struct CoverView: View {
    let data: Data?
    let symbol: String
    let side: CGFloat
    let radius: CGFloat

    var body: some View {
        Group {
            if let data, let image = UIImage(data: data) {
                Image(uiImage: image).resizable().scaledToFill()
            } else {
                ZStack {
                    Color.white.opacity(0.12)
                    Image(systemName: symbol)
                        .font(.system(size: side * 0.42, weight: .medium))
                        .foregroundStyle(.white.opacity(0.85))
                }
            }
        }
        .frame(width: side, height: side)
        .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
        .shadow(color: .black.opacity(0.35), radius: side > 30 ? 6 : 2, y: side > 30 ? 3 : 1)
        .accessibilityHidden(true)
    }
}

/// Title + artist of the album downloading now; when finished or idle, the state line.
private struct TitleBlock: View {
    let state: DownloadActivityAttributes.ContentState

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            if let title = state.currentTitle, !state.phase.isFinal {
                Text(title)
                    .font(.headline)
                    .lineLimit(1)
                if let artist = state.currentArtist {
                    Text(artist)
                        .font(.subheadline)
                        .foregroundStyle(.white.opacity(0.7))
                        .lineLimit(1)
                }
                if state.phase != .downloading {
                    Text(state.phase.title(failed: state.failed))
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.white.opacity(0.85))
                }
            } else {
                Text(state.phase.title(failed: state.failed))
                    .font(.headline)
                Text("Cabin Downloads")
                    .font(.subheadline)
                    .foregroundStyle(.white.opacity(0.7))
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(accessibilityText)
    }

    private var accessibilityText: String {
        let phase = state.phase.title(failed: state.failed)
        guard let title = state.currentTitle, !state.phase.isFinal else { return phase }
        return "\(phase): \(title)\(state.currentArtist.map { " by \($0)" } ?? "")"
    }
}

/// The trailing state mark: percent while downloading, the state's symbol otherwise.
private struct StateBadge: View {
    let state: DownloadActivityAttributes.ContentState

    var body: some View {
        Group {
            if state.phase == .downloading {
                Text(state.fraction, format: .percent.precision(.fractionLength(0)))
                    .font(.subheadline.monospacedDigit().weight(.semibold))
                    .contentTransition(.numericText())
            } else {
                Image(systemName: state.phase.symbol)
                    .font(.title3)
            }
        }
        .foregroundStyle(.white.opacity(0.9))
        .accessibilityHidden(true)
    }
}

/// The overall bar. While bytes move at a measured rate it runs on a timer between updates (the
/// app is suspended while the phone is locked); otherwise it shows the last known progress.
private struct DownloadBar: View {
    let state: DownloadActivityAttributes.ContentState

    var body: some View {
        Group {
            if let range = state.estimate {
                ProgressView(timerInterval: range, countsDown: false) { EmptyView() } currentValueLabel: { EmptyView() }
            } else {
                ProgressView(value: state.fraction)
            }
        }
        .progressViewStyle(.linear)
        .tint(.white)
        .accessibilityLabel("Download progress")
        .accessibilityValue(state.detailText)
    }
}

private struct ProgressRing: View {
    let state: DownloadActivityAttributes.ContentState

    var body: some View {
        Group {
            if let range = state.estimate {
                ProgressView(timerInterval: range, countsDown: false) { EmptyView() } currentValueLabel: { EmptyView() }
                    .progressViewStyle(.circular)
            } else {
                Gauge(value: state.fraction) { EmptyView() }
                    .gaugeStyle(.accessoryCircularCapacity)
            }
        }
        .tint(.white)
        .accessibilityLabel("Downloads, \(state.countText)")
    }
}
