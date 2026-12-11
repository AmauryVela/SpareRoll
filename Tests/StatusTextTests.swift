import XCTest
@testable import PhotosTracker

final class StatusTextTests: XCTestCase {
    private func item(exported: Bool, inLibrary: Bool) throws -> Item {
        let json = #"{"uuid":"U","filename":"a.mov","type":"video","size_bytes":1,"exported":\#(exported),"in_library":\#(inLibrary)}"#
        let dec = JSONDecoder(); dec.keyDecodingStrategy = .convertFromSnakeCase
        return try dec.decode(Item.self, from: Data(json.utf8))
    }

    func testStatusCoversAllFourCases() throws {
        XCTAssertEqual(try item(exported: false, inLibrary: true).statusText, "To Back Up")
        XCTAssertEqual(try item(exported: false, inLibrary: false).statusText, "Deleted from Photos")
        XCTAssertEqual(try item(exported: true, inLibrary: true).statusText, "Backed Up")
        XCTAssertEqual(try item(exported: true, inLibrary: false).statusText, "Only on Backup")
    }

    /// Case: marked exported before v0.27 exported RAWs, so only the JPEG is on the SSD.
    func testMissingCompanionIsNotPlainExported() throws {
        let dec = JSONDecoder(); dec.keyDecodingStrategy = .convertFromSnakeCase
        func photo(_ extra: String) throws -> Item {
            try dec.decode(Item.self, from: Data(#"{"uuid":"U","filename":"a.jpg","type":"photo","size_bytes":1,"exported":true,"in_library":true\#(extra)}"#.utf8))
        }
        XCTAssertEqual(try photo(#","raw_size":5"#).statusText, "Backed Up · RAW missing on the backup location")
        XCTAssertEqual(try photo(#","kinds":["live_photo"]"#).statusText, "Backed Up · Live Photo video missing on the backup location")
        XCTAssertNil(try photo(#","raw_size":5,"raw_path":"/x.ARW""#).missingCompanion)
        XCTAssertNil(try photo(#","raw_size":5,"replaced_by":"N""#).missingCompanion)  // replaced: its own status
        XCTAssertNil(try photo("").missingCompanion)
    }

    /// SSD trash rules: only exported items gone from Photos (not a replaced RAW); forget only never-exported ones.
    func testTrashRules() throws {
        let dec = JSONDecoder(); dec.keyDecodingStrategy = .convertFromSnakeCase
        func item(_ fields: String) throws -> Item {
            try dec.decode(Item.self, from: Data(("{\"uuid\":\"U\",\"filename\":\"a.jpg\",\"type\":\"photo\",\"size_bytes\":1," + fields + "}").utf8))
        }
        XCTAssertTrue(try item(#""exported":true,"in_library":false"#).canTrash)
        XCTAssertFalse(try item(#""exported":true,"in_library":true"#).canTrash)
        XCTAssertFalse(try item(#""exported":true,"in_library":false,"replaced_by":"N""#).canTrash)
        XCTAssertTrue(try item(#""exported":false,"in_library":false"#).canForget)
        XCTAssertFalse(try item(#""exported":true,"in_library":false"#).canForget)
        let trashed = try item(#""exported":true,"in_library":false,"trashed_at":"2026-11-14T10:00:00""#)
        XCTAssertFalse(trashed.canTrash)
        XCTAssertTrue(trashed.statusText.hasPrefix("In Backup Trash · deleted for good on "), trashed.statusText)
        XCTAssertEqual(trashed.trashPurgeDate?.timeIntervalSince(try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-11-14T10:00:00Z"))) ?? 0,
                       30 * 86_400 - Double(TimeZone.current.secondsFromGMT(for: .now)), accuracy: 7_200)
    }
}

final class SyncScopeTextTests: XCTestCase {
    func testDescribesTheRealThresholds() {
        XCTAssertEqual(syncScopeText(videoMB: 0, photoMB: 0), "Whole library: every photo and video")
        XCTAssertEqual(syncScopeText(videoMB: 200, photoMB: 10), "Videos of 200 MB or more, photos of 10 MB or more, and all RAW files")
        XCTAssertEqual(syncScopeText(videoMB: 50, photoMB: 0), "Videos of 50 MB or more, all photos, and all RAW files")
        XCTAssertEqual(syncScopeText(videoMB: 0, photoMB: 10), "All videos, photos of 10 MB or more, and all RAW files")
    }
}

final class LocalizationTests: XCTestCase {
    /// The app ships Spanish: the catalog must compile into es.lproj, plurals included.
    func testSpanishCatalogIsInTheApp() throws {
        let es = try XCTUnwrap(Bundle.main.path(forResource: "es", ofType: "lproj").flatMap(Bundle.init(path:)))
        XCTAssertEqual(es.localizedString(forKey: "To Back Up", value: nil, table: nil), "Por respaldar")
        let one = String(format: es.localizedString(forKey: "Last check: %lld problems", value: nil, table: nil), locale: Locale(identifier: "es"), 1)
        let many = String(format: es.localizedString(forKey: "Last check: %lld problems", value: nil, table: nil), locale: Locale(identifier: "es"), 3)
        XCTAssertEqual(one, "Última revisión: 1 problema")
        XCTAssertEqual(many, "Última revisión: 3 problemas")
    }
}

@MainActor final class OpenBackupCopyTests: XCTestCase {
    private func item(_ type: String, _ extra: String) throws -> Item {
        let dec = JSONDecoder(); dec.keyDecodingStrategy = .convertFromSnakeCase
        return try dec.decode(Item.self, from: Data(#"{"uuid":"U","filename":"a","type":"\#(type)","size_bytes":1,"exported":true,"in_library":true\#(extra)}"#.utf8))
    }

    func testViewerPerKindAndHiddenStatus() throws {
        let photo = try item("photo", #","exported_path":"/v/a.jpg","live_video_path":"/v/a.mov","hidden":true"#)
        let video = try item("video", #","exported_path":"/v/b.mov""#)
        let g = Store.viewerGroups([photo, video, try item("photo", "")])  // the last one has no file
        XCTAssertEqual(g.map(\.bundleID), [Store.previewID, Store.quickTimeID])
        XCTAssertEqual(g[0].urls.map(\.path), ["/v/a.jpg"])  // the Live Photo video is not opened
        XCTAssertTrue(Store.viewerGroups([]).isEmpty)
        XCTAssertEqual(photo.statusText, "Backed Up · Hidden")
        XCTAssertEqual(video.statusText, "Backed Up")
    }
}

final class UnavailableItemTests: XCTestCase {
    private func item(_ extra: String, exported: Bool = false) throws -> Item {
        let dec = JSONDecoder(); dec.keyDecodingStrategy = .convertFromSnakeCase
        return try dec.decode(Item.self, from: Data(#"{"uuid":"U","filename":"a.png","type":"photo","size_bytes":0,"exported":\#(exported),"in_library":true\#(extra)}"#.utf8))
    }

    func testRecentlyDeletedAndSharedWithYouAreNeverPending() throws {
        let trashed = try item(#","trashed_in_photos":true"#), shared = try item(#","shared_with_you":true"#)
        XCTAssertEqual(trashed.statusText, "In Recently Deleted")
        XCTAssertEqual(shared.statusText, "Shared with You — not saved to library")
        XCTAssertFalse(trashed.isPending); XCTAssertFalse(shared.isPending)
        XCTAssertTrue(try item(#","trashed_in_photos":false"#).isPending)
        XCTAssertEqual(try item(#","trashed_in_photos":true"#, exported: true).statusText, "Backed Up")  // already backed up stays exported
    }

    func testUnknownSizeShowsDash() {
        XCTAssertEqual(sizeText(0), "—")
        XCTAssertNotEqual(sizeText(2_700_000), "—")
    }

    func testBytesUseFixedDecimals() {
        XCTAssertEqual(bytes(0), "0 bytes")
        XCTAssertEqual(bytes(1_350_000_000), 1.35.formatted(.number.precision(.fractionLength(2))) + " GB")
        XCTAssertEqual(bytes(70_000_000), 70.0.formatted(.number.precision(.fractionLength(1))) + " MB")
    }
}
