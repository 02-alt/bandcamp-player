#if os(iOS)
import CabinCore
import Foundation
import Network
import os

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
        TransferLog.info("connect \(mac.name) [\(mac.id)] keys: \(keys.map(\.identity))")
        guard !keys.isEmpty else { return .needsCode }
        do {
            let client = try await TransferClient.connect(to: mac.endpoint, keys: keys, me: me)
            let old = lock.withLock { () -> TransferClient? in
                defer { browseClient = (mac.id, client) }
                return browseClient?.client
            }
            old?.close()
            TransferLog.info("connected to \(client.server.name)")
            return .trusted
        } catch {
            TransferLog.error("connect failed: \(String(reflecting: error))")
            if Self.isTrustFailure(error) { return .needsCode }
            throw MacTransferError.unreachable
        }
    }

    func pair(with mac: NearbyMac, code: String) async throws {
        let endpoint = try await Self.pairingEndpoint(of: mac.id)
        do {
            let device = try await TransferPairing.pair(endpoint: endpoint, code: code, server: mac.id, me: me, store: trust.pairing)
            TransferLog.info("paired with \(device.name) [\(device.id)]")
        } catch {
            TransferLog.error("pair failed: \(String(reflecting: error))")
            // The code is the TLS key: a wrong one fails the handshake.
            if Self.isTrustFailure(error) { throw MacTransferError.wrongCode }
            throw MacTransferError.unreachable
        }
    }

    /// Whether the Mac turned the keys down rather than being out of reach. The Mac is on Bonjour
    /// right now, so a handshake that fails any way but a timeout is a refusal: a PSK the Mac
    /// doesn't know shows up as a TLS alert or as the Mac resetting the connection (POSIX
    /// ECONNRESET), depending on timing. Either way the answer is the pairing code, never a
    /// dead end.
    static func isTrustFailure(_ error: Error) -> Bool {
        switch error {
        case let failure as TransferFailure:
            return failure.code == .notTrusted
        case TransferConnectionError.handshakeFailed(let why):
            return !why.lowercased().contains("timed out")
        case TransferConnectionError.insecureCipherSuite:
            return true
        default:
            return false
        }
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

/// What the transfer did, in the unified log (subsystem com.cabin.transfer) and on stderr (so
/// `devicectl device process launch --console` shows it during device tests).
enum TransferLog {
    private static let logger = Logger(subsystem: "com.cabin.transfer", category: "iphone")
    static func info(_ message: String) {
        logger.info("\(message, privacy: .public)")
        FileHandle.standardError.write(Data("[transfer] \(message)\n".utf8))
    }
    static func error(_ message: String) {
        logger.error("\(message, privacy: .public)")
        FileHandle.standardError.write(Data("[transfer] ERROR \(message)\n".utf8))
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
