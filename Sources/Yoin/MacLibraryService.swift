#if os(iOS)
import CabinCore
import Foundation
import Network

// The seam between "On your Mac" (UI, queue, library merge, all in Sources/Yoin) and CabinCore's
// Wi-Fi transfer (TLS-PSK wire, pairing, manifest, resumable files). The views and the queue only
// see this protocol: `LiveMacLibraryService` (MacLibraryLive.swift) runs it on CabinCore's
// `TransferClient`, and `CABIN_ONMAC=mock` runs everything on mock data in the simulator.

/// What the transfer core does for the app.
protocol MacLibraryService: AnyObject, Sendable {
    /// Whether this Apple Account already shares a library with a Mac: Cabin on the Mac creates
    /// the iCloud Keychain secret when sharing is turned on, and code pairings live on the phone.
    /// Gates browsing (and so the Local Network prompt) until the person asks for it.
    func accountAlreadyShares() -> Bool

    /// Open a trusted connection: the same-account key first, then a code pairing. `.needsCode`
    /// when neither works (the Mac then shows a 6-digit code).
    func connect(to mac: NearbyMac) async throws -> MacConnection

    /// Pair with the code the Mac shows, over its pairing listener (`TransferTLS.pairingServiceType`),
    /// and keep the device key. Throws `MacTransferError.wrongCode` for a wrong code.
    func pair(with mac: NearbyMac, code: String) async throws
}

enum MacConnection: Equatable, Sendable {
    case trusted
    case needsCode
}

enum MacTransferError: LocalizedError, Equatable {
    case wrongCode
    /// The Mac isn't showing a code (Settings › iPhone › Pair iPhone).
    case pairingClosed
    case unreachable

    var errorDescription: String? {
        switch self {
        case .wrongCode: "That code didn’t work. Check the code on your Mac and try again."
        case .pairingClosed: "Your Mac isn’t showing a code. On your Mac, open Settings › iPhone and choose Pair iPhone."
        case .unreachable: "Can’t reach your Mac. Make sure Cabin is open on it and both are on the same Wi-Fi."
        }
    }
}

enum MacLibraryServices {
    /// The service the app uses: mock data under `CABIN_ONMAC=mock`, else CabinCore's transfer.
    static let current: any MacLibraryService = {
        if ProcessInfo.processInfo.environment["CABIN_ONMAC"] == "mock" { return MockMacLibraryService() }
        return LiveMacLibraryService()
    }()

    static var isMock: Bool { current is MockMacLibraryService }
}

/// Mock data for the simulator and screenshots (`CABIN_ONMAC=mock`).
final class MockMacLibraryService: MacLibraryService, @unchecked Sendable {
    static let macID = UUID(uuidString: "0D15EA5E-CAB1-4000-8000-00000000A11E")!
    static let mac = NearbyMac(id: macID, name: "MacBook Pro", endpoint: .hostPort(host: "127.0.0.1", port: 1))

    /// `CABIN_ONMAC_PAIR=1`: start untrusted, so the code sheet shows (the code is 123456).
    private let lock = NSLock()
    private var paired = ProcessInfo.processInfo.environment["CABIN_ONMAC_PAIR"] == nil

    func accountAlreadyShares() -> Bool { true }

    func connect(to mac: NearbyMac) async throws -> MacConnection {
        try await Task.sleep(for: .milliseconds(500))
        return lock.withLock { paired } ? .trusted : .needsCode
    }

    func pair(with mac: NearbyMac, code: String) async throws {
        try await Task.sleep(for: .milliseconds(700))
        guard code == "123456" else { throw MacTransferError.wrongCode }
        lock.withLock { paired = true }
    }
}
#endif
