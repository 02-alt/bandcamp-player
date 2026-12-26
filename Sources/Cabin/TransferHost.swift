import Foundation
import Network
import Security
import CabinCore

/// The Mac side of the Wi-Fi transfer: while "Share library with iPhone" is on, a TLS-PSK
/// listener is advertised over Bonjour (`_cabin-sync._tcp`) and serves the library (manifest,
/// covers, ranged file chunks) to trusted iPhones. The protocol, trust and file plumbing live in
/// CabinCore (Transfer/); this owns the lifecycle and the app-side state.
@MainActor
final class TransferHost: ObservableObject {
    static let shared = TransferHost()

    /// UserDefaults key of the Settings › iPhone toggle.
    nonisolated static let enabledKey = "transfer.sharing"

    enum Status: Equatable {
        case off
        case starting
        case sharing(port: UInt16)
        case failed(String)
    }

    @Published private(set) var status: Status = .off
    /// iPhones connected right now.
    @Published private(set) var connected: [TransferDevice] = []
    /// What each iPhone is pulling right now (Settings › iPhone shows it; the end is announced).
    @Published private(set) var batches: [TransferBatch] = []
    /// A batch ends once nothing has been in flight this long (the iPhone opens a connection per
    /// album, so there's a short gap between albums).
    static let batchQuietPeriod: Duration = .seconds(2.5)
    private var batchClosers: [UUID: Task<Void, Never>] = [:]

    /// iPhones with Cabin open that can take a push right now (TransferPush.swift).
    @Published var pushTargets: [TransferDevice] = []
    /// The current "Send to iPhone" job, and whether its sheet is up.
    @Published var pushJob: PushJob?
    @Published var pushSheetOpen = false
    private(set) var server: TransferServer?

    /// UserDefaults key of Settings › iPhone › "Save space on iPhone".
    nonisolated static let saveSpaceKey = "transfer.saveSpace"

    /// What the iPhone asks for per file: WAV/AIFF → ALAC always (lossless, about half the size);
    /// with "Save space", lossless → AAC 256.
    nonisolated static var currentOptions: TransferOptions {
        TransferOptions(saveSpace: UserDefaults.standard.bool(forKey: saveSpaceKey), convertUncompressedToALAC: true)
    }
    var transferOptions: TransferOptions { Self.currentOptions }

    /// The pair-code sheet's state.
    enum Pairing: Equatable {
        case idle
        case waiting(code: String)
        case paired(TrustedDevice)
        case failed(String)
    }
    @Published private(set) var pairing: Pairing = .idle
    /// Devices paired with a code (Settings › iPhone lists them, with Remove).
    @Published private(set) var trustedDevices: [TrustedDevice] = []

    let trust: TransferTrust
    let hashes = FileHashCache(contentsOf: TransferPaths.hashCache)
    private(set) weak var state: AppState?
    private var listener: TransferListener?
    private var library: AppTransferLibrary?
    private var warmer: Task<Void, Never>?
    private let sleep = TransferSleepAssertion()
    /// Bumped on every (re)start so a late callback from an old listener is ignored.
    private var generation = 0
    private var pairListener: TransferListener?
    private var pairGeneration = 0
    private var pairFailures = 0
    /// The token of the sheet currently showing (see `beginPairingSheet`).
    private var sheetToken = 0

    /// The pair sheet appeared: start pairing and remember which sheet owns it.
    func beginPairingSheet() -> Int {
        sheetToken = startPairing()
        return sheetToken
    }
    /// A wrong code costs one handshake; after this many the code is replaced.
    static let maxPairFailures = 5
    /// A code on screen this long is replaced (the sheet may have been left open).
    static let pairCodeLifetime: Duration = .seconds(300)

    init(trust: TransferTrust = TransferHost.makeTrust()) {
        self.trust = trust
        trustedDevices = trust.pairing.trustedDevices()
    }

    // MARK: Menu bar / quitting

    /// UserDefaults key of "Keep sharing from the menu bar" (on by default).
    nonisolated static let keepInMenuBarKey = "transfer.keepInMenuBar"

    /// While sharing with "Keep sharing from the menu bar" on, closing the last window doesn't
    /// quit Cabin and the menu-bar item stays, so the iPhone can still reach the library.
    nonisolated static var keepsRunningInMenuBar: Bool {
        let d = UserDefaults.standard
        return d.bool(forKey: enabledKey) && (d.object(forKey: keepInMenuBarKey) as? Bool ?? true)
    }

    /// Whether this build can use same-account trust, and whether iCloud Keychain has the secret.
    var sameAccountAvailable: Bool { Self.hasSharedKeychain && !Self.usesMemoryTrust }
    nonisolated static let usesMemoryTrust = ProcessInfo.processInfo.environment["CABIN_TRANSFER_MEMORY"] == "1"
    var sameAccountReady: Bool { Self.hasSharedKeychain && trust.account.secret() != nil }

    // MARK: Pairing

    /// Show a fresh code and listen for an iPhone typing it (`_cabin-pair._tcp`, up only now).
    /// Returns a token for `cancelPairing(_:)`, so a sheet that goes away late can't cancel a
    /// newer pairing.
    @discardableResult
    func startPairing() -> Int {
        stopPairListener()
        pairGeneration += 1
        let gen = pairGeneration
        pairFailures = 0
        let me = device
        let code = ProcessInfo.processInfo.environment["CABIN_PAIR_CODE"].flatMap(PairingCode.normalize) ?? PairingCode.generate()
        let key = PairingCode.key(code: code, server: me.id)
        let store = trust.pairing
        pairing = .waiting(code: code)
        let txt = NWTXTRecord(["id": me.id.uuidString, "name": me.name, "v": String(transferProtocolVersion)])
        do {
            let l = try TransferListener(keys: [key], service: NWListener.Service(name: me.name, type: TransferTLS.pairingServiceType, txtRecord: txt))
            pairListener = l
            Task {
                do {
                    let port = try await l.start { [weak self] conn in
                        Task {
                            do {
                                try await conn.start()
                                let d = try await TransferPairing.accept(conn, code: key, me: me, store: store)
                                await self?.didPair(d, gen: gen)
                            } catch TransferConnectionError.handshakeFailed {
                                await self?.pairAttemptFailed(gen: gen)
                            } catch {}
                            conn.cancel()
                        }
                    }
                    self.writeQAInfo(pairPort: port.rawValue)
                } catch {
                    guard gen == self.pairGeneration else { return }
                    self.pairing = .failed(error.localizedDescription)
                }
            }
        } catch {
            pairing = .failed(error.localizedDescription)
        }
        Task {
            try? await Task.sleep(for: Self.pairCodeLifetime)
            guard gen == self.pairGeneration, case .waiting = self.pairing else { return }
            self.startPairing()
        }
        return gen
    }

    /// Close the sheet: stop listening for a code. With a token, only if no newer pairing
    /// started since (a replaced code keeps the same sheet, so tokens only grow).
    func cancelPairing(_ token: Int? = nil) {
        if let token, token < sheetToken { return }
        pairGeneration += 1
        stopPairListener()
        pairing = .idle
    }

    private func stopPairListener() {
        pairListener?.cancel()
        pairListener = nil
    }

    private func pairAttemptFailed(gen: Int) {
        guard gen == pairGeneration else { return }
        pairFailures += 1
        if pairFailures >= Self.maxPairFailures { startPairing() }
    }

    private func didPair(_ device: TrustedDevice, gen: Int) {
        guard gen == pairGeneration else { return }
        stopPairListener()
        pairing = .paired(device)
        trustedDevices = trust.pairing.trustedDevices()
        restart()   // the listener needs the new device's key
    }

    /// Forget a paired device; it can't connect again until it's paired again.
    func removeDevice(_ id: UUID) {
        trust.pairing.remove(id)
        trustedDevices = trust.pairing.trustedDevices()
        restart()
    }

    /// Wire up the library (call once from the app's onAppear, before `apply()`).
    func configure(state: AppState) {
        self.state = state
        if let mode = ProcessInfo.processInfo.environment["CABIN_SENT_DEMO"] { runSentDemo(hold: mode == "hold") }
    }

    /// QA: `CABIN_SENT_DEMO=1` plays an iPhone pulling three imported albums (progress in
    /// Settings › iPhone, then the "Sent" notice); `=hold` stops halfway, for a screenshot.
    private func runSentDemo(hold: Bool) {
        let phone = TransferDevice(id: UUID(), name: "iPhone")
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(2))
            let albums = (state?.albums ?? []).filter { $0.source == .local && PortableAlbumCodec.audioURLs(of: $0).count > 1 }.prefix(3)
            for (n, album) in albums.enumerated() {
                let files = PortableAlbumCodec.audioURLs(of: album).count
                for i in 0..<files {
                    handle(.fileStarted(device: phone, albumID: album.id, fileIndex: i, bytes: 1))
                    if hold && n == 1 && i == files / 2 { return }
                    try? await Task.sleep(for: .milliseconds(250))
                    handle(.fileFinished(device: phone, albumID: album.id, fileIndex: i, completed: true))
                }
            }
        }
    }

    var isEnabled: Bool { UserDefaults.standard.bool(forKey: Self.enabledKey) }

    /// This Mac as iPhones see it: its transfer id and the name from Sharing settings.
    var device: TransferDevice {
        TransferDevice(id: trust.pairing.localDeviceID(), name: Host.current().localizedName ?? "Mac")
    }

    /// Start or stop to match the Settings toggle.
    func apply() {
        if isEnabled { if listener == nil { start() } } else { stop(); cancelPairing() }
        MenuBarController.shared.refreshInstalled()
    }

    /// Restart with the current keys, e.g. after a device was paired or removed: TLS options
    /// are fixed per listener.
    func restart() {
        stop()
        if isEnabled { start() }
    }

    /// Album title for a sending row.
    func title(of albumID: UUID) -> String {
        state?.albums.first { $0.id == albumID }?.title ?? "an album"
    }

    private func start() {
        TransferNotifier.requestAuthorization()
        Task.detached(priority: .background) { await TransferTranscoder.shared.trim() }
        generation += 1
        let gen = generation
        status = .starting
        let me = device
        let library = AppTransferLibrary(device: me, hashes: hashes) { [weak self] in
            Unchecked(value: (self?.state?.albums ?? [], self?.state?.playlists ?? []))
        }
        self.library = library
        let server = TransferServer(device: me, library: library) { [weak self] event in
            Task { @MainActor in self?.handle(event) }
        }
        self.server = server
        let txt = NWTXTRecord(["id": me.id.uuidString, "name": me.name, "v": String(transferProtocolVersion)])
        do {
            let l = try TransferListener(keys: trust.serverKeys(),
                                         service: NWListener.Service(name: me.name, type: TransferTLS.serviceType, txtRecord: txt))
            listener = l
            Task {
                do {
                    let port = try await l.start { conn in
                        Task { try? await server.serve(conn) }
                    }
                    guard gen == self.generation else { return }
                    self.status = .sharing(port: port.rawValue)
                    self.writeQAInfo(port: port.rawValue)
                    self.warmHashes(gen: gen)
                } catch {
                    guard gen == self.generation else { return }
                    self.listener = nil
                    self.status = .failed(error.localizedDescription)
                }
            }
        } catch {
            status = .failed(error.localizedDescription)
        }
    }

    private func stop() {
        generation += 1
        listener?.cancel()
        listener = nil
        library = nil
        server = nil
        pushTargets = []
        warmer?.cancel()
        warmer = nil
        connected = []
        batches = []
        for t in batchClosers.values { t.cancel() }
        batchClosers = [:]
        sleep.reset()
        status = .off
    }

    private func handle(_ event: TransferServerEvent) {
        switch event {
        case .connected(let d):
            if !connected.contains(d) { connected.append(d) }
        case .disconnected(let d):
            if let d, let i = connected.firstIndex(of: d) { connected.remove(at: i) }
        case .fileStarted(let d, let album, let index, _):
            var batch = TransferBatch(device: d)
            batchClosers.removeValue(forKey: batch.deviceID)?.cancel()
            if let i = batches.firstIndex(where: { $0.deviceID == batch.deviceID }) { batch = batches[i] }
            batch.started(album: album, file: index)
            put(batch)
            sleep.begin()
        case .pushSubscribed, .pushUnsubscribed, .pushReply, .pushProgress, .pushCancelled:
            handlePush(event)
        case .fileFinished(let d, let album, let index, let completed):
            let id = TransferBatch(device: d).deviceID
            if var batch = batches.first(where: { $0.deviceID == id }) {
                batch.finished(album: album, file: index, completed: completed)
                put(batch)
                if batch.isIdle { scheduleClose(id) }
            }
            sleep.end()
        }
    }

    private func put(_ batch: TransferBatch) {
        if let i = batches.firstIndex(where: { $0.deviceID == batch.deviceID }) { batches[i] = batch } else { batches.append(batch) }
    }

    /// End a device's batch after the quiet period, and announce what arrived.
    private func scheduleClose(_ deviceID: UUID) {
        batchClosers[deviceID]?.cancel()
        batchClosers[deviceID] = Task { [weak self] in
            try? await Task.sleep(for: Self.batchQuietPeriod)
            guard !Task.isCancelled, let self else { return }
            self.closeBatch(deviceID)
        }
    }

    private func closeBatch(_ deviceID: UUID) {
        batchClosers[deviceID] = nil
        guard let i = batches.firstIndex(where: { $0.deviceID == deviceID }), batches[i].isIdle else { return }
        let batch = batches.remove(at: i)
        let albums = batch.sentAlbums.compactMap { id in state?.albums.first { $0.id == id } }
        TransferNotifier.announce(albums, to: batch.deviceName, state: state)
    }

    /// Songs in an album, for "3 of 11 songs".
    func fileCount(of albumID: UUID) -> Int {
        state?.albums.first { $0.id == albumID }.map { PortableAlbumCodec.audioURLs(of: $0).count } ?? 0
    }

    func album(_ id: UUID) -> Album? { state?.albums.first { $0.id == id } }

    /// Hash the library's files in the background (lowest priority), so `FileBegin` and later
    /// manifests have hashes ready. Saved as it goes; stops when sharing stops.
    private func warmHashes(gen: Int) {
        guard let library else { return }
        let hashes = self.hashes
        warmer = Task.detached(priority: .background) {
            let files = await library.allFiles()
            var since = 0
            for url in files {
                if Task.isCancelled { break }
                if (try? hashes.cachedDigest(of: url))?.sha256 != nil { continue }
                _ = try? hashes.digest(of: url)
                since += 1
                if since >= 25 { try? hashes.save(to: TransferPaths.hashCache); since = 0 }
            }
            try? hashes.save(to: TransferPaths.hashCache)
        }
    }

    /// QA: `CABIN_TRANSFER_INFO=<path>` writes this Mac's transfer id and port, so the
    /// `cabin-transfer` CLI can connect over loopback without Bonjour.
    private var qaInfo: [String: Any] = [:]
    private func writeQAInfo(port: UInt16? = nil, pairPort: UInt16? = nil) {
        guard let path = ProcessInfo.processInfo.environment["CABIN_TRANSFER_INFO"] else { return }
        qaInfo["id"] = device.id.uuidString
        qaInfo["name"] = device.name
        if let port { qaInfo["port"] = Int(port) }
        if let pairPort { qaInfo["pairPort"] = Int(pairPort) }
        if let data = try? JSONSerialization.data(withJSONObject: qaInfo) {
            try? data.write(to: URL(fileURLWithPath: path))
        }
    }

    // MARK: Trust

    /// Whether this build may use the shared keychain group: a signed build with
    /// Cabin.entitlements and its profile. The unsigned `package.sh debug` build can't, so it keeps
    /// pairing keys in the login keychain and has no same-account trust.
    nonisolated static let hasSharedKeychain: Bool = {
        guard let task = SecTaskCreateFromSelf(nil),
              let value = SecTaskCopyValueForEntitlement(task, "keychain-access-groups" as CFString, nil)
        else { return false }
        return (value as? [String])?.contains(transferSharedAccessGroup) ?? false
    }()

    nonisolated static func makeTrust() -> TransferTrust {
        // QA: CABIN_TRANSFER_MEMORY=1 keeps pairings in memory, so test runs leave nothing behind.
        if usesMemoryTrust {
            return TransferTrust(pairing: PairingStore(store: InMemorySecretStore()), account: AccountTrust(store: UnavailableSecretStore()))
        }
        let pairing = PairingStore(store: KeychainSecretStore(service: PairingStore.service, dataProtection: hasSharedKeychain))
        let account = hasSharedKeychain ? AccountTrust() : AccountTrust(store: UnavailableSecretStore())
        return TransferTrust(pairing: pairing, account: account)
    }
}

/// Stands in for iCloud Keychain in builds without the shared keychain group: nothing is
/// stored, so same-account trust is simply off.
struct UnavailableSecretStore: SecretStore {
    func data(for account: String) -> Data? { nil }
    func set(_ data: Data, for account: String, onlyIfAbsent: Bool) throws -> Bool { throw KeychainError(status: errSecMissingEntitlement) }
    func delete(_ account: String) {}
    func accounts() -> [String] { [] }
}
