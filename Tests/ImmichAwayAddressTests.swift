import XCTest
@testable import SpareRoll

final class ImmichAwayAddressTests: XCTestCase {
    private func pick(home: String = "http://home", away: String = "http://away", up: Set<String>) async -> String {
        await immichPickBase(home: home, away: away) { up.contains($0) }
    }

    func testHomeAnswers() async {
        let b = await pick(up: ["http://home", "http://away"])
        XCTAssertEqual(b, "http://home")
    }

    func testHomeFailsAwayAnswers() async {
        let b = await pick(up: ["http://away"])
        XCTAssertEqual(b, "http://away")
    }

    func testHomeFailsNoAwaySet() async {
        let b = await pick(away: "", up: [])
        XCTAssertEqual(b, "http://home")
    }

    func testBothFailKeepsHomeForTheUsualError() async {
        let b = await pick(up: [])
        XCTAssertEqual(b, "http://home")
    }
}
