import XCTest
@testable import SpareRoll

/// Pure logic of the App Store build's in-process commands. Never calls PhotoKit: the scan is a fake.
final class AppStoreCompleteTests: XCTestCase {
    private func tempDir() throws -> URL {
        let u = FileManager.default.temporaryDirectory.appendingPathComponent("appstore-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: u) }
        return u
    }
    private func asset(_ id: String) -> ScanAsset {
        ScanAsset(localIdentifier: id + "/L0/001", isVideo: false, resources: [ScanResource(role: .photo, filename: id + ".JPG", size: 20 << 20)])
    }
    private let all = SyncThresholds()

    func testMergeWithoutDeletingKeepsItemsTheScanDidNotList() {
        let old: [String: DBEntry] = ["A": ["uuid": "A", "in_library": true], "B": ["uuid": "B", "in_library": true]]
        let records = [asset("A")].map { scanRecord($0, now: "n") }
        let kept = mergeScan(records, into: old, now: "n", thresholds: all, markMissingDeleted: false)
        XCTAssertEqual(kept.newlyDeleted, 0)
        XCTAssertEqual(kept.db["B"]?["in_library"] as? Bool, true)
        XCTAssertNil(kept.db["B"]?["deleted_at"])
        XCTAssertEqual(mergeScan(records, into: old, now: "n", thresholds: all).newlyDeleted, 1, "the default build keeps its rule")
    }

    func testSyncWritesTheDBAndPrintsTheScriptLines() throws {
        let db = try tempDir().appendingPathComponent("db.json")
        try JSONSerialization.data(withJSONObject: ["GONE": ["uuid": "GONE", "in_library": true]]).write(to: db)
        var lines: [String] = []
        let code = PhotoKitSync.run(dbURL: db, thresholds: all, cancel: nil, emit: { lines.append($0) }, scan: { _ in [self.asset("NEW")] })
        XCTAssertEqual(code, 0)
        XCTAssertEqual(lines.map(parseSyncLine), [.loaded(1), .done(new: 1, updated: 0, deleted: 0)])
        let saved = try TrackerDB.load(db).items
        XCTAssertNotNil(saved["NEW"])
        XCTAssertEqual(saved["GONE"]?["in_library"] as? Bool, true)
    }

    func testMarkDeletedRecordsOnlyTheGivenIdsLikeASync() throws {
        let db = try tempDir().appendingPathComponent("db.json")
        let items: [String: Any] = ["A": ["uuid": "A", "in_library": true], "B": ["uuid": "B", "in_library": true]]
        try JSONSerialization.data(withJSONObject: items).write(to: db)
        let r = TrackerCommands.run(["mark-deleted", "A", "NOPE"], dbURL: db, lang: "en")
        XCTAssertEqual(r?.code, 0)
        let saved = try TrackerDB.load(db).items
        XCTAssertEqual(saved["A"]?["in_library"] as? Bool, false)
        XCTAssertNotNil(saved["A"]?["deleted_at"] as? String)
        XCTAssertEqual(saved["B"]?["in_library"] as? Bool, true, "ids Photos didn't delete stay listed")
        XCTAssertNil(saved["NOPE"])
    }

    func testCancelledSyncAndFailedScanLeaveTheDBAlone() throws {
        let db = try tempDir().appendingPathComponent("db.json")
        let flag = CancelFlag()
        flag.set()
        var lines: [String] = []
        let code = PhotoKitSync.run(dbURL: db, thresholds: all, cancel: flag, emit: { lines.append($0) },
                                    scan: { stop in if stop() { throw TrackerError(message: "Cancelled.") }; return [] })
        XCTAssertEqual(code, 1)
        XCTAssertEqual(lines, ["Cancelled."])
        XCTAssertFalse(FileManager.default.fileExists(atPath: db.path))
    }

    func testVerifyAndCompareStopWhenTheFlagIsSet() throws {
        let dir = try tempDir()
        let db = dir.appendingPathComponent("db.json")
        try JSONSerialization.data(withJSONObject: [:] as [String: Any]).write(to: db)
        try Data("x".utf8).write(to: dir.appendingPathComponent("a.jpg"))
        let flag = CancelFlag()
        let run = { (args: [String], cancel: CancelFlag?) in TrackerCommands.run(args, dbURL: db, lang: "en", logDir: dir.appendingPathComponent("logs"), cancel: cancel)! }
        XCTAssertEqual(run(["verify", "--root", dir.path], flag).code, 0, "an unset flag changes nothing")
        XCTAssertEqual(run(["compare-folder", dir.path, "--root", dir.path], flag).code, 0)
        flag.set()
        let verify = run(["verify", "--root", dir.path], flag)
        XCTAssertEqual(verify.code, 1)
        XCTAssertFalse(verify.lines.contains { $0.hasPrefix("Verify complete") })
        let compare = run(["compare-folder", dir.path, "--root", dir.path], flag)
        XCTAssertEqual(compare.code, 1)
        XCTAssertFalse(compare.lines.contains { $0.hasPrefix("Compare complete") })
    }

    func testBackupExpiryKeepsTheNewestAndIgnoresOtherFiles() {
        let names = (1...20).map { String(format: "heavy_photos_db-2026-12-%02d.json", $0) } + ["notes.txt", "heavy_photos_db.json"]
        let gone = DBBackup.expired(names)
        XCTAssertEqual(gone.count, 6)
        XCTAssertEqual(gone.first, "heavy_photos_db-2026-12-01.json")
        XCTAssertEqual(gone.last, "heavy_photos_db-2026-12-06.json")
    }

    func testBackupGoesIntoTheBackupFolderOncePerDayAndNeverCreatesTheRoot() throws {
        let root = try tempDir()
        let db = root.appendingPathComponent("db.json")
        try Data("{}".utf8).write(to: db)
        let day = Date()
        XCTAssertFalse(DBBackup.write(db: db, backupRoot: root.appendingPathComponent("missing"), force: true, now: day))
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent("missing").path))
        XCTAssertTrue(DBBackup.write(db: db, backupRoot: root, force: false, now: day))
        let dir = root.appendingPathComponent(".spareroll/db-backups")
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: dir.path).count, 1)
        XCTAssertFalse(DBBackup.write(db: db, backupRoot: root, force: false, now: day), "spaced out like the iCloud copy")
        XCTAssertTrue(DBBackup.write(db: db, backupRoot: root, force: true, now: day), "a finished sync always copies")
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: dir.path).count, 1, "same day = same file")
    }
}
