import SwiftUI

/// An old drive or folder the user analyzed: its latest results live in their own JSON file, never in the Photos database.
struct Drive: Codable, Identifiable, Equatable {
    let volume: String  // volume name, e.g. "Old Drive"
    let folder: String  // path relative to the volume, "" for its root
    var root: String  // where it was mounted at the last analysis; the results' paths start with it
    var analyzed: Date
    var results: [CompareResult]
    var decisions: [String: Decision]?  // your calls on "Probably" rows, by path; optional so older files still load

    var id: String { folder.isEmpty ? volume : volume + "/" + folder }
    var file: URL { drivesFolder.appendingPathComponent((id.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? id) + ".json") }
}

/// "unique" or "same", valid only while the drive file still has `size` (a changed file needs a new look).
struct Decision: Codable, Equatable {
    let verdict: String
    let size: Int64
    var ssdSize: Int64?
}

extension Drive {
    /// `results` with your decisions applied: "Probably" rows you settled move to their group and carry `decided`.
    var effective: [CompareResult] {
        guard let decisions, !decisions.isEmpty else { return results }
        return results.map { r in
            guard r.group == "probably", let d = decisions[r.path], d.size == r.size else { return r }
            var r = r
            r.decided = d.verdict
            r.ssdSize = d.ssdSize
            r.group = d.verdict == "unique" ? "nowhere" : r.ssdPath.isEmpty ? "in_icloud" : "on_ssd"
            return r
        }
    }
}

let drivesFolder = dbURL.deletingLastPathComponent().appendingPathComponent("Drives")

/// "/Volumes/Old Drive/Videos" on the volume "/Volumes/Old Drive" → "Videos". The startup disk's root is "/".
func folderOnVolume(_ path: String, volumeRoot: String) -> String {
    let rest = path.hasPrefix(volumeRoot) ? String(path.dropFirst(volumeRoot.count)) : path
    return rest.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
}

private let driveCoder: (JSONEncoder, JSONDecoder) = {
    let e = JSONEncoder(), d = JSONDecoder()
    e.dateEncodingStrategy = .iso8601; d.dateDecodingStrategy = .iso8601
    return (e, d)
}()

/// `path` with the folder prefix `old` swapped for `new`; "old2/x" is not inside "old", so it stays.
func rewritePrefix(_ path: String, from old: String, to new: String) -> String {
    path == old || path.hasPrefix(old + "/") ? new + path.dropFirst(old.count) : path
}

func loadDrives() -> [Drive] {
    let files = (try? FileManager.default.contentsOfDirectory(at: drivesFolder, includingPropertiesForKeys: nil)) ?? []
    return files.filter { $0.pathExtension == "json" }
        .compactMap { try? driveCoder.1.decode(Drive.self, from: Data(contentsOf: $0)) }
        .sorted { $0.id.localizedStandardCompare($1.id) == .orderedAscending }
}

func saveDrive(_ drive: Drive) throws {
    try FileManager.default.createDirectory(at: drivesFolder, withIntermediateDirectories: true)
    try driveCoder.0.encode(drive).write(to: drive.file, options: .atomic)
}

/// One file of a drive may go to the Trash only if it is the same on the backup SSD right now: both copies exist with the
/// size the analysis (or, for "Same (you decided)", your decision) saw, and the "copy" is a different file on the SSD
/// (analyzing the SSD itself matches every file to itself). A decided SSD copy may differ in size from the drive file.
func trashable(_ r: CompareResult, root: String, ssd: String, size: (String) -> Int64?) -> Bool {
    let ssdSize = r.decided == nil ? r.size : r.ssdSize
    return r.group == "on_ssd" && r.path.hasPrefix(root) && !r.path.hasPrefix(ssd) && r.path != r.ssdPath && r.ssdPath.hasPrefix(ssd)
        && ssdSize != nil && size(r.ssdPath) == ssdSize && size(r.path) == r.size
}

/// Activity is rewritten whole on every entry, so a huge list is cut; the report file has everything.
func activityPaths(_ paths: [String], limit: Int = 500) -> [String] {
    paths.count <= limit ? paths : Array(paths.prefix(limit)) + [String(localized: "… and \(paths.count - limit) more in the report")]
}

/// `name` if nothing is called that, else "name (1).ext", "name (2).ext"… (never overwrites).
func freeName(_ name: String, exists: (String) -> Bool) -> String {
    let base = (name as NSString).deletingPathExtension, ext = (name as NSString).pathExtension
    var n = 0, candidate = name
    while exists(candidate) { n += 1; candidate = "\(base) (\(n))" + (ext.isEmpty ? "" : ".\(ext)") }
    return candidate
}

/// Where a drive file goes in the destination: its subfolders below the analyzed folder are kept.
func copyTarget(_ path: String, root: String, into dest: URL) -> URL {
    let rest = path.hasPrefix(root + "/") ? String(path.dropFirst(root.count + 1)) : (path as NSString).lastPathComponent
    return dest.appendingPathComponent(rest)
}

/// Copies `src` to `target` without ever overwriting: an identical file already there (same size and SHA-256, also under a
/// " (1)" name) is skipped (returns false); otherwise it goes to a free name via a ".partial" that must match the source's
/// size and SHA-256 before it is renamed into place. Returns true when it copied.
func copyVerified(_ src: URL, to target: URL, fm: FileManager = .default) throws -> Bool {
    let size = { (u: URL) in (try? fm.attributesOfItem(atPath: u.path)[.size] as? NSNumber)?.int64Value }
    let srcSize = size(src), srcHash = try sha256OfFile(src)
    let dir = target.deletingLastPathComponent()
    try fm.createDirectory(at: dir, withIntermediateDirectories: true)
    let name = freeName(target.lastPathComponent) { n in
        let u = dir.appendingPathComponent(n)
        return fm.fileExists(atPath: u.path) && !(size(u) == srcSize && (try? sha256OfFile(u)) == srcHash)
    }
    let final = dir.appendingPathComponent(name)
    if fm.fileExists(atPath: final.path) { return false }
    let partial = dir.appendingPathComponent(name + ".partial")
    try? fm.removeItem(at: partial)
    do {
        try fm.copyItem(at: src, to: partial)
        guard size(partial) == srcSize, try sha256OfFile(partial) == srcHash else {
            throw CocoaError(.fileReadCorruptFile)
        }
        try fm.moveItem(at: partial, to: final)
    } catch {
        try? fm.removeItem(at: partial)
        throw error
    }
    return true
}

extension Store {
    /// Whether anything that reads or writes the DB or the SSD files is running or queued.
    var renameBlocked: Bool {
        exporting || replacing || syncing || verifying || comparing || copying || trashing || !activeJobs.isEmpty
    }

    /// Renames the RAW folder on disk (photos_tracker.py move-folder rewrites the DB paths), then fixes the saved drives'
    /// SSD paths. Returns true when the folder was renamed.
    func renameFolder(_ old: String, to new: String) async -> Bool {
        guard !renameBlocked else { return false }
        syncing = true  // keeps every other DB writer out until the paths agree again
        defer { syncing = false }
        var last = ""
        let code = await runScript(["move-folder", old, new]) { last = $0 }
        guard code == 0 else {
            status = last.isEmpty ? String(localized: "Couldn't rename the folder.") : last
            return false
        }
        for var d in drives {
            var changed = false
            for i in d.results.indices {
                let fixed = rewritePrefix(d.results[i].ssdPath, from: old, to: new)
                if fixed != d.results[i].ssdPath { d.results[i].ssdPath = fixed; changed = true }
            }
            if changed { keep(d) }
        }
        await load()
        let count = last.split(separator: " ").compactMap { Int($0) }.last ?? 0
        let summary = "\(URL(fileURLWithPath: old).lastPathComponent) → \(URL(fileURLWithPath: new).lastPathComponent): " + String(localized: "\(count) paths updated")
        status = summary
        logActivity(String(localized: "Rename RAW Folder"), summary: summary, symbol: "folder", [])
        return true
    }

    func keep(_ drive: Drive) {
        do { try saveDrive(drive) } catch { status = String(localized: "Couldn't save the drive: \(error.localizedDescription)") }
        drives = (drives.filter { $0.id != drive.id } + [drive]).sorted { $0.id.localizedStandardCompare($1.id) == .orderedAscending }
    }

    func refreshDrives() async {
        let roots = drives.map { ($0.id, $0.root) }
        let up = await offMain(fallback: connectedDrives) {
            Set(roots.filter { FileManager.default.fileExists(atPath: $0.1) }.map(\.0))
        }
        if up != connectedDrives { connectedDrives = up }
    }

    /// Records (verdict "unique" or "same") or clears (nil) your call on "Probably" rows of `drive`.
    func decide(_ drive: Drive, _ rows: [CompareResult], _ verdict: String?) {
        guard drives.contains(where: { $0.id == drive.id }) else { return }
        Task {
            // The sizes come from the backup disk, which may be a stalled share.
            let sizes = await offMain(timeout: 15, fallback: [String: Int64?]()) {
                Dictionary(rows.map { r in (r.path, r.ssdPath.isEmpty ? nil : (try? FileManager.default.attributesOfItem(atPath: r.ssdPath)[.size] as? NSNumber)?.int64Value) },
                           uniquingKeysWith: { a, _ in a })
            }
            guard var d = drives.first(where: { $0.id == drive.id }) else { return }
            var all = d.decisions ?? [:]
            for r in rows { all[r.path] = verdict.map { Decision(verdict: $0, size: r.size, ssdSize: sizes[r.path] ?? nil) } }
            d.decisions = all
            keep(d)
        }
    }

    /// Deletes only the saved results; the drive itself is never touched.
    func removeDrive(_ drive: Drive) {
        try? FileManager.default.removeItem(at: drive.file)
        drives.removeAll { $0.id == drive.id }
    }

    /// Tells which files of `url` (an old drive) are already on the SSD or in Photos (photos_tracker.py compare-folder)
    /// and saves the result as a drive. It only reads the DB, so it may run during an export. Needs the SSD, or
    /// nothing could be confirmed as on it and the saved result would be misleading.
    func analyze(_ url: URL, then show: @escaping (String) -> Void = { _ in }) {
        if url.path == exportRoot.path || url.path.hasPrefix(exportRoot.path + "/") {
            status = String(localized: "That's the backup location; choose an old drive.")
            return
        }
        guard !comparing, ssdConnected,
              let v = try? url.resourceValues(forKeys: [.volumeURLKey, .volumeLocalizedNameKey]),
              let volumeURL = v.volume, let volume = v.volumeLocalizedName else { return }
        comparing = true
        compareProgress = nil
        Task {
            var lastLine = "", log: String?
            var found: [CompareResult] = []  // the results all arrive at the end; publishing them one by one would freeze the window
            let code = await runScript(["compare-folder", url.path, "--root", exportRoot.path]) { line in
                switch parseCompareLine(line) {
                case .result(let r): found.append(r)
                case .progress(let text): self.compareProgress = text
                case .done(let file): log = file
                case .other: lastLine = line
                }
            }
            comparing = false
            compareProgress = nil
            var name = url.lastPathComponent
            if code == 0 {
                // Decisions survive only for files whose size is unchanged.
                let sizes = Dictionary(found.map { ($0.path, $0.size) }, uniquingKeysWith: { a, _ in a })
                var d = Drive(volume: volume, folder: folderOnVolume(url.path, volumeRoot: volumeURL.path), root: url.path, analyzed: .now, results: found)
                d.decisions = drives.first { $0.id == d.id }?.decisions?.filter { sizes[$0.key] == $0.value.size }
                keep(d)
                connectedDrives.insert(d.id)  // just analyzed, so it is mounted; no need to wait for the next refresh
                show(d.id)
                name = d.id
            } else {
                status = String(localized: "The comparison failed (code \(code)): \(lastLine)")
            }
            logActivity(String(localized: "Analyze a Drive or Folder"),
                        summary: code == 0 ? "\(name): " + compareSummary(found) : status, symbol: "externaldrive",
                        [log].compactMap { $0 } + activityPaths(found.filter { $0.group == "nowhere" }.map(\.path)))
            NSSound(named: code == 0 ? "Glass" : "Basso")?.play()
        }
    }

    /// Moves "already on the SSD" files of `drive` to that volume's Trash (recoverable). Each pair is checked again right
    /// before: the drive file and its SSD copy must still exist with the size the analysis saw. Returns how many were skipped.
    func moveToDriveTrash(_ drive: Drive, _ rows: [CompareResult]) async -> Int {
        guard connectedDrives.contains(drive.id), ssdConnected, !copying else { return rows.count }
        trashing = true
        defer { trashing = false }
        let ssd = exportRoot.path + "/", root = drive.root + "/"
        let moved = await Task.detached { () -> [CompareResult] in
            let fm = FileManager.default
            let size = { (p: String) in (try? fm.attributesOfItem(atPath: p)[.size] as? NSNumber)?.int64Value }
            return rows.filter { r in
                trashable(r, root: root, ssd: ssd, size: size)
                    && (try? fm.trashItem(at: URL(fileURLWithPath: r.path, isDirectory: false), resultingItemURL: nil)) != nil
            }
        }.value
        let gone = Set(moved.map(\.path))
        if var d = drives.first(where: { $0.id == drive.id }) {
            d.results.removeAll { gone.contains($0.path) }
            keep(d)
        }
        let skipped = rows.count - moved.count
        let summary = String(localized: "\(moved.count) moved to the Trash of \(drive.volume) (\(bytes(moved.reduce(0) { $0 + $1.size })))")
            + (skipped > 0 ? " · " + String(localized: "\(skipped) skipped") : "")
        status = summary
        logActivity(String(localized: "Move to Drive Trash"), summary: summary, symbol: "trash", moved.map(\.path))
        return skipped
    }

    func cancelCopy() { copyTask?.cancel() }

    /// Copies `rows` of `drive` into `dest` (see `copyVerified`), one file at a time off the main thread. Cancel stops after
    /// the current file. Reads the drive only; nothing in the drive's saved results or the DB changes.
    func copyFromDrive(_ drive: Drive, _ rows: [CompareResult], to dest: URL) {
        guard !copying, !trashing, connectedDrives.contains(drive.id) else { return }
        let canon = { (p: String) in URL(fileURLWithPath: p).resolvingSymlinksInPath().path }
        let root = canon(drive.root), target = canon(dest.path)
        guard target != root, !target.hasPrefix(root + "/") else {
            status = String(localized: "Choose a folder outside the drive you analyzed.")
            return
        }
        let total = rows.reduce(0) { $0 + $1.size }
        if let free = (try? dest.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]))?.volumeAvailableCapacityForImportantUsage, free < total {
            status = String(localized: "Not enough space: \(bytes(total)) needed, \(bytes(free)) free.")
            return
        }
        copying = true
        copyProgress = nil
        copyTask = Task.detached {
            var copied = 0, already = 0, copiedBytes: Int64 = 0, done: Int64 = 0
            var failed: [String] = []
            for (i, r) in rows.enumerated() {
                if Task.isCancelled { break }
                let text = String(localized: "Copying \(i + 1) of \(rows.count) · \(bytes(done)) of \(bytes(total))")
                await MainActor.run { self.copyProgress = text }
                do {
                    if try copyVerified(URL(fileURLWithPath: r.path, isDirectory: false), to: copyTarget(r.path, root: drive.root, into: dest)) {
                        copied += 1; copiedBytes += r.size
                    } else { already += 1 }
                } catch { failed.append(r.path) }
                done += r.size
            }
            let bad = failed
            let summary = String(localized: "\(copied) copied to \(dest.path) (\(bytes(copiedBytes)))") + " · "
                + String(localized: "\(already) already there") + " · " + String(localized: "\(bad.count) failed")
            await MainActor.run {
                self.copying = false
                self.copyProgress = nil
                self.status = summary
                self.logActivity(String(localized: "Copy From Drive"), summary: summary, symbol: "externaldrive", [dest.path] + activityPaths(bad))
                NSSound(named: bad.isEmpty ? "Glass" : "Basso")?.play()
            }
        }
    }
}

/// Detail area for a drive selected in the sidebar: its saved results and what can be done with them.
struct DriveView: View {
    @Environment(Store.self) private var store
    @AppStorage("minVideoMB") private var minVideoMB = defaultMinVideoMB
    @AppStorage("minPhotoMB") private var minPhotoMB = defaultMinPhotoMB
    let drive: Drive
    let search: String
    let notice: (String) -> Void

    private var connected: Bool { store.connectedDrives.contains(drive.id) }

    private func copy(_ rows: [CompareResult]) {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.prompt = String(localized: "Copy Here")
        if panel.runModal() == .OK, let dest = panel.url { store.copyFromDrive(drive, rows, to: dest) }
    }

    private func trash(_ rows: [CompareResult]) {
        let decided = rows.filter { $0.decided != nil }.count
        guard confirm(String(localized: "Move \(rows.count) to the Trash of \(drive.volume)?"),
                      String(localized: "They're identical on the backup location (checked again just before moving). They go to the Trash of \(drive.volume); you can put them back until you empty it.")
                        + (decided > 0 ? " " + String(localized: "\(decided) of them were matched by your decision, not because they're byte-identical.") : ""),
                      String(localized: "Move to Trash")) else { return }
        Task {
            let skipped = await store.moveToDriveTrash(drive, rows)
            if skipped > 0 { notice(String(localized: "\(skipped) skipped: they changed since the analysis or aren't on the backup location any more.")) }
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(drive.volume).font(.title2.bold())
                    Text(drive.folder.isEmpty ? drive.analyzed.formatted(date: .abbreviated, time: .shortened)
                         : "\(drive.folder) · \(drive.analyzed.formatted(date: .abbreviated, time: .shortened))")
                        .foregroundStyle(.secondary)
                }
                Spacer()
                if store.comparing {
                    ProgressView().controlSize(.small)
                    Text(store.compareProgress ?? String(localized: "Looking for photos and videos…")).foregroundStyle(.secondary)
                }
                if store.copying {
                    ProgressView().controlSize(.small)
                    Text(store.copyProgress ?? String(localized: "Copying…")).foregroundStyle(.secondary)
                    Button("Cancel") { store.cancelCopy() }
                }
                Button("Analyze Again") { store.analyze(URL(fileURLWithPath: drive.root, isDirectory: true)) }
                    .disabled(!connected || !store.ssdConnected || store.comparing)
            }
            if !connected {
                Label("Disconnected: connect it to analyze it again or move files to its Trash.", systemImage: "externaldrive.badge.xmark")
                    .foregroundStyle(.orange)
            }
            CompareResultsView(results: search.isEmpty ? drive.effective : drive.effective.filter { $0.path.localizedCaseInsensitiveContains(search) },
                               root: drive.root, onTrash: trash, canTrash: connected && store.ssdConnected && !store.copying,
                               onCopy: copy, canCopy: connected && !store.copying && !store.trashing,
                               driveName: drive.volume, ssdConnected: store.ssdConnected,
                               onDecide: { rows, verdict in store.decide(drive, rows, verdict) })
                .id(drive.id)
            // Smaller files aren't in the database at all, so they can't match: they show as Not backed up even if iCloud has them.
            if minVideoMB > 0 || minPhotoMB > 0 {
                Text("Scan only tracks \(syncScopeText(videoMB: minVideoMB, photoMB: minPhotoMB)): smaller files show as Not backed up even if they're in iCloud.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Text("Nothing on the drive is changed unless you move files to its Trash.").font(.caption).foregroundStyle(.secondary)
        }
        .padding(16)
    }
}
