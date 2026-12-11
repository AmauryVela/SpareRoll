import XCTest
@testable import PhotosTracker

final class ReplaceDeleteChunkTests: XCTestCase {
    private let ids = (0..<1863).map { "id\($0)" }

    func testSplitsDownPastSizeLimitAndOneBadAsset() async {
        var calls = 0
        let out = await deleteInChunks(ids, chunkSize: 500) { piece in
            calls += 1
            return piece.count > 100 || piece.contains("id777") ? .failed : .deleted
        }
        XCTAssertEqual(out.failed, ["id777"])
        XCTAssertEqual(out.moved.count, 1862)
        XCTAssertTrue(out.cancelled.isEmpty)
    }

    func testCancelStopsAndReportsWhatIsLeft() async {
        var started: [Int] = []
        var n = 0
        let out = await deleteInChunks(ids, chunkSize: 500, willStart: { i, of in started.append(i); XCTAssertEqual(of, 4) }) { _ in
            n += 1
            return n == 2 ? .cancelled : .deleted
        }
        XCTAssertEqual(out.moved.count, 500)
        XCTAssertEqual(out.cancelled.count, 1363)
        XCTAssertEqual(started, [1, 2])
    }

    func testCancelInsideSplitKeepsTheOtherHalf() async {
        let out = await deleteInChunks(["a", "b", "c", "d"], chunkSize: 4) { piece in
            piece.count == 4 ? .failed : (piece == ["a", "b"] ? .deleted : .cancelled)
        }
        XCTAssertEqual(out, DeleteOutcome(moved: ["a", "b"], failed: [], cancelled: ["c", "d"]))
    }
}
