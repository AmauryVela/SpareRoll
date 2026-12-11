import XCTest
@testable import PhotosTracker

final class RelinkPlanTests: XCTestCase {
    func testSplitsPresentMissingAndConflict() {
        let old = "/Volumes/Backup", new = "/Volumes/Photos"
        let files: [(path: String, size: Int64?)] = [
            (old + "/Photos/a.jpg", 10), (old + "/Photos/b.jpg", 20), (old + "/Videos/c.mov", 30),
            (old + "/Photos/a.jpg", 10),  // listed twice: counted once
            (old + "/Trash/2026-01-01/t.jpg", 5),  // trash is skipped
            ("/Volumes/Backup2/x.jpg", 7),  // not inside the old root
            (old + "/Photos/raw.dng", nil),  // size unknown: taken from the old disk
            (old + "/Photos/lost.jpg", 8),  // on neither disk
        ]
        let there: [String: Int64] = [old + "/Photos/b.jpg": 20, new + "/Photos/a.jpg": 10, new + "/Videos/c.mov": 99, new + "/Photos/raw.dng": 40, old + "/Photos/raw.dng": 40]
        let plan = relinkPlan(files, old: old, new: new, size: { there[$0] })
        XCTAssertEqual(plan.present, 2)
        XCTAssertEqual(plan.missing, [RelinkFile(path: old + "/Photos/b.jpg", size: 20)])
        XCTAssertEqual(plan.conflicts, [new + "/Videos/c.mov"])
        XCTAssertEqual(plan.gone, [old + "/Photos/lost.jpg"])
    }

    func testOldDiskFileSizeBeatsStaleDBSize() {
        let old = "/Volumes/Backup", new = "/Volumes/Library"
        // DB says 10 (stale or shared with another item); the file on both disks is 15.
        let files: [(path: String, size: Int64?)] = [(old + "/Photos/a.jpg", 10)]
        let there: [String: Int64] = [old + "/Photos/a.jpg": 15, new + "/Photos/a.jpg": 15]
        let plan = relinkPlan(files, old: old, new: new, size: { there[$0] })
        XCTAssertEqual(plan.present, 1)
        XCTAssertTrue(plan.conflicts.isEmpty)
    }

    func testDBSizeIsTheFallbackWhenOldDiskIsGone() {
        let old = "/Volumes/Backup", new = "/Volumes/Library"
        let files: [(path: String, size: Int64?)] = [(old + "/Photos/a.jpg", 10), (old + "/Photos/b.jpg", 10)]
        let there: [String: Int64] = [new + "/Photos/a.jpg": 10, new + "/Photos/b.jpg": 11]
        var counted = 0
        let plan = relinkPlan(files, old: old, new: new, size: { there[$0] }, progress: { counted = $0 })
        XCTAssertEqual(plan.present, 1)
        XCTAssertEqual(plan.conflicts, [new + "/Photos/b.jpg"])
        XCTAssertEqual(counted, 2)
    }
}
