import XCTest
@testable import PhotosTracker

final class ScanGuardTests: XCTestCase {
    /// A scan saves the whole DB, so it must refuse while any other DB writer runs or its save erases that writer's records.
    @MainActor func testScanRefusesWhileAnotherWriterRuns() {
        let store = Store()
        let writers: [ReferenceWritableKeyPath<Store, Bool>] = [\.replacing, \.verifying, \.copying, \.trashing, \.markingToDelete, \.syncing]
        for flag in writers {
            store[keyPath: flag] = true
            XCTAssertFalse(store.canScan, "\(flag)")
            XCTAssertNil(store.sync(), "\(flag)")
            store[keyPath: flag] = false
        }
        XCTAssertTrue(store.canScan)
    }

    /// A paused queue with files waiting writes nothing, and Compare only reads: neither may block the scan.
    @MainActor func testPausedQueueAndCompareDoNotBlockScan() throws {
        let dec = JSONDecoder(); dec.keyDecodingStrategy = .convertFromSnakeCase
        let store = Store()
        store.jobs = [Job(item: try dec.decode(Item.self, from: Data(#"{"uuid":"U","filename":"f.MOV","type":"video","size_bytes":1}"#.utf8)))]
        let wasPaused = store.paused
        store.paused = true
        defer { store.paused = wasPaused }
        store.comparing = true
        XCTAssertFalse(store.activeJobs.isEmpty)
        XCTAssertTrue(store.canScan)
    }
}
