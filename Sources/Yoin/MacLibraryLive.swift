#if os(iOS)
import CabinCore
import Foundation
import Network

/// "On your Mac" on CabinCore's transfer: `TransferTrust` for keys (same Apple Account through
/// iCloud Keychain, else a code pairing), `TransferClient` for the connection, `TransferPairing`
/// for the code.
final class LiveMacLibraryService: MacLibraryService, @unchecked Sendable {
    let trust: TransferTrust
    private let lock = NSLock()
    /// The connection the page browses on (manifest, covers), per Mac.
    private var browseClient: (mac: UUID, client: TransferClient)?

    init(trust: TransferTrust = TransferTrust()) {
        self.trust = trust
    }

    /// This phone as the Mac sees it: its random transfer id. (iOS only reports "iPhone" as the
    /// device name to apps without an entitlement, so that's the name.)
    var me: TransferDevice { TransferDevice(id: trust.pairing.localDeviceID(), name: "iPhone") }

    func accountAlreadyShares() -> Bool {
        trust.account.secret(create: false) != nil || !trust.pairing.trustedDevices().isEmpty
    }

    // MARK: Trust

    func connect(to mac: NearbyMac) async throws -> MacConnection {
        let keys = trust.clientKeys(server: mac.id)
        guard !keys.isEmpty else { return .needsCode }
        do {
            let client = try await TransferClient.connect(to: mac.endpoint, keys: keys, me: me)
            let old = lock.withLock { () -> TransferClient? in
                defer { browseClient = (mac.id, client) }
                return browseClient?.client
            }
            old?.close()
            return .trusted
        } catch let failure as TransferFailure where failure.code == .notTrusted {
            return .needsCode
        } catch TransferConnectionError.handshakeFailed(let why) where Self.isRefusal(why) {
            // Every key was refused: not this Apple Account, and no (or a removed) pairing.
            return .needsCode
        } catch {
            throw MacTransferError.unreachable
        }
    }

    func pair(with mac: NearbyMac, code: String) async throws {
        let endpoint = try await Self.pairingEndpoint(of: mac.id)
        do {
            _ = try await TransferPairing.pair(endpoint: endpoint, code: code, server: mac.id, me: me, store: trust.pairing)
        } catch TransferConnectionError.handshakeFailed(let why) where Self.isRefusal(why) {
            throw MacTransferError.wrongCode   // the code is the TLS key: a wrong one fails the handshake
        } catch {
            throw MacTransferError.unreachable
        }
    }

    /// A TLS refusal (wrong key) rather than the Mac being out of reach (timeout, refused port).
    private static func isRefusal(_ why: String) -> Bool {
        let w = why.lowercased()
        return !(w.contains("timed out") || w.contains("posix") || w.contains("refused") || w.contains("unreachable"))
    }

    /// The Mac's pairing listener (up only while it shows a code), found by its TXT id.
    private static func pairingEndpoint(of server: UUID, timeout: TimeInterval = 6) async throws -> NWEndpoint {
        let params = NWParameters()
        params.includePeerToPeer = true
        let browser = NWBrowser(for: .bonjourWithTXTRecord(type: TransferTLS.pairingServiceType, domain: nil), using: params)
        let queue = DispatchQueue(label: "cabin.transfer.pairing-browser")
        let gate = ResumeOnce()
        defer { browser.cancel() }
        return try await withCheckedThrowingContinuation { (cont: CheckedContinuation<NWEndpoint, Error>) in
            browser.browseResultsChangedHandler = { results, _ in
                if let hit = results.first(where: { TransferTXT.parse($0)?.id == server }) {
                    gate.run { cont.resume(returning: hit.endpoint) }
                }
            }
            browser.stateUpdateHandler = { state in
                if case .failed = state { gate.run { cont.resume(throwing: MacTransferError.unreachable) } }
            }
            browser.start(queue: queue)
            queue.asyncAfter(deadline: .now() + timeout) {
                gate.run { cont.resume(throwing: MacTransferError.pairingClosed) }
            }
        }
    }
}

/// Runs a block at most once, from any thread (continuation resumes).
final class ResumeOnce: @unchecked Sendable {
    private let lock = NSLock()
    private var done = false
    func run(_ body: () -> Void) {
        let first = lock.withLock { () -> Bool in defer { done = true }; return !done }
        if first { body() }
    }
}
#endif
