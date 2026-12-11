import XCTest
@testable import PhotosTracker

final class MenuTextTests: XCTestCase {
    private var cal: Calendar { .current }  // the formatters use the current time zone too
    private func at(_ d: Int, _ h: Int, _ m: Int, month: Int = 12) -> Date {
        cal.date(from: DateComponents(year: 2026, month: month, day: d, hour: h, minute: m))!
    }

    func testDayTimeUsesRelativeDayThenDate() {
        let now = at(1, 15, 6)
        XCTAssertTrue(menuDayTime(at(1, 0, 6), now: now, calendar: cal).hasPrefix("today"))
        XCTAssertTrue(menuDayTime(at(30, 10, 54, month: 11), now: now, calendar: cal).hasPrefix("yesterday"))
        XCTAssertTrue(menuDayTime(at(28, 10, 54, month: 11), now: now, calendar: cal).hasPrefix("Nov 28"))
    }

    func testInfoLineJoinsBothTimesAndSkipsMissingOnes() {
        let now = at(1, 15, 6)
        XCTAssertNil(menuInfoLine(lastBackup: nil, lastSync: nil, now: now, calendar: cal))
        XCTAssertEqual(menuInfoLine(lastBackup: nil, lastSync: at(1, 9, 0), now: now, calendar: cal)?.hasPrefix("Last scan"), true)
        let both = menuInfoLine(lastBackup: at(1, 9, 0), lastSync: at(1, 9, 0), now: now, calendar: cal)
        XCTAssertEqual(both?.components(separatedBy: " · ").count, 2)
        XCTAssertEqual(both?.hasPrefix("Last backup"), true)
    }

    func testPendingNote() {
        let now = at(1, 15, 6)
        func note(_ pending: Int = 5, auto: Bool = true, last: Date? = nil, hours: Int = 24, wait: Bool = false, tm: Bool = false) -> String? {
            menuPendingNote(pending: pending, autoEnabled: auto, lastRun: last, intervalHours: hours, now: now, calendar: cal,
                            waitForTimeMachine: wait, timeMachineRunning: tm)
        }
        XCTAssertNil(note(0))
        XCTAssertEqual(note(), "5 to back up")
        XCTAssertEqual(note(wait: true, tm: true), "5 waiting for Time Machine")
        XCTAssertEqual(note(last: at(1, 0, 6)), "5 to back up · next automatic backup tomorrow")
        XCTAssertTrue(note(last: at(1, 12, 6), hours: 6)?.hasPrefix("5 to back up · next automatic backup ~6:06") == true)
        XCTAssertEqual(note(last: at(1, 8, 0), hours: 6), "5 to back up")  // due: the next tick runs it
        XCTAssertEqual(note(auto: false, last: at(1, 0, 6)), "5 to back up")
    }
}
