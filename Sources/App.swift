import SwiftUI

/// SwiftUI quits when the last window of a Window scene closes; exports must keep running, so only Quit quits.
final class AppDelegate: NSObject, NSApplicationDelegate {
    @MainActor static weak var store: Store?

    /// Quitting mid-Replace would leave replaced photos' originals in Photos (duplicates) and could cut between an import and its record.
    @MainActor func applicationShouldTerminate(_ app: NSApplication) -> NSApplication.TerminateReply {
        guard let store = Self.store, store.replacing else { return .terminateNow }
        let alert = NSAlert()
        alert.messageText = String(localized: "Replace with JPEG is running. Stop it first?")
        alert.informativeText = String(localized: "The photos already replaced will have their originals moved to Recently Deleted.")
        alert.addButton(withTitle: String(localized: "Stop and Quit"))
        alert.addButton(withTitle: String(localized: "Keep Running"))
        guard alert.runModal() == .alertFirstButtonReturn else { return .terminateCancel }
        store.replaceQuitAfter = true
        store.stopReplace()
        return .terminateLater
    }

    #if APP_STORE
    func applicationWillTerminate(_ notification: Notification) { BackupAccess.stop() }
    #endif

    func applicationShouldTerminateAfterLastWindowClosed(_ app: NSApplication) -> Bool { false }
    // true = let SwiftUI reopen the main window when the Dock icon is clicked with no window open.
    func applicationShouldHandleReopen(_ app: NSApplication, hasVisibleWindows: Bool) -> Bool { true }
}

@main
struct SpareRollApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @State private var store: Store
    @AppStorage(showInMenuBarKey) private var showInMenuBar = true

    init() {
        let migration = launchMigration  // first: it copies the old settings before anything reads them
        let store = Store()
        store.migrationError = migration.error
        _store = State(initialValue: store)
        AppDelegate.store = store
        ItemTable.seedHiddenColumns()
        // Startup runs here, not in the window: with only the menu bar icon there is no window to trigger it.
        // Unit tests launch the app as a host: never touch the SSD or resume exports from there.
        if !isRunningTests {
            #if APP_STORE
            BackupAccess.start()  // before the first read of the backup folder
            #endif
            Task { @MainActor in
                store.startBackground()
                await store.load()
                Task { await PhotoKitScan.runParityIfRequested(dbURL: dbURL, reportURL: errorLogURL.deletingLastPathComponent().appendingPathComponent("photokit-parity.txt")) }
                await store.startSSDWatch()
                await store.resumeAfterLaunch()
                store.startAutoSync()
                #if !APP_STORE
                // The MCP server's pause/resume channel: only while the Settings toggle is on.
                let controlSocket = ControlSocket { cmd in
                    await MainActor.run {
                        switch cmd {
                        case .pause: store.pause()
                        case .resume: store.resume()
                        case .status: break
                        }
                        return (store.paused, store.jobs.filter { !$0.isFinished }.count)
                    }
                }
                let apply = { controlSocket.setEnabled(UserDefaults.standard.bool(forKey: mcpEnabledKey)) }
                apply()
                NotificationCenter.default.addObserver(forName: UserDefaults.didChangeNotification, object: nil, queue: .main) { _ in apply() }
                #endif
            }
        }
    }

    var body: some Scene {
        Window(mainWindowTitle, id: "main") {
            ContentView().environment(store)
        }
        .defaultSize(width: 1200, height: 750)
        .defaultLaunchBehavior(launchedAtLogin && showInMenuBar ? .suppressed : .automatic)
        .commands { AppCommands(store: store) }

        MenuBarExtra(isInserted: $showInMenuBar) {
            MenuBarContent().environment(store)
        } label: {
            Label("Spare Roll", systemImage: store.menuBusy ? "arrow.triangle.2.circlepath" : "photo.badge.arrow.down")
        }

        Settings { SettingsView().environment(store) }
    }
}

extension FocusedValues { @Entry var showTasks: Binding<Bool>? }

/// The shortcuts live in a menu, not hidden: every action the toolbar has is reachable from the keyboard.
struct AppCommands: Commands {
    let store: Store
    @FocusedBinding(\.showTasks) private var showTasks
    @Environment(\.openWindow) private var openWindow
    @AppStorage(viewModeKey) private var viewMode = ViewMode.list
    @AppStorage(tileSizeKey) private var tileSize = TileSize.medium
    @AppStorage(ItemTable.hiddenColumnsKey) private var hiddenColumns = ""

    /// The sheets live in the main window, which may be closed while only the menu bar icon is showing.
    private func present(_ flag: ReferenceWritableKeyPath<Store, Bool>) {
        openWindow(id: "main")
        NSApp.activate(ignoringOtherApps: true)
        store[keyPath: flag] = true
    }

    var body: some Commands {
        CommandGroup(replacing: .appInfo) {
            Button("About Spare Roll") { AboutPanel.show() }
            #if !APP_STORE
            Button("Check for Updates…") { Updates.shared.checkForUpdates() }.disabled(!Updates.enabled)
            #endif
        }
        CommandGroup(before: .toolbar) {
            Button("As List") { viewMode = .list }.keyboardShortcut("1")
            Button("As Grid") { viewMode = .grid }.keyboardShortcut("2")
            Button("Make Thumbnails Larger") { tileSize = tileSize.zoomed(1) }
                .keyboardShortcut("+").disabled(viewMode != .grid || tileSize == .large)
            Button("Make Thumbnails Smaller") { tileSize = tileSize.zoomed(-1) }
                .keyboardShortcut("-").disabled(viewMode != .grid || tileSize == .small)
            Menu("Columns") {
                ForEach(ItemTable.optionalColumns, id: \.self) { id in
                    Toggle(ItemTable.columnTitle(id), isOn: Binding(get: { !hiddenColumns.split(separator: ",").contains { $0 == id } }, set: { _ in toggleTableColumn(id) }))
                }
            }.disabled(viewMode != .list)
            Button("Statistics…") { store.showStatistics = true }
            Divider()
        }
        CommandMenu("Backup") {
            Button("Back Up") { store.backUpNow() }
                .keyboardShortcut("b").disabled(!store.ssdConnected)
            Button("Scan Photos") { store.sync() }
                .keyboardShortcut("r").disabled(!store.canScan)
            Button("Check Backup") { store.verify(rehash: false) }
                .keyboardShortcut("k", modifiers: [.command, .shift])
                .disabled(store.verifying || store.syncing || store.exporting || !store.ssdConnected)
            Divider()
            Button("Tasks") { showTasks?.toggle() }
                .keyboardShortcut("i", modifiers: [.command, .option]).disabled(showTasks == nil)
            Button("History") { store.showActivity = true }
            Button("Backup Trash…") { store.showTrash = true }
        }
        CommandGroup(replacing: .help) {
            Button("Spare Roll Help") { present(\.showHelp) }.keyboardShortcut("?")
            Button("What's New in Spare Roll") { present(\.showWhatsNew) }
            Button("Set Up Spare Roll…") { present(\.showOnboarding) }
        }
    }
}

struct MenuBarContent: View {
    @Environment(Store.self) private var store
    @Environment(\.openSettings) private var openSettings
    @Environment(\.openWindow) private var openWindow

    private func show(_ action: () -> Void) {
        NSApp.activate(ignoringOtherApps: true)
        action()
    }

    var body: some View {
        // One state line: the lines come most important first, and the full list is in Tasks.
        if let state = store.menuActivity.lines.first { Text(state) }
        if let last = store.menuInfoLine { Text(last) }
        Divider()
        Button("Back Up Now") { store.backUpNow() }.disabled(!store.ssdConnected)
        if store.paused { Button("Resume") { store.resume() } }
        else { Button("Pause Backup") { store.pause() }.disabled(!store.exporting) }
        Button("Scan Photos") { store.sync(quiet: true) }.disabled(!store.canScan)
        Divider()
        Button("Open Spare Roll") { show { openWindow(id: "main") } }
        Button("Settings…") { show { openSettings() } }
        Divider()
        Button("Quit Spare Roll") { NSApp.terminate(nil) }
    }
}
