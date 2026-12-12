import XCTest
@testable import SpareRoll

@MainActor
final class RawDetectionTests: XCTestCase {
    private func item(_ kinds: [String]?, shared: Bool? = nil, inLibrary: Bool? = true, replacedBy: String? = nil) -> Item {
        var i = Item(uuid: UUID().uuidString, filename: "PHOTO1.JPG", type: "photo", sizeBytes: 1, date: nil, inIcloud: nil, durationSeconds: nil,
                     inLibrary: inLibrary, exported: nil, exportedPath: nil, lastSeen: nil, exportedAt: nil,
                     albums: nil, favorite: nil, screenshot: nil, shared: shared, kinds: kinds, hidden: nil)
        i.replacedBy = replacedBy
        return i
    }

    func testCountsPairsAndRawOnlyButNotSharedOrDeleted() {
        let items = [item(["raw_jpeg"]), item(["raw"]), item(["live_photo"]), item(nil),
                     item(["raw_jpeg"], shared: true), item(["raw"], inLibrary: false)]
        XCTAssertEqual(rawPhotoCount(items), 2)
    }

    func testReplacedPhotoKeepsRawUIAvailable() {
        XCTAssertEqual(rawPhotoCount([item(["raw_jpeg"], inLibrary: false, replacedBy: "x")]), 1)
    }

    func testNoRawMeansNoRawUI() {
        let store = Store()
        XCTAssertFalse(store.hasRaw)
        XCTAssertFalse(store.rawExplainerDue)
    }

    func testExplainerShowsOnceAndNotOverAnotherSheet() {
        XCTAssertTrue(shouldExplainRaw(count: 3, seen: false, blocked: false))
        XCTAssertFalse(shouldExplainRaw(count: 0, seen: false, blocked: false))
        XCTAssertFalse(shouldExplainRaw(count: 3, seen: true, blocked: false))
        XCTAssertFalse(shouldExplainRaw(count: 3, seen: false, blocked: true))
    }

    func testDecideLaterShowsTheSheetAgainNextLaunchKeepBothDoesNot() {
        XCTAssertTrue(shouldExplainRaw(count: 3, seen: true, later: true, blocked: false))
        XCTAssertFalse(shouldExplainRaw(count: 3, seen: true, later: false, blocked: false))
        XCTAssertFalse(shouldExplainRaw(count: 3, seen: true, later: true, shownThisLaunch: true, blocked: false))
    }
}
