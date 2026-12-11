import XCTest
@testable import PhotosTracker

final class ExplainerTests: XCTestCase {
    private func freshDefaults() -> UserDefaults {
        let name = "ExplainerTests.\(UUID().uuidString)"
        let d = UserDefaults(suiteName: name)!
        addTeardownBlock { d.removePersistentDomain(forName: name) }
        return d
    }

    func testExplainerIsSeenPerAction() {
        let d = freshDefaults()
        XCTAssertFalse(Explainer.replace.isSeen(in: d))
        d.set(true, forKey: Explainer.replace.seenKey)
        XCTAssertTrue(Explainer.replace.isSeen(in: d))
        XCTAssertFalse(Explainer.emptyTrash.isSeen(in: d), "each action has its own flag")
        XCTAssertEqual(Set([Explainer.replace, .toDelete, .emptyTrash].map(\.seenKey)).count, 3)
    }

    func testWhatsNewShowsOncePerVersionAndNeverOnAFreshInstall() {
        XCTAssertTrue(whatsNewDue(lastSeen: nil, current: "0.81", freshInstall: false), "an existing user's first launch of the redesign")
        XCTAssertTrue(whatsNewDue(lastSeen: "0.80", current: "0.81", freshInstall: false))
        XCTAssertFalse(whatsNewDue(lastSeen: "0.81", current: "0.81", freshInstall: false))
        XCTAssertFalse(whatsNewDue(lastSeen: nil, current: "0.81", freshInstall: true))
        XCTAssertFalse(whatsNewDue(lastSeen: nil, current: "", freshInstall: false), "no version to compare")
    }
}
