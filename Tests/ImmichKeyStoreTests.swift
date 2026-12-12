import XCTest
@testable import SpareRoll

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
