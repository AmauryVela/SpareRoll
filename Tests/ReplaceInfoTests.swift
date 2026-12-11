import XCTest
@testable import PhotosTracker

final class ReplaceInfoTests: XCTestCase {
    func testBlankCaptionAndEmptyKeywordsAreDropped() {
        let info = ReplaceInfo(caption: "  \n", keywords: ["", "beach"])
        XCTAssertNil(info.caption)
        XCTAssertEqual(info.keywords, ["beach"])
    }

    func testCaptionIsTrimmed() {
        XCTAssertEqual(ReplaceInfo(caption: " Sunset ", keywords: []).caption, "Sunset")
    }
}
