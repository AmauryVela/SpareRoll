import AppKit

/// Files of items the user deleted from Photos on purpose, and the copies set aside by a re-export, go to this folder (one
/// subfolder per day), not straight to deletion.
/// Fixed name, not localized: purge-trash only deletes files inside it, whatever the UI language was when they were moved.
let ssdTrashName = "Trash"
var ssdTrashFolder: URL { exportRoot.appendingPathComponent(ssdTrashName) }
let ssdTrashDays = 30

extension DateFormatter {
    /// Parses the DB's local timestamps. Fixed locale and calendar: a Buddhist or Japanese system calendar would read "2026" as another era.
    static let dbLocal: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.calendar = Calendar(identifier: .gregorian)
        f.dateFormat = "yyyy-MM-dd'T'HH:mm:ss"
        return f
    }()
}

extension Item {
    /// Exported, gone from Photos, its files still on the SSD. A replaced pair's RAW is the backup the user kept: never trashed.
    var canTrash: Bool { isExported && inLibrary == false && replacedBy == nil && trashedAt == nil && shared != true }
    /// Never exported and gone from Photos: nothing of it is left, so the row can go.
    var canForget: Bool { !isExported && inLibrary == false }

    /// When purge-trash deletes it, from the DB's local ISO timestamp.
    var trashPurgeDate: Date? {
        trashedAt.flatMap(DateFormatter.dbLocal.date(from:)).map { $0.addingTimeInterval(Double(ssdTrashDays) * 86_400) }
    }

    static func trashText(_ trashedAt: String) -> String {
        let when = DateFormatter.dbLocal.date(from: trashedAt).map { $0.addingTimeInterval(Double(ssdTrashDays) * 86_400).formatted(date: .abbreviated, time: .omitted) } ?? "?"
        return String(localized: "In Backup Trash · deleted for good on \(when)")
    }
}

extension Store {
    func trashOnSSD(_ ids: [String]) {
        let picked = ids.compactMap { byID[$0] }.filter(\.canTrash)
        runDBCommand(["trash-ssd"] + picked.map(\.uuid) + ["--trash", ssdTrashFolder.path], picked,
                     title: String(localized: "Move to Backup Trash"),
                     summary: String(localized: "\(picked.count) moved to the Backup Trash; deleted for good in \(ssdTrashDays) days"))
    }

    func restoreFromTrash(_ ids: [String]) {
        let picked = ids.compactMap { byID[$0] }.filter { $0.trashedAt != nil }
        runDBCommand(["restore-ssd"] + picked.map(\.uuid), picked,
                     title: String(localized: "Restore from Backup Trash"), summary: String(localized: "\(picked.count) back in their folders"))
    }

    /// days 0 = everything now; ssdTrashDays = what has waited long enough (run at launch).
    func emptyTrash(days: Int) {
        let picked = items.filter { $0.trashedAt != nil && $0.inLibrary == false && (days == 0 || ($0.trashPurgeDate ?? .distantFuture) <= .now) }
        guard !picked.isEmpty else { return }
        runDBCommand(["purge-trash", "--trash", ssdTrashFolder.path, "--days", String(days)], picked,
                     title: String(localized: "Empty Backup Trash"), summary: String(localized: "\(picked.count) deleted for good from the backup location"))
    }

    func forget(_ ids: [String]) {
        let picked = ids.compactMap { byID[$0] }.filter(\.canForget)
        runDBCommand(["forget"] + picked.map(\.uuid), picked,
                     title: String(localized: "Remove from the List"), summary: String(localized: "\(picked.count) removed (never backed up, gone from Photos)"))
    }

    /// The script rewrites the DB: never while an export, sync, check or replace also writes it.
    private func runDBCommand(_ args: [String], _ picked: [Item], title: String, summary: String) {
        guard !picked.isEmpty else { return }
        guard !verifying, !syncing, !exporting, !replacing else {
            status = String(localized: "Wait until the current backup, scan or check finishes, then try again.")
            return
        }
        verifying = true  // keeps Export/Sync disabled while the script rewrites the DB, like reexport
        Task {
            let code = await runScript(args)
            await load()
            verifying = false
            if code == 0 {
                logActivity(title, summary: summary, symbol: "trash", picked.map { "✓ " + $0.filename })
            } else {
                status = String(localized: "\(title) failed (code \(code)): \(status)")
            }
        }
    }
}

/// Destructive confirmations; true when the user clicks the first (red) button.
@MainActor func confirm(_ title: String, _ text: String, _ button: String, destructive: Bool = true) -> Bool {
    let alert = NSAlert()
    alert.messageText = title
    alert.informativeText = text
    alert.alertStyle = .warning
    alert.addButton(withTitle: button).hasDestructiveAction = destructive
    alert.addButton(withTitle: String(localized: "Cancel"))
    return alert.runModal() == .alertFirstButtonReturn
}
