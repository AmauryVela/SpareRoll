import XCTest
@testable import PhotosTracker

final class ControlCommandTests: XCTestCase {
    func testParsesKnownCommandsAndRejectsTheRest() throws {
        func parse(_ s: String) -> Result<ControlCommand, ControlError> { parseControlCommand(Data(s.utf8)) }
        XCTAssertEqual(try parse(#"{"cmd":"pause"}"#).get(), .pause)
        XCTAssertEqual(try parse(#"{"cmd":"resume","x":1}"#).get(), .resume)
        XCTAssertEqual(try parse(#"{"cmd":"status"}"#).get(), .status)
        for bad in [#"{"cmd":"delete"}"#, #"{}"#, #"{"cmd":1}"#, "[1]", "nope", ""] {
            if case .success = parse(bad) { XCTFail("accepted \(bad)") }
        }
    }
}
