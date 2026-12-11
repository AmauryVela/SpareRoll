import XCTest
@testable import PhotosTracker

final class ToDeleteTests: XCTestCase {
    private let dir = "/Volumes/Backup/Videos"
    private func cand(_ name: String = "A.MOV", size: Int64? = 10, inLibrary: Bool? = true, shared: Bool? = nil) -> ToDeleteCandidate {
        ToDeleteCandidate(uuid: "U-" + name, path: dir + "/" + name, expectedSize: size, inLibrary: inLibrary, shared: shared)
    }
    /// A fake disk: listed paths exist (with a size), everything else is cleanly missing.
    private func disk(_ files: [String: Int64], unknown: Set<String> = []) -> (String) -> FileProbe {
        { p in unknown.contains(p) ? .unknown : files[p].map { .exists($0) } ?? .missing }
    }

    func testMissingFileIsAdded() {
        let plan = decideToDelete([cand()], rootReachable: true, probe: disk([dir: 0]))
        XCTAssertEqual(plan.add, ["U-A.MOV"])
        XCTAssertTrue(plan.repoint.isEmpty)
    }

    func testUnreachableDiskRefusesEverything() {
        let plan = decideToDelete([cand()], rootReachable: false, probe: disk([dir: 0]))
        XCTAssertTrue(plan.refused)
        XCTAssertTrue(plan.add.isEmpty)
    }

    func testMissingOrUnansweringFolderIsNeverDeleted() {
        XCTAssertEqual(decideToDelete([cand()], rootReachable: true, probe: disk([:])).skipped, 1)  // folder gone: disk swapped?
        XCTAssertEqual(decideToDelete([cand()], rootReachable: true, probe: disk([dir: 0], unknown: [dir + "/A.MOV"])).skipped, 1)
    }

    func testFileStillThereOrNotInLibraryIsSkipped() {
        XCTAssertEqual(decideToDelete([cand()], rootReachable: true, probe: disk([dir: 0, dir + "/A.MOV": 10])).skipped, 1)
        XCTAssertEqual(decideToDelete([cand(inLibrary: false), cand("B.MOV", shared: true)], rootReachable: true, probe: disk([dir: 0])).skipped, 2)
    }

    func testSameSizeCopyIsRepointedNotAdded() {
        let plan = decideToDelete([cand()], rootReachable: true, probe: disk([dir: 0, dir + "/A (2).MOV": 10]))
        XCTAssertEqual(plan.repoint, [.init(uuid: "U-A.MOV", path: dir + "/A (2).MOV")])
        XCTAssertTrue(plan.add.isEmpty)
        // A copy of another size is a different file; one that can't be read leaves the item alone.
        XCTAssertEqual(decideToDelete([cand()], rootReachable: true, probe: disk([dir: 0, dir + "/A (1).MOV": 11])).add.count, 1)
        XCTAssertEqual(decideToDelete([cand()], rootReachable: true, probe: disk([dir: 0], unknown: [dir + "/A (1).MOV"])).skipped, 1)
    }

    func testStrongWarningAtMoreThan500OrFivePercent() {
        func plan(_ n: Int) -> ToDeletePlan { ToDeletePlan(add: Array(repeating: "u", count: n)) }
        XCTAssertFalse(plan(50).needsStrongWarning(exportedCount: 1000))
        XCTAssertTrue(plan(51).needsStrongWarning(exportedCount: 1000))
        XCTAssertFalse(plan(500).needsStrongWarning(exportedCount: 100_000))
        XCTAssertTrue(plan(501).needsStrongWarning(exportedCount: 100_000))
    }
}
