import Foundation
import CabinCore

// The listening-stats iCloud sync lives in CabinCore (shared with the iPhone); the app supplies
// its container and play log.

extension StatsSync {
    /// The app's one sync instance, over the local play log, in the shared iCloud container.
    static let shared = StatsSync(containerID: CloudSync.containerID, history: HistoryLog(),
                                  isAvailable: { CloudSync.isAvailable })
}

/// `HistoryStore` as StatsSync sees it.
private struct HistoryLog: StatsSyncHistory {
    func load() -> [PlayEvent] { HistoryStore.load() }
    func replaceRemote(device: String, day: String, with events: [PlayEvent]) {
        HistoryStore.replaceRemote(device: device, day: day, with: events)
    }
}
