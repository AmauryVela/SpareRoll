import XCTest
import os
@testable import SpareRoll

final class ScopeTests: XCTestCase {
    func item(_ id: String, albums: [String]? = nil, fav: Bool? = nil, shot: Bool? = nil, shared: Bool? = nil, kinds: [String]? = nil, hidden: Bool? = nil, type: String = "photo") -> Item {
        Item(uuid: id, filename: id, type: type, sizeBytes: 1, date: nil, inIcloud: nil, durationSeconds: nil, inLibrary: true,
             exported: nil, exportedPath: nil, lastSeen: nil, exportedAt: nil, albums: albums, favorite: fav, screenshot: shot, shared: shared, kinds: kinds, hidden: hidden)
    }

    func testScopes() {
        let mine = item("a", albums: ["Trip", "Family"], fav: true)
        let old = item("b")  // synced before albums existed
        let copy = item("c", albums: ["Trip"], fav: true, shot: true, shared: true)
        let shot = item("d", shot: true)
        XCTAssertEqual([mine, old, copy, shot].filter { inScope($0, "library") }.map(\.uuid), ["a", "b", "d"])
        XCTAssertEqual([mine, old, copy, shot].filter { inScope($0, "favorites") }.map(\.uuid), ["a"])
        XCTAssertEqual([mine, old, copy, shot].filter { inScope($0, "screenshots") }.map(\.uuid), ["d"])
        XCTAssertEqual([mine, old, copy, shot].filter { inScope($0, "album:Trip") }.map(\.uuid), ["a"])
        XCTAssertEqual([mine, old, copy, shot].filter { inScope($0, "shared") }.map(\.uuid), ["c"])
        XCTAssertEqual([mine, old, copy, shot].filter { inScope($0, "shared:Trip") }.map(\.uuid), ["c"])
    }

    func testAlbumCounts() {
        let items = [item("a", albums: ["trip", "Family"]), item("b", albums: ["Family"]), item("c", albums: ["Family"], shared: true)]
        XCTAssertEqual(albumCounts(items, shared: false).map { "\($0.name)=\($0.count)" }, ["Family=2", "trip=1"])
        XCTAssertEqual(albumCounts(items, shared: true).map { "\($0.name)=\($0.count)" }, ["Family=1"])
    }

    func testKindsAndHidden() {
        let live = item("a", kinds: ["live_photo", "portrait"])
        let liveCopy = item("b", shared: true, kinds: ["live_photo"])
        let hid = item("c", hidden: true)
        XCTAssertEqual([live, liveCopy, hid].filter { inScope($0, "kind:live_photo") }.map(\.uuid), ["a"])
        XCTAssertEqual([live, liveCopy, hid].filter { inScope($0, "hidden") }.map(\.uuid), ["c"])
        XCTAssertEqual(kindCounts([live, liveCopy, hid]), ["live_photo": 1, "portrait": 1])
        let clip = item("v", type: "video")
        XCTAssertEqual(kindCounts([clip, live])["video"], 1)
        XCTAssertEqual([clip, live].filter { inScope($0, "kind:video") }.map(\.uuid), ["v"])
    }
}

final class TotalSizeTests: XCTestCase {
    /// The footer total counts what iCloud stores: the main file plus a RAW+JPEG pair's RAW and a Live Photo's video.
    func testCountsCompanions() throws {
        let json = #"{"uuid":"U","filename":"PHOTO1.JPG","type":"photo","size_bytes":10,"raw_size":70,"live_video_size":5}"#
        let dec = JSONDecoder(); dec.keyDecodingStrategy = .convertFromSnakeCase
        XCTAssertEqual(try dec.decode(Item.self, from: Data(json.utf8)).totalSize, 85)
    }
}

final class FilterScopeTests: XCTestCase {
    func testAlbumFilters() throws {
        let dec = JSONDecoder(); dec.keyDecodingStrategy = .convertFromSnakeCase
        let inAlbum = try dec.decode(Item.self, from: Data(#"{"uuid":"a","filename":"a","type":"photo","size_bytes":1,"albums":["Trip"]}"#.utf8))
        let none = try dec.decode(Item.self, from: Data(#"{"uuid":"b","filename":"b","type":"photo","size_bytes":1,"albums":[]}"#.utf8))
        XCTAssertEqual([inAlbum, none].filter { inScope($0, "in_album") }.map(\.uuid), ["a"])
        XCTAssertEqual([inAlbum, none].filter { inScope($0, "no_album") }.map(\.uuid), ["b"])
    }
}

final class ReplacePlanTests: XCTestCase {
    func item(_ json: String) throws -> Item {
        let dec = JSONDecoder(); dec.keyDecodingStrategy = .convertFromSnakeCase
        return try dec.decode(Item.self, from: Data(("{\"type\":\"photo\",\"size_bytes\":1,\"filename\":\"F.JPG\"," + json + "}").utf8))
    }

    /// Only exported, unedited pairs with both fingerprints are replaced; a pair replaced before is only deleted again.
    func testPlan() throws {
        let pair = #""kinds":["raw_jpeg"],"exported":true,"exported_path":"/j","raw_path":"/r","sha256":"a","raw_sha256":"b","raw_size":70"#
        let plan = replacePlan([
            try item(#""uuid":"ok","# + pair),
            try item(#""uuid":"edited","edited":true,"# + pair),
            try item(#""uuid":"noraw","kinds":["raw_jpeg"],"exported":true,"exported_path":"/j","sha256":"a""#),
            try item(#""uuid":"retry","replaced_by":"N","# + pair),
            try item(#""uuid":"done","replaced_by":"N","in_library":false,"# + pair),
            try item(#""uuid":"plain","exported":true"#),
            try item(#""uuid":"kept","keep_raw":true,"# + pair),
        ])
        XCTAssertEqual(plan.replace.map(\.uuid), ["ok"])
        XCTAssertEqual(plan.retryDelete.map(\.uuid), ["retry"])
        XCTAssertEqual(plan.edited.map(\.uuid), ["edited"])
        XCTAssertEqual(plan.skipped.map(\.item.uuid), ["noraw", "done", "plain", "kept"])
        XCTAssertEqual(plan.rawBytes, 140)
    }

    /// The menu shows Replace only when the selection holds something the plan would act on.
    func testHasReplaceable() throws {
        let pair = #""kinds":["raw_jpeg"],"exported":true,"exported_path":"/j","raw_path":"/r","sha256":"a","raw_sha256":"b""#
        let ok = try item(#""uuid":"ok","# + pair)
        let edited = try item(#""uuid":"edited","edited":true,"# + pair)
        let plain = try item(#""uuid":"plain","exported":true"#)
        let retry = try item(#""uuid":"retry","replaced_by":"N","# + pair)
        XCTAssertFalse(hasReplaceable([], byID: [:]))
        XCTAssertFalse(hasReplaceable([plain, edited], byID: [:]))
        XCTAssertTrue(hasReplaceable([plain, edited, ok], byID: [:]))
        XCTAssertTrue(hasReplaceable([plain, retry], byID: [:]))
    }

    /// RAW-only: the backed-up RAW (exported file + hash) is all that's needed; edited ones wait for the user's choice, shared and unexported are skipped.
    func testPlanRawOnly() throws {
        let raw = #""kinds":["raw"],"exported":true,"exported_path":"/r.ARW","sha256":"a""#
        let plan = replacePlan([
            try item(#""uuid":"ok","# + raw),
            try item(#""uuid":"edited","edited":true,"# + raw),
            try item(#""uuid":"shared","shared":true,"# + raw),
            try item(#""uuid":"unexported","kinds":["raw"]"#),
            try item(#""uuid":"nohash","kinds":["raw"],"exported":true,"exported_path":"/r.ARW""#),
            try item(#""uuid":"kept","keep_raw":true,"# + raw),
        ])
        XCTAssertEqual(plan.replace.map(\.uuid), ["ok"])
        XCTAssertEqual(plan.edited.map(\.uuid), ["edited"])
        XCTAssertEqual(plan.skipped.map(\.item.uuid), ["shared", "unexported", "nohash", "kept"])
        XCTAssertEqual(plan.rawBytes, 1)
    }

    /// A JPEG-only item that Photos re-paired with the RAW is replaced again, using its original's RAW on the SSD.
    func testRedo() throws {
        let root = try item(#""uuid":"R","replaced_by":"N","in_library":false,"kinds":["raw_jpeg"],"exported":true,"exported_path":"/j","raw_path":"/r","sha256":"a","raw_sha256":"b""#)
        let redo = try item(#""uuid":"N","replaces":"R","kinds":["raw_jpeg"],"exported":true,"exported_path":"/j","sha256":"a""#)
        let plan = replacePlan([redo], byID: ["R": root])
        XCTAssertEqual(plan.replace.map(\.uuid), ["N"])
        XCTAssertEqual(plan.replace.first?.rawPath, "/r")
    }
}

final class RawOnlySaveTests: XCTestCase {
    private func item(_ json: String) throws -> Item {
        let dec = JSONDecoder(); dec.keyDecodingStrategy = .convertFromSnakeCase
        return try dec.decode(Item.self, from: Data(("{\"type\":\"photo\",\"size_bytes\":1," + json + "}").utf8))
    }

    func testJPEGName() {
        XCTAssertEqual(replacementJPEGName("DSC1.ARW"), "DSC1.JPG")
        XCTAssertEqual(replacementJPEGName("a.b.ARW"), "a.b.JPG")
        XCTAssertEqual(jpegFolder(forRawAt: "/Volumes/Library/Photos/DSC1.ARW").path, "/Volumes/Library/Photos")
    }

    func testEntryForm() {
        XCTAssertEqual(replaceEntry(uuid: "A", newUUID: "N", size: 9, path: "/p/X.JPG", sha256: "h"), ["uuid": "A", "new": "N", "size": "9", "path": "/p/X.JPG", "sha256": "h"])
        XCTAssertEqual(replaceEntry(uuid: "A", newUUID: "N", size: 9, path: nil, sha256: nil), ["uuid": "A", "new": "N", "size": "9"])
    }

    /// A name that exists, in any letter case, is never overwritten; the writer lands on " (1)".
    func testWriteVerifiedAndUniqueName() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("rawsave-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        try Data("old".utf8).write(to: dir.appendingPathComponent("x.jpg"))
        let reserved = OSAllocatedUnfairLock(initialState: Set<String>())
        guard case .fresh(let urls) = planDestination(dir: dir, names: ["X.JPG"], claimable: false, expectedSize: 0, reserved: reserved) else { return XCTFail() }
        XCTAssertTrue(urls[0].lastPathComponent.contains("(1)") || FileManager.default.fileExists(atPath: dir.appendingPathComponent("X.JPG").path) == false)
        let partial = urls[0].appendingPathExtension("partial")
        let bytes = Data("new jpeg".utf8)
        let hash = try writeVerifiedPartial(bytes, to: partial)
        let landed = try renameIntoPlace(partial: partial, final: urls[0], taken: nil)
        XCTAssertEqual(try sha256OfFile(landed), hash)
        XCTAssertEqual(try Data(contentsOf: dir.appendingPathComponent("x.jpg")), Data("old".utf8))
        XCTAssertFalse(FileManager.default.fileExists(atPath: partial.path))
    }

    func testSkipsRawWhoseJPEGIsAlreadyInPhotos() throws {
        let raw = #""kinds":["raw"],"exported":true,"exported_path":"/r.ARW","sha256":"a""#
        let r1 = try item(#""uuid":"r1","filename":"DSC1.ARW","date":"2026-01-01T10:00:00","# + raw)
        let r2 = try item(#""uuid":"r2","filename":"DSC2.ARW","date":"2026-01-01T10:00:05","# + raw)
        let j1 = try item(#""uuid":"j1","filename":"dsc1.jpg","date":"2026-01-01T10:00:00.123""#)
        let j2 = try item(#""uuid":"j2","filename":"DSC2.JPG","date":"2026-01-01T10:00:09""#)  // other second: another shot
        let byID = Dictionary(uniqueKeysWithValues: [r1, r2, j1, j2].map { ($0.uuid, $0) })
        let plan = replacePlan([r1, r2], byID: byID)
        XCTAssertEqual(plan.replace.map(\.uuid), ["r2"])
        XCTAssertEqual(plan.skipped.map(\.item.uuid), ["r1"])
    }
}
