import XCTest
@testable import PhotosTracker

final class OnboardingTests: XCTestCase {
    func testShownOnceAndOnlyBeforeTheFirstScan() {
        XCTAssertTrue(shouldShowOnboarding(seen: false, loaded: true, scanned: false))
        XCTAssertFalse(shouldShowOnboarding(seen: true, loaded: true, scanned: false))
        XCTAssertFalse(shouldShowOnboarding(seen: false, loaded: true, scanned: true))
        XCTAssertFalse(shouldShowOnboarding(seen: false, loaded: false, scanned: false), "the DB isn't read yet")
    }

    func testDestinationWarnings() {
        XCTAssertEqual(backupWarnings(free: 63, needed: 1_000, sameDiskAsLibrary: true),
                       [.notEnoughSpace(free: 63, needed: 1_000), .sameDiskAsLibrary])
        XCTAssertTrue(backupWarnings(free: 2_000, needed: 1_000, sameDiskAsLibrary: false).isEmpty)
        XCTAssertTrue(backupWarnings(free: 5, needed: 0, sameDiskAsLibrary: false).isEmpty, "library size unknown before the first scan")
    }

    func testEmptyStateNeverCoversRows() {
        XCTAssertEqual(emptyState(loaded: true, scanned: false, rowsEmpty: true, locationConnected: false, pendingList: true), .neverScanned)
        XCTAssertEqual(emptyState(loaded: true, scanned: true, rowsEmpty: true, locationConnected: false, pendingList: true), .noLocation)
        XCTAssertEqual(emptyState(loaded: true, scanned: true, rowsEmpty: true, locationConnected: true, pendingList: true), .nothingToBackUp)
        XCTAssertNil(emptyState(loaded: true, scanned: true, rowsEmpty: true, locationConnected: true, pendingList: false), "an empty search isn't 'all backed up'")
        XCTAssertNil(emptyState(loaded: true, scanned: true, rowsEmpty: false, locationConnected: false, pendingList: true))
    }
}
