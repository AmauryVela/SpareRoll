import CryptoKit
import Foundation
import NetFS
import os

// Helpers that keep the export queue safe on a network share (SMB) that can vanish or hang, and with several files at once.

/// How many files download at the same time. Exports were bound by iCloud latency, not by the disk. Read on every pick so a change applies at once.
let maxConcurrentExportsKey = "maxConcurrentExports"
func maxConcurrentExports(_ defaults: UserDefaults = .standard) -> Int {
    let v = defaults.object(forKey: maxConcurrentExportsKey) as? Int ?? 3
    return min(max(v, 1), 8)
}

/// Hours between automatic syncs; 0 = off.
let autoSyncHoursKey = "autoSyncHours"
func autoSyncHours(_ defaults: UserDefaults = .standard) -> Int { defaults.object(forKey: autoSyncHoursKey) as? Int ?? 6 }

/// Whether an automatic sync should start now: it is on, nothing else holds the DB or the script, and the last sync is older than the interval (or never happened).
func autoSyncDue(hours: Int, lastSync: Date?, now: Date, busy: Bool) -> Bool {
    guard hours > 0, !busy else { return false }
    guard let lastSync else { return true }
    return now.timeIntervalSince(lastSync) >= Double(hours) * 3600
}

/// Probes that outlived their timeout and are still blocked in the kernel on a dead mount.
private let stuckProbes = OSAllocatedUnfairLock(initialState: 0)

/// Runs file-system work off the main thread and gives up waiting after `timeout` (returning `fallback`): a stale SMB mount
/// blocks `stat` forever, and that froze the whole app at launch. The blocked thread is abandoned; after four of
/// them pile up no new probe starts, so a dead mount can't eat every thread.
func offMain<T: Sendable>(timeout: TimeInterval = 4, fallback: T, _ work: @escaping @Sendable () -> T) async -> T {
    guard stuckProbes.withLock({ $0 }) < 4 else { return fallback }
    return await withCheckedContinuation { cont in
        let state = OSAllocatedUnfairLock(initialState: 0)  // 0 waiting, 1 answered, 2 timed out
        DispatchQueue.global().async {
            let result = work()
            if state.withLock({ s in s == 0 ? { s = 1; return false }() : true }) {
                stuckProbes.withLock { $0 -= 1 }
            } else {
                cont.resume(returning: result)
            }
        }
        DispatchQueue.global().asyncAfter(deadline: .now() + timeout) {
            if state.withLock({ s in s == 0 ? { s = 2; return true }() : false }) {
                stuckProbes.withLock { $0 += 1 }
                cont.resume(returning: fallback)
            }
        }
    }
}

/// Whether the backup disk counts as connected after one probe. `answer` is nil when the probe timed out or was skipped: a slow NAS
/// (Time Machine on the same share) is not a missing one, so keep the last state and only give up after 3 silent probes in a row.
func ssdDecision(connected: Bool, checked: Bool, answer: Bool?, misses: Int) -> (connected: Bool, misses: Int) {
    if let answer { return (answer, 0) }
    let n = misses + 1
    return (checked && n < 3 ? connected : false, n)
}

/// Whether a queue paused for a missing volume can carry on: only when the root actually answered this round. A short drop pauses the
/// queue without `ssdConnected` ever going false, so waiting for a disconnected-to-connected flip would leave it stuck.
func shouldResumeForVolume(pausedForVolume: Bool, answer: Bool?) -> Bool { pausedForVolume && answer == true }

/// Whether to try mounting the network share again: the queue is paused for the volume, the root is really gone (a silent probe is a
/// slow share, not a missing one), we know the share URL, and the last try was over a minute ago.
func shouldRemount(pausedForVolume: Bool, answer: Bool?, shareURL: String?, lastTry: Date?, now: Date = .now) -> Bool {
    pausedForVolume && answer == false && shareURL != nil && lastTry.map { now.timeIntervalSince($0) >= 60 } != false
}

/// Mounts a network share with no UI. Saved Keychain credentials are used; if there are none it just fails (we never ask for a password).
@discardableResult func mountShare(_ url: String) async -> Bool {
    guard let u = URL(string: url) else { return false }
    let status: Int32 = (try? await offMainWrite {
        let opts = [kNAUIOptionKey: kNAUIOptionNoUI] as NSMutableDictionary
        var points: Unmanaged<CFArray>?
        return NetFSMountURLSync(u as CFURL, nil, nil, nil, opts, nil, &points)
    }) ?? -1
    if status != 0 { NSLog("Remount of the backup share failed (\(status))") }
    return status == 0
}

/// Blocking writes to the share, off the main thread and with no timeout: unlike a probe, a write must finish or throw, never be
/// abandoned half done. A GCD thread, not the Swift concurrency pool, so a hung SMB call can't starve the pool.
func offMainWrite<T>(_ work: @escaping () throws -> T) async throws -> T {
    try await withCheckedThrowingContinuation { cont in
        DispatchQueue.global().async { cont.resume(with: Result { try work() }) }
    }
}

/// `nameKey`s of destination paths that running jobs already own (chosen but maybe not on disk yet). Hold its lock only for set operations, never across file I/O.
let reservedDestinations = OSAllocatedUnfairLock(initialState: Set<String>())

enum DestinationPlan: Equatable {
    case alreadyThere(URL)  // an earlier run left this exact file; just mark it
    case fresh([URL])       // free names, one per file, same " (n)" suffix
}

/// Picks where a job writes and reserves the names so a concurrent job can't get the same ones.
/// `claimable`: nothing owns the same-named file in the DB and the item has no companions (see `exportOne`).
/// Disk checks run outside the lock: on a slow share one `stat` takes seconds, and the lock is also taken on the main thread
/// (releasing names). The lock only ever covers a check-and-insert on the set.
func planDestination(dir: URL, names: [String], claimable: Bool, expectedSize: Int64,
                     reserved: OSAllocatedUnfairLock<Set<String>>, fm: FileManager = .default) -> DestinationPlan {
    let existing = dir.appendingPathComponent(names[0])
    // A reserved name belongs to a running job (its fresh file, or one it is marking): never adopt it for another item.
    if claimable, (try? fm.attributesOfItem(atPath: existing.path)[.size] as? NSNumber)?.int64Value == expectedSize,
       reserved.withLock({ $0.insert(nameKey(existing.path)).inserted }) {
        return .alreadyThere(existing)
    }
    var n = 0
    while true {
        let urls = names.map { dir.appendingPathComponent(suffixedName($0, n)) }
        n += 1
        if urls.contains(where: { fm.fileExists(atPath: $0.path) }) { continue }
        // Limit: a job that renamed and released a name between the disk check and here leaves a taken name chosen; the rename's own name-taken retry catches it.
        if reserve(urls, in: reserved) { return .fresh(urls) }
    }
}

/// Reserves all of `urls` at once unless any is already reserved. Tiny critical section, no I/O.
private func reserve(_ urls: [URL], in reserved: OSAllocatedUnfairLock<Set<String>>) -> Bool {
    let keys = urls.map { nameKey($0.path) }
    return reserved.withLock { r in
        if keys.contains(where: r.contains) { return false }
        r.formUnion(keys)
        return true
    }
}

/// A rename that fails because the name exists (NSFileWriteFileExistsError).
func isNameTaken(_ error: NSError) -> Bool {
    error.domain == NSCocoaErrorDomain && error.code == NSFileWriteFileExistsError
}

/// Moves file i of the set to urls[i], one by one; if any fails, the ones already moved are put back and the error is rethrown.
func moveSetOrUndo(_ urls: [URL], move: (Int, URL) throws -> Void, undo: (Int, URL) -> Void) throws {
    var done = 0
    do {
        for (i, url) in urls.enumerated() { try move(i, url); done += 1 }
    } catch {
        for i in 0..<done { undo(i, urls[i]) }
        throw error
    }
}

let maxProbeSuffix = 1000

/// Tries the names " (1)", " (2)"... (the whole set shares the suffix) by renaming for real, since the rename is the only
/// trustworthy "is it free". Skips names a running job reserved, moves on at a name-taken error, and keeps the reservation of what it lands on.
/// Each candidate is reserved before its rename and the rename runs outside the lock, so a slow share never blocks other jobs.
func probeSuffixes(dir: URL, names: [String], reserved: OSAllocatedUnfairLock<Set<String>>, limit: Int = maxProbeSuffix,
                   move: (Int, URL) throws -> Void, undo: (Int, URL) -> Void) throws -> [URL] {
    for n in 1...limit {
        let urls = names.map { dir.appendingPathComponent(suffixedName($0, n)) }
        guard reserve(urls, in: reserved) else { continue }
        do {
            try moveSetOrUndo(urls, move: move, undo: undo)
            return urls
        } catch {
            let keys = urls.map { nameKey($0.path) }
            reserved.withLock { $0.subtract(keys) }
            if let e = error as NSError?, isNameTaken(e) { continue }
            throw error
        }
    }
    throw ExportError(String(localized: "No free name found after \(limit) tries for \(names[0])"))
}

enum FailureAction: Equatable { case requeueForPause, cancel, volumeGone, retry, fail }

/// What to do with a job whose export threw. The volume check comes before retry and fail: a vanished backup disk must
/// pause the queue, not fail thousands of jobs in seconds.
func failureAction(paused: Bool, jobCancelled: Bool, userCancelError: Bool, rootReachable: Bool,
                   autoRetry: Bool, retryable: Bool, attempts: Int) -> FailureAction {
    if paused && !jobCancelled { return .requeueForPause }
    if userCancelError || jobCancelled { return .cancel }
    if !rootReachable { return .volumeGone }
    if autoRetry && retryable && attempts < 3 { return .retry }
    return .fail
}

/// `found` is the persisted list of partials the exporter started; any that no running job is writing is a leftover.
func partialsToDelete(found: [String], inFlight: Set<String>) -> [String] {
    Array(Set(found.filter { $0.hasSuffix(".partial") && !inFlight.contains($0) })).sorted()
}

/// File name of the JPEG that replaces a RAW-only photo: its base name with ".JPG".
func replacementJPEGName(_ rawFilename: String) -> String { (rawFilename as NSString).deletingPathExtension + ".JPG" }

/// Writes bytes we already hold to `partial` the exporter's way: fsync to the disk itself, then re-read with the cache off; the
/// SHA-256 must equal the bytes' own. Returns that hash. Blocking: call it through `offMainWrite`.
func writeVerifiedPartial(_ data: Data, to partial: URL) throws -> String {
    guard FileManager.default.createFile(atPath: partial.path, contents: nil) else {
        throw ExportError(String(localized: "Couldn't create the file on the backup location"))
    }
    let h = try FileHandle(forWritingTo: partial)
    do {
        try h.write(contentsOf: data)
        _ = fcntl(h.fileDescriptor, F_FULLFSYNC)
        try h.close()
    } catch { try? h.close(); throw error }
    let hash = hex(SHA256.hash(data: data))
    guard try sha256OfFile(partial) == hash else {
        throw ExportError(String(localized: "The copy on the backup location isn't identical to the original (different fingerprint). It was deleted; back it up again."))
    }
    return hash
}

/// Renames `partial` to `final`, then sets the Finder created/modified dates to the photo's date (like osxphotos --touch-file).
/// The dates are cosmetic: a share that refuses them (Samba without macOS extensions) must not fail or undo a good copy.
func moveAndStamp(_ partial: URL, to final: URL, taken: Date?,
                  stamp: (Date, URL) throws -> Void = { d, u in try FileManager.default.setAttributes([.creationDate: d, .modificationDate: d], ofItemAtPath: u.path) }) throws {
    try FileManager.default.moveItem(at: partial, to: final)
    if let taken { try? stamp(taken, final) }
}

/// Renames the verified partial to `final`, never overwriting: if the name turns out taken, the next free " (n)" is probed by the
/// rename itself (the share's "exists" answer can't be trusted). Returns where it landed.
func renameIntoPlace(partial: URL, final: URL, taken: Date?) throws -> URL {
    let move: (Int, URL) throws -> Void = { _, url in try moveAndStamp(partial, to: url, taken: taken) }
    let undo: (Int, URL) -> Void = { _, url in try? FileManager.default.moveItem(at: url, to: partial) }
    do {
        try moveSetOrUndo([final], move: move, undo: undo)
        return final
    } catch let e as NSError where isNameTaken(e) {
        return try probeSuffixes(dir: final.deletingLastPathComponent(), names: [final.lastPathComponent], reserved: reservedDestinations, move: move, undo: undo)[0]
    }
}
