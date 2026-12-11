import XCTest
@testable import PhotosTracker

final class StatisticsTests: XCTestCase {
    private func item(_ json: String) throws -> Item {
        let dec = JSONDecoder(); dec.keyDecodingStrategy = .convertFromSnakeCase
        return try dec.decode(Item.self, from: Data(json.utf8))
    }

    func testReplaceSplitByThirtyDaysAndYears() throws {
        var cal = Calendar(identifier: .gregorian); cal.timeZone = TimeZone(identifier: "UTC")!
        let now = cal.date(from: DateComponents(year: 2026, month: 11, day: 28, hour: 12))!
        let items = try [
            // replaced 14 Nov: 30 days not over yet -> waiting, frees 14 Dec
            item(#"{"uuid":"A","filename":"a","type":"photo","size_bytes":10,"date":"2024-05-01T10:00:00","exported":true,"kinds":["raw_jpeg"],"raw_size":100,"replaced_by":"N","deleted_at":"2026-11-14T12:00:00"}"#),
            item(#"{"uuid":"B","filename":"b","type":"photo","size_bytes":10,"date":"2024-05-02T10:00:00","exported":true,"kinds":["raw_jpeg"],"raw_size":50,"replaced_by":"N","deleted_at":"2026-11-14T08:00:00"}"#),
            // replaced 20 Oct: over 30 days -> freed
            item(#"{"uuid":"C","filename":"c","type":"photo","size_bytes":10,"date":"2023-01-01T10:00:00","exported":true,"raw_size":7,"replaced_by":"N","deleted_at":"2026-10-20T08:00:00"}"#),
            // new JPEG-only item, not backed up; and a shared copy that must not count
            item(#"{"uuid":"N","filename":"n","type":"photo","size_bytes":4,"date":"2024-05-01T10:00:00","replaces":"A"}"#),
            item(#"{"uuid":"S","filename":"s","type":"video","size_bytes":99,"shared":true}"#),
        ]
        let s = libraryStats(items, now: now, calendar: cal)
        XCTAssertEqual(s.waiting.count, 1)
        XCTAssertEqual(s.waiting[0].count, 2)
        XCTAssertEqual(s.waiting[0].bytes, 150)
        XCTAssertEqual(cal.dateComponents([.month, .day], from: s.waiting[0].freesOn), DateComponents(month: 12, day: 14))
        XCTAssertEqual(s.freed, StatsBucket(items: 1, bytes: 7))
        XCTAssertEqual(s.backup.done, StatsBucket(items: 3, bytes: 157))  // replaced items count only their RAW
        XCTAssertEqual(s.backup.pending, StatsBucket(items: 1, bytes: 4))
        XCTAssertEqual(s.byYear.map(\.year), ["2024", "2023"])
        XCTAssertEqual(s.byYear[0].split.total, StatsBucket(items: 3, bytes: 154))
        XCTAssertEqual(s.byKind[.rawJpeg]?.total.items, 3)
    }

    func testDeletedBeforeBackupIsNotPending() throws {
        let items = try [
            item(#"{"uuid":"P","filename":"p","type":"photo","size_bytes":5,"date":"2024-01-01T10:00:00","in_library":true}"#),
            item(#"{"uuid":"L","filename":"l","type":"video","size_bytes":40,"date":"2024-01-01T10:00:00","in_library":false}"#),
            item(#"{"uuid":"E","filename":"e","type":"photo","size_bytes":7,"date":"2024-01-01T10:00:00","in_library":false,"exported":true}"#),
            item(#"{"uuid":"S","filename":"s","type":"photo","size_bytes":99,"shared":true}"#),
        ]
        XCTAssertEqual(items.map(\.isPending), [true, false, false, false])
        let s = libraryStats(items, now: Date())
        XCTAssertEqual(s.backup.pending, StatsBucket(items: 1, bytes: 5))
        XCTAssertEqual(s.backup.done, StatsBucket(items: 1, bytes: 7))  // exported, then deleted: still backed up
        XCTAssertEqual(s.lost, StatsBucket(items: 1, bytes: 40))
        XCTAssertNil(s.byKind[.video])
    }
}
