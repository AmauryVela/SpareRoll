import XCTest
@testable import SpareRoll

final class ICloudListBackupTests: XCTestCase {
    let fm = FileManager.default
    var base: URL!
    var defaults: UserDefaults!
    var suite = ""

    override func setUpWithError() throws {
        base = fm.temporaryDirectory.appendingPathComponent("ICloudListBackupTests-\(UUID().uuidString)")
        try fm.createDirectory(at: base, withIntermediateDirectories: true)
        suite = "ICloudListBackupTests-\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suite)
    }
    override func tearDownWithError() throws {
        defaults.removePersistentDomain(forName: suite)
        try? fm.removeItem(at: base)
    }

    func makeFolder(_ name: String, file: String) throws {
        let dir = base.appendingPathComponent(name)
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        try "x".write(to: dir.appendingPathComponent(file), atomically: true, encoding: .utf8)
    }

    func testDefaultFollowsOldFolderAndIsStored() throws {
        XCTAssertFalse(ICloudListBackup.isOn(defaults: defaults, base: base))  // new user
        XCTAssertNil(defaults.object(forKey: ICloudListBackup.key))
        try makeFolder("Photos Tracker", file: "a.json")
        XCTAssertTrue(ICloudListBackup.isOn(defaults: defaults, base: base))   // existing user
        XCTAssertEqual(defaults.object(forKey: ICloudListBackup.key) as? Bool, true)
        defaults.set(false, forKey: ICloudListBackup.key)
        XCTAssertFalse(ICloudListBackup.isOn(defaults: defaults, base: base))  // explicit value wins
    }

    func testMigrationRenamesOnlyWhenNewIsMissing() throws {
        try makeFolder("Photos Tracker", file: "a.json")
        ICloudListBackup.migrate(base: base)
        XCTAssertFalse(fm.fileExists(atPath: base.appendingPathComponent("Photos Tracker").path))
        XCTAssertTrue(fm.fileExists(atPath: base.appendingPathComponent("Spare Roll/a.json").path))
        try makeFolder("Photos Tracker", file: "b.json")  // both exist now: nothing moves
        ICloudListBackup.migrate(base: base)
        XCTAssertTrue(fm.fileExists(atPath: base.appendingPathComponent("Photos Tracker/b.json").path))
        XCTAssertFalse(fm.fileExists(atPath: base.appendingPathComponent("Spare Roll/b.json").path))
    }
}
