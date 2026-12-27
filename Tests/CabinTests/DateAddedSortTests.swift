import XCTest
@testable import Cabin

/// The "Added" sort interleaves Bandcamp purchases and Mac imports by date (imports used to
/// all land at the end, because a sync re-inserts every Bandcamp album at the front).
final class DateAddedSortTests: XCTestCase {
    private func album(_ title: String, _ source: Album.Source, daysAgo: Double?) -> Album {
        var a = Album(title: title, artist: "A", year: "", format: "", lossless: false, g0: 0.2, g1: 0.1)
        a.source = source
        a.dateAdded = daysAgo.map { Date(timeIntervalSince1970: 1_800_000_000 - $0 * 86_400) }
        return a
    }

    func testMixedSourcesInterleaveByDate() {
        // Insertion order as after a Bandcamp sync: every Bandcamp album first, imports after.
        let list = [
            album("bc today", .bandcamp, daysAgo: 0),
            album("bc last week", .bandcamp, daysAgo: 7),
            album("bc last year", .bandcamp, daysAgo: 365),
            album("import yesterday", .local, daysAgo: 1),
            album("import last month", .local, daysAgo: 30),
        ]
        XCTAssertEqual(Album.sortedByDateAdded(list).map(\.title), [
            "bc today", "import yesterday", "bc last week", "import last month", "bc last year",
        ])
    }

    func testUndatedGoLastAndTiesKeepOrder() {
        let list = [
            album("undated 1", .bandcamp, daysAgo: nil),
            album("same A", .local, daysAgo: 2),
            album("undated 2", .local, daysAgo: nil),
            album("same B", .bandcamp, daysAgo: 2),
            album("newest", .local, daysAgo: 0),
        ]
        XCTAssertEqual(Album.sortedByDateAdded(list).map(\.title), [
            "newest", "same A", "same B", "undated 1", "undated 2",
        ])
    }

    func testBackfillReadsImportDateFromFile() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("song.mp3")
        try Data([0]).write(to: file)

        var imported = album("old import", .local, daysAgo: nil)
        imported.url = file
        let bandcamp = album("bc undated", .bandcamp, daysAgo: nil)
        var albums = [imported, bandcamp]
        Album.backfillImportDates(&albums)

        let d = try XCTUnwrap(albums[0].dateAdded)
        XCTAssertLessThan(abs(d.timeIntervalSinceNow), 300)
        XCTAssertNil(albums[1].dateAdded, "only imports are backfilled")
    }
}
