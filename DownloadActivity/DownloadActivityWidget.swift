import ActivityKit
import SwiftUI
import WidgetKit

/// Cabin's only widget-extension content: the batch-download Live Activity. Monochrome — white
/// on the system's dark Live Activity material — and tapping anywhere opens Settings ▸ Downloads.
@main
struct CabinDownloadWidgets: WidgetBundle {
    var body: some Widget { DownloadActivityWidget() }
}

struct DownloadActivityWidget: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: DownloadActivityAttributes.self) { context in
            LockScreenDownloadView(title: context.attributes.title, state: context.state)
                .activityBackgroundTint(Color.black.opacity(0.55))
                .activitySystemActionForegroundColor(.white)
                .widgetURL(DownloadActivityLink.url)
        } dynamicIsland: { context in
            let s = context.state
            return DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    Image(systemName: s.phase.symbol)
                        .font(.title2)
                        .accessibilityHidden(true)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    Text("\(s.done)/\(s.total)")
                        .font(.headline.monospacedDigit())
                        .contentTransition(.numericText())
                        .accessibilityLabel(s.countText)
                }
                DynamicIslandExpandedRegion(.center) {
                    Text(s.phase.title(failed: s.failed))
                        .font(.headline)
                        .lineLimit(1)
                }
                DynamicIslandExpandedRegion(.bottom) {
                    VStack(alignment: .leading, spacing: 6) {
                        if let title = s.currentTitle, !s.phase.isFinal {
                            Text(title).font(.subheadline).lineLimit(1)
                                .foregroundStyle(.white.opacity(0.75))
                        }
                        ProgressView(value: s.fraction)
                            .tint(.white)
                            .accessibilityLabel("Download progress")
                            .accessibilityValue(s.countText)
                    }
                }
            } compactLeading: {
                Image(systemName: s.phase.symbol)
                    .accessibilityLabel(s.phase.title(failed: s.failed))
            } compactTrailing: {
                Text("\(s.done)/\(s.total)")
                    .font(.caption.monospacedDigit())
                    .contentTransition(.numericText())
                    .accessibilityLabel(s.countText)
            } minimal: {
                Gauge(value: s.fraction) { Image(systemName: "arrow.down") }
                    .gaugeStyle(.accessoryCircularCapacity)
                    .tint(.white)
                    .accessibilityLabel("Downloads, \(s.countText)")
            }
            .widgetURL(DownloadActivityLink.url)
            .keylineTint(.white)
        }
    }
}

private struct LockScreenDownloadView: View {
    let title: String
    let state: DownloadActivityAttributes.ContentState

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                Image(systemName: state.phase.symbol)
                    .font(.title3)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(state.phase.title(failed: state.failed))
                        .font(.headline)
                    Text("\(title) · \(state.countText)")
                        .font(.subheadline.monospacedDigit())
                        .foregroundStyle(.white.opacity(0.7))
                        .contentTransition(.numericText())
                }
                Spacer(minLength: 0)
            }
            if let current = state.currentTitle, !state.phase.isFinal {
                Text(state.currentArtist.map { "\(current) — \($0)" } ?? current)
                    .font(.subheadline)
                    .lineLimit(1)
                    .foregroundStyle(.white.opacity(0.85))
                    .accessibilityLabel("Now downloading \(current)")
            }
            ProgressView(value: state.fraction)
                .tint(.white)
                .accessibilityLabel("Download progress")
                .accessibilityValue(state.countText)
        }
        .foregroundStyle(.white)
        .padding(16)
        .accessibilityElement(children: .combine)
    }
}
