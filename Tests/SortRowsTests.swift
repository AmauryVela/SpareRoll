import XCTest
@testable import PhotosTracker

final class SortRowsTests: XCTestCase {
    private func item(_ name: String, _ size: Int64, date: String, raw: Int64 = 0) throws -> Item {
        let json = #"{"uuid":"\#(name)","filename":"\#(name)","type":"video","size_bytes":\#(size),"date":"\#(date)","raw_size":\#(raw)}"#
        let dec = JSONDecoder(); dec.keyDecodingStrategy = .convertFromSnakeCase
        return try dec.decode(Item.self, from: Data(json.utf8))
    }

    func testSizeSortCountsRawCompanion() throws {
        let big = try item("big.jpg", 5, date: "2024-01-01", raw: 100), small = try item("small.jpg", 50, date: "2024-01-01")
        XCTAssertEqual(sortRows([small, big], by: [KeyPathComparator(\Item.totalSize, order: .reverse)]).map(\.filename), ["big.jpg", "small.jpg"])
    }

    func testSortsLikeTheColumnsAsk() throws {
        let rows = [try item("b.mov", 5, date: "2024-01-01"), try item("a.mov", 9, date: "2023-01-01"), try item("c.mov", 1, date: "2025-01-01")]
        XCTAssertEqual(sortRows(rows, by: [KeyPathComparator(\Item.totalSize, order: .reverse)]).map(\.filename), ["a.mov", "b.mov", "c.mov"])
        XCTAssertEqual(sortRows(rows, by: [KeyPathComparator(\Item.filename)]).map(\.filename), ["a.mov", "b.mov", "c.mov"])
        XCTAssertEqual(sortRows(rows, by: [KeyPathComparator(\Item.dateText, order: .reverse)]).map(\.filename), ["c.mov", "b.mov", "a.mov"])
    }
}

final class ColumnSortTests: XCTestCase {
    /// Every sortable column maps to a comparator and back, so a header click always sorts and shows its arrow.
    func testRoundTrip() {
        for key in ["filename", "size", "date", "status", "exported"] {
            for asc in [true, false] {
                let d = NSSortDescriptor(key: key, ascending: asc)
                XCTAssertEqual(comparator(d).flatMap(descriptor), d, key)
            }
        }
    }
}
