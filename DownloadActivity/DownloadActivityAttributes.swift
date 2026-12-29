import ActivityKit
import Foundation

// Shared by the app and the DownloadActivity widget extension (compiled into both targets).

/// Where a batch download stands. One source for the words and symbols the progress card and
/// the Live Activity show.
enum DownloadPhase: String, Codable, Hashable, Sendable {
    case downloading, waitingForWiFi, waitingForNetwork, paused, noSpace, done, failed

    /// The state line. `failed` = albums that couldn't download.
    func title(failed: Int) -> String {
        switch self {
        case .downloading: failed > 0 ? "Downloading · \(failed) failed" : "Downloading"
        case .waitingForWiFi: "Waiting for Wi-Fi"
        case .waitingForNetwork: "Waiting for a connection"
        case .paused: "Paused"
        case .noSpace: "Not enough space"
        case .done: "Done"
        case .failed: "Failed (\(failed))"
        }
    }

    var symbol: String {
        switch self {
        case .downloading: "arrow.down.circle"
        case .waitingForWiFi: "wifi"
        case .waitingForNetwork: "wifi.slash"
        case .paused: "pause.circle"
        case .noSpace: "externaldrive.badge.exclamationmark"
        case .done: "checkmark.circle"
        case .failed: "exclamationmark.circle"
        }
    }

    /// Finished: nothing left to do but dismiss.
    var isFinal: Bool { self == .done || self == .failed }
}

/// The batch-download Live Activity (Lock Screen + Dynamic Island).
struct DownloadActivityAttributes: ActivityAttributes {
    struct ContentState: Codable, Hashable, Sendable {
        var phase: DownloadPhase
        /// Albums saved / in the batch / that failed.
        var done: Int
        var total: Int
        var failed: Int
        /// The album downloading now.
        var currentTitle: String?
        var currentArtist: String?

        var fraction: Double { total > 0 ? min(1, Double(done) / Double(total)) : 0 }
        var countText: String { "\(done) of \(total) album\(total == 1 ? "" : "s")" }
    }

    /// "Downloads" or "Trip".
    var title: String
}

enum DownloadActivityLink {
    /// Tapping the Live Activity opens Settings ▸ Downloads.
    static let url = URL(string: "cabin://downloads")!
}
