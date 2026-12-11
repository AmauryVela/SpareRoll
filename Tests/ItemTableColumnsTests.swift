import XCTest
@testable import PhotosTracker

final class ItemTableColumnsTests: XCTestCase {
    func testDateIsAbbreviatedAndLocalized() {
        XCTAssertEqual(dateLabel("2026-09-18", locale: Locale(identifier: "en_US")), "Sep 18, 2026")
        XCTAssertEqual(dateLabel("2026-09-18", locale: Locale(identifier: "es_ES")), "18 sept 2026")
        XCTAssertEqual(dateLabel("", locale: Locale(identifier: "en_US")), "")  // no date: stays empty
    }

    func testNewInstallHidesOptionalColumnsAndExistingTableKeepsThem() throws {
        let fresh = try XCTUnwrap(UserDefaults(suiteName: "ItemTableColumnsTests.fresh"))
        fresh.removePersistentDomain(forName: "ItemTableColumnsTests.fresh")
        ItemTable.seedHiddenColumns(fresh)
        XCTAssertEqual(fresh.string(forKey: ItemTable.hiddenColumnsKey), "duration,icloud,exported")
        toggleTableColumn("icloud", fresh)
        XCTAssertEqual(fresh.string(forKey: ItemTable.hiddenColumnsKey), "duration,exported")

        let old = try XCTUnwrap(UserDefaults(suiteName: "ItemTableColumnsTests.old"))
        old.removePersistentDomain(forName: "ItemTableColumnsTests.old")
        old.set(Data(), forKey: "NSTableView Columns v3 ItemTable")
        ItemTable.seedHiddenColumns(old)
        XCTAssertEqual(old.string(forKey: ItemTable.hiddenColumnsKey), "")
    }
}
