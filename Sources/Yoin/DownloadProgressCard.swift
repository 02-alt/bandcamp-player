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
    @State private var confirmRemoveAll = false
    /// What every download takes on this iPhone (measured off the main thread).
    @State private var savedBytes: Int64?

    var body: some View {
        let downloadable = state.albums.filter { $0.canDownload }.count
        let saved = state.offlineAlbums
        let downloaded = saved.count
        Form {
            Section {
                if downloaded > 0 {
                    NavigationLink { SavedOfflineList() } label: {
                        LabeledContent("Saved offline", value: downloaded.formatted())
                            .contentTransition(.numericText())
                    }
                } else {
                    LabeledContent("Saved offline", value: downloaded.formatted())
                }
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

            if downloaded > 0 {
                Section {
                    Button("Remove All Downloads", role: .destructive) { confirmRemoveAll = true }
                } footer: {
                    Text(savedBytes.map { "Downloads take \(Self.size($0)) on this iPhone. Removing them keeps the albums in your library, ready to stream." }
                         ?? "Removing downloads keeps the albums in your library, ready to stream.")
                }
            }
        }
        .animation(.smooth(duration: 0.35), value: state.batchStatus == nil)
        .settingsPage("Downloads", tint: p.accent)
        .batchDownloadPrompts()
        .task(id: saved.map(\.id)) {
            let tracks = saved.map(\.localTracks)
            savedBytes = await Task.detached(priority: .utility) {
                tracks.reduce(Int64(0)) { $0 + AppState.downloadedBytes($1) }
            }.value
        }
        .confirmationDialog("Remove All Downloads?", isPresented: $confirmRemoveAll, titleVisibility: .visible) {
            Button("Remove All Downloads", role: .destructive) {
                // Unfinished batch downloads go too, so nothing lands again afterwards.
                if state.batchStatus.map({ !$0.phase.isFinal }) == true { state.cancelBatch() }
                state.removeDownloads(Set(state.offlineAlbums.map(\.id)))
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("\(downloaded) album\(downloaded == 1 ? "" : "s")\(savedBytes.map { " · frees \(Self.size($0))" } ?? ""). They stay in your library and stream when you're online.")
        }
        .environment(\.palette, p)
    }

    fileprivate static func size(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }
}

/// Settings ▸ Downloads ▸ Saved offline: every downloaded album with the space it takes, largest
/// first, like iPhone Storage. Swipe (or long-press) to remove a download; the album stays.
struct SavedOfflineList: View {
    @EnvironmentObject private var state: AppState
    @Environment(\.palette) private var p
    @State private var sizes: [UUID: Int64] = [:]
    @State private var asking: Album?

    var body: some View {
        let saved = state.offlineAlbums
        let ordered = saved.sorted { (sizes[$0.id] ?? 0, $1.title) > (sizes[$1.id] ?? 0, $0.title) }
        List {
            Section {
                ForEach(ordered) { album in
                    row(album)
                        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                            Button(role: .destructive) { asking = album } label: {
                                Label("Remove Download", systemImage: "arrow.down.circle.badge.xmark")
                            }
                        }
                        .contextMenu {
                            Button(role: .destructive) { asking = album } label: {
                                Label("Remove Download", systemImage: "arrow.down.circle.badge.xmark")
                            }
                        }
                }
            } footer: {
                let total = sizes.values.reduce(0, +)
                if total > 0 {
                    Text("\(saved.count) album\(saved.count == 1 ? "" : "s") · \(DownloadsPage.size(total))")
                }
            }
        }
        .settingsPage("Saved Offline", tint: p.accent)
        .animation(.smooth(duration: 0.3), value: saved.map(\.id))
        .task(id: saved.map(\.id)) {
            let items = saved.map { ($0.id, $0.localTracks) }
            sizes = await Task.detached(priority: .utility) {
                Dictionary(items.map { ($0.0, AppState.downloadedBytes($0.1)) }, uniquingKeysWith: { a, _ in a })
            }.value
        }
        .confirmationDialog(asking.map { "Remove “\($0.title)” download?" } ?? "",
                            isPresented: Binding(get: { asking != nil }, set: { if !$0 { asking = nil } }),
                            titleVisibility: .visible, presenting: asking) { album in
            Button("Remove Download", role: .destructive) { state.removeDownloads([album.id]) }
            Button("Cancel", role: .cancel) {}
        } message: { album in
            Text(RemoveDownloadPrompt.message(bytes: sizes[album.id]))
        }
    }

    private func row(_ album: Album) -> some View {
        HStack(spacing: 12) {
            AlbumArt(album: album, corner: 6)
                .frame(width: 44, height: 44)
            VStack(alignment: .leading, spacing: 2) {
                Text(album.title).font(.body).foregroundStyle(p.text).lineLimit(1)
                Text(album.artist).font(.subheadline).foregroundStyle(p.muted).lineLimit(1)
            }
            Spacer(minLength: 8)
            if let b = sizes[album.id] {
                Text(DownloadsPage.size(b))
                    .font(.subheadline.monospacedDigit())
                    .foregroundStyle(p.muted)
            }
        }
        .accessibilityElement(children: .combine)
    }
}

/// "Remove Download?" for album menus and the album page (`AppState.askRemoveDownload`),
/// presented from the root.
struct RemoveDownloadPrompt: ViewModifier {
    @EnvironmentObject private var state: AppState

    static func message(bytes: Int64?) -> String {
        let frees = bytes.flatMap { $0 > 0 ? "Frees \(DownloadsPage.size($0)). " : nil } ?? ""
        return frees + "The album stays in your library and streams when you're online."
    }

    func body(content: Content) -> some View {
        let ask = state.removeDownloadAsk
        content.confirmationDialog(ask.map { "Remove “\($0.title)” download?" } ?? "",
                                   isPresented: Binding(get: { state.removeDownloadAsk != nil },
                                                        set: { if !$0, state.removeDownloadAsk != nil { state.removeDownloadAsk = nil } }),
                                   titleVisibility: .visible, presenting: ask) { ask in
            Button("Remove Download", role: .destructive) { state.removeDownloads(ask.albumIDs) }
            Button("Cancel", role: .cancel) {}
        } message: { ask in
            Text(Self.message(bytes: ask.bytes))
        }
    }
}

extension View {
    func removeDownloadPrompt() -> some View { modifier(RemoveDownloadPrompt()) }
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
