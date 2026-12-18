import XCTest
import Foundation
@testable import Cabin
import CabinCore

final class RecapTopFiveTests: XCTestCase {
    private func album(_ title: String, _ artist: String) -> Album {
        Album(title: title, artist: artist, year: "", format: "", lossless: false, g0: 0.2, g1: 0.08)
    }
    private func plays(_ n: Int, _ album: String, _ artist: String, _ track: String) -> [PlayEvent] {
        let d = DateComponents(calendar: Calendar(identifier: .gregorian), year: 2026, month: 5, day: 3, hour: 12).date!
        return (0..<n).map { _ in
            PlayEvent(albumTitle: album, artist: artist, trackTitle: track, date: d, seconds: 200, duration: 200)
        }
    }

    func testTopArtistsAndSongs() {
        let albums = [album("A1", "Ann"), album("A2", "Ann"), album("B1", "Bob"), album("C1", "Cy")]
        let history = plays(3, "A1", "Ann", "Song x") + plays(2, "A2", "Ann", "Song y")
            + plays(4, "B1", "Bob", "Song z") + plays(1, "B1", "Bob", "Song w")
            + plays(1, "C1", "Cy", "Song v") + plays(9, "Gone", "Nobody", "Not in library")
        let r = RecapBuilder.build(year: 2026, albums: albums, history: history,
                                   calendar: Calendar(identifier: .gregorian))

        XCTAssertEqual(r.topArtists.map(\.name), ["Ann", "Bob", "Cy"])
        XCTAssertEqual(r.topArtists.map(\.plays), [5, 5, 1])
        XCTAssertEqual(r.topArtists.first?.item.title, "A1")   // their most-played album

        XCTAssertEqual(r.topTracks.map(\.title), ["Song z", "Song x", "Song y", "Song w", "Song v"])
        XCTAssertEqual(r.topTracks.first?.plays, 4)
        XCTAssertEqual(r.topTracks.first?.album.title, "B1")

        let card = RecapShare.card(for: r, name: "Me")
        XCTAssertEqual(card.tr?.count, 3)
        XCTAssertEqual(card.ts?.first?.al, "B1")
    }
}
