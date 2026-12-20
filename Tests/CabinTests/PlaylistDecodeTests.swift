import XCTest
@testable import Cabin

/// One record that can't be read must never cost the user their whole playlists file.
final class PlaylistDecodeTests: XCTestCase {
    func testRemovedSmartRuleLeavesAnOrdinaryPlaylist() throws {
        let json = #"[{"name":"Chill tempo","tracks":[],"smart":{"tempo":{"_0":"chill"}}},{"name":"Best of 2026","smart":{"bestOf":{"year":2026}}}]"#
        let lists = try JSONDecoder().decode([Playlist].self, from: Data(json.utf8))
        XCTAssertEqual(lists.map(\.name), ["Chill tempo", "Best of 2026"])
        XCTAssertNil(lists[0].smart)
        XCTAssertEqual(lists[1].smart, .bestOf(year: 2026, month: nil))
    }
}
