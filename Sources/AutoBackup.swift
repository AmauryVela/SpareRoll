import AppKit
import IOKit.ps
import ServiceManagement
import UserNotifications

// Background mode: the menu bar icon, the Dock icon that follows the main window, and the once-a-day automatic backup.

let showInMenuBarKey = "showInMenuBar"
let autoBackupKey = "autoBackup"
let autoBackupOnlyOnPowerKey = "autoBackupOnlyOnPower"
let autoBackupWaitTimeMachineKey = "autoBackupWaitTimeMachine"
let autoBackupIntervalHoursKey = "autoBackupIntervalHours"
private let autoBackupLastRunKey = "autoBackupLastRun"
private let destinationSeenKey = "destinationLastSeen"
private let destinationAlertedKey = "destinationAlerted"

/// Hours between automatic backups; 24 means once per calendar day. Unset means every 3 hours.
func autoBackupIntervalHours(_ d: UserDefaults = .standard) -> Int { d.object(forKey: autoBackupIntervalHoursKey) as? Int ?? 3 }

/// A run is due again: a new calendar day for "once a day", otherwise `hours` since the last run.
func autoBackupDue(lastRun: Date?, now: Date, hours: Int, calendar: Calendar = .current) -> Bool {
    guard let lastRun else { return true }
    if hours >= 24 { return !calendar.isDate(lastRun, inSameDayAs: now) }
    return now.timeIntervalSince(lastRun) >= Double(hours) * 3600
}

/// Whether the automatic backup should start now: on, not yet run today, every condition met. A failed condition just means "later".
func autoBackupShouldRun(enabled: Bool, lastRun: Date?, intervalHours: Int, now: Date, calendar: Calendar = .current,
                         onPower: Bool, onlyOnPower: Bool, timeMachineRunning: Bool, waitForTimeMachine: Bool,
                         destinationConnected: Bool) -> Bool {
    guard enabled, destinationConnected else { return false }
    if !autoBackupDue(lastRun: lastRun, now: now, hours: intervalHours, calendar: calendar) { return false }
    if onlyOnPower && !onPower { return false }
    if waitForTimeMachine && timeMachineRunning { return false }
    return true
}

/// Files at once for the running queue. An automatic run goes one at a time unless a window is open; the user's setting is never rewritten.
func effectiveConcurrency(setting: Int, automatic: Bool, windowOpen: Bool) -> Int {
    automatic && !windowOpen ? 1 : setting
}

/// The destination has been missing for 3 days with automatic backup on, and the user wasn't told yet.
func destinationAlertDue(enabled: Bool, lastSeen: Date?, now: Date, alreadyAlerted: Bool) -> Bool {
    guard enabled, !alreadyAlerted, let lastSeen else { return false }
    return now.timeIntervalSince(lastSeen) >= 3 * 86400
}

func onACPower() -> Bool {
    guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
          let type = IOPSGetProvidingPowerSourceType(info)?.takeRetainedValue() as String? else { return true }
    return type == kIOPMACPowerKey
}

/// `tmutil status` prints "Running = 1" while a backup runs. Off the main thread; on any doubt, not running.
func timeMachineRunning() async -> Bool {
    #if APP_STORE
    return false  // the sandbox can't run tmutil: treat Time Machine as idle
    #else
    return await offMain(fallback: false) {
        let p = Process(), pipe = Pipe()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/tmutil")
        p.arguments = ["status"]
        p.standardOutput = pipe
        guard (try? p.run()) != nil else { return false }
        let out = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        p.waitUntilExit()
        return out.contains("Running = 1")
    }
    #endif
}

/// Only used for failures that need action, and for the long-missing destination.
func notifyUser(_ title: String, _ body: String) {
    let content = UNMutableNotificationContent()
    content.title = title
    content.body = body
    UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil))
}

func askNotificationPermission() {
    UNUserNotificationCenter.current().requestAuthorization(options: [.alert]) { _, _ in }
}

/// Login item for the app itself; the system keeps the state, so Settings reads it back every time.
var launchAtLogin: Bool {
    get { SMAppService.mainApp.status == .enabled }
    set { try? newValue ? SMAppService.mainApp.register() : SMAppService.mainApp.unregister() }
}

/// True when macOS started the app as a login item: then no window opens, only the menu bar icon.
let launchedAtLogin: Bool = {
    let event = NSAppleEventManager.shared().currentAppleEvent
    return event?.paramDescriptor(forKeyword: AEKeyword(keyAEPropData))?.enumCodeValue == OSType(keyAELaunchedAsLogInItem)
}()

/// Why the menu can't say "Backed up" while items are pending; nil when none are.
func menuPendingNote(pending: Int, autoEnabled: Bool, lastRun: Date?, intervalHours: Int, now: Date, calendar: Calendar = .current,
                     waitForTimeMachine: Bool, timeMachineRunning: Bool) -> String? {
    guard pending > 0 else { return nil }
    if autoEnabled, waitForTimeMachine, timeMachineRunning { return String(localized: "\(pending) waiting for Time Machine") }
    if autoEnabled, let lastRun, !autoBackupDue(lastRun: lastRun, now: now, hours: intervalHours, calendar: calendar) {
        if intervalHours >= 24 { return String(localized: "\(pending) to back up · next automatic backup tomorrow") }
        let next = lastRun.addingTimeInterval(Double(intervalHours) * 3600)
        let when = calendar.isDate(next, inSameDayAs: now) ? next.formatted(.dateTime.hour().minute()) : menuDayTime(next, now: now, calendar: calendar)
        return String(localized: "\(pending) to back up · next automatic backup ~\(when)")
    }
    return String(localized: "\(pending) to back up")
}

/// "today 00:06", "yesterday 10:54" or "Nov 28 10:54": the day word is the system's, so it follows the locale.
func menuDayTime(_ date: Date, now: Date, calendar: Calendar = .current) -> String {
    let time = date.formatted(.dateTime.hour().minute())
    let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: date), to: calendar.startOfDay(for: now)).day ?? 99
    guard days == 0 || days == 1 else { return "\(date.formatted(.dateTime.month(.abbreviated).day())) \(time)" }
    let f = RelativeDateTimeFormatter()
    f.dateTimeStyle = .named
    f.formattingContext = .middleOfSentence
    return "\(f.localizedString(from: DateComponents(day: -days))) \(time)"
}

/// The one info line under the status; a missing time leaves its part out, and nil means no line at all.
func menuInfoLine(lastBackup: Date?, lastSync: Date?, now: Date, calendar: Calendar = .current) -> String? {
    var out: [String] = []
    if let lastBackup { out.append(String(localized: "Last backup: \(menuDayTime(lastBackup, now: now, calendar: calendar))")) }
    if let lastSync { out.append(String(localized: "Last scan \(menuDayTime(lastSync, now: now, calendar: calendar))")) }
    return out.isEmpty ? nil : out.joined(separator: " · ")
}

/// What the menu bar shows: one line per running activity, most important first.
struct MenuActivity {
    var destinationMissing = false
    var exporting = false, exportPaused = false, exportDone = 0, exportTotal = 0
    var replacing = false, replacePaused = false, replaceDone = 0, replaceTotal = 0
    var syncing = false
    var verifying = false, verifyFull = false, verifyProgress: String?
    var comparing = false, compareProgress: String?
    var copying = false, copyProgress: String?
    var trashing = false
    var immichSyncing = false, immichProgress: String?
    var pendingNote: String?

    /// True while something is really running (a paused export or Replace does not count).
    var busy: Bool {
        (exporting && !exportPaused) || (replacing && !replacePaused) || syncing || verifying || comparing || copying || trashing || immichSyncing
    }

    var lines: [String] {
        var out: [String] = []
        if destinationMissing { out.append(String(localized: "Backup Location not available")) }
        else if exportPaused && exportTotal > exportDone { out.append(String(localized: "Paused")) }
        else if exporting { out.append(String(localized: "Backing up \(exportDone) of \(exportTotal)")) }
        if replacing {
            out.append(replacePaused ? String(localized: "Replace with JPEG paused · \(replaceDone) of \(replaceTotal)")
                                     : String(localized: "Replacing with JPEG · \(replaceDone) of \(replaceTotal)"))
        }
        if syncing { out.append(String(localized: "Scanning…")) }
        if verifying {
            let name = verifyFull ? String(localized: "Full check") : String(localized: "Quick check")
            out.append(verifyProgress.map { String(localized: "\(name) · \($0)") } ?? String(localized: "\(name)…"))
        }
        if comparing { out.append(compareProgress ?? String(localized: "Comparing…")) }
        if copying { out.append(copyProgress ?? String(localized: "Copying to drive…")) }
        if trashing { out.append(String(localized: "Moving to the drive's Trash…")) }
        if immichSyncing { out.append(immichProgress ?? String(localized: "Updating Immich…")) }
        return out.isEmpty ? [pendingNote ?? String(localized: "Backed up")] : out
    }
}

extension Store {
    /// Everything the menu reads is observed: the flags and progress strings are plain properties, and activeJobs / ReplaceJob.state are observation-aware.
    var menuActivity: MenuActivity {
        // activeJobs is the cached, Job.changes-observed list of unfinished jobs the Exports panel also uses, so the menu redraws on every job change.
        let d = UserDefaults.standard
        let left = activeJobs.count
        let work = replaceJobs.filter { if case .skipped = $0.state { false } else { true } }
        let replaceDone = work.filter { job in
            switch job.state {
            case .done, .onlyDelete, .cancelled, .failed: true
            default: false
            }
        }.count
        return MenuActivity(
            destinationMissing: ssdChecked && !ssdConnected,
            exporting: exporting, exportPaused: paused, exportDone: jobs.count - left, exportTotal: jobs.count,
            replacing: replacing, replacePaused: replacePaused, replaceDone: replaceDone, replaceTotal: work.count,
            syncing: syncing,
            verifying: verifying, verifyFull: verifyRehash, verifyProgress: verifyProgress,
            comparing: comparing, compareProgress: compareProgress,
            copying: copying, copyProgress: copyProgress,
            trashing: trashing,
            immichSyncing: immichSyncing, immichProgress: immichProgress,
            pendingNote: menuPendingNote(pending: pendingCount, autoEnabled: d.bool(forKey: autoBackupKey),
                                         lastRun: d.object(forKey: autoBackupLastRunKey) as? Date, intervalHours: autoBackupIntervalHours(d), now: Date(),
                                         waitForTimeMachine: d.bool(forKey: autoBackupWaitTimeMachineKey), timeMachineRunning: timeMachineBusy))
    }

    var menuInfoLine: String? { PhotosTracker.menuInfoLine(lastBackup: lastBackupFinished, lastSync: lastSync, now: Date()) }

    /// The menu bar icon, read in the App body: only run flags, never per-photo progress. Reading `menuActivity` there re-ran the
    /// App and the whole main window (toolbar included) on every Replace step and export job change: the toolbar flickered.
    var menuBusy: Bool {
        MenuActivity(exporting: exporting, exportPaused: paused, replacing: replacing, replacePaused: replacePaused, syncing: syncing,
                     verifying: verifying, comparing: comparing, copying: copying, trashing: trashing, immichSyncing: immichSyncing).busy
    }

    /// Items "Export All pending" would queue: in the library, still in Photos, not exported (shared-album copies are not originals).
    func queuePending(automatic: Bool) {
        export(items.filter { inScope($0, "library") && $0.isPending }, automatic: automatic)
    }

    func backUpNow() {
        guard ssdConnected, !(comparing || copying || trashing) else { return }  // export() itself refuses while Replace, sync or check run
        if paused { resume() }
        queuePending(automatic: false)
    }

    /// The main window decides the Dock icon: visible only while it is open, when the menu bar icon can take over.
    func refreshWindowState() {
        windowOpen = NSApp.windows.contains { $0.title == mainWindowTitle && ($0.isVisible || $0.isMiniaturized) }
        NSApp.setActivationPolicy(windowOpen || !UserDefaults.standard.bool(forKey: showInMenuBarKey, default: true) ? .regular : .accessory)
    }

    func startBackground() {
        for name in [NSWindow.didBecomeMainNotification, NSWindow.willCloseNotification] {
            NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                // willClose fires while the window still counts as visible.
                DispatchQueue.main.async { MainActor.assumeIsolated { self?.refreshWindowState() } }
            }
        }
        refreshWindowState()
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            // Give the network share a moment to remount after waking.
            Task { @MainActor in try? await Task.sleep(for: .seconds(30)); await self?.autoBackupTick() }
        }
        Task { while true { await autoBackupTick(); try? await Task.sleep(for: .seconds(600)) } }
    }

    @MainActor func autoBackupTick() async {
        let d = UserDefaults.standard, now = Date()
        let enabled = d.bool(forKey: autoBackupKey)
        if ssdConnected { d.set(now, forKey: destinationSeenKey); d.set(false, forKey: destinationAlertedKey) }
        if destinationAlertDue(enabled: enabled, lastSeen: d.object(forKey: destinationSeenKey) as? Date, now: now,
                               alreadyAlerted: d.bool(forKey: destinationAlertedKey)) {
            d.set(true, forKey: destinationAlertedKey)
            notifyUser(String(localized: "Backup Location not available"),
                       String(localized: "Automatic backup hasn't been able to reach \(destinationName(exportRoot.path)) for 3 days."))
        }
        let waitTM = d.bool(forKey: autoBackupWaitTimeMachineKey)
        func should(tm: Bool) -> Bool {
            autoBackupShouldRun(enabled: enabled, lastRun: d.object(forKey: autoBackupLastRunKey) as? Date,
                                intervalHours: autoBackupIntervalHours(d), now: now, onPower: onACPower(), onlyOnPower: d.bool(forKey: autoBackupOnlyOnPowerKey, default: true),
                                timeMachineRunning: tm, waitForTimeMachine: waitTM, destinationConnected: ssdConnected)
        }
        // Not while anything else uses the DB, the script or the queue; the next check tries again.
        guard should(tm: false), !renameBlocked, !immichSyncing, !isRunningTests else { return }
        timeMachineBusy = waitTM ? await timeMachineRunning() : false
        if timeMachineBusy { return }
        // A sync that just failed would fail again: wait an hour instead of rescanning every tick.
        if syncError != nil, let t = lastAutoSyncAttempt, now.timeIntervalSince(t) < 3600 { return }
        guard let sync = sync(quiet: true) else { return }
        await sync.value
        guard syncError == nil, ssdConnected else { return }
        d.set(Date(), forKey: autoBackupLastRunKey)
        queuePending(automatic: true)
    }

    /// End of an automatic queue run: silent unless something failed.
    func finishAutomaticRun(failed: Int) {
        autoRun = false
        if failed > 0 {
            let problem = AppError.autoBackupFailed(failed)
            notifyUser(problem.title, problem.safe)
        }
    }
}

private extension UserDefaults {
    func bool(forKey key: String, default value: Bool) -> Bool { object(forKey: key) as? Bool ?? value }
}
