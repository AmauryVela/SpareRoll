import XCTest
@testable import PhotosTracker

final class TasksPanelTests: XCTestCase {
    func testSectionsCapEachListAndKeepTotals() {
        let item = { (i: Int) in Item(uuid: "U\(i)", filename: "f", type: "photo", sizeBytes: 10, date: nil, inIcloud: nil, durationSeconds: nil,
                                      inLibrary: true, exported: nil, exportedPath: nil, lastSeen: nil, exportedAt: nil, albums: nil,
                                      favorite: nil, screenshot: nil, shared: nil, kinds: nil, hidden: nil) }
        let jobs = (0..<10).map { Job(item: item($0)) }
        for j in jobs[0..<4] { j.state = .done("x") }
        jobs[4].state = .failed("e")
        jobs[4].problem = .backupDiskFull
        jobs[5].state = .downloading
        let s = queueSections(jobs, limit: 2)
        XCTAssertEqual(s.running.map(\.id), ["U5"])
        XCTAssertEqual(s.failed.map(\.id), ["U4"])
        XCTAssertEqual(s.done.map(\.id), ["U2", "U3"])  // the latest finished
        XCTAssertEqual(s.waiting.map(\.id), ["U6", "U7"])
        XCTAssertEqual([s.count, s.queued, s.finished, s.failedCount], [10, 4, 4, 1])
        XCTAssertEqual([s.total, s.doneBytes], [100, 40])
        XCTAssertEqual(s.firstProblem, .backupDiskFull)
    }

    func testSummaryLineHasCountSpeedAndTimeLeft() {
        XCTAssertEqual(backupSummary(finished: 17, count: 66, paused: true, estimate: (1, 1)), "17 of 66 · Paused")
        XCTAssertEqual(backupSummary(finished: 17, count: 66, paused: false, estimate: nil), "17 of 66 · Calculating time left…")
        XCTAssertEqual(backupSummary(finished: 66, count: 66, paused: false, estimate: nil), "66 of 66")
        let line = backupSummary(finished: 17, count: 66, paused: false, estimate: (48_000_000, 360))
        XCTAssertTrue(line.hasPrefix("17 of 66 · ") && line.contains("/s") && line.hasSuffix("left"), line)
    }

    func testChipTextSaysConnectedOrNot() {
        XCTAssertEqual(destinationChipText(name: "NAS", checked: true, connected: true), "NAS · connected")
        XCTAssertEqual(destinationChipText(name: "NAS", checked: true, connected: false), "NAS · not connected")
        XCTAssertEqual(destinationChipText(name: "NAS", checked: false, connected: false), "Checking NAS…")
    }

    func testBackUpWithNothingSelectedSkipsSharedReplacedAndUnavailable() throws {
        let dec = JSONDecoder(); dec.keyDecodingStrategy = .convertFromSnakeCase
        func item(_ id: String, _ extra: String = "") throws -> Item {
            try dec.decode(Item.self, from: Data(#"{"uuid":"\#(id)","filename":"a.jpg","type":"photo","size_bytes":1,"exported":false,"in_library":true\#(extra)}"#.utf8))
        }
        let rows = [try item("ok"), try item("shared", #","shared":true"#), try item("replaced", #","replaced_by":"N""#),
                    try item("trashed", #","trashed_in_photos":true"#), try item("queued")]
        let queued = ["queued": Job(item: rows[4])]
        XCTAssertEqual(backUpCandidates(rows, active: queued).map(\.id), ["ok"])
    }
}
