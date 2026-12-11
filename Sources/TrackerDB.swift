import Foundation

/// A command refused or failed: `message` is what the script would print before exiting non-zero.
struct TrackerError: Error { let message: String }

/// heavy_photos_db.json, the user's only record of what is backed up. Same file and same write discipline as
/// `load_db` / `save_db` in scripts/photos_tracker.py: a missing file is an empty DB, an unreadable one is an error
/// (never "empty", or the next save would wipe it), and a save writes `<file>.tmp` then renames it over the DB.
/// Entries stay untyped so a field this code doesn't know about survives a rewrite.
///
/// Differences from the script, all harmless to either reader: the file is fsynced before the rename; numbers like 3.0
/// come back as 3; non-ASCII text and "/" are written as they are, not escaped; Foundation's pretty-print puts a space
/// before the colon. Not ported: the iCloud Drive copy after each save (a sandboxed app can't reach it; the App Store
/// build needs its own backup).
struct TrackerDB {
    typealias Entry = [String: Any]
    let url: URL
    var items: [String: Entry]

    static func load(_ url: URL) throws -> TrackerDB {
        guard FileManager.default.fileExists(atPath: url.path) else { return TrackerDB(url: url, items: [:]) }
        guard let items = try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Entry] else {
            throw TrackerError(message: "\(url.lastPathComponent) is not a tracker database.")
        }
        return TrackerDB(url: url, items: items)
    }

    func save() throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let data = try JSONSerialization.data(withJSONObject: items, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        let tmp = URL(fileURLWithPath: url.path + ".tmp")
        try data.write(to: tmp)
        let handle = try FileHandle(forWritingTo: tmp)
        try handle.synchronize()
        try handle.close()
        guard rename(tmp.path, url.path) == 0 else { throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno)) }
    }
}
