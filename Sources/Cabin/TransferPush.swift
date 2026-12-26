import CabinCore
import SwiftUI

/// "Send to iPhone" (push): what's queued for an iPhone and how far it got. The iPhone keeps a
/// push connection open while Cabin is in front (CabinCore TRANSFER.md › Push); the Mac sends one
/// offer per job, the iPhone fetches the files like a pull and reports each album.
struct PushJob: Identifiable, Equatable {
    enum Phase: Equatable {
        /// Sharing is off: nothing can reach the iPhone.
        case sharingOff
        /// No iPhone has Cabin open; the offer goes out as soon as one does.
        case waiting
        /// Offered; waiting for the iPhone to answer.
        case offered
        case receiving
        case declined(String)
        case noAnswer
        case done
        case cancelled(String)
        case failed(String)
    }

    /// Also the offer's id.
    let id = UUID()
    var albums: [UUID]
    var playlists: [UUID]
    /// Albums left out (Bandcamp, no files): shown as a note, never sent.
    var skipped: Int
    var device: TransferDevice?
    var phase: Phase
    var progress: [UUID: PushProgress] = [:]

    var finished: Int { albums.filter { progress[$0]?.isFinal == true }.count }
    var isOver: Bool {
        switch phase {
        case .done, .declined, .cancelled, .failed: true
        default: false
        }
    }
}

extension TransferHost {
    /// Only what the pull offers goes out: imported albums with their files.
    static func isPushable(_ album: Album) -> Bool {
        album.portableSource != .bandcamp && LibraryManifestBuilder.isOffered(album)
    }

    /// Open the queue sheet for these albums (and playlists, trimmed to what's sendable) and
    /// send as soon as an iPhone can take them.
    func send(albums ids: [UUID], playlists: [UUID] = []) {
        guard pushJob?.isOver ?? true else { pushSheetOpen = true; return }   // one job at a time
        let all = state?.albums ?? []
        var seen = Set<UUID>()
        let wanted = ids.filter { seen.insert($0).inserted }
        let sendable = wanted.filter { id in all.first { $0.id == id }.map(Self.isPushable) ?? false }
        pushJob = PushJob(albums: sendable, playlists: playlists, skipped: wanted.count - sendable.count,
                          device: pushTargets.first, phase: isEnabled ? .waiting : .sharingOff)
        pushSheetOpen = true
        offerIfReady()
    }

    /// A playlist or set: its sendable albums, and the record so the iPhone recreates it.
    func send(playlist: Playlist) {
        send(albums: playlist.referencedAlbumIDs, playlists: [playlist.id])
    }

    /// The albums ⌘⇧I acts on: the selection, else the open album.
    var pushCandidates: [UUID] {
        guard let state else { return [] }
        if state.selecting, !state.selection.isEmpty { return Array(state.selection) }
        return state.openedAlbum.map { [$0.id] } ?? []
    }

    func choosePushTarget(_ device: TransferDevice) {
        guard var job = pushJob, job.phase == .waiting || job.phase == .noAnswer else { return }
        job.device = device
        pushJob = job
    }

    func retryPush() {
        guard var job = pushJob else { return }
        job.phase = isEnabled ? .waiting : .sharingOff
        pushJob = job
        offerIfReady()
    }

    func cancelPush() {
        guard var job = pushJob, !job.isOver else { return }
        if let d = job.device, let server, job.phase == .offered || job.phase == .receiving {
            let offer = job.id
            Task { await server.cancel(offer: offer, on: d.id) }
        }
        job.phase = .cancelled("Stopped.")
        pushJob = job
    }

    /// Sharing turned on from the sheet.
    func pushSharingChanged() {
        guard var job = pushJob, !job.isOver else { return }
        if isEnabled, job.phase == .sharingOff { job.phase = .waiting; pushJob = job; offerIfReady() }
        if !isEnabled { job.phase = .sharingOff; pushJob = job }
    }

    /// Send the offer if there's a job waiting and its iPhone is subscribed.
    func offerIfReady() {
        guard var job = pushJob, job.phase == .waiting, !job.albums.isEmpty, let server else { return }
        let target = job.device.flatMap { d in pushTargets.first { $0.id == d.id } } ?? pushTargets.first
        guard let target else { return }
        job.device = target
        job.phase = .offered
        pushJob = job
        let albums = Unchecked(value: job.albums.compactMap { id in state?.albums.first { $0.id == id } })
        let playlists = Unchecked(value: job.playlists.compactMap { id in state?.playlists.first { $0.id == id } })
        let builder = LibraryManifestBuilder(hashes: hashes, hashing: .ifCached)
        let options = transferOptions
        let me = device
        let offerID = job.id
        Task {
            do {
                let offer = try await Task.detached(priority: .userInitiated) {
                    let kept = albums.value.map(AppTransferLibrary.slim)
                    let lists = AppTransferLibrary.importedOnly(kept, playlists.value).1
                    return PushOffer(id: offerID, from: me, albums: try kept.map { try builder.entry(for: $0) },
                                     playlists: try lists.map { try builder.entry(for: $0) }, options: options)
                }.value
                try await server.send(offer, to: target.id)
            } catch {
                self.updateJob(offerID) { $0.phase = error as? TransferServer.PushError == .notSubscribed ? .waiting : .failed(error.localizedDescription) }
                return
            }
            // No answer in time: the iPhone may have gone to the background mid-offer.
            try? await Task.sleep(for: Self.pushAnswerTimeout)
            self.updateJob(offerID) { if $0.phase == .offered { $0.phase = .noAnswer } }
        }
    }

    static let pushAnswerTimeout: Duration = .seconds(15)

    func updateJob(_ id: UUID, _ change: (inout PushJob) -> Void) {
        guard var job = pushJob, job.id == id else { return }
        change(&job)
        pushJob = job
    }

    /// Push events from the server (`handle(_:)`).
    func handlePush(_ event: TransferServerEvent) {
        switch event {
        case .pushSubscribed(let d):
            pushTargets.removeAll { $0.id == d.id }
            pushTargets.append(d)
            offerIfReady()
        case .pushUnsubscribed(let d):
            pushTargets.removeAll { $0.id == d.id }
            // The iPhone went away mid-job: offer again when it's back (what arrived is skipped).
            if let job = pushJob, job.device?.id == d.id, job.phase == .offered || job.phase == .receiving {
                updateJob(job.id) { $0.phase = .waiting }
            }
        case .pushReply(_, let r):
            updateJob(r.offerID) { job in
                job.phase = r.accepted ? .receiving : .declined(r.message ?? "Your iPhone didn't take them.")
            }
        case .pushProgress(_, let p):
            updateJob(p.offerID) { job in
                job.progress[p.albumID] = p
                if job.phase == .offered || job.phase == .noAnswer { job.phase = .receiving }
                if job.finished == job.albums.count { job.phase = .done }
            }
        case .pushCancelled(_, let id):
            updateJob(id) { if !$0.isOver { $0.phase = .cancelled("Stopped on your iPhone.") } }
        default:
            break
        }
    }
}

// MARK: - Queue sheet

/// The "Send to iPhone" sheet: where the albums go, each album's progress, and what's needed
/// (sharing on, Cabin open on the iPhone).
struct TransferPushSheet: View {
    @ObservedObject var host: TransferHost
    /// Lookups into the library (the app's state; a fixed list in tests).
    let album: (UUID) -> Album?
    let playlist: (UUID) -> Playlist?
    @Environment(\.palette) private var p
    @Environment(\.dismiss) private var dismiss
    @AppStorage(TransferHost.enabledKey) private var sharing = false

    var body: some View {
        VStack(alignment: .leading, spacing: Space.s4) {
            header
            if let job = host.pushJob {
                status(job)
                list(job)
                if job.skipped > 0 {
                    Text(job.skipped == 1 ? "1 album isn't sent: Bandcamp albums reach your iPhone through Bandcamp, and albums need their files."
                                          : "\(job.skipped) albums aren't sent: Bandcamp albums reach your iPhone through Bandcamp, and albums need their files.")
                        .font(.uiSubheadline).foregroundStyle(p.muted2)
                        .fixedSize(horizontal: false, vertical: true)
                }
                buttons(job)
            }
        }
        .padding(Space.s5)
        .frame(width: 460)
        .onChange(of: sharing) { _, _ in host.apply(); host.pushSharingChanged() }
        .onReceive(NotificationCenter.default.publisher(for: .cabinQADismissSheet)) { _ in dismiss() }
    }

    private var header: some View {
        HStack(spacing: Space.s3) {
            Image(systemName: "iphone.and.arrow.forward").font(.system(size: 20, weight: .medium)).foregroundStyle(p.text)
            VStack(alignment: .leading, spacing: 2) {
                Text("Send to iPhone").font(.uiTitle3.weight(.semibold)).foregroundStyle(p.text)
                if let job = host.pushJob { Text(summary(job)).font(.uiSubheadline).foregroundStyle(p.muted2) }
            }
            Spacer()
            if host.pushTargets.count > 1, let job = host.pushJob, job.phase == .waiting || job.phase == .noAnswer {
                Picker("To", selection: Binding(get: { job.device?.id ?? host.pushTargets[0].id },
                                                set: { id in host.pushTargets.first { $0.id == id }.map(host.choosePushTarget) })) {
                    ForEach(host.pushTargets) { Text($0.name).tag($0.id) }
                }
                .labelsHidden().fixedSize()
            }
        }
        .accessibilityElement(children: .combine)
    }

    private func summary(_ job: PushJob) -> String {
        let bytes = job.albums.compactMap(album)
            .flatMap(PortableAlbumCodec.audioURLs).reduce(Int64(0)) { $0 + ((try? $1.resourceValues(forKeys: [.fileSizeKey]).fileSize).map(Int64.init) ?? 0) }
        let n = job.albums.count
        var s = "\(n) album\(n == 1 ? "" : "s") · \(ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file))"
        if !job.playlists.isEmpty { s += " · \(job.playlists.count == 1 ? "1 playlist" : "\(job.playlists.count) playlists")" }
        return s
    }

    @ViewBuilder private func status(_ job: PushJob) -> some View {
        HStack(spacing: Space.s2) {
            switch job.phase {
            case .sharingOff:
                Text("Turn on sharing so your iPhone can reach this Mac.").foregroundStyle(p.muted)
                Spacer()
                Button("Turn On Sharing") { sharing = true }.modifier(GlassButton(prominent: true))
            case .waiting:
                ProgressView().controlSize(.small)
                Text(job.albums.isEmpty ? "Nothing to send." : "Open Cabin on your iPhone, on the same Wi-Fi.").foregroundStyle(p.muted)
            case .offered:
                ProgressView().controlSize(.small)
                Text("Waiting for \(job.device?.name ?? "iPhone")\u{2026}").foregroundStyle(p.muted)
            case .receiving:
                Text("Sending to \(job.device?.name ?? "iPhone") \u{00B7} \(job.finished) of \(job.albums.count)").foregroundStyle(p.muted)
                    .contentTransition(.numericText())
            case .noAnswer:
                Text("Your iPhone didn't answer. Open Cabin on it and try again.").foregroundStyle(p.muted)
                Spacer()
                Button("Try Again") { host.retryPush() }.modifier(GlassButton())
            case .done:
                Image(systemName: "checkmark.circle.fill").foregroundStyle(p.text)
                Text("Sent to \(job.device?.name ?? "iPhone")").foregroundStyle(p.text)
            case .declined(let why), .cancelled(let why), .failed(let why):
                Image(systemName: "exclamationmark.circle").foregroundStyle(p.muted)
                Text(why).foregroundStyle(p.muted)
            }
        }
        .font(.uiCallout)
        .frame(minHeight: 28)
        .animation(.easeOut(duration: 0.2), value: job.phase)
    }

    private func list(_ job: PushJob) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Space.s2) {
                ForEach(job.albums, id: \.self) { id in
                    if let a = album(id) { row(a, job.progress[id], job: job) }
                }
                ForEach(job.playlists, id: \.self) { id in
                    if let pl = playlist(id) {
                        HStack(spacing: Space.s3) {
                            Image(systemName: pl.kind == .set ? "square.stack" : "music.note.list")
                                .frame(width: 36, height: 36).foregroundStyle(p.muted2)
                                .background(p.text.opacity(0.06), in: RoundedRectangle(cornerRadius: 4))
                            Text(pl.name).font(.system(size: 13, weight: .medium)).foregroundStyle(p.text)
                            Spacer()
                            Text(pl.kind == .set ? "Set" : "Playlist").font(.uiSubheadline).foregroundStyle(p.muted2)
                        }
                    }
                }
            }
        }
        .frame(maxHeight: 300)
        .fixedSize(horizontal: false, vertical: true)
    }

    private func row(_ album: Album, _ progress: PushProgress?, job: PushJob) -> some View {
        HStack(spacing: Space.s3) {
            AlbumArt(album: album, corner: 4).frame(width: 36, height: 36)
            VStack(alignment: .leading, spacing: 3) {
                Text(album.title).font(.system(size: 13, weight: .medium)).foregroundStyle(p.text).lineLimit(1)
                if let progress, progress.state == .receiving, progress.total > 0 {
                    ProgressView(value: Double(progress.received), total: Double(progress.total))
                        .progressViewStyle(.linear).tint(p.text).controlSize(.small)
                } else {
                    Text(album.artist).font(.uiSubheadline).foregroundStyle(p.muted2).lineLimit(1)
                }
            }
            Spacer(minLength: Space.s2)
            Group {
                switch progress?.state {
                case .received: Label("Sent", systemImage: "checkmark")
                case .alreadyOnDevice: Text("On iPhone")
                case .failed: Label("Failed", systemImage: "exclamationmark.circle").help(progress?.message ?? "")
                case .receiving: Text(ByteCountFormatter.string(fromByteCount: progress?.received ?? 0, countStyle: .file)).monospacedDigit()
                case nil: Text(job.phase == .receiving ? "Waiting" : "")
                }
            }
            .font(.uiSubheadline).foregroundStyle(p.muted2)
        }
        .accessibilityElement(children: .combine)
    }

    private func buttons(_ job: PushJob) -> some View {
        HStack {
            if !job.isOver && job.phase != .sharingOff {
                Button(job.phase == .receiving ? "Stop" : "Cancel", role: .cancel) { host.cancelPush() }
                    .modifier(GlassButton())
            }
            Spacer()
            Button(job.isOver || job.phase == .sharingOff ? "Done" : "Hide") { dismiss() }
                .modifier(GlassButton(prominent: true))
                .keyboardShortcut(.defaultAction)
                .help(job.isOver ? "" : "Keeps sending; Settings › iPhone shows the progress")
        }
    }
}
