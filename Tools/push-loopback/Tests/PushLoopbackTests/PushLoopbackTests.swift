import CryptoKit
import Network
import XCTest
import ZIPFoundation
@testable import CabinCore
@testable import PushCore

// MARK: - Stand-ins (same wire shape as the apps' Album / Playlist)

struct FakeAlbum: PortableAlbum, Equatable {
    var id = UUID()
    var title: String
    var artist: String
    var source: String = "local"
    var url: URL? = nil
    var localTracks: [URL]? = nil
    var artworkData: Data? = nil
    var dedupeKey: String { "ta:\(title.lowercased())|\(artist.lowercased())" }
    var portableSource: PortableAlbumSource { .imported }
}

struct FakeTrack: Codable, Equatable { var albumID: UUID; var title: String }
struct FakePlaylist: PortablePlaylist, Equatable {
    var id = UUID()
    var name: String
    var tracks: [FakeTrack]
    var portableKind: PortablePlaylistKind { .playlist }
    var itemCount: Int { tracks.count }
    var isSmart: Bool { false }
    var referencedAlbumIDs: [UUID] { tracks.map(\.albumID) }
    mutating func remapAlbumIDs(_ map: (UUID) -> UUID?) {
        for i in tracks.indices { if let n = map(tracks[i].albumID) { tracks[i].albumID = n } }
    }
}

/// The Mac's library on disk. `converted` stands in for its ALAC/AAC cache (nil = a Mac that
/// serves originals only, like Cabin before 0.2.0).
struct DiskLibrary: TransferLibrary {
    let albums: [FakeAlbum]
    let device: TransferDevice
    var converted: URL?
    let hashes = FileHashCache()

    func manifest() async throws -> LibraryManifest {
        LibraryManifestBuilder(hashes: hashes, hashing: .always)
            .manifest(device: device, albums: albums, playlists: [FakePlaylist]()).manifest
    }
    func fileURL(album: UUID, index: Int) async -> URL? {
        guard let a = albums.first(where: { $0.id == album }) else { return nil }
        let files = PortableAlbumCodec.audioURLs(of: a)
        return files.indices.contains(index) ? files[index] : nil
    }
    func cover(album: UUID) async -> Data? { albums.first { $0.id == album }?.artworkData }
    func file(album: UUID, index: Int, encoding: TransferEncoding) async throws -> URL? {
        if encoding == .original { return await fileURL(album: album, index: index) }
        guard let converted else { throw TransferFailure(code: .unsupportedEncoding) }
        return converted
    }
}

final class Events: @unchecked Sendable {
    private let lock = NSLock()
    private var items: [TransferServerEvent] = []
    func append(_ e: TransferServerEvent) { lock.withLock { items.append(e) } }
    var all: [TransferServerEvent] { lock.withLock { items } }
    var progress: [PushProgress] { all.compactMap { if case .pushProgress(_, let p) = $0 { p } else { nil } } }
}

final class Values: @unchecked Sendable {
    private let lock = NSLock()
    private var items: [(Int64, Int64)] = []
    func add(_ v: (Int64, Int64)) { lock.withLock { items.append(v) } }
    var all: [(Int64, Int64)] { lock.withLock { items } }
}

final class PushLoopbackTests: XCTestCase {
    var dir: URL!

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("push-loop-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }
    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: dir) }

    private func write(_ name: String, _ count: Int, _ byte: UInt8) throws -> URL {
        let u = dir.appendingPathComponent("mac/\(name)")
        try FileManager.default.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data((0..<count).map { UInt8(truncatingIfNeeded: $0 &+ Int(byte)) }).write(to: u)
        return u
    }

    private func serve(_ library: DiskLibrary, events: Events) async throws -> (TransferServer, TransferListener, NWEndpoint, TransferKey) {
        let server = TransferServer(device: library.device, library: library) { events.append($0) }
        let key = TransferKey(identity: "acct.v1", secret: SymmetricKey(size: .bits256))
        let listener = try TransferListener(keys: [key], loopbackOnly: true)
        let port = try await listener.start { c in Task { try? await server.serve(c) } }
        return (server, listener, .hostPort(host: "127.0.0.1", port: port), key)
    }

    private func waitFor(_ events: Events, _ what: @escaping (TransferServerEvent) -> Bool) async throws {
        for _ in 0..<150 where !events.all.contains(where: what) { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertTrue(events.all.contains(where: what))
    }

    /// The iPhone side as the app runs it: subscribe, take the offer, plan against the library,
    /// fetch on a separate connection in the offer's formats, report, then a final state per album.
    func testPushOfferEndToEnd() async throws {
        let wavA = try write("A/01 Song.wav", 900_000, 1), wavB = try write("A/02 Song.wav", 700_000, 2)
        let flac = try write("B/01 One.flac", 500_000, 3)
        let here = try write("C/01 Here.flac", 1000, 4)
        let alac = try write("cache/converted.m4a", 400_000, 5)
        let a = FakeAlbum(title: "Waves", artist: "Mac", localTracks: [wavA, wavB])
        let b = FakeAlbum(title: "Flac", artist: "Mac", localTracks: [flac])
        let c = FakeAlbum(title: "Already", artist: "Phone", localTracks: [here])
        let mac = TransferDevice(id: UUID(), name: "Mac mini")
        let events = Events()
        let (server, listener, endpoint, key) = try await serve(
            DiskLibrary(albums: [a, b, c], device: mac, converted: alac), events: events)
        defer { listener.cancel() }

        let phone = TransferDevice(id: UUID(), name: "iPhone")
        let push = try await TransferClient.connect(to: endpoint, keys: [key], me: phone)
        defer { push.close() }
        try await push.subscribe()
        try await waitFor(events) { $0 == .pushSubscribed(phone) }

        let builder = LibraryManifestBuilder()
        let offer = PushOffer(from: mac, albums: try [a, b, c].map { try builder.entry(for: $0) }, options: TransferOptions())
        try await server.send(offer, to: phone.id)
        guard case .offer(let got) = try await push.nextPush() else { return XCTFail("expected an offer") }

        // Plan: C is on the phone already.
        let phoneC = UUID()
        let plan = PushPlan(got, local: [LocalAlbumRef(id: phoneC, dedupeKey: c.dedupeKey, hasFiles: true)])
        XCTAssertEqual(plan.items.map(\.action), [.fetch(target: nil, replacing: false), .fetch(target: nil, replacing: false),
                                                  .skip(localID: phoneC)])
        let needed = plan.bytesNeeded(options: got.options)
        XCTAssertEqual(needed, 1_600_000 * 55 / 100 + 500_000, "WAV as ALAC (estimate) + FLAC as is")
        XCTAssertTrue(PushPlan.fits(needed, available: 10_000_000_000))
        XCTAssertFalse(PushPlan.fits(needed, available: 100_000_000), "keeps a margin")
        try await push.reply(PushReply(offerID: got.id, accepted: true))

        let download = try await TransferClient.connect(to: endpoint, keys: [key], me: phone)
        defer { download.close() }
        for item in plan.items {
            switch item.action {
            case .skip:
                try await push.report(PushProgress(offerID: got.id, albumID: item.entry.id, state: .alreadyOnDevice))
            case .fetch:
                let seen = Values()
                let throttle = PushReportThrottle(interval: 0)   // every callback, for the test
                let folder = dir.appendingPathComponent("phone/\(item.entry.title)")
                let files = try await AlbumFetch.files(of: item.entry, options: got.options, client: download, into: folder) { r, t in
                    seen.add((r, t))
                    if throttle.shouldReport() {
                        Task { try? await push.report(PushProgress(offerID: got.id, albumID: item.entry.id, state: .receiving, received: r, total: t)) }
                    }
                }
                let bytes = files.reduce(Int64(0)) { $0 + (AlbumFetch.size(of: $1) ?? 0) }
                let last = try XCTUnwrap(seen.all.last)
                XCTAssertEqual(last.0, bytes, "ends on the real bytes")
                XCTAssertEqual(last.1, bytes, "total firms up to the real size")
                XCTAssertTrue(seen.all.allSatisfy { $0.0 <= $0.1 }, "never past the end")
                try await push.report(PushProgress(offerID: got.id, albumID: item.entry.id, state: .received, received: bytes, total: bytes))
            case .unavailable:
                XCTFail()
            }
        }

        // Converted files arrive under the .m4a name; FLAC as is.
        let fm = FileManager.default
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: dir.appendingPathComponent("phone/Waves").path).sorted(),
                       ["01 Song.m4a", "02 Song.m4a"])
        XCTAssertEqual(AlbumFetch.size(of: dir.appendingPathComponent("phone/Waves/01 Song.m4a")), 400_000)
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: dir.appendingPathComponent("phone/Flac").path), ["01 One.flac"])

        // The Mac heard: accepted, progress, one final state per album.
        try await waitFor(events) { $0 == .pushReply(device: phone, PushReply(offerID: got.id, accepted: true)) }
        for _ in 0..<100 where events.progress.filter(\.isFinal).count < 3 { try await Task.sleep(for: .milliseconds(20)) }
        let finals = Dictionary(events.progress.filter(\.isFinal).map { ($0.albumID, $0.state) }, uniquingKeysWith: { a, _ in a })
        XCTAssertEqual(finals, [a.id: .received, b.id: .received, c.id: .alreadyOnDevice])
        XCTAssertTrue(events.progress.contains { $0.state == .receiving })

        // Fetching again resumes: the finished original isn't downloaded twice.
        let flacOnPhone = dir.appendingPathComponent("phone/Flac/01 One.flac")
        let before = try fm.attributesOfItem(atPath: flacOnPhone.path)[.modificationDate] as? Date
        try await Task.sleep(for: .milliseconds(1100))
        _ = try await AlbumFetch.files(of: plan.items[1].entry, options: got.options, client: download,
                                       into: flacOnPhone.deletingLastPathComponent()) { _, _ in }
        XCTAssertEqual(try fm.attributesOfItem(atPath: flacOnPhone.path)[.modificationDate] as? Date, before)

        // Cancel both ways.
        await server.cancel(offer: got.id, on: phone.id)
        let cancelled = try await push.nextPush()
        XCTAssertEqual(cancelled, .cancelled(offerID: got.id))
        try await push.cancelPush(got.id)
        try await waitFor(events) { $0 == .pushCancelled(device: phone, offerID: got.id) }
    }

    /// A pull from a Mac whose manifest has no options (Cabin before 0.2.0) asks for originals:
    /// WAV stays WAV, and a Mac that can't convert isn't asked to.
    func testPullFromAnOlderMacFetchesOriginals() async throws {
        let wav = try write("Old/01 Old.wav", 300_000, 7)
        let album = FakeAlbum(title: "Old", artist: "Mac", localTracks: [wav])
        let mac = TransferDevice(id: UUID(), name: "Old Mac")
        let (_, listener, endpoint, key) = try await serve(DiskLibrary(albums: [album], device: mac, converted: nil), events: Events())
        defer { listener.cancel() }
        let client = try await TransferClient.connect(to: endpoint, keys: [key], me: TransferDevice(id: UUID(), name: "iPhone"))
        defer { client.close() }
        let manifest = try await client.manifest()
        XCTAssertNil(manifest.options)
        let options = AlbumFetch.options(of: manifest)
        let entry = try XCTUnwrap(manifest.album(album.id))
        XCTAssertEqual(entry.files[0].encoding(for: options), .original)
        let files = try await AlbumFetch.files(of: entry, options: options, client: client,
                                               into: dir.appendingPathComponent("phone/Old")) { _, _ in }
        XCTAssertEqual(files.map(\.lastPathComponent), ["01 Old.wav"])
        XCTAssertEqual(AlbumFetch.size(of: files[0]), 300_000)

        // With options (0.2.0+), the same WAV is asked for as ALAC.
        XCTAssertEqual(entry.files[0].encoding(for: TransferOptions()), .alac)
    }

    /// A `.cabinalbum` written by CabinCore 0.2.0 (the Mac's M5 AirDrop export) opens the way the
    /// iPhone's `AlbumArchive.unpack` reads it: ZIPFoundation unzip, manifest v1, plain member
    /// names, the album JSON, the cover.
    func testCabinAlbumFromCabinCore020OpensLikeTheIPhone() throws {
        let t1 = try write("Arch/01 First.flac", 200_000, 8), t2 = try write("Arch/02 Second.flac", 150_000, 9)
        let png = Data([0x89, 0x50, 0x4E, 0x47]) + Data(repeating: 1, count: 2000)
        let album = FakeAlbum(title: "Archive", artist: "Mac", localTracks: [t1, t2], artworkData: png)
        let archive = dir.appendingPathComponent(CabinAlbumArchive.suggestedName(for: album))
        try CabinAlbumArchive.write(album, to: archive)
        XCTAssertEqual(archive.pathExtension, "cabinalbum")

        // AlbumArchive.unpack, step by step.
        struct Manifest: Decodable { var version: Int; var files: [String]; var cover: String? }
        let staging = dir.appendingPathComponent("staging")
        try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)
        try FileManager.default.unzipItem(at: archive, to: staging)
        let data = try Data(contentsOf: staging.appendingPathComponent("manifest.json"))
        let manifest = try JSONDecoder().decode(Manifest.self, from: data)
        XCTAssertLessThanOrEqual(manifest.version, 1, "AlbumArchive.currentVersion is 1")
        XCTAssertEqual(manifest.files, ["01 First.flac", "02 Second.flac"])
        XCTAssertEqual(manifest.cover, "cover.png")
        for name in manifest.files {
            XCTAssertEqual((name as NSString).lastPathComponent, name, "plain names only")
        }
        let object = try XCTUnwrap(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        let albumJSON = try JSONSerialization.data(withJSONObject: XCTUnwrap(object["album"]))
        let decoded = try JSONDecoder().decode(FakeAlbum.self, from: albumJSON)   // CloudSync.decodeAlbum
        XCTAssertEqual(decoded.id, album.id)
        XCTAssertEqual(decoded.title, "Archive")
        XCTAssertNil(decoded.localTracks, "file URLs stripped")
        XCTAssertEqual(try Data(contentsOf: staging.appendingPathComponent("01 First.flac")), try Data(contentsOf: t1))
        XCTAssertEqual(try Data(contentsOf: staging.appendingPathComponent("cover.png")), png)
    }

    func testPlanStates() throws {
        let f = try write("P/01.flac", 10, 1)
        let a = FakeAlbum(title: "Stream", artist: "X", localTracks: [f])
        let entry = try LibraryManifestBuilder().entry(for: a)
        let offer = PushOffer(from: TransferDevice(id: UUID(), name: "Mac"), albums: [entry])
        let mine = UUID()
        // Here as a stream only: files attach to the phone's album.
        XCTAssertEqual(PushPlan(offer, local: [LocalAlbumRef(id: mine, dedupeKey: a.dedupeKey, hasFiles: false)]).items[0].action,
                       .fetch(target: mine, replacing: false))
        // Received before, changed on the Mac since: replace.
        XCTAssertEqual(PushPlan(offer, local: [LocalAlbumRef(id: mine, dedupeKey: a.dedupeKey, hasFiles: true,
                                                             receivedContentHash: "old")]).items[0].action,
                       .fetch(target: mine, replacing: true))
        XCTAssertEqual(PushPlan(offer, local: []).items[0].action, .fetch(target: nil, replacing: false))
        XCTAssertTrue(PushPlan.fits(1, available: nil), "unknown free space doesn't refuse")
    }
}
