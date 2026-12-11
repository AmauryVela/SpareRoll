import XCTest
@testable import PhotosTracker

final class BackupBookmarkTests: XCTestCase {
    private func freshDefaults() -> UserDefaults {
        let d = UserDefaults(suiteName: "BackupBookmarkTests")!
        d.removePersistentDomain(forName: "BackupBookmarkTests")
        return d
    }
    private func tempFolder() throws -> URL {
        let u = FileManager.default.temporaryDirectory.appendingPathComponent("bookmark-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: u) }
        return u
    }

    func testSaveThenResolveReturnsTheSameFolder() throws {
        let d = freshDefaults(), folder = try tempFolder()
        saveBackupBookmark(folder, defaults: d)
        XCTAssertEqual(resolveBackupBookmark(defaults: d)?.resolvingSymlinksInPath().path, folder.resolvingSymlinksInPath().path)
    }

    func testNoBookmarkOrGarbageResolvesToNil() {
        let d = freshDefaults()
        XCTAssertNil(resolveBackupBookmark(defaults: d))
        d.set(Data([1, 2, 3]), forKey: backupBookmarkKey)
        XCTAssertNil(resolveBackupBookmark(defaults: d))
    }

    func testFolderGoneResolvesToNil() throws {
        let d = freshDefaults(), folder = try tempFolder()
        saveBackupBookmark(folder, defaults: d)
        try FileManager.default.removeItem(at: folder)
        XCTAssertNil(resolveBackupBookmark(defaults: d))
    }

    func testMovedFolderIsFollowedAndRenewed() throws {
        let d = freshDefaults(), folder = try tempFolder()
        saveBackupBookmark(folder, defaults: d)
        let before = d.data(forKey: backupBookmarkKey)
        let moved = folder.deletingLastPathComponent().appendingPathComponent("moved-\(UUID().uuidString)")
        try FileManager.default.moveItem(at: folder, to: moved)
        addTeardownBlock { try? FileManager.default.removeItem(at: moved) }
        let url = resolveBackupBookmark(defaults: d)
        XCTAssertEqual(url?.resolvingSymlinksInPath().path, moved.resolvingSymlinksInPath().path)
        // A moved target makes the bookmark stale, so it is saved again from the new location.
        XCTAssertNotEqual(d.data(forKey: backupBookmarkKey), before)
    }
}
