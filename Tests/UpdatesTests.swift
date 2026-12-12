import XCTest
@testable import SpareRoll

final class UpdatesTests: XCTestCase {
    func testUpdateChecksAreOffUnderTests() {
        XCTAssertFalse(Updates.enabled)
    }
}
