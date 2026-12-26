import CabinCore
import Foundation
import Network

// cabin-transfer: a test client for Cabin's Mac → iPhone transfer, to check a Mac without the
// iPhone. It does what the iPhone will: find the Mac, pair with the code, read the manifest,
// pull files (resumable, SHA-256 checked).
//
//   swift run cabin-transfer browse
//   swift run cabin-transfer pair 123456            # code from Settings › iPhone › Pair
//   swift run cabin-transfer list
//   swift run cabin-transfer get "<album id or title>" [file index] [--out DIR]
//   swift run cabin-transfer receive [--out DIR]     # take "Send to iPhone" offers, like the iPhone
//
// Without Bonjour (loopback): start Cabin with CABIN_TRANSFER_INFO=/tmp/cabin-transfer.json and
// add `--info /tmp/cabin-transfer.json` (or --host/--port/--id).
// Keys live in ~/Library/Application Support/cabin-transfer-cli/secrets.json (0600), not the
// Keychain, so rebuilding the unsigned binary never prompts.

// MARK: - File-backed secrets

final class FileSecretStore: SecretStore, @unchecked Sendable {
    let url: URL
    private let lock = NSLock()
    init() {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("cabin-transfer-cli", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        url = dir.appendingPathComponent("secrets.json")
    }
    private func load() -> [String: Data] {
        (try? Data(contentsOf: url)).flatMap { try? JSONDecoder().decode([String: Data].self, from: $0) } ?? [:]
    }
    private func save(_ m: [String: Data]) throws {
        try JSONEncoder().encode(m).write(to: url, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }
    func data(for account: String) -> Data? { lock.withLock { load()[account] } }
    func set(_ data: Data, for account: String, onlyIfAbsent: Bool) throws -> Bool {
        try lock.withLock {
            var m = load()
            if onlyIfAbsent, m[account] != nil { return false }
            m[account] = data
            try save(m)
            return true
        }
    }
    func delete(_ account: String) { lock.withLock { var m = load(); m[account] = nil; try? save(m) } }
    func accounts() -> [String] { lock.withLock { Array(load().keys) } }
}

// MARK: - Arguments

var args = Array(CommandLine.arguments.dropFirst())
@MainActor func option(_ name: String) -> String? {
    guard let i = args.firstIndex(of: name), i + 1 < args.count else { return nil }
    let v = args[i + 1]; args.removeSubrange(i...(i + 1)); return v
}
let infoPath = option("--info")
var host = option("--host"), port = option("--port").flatMap(UInt16.init), serverID = option("--id").flatMap(UUID.init)
var pairPort: UInt16?
let outDir = option("--out").map { URL(fileURLWithPath: $0) } ?? URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
if let infoPath, let d = try? Data(contentsOf: URL(fileURLWithPath: infoPath)),
   let info = try? JSONSerialization.jsonObject(with: d) as? [String: Any] {
    host = host ?? "127.0.0.1"
    port = port ?? (info["port"] as? Int).map { UInt16($0) }
    pairPort = (info["pairPort"] as? Int).map { UInt16($0) }
    serverID = serverID ?? (info["id"] as? String).flatMap(UUID.init)
}
let command = args.first ?? "help"
let rest = Array(args.dropFirst())

let store = PairingStore(store: FileSecretStore())
let me = TransferDevice(id: store.localDeviceID(), name: "cabin-transfer (\(Host.current().localizedName ?? "Mac"))")

func fail(_ msg: String) -> Never { FileHandle.standardError.write(Data("error: \(msg)\n".utf8)); exit(1) }
func bytes(_ n: Int64) -> String { ByteCountFormatter.string(fromByteCount: n, countStyle: .file) }

// MARK: - Bonjour

struct Found: Sendable { let name: String; let id: UUID?; let endpoint: NWEndpoint }

func browse(_ type: String, seconds: Double) async -> [Found] {
    final class Box: @unchecked Sendable { var results: [Found] = [] }
    let box = Box()
    let browser = NWBrowser(for: .bonjourWithTXTRecord(type: type, domain: nil), using: NWParameters())
    let q = DispatchQueue(label: "browse")
    browser.browseResultsChangedHandler = { results, _ in
        box.results = results.map { r in
            var name = "?", id: UUID?
            if case .service(let n, _, _, _) = r.endpoint { name = n }
            if case .bonjour(let txt) = r.metadata { id = txt["id"].flatMap(UUID.init) }
            return Found(name: name, id: id, endpoint: r.endpoint)
        }
    }
    browser.start(queue: q)
    try? await Task.sleep(for: .seconds(seconds))
    browser.cancel()
    return q.sync { box.results }
}

/// The Mac to talk to: --host/--port/--id (or --info), else the first one Bonjour finds.
@MainActor func target(_ type: String) async -> (NWEndpoint, UUID) {
    if let host, let port = (type == TransferTLS.pairingServiceType ? pairPort ?? port : port) {
        guard let serverID else { fail("--id (the Mac's transfer id) is needed with --host/--port") }
        return (.hostPort(host: NWEndpoint.Host(host), port: NWEndpoint.Port(rawValue: port)!), serverID)
    }
    let found = await browse(type, seconds: 3)
    guard let f = found.first(where: { $0.id != nil }), let id = f.id else {
        fail("no Mac found for \(type) (is Cabin sharing, or the pairing sheet open?)")
    }
    print("→ \(f.name) (\(id))")
    return (f.endpoint, id)
}

@MainActor func connect() async -> TransferClient {
    let (endpoint, id) = await target(TransferTLS.serviceType)
    guard let key = store.key(for: id) else { fail("not paired with \(id); run `cabin-transfer pair <code>` first") }
    do {
        return try await TransferClient.connect(to: endpoint, keys: [PairingHandshake.key(client: me.id, deviceKey: key)], me: me)
    } catch { fail("connect: \(error)") }
}

// MARK: - Commands

switch command {
case "browse":
    for type in [TransferTLS.serviceType, TransferTLS.pairingServiceType] {
        let found = await browse(type, seconds: 3)
        print("\(type): \(found.isEmpty ? "none" : "")")
        for f in found { print("  \(f.name)  id=\(f.id?.uuidString ?? "?")  \(f.endpoint)") }
    }

case "pair":
    guard let code = rest.first.flatMap(PairingCode.normalize) else { fail("usage: pair <6-digit code>") }
    let (endpoint, id) = await target(TransferTLS.pairingServiceType)
    do {
        let mac = try await TransferPairing.pair(endpoint: endpoint, code: code, server: id, me: me, store: store)
        print("✓ paired with \(mac.name) (\(mac.id))")
    } catch { fail("pairing failed (wrong code?): \(error)") }

case "list":
    let client = await connect()
    let m = try await client.manifest()
    print("\(m.device.name): \(m.albums.count) albums (\(m.albums.filter(\.isTransferable).count) with files, \(bytes(m.totalBytes))), \(m.playlists.count) playlists")
    for a in m.albums.prefix(Int(rest.first ?? "") ?? 25) {
        let hashed = a.files.filter { !$0.sha256.isEmpty }.count
        print("  \(a.id)  \(a.artist) — \(a.title)  [\(a.source.rawValue), \(a.files.count) files, \(bytes(a.totalBytes)), \(hashed) hashed\(a.cover != nil ? ", cover" : "")]")
    }
    for p in m.playlists.prefix(10) { print("  ♫ \(p.name) (\(p.kind.rawValue), \(p.itemCount))") }
    client.close()

case "get":
    guard let which = rest.first else { fail("usage: get <album id or title> [file index]") }
    let client = await connect()
    let m = try await client.manifest()
    guard let album = m.albums.first(where: { $0.id.uuidString.lowercased() == which.lowercased() })
            ?? m.albums.first(where: { $0.isTransferable && $0.title.localizedCaseInsensitiveContains(which) })
    else { fail("no album matching \(which)") }
    let indices = rest.dropFirst().first.flatMap(Int.init).map { [$0] } ?? album.files.map(\.index)
    print("\(album.artist) — \(album.title)")
    let start = Date()
    var total: Int64 = 0
    for i in indices {
        guard let f = album.files.first(where: { $0.index == i }) else { fail("no file \(i)") }
        let dest = outDir.appendingPathComponent(f.name)
        let url = try await client.download(album: album.id, fileIndex: i, to: dest)
        let sha = try FileDigest.sha256(of: url)
        if !f.sha256.isEmpty, f.sha256 != sha { fail("hash differs from manifest for \(f.name)") }
        total += f.size
        print("  ✓ \(f.name)  \(bytes(f.size))  sha256 \(sha.prefix(12))…")
    }
    if album.cover != nil {
        let cover = try await client.cover(album: album.id)
        print("  ✓ cover  \(bytes(Int64(cover.count)))")
    }
    let secs = Date().timeIntervalSince(start)
    print(String(format: "%@ in %.1fs (%.1f MB/s)", bytes(total), secs, Double(total) / 1_000_000 / max(secs, 0.001)))
    client.close()

case "receive":
    // What the iPhone does for "Send to iPhone": subscribe, take offers, fetch, report.
    let push = await connect()
    do { try await push.subscribe() } catch { fail("this Mac's Cabin has no push (\(error))") }
    print("subscribed to \(push.server.name): waiting for Send to iPhone (Ctrl-C to stop)")
    while true {
        guard case .offer(let offer) = try await push.nextPush() else { print("offer cancelled on the Mac"); continue }
        print("offer \(offer.id): \(offer.albums.count) albums, \(offer.playlists.count) playlists, ~\(bytes(offer.estimatedBytes))\(offer.options.saveSpace ? ", Save space" : "")")
        try await push.reply(PushReply(offerID: offer.id, accepted: true))
        let download = await connect()
        for album in offer.albums {
            let folder = outDir.appendingPathComponent("\(album.artist) - \(album.title)".replacingOccurrences(of: "/", with: "-"))
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let total = album.files.reduce(Int64(0)) { $0 + $1.estimatedSize(for: $1.encoding(for: offer.options)) }
            var done: Int64 = 0
            do {
                for f in album.files {
                    let encoding = f.encoding(for: offer.options)
                    let dest = folder.appendingPathComponent(f.deliveredName(for: encoding))
                    try await download.download(album: album.id, fileIndex: f.index, encoding: encoding, to: dest)
                    done += (try? FileManager.default.attributesOfItem(atPath: dest.path)[.size] as? NSNumber)?.int64Value ?? 0
                    try await push.report(PushProgress(offerID: offer.id, albumID: album.id, state: .receiving, received: done, total: max(total, done)))
                }
                try await push.report(PushProgress(offerID: offer.id, albumID: album.id, state: .received, received: done, total: done))
                print("  ✓ \(album.artist) — \(album.title)  \(bytes(done))")
            } catch {
                try? await push.report(PushProgress(offerID: offer.id, albumID: album.id, state: .failed, message: "\(error)"))
                print("  ✗ \(album.title): \(error)")
            }
        }
        download.close()
    }

default:
    print("""
    cabin-transfer browse | pair <code> | list [n] | get <album id or title> [file index] | receive [--out DIR]
    Options: --info <CABIN_TRANSFER_INFO file> | --host H --port P --id <Mac transfer id>
    """)
}
