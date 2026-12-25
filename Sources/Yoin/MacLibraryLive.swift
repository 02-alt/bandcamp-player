#if os(iOS)
import CabinCore
import Foundation
import Network

/// "On your Mac" on CabinCore's transfer: `TransferTrust` for keys (same Apple Account through
/// iCloud Keychain, else a code pairing), `TransferClient` for the connection.
final class LiveMacLibraryService: MacLibraryService {
    let trust: TransferTrust

    init(trust: TransferTrust = TransferTrust()) {
        self.trust = trust
    }

    func accountAlreadyShares() -> Bool {
        trust.account.secret(create: false) != nil || !trust.pairing.trustedDevices().isEmpty
    }
}
#endif
