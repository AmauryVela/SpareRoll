import XCTest
@testable import PhotosTracker

final class ExportEstimateTests: XCTestCase {
    let now = Date(timeIntervalSince1970: 10_000)
    func s(_ ago: Double, _ b: Int64) -> (date: Date, bytes: Int64) { (now.addingTimeInterval(-ago), b) }

    func testTooLittleDataIsNil() {
        XCTAssertNil(exportEstimate(samples: [s(30, 0), s(0, 100)], now: now, remaining: 1000))
    }
    func testSteadyRate() {
        let e = exportEstimate(samples: [s(200, 0), s(100, 1000), s(0, 2000)], now: now, remaining: 5000)
        XCTAssertEqual(e?.bytesPerSecond ?? 0, 10, accuracy: 0.001)
        XCTAssertEqual(e?.seconds ?? 0, 500, accuracy: 0.001)
    }
    func testOldSamplesAreIgnored() {
        // The slow stretch 20 minutes ago is outside the window; only 10 B/s counts.
        let e = exportEstimate(samples: [s(1200, 0), s(1100, 1), s(300, 5000), s(0, 8000)], now: now, remaining: 100)
        XCTAssertEqual(e?.bytesPerSecond ?? 0, 10, accuracy: 0.001)
    }
}
