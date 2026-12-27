#if os(iOS)
import Foundation

/// The download queue for "On your Mac": one album at a time, each file resumable, then an atomic
/// merge into the library. Albums already on the phone are never fetched twice (the states come
/// from the matcher), and a streaming-only Bandcamp album gets the files on its existing entry.
///
/// Staging lives in Application Support/Vinyl/Incoming/<album id>/, on the same volume as the
/// library, so moving a finished album into Documents/Vinyl is one rename, and nothing half-done
/// shows in Files. A paused or interrupted album keeps its `.partial` files there and resumes.
@MainActor
final class MacDownloads: ObservableObject {
    static let shared = MacDownloads()

    struct Job: Identifiable, Equatable {
        enum Phase: Equatable {
            case waiting
            case downloading
            case paused
            case failed(String)
            /// Merged into the library.
            case done
        }
        let album: MacAlbum
        let mac: NearbyMac
        /// The phone's album it lands on (a streaming-only Bandcamp album, an older copy).
        var target: UUID?
        var replacing: Bool
        var phase: Phase = .waiting
        var received: Int64 = 0
        var total: Int64
        var id: UUID { album.id }

        var fraction: Double { total > 0 ? min(1, Double(received) / Double(total)) : 0 }
        var isActive: Bool { phase == .waiting || phase == .downloading }
    }

    @Published private(set) var jobs: [Job] = []
    private var running: (id: UUID, task: Task<Void, Never>)?
    /// The phone's albums finished in the current batch, for the one "Received" moment.
    private var batchAdded: [UUID] = []
    private var batchMac = ""
    private var batchFacts: [UUID: ReceivedFacts] = [:]
    /// A finished batch, waiting for the root to show "Received" (it clears this).
    @Published var received: ReceivedBatch?

    weak var state: AppState?
    private let service: any MacLibraryService

    private init(service: any MacLibraryService = MacLibraryServices.current) {
        self.service = service
    }

    func job(_ id: UUID) -> Job? { jobs.first { $0.id == id } }
    var activeCount: Int { jobs.filter(\.isActive).count }

    /// Bytes still to come over all active jobs, and the overall fraction.
    var overall: (fraction: Double, remaining: Int64) {
        let active = jobs.filter { $0.isActive || $0.phase == .paused }
        let total = active.reduce(Int64(0)) { $0 + $1.total }
        let got = active.reduce(Int64(0)) { $0 + $1.received }
        return (total > 0 ? Double(got) / Double(total) : 0, total - got)
    }

    // MARK: Queue

    /// Queue albums from the Mac. Ones already queued or on the phone are skipped.
    func enqueue(_ albums: [MacAlbum], from mac: NearbyMac, matches: [UUID: MacAlbumMatch]) {
        for album in albums {
            let match = matches[album.id]
            let st = match?.state ?? .get
            guard st.isDownloadable, album.fileCount > 0 else { continue }
            if let i = jobs.firstIndex(where: { $0.id == album.id }) {
                if jobs[i].isActive { continue }
                jobs.remove(at: i)   // finished or failed before: start again
            }
            jobs.append(Job(album: album, mac: mac, target: match?.localID, replacing: st == .newer, total: album.totalBytes))
        }
        pump()
    }

    func pause(_ id: UUID) {
        guard let i = jobs.firstIndex(where: { $0.id == id }), jobs[i].isActive else { return }
        jobs[i].phase = .paused
        if running?.id == id { running?.task.cancel(); running = nil }
        pump()
    }

    func resume(_ id: UUID) {
        guard let i = jobs.firstIndex(where: { $0.id == id }) else { return }
        switch jobs[i].phase {
        case .paused, .failed: jobs[i].phase = .waiting
        default: return
        }
        pump()
    }

    /// Stop and throw away what was downloaded.
    func cancel(_ id: UUID) {
        if running?.id == id { running?.task.cancel(); running = nil }
        jobs.removeAll { $0.id == id }
        try? FileManager.default.removeItem(at: Self.staging(for: id))
        pump()
    }

    func clearFinished() { jobs.removeAll { $0.phase == .done } }

    private func pump() {
        guard running == nil, let i = jobs.firstIndex(where: { $0.phase == .waiting }) else {
            if running == nil, !jobs.contains(where: \.isActive) { finishBatch() }
            return
        }
        jobs[i].phase = .downloading
        let job = jobs[i]
        let task = Task { [weak self] in
            guard let self else { return }
            await self.run(job)
        }
        running = (id: job.id, task: task)
    }

    private func run(_ job: Job) async {
        let folder = Self.staging(for: job.id)
        let throttle = ProgressThrottle()
        do {
            let download = try await service.download(job.id, from: job.mac, into: folder) { received, total in
                guard throttle.shouldReport(received, total) else { return }
                Task { @MainActor [weak self] in self?.progress(job.id, received, total) }
            }
            try Task.checkCancellation()
            let local = try install(download, target: job.target, replacing: job.replacing)
            update(job.id) { $0.phase = .done; $0.received = $0.total }
            if let local, !batchAdded.contains(local) {
                batchAdded.append(local)
                if let album = state?.albums.first(where: { $0.id == local }) {
                    batchFacts[local] = ReceivedFacts.read(album, bytes: job.total)
                }
            }
            batchMac = job.mac.name
        } catch is CancellationError {
            // Paused or cancelled: its phase is already set.
        } catch {
            if self.job(job.id)?.phase == .downloading {
                update(job.id) { $0.phase = .failed(error.localizedDescription) }
            }
        }
        if running?.id == job.id { running = nil }
        pump()
    }

    private func progress(_ id: UUID, _ received: Int64, _ total: Int64) {
        update(id) {
            guard $0.phase == .downloading else { return }
            $0.received = received
            if total > 0 { $0.total = total }
        }
    }

    private func update(_ id: UUID, _ change: (inout Job) -> Void) {
        guard let i = jobs.firstIndex(where: { $0.id == id }) else { return }
        change(&jobs[i])
    }

    // MARK: Into the library

    /// Move the finished folder into the library in one rename, then merge the album. Returns the
    /// phone's album it landed on (nil if it was already here with its files). Pushes from the Mac
    /// (`MacPush`) land the same way.
    @discardableResult
    func install(_ download: MacDownload, target: UUID?, replacing: Bool) throws -> UUID? {
        guard let state else { throw MacTransferError.unreachable }
        let fm = FileManager.default
        let library = AppState.libraryFolder
        try fm.createDirectory(at: library, withIntermediateDirectories: true)
        // Only the audio moves: leftover `.partial`s (none once every file checked out) stay out.
        for item in (try? fm.contentsOfDirectory(at: download.folder, includingPropertiesForKeys: nil)) ?? []
        where item.pathExtension == "partial" { try? fm.removeItem(at: item) }

        let name = "\(download.album.artist) - \(download.album.title)"
            .replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
        let dest = AppState.uniqueDir(library, named: name)
        try fm.moveItem(at: download.folder, to: dest)

        var album = download.album
        let repoint = { (u: URL) in dest.appendingPathComponent(u.lastPathComponent) }
        album.url = album.url.map(repoint)
        album.localTracks = album.localTracks?.map(repoint)

        let merge = state.mergeIncomingAlbum(album, into: target, replacingFiles: replacing)
        TransferReceipts.record(download.contentHash, for: target ?? album.id)
        MacTransfer.shared.refreshMatches(local: state.albums)
        if case .duplicate = merge { return nil }
        return [target, album.id].compactMap { $0 }.first { id in state.albums.contains { $0.id == id } }
            ?? state.albums.first { $0.dedupeKey == album.dedupeKey }?.id
    }

    /// One "Received" moment per batch (the whole selection), not one per album.
    private func finishBatch() {
        guard !batchAdded.isEmpty else { return }
        received = ReceivedBatch(albumIDs: batchAdded, macName: batchMac.isEmpty ? "your Mac" : batchMac,
                                 facts: batchFacts)
        batchAdded = []
        batchFacts = [:]
    }

    static func staging(for album: UUID) -> URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return base.appendingPathComponent("Vinyl/Incoming/\(album.uuidString)", isDirectory: true)
    }
}

/// Progress callbacks arrive per chunk (1 MB); the UI needs a few a second.
private final class ProgressThrottle: @unchecked Sendable {
    private let lock = NSLock()
    private var last = Date.distantPast
    func shouldReport(_ received: Int64, _ total: Int64) -> Bool {
        lock.withLock {
            let now = Date()
            guard received >= total || now.timeIntervalSince(last) > 0.1 else { return false }
            last = now
            return true
        }
    }
}

/// What each album that came from the Mac looked like when it arrived (the Mac's content hash),
/// so a later change on the Mac shows as Newer on Mac.
enum TransferReceipts {
    private static let key = "transfer.receipts"

    /// Album id → content hash, for every album received.
    static func all() -> [UUID: String] {
        let raw = (UserDefaults.standard.dictionary(forKey: key) as? [String: String]) ?? [:]
        return Dictionary(raw.compactMap { k, v in UUID(uuidString: k).map { ($0, v) } }, uniquingKeysWith: { a, _ in a })
    }

    static func record(_ hash: String, for album: UUID) {
        var all = (UserDefaults.standard.dictionary(forKey: key) as? [String: String]) ?? [:]
        all[album.uuidString] = hash
        UserDefaults.standard.set(all, forKey: key)
    }
}
#endif
