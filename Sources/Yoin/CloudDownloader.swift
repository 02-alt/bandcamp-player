import CloudKit
import Foundation

/// Download side of imported-song sync (see `CloudSync` for the schema, `CloudUploader` for
/// the push side). Two-step by design so the user chooses what to receive:
///
///  1. `fetchCatalog()` lists what's available in iCloud using METADATA ONLY — no audio is
///     downloaded, so listing is cheap.
///  2. `download(id:writingFilesTo:)` fetches one chosen album's audio and writes it to disk.
///
/// Portable (CloudKit + Foundation only, no AppKit/UIKit) so the iOS target reuses this file
/// verbatim; macOS keeps it dormant (uploader only) but compile-checks it.
actor CloudDownloader {
    static let shared = CloudDownloader()

    private let container = CKContainer(identifier: CloudSync.containerID)
    private var database: CKDatabase { container.privateCloudDatabase }
    private let zoneID = CKRecordZone.ID(zoneName: CloudSync.zoneName, ownerName: CKCurrentUserDefaultName)

    private static let subscriptionID = "imported-albums-sub"

    // MARK: - Catalog (metadata only, no audio)

    /// List every imported album available in iCloud, WITHOUT downloading any audio. Reads a
    /// full snapshot each call (from a nil change token) so the catalog always reflects the
    /// current server state. Returns an empty list if the zone doesn't exist yet.
    func fetchCatalog() async throws -> (items: [CloudSync.CatalogItem], found: Int) {
        let collector = ChangeCollector()
        let config = CKFetchRecordZoneChangesOperation.ZoneConfiguration()
        config.previousServerChangeToken = nil          // full snapshot, not a delta
        config.desiredKeys = CloudSync.catalogKeys       // excludes the heavy `audio` assets

        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            let op = CKFetchRecordZoneChangesOperation(
                recordZoneIDs: [zoneID],
                configurationsByRecordZoneID: [zoneID: config])
            op.recordWasChangedBlock = { _, result in
                if case .success(let record) = result { collector.addRecord(record) }
            }
            op.fetchRecordZoneChangesResultBlock = { result in
                switch result {
                case .success:
                    cont.resume()
                case .failure(let error):
                    let code = (error as? CKError)?.code
                    if code == .zoneNotFound || code == .userDeletedZone {
                        cont.resume()          // nothing uploaded yet → empty catalog
                    } else {
                        cont.resume(throwing: error)
                    }
                }
            }
            database.add(op)
        }

        let records = collector.records
        return (records.compactMap { CloudSync.catalogItem(from: $0) }, records.count)
    }

    // MARK: - Download one chosen album (full, with audio)

    /// Fetch one album's full record (audio included) and write its files under
    /// `dir/<id>/`. Returns the rebuilt `Album` (id preserved) for the caller to merge.
    func download(id: UUID, writingFilesTo dir: URL) async throws -> Album {
        let recordID = CKRecord.ID(recordName: id.uuidString, zoneID: zoneID)
        let box = ChangeCollector()   // records arrive on CloudKit's queue via perRecordResultBlock
        let record: CKRecord = try await withCheckedThrowingContinuation { cont in
            let op = CKFetchRecordsOperation(recordIDs: [recordID])
            op.qualityOfService = .userInitiated
            op.perRecordResultBlock = { _, result in
                if case .success(let rec) = result { box.addRecord(rec) }
            }
            op.fetchRecordsResultBlock = { result in
                switch result {
                case .success:
                    if let rec = box.records.first { cont.resume(returning: rec) }
                    else { cont.resume(throwing: CloudSyncError.malformedRecord) }
                case .failure(let e):
                    cont.resume(throwing: e)
                }
            }
            database.add(op)
        }
        let albumDir = dir.appendingPathComponent(id.uuidString, isDirectory: true)
        return try CloudSync.album(from: record, writingFilesTo: albumDir)
    }

    // MARK: - Delete (free iCloud space once a song has been received)

    /// Remove an album's record (and its audio/cover assets) from iCloud. Called after the
    /// phone has successfully downloaded it, so iCloud only ever holds not-yet-received songs.
    /// Best-effort: a failure just leaves the record for the next cleanup sweep.
    func delete(id: UUID) async {
        let recordID = CKRecord.ID(recordName: id.uuidString, zoneID: zoneID)
        do {
            try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
                let op = CKModifyRecordsOperation(recordsToSave: nil, recordIDsToDelete: [recordID])
                op.modifyRecordsResultBlock = { result in
                    switch result { case .success: cont.resume(); case .failure(let e): cont.resume(throwing: e) }
                }
                database.add(op)
            }
        } catch {
            NSLog("CloudDownloader: delete failed for \(id): \(error.localizedDescription)")
        }
    }

    // MARK: - Push subscription

    /// Register a silent-push subscription so the phone is woken when the Mac uploads. Call
    /// once; iOS also needs the remote-notification background mode + the app delegate below.
    func ensureSubscription() async {
        let sub = CKDatabaseSubscription(subscriptionID: Self.subscriptionID)
        let info = CKSubscription.NotificationInfo()
        info.shouldSendContentAvailable = true   // silent push, no alert
        sub.notificationInfo = info
        do {
            try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
                let op = CKModifySubscriptionsOperation(subscriptionsToSave: [sub], subscriptionIDsToDelete: nil)
                op.modifySubscriptionsResultBlock = { result in
                    switch result { case .success: cont.resume(); case .failure(let e): cont.resume(throwing: e) }
                }
                database.add(op)
            }
        } catch {
            NSLog("CloudDownloader: subscription failed: \(error.localizedDescription)")
        }
    }
}

/// Thread-safe sink for the fetch operation's per-record callbacks (which fire on CloudKit's
/// own queue). Read only after the operation completes, when no more mutations occur.
private final class ChangeCollector: @unchecked Sendable {
    private let lock = NSLock()
    private var _records: [CKRecord] = []

    func addRecord(_ r: CKRecord) { lock.lock(); _records.append(r); lock.unlock() }
    var records: [CKRecord] { lock.lock(); defer { lock.unlock() }; return _records }
}

#if os(iOS)
import UIKit

extension Notification.Name {
    /// Posted when a CloudKit push (or launch) says the library may have changed; AppState
    /// observes it and refreshes the catalog.
    static let cloudSyncShouldPull = Notification.Name("cloudSyncShouldPull")
}

/// Minimal app delegate, registered via `UIApplicationDelegateAdaptor` on the iOS app:
/// - turns CloudKit silent pushes into a catalog refresh (only registers for push when sync is
///   enabled; the actual fetch is done by `AppState` off the posted notification);
/// - reconnects the background download session at launch and hands it the system's
///   background-events wake-ups (`BackgroundDownloads`).
final class CloudPushDelegate: NSObject, UIApplicationDelegate {
    func application(_ application: UIApplication,
                     didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        if CloudUploader.isEnabled { application.registerForRemoteNotifications() }
        // Recreate the batch-download session now, so tasks that ran while Cabin was away
        // report in, and finish installing anything that's staged.
        BackgroundDownloads.shared.activate()
        return true
    }

    /// The system woke (or relaunched) Cabin because batch downloads finished in the background.
    func application(_ application: UIApplication, handleEventsForBackgroundURLSession identifier: String,
                     completionHandler: @escaping () -> Void) {
        BackgroundDownloads.shared.handleEvents(forSession: identifier, completion: completionHandler)
    }

    func application(_ application: UIApplication,
                     didReceiveRemoteNotification userInfo: [AnyHashable: Any],
                     fetchCompletionHandler completionHandler: @escaping (UIBackgroundFetchResult) -> Void) {
        NotificationCenter.default.post(name: .cloudSyncShouldPull, object: nil)
        completionHandler(.newData)
    }
}
#endif
