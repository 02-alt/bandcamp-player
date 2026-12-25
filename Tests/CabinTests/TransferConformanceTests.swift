import XCTest
import CabinCore
@testable import Cabin

/// The app's Album/Playlist in CabinCore's portable terms (CloudSync + Wi-Fi transfer).
final class TransferConformanceTests: XCTestCase {
    func testAlbumRoundTripsWithoutDeviceFields() throws {
        var a = Album(title: "LP", artist: "A", year: "2024", format: "FLAC", lossless: true, g0: 0.2, g1: 0.1)
        a.source = .bandcamp
        a.bandcampItemURL = "https://a.bandcamp.com/album/lp"
        a.localTracks = [URL(fileURLWithPath: "/Users/me/Music/Vinyl/A - LP/01.flac")]
        a.artworkData = Data([9, 9])
        a.isFavourite = true
        XCTAssertEqual(a.portableSource, .bandcamp)

        let enc = try PortableAlbumCodec.encode(a)
        XCTAssertEqual(enc.artwork, Data([9, 9]))
        let here = [URL(fileURLWithPath: "/var/mobile/Documents/Vinyl/A - LP/01.flac")]
        let back = try PortableAlbumCodec.decode(Album.self, metadata: enc.metadata, artwork: nil, files: here, singleFile: false)
        XCTAssertEqual(back.id, a.id)
        XCTAssertEqual(back.localTracks, here)
        XCTAssertNil(back.artworkData)
        XCTAssertTrue(back.isFavourite)
        XCTAssertEqual(back.dedupeKey, a.dedupeKey)
    }

    func testPlaylistAndSetRemapAlbumIDs() {
        let old = UUID(), new = UUID(), other = UUID()
        var p = Playlist(name: "Mix", tracks: [
            PlaylistTrack(albumID: old, albumTitle: "LP", artist: "A", title: "1", trackIndex: 0),
            PlaylistTrack(albumID: other, albumTitle: "X", artist: "B", title: "2", trackIndex: 3),
        ])
        XCTAssertEqual(p.referencedAlbumIDs, [old, other])
        p.remapAlbumIDs { $0 == old ? new : nil }
        XCTAssertEqual(p.tracks.map(\.albumID), [new, other])

        var s = Playlist(name: "Box", kind: .set, albumRefs: [SetAlbum(id: old, title: "LP", artist: "A")])
        XCTAssertEqual(s.portableKind, .set)
        s.remapAlbumIDs { $0 == old ? new : nil }
        XCTAssertEqual(s.albumRefs.map(\.id), [new])
    }
}
