import XCTest
@testable import PhotosTracker

final class TestIsolationTests: XCTestCase {
    /// The test host is the app itself: its standard defaults must not be the installed app's domain.
    func testHostDoesNotUseTheProductionDefaults() {
        let production = "com.amauryvela.PhotosTracker"
        XCTAssertNotEqual(Bundle.main.bundleIdentifier, production)
        let key = "isolationProbe"
        UserDefaults.standard.set(true, forKey: key)
        defer { UserDefaults.standard.removeObject(forKey: key) }
        XCTAssertNil(UserDefaults.standard.persistentDomain(forName: production)?[key])
    }
}
