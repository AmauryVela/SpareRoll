import CryptoKit
import XCTest
@testable import PhotosTracker

/// The safety net for the Swift ports of the DB commands: every command runs twice on identical throwaway copies, once
/// through scripts/photos_tracker.py and once through `TrackerCommands`, and the DBs, the files on disk, the exit codes
/// and the status lines must agree. Nothing here touches the real DB: both sides use their own temp folder.
///
/// What the comparison ignores, on purpose: JSON layout and number spelling (it compares parsed values, so 3 and 3.0 are
/// the same), the three timestamp fields when the command set them (checked to be a recent local time instead), and the
/// text of a FAIL line caused by an OS error (the wording differs between Python and Foundation; the uuid must match).
final class TrackerParityTests: XCTestCase {
    private static let script = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("scripts/photos_tracker.py")

    /// One DB + its files. `@ROOT@` in the fixture becomes this side's root folder.
    private struct Side {
        let dir: URL
        var root: URL { dir.appendingPathComponent("root") }
        var db: URL { dir.appendingPathComponent("db.json") }
        var logs: URL { dir.appendingPathComponent("logs") }
    }

    private static let defaultFiles = ["Photos/a.mov", "Photos/a_live.mov", "Photos/b.jpg", "Photos/b.dng", "Photos/r.dng", "aside/a.mov", "Photos/t1.jpg", "Photos/t1_live.mov",
                                       "Photos/t2.jpg", "trash/2020-01-01/gone.jpg", "trash/2019-05-05/stray.jpg", "trash/2019-06-06/keep.jpg", "trash/notaday/x.jpg", "trash/2998-01-01/recent.jpg"]

    /// `files` (relative path to content) replaces the default files; `fixture` replaces the default DB.
    private func makeSide(_ tag: String, fixture: String? = nil, files: [String: Data]? = nil, prepare: ((Side) throws -> Void)? = nil) throws -> Side {
        let side = Side(dir: FileManager.default.temporaryDirectory.appendingPathComponent("TrackerParity-\(UUID().uuidString)-\(tag)"))
        addTeardownBlock { try? FileManager.default.removeItem(at: side.dir) }
        let fm = FileManager.default
        try fm.createDirectory(at: side.root.appendingPathComponent("Photos"), withIntermediateDirectories: true)
        try fm.createDirectory(at: side.root.appendingPathComponent("aside"), withIntermediateDirectories: true)
        for (name, data) in files ?? Dictionary(uniqueKeysWithValues: Self.defaultFiles.map { ($0, Data($0.utf8)) }) {  // content tells the files apart
            let url = side.root.appendingPathComponent(name)
            try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: url)
        }
        try Data((fixture ?? Self.fixture).replacingOccurrences(of: "@ROOT@", with: side.root.path).utf8).write(to: side.db)
        try prepare?(side)
        return side
    }

    private func python(_ args: [String], _ side: Side) throws -> (code: Int32, lines: [String]) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        p.arguments = ["python3", Self.script.path, args[0], "--lang", lang] + args.dropFirst()
        // verify and compare print results on stdout and progress on stderr: the app sees both in one pipe.
        p.environment = ProcessInfo.processInfo.environment.merging(["PHOTOS_TRACKER_DB": side.db.path, "PHOTOS_TRACKER_LOG_DIR": side.logs.path, "PYTHONUNBUFFERED": "1",
                                                                      "PYTHONPATH": try stubFolder().path]) { $1 }
        let err = Pipe()
        p.standardError = err
        p.standardOutput = err
        try p.run()
        let data = err.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return (p.terminationStatus, String(decoding: data, as: UTF8.self).components(separatedBy: "\n").filter { !$0.isEmpty })
    }

    private var lang = "en"

    /// A stand-in for osxphotos (not installed here): the Photos library is the DB's items that are still in Photos, which is
    /// what the Swift verify uses until the PhotoKit scan exists.
    private func stubFolder() throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("TrackerParityStub")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try Data("""
        import json, os, sys, types
        sys.modules["osxphotos.utils"] = types.SimpleNamespace(get_system_library_path=lambda: "/stub.photoslibrary", get_last_library_path=lambda: None)
        class _Date:
            def __init__(self, v): self.v = v
            def isoformat(self): return self.v
        class _Photo:
            def __init__(self, e):
                self.uuid, self.original_filename, self.original_filesize = e["uuid"], e["filename"], e.get("size_bytes") or 0
                self.ismovie, self.shared, self.albums = e.get("type") == "video", bool(e.get("shared")), e.get("albums") or []
                self.date = _Date(e["date"]) if e.get("date") else None
        class PhotosDB:
            def __init__(self, dbfile=None): pass
            def photos(self):
                db = json.load(open(os.environ["PHOTOS_TRACKER_DB"]))
                return [_Photo(db[k]) for k in sorted(db) if db[k].get("in_library") is not False and not db[k].get("trashed_in_photos")]
        """.utf8).write(to: dir.appendingPathComponent("osxphotos.py"))
        return dir
    }

    override func setUpWithError() throws {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        p.arguments = ["python3", "-c", "import json"]
        try XCTSkipUnless((try? p.run()) != nil && { p.waitUntilExit(); return p.terminationStatus == 0 }(), "python3 isn't available")
        try XCTSkipUnless(FileManager.default.fileExists(atPath: Self.script.path), "scripts/photos_tracker.py not found")
    }

    /// Runs `args` ("@ROOT@" is replaced per side) through both and checks everything agrees. `batch` is the JSON file's
    /// text for the `@BATCH@` argument. Returns the two exit codes' shared value and the Swift lines.
    @discardableResult
    private func assertParity(_ args: [String], batch: String? = nil, lang: String = "en", fixture: String? = nil, files: [String: Data]? = nil,
                              prepare: ((Side) throws -> Void)? = nil, partial: Bool = false, file: StaticString = #filePath, line: UInt = #line) throws -> (code: Int32, lines: [String]) {
        self.lang = lang
        let py = try makeSide("py", fixture: fixture, files: files, prepare: prepare), sw = try makeSide("sw", fixture: fixture, files: files, prepare: prepare)
        func resolve(_ a: String, _ side: Side) -> String { a.replacingOccurrences(of: "@ROOT@", with: side.root.path).replacingOccurrences(of: "@BATCH@", with: side.dir.appendingPathComponent("batch.json").path) }
        if let batch { for s in [py, sw] { try Data(batch.replacingOccurrences(of: "@ROOT@", with: s.root.path).utf8).write(to: s.dir.appendingPathComponent("batch.json")) } }
        let before = try Data(contentsOf: py.db)

        let a = try python(args.map { resolve($0, py) }, py)
        let b = try XCTUnwrap(TrackerCommands.run(args.map { resolve($0, sw) }, dbURL: sw.db, lang: lang, logDir: sw.logs), "not a ported command", file: file, line: line)

        XCTAssertEqual(a.code == 0, b.code == 0, "exit codes: python \(a.code), swift \(b.code); \(a.lines) vs \(b.lines)", file: file, line: line)
        XCTAssertEqual(normalize(a.lines, py), normalize(b.lines, sw), "status lines", file: file, line: line)
        XCTAssertEqual(try normalizedDB(py, before: before), try normalizedDB(sw, before: before), "DB", file: file, line: line)
        XCTAssertEqual(try tree(py), try tree(sw), "files on disk", file: file, line: line)
        XCTAssertEqual(try reports(py), try reports(sw), "report files", file: file, line: line)
        if a.code != 0, !partial {  // a refusal must not touch the DB at all (a failure halfway saves what moved: `partial`)
            XCTAssertEqual(try Data(contentsOf: py.db), before, file: file, line: line)
            XCTAssertEqual(try Data(contentsOf: sw.db), Data(String(decoding: before, as: UTF8.self).replacingOccurrences(of: py.root.path, with: sw.root.path).utf8), file: file, line: line)
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: sw.db.path + ".tmp"), "temp file left behind", file: file, line: line)
        return b
    }

    // MARK: normalization

    private func normalize(_ lines: [String], _ side: Side) -> [String] {
        lines.map { l in
            // The report file name carries the time; the folder it is in belongs to the side.
            let l = l.replacingOccurrences(of: side.root.path, with: "<ROOT>").replacingOccurrences(of: side.dir.path, with: "<DIR>")
                .replacingOccurrences(of: "-\\d{4}-\\d{2}-\\d{2}-\\d{4,6}\\.txt", with: "-<TS>.txt", options: .regularExpression)
            var f = l.components(separatedBy: "\t")
            if f.count == 3, f[0] == "FAIL", !f[2].hasPrefix("UUID ") { f[2] = "<os error>" }
            if l.hasPrefix("Couldn't save the database, folder put back") { return "<save failed, folder put back>" }
            return f.joined(separator: "\t")
        }
    }

    private func parse(_ url: URL) throws -> [String: [String: Any]] {
        try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: [String: Any]])
    }

    /// The DB as canonical text: root folder masked, and each timestamp the command just set replaced by "<NOW>".
    private func normalizedDB(_ side: Side, before: Data) throws -> String {
        let old = try XCTUnwrap(JSONSerialization.jsonObject(with: before) as? [String: [String: Any]])
        let oldRoot = "@ROOT@"
        func mask(_ v: Any) -> Any {
            switch v {
            case let s as String: return s.replacingOccurrences(of: side.root.path, with: oldRoot)
            case let a as [Any]: return a.map(mask)
            case let d as [String: Any]: return d.mapValues(mask)
            default: return v
            }
        }
        var db = try parse(side.db)
        let fmt = DateFormatter()
        fmt.locale = Locale(identifier: "en_US_POSIX")
        fmt.dateFormat = "yyyy-MM-dd'T'HH:mm:ss"
        for (uuid, var e) in db {
            for key in ["exported_at", "first_seen", "last_seen", "trashed_at", "to_delete_at"] {
                guard let s = e[key] as? String, s != old[uuid]?[key] as? String else { continue }
                // A value the command wrote: a local time from the last few minutes.
                let date = try XCTUnwrap(fmt.date(from: s), "\(uuid).\(key) = \(s) isn't a local ISO time")
                XCTAssertLessThan(abs(date.timeIntervalSinceNow), 300, "\(uuid).\(key)")
                e[key] = "<NOW>"
            }
            db[uuid] = e
        }
        let data = try JSONSerialization.data(withJSONObject: mask(db), options: [.sortedKeys, .withoutEscapingSlashes])
        return String(decoding: data, as: UTF8.self)
    }

    /// Every file under the side's root: relative path and content.
    private func tree(_ side: Side) throws -> [String: String] {
        let fm = FileManager.default
        var out: [String: String] = [:]
        let base = side.root.resolvingSymlinksInPath().path  // the enumerator reports /private/var for /var
        for case let url as URL in fm.enumerator(at: side.root, includingPropertiesForKeys: [.isRegularFileKey])! {
            guard (try url.resourceValues(forKeys: [.isRegularFileKey])).isRegularFile == true else { continue }
            out[String(url.resolvingSymlinksInPath().path.dropFirst(base.count))] = String(decoding: (try? Data(contentsOf: url)) ?? Data("<unreadable>".utf8), as: UTF8.self)
        }
        return out
    }

    /// The report files verify and compare-folder leave in the log folder: contents only, the names carry the time.
    private func reports(_ side: Side) throws -> [String] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: side.logs.path)) ?? []
        return try names.sorted().map { try String(contentsOf: side.logs.appendingPathComponent($0), encoding: .utf8).replacingOccurrences(of: side.root.path, with: "<ROOT>") }
    }

    // MARK: the commands

    func testMarkExportedBatch() throws {
        let r = try assertParity(["mark-exported-batch", "@BATCH@"], batch: """
        [{"uuid":"U-PEND","path":"@ROOT@/Photos/p.jpg","sha256":"pp"},
         {"uuid":"U-MOV","path":"@ROOT@/Photos/a2.mov","sha256":"a2","video_path":"@ROOT@/Photos/a2_live.mov"},
         {"uuid":"U-PAIR","path":"@ROOT@/Photos/b.jpg","raw_path":"@ROOT@/Photos/b.dng","raw_sha256":"rb2"},
         {"uuid":"NOPE","path":"/x"},
         {"uuid":"U-RAWONLY","path":null,"sha256":""}]
        """)
        XCTAssertEqual(r.lines.last, "Marked 4 of 5")
    }

    func testMarkExportedBatchWithNothingMarkedSavesNothing() throws {
        try assertParity(["mark-exported-batch", "@BATCH@"], batch: #"[{"uuid":"NOPE"},{"uuid":"ALSO-NOPE","path":"/x"}]"#)
    }

    func testMarkReplacedBatch() throws {
        try assertParity(["mark-replaced-batch", "@BATCH@"], batch: """
        [{"uuid":"U-PAIR","new":"N1","path":"@ROOT@/Photos/b.jpg","sha256":"nb"},
         {"uuid":"U-RAWONLY","new":"N2","size":1234},
         {"uuid":"U-RAWNOBK","new":"N3","size":5},
         {"uuid":"U-MID","new":"N4","path":"@ROOT@/Photos/b.jpg","sha256":"x"},
         {"uuid":"NOPE","new":"N5","path":"@ROOT@/Photos/b.jpg"},
         {"uuid":"U-MOV","new":"N6","path":"@ROOT@/Photos/missing.jpg"},
         {"uuid":"U-PEND","new":"N7","size":0},
         {"uuid":"U-RAWREDO","new":"N9","size":99},
         {"uuid":"U-ORPHAN","new":"N8","path":"@ROOT@/Photos/b.jpg","sha256":"o"},
         {"uuid":"U-OLD","path":"@ROOT@/Photos/b.jpg"}]
        """)
    }

    func testMarkReplacedBatchRefusedEntriesSaveNothing() throws {
        try assertParity(["mark-replaced-batch", "@BATCH@"], batch: #"[{"uuid":"U-RAWNOBK","new":"N3","size":5},{"uuid":"NOPE","new":"N5","size":1}]"#)
    }

    func testKeepRaw() throws {
        let r = try assertParity(["keep-raw", "U-PAIR", "U-PEND"])
        XCTAssertEqual(r.lines, ["Kept 2 as RAW + JPEG."])
    }

    func testKeepRawUnknownItemRefusesAll() throws {
        let r = try assertParity(["keep-raw", "U-PAIR", "NOPE"])
        XCTAssertNotEqual(r.code, 0)
    }

    func testUnmarkExportedSetsFilesAsideAndNeverOverwrites() throws {
        let r = try assertParity(["unmark-exported", "U-MOV", "U-PAIR", "U-RAWONLY", "U-NFD", "--set-aside", "@ROOT@/aside"])
        XCTAssertEqual(r.code, 0)
        XCTAssertTrue(r.lines.contains { $0.contains("/aside/a (1).mov") }, "the old a.mov in the folder must stay: \(r.lines)")
    }

    func testUnmarkExportedWithoutSetAsideLeavesFiles() throws {
        try assertParity(["unmark-exported", "U-MOV", "U-PAIR"])
    }

    func testUnmarkExportedUnknownItemMovesNothing() throws {
        let r = try assertParity(["unmark-exported", "U-MOV", "NOPE", "--set-aside", "@ROOT@/aside"])
        XCTAssertNotEqual(r.code, 0)
    }

    /// Locks a file so renaming it fails mid-run (a failed rename after the first items moved, like a dropped share).
    private func lock(_ names: [String]) -> (Side) throws -> Void {
        { side in
            for n in names {
                let url = side.root.appendingPathComponent(n)
                try FileManager.default.setAttributes([.immutable: true], ofItemAtPath: url.path)
                self.addTeardownBlock { try? FileManager.default.setAttributes([.immutable: false], ofItemAtPath: url.path) }
            }
        }
    }

    func testTrashSSDFailureHalfwayRecordsWhatMoved() throws {
        var dbs: [URL] = []
        let locker = lock(["Photos/t2.jpg"])
        let r = try assertParity(["trash-ssd", "U-TRASH1", "U-TRASH2", "--trash", "@ROOT@/trash"], prepare: { dbs.append($0.db); try locker($0) }, partial: true)
        XCTAssertNotEqual(r.code, 0)
        for db in dbs {  // exactly the moved item is recorded, with both its files
            let items = try parse(db)
            XCTAssertEqual((items["U-TRASH1"]?["trash_files"] as? [[String]])?.count, 2)
            XCTAssertNil(items["U-TRASH2"]?["trashed_at"])
        }
        XCTAssertTrue(r.lines.last?.contains("1 of 2 items were moved and recorded") == true, "\(r.lines)")
        XCTAssertTrue(r.lines.contains { $0.contains("/t1.jpg") }, "\(r.lines)")
        XCTAssertFalse(r.lines.contains { $0.contains("Moved 2 items") })
    }

    func testTrashSSDRefusesUnwritableFolderBeforeMovingAnything() throws {
        let r = try assertParity(["trash-ssd", "U-TRASH1", "--trash", "@ROOT@/trash"], prepare: { side in
            let day = side.root.appendingPathComponent("trash/\(TrackerCommands.format(.now, "yyyy-MM-dd"))")
            try FileManager.default.createDirectory(at: day, withIntermediateDirectories: true)
            try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: day.path)
            self.addTeardownBlock { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: day.path) }
        })
        XCTAssertNotEqual(r.code, 0)
        XCTAssertTrue(r.lines.last?.contains("nothing was moved") == true, "\(r.lines)")
    }

    func testUnmarkExportedFailureHalfwayRecordsWhatMovedAndPutsBackTheRest() throws {
        // U-PAIR's JPEG moves, its RAW can't: the JPEG goes back, only U-MOV is unmarked.
        let r = try assertParity(["unmark-exported", "U-MOV", "U-PAIR", "--set-aside", "@ROOT@/aside"], prepare: lock(["Photos/b.dng"]), partial: true)
        XCTAssertNotEqual(r.code, 0)
        XCTAssertTrue(r.lines.last?.contains("1 of 2 items were moved and recorded") == true, "\(r.lines)")
    }

    func testMoveAsideKeepsAFileThatCouldNotBePutBack() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("MoveAside-\(UUID().uuidString)")
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let src = ["a.jpg", "b.jpg"].map { dir.appendingPathComponent($0).path }
        for f in src { try Data("x".utf8).write(to: URL(fileURLWithPath: f)) }
        let trash = dir.appendingPathComponent("t").path
        // a.jpg moves, b.jpg fails, and the put-back of a.jpg fails too.
        let r = try TrackerCommands.moveAside(src, into: trash, key: "trashed", "en", TrackerCommands.Output(nil)) { from, to in
            if from == src[1] || from.hasPrefix(trash) { errno = EIO; return -1 }
            return rename(from, to)
        }
        XCTAssertNotNil(r.error)
        XCTAssertEqual(r.moved.map { $0[0] }, [src[0]])
        XCTAssertTrue(FileManager.default.fileExists(atPath: r.moved[0][1]))
    }

    func testForget() throws {
        let r = try assertParity(["forget", "U-GONE"])
        XCTAssertEqual(r.lines, ["Removed 1 items from the list."])
    }

    func testForgetRefusesWhatIsStillSomewhere() throws {
        for ids in [["U-GONE2"], ["U-PEND"], ["U-ZERO"], ["U-GONE", "NOPE"], ["U-GONE", "U-GONE2"]] {
            XCTAssertNotEqual(try assertParity(["forget"] + ids).code, 0, "\(ids)")
        }
    }

    func testStatusLinesInSpanish() throws {
        try assertParity(["keep-raw", "U-PAIR"], lang: "es")
        try assertParity(["forget", "U-GONE"], lang: "es")
        try assertParity(["relink", "@ROOT@/Photos", "@ROOT@/Moved"], lang: "es")
    }

    func testRelink() throws {
        let r = try assertParity(["relink", "@ROOT@/Photos", "@ROOT@/Moved"])
        XCTAssertEqual(r.code, 0)
    }

    func testRelinkIgnoresTrailingSlashes() throws {
        try assertParity(["relink", "@ROOT@/Photos///", "@ROOT@/Moved/"])
    }

    /// "Photos2" is not inside "Photos", and a path in the other Unicode form of "é" is not the same path. Swift only: macOS
    /// rewrites a Process argument to the decomposed form, so the script can't be given the composed one.
    func testRelinkMatchesExactBytes() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("TrackerRelink-\(UUID().uuidString).json")
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        var db = TrackerDB(url: url, items: ["A": ["p": "/x/Cafe\u{301}/1.jpg"], "B": ["p": "/x/Caf\u{e9}/2.jpg"], "C": ["p": "/x/Cafe\u{301}2/3.jpg"]])
        try db.save()
        XCTAssertEqual(TrackerCommands.run(["relink", "/x/Caf\u{e9}", "/y"], dbURL: url, lang: "en")?.lines, ["Backup disk changed: 1 paths updated."])
        db = try TrackerDB.load(url)
        XCTAssertEqual(db.items["B"]?["p"] as? String, "/y/2.jpg")
        XCTAssertEqual(db.items["A"]?["p"] as? String, "/x/Cafe\u{301}/1.jpg")
        XCTAssertEqual(db.items["C"]?["p"] as? String, "/x/Cafe\u{301}2/3.jpg")
    }

    func testRelinkRefusesNestedFolders() throws {
        for (old, new) in [("@ROOT@/Photos", "@ROOT@/Photos/sub"), ("@ROOT@/Photos/sub", "@ROOT@/Photos"), ("@ROOT@/Photos", "@ROOT@/Photos/")] {
            XCTAssertNotEqual(try assertParity(["relink", old, new]).code, 0, "\(old) -> \(new)")
        }
    }

    // MARK: the rest of the DB commands

    func testMarkExportedSingle() throws {
        let r = try assertParity(["mark-exported", "U-PEND", "--path", "@ROOT@/Photos/p.jpg", "--sha256=pp", "--video-path", "@ROOT@/Photos/p.mov",
                                  "--video-sha256", "pv", "--raw-path", "@ROOT@/Photos/p.dng"])
        XCTAssertEqual(r.lines, ["Marked p.JPG (U-PEND) as exported."])
        try assertParity(["mark-exported", "NOPE"])
        try assertParity(["mark-exported", "U-PEND", "--path", "@ROOT@/x"], lang: "es")
    }

    func testMarkReplacedSingle() throws {
        try assertParity(["mark-replaced", "U-PAIR", "N1", "--path", "@ROOT@/Photos/b.jpg", "--sha256", "nb"])
        try assertParity(["mark-replaced", "NOPE", "N1", "--path", "@ROOT@/Photos/b.jpg", "--sha256", "nb"])
        try assertParity(["mark-replaced", "U-RAWNOBK", "N1", "--path", "@ROOT@/Photos/b.jpg", "--sha256", "nb"])
    }

    func testMarkToDelete() throws {
        let r = try assertParity(["mark-to-delete", "@BATCH@"], batch: #"[{"uuid":"U-PEND"},{"uuid":"U-MOV","path":"@ROOT@/Photos/z.mov"},{"uuid":"U-PAIR","path":""}]"#)
        XCTAssertEqual(r.lines, ["Flagged 2, re-pointed 1"])
        XCTAssertNotEqual(try assertParity(["mark-to-delete", "@BATCH@"], batch: #"[{"uuid":"U-PEND"},{"uuid":"NOPE"}]"#).code, 0, "one unknown item refuses all")
    }

    func testTrashSSDMovesIntoTodaysFolderAndNeverOverwrites() throws {
        let day = TrackerCommands.format(.now, "yyyy-MM-dd")
        let r = try assertParity(["trash-ssd", "U-TRASH1", "U-TRASH2", "--trash", "@ROOT@/trash"], prepare: { side in
            let taken = side.root.appendingPathComponent("trash/\(day)")
            try FileManager.default.createDirectory(at: taken, withIntermediateDirectories: true)
            try Data("taken".utf8).write(to: taken.appendingPathComponent("t1.jpg"))
        })
        XCTAssertEqual(r.code, 0)
        XCTAssertTrue(r.lines.contains { $0.contains("/\(day)/t1 (1).jpg") }, "\(r.lines)")
        try assertParity(["trash-ssd", "U-TRASH1", "--trash", "@ROOT@/trash"], lang: "es")
    }

    func testTrashSSDRefusals() throws {
        for ids in [["U-PEND"], ["U-MOV"], ["U-TRASHED"], ["U-TRASHMISS"], ["U-TRASHREP"], ["U-TRASH1", "NOPE"], ["U-PAIR"]] {
            XCTAssertNotEqual(try assertParity(["trash-ssd"] + ids + ["--trash", "@ROOT@/trash"]).code, 0, "\(ids)")
        }
    }

    func testRestoreSSD() throws {
        let r = try assertParity(["restore-ssd", "U-TRASHED", "U-TRASHED3"])
        XCTAssertEqual(r.code, 0, "\(r.lines)")
        try assertParity(["restore-ssd", "U-TRASHED"], lang: "es")
        for ids in [["U-TRASHED", "U-PEND"], ["U-TRASHOUT"], ["U-TRASHNEW"]] {  // not trashed; the original place is taken; the trashed file is gone
            XCTAssertNotEqual(try assertParity(["restore-ssd"] + ids).code, 0, "\(ids)")
        }
    }

    func testPurgeTrashDeletesOldEntriesAndStrayDayFolders() throws {
        let r = try assertParity(["purge-trash", "--trash", "@ROOT@/trash", "--days", "30"])
        XCTAssertEqual(r.code, 0, "\(r.lines)")
        XCTAssertTrue(r.lines.contains("Deleted gone.JPG") && r.lines.contains { $0.hasPrefix("Skipped o.JPG") }, "\(r.lines)")
        try assertParity(["purge-trash", "--trash", "@ROOT@/trash", "--days", "0"], lang: "es")
        XCTAssertNotEqual(try assertParity(["purge-trash", "--trash", "@ROOT@/nothing", "--days", "1"]).code, 0)
    }

    func testMoveFolderRenamesAndRewritesPaths() throws {
        let r = try assertParity(["move-folder", "@ROOT@/Photos/", "@ROOT@/Photos-new/"])
        XCTAssertEqual(r.code, 0, "\(r.lines)")
        XCTAssertTrue(r.lines.last?.hasPrefix("Renamed Photos to Photos-new: ") == true)
        try assertParity(["move-folder", "@ROOT@/Photos", "@ROOT@/Photos-new"], lang: "es")
    }

    func testMoveFolderRefusals() throws {
        for (old, new) in [("@ROOT@/nope", "@ROOT@/x"), ("@ROOT@/Photos", "@ROOT@/aside"), ("@ROOT@/Photos", "@ROOT@/Photos/sub"), ("@ROOT@/Photos/sub", "@ROOT@/Photos"),
                           ("@ROOT@/Photos", "@ROOT@/missing/x"), ("@ROOT@/Photos/a.mov", "@ROOT@/z")] {
            XCTAssertNotEqual(try assertParity(["move-folder", old, new]).code, 0, "\(old) -> \(new)")
        }
    }

    /// The folder is put back when the DB can't be written (here: its folder is read-only).
    func testMoveFolderPutsTheFolderBackWhenTheSaveFails() throws {
        let r = try assertParity(["move-folder", "@ROOT@/Photos", "@ROOT@/Moved"], prepare: { side in
            chmod(side.dir.path, 0o555)
            self.addTeardownBlock { chmod(side.dir.path, 0o755) }
        })
        XCTAssertNotEqual(r.code, 0)
        XCTAssertTrue(r.lines.last?.hasPrefix("Couldn't save the database, folder put back") == true, "\(r.lines)")
    }

    /// The status lines and the problem texts are copied tables: they must be the script's, word for word.
    func testTextTablesMatchTheScript() throws {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        p.arguments = ["python3", "-c", "import json, sys; sys.path.insert(0, sys.argv[1]); import photos_tracker as t; print(json.dumps([t.MSG, t.VERIFY_TEXT]))", Self.script.deletingLastPathComponent().path]
        p.environment = ProcessInfo.processInfo.environment.merging(["PHOTOS_TRACKER_DB": FileManager.default.temporaryDirectory.appendingPathComponent("none.json").path]) { $1 }
        let out = Pipe()
        p.standardOutput = out
        try p.run()
        let data = out.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        let tables = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [[String: [String: String]]])
        for lang in ["en", "es"] {
            for (key, text) in TrackerCommands.messages[lang]! { XCTAssertEqual(tables[0][lang]?[key], text, "MSG \(lang).\(key)") }
            XCTAssertEqual(TrackerVerify.texts[lang], tables[1][lang], "VERIFY_TEXT \(lang)")
        }
    }

    // MARK: verify and compare-folder

    private static let t0 = Date(timeIntervalSince1970: 1_600_000_000)  // the moment every file in these worlds was last changed

    private static func sha(_ s: String) -> String { SHA256.hash(data: Data(s.utf8)).map { String(format: "%02x", $0) }.joined() }

    /// A folder of files and a DB that describes them. Each helper call adds a file and an item that is right about it; the
    /// `extra` fields then break one thing at a time.
    private struct World {
        var files: [String: Data] = [:]
        var items: [String: [String: Any]] = [:]
        mutating func add(_ id: String, _ file: String, content: String? = nil, _ extra: [String: Any] = [:]) {
            let text = content ?? file
            files[file] = Data(text.utf8)
            let name = (file as NSString).lastPathComponent
            var e: [String: Any] = ["uuid": id, "filename": name, "type": "photo", "size_bytes": text.utf8.count, "in_library": true, "exported": true,
                                    "exported_path": "@ROOT@/" + file, "sha256": TrackerParityTests.sha(text),
                                    "date": TrackerParityTests.naive(TrackerParityTests.t0)]
            e.merge(extra) { $1 }
            items[id] = e
        }
        var json: String { String(decoding: try! JSONSerialization.data(withJSONObject: items, options: [.sortedKeys, .withoutEscapingSlashes]), as: UTF8.self) }
    }

    private static func naive(_ d: Date) -> String { TrackerCommands.format(d, "yyyy-MM-dd'T'HH:mm:ss") }

    /// Sets every file's modification time to t0 (what the items' dates say), then applies `after`.
    private func world(_ w: World, after: ((Side) throws -> Void)? = nil) -> (fixture: String, files: [String: Data], prepare: (Side) throws -> Void) {
        (w.json, w.files, { side in
            for case let url as URL in FileManager.default.enumerator(at: side.root, includingPropertiesForKeys: nil)! {
                try FileManager.default.setAttributes([.modificationDate: Self.t0], ofItemAtPath: url.path)
            }
            try after?(side)
        })
    }

    private func lock(_ path: String) {
        chmod(path, 0)
        addTeardownBlock { chmod(path, 0o755) }
    }

    private func verifyWorld() -> World {
        var w = World()
        let later = Self.naive(Self.t0.addingTimeInterval(86_400))
        w.add("V01", "Photos/ok.jpg")
        w.add("V02", "Photos/size.jpg", ["size_bytes": 99])
        w.add("V03", "Photos/wrongname.jpg", ["filename": "other.jpg"])
        w.add("V04", "Photos/d (1).jpg", ["filename": "d.jpg"])
        w.add("V05", "Photos/date.jpg", ["date": later])
        w.add("V06", "Photos/hash.jpg", ["sha256": String(repeating: "0", count: 64)])
        w.add("V07", "Photos/nohash.jpg", ["sha256": NSNull()])
        w.items["V08"] = ["uuid": "V08", "filename": "missing.jpg", "in_library": true, "exported": true, "exported_path": "@ROOT@/Photos/missing.jpg", "sha256": "x", "size_bytes": 3]
        w.items["V09"] = ["uuid": "V09", "filename": "td1.jpg", "in_library": true, "exported": true, "exported_path": "@ROOT@/Photos/td1.jpg", "to_delete": true, "albums": ["To Delete"]]
        w.items["V10"] = ["uuid": "V10", "filename": "td2.jpg", "in_library": false, "exported": true, "exported_path": "@ROOT@/Photos/td2.jpg", "to_delete": true]
        w.items["V11"] = ["uuid": "V11", "filename": "td3.jpg", "in_library": true, "exported": true, "exported_path": "@ROOT@/Photos/td3.jpg", "to_delete": true, "albums": ["Other"]]
        w.files["Photos/live.mov"] = Data("Photos/live.mov".utf8)
        w.add("V12", "Photos/live.heic", ["kinds": ["live_photo"], "live_video_path": "@ROOT@/Photos/live.mov", "live_video_size": 15, "live_video_sha256": Self.sha("Photos/live.mov")])
        w.add("V13", "Photos/livex.heic", ["kinds": ["live_photo"]])
        w.files["Photos/raw other.dng"] = Data("Photos/raw other.dng".utf8)
        w.add("V14", "Photos/rw.jpg", ["raw_path": "@ROOT@/Photos/raw other.dng", "raw_size": 1, "raw_sha256": "bad"])
        w.add("V15", "Photos/rep.jpg", ["replaced_by": "V16", "raw_path": "@ROOT@/Photos/rep.dng", "raw_sha256": Self.sha("Photos/rep.dng")])
        w.files["Photos/rep.dng"] = Data("Photos/rep.dng".utf8)
        w.add("V16", "Photos/rep.jpg", ["replaces": "V15", "exported_size": 14, "size_bytes": 5])
        w.add("V17", "Photos/dup.jpg")
        w.add("V18", "Photos/dup.jpg")
        w.add("V19", "Photos/same.jpg", content: "same")
        w.add("V20", "Photos/same (1).jpg", content: "same", ["filename": "same.jpg"])
        w.add("V21", "Away/x.jpg", ["exported_path": "/Volumes/NoSuchDisk-parity/x.jpg"])
        w.add("V22", "Away/y.jpg", ["exported_path": "/Volumes/NoSuchDisk-parity/y.jpg"])
        w.items["V23"] = ["uuid": "V23", "filename": "vid.mov", "type": "video", "in_library": true, "exported": false, "size_bytes": 1_500_000, "date": later]
        w.items["V24"] = ["uuid": "V24", "filename": "shared.mov", "type": "video", "in_library": true, "exported": false, "shared": true, "size_bytes": 5]
        w.items["V25"] = ["uuid": "V25", "filename": "gone.mov", "type": "video", "in_library": false, "exported": false, "size_bytes": 5]
        w.items["V26"] = ["uuid": "V26", "filename": "nodate.mov", "type": "video", "in_library": true, "exported": false, "size_bytes": 5]
        w.add("V27", "Photos/locked.jpg")
        w.add("V28", "Photos/Cafe\u{301}.jpg", ["filename": "Caf\u{e9}.jpg"])
        let utc = { (suffix: String) in TrackerCommands.format(Self.t0, "yyyy-MM-dd'T'HH:mm:ss", utc: true) + suffix }
        w.add("V29", "Photos/utc.jpg", ["date": utc("+00:00")])
        w.add("V31", "Photos/frac.jpg", ["date": utc(".250000+00:00")])
        w.add("V32", "Photos/trashed.jpg", ["trashed_at": "2020-01-01T00:00:00"])  // in the backup disk trash: not checked
        for f in ["Photos/orphan.jpg", "Videos/orph.mov", "Photos/.hidden.jpg", "Photos/x.mov.partial", "Photos/Live Photos/lp.mov", "Photos/sub/inner.jpg", "raws/r1.dng"] {
            w.files[f] = Data(f.utf8)
        }
        return w
    }

    func testVerify() throws {
        let w = world(verifyWorld()) { self.lock($0.root.appendingPathComponent("Photos/locked.jpg").path) }
        let r = try assertParity(["verify", "--root", "@ROOT@", "--scan", "@ROOT@/raws"], fixture: w.fixture, files: w.files, prepare: w.prepare)
        XCTAssertEqual(r.code, 0)
        let kinds = Set(r.lines.compactMap { l -> String? in let f = l.components(separatedBy: "\t"); return f.count == 4 ? f[1] : nil })
        let expected: Set = ["size", "name", "date", "hash", "no_hash", "missing_file", "to_delete", "missing_live_video", "duplicate", "same_content", "unreadable", "orphan", "missing_video"]
        XCTAssertTrue(expected.isSubset(of: kinds), "every kind of problem is covered: \(expected.subtracting(kinds)) missing")
        XCTAssertTrue(r.lines.contains { $0.hasPrefix("SKIPPED\t2 items are on NoSuchDisk-parity") }, "\(r.lines)")
        XCTAssertTrue(r.lines.last?.hasPrefix("Verify complete:") == true)
    }

    func testVerifyWithoutHashingAndInSpanish() throws {
        let w = world(verifyWorld())
        try assertParity(["verify", "--root", "@ROOT@", "--no-hash"], lang: "es", fixture: w.fixture, files: w.files, prepare: w.prepare)
    }

    func testVerifyOfAnEmptyBackupFolder() throws {
        var empty = World()
        empty.add("E1", "Photos/one.jpg")
        let w = world(empty)
        try assertParity(["verify", "--root", "@ROOT@/nowhere"], fixture: w.fixture, files: w.files, prepare: w.prepare)
    }

    /// A QuickTime file with just enough of a movie header for the length and creation time to be read.
    private func mov(seconds: UInt32, created: Date, version1: Bool = false, padding: Int) -> Data {
        func be(_ v: UInt64, _ n: Int) -> Data { Data((0..<n).map { UInt8(truncatingIfNeeded: v >> UInt64(8 * (n - 1 - $0))) }) }
        let unix = UInt64(created.timeIntervalSince1970) + 2_082_844_800
        let mvhd = version1 ? Data([1, 0, 0, 0]) + be(unix, 8) + be(unix, 8) + be(1, 4) + be(UInt64(seconds), 8) : Data([0, 0, 0, 0]) + be(unix, 4) + be(unix, 4) + be(1, 4) + be(UInt64(seconds), 4)
        let atom = be(UInt64(8 + mvhd.count), 4) + Data("mvhd".utf8) + mvhd
        return be(UInt64(8 + atom.count), 4) + Data("moov".utf8) + atom + Data(repeating: 7, count: padding)
    }

    private func compareWorld() -> World {
        var w = World()
        let day = TrackerParityTests.t0.addingTimeInterval(86_400)
        func video(_ id: String, _ file: String, ssd: Data, drive: Data, _ extra: [String: Any] = [:]) {
            w.files[file] = ssd
            w.files["old/" + file.components(separatedBy: "/").last!] = drive
            w.items[id] = ["uuid": id, "filename": file.components(separatedBy: "/").last!, "type": "video", "in_library": true, "exported": true, "exported_path": "@ROOT@/" + file,
                           "size_bytes": ssd.count, "sha256": "not-the-drive-copy"].merging(extra) { $1 }
        }
        w.add("C01", "Photos/a.jpg", content: "A-content")
        w.files["old/a.jpg"] = Data("A-content".utf8)
        w.items["C02"] = ["uuid": "C02", "filename": "b.jpg", "in_library": true, "exported": false, "size_bytes": 6]
        w.files["old/b.jpg"] = Data("b-data".utf8)
        w.add("C03", "Photos/c.jpg", content: "C1234")
        w.files["old/c.jpg"] = Data("C9999".utf8)
        w.add("C04", "Photos/d.jpg", content: String(repeating: "d", count: 100))
        w.files["old/d.jpg"] = Data(String(repeating: "e", count: 105).utf8)
        w.items["C05"] = ["uuid": "C05", "filename": "d2.jpg", "in_library": true, "exported": false, "size_bytes": 100]
        w.files["old/d2.jpg"] = Data(String(repeating: "e", count: 105).utf8)
        video("C06", "Videos/v1.mov", ssd: mov(seconds: 10, created: day, padding: 900), drive: mov(seconds: 20, created: day, padding: 910))
        video("C07", "Videos/v2.mov", ssd: mov(seconds: 10, created: day, padding: 900), drive: mov(seconds: 10, created: day.addingTimeInterval(-86_400 * 3), version1: true, padding: 900))
        video("C08", "Videos/v3.mov", ssd: mov(seconds: 10, created: day, padding: 900), drive: mov(seconds: 10, created: day, padding: 910))
        w.items["C09"] = ["uuid": "C09", "filename": "v4.mov", "type": "video", "in_library": true, "exported": false, "size_bytes": 940, "duration_seconds": 30.0]
        w.files["old/v4.mov"] = mov(seconds: 5, created: day, padding: 900)
        w.items["C10"] = ["uuid": "C10", "filename": "f.JPG", "in_library": true, "exported": false, "size_bytes": 1, "raw_size": 7]
        w.files["old/f.dng"] = Data("raw-dat".utf8)
        w.items["C11"] = ["uuid": "C11", "filename": "g.HEIC", "in_library": true, "exported": false, "size_bytes": 1, "live_video_size": 8]
        w.files["old/g.mov"] = Data("live-mov".utf8)
        w.files["old/h.jpg"] = Data("nobody".utf8)
        w.add("C12", "Photos/i.jpg", content: "tiny")
        w.files["old/i.jpg"] = Data(String(repeating: "i", count: 500).utf8)
        w.add("C13", "Photos/u.jpg", content: "u-same")  // the drive's copy is unreadable
        w.files["old/unread.jpg"] = Data("u-same".utf8)
        w.add("C14", "Photos/gone.jpg", content: "gone-0")
        w.files["old/gone.jpg"] = Data("gone-0".utf8)
        w.items["C15"] = ["uuid": "C15", "filename": "Caf\u{e9}.jpg", "in_library": true, "exported": false, "size_bytes": 4]
        w.files["old/Cafe\u{301}.jpg"] = Data("cafe".utf8)
        for f in ["old/.hidden.jpg", "old/readme.txt", "old/.Trash/x.jpg", "old/sub/deep.jpg", "old/locked/inside.jpg"] { w.files[f] = Data(f.utf8) }
        return w
    }

    private func compareWorldPrepared() -> (fixture: String, files: [String: Data], prepare: (Side) throws -> Void) {
        world(compareWorld()) { side in
            try FileManager.default.removeItem(at: side.root.appendingPathComponent("Photos/gone.jpg"))  // DB entries outlive deleted files
            try FileManager.default.createSymbolicLink(at: side.root.appendingPathComponent("old/link"), withDestinationURL: side.root.appendingPathComponent("Photos"))
            self.lock(side.root.appendingPathComponent("old/unread.jpg").path)
            self.lock(side.root.appendingPathComponent("old/locked").path)
        }
    }

    func testCompareFolder() throws {
        let w = compareWorldPrepared()
        let r = try assertParity(["compare-folder", "@ROOT@/old", "--root", "@ROOT@"], fixture: w.fixture, files: w.files, prepare: w.prepare)
        XCTAssertEqual(r.code, 0, "\(r.lines)")
        let groups = Dictionary(grouping: r.lines.compactMap { l -> (String, String)? in let f = l.components(separatedBy: "\t"); return f.count == 6 ? (f[2], f[1]) : nil }, by: { ($0.0 as NSString).lastPathComponent })
        XCTAssertEqual(groups["a.jpg"]?.first?.1, "on_ssd")
        XCTAssertEqual(groups["b.jpg"]?.first?.1, "in_icloud")
        XCTAssertEqual(groups["c.jpg"]?.first?.1, "probably")
        XCTAssertEqual(groups["f.dng"]?.first?.1, "in_icloud")
        XCTAssertEqual(groups["g.mov"]?.first?.1, "in_icloud")
        XCTAssertEqual(groups["h.jpg"]?.first?.1, "nowhere")
        XCTAssertNil(groups["readme.txt"], "not a photo or video")
        XCTAssertNil(groups[".hidden.jpg"])
        XCTAssertEqual(groups["deep.jpg"]?.first?.1, "nowhere")
        XCTAssertTrue(r.lines.contains { $0.hasPrefix("RESULT\tnowhere") && $0.contains("another video has this name: recorded") }, "a different recording time: \(r.lines)")
        XCTAssertTrue(r.lines.contains { $0.hasPrefix("RESULT\tnowhere") && $0.contains("another video has this name: 0:20 vs 0:10") }, "a different length: \(r.lines)")
        XCTAssertTrue(r.lines.contains { $0.hasPrefix("RESULT\tprobably") && $0.hasSuffix(", 0:10 both\t") == false && $0.contains(", 0:10 both") }, "same length: \(r.lines)")
    }

    func testCompareFolderInSpanishAndWithTheBackupDiskAway() throws {
        let w = compareWorldPrepared()
        try assertParity(["compare-folder", "@ROOT@/old", "--root", "@ROOT@/not-plugged-in"], lang: "es", fixture: w.fixture, files: w.files, prepare: w.prepare)
    }

    func testCompareFolderRefusesAFileOrNothing() throws {
        XCTAssertNotEqual(try assertParity(["compare-folder", "@ROOT@/Photos/a.mov", "--root", "@ROOT@"]).code, 0)
        XCTAssertNotEqual(try assertParity(["compare-folder", "@ROOT@/nope"]).code, 0)
    }

    // MARK: fixture

    private static let fixture = #"""
    {
     "U-MOV": {"uuid":"U-MOV","filename":"a.MOV","type":"video","size_bytes":10,"duration_seconds":3.0,"date":"2020-01-02T03:04:05",
       "in_library":true,"hidden":false,"albums":["Trip é","x\/y"],"first_seen":"2020-01-01T00:00:00","last_seen":"2021-01-01T00:00:00",
       "exported":true,"exported_at":"2021-01-01T00:00:00","exported_path":"@ROOT@/Photos/a.mov","sha256":"aa",
       "live_video_path":"@ROOT@/Photos/a_live.mov","live_video_sha256":"al","to_delete":true,"to_delete_at":"2021-02-02T00:00:00",
       "extra":{"p":"@ROOT@/Photos/z","l":["@ROOT@/Photos","@ROOT@/Photos2/q",1,null,true,0.1]}},
     "U-PAIR": {"uuid":"U-PAIR","filename":"b.JPG","type":"photo","size_bytes":20,"ratio":0.1,"in_library":true,"kinds":["raw","raw_jpeg"],
       "first_seen":"2020-01-01T00:00:00","last_seen":"2021-01-01T00:00:00","exported":true,"exported_at":"2021-01-01T00:00:00",
       "exported_path":"@ROOT@/Photos/b.jpg","sha256":"bb","raw_path":"@ROOT@/Photos/b.dng","raw_sha256":"rb","replaced_by":"OLD-N","deleted_at":"x"},
     "U-RAWONLY": {"uuid":"U-RAWONLY","filename":"r.DNG","type":"photo","size_bytes":30,"in_library":true,"kinds":["raw"],"edited":true,
       "first_seen":"2020-01-01T00:00:00","last_seen":"2021-01-01T00:00:00","exported":true,"exported_at":"2021-01-01T00:00:00",
       "exported_path":"@ROOT@/Photos/r.dng","sha256":"rr","live_video_size":7},
     "U-RAWNOBK": {"uuid":"U-RAWNOBK","filename":"n.DNG","type":"photo","size_bytes":40,"in_library":true,"kinds":["raw"],
       "exported":false,"exported_at":null,"exported_path":null},
     "U-PEND": {"uuid":"U-PEND","filename":"p.JPG","type":"photo","size_bytes":50,"in_library":true,"kinds":[],"exported":false,
       "exported_at":null,"exported_path":null,"favorite":false,"albums":[]},
     "U-GONE": {"uuid":"U-GONE","filename":"g.JPG","type":"photo","size_bytes":60,"in_library":false,"deleted_at":"2021-03-03T00:00:00",
       "exported":false,"exported_at":null,"exported_path":null},
     "U-GONE2": {"uuid":"U-GONE2","filename":"g2.JPG","type":"photo","size_bytes":61,"in_library":false,"exported":true,
       "exported_path":"@ROOT@/Photos/b.jpg"},
     "U-ZERO": {"uuid":"U-ZERO","filename":"z.JPG","type":"photo","size_bytes":62,"in_library":0,"exported":false},
     "U-OLD": {"uuid":"U-OLD","filename":"o.JPG","type":"photo","size_bytes":70,"in_library":true,"kinds":["raw","raw_jpeg"],
       "exported":true,"exported_path":"@ROOT@/Photos/b.jpg","sha256":"oo","replaced_by":"U-MID"},
     "U-MID": {"uuid":"U-MID","filename":"o.JPG","type":"photo","size_bytes":71,"in_library":true,"kinds":[],"replaces":"U-OLD",
       "exported":true,"exported_path":"@ROOT@/Photos/b.jpg","sha256":"mm","raw_path":"@ROOT@/Photos/b.dng"},
     "U-RAWREDO": {"uuid":"U-RAWREDO","filename":"w.DNG","type":"photo","size_bytes":73,"in_library":true,"kinds":["raw"],"replaces":"U-OLD",
       "exported":true,"exported_path":"@ROOT@/Photos/r.dng","sha256":"ww"},
     "U-ORPHAN": {"uuid":"U-ORPHAN","filename":"x.JPG","type":"photo","size_bytes":72,"in_library":true,"kinds":[],"replaces":"MISSING-ROOT",
       "exported":true,"exported_path":"@ROOT@/Photos/b.jpg","sha256":"xx"},
     "U-NFD": {"uuid":"U-NFD","filename":"Café.jpg","type":"photo","size_bytes":80,"in_library":true,"exported":true,
       "exported_path":"@ROOT@/Photos/Café/x.jpg"},
     "U-NFC": {"uuid":"U-NFC","filename":"Café.jpg","type":"photo","size_bytes":81,"in_library":true,"exported":true,
       "exported_path":"@ROOT@/Photos/Café/x.jpg"},
     "U-DECOY": {"uuid":"U-DECOY","filename":"x.jpg","type":"photo","size_bytes":90,"in_library":true,"exported":true,
       "exported_path":"@ROOT@/Photos2/x.jpg"},
     "U-TRASH1": {"uuid":"U-TRASH1","filename":"t1.JPG","type":"photo","size_bytes":5,"in_library":false,"exported":true,
       "exported_path":"@ROOT@/Photos/t1.jpg","live_video_path":"@ROOT@/Photos/t1_live.mov"},
     "U-TRASH2": {"uuid":"U-TRASH2","filename":"t2.JPG","type":"photo","size_bytes":5,"in_library":false,"exported":true,"exported_path":"@ROOT@/Photos/t2.jpg"},
     "U-TRASHED": {"uuid":"U-TRASHED","filename":"gone.JPG","type":"photo","size_bytes":5,"in_library":false,"exported":true,"exported_path":"@ROOT@/Photos/gone.jpg",
       "trashed_at":"2020-01-01T00:00:00","trash_files":[["@ROOT@/Photos/gone.jpg","@ROOT@/trash/2020-01-01/gone.jpg"]]},
     "U-TRASHED3": {"uuid":"U-TRASHED3","filename":"back.JPG","type":"photo","size_bytes":5,"in_library":true,"exported":true,
       "trashed_at":"2020-01-01T00:00:00","trash_files":[["@ROOT@/Photos/back.jpg","@ROOT@/trash/2019-06-06/keep.jpg"]]},
     "U-TRASHMISS": {"uuid":"U-TRASHMISS","filename":"m.JPG","type":"photo","size_bytes":5,"in_library":false,"exported":true,"exported_path":"@ROOT@/Photos/missing.jpg"},
     "U-TRASHNEW": {"uuid":"U-TRASHNEW","filename":"n.JPG","type":"photo","size_bytes":5,"in_library":false,"exported":true,
       "trashed_at":"2999-01-01T00:00:00","trash_files":[["@ROOT@/Photos/n.jpg","@ROOT@/trash/2999-01-01/n.jpg"]]},
     "U-TRASHOUT": {"uuid":"U-TRASHOUT","filename":"o.JPG","type":"photo","size_bytes":5,"in_library":false,"exported":true,
       "trashed_at":"2020-01-01T00:00:00","trash_files":[["@ROOT@/Photos/b.jpg","@ROOT@/Photos/b.jpg"]]},
     "U-TRASHREP": {"uuid":"U-TRASHREP","filename":"r.JPG","type":"photo","size_bytes":5,"in_library":false,"exported":true,"exported_path":"@ROOT@/Photos/t2.jpg","replaced_by":"U-PEND"}
    }
    """#
}

final class TrackerDBTests: XCTestCase {
    private func tempDB() -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("TrackerDB-\(UUID().uuidString)")
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        return dir.appendingPathComponent("db.json")
    }

    /// A DB that can't be read must never look empty: the next save would wipe the user's only record.
    func testUnreadableDBIsAnErrorAndStaysUntouched() throws {
        let url = tempDB()
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let broken = Data(#"{"U1": {"exported": tr"#.utf8)
        try broken.write(to: url)
        XCTAssertThrowsError(try TrackerDB.load(url))
        XCTAssertNil(TrackerCommands.run(["bogus"], dbURL: url, lang: "en"))
        XCTAssertEqual(TrackerCommands.run(["keep-raw", "U1"], dbURL: url, lang: "en")?.code, 1)
        XCTAssertEqual(try Data(contentsOf: url), broken)
    }

    /// Lines posted to the main queue from a worker thread are all delivered once the drain returns.
    func testDrainMainQueueWaitsForPostedLines() async {
        var seen: [Int] = []
        await Task.detached { for i in 0..<1000 { DispatchQueue.main.async { seen.append(i) } } }.value
        await TrackerCommands.drainMainQueue()
        XCTAssertEqual(seen, Array(0..<1000))
    }

    func testMissingDBIsEmptyAndSaveCreatesTheFolder() throws {
        let url = tempDB()
        var db = try TrackerDB.load(url)
        XCTAssertTrue(db.items.isEmpty)
        db.items["U1"] = ["uuid": "U1", "exported": false, "exported_at": NSNull(), "name": "Cafe\u{301} / x", "ratio": 0.1, "n": 3]
        try db.save()
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path + ".tmp"))
        let back = try TrackerDB.load(url).items["U1"]!
        XCTAssertEqual(back["name"] as? String, "Cafe\u{301} / x")
        XCTAssertTrue(back["exported_at"] is NSNull)
        XCTAssertEqual(back["ratio"] as? Double, 0.1)
        XCTAssertEqual(back["n"] as? Int, 3)
        XCTAssertTrue(try String(contentsOf: url, encoding: .utf8).contains(#""exported" : false"#), "false stays a JSON boolean")
    }
}

/// Not part of the normal run (it builds a 50 MB file): `TEST_RUNNER_TRACKER_PERF=1 scripts/test.sh` prints the seconds the
/// Swift DB code and the script's own load_db / save_db take on a library-sized DB (like "Toda la biblioteca").
final class TrackerPerformanceTests: XCTestCase {
    func testLoadAndSaveOfALibrarySizedDB() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["TRACKER_PERF"] != nil, "slow; set TEST_RUNNER_TRACKER_PERF=1 to run")
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("TrackerPerf-\(UUID().uuidString)")
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("db.json")
        var items: [String: TrackerDB.Entry] = [:]
        for i in 0..<100_000 {
            let id = String(format: "%08X-0000-4000-8000-%012X", i, i)
            items[id] = ["uuid": id, "filename": "IMG_\(i).HEIC", "size_bytes": 4_000_000 + i, "type": i % 9 == 0 ? "video" : "photo", "date": "2021-05-06T07:08:09-07:00",
                         "in_icloud": true, "duration_seconds": NSNull(), "in_library": true, "last_seen": "2026-12-01T10:00:00", "first_seen": "2026-11-01T10:00:00",
                         "trashed_in_photos": false, "shared_with_you": false, "albums": ["Trip", "Family"], "favorite": false, "screenshot": false, "shared": false,
                         "kinds": ["live_photo"], "hidden": false, "edited": false, "named_people": 1, "exported": i % 4 == 0, "exported_at": i % 4 == 0 ? "2026-11-20T09:00:00" : NSNull(),
                         "exported_path": i % 4 == 0 ? "/Volumes/Backup/Photos/IMG_\(i).HEIC" : NSNull(), "sha256": i % 4 == 0 ? String(repeating: "ab", count: 32) : NSNull()]
        }
        let clock = ContinuousClock()
        func seconds(_ d: Duration) -> Double { Double(d.components.seconds) + Double(d.components.attoseconds) / 1e18 }
        var db = TrackerDB(url: url, items: items)
        let save = try clock.measure { try db.save() }
        var loaded: TrackerDB?
        let load = try clock.measure { loaded = try TrackerDB.load(url) }
        XCTAssertEqual(loaded?.items.count, 100_000)
        db = loaded!
        let size = try FileManager.default.attributesOfItem(atPath: url.path)[.size] as! Int

        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        p.arguments = ["python3", "-c", "import sys, time; sys.path.insert(0, sys.argv[1]); import photos_tracker as t; a = time.time(); d = t.load_db(); b = time.time(); t.save_db(d); print(round(b - a, 2), round(time.time() - b, 2))",
                       URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("scripts").path]
        p.environment = ProcessInfo.processInfo.environment.merging(["PHOTOS_TRACKER_DB": url.path]) { $1 }
        let out = Pipe()
        p.standardOutput = out
        try p.run()
        let py = String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        p.waitUntilExit()
        print("PERF big DB, \(size / 1_000_000) MB: Swift load \(seconds(load)) s, save \(seconds(save)) s; Python (load s, save s): \(py)")
    }
}
