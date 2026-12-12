#if !APP_STORE
import Sparkle
import SwiftUI

/// The one Sparkle updater (Developer ID build only; the App Store updates the app itself).
@MainActor
final class Updates {
    static let shared = Updates()

    /// No update checks while developing or under tests: Debug builds carry no real feed key and tests must not touch the network.
    static let enabled: Bool = {
        #if DEBUG
        false
        #else
        !isRunningTests
        #endif
    }()

    private let controller = SPUStandardUpdaterController(startingUpdater: Updates.enabled, updaterDelegate: nil, userDriverDelegate: nil)
    var updater: SPUUpdater { controller.updater }

    func checkForUpdates() { controller.checkForUpdates(nil) }
}

/// Settings > General: automatic checks toggle and a manual check.
struct UpdatesSection: View {
    @State private var automatic = Updates.shared.updater.automaticallyChecksForUpdates

    var body: some View {
        Section("Updates") {
            LabeledContent("Updates") {
                Toggle("Check for updates automatically", isOn: $automatic).toggleStyle(.checkbox)
                    .onChange(of: automatic) { _, on in Updates.shared.updater.automaticallyChecksForUpdates = on }
            }
            Button("Check Now") { Updates.shared.checkForUpdates() }.disabled(!Updates.enabled)
        }
    }
}
#endif
