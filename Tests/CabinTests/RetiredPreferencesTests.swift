import XCTest
@testable import Cabin

final class RetiredPreferencesTests: XCTestCase {
    /// Settings saved by an older Cabin for removed features (Listening marks, Vinyl Crackle, the
    /// Turntable mini player) are dropped, and the rest of the defaults are left alone.
    func testRetiredPreferencesAreDropped() throws {
        let suite = "RetiredPreferencesTests.\(UUID().uuidString)"
        let d = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { d.removePersistentDomain(forName: suite) }
        d.set(true, forKey: "listeningMarks")
        d.set(true, forKey: "vinylCrackle")
        d.set("turntable", forKey: "cabin.miniStyle")
        d.set("Tube Warmth", forKey: "cabin.roomPreset")

        AppState.dropRetiredPreferences(in: d)

        for key in AppState.retiredPreferenceKeys { XCTAssertNil(d.object(forKey: key), key) }
        XCTAssertEqual(d.string(forKey: "cabin.roomPreset"), "Tube Warmth")
        AppState.dropRetiredPreferences(in: d)   // a second launch is a no-op
    }
}
