import CryptoKit
import Foundation

/// Swift ports of the DB-writing commands of scripts/photos_tracker.py, same arguments, same status lines, same refusals.
/// Only the App Store build calls them (`Store.runScript`); the Developer ID build keeps running the script. Each one reads
/// the whole DB, changes it in memory, and saves once, and a refusal saves nothing, like the script.
/// Still script-only: sync (replaced by the PhotoKit scan). `mark-deleted` has no script twin: only the App Store build, whose scan
/// never marks deletions, uses it (the script's sync finds them by itself).
enum TrackerCommands {
    static let ported: Set<String> = ["mark-exported", "mark-exported-batch", "mark-replaced", "mark-replaced-batch", "mark-to-delete", "keep-raw",
                                      "unmark-exported", "trash-ssd", "restore-ssd", "purge-trash", "forget", "relink", "move-folder",
                                      "verify", "compare-folder", "mark-deleted"]

    /// The status lines of one run: kept for the caller, and handed to `emit` as they appear (verify takes minutes).
    final class Output {
        private(set) var lines: [String] = []
        private let emit: ((String) -> Void)?
        private let cancel: CancelFlag?
        init(_ emit: ((String) -> Void)?, cancel: CancelFlag? = nil) { self.emit = emit; self.cancel = cancel }
        func add(_ line: String) { lines.append(line); emit?(line) }
        /// Verify and compare poll this between items; the throw ends the run with a non-zero code, like the killed script did.
        var isCancelled: Bool { cancel?.isSet == true }
        func checkCancelled() throws { if isCancelled { throw TrackerError(message: "Cancelled.") } }
    }

    /// Returns once every block already queued on the main queue has run. Lines are posted there one by one while a command
    /// runs, so a caller that reads what they collected must wait for this first, or it can miss the last ones.
    static func drainMainQueue() async {
        await withCheckedContinuation { c in DispatchQueue.main.async { c.resume() } }
    }

    /// Where verify and compare-folder write their reports (the script's VERIFY_LOG_DIR).
    static var defaultLogDir: URL {
        URL(fileURLWithPath: ProcessInfo.processInfo.environment["PHOTOS_TRACKER_LOG_DIR"] ?? launchMigration.logFolder.path, isDirectory: true)
    }

    /// Runs `args` ([command, arguments...], no --lang) against the DB at `dbURL`. nil: not a ported command.
    /// `lang` ("es" or anything else for English) picks the language of the status lines.
    static func run(_ args: [String], dbURL: URL, lang: String, logDir: URL = defaultLogDir, cancel: CancelFlag? = nil,
                    emit: ((String) -> Void)? = nil) -> (code: Int32, lines: [String])? {
        guard let command = args.first, ported.contains(command) else { return nil }
        let out = Output(emit, cancel: cancel)
        do {
            var db = try TrackerDB.load(dbURL)
            try perform(command, Array(args.dropFirst()), &db, lang, logDir, out)
            return (0, out.lines)
        } catch let e as TrackerError { out.add(e.message) } catch let e as OSErr { out.add(e.description) } catch { out.add(error.localizedDescription) }
        return (1, out.lines)
    }

    private static func perform(_ command: String, _ args: [String], _ db: inout TrackerDB, _ lang: String, _ logDir: URL, _ out: Output) throws {
        switch command {
        case "mark-exported-batch":
            let entries = try readEntries(args)
            var ok = 0
            for e in entries {
                let uuid = try uuidOf(e)
                do { try applyMark(&db, uuid, e); ok += 1 } catch let err as TrackerError { out.add("FAIL\t\(uuid)\t\(err.message)") }
            }
            if ok > 0 { try db.save() }
            out.add("Marked \(ok) of \(entries.count)")
        case "mark-replaced-batch":
            let entries = try readEntries(args)
            var ok = 0
            for e in entries {
                let uuid = try uuidOf(e)
                do {
                    guard let new = e["new"] as? String else { throw TrackerError(message: "new") }  // the script's KeyError text
                    try applyReplaced(&db, old: uuid, new: new, path: value(e["path"]) as? String,
                                      sha256: value(e["sha256"]), size: intValue(e["size"]))
                    ok += 1
                } catch let err as TrackerError { out.add("FAIL\t\(uuid)\t\(err.message)") }
            }
            if ok > 0 { try db.save() }
            out.add("Replaced \(ok) of \(entries.count)")
        case "keep-raw":
            let ids = try uuids(args)
            for id in ids {
                guard db.items[id] != nil else { throw notFound(id) }
                db.items[id]?["keep_raw"] = true
            }
            try db.save()
            out.add(say("kept", lang, ["n": "\(ids.count)"]))
        case "unmark-exported":
            var rest = args[...], aside: String?
            var ids: [String] = []
            while let a = rest.popFirst() { if a == "--set-aside" { aside = rest.popFirst() } else { ids.append(a) } }
            guard !ids.isEmpty else { throw TrackerError(message: "No items given.") }
            for id in ids where db.items[id] == nil { throw notFound(id) }
            let target = aside.flatMap { $0.isEmpty ? nil : $0 }
            if let target { try checkCanMove(ids.flatMap { itemFiles(db.items[$0]!) }, into: target) }
            var done = 0, failure: OSErr?
            for id in ids {
                if let target {
                    let r = try moveAside(itemFiles(db.items[id]!), into: target, key: "set_aside", lang, out)
                    failure = r.error
                    if failure != nil, r.moved.isEmpty { break }
                }
                db.items[id]?.merge(["exported": false, "exported_at": NSNull(), "exported_path": NSNull()]) { $1 }
                for k in ["to_delete", "to_delete_at", "sha256", "live_video_path", "live_video_sha256", "raw_path", "raw_sha256"] { db.items[id]?[k] = nil }
                done += 1
                if failure != nil { break }  // a file that couldn't be put back is in the set-aside folder: the item counts as moved
            }
            if done > 0 { try db.save() }  // always record what moved, even when a later item failed
            try failIf(failure, done, ids.count)
            out.add(say("unmarked", lang, ["n": "\(ids.count)"]))
        case "mark-deleted":
            // Ids Photos just confirmed deleted: the same two fields a sync writes for an item that left the library.
            let now = timestamp()
            var n = 0
            for id in try uuids(args) {
                guard var e = db.items[id], !e.isEmpty, !isFalse(e["in_library"]) else { continue }
                e["in_library"] = false
                e["deleted_at"] = now
                db.items[id] = e
                n += 1
            }
            if n > 0 { try db.save() }
            out.add("Marked \(n) as deleted from Photos.")
        case "forget":
            let ids = try uuids(args)
            for id in ids {
                // Only an item never exported and gone from Photos has nothing left anywhere.
                guard let e = db.items[id], !e.isEmpty, !truthy(e["exported"]), isFalse(e["in_library"]) else {
                    throw TrackerError(message: "\(id): only items never exported and no longer in Photos can be removed from the list.")
                }
            }
            for id in ids { db.items[id] = nil }
            try db.save()
            out.add(say("removed", lang, ["n": "\(ids.count)"]))
        case "relink":
            guard args.count == 2 else { throw TrackerError(message: "relink needs the old and the new folder.") }
            let old = stripSlashes(args[0]), new = stripSlashes(args[1])
            if old.utf8.elementsEqual(new.utf8) || new.utf8.starts(with: (old + "/").utf8) || old.utf8.starts(with: (new + "/").utf8) { throw TrackerError(message: "One folder can't be inside the other.") }
            var count = 0
            db.items = db.items.mapValues { rewrite($0, old, new, &count) as! TrackerDB.Entry }
            try db.save()
            out.add(say("relinked", lang, ["n": "\(count)"]))
        case "mark-exported":
            let a = try parse(args, values: ["--path", "--sha256", "--video-path", "--video-sha256", "--raw-path", "--raw-sha256"])
            guard a.positional.count == 1 else { throw TrackerError(message: "mark-exported needs one uuid.") }
            let uuid = a.positional[0]
            var e: [String: Any] = [:]
            for (k, v) in a.values { e[String(k.dropFirst(2)).replacingOccurrences(of: "-", with: "_")] = v.last }
            try applyMark(&db, uuid, e)
            try db.save()
            out.add(say("marked", lang, ["name": db.items[uuid]?["filename"] as? String ?? "", "uuid": uuid]))
        case "mark-replaced":
            let a = try parse(args, values: ["--path", "--sha256"])
            guard a.positional.count == 2, let path = a.values["--path"]?.last, let sha = a.values["--sha256"]?.last else {
                throw TrackerError(message: "mark-replaced needs the old and new uuid, --path and --sha256.")
            }
            let name = db.items[a.positional[0]]?["filename"] as? String ?? ""
            try applyReplaced(&db, old: a.positional[0], new: a.positional[1], path: path, sha256: sha, size: 0)
            try db.save()
            out.add(say("replaced", lang, ["name": name, "old": a.positional[0], "new": a.positional[1]]))
        case "mark-to-delete":
            let entries = try readEntries(args)
            for en in entries { let id = try uuidOf(en); if db.items[id] == nil { throw notFound(id) } }
            let now = timestamp()
            var flagged = 0, repointed = 0
            for en in entries {
                let id = try uuidOf(en)
                if let p = value(en["path"]), truthy(p) { db.items[id]?["exported_path"] = p; repointed += 1 } else {
                    db.items[id]?.merge(["to_delete": true, "to_delete_at": now]) { $1 }
                    flagged += 1
                }
            }
            try db.save()
            out.add("Flagged \(flagged), re-pointed \(repointed)")
        case "trash-ssd":
            let a = try parse(args, values: ["--trash"])
            guard let trash = a.values["--trash"]?.last, !a.positional.isEmpty else { throw TrackerError(message: "trash-ssd needs uuids and --trash.") }
            for id in a.positional {
                guard let e = db.items[id], !e.isEmpty, truthy(e["exported"]), isFalse(e["in_library"]), !truthy(e["replaced_by"]), !truthy(e["trashed_at"]) else {
                    throw TrackerError(message: "\(id): only exported items that are no longer in Photos can go to the backup disk trash.")
                }
                // SSD unplugged, or files already gone: nothing to track.
                if !itemFiles(e).contains(where: exists) { throw TrackerError(message: "\(e["filename"] as? String ?? ""): none of its files are on the backup disk.") }
            }
            let now = Date()
            let day = join(trash, format(now, "yyyy-MM-dd"))
            try checkCanMove(a.positional.flatMap { itemFiles(db.items[$0]!) }, into: day)
            var done = 0, failure: OSErr?
            for id in a.positional {
                let r = try moveAside(itemFiles(db.items[id]!), into: day, key: "trashed", lang, out)
                failure = r.error
                if failure != nil, r.moved.isEmpty { break }
                db.items[id]?.merge(["trashed_at": timestamp(now), "trash_files": r.moved]) { $1 }
                done += 1
                if failure != nil { break }  // a file that couldn't be put back is in the trash: it is recorded, restore-ssd can bring it back
            }
            if done > 0 { try db.save() }  // always record what moved, even when a later item failed
            try failIf(failure, done, a.positional.count)
            out.add(say("moved_trash", lang, ["n": "\(a.positional.count)"]))
        case "restore-ssd":
            let ids = try uuids(args)
            for id in ids {
                guard let e = db.items[id], truthy(e["trashed_at"]) else { throw TrackerError(message: "\(id): not in the backup disk trash.") }
                for (orig, dest) in trashFiles(e) {
                    if exists(orig) { throw TrackerError(message: "\(orig) already exists: not overwriting it.") }
                    if !exists(dest) { throw TrackerError(message: "\(dest) is missing from the trash (is the backup disk connected?).") }
                }
            }
            for id in ids {
                for (orig, dest) in trashFiles(db.items[id]!) {
                    guard rename(dest, orig) == 0 else { throw OSErr(code: errno, path: dest) }
                    out.add(say("restored", lang, ["path": orig]))
                }
                db.items[id]?["trashed_at"] = nil
                db.items[id]?["trash_files"] = nil
            }
            try db.save()
            out.add(say("restored_n", lang, ["n": "\(ids.count)"]))
        case "purge-trash":
            let a = try parse(args, values: ["--trash", "--days"])
            guard let trash = a.values["--trash"]?.last, let days = a.values["--days"]?.last.flatMap({ Int($0) }) else {
                throw TrackerError(message: "purge-trash needs --trash and --days.")
            }
            try purgeTrash(&db, trash, days, lang, out)
        case "move-folder":
            guard args.count == 2 else { throw TrackerError(message: "move-folder needs the old and the new folder.") }
            let old = stripSlashes(args[0]), new = stripSlashes(args[1]), parent = dirname(new)
            if !isDir(old) { throw TrackerError(message: "\(old) is not a folder.") }
            if lexists(new) { throw TrackerError(message: "\(new) already exists.") }
            if !isDir(parent) { throw TrackerError(message: "\(parent) doesn't exist.") }
            var a = stat(), b = stat()
            if stat(old, &a) != 0 || stat(parent, &b) != 0 || a.st_dev != b.st_dev { throw TrackerError(message: "The new name must be on the same disk.") }
            if new.utf8.starts(with: (old + "/").utf8) || old.utf8.starts(with: (new + "/").utf8) { throw TrackerError(message: "One folder can't be inside the other.") }
            var count = 0
            db.items = db.items.mapValues { rewrite($0, old, new, &count) as! TrackerDB.Entry }
            guard rename(old, new) == 0 else { throw OSErr(code: errno, path: old) }
            do { try db.save() } catch {
                rename(new, old)
                throw TrackerError(message: "Couldn't save the database, folder put back: \(error.localizedDescription)")
            }
            out.add(say("renamed", lang, ["old": basename(old), "new": basename(new), "n": "\(count)"]))
        case "verify":
            let a = try parse(args, values: ["--root", "--scan"], flags: ["--no-hash"])
            try TrackerVerify.verify(db.items, root: a.values["--root"]?.last ?? "/Volumes/Backup", rehash: !a.flags.contains("--no-hash"),
                                     lang: lang, extraFolders: a.values["--scan"] ?? [], logDir: logDir, out)
        case "compare-folder":
            let a = try parse(args, values: ["--root"])
            guard a.positional.count == 1 else { throw TrackerError(message: "compare-folder needs a folder.") }
            try TrackerVerify.compareFolder(db.items, a.positional[0], root: a.values["--root"]?.last ?? "/Volumes/Backup", lang: lang, logDir: logDir, out)
        default:
            preconditionFailure("not a ported command: \(command)")
        }
    }

    // MARK: marks

    /// Marks one item exported in memory. Throws when the uuid is unknown.
    private static func applyMark(_ db: inout TrackerDB, _ uuid: String, _ e: [String: Any]) throws {
        guard db.items[uuid] != nil else { throw TrackerError(message: "UUID \(uuid) not found in tracker database. Run 'sync' first.") }
        db.items[uuid]?["exported"] = true
        db.items[uuid]?["exported_at"] = timestamp()
        if let path = value(e["path"]), truthy(path) { db.items[uuid]?["exported_path"] = path }
        if let sha = value(e["sha256"]), truthy(sha) { db.items[uuid]?["sha256"] = sha }  // fingerprint for a later Verify
        if let p = value(e["video_path"]), truthy(p) {  // a Live Photo's paired video
            db.items[uuid]?["live_video_path"] = p
            db.items[uuid]?["live_video_sha256"] = value(e["video_sha256"]) ?? NSNull()
        }
        if let p = value(e["raw_path"]), truthy(p) {  // a RAW+JPEG pair's RAW
            db.items[uuid]?["raw_path"] = p
            db.items[uuid]?["raw_sha256"] = value(e["raw_sha256"]) ?? NSNull()
        }
    }

    /// RAW+JPEG `old` was replaced by the JPEG-only import `new`. With a `path` the JPEG is on the disk and `new` counts as
    /// exported; with none, `new` is a pending JPEG-only item of `size` bytes. A RAW-only `old` keeps its file as its raw_*.
    /// Like the script, a bad `replaces` link throws after the changes before it were made.
    private static func applyReplaced(_ db: inout TrackerDB, old: String, new: String, path: String?, sha256: Any?, size: Int) throws {
        guard var o = db.items[old] else { throw TrackerError(message: "UUID \(old) not found in tracker database.") }
        let kinds = o["kinds"] as? [String] ?? []
        let rawOnly = kinds.contains("raw") && !kinds.contains("raw_jpeg")
        let pending = path == nil
        if (rawOnly || pending) && !(truthy(o["exported_path"]) && truthy(o["sha256"]) && (size != 0 || !pending)) {
            throw TrackerError(message: "UUID \(old) has no backed-up RAW to replace.")
        }
        let newSize = pending ? size : try fileSize(path!)
        var root = old
        if let r = o["replaces"] as? String, !r.isEmpty {  // redoing an earlier import: link to the true original
            root = r
            db.items[old] = nil
        }
        let now = timestamp()
        var n = o.filter { !$0.key.hasPrefix("raw_") && !$0.key.hasPrefix("live_video_") && $0.key != "deleted_at" && $0.key != "replaced_by" }
        n.merge(["uuid": new, "size_bytes": newSize, "exported_size": newSize, "exported": true, "exported_path": path ?? NSNull(),
                 "sha256": sha256 ?? NSNull(), "exported_at": now, "in_library": true, "first_seen": now, "last_seen": now,
                 "edited": false, "replaces": root, "kinds": kinds.filter { $0 != "raw_jpeg" && $0 != "raw" }]) { $1 }
        if pending {
            for k in ["exported_size", "exported_path", "sha256", "exported_at"] { n[k] = nil }
            n["exported"] = false
        }
        if rawOnly {
            n["filename"] = splitExt(o["filename"] as? String ?? "").base + ".JPG"
            o["raw_path"] = o.removeValue(forKey: "exported_path")
            o["raw_sha256"] = o.removeValue(forKey: "sha256")
            o["raw_size"] = o["size_bytes"] ?? NSNull()
            if db.items[old] != nil { db.items[old] = o }
        }
        db.items[new] = n
        guard db.items[root] != nil else { throw TrackerError(message: root) }
        db.items[root]?["replaced_by"] = new
    }

    // MARK: helpers

    static func readEntries(_ args: [String]) throws -> [[String: Any]] {
        guard let file = args.first else { throw TrackerError(message: "A JSON file is needed.") }
        guard let entries = try JSONSerialization.jsonObject(with: Data(contentsOf: URL(fileURLWithPath: file))) as? [[String: Any]] else {
            throw TrackerError(message: "\(file) is not a list of entries.")
        }
        return entries
    }

    static func uuidOf(_ e: [String: Any]) throws -> String {
        guard let uuid = e["uuid"] as? String else { throw TrackerError(message: "An entry has no uuid.") }
        return uuid
    }

    static func uuids(_ args: [String]) throws -> [String] {
        guard !args.isEmpty else { throw TrackerError(message: "No items given.") }
        return args
    }

    static func notFound(_ uuid: String) -> TrackerError { TrackerError(message: "UUID \(uuid) not found in tracker database.") }

    /// JSON null is "no value", like Python's None.
    static func value(_ v: Any?) -> Any? { v is NSNull ? nil : v }

    static func intValue(_ v: Any?) -> Int {
        if let n = v as? NSNumber { return n.intValue }
        return Int(v as? String ?? "") ?? 0
    }

    /// Python's truthiness: null, false, 0, "" and empty lists or dicts are false.
    static func truthy(_ v: Any?) -> Bool {
        switch v {
        case nil, is NSNull: false
        case let n as NSNumber: n.doubleValue != 0
        case let s as String: !s.isEmpty
        case let a as [Any]: !a.isEmpty
        case let d as [String: Any]: !d.isEmpty
        default: true
        }
    }

    /// Python's `v is False`: a JSON false, not 0 or null.
    static func isFalse(_ v: Any?) -> Bool {
        guard let n = v as? NSNumber, CFGetTypeID(n) == CFBooleanGetTypeID() else { return false }
        return !n.boolValue
    }

    static func timestamp(_ date: Date = .now) -> String { format(date, "yyyy-MM-dd'T'HH:mm:ss") }

    /// A date in a fixed layout, local time unless `utc`, like Python's strftime.
    static func format(_ date: Date, _ pattern: String, utc: Bool = false) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = utc ? TimeZone(identifier: "UTC") : .current
        f.dateFormat = pattern
        return f.string(from: date)
    }

    static func fileSize(_ path: String) throws -> Int {
        var st = stat()
        guard stat(path, &st) == 0 else { throw TrackerError(message: "\(String(cString: strerror(errno))): '\(path)'") }
        return Int(st.st_size)
    }

    static func stripSlashes(_ s: String) -> String {
        var s = s
        while s.hasSuffix("/") { s.removeLast() }
        return s
    }

    /// Python's os.path.splitext: the extension starts at the last dot, but leading dots belong to the name.
    static func splitExt(_ name: String) -> (base: String, ext: String) {
        let lead = name.prefix { $0 == "." }.count
        guard let dot = name.dropFirst(lead).lastIndex(of: ".") else { return (name, "") }
        return (String(name[..<dot]), String(name[dot...]))
    }

    /// `folder/name`, or `name (1)`, `name (2)`... if taken, so a file moved there never overwrites another.
    static func freePath(_ folder: String, _ name: String) throws -> String {
        try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
        let (base, ext) = splitExt(name)
        var dest = folder + "/" + name, n = 1
        while FileManager.default.fileExists(atPath: dest) {
            dest = folder + "/\(base) (\(n))\(ext)"
            n += 1
        }
        return dest
    }

    /// `v` with every string under folder `old` moved under `new` ("old2/x" is not inside "old"). Compared as UTF-8 bytes,
    /// not Swift Characters: macOS paths come in two Unicode forms of the same letter and only the exact bytes may match.
    static func rewrite(_ v: Any, _ old: String, _ new: String, _ count: inout Int) -> Any {
        switch v {
        case let s as String:
            guard s.utf8.elementsEqual(old.utf8) || s.utf8.starts(with: (old + "/").utf8) else { return s }
            count += 1
            return new + String(decoding: s.utf8.dropFirst(old.utf8.count), as: UTF8.self)
        case let a as [Any]: return a.map { rewrite($0, old, new, &count) }
        case let d as [String: Any]: return d.mapValues { rewrite($0, old, new, &count) }
        default: return v
        }
    }

    // MARK: disk helpers

    /// `--name value` and `--name=value` options (a name may repeat), `--flag` switches, and the rest as positional arguments.
    static func parse(_ args: [String], values: Set<String>, flags: Set<String> = []) throws -> (positional: [String], values: [String: [String]], flags: Set<String>) {
        var rest = args[...], positional: [String] = [], found: [String: [String]] = [:], on: Set<String> = []
        while let a = rest.popFirst() {
            let (name, inline) = a.hasPrefix("--") ? { let p = a.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false); return (String(p[0]), p.count > 1 ? String(p[1]) : nil) }() : (a, nil)
            if values.contains(name) {
                guard let v = inline ?? rest.popFirst() else { throw TrackerError(message: "argument \(name): expected one argument") }
                found[name, default: []].append(v)
            } else if flags.contains(name) { on.insert(name) } else if a.hasPrefix("--") { throw TrackerError(message: "unrecognized arguments: \(a)") } else { positional.append(a) }
        }
        return (positional, found, on)
    }

    static func itemFiles(_ e: TrackerDB.Entry) -> [String] {
        ["exported_path", "live_video_path", "raw_path"].compactMap { e[$0] as? String }.filter { !$0.isEmpty }
    }

    /// A trashed item's [original, trash] pairs.
    static func trashFiles(_ e: TrackerDB.Entry) -> [(String, String)] {
        (e["trash_files"] as? [[Any]] ?? []).compactMap { p in p.count == 2 ? (p[0] as? String).flatMap { o in (p[1] as? String).map { (o, $0) } } : nil }
    }

    /// Deletes for good what has been in the trash `days` or more (0 = all), only inside `trash`, and drops those items.
    /// Copies set aside by a re-export have no record: they sit in dated day folders and go by the folder's date.
    private static func purgeTrash(_ db: inout TrackerDB, _ trash: String, _ days: Int, _ lang: String, _ out: Output) throws {
        guard isDir(trash) else { throw TrackerError(message: "\(trash) not found (is the backup disk connected?).") }
        let root = realpath(trash) + "/"
        let cutoff = Date().addingTimeInterval(-Double(days) * 86400)
        var gone = 0
        for id in sortedKeys(db.items) {
            let e = db.items[id]!
            guard let t = e["trashed_at"] as? String, !t.isEmpty, isFalse(e["in_library"]) else { continue }
            guard let when = isoDate(t) else { throw TrackerError(message: "Invalid isoformat string: '\(t)'") }
            if when > cutoff { continue }
            let files = trashFiles(e).map(\.1)
            let name = e["filename"] as? String ?? ""
            if files.contains(where: { !realpath($0).utf8.starts(with: root.utf8) }) {
                out.add(say("skipped_outside", lang, ["name": name, "trash": trash]))
                continue
            }
            for f in files {
                if exists(f) { guard unlink(f) == 0 else { throw OSErr(code: errno, path: f) } }
                rmdir(dirname(f))  // the day folder, once empty
            }
            out.add(say("deleted", lang, ["name": name]))
            db.items[id] = nil
            gone += 1
        }
        try db.save()
        let keep = Set(db.items.values.flatMap { trashFiles($0).map { realpath($0.1) } })
        let lastDay = format(cutoff, "yyyy-MM-dd")
        for day in sortedNames(try FileManager.default.contentsOfDirectory(atPath: trash)) {
            let folder = join(trash, day)
            guard day.range(of: "^[0-9]{4}-[0-9]{2}-[0-9]{2}$", options: .regularExpression) != nil, !lastDay.utf8.lexicographicallyPrecedes(day.utf8),
                  !isLink(folder), isDir(folder) else { continue }
            for name in try FileManager.default.contentsOfDirectory(atPath: folder) {
                let f = join(folder, name)
                if isFile(f), !isLink(f), !keep.contains(realpath(f)) { guard unlink(f) == 0 else { throw OSErr(code: errno, path: f) } }
            }
            rmdir(folder)
        }
        out.add(say("emptied", lang, ["n": "\(gone)"]))
    }

    // MARK: Python-compatible path and text helpers (the verify and compare ports must print what the script prints)

    /// Refuses before anything moves when a rename into `folder` would fail halfway: another disk, or a folder we can't write to.
    static func checkCanMove(_ paths: [String], into folder: String) throws {
        try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
        var dev = stat()
        _ = stat(folder, &dev)
        for p in paths where exists(p) {
            var st = stat()
            if stat(p, &st) == 0, st.st_dev != dev.st_dev { throw TrackerError(message: "\(p) is on a different disk than \(folder): nothing was moved.") }
        }
        if access(folder, W_OK | X_OK) != 0 { throw TrackerError(message: "\(folder) is not writable: nothing was moved.") }
    }

    /// Moves the existing `paths` into `folder`, never overwriting. If one fails, the ones already moved go back. Returns what
    /// really sits in `folder` now (a put-back that also failed stays in `moved`, so the DB and purge-trash agree with the
    /// disk) and the first error, if any. `move` is the rename, injectable for tests.
    @discardableResult
    static func moveAside(_ paths: [String], into folder: String, key: String, _ lang: String, _ out: Output,
                          move: (String, String) -> Int32 = { rename($0, $1) }) throws -> (moved: [[String]], error: OSErr?) {
        var moved: [[String]] = [], failure: OSErr?
        for path in paths where exists(path) {
            let dest = try freePath(folder, basename(path))
            guard move(path, dest) == 0 else { failure = OSErr(code: errno, path: path); break }
            moved.append([path, dest])
        }
        if failure != nil { moved = moved.reversed().filter { move($0[1], $0[0]) != 0 }.reversed() }
        for pair in moved { out.add(say(key, lang, ["path": pair[0], "dest": pair[1]])) }
        return (moved, failure)
    }

    static func failIf(_ err: OSErr?, _ done: Int, _ total: Int) throws {
        if let err { throw TrackerError(message: "Stopped at \(err.path ?? ""): \(String(cString: strerror(err.code))). \(done) of \(total) items were moved and recorded.") }
    }

    /// A system call that failed, worded like Python's OSError: "[Errno 13] Permission denied: '/the/file'".
    struct OSErr: Error, CustomStringConvertible {
        let code: Int32
        let path: String?
        var description: String { "[Errno \(code)] \(String(cString: strerror(code)))" + (path.map { ": '\($0)'" } ?? "") }
    }

    private static func fileMode(_ path: String, link: Bool = false) -> mode_t? {
        var st = stat()
        return (link ? lstat(path, &st) : stat(path, &st)) == 0 ? st.st_mode & S_IFMT : nil
    }
    static func exists(_ path: String) -> Bool { fileMode(path) != nil }
    static func lexists(_ path: String) -> Bool { fileMode(path, link: true) != nil }
    static func isDir(_ path: String) -> Bool { fileMode(path) == S_IFDIR }
    static func isFile(_ path: String) -> Bool { fileMode(path) == S_IFREG }
    static func isLink(_ path: String) -> Bool { fileMode(path, link: true) == S_IFLNK }

    static func basename(_ p: String) -> String {
        guard let i = p.utf8.lastIndex(of: 0x2F) else { return p }
        return String(decoding: p.utf8[p.utf8.index(after: i)...], as: UTF8.self)
    }

    /// os.path.dirname: "" without a slash, no trailing slash unless the head is all slashes.
    static func dirname(_ p: String) -> String {
        guard let i = p.utf8.lastIndex(of: 0x2F) else { return "" }
        var head = Array(p.utf8[...i])
        if !head.allSatisfy({ $0 == 0x2F }) { while head.last == 0x2F { head.removeLast() } }
        return String(decoding: head, as: UTF8.self)
    }

    static func join(_ a: String, _ b: String) -> String {
        b.utf8.first == 0x2F ? b : (a.isEmpty || a.utf8.last == 0x2F ? a + b : a + "/" + b)
    }

    /// os.path.realpath: symlinks resolved as far as the path exists, the rest appended as it is.
    static func realpath(_ p: String) -> String {
        if let r = Darwin.realpath(p, nil) { defer { free(r) }; return String(cString: r) }
        let d = dirname(p)
        return d.isEmpty || d == p ? p : join(realpath(d), basename(p))
    }

    /// Python's order for strings (code points), which is the order of their UTF-8 bytes.
    static func sortedNames(_ names: [String]) -> [String] { names.sorted { $0.utf8.lexicographicallyPrecedes($1.utf8) } }
    static func sortedKeys<V>(_ d: [String: V]) -> [String] { sortedNames(Array(d.keys)) }

    /// datetime.fromisoformat for what Photos and the script write: a date, then optionally a time with a fraction, then
    /// optionally an offset. No offset means local time, like a naive Python datetime. nil when it isn't one.
    static func isoDate(_ s: String) -> Date? {
        let pattern = "^([0-9]{4})-([0-9]{2})-([0-9]{2})(?:[T ]([0-9]{2}):([0-9]{2})(?::([0-9]{2})(?:[.,]([0-9]{1,6}))?)?)?(Z|[+-][0-9]{2}:?[0-9]{2})?$"
        guard let m = try? NSRegularExpression(pattern: pattern).firstMatch(in: s, range: NSRange(s.startIndex..., in: s)) else { return nil }
        func g(_ i: Int) -> String? { Range(m.range(at: i), in: s).map { String(s[$0]) } }
        var c = DateComponents()
        c.year = Int(g(1)!); c.month = Int(g(2)!); c.day = Int(g(3)!)
        c.hour = g(4).flatMap { Int($0) } ?? 0; c.minute = g(5).flatMap { Int($0) } ?? 0; c.second = g(6).flatMap { Int($0) } ?? 0
        c.nanosecond = g(7).flatMap { Int($0.padding(toLength: 9, withPad: "0", startingAt: 0)) } ?? 0
        var cal = Calendar(identifier: .gregorian)
        if let z = g(8) {
            let d = z.filter(\.isNumber)
            cal.timeZone = TimeZone(secondsFromGMT: z == "Z" ? 0 : (z.hasPrefix("-") ? -1 : 1) * (Int(d.prefix(2))! * 3600 + Int(d.suffix(2))! * 60))!
        } else { cal.timeZone = .current }
        return cal.date(from: c)
    }

    /// SHA-256 of a file as lowercase hex, read in chunks of up to 8 MB.
    static func sha256File(_ path: String) throws -> String {
        let fd = open(path, O_RDONLY)
        guard fd >= 0 else { throw OSErr(code: errno, path: path) }
        defer { close(fd) }
        var st = stat()
        fstat(fd, &st)
        let size = min(max(Int(st.st_size), 4096), 8 << 20)  // never a big buffer for a small file: a huge number of files can go through here
        let buffer = UnsafeMutableRawPointer.allocate(byteCount: size, alignment: 16)
        defer { buffer.deallocate() }
        var hash = SHA256()
        while true {
            let n = read(fd, buffer, size)
            if n < 0 { throw OSErr(code: errno, path: nil) }
            if n == 0 { break }
            hash.update(bufferPointer: UnsafeRawBufferPointer(start: buffer, count: n))
        }
        return hash.finalize().map { String(format: "%02x", $0) }.joined()
    }

    /// "12.3MB", like the script's human_size.
    static func humanSize(_ bytes: Int) -> String {
        var size = Double(bytes)
        for unit in ["B", "KB", "MB", "GB", "TB"] {
            if size < 1024 { return String(format: "%.1f", size) + unit }
            size /= 1024
        }
        return String(format: "%.1f", size) + "PB"
    }

    /// "1:02:03" or "2:03", "" for none.
    static func humanDuration(_ seconds: Double) -> String {
        guard seconds != 0 else { return "" }
        let t = Int(seconds.rounded(.toNearestOrEven)), h = t / 3600, m = t % 3600 / 60, s = t % 60
        return h > 0 ? String(format: "%d:%02d:%02d", h, m, s) : String(format: "%d:%02d", m, s)
    }

    // The script's status lines (MSG in photos_tracker.py), English and Spanish. A test checks them against the script.
    static let messages: [String: [String: String]] = [
        "en": ["reading": "Reading the Photos library…", "marked": "Marked {name} ({uuid}) as exported.",
               "replaced": "Replaced {name} ({old}) with JPEG-only item {new}.", "kept": "Kept {n} as RAW + JPEG.",
               "set_aside": "Set aside {path} -> {dest}", "unmarked": "Unmarked {n} items.", "trashed": "Trashed {path} -> {dest}",
               "moved_trash": "Moved {n} items to the backup disk trash.", "restored": "Restored {path}", "restored_n": "Restored {n} items.",
               "skipped_outside": "Skipped {name}: a file is outside {trash}", "deleted": "Deleted {name}",
               "emptied": "Emptied {n} items from the backup disk trash.", "removed": "Removed {n} items from the list.",
               "renamed": "Renamed {old} to {new}: {n} paths updated.", "relinked": "Backup disk changed: {n} paths updated."],
        "es": ["reading": "Leyendo la biblioteca de Fotos…", "marked": "{name} ({uuid}) marcado como exportado.",
               "replaced": "{name} ({old}) reemplazado por el elemento solo JPEG {new}.", "kept": "{n} conservados como RAW + JPEG.",
               "set_aside": "Apartado {path} -> {dest}", "unmarked": "{n} elementos desmarcados.", "trashed": "Enviado a la papelera {path} -> {dest}",
               "moved_trash": "{n} elementos movidos a la papelera del disco de respaldo.", "restored": "Restaurado {path}", "restored_n": "{n} elementos restaurados.",
               "skipped_outside": "Omitido {name}: un archivo está fuera de {trash}", "deleted": "Eliminado {name}",
               "emptied": "{n} elementos eliminados de la papelera del disco de respaldo.", "removed": "{n} elementos quitados de la lista.",
               "renamed": "{old} renombrado a {new}: {n} rutas actualizadas.", "relinked": "Disco de respaldo cambiado: {n} rutas actualizadas."],
    ]

    static func say(_ key: String, _ lang: String, _ values: [String: String] = [:]) -> String {
        fill(messages[lang == "es" ? "es" : "en"]![key]!, values)
    }

    /// str.format for `{name}` fields. One pass, so a file called "{n}" is printed as it is and never filled in.
    static func fill(_ template: String, _ values: [String: String]) -> String {
        var result = "", rest = Substring(template)
        while let open = rest.firstIndex(of: "{") {
            result += rest[..<open]
            guard let close = rest[open...].firstIndex(of: "}"), let v = values[String(rest[rest.index(after: open)..<close])] else {
                result += "{"
                rest = rest[rest.index(after: open)...]
                continue
            }
            result += v
            rest = rest[rest.index(after: close)...]
        }
        return result + rest
    }
}
