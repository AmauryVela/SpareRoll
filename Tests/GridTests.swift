import XCTest
@testable import PhotosTracker

final class GridTests: XCTestCase {
    private func item(_ json: String = "", type: String = "photo") throws -> Item {
        let base = #""uuid":"u","filename":"IMG_1.HEIC","type":"\#(type)","size_bytes":5"#
        let dec = JSONDecoder(); dec.keyDecodingStrategy = .convertFromSnakeCase
        return try dec.decode(Item.self, from: Data("{\(base)\(json.isEmpty ? "" : "," + json)}".utf8))
    }

    func testZoomStopsClamp() {
        XCTAssertEqual(TileSize.medium.zoomed(1), .large)
        XCTAssertEqual(TileSize.large.zoomed(1), .large)
        XCTAssertEqual(TileSize.small.zoomed(-1), .small)
        XCTAssertEqual(TileSize.large.zoomed(-1).zoomed(-1), .small)
    }

    func testStoredValuesStayStable() {
        // Remembered view and size are read back by raw value: renaming a case would reset everyone's choice.
        XCTAssertEqual(ViewMode(rawValue: "grid"), .grid)
        XCTAssertEqual(ViewMode(rawValue: "list"), .list)
        XCTAssertEqual(TileSize(rawValue: 72), .small)
        XCTAssertEqual(TileSize(rawValue: 180), .large)
    }

    func testSortMenuSharesTheTableState() {
        for (key, _) in sortKeys {
            for asc in [true, false] {
                let choice = sortChoice(sortOrder(key: key, ascending: asc))
                XCTAssertEqual(choice?.key, key); XCTAssertEqual(choice?.ascending, asc)
            }
        }
        // What a header click sets is what the menu shows.
        XCTAssertEqual(sortChoice([KeyPathComparator(\Item.totalSize, order: .reverse)])?.key, "size")
    }

    func testPlaceholderOnlyWithoutAPictureInPhotos() throws {
        XCTAssertTrue(hasPictureInPhotos(try item()))
        XCTAssertFalse(hasPictureInPhotos(try item(#""in_library":false"#)))
        XCTAssertFalse(hasPictureInPhotos(try item(#""shared_with_you":true"#)))
    }

    func testBadgesAndLabels() throws {
        XCTAssertEqual(tileBadge(try item(#""kinds":["raw_jpeg","live_photo"]"#)), .rawJPEG)
        XCTAssertEqual(tileBadge(try item(#""kinds":["live_photo"]"#)), .live)
        XCTAssertEqual(tileBadge(try item()), .none)
        XCTAssertEqual(durationText(42), "0:42")
        XCTAssertEqual(durationText(3723), "1:02:03")
        let video = try item(#""duration_seconds":42"#, type: "video")
        XCTAssertEqual(tileBadge(video), .video("0:42"))
        XCTAssertEqual(tileLabel(video, status: "To Back Up"), "IMG_1.HEIC, Video, 42 seconds, To Back Up")
    }
}
