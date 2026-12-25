#if os(iOS)
import SwiftUI

/// The Transfers sheet: every album coming from the Mac, with its progress, Pause / Resume,
/// Retry, and Cancel (swipe). Finished albums stay listed until cleared.
struct MacTransfersSheet: View {
    @ObservedObject var downloads = MacDownloads.shared
    @Environment(\.palette) private var p
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                let active = downloads.jobs.filter { $0.phase != .done }
                let done = downloads.jobs.filter { $0.phase == .done }
                if !active.isEmpty {
                    Section {
                        ForEach(active) { row($0) }
                    } header: {
                        let o = downloads.overall
                        Text(o.remaining > 0 ? "\(MacLibraryView.size(o.remaining)) to go" : "From your Mac")
                    }
                }
                if !done.isEmpty {
                    Section("In Your Library") {
                        ForEach(done) { row($0) }
                    }
                }
            }
            .overlay {
                if downloads.jobs.isEmpty {
                    ContentUnavailableView("Nothing downloading", systemImage: "arrow.down.circle",
                                           description: Text("Albums you get from your Mac show up here."))
                }
            }
            .scrollContentBackground(.hidden)
            .navigationTitle("Transfers")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    if downloads.jobs.contains(where: { $0.phase == .done }) {
                        Button("Clear") { withAnimation { downloads.clearFinished() } }
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(role: .confirm) { dismiss() }
                }
            }
        }
        .tint(p.text)
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }

    private func row(_ job: MacDownloads.Job) -> some View {
        HStack(spacing: Space.s3) {
            AlbumArt(album: job.album.preview(cover: nil), corner: Radius.thumb)
                .frame(width: 48, height: 48)
            VStack(alignment: .leading, spacing: 4) {
                Text(job.album.title).font(.uiBody.weight(.semibold)).foregroundStyle(p.text).lineLimit(1)
                if job.phase == .downloading || job.phase == .paused {
                    ProgressView(value: job.fraction)
                        .tint(p.text)
                        .accessibilityHidden(true)
                }
                Text(detail(job)).font(.uiSubheadline).foregroundStyle(p.muted).lineLimit(1)
                    .monospacedDigit()
            }
            Spacer(minLength: 0)
            action(job)
        }
        .padding(.vertical, 2)
        .listRowBackground(Color.clear)
        .swipeActions(edge: .trailing) {
            if job.phase != .done {
                Button(role: .destructive) { withAnimation { downloads.cancel(job.id) } } label: {
                    Label("Cancel", systemImage: "xmark")
                }
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityValue(detail(job))
    }

    private func detail(_ job: MacDownloads.Job) -> String {
        let of = "\(MacLibraryView.size(job.received)) of \(MacLibraryView.size(job.total))"
        switch job.phase {
        case .waiting: return "Waiting · \(MacLibraryView.size(job.total))"
        case .downloading: return of
        case .paused: return "Paused · \(of)"
        case .failed(let why): return why
        case .done: return job.album.artist
        }
    }

    @ViewBuilder private func action(_ job: MacDownloads.Job) -> some View {
        switch job.phase {
        case .downloading, .waiting:
            Button { downloads.pause(job.id) } label: { Image(systemName: "pause.fill") }
                .buttonStyle(.glass).buttonBorderShape(.circle)
                .accessibilityLabel("Pause")
        case .paused:
            Button { downloads.resume(job.id) } label: { Image(systemName: "arrow.down") }
                .buttonStyle(.glass).buttonBorderShape(.circle)
                .accessibilityLabel("Resume")
        case .failed:
            Button("Retry") { downloads.resume(job.id) }
                .buttonStyle(.glass)
        case .done:
            Image(systemName: "checkmark").font(.uiSubheadline.weight(.semibold)).foregroundStyle(p.muted2)
        }
    }
}

/// A cover's download progress where its state badge sits: a ring filling as it comes in.
struct MacDownloadRing: View {
    let job: MacDownloads.Job
    @Environment(\.palette) private var p

    var body: some View {
        ZStack {
            Circle().fill(p.page.opacity(0.82))
            Circle().stroke(p.text.opacity(0.18), lineWidth: 2.5).padding(3)
            Circle().trim(from: 0, to: job.phase == .waiting ? 0 : max(0.02, job.fraction))
                .stroke(p.text, style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
                .rotationEffect(.degrees(-90))
                .padding(3)
                .animation(.linear(duration: 0.15), value: job.fraction)
            if let symbol {
                Image(systemName: symbol).font(.system(size: 10, weight: .bold)).foregroundStyle(p.text)
            }
        }
        .frame(width: 28, height: 28)
        .overlay { Circle().stroke(p.edge, lineWidth: 1) }
        .shadow(color: .black.opacity(0.25), radius: 4, y: 2)
        .accessibilityLabel(job.phase == .paused ? "Paused" : "Downloading, \(Int(job.fraction * 100)) percent")
    }

    private var symbol: String? {
        switch job.phase {
        case .paused: "pause.fill"
        case .failed: "exclamationmark"
        case .waiting: "ellipsis"
        default: nil
        }
    }
}

/// The toolbar button that opens Transfers: the overall progress as a ring around an arrow.
struct MacTransfersButton: View {
    @ObservedObject var downloads = MacDownloads.shared
    @Environment(\.palette) private var p
    @Binding var open: Bool

    var body: some View {
        Button { open = true } label: {
            ZStack {
                if downloads.activeCount > 0 {
                    Circle().stroke(p.text.opacity(0.2), lineWidth: 2)
                    Circle().trim(from: 0, to: max(0.02, downloads.overall.fraction))
                        .stroke(p.text, style: StrokeStyle(lineWidth: 2, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                }
                Image(systemName: "arrow.down").font(.system(size: 12, weight: .bold))
            }
            .frame(width: 24, height: 24)
        }
        .accessibilityLabel("Transfers")
        .accessibilityValue(downloads.activeCount > 0 ? "\(downloads.activeCount) downloading" : "")
    }
}
#endif
