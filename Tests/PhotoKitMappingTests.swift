import XCTest
@testable import SpareRoll

final class PhotoKitMappingTests: XCTestCase {
    private func res(_ role: ScanRole, _ name: String, _ size: Int64?, uti: String = "") -> ScanResource {
        ScanResource(role: role, filename: name, uti: uti, size: size)
    }

    func testRawPlusJpegLivePhotoMapsLikeTheScript() {
        var a = ScanAsset(localIdentifier: "AAAA/L0/001", isVideo: false, date: Date(timeIntervalSince1970: 0))
        a.subtypes = [.live, .selfie]
        a.albums = ["Trip", "Trip", "Raw"]
        a.resources = [res(.photo, "DSC1.JPG", 5), res(.alternatePhoto, "DSC1.ARW", 40), res(.pairedVideo, "DSC1.MOV", 7), res(.adjustmentData, "a", nil)]
        let r = scanRecord(a, now: "t")
        XCTAssertEqual(r["uuid"] as? String, "AAAA")
        XCTAssertEqual(r["size_bytes"] as? Int64, 5)
        XCTAssertEqual(r["raw_size"] as? Int64, 40)
        XCTAssertEqual(r["live_video_size"] as? Int64, 7)
        XCTAssertEqual(r["kinds"] as? [String], ["live_photo", "selfie", "raw_jpeg"])
        XCTAssertEqual(r["albums"] as? [String], ["Raw", "Trip"])
        XCTAssertEqual(r["edited"] as? Bool, true)
        XCTAssertNil(r["in_icloud"])  // PhotoKit can't say: the merge keeps the old value
    }

    func testMergeKeepsExportStateMarksMissingAndSparesTrashed() {
        let old: [String: DBEntry] = [
            "A": ["uuid": "A", "exported": true, "exported_path": "/x", "first_seen": "old", "raw_size": 9, "in_icloud": true],
            "B": ["uuid": "B", "in_library": true],
            "T": ["uuid": "T", "in_library": true, "trashed_in_photos": true],
        ]
        var a = ScanAsset(localIdentifier: "A/L0/001", isVideo: true)
        a.resources = [res(.video, "A.MOV", 300 << 20)]
        let small = ScanAsset(localIdentifier: "S/L0/001", isVideo: false, resources: [res(.photo, "S.JPG", 10)])
        let m = mergeScan([a, small].map { scanRecord($0, now: "n") }, into: old, now: "n", thresholds: SyncThresholds(videoBytes: 200 << 20, photoBytes: 10 << 20))
        XCTAssertEqual(m.db["A"]?["exported_path"] as? String, "/x")
        XCTAssertEqual(m.db["A"]?["first_seen"] as? String, "old")
        XCTAssertEqual(m.db["A"]?["in_icloud"] as? Bool, true)
        XCTAssertNil(m.db["A"]?["raw_size"])  // the RAW is gone from the asset
        XCTAssertNil(m.db["S"])  // under the photo threshold
        XCTAssertEqual(m.db["B"]?["in_library"] as? Bool, false)
        XCTAssertEqual(m.db["T"]?["in_library"] as? Bool, true)
        XCTAssertEqual([m.added, m.updated, m.newlyDeleted], [0, 1, 1])
    }

    func testParityReportCountsMissingAndSizeMismatch() {
        let db: [String: DBEntry] = ["A": ["uuid": "A", "filename": "A.MOV", "type": "video", "size_bytes": 100],
                                     "B": ["uuid": "B", "filename": "B.JPG", "type": "photo", "size_bytes": 5]]
        let scan: [DBEntry] = [["uuid": "A", "filename": "A.MOV", "type": "video", "size_bytes": 99]]
        let text = parityReport(scan: scan, db: db, thresholds: SyncThresholds())
        XCTAssertTrue(text.contains("In DB, missing from scan: 1 (0 expected"))
        XCTAssertTrue(text.contains("size_bytes: 1"))
        XCTAssertTrue(text.contains("A db=100 scan=99"))
    }

    func testUnknownSizeKeepsOldSizeAndPassesThreshold() {
        let shared = ScanAsset(localIdentifier: "S/L0/001", isVideo: false, inSharedAlbum: true, resources: [res(.photo, "S.JPG", nil)])
        let t = SyncThresholds(videoBytes: 200 << 20, photoBytes: 10 << 20)
        XCTAssertTrue(passesThreshold(scanRecord(shared, now: "n"), t))
        let m = mergeScan([scanRecord(shared, now: "n")], into: ["S": ["uuid": "S", "size_bytes": 123]], now: "n", thresholds: t)
        XCTAssertEqual((m.db["S"]?["size_bytes"] as? NSNumber)?.int64Value, 123)
        let fresh = mergeScan([scanRecord(shared, now: "n")], into: [:], now: "n", thresholds: t)
        XCTAssertEqual((fresh.db["S"]?["size_bytes"] as? NSNumber)?.int64Value, 0)  // new item: 0 shows "—"
    }
}
