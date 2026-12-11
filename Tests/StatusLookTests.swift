import XCTest
@testable import PhotosTracker

final class StatusLookTests: XCTestCase {
    private func item(_ fields: String) throws -> Item {
        let dec = JSONDecoder(); dec.keyDecodingStrategy = .convertFromSnakeCase
        return try dec.decode(Item.self, from: Data(("{\"uuid\":\"U\",\"filename\":\"a.jpg\",\"type\":\"photo\",\"size_bytes\":1," + fields + "}").utf8))
    }

    /// Every status gets its own symbol, tint and spoken word, so none is shown by color alone.
    func testEveryStatusHasSymbolTintAndWord() throws {
        let cases: [(String, String, NSColor, String)] = [
            (#""exported":false,"in_library":true"#, "arrow.up.circle", .secondaryLabelColor, "To Back Up"),
            (#""exported":false,"in_library":true,"hidden":true"#, "eye.slash", .secondaryLabelColor, "To Back Up · Hidden"),
            (#""exported":true,"in_library":true"#, "checkmark.circle.fill", .systemGreen, "Backed Up"),
            (#""exported":true,"in_library":true,"raw_size":5"#, "exclamationmark.triangle.fill", .systemOrange, "Backed Up · RAW missing on the backup location"),
            (#""exported":true,"in_library":false"#, "externaldrive.fill", .systemPurple, "Only on Backup"),
            (#""exported":true,"in_library":true,"replaced_by":"N""#, "arrow.triangle.swap", .systemTeal, "JPEG Replaced"),
            (#""exported":false,"in_library":true,"shared_with_you":true"#, "person.2", .secondaryLabelColor, "Shared with You — not saved to library"),
            (#""exported":false,"in_library":true,"trashed_in_photos":true"#, "trash", .secondaryLabelColor, "In Recently Deleted"),
            (#""exported":false,"in_library":false"#, "exclamationmark.triangle.fill", .systemOrange, "Deleted from Photos"),
        ]
        for (fields, symbol, tint, text) in cases {
            XCTAssertEqual(statusLook(try item(fields), job: nil), StatusLook(symbol: symbol, tint: tint, text: text), fields)
        }
    }

    func testLiveJobOverridesTheStoredStatus() throws {
        let job = Job(item: try item(#""exported":false,"in_library":true"#))
        XCTAssertEqual(statusLook(job.item, job: job).symbol, "clock")  // queued
        job.state = .downloading; job.progress = 0.42
        XCTAssertEqual(statusLook(job.item, job: job), StatusLook(symbol: "arrow.triangle.2.circlepath", tint: .systemBlue, text: "Backing up 42%"))
    }
}
