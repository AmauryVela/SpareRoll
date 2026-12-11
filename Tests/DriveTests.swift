import XCTest
@testable import PhotosTracker

final class DriveTests: XCTestCase {
    func testKeyIsVolumePlusFolderOnThatVolume() {
        XCTAssertEqual(folderOnVolume("/Volumes/Old Drive/Videos", volumeRoot: "/Volumes/Old Drive"), "Videos")
        XCTAssertEqual(folderOnVolume("/Volumes/Old Drive", volumeRoot: "/Volumes/Old Drive"), "")
        XCTAssertEqual(folderOnVolume("/Users/x/Movies/Old", volumeRoot: "/"), "Users/x/Movies/Old")
        let r = [CompareResult(group: "on_ssd", path: "/a", size: 1, detail: "d", ssdPath: "/s")]
        XCTAssertEqual(Drive(volume: "Old Drive", folder: "Videos", root: "/", analyzed: .now, results: r).id, "Old Drive/Videos")
        XCTAssertEqual(Drive(volume: "Old Drive", folder: "", root: "/", analyzed: .now, results: r).id, "Old Drive")
    }

    func testSavedDriveLoadsBackWithItsResults() throws {
        let d = Drive(volume: "Test Drive \(UUID())", folder: "a/b", root: "/tmp", analyzed: Date(timeIntervalSince1970: 1_700_000_000),
                      results: [CompareResult(group: "on_ssd", path: "/tmp/x.jpg", size: 5, detail: "same", ssdPath: "/s/x.jpg")])
        try saveDrive(d)
        defer { try? FileManager.default.removeItem(at: d.file) }
        XCTAssertEqual(loadDrives().first { $0.id == d.id }, d)
    }

    func testDecisionsRoundTripAndOldFilesStillLoad() throws {
        let probably = CompareResult(group: "probably", path: "/tmp/a.mov", size: 7, detail: "d", ssdPath: "/s/a.mov")
        var d = Drive(volume: "Test Drive \(UUID())", folder: "", root: "/tmp", analyzed: Date(timeIntervalSince1970: 1_700_000_000), results: [probably])
        XCTAssertEqual(d.effective, [probably])
        d.decisions = ["/tmp/a.mov": Decision(verdict: "same", size: 7, ssdSize: 9)]
        try saveDrive(d)
        defer { try? FileManager.default.removeItem(at: d.file) }
        let back = try XCTUnwrap(loadDrives().first { $0.id == d.id })
        XCTAssertEqual(back, d)
        XCTAssertEqual(back.effective.first?.group, "on_ssd")
        XCTAssertEqual(back.effective.first?.decided, "same")
        // A file that changed size is no longer decided.
        var changed = back; changed.results = [CompareResult(group: "probably", path: "/tmp/a.mov", size: 8, detail: "d", ssdPath: "/s/a.mov")]
        XCTAssertEqual(changed.effective.first?.group, "probably")
        // An old JSON has no "decisions" key.
        let old = #"{"volume":"V","folder":"","root":"/","analyzed":"2026-11-14T10:00:00Z","results":[]}"#
        let dec = JSONDecoder(); dec.dateDecodingStrategy = .iso8601
        XCTAssertNil(try dec.decode(Drive.self, from: Data(old.utf8)).decisions)
    }
}

final class TrashableTests: XCTestCase {
    private let ssd = "/Volumes/Backup/", root = "/Volumes/Old/"
    private func row(_ group: String = "on_ssd", path: String = "/Volumes/Old/a.jpg", ssdPath: String = "/Volumes/Backup/Photos/a.jpg") -> CompareResult {
        CompareResult(group: group, path: path, size: 10, detail: "", ssdPath: ssdPath)
    }
    private func ok(_ r: CompareResult, drive: Int64? = 10, ssdSize: Int64? = 10) -> Bool {
        trashable(r, root: root, ssd: ssd) { $0.hasPrefix("/Volumes/Backup") ? ssdSize : drive }
    }

    func testOnlyIdenticalFilesStillThereMayBeTrashed() {
        XCTAssertTrue(ok(row()))
        XCTAssertFalse(ok(row(path: "/Volumes/Backup/Photos/a.jpg")))
        XCTAssertFalse(ok(row(path: "/Volumes/Old/a.jpg", ssdPath: "/Volumes/Old/a.jpg")))
        XCTAssertFalse(ok(row(), drive: 11))
        XCTAssertFalse(ok(row(), ssdSize: nil))
        XCTAssertFalse(ok(row("in_icloud")))
    }

    func testConfirmedSameRowNeedsItsSSDCopyAndAnUnchangedDriveFile() {
        var r = row(); r.decided = "same"; r.ssdSize = 12  // the SSD copy may differ in size from the drive file
        XCTAssertTrue(ok(r, ssdSize: 12))
        XCTAssertFalse(ok(r, ssdSize: nil), "SSD copy gone")
        XCTAssertFalse(ok(r, ssdSize: 10), "SSD copy changed since the decision")
        XCTAssertFalse(ok(r, drive: 11, ssdSize: 12), "drive file changed")
        r.ssdSize = nil
        XCTAssertFalse(ok(r, ssdSize: 10), "no SSD size recorded")
    }

    func testActivityListIsCutWithAMoreLine() {
        XCTAssertEqual(activityPaths(["a", "b"], limit: 2), ["a", "b"])
        XCTAssertEqual(activityPaths(["a", "b", "c"], limit: 2).count, 3)
    }
}

final class CopyToTests: XCTestCase {
    func testFreeNameAddsANumberBeforeTheExtension() {
        XCTAssertEqual(freeName("a.mov") { _ in false }, "a.mov")
        XCTAssertEqual(freeName("a.mov") { ["a.mov", "a (1).mov"].contains($0) }, "a (2).mov")
        XCTAssertEqual(freeName("README") { $0 == "README" }, "README (1)")
    }

    func testSubfoldersBelowTheAnalyzedFolderAreKept() {
        let dest = URL(fileURLWithPath: "/Volumes/NAS/Old")
        XCTAssertEqual(copyTarget("/Volumes/D/Videos/2018/a.mov", root: "/Volumes/D/Videos", into: dest).path, "/Volumes/NAS/Old/2018/a.mov")
        XCTAssertEqual(copyTarget("/Volumes/D/Videos/a.mov", root: "/Volumes/D/Videos", into: dest).path, "/Volumes/NAS/Old/a.mov")
    }

    func testCopyIsVerifiedNeverOverwritesAndSkipsIdenticalFiles() throws {
        let fm = FileManager.default
        let tmp = fm.temporaryDirectory.appendingPathComponent("copyto-\(UUID())")
        defer { try? fm.removeItem(at: tmp) }
        let src = tmp.appendingPathComponent("src/2018/a.mov"), out = tmp.appendingPathComponent("dest/2018/a.mov")
        try fm.createDirectory(at: src.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("hello".utf8).write(to: src)
        let old = Date(timeIntervalSince1970: 1_500_000_000)
        try fm.setAttributes([.modificationDate: old], ofItemAtPath: src.path)

        XCTAssertTrue(try copyVerified(src, to: out))
        XCTAssertEqual(try Data(contentsOf: out), Data("hello".utf8))
        XCTAssertEqual(try fm.attributesOfItem(atPath: out.path)[.modificationDate] as? Date, old)
        XCTAssertFalse(try copyVerified(src, to: out), "identical file is skipped")
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: out.deletingLastPathComponent().path), ["a.mov"])

        try Data("other".utf8).write(to: out)  // same size, different bytes
        XCTAssertTrue(try copyVerified(src, to: out))
        XCTAssertEqual(try Data(contentsOf: out), Data("other".utf8), "the existing file is untouched")
        XCTAssertEqual(try Data(contentsOf: out.deletingLastPathComponent().appendingPathComponent("a (1).mov")), Data("hello".utf8))
        XCTAssertFalse(try copyVerified(src, to: out), "the (1) copy counts as already there")
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: out.deletingLastPathComponent().path).sorted(), ["a (1).mov", "a.mov"])
    }

    func testRewritePrefixOnlyInsideTheFolder() {
        XCTAssertEqual(rewritePrefix("/V/Raw /a.DNG", from: "/V/Raw ", to: "/V/JPEG + RAW"), "/V/JPEG + RAW/a.DNG")
        XCTAssertEqual(rewritePrefix("/V/Raw ", from: "/V/Raw ", to: "/V/N"), "/V/N")
        XCTAssertEqual(rewritePrefix("/V/Raw x/a.DNG", from: "/V/Raw ", to: "/V/N"), "/V/Raw x/a.DNG")
    }
}
