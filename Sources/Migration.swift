import Foundation

/// The app used to be called Photos Tracker (bundle com.amauryvela.PhotosTracker). On the first launch as Spare Roll this
/// COPIES its list, logs and settings to the new places. The old ones are never moved, changed or deleted, so a failure,
/// or going back to the old app, always leaves the data where it was.
///
/// The list is copied into `<folder>.migrating`, checked against the original by SHA-256, and only then renamed to the real
/// folder, so a half-written copy is never mistaken for the list. Settings only fill keys the new app doesn't have yet.
/// Re-running does nothing once `marker` exists, and never overwrites a list that is already in the new folder.
struct LegacyMigration {
    struct Result: Equatable {
        var dataFolder: URL
        var logFolder: URL
        var error: AppError?
    }

    static let marker = ".migrated-from-photos-tracker"
    static let dbName = "heavy_photos_db.json"

    var oldData: URL, newData: URL, oldLogs: URL, newLogs: URL
    var oldDefaults: [String: Any]
    var defaults: UserDefaults
    var defaultsDomain: String
    var today = { ISO8601DateFormatter.string(from: .now, timeZone: .current, formatOptions: [.withFullDate]) }

    /// The real folders of this Mac.
    static var standard: LegacyMigration {
        let lib = URL(fileURLWithPath: NSHomeDirectory() + "/Library")
        let domain = Bundle.main.bundleIdentifier ?? "com.amauryvela.SpareRoll"
        return LegacyMigration(oldData: lib.appendingPathComponent("Application Support/PhotosTracker"), newData: lib.appendingPathComponent("Application Support/SpareRoll"),
                               oldLogs: lib.appendingPathComponent("Logs/PhotosTracker"), newLogs: lib.appendingPathComponent("Logs/SpareRoll"),
                               oldDefaults: UserDefaults.standard.persistentDomain(forName: "com.amauryvela.PhotosTracker") ?? [:],
                               defaults: .standard, defaultsDomain: domain)
    }

    func run() -> Result {
        let fm = FileManager.default
        var result = Result(dataFolder: newData, logFolder: newLogs)
        if fm.fileExists(atPath: newData.appendingPathComponent(Self.marker).path) { return result }
        let oldDB = oldData.appendingPathComponent(Self.dbName)
        if !fm.fileExists(atPath: newData.appendingPathComponent(Self.dbName).path), fm.fileExists(atPath: oldDB.path) {
            do { try copyData(oldDB) } catch {
                result.dataFolder = oldData  // keep working on the old list; the next launch tries again
                result.error = AppError(title: String(localized: "Spare Roll couldn't copy your list yet"),
                                        safe: String(localized: "Nothing was changed or lost. It keeps using the list from Photos Tracker and tries again the next time you open it."),
                                        details: error.localizedDescription)
            }
        }
        copyDefaults()
        if result.error == nil {
            // The logs are only history: failing to copy them never blocks anything.
            if !fm.fileExists(atPath: newLogs.path), fm.fileExists(atPath: oldLogs.path) { try? fm.copyItem(at: oldLogs, to: newLogs) }
            if fm.fileExists(atPath: oldDB.path) {
                try? Data(today().utf8).write(to: newData.appendingPathComponent(Self.marker))
            }
        } else {
            result.logFolder = oldLogs
        }
        return result
    }

    private struct CopyMismatch: LocalizedError { var errorDescription: String? }

    private func copyData(_ oldDB: URL) throws {
        let fm = FileManager.default
        let stage = newData.deletingLastPathComponent().appendingPathComponent(newData.lastPathComponent + ".migrating")
        try? fm.removeItem(at: stage)  // ours: left by an interrupted run
        do {
            try fm.createDirectory(at: stage, withIntermediateDirectories: true)
            // A dated safety copy next to the original, before anything else.
            let backup = oldData.appendingPathComponent("heavy_photos_db-before-spare-roll-\(today()).json")
            if !fm.fileExists(atPath: backup.path) { try fm.copyItem(at: oldDB, to: backup) }
            let before = try sha256OfFile(oldDB)
            for name in try fm.contentsOfDirectory(atPath: oldData.path)
            where name != "control.sock" && !name.hasSuffix(".tmp") && !name.hasPrefix("heavy_photos_db-before-spare-roll") {
                try fm.copyItem(at: oldData.appendingPathComponent(name), to: stage.appendingPathComponent(name))
            }
            // The old app writing during the copy (or a bad copy) shows up as a different hash.
            let copied = try sha256OfFile(stage.appendingPathComponent(Self.dbName)), after = try sha256OfFile(oldDB)
            guard copied == before, after == before else { throw CopyMismatch(errorDescription: "The copy of the list differs from the original.") }
            // An empty folder left by an earlier run can be replaced; anything inside it is not ours to remove.
            if fm.fileExists(atPath: newData.path) {
                guard try fm.contentsOfDirectory(atPath: newData.path).isEmpty else { throw CopyMismatch(errorDescription: "The new folder already has other files.") }
                try fm.removeItem(at: newData)
            }
            try fm.moveItem(at: stage, to: newData)
        } catch {
            try? fm.removeItem(at: stage)
            throw error
        }
    }

    private func copyDefaults() {
        let have = defaults.persistentDomain(forName: defaultsDomain) ?? [:]
        for (key, value) in oldDefaults where have[key] == nil { defaults.set(value, forKey: key) }
    }
}

/// Runs once per launch, before anything reads the data folder or the settings. Tests get a throwaway folder.
let launchMigration: LegacyMigration.Result = {
    if isRunningTests {
        let tmp = FileManager.default.temporaryDirectory
        return .init(dataFolder: tmp.appendingPathComponent("SpareRollTests"), logFolder: tmp.appendingPathComponent("SpareRollTestLogs"))
    }
    #if DEBUG
    // A Debug run (Xcode) never migrates and never touches the real folders: it can't be a second writer of the real list or take over the real control socket.
    let lib = URL(fileURLWithPath: NSHomeDirectory() + "/Library")
    return .init(dataFolder: lib.appendingPathComponent("Application Support/SpareRoll-Debug"), logFolder: lib.appendingPathComponent("Logs/SpareRoll-Debug"))
    #elseif APP_STORE
    // The sandbox can't read the old app's folders, and App Store users are new installs: nothing to copy.
    let lib = URL(fileURLWithPath: NSHomeDirectory() + "/Library")
    return .init(dataFolder: lib.appendingPathComponent("Application Support/SpareRoll"), logFolder: lib.appendingPathComponent("Logs/SpareRoll"))
    #else
    return LegacyMigration.standard.run()
    #endif
}()
