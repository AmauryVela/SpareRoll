import XCTest
@testable import PhotosTracker

@MainActor
final class AuditFixTests: XCTestCase {
    private func items(_ json: String) throws -> [Item] {
        let dec = JSONDecoder(); dec.keyDecodingStrategy = .convertFromSnakeCase
        return try dec.decode([Item].self, from: Data(json.utf8))
    }

    /// A job the runner is done with must never stay mid-flight (the Tasks panel showed "Verifying and saving…" forever).
    func testSettleFailsAJobLeftMidFlightAndKeepsFinalStates() throws {
        let item = try items(#"[{"uuid":"A","filename":"IMG_1.PNG","type":"photo","size_bytes":1}]"#)[0]
        let store = Store()
        let stuck = Job(item: item); stuck.state = .saving
        store.settle(stuck)
        guard case .failed = stuck.state else { return XCTFail("still \(stuck.state)") }
        let done = Job(item: item); done.state = .done("Photos/IMG_1.PNG")
        let queued = Job(item: item)  // put back in the queue by a pause
        store.settle(done); store.settle(queued)
        XCTAssertEqual(done.state, .done("Photos/IMG_1.PNG"))
        XCTAssertEqual(queued.state, .queued)
    }

    /// A share that refuses the Finder dates must not fail (or undo) a copy that is already in place.
    func testRefusedDatesDoNotFailTheMove() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let partial = dir.appendingPathComponent("a.jpg.partial"), final = dir.appendingPathComponent("a.jpg")
        try Data("x".utf8).write(to: partial)
        struct Refused: Error {}
        XCTAssertNoThrow(try moveAndStamp(partial, to: final, taken: .now, stamp: { _, _ in throw Refused() }))
        XCTAssertTrue(FileManager.default.fileExists(atPath: final.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: partial.path))
    }

    /// The DB's timestamps are Gregorian whatever calendar the Mac uses (Buddhist 2026 would be year 1483 here).
    func testDBTimestampsParseAsGregorian() throws {
        let f = DateFormatter.dbLocal
        XCTAssertEqual(f.calendar.identifier, .gregorian)
        XCTAssertEqual(f.locale.identifier, "en_US_POSIX")
        let parts = Calendar(identifier: .gregorian).dateComponents(in: f.timeZone, from: try XCTUnwrap(f.date(from: "2026-12-11T10:30:00")))
        XCTAssertEqual([parts.year, parts.month, parts.day, parts.hour], [2026, 12, 11, 10])
        let buddhist = DateFormatter(); buddhist.calendar = Calendar(identifier: .buddhist); buddhist.dateFormat = f.dateFormat
        XCTAssertNotEqual(buddhist.date(from: "2026-12-11T10:30:00"), f.date(from: "2026-12-11T10:30:00"), "the trap this guards against")
    }

    /// Retry Failed must queue the item as it is now (a scan may have fixed its size), not the snapshot the job was queued with.
    func testRetryUsesTheCurrentItem() throws {
        let store = Store()
        store.items = try items(#"[{"uuid":"A","filename":"a","type":"photo","size_bytes":0}]"#)
        let job = Job(item: store.items[0])
        store.replaceItem(try items(#"[{"uuid":"A","filename":"a","type":"photo","size_bytes":123}]"#)[0])
        XCTAssertEqual(store.currentItems(of: [job]).first?.sizeBytes, 123)
    }

    /// The "already on the disk" check is case-insensitive and ignores the item's own path, like the scan it replaced.
    func testPathOwnersMatchMixedCaseButNotSelf() throws {
        let store = Store()
        let list = try items(#"[{"uuid":"A","filename":"a","type":"photo","size_bytes":1,"exported_path":"/Backup/Photos/IMG_1.JPG"},{"uuid":"B","filename":"b","type":"photo","size_bytes":1}]"#)
        store.exportedPathOwners = Store.pathOwners(list)
        XCTAssertTrue(store.ownedByAnother("/backup/photos/img_1.jpg", than: "B"))
        XCTAssertFalse(store.ownedByAnother("/backup/photos/img_1.jpg", than: "A"))
        XCTAssertFalse(store.ownedByAnother("/Backup/Photos/IMG_2.JPG", than: "B"))
    }
}
