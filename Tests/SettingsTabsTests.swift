import SwiftUI
import XCTest
@testable import PhotosTracker

@MainActor
final class SettingsTabsTests: XCTestCase {
    private func scrollViews(in v: NSView) -> [NSScrollView] {
        (v as? NSScrollView).map { [$0] } ?? v.subviews.flatMap(scrollViews)
    }

    /// Each tab scrolls inside the window (Backup is the longest, about two screens), but never runs away.
    func testEveryTabFitsTheWindow() throws {
        let store = Store()
        UserDefaults.standard.set("http://immich.test", forKey: immichURLKey)  // the Immich tab only scrolls once a server is set up
        defer { UserDefaults.standard.removeObject(forKey: immichURLKey) }
        for tab in ["general", "backup", "immich", "advanced"] {
            UserDefaults.standard.set(tab, forKey: "settingsTab")
            let host = NSHostingView(rootView: SettingsView().environment(store))
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 560, height: 520), styleMask: [.titled], backing: .buffered, defer: false)
            window.contentView = host
            host.layoutSubtreeIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.5))
            host.layoutSubtreeIfNeeded()
            let heights = scrollViews(in: host).compactMap { $0.documentView?.frame.height }
            XCTAssertFalse(heights.isEmpty, tab)
            XCTAssertTrue(heights.allSatisfy { $0 <= 1300 }, "\(tab) \(heights)")
        }
        UserDefaults.standard.removeObject(forKey: "settingsTab")
    }

    /// The pasted report names the kind of location and counts, never a volume name or path.
    func testDiagnosticsHoldNoPersonalData() {
        let kind = locationKind("/Volumes/Photos Backup/Backup", isNetwork: false)
        let report = diagnosticsReport(version: "0.81 (76)", macOS: "Version 15.1", location: kind, free: "1.2 TB", tracked: 10, backedUp: 4)
        XCTAssertTrue(report.contains("0.81 (76)") && report.contains("external disk, 1.2 TB free") && report.contains("Items backed up: 4"))
        for secret in ["Photos Backup", "/Volumes", NSHomeDirectory()] { XCTAssertFalse(report.contains(secret), secret) }
        XCTAssertTrue(diagnosticsReport(version: "1", macOS: "m", location: kind, free: nil, tracked: 0, backedUp: 0).contains("not connected"))
    }
}
