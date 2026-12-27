import CryptoKit
import Network
import XCTest
import CabinCore
@testable import Cabin

/// M2 over loopback: the app's library adapter behind CabinCore's server, pulled by the client
/// the iPhone will use.
final class TransferServeTests: XCTestCase {
    @MainActor
    func testServesManifestCoverAndFilesFromAppAlbums() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("serve-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let audio = Data((0..<1_500_000).map { UInt8(truncatingIfNeeded: $0 &* 13) })
        let track = dir.appendingPathComponent("01 Song.flac")
        try audio.write(to: track)

        var imported = Album(title: "LP", artist: "A", year: "2024", format: "FLAC", lossless: true, g0: 0.2, g1: 0.1)
        imported.localTracks = [track]
        imported.artworkData = Data(repeating: 7, count: 2048)
        var bandcamp = Album(title: "Stream", artist: "B", year: "2023", format: "MP3", lossless: false, g0: 0.2, g1: 0.1)
        bandcamp.source = .bandcamp
        bandcamp.bandcampItemURL = "https://b.bandcamp.com/album/stream"
        let empty = Album(title: "Nothing", artist: "C", year: "", format: "", lossless: false, g0: 0, g1: 0)
        let mix = Playlist(name: "Mix", tracks: [PlaylistTrack(albumID: imported.id, albumTitle: "LP", artist: "A", title: "Song", trackIndex: 0),
                                                 PlaylistTrack(albumID: bandcamp.id, albumTitle: "Stream", artist: "B", title: "S", trackIndex: 0)])
        let bcOnly = Playlist(name: "BC", tracks: [PlaylistTrack(albumID: bandcamp.id, albumTitle: "Stream", artist: "B", title: "S", trackIndex: 0)])

        let mac = TransferDevice(id: UUID(), name: "Mac")
        let library = AppTransferLibrary(device: mac, hashes: FileHashCache()) {
            Unchecked(value: ([imported, bandcamp, empty], [mix, bcOnly]))
        }
        let server = TransferServer(device: mac, library: library)
        let key = TransferKey(identity: "dev.v1:test", secret: SymmetricKey(size: .bits256))
        let listener = try TransferListener(keys: [key], loopbackOnly: true)
        let port = try await listener.start { conn in Task { try? await server.serve(conn) } }
        defer { listener.cancel() }

        let client = try await TransferClient.connect(to: .hostPort(host: "127.0.0.1", port: port), keys: [key],
                                                      me: TransferDevice(id: UUID(), name: "iPhone"))
        let m = try await client.manifest()
        XCTAssertEqual(m.albums.map(\.id), [imported.id], "only imports with files; Bandcamp reaches the phone by itself")
        XCTAssertEqual(m.album(imported.id)?.files.map(\.name), ["01 Song.flac"])
        XCTAssertEqual(m.playlists.map(\.albumIDs), [[imported.id]], "Bandcamp tracks dropped, Bandcamp-only playlist gone")
        XCTAssertEqual(m.playlists.first?.itemCount, 1)

        let cover = try await client.cover(album: imported.id)
        XCTAssertEqual(cover, imported.artworkData)
        let dest = dir.appendingPathComponent("phone/01 Song.flac")
        try await client.download(album: imported.id, fileIndex: 0, to: dest)
        XCTAssertEqual(try Data(contentsOf: dest), audio)
        client.close()
    }

    @MainActor
    func testSleepAssertionSpansOverlappingTransfers() {
        let s = TransferSleepAssertion()
        s.begin(); s.begin()
        XCTAssertTrue(s.isHeld)
        s.end()
        XCTAssertTrue(s.isHeld)
        s.end()
        XCTAssertFalse(s.isHeld)
        s.end()
        XCTAssertFalse(s.isHeld)
    }
}

/// "Keep sharing from the menu bar": on by default, but only while sharing is on.
final class TransferKeepRunningTests: XCTestCase {
    func testKeepsRunningOnlyWhileSharingAndDefaultsOn() {
        let d = UserDefaults.standard
        let saved = (d.object(forKey: TransferHost.enabledKey), d.object(forKey: TransferHost.keepInMenuBarKey))
        defer {
            d.set(saved.0, forKey: TransferHost.enabledKey)
            d.set(saved.1, forKey: TransferHost.keepInMenuBarKey)
        }
        d.removeObject(forKey: TransferHost.keepInMenuBarKey)
        d.set(false, forKey: TransferHost.enabledKey)
        XCTAssertFalse(TransferHost.keepsRunningInMenuBar)
        d.set(true, forKey: TransferHost.enabledKey)
        XCTAssertTrue(TransferHost.keepsRunningInMenuBar, "on by default once sharing is on")
        d.set(false, forKey: TransferHost.keepInMenuBarKey)
        XCTAssertFalse(TransferHost.keepsRunningInMenuBar)
    }
}

/// The manifest must fit one 32 MB control frame: album edit history stays on the Mac, and
/// playlist ref covers are stripped by CabinCore (a real library hit 47 MB and the iPhone
/// dropped the connection).
final class TransferManifestSlimTests: XCTestCase {
    func testManifestDropsEditHistoryAndPlaylistRefCovers() async throws {
        let blob = Data(count: 400_000)
        var album = Album(title: "A", artist: "B", year: "", format: "", lossless: false, g0: 0, g1: 0)
        album.history = [AlbumEdit(date: Date(), summary: "x", snapshot: album.metadata)]
        album.artworkData = blob
        let a = AppTransferLibrary.slim(album)
        XCTAssertTrue(a.history.isEmpty)
        XCTAssertEqual(a.artworkData, blob, "the album cover itself still ships")

        var list = Playlist(name: "Mix", tracks: [PlaylistTrack(albumID: album.id, albumTitle: "A", artist: "B",
                                                                title: "T", trackIndex: 0, artworkData: blob)])
        list.albumRefs = [SetAlbum(id: album.id, title: "A", artist: "B", artworkData: blob)]
        let entry = try LibraryManifestBuilder().entry(for: list)
        let back = try LibraryManifestBuilder.decodePlaylist(Playlist.self, from: entry, remap: [:])
        XCTAssertNil(back.tracks[0].artworkData)
        XCTAssertNil(back.albumRefs[0].artworkData)
        XCTAssertEqual(back.tracks[0].albumID, album.id)
    }
}

final class TransferBatchTests: XCTestCase {
    func testReceivedAlbumsAreTheWholeOnesOnly() {
        let phone = TransferDevice(id: UUID(), name: "iPhone")
        let a = UUID(), b = UUID(), c = UUID()
        let count: (UUID) -> Int = { $0 == a ? 2 : 1 }
        var batch = TransferBatch(device: phone)
        batch.started(album: a, file: 0); batch.started(album: a, file: 1)
        batch.finished(album: a, file: 0, completed: true)
        XCTAssertFalse(batch.isIdle)
        XCTAssertEqual(batch.received(fileCount: count), [], "still sending")
        batch.finished(album: a, file: 1, completed: true)
        batch.started(album: b, file: 0); batch.finished(album: b, file: 0, completed: false)
        batch.started(album: c, file: 0)
        batch.finished(album: c, file: 0, completed: true)
        batch.finished(album: c, file: 0, completed: true)   // a duplicate end is ignored
        XCTAssertTrue(batch.isIdle)
        XCTAssertEqual(batch.albums, [a, b, c])
        XCTAssertEqual(batch.received(fileCount: count), [a, c], "b failed")
        XCTAssertEqual(batch.done(c), 1)
        XCTAssertEqual(batch.deviceName, "iPhone")
        XCTAssertEqual(TransferBatch.summary(titles: ["LP"], device: "iPhone"), "Sent \u{201C}LP\u{201D} to iPhone")
        XCTAssertEqual(TransferBatch.summary(titles: ["A", "B", "C"], device: "iPhone"), "Sent 3 albums to iPhone")
    }
}

/// When the "Sent to iPhone" moment fires for a pull: once per session, whole albums only.
final class TransferPullTriggerTests: XCTestCase {
    private let phone = TransferDevice(id: UUID(), name: "Test iPhone")

    private func pull(_ p: inout TransferPulls, _ album: UUID, files: Range<Int>, completed: Bool = true,
                      device: TransferDevice? = nil) -> UUID? {
        var idle: UUID?
        for i in files {
            p.started(device ?? phone, album: album, file: i)
            idle = p.finished(device ?? phone, album: album, file: i, completed: completed)
        }
        return idle
    }

    func testOneNoticePerSessionListingEveryAlbumInOrder() throws {
        let a = UUID(), b = UUID()
        var p = TransferPulls()
        let count: (UUID) -> Int = { _ in 3 }
        XCTAssertEqual(pull(&p, a, files: 0..<3), phone.id, "idle between albums")
        XCTAssertEqual(p.quietPeriod(for: phone.id, fileCount: count), TransferPulls.quietPeriod)
        // The next album starts within the quiet period: still the same session.
        p.started(phone, album: b, file: 0)
        XCTAssertNil(p.quietPeriod(for: phone.id, fileCount: count), "busy: no countdown")
        XCTAssertNil(p.close(phone.id, fileCount: count), "a busy session doesn't end")
        _ = p.finished(phone, album: b, file: 0, completed: true)
        _ = pull(&p, b, files: 1..<3)
        let end = try XCTUnwrap(p.close(phone.id, fileCount: count))
        XCTAssertEqual(end.albums, [a, b])
        XCTAssertEqual(end.device, "Test iPhone")
        XCTAssertTrue(p.batches.isEmpty)
        XCTAssertNil(p.close(phone.id, fileCount: count), "announced once")
    }

    func testStoppedBetweenFilesAnnouncesNothingThenTheResume() throws {
        let a = UUID()
        var p = TransferPulls()
        let count: (UUID) -> Int = { _ in 4 }
        _ = pull(&p, a, files: 0..<2)
        XCTAssertEqual(p.quietPeriod(for: phone.id, fileCount: count), TransferPulls.partwayQuietPeriod,
                       "partway: wait longer (converting the next file, or stopped)")
        XCTAssertEqual(try XCTUnwrap(p.close(phone.id, fileCount: count)).albums, [], "cancelled: nothing")
        // The iPhone resumes later and asks only for the rest.
        _ = pull(&p, a, files: 2..<4)
        XCTAssertEqual(p.batches.first?.done(a), 4)
        XCTAssertEqual(try XCTUnwrap(p.close(phone.id, fileCount: count)).albums, [a])
    }

    func testFailedPullsAnnounceNothingButARetryThatLandsCounts() throws {
        let a = UUID(), b = UUID()
        var p = TransferPulls()
        let count: (UUID) -> Int = { _ in 2 }
        _ = pull(&p, a, files: 0..<2, completed: false)
        XCTAssertEqual(try XCTUnwrap(p.close(phone.id, fileCount: count)).albums, [], "failed: nothing")

        _ = pull(&p, b, files: 0..<1)
        _ = pull(&p, b, files: 1..<2, completed: false)   // dropped mid-file…
        _ = pull(&p, b, files: 1..<2)                     // …and retried
        XCTAssertEqual(try XCTUnwrap(p.close(phone.id, fileCount: count)).albums, [b])
    }

    func testEachIPhoneHasItsOwnSession() throws {
        let other = TransferDevice(id: UUID(), name: "iPad")
        let a = UUID(), b = UUID()
        var p = TransferPulls()
        let count: (UUID) -> Int = { _ in 1 }
        _ = pull(&p, a, files: 0..<1)
        p.started(other, album: b, file: 0)
        XCTAssertEqual(try XCTUnwrap(p.close(phone.id, fileCount: count)).albums, [a])
        XCTAssertNil(p.close(other.id, fileCount: count), "the iPad is still pulling")
        _ = p.finished(other, album: b, file: 0, completed: true)
        XCTAssertEqual(try XCTUnwrap(p.close(other.id, fileCount: count)).device, "iPad")
    }
}

@MainActor
final class TransferPushJobTests: XCTestCase {
    private func host() -> TransferHost {
        TransferHost(trust: TransferTrust(pairing: PairingStore(store: InMemorySecretStore()),
                                          account: AccountTrust(store: UnavailableSecretStore())))
    }

    func testJobFollowsTheIPhonesAnswers() {
        let h = host()
        let phone = TransferDevice(id: UUID(), name: "iPhone")
        let a = UUID(), b = UUID()
        h.handlePush(.pushSubscribed(phone))
        XCTAssertEqual(h.pushTargets, [phone])

        h.pushJob = PushJob(albums: [a, b], playlists: [], skipped: 0, device: phone, phase: .offered)
        let id = h.pushJob!.id
        h.handlePush(.pushReply(device: phone, PushReply(offerID: UUID(), accepted: false)))
        XCTAssertEqual(h.pushJob?.phase, .offered, "another offer's answer is ignored")
        h.handlePush(.pushReply(device: phone, PushReply(offerID: id, accepted: true)))
        XCTAssertEqual(h.pushJob?.phase, .receiving)
        h.handlePush(.pushProgress(device: phone, PushProgress(offerID: id, albumID: a, state: .receiving, received: 5, total: 10)))
        XCTAssertEqual(h.pushJob?.finished, 0)
        h.handlePush(.pushProgress(device: phone, PushProgress(offerID: id, albumID: a, state: .received)))
        XCTAssertEqual(h.pushJob?.finished, 1)
        h.handlePush(.pushUnsubscribed(phone))
        XCTAssertEqual(h.pushJob?.phase, .waiting, "the iPhone left mid-job: offer again when it's back")
        XCTAssertEqual(h.pushTargets, [])
        h.pushJob?.phase = .receiving
        h.handlePush(.pushProgress(device: phone, PushProgress(offerID: id, albumID: b, state: .alreadyOnDevice)))
        XCTAssertEqual(h.pushJob?.phase, .done)
        XCTAssertTrue(h.pushJob!.isOver)
    }

    func testDeclinedAndCancelledFromTheIPhone() {
        let h = host()
        let phone = TransferDevice(id: UUID(), name: "iPhone")
        h.pushJob = PushJob(albums: [UUID()], playlists: [], skipped: 0, device: phone, phase: .offered)
        h.handlePush(.pushReply(device: phone, PushReply(offerID: h.pushJob!.id, accepted: false, message: "Not enough space on iPhone")))
        XCTAssertEqual(h.pushJob?.phase, .declined("Not enough space on iPhone"))

        h.pushJob = PushJob(albums: [UUID()], playlists: [], skipped: 0, device: phone, phase: .receiving)
        h.handlePush(.pushCancelled(device: phone, offerID: h.pushJob!.id))
        XCTAssertEqual(h.pushJob?.phase, .cancelled("Stopped on your iPhone."))
    }

    func testOnlyImportedAlbumsWithFilesArePushable() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("push-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let f = dir.appendingPathComponent("01.flac")
        try Data(count: 10).write(to: f)
        var imported = Album(title: "LP", artist: "A", year: "", format: "FLAC", lossless: true, g0: 0, g1: 0)
        imported.localTracks = [f]
        var bandcamp = imported
        bandcamp.id = UUID()
        bandcamp.source = .bandcamp
        let empty = Album(title: "None", artist: "B", year: "", format: "", lossless: false, g0: 0, g1: 0)
        XCTAssertTrue(TransferHost.isPushable(imported))
        XCTAssertFalse(TransferHost.isPushable(bandcamp), "Bandcamp albums reach the iPhone through Bandcamp")
        XCTAssertFalse(TransferHost.isPushable(empty))
    }
}

final class AlbumExportTests: XCTestCase {
    func testCabinAlbumCarriesTheAlbumTheIPhoneDecodes() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("export-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let t1 = dir.appendingPathComponent("01 Intro.flac"), t2 = dir.appendingPathComponent("02 Song.flac")
        try Data(repeating: 1, count: 4000).write(to: t1)
        try Data(repeating: 2, count: 6000).write(to: t2)
        var album = Album(title: "LP", artist: "A", year: "2024", format: "FLAC", lossless: true, g0: 0.2, g1: 0.1)
        album.localTracks = [t1, t2]
        album.artworkData = Data([0x89, 0x50, 0x4E, 0x47]) + Data(repeating: 9, count: 100)
        album.history = [AlbumEdit(date: Date(), summary: "x", snapshot: album.metadata)]

        let out = dir.appendingPathComponent("out")
        let urls = try AlbumExport.writeSync([album, album], into: out)
        XCTAssertEqual(urls.map(\.lastPathComponent), ["A - LP.cabinalbum", "A - LP 2.cabinalbum"], "never overwrites")

        let names = try CabinAlbumArchive.members(of: urls[0]).map(\.name)
        XCTAssertEqual(names, ["manifest.json", "cover.png", "01 Intro.flac", "02 Song.flac"])
        let manifest = try JSONSerialization.jsonObject(with: CabinAlbumArchive.data(of: "manifest.json", in: urls[0])) as! [String: Any]
        let albumJSON = try JSONSerialization.data(withJSONObject: manifest["album"]!)
        let back = try PortableAlbumCodec.decode(Album.self, metadata: albumJSON, artwork: nil, files: [], singleFile: false)
        XCTAssertEqual(back.id, album.id)
        XCTAssertEqual(back.year, "2024")
        XCTAssertTrue(back.history.isEmpty, "edit history stays on the Mac")
        XCTAssertEqual(try CabinAlbumArchive.data(of: "02 Song.flac", in: urls[0]), Data(repeating: 2, count: 6000))
    }
}

import AVFoundation

final class TransferTranscoderTests: XCTestCase {
    var dir: URL!
    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("transcode-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }
    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: dir) }

    /// One second of a 24-bit stereo sine at 48 kHz.
    private func makeWAV() throws -> URL {
        let url = dir.appendingPathComponent("01 Tone.wav")
        let settings: [String: Any] = [AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 48_000, AVNumberOfChannelsKey: 2,
                                       AVLinearPCMBitDepthKey: 24, AVLinearPCMIsFloatKey: false, AVLinearPCMIsBigEndianKey: false]
        let file = try AVAudioFile(forWriting: url, settings: settings, commonFormat: .pcmFormatFloat32, interleaved: false)
        let buf = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 48_000)!
        buf.frameLength = 48_000
        for c in 0..<2 { for i in 0..<48_000 { buf.floatChannelData![c][i] = Float(sin(Double(i) * 0.0577 * Double(c + 1)) * 0.5) } }
        try file.write(from: buf)
        return url
    }

    private func samples(_ url: URL) throws -> (format: AVAudioFormat, frames: AVAudioFramePosition, data: [Float]) {
        let f = try AVAudioFile(forReading: url)
        let buf = AVAudioPCMBuffer(pcmFormat: f.processingFormat, frameCapacity: AVAudioFrameCount(f.length))!
        try f.read(into: buf)
        return (f.fileFormat, f.length, Array(UnsafeBufferPointer(start: buf.floatChannelData![0], count: Int(buf.frameLength))))
    }

    func testALACIsLosslessAndCached() async throws {
        let wav = try makeWAV()
        let t = TransferTranscoder(cache: dir.appendingPathComponent("cache"))
        let alac = try await t.converted(wav, to: .alac)
        XCTAssertEqual(alac.pathExtension, "m4a")
        let src = try samples(wav), out = try samples(alac)
        XCTAssertEqual(out.format.streamDescription.pointee.mFormatID, kAudioFormatAppleLossless)
        XCTAssertEqual(out.format.sampleRate, 48_000)
        XCTAssertEqual(out.frames, src.frames)
        XCTAssertEqual(out.data, src.data, "bit-exact")

        let stamp = try FileManager.default.attributesOfItem(atPath: alac.path)[.creationDate] as? Date
        let again = try await t.converted(wav, to: .alac)
        XCTAssertEqual(again, alac)
        XCTAssertEqual(try FileManager.default.attributesOfItem(atPath: again.path)[.creationDate] as? Date, stamp, "served from the cache")
        let original = try await t.converted(wav, to: .original)
        XCTAssertEqual(original, wav)
    }

    func testAACIsSmallerAndTheCacheTrims() async throws {
        let wav = try makeWAV()
        let t = TransferTranscoder(cache: dir.appendingPathComponent("cache"))
        let aac = try await t.converted(wav, to: .aac256)
        let out = try samples(aac)
        XCTAssertEqual(out.format.streamDescription.pointee.mFormatID, kAudioFormatMPEG4AAC)
        let size = { (u: URL) in (try FileManager.default.attributesOfItem(atPath: u.path)[.size] as! NSNumber).int64Value }
        XCTAssertLessThan(try size(aac), try size(wav) / 4)
        await t.trim(to: 0)
        XCTAssertFalse(FileManager.default.fileExists(atPath: aac.path))
    }

    func testServerSendsTheConvertedCopyUnderItsM4AName() async throws {
        let wav = try makeWAV()
        var album = Album(title: "Tones", artist: "A", year: "", format: "WAV", lossless: true, g0: 0, g1: 0)
        album.localTracks = [wav]
        let mac = TransferDevice(id: UUID(), name: "Mac")
        let tones = Unchecked(value: album)
        let library = AppTransferLibrary(device: mac, hashes: FileHashCache(),
                                         transcoder: TransferTranscoder(cache: dir.appendingPathComponent("cache"))) {
            Unchecked(value: ([tones.value], []))
        }
        let m = try await library.manifest()
        XCTAssertEqual(m.options?.convertUncompressedToALAC, true)
        let entry = try XCTUnwrap(m.album(album.id)?.files.first)
        let encoding = entry.encoding(for: m.options!)
        XCTAssertEqual(encoding, .alac)

        let server = TransferServer(device: mac, library: library)
        let key = TransferKey(identity: "dev.v1:test", secret: SymmetricKey(size: .bits256))
        let listener = try TransferListener(keys: [key], loopbackOnly: true)
        let port = try await listener.start { conn in Task { try? await server.serve(conn) } }
        defer { listener.cancel() }
        let client = try await TransferClient.connect(to: .hostPort(host: "127.0.0.1", port: port), keys: [key],
                                                      me: TransferDevice(id: UUID(), name: "iPhone"))
        defer { client.close() }
        let dest = dir.appendingPathComponent("phone/\(entry.deliveredName(for: encoding))")
        XCTAssertEqual(dest.lastPathComponent, "01 Tone.m4a")
        try await client.download(album: album.id, fileIndex: 0, encoding: encoding, to: dest)
        XCTAssertEqual(try samples(dest).data, try samples(wav).data)

        // MP3s are never converted.
        let mp3 = dir.appendingPathComponent("x.mp3")
        try Data(count: 10).write(to: mp3)
        var lossy = album
        lossy.id = UUID()
        lossy.localTracks = [mp3]
        let lossyID = lossy.id, boxed = Unchecked(value: lossy)
        let lossyLib = AppTransferLibrary(device: mac, hashes: FileHashCache()) { Unchecked(value: ([boxed.value], [])) }
        do { _ = try await lossyLib.file(album: lossyID, index: 0, encoding: .aac256); XCTFail() }
        catch { XCTAssertEqual((error as? TransferFailure)?.code, .unsupportedEncoding) }
    }
}
