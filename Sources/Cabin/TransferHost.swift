import Foundation
import Network
import Security
import CabinCore

/// The Mac side of the Wi-Fi transfer: while "Share library with iPhone" is on, a TLS-PSK
/// listener is advertised over Bonjour (`_cabin-sync._tcp`) for trusted iPhones to connect to.
/// The protocol, trust and file plumbing live in CabinCore (Transfer/); this owns the
/// lifecycle and the app-side state.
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

    @Published private(set) var status: Status = .off

    let trust: TransferTrust
    private var listener: TransferListener?
    /// Bumped on every (re)start so a late callback from an old listener is ignored.
    private var generation = 0

    init(trust: TransferTrust = TransferHost.makeTrust()) {
        self.trust = trust
    }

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

    private func start() {
        generation += 1
        let gen = generation
        status = .starting
        let me = device
        let txt = NWTXTRecord(["id": me.id.uuidString, "name": me.name, "v": String(transferProtocolVersion)])
        do {
            let l = try TransferListener(keys: trust.serverKeys(),
                                         service: NWListener.Service(name: me.name, type: TransferTLS.serviceType, txtRecord: txt))
            listener = l
            Task {
                do {
                    let port = try await l.start { [weak self] conn in
                        Task { @MainActor in self?.accept(conn) }
                    }
                    guard gen == self.generation else { return }
                    self.status = .sharing(port: port.rawValue)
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
        status = .off
    }

    /// A trusted iPhone connected. (Serving the library arrives with M2.)
    private func accept(_ connection: TransferConnection) {
        let me = device
        Task.detached {
            do {
                try await connection.start()
                if case .control(.hello) = try await connection.receive() {
                    try await connection.send(.hello(Hello(device: me)))
                }
            } catch {}
            connection.cancel()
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
