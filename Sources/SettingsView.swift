import SwiftUI

/// The four Settings tabs. Read by Store and AutoBackup via the same UserDefaults keys.
struct SettingsView: View {
    @AppStorage("minVideoMB") private var minVideoMB = defaultMinVideoMB
    @AppStorage("minPhotoMB") private var minPhotoMB = defaultMinPhotoMB
    @AppStorage("settingsTab") private var tab = "general"
    @AppStorage(autoSyncHoursKey) private var autoSyncHoursSetting = 6
    @AppStorage(showInMenuBarKey) private var showInMenuBar = true
    @AppStorage(autoBackupKey) private var autoBackup = false
    @AppStorage(autoBackupOnlyOnPowerKey) private var onlyOnPower = true
    @AppStorage(autoBackupWaitTimeMachineKey) private var waitTimeMachine = false
    @AppStorage(autoBackupIntervalHoursKey) private var backupIntervalHours = 3
    @State private var loginItem = launchAtLogin
    #if !APP_STORE
    @AppStorage(mcpEnabledKey) private var mcpEnabled = false
    @AppStorage(offerFasterLinkKey) private var offerFasterLink = true
    #endif
    @AppStorage("autoRetry") private var autoRetry = false
    @AppStorage(maxConcurrentExportsKey) private var filesAtOnce = 3
    @AppStorage(livePhotosSubfolderKey) private var livePhotosSubfolder = true
    @AppStorage(rawPairsFolderKey) private var rawFolder = ""
    @AppStorage(exportRootKey) private var exportDest = defaultExportRoot
    @AppStorage(immichURLKey) private var immichURL = ""
    @AppStorage(immichRootKey) private var immichRoot = ""
    @AppStorage(immichMediaTagsKey) private var immichMediaTags = true
    @AppStorage(immichDeletedTagKey) private var immichDeletedTag = true
    @AppStorage(immichAutoSyncKey) private var immichAutoSync = false
    @State private var immichKey = immichAPIKey()
    @State private var immichExplainer = false
    @State private var immichInfo = false
    /// The form shows once a URL exists or "Set Up Immich…" was pressed; starting from the saved URL keeps it from vanishing while the field is cleared.
    @State private var immichSetUp = !(UserDefaults.standard.string(forKey: immichURLKey) ?? "").isEmpty
    @State private var copied = false
    @Environment(Store.self) private var store
    /// "" = same as macOS. The app's own AppleLanguages (what System Settings → Language & Region → Applications writes).
    @State private var language = appLanguage()
    private let launchedLanguage = appLanguage()

    private var wholeLibrary: Binding<Bool> {
        Binding(get: { minVideoMB == 0 && minPhotoMB == 0 },
                set: { all in (minVideoMB, minPhotoMB) = all ? (0, 0) : (defaultMinVideoMB, defaultMinPhotoMB) })
    }

    private func chooseRawFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = String(localized: "Use This Folder")
        if panel.runModal() == .OK, let url = panel.url { rawFolder = url.path }
    }

    private func chooseExportRoot() {
        if let url = pickBackupFolder(startingAt: URL(fileURLWithPath: exportDest, isDirectory: true)) { store.changeBackupDisk(to: url) }
    }

    /// Volume name and free space of the destination, or "not connected".
    private var destinationInfo: String {
        store.ssdInfo ?? (store.ssdChecked ? String(localized: "Not connected") : String(localized: "Checking…"))
    }

    private func renameRawFolder() {
        let old = rawFolder
        let field = NSTextField(string: URL(fileURLWithPath: old).lastPathComponent)
        field.frame = NSRect(x: 0, y: 0, width: 260, height: 24)
        let alert = NSAlert()
        alert.messageText = String(localized: "Rename RAW Folder")
        alert.informativeText = String(localized: "The folder and every path saved for it are renamed together.")
        alert.accessoryView = field
        alert.addButton(withTitle: String(localized: "Rename"))
        alert.addButton(withTitle: String(localized: "Cancel"))
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        let name = field.stringValue
        guard !name.isEmpty, !name.contains("/"), name != URL(fileURLWithPath: old).lastPathComponent else { return }
        let new = URL(fileURLWithPath: old).deletingLastPathComponent().appendingPathComponent(name).path
        Task { if await store.renameFolder(old, to: new) { rawFolder = new } }
    }

    /// Footnote under a group of rows, as in the grouped Form of the design.
    private func note(_ text: LocalizedStringKey) -> some View {
        Text(text).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }

    /// A labelled checkbox row: label on the left, checkbox with its text on the right.
    private func check(_ label: LocalizedStringKey, _ text: LocalizedStringKey, _ isOn: Binding<Bool>) -> some View {
        LabeledContent(label) { Toggle(text, isOn: isOn).toggleStyle(.checkbox) }
    }

    private var general: some View {
        Form {
            Section("Menu Bar") {
                check("Menu Bar", "Show in the menu bar", $showInMenuBar)
                    .onChange(of: showInMenuBar) { _, _ in store.refreshWindowState() }
                check("Open at Login", "Open at login", $loginItem)
                    .onChange(of: loginItem) { _, on in launchAtLogin = on; loginItem = launchAtLogin }
                note("Closing the window keeps the app running in the menu bar, and the Dock icon shows only while the window is open.")
            }
            Section("Language") {
                Picker("Language", selection: $language) {
                    Text("Same as macOS").tag("")
                    Text(verbatim: "English").tag("en")
                    Text(verbatim: "Español").tag("es")
                }
                .onChange(of: language) { _, lang in setAppLanguage(lang) }
                if language != launchedLanguage {
                    HStack {
                        #if APP_STORE
                        // A sandboxed app can't start its own replacement: the user reopens it.
                        note("Quit and open Spare Roll again to apply it.")
                        Spacer()
                        Button("Quit Spare Roll") { NSApp.terminate(nil) }
                            .disabled(store.exporting || store.syncing || store.verifying)
                        #else
                        note("Applies when the app reopens.")
                        Spacer()
                        Button("Reopen Now", action: relaunch)
                            .disabled(store.exporting || store.syncing || store.verifying)  // never cut an export short
                        #endif
                    }
                }
            }
            Section("Privacy") {
                note("Spare Roll reads your library list and copies originals. Nothing leaves your Mac. Your Immich key is kept in the Keychain.")
            }
        }
        .formStyle(.grouped)
    }

    private var backup: some View {
        Form {
            Section("Backup Location") {
                LabeledContent("Backup Location") {
                    HStack {
                        Text(exportDest).lineLimit(1).truncationMode(.middle).foregroundStyle(.secondary)
                        Button("Change Backup Location…", action: chooseExportRoot).disabled(store.renameBlocked)
                    }
                }
                if store.copying {
                    HStack {
                        ProgressView().controlSize(.small)
                        Text(store.copyProgress ?? String(localized: "Copying…")).font(.caption).foregroundStyle(.secondary)
                        Spacer()
                        Button("Cancel") { store.cancelCopy() }
                    }
                }
                note("\(destinationInfo). Changing it copies what the new disk lacks, then points the app at it. The old disk is not changed.")
            }
            Section("What to back up") {
                check("Whole library", "On", wholeLibrary)
                TextField("Videos from (MB)", value: $minVideoMB, format: .number).disabled(wholeLibrary.wrappedValue)
                TextField("Photos from (MB)", value: $minPhotoMB, format: .number).disabled(wholeLibrary.wrappedValue)
                note("Tracks every photo and video so everything can be backed up. The list can get very large.")
                note("0 = all. RAW files are always included. Applies on the next scan.")
                Picker("Scan automatically every", selection: $autoSyncHoursSetting) {
                    Text("Off").tag(0)
                    ForEach([1, 3, 6, 12, 24], id: \.self) { Text("\($0) h").tag($0) }
                }
                note("Scans the Photos library while the app is open. It waits while a backup or another task is running.")
            }
            Section("Schedule") {
                check("Back Up Automatically", "On", $autoBackup)
                    .onChange(of: autoBackup) { _, on in if on { askNotificationPermission() } }
                Picker("Run", selection: $backupIntervalHours) {
                    Text("Once a day").tag(24)
                    Text("Every 6 hours").tag(6)
                    Text("Every 3 hours").tag(3)
                    Text("Every hour").tag(1)
                }.disabled(!autoBackup)
                check("Power", "Only when connected to power", $onlyOnPower).disabled(!autoBackup)
                check("Time Machine", "Wait while Time Machine is backing up", $waitTimeMachine).disabled(!autoBackup)
                note("Whenever the Mac is awake: scans Photos, then backs up everything that is waiting, one file at a time while the window is closed. It never replaces, deletes or trashes anything. You are notified only if files fail or the backup location can't be reached for 3 days.")
            }
            Section("Files") {
                Picker("Live Photos", selection: $livePhotosSubfolder) {
                    Text("In a “Live Photos” subfolder").tag(true)
                    Text("With the other photos").tag(false)
                }
                note("A Live Photo is backed up as two files with the same name: the photo and its short video. Importing both together brings it back as one Live Photo. Applies to new backups; files already backed up stay where they are.")
                if store.hasRaw {
                    LabeledContent("RAW + JPEG") {
                        HStack {
                            Text(rawFolder.isEmpty ? String(localized: "With the other photos") : rawFolder)
                                .lineLimit(1).truncationMode(.middle).foregroundStyle(.secondary)
                            Button("Choose…", action: chooseRawFolder)
                            if !rawFolder.isEmpty, store.ssdConnected {
                                Button("Rename Folder…", action: renameRawFolder).disabled(store.renameBlocked)
                            }
                            if !rawFolder.isEmpty { Button("Reset") { rawFolder = "" } }
                        }
                    }
                    note("A RAW + JPEG photo is backed up as both files with the same name (PHOTO1.JPG + PHOTO1.ARW). Pick another folder, even on another disk, to keep them apart. Applies to new backups.")
                    LabeledContent("RAW status") { Text("\(store.rawCount) RAW photos found").foregroundStyle(.secondary) }
                    note("Back Up saves both the RAW and the JPEG. Replace with JPEG (right-click a photo) can free iCloud space: the JPEG stays in Photos and the RAW stays on your backup. Nothing changes until you choose.")
                }
                #if !APP_STORE
                check("Network", "Offer to switch to a faster connection", $offerFasterLink)
                note("When the backup location is a network share connected over Wi-Fi and a wired connection to the same server is available, asks to mount the share again over the wired one. The queue pauses meanwhile.")
                #endif
            }
        }
        .formStyle(.grouped)
    }

    @ViewBuilder private var immichTab: some View {
        if !immichSetUp {
            ContentUnavailableView {
                Label("Connect Immich to mirror albums, favorites and tags", systemImage: "arrow.triangle.2.circlepath")
            } description: {
                Text("Immich is optional. Once connected, Spare Roll can keep Immich's albums and favorites in step with Photos. It never changes your backup files.")
            } actions: {
                Button("Set Up Immich…") { immichSetUp = true }.buttonStyle(.borderedProminent)
            }
        } else {
            immichForm
        }
    }

    private var immichForm: some View {
        Form {
            Section("Server") {
                TextField("Server URL", text: $immichURL, prompt: Text(verbatim: "http://nas.local:2283"))
                SecureField("API key", text: $immichKey).onSubmit { setImmichAPIKey(immichKey) }
                TextField("Path in Immich", text: $immichRoot, prompt: Text(verbatim: exportDest))
                note("Where Immich sees the backup location, if its path differs (for example /mnt/library). Empty = the same path. The API key is kept in the Keychain.")
            }
            Section("Update Immich") {
                check("Media Type Tags", "Also tag photos by media type (Selfies, Live Photos, Portrait…)", $immichMediaTags)
                note("Tags are top-level, named like Photos' media types (Selfies, RAW…). A tag you already have with the same name is reused, so its photos are kept in sync with Photos too. Turning it off stops updating the tags; it never removes them.")
                check("Deleted Photos", "Tag photos deleted from Photos as “Deleted from Photos”", $immichDeletedTag)
                note("A top-level tag on photos backed up and then deleted from Photos (not the ones in the backup trash, nor replaced originals). It is removed if the photo comes back to Photos. Turning it off stops updating the tag; it never removes it.")
                check("After Each Backup", "Update Immich after each backup", $immichAutoSync)
                    .disabled(!immichConfigured(url: immichURL, keyStored: !immichKey.isEmpty))
                    .help("Scans the Immich library, then updates ~2 min later (once more after 10 if files are missing). Silent. Scan needs library.read and library.update.")
                HStack {
                    if store.immichSyncing {
                        ProgressView().controlSize(.small)
                        Text(store.immichProgress ?? "").font(.caption).foregroundStyle(.secondary)
                        Spacer()
                        Button("Cancel") { store.immichTask?.cancel() }
                    } else {
                        Button("Update Immich") { setImmichAPIKey(immichKey); store.updateImmich(explainer: $immichExplainer) }
                            .buttonStyle(.borderedProminent).disabled(store.replacing)
                        Spacer()
                    }
                }
                Button("What does Update Immich do?") { immichInfo = true }.buttonStyle(.link)
                if let result = store.immichResult, !store.immichSyncing {
                    Text(result).font(.caption).textSelection(.enabled)
                }
                note("Creates each iCloud album in Immich and adds its backed-up photos. It never removes anything, and a same-name album already in Immich just gets the photos added. Run it again after backing up or after Immich scans new files.")
            }
        }
        .formStyle(.grouped)
        .sheet(isPresented: $immichExplainer) { ImmichExplainerSheet { store.syncAlbumsToImmich() } }
        .sheet(isPresented: $immichInfo) { ImmichExplainerSheet(onUpdate: nil) }
    }

    private var advanced: some View {
        Form {
            Section("Transfers") {
                LabeledContent("Files at Once") {
                    Stepper(value: $filesAtOnce, in: 1...8) { Text(verbatim: "\(min(max(filesAtOnce, 1), 8))") }
                }
                note("How many files download from iCloud and copy to the backup location at the same time. More can be faster, but a busy network disk or little free space on your Mac can slow it down. A change applies the next time the queue starts another file.")
                check("Retry", "Retry automatically if iCloud fails", $autoRetry)
                note("If iCloud refuses a download, the queue waits and retries that file up to 3 times (30, 60 and 90 s) instead of marking it failed. Off: it fails at once and you retry it with “Retry Failed”.")
            }
            #if !APP_STORE
            Section("MCP Server") {
                check("MCP Server", "Allow the MCP server", $mcpEnabled)
                note("Lets Claude or another MCP client on this Mac read your backup status and pause or resume the backup queue you started, through a private local socket. Off: the MCP server returns nothing and the app does not listen.")
            }
            #endif
            Section("Support") {
                LabeledContent("Diagnostics") {
                    HStack {
                        Button(copied ? "Copied" : "Copy Diagnostics") { copyDiagnostics() }
                        Button("Show Error Log") { NSWorkspace.shared.open(errorLogURL) }
                            .disabled(!FileManager.default.fileExists(atPath: errorLogURL.path))
                    }
                }
                note("Copy Diagnostics puts the app version, macOS version, the type and free space of the backup location, and how many items are tracked and backed up on the clipboard. No file names or folder paths.")
                #if APP_STORE
                note("To uninstall, quit Spare Roll and drag it to the Trash. Backed-up files are never touched. Its list and error log are kept in the app's container folder in ~/Library/Containers; delete that folder to reset. The Photos permission can be removed in System Settings → Privacy & Security.")
                #else
                note("To uninstall, quit Spare Roll and drag it to the Trash. Backed-up files are never touched. Its list is kept in ~/Library/Application Support/PhotosTracker and its error log in ~/Library/Logs/PhotosTracker; delete those folders to reset. Photos and Full Disk Access permissions can be removed in System Settings → Privacy & Security.")
                #endif
            }
        }
        .formStyle(.grouped)
    }

    private func copyDiagnostics() {
        let path = exportRoot.path
        Task {
            let free = await offMain(fallback: nil as Int?) {
                try? URL(fileURLWithPath: path).resourceValues(forKeys: [.volumeAvailableCapacityKey]).volumeAvailableCapacity
            }
            let info = Bundle.main.infoDictionary
            let report = diagnosticsReport(
                version: "\(info?["CFBundleShortVersionString"] as? String ?? "?") (\(info?["CFBundleVersion"] as? String ?? "?"))",
                macOS: ProcessInfo.processInfo.operatingSystemVersionString,
                location: locationKind(path, isNetwork: store.ssdLink != nil),
                free: free.map { bytes(Int64($0)) },
                tracked: store.items.count, backedUp: store.items.filter { $0.exported == true }.count)
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(report, forType: .string)
            copied = true
            try? await Task.sleep(for: .seconds(2))
            copied = false
        }
    }

    var body: some View {
        TabView(selection: $tab) {
            general.tabItem { Label("General", systemImage: "gearshape") }.tag("general")
            backup.tabItem { Label("Backup", systemImage: "externaldrive") }.tag("backup")
            immichTab.tabItem { Label("Immich", systemImage: "arrow.triangle.2.circlepath") }.tag("immich")
            advanced.tabItem { Label("Advanced", systemImage: "slider.horizontal.3") }.tag("advanced")
        }
        .frame(width: 560, height: 520)
        .onAppear { if tab == "automatic" { tab = "backup" } }  // that tab was folded into Backup
    }
}

/// Kind of backup location, never its name or path, so a pasted report holds nothing personal.
func locationKind(_ path: String, isNetwork: Bool) -> String {
    isNetwork ? "network share" : path.hasPrefix("/Volumes/") ? "external disk" : "folder on this Mac"
}

/// What "Copy Diagnostics" puts on the clipboard. English on purpose: it is pasted into support threads.
func diagnosticsReport(version: String, macOS: String, location: String, free: String?, tracked: Int, backedUp: Int) -> String {
    """
    Spare Roll \(version)
    macOS: \(macOS)
    Backup location: \(location), \(free.map { "\($0) free" } ?? "not connected")
    Items tracked: \(tracked)
    Items backed up: \(backedUp)
    """
}

private let languageKey = "AppleLanguages"

/// The language set for this app only, or "" when it follows macOS.
func appLanguage() -> String {
    (UserDefaults.standard.persistentDomain(forName: Bundle.main.bundleIdentifier ?? "")?[languageKey] as? [String])?.first ?? ""
}

func setAppLanguage(_ lang: String) {
    if lang.isEmpty { UserDefaults.standard.removeObject(forKey: languageKey) } else { UserDefaults.standard.set([lang], forKey: languageKey) }
}

#if !APP_STORE
/// Starts a fresh copy once this one has quit, so the new language loads.
private func relaunch() {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: "/bin/sh")
    p.arguments = ["-c", "while kill -0 \(ProcessInfo.processInfo.processIdentifier) 2>/dev/null; do sleep 0.2; done; open \"$0\"", Bundle.main.bundlePath]
    try? p.run()
    NSApp.terminate(nil)
}
#endif
