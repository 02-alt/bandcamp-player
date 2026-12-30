#if os(iOS)
import SwiftUI
import ActivityKit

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
    /// Leftover downloads of albums no longer in the library (same rule as Yukon), and their size.
    @State private var orphans: [URL] = []
    @State private var orphanBytes: Int64 = 0
    @State private var confirmOrphans = false
    /// Bumped after deleting, to measure again.
    @State private var remeasure = 0
    private struct MeasureKey: Equatable { var ids: [UUID]; var pass: Int }
    private var totalBytes: Int64? { savedBytes.map { $0 + orphanBytes } }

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

            if !orphans.isEmpty {
                Section {
                    Button(role: .destructive) { confirmOrphans = true } label: {
                        LabeledContent("Removed albums still on iPhone") {
                            if orphanBytes > 0 { Text(Self.size(orphanBytes)).monospacedDigit() }
                        }
                    }
                } footer: {
                    Text("Downloads of albums you removed from your library. Cabin can't play them anymore.")
                }
            }
            if downloaded > 0 || !orphans.isEmpty {
                Section {
                    Button("Remove All Downloads", role: .destructive) { confirmRemoveAll = true }
                } footer: {
                    Text(totalBytes.map { "Downloads take \(Self.size($0)) on this iPhone. Removing them keeps the albums in your library, ready to stream." }
                         ?? "Removing downloads keeps the albums in your library, ready to stream.")
                }
            }
        }
        .animation(.smooth(duration: 0.35), value: state.batchStatus == nil)
        .settingsPage("Downloads", tint: p.accent)
        .batchDownloadPrompts()
        .task(id: MeasureKey(ids: saved.map(\.id), pass: remeasure)) {
            let footprints = Array(state.downloadFootprints(saved).values)
            let leftovers = state.orphanedDownloadFolders()
            let (measured, extra) = await Task.detached(priority: .utility) {
                (footprints.reduce(Int64(0)) { $0 + AppState.bytesOnDisk($1) }, AppState.bytesOnDisk(leftovers))
            }.value
            savedBytes = measured
            orphans = leftovers
            orphanBytes = extra
        }
        .confirmationDialog("Remove All Downloads?", isPresented: $confirmRemoveAll, titleVisibility: .visible) {
            Button("Remove All Downloads", role: .destructive) {
                // Unfinished downloads and removed albums' leftovers go too.
                state.removeAllDownloads(); remeasure += 1
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            let freed = totalBytes.map { $0 > 0 ? "Frees \(Self.size($0)). " : "" } ?? ""
            Text(downloaded == 0 ? "\(freed)Deletes the downloads of albums you removed."
                 : "\(freed)The \(downloaded) album\(downloaded == 1 ? "" : "s") stay in your library and stream when you're online.")
        }
        .confirmationDialog("Delete Removed Albums' Downloads?", isPresented: $confirmOrphans, titleVisibility: .visible) {
            Button("Delete \(orphanBytes > 0 ? Self.size(orphanBytes) : "Downloads")", role: .destructive) {
                state.removeOrphanedDownloads(); remeasure += 1
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            let n = orphans.count
            Text("\(n) album\(n == 1 ? "" : "s") you removed from your library \(n == 1 ? "is" : "are") still on this iPhone. Your library doesn't change.")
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
                            // No `.destructive` role: that animates the row away before the
                            // confirmation has been answered.
                            Button { asking = album } label: {
                                Label("Remove Download", systemImage: "arrow.down.circle.badge.xmark")
                            }
                            .tint(.red)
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
            let footprints = state.downloadFootprints(saved)
            sizes = await Task.detached(priority: .utility) {
                footprints.mapValues { AppState.bytesOnDisk($0) }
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
        content
            // "Remove from Library?" (album menus, the album page): the download goes with it.
            .alert("Remove from Library?", isPresented: Binding(
                get: { state.removeFromLibraryAlbumID != nil },
                set: { if !$0 { state.removeFromLibraryAlbumID = nil } }
            ), presenting: state.removeFromLibraryAlbumID.flatMap { state.album(id: $0) }) { album in
                Button("Remove from Library", role: .destructive) {
                    state.deleteAlbums([album.id])
                    if state.openedAlbumID == album.id { state.openedAlbumID = nil }
                }
                Button("Cancel", role: .cancel) {}
            } message: { album in
                if album.isDownloaded {
                    let bytes = state.downloadedBytes(album)
                    Text(bytes > 0
                         ? "“\(album.title)” leaves your library. Also removes its download (\(DownloadsPage.size(bytes)))."
                         : "“\(album.title)” leaves your library. Also removes its download.")
                } else {
                    Text("“\(album.title)” leaves your library.")
                }
            }
            .confirmationDialog(ask.map { "Remove “\($0.title)” download?" } ?? "",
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
    /// Low on space: clear the Trip Mix first (asks), and how much that frees.
    @State private var confirmClearTrip = false
    @State private var tripBytes: Int64 = 0
    /// Live Activities allowed for Cabin (else the Lock Screen shows nothing: say so).
    @State private var liveActivitiesOn = DownloadActivityController.enabled
    @Environment(\.openURL) private var openURL

    var body: some View {
        let progress = store.progress
        let currentFraction: Double = status.currentID.flatMap { id in
            progress[id].map { $0.total > 0 ? min(1, Double($0.received) / Double($0.total)) : 0 }
        } ?? 0
        let overall = status.total > 0
            ? min(1, (Double(status.done) + (status.phase.isFinal ? 0 : currentFraction)) / Double(status.total)) : 0
        let bytesLeft = state.batchBytesLeft(status, progress: progress)
        let count = status.hoursText ?? "\(status.done) of \(status.total) album\(status.total == 1 ? "" : "s")"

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
                // Low on space while a Trip Mix sits on the phone: offer to clear it first
                // (never automatic; the user's own downloads aren't part of it).
                if state.hasTripMix, !status.isTrip {
                    Button { confirmClearTrip = true } label: {
                        Label(tripBytes > 0 ? "Clear Trip Mix First · \(ByteCountFormatter.string(fromByteCount: tripBytes, countStyle: .file))"
                                            : "Clear Trip Mix First", systemImage: "airplane")
                            .lineLimit(1).minimumScaleFactor(0.7).frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.glass).foregroundStyle(p.text)
                    .task { tripBytes = state.tripMixBytes() }
                    .confirmationDialog("Clear the Trip Mix?", isPresented: $confirmClearTrip, titleVisibility: .visible) {
                        Button("Clear Trip Mix", role: .destructive) { state.clearTripMix(); tryAgain() }
                        Button("Cancel", role: .cancel) {}
                    } message: {
                        Text("Frees what Cabin saved for the trip so these downloads fit. Albums you downloaded yourself stay.")
                    }
                }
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
                        Text("Done").oneLineButtonText().frame(maxWidth: .infinity)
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
                        Text("Cancel").oneLineButtonText().frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.glass).foregroundStyle(p.text)
                }
            }
            .font(.body.weight(.semibold))
            .controlSize(.large)

            if !liveActivitiesOn, !status.phase.isFinal {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text("Live Activities are off for \(Self.appName), so downloads don't show on the Lock Screen. Turn them on in Settings ▸ \(Self.appName) ▸ Live Activities.")
                        .font(.footnote)
                        .foregroundStyle(p.muted)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                    Button("Settings") {
                        if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
                    }
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(p.text)
                    .buttonStyle(.plain)
                }
                .transition(.opacity)
            }
        }
        .task {
            // Turned on in Settings: show the activity right away.
            for await on in ActivityAuthorizationInfo().activityEnablementUpdates {
                liveActivitiesOn = on
                if on { BackgroundDownloads.shared.republish() }
            }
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

    /// The name on the Home Screen ("Cabin", or "Cabin Montana" in the side-by-side test build).
    static let appName: String = (Bundle.main.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String)
        ?? (Bundle.main.object(forInfoDictionaryKey: "CFBundleName") as? String) ?? "Cabin"

    /// Label for the prominent button: the icon gets the ink explicitly — `.glassProminent`
    /// otherwise draws the symbol in the tint, which vanished on the light capsule.
    private func inkLabel(_ title: String, symbol: String) -> some View {
        Label {
            Text(title).oneLineButtonText()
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


#if os(iOS)
private extension Text {
    /// The card's two buttons stay one line and the same height at every text size: the label
    /// shrinks a little before it would wrap ("Try / Again" grew taller than Cancel).
    func oneLineButtonText() -> some View {
        lineLimit(1).minimumScaleFactor(0.7).allowsTightening(true)
    }
}
#endif
