import Foundation

/// The App Store build's `sync`: the PhotoKit scan merged into the DB with the script's thresholds and status lines, so the sync
/// sheet parses the same output (`Loaded N items…`, `Sync complete: …`). Plain Foundation here; only `Store.runScript` calls it
/// in the App Store build, and tests pass a fake `scan`.
enum PhotoKitSync {
    /// Returns the exit code the script would. `scan` gets a "should I stop" check to poll between assets.
    static func run(dbURL: URL, thresholds: SyncThresholds, cancel: CancelFlag?, emit: (String) -> Void,
                    scan: (@escaping () -> Bool) throws -> [ScanAsset] = { try PhotoKitScan.scan(shouldStop: $0) }) -> Int32 {
        do {
            let assets = try scan { cancel?.isSet == true }
            emit("Loaded \(assets.count) items from library.")
            let f = DateFormatter()
            f.locale = Locale(identifier: "en_US_POSIX")
            f.dateFormat = "yyyy-MM-dd'T'HH:mm:ss"
            let now = f.string(from: Date())
            var db = try TrackerDB.load(dbURL)
            // Never mark an item deleted just because the scan didn't list it: see mergeScan.
            let merged = mergeScan(assets.map { scanRecord($0, now: now) }, into: db.items, now: now, thresholds: thresholds, markMissingDeleted: false)
            db.items = merged.db
            try db.save()
            emit("Sync complete: \(merged.added) new, \(merged.updated) updated, \(merged.newlyDeleted) newly marked deleted.")
            return 0
        } catch {
            emit((error as? TrackerError)?.message ?? error.localizedDescription)
            return 1
        }
    }
}

/// Set from the main thread by a Cancel button, polled by the in-process ports between items.
final class CancelFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false
    var isSet: Bool { lock.lock(); defer { lock.unlock() }; return value }
    func set() { lock.lock(); value = true; lock.unlock() }
}

/// The App Store build can't reach iCloud Drive (no iCloud entitlement), so the DB copy goes next to the backup instead:
/// `<Backup Location>/.spareroll/db-backups/heavy_photos_db-YYYY-MM-DD.json`, one per day (the day's last state), the newest
/// `keepDaily` kept, like the script's iCloud copy. The backup folder is where the user's files are, so the DB travels with them.
enum DBBackup {
    static let keepDaily = 14
    static let minInterval: TimeInterval = 600  // a big DB is saved constantly during an export
    static let prefix = "heavy_photos_db-", suffix = ".json"

    /// Which of `names` to delete so only the newest `keep` dated copies stay; other files are never touched.
    static func expired(_ names: [String], keep: Int = keepDaily) -> [String] {
        let dated = names.filter { $0.hasPrefix(prefix) && $0.hasSuffix(suffix) }.sorted()  // ISO dates sort as text
        return Array(dated.dropLast(keep))
    }

    /// Best effort: a failed copy must never fail the command that already saved the DB. `force` skips the 10 minute spacing.
    @discardableResult
    static func write(db: URL, backupRoot: URL, force: Bool, now: Date = Date(), keep: Int = keepDaily) -> Bool {
        let fm = FileManager.default
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: backupRoot.path, isDirectory: &isDir), isDir.boolValue, fm.fileExists(atPath: db.path) else { return false }  // never create the root itself
        let dir = backupRoot.appendingPathComponent(".spareroll/db-backups", isDirectory: true)
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd"
        let today = dir.appendingPathComponent(prefix + f.string(from: now) + suffix)
        if !force, let m = (try? fm.attributesOfItem(atPath: today.path))?[.modificationDate] as? Date, now.timeIntervalSince(m) < minInterval { return false }
        do {
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
            let tmp = dir.appendingPathComponent(".tmp-" + today.lastPathComponent)
            try? fm.removeItem(at: tmp)
            try fm.copyItem(at: db, to: tmp)
            try? fm.removeItem(at: today)
            try fm.moveItem(at: tmp, to: today)
            for old in expired((try? fm.contentsOfDirectory(atPath: dir.path)) ?? [], keep: keep) { try? fm.removeItem(at: dir.appendingPathComponent(old)) }
            return true
        } catch { return false }
    }
}
