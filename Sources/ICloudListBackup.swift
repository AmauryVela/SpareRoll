import AppKit

/// The optional copy of the list in iCloud Drive > Spare Roll (written by photos_tracker.py while the setting is on).
enum ICloudListBackup {
    static let key = "icloudListBackup"
    static let cloudDocs = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Mobile Documents/com~apple~CloudDocs", isDirectory: true)
    static let folderName = "Spare Roll", oldFolderName = "Photos Tracker"

    /// Off for new users. Existing users (the old folder is there) get it on, and the choice is stored so it never flips later.
    static func isOn(defaults: UserDefaults = .standard, base: URL = cloudDocs) -> Bool {
        if defaults.object(forKey: key) != nil { return defaults.bool(forKey: key) }
        let existing = FileManager.default.fileExists(atPath: base.appendingPathComponent(oldFolderName).path)
        if existing { defaults.set(true, forKey: key) }
        return existing
    }

    /// Renames the old folder once; if both exist the old one stays untouched. Returns the Spare Roll folder.
    @discardableResult
    static func migrate(base: URL = cloudDocs) -> URL {
        let fm = FileManager.default, old = base.appendingPathComponent(oldFolderName), new = base.appendingPathComponent(folderName)
        if fm.fileExists(atPath: old.path) {
            if fm.fileExists(atPath: new.path) { NSLog("iCloud list backup: both folders exist, left \(oldFolderName) as is") }
            else { do { try fm.moveItem(at: old, to: new) } catch { NSLog("iCloud list backup: rename failed: \(error)") } }
        }
        return new
    }

    /// Creates the folder if needed and gives it the app icon once (iCloud Drive keeps the `Icon\r` file it writes).
    static func prepare(base: URL = cloudDocs, icon: NSImage?) {
        let fm = FileManager.default, dir = migrate(base: base)
        guard fm.fileExists(atPath: base.path) else { return }  // not signed in to iCloud Drive: do nothing
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        if let icon, !fm.fileExists(atPath: dir.appendingPathComponent("Icon\r").path) { NSWorkspace.shared.setIcon(icon, forFile: dir.path, options: []) }
    }
}
