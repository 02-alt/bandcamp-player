import AppKit
import SwiftUI
import CabinCore
import Foundation
import UserNotifications

/// Albums going out to one iPhone, from the server's file events. The iPhone fetches an album
/// file by file (a new connection per album), so a batch is everything one device pulls until
/// nothing has been in flight for `TransferHost.batchQuietPeriod`.
struct TransferBatch: Equatable, Identifiable {
    var id: UUID { deviceID }
    let deviceID: UUID
    var deviceName: String
    /// Albums in the order their first file started.
    private(set) var albums: [UUID] = []
    private(set) var filesDone: [UUID: Int] = [:]
    private(set) var filesFailed: [UUID: Int] = [:]
    /// Files in flight, "album/index" → album.
    private(set) var inFlight: [String: UUID] = [:]

    init(device: TransferDevice?) {
        deviceID = device?.id ?? UUID(uuid: UUID_NULL)
        deviceName = device?.name ?? "iPhone"
    }

    var isIdle: Bool { inFlight.isEmpty }

    mutating func started(album: UUID, file index: Int) {
        if !albums.contains(album) { albums.append(album) }
        inFlight["\(album)/\(index)"] = album
    }

    mutating func finished(album: UUID, file index: Int, completed: Bool) {
        guard inFlight.removeValue(forKey: "\(album)/\(index)") != nil else { return }
        if completed { filesDone[album, default: 0] += 1 } else { filesFailed[album, default: 0] += 1 }
    }

    func isSending(_ album: UUID) -> Bool { inFlight.values.contains(album) }
    func done(_ album: UUID) -> Int { filesDone[album] ?? 0 }

    /// Albums that arrived whole in this batch: at least one file went out, none failed, none
    /// still going. (Files the iPhone already had from an earlier try aren't asked for again.)
    var sentAlbums: [UUID] {
        albums.filter { done($0) > 0 && (filesFailed[$0] ?? 0) == 0 && !isSending($0) }
    }

    /// "Sent “Title” to iPhone" / "Sent 3 albums to iPhone".
    static func summary(titles: [String], device: String) -> String {
        titles.count == 1 ? "Sent \u{201C}\(titles[0])\u{201D} to \(device)" : "Sent \(titles.count) albums to \(device)"
    }
}

/// The "Sent to iPhone" moment: a notice with the covers in Cabin's window and, when Cabin isn't
/// the active app (in the menu bar, or behind other windows), a system notification.
@MainActor
enum TransferNotifier {
    /// Ask once, when sharing is turned on, so the first send doesn't prompt mid-transfer.
    static func requestAuthorization() {
        guard Bundle.main.bundleIdentifier != nil else { return }   // `swift test` has no app bundle
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert]) { _, _ in }
    }

    static func announce(_ albums: [Album], to device: String, state: AppState?) {
        guard !albums.isEmpty else { return }
        let message = TransferBatch.summary(titles: albums.map(\.title), device: device)
        state?.showNotice(message, albums: albums.map(\.id))
        if !NSApp.isActive { post(message, albums: albums) }
    }

    private static func post(_ message: String, albums: [Album]) {
        guard Bundle.main.bundleIdentifier != nil else { return }
        let content = UNMutableNotificationContent()
        content.title = message
        content.body = albums.count == 1 ? albums[0].artist
            : albums.prefix(3).map(\.title).joined(separator: ", ") + (albums.count > 3 ? "\u{2026}" : "")
        if let art = albums.first(where: { $0.artworkData != nil })?.artworkData,
           let attachment = coverAttachment(art) {
            content.attachments = [attachment]
        }
        let request = UNNotificationRequest(identifier: "transfer.sent.\(UUID().uuidString)", content: content, trigger: nil)
        UNUserNotificationCenter.current().add(request)
    }

    /// The system moves the file into its own store, so it's written to a fresh temp file.
    private static func coverAttachment(_ data: Data) -> UNNotificationAttachment? {
        let ext = data.starts(with: [0x89, 0x50, 0x4E, 0x47]) ? "png" : "jpg"
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("cabin-sent-\(UUID().uuidString).\(ext)")
        guard (try? data.write(to: url)) != nil else { return nil }
        return try? UNNotificationAttachment(identifier: "cover", url: url)
    }
}

/// Up to three covers, fanned like a little stack, at the leading edge of a notice.
struct NoticeCovers: View {
    let albums: [Album]

    var body: some View {
        if !albums.isEmpty {
            ZStack {
                ForEach(Array(albums.enumerated().reversed()), id: \.element.id) { i, a in
                    AlbumArt(album: a, corner: 3)
                        .frame(width: 26, height: 26)
                        .shadow(color: .black.opacity(0.25), radius: 2, y: 1)
                        .rotationEffect(.degrees(Double(i) * -7), anchor: .bottom)
                        .offset(x: CGFloat(i) * 7)
                }
            }
            .frame(width: 26 + CGFloat(albums.count - 1) * 7, height: 26, alignment: .leading)
            .accessibilityHidden(true)
        }
    }
}

/// Settings › iPhone while an iPhone pulls albums: one row per album with its cover and how
/// many of its songs have gone out.
struct TransferBatchRows: View {
    let batch: TransferBatch
    let album: (UUID) -> Album?
    let fileCount: (UUID) -> Int
    @Environment(\.palette) private var p

    var body: some View {
        VStack(alignment: .leading, spacing: Space.s2) {
            Text("Sending to \(batch.deviceName)")
                .font(.uiSubheadline.weight(.semibold)).foregroundStyle(p.muted)
            ForEach(batch.albums, id: \.self) { id in
                if let a = album(id) { row(a) }
            }
        }
        .accessibilityElement(children: .contain)
    }

    private func row(_ album: Album) -> some View {
        let total = max(fileCount(album.id), 1)
        let done = min(batch.done(album.id), total)
        let sending = batch.isSending(album.id)
        return HStack(spacing: Space.s3) {
            AlbumArt(album: album, corner: 3).frame(width: 32, height: 32)
            VStack(alignment: .leading, spacing: 3) {
                Text(album.title).font(.system(size: 13, weight: .medium)).foregroundStyle(p.text).lineLimit(1)
                ProgressView(value: Double(done), total: Double(total))
                    .progressViewStyle(.linear)
                    .tint(p.text)
                    .controlSize(.small)
            }
            Text(sending || done < total ? "\(done) of \(total)" : "Sent")
                .font(.uiSubheadline).monospacedDigit().foregroundStyle(p.muted2)
                .frame(minWidth: 52, alignment: .trailing)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(album.title)
        .accessibilityValue(done >= total && !sending ? "Sent" : "\(done) of \(total) songs sent")
    }
}
