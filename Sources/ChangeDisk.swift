import AppKit

struct RelinkFile: Equatable { let path: String; let size: Int64 }

/// What a move of the backup from `old` to `new` finds: files already on the new disk with the same size, files still to
/// copy, and files whose exact place on the new disk is taken by something of another size (never relinked).
struct RelinkPlan: Equatable {
    var present = 0
    var missing: [RelinkFile] = []
    var conflicts: [String] = []
    var gone: [String] = []  // on neither disk: nothing to copy, and Verify will list them
}

/// `files` are the DB's paths with the size it knows. The file on the old disk is what gets moved, so its size is the
/// expected one; the DB's is only a fallback when the old disk no longer has it (it can be stale, or shared by two items).
/// Only paths inside `old` count, and its trash folder (new or old name) is skipped: trashed files stay on the old disk. `size` returns a
/// file's size, or nil when it isn't there. `progress` gets the number of files handled so far.
func relinkPlan(_ files: [(path: String, size: Int64?)], old: String, new: String,
                size: (String) -> Int64?, isCancelled: () -> Bool = { false }, progress: (Int) -> Void = { _ in }) -> RelinkPlan {
    var plan = RelinkPlan()
    var seen = Set<String>()
    for f in files where f.path.hasPrefix(old + "/") && !f.path.hasPrefix(old + "/" + ssdTrashName + "/") && seen.insert(f.path).inserted {
        if isCancelled() { break }
        progress(seen.count)
        let onOld = size(f.path)
        let expected = onOld ?? f.size
        guard let have = size(new + f.path.dropFirst(old.count)) else {
            if let onOld { plan.missing.append(RelinkFile(path: f.path, size: onOld)) } else { plan.gone.append(f.path) }
            continue
        }
        // No size known anywhere: can't tell, so it counts as there; the Verify offered afterwards will catch a wrong one.
        if expected == nil || have == expected { plan.present += 1 } else { plan.conflicts.append(new + f.path.dropFirst(old.count)) }
    }
    return plan
}

extension Store {
    /// Every path the DB records for exported items (main file, Live Photo video, RAW) with the size it knows.
    private var exportedFiles: [(path: String, size: Int64?)] {
        items.flatMap { [($0.exportedPath, $0.sizeBytes as Int64?), ($0.liveVideoPath, $0.liveVideoSize), ($0.rawPath, $0.rawSize)] }
            .compactMap { p, s in p.map { (path: $0, size: s) } }
    }

    private func refuse(_ text: String) {
        status = text
        let alert = NSAlert()
        alert.messageText = String(localized: "Can't change the backup location")
        alert.informativeText = text
        alert.runModal()
    }

    /// Settings → Export → Change Backup Disk…: copies what the new disk lacks (verified), then points the DB, the saved
    /// drives and the settings at it in one step. Cancel or a failure changes nothing, and running it again skips what is there.
    func changeBackupDisk(to url: URL) {
        guard !renameBlocked else { return }
        let old = exportRoot.path, new = url.path
        let canon = { (p: String) in URL(fileURLWithPath: p).resolvingSymlinksInPath().path }
        guard canon(new) != canon(old) else { return }
        let files = exportedFiles
        guard files.contains(where: { $0.path.hasPrefix(old + "/") }) else {
            UserDefaults.standard.set(new, forKey: exportRootKey)  // nothing exported yet: just the new destination
            return
        }
        guard trashCount == 0 else { return refuse(String(localized: "Restore or empty the Backup Trash first.")) }
        guard !canon(new).hasPrefix(canon(old) + "/"), !canon(old).hasPrefix(canon(new) + "/") else {
            return refuse(String(localized: "One disk folder can't be inside the other."))
        }
        guard FileManager.default.isWritableFile(atPath: new) else { return refuse(String(localized: "The new folder isn't writable.")) }
        copying = true
        copyProgress = String(localized: "Checking files…")
        copyTask = Task.detached {
            let awake = ProcessInfo.processInfo.beginActivity(options: .idleSystemSleepDisabled, reason: "Copying the backup to a new disk")
            defer { ProcessInfo.processInfo.endActivity(awake) }
            let fm = FileManager.default
            let plan = await self.scan(files, old: old, new: new)
            let total = plan.missing.reduce(0) { $0 + $1.size }
            let go = Task.isCancelled ? false : await self.confirmRelink(plan, old: old, new: new, total: total)
            var copied = 0, done: Int64 = 0
            var failed: [String] = []
            if go {
                for (i, f) in plan.missing.enumerated() {
                    if Task.isCancelled { break }
                    let text = String(localized: "Copying \(i + 1) of \(plan.missing.count) · \(bytes(done)) of \(bytes(total))")
                    await MainActor.run { self.copyProgress = text }
                    let target = URL(fileURLWithPath: new + f.path.dropFirst(old.count))
                    // copyVerified would take a " (1)" name here; the DB path must be exactly this one.
                    if fm.fileExists(atPath: target.path) { failed.append(target.path); continue }
                    do {
                        if try copyVerified(URL(fileURLWithPath: f.path), to: target) { copied += 1 }
                    } catch { failed.append(f.path) }
                    done += f.size
                }
            }
            let ok = go && failed.isEmpty && !Task.isCancelled
            await self.finishChangeDisk(ok: ok, ran: go, copied: copied, failed: failed, old: old, new: new)
        }
    }

    /// `relinkPlan` off the main thread, with progress (a minute over SMB for a big library).
    private func scan(_ files: [(path: String, size: Int64?)], old: String, new: String) async -> RelinkPlan {
        await Task.detached {
            let fm = FileManager.default
            let size = { (p: String) in (try? fm.attributesOfItem(atPath: p)[.size] as? NSNumber)?.int64Value }
            return relinkPlan(files, old: old, new: new, size: size, isCancelled: { Task.isCancelled }, progress: { looked in
                if looked % 500 == 0 { let text = String(localized: "Checking \(looked) of \(files.count)…"); Task { @MainActor in self.copyProgress = text } }
            })
        }.value
    }

    /// Shows the check's result and asks; false when it refuses or the user says no.
    private func confirmRelink(_ plan: RelinkPlan, old: String, new: String, total: Int64) async -> Bool {
        if !plan.conflicts.isEmpty {
            logActivity(String(localized: "Change Backup Location"), summary: String(localized: "\(plan.conflicts.count) files on the new disk have the name of a different file"), symbol: "externaldrive", activityPaths(plan.conflicts))
            refuse(String(localized: "\(plan.conflicts.count) files on the new disk have the same name as a file in the backup but a different size. Move them away and try again; History has the names."))
            return false
        }
        if !plan.missing.isEmpty || !plan.gone.isEmpty {
            // Either disk can be a stalled share, so neither is touched on the main thread.
            if !(await offMain(timeout: 15, fallback: false) { FileManager.default.fileExists(atPath: old) }) {
                refuse(String(localized: "Files still have to be copied or checked, so the old disk must be connected."))
                return false
            }
            let free = await offMain(timeout: 15, fallback: nil as Int64?) { (try? URL(fileURLWithPath: new).resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]))?.volumeAvailableCapacityForImportantUsage }
            if let free, free < total {
                refuse(String(localized: "Not enough space: \(bytes(total)) needed, \(bytes(free)) free."))
                return false
            }
        }
        let text = String(localized: "\(plan.present) already there, \(plan.missing.count) missing (\(bytes(total))). Missing files will be copied, verified. The old disk is not changed. Its Backup Trash is not copied.")
            + (plan.gone.isEmpty ? "" : " " + String(localized: "\(plan.gone.count) are on neither disk (Check Backup will list them)."))
        return confirm(String(localized: "Change the backup location to \(new)?"), text, String(localized: "Change Location"), destructive: false)
    }

    private func finishChangeDisk(ok: Bool, ran: Bool, copied: Int, failed: [String], old: String, new: String) async {
        copying = false
        copyProgress = nil
        guard ok else {
            if ran {
                let summary = String(localized: "\(copied) copied") + " · " + String(localized: "\(failed.count) failed") + " · " + String(localized: "Nothing was changed; run it again to continue.")
                status = summary
                logActivity(String(localized: "Change Backup Location"), summary: summary, symbol: "externaldrive", activityPaths(failed))
                NSSound(named: "Basso")?.play()
            }
            return
        }
        // Exports don't check `copying`, so one may have started during the copy: plan again before touching the DB.
        guard !renameBlocked else { return refuse(String(localized: "Something is running now; wait for it and run Change Backup Location again.")) }
        syncing = true  // keeps every other DB writer out until the paths agree again
        copyProgress = String(localized: "Checking files…")
        let again = await scan(exportedFiles, old: old, new: new)
        copyProgress = nil
        guard again.missing.isEmpty, again.conflicts.isEmpty else {
            syncing = false
            return refuse(String(localized: "Something changed during the copy; run it again."))
        }
        var last = ""
        let code = await runScript(["relink", old, new]) { last = $0 }
        guard code == 0 else {
            syncing = false
            status = last.isEmpty ? String(localized: "Couldn't change the backup location.") : last
            return
        }
        // The DB is saved first and is all-or-nothing; the rest are quick local writes with no waiting in between.
        for var d in drives {
            var changed = false
            for i in d.results.indices {
                let fixed = rewritePrefix(d.results[i].ssdPath, from: old, to: new)
                if fixed != d.results[i].ssdPath { d.results[i].ssdPath = fixed; changed = true }
            }
            if changed { keep(d) }
        }
        let defaults = UserDefaults.standard
        defaults.set(rewritePrefix(rawPairsFolder, from: old, to: new), forKey: rawPairsFolderKey)
        defaults.set(new, forKey: exportRootKey)
        await load()
        syncing = false
        let count = last.split(separator: " ").compactMap { Int($0) }.last ?? 0
        let summary = "\(old) → \(new): " + String(localized: "\(count) paths updated") + " · " + String(localized: "\(copied) copied")
        status = summary
        logActivity(String(localized: "Change Backup Location"), summary: summary, symbol: "externaldrive", [])
        NSSound(named: "Glass")?.play()
        // Presence was checked by size only, so offer the full SHA-256 check too.
        let alert = NSAlert()
        alert.messageText = String(localized: "Check the new disk?")
        alert.informativeText = String(localized: "Quick Check compares names, sizes and dates. Full Check rereads every file (SHA-256) and takes hours over a network.")
        alert.addButton(withTitle: String(localized: "Quick Check"))
        alert.addButton(withTitle: String(localized: "Full Check"))
        alert.addButton(withTitle: String(localized: "Not Now"))
        switch alert.runModal() {
        case .alertFirstButtonReturn: verify(rehash: false)
        case .alertSecondButtonReturn: verify(rehash: true)
        default: break
        }
    }
}
