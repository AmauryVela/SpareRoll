import XCTest
@testable import PhotosTracker

final class CompareSummaryTests: XCTestCase {
    func testCountsEveryGroupEvenWhenEmpty() {
        let rows = [CompareResult(group: "nowhere", path: "/a", size: 1, detail: ""),
                    CompareResult(group: "on_ssd", path: "/b", size: 1, detail: ""),
                    CompareResult(group: "on_ssd", path: "/c", size: 1, detail: "")]
        let s = compareSummary(rows)
        XCTAssertTrue(s.contains("2 already on the backup location"))
        XCTAssertTrue(s.contains("1 nowhere else"))
        XCTAssertTrue(s.hasSuffix("0 only in iCloud"))
    }
}
