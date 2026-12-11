import XCTest
@testable import PhotosTracker

final class SharedAlbumTests: XCTestCase {
    private func item(_ id: String) -> Item {
        Item(uuid: id, filename: "\(id).JPG", type: "photo", sizeBytes: 1, date: "2024-01-01",
             inIcloud: true, durationSeconds: nil, inLibrary: true, exported: nil, exportedPath: nil, lastSeen: nil, exportedAt: nil,
             albums: nil, favorite: nil, screenshot: nil, shared: nil, kinds: nil, hidden: nil)
    }

    func testSharedAlbumPhotosMoveToSkippedWithTheReason() {
        var plan = ReplacePlan()
        plan.replace = [item("a"), item("b")]
        plan.edited = [item("c")]
        plan.retryDelete = [item("d")]
        let p = skippingSharedAlbum(plan, shared: ["b", "c", "d"])
        XCTAssertEqual(p.replace.map(\.uuid), ["a"])
        XCTAssertTrue(p.edited.isEmpty)
        XCTAssertEqual(p.retryDelete.map(\.uuid), ["d"])  // the run leaves these out of the delete
        XCTAssertEqual(p.skipped.map(\.item.uuid), ["b", "c"])
        XCTAssertEqual(p.skipped.first?.why, "In a shared album: it doesn't use your iCloud storage")
    }

    func testNoteIsNilWhenNoneAndCountsOtherwise() {
        XCTAssertNil(sharedAlbumNote(0))
        XCTAssertEqual(sharedAlbumNote(3), "3 are shared-album photos: left as they are (they don't use your iCloud storage)")
    }
}
