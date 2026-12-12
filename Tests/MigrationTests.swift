import XCTest
@testable import SpareRoll

final class MigrationTests: XCTestCase {
    var root: URL!
    let fm = FileManager.default

    override func setUpWithError() throws {
        root = fm.temporaryDirectory.appendingPathComponent("MigrationTests-\(UUID().uuidString)")
        try fm.createDirectory(at: root.appendingPathComponent("Application Support"), withIntermediateDirectories: true)
    }
    override func tearDownWithError() throws {
        try? fm.setAttributes([.posixPermissions: 0o644], ofItemAtPath: old.appendingPathComponent(LegacyMigration.dbName).path)
        try? fm.removeItem(at: root)
    }

    var old: URL { root.appendingPathComponent("Application Support/PhotosTracker") }
    var new: URL { root.appendingPathComponent("Application Support/SpareRoll") }

    func makeOld(_ db: String = #"{"a":1}"#) throws {
        try fm.createDirectory(at: old.appendingPathComponent("Drives"), withIntermediateDirectories: true)
        try db.write(to: old.appendingPathComponent(LegacyMigration.dbName), atomically: true, encoding: .utf8)
        try "[]".write(to: old.appendingPathComponent("activity.json"), atomically: true, encoding: .utf8)
        try "d".write(to: old.appendingPathComponent("Drives/x.json"), atomically: true, encoding: .utf8)
        try "tmp".write(to: old.appendingPathComponent("heavy_photos_db.json.tmp"), atomically: true, encoding: .utf8)
        try fm.createDirectory(at: root.appendingPathComponent("Logs/PhotosTracker"), withIntermediateDirectories: true)
        try "e".write(to: root.appendingPathComponent("Logs/PhotosTracker/export-errors.log"), atomically: true, encoding: .utf8)
    }

    func migration(_ oldPrefs: [String: Any] = [:]) -> (LegacyMigration, UserDefaults) {
        let suite = "MigrationTests-\(root.lastPathComponent)"
        let d = UserDefaults(suiteName: suite)!
        d.removePersistentDomain(forName: suite)
        return (LegacyMigration(oldData: old, newData: new, oldLogs: root.appendingPathComponent("Logs/PhotosTracker"), newLogs: root.appendingPathComponent("Logs/SpareRoll"),
                                oldDefaults: oldPrefs, defaults: d, defaultsDomain: suite, today: { "2026-12-11" }), d)
    }

    func read(_ url: URL) -> String? { try? String(contentsOf: url, encoding: .utf8) }

    func testCopiesEverythingAndLeavesTheOldFolderAlone() throws {
        try makeOld()
        let (m, d) = migration(["exportRoot": "/Volumes/X", "AppleLanguages": ["es"]])
        let r = m.run()
        XCTAssertNil(r.error)
        XCTAssertEqual(r.dataFolder.path, new.path)
        XCTAssertEqual(read(new.appendingPathComponent(LegacyMigration.dbName)), #"{"a":1}"#)
        XCTAssertEqual(read(new.appendingPathComponent("Drives/x.json")), "d")
        XCTAssertNotNil(read(new.appendingPathComponent(LegacyMigration.marker)))
        XCTAssertNil(read(new.appendingPathComponent("heavy_photos_db.json.tmp")))
        XCTAssertEqual(read(root.appendingPathComponent("Logs/SpareRoll/export-errors.log")), "e")
        XCTAssertEqual(d.string(forKey: "exportRoot"), "/Volumes/X")
        XCTAssertEqual(d.persistentDomain(forName: "MigrationTests-\(root.lastPathComponent)")?["AppleLanguages"] as? [String], ["es"])
        // old data intact, plus the dated safety copy next to it
        XCTAssertEqual(read(old.appendingPathComponent(LegacyMigration.dbName)), #"{"a":1}"#)
        XCTAssertEqual(read(old.appendingPathComponent("heavy_photos_db-before-spare-roll-2026-12-11.json")), #"{"a":1}"#)
        XCTAssertFalse(fm.fileExists(atPath: new.path + ".migrating"))
    }

    func testNeverOverwritesAnExistingNewListAndKeepsNewerSettings() throws {
        try makeOld()
        try fm.createDirectory(at: new, withIntermediateDirectories: true)
        try "NEW".write(to: new.appendingPathComponent(LegacyMigration.dbName), atomically: true, encoding: .utf8)
        let (m, d) = migration(["exportRoot": "/old", "minVideoMB": 5])
        d.set("/new", forKey: "exportRoot")
        let r = m.run()
        XCTAssertNil(r.error)
        XCTAssertEqual(read(new.appendingPathComponent(LegacyMigration.dbName)), "NEW")
        XCTAssertEqual(d.string(forKey: "exportRoot"), "/new")
        XCTAssertEqual(d.integer(forKey: "minVideoMB"), 5)
    }

    func testMarkerMakesItANoOpAndRunningTwiceIsSafe() throws {
        try makeOld()
        _ = migration().0.run()
        try "CHANGED".write(to: new.appendingPathComponent(LegacyMigration.dbName), atomically: true, encoding: .utf8)
        let again = migration(["exportRoot": "/late"])
        let r = again.0.run()
        XCTAssertNil(r.error)
        XCTAssertEqual(read(new.appendingPathComponent(LegacyMigration.dbName)), "CHANGED")
        XCTAssertNil(again.1.string(forKey: "exportRoot"))
    }

    func testFailedCopyKeepsTheOldFolderAndLeavesNothingHalfDone() throws {
        try makeOld()
        try fm.setAttributes([.posixPermissions: 0o000], ofItemAtPath: old.appendingPathComponent(LegacyMigration.dbName).path)
        let r = migration(["exportRoot": "/Volumes/X"]).0.run()
        XCTAssertNotNil(r.error)
        XCTAssertEqual(r.dataFolder.path, old.path)
        XCTAssertFalse(fm.fileExists(atPath: new.path))
        XCTAssertFalse(fm.fileExists(atPath: new.path + ".migrating"))
    }

    func testNothingToMigrateOnAFreshInstall() {
        let r = migration().0.run()
        XCTAssertNil(r.error)
        XCTAssertFalse(fm.fileExists(atPath: new.path))
    }
}
