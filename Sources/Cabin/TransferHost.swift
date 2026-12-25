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
    static let enabledKey = "transfer.sharing"

    enum Status: Equatable {
        case off
        case starting
        case sharing(port: UInt16)
        case failed(String)
    }

    /// A file going out right now.
    struct Sending: Identifiable, Equatable {
        let id: String
        let albumID: UUID
        let device: TransferDevice?
    }

    @Published private(set) var status: Status = .off
    /// iPhones connected right now.
    @Published private(set) var connected: [TransferDevice] = []
    @Published private(set) var sending: [Sending] = []

    let trust: TransferTrust
    let hashes = FileHashCache(contentsOf: TransferPaths.hashCache)
    private weak var state: AppState?
    private var listener: TransferListener?
    private var library: AppTransferLibrary?
    private var warmer: Task<Void, Never>?
    private let sleep = TransferSleepAssertion()
    /// Bumped on every (re)start so a late callback from an old listener is ignored.
    private var generation = 0

    init(trust: TransferTrust = TransferHost.makeTrust()) {
        self.trust = trust
    }

    /// Wire up the library (call once from the app's onAppear, before `apply()`).
    func configure(state: AppState) { self.state = state }

    var isEnabled: Bool { UserDefaults.standard.bool(forKey: Self.enabledKey) }

    /// This Mac as iPhones see it: its transfer id and the name from Sharing settings.
    var device: TransferDevice {
        TransferDevice(id: trust.pairing.localDeviceID(), name: Host.current().localizedName ?? "Mac")
    }

    /// Start or stop to match the Settings toggle.
    func apply() {
        if isEnabled { if listener == nil { start() } } else { stop() }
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
        warmer?.cancel()
        warmer = nil
        connected = []
        sending = []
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
            sending.append(Sending(id: "\(d?.id.uuidString ?? "")/\(album)/\(index)", albumID: album, device: d))
            sleep.begin()
        case .fileFinished(let d, let album, let index, _):
            let id = "\(d?.id.uuidString ?? "")/\(album)/\(index)"
            if let i = sending.firstIndex(where: { $0.id == id }) { sending.remove(at: i) }
            sleep.end()
        }
    }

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
    private func writeQAInfo(port: UInt16) {
        guard let path = ProcessInfo.processInfo.environment["CABIN_TRANSFER_INFO"] else { return }
        let info: [String: Any] = ["id": device.id.uuidString, "name": device.name, "port": Int(port)]
        if let data = try? JSONSerialization.data(withJSONObject: info) {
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
