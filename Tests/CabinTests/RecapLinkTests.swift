import XCTest
@testable import Cabin

final class RecapLinkTests: XCTestCase {
    /// New links carry the id in the query (chat previews drop `#…`); old `#c` links still open.
    func testReadsQueryAndFragmentForms() {
        let base = "https://02-alt.github.io/bandcamp-player/r/"
        XCTAssertEqual(RecapShare.fragment(of: URL(string: base + "?c=soPntfgayX")!), "csoPntfgayX")
        XCTAssertEqual(RecapShare.fragment(of: URL(string: base + "?c=soPntfgayX&at=time")!), "csoPntfgayX")
        XCTAssertEqual(RecapShare.fragment(of: URL(string: base + "#csoPntfgayX")!), "csoPntfgayX")
        XCTAssertEqual(RecapShare.fragment(of: URL(string: "cabin://recap#csoPntfgayX")!), "csoPntfgayX")
        XCTAssertEqual(RecapShare.fragment(of: URL(string: base + "#zABC")!), "zABC")
        XCTAssertNil(RecapShare.fragment(of: URL(string: base)!))
    }
}
