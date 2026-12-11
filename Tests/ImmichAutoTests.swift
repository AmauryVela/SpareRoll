import XCTest
@testable import PhotosTracker

final class ImmichAutoTests: XCTestCase {
    func testAutoActionDecisions() {
        func a(enabled: Bool = true, configured: Bool = true, exported: Int = 3, paused: Bool = false, pending: Bool = false) -> ImmichAutoAction {
            immichAutoAction(enabled: enabled, configured: configured, exported: exported, paused: paused, pending: pending)
        }
        XCTAssertEqual(a(enabled: false), .skip)
        XCTAssertEqual(a(configured: false), .skip)
        XCTAssertEqual(a(exported: 0), .skip)
        XCTAssertEqual(a(paused: true), .skip)
        XCTAssertEqual(a(), .schedule)
        XCTAssertEqual(a(pending: true), .restart)  // coalesces into one pending sync
        XCTAssertEqual(a(exported: 0, pending: true), .skip)  // nothing new: the waiting one stays
    }

    func testRetryOnlyOnceAndOnlyWhenMissing() {
        XCTAssertTrue(immichAutoRetryDue(notFound: 5, attempt: 0))
        XCTAssertFalse(immichAutoRetryDue(notFound: 5, attempt: 1))
        XCTAssertFalse(immichAutoRetryDue(notFound: 0, attempt: 0))
        XCTAssertFalse(immichAutoRetryDue(notFound: nil, attempt: 0))
    }

    func testLibraryMatchesBackupFolder() {
        let libs: [[String: Any]] = [["id": "a", "importPaths": ["/mnt/library/"]], ["id": "b", "importPaths": ["/mnt/other"]], ["id": "c", "importPaths": ["/mnt/library/Photos"]]]
        XCTAssertEqual(immichLibraryIDs(libs, root: "/mnt/library"), ["a", "c"])
        XCTAssertEqual(immichLibraryIDs(libs, root: "/mnt/library/Videos"), ["a"])
        XCTAssertEqual(immichLibraryIDs(libs, root: "/mnt/library2"), [])
    }
}
