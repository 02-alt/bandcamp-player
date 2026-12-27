import AppKit
import SwiftUI
import CabinCore
import Foundation
import UserNotifications

/// Albums going out to one iPhone, from the server's file events. The iPhone fetches an album
/// file by file (a new connection per album), so a batch is one pull session: everything one
/// device fetches until nothing has been in flight for `TransferHost.batchQuietPeriod`. A push
/// is fetched the same way, so both end in the same "Sent" moment.
struct TransferBatch: Equatable, Identifiable {
    var id: UUID { deviceID }
    let deviceID: UUID
    var deviceName: String
    /// Albums in the order their first file started.
    private(set) var albums: [UUID] = []
    /// Files that went out whole in this batch, per album.
    private(set) var delivered: [UUID: Set<Int>] = [:]
    /// Files that went out in an earlier batch the iPhone stopped partway (it resumes and only
    /// asks for the rest).
    private(set) var earlier: [UUID: Set<Int>] = [:]
    private(set) var filesFailed: [UUID: Int] = [:]
    /// Files in flight, "album/index" → album.
    private(set) var inFlight: [String: UUID] = [:]

    init(device: TransferDevice?, earlier: [UUID: Set<Int>] = [:]) {
        deviceID = device?.id ?? UUID(uuid: UUID_NULL)
        deviceName = device?.name ?? "iPhone"
        self.earlier = earlier
    }

    var isIdle: Bool { inFlight.isEmpty }

    mutating func started(album: UUID, file index: Int) {
        if !albums.contains(album) { albums.append(album) }
        inFlight["\(album)/\(index)"] = album
    }

    mutating func finished(album: UUID, file index: Int, completed: Bool) {
        guard inFlight.removeValue(forKey: "\(album)/\(index)") != nil else { return }
        if completed { delivered[album, default: []].insert(index) } else { filesFailed[album, default: 0] += 1 }
    }

    func isSending(_ album: UUID) -> Bool { inFlight.values.contains(album) }
    /// Files of `album` the iPhone has from this Mac, this batch and any it resumed.
    func done(_ album: UUID) -> Int { have(album).count }
    private func have(_ album: UUID) -> Set<Int> { delivered[album, default: []].union(earlier[album] ?? []) }

    private func isWhole(_ album: UUID, files: Int) -> Bool {
        files > 0 && have(album).isSuperset(of: 0..<files)
    }

    /// Albums the iPhone now has whole: every file has gone out (in this batch, or partly in one
    /// it resumed), at least one of them in this batch, and none still going. A file that failed
    /// and then came through on a retry counts; an album stopped between files doesn't.
    /// (Files the iPhone already had for another reason aren't asked for, so such an album
    /// never shows up here: nothing is announced that this pull didn't deliver.)
    func received(fileCount: (UUID) -> Int) -> [UUID] {
        albums.filter { a in
            !(delivered[a]?.isEmpty ?? true) && !isSending(a) && isWhole(a, files: fileCount(a))
        }
    }

    /// Albums partway there: some files went out, not all. The iPhone is between files (the Mac
    /// may be converting the next one), or it stopped; what went out is kept for a resume.
    func unfinished(fileCount: (UUID) -> Int) -> [UUID: Set<Int>] {
        var out: [UUID: Set<Int>] = [:]
        for a in Set(albums).union(earlier.keys) where !isWhole(a, files: fileCount(a)) {
            let got = have(a)
            if !got.isEmpty { out[a] = got }
        }
        return out
    }

    /// Whether one of this batch's own albums is partway (not one only carried in).
    func isPartway(fileCount: (UUID) -> Int) -> Bool {
        albums.contains { a in !isWhole(a, files: fileCount(a)) && !have(a).isEmpty }
    }

    /// "Sent “Title” to iPhone" / "Sent 3 albums to iPhone".
    static func summary(titles: [String], device: String) -> String {
        titles.count == 1 ? "Sent \u{201C}\(titles[0])\u{201D} to \(device)" : "Sent \(titles.count) albums to \(device)"
    }
}

/// The pull sessions of every iPhone, and what carries over between them; `TransferHost` runs
/// the timers. A session ends once it has been idle for its quiet period, and its end announces
/// the albums that arrived whole. Nothing is announced for a pull that failed or was stopped.
struct TransferPulls: Equatable {
    private(set) var batches: [TransferBatch] = []
    /// Per device: files of albums an earlier session left partway, for when the iPhone resumes.
    private var carried: [UUID: [UUID: Set<Int>]] = [:]

    /// Short: the iPhone imports an album and reconnects for the next one. Long: an album is
    /// partway, so the iPhone is between files (the Mac converting or hashing the next one) or
    /// it stopped; either way, wait before calling the session over.
    static let quietPeriod: Duration = .seconds(4)
    static let partwayQuietPeriod: Duration = .seconds(30)

    mutating func started(_ device: TransferDevice?, album: UUID, file: Int) {
        let key = TransferBatch(device: device).deviceID
        var batch = batches.first { $0.deviceID == key } ?? TransferBatch(device: device, earlier: carried[key] ?? [:])
        batch.started(album: album, file: file)
        put(batch)
    }

    /// The device's id when its batch went idle (time to start the quiet period).
    mutating func finished(_ device: TransferDevice?, album: UUID, file: Int, completed: Bool) -> UUID? {
        let key = TransferBatch(device: device).deviceID
        guard var batch = batches.first(where: { $0.deviceID == key }) else { return nil }
        batch.finished(album: album, file: file, completed: completed)
        put(batch)
        return batch.isIdle ? key : nil
    }

    /// How long an idle batch waits before it ends; nil when there's nothing to wait for.
    func quietPeriod(for device: UUID, fileCount: (UUID) -> Int) -> Duration? {
        guard let batch = batches.first(where: { $0.deviceID == device }), batch.isIdle else { return nil }
        return batch.isPartway(fileCount: fileCount) ? Self.partwayQuietPeriod : Self.quietPeriod
    }

    /// End an idle batch: the albums to announce (in the order they started; possibly none) and
    /// the device's name. Albums left partway are kept for a resume.
    mutating func close(_ device: UUID, fileCount: (UUID) -> Int) -> (device: String, albums: [UUID])? {
        guard let i = batches.firstIndex(where: { $0.deviceID == device }), batches[i].isIdle else { return nil }
        let batch = batches.remove(at: i)
        let left = batch.unfinished(fileCount: fileCount)
        carried[device] = left.isEmpty ? nil : left
        return (batch.deviceName, batch.received(fileCount: fileCount))
    }

    mutating func reset() { self = TransferPulls() }

    private mutating func put(_ batch: TransferBatch) {
        if let i = batches.firstIndex(where: { $0.deviceID == batch.deviceID }) { batches[i] = batch } else { batches.append(batch) }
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
