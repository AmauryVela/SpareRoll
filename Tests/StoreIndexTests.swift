import XCTest
@testable import PhotosTracker

@MainActor
final class StoreIndexTests: XCTestCase {
    /// A URL built without `isDirectory:` lstats the path (a freeze on a slow share), and for a real folder
    /// it would come back as a directory URL. An explicit "not a directory" proves no stat happened.
    func testExportedFilesNeverStatsThePath() throws {
        let dec = JSONDecoder(); dec.keyDecodingStrategy = .convertFromSnakeCase
        let folder = NSTemporaryDirectory()  // exists and is a directory
        let json = #"[{"uuid":"A","filename":"a","type":"video","size_bytes":1,"exported_path":"\#(folder)"}]"#
        let store = Store()
        store.items = try dec.decode([Item].self, from: Data(json.utf8))
        XCTAssertEqual(store.exportedFiles(["A"]).map(\.hasDirectoryPath), [false])
    }

    func testSettingItemsRebuildsIndexAndTotals() throws {
        let dec = JSONDecoder(); dec.keyDecodingStrategy = .convertFromSnakeCase
        let json = #"[{"uuid":"A","filename":"a","type":"video","size_bytes":10,"exported":true},{"uuid":"B","filename":"b","type":"photo","size_bytes":5}]"#
        let store = Store()
        let before = store.itemsVersion
        store.items = try dec.decode([Item].self, from: Data(json.utf8))
        XCTAssertEqual(store.byID.count, 2)
        XCTAssertEqual(store.totalBytes, 15)
        XCTAssertEqual(store.exportedBytes, 10)
        XCTAssertGreaterThan(store.itemsVersion, before)
        store.items[1].exported = true  // in-place mutation (what markExported does) must re-index too
        XCTAssertEqual(store.exportedBytes, 15)
        XCTAssertEqual(store.byID["B"]?.isExported, true)
        var a = store.items[0]; a.exported = false  // one-item patch (markExported) keeps index and totals in step
        let v = store.itemsVersion
        store.replaceItem(a)
        XCTAssertEqual(store.exportedBytes, 5)
        XCTAssertEqual(store.totalBytes, 15)
        XCTAssertEqual(store.byID["A"]?.isExported, false)
        XCTAssertEqual(store.items[0].isExported, false)
        XCTAssertGreaterThan(store.itemsVersion, v)  // the table still refreshes
    }

    func testActiveJobsFollowStateChangesAndAppends() throws {
        let dec = JSONDecoder(); dec.keyDecodingStrategy = .convertFromSnakeCase
        let items = try dec.decode([Item].self, from: Data(#"[{"uuid":"A","filename":"a","type":"photo","size_bytes":1},{"uuid":"B","filename":"b","type":"photo","size_bytes":1}]"#.utf8))
        let store = Store()
        store.jobs = [Job(item: items[0])]  // never export(): that would write the live app's saved queue
        XCTAssertEqual(Set(store.activeJobs.keys), ["A"])
        store.jobs[0].state = .done("x")  // cached dictionary must notice a state change...
        XCTAssertTrue(store.activeJobs.isEmpty)
        store.jobs.append(Job(item: items[1]))  // ...and a new job
        XCTAssertEqual(Set(store.activeJobs.keys), ["B"])
    }
}

@MainActor
final class PhotosUUIDTests: XCTestCase {
    func testReplacedOriginalOpensItsLastReplacement() throws {
        let dec = JSONDecoder(); dec.keyDecodingStrategy = .convertFromSnakeCase
        let json = #"[{"uuid":"A","filename":"a","type":"photo","size_bytes":1,"replaced_by":"B"},{"uuid":"B","filename":"b","type":"photo","size_bytes":1,"replaced_by":"C"},{"uuid":"C","filename":"c","type":"photo","size_bytes":1}]"#
        let byID = Dictionary(uniqueKeysWithValues: try dec.decode([Item].self, from: Data(json.utf8)).map { ($0.uuid, $0) })
        XCTAssertEqual(Store.photosUUID(for: "A", in: byID), "C")
        XCTAssertEqual(Store.photosUUID(for: "B", in: byID), "C")
        XCTAssertEqual(Store.photosUUID(for: "C", in: byID), "C")
    }
}
