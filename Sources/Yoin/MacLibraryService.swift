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
final class MockMacLibraryService: MacLibraryService {
    static let macID = UUID(uuidString: "0D15EA5E-CAB1-4000-8000-00000000A11E")!
    static let mac = NearbyMac(id: macID, name: "MacBook Pro", endpoint: .hostPort(host: "127.0.0.1", port: 1))

    func accountAlreadyShares() -> Bool { true }
}
#endif
