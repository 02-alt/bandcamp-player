#if os(iOS)
import Foundation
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
            if !lost.isEmpty { NSLog("Cabin batch: \(lost.count) download(s) resumed after relaunch") }
            self.kick()
        }
    }

    /// From `application(_:handleEventsForBackgroundURLSession:completionHandler:)`.
    func handleEvents(forSession identifier: String, completion: @escaping () -> Void) {
        guard identifier == Self.sessionIdentifier else { completion(); return }
        lock.lock(); eventsCompletion = completion; lock.unlock()
    }

    /// Start or continue: install what's staged, then start the next batch if none is running.
    /// Safe to call any time (foreground, network back, after enqueue).
    func kick(then done: (@Sendable () async -> Void)? = nil) {
        serially { [weak self] in
            guard let self else { return }
            await self.installStaged()
            await self.startNextBatchIfIdle()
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
    func enqueue(_ jobs: [BatchDownloadJob]) -> [BatchDownloadJob] {
        let added = withLedger { $0.enqueue(jobs) }
        if !added.isEmpty { kick() }
        return added
    }

    /// Drop albums from the queue, cancel their transfers and delete their staged files.
    func cancel(_ albumIDs: Set<UUID>) {
        guard !albumIDs.isEmpty else { return }
        let out = withLedger { $0.cancel(albumIDs) }
        for f in out.stagedFiles { try? FileManager.default.removeItem(at: stagingFolder.appendingPathComponent(f)) }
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
        guard snapshot.runningTaskIDs.isEmpty else { return }
        let batch = withLedger { $0.nextBatch(size: Self.batchSize) }
        guard !batch.isEmpty else { await notifyChanged(); return }
        guard let identity = Keychain.get(account: "identity") else {
            // Not signed in (or the keychain is locked): keep the queue for later.
            withLedger { l in for j in batch.reversed() { l.requeue(j) } }
            return
        }
        let client = BandcampClient(identity: identity)
        var waiting: [BatchDownloadJob] = []
        for (i, job) in batch.enumerated() {
            do {
                // Resolved now, right before the task starts: Bandcamp's file links expire.
                let resolved = try await client.resolveDownloadURL(pageURL: job.pageURL)
                let task = session.downloadTask(with: request(for: resolved.url, job: job, client: client))
                task.taskDescription = (try? JSONEncoder().encode(job)).flatMap { String(data: $0, encoding: .utf8) }
                if let bytes = resolved.bytes ?? job.expectedBytes { task.countOfBytesClientExpectsToReceive = bytes }
                withLedger { $0.start(job, taskID: task.taskIdentifier) }
                task.resume()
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
                await MainActor.run {
                    for j in dropped { self.delegate?.batchDownloadFailed(j, error: BandcampError.notAuthenticated) }
                    self.delegate?.batchDownloadsNeedSignIn()
                }
                return
            } catch where Self.isTransient(error) {
                waiting.append(job)   // offline right now: try again when we're back
            } catch {
                NSLog("Cabin batch: couldn't resolve a download link: \(logSafe(error))")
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

    private func notifyChanged() async {
        await MainActor.run { self.delegate?.batchDownloadsChanged() }
    }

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
                installedAny = true
            } catch {
                var job = s.job
                job.attempts += 1
                let retry = [403, 410, 500, 502, 503, 504].contains(s.statusCode) && job.attempts < DownloadLedger.maxAttempts
                withLedger { l in
                    l.unstage(albumID: job.id, installed: nil)
                    if retry { l.requeue(job) }
                }
                if !retry {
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
        if snapshot.job(forTask: taskID) != nil {
            // Still "running" = no file was staged: an error, or the move above failed.
            let transient = error.map(Self.isTransient) ?? false
            if let failed = withLedger({ $0.finish(taskID: taskID, transient: transient) }) {
                let err = error ?? URLError(.cannotCreateFile)
                NSLog("Cabin batch: download failed: \(logSafe(err))")
                Task { @MainActor in self.delegate?.batchDownloadFailed(failed, error: err) }
            }
        }
        // Last of the batch → install it and resolve the next batch's links. While woken in the
        // background, `urlSessionDidFinishEvents` does this instead (and then tells the system).
        lock.lock(); let inEvents = eventsCompletion != nil; lock.unlock()
        if !inEvents && snapshot.runningTaskIDs.isEmpty { kick() }
    }

    private func takeEventsCompletion() -> (() -> Void)? {
        lock.withLock { let c = eventsCompletion; eventsCompletion = nil; return c }
    }

    func urlSessionDidFinishEvents(forBackgroundURLSession session: URLSession) {
        kick { [weak self] in
            guard let self else { return }
            let done = self.takeEventsCompletion()
            await MainActor.run { done?() }
        }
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
            let need = "\(n) album\(n == 1 ? "" : "s") need about \(size(ask.bytes)); \(size(ask.freeBytes)) is free."
            return ask.fitting > 0 ? need + " \(ask.fitting) of them fit." : need + " Free up some space and try again."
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
