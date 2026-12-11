import XCTest
@testable import PhotosTracker

@MainActor
final class ClearActivityTests: XCTestCase {
    func testClearEmptiesListAndFileAndLaterEntriesStillSave() {
        let store = Store()
        store.logActivity("Test", summary: "s", symbol: "clock", ["a"])
        XCTAssertFalse(store.activity.isEmpty)
        store.clearActivity()
        XCTAssertTrue(store.activity.isEmpty)
        XCTAssertTrue(loadActivity().isEmpty)
        store.logActivity("After", summary: "s", symbol: "clock", [])
        XCTAssertEqual(loadActivity().map(\.title), ["After"])
        store.clearActivity()
    }
}
