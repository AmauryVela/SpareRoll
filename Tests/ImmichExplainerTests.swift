import XCTest
@testable import SpareRoll

final class ImmichExplainerTests: XCTestCase {
    func testImmichNeedsBothURLAndKey() {
        XCTAssertTrue(immichConfigured(url: "http://nas:2283", keyStored: true))
        XCTAssertFalse(immichConfigured(url: "", keyStored: true))
        XCTAssertFalse(immichConfigured(url: "  ", keyStored: true))
        XCTAssertFalse(immichConfigured(url: "http://nas:2283", keyStored: false))
    }

    func testExplainerOnlyBeforeItWasSeen() {
        XCTAssertTrue(shouldExplainImmich(seen: false))
        XCTAssertFalse(shouldExplainImmich(seen: true))
    }
}
