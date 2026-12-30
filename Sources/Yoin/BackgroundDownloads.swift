#if os(iOS)
import ActivityKit
import Foundation
import Network
import SwiftUI
import UIKit

/// What the app hears from batch downloads. Always called on the main actor.
@MainActor protocol BackgroundDownloadsDelegate: AnyObject {
    /// A task started (its link was just resolved). `bytes` = Bandcamp's listed size, if any.
    func batchDownloadStarted(_ albumID: UUID, bytes: Int64?)
    func batchDownload(_ albumID: UUID, received: Int64, total: Int64)
    /// Albums finished installing on disk; pick them up with `takeInstalled()`.
    func batchDownloadsInstalled()
    func batchDownloadFailed(_ job: BatchDownloadJob, error: Error)
    /// Bandcamp said the session is gone; the queue was dropped.
    func batchDownloadsNeedSignIn()
    /// The queue moved (something started, finished or was dropped).
    func batchDownloadsChanged()
}

/// Batch downloads (Download All, trips) on a background `URLSession`, so they keep going when
/// Cabin is suspended or even terminated by the system. Single-album downloads stay on
/// `ProgressDownload` (foreground, with its live progress and cellular prompt).
///
/// - Albums go in a persisted queue (`DownloadLedger`) with their download *page*, not their
///   file link: links expire, so each small batch (`batchSize`) resolves its links just before it
///   starts, and the next batch starts when the last one is done — also from a background wake.
/// - The ledger maps every URLSession task to its album and survives relaunches; each task also
///   carries its job in `taskDescription` as a second record.
/// - A finished file is moved to a staging folder at once (the system deletes it otherwise), then
///   unzipped into the library by `installStaged()` — whenever the app is awake: right away, on
///   a background wake (`handleEvents`), or at the next launch. The album list picks installed
///   albums up through the delegate, or at launch via `takeInstalled()`.
///
/// Thread-safety: the ledger is behind `lock`; URLSession calls in on its own serial queue;
/// installs and batch starts run one at a time on a serial task chain.
final class BackgroundDownloads: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    static let shared = BackgroundDownloads()

    static let sessionIdentifier = (Bundle.main.bundleIdentifier ?? "com.yoin.player.ios") + ".batch-downloads"
    /// Albums resolved and started together.
    static let batchSize = 3

    @MainActor weak var delegate: BackgroundDownloadsDelegate?

    private let lock = NSLock()
    private var ledger: DownloadLedger
    private let store: DownloadLedgerStore
    private let stagingFolder: URL
    private var session: URLSession!
    /// The system's "you're done handling background events" handler, from the app delegate.
    private var eventsCompletion: (() -> Void)?
    /// Serial chain for installs + batch starts.
    private var chain: Task<Void, Never>?
    /// The batch the progress card and Live Activity describe (persisted next to the ledger, so
    /// both come back after a relaunch). Behind `lock`.
    private var batch: BatchSession?
    private let batchFile: URL
    /// Tasks started from resume data (after Pause): any failure retries with a fresh link.
    private var resumedTaskIDs: Set<Int> = []
    /// Network, for the Waiting for Wi-Fi / connection states. Behind `lock`.
    private let pathMonitor = NWPathMonitor()
    private var pathOnline = true
    private var pathExpensive = false
    /// Size assumed for an album whose size Bandcamp didn't list (space check mid-batch).
    static let fallbackAlbumBytes: Int64 = 350_000_000
    /// Bytes each running task has received (only reported while the app runs). Behind `lock`.
    private var receivedByTask: [Int: Int64] = [:]
    /// Measured transfer rate (bytes/s, smoothed) and when it was last measured. Behind `lock`.
    private var rate: Double = 0
    private var rateAt: Date = .distantPast
    private var rateWindow: (start: Date, bytes: Int64)?
    private var lastProgressPublish: Date = .distantPast
    /// What happened, for diagnosing on a device (copied off with devicectl).
    private let eventLog: URL

    private override init() {
        let fm = FileManager.default
        let support = (fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first ?? fm.temporaryDirectory)
            .appendingPathComponent("BatchDownloads", isDirectory: true)
        try? fm.createDirectory(at: support, withIntermediateDirectories: true)
        var dir = support
        var rv = URLResourceValues(); rv.isExcludedFromBackup = true
        try? dir.setResourceValues(rv)
        stagingFolder = support
        store = DownloadLedgerStore(fileURL: support.appendingPathComponent("ledger.json"))
        ledger = store.load()
        batchFile = support.appendingPathComponent("batch.json")
        eventLog = support.appendingPathComponent("events.log")
        batch = (try? Data(contentsOf: batchFile)).flatMap { try? JSONDecoder().decode(BatchSession.self, from: $0) }
        super.init()

        let config = URLSessionConfiguration.background(withIdentifier: Self.sessionIdentifier)
        config.sessionSendsLaunchEvents = true
        config.isDiscretionary = false
        // Same cookie policy as BandcampClient.session: nothing stored, nothing sent automatically.
        // Background tasks never carry the session cookie at all (see `request(for:)`).
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        let queue = OperationQueue()
        queue.maxConcurrentOperationCount = 1
        queue.name = "Cabin batch downloads"
        session = URLSession(configuration: config, delegate: self, delegateQueue: queue)
        // Back in the foreground: carry on with anything that was waiting (a link that couldn't
        // be resolved offline, a batch that ended while suspended).
        NotificationCenter.default.addObserver(forName: UIApplication.didBecomeActiveNotification,
                                               object: nil, queue: nil) { [weak self] _ in self?.kick() }
        pathMonitor.pathUpdateHandler = { [weak self] path in
            guard let self else { return }
            let online = path.status == .satisfied
            let expensive = path.isExpensive || path.isConstrained
            let changed = self.lock.withLock { () -> Bool in
                defer { self.pathOnline = online; self.pathExpensive = expensive }
                return self.pathOnline != online || self.pathExpensive != expensive
            }
            guard changed else { return }
            self.publishStatus()
            if online { self.kick() }
        }
        pathMonitor.start(queue: DispatchQueue(label: "Cabin batch network"))
    }

    // MARK: - Batch session (progress card + Live Activity)

    /// One run of batch downloads: every album it covers, which failed, and whether the user
    /// paused it. Stays after it finishes (the card shows Done / Failed) until dismissed or a new
    /// batch starts.
    struct BatchSession: Codable, Equatable {
        var albumIDs: [UUID]
        var failedIDs: [UUID] = []
        var paused = false
        var blockedNoSpace = false
        /// While held for space: how much more the next album needs (nil if unknown).
        var spaceShortBy: Int64?
        var isTrip = false
        /// Each album's listed or estimated size (bytes left, overall progress, space check).
        var sizes: [UUID: Int64] = [:]
        /// Covers, for the Live Activity thumbnail.
        var artwork: [UUID: URL] = [:]
        /// Trip Mix albums' runtimes: the card and the Live Activity count hours saved.
        var runtimes: [UUID: TimeInterval] = [:]

        init(albumIDs: [UUID], isTrip: Bool = false, sizes: [UUID: Int64] = [:], artwork: [UUID: URL] = [:]) {
            self.albumIDs = albumIDs; self.isTrip = isTrip; self.sizes = sizes; self.artwork = artwork
        }
        // Tolerant decoding: files written by earlier builds lack the newer keys.
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            albumIDs = try c.decode([UUID].self, forKey: .albumIDs)
            failedIDs = try c.decodeIfPresent([UUID].self, forKey: .failedIDs) ?? []
            paused = try c.decodeIfPresent(Bool.self, forKey: .paused) ?? false
            blockedNoSpace = try c.decodeIfPresent(Bool.self, forKey: .blockedNoSpace) ?? false
            spaceShortBy = try c.decodeIfPresent(Int64.self, forKey: .spaceShortBy)
            isTrip = try c.decodeIfPresent(Bool.self, forKey: .isTrip) ?? false
            sizes = try c.decodeIfPresent([UUID: Int64].self, forKey: .sizes) ?? [:]
            artwork = try c.decodeIfPresent([UUID: URL].self, forKey: .artwork) ?? [:]
            runtimes = try c.decodeIfPresent([UUID: TimeInterval].self, forKey: .runtimes) ?? [:]
        }
    }

    /// What the card and the Live Activity show, computed from the session + ledger + network.
    struct BatchStatus: Equatable, Sendable {
        var phase: DownloadPhase
        var done: Int
        var total: Int
        var failed: Int
        var isTrip: Bool
        /// Albums not finished yet (queued, transferring or installing).
        var remainingIDs: Set<UUID>
        var currentID: UUID?
        var currentTitle: String?
        var currentArtist: String?
        var currentArtwork: URL?
        /// Bytes still to fetch (sizes of albums left minus what the running ones have).
        var bytesLeft: Int64 = 0
        /// Overall progress, by bytes when the batch's sizes are known.
        var progress: Double = 0
        var estimateStart: Date?
        var estimateEnd: Date?
        /// Held for space: how much more the next album needs.
        var spaceShortBy: Int64?
        /// A Trip Mix batch: "3.2 of 7 hours saved" (nil = count albums).
        var hoursText: String?

        var fraction: Double { total > 0 ? min(1, Double(done) / Double(total)) : 0 }
        var activityState: DownloadActivityAttributes.ContentState {
            .init(phase: phase, done: done, total: total, failed: failed,
                  currentTitle: currentTitle, currentArtist: currentArtist,
                  bytesLeft: bytesLeft, progress: progress,
                  estimateStart: estimateStart, estimateEnd: estimateEnd,
                  spaceShortBy: spaceShortBy, hoursText: hoursText)
        }
    }

    /// One line in `events.log` (and the console). The log is cut back when it passes 256 KB.
    func log(_ message: String) {
        NSLog("Cabin batch: \(message)")
        let line = "\(ISO8601DateFormatter().string(from: Date())) \(message)\n"
        lock.withLock {
            let fm = FileManager.default
            if let size = (try? fm.attributesOfItem(atPath: eventLog.path))?[.size] as? Int, size > 262_144 {
                if let data = try? Data(contentsOf: eventLog) { try? data.suffix(131_072).write(to: eventLog) }
            }
            if let h = try? FileHandle(forWritingTo: eventLog) {
                h.seekToEndOfFile(); h.write(Data(line.utf8)); try? h.close()
            } else {
                try? Data(line.utf8).write(to: eventLog)
            }
        }
    }

    private func withBatch<T>(_ body: (inout BatchSession?) -> T) -> T {
        lock.lock(); defer { lock.unlock() }
        let before = batch
        let out = body(&batch)
        if batch != before { saveBatchLocked() }
        return out
    }
    private func saveBatchLocked() {
        if let batch, let data = try? JSONEncoder().encode(batch) { try? data.write(to: batchFile, options: .atomic) }
        else { try? FileManager.default.removeItem(at: batchFile) }
    }

    /// Albums still on their way for `b` (queued, transferring or staged — installed counts as done).
    private static func remaining(_ b: BatchSession, _ l: DownloadLedger) -> Set<UUID> {
        Set(b.albumIDs).intersection(l.transferringAlbumIDs.union(l.staged.map(\.job.id)))
    }

    var status: BatchStatus? {
        lock.lock(); defer { lock.unlock() }
        guard let b = batch else { return nil }
        let l = ledger
        let rest = Self.remaining(b, l)
        let failed = Set(b.failedIDs).subtracting(rest).intersection(b.albumIDs).count
        let total = b.albumIDs.count
        let done = max(0, total - failed - rest.count)
        let running = l.running.values
        let current = b.albumIDs.lazy.compactMap { id in running.first { $0.id == id } }.first
            ?? l.queued.first { rest.contains($0.id) }
        let pending = Array(running) + l.queued
        let phase: DownloadPhase
        if rest.isEmpty { phase = failed > 0 ? .failed : .done }
        else if b.paused { phase = .paused }
        else if b.blockedNoSpace { phase = .noSpace }
        else if !pathOnline { phase = .waitingForNetwork }
        else if pathExpensive && !pending.isEmpty && !pending.contains(where: \.allowsCellular) { phase = .waitingForWiFi }
        else { phase = .downloading }
        // Bytes: what's left of every remaining album, minus what running tasks already have.
        func size(_ id: UUID) -> Int64 { b.sizes[id] ?? Self.fallbackAlbumBytes }
        let receivedByAlbum: [UUID: Int64] = Dictionary(
            receivedByTask.compactMap { k, v in l.job(forTask: k).map { ($0.id, v) } }, uniquingKeysWith: max)
        let stagedIDs = Set(l.staged.map(\.job.id))
        let bytesLeft = rest.subtracting(stagedIDs).reduce(Int64(0)) { $0 + max(0, size($1) - (receivedByAlbum[$1] ?? 0)) }
        let failedSet = Set(b.failedIDs)
        let totalBytes = b.albumIDs.filter { !failedSet.contains($0) || rest.contains($0) }.reduce(Int64(0)) { $0 + size($1) }
        let progress = rest.isEmpty ? 1 : (totalBytes > 0 ? max(0, min(1, 1 - Double(bytesLeft) / Double(totalBytes))) : Double(done) / Double(max(total, 1)))
        // A time estimate only while bytes are really moving at a rate measured recently.
        var start: Date?, end: Date?
        let now = Date()
        if phase == .downloading, rate > 1, now.timeIntervalSince(rateAt) < 90, bytesLeft > 0, progress < 0.999 {
            let secondsLeft = Double(bytesLeft) / rate
            end = now.addingTimeInterval(secondsLeft)
            start = now.addingTimeInterval(-secondsLeft * progress / max(0.001, 1 - progress))
        }
        let cur = rest.isEmpty ? nil : current
        // Trip Mix: hours of music saved, of the batch's whole runtime.
        var hoursText: String?
        let timed = b.albumIDs.filter { b.runtimes[$0] != nil && (!failedSet.contains($0) || rest.contains($0)) }
        if b.isTrip, !timed.isEmpty {
            let all = timed.reduce(0) { $0 + (b.runtimes[$1] ?? 0) } / 3600
            let saved = timed.filter { !rest.contains($0) }.reduce(0) { $0 + (b.runtimes[$1] ?? 0) } / 3600
            hoursText = Self.hoursText(saved: saved, of: all)
        }
        return BatchStatus(phase: phase, done: done, total: total, failed: failed, isTrip: b.isTrip,
                           remainingIDs: rest, currentID: cur?.id,
                           currentTitle: cur?.title, currentArtist: cur?.artist,
                           currentArtwork: cur.flatMap { b.artwork[$0.id] },
                           bytesLeft: bytesLeft, progress: progress,
                           estimateStart: start, estimateEnd: end,
                           spaceShortBy: phase == .noSpace ? b.spaceShortBy : nil,
                           hoursText: hoursText)
    }

    /// "3.2 of 7 hours saved": the total rounds to a whole hour when it's within 15 minutes.
    static func hoursText(saved: Double, of all: Double) -> String {
        func f(_ h: Double) -> String { h.formatted(.number.precision(.fractionLength(0...1))) }
        let total = abs(all - all.rounded()) <= 0.25 ? f(all.rounded()) : f(all)
        return "\(f(saved)) of \(total) hours saved"
    }

    /// Push the current state to the card and the Live Activity again (e.g. Live Activities were
    /// just turned on, or the app came to the foreground).
    func republish() { publishStatus() }

    /// Tell the app and the Live Activity (fire and forget).
    private func publishStatus() {
        let s = status
        Task { @MainActor in
            await DownloadActivityController.shared.apply(s)
            self.delegate?.batchDownloadsChanged()
        }
    }
    /// Same, awaited — before telling the system a background wake is handled.
    private func publishStatusNow() async {
        let s = status
        await MainActor.run { self.delegate?.batchDownloadsChanged() }
        await DownloadActivityController.shared.apply(s)
    }

    private func recordFailures(_ ids: [UUID]) {
        withBatch { b in
            guard var x = b else { return }
            for id in ids where x.albumIDs.contains(id) && !x.failedIDs.contains(id) { x.failedIDs.append(id) }
            b = x
        }
    }

    /// Pause: stop the transfers (keeping what they got, to resume from) and start nothing new.
    func pause() {
        let running = withLedger { l -> [(Int, BatchDownloadJob)] in
            let r = l.running.map { ($0.key, $0.value) }
            _ = l.cancel(Set(r.map(\.1.id)))
            for (_, j) in r.sorted(by: { $0.0 > $1.0 }) { l.requeue(j) }
            return r
        }
        withBatch { $0?.paused = true }
        let byTask = Dictionary(uniqueKeysWithValues: running.map { ($0.0, $0.1.id) })
        let folder = stagingFolder
        session.getAllTasks { tasks in
            for t in tasks {
                guard let id = byTask[t.taskIdentifier] else { continue }
                if let dt = t as? URLSessionDownloadTask {
                    dt.cancel { data in try? data?.write(to: Self.resumeFile(id, in: folder)) }
                } else { t.cancel() }
            }
        }
        publishStatus()
    }

    func resume() {
        withBatch { $0?.paused = false }
        publishStatus()
        kick()
    }

    /// Held for space: check again now (the next pass starts whatever fits). Returns how much
    /// more is still needed, or nil once it's going again.
    func retrySpace() async -> Int64? {
        await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
            withBatch { $0?.paused = false }
            kick { c.resume() }
        }
        return lock.withLock { batch?.blockedNoSpace == true ? (batch?.spaceShortBy ?? 0) : nil }
    }

    /// Cancel the rest of the batch: queued and transferring albums are dropped (what's already
    /// saved stays). Returns the dropped albums.
    @discardableResult
    func cancelAll() -> Set<UUID> {
        let ids = snapshot.transferringAlbumIDs
        cancel(ids)
        withBatch { $0 = nil }
        publishStatus()
        return ids
    }

    /// A session for everything the ledger still has on the network side, plus `added`.
    private static func session(adopting l: DownloadLedger, plus added: [BatchDownloadJob] = [],
                                artwork: [UUID: URL] = [:], runtimes: [UUID: TimeInterval] = [:]) -> BatchSession {
        let orphans = Array(l.running.sorted { $0.key < $1.key }.map(\.value)) + l.queued
        var seen = Set<UUID>()
        let jobs = (orphans + added).filter { seen.insert($0.id).inserted }
        var x = BatchSession(albumIDs: jobs.map(\.id), isTrip: jobs.contains(where: \.isTrip))
        for j in jobs { x.sizes[j.id] = j.expectedBytes; x.artwork[j.id] = artwork[j.id]; x.runtimes[j.id] = runtimes[j.id] }
        return x
    }

    /// Covers for albums the session has no artwork for (adopted jobs, older builds).
    func fillArtwork(_ lookup: (UUID) -> URL?) {
        withBatch { b in
            guard var x = b else { return }
            for id in x.albumIDs where x.artwork[id] == nil { x.artwork[id] = lookup(id) }
            b = x
        }
    }

    /// Clear a finished batch's card.
    func dismissFinished() {
        let finished = lock.withLock { batch.map { Self.remaining($0, ledger).isEmpty } ?? false }
        guard finished else { return }
        withBatch { $0 = nil }
        publishStatus()
    }

    /// Free space left untouched for iOS itself. Each album's zip and its unzipped files are
    /// on disk together only while that album installs, so the check adds that overhead once
    /// (`DownloadBudget.bytesNeeded`: sizes + the biggest + this).
    static let batchReserve: Int64 = 400_000_000

    private static func resumeFile(_ id: UUID, in folder: URL) -> URL {
        folder.appendingPathComponent("\(id.uuidString).resume")
    }

    /// Resume data points at a partial file nsurlsessiond keeps on our behalf (counted as System
    /// Data in iPhone Storage). Deleting the resume data alone strands that file; handing it back
    /// to the session as a task and cancelling it lets the system delete it.
    private func discardResumeData(_ data: Data) {
        let t = session.downloadTask(withResumeData: data)
        t.taskDescription = Self.discardMarker
        t.cancel()
    }

    /// Marks the throwaway tasks above, so their completion is ignored.
    private static let discardMarker = "cabin.discard"

    private func discardResumeFile(_ id: UUID) {
        let url = Self.resumeFile(id, in: stagingFolder)
        guard let data = try? Data(contentsOf: url) else { return }
        try? FileManager.default.removeItem(at: url)
        discardResumeData(data)
        log("discarded the partial download of a cancelled album")
    }

    /// Resume files whose album is no longer queued or transferring (cancelled by an earlier
    /// build, which only deleted the file): free their partial bytes.
    private func discardOrphanedResumeFiles() {
        let keep = snapshot.transferringAlbumIDs
        let files = (try? FileManager.default.contentsOfDirectory(at: stagingFolder, includingPropertiesForKeys: nil)) ?? []
        for f in files where f.pathExtension == "resume" {
            guard let id = UUID(uuidString: f.deletingPathExtension().lastPathComponent), !keep.contains(id) else { continue }
            discardResumeFile(id)
        }
    }

    private static func isOutOfSpace(_ error: Error) -> Bool {
        let ns = error as NSError
        if ns.domain == NSCocoaErrorDomain && ns.code == NSFileWriteOutOfSpaceError { return true }
        if ns.domain == NSPOSIXErrorDomain && ns.code == Int(ENOSPC) { return true }
        if let under = ns.userInfo[NSUnderlyingErrorKey] as? Error { return isOutOfSpace(under) }
        return false
    }

    // MARK: - Ledger access

    private func withLedger<T>(_ body: (inout DownloadLedger) -> T) -> T {
        lock.lock(); defer { lock.unlock() }
        let before = ledger
        let out = body(&ledger)
        if ledger != before { store.save(ledger) }
        return out
    }
    private var snapshot: DownloadLedger { lock.lock(); defer { lock.unlock() }; return ledger }

    /// Albums still owed to the library (queued, transferring, or installing).
    var pendingAlbumIDs: Set<UUID> { snapshot.pendingAlbumIDs }
    /// Albums queued or transferring (shown as downloading).
    var transferringAlbumIDs: Set<UUID> { snapshot.transferringAlbumIDs }

    // MARK: - Lifecycle

    /// At launch (also a background launch for session events): reconnect the session, put back
    /// jobs whose tasks are gone (a force-quit cancels them), finish any staged installs, and
    /// carry on with the queue.
    func activate() {
        session.getAllTasks { [weak self] tasks in
            guard let self else { return }
            // Any task the session still lists is alive or has events on the way (it'll report
            // in); only tasks it no longer knows about are lost.
            let live = Set(tasks.map(\.taskIdentifier))
            let lost = self.withLedger { $0.reconcile(liveTaskIDs: live) }
            if !lost.isEmpty { self.log("\(lost.count) download(s) put back after relaunch") }
            self.discardOrphanedResumeFiles()
            let l = self.snapshot
            self.withBatch { b in
                if b == nil {
                    if !l.transferringAlbumIDs.isEmpty { b = Self.session(adopting: l) }
                } else if var x = b {
                    // Jobs queued outside the session (earlier builds): count them in, so the
                    // card's totals match what's really waiting.
                    let missing = (Array(l.running.values) + l.queued).filter { !x.albumIDs.contains($0.id) }
                    guard !missing.isEmpty else { return }
                    for j in missing where !x.albumIDs.contains(j.id) {
                        x.albumIDs.append(j.id); x.sizes[j.id] = j.expectedBytes
                        x.failedIDs.removeAll { $0 == j.id }
                    }
                    b = x
                }
            }
            self.log("activate: \(live.count) live task(s), \(l.queued.count) queued, \(l.staged.count) staged; Live Activities \(DownloadActivityController.enabled ? "on" : "OFF"), \(DownloadActivityController.liveCount) showing")
            self.publishStatus()
            self.kick()
        }
    }

    /// From `application(_:handleEventsForBackgroundURLSession:completionHandler:)`.
    func handleEvents(forSession identifier: String, completion: @escaping () -> Void) {
        guard identifier == Self.sessionIdentifier else { completion(); return }
        log("handleEventsForBackgroundURLSession")
        lock.lock(); eventsCompletion = completion; lock.unlock()
    }

    /// Start or continue: install what's staged, then start the next batch if none is running.
    /// Safe to call any time (foreground, network back, after enqueue).
    func kick(then done: (@Sendable () async -> Void)? = nil) {
        serially { [weak self] in
            guard let self else { return }
            await self.installStaged()
            await self.startNextBatchIfIdle()
            await self.publishStatusNow()
            await done?()
        }
    }

    private func serially(_ body: @escaping @Sendable () async -> Void) {
        lock.lock()
        let previous = chain
        let next = Task {
            await previous?.value
            let bg = await Self.beginBackgroundTime()
            await body()
            await Self.endBackgroundTime(bg)
        }
        chain = next
        lock.unlock()
    }

    /// A little extra run time for an install or a batch start when Cabin goes to (or wakes in)
    /// the background. Ended by us, or by the system's expiry handler — never left open, which
    /// would get the app killed.
    @MainActor private final class BackgroundTime {
        var id: UIBackgroundTaskIdentifier = .invalid
        func end() {
            guard id != .invalid else { return }
            UIApplication.shared.endBackgroundTask(id)
            id = .invalid
        }
    }
    @MainActor private static func beginBackgroundTime() -> BackgroundTime {
        let time = BackgroundTime()
        time.id = UIApplication.shared.beginBackgroundTask(withName: "Cabin batch download") { time.end() }
        return time
    }
    @MainActor private static func endBackgroundTime(_ time: BackgroundTime) { time.end() }

    // MARK: - Queue

    /// Queue albums; returns the ones that weren't already queued.
    @discardableResult
    func enqueue(_ jobs: [BatchDownloadJob], artwork: [UUID: URL] = [:],
                 runtimes: [UUID: TimeInterval] = [:]) -> [BatchDownloadJob] {
        let added = withLedger { $0.enqueue(jobs) }
        guard !added.isEmpty else { return added }
        let l = snapshot
        withBatch { b in
            let ids = added.map(\.id)
            if var x = b, !Self.remaining(x, l).subtracting(ids).isEmpty {
                // Joins the running batch.
                x.albumIDs += ids.filter { !x.albumIDs.contains($0) }
                x.failedIDs.removeAll { ids.contains($0) }
                x.isTrip = x.isTrip || added.contains(where: \.isTrip)
                x.paused = false
                x.blockedNoSpace = false
                x.spaceShortBy = nil
                for j in added { x.sizes[j.id] = j.expectedBytes; x.artwork[j.id] = artwork[j.id]; x.runtimes[j.id] = runtimes[j.id] }
                b = x
            } else {
                // A new batch — taking in anything still queued from before, so nothing waits
                // invisibly ahead of it.
                b = Self.session(adopting: l, plus: added, artwork: artwork, runtimes: runtimes)
            }
        }
        log("enqueued \(added.count) album(s); batch has \(lock.withLock { batch?.albumIDs.count ?? 0 })")
        publishStatus()
        kick()
        return added
    }

    /// Drop albums from the queue, cancel their transfers and delete their staged files.
    func cancel(_ albumIDs: Set<UUID>) {
        guard !albumIDs.isEmpty else { return }
        let out = withLedger { $0.cancel(albumIDs) }
        for f in out.stagedFiles { try? FileManager.default.removeItem(at: stagingFolder.appendingPathComponent(f)) }
        // A paused album holds resume data: let the system free the partial bytes it kept for it.
        for id in albumIDs { discardResumeFile(id) }
        guard !out.taskIDs.isEmpty else { return }
        let ids = Set(out.taskIDs)
        session.getAllTasks { tasks in
            for t in tasks where ids.contains(t.taskIdentifier) { t.cancel() }
        }
    }

    /// Installed albums the album list hasn't picked up yet (paths resolved against the library).
    func takeInstalled() -> [(albumID: UUID, isTrip: Bool, files: [URL])] {
        snapshot.installed.map { i in
            (i.albumID, i.isTrip, i.relativePaths.map { AppState.libraryFolder.appendingPathComponent($0) })
        }
    }
    func markPickedUp(_ albumIDs: Set<UUID>) { withLedger { $0.consumeInstalled(albumIDs) } }

    private func startNextBatchIfIdle() async {
        guard snapshot.runningTaskIDs.isEmpty, !(lock.withLock { self.batch?.paused ?? false }) else { return }
        var batch = withLedger { $0.nextBatch(size: Self.batchSize) }
        guard !batch.isEmpty else { await notifyChanged(); return }
        // Room for this batch? Start the albums that fit (from the front); hold only when not even
        // one does — the card says how much more is needed and Try Again checks again (so do
        // foreground, network changes and finished albums).
        let sizes = batch.map { $0.expectedBytes ?? Self.fallbackAlbumBytes }
        if let free = AppState.freeBytes() {
            let fit = DownloadBudget.fittingCount(sizes, free: free, reserve: Self.batchReserve)
            if fit == 0 {
                let short = DownloadBudget.bytesNeeded([sizes[0]], reserve: Self.batchReserve) - free
                withLedger { l in for j in batch.reversed() { l.requeue(j) } }
                withBatch { $0?.blockedNoSpace = true; $0?.spaceShortBy = max(short, 1) }
                log("held: not enough space for the next album (\(sizes[0] / 1_000_000) MB; free \(free / 1_000_000) MB, short \(short / 1_000_000) MB)")
                return
            }
            if fit < batch.count {
                let later = batch[fit...]
                withLedger { l in for j in later.reversed() { l.requeue(j) } }
                batch = Array(batch.prefix(fit))
                log("space for \(fit) of \(sizes.count) (free \(free / 1_000_000) MB)")
            }
        }
        withBatch { if $0?.blockedNoSpace == true { $0?.blockedNoSpace = false; $0?.spaceShortBy = nil } }
        guard let identity = Keychain.get(account: "identity") else {
            log("held: no Bandcamp session in the keychain (signed out, or locked before first unlock)")
            // Not signed in (or the keychain is locked): keep the queue for later.
            withLedger { l in for j in batch.reversed() { l.requeue(j) } }
            return
        }
        let client = BandcampClient(identity: identity)
        var waiting: [BatchDownloadJob] = []
        for (i, var job) in batch.enumerated() {
            // Paused earlier: carry on from the bytes already fetched.
            let resumeURL = Self.resumeFile(job.id, in: stagingFolder)
            if let data = try? Data(contentsOf: resumeURL) {
                try? FileManager.default.removeItem(at: resumeURL)
                let task = session.downloadTask(withResumeData: data)
                task.taskDescription = (try? JSONEncoder().encode(job)).flatMap { String(data: $0, encoding: .utf8) }
                withLedger { $0.start(job, taskID: task.taskIdentifier) }
                lock.withLock { _ = resumedTaskIDs.insert(task.taskIdentifier) }
                task.resume()
                await MainActor.run { self.delegate?.batchDownloadStarted(job.id, bytes: job.expectedBytes) }
                continue
            }
            do {
                // Resolved now, right before the task starts: Bandcamp's file links expire.
                let resolved = try await client.resolveDownloadURL(pageURL: job.pageURL)
                if let b = resolved.bytes { job.expectedBytes = b }
                let task = session.downloadTask(with: request(for: resolved.url, job: job, client: client))
                task.taskDescription = (try? JSONEncoder().encode(job)).flatMap { String(data: $0, encoding: .utf8) }
                if let bytes = resolved.bytes ?? job.expectedBytes { task.countOfBytesClientExpectsToReceive = bytes }
                withLedger { $0.start(job, taskID: task.taskIdentifier) }
                task.resume()
                log("started task \(task.taskIdentifier): \(job.title)")
                let bytes = resolved.bytes
                await MainActor.run { self.delegate?.batchDownloadStarted(job.id, bytes: bytes) }
            } catch BandcampError.notAuthenticated {
                // Signed out on Bandcamp's side: everything still queued would fail the same way.
                let rest = withLedger { l -> [BatchDownloadJob] in
                    let queued = l.queued
                    _ = l.cancel(Set(queued.map(\.id)))
                    return queued
                }
                let dropped = [job] + batch.dropFirst(i + 1) + rest
                recordFailures(dropped.map(\.id))
                await MainActor.run {
                    for j in dropped { self.delegate?.batchDownloadFailed(j, error: BandcampError.notAuthenticated) }
                    self.delegate?.batchDownloadsNeedSignIn()
                }
                return
            } catch where Self.isTransient(error) {
                log("link not resolved yet (\((error as NSError).code)): \(job.title)")
                waiting.append(job)   // offline right now: try again when we're back
            } catch {
                NSLog("Cabin batch: couldn't resolve a download link: \(logSafe(error))")
                recordFailures([job.id])
                await MainActor.run { self.delegate?.batchDownloadFailed(job, error: error) }
            }
        }
        if !waiting.isEmpty { withLedger { l in for j in waiting.reversed() { l.requeue(j) } } }
        // Nothing could start (every link failed): move on to the next batch.
        if snapshot.runningTaskIDs.isEmpty && waiting.isEmpty && !snapshot.queued.isEmpty {
            await startNextBatchIfIdle()
        }
        await notifyChanged()
    }

    /// A cookie-free request for a resolved file link. Signed CDN links don't need the cookie, and
    /// background sessions follow redirects without asking us, so `BandcampRedirectGuard` can't
    /// strip it on the way — it's never added.
    private func request(for url: URL, job: BatchDownloadJob, client: BandcampClient) -> URLRequest {
        var r = client.authorizedRequest(url)
        r.setValue(nil, forHTTPHeaderField: "Cookie")
        r.allowsCellularAccess = job.allowsCellular
        r.allowsExpensiveNetworkAccess = job.allowsCellular
        r.allowsConstrainedNetworkAccess = job.allowsCellular
        return r
    }

    private static func isTransient(_ error: Error) -> Bool {
        let ns = error as NSError
        guard ns.domain == NSURLErrorDomain else { return false }
        if ns.code == NSURLErrorCancelled {
            // The system cancels background tasks when the user force-quits or the app is
            // updated; those come back. Our own cancels are already out of the ledger.
            return ns.userInfo[NSURLErrorBackgroundTaskCancelledReasonKey] != nil
        }
        return [NSURLErrorNetworkConnectionLost, NSURLErrorNotConnectedToInternet, NSURLErrorTimedOut,
                NSURLErrorCannotConnectToHost, NSURLErrorCannotFindHost, NSURLErrorDNSLookupFailed,
                NSURLErrorInternationalRoamingOff, NSURLErrorDataNotAllowed,
                NSURLErrorBackgroundSessionWasDisconnected].contains(ns.code)
    }

    private func notifyChanged() async { await publishStatusNow() }

    // MARK: - Install

    /// Unzip every staged file into the library. A rejected file (an expired link answered with
    /// an error page) is retried with a fresh link while it has tries left.
    private func installStaged() async {
        let staged = snapshot.staged
        guard !staged.isEmpty else { return }
        var installedAny = false
        for s in staged {
            let file = stagingFolder.appendingPathComponent(s.fileName)
            defer { try? FileManager.default.removeItem(at: file) }
            do {
                guard (200..<300).contains(s.statusCode) else { throw BandcampError.badResponse(s.statusCode) }
                let files = try AppState.installDownloadedFile(file, mimeType: s.mimeType,
                                                               artist: s.job.artist, title: s.job.title)
                guard !files.isEmpty else { throw BandcampError.decode }
                let base = AppState.libraryFolder.standardizedFileURL.path + "/"
                let rel = files.map { url -> String in
                    let p = url.standardizedFileURL.path
                    return p.hasPrefix(base) ? String(p.dropFirst(base.count)) : url.lastPathComponent
                }
                withLedger { $0.unstage(albumID: s.job.id,
                                        installed: InstalledDownload(albumID: s.job.id, isTrip: s.job.isTrip, relativePaths: rel)) }
                log("installed: \(s.job.title) (\(files.count) files)")
                installedAny = true
            } catch {
                var job = s.job
                if Self.isOutOfSpace(error) {
                    // The phone filled up mid-install: hold the batch until there's room again.
                    withLedger { l in l.unstage(albumID: job.id, installed: nil); l.requeue(job) }
                    withBatch { $0?.blockedNoSpace = true; $0?.spaceShortBy = job.expectedBytes }
                    log("held: ran out of space installing \(job.title)")
                    continue
                }
                job.attempts += 1
                let retry = [403, 410, 500, 502, 503, 504].contains(s.statusCode) && job.attempts < DownloadLedger.maxAttempts
                withLedger { l in
                    l.unstage(albumID: job.id, installed: nil)
                    if retry { l.requeue(job) }
                }
                if !retry {
                    recordFailures([job.id])
                    NSLog("Cabin batch: install failed: \(logSafe(error))")
                    await MainActor.run { self.delegate?.batchDownloadFailed(job, error: error) }
                }
            }
        }
        if installedAny { await MainActor.run { self.delegate?.batchDownloadsInstalled() } }
    }

    // MARK: - URLSessionDownloadDelegate

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64,
                    totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        guard let id = snapshot.job(forTask: downloadTask.taskIdentifier)?.id else { return }
        let now = Date()
        let publish = lock.withLock { () -> Bool in
            receivedByTask[downloadTask.taskIdentifier] = totalBytesWritten
            // Smoothed rate over ≥3 s windows.
            if let w = rateWindow {
                let dt = now.timeIntervalSince(w.start)
                let bytes = w.bytes + bytesWritten
                if dt >= 3 {
                    let inst = Double(bytes) / dt
                    rate = rate > 0 ? rate * 0.7 + inst * 0.3 : inst
                    rateAt = now
                    rateWindow = (now, 0)
                } else { rateWindow = (w.start, bytes) }
            } else { rateWindow = (now, bytesWritten) }
            // The Live Activity: at most every 5 s while the app is running.
            guard now.timeIntervalSince(lastProgressPublish) >= 5 else { return false }
            lastProgressPublish = now
            return true
        }
        if publish { publishStatus() }
        Task { @MainActor in
            self.delegate?.batchDownload(id, received: totalBytesWritten, total: totalBytesExpectedToWrite)
        }
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        // The system deletes `location` when this returns: move it to staging now.
        let taskID = downloadTask.taskIdentifier
        let carried = downloadTask.taskDescription.flatMap { $0.data(using: .utf8) }
            .flatMap { try? JSONDecoder().decode(BatchDownloadJob.self, from: $0) }
        let name = "\(taskID)-\(UUID().uuidString).download"
        let dest = stagingFolder.appendingPathComponent(name)
        do { try FileManager.default.moveItem(at: location, to: dest) } catch {
            NSLog("Cabin batch: couldn't keep a finished download: \(error.localizedDescription)")
            return   // didCompleteWithError sees the job still running and fails it
        }
        let http = downloadTask.response as? HTTPURLResponse
        let staged = withLedger {
            $0.stage(taskID: taskID, fileName: name, statusCode: http?.statusCode ?? 200,
                     mimeType: http?.value(forHTTPHeaderField: "Content-Type"), recovered: carried)
        }
        if staged == nil { try? FileManager.default.removeItem(at: dest) }   // cancelled meanwhile
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        let taskID = task.taskIdentifier
        lock.withLock { _ = receivedByTask.removeValue(forKey: taskID) }
        if task.taskDescription == Self.discardMarker { return }
        if let error { log("task \(taskID) ended: \((error as NSError).domain) \((error as NSError).code)") }
        // A failed transfer (network drop, force-quit, out of space) can hand back resume data
        // for the bytes it got; the system keeps them until that data is used or discarded.
        let resumeData = (error as NSError?)?.userInfo[NSURLSessionDownloadTaskResumeData] as? Data
        if let job = snapshot.job(forTask: taskID) {
            // Still "running" = no file was staged: an error, or the move above failed.
            let resumed = lock.withLock { resumedTaskIDs.remove(taskID) != nil }
            let transient = (error.map(Self.isTransient) ?? false) || (resumed && error != nil)
            let failed = withLedger({ $0.finish(taskID: taskID, transient: transient) })
            if let resumeData {
                // Retrying: carry on from those bytes. Given up: let the system free them.
                if failed == nil { try? resumeData.write(to: Self.resumeFile(job.id, in: stagingFolder)) }
                else { discardResumeData(resumeData) }
            }
            if let failed {
                recordFailures([failed.id])
                let err = error ?? URLError(.cannotCreateFile)
                NSLog("Cabin batch: download failed: \(logSafe(err))")
                Task { @MainActor in self.delegate?.batchDownloadFailed(failed, error: err) }
            }
        } else if let resumeData {
            discardResumeData(resumeData)   // a task we no longer track (cancelled meanwhile)
        }
        // Last of the batch → install it and resolve the next batch's links. While woken in the
        // background, `urlSessionDidFinishEvents` does this instead (and then tells the system).
        lock.lock(); let inEvents = eventsCompletion != nil; lock.unlock()
        if !inEvents && snapshot.runningTaskIDs.isEmpty { kick() } else if !inEvents { publishStatus() }
    }

    private func takeEventsCompletion() -> (() -> Void)? {
        lock.withLock { let c = eventsCompletion; eventsCompletion = nil; return c }
    }

    func urlSessionDidFinishEvents(forBackgroundURLSession session: URLSession) {
        log("background wake: session events delivered")
        kick { [weak self] in
            guard let self else { return }
            let done = self.takeEventsCompletion()
            await MainActor.run { done?() }
        }
    }
}

/// The batch-download Live Activity: starts with a batch (the app must be in the foreground to
/// start one), follows every album-level change — also from a background wake — and ends on
/// Done / Failed (left on the Lock Screen a while) or right away on Cancel. Found again after a
/// relaunch via `Activity.activities`.
@MainActor final class DownloadActivityController {
    static let shared = DownloadActivityController()
    private var last: DownloadActivityAttributes.ContentState?
    private var lastStatus: BackgroundDownloads.BatchStatus?
    /// ~60 px JPEG covers, by album (also on disk, so a background wake has them).
    private var covers: [UUID: Data] = [:]
    private var loadingCovers: Set<UUID> = []
    private let coverFolder: URL = {
        let dir = (FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                   ?? FileManager.default.temporaryDirectory)
            .appendingPathComponent("BatchDownloads/Covers", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }()

    private typealias LA = Activity<DownloadActivityAttributes>
    private var loggedDisabled = false
    /// Live Activities allowed for this app (Settings ▸ Cabin ▸ Live Activities).
    nonisolated static var enabled: Bool { ActivityAuthorizationInfo().areActivitiesEnabled }

    func apply(_ status: BackgroundDownloads.BatchStatus?) async {
        lastStatus = status
        guard let status else {
            // Cancelled or dismissed.
            last = nil
            await Self.endAll(nil, after: nil)
            return
        }
        var state = status.activityState
        if let id = status.currentID {
            state.cover = cover(for: id, url: status.currentArtwork)
        }
        // A bar driven by the time estimate goes stale when the estimate runs out.
        let stale = state.estimate.map { $0.upperBound.addingTimeInterval(120) }
        let content = ActivityContent(state: state, staleDate: stale)
        if Self.hasLive {
            guard state != last else { return }
            last = state
            if status.phase.isFinal {
                await Self.endAll(content, after: Date().addingTimeInterval(15 * 60))
            } else {
                await Self.updateAll(content)
            }
        } else if !status.phase.isFinal {
            guard Self.enabled else {
                // Turned off in Settings ▸ Cabin (or "Don't Allow" on the Lock Screen prompt): the
                // card says so and offers Settings; log once per batch state.
                if !loggedDisabled { loggedDisabled = true; BackgroundDownloads.shared.log("Live Activity skipped: Live Activities are off for this app") }
                return
            }
            loggedDisabled = false
            do {
                let a = try LA.request(attributes: DownloadActivityAttributes(title: status.isTrip ? "Trip" : "Downloads"),
                                       content: content, pushType: nil)
                last = state
                BackgroundDownloads.shared.log("Live Activity started (\(status.phase.rawValue), \(status.done)/\(status.total)) \(a.id.prefix(8))")
            } catch {
                // Not allowed from the background; the next foreground update starts it.
                BackgroundDownloads.shared.log("Live Activity not started: \(error.localizedDescription)")
            }
        }
    }

    /// The thumbnail if we have it; otherwise start making it (from the artwork cache or the
    /// network) and apply again when it's ready.
    private func cover(for id: UUID, url: URL?) -> Data? {
        if let d = covers[id] { return d }
        let file = coverFolder.appendingPathComponent("\(id.uuidString).jpg")
        if let d = try? Data(contentsOf: file) { covers[id] = d; return d }
        guard let url, loadingCovers.insert(id).inserted else { return nil }
        Task {
            defer { loadingCovers.remove(id) }
            guard let image = await ArtworkCache.remote(url, maxPixel: 180),
                  let data = Self.thumbnail(image) else { return }
            covers[id] = data
            try? data.write(to: file, options: .atomic)
            if lastStatus?.currentID == id { await apply(lastStatus) }
        }
        return nil
    }

    /// A 60 × 60 JPEG under ~1.9 KB (it rides in the activity's 4 KB state, base64-encoded).
    private static func thumbnail(_ image: UIImage) -> Data? {
        let side: CGFloat = 60
        let format = UIGraphicsImageRendererFormat.default()
        format.scale = 1
        let small = UIGraphicsImageRenderer(size: CGSize(width: side, height: side), format: format).image { _ in
            let s = image.size
            let scale = max(side / max(s.width, 1), side / max(s.height, 1))
            let w = s.width * scale, h = s.height * scale
            image.draw(in: CGRect(x: (side - w) / 2, y: (side - h) / 2, width: w, height: h))
        }
        for q in [0.6, 0.45, 0.3, 0.2] as [CGFloat] {
            if let d = small.jpegData(compressionQuality: q), d.count <= 1_900 { return d }
        }
        return nil
    }

    // Activity isn't Sendable: touch it only inside these nonisolated helpers.
    nonisolated private static func isLive(_ a: LA) -> Bool {
        a.activityState != .ended && a.activityState != .dismissed
    }
    nonisolated private static var hasLive: Bool { LA.activities.contains(where: isLive) }
    /// For the log: Live Activities still showing (re-attached after a relaunch).
    nonisolated static var liveCount: Int { LA.activities.filter(isLive).count }
    nonisolated private static func updateAll(_ content: ActivityContent<DownloadActivityAttributes.ContentState>) async {
        for a in LA.activities where isLive(a) { await a.update(content) }
    }
    nonisolated private static func endAll(_ content: ActivityContent<DownloadActivityAttributes.ContentState>?,
                                           after date: Date?) async {
        for a in LA.activities { await a.end(content, dismissalPolicy: date.map { .after($0) } ?? .immediate) }
    }
}

/// The system alerts before a batch download: not enough space (download the ones that fit),
/// and on cellular (download now, or wait for Wi-Fi). Attach to any screen that starts a batch
/// (`AppState.requestBatchDownload`); single-album downloads keep their own cellular prompt.
struct BatchDownloadPrompts: ViewModifier {
    @EnvironmentObject private var state: AppState

    func body(content: Content) -> some View {
        let ask = state.batchAsk
        content.alert(ask.map(Self.title) ?? "", isPresented: Binding(
            get: { state.batchAsk != nil },
            set: { if !$0, state.batchAsk != nil { state.batchAsk = nil } }
        ), presenting: ask) { ask in
            switch ask.kind {
            case .noSpace:
                if ask.fitting > 0 {
                    Button("Download \(Self.albums(ask.fitting))") { state.answerBatchAsk(ask, download: true) }
                    Button("Cancel", role: .cancel) { state.answerBatchAsk(ask, download: false) }
                } else {
                    Button("OK", role: .cancel) { state.answerBatchAsk(ask, download: false) }
                }
            case .cellular:
                Button("Download") { state.answerBatchAsk(ask, download: true, allowCellular: true) }
                Button("Wait for Wi-Fi") { state.answerBatchAsk(ask, download: true, allowCellular: false) }
                Button("Cancel", role: .cancel) { state.answerBatchAsk(ask, download: false) }
            }
        } message: { ask in
            Text(Self.message(ask))
        }
    }

    private static func albums(_ n: Int) -> String { "\(n) Album\(n == 1 ? "" : "s")" }
    private static func size(_ bytes: Int64) -> String { ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file) }

    private static func title(_ ask: AppState.BatchDownloadAsk) -> String {
        switch ask.kind {
        case .noSpace: "Not Enough Space"
        case .cellular: "Download \(size(ask.bytes)) on cellular?"
        }
    }

    private static func message(_ ask: AppState.BatchDownloadAsk) -> String {
        let n = ask.albums.count
        switch ask.kind {
        case .noSpace:
            let need = "\(n) album\(n == 1 ? "" : "s") need about \(size(ask.bytes)), and \(size(ask.freeBytes)) is free."
            if ask.fitting > 0 {
                return need + " \(ask.fitting == 1 ? "One fits" : "\(ask.fitting) of them fit") now; download more after freeing up space."
            }
            return need + " To download even one, free up about \(size(ask.shortForOne)) more in Settings › General › iPhone Storage."
        case .cellular:
            return "\(n) album\(n == 1 ? "" : "s"). They keep downloading in the background."
        }
    }
}

extension View {
    /// The space and cellular alerts for batch downloads (see `BatchDownloadPrompts`).
    func batchDownloadPrompts() -> some View { modifier(BatchDownloadPrompts()) }
}
#endif
