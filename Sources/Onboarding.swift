import Photos
import SwiftUI

let onboardingSeenKey = "seenOnboarding"
let fullDiskAccessURL = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles")!

/// First run is shown once, and only to someone who hasn't scanned yet (an existing library never needs it).
func shouldShowOnboarding(seen: Bool, loaded: Bool, scanned: Bool) -> Bool { loaded && !seen && !scanned }

extension Store {
    var onboardingPending: Bool { shouldShowOnboarding(seen: UserDefaults.standard.bool(forKey: onboardingSeenKey), loaded: loaded, scanned: lastSync != nil) }
}

enum BackupWarning: Hashable {
    case notEnoughSpace(free: Int64, needed: Int64)
    case sameDiskAsLibrary
}

/// What is wrong with a chosen backup folder. `needed` is 0 until the first scan has measured the library.
func backupWarnings(free: Int64?, needed: Int64, sameDiskAsLibrary: Bool) -> [BackupWarning] {
    var out: [BackupWarning] = []
    if let free, needed > free { out.append(.notEnoughSpace(free: free, needed: needed)) }
    if sameDiskAsLibrary { out.append(.sameDiskAsLibrary) }
    return out
}

enum EmptyState { case noLocation, neverScanned, nothingToBackUp }

/// Shown instead of an empty list, never over rows. `pendingList`: the list is "To Back Up" with no search.
func emptyState(loaded: Bool, scanned: Bool, rowsEmpty: Bool, locationConnected: Bool, pendingList: Bool) -> EmptyState? {
    guard loaded, rowsEmpty else { return nil }
    if !scanned { return .neverScanned }
    if !locationConnected { return .noLocation }
    return pendingList ? .nothingToBackUp : nil
}

/// The one folder picker for the backup location (Settings, first run and the empty state).
func pickBackupFolder(startingAt dir: URL) -> URL? {
    let panel = NSOpenPanel()
    panel.canChooseDirectories = true
    panel.canChooseFiles = false
    panel.canCreateDirectories = true
    #if !APP_STORE
    panel.directoryURL = dir  // /Volumes is outside the sandbox: the store build lets the system choose
    #endif
    panel.prompt = String(localized: "Use This Folder")
    guard panel.runModal() == .OK, let url = panel.url else { return nil }
    saveBackupBookmark(url)
    #if APP_STORE
    BackupAccess.start()
    #endif
    return url
}

private enum Place: CaseIterable {
    case macFolder, external, nas
    var symbol: String { switch self { case .macFolder: "laptopcomputer"; case .external: "externaldrive"; case .nas: "network" } }
    var title: LocalizedStringKey { switch self { case .macFolder: "Folder on This Mac"; case .external: "External Drive"; case .nas: "Network Share (NAS)" } }
    var detail: LocalizedStringKey {
        switch self {
        case .macFolder: "Use free space on this Mac"
        case .external: "Plug in a drive and choose a folder"
        case .nas: "Connect to your server in Finder, then choose a folder"
        }
    }
    /// Where the folder picker opens: a drive or share is mounted under /Volumes.
    var start: URL { URL(fileURLWithPath: self == .macFolder ? NSHomeDirectory() : "/Volumes", isDirectory: true) }
}

/// A selectable card: radio-style, with a checkmark and the selected trait for VoiceOver.
private struct Card: View {
    let symbol: String, title: LocalizedStringKey, detail: LocalizedStringKey, on: Bool, pick: () -> Void
    var body: some View {
        Button(action: pick) {
            HStack(spacing: 12) {
                Image(systemName: symbol).font(.title3).frame(width: 28)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).bold()
                    Text(detail).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                Spacer()
                Image(systemName: on ? "checkmark.circle.fill" : "circle").foregroundStyle(on ? Color.accentColor : .secondary)
            }
            .padding(10).frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
            .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Color.accentColor, lineWidth: on ? 2 : 0))
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(on ? .isSelected : [])
    }
}

/// First run, three steps: what the app does and its permissions, where the backup goes, what to back up.
struct OnboardingSheet: View {
    @Environment(Store.self) private var store
    @Environment(\.dismiss) private var dismiss
    @AppStorage(onboardingSeenKey) private var seen = false
    @State private var step = 1
    @State private var photosAllowed = PHPhotoLibrary.authorizationStatus(for: .readWrite) == .authorized
    @State private var place = Place.external
    @State private var folder: URL?
    @State private var free: Int64?
    @State private var sameDisk = false
    @State private var all: Bool
    @State private var videoMB: Int
    @State private var photoMB: Int

    init() {
        // The scan scope: what Settings holds now; a first run starts on "all originals".
        let d = UserDefaults.standard
        let v = d.object(forKey: "minVideoMB") as? Int ?? defaultMinVideoMB, p = d.object(forKey: "minPhotoMB") as? Int ?? defaultMinPhotoMB
        _all = State(initialValue: !d.bool(forKey: onboardingSeenKey) || (v == 0 && p == 0))
        _videoMB = State(initialValue: v == 0 ? defaultMinVideoMB : v)
        _photoMB = State(initialValue: p == 0 ? defaultMinPhotoMB : p)
    }

    private var title: LocalizedStringKey { [1: "Welcome to Spare Roll", 2: "Where should your backup go?"][step] ?? "What should Spare Roll back up?" }
    private var subtitle: LocalizedStringKey {
        switch step {
        case 1: "Spare Roll keeps a second, verified copy of your Photos originals in a folder you choose."
        case 2: "Spare Roll copies originals from Photos into a folder you choose."
        default: "The first scan takes a few minutes. You can keep using your Mac."
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Step \(step) of 3").font(.caption).foregroundStyle(.secondary)
            Text(title).font(.largeTitle.bold()).accessibilityAddTraits(.isHeader)
            Text(subtitle).foregroundStyle(.secondary)
            Group {
                switch step {
                case 1: permissions
                case 2: location
                default: scope
                }
            }.frame(minHeight: 270, alignment: .top)
            Spacer(minLength: 0)
            HStack {
                Spacer()
                if step > 1 { Button("Back") { step -= 1 } }
                Button(step == 2 ? "Choose Later" : "Set Up Later") { dismiss() }.keyboardShortcut(.cancelAction)
                Button(step == 3 ? "Start First Scan" : "Continue", action: next)
                    .buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
            }
        }
        .padding(22).frame(width: 580)
        .onDisappear { seen = true }
    }

    private func next() {
        if step == 2, let folder { store.changeBackupDisk(to: folder) }
        guard step == 3 else { return step += 1 }
        UserDefaults.standard.set(all ? 0 : videoMB, forKey: "minVideoMB")
        UserDefaults.standard.set(all ? 0 : photoMB, forKey: "minPhotoMB")
        dismiss()
        store.sync()
    }

    // MARK: step 1

    private var permissions: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Scan Photos reads your library list. Back Up copies the originals. Check Backup proves the copies are good. Nothing is deleted unless you ask, and nothing leaves your Mac.")
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            VStack(spacing: 0) {
                Divider()
                #if APP_STORE
                permission("photo", "Photos access", "Needed to list your library and read the originals so they can be copied.") { photosAction }
                Divider()
                #else
                permission("photo", "Photos access", "Needed to read originals so they can be copied.") { photosAction }
                Divider()
                permission("internaldrive", "Full Disk Access", "Needed for the scan to read your library's list of photos. Spare Roll only reads it. Turn it on, then reopen the app.") {
                    Button("Open System Settings") { NSWorkspace.shared.open(fullDiskAccessURL) }
                }
                Divider()
                #endif
            }
            Label { Text("A backup is a second copy. Keep one more copy somewhere else too, before you free any iCloud space.").fixedSize(horizontal: false, vertical: true) }
                icon: { Image(systemName: "exclamationmark.shield").foregroundStyle(Color.accentColor) }
        }
    }

    @ViewBuilder private var photosAction: some View {
        if photosAllowed { Label("Allowed", systemImage: "checkmark.circle.fill") }
        else { Button("Allow Photos Access") { Task { photosAllowed = await PHPhotoLibrary.requestAuthorization(for: .readWrite) == .authorized } } }
    }

    private func permission(_ symbol: String, _ title: LocalizedStringKey, _ detail: LocalizedStringKey, @ViewBuilder action: () -> some View) -> some View {
        HStack(spacing: 10) {
            Image(systemName: symbol).frame(width: 20)
            Text(title).bold().frame(width: 150, alignment: .leading)
            Text(detail).font(.callout).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading).fixedSize(horizontal: false, vertical: true)
            action()
        }.padding(.vertical, 10)
    }

    // MARK: step 2

    private var location: some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(Place.allCases, id: \.self) { p in
                Card(symbol: p.symbol, title: p.title, detail: p.detail, on: place == p) { place = p; folder = nil }
            }
            HStack {
                Text("Folder")
                Text(folder?.path ?? String(localized: "None chosen")).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                Button("Choose…") { if let url = pickBackupFolder(startingAt: place.start) { folder = url } }
            }
            if let folder {
                if let free { Label("\(bytes(free)) free on \(destinationName(folder.path))", systemImage: "internaldrive") }
                ForEach(backupWarnings(free: free, needed: store.totalBytes, sameDiskAsLibrary: sameDisk), id: \.self) { w in
                    switch w {
                    case let .notEnoughSpace(free, needed):
                        Label("\(destinationName(folder.path)) has \(bytes(free)) free. Your library is \(bytes(needed)), so only part of it will fit. You can back up “Only larger files” in the next step.", systemImage: "exclamationmark.triangle.fill")
                            .foregroundStyle(.orange)
                    case .sameDiskAsLibrary:
                        Label("A backup on the same disk as your library doesn't protect you if the disk fails.", systemImage: "info.circle")
                    }
                }
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .task(id: folder) {
            guard let folder else { return (free, sameDisk) = (nil, false) }
            // A share can stall: ask off the main thread, and treat no answer as unknown.
            (free, sameDisk) = await offMain(fallback: (nil, false)) {
                let key: Set<URLResourceKey> = [.volumeURLKey, .volumeAvailableCapacityForImportantUsageKey]
                let v = try? folder.resourceValues(forKeys: key), home = try? URL(fileURLWithPath: NSHomeDirectory()).resourceValues(forKeys: key)
                return (v?.volumeAvailableCapacityForImportantUsage, v?.volume != nil && v?.volume == home?.volume)
            }
        }
    }

    // MARK: step 3

    private var scope: some View {
        VStack(alignment: .leading, spacing: 10) {
            Card(symbol: "photo.stack", title: "All originals", detail: "Recommended. Every photo and video, as is", on: all) { all = true }
            Card(symbol: "arrow.up.left.and.arrow.down.right", title: "Only larger files", detail: "Skip small files. Good for small disks", on: !all) { all = false }
            if !all {
                HStack {
                    Stepper("Photos over \(photoMB) MB", value: $photoMB, in: 1...10_000)
                    Stepper("Videos over \(videoMB) MB", value: $videoMB, in: 1...10_000)
                }
            }
        }
    }
}

/// What the list shows instead of nothing, with the one action that fixes it.
struct BackupEmptyState: View {
    let state: EmptyState
    @Environment(Store.self) private var store

    var body: some View {
        switch state {
        case .noLocation:
            ContentUnavailableView {
                Label("Backup location not connected", systemImage: "externaldrive.badge.xmark")
            } description: {
                Text("“\(destinationName(exportRoot.path))” is not available. Connect it, or choose another location. Nothing is lost; backups resume when it is back.")
            } actions: {
                Button("Try Again") { Task { await store.refreshSSD() } }
                Button("Choose Location…") {
                    if let url = pickBackupFolder(startingAt: exportRoot.deletingLastPathComponent()) { store.changeBackupDisk(to: url) }
                }
            }
        case .neverScanned:
            ContentUnavailableView {
                Label("Nothing scanned yet", systemImage: "photo.on.rectangle")
            } description: {
                Text("Scan your Photos library to list what can be backed up.")
            } actions: {
                Button("Scan Photos") { store.sync() }.disabled(!store.canScan)
            }
        case .nothingToBackUp:
            ContentUnavailableView("Nothing to Back Up", systemImage: "checkmark.circle",
                                   description: Text("Everything here is backed up. Keep one more copy somewhere else too."))
        }
    }
}
