import XCTest
@testable import PhotosTracker

final class MenuActivityTests: XCTestCase {
    /// The menu bar icon is read in the App body: if it observed per-photo state, every Replace step re-ran the whole window
    /// (toolbar flicker, 40 of 40 steps before the fix). Busy must stay true and unobserved across all steps of one run.
    @MainActor func testMenuBusyIgnoresReplaceSteps() throws {
        let dec = JSONDecoder(); dec.keyDecodingStrategy = .convertFromSnakeCase
        let store = Store()
        let jobs = try (0..<3).map { i in ReplaceJob(try dec.decode(Item.self, from: Data(#"{"uuid":"U\#(i)","filename":"f.ARW","type":"photo","size_bytes":1}"#.utf8))) }
        store.replaceJobs = jobs
        store.replacing = true
        var invalidated = false
        withObservationTracking { _ = store.menuBusy } onChange: { invalidated = true }
        for job in jobs {
            for state in [ReplaceJob.State.checking, .importing, .copyingInfo, .done] {
                job.state = state
                XCTAssertTrue(store.menuBusy)
            }
            store.replaceLog.append("✓")
        }
        XCTAssertFalse(invalidated)
        store.replacing = false  // the end of the run is the one change the icon must see
        XCTAssertTrue(invalidated)
        XCTAssertFalse(store.menuBusy)
    }

    func testIdleSaysBackedUp() {
        XCTAssertEqual(MenuActivity().lines, ["Backed up"])
        XCTAssertFalse(MenuActivity().busy)
    }

    func testSeveralActivitiesEachGetALineMostImportantFirst() {
        let a = MenuActivity(exporting: true, exportDone: 2, exportTotal: 5, replacing: true, replaceDone: 1, replaceTotal: 4,
                             syncing: true, verifying: true, verifyFull: false, comparing: true, copying: true, copyProgress: "Copying 3 of 9",
                             trashing: true)
        XCTAssertEqual(a.lines, ["Backing up 2 of 5", "Replacing with JPEG · 1 of 4", "Scanning…", "Quick check…",
                                 "Comparing…", "Copying 3 of 9", "Moving to the drive's Trash…"])
        XCTAssertTrue(a.busy)
    }

    func testPausedAndMissingDestination() {
        let paused = MenuActivity(exporting: true, exportPaused: true, exportDone: 1, exportTotal: 3, replacing: true, replacePaused: true, replaceDone: 0, replaceTotal: 2)
        XCTAssertEqual(paused.lines, ["Paused", "Replace with JPEG paused · 0 of 2"])
        XCTAssertFalse(paused.busy)
        // Nothing is exported to a missing destination, but other work still shows.
        XCTAssertEqual(MenuActivity(destinationMissing: true, exporting: true, syncing: true, verifying: true, verifyFull: true).lines,
                       ["Backup Location not available", "Scanning…", "Full check…"])
    }
}
