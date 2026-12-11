import XCTest
@testable import PhotosTracker

final class DestinationNameTests: XCTestCase {
    func testVolumeNameOrLastFolder() {
        XCTAssertEqual(destinationName("/Volumes/Backup"), "Backup")
        XCTAssertEqual(destinationName("/Volumes/NAS/Photos Backup"), "NAS")
        XCTAssertEqual(destinationName("/Users/a/Backup"), "Backup")
    }
}

final class VerifySkippedTests: XCTestCase {
    func testSkippedLine() {
        XCTAssertEqual(parseVerifyLine("SKIPPED\t3 items are on SSD, which isn't connected: not checked."),
                       .skipped("3 items are on SSD, which isn't connected: not checked."))
    }
}
