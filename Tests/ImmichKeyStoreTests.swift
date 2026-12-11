import XCTest
@testable import PhotosTracker

final class ImmichKeyStoreTests: XCTestCase {
    func testKeyRoundTripsInMemoryUnderTests() {
        XCTAssertTrue(isRunningTests)
        setImmichAPIKey("fake-key")
        XCTAssertEqual(immichAPIKey(), "fake-key")
        XCTAssertTrue(immichKeyStored())
        setImmichAPIKey("")
        XCTAssertFalse(immichKeyStored())
    }
}
