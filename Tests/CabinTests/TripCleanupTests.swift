import XCTest
import Foundation
@testable import Cabin
import CabinCore

/// A trip clean-up removes only the albums Cabin picked for the trip — never the user's own
/// downloads, and never an album the user downloaded themselves after Cabin picked it.
final class TripCleanupTests: XCTestCase {
    private func album(_ title: String, downloaded: Bool, source: Album.Source = .bandcamp) -> Album {
        var a = Album(title: title, artist: "A", year: "", format: "FLAC", lossless: true, g0: 0.2, g1: 0.08)
        a.source = source
        a.bandcampDownloadURL = "https://bandcamp.com/download?id=\(title)"
        if downloaded { a.localTracks = [URL(fileURLWithPath: "/tmp/A - \(title)/01.flac")] }
        return a
    }

    func testOnlyDownloadedTripPicksAreCleared() {
        let picked = album("Picked", downloaded: true)
        let pickedNotYet = album("Picked, failed", downloaded: false)
        let mine = album("Mine", downloaded: true)
        var trip = TripSet()
        trip.add([picked.id, pickedNotYet.id], alreadyDownloaded: [mine.id], ends: Date())
        let targets = AppState.tripCleanupTargets(in: [picked, pickedNotYet, mine], trip: trip)
        XCTAssertEqual(targets.map(\.title), ["Picked"])
    }

    func testAlbumsDownloadedBeforeTheTripNeverJoinIt() {
        let mine = album("Mine", downloaded: true)
        let pick = album("Pick", downloaded: true)
        var trip = TripSet()
        trip.add([mine.id, pick.id], alreadyDownloaded: [mine.id])
        XCTAssertEqual(AppState.tripCleanupTargets(in: [mine, pick], trip: trip).map(\.title), ["Pick"])
    }

    func testClaimedAlbumSurvivesTheCleanUp() {
        let a = album("Claimed", downloaded: true), b = album("Trip", downloaded: true)
        var trip = TripSet()
        trip.add([a.id, b.id], alreadyDownloaded: [])
        trip.claim(a.id)   // the user downloaded it themselves
        XCTAssertEqual(AppState.tripCleanupTargets(in: [a, b], trip: trip).map(\.title), ["Trip"])
    }

    func testImportedFilesAreNeverTripDownloads() {
        let imported = album("Imported", downloaded: true, source: .local)
        var trip = TripSet()
        trip.add([imported.id], alreadyDownloaded: [])
        XCTAssertTrue(AppState.tripCleanupTargets(in: [imported], trip: trip).isEmpty)
    }

    func testNoTripClearsNothing() {
        XCTAssertTrue(AppState.tripCleanupTargets(in: [album("X", downloaded: true)], trip: TripSet()).isEmpty)
    }
}
