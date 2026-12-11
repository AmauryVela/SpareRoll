import SwiftUI

/// First-use explainers (D8): shown once, the first time someone starts an action that is hard to undo.
/// An NSAlert like `confirm`, so it works from a sheet, a popover or a context menu with no sheet plumbing.
enum Explainer: String {
    case replace, toDelete, emptyTrash

    var seenKey: String { "explainerSeen.\(rawValue)" }
    func isSeen(in defaults: UserDefaults = .standard) -> Bool { defaults.bool(forKey: seenKey) }

    var symbol: String {
        switch self {
        case .replace: "arrow.triangle.swap"
        case .toDelete: "rectangle.stack.badge.minus"
        case .emptyTrash: "trash"
        }
    }
    var title: String {
        switch self {
        case .replace: String(localized: "Replace with JPEG")
        case .toDelete: String(localized: "Add to the “\(toDeleteAlbumTitle)” album")
        case .emptyTrash: String(localized: "Empty the Backup Trash")
        }
    }
    var what: String {
        switch self {
        case .replace: String(localized: "Each RAW photo is replaced in Photos by a JPEG with the same date, place, favorite and albums, so iCloud stops storing the RAW. The RAW stays on your backup.")
        case .toDelete: String(localized: "Photos whose backup file you deleted on purpose are added to an album in Photos. You review that album and delete the photos there yourself.")
        case .emptyTrash: String(localized: "The Backup Trash holds files of photos you deleted from Photos. Emptying it deletes those files from the backup for good.")
        }
    }
    var never: String {
        switch self {
        case .replace: String(localized: "It never touches your backup files, and Photos keeps the originals in Recently Deleted for 30 days.")
        case .toDelete: String(localized: "It never deletes anything from Photos or from your backup.")
        case .emptyTrash: String(localized: "It never touches the files of photos that are still in Photos.")
        }
    }
}

/// True when the action may go ahead: already explained, or the user read the explainer and chose Continue.
@MainActor func explained(_ e: Explainer, defaults: UserDefaults = .standard) -> Bool {
    if e.isSeen(in: defaults) { return true }
    let alert = NSAlert()
    alert.messageText = e.title
    alert.informativeText = e.what + "\n\n" + e.never
    alert.icon = NSImage(systemSymbolName: e.symbol, accessibilityDescription: e.title)
    alert.addButton(withTitle: String(localized: "Continue"))
    alert.addButton(withTitle: String(localized: "Cancel"))
    guard alert.runModal() == .alertFirstButtonReturn else { return false }
    defaults.set(true, forKey: e.seenKey)
    return true
}

// MARK: What's New

/// One title for the scene and every check that finds the main window by it.
let mainWindowTitle = "Spare Roll"

/// Returns once the main window is on screen: now if it already is, otherwise when a window first becomes key.
@MainActor func mainWindowShown() async {
    func shown() -> Bool { NSApp.windows.contains { $0.title == mainWindowTitle && $0.isVisible } }
    guard !shown() else { return }
    for await _ in NotificationCenter.default.notifications(named: NSWindow.didBecomeKeyNotification) where shown() { return }
}

let whatsNewSeenKey = "whatsNewSeenVersion"
var appVersion: String { Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "" }

/// Shown once per version, to someone who already uses the app: a fresh install gets first run instead.
func whatsNewDue(lastSeen: String?, current: String, freshInstall: Bool) -> Bool {
    !freshInstall && !current.isEmpty && lastSeen != current
}

/// A row with a tinted symbol, a bold title and a line of text.
private struct InfoRow: View {
    let symbol: String, title: LocalizedStringKey, text: LocalizedStringKey
    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Image(systemName: symbol).foregroundStyle(Color.accentColor).frame(width: 22).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).bold()
                Text(text).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
        .accessibilityElement(children: .combine)
    }
}

/// Highlights of the current release, newest first. Rewrite this list when the version changes.
struct WhatsNewSheet: View {
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("What's New in Spare Roll").font(.title2.bold()).accessibilityAddTraits(.isHeader)
            Text("Version \(appVersion)").foregroundStyle(.secondary)
            InfoRow(symbol: "arrow.up.circle", title: "One Back Up button", text: "Scan Photos and Check Backup are in menus next to it.")
            InfoRow(symbol: "list.bullet.rectangle", title: "Tasks", text: "Replaces Exports. Every problem has one button that fixes it.")
            InfoRow(symbol: "clock.arrow.circlepath", title: "History and Backup Location", text: "Activity is now History, and the SSD is now your Backup Location.")
            InfoRow(symbol: "gearshape", title: "Settings in four tabs", text: "General, Backup, Immich and Advanced.")
            InfoRow(symbol: "questionmark.circle", title: "Help", text: "The Help menu explains each action, and new actions explain themselves the first time.")
            HStack { Spacer(); Button("Done") { dismiss() }.buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction) }
        }
        .padding(22).frame(width: 480)
        .onAppear { UserDefaults.standard.set(appVersion, forKey: whatsNewSeenKey) }
    }
}

// MARK: Help

struct HelpSheet: View {
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Spare Roll Help").font(.title2.bold()).accessibilityAddTraits(.isHeader)
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    InfoRow(symbol: "arrow.up.circle", title: "Back Up", text: "Copies the originals of the photos in your list to the Backup Location and checks every copy. Nothing changes in Photos.")
                    InfoRow(symbol: "photo.on.rectangle", title: "Scan Photos", text: "Reads your Photos library into the list so the app knows what exists. Nothing is copied.")
                    InfoRow(symbol: "checkmark.shield", title: "Check Backup", text: "Compares the backup with the list. A quick check looks at file names and sizes; a full check reads every file again.")
                    InfoRow(symbol: "arrow.triangle.swap", title: "Replace with JPEG", text: "Swaps a RAW photo in Photos for a JPEG to free iCloud space. The RAW stays on your backup.")
                    InfoRow(symbol: "rectangle.stack.badge.minus", title: "To Delete", text: "Puts photos whose backup file you removed on purpose into an album in Photos, so you can review and delete them there.")
                    InfoRow(symbol: "trash", title: "Backup Trash", text: "Files of photos you deleted from Photos wait here, then are deleted for good. Empty it from the status bar.")
                }
            }
            HStack { Spacer(); Button("Done") { dismiss() }.buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction) }
        }
        .padding(22).frame(width: 520, height: 460)
    }
}
