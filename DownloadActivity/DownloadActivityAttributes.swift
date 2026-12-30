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
        /// Bytes still to fetch for the whole batch (0 = unknown).
        var bytesLeft: Int64 = 0
        /// Overall progress by bytes when sizes are known, else by albums.
        var progress: Double = 0
        /// While downloading at a measured rate: when the batch started / should finish at that
        /// rate. The bar then moves on its own between updates (the app is suspended while
        /// locked, so it can only update when an album finishes). Nil = show `progress` as is.
        var estimateStart: Date?
        var estimateEnd: Date?
        /// The current album's cover, a ~60 px JPEG (kept under ~2 KB: the whole state must stay
        /// under ActivityKit's 4 KB).
        var cover: Data?
        /// Held for space: how much more the next album needs.
        var spaceShortBy: Int64?
        /// A Trip Mix: "3.2 of 7 hours saved" instead of the album count.
        var hoursText: String? = nil

        var fraction: Double { max(0, min(1, progress)) }
        var countText: String { hoursText ?? "\(done) of \(total) album\(total == 1 ? "" : "s")" }
        /// "1 of 3 albums · 240 MB left".
        var detailText: String {
            if phase == .noSpace, let short = spaceShortBy, short > 0 {
                return "\(countText) · needs \(ByteCountFormatter.string(fromByteCount: short, countStyle: .file)) more"
            }
            guard bytesLeft > 0, !phase.isFinal else { return countText }
            return "\(countText) · \(ByteCountFormatter.string(fromByteCount: bytesLeft, countStyle: .file)) left"
        }
        var estimate: ClosedRange<Date>? {
            guard phase == .downloading, let s = estimateStart, let e = estimateEnd, s < e else { return nil }
            return s...e
        }
    }

    /// "Downloads" or "Trip".
    var title: String
}

enum DownloadActivityLink {
    /// Tapping the Live Activity opens Settings ▸ Downloads.
    static let url = URL(string: "cabin://downloads")!
}
