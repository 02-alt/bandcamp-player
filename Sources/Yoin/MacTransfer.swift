#if os(iOS)
import CabinCore
import Foundation
import Network

// "On your Mac": the iPhone finds Cabin on a Mac on the same Wi-Fi (Bonjour `_cabin-sync._tcp`),
// browses its library and downloads albums over TLS-PSK (CabinCore's Transfer, behind
// `MacLibraryService`). The TXT record keys match the Mac's `TransferHost`.

/// A Mac sharing its library, as Bonjour sees it.
struct NearbyMac: Identifiable, Hashable {
    /// The Mac's random transfer id (TXT `id`), the key its trust is stored under.
    let id: UUID
    var name: String
    var endpoint: NWEndpoint
}

/// The TXT record keys the Mac's listener advertises: only its transfer id and a display name.
enum TransferTXT {
    static let id = "id"
    static let name = "name"

    /// The Mac's id and name from a browse result; nil when it isn't a Cabin listener.
    static func parse(_ result: NWBrowser.Result) -> (id: UUID, name: String)? {
        guard case .bonjour(let txt) = result.metadata, let raw = txt[id], let uuid = UUID(uuidString: raw) else { return nil }
        var fallback = ""
        if case .service(let service, _, _, _) = result.endpoint { fallback = service }
        let shown = txt[name].flatMap { $0.isEmpty ? nil : $0 } ?? fallback
        return (uuid, shown.isEmpty ? "Mac" : shown)
    }
}

/// Finds Macs sharing their library and owns everything "On your Mac" does. One per app.
///
/// Browsing triggers the system Local Network prompt, so it only runs once the person has asked
/// for it (tapped "On your Mac") or this account already shares with a Mac (the iCloud Keychain
/// secret exists, or a Mac was paired by code). Until then the section is a quiet entry point.
@MainActor
final class MacTransfer: ObservableObject {
    static let shared = MacTransfer()

    enum Discovery: Equatable {
        case idle
        case searching
        /// Local Network access was turned off for Cabin in Settings.
        case denied
        case failed(String)
    }

    @Published private(set) var discovery: Discovery = .idle
    /// Macs found right now, by name.
    @Published private(set) var macs: [NearbyMac] = []

    /// The connection to the Mac: trusted (same Apple Account or paired), or waiting for a code.
    enum Session: Equatable {
        case idle
        case connecting
        /// Not trusted yet: the Mac shows a 6-digit code to type here.
        case needsCode
        case connected
        case failed(String)
    }
    @Published private(set) var session: Session = .idle
    private var sessionMacID: UUID?

    /// The Mac's library once connected, and where each album stands on this phone.
    enum LibraryLoad: Equatable { case idle, loading, loaded, failed(String) }
    @Published private(set) var library: MacLibrary?
    @Published private(set) var libraryLoad: LibraryLoad = .idle
    @Published private(set) var matches: [UUID: MacAlbumMatch] = [:]
    /// Inline covers fetched so far (not published: each cell loads and keeps its own).
    private var covers: [UUID: Data] = [:]

    /// The person turned "On your Mac" on (or this account already shares with a Mac).
    @Published var enabled: Bool {
        didSet {
            UserDefaults.standard.set(enabled, forKey: Self.enabledKey)
            if enabled { start() } else { stop() }
        }
    }
    private static let enabledKey = "transfer.onYourMac"

    private var browser: NWBrowser?
    private let queue = DispatchQueue(label: "cabin.transfer.browser")

    let service: any MacLibraryService

    private init(service: any MacLibraryService = MacLibraryServices.current) {
        self.service = service
        let stored = UserDefaults.standard.object(forKey: Self.enabledKey) as? Bool
        enabled = stored ?? service.accountAlreadyShares()
    }

    /// The first (and almost always only) Mac found.
    var mac: NearbyMac? { macs.first }

    // MARK: Browsing

    /// Start looking, if the person asked for it. Safe to call repeatedly (scene became active).
    func start() {
        guard enabled, browser == nil else { return }
        if MacLibraryServices.isMock {   // QA: a Mac "found" without touching the network
            discovery = .searching
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in self?.update([MockMacLibraryService.mac]) }
            return
        }
        let params = NWParameters()
        params.includePeerToPeer = true
        let browser = NWBrowser(for: .bonjourWithTXTRecord(type: TransferTLS.serviceType, domain: nil), using: params)
        browser.stateUpdateHandler = { [weak self] state in
            Task { @MainActor in self?.browserState(state) }
        }
        browser.browseResultsChangedHandler = { [weak self] results, _ in
            let found = results.compactMap { r in TransferTXT.parse(r).map { NearbyMac(id: $0.id, name: $0.name, endpoint: r.endpoint) } }
            Task { @MainActor in self?.update(found) }
        }
        self.browser = browser
        discovery = .searching
        browser.start(queue: queue)
    }

    /// Stop looking (the app went to the background, or the section was turned off).
    func stop() {
        browser?.cancel()
        browser = nil
        macs = []
        discovery = .idle
        session = .idle
        sessionMacID = nil
        resetLibrary()
        MacPush.shared.sync(macs: [])
    }

    private func resetLibrary() {
        library = nil
        libraryLoad = .idle
        matches = [:]
        covers = [:]
    }

    // MARK: Browse

    /// Fetch the Mac's library (its manifest) and match it against the phone's.
    func loadLibrary(local: [Album]) async {
        guard let mac, session == .connected, libraryLoad != .loading else { return }
        libraryLoad = .loading
        do {
            var lib = try await service.library(of: mac)
            // Only what the Mac imported: Bandcamp albums already reach this iPhone through
            // Bandcamp. Playlists keep only the albums that remain (and go if none do).
            lib.albums.removeAll(where: \.isBandcamp)
            let kept = Set(lib.albums.map(\.id))
            lib.playlists = lib.playlists.compactMap { pl in
                var pl = pl
                pl.albumIDs = pl.albumIDs.filter(kept.contains)
                return pl.albumIDs.isEmpty ? nil : pl
            }
            library = lib
            libraryLoad = .loaded
            refreshMatches(local: local)
        } catch MacTransferError.notTrusted {
            libraryLoad = .idle
            session = .needsCode   // the page opens the code sheet
        } catch {
            libraryLoad = .failed(error.localizedDescription)
        }
    }

    /// Try again after the library failed: the connection is gone, so connect afresh, then load.
    func retryLibrary(local: [Album]) async {
        libraryLoad = .idle
        session = .idle
        await connect()
        if session == .connected { await loadLibrary(local: local) }
    }

    /// Re-match after the phone's library changed (an album arrived, a sync).
    func refreshMatches(local: [Album]) {
        guard let mac, library != nil else { return }
        let receipts = TransferReceipts.all()
        let infos = local.map { Self.localInfo($0, receivedContentHash: receipts[$0.id]) }
        let new = service.matches(on: mac, local: infos)
        if new != matches { matches = new }
    }

    static func localInfo(_ a: Album, receivedContentHash: String?) -> LocalAlbumInfo {
        LocalAlbumInfo(id: a.id, dedupeKey: a.dedupeKey, hasFiles: a.hasLocalFiles || a.url != nil,
                       receivedContentHash: receivedContentHash)
    }

    func state(of album: MacAlbum) -> MacAlbumState { matches[album.id]?.state ?? (album.fileCount > 0 ? .get : .unavailable) }

    /// An album's inline cover, fetched once.
    func cover(for album: MacAlbum) async -> Data? {
        guard album.hasInlineCover, let mac else { return nil }
        if let hit = covers[album.id] { return hit }
        guard let data = try? await service.cover(of: album.id, from: mac) else { return nil }
        covers[album.id] = data
        return data
    }

    /// Queue albums for download (`MacDownloads`), skipping what's already here.
    func download(_ albums: [MacAlbum]) {
        guard let mac else { return }
        MacDownloads.shared.enqueue(albums, from: mac, matches: matches)
    }

    // MARK: Trust

    /// Connect to the Mac found: trusted straight away on the same Apple Account (iCloud
    /// Keychain) or after an earlier code pairing; otherwise `.needsCode`.
    func connect() async {
        guard let mac else { return }
        if sessionMacID == mac.id, session == .connecting || session == .connected { return }
        sessionMacID = mac.id
        session = .connecting
        do {
            switch try await service.connect(to: mac) {
            case .trusted:
                session = .connected
                MacPush.shared.sync(macs: macs)   // just paired: receive pushes too
            case .needsCode: session = .needsCode
            }
        } catch {
            session = .failed(error.localizedDescription)
        }
    }

    /// Pair with the code the Mac shows, then connect. Throws so the sheet can say what went wrong.
    func pair(code: String) async throws {
        guard let mac else { throw MacTransferError.unreachable }
        guard let digits = PairingCode.normalize(code) else { throw MacTransferError.wrongCode }
        try await service.pair(with: mac, code: digits)
        session = .idle
        await connect()
    }

    private func browserState(_ state: NWBrowser.State) {
        switch state {
        case .ready:
            if discovery != .searching { discovery = .searching }
        case .waiting(let error), .failed(let error):
            if case .dns(let code) = error, code == DNSServiceErrorType(kDNSServiceErr_PolicyDenied) {
                discovery = .denied
            } else {
                discovery = .failed(error.localizedDescription)
            }
            if case .failed = state {
                // A failed browser never recovers; the next `start()` makes a new one.
                browser?.cancel()
                browser = nil
            }
        case .cancelled, .setup:
            break
        @unknown default:
            break
        }
    }

    private func update(_ found: [NearbyMac]) {
        // One entry per Mac (a Mac on Wi-Fi and peer-to-peer shows up twice).
        var seen = Set<UUID>()
        let unique = found.filter { seen.insert($0.id).inserted }.sorted { $0.name < $1.name }
        if unique != macs { macs = unique }
        // "Send to iPhone": keep a push connection to the trusted Mac in sight.
        MacPush.shared.sync(macs: unique)
        // The Mac went away (asleep, Cabin quit): the next one found starts a new session.
        if let id = sessionMacID, !unique.contains(where: { $0.id == id }) {
            sessionMacID = nil
            session = .idle
            resetLibrary()
        }
        if discovery == .denied || discovery == .idle { discovery = .searching }
    }
}
#endif
