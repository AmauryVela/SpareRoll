import CryptoKit
import Foundation

/// Swift ports of `verify` and `compare-folder` of scripts/photos_tracker.py. Both only read: no file and no DB changes
/// (they write one report file in the log folder). Output lines match the script's character for character, because the
/// app parses them (`parseVerifyLine`, `parseCompareLine`).
///
/// verify: the script compares the DB with what osxphotos reads from the Photos library. The sandboxed build has no
/// osxphotos, so `libraryFromDB` stands in: the items the last scan recorded as still in Photos. Swap it for the PhotoKit
/// scan when that lands; `checkExport` only needs a `[uuid: LibraryItem]`.
enum TrackerVerify {
    typealias Entry = TrackerDB.Entry
    typealias C = TrackerCommands

    struct LibraryItem {
        let filename: String, size: Int, video: Bool, shared: Bool, date: String?, albums: [String]
    }
    struct Problem: Equatable { let kind: String, path: String, detail: String }

    static let toDeleteAlbum = "To Delete"  // must equal toDeleteAlbumTitle in Sources/ToDelete.swift
    static let mediaExtensions: Set<String> = ["jpg", "jpeg", "heic", "heif", "png", "gif", "tif", "tiff", "webp", "raf", "arw", "dng", "cr2", "cr3", "nef", "orf", "rw2",
                                               "mov", "mp4", "m4v", "avi", "3gp", "mts", "mpg"]
    static let rawExtensions: Set<String> = ["raf", "arw", "cr2", "cr3", "nef", "dng", "orf", "rw2", "raw", "srw", "pef"]
    static let videoExtensions: Set<String> = ["mov", "mp4", "m4v"]

    // Problem details shown in the app (VERIFY_TEXT in the script). A test checks every line against the script.
    static let texts: [String: [String: String]] = [
        "en": [
            "on_ssd": "identical to {name} on the backup disk",
            "in_icloud": "{name} is in Photos but not on the backup disk yet",
            "probably_photos": "same name as {name} in Photos, {a} vs {b}",
            "probably_ssd": "same name as {name} on the backup disk, {a} vs {b}",
            "probably_content": "same name and size as {name} on the backup disk, but the content doesn't match or couldn't be compared",
            "same_duration": ", {d} both",
            "other_video_length": "another video has this name: {a} vs {b}",
            "other_video_date": "another video has this name: recorded {a} vs {b}",
            "nowhere": "no file with this name or content in Photos or on the backup disk",
            "nowhere_name": "another file has this name in Photos",
            "unreadable": "couldn't read it: {err}",
            "duplicate": "{n} Photos items point to the same file",
            "not_connected": "{n} items are on {name}, which isn't connected: not checked.",
            "missing_file": "marked as exported but not on the backup disk",
            "to_delete": "in the \"{album}\" album in Photos",
            "size_db": "{disk} bytes on the backup disk, {db} in the database",
            "size_photos": "{disk} bytes on the backup disk, {photos} in Photos",
            "name": "in Photos it's called {name}",
            "date": "the file says {file}, Photos says {photos}",
            "no_hash": "no SHA-256 stored to compare with",
            "hash": "the content changed since it was exported (different SHA-256)",
            "pending": "waiting to be exported",
            "not_in_db": "not in the database (run Sync)",
            "no_date": "no date",
            "orphan": "on the backup disk but no item in the database points to it",
            "missing_live_video": "Live Photo exported without its video",
            "missing_raw": "RAW+JPEG exported without its RAW",
            "size_companion": "{disk} bytes on the backup disk, {photos} in Photos",
            "same_content": "identical to {other} (the same file is in Photos twice)",
            "companion_name": "should be called {name}, like its main file",
        ],
        "es": [
            "on_ssd": "idéntico a {name} en el disco de respaldo",
            "in_icloud": "{name} está en Fotos pero todavía no en el disco de respaldo",
            "probably_photos": "mismo nombre que {name} en Fotos, {a} vs {b}",
            "probably_ssd": "mismo nombre que {name} en el disco de respaldo, {a} vs {b}",
            "probably_content": "mismo nombre y tamaño que {name} en el disco de respaldo, pero el contenido no coincide o no se pudo comparar",
            "same_duration": ", {d} ambos",
            "other_video_length": "otro video tiene este nombre: {a} vs {b}",
            "other_video_date": "otro video tiene este nombre: grabado {a} vs {b}",
            "nowhere": "no hay ningún archivo con este nombre o contenido en Fotos ni en el disco de respaldo",
            "nowhere_name": "otro archivo tiene este nombre en Fotos",
            "unreadable": "no se pudo leer: {err}",
            "duplicate": "{n} elementos de Fotos apuntan al mismo archivo",
            "not_connected": "{n} elementos están en {name}, que no está conectado: no se han comprobado.",
            "missing_file": "marcado como exportado pero no está en el disco de respaldo",
            "to_delete": "en el álbum \"{album}\" de Fotos",
            "size_db": "{disk} bytes en el disco de respaldo, {db} en la base",
            "size_photos": "{disk} bytes en el disco de respaldo, {photos} en Fotos",
            "name": "en Fotos se llama {name}",
            "date": "el archivo dice {file}, Fotos dice {photos}",
            "no_hash": "no hay SHA-256 guardado para comparar",
            "hash": "el contenido cambió desde que se exportó (SHA-256 distinto)",
            "pending": "pendiente de exportar",
            "not_in_db": "no está en la base (haz Sync)",
            "no_date": "sin fecha",
            "orphan": "está en el disco de respaldo pero ningún elemento de la base apunta a él",
            "missing_live_video": "Live Photo exportada sin su video",
            "missing_raw": "RAW+JPEG exportada sin su RAW",
            "size_companion": "{disk} bytes en el disco de respaldo, {photos} en Fotos",
            "same_content": "idéntico a {other} (el mismo archivo está dos veces en Fotos)",
            "companion_name": "debería llamarse {name}, como su archivo principal",
        ],
    ]

    static func text(_ lang: String) -> [String: String] { texts[lang == "es" ? "es" : "en"]! }

    /// File extension the script's way: uppercase without the dot, "?" for none. Lowercased by the callers that compare.
    static func fileExt(_ name: String) -> String {
        let ext = C.splitExt(name).ext.drop(while: { $0 == "." })
        return ext.isEmpty ? "?" : ext.uppercased()
    }

    static func nfc(_ s: String) -> String { s.precomposedStringWithCanonicalMapping }

    /// Prints a progress line the first time and then at most every 2 seconds, and always at the end (the script's rule).
    private struct Throttle {
        var last = Date.distantPast
        mutating func ready(_ done: Bool) -> Bool {
            guard done || Date().timeIntervalSince(last) > 2 else { return false }
            last = Date()
            return true
        }
    }

    // MARK: verify

    /// Items the DB says are still in Photos (not deleted, not in Recently Deleted).
    static func libraryFromDB(_ db: [String: Entry]) -> [String: LibraryItem] {
        var library: [String: LibraryItem] = [:]
        for (_, e) in db where !C.isFalse(e["in_library"]) && !C.truthy(e["trashed_in_photos"]) {
            guard let id = e["uuid"] as? String else { continue }
            library[id] = LibraryItem(filename: e["filename"] as? String ?? "", size: C.intValue(e["size_bytes"]), video: e["type"] as? String == "video",
                                      shared: C.truthy(e["shared"]), date: e["date"] as? String, albums: e["albums"] as? [String] ?? [])
        }
        return library
    }

    static func verify(_ db: [String: Entry], root: String, rehash: Bool, lang: String, extraFolders: [String], logDir: URL, _ out: C.Output) throws {
        out.add(C.say("reading", lang))
        let library = libraryFromDB(db)
        out.add("Loaded \(library.count) items from library.")
        var throttle = Throttle()
        var skipped: [(name: String, n: Int)] = []
        let (ok, problems) = checkExport(db, library: library, root: root, rehash: rehash, lang: lang, extraFolders: extraFolders, skipped: &skipped, shouldStop: { out.isCancelled }) { i, n, done, total in
            if throttle.ready(i == n) { out.add("Checked \(i)/\(n) files · \(C.humanSize(done)) of \(C.humanSize(total))") }
        }
        try out.checkCancelled()  // a stopped check is partial: no report, no "complete" line
        for s in skipped { out.add("SKIPPED\t" + C.fill(text(lang)["not_connected"]!, ["n": "\(s.n)", "name": s.name])) }
        let log = C.join(logDir.path, "verify-\(C.format(.now, "yyyy-MM-dd-HHmm")).txt")
        let lines = problems.map { "PROBLEM\t\($0.kind)\t\($0.path)\t\($0.detail)" }
        try writeLog(lines, to: log)
        lines.forEach(out.add)
        out.add("Verify complete: \(ok) ok, \(problems.count) problems. Log: \(log)")
    }

    private static func writeLog(_ lines: [String], to path: String) throws {
        try FileManager.default.createDirectory(atPath: C.dirname(path), withIntermediateDirectories: true)
        try Data(lines.map { $0 + "\n" }.joined().utf8).write(to: URL(fileURLWithPath: path))
    }

    /// Name X when one of the paths is under /Volumes/X/ and that volume isn't mounted, else nil.
    static func unmountedVolume(_ paths: [String?]) -> String? {
        for p in paths {
            let parts = (p ?? "").components(separatedBy: "/")
            if parts.count > 3, parts[1] == "Volumes", !C.isDir("/Volumes/" + parts[2]) { return parts[2] }
        }
        return nil
    }

    /// Compares Photos (`library`), the DB and the files under `root`: (items found fine, problems). Items on a disk that
    /// isn't plugged in are skipped and counted per volume in `skipped`, never reported missing.
    static func checkExport(_ db: [String: Entry], library: [String: LibraryItem], root: String, rehash: Bool, lang: String, extraFolders: [String],
                            skipped: inout [(name: String, n: Int)], shouldStop: () -> Bool = { false },
                            progress: (Int, Int, Int, Int) -> Void) -> (ok: Int, problems: [Problem]) {
        let text = text(lang)
        var problems: [Problem] = []
        var exported: [Entry] = []
        for id in C.sortedKeys(db) {
            let e = db[id]!
            guard C.truthy(e["exported"]), C.truthy(e["exported_path"]), !C.truthy(e["trashed_at"]) else { continue }
            if let name = unmountedVolume(["exported_path", "live_video_path", "raw_path"].map { e[$0] as? String }) {
                if let i = skipped.firstIndex(where: { $0.name == name }) { skipped[i].n += 1 } else { skipped.append((name, 1)) }
            } else { exported.append(e) }
        }
        func str(_ e: Entry, _ k: String) -> String? { (e[k] as? String).flatMap { $0.isEmpty ? nil : $0 } }
        // A RAW+JPEG replaced by a JPEG-only import owns only its RAW; the JPEG belongs to the new item.
        func owned(_ e: Entry) -> [String?] { C.truthy(e["replaced_by"]) ? [str(e, "raw_path")] : [str(e, "exported_path"), str(e, "live_video_path"), str(e, "raw_path")] }
        var ownerOrder: [String] = [], owners: [String: Int] = [:]
        for e in exported { for p in owned(e) { if let p { if owners[p] == nil { ownerOrder.append(p) }; owners[p, default: 0] += 1 } } }
        for p in ownerOrder where owners[p]! > 1 { problems.append(Problem(kind: "duplicate", path: p, detail: C.fill(text["duplicate"]!, ["n": "\(owners[p]!)"]))) }

        // Same SHA-256 = same bytes: Photos holds that file twice. Exports stay one file per item; this only reports it.
        var hashOrder: [String] = [], byHash: [String: Set<String>] = [:]
        for e in exported {
            for (k, hk) in [("exported_path", "sha256"), ("live_video_path", "live_video_sha256"), ("raw_path", "raw_sha256")] {
                if let p = str(e, k), let h = str(e, hk), owned(e).contains(p) {
                    if byHash[h] == nil { hashOrder.append(h) }
                    byHash[h, default: []].insert(p)
                }
            }
        }
        for h in hashOrder {
            let paths = byHash[h]!.sorted { a, b in
                let (la, lb) = (C.basename(a).unicodeScalars.count, C.basename(b).unicodeScalars.count)
                return la != lb ? la < lb : a.utf8.lexicographicallyPrecedes(b.utf8)  // "IMG_1.MOV" before "IMG_1 (1).MOV"
            }
            for p in paths.dropFirst() {
                problems.append(Problem(kind: "same_content", path: p, detail: C.fill(text["same_content"]!, ["other": C.basename(paths[0])])))
            }
        }

        let total = exported.reduce(0) { $0 + C.intValue($1["size_bytes"]) }
        var done = 0, ok = 0
        for (i, e) in exported.enumerated() {
            if shouldStop() { break }
            let path = e["exported_path"] as! String, name = C.basename(path)
            let lib = library[e["uuid"] as? String ?? ""]
            if C.truthy(e["replaced_by"]) {  // only its RAW is left to check
                let found = checkCompanion(e, C.splitExt(name).base, rehash, text, "raw", "missing_raw")
                problems += found
                if found.isEmpty { ok += 1 }
                continue
            }
            guard let st = statOf(path) else {
                if C.truthy(e["to_delete"]) {
                    guard let lib else { continue }  // it left Photos too: nothing left to say
                    if lib.albums.contains(toDeleteAlbum) {
                        problems.append(Problem(kind: "to_delete", path: path, detail: C.fill(text["to_delete"]!, ["album": toDeleteAlbum])))
                        continue
                    }
                    // Taken out of the album but still in Photos: a missing file again (Fix clears the flag).
                }
                problems.append(Problem(kind: "missing_file", path: path, detail: text["missing_file"]!))
                continue
            }
            var found: [Problem] = []
            func add(_ kind: String, _ detail: String) { found.append(Problem(kind: kind, path: path, detail: detail)) }
            // A JPEG imported by "Replace with JPEG" is rewritten by Photos, so Photos' size never matches; the file is checked
            // against its own size and SHA-256 at export. `expected` is nil for an item imported before that size was kept.
            let expected: Int? = C.truthy(e["exported_size"]) ? C.intValue(e["exported_size"])
                : (C.truthy(e["replaces"]) || e["size_bytes"] == nil || e["size_bytes"] is NSNull ? nil : C.intValue(e["size_bytes"]))
            if let expected, st.size != expected {
                add("size", C.fill(text["size_db"]!, ["disk": "\(st.size)", "db": "\(expected)"]))
            } else if let lib, lib.size != 0, lib.size != st.size, !C.truthy(e["replaces"]) {
                add("size", C.fill(text["size_photos"]!, ["disk": "\(st.size)", "photos": "\(lib.size)"]))
            }
            let (base, ext) = C.splitExt(name)
            // NFC: macOS file names can store "é" as two characters (NFD) while Photos stores one.
            let plain = base.replacingOccurrences(of: " \\(\\d+\\)$", with: "", options: .regularExpression)
            if nfc(plain + ext) != nfc(e["filename"] as? String ?? "") { add("name", C.fill(text["name"]!, ["name": e["filename"] as? String ?? ""])) }
            let date = lib?.date.flatMap { $0.isEmpty ? nil : $0 } ?? str(e, "date")
            if let date, let when = C.isoDate(date), abs(when.timeIntervalSince1970 - st.mtime) > 2 {
                add("date", C.fill(text["date"]!, ["file": C.format(Date(timeIntervalSince1970: st.mtime), "yyyy-MM-dd HH:mm"), "photos": String(date.prefix(16))]))
            }
            if rehash {
                if let sha = str(e, "sha256") {
                    do { if try C.sha256File(path) != sha { add("hash", text["hash"]!) } } catch {  // a bad sector or an unplugged SSD: report it, keep checking
                        add("unreadable", C.fill(text["unreadable"]!, ["err": "\(error)"]))
                    }
                } else { add("no_hash", text["no_hash"]!) }
            }
            problems += found
            // The app goes by Photos' resources, not by kinds: an exported companion is always checked.
            var all = found
            if (e["kinds"] as? [String] ?? []).contains("live_photo") || C.truthy(e["live_video_path"]) {
                let c = checkCompanion(e, base, rehash, text, "live_video", "missing_live_video")
                problems += c; all += c
            }
            if C.truthy(e["raw_size"]) || C.truthy(e["raw_path"]) {
                let c = checkCompanion(e, base, rehash, text, "raw", "missing_raw")
                problems += c; all += c
            }
            if all.isEmpty { ok += 1 }
            done += C.intValue(e["size_bytes"])
            progress(i + 1, exported.count, done, total)
        }

        // Every video still in Photos (originals, not shared-album copies) must be on the backup disk.
        let exportedIDs = Set(exported.compactMap { $0["uuid"] as? String })
        for id in C.sortedKeys(library) {
            let lib = library[id]!
            if lib.video, !lib.shared, !exportedIDs.contains(id) {
                let why = db[id] != nil ? text["pending"]! : text["not_in_db"]!
                let when = lib.date.flatMap { $0.isEmpty ? nil : String($0.prefix(10)) } ?? text["no_date"]!
                problems.append(Problem(kind: "missing_video", path: lib.filename, detail: "\(why) · \(when) · \(C.humanSize(lib.size))"))
            }
        }

        let known = Set(ownerOrder.map(nfc))
        let folders = ["Videos", "Photos", "Photos/Live Photos"].map { C.join(root, $0) } + extraFolders
        for folder in folders where C.isDir(folder) {
            for name in C.sortedNames((try? FileManager.default.contentsOfDirectory(atPath: folder)) ?? []) {
                let path = C.join(folder, name)
                if !known.contains(nfc(path)), !name.hasPrefix("."), !name.hasSuffix(".partial"), !C.isDir(path) {
                    problems.append(Problem(kind: "orphan", path: path, detail: text["orphan"]!))
                }
            }
        }
        return (ok, problems)
    }

    /// A second original exported next to the main file (prefix "live_video" or "raw"): present, named like the main file
    /// (so importers pair them), the size Photos reports, and unchanged.
    private static func checkCompanion(_ e: Entry, _ photoBase: String, _ rehash: Bool, _ text: [String: String], _ prefix: String, _ missingKind: String) -> [Problem] {
        guard let cpath = e[prefix + "_path"] as? String, !cpath.isEmpty, C.exists(cpath) else {
            return [Problem(kind: missingKind, path: e["exported_path"] as? String ?? "", detail: text[missingKind]!)]
        }
        let (cbase, cext) = C.splitExt(C.basename(cpath))
        var found: [Problem] = []
        if cbase != photoBase { found.append(Problem(kind: "name", path: cpath, detail: C.fill(text["companion_name"]!, ["name": photoBase + cext]))) }
        let size = statOf(cpath)?.size ?? 0
        if C.truthy(e[prefix + "_size"]), size != C.intValue(e[prefix + "_size"]) {
            found.append(Problem(kind: "size", path: cpath, detail: C.fill(text["size_companion"]!, ["disk": "\(size)", "photos": "\(C.intValue(e[prefix + "_size"]))"])))
        }
        if rehash, let sha = e[prefix + "_sha256"] as? String, !sha.isEmpty {
            do { if try C.sha256File(cpath) != sha { found.append(Problem(kind: "hash", path: cpath, detail: text["hash"]!)) } } catch {
                found.append(Problem(kind: "unreadable", path: cpath, detail: C.fill(text["unreadable"]!, ["err": "\(error)"])))
            }
        }
        return found
    }

    static func statOf(_ path: String) -> (size: Int, mtime: Double)? {
        var st = stat()
        guard stat(path, &st) == 0 else { return nil }
        return (Int(st.st_size), Double(st.st_mtimespec.tv_sec) + Double(st.st_mtimespec.tv_nsec) / 1e9)
    }

    // MARK: compare-folder

    /// One name the DB knows: an exported file (`ssdPath` set) or an item still in Photos (`duration` of a video).
    private struct Known { let name: String, size: Int, exported: Bool, ssdPath: String?, duration: Double? }
    private struct Row { let group: String, path: String, size: Int, detail: String, ssdPath: String }

    /// Says, for each photo or video under `folder` (an old drive), whether it is safe elsewhere: on the backup disk (identical
    /// content), in Photos, probably (same name), or nowhere.
    static func compareFolder(_ db: [String: Entry], _ folder: String, root: String, lang: String, logDir: URL, _ out: C.Output) throws {
        guard C.isDir(folder) else { throw TrackerError(message: "Not a folder: \(folder)") }
        let text = text(lang)
        let key = { (name: String) in nfc(name).lowercased() }

        // Index the DB once: files on the backup disk by size, and every known name with its size.
        var onSSD: [Int: [(path: String, sha: String?)]] = [:], names: [String: [Known]] = [:], rawByBase: [String: [(name: String, size: Int)]] = [:]
        for id in C.sortedKeys(db) {
            let e = db[id]!
            func str(_ k: String) -> String? { (e[k] as? String).flatMap { $0.isEmpty ? nil : $0 } }
            func num(_ k: String) -> Int? { C.truthy(e[k]) ? C.intValue(e[k]) : nil }
            if C.truthy(e["exported"]), C.truthy(e["exported_path"]), !C.truthy(e["trashed_at"]) {
                // A replaced item owns only its RAW (same rule as verify); the JPEG belongs to the new item.
                let owned = C.truthy(e["replaced_by"]) ? [(str("raw_path"), num("raw_size"), str("raw_sha256"))]
                    : [(str("exported_path"), num("exported_size") ?? num("size_bytes"), str("sha256")),
                       (str("live_video_path"), num("live_video_size"), str("live_video_sha256")),
                       (str("raw_path"), num("raw_size"), str("raw_sha256"))]
                for (path, size, sha) in owned {
                    guard let path else { continue }
                    if let size { onSSD[size, default: []].append((path, sha)) }
                    names[key(C.basename(path)), default: []].append(Known(name: C.basename(path), size: size ?? 0, exported: true, ssdPath: path, duration: nil))
                }
            } else if !C.truthy(e["exported"]), !C.isFalse(e["in_library"]), !C.truthy(e["shared"]) {
                let fn = e["filename"] as? String ?? ""
                names[key(fn), default: []].append(Known(name: fn, size: C.intValue(e["size_bytes"]), exported: false, ssdPath: nil, duration: C.truthy(e["duration_seconds"]) ? (e["duration_seconds"] as? NSNumber)?.doubleValue : nil))
                let base = C.splitExt(fn).base
                if let raw = num("raw_size") { rawByBase[key(base), default: []].append((fn, raw)) }
                if let live = num("live_video_size") { names[key(base + ".mov"), default: []].append(Known(name: fn, size: live, exported: false, ssdPath: nil, duration: nil)) }
            }
        }

        var rows: [Row] = [], files: [String] = []
        walk(folder, &files, &rows, text)
        var hashes: [String: String] = [:]  // read once even if several items could match a file
        func digest(_ path: String) throws -> String {
            if let h = hashes[path] { return h }
            let h = try C.sha256File(path)
            hashes[path] = h
            return h
        }
        let ssdRoot = C.isDir(root) ? root : nil
        var throttle = Throttle()
        for (i, path) in files.enumerated() {
            try out.checkCancelled()
            let name = C.basename(path)
            do {
                var st = stat()
                guard stat(path, &st) == 0 else { throw C.OSErr(code: errno, path: path) }
                let size = Int(st.st_size)
                let (group, detail, ssd) = try classify(path, size, name, onSSD, names, rawByBase, digest, ssdRoot, key, text)
                rows.append(Row(group: group, path: path, size: size, detail: detail, ssdPath: ssd))
            } catch {  // an unreadable file is reported as "nowhere": the safe answer is to keep it
                rows.append(Row(group: "nowhere", path: path, size: 0, detail: C.fill(text["unreadable"]!, ["err": "\(error)"]), ssdPath: ""))
            }
            if throttle.ready(i + 1 == files.count) { out.add("Compared \(i + 1)/\(files.count) files") }
        }
        let log = C.join(logDir.path, "compare-\(C.format(.now, "yyyy-MM-dd-HHmmss")).txt")
        let lines = rows.map { "RESULT\t\($0.group)\t\($0.path)\t\($0.size)\t\($0.detail)\t\($0.ssdPath)" }
        try writeLog(lines, to: log)
        lines.forEach(out.add)
        let counts = ["nowhere", "probably", "in_icloud", "on_ssd"].map { g in "\(rows.filter { $0.group == g }.count) \(g)" }
        out.add("Compare complete: " + counts.joined(separator: ", ") + ". Log: \(log)")
    }

    /// os.walk, top-down, folders and files sorted, hidden names skipped. A folder that can't be entered becomes a "nowhere"
    /// row, first in the report, so it never looks complete when it isn't.
    private static func walk(_ dir: String, _ files: inout [String], _ rows: inout [Row], _ text: [String: String]) {
        guard let d = opendir(dir) else {
            rows.append(Row(group: "nowhere", path: dir, size: 0, detail: C.fill(text["unreadable"]!, ["err": String(cString: strerror(errno))]), ssdPath: ""))
            return
        }
        var all: [String] = []
        while let entry = readdir(d) {
            let name = withUnsafePointer(to: entry.pointee.d_name) { $0.withMemoryRebound(to: CChar.self, capacity: Int(entry.pointee.d_namlen) + 1) { String(cString: $0) } }
            if name != "." && name != ".." { all.append(name) }
        }
        closedir(d)
        let sorted = C.sortedNames(all)
        let dirs = sorted.filter { !$0.hasPrefix(".") && C.isDir(C.join(dir, $0)) }
        files += sorted.filter { !C.isDir(C.join(dir, $0)) && !$0.hasPrefix(".") && mediaExtensions.contains(fileExt($0).lowercased()) }.map { C.join(dir, $0) }
        for sub in dirs where !C.isLink(C.join(dir, sub)) { walk(C.join(dir, sub), &files, &rows, text) }
    }

    private static func classify(_ path: String, _ size: Int, _ name: String, _ onSSD: [Int: [(path: String, sha: String?)]], _ names: [String: [Known]],
                                 _ rawByBase: [String: [(name: String, size: Int)]], _ digest: (String) throws -> String, _ ssdRoot: String?,
                                 _ key: (String) -> String, _ text: [String: String]) throws -> (String, String, String) {
        var mine: String?  // this file's SHA-256, read only when some exported file has its size
        for (ssdPath, known) in onSSD[size] ?? [] {
            // The copy must still be there (DB entries outlive deleted files), or "safe to delete" would be a lie.
            guard ssdRoot != nil, statOf(ssdPath)?.size == size else { continue }
            let sha = try known ?? digest(ssdPath)  // exported before the fingerprint was kept: compare with the copy itself
            if mine == nil { mine = try digest(path) }
            if mine == sha { return ("on_ssd", C.fill(text["on_ssd"]!, ["name": C.basename(ssdPath)]), ssdPath) }
        }
        var cands = names[key(name)] ?? []
        let ext = fileExt(name).lowercased()
        if rawExtensions.contains(ext) { cands += (rawByBase[key(C.splitExt(name).base)] ?? []).map { Known(name: $0.name, size: $0.size, exported: false, ssdPath: nil, duration: nil) } }
        for c in cands where !c.exported && c.size == size { return ("in_icloud", C.fill(text["in_icloud"]!, ["name": c.name]), "") }
        for c in cands where c.exported && c.size == size { return ("probably", C.fill(text["probably_content"]!, ["name": c.name]), c.ssdPath ?? "") }
        // Same iPhone number but another extension or a very different size is another file (a Live Photo's HEIC vs its MOV).
        var proven: (String, String)?  // the first candidate shown to be another video; used only if none is left that could be the match
        for c in cands where fileExt(c.name).lowercased() == ext && Double(abs(c.size - size)) <= Double(c.size) * 0.1 {
            var detail = C.fill(text[c.exported ? "probably_ssd" : "probably_photos"]!, ["name": c.name, "a": C.humanSize(size), "b": C.humanSize(c.size)])
            if videoExtensions.contains(ext) {
                // Reused iPhone numbers: a different length or recording time proves it's another video.
                let (dur, made) = movInfo(path)
                let (otherDur, otherMade) = c.exported ? movInfo(c.ssdPath ?? "") : (c.duration, nil)
                let other = c.exported ? c.ssdPath ?? "" : ""
                if let dur, dur != 0, let otherDur, otherDur != 0, abs(dur - otherDur) > 1 {
                    proven = proven ?? (C.fill(text["other_video_length"]!, ["a": C.humanDuration(dur), "b": C.humanDuration(otherDur)]), other)
                    continue
                }
                if let made, made != 0, let otherMade, otherMade != 0, abs(made - otherMade) > 120 {
                    let fmt = { (t: Double) in C.format(Date(timeIntervalSince1970: t), "yyyy-MM-dd HH:mm", utc: true) }
                    proven = proven ?? (C.fill(text["other_video_date"]!, ["a": fmt(made), "b": fmt(otherMade)]), other)
                    continue
                }
                if let dur, dur != 0, let otherDur, otherDur != 0 { detail += C.fill(text["same_duration"]!, ["d": C.humanDuration(dur)]) }
            }
            return ("probably", detail, c.exported ? c.ssdPath ?? "" : "")
        }
        let p = proven ?? (text[cands.isEmpty ? "nowhere" : "nowhere_name"]!, "")
        return ("nowhere", p.0, p.1)
    }

    /// (duration in seconds, creation time as a Unix timestamp) from a QuickTime/MP4 mvhd atom; either is nil when unknown.
    /// Never throws: anything odd means unknown, and unknown keeps the file.
    static func movInfo(_ path: String) -> (Double?, Double?) {
        guard let h = FileHandle(forReadingAtPath: path) else { return (nil, nil) }
        defer { try? h.close() }
        func read(_ at: UInt64, _ n: Int) -> Data? { try? h.seek(toOffset: at); let d = try? h.read(upToCount: n); return d?.count == n ? d : nil }
        func be(_ d: Data) -> UInt64 { d.reduce(0) { $0 << 8 | UInt64($1) } }
        // The first atom `name` between start and end: (offset after its header, end). Atom = 4-byte size + 4-char type.
        func find(_ start: UInt64, _ end: UInt64, _ name: String) -> (UInt64, UInt64)? {
            var start = start
            while start + 8 <= end {
                guard let head = read(start, 8) else { return nil }
                var size = be(head.prefix(4)), headSize: UInt64 = 8
                if size == 1 { guard let big = read(start + 8, 8) else { return nil }; size = be(big); headSize = 16 } else if size == 0 { size = end - start }
                if size < headSize { return nil }
                if String(decoding: head.suffix(4), as: UTF8.self) == name { return (start + headSize, min(start + size, end)) }
                start += size
            }
            return nil
        }
        guard let end = (try? h.seekToEnd()), let moov = find(0, end, "moov"), let mvhd = find(moov.0, moov.1, "mvhd"), let version = read(mvhd.0, 1) else { return (nil, nil) }
        let big = version[0] == 1
        guard let body = read(mvhd.0 + 4, big ? 28 : 16) else { return (nil, nil) }
        let created = be(body.prefix(big ? 8 : 4)), scale = be(body.dropFirst(big ? 16 : 8).prefix(4)), dur = be(body.suffix(big ? 8 : 4))
        return (scale != 0 && dur != 0 ? Double(dur) / Double(scale) : nil, created != 0 ? Double(created) - 2082844800 : nil)  // QuickTime counts from 1904
    }
}
