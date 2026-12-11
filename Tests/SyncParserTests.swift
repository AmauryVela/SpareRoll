import XCTest
@testable import PhotosTracker

final class SyncParserTests: XCTestCase {
    func testParsesScriptOutput() {
        XCTAssertEqual(parseSyncLine("Reading the Photos library…"), .other)
        XCTAssertEqual(parseSyncLine("Loaded 1234 items from library."), .loaded(1234))
        XCTAssertEqual(parseSyncLine("Sync complete: 12 new, 345 updated, 3 newly marked deleted."),
                       .done(new: 12, updated: 345, deleted: 3))
        XCTAssertEqual(parseSyncLine("2026-01-02 03:04:05,678 - osxphotos - WARNING - _photosdb_process_searchinfo.py - 69 - could not find search db"), .warning)
    }
}

final class VerifyParserTests: XCTestCase {
    func testParsesScriptOutput() {
        XCTAssertEqual(parseVerifyLine("PROBLEM\tsize\t/Volumes/Backup/Videos/IMG_0001.MOV\t2000100 bytes on the SSD, 2000000 in Photos"),
                       .problem(VerifyProblem(kind: "size", path: "/Volumes/Backup/Videos/IMG_0001.MOV",
                                              detail: "2000100 bytes on the SSD, 2000000 in Photos")))
        XCTAssertEqual(parseVerifyLine("Checked 5/20 files · 1.5MB of 9.0GB"), .progress("5 of 20 files · 1.5MB of 9.0GB"))
        XCTAssertEqual(parseVerifyLine("Verify complete: 1019 ok, 47 problems. Log: /Users/x/Library/Logs/PhotosTracker/verify-2026-01-02-0304.txt"),
                       .done(ok: 1019, log: "/Users/x/Library/Logs/PhotosTracker/verify-2026-01-02-0304.txt"))
        XCTAssertEqual(parseVerifyLine("Loaded 1234 items from library."), .other)
    }
}

final class CompareParserTests: XCTestCase {
    func testParsesScriptOutput() {
        XCTAssertEqual(parseCompareLine("RESULT\ton_ssd\t/Volumes/Old/a b.jpg\t1234\tidentical to a.jpg\t/Volumes/Backup/Photos/a.jpg"),
                       .result(CompareResult(group: "on_ssd", path: "/Volumes/Old/a b.jpg", size: 1234, detail: "identical to a.jpg", ssdPath: "/Volumes/Backup/Photos/a.jpg")))
        XCTAssertEqual(parseCompareLine("RESULT\tnowhere\t/Volumes/Old/b.jpg\t5\tno file\t"),
                       .result(CompareResult(group: "nowhere", path: "/Volumes/Old/b.jpg", size: 5, detail: "no file")))
        XCTAssertEqual(parseCompareLine("Compared 5/40 files"), .progress("5 of 40 files"))
        XCTAssertEqual(parseCompareLine("Compare complete: 1 nowhere, 0 probably, 2 in_icloud, 3 on_ssd. Log: /tmp/compare-1.txt"), .done(log: "/tmp/compare-1.txt"))
    }
}

