#if os(iOS)
import CabinCore
import Foundation

/// "Send to iPhone" from the Mac, received here. While Cabin is in front and a trusted Mac is on
/// Bonjour, one push connection stays open to it (`subscribe()`); offers come in on it, are taken
/// when there's room, and each album downloads like an "On your Mac" pull — its own connection,
/// the Mac's format choice, the same matcher and merge — then the same "Received" moment.
@MainActor
final class MacPush: ObservableObject {
    static let shared = MacPush()

    /// An offer coming in right now, for the "Receiving from Mac…" banner.
    struct Receiving: Equatable {
        let offerID: UUID
        let macName: String
        /// Albums to fetch (the ones already here don't count).
        let albumCount: Int
        /// Albums finished so far, arrived or not.
        var finished = 0
        var currentTitle: String?
        /// Bytes over the whole offer; `total` starts as the estimate.
        var received: Int64 = 0
        var total: Int64
        /// The person tapped Stop; the album in flight is stopping.
        var stopping = false

        var fraction: Double { total > 0 ? min(1, Double(received) / Double(total)) : 0 }
        /// 1-based position of the album in flight.
        var position: Int { min(albumCount, finished + 1) }
    }
    @Published private(set) var receiving: Receiving?

    private let service: any MacLibraryService
    /// The push connection's loop, per Mac (one at a time: the first trusted Mac found).
    private var subscription: (mac: UUID, task: Task<Void, Never>)?
    private var channel: (any MacPushChannel)?
    /// Macs whose Cabin can't push (seen this launch): no push connection to them.
    private var unsupported: Set<UUID> = []
    private var run: (offerID: UUID, task: Task<Void, Never>)?
    /// Albums of the current offer with their final state sent: a late `.receiving` never follows.
    private var finalized: Set<UUID> = []

    private init(service: any MacLibraryService = MacLibraryServices.current) {
        self.service = service
    }

    private var state: AppState? { MacDownloads.shared.state }

    // MARK: Subscription

    /// Keep a push connection to the first trusted Mac in `macs` (Bonjour's current list; empty
    /// when Cabin left the screen or "On your Mac" is off). Safe to call on every change.
    func sync(macs: [NearbyMac]) {
        let target = macs.first { !unsupported.contains($0.id) && service.isTrusted($0) }
        if let sub = subscription, sub.mac == target?.id { return }
        endSubscription()
        guard let target else { return }
        let task = Task { @MainActor [weak self] in
            guard let self else { return }
            await self.subscribeLoop(target)
        }
        subscription = (target.id, task)
    }

    private func endSubscription() {
        if let run {
            // Cabin left the screen mid-offer: say so, keep what arrived.
            let id = run.offerID
            if let channel { Task { try? await channel.cancelPush(id) } }
            run.task.cancel()
        }
        subscription?.task.cancel()
        subscription = nil
        channel?.close()
        channel = nil
    }

    /// Connect, subscribe, listen; when the connection drops, again (backing off) until cancelled.
    private func subscribeLoop(_ mac: NearbyMac) async {
        var backoff = 1.0
        while !Task.isCancelled {
            do {
                let c = try await service.subscribe(to: mac)
                guard !Task.isCancelled else { c.close(); return }
                channel = c
                backoff = 1
                try await listen(on: c, from: mac)
            } catch MacTransferError.pushUnsupported {
                TransferLog.info("\(mac.name) can't push: no push connection")
                unsupported.insert(mac.id)
                if subscription?.mac == mac.id { subscription = nil }
                return
            } catch MacTransferError.notTrusted {
                // Pairing again (On your Mac's code sheet) starts a new one.
                if subscription?.mac == mac.id { subscription = nil }
                return
            } catch {
                TransferLog.info("push connection to \(mac.name) ended: \(error.localizedDescription)")
            }
            channel?.close()
            channel = nil
            guard !Task.isCancelled else { return }
            try? await Task.sleep(for: .seconds(backoff))
            backoff = min(backoff * 2, 30)
        }
    }

    private func listen(on channel: any MacPushChannel, from mac: NearbyMac) async throws {
        while true {
            switch try await channel.nextPush() {
            case .offer(let offer):
                await take(offer, from: mac, on: channel)
            case .cancelled(let id):
                guard let run, run.offerID == id else { continue }
                TransferLog.info("the Mac stopped offer \(id)")
                run.task.cancel()
            }
        }
    }

    // MARK: Offers

    private func take(_ offer: PushOffer, from mac: NearbyMac, on channel: any MacPushChannel) async {
        guard run == nil else {
            try? await channel.reply(PushReply(offerID: offer.id, accepted: false, message: PushPlan.busyMessage))
            return
        }
        guard let state else {
            try? await channel.reply(PushReply(offerID: offer.id, accepted: false, message: "Cabin isn’t ready on iPhone"))
            return
        }
        let receipts = TransferReceipts.all()
        let plan = PushPlan(offer, local: state.albums.map {
            LocalAlbumRef(id: $0.id, dedupeKey: $0.dedupeKey, hasFiles: $0.hasLocalFiles || $0.url != nil,
                          receivedContentHash: receipts[$0.id])
        })
        let needed = plan.bytesNeeded(options: offer.options)
        guard PushPlan.fits(needed, available: Self.availableSpace()) else {
            TransferLog.info("offer \(offer.id) refused: needs \(needed) bytes")
            try? await channel.reply(PushReply(offerID: offer.id, accepted: false, message: PushPlan.noSpaceMessage))
            return
        }
        try? await channel.reply(PushReply(offerID: offer.id, accepted: true))
        TransferLog.info("offer \(offer.id) accepted: \(offer.albums.count) albums, \(offer.playlists.count) playlists, ~\(needed) bytes")

        let fetchCount = plan.items.filter { if case .fetch = $0.action { true } else { false } }.count
        receiving = Receiving(offerID: offer.id, macName: offer.from.name.isEmpty ? mac.name : offer.from.name,
                              albumCount: fetchCount, total: needed)
        let task = Task { @MainActor [weak self] in
            guard let self else { return }
            await self.receive(offer, plan: plan, from: mac)
        }
        run = (offer.id, task)
    }

    /// The person tapped Stop: tell the Mac, stop the rest, keep what arrived.
    func stop() {
        guard let run, receiving?.stopping == false else { return }
        receiving?.stopping = true
        let id = run.offerID
        if let channel { Task { try? await channel.cancelPush(id) } }
        run.task.cancel()
    }

    private func receive(_ offer: PushOffer, plan: PushPlan, from mac: NearbyMac) async {
        var landed: [UUID: UUID] = [:]   // offered album → the phone's album
        var added: [UUID] = []
        var facts: [UUID: ReceivedFacts] = [:]
        var doneBytes: Int64 = 0
        finalized = []

        albums: for item in plan.items {
            if Task.isCancelled { break albums }
            let entry = item.entry
            switch item.action {
            case .skip(let local):
                landed[entry.id] = local
                await report(PushProgress(offerID: offer.id, albumID: entry.id, state: .alreadyOnDevice))
            case .unavailable:
                await report(PushProgress(offerID: offer.id, albumID: entry.id, state: .failed,
                                          message: "This album has no files on the Mac"))
            case .fetch(let target, let replacing):
                receiving?.currentTitle = entry.title
                let estimate = AlbumFetch.expectedBytes(of: entry, options: offer.options)
                let toMac = PushReportThrottle(interval: 1)
                let toUI = PushReportThrottle(interval: 0.1)
                let base = doneBytes
                do {
                    let download = try await service.download(entry, options: offer.options, from: mac,
                                                              into: MacDownloads.staging(for: entry.id)) { [weak self] got, total in
                        let mac = toMac.shouldReport(), ui = toUI.shouldReport()
                        guard mac || ui else { return }
                        Task { @MainActor [weak self] in
                            guard let self else { return }
                            if ui { self.progress(offer.id, done: base + got) }
                            if mac, !self.finalized.contains(entry.id) {
                                await self.report(PushProgress(offerID: offer.id, albumID: entry.id, state: .receiving,
                                                               received: got, total: max(total, got)))
                            }
                        }
                    }
                    // Stopped just as it finished: it arrived, so it stays.
                    let bytes = Self.bytes(of: download)
                    let local = try MacDownloads.shared.install(download, target: target, replacing: replacing)
                    if let local {
                        landed[entry.id] = local
                        if !added.contains(local) { added.append(local) }
                        if let album = state?.albums.first(where: { $0.id == local }) {
                            facts[local] = ReceivedFacts.read(album, bytes: bytes)
                        }
                    } else if let target {
                        landed[entry.id] = target   // it was here with its files after all
                    }
                    doneBytes += bytes
                    receiving?.total += bytes - estimate   // the real size replaces the estimate
                    finalized.insert(entry.id)
                    await report(PushProgress(offerID: offer.id, albumID: entry.id, state: .received,
                                              received: bytes, total: bytes))
                } catch {
                    // Stopped (either side): no final state for the album in flight; its partials
                    // stay in staging for a later attempt.
                    if Task.isCancelled { break albums }
                    TransferLog.error("push \(entry.title) failed: \(String(reflecting: error))")
                    doneBytes = base + estimate
                    finalized.insert(entry.id)
                    await report(PushProgress(offerID: offer.id, albumID: entry.id, state: .failed,
                                              message: error.localizedDescription))
                }
                receiving?.finished += 1
                receiving?.received = doneBytes
            }
        }

        if let state { Self.recreate(offer.playlists, landed: landed, in: state) }
        if !added.isEmpty {
            MacDownloads.shared.received = ReceivedBatch(albumIDs: added, macName: receiving?.macName ?? mac.name, facts: facts)
        }
        receiving = nil
        if run?.offerID == offer.id { run = nil }
    }

    private func progress(_ offer: UUID, done: Int64) {
        guard let r = receiving, r.offerID == offer, !r.stopping else { return }
        receiving?.received = done
        // Converted sizes are estimates: never let the bar run past its end.
        if done > r.total { receiving?.total = done }
    }

    private func report(_ progress: PushProgress) async {
        guard let channel else { return }   // dropped: the Mac sees the connection end
        do { try await channel.report(progress) } catch {
            TransferLog.error("report failed: \(error.localizedDescription)")
        }
    }

    // MARK: Helpers

    /// Recreate the offered playlists and sets with their albums pointed at the phone's own. Only
    /// albums now on the phone stay; smart playlists are recomputed here from the phone's history.
    static func recreate(_ entries: [PlaylistEntry], landed: [UUID: UUID], in state: AppState) {
        let present = Set(state.albums.map(\.id))
        let remap = landed.filter { $0.key != $0.value }
        var changed = false
        for entry in entries where !entry.isSmart {
            guard var playlist = try? LibraryManifestBuilder.decodePlaylist(Playlist.self, from: entry, remap: remap) else {
                TransferLog.error("playlist \(entry.name) didn't decode")
                continue
            }
            playlist.tracks.removeAll { !present.contains($0.albumID) }
            playlist.albumRefs.removeAll { !present.contains($0.id) }
            guard !playlist.isEmpty else { continue }
            if let i = state.playlists.firstIndex(where: { $0.id == playlist.id }) {
                state.playlists[i] = playlist   // sent again: the Mac's version is the newer one
            } else {
                state.playlists.insert(playlist, at: 0)
            }
            changed = true
        }
        if changed { state.persistPlaylists() }
    }

    private static func bytes(of download: MacDownload) -> Int64 {
        let files = download.album.localTracks ?? download.album.url.map { [$0] } ?? []
        return files.reduce(0) { $0 + (AlbumFetch.size(of: $1) ?? 0) }
    }

    /// Free space for the library, as iOS counts it for something the person asked for.
    private static func availableSpace() -> Int64? {
        let home = URL(fileURLWithPath: NSHomeDirectory())
        return (try? home.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]))?
            .volumeAvailableCapacityForImportantUsage
    }
}
#endif
