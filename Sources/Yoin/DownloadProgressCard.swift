#if os(iOS)
import SwiftUI

/// Settings ▸ Downloads: the counts, then either the batch progress card (while a batch runs or
/// until its Done card is dismissed) or the Download All button. Also opened on its own from the
/// downloads Live Activity.
struct DownloadsPage: View {
    @EnvironmentObject private var state: AppState
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast
    private var p: Palette { Palette(scheme: scheme, highContrast: contrast == .increased) }

    var body: some View {
        let downloadable = state.albums.filter { $0.canDownload }.count
        let downloaded = state.albums.filter { $0.isDownloaded }.count
        Form {
            Section {
                LabeledContent("Saved offline", value: downloaded.formatted())
                    .contentTransition(.numericText())
                LabeledContent("Not downloaded", value: downloadable.formatted())
                    .contentTransition(.numericText())
            } footer: {
                Text("Downloads are saved to the Files app, in the highest quality available. Streaming is 128 kbps.")
            }
            Section {
                if let status = state.batchStatus {
                    DownloadProgressCard(status: status, store: state.downloadProgressStore)
                        .transition(.opacity)
                } else {
                    Button { state.downloadAll() } label: {
                        Label("Download All in FLAC", systemImage: "arrow.down.circle")
                            .labelStyle(.titleAndIcon)
                            .font(.body.weight(.semibold))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 6)
                    }
                    .buttonStyle(.glassProminent).tint(p.text).foregroundStyle(p.accentInk)
                    .controlSize(.large)
                    .disabled(downloadable == 0)
                    .transition(.opacity)
                }
            }
            .listRowInsets(EdgeInsets())
            .listRowBackground(Color.clear)
        }
        .animation(.smooth(duration: 0.35), value: state.batchStatus == nil)
        .settingsPage("Downloads", tint: p.accent)
        .batchDownloadPrompts()
        .environment(\.palette, p)
    }
}

/// The batch's progress: state line, overall bar, "12 of 165 albums", what's left to fetch, the
/// album downloading now, and Pause / Resume / Cancel (Done when it's finished). Cabin's plain
/// monochrome glass; numbers roll, changes fade.
struct DownloadProgressCard: View {
    let status: BackgroundDownloads.BatchStatus
    /// Byte progress of the running albums (ticks often — observed here, not on AppState).
    @ObservedObject var store: DownloadProgressStore
    @EnvironmentObject private var state: AppState
    @Environment(\.palette) private var p
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var confirmCancel = false
    /// Try Again (held for space): checking now / still short after the last check.
    @State private var checkingSpace = false
    @State private var stillShort = 0

    var body: some View {
        let progress = store.progress
        let currentFraction: Double = status.currentID.flatMap { id in
            progress[id].map { $0.total > 0 ? min(1, Double($0.received) / Double($0.total)) : 0 }
        } ?? 0
        let overall = status.total > 0
            ? min(1, (Double(status.done) + (status.phase.isFinal ? 0 : currentFraction)) / Double(status.total)) : 0
        let bytesLeft = state.batchBytesLeft(status, progress: progress)
        let count = "\(status.done) of \(status.total) album\(status.total == 1 ? "" : "s")"

        VStack(alignment: .leading, spacing: 14) {
            // State line
            Label {
                Text(status.phase.title(failed: status.failed))
                    .font(.headline)
                    .contentTransition(.opacity)
            } icon: {
                Image(systemName: status.phase.symbol)
                    .symbolRenderingMode(.monochrome)
                    .contentTransition(.symbolEffect(.replace))
            }
            .foregroundStyle(p.text)
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.updatesFrequently)

            if status.phase == .noSpace {
                spaceNote
                    .transition(.opacity)
            }

            // Overall progress
            VStack(alignment: .leading, spacing: 6) {
                ProgressView(value: overall)
                    .tint(p.text)
                    .accessibilityLabel("Download progress")
                    .accessibilityValue(count)
                HStack {
                    Text(count)
                        .contentTransition(.numericText())
                    Spacer()
                    if !status.phase.isFinal, bytesLeft > 0 {
                        Text("\(ByteCountFormatter.string(fromByteCount: bytesLeft, countStyle: .file)) left")
                            .contentTransition(.numericText())
                    }
                }
                .font(.subheadline.monospacedDigit())
                .foregroundStyle(p.muted)
                .accessibilityElement(children: .combine)
            }

            // Downloading now
            if let id = status.currentID, let title = status.currentTitle {
                HStack(spacing: 12) {
                    CachedRemoteImage(url: state.album(id: id)?.artworkURL, maxPixel: 120) {
                        RoundedRectangle(cornerRadius: 8, style: .continuous).fill(p.edgeSoft)
                            .overlay(Image(systemName: "music.note").foregroundStyle(p.muted))
                    }
                    .frame(width: 44, height: 44)
                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(title).font(.body.weight(.semibold)).foregroundStyle(p.text).lineLimit(1)
                        if let artist = status.currentArtist {
                            Text(artist).font(.subheadline).foregroundStyle(p.muted).lineLimit(1)
                        }
                    }
                    Spacer(minLength: 0)
                    if status.phase == .downloading, currentFraction > 0 {
                        Text(currentFraction, format: .percent.precision(.fractionLength(0)))
                            .font(.subheadline.monospacedDigit())
                            .foregroundStyle(p.muted)
                            .contentTransition(.numericText())
                    }
                }
                .accessibilityElement(children: .combine)
                .accessibilityLabel("Now downloading \(title)\(status.currentArtist.map { " by \($0)" } ?? "")")
                .transition(.opacity)
            }

            // Controls
            HStack(spacing: 12) {
                if status.phase.isFinal {
                    Button { state.dismissBatch() } label: {
                        Text("Done").frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.glassProminent).tint(p.text).foregroundStyle(p.accentInk)
                } else {
                    if status.phase == .noSpace {
                        // Held for space: Resume wouldn't change anything — check again instead.
                        Button { tryAgain() } label: {
                            inkLabel(checkingSpace ? "Checking…" : "Try Again", symbol: "arrow.clockwise")
                        }
                        .buttonStyle(.glassProminent).tint(p.text).foregroundStyle(p.accentInk)
                        .disabled(checkingSpace)
                    } else {
                        let paused = status.phase == .paused
                        Button { paused ? state.resumeBatch() : state.pauseBatch() } label: {
                            inkLabel(paused ? "Resume" : "Pause", symbol: paused ? "play.fill" : "pause.fill")
                        }
                        .buttonStyle(.glassProminent).tint(p.text).foregroundStyle(p.accentInk)
                    }
                    Button { confirmCancel = true } label: {
                        Text("Cancel").frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.glass).foregroundStyle(p.text)
                }
            }
            .font(.body.weight(.semibold))
            .controlSize(.large)
        }
        .padding(16)
        .modifier(GlassSurface(shape: RoundedRectangle(cornerRadius: 24, style: .continuous)))
        .animation(reduceMotion ? nil : .smooth(duration: 0.35), value: status)
        .sensoryFeedback(.warning, trigger: stillShort)
        .onChange(of: status.phase) { _, phase in if phase != .noSpace { stillShort = 0 } }
        .confirmationDialog("Cancel the remaining downloads?", isPresented: $confirmCancel, titleVisibility: .visible) {
            Button("Cancel Downloads", role: .destructive) { state.cancelBatch() }
            Button("Keep Downloading", role: .cancel) {}
        } message: {
            Text("Albums already saved stay on your iPhone.")
        }
    }

    /// Label for the prominent button: the icon gets the ink explicitly — `.glassProminent`
    /// otherwise draws the symbol in the tint, which vanished on the light capsule.
    private func inkLabel(_ title: String, symbol: String) -> some View {
        Label {
            Text(title)
        } icon: {
            Image(systemName: symbol).foregroundStyle(p.accentInk)
        }
        .foregroundStyle(p.accentInk)
        .frame(maxWidth: .infinity)
    }

    /// Under "Not enough space": how much more the next album needs, and where to free it.
    private var spaceNote: some View {
        let more = status.spaceShortBy.map { ByteCountFormatter.string(fromByteCount: max($0, 1), countStyle: .file) }
        let head = more.map { stillShort > 0 ? "Still needs about \($0) more." : "Needs about \($0) more." }
            ?? (stillShort > 0 ? "Still not enough space." : "Your iPhone is full.")
        return Text("\(head) Free up space in Settings › General › iPhone Storage, then try again.")
            .font(.subheadline)
            .foregroundStyle(p.muted)
            .fixedSize(horizontal: false, vertical: true)
            .contentTransition(.opacity)
    }

    private func tryAgain() {
        checkingSpace = true
        Task {
            let short = await state.retryBatchSpace()
            checkingSpace = false
            if short != nil { stillShort += 1 }
        }
    }
}
#endif
