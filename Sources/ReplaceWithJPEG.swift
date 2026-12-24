import CoreImage
import CryptoKit
import Photos
import SwiftUI
import UniformTypeIdentifiers

/// "Replace with JPEG": a RAW+JPEG pair already on the SSD becomes a JPEG-only item in Photos, so iCloud stops storing the RAW.
/// The JPEG is imported from the SSD (never re-downloaded) with what Photos holds about the original copied over, then the
/// original pair goes to Recently Deleted. The RAW stays on the SSD.
/// A RAW-only photo (no JPEG pair) works the same, except the JPEG is the full-size image as Photos renders it.
extension Item {
    var isRawOnly: Bool { kinds?.contains("raw") == true && kinds?.contains("raw_jpeg") != true }
    /// What replacing this item frees in iCloud: the RAW behind a pair, or the whole file of a RAW-only photo.
    var replaceFreedBytes: Int64 { rawSize ?? (isRawOnly ? sizeBytes : 0) }
}

struct ReplacePlan: Identifiable {
    let id = UUID()
    var replace: [Item] = []      // create the JPEG-only item, then delete the pair
    var retryDelete: [Item] = []  // replaced before, but deleting the pair was cancelled: only delete
    var edited: [Item] = []       // edited in Photos: replaced only if the user ticks "replace anyway" (the edit is lost)
    var skipped: [(item: Item, why: String)] = []
    var rawBytes: Int64 { replace.reduce(0) { $0 + $1.replaceFreedBytes } + retryDelete.reduce(0) { $0 + $1.replaceFreedBytes } }
    var withPeople: Int { replace.filter { ($0.namedPeople ?? 0) > 0 }.count }
}

/// Same shot = same base filename (case-insensitive) and same capture date to the second.
func shotKey(_ item: Item) -> String {
    (((item.filename as NSString).deletingPathExtension).lowercased()) + "|" + String((item.date ?? "").prefix(19))
}

/// Shots that already have their own JPEG/HEIC asset in the library (a camera's RAW+JPEG imported as two assets): rendering
/// another JPEG from the RAW would only add a duplicate. Results of an earlier Replace (`replaces`) don't count.
/// Limit: only sees assets the tracker holds (small JPEGs under the size threshold aren't tracked), so it can miss some.
func separateJPEGShots<S: Sequence>(_ items: S) -> Set<String> where S.Element == Item {
    Set(items.filter {
        $0.inLibrary != false && $0.replaces == nil && $0.date != nil && !$0.isRawOnly && $0.kinds?.contains("raw_jpeg") != true
            && ["jpg", "jpeg", "heic"].contains(($0.filename as NSString).pathExtension.lowercased())
    }.map(shotKey))
}

/// `byID` resolves an earlier attempt: a JPEG-only item that Photos re-paired with the RAW (v0.30 imported from the file,
/// and Photos picked up the .ARW next to it). It is replaced again, checked against its original's RAW on the SSD.
func replacePlan(_ items: [Item], byID: [String: Item] = [:], shots knownShots: Set<String>? = nil) -> ReplacePlan {
    var plan = ReplacePlan()
    // The library-wide scan is only needed to judge RAW-only photos.
    let shots = knownShots ?? (items.contains { $0.isRawOnly } ? separateJPEGShots(byID.values) : [])
    for var item in items {
        if item.rawPath == nil, let root = item.replaces.flatMap({ byID[$0] }) {
            item.rawPath = root.rawPath
            item.rawSha256 = root.rawSha256
        }
        if item.replacedBy != nil {
            if item.inLibrary == false { plan.skipped.append((item, String(localized: "Already replaced"))) } else { plan.retryDelete.append(item) }
        } else if item.keepRaw == true {
            plan.skipped.append((item, String(localized: "You chose to keep it with its RAW")))
        } else if (item.kinds?.contains("raw_jpeg") != true && !item.isRawOnly) || item.shared == true {
            plan.skipped.append((item, String(localized: "Not a RAW photo")))
        } else if item.inLibrary == false {
            plan.skipped.append((item, String(localized: "No longer in Photos")))
        } else if item.isRawOnly && shots.contains(shotKey(item)) {
            plan.skipped.append((item, String(localized: "A JPEG of this photo is already in Photos: delete the RAW there")))
        } else if item.isRawOnly && (!item.isExported || item.exportedPath == nil || item.sha256 == nil) {
            plan.skipped.append((item, String(localized: "The RAW isn't on the backup location yet: back it up first")))
        } else if !item.isRawOnly && (!item.isExported || item.exportedPath == nil || item.rawPath == nil || item.sha256 == nil || item.rawSha256 == nil) {
            plan.skipped.append((item, String(localized: "JPEG and RAW aren't both on the backup location yet: back it up first")))
        } else if item.edited == true {
            plan.edited.append(item)
        } else {
            plan.replace.append(item)
        }
    }
    return plan
}

/// True when Replace would act on at least one of these (the same rules as the plan, stopping at the first hit): the right-click menu shows the command only then.
func hasReplaceable(_ items: [Item], byID: [String: Item]) -> Bool {
    let shots = items.contains { $0.isRawOnly } ? separateJPEGShots(byID.values) : []
    return items.contains {
        let plan = replacePlan([$0], byID: byID, shots: shots)
        return !plan.replace.isEmpty || !plan.retryDelete.isEmpty
    }
}

private final class Box: @unchecked Sendable { var id: String? }

/// Totals of one run, shared by the main loop and the photos finishing in the background.
private final class ReplaceRun { var toDelete: [String]; var failed = 0; init(toDelete: [String]) { self.toDelete = toDelete } }
private struct ReplaceFiles { let data: Data; let jpegHash: String?; var savedPath: String? = nil }  // no hash for a rendered JPEG until it is saved on the backup disk
private struct ReplaceImported { let oldID: String, newID: String, path: String?, jpegHash: String?, size: Int }

/// The record the script gets for one replaced photo. A path and hash mean the JPEG is already on the backup disk, so the new item counts as exported.
func replaceEntry(uuid: String, newUUID: String, size: Int, path: String?, sha256: String?) -> [String: String] {
    var entry = ["uuid": uuid, "new": newUUID, "size": String(size)]
    if let path, let sha256 { entry["path"] = path; entry["sha256"] = sha256 }
    return entry
}

/// A RAW-only photo's rendered JPEG goes next to its backed-up RAW.
func jpegFolder(forRawAt rawPath: String) -> URL { URL(fileURLWithPath: rawPath).deletingLastPathComponent() }

/// How many photos' files are read and hashed at once (the one importing plus the ones ahead). Bytes held in memory: at most this many JPEGs.
let replacePrefetchWindow = 3

/// Photos rejects one delete of thousands of assets (error 3300). Stay well under that, one macOS dialog per chunk.
let replaceDeleteChunkSize = 500

let sharedAlbumWhy = String(localized: "In a shared album: it doesn't use your iCloud storage")
extension PHAsset {
    /// Photos hides Hidden-album assets from a fetch unless asked; every lookup of the user's own asset must include them.
    static func fetchAssets(localIDs: [String]) -> PHFetchResult<PHAsset> {
        let options = PHFetchOptions()
        options.includeHiddenAssets = true
        return fetchAssets(withLocalIdentifiers: localIDs, options: options)
    }
}

/// A photo in a shared album is its own cloud-shared asset, not a library photo: it uses no iCloud storage, and Photos
/// won't let an app delete it (error 3300). PhotoKit doesn't list it under `fetchAssetCollectionsContaining`
/// (checked on a real one: empty), but its `sourceType` says it.
func sharedAlbumIDs(_ uuids: [String]) -> Set<String> {
    var found = Set<String>()
    PHAsset.fetchAssets(localIDs: uuids.map { $0 + "/L0/001" }).enumerateObjects { a, _, _ in
        if a.sourceType.contains(.typeCloudShared) { found.insert(String(a.localIdentifier.prefix { $0 != "/" })) }
    }
    return found
}
/// Shared-album photos to be replaced aren't touched at all: no read from the backup, no import.
func skippingSharedAlbum(_ plan: ReplacePlan, shared: Set<String>) -> ReplacePlan {
    var p = plan
    let moved = (p.replace + p.edited).filter { shared.contains($0.uuid) }
    p.replace.removeAll { shared.contains($0.uuid) }
    p.edited.removeAll { shared.contains($0.uuid) }
    p.skipped += moved.map { ($0, sharedAlbumWhy) }
    return p
}
func sharedAlbumNote(_ count: Int) -> String? {
    count == 0 ? nil : String(localized: "\(count) are shared-album photos: left as they are (they don't use your iCloud storage)")
}
enum DeleteResult { case deleted, cancelled, failed }
struct DeleteOutcome: Equatable { var moved: [String] = [], failed: [String] = [], cancelled: [String] = [] }

/// Deletes `ids` in chunks. A failed chunk is split in halves and retried down to single assets, so one undeletable asset
/// can't block the rest. A cancel stops everything: what hasn't been tried yet comes back in `cancelled`.
func deleteInChunks(_ ids: [String], chunkSize: Int = replaceDeleteChunkSize,
                    willStart: (Int, Int) -> Void = { _, _ in }, delete: ([String]) async -> DeleteResult) async -> DeleteOutcome {
    var out = DeleteOutcome()
    let chunks = stride(from: 0, to: ids.count, by: chunkSize).map { Array(ids[$0..<min($0 + chunkSize, ids.count)]) }
    for (i, chunk) in chunks.enumerated() {
        willStart(i + 1, chunks.count)
        var pending = [chunk]   // next piece on top
        while let piece = pending.popLast() {
            switch await delete(piece) {
            case .deleted: out.moved += piece
            case .cancelled:
                out.cancelled = piece + pending.reversed().flatMap { $0 } + chunks[(i + 1)...].flatMap { $0 }
                return out
            case .failed:
                if piece.count == 1 { out.failed += piece } else {
                    let half = piece.count / 2
                    pending.append(Array(piece[half...])); pending.append(Array(piece[..<half]))
                }
            }
        }
    }
    return out
}

/// Whether the loop takes the next photo: Stop beats Pause, and Pause only holds between photos.
enum ReplaceGate { case run, hold, stop }
func replaceGate(paused: Bool, stopRequested: Bool) -> ReplaceGate { stopRequested ? .stop : paused ? .hold : .run }

/// Which of the next photos (in order, the current one first) still need their files read.
func nextToPrefetch(queued: [String], started: Set<String>, window: Int) -> [String] {
    queued.prefix(window).filter { !started.contains($0) }
}

/// One photo in a Replace run, shown in the Exports panel.
@Observable final class ReplaceJob: Identifiable {
    enum State: Equatable { case queued, checking, importing, copyingInfo, done, onlyDelete, skipped(String), failed(String), cancelled }
    let item: Item
    var state: State
    let allowEdited: Bool  // the user chose to replace it although it was edited in Photos
    var id: String { item.id }
    init(_ item: Item, _ state: State = .queued, allowEdited: Bool = false) { self.item = item; self.state = state; self.allowEdited = allowEdited }
}

extension Store {
    func planReplace(_ ids: [String]) {
        replaceLog = []
        let plan = replacePlan(ids.compactMap { byID[$0] }, byID: byID)
        replacePlanned = skippingSharedAlbum(plan, shared: sharedAlbumIDs((plan.replace + plan.edited).map(\.uuid)))
    }

    /// Runs in the Exports panel like an export: the sheet closes, each photo shows its step, a sound plays at the end.
    /// "Keep JPEG + RAW" for edited photos: recorded so the RAW + JPEG list and Replace leave them alone.
    func keepRaw(_ items: [Item]) async {
        guard !items.isEmpty else { return }
        var lastLine = ""
        if await runScript(["keep-raw"] + items.map(\.uuid), onLine: { lastLine = $0 }) == 0 {
            logActivity(String(localized: "Keep with RAW"), summary: String(localized: "\(items.count) kept as JPEG + RAW"), symbol: "camera.aperture", items.map { "✓ " + $0.filename })
            await load()
        } else {
            status = String(localized: "Couldn't save your choice: \(lastLine)")
        }
    }

    func runReplace(_ plan: ReplacePlan, includeEdited: Bool = false) {
        replacing = true
        replaceStopRequested = false
        replacePaused = false
        replaceLog = []
        replaceFinish = nil
        replaceSamples = [(.now, 0)]
        replaceBytes = 0
        let editedWhy = String(localized: "Edited in Photos: the edit would be lost")
        let skipped = plan.skipped + (includeEdited ? [] : plan.edited.map { ($0, editedWhy) })
        replaceProblem = nil
        replaceJobs = plan.replace.map { ReplaceJob($0) } + (includeEdited ? plan.edited.map { ReplaceJob($0, allowEdited: true) } : [])
            + plan.retryDelete.map { ReplaceJob($0, .onlyDelete) } + skipped.map { ReplaceJob($0.item, .skipped($0.why)) }
        Task {
            // Already replaced earlier: only the delete is left, so leave out the shared-album ones now.
            let shared = sharedAlbumIDs(plan.retryDelete.map(\.uuid))
            for job in replaceJobs where shared.contains(job.item.uuid) { job.state = .skipped(sharedAlbumWhy) }
            let run = ReplaceRun(toDelete: plan.retryDelete.map(\.uuid).filter { !shared.contains($0) })
            var work = replaceJobs.filter { $0.state == .queued }
            // Once per run, before anything is imported: fails here if macOS hasn't allowed this app to control Photos.
            var denied: AppError?
            #if !APP_STORE
            if !work.isEmpty { do { try appleScript(#"tell application "Photos" to get count of albums"#) } catch { denied = AppError.automationDenied.with(details: error.localizedDescription) } }
            #endif
            if let denied {
                replaceProblem = denied
                for job in work {
                    run.failed += 1
                    job.state = .failed(denied.title)
                    replaceLog.append("✗ \(job.item.filename): \(denied.rowText)")
                }
                work = []
            }
            var prefetch: [String: Task<ReplaceFiles, Error>] = [:]
            var finishing: [Task<Void, Never>] = []
            for (i, job) in work.enumerated() {
                // Pause holds between photos: what is in flight (import, record, copy) finishes first, and no new read starts.
                while replaceGate(paused: replacePaused, stopRequested: replaceStopRequested) == .hold {
                    for t in finishing { await t.value }
                    finishing = []
                    // Reads started ahead also touch the share: held means none of them is still running.
                    for t in prefetch.values { _ = await t.result }
                    replaceHeld = true
                    try? await Task.sleep(for: .milliseconds(300))
                }
                replaceHeld = false
                if replaceGate(paused: replacePaused, stopRequested: replaceStopRequested) == .stop { job.state = .cancelled; continue }
                // Read and hash the next few photos' files while this one imports, so the share is busy during the import.
                let ahead = nextToPrefetch(queued: work[i...].map(\.id), started: Set(prefetch.keys), window: replacePrefetchWindow)
                for j in work[i...] where ahead.contains(j.id) {
                    j.state = .checking
                    prefetch[j.id] = Task { try await self.verifyFiles(j.item) }
                }
                do {
                    var files = try await prefetch.removeValue(forKey: job.id)!.value
                    // RAW-only: the JPEG is saved and verified on the backup disk first, so a failed write changes nothing in Photos.
                    if job.item.isRawOnly { files = try await saveBesideRaw(job.item, files) }
                    let imported: ReplaceImported
                    do { imported = try await importOne(job, files) } catch {
                        // Nothing was recorded for this file, and it is our own verified write: leaving it would be an orphan.
                        // (If only the record fails later, the file stays: the next export of the new photo adopts it by name and size.)
                        if let saved = files.savedPath { try? await offMainWrite { try FileManager.default.removeItem(atPath: saved) } }
                        throw error
                    }
                    finishing.append(Task { await self.finishReplace(job, imported, run) })
                } catch {
                    run.failed += 1
                    job.state = .failed(error.localizedDescription)
                    replaceLog.append("✗ \(job.item.filename): \(error.localizedDescription)")
                }
            }
            for t in finishing { await t.value }
            var failed = run.failed
            let toDelete = run.toDelete
            let sharedNote = sharedAlbumNote(shared.count)
            // Even after Stop: the photos already imported are recorded, so their originals go too (no duplicates left).
            if !toDelete.isEmpty {
                let names = Dictionary(replaceJobs.map { ($0.item.uuid, $0.item.filename) }, uniquingKeysWith: { a, _ in a })
                let outcome = await deleteInChunks(toDelete, willStart: { n, of in
                    self.replaceFinish = String(localized: "Confirm in the macOS dialog (\(n) of \(of))…")
                }, delete: { ids in
                    let assets = PHAsset.fetchAssets(localIDs: ids.map { $0 + "/L0/001" })
                    do {
                        try await PHPhotoLibrary.shared().performChanges { PHAssetChangeRequest.deleteAssets(assets) }
                        return .deleted
                    } catch {
                        return (error as NSError).domain == PHPhotosErrorDomain && (error as NSError).code == PHPhotosError.userCancelled.rawValue ? .cancelled : .failed
                    }
                })
                failed += outcome.failed.count + (outcome.cancelled.isEmpty ? 0 : 1)
                #if APP_STORE
                // Only the originals Photos confirmed; the scan here never marks deletions itself.
                if !outcome.moved.isEmpty { _ = await runScript(["mark-deleted"] + outcome.moved, onLine: { _ in }) }
                #endif
                let moved = String(localized: "Moved \(outcome.moved.count) originals to Recently Deleted. Empty it in Photos to free the iCloud space.")
                if outcome.failed.isEmpty && outcome.cancelled.isEmpty {
                    replaceFinish = [moved, sharedNote].compactMap { $0 }.joined(separator: " ")
                } else {
                    var parts = [outcome.moved.isEmpty ? "" : moved]
                    if !outcome.cancelled.isEmpty {
                        parts.append(String(localized: "You cancelled the macOS dialog: \(outcome.cancelled.count) originals weren't deleted. Run Replace again on them to delete them."))
                    }
                    if !outcome.failed.isEmpty {
                        let list = outcome.failed.map { names[$0] ?? $0 }.joined(separator: ", ")
                        parts.append(String(localized: "\(outcome.failed.count) couldn't be deleted: \(list). The JPEG-only copies are in Photos; run Replace again on the originals to delete them."))
                    }
                    replaceFinish = (parts + [sharedNote ?? ""]).filter { !$0.isEmpty }.joined(separator: " ")
                }
            } else {
                replaceFinish = sharedNote ?? String(localized: "Nothing was replaced.")
            }
            let done = replaceJobs.filter { $0.state == .done || $0.state == .onlyDelete }.count
            logActivity(String(localized: "Replace with JPEG"),
                        summary: String(localized: "\(done) replaced · \(skipped.count) skipped · \(failed) failed"), symbol: "arrow.triangle.swap",
                        replaceLog + skipped.map { "– \($0.item.filename): \($0.why)" } + [replaceFinish ?? ""])
            await load()
            replacing = false
            replaceHeld = false
            if replaceQuitAfter { NSApp.reply(toApplicationShouldTerminate: true); return }
            if failed > 0 {
                NSSound(named: "Basso")?.play()
                NSApp.requestUserAttention(.criticalRequest)
            } else {
                NSSound(named: "Glass")?.play()
            }
        }
    }

    func pauseReplace() { replacePaused = true }

    func resumeReplace() {
        replacePaused = false
        replaceSamples = [(.now, replaceBytes)]  // the time on hold mustn't drag the speed down
    }

    func stopReplace() { replaceStopRequested = true }

    /// Reads the JPEG and hashes both files off the main thread. Both hashes must equal what the export recorded before the
    /// original goes away. The JPEG goes to Photos as bytes, not as a file: given a file, Photos finds the .ARW next to it and pairs them again.
    private func verifyFiles(_ item: Item) async throws -> ReplaceFiles {
        if item.isRawOnly { return try await verifyRawAndRender(item) }
        let jpeg = URL(fileURLWithPath: item.exportedPath!, isDirectory: false), raw = URL(fileURLWithPath: item.rawPath!, isDirectory: false)
        let (data, jHash, rHash) = try await offMainWrite { () -> (Data, String, String) in
            let d = try Data(contentsOf: jpeg)
            return (d, hex(SHA256.hash(data: d)), try sha256OfFile(raw))
        }
        guard jHash == item.sha256, rHash == item.rawSha256 else {
            throw ExportError(String(localized: "The JPEG or RAW on the backup location changed since it was backed up. Nothing was done; run Check Backup."))
        }
        return ReplaceFiles(data: data, jpegHash: jHash)
    }

    /// RAW-only: the backed-up RAW must still hash to what the export recorded (it is the only copy left once the original goes),
    /// then Photos renders the JPEG.
    private func verifyRawAndRender(_ item: Item) async throws -> ReplaceFiles {
        let raw = URL(fileURLWithPath: item.exportedPath!, isDirectory: false)
        let hash = try await offMainWrite { try sha256OfFile(raw) }
        guard hash == item.sha256 else {
            throw ExportError(String(localized: "The RAW on the backup location changed since it was backed up. Nothing was done; run Check Backup."))
        }
        guard let asset = PHAsset.fetchAssets(localIDs: [item.uuid + "/L0/001"]).firstObject else {
            throw ExportError(String(localized: "No longer in Photos"))
        }
        return ReplaceFiles(data: try await renderedJPEG(of: asset, metadataFrom: raw), jpegHash: nil)
    }

    /// Writes the rendered JPEG next to the backed-up RAW with the exporter's safe write (partial, fsync, re-read and compare, rename).
    /// The same `Data` is imported afterwards, so a later Verify of the new photo matches.
    private func saveBesideRaw(_ item: Item, _ files: ReplaceFiles) async throws -> ReplaceFiles {
        let dir = jpegFolder(forRawAt: item.exportedPath!), name = replacementJPEGName(item.filename)
        let taken = PHAsset.fetchAssets(localIDs: [item.uuid + "/L0/001"]).firstObject?.creationDate
        let data = files.data
        // Name choice and reservation under the shared lock, so a running export can't pick the same one.
        let final = try await offMainWrite {
            reservedDestinations.withLock { planDestination(dir: dir, names: [name], claimable: false, expectedSize: 0, reserved: &$0) }
        }
        guard case .fresh(let urls) = final else { throw ExportError("") }
        var landed = urls[0]
        let partial = landed.appendingPathExtension("partial")
        knownPartials.insert(partial.path)
        inFlightPartials.insert(partial.path)
        defer {
            let release = [landed.path, urls[0].path]
            reservedDestinations.withLock { $0.subtract(release.map(nameKey)) }
            inFlightPartials.remove(partial.path)
        }
        do {
            let (hash, url) = try await offMainWrite { () -> (String, URL) in
                let hash = try writeVerifiedPartial(data, to: partial)
                return (hash, try renameIntoPlace(partial: partial, final: urls[0], taken: taken))
            }
            landed = url
            knownPartials.remove(partial.path)
            return ReplaceFiles(data: data, jpegHash: hash, savedPath: url.path)
        } catch {
            try? await offMainWrite { try FileManager.default.removeItem(at: partial) }
            knownPartials.remove(partial.path)
            throw error
        }
    }

    /// Imports the checked JPEG into Photos. Runs one at a time; recording and copying the title continue in `finishReplace`.
    private func importOne(_ job: ReplaceJob, _ files: ReplaceFiles) async throws -> ReplaceImported {
        let item = job.item
        guard let old = PHAsset.fetchAssets(localIDs: [item.uuid + "/L0/001"]).firstObject else {
            throw ExportError(String(localized: "No longer in Photos"))
        }
        // Checked live too: the DB's "edited" is only as fresh as the last Sync.
        if !job.allowEdited, PHAssetResource.assetResources(for: old).contains(where: { $0.type == .adjustmentData || $0.type == .fullSizePhoto }) {
            throw ExportError(String(localized: "Edited in Photos: the edit would be lost"))
        }
        var albums: [PHAssetCollection] = []
        PHAssetCollection.fetchAssetCollectionsContaining(old, with: .album, options: nil).enumerateObjects { c, _, _ in
            if c.assetCollectionSubtype == .albumRegular { albums.append(c) }  // the user's own albums; shared/smart ones can't take it
        }
        job.state = .importing
        #if APP_STORE
        let info = ReplaceInfo(of: old)
        #endif
        let created = Box()
        try await PHPhotoLibrary.shared().performChanges {
            let req = PHAssetCreationRequest.forAsset()
            let opts = PHAssetResourceCreationOptions()
            opts.originalFilename = item.isRawOnly ? replacementJPEGName(item.filename) : item.filename
            req.addResource(with: .photo, data: files.data, options: opts)
            req.creationDate = old.creationDate  // as shown in Photos, including any date/place the user adjusted there
            req.location = old.location
            req.isFavorite = old.isFavorite
            req.isHidden = old.isHidden
            #if APP_STORE
            // Title can't be written through PhotoKit; caption and keywords can, from macOS 27.
            #if compiler(>=6.4)  // SDK 27 (Xcode 27); older SDKs lack the API, so caption and keywords are skipped
            if #available(macOS 27, *) {
                req.caption = info.caption
                info.keywords.forEach(req.addKeyword)
            }
            #endif
            #endif
            guard let placeholder = req.placeholderForCreatedAsset else { return }
            created.id = placeholder.localIdentifier
            for album in albums { PHAssetCollectionChangeRequest(for: album)?.addAssets([placeholder] as NSArray) }
        }
        guard let newID = created.id, let new = PHAsset.fetchAssets(localIDs: [newID]).firstObject else {
            throw ExportError(String(localized: "Photos didn't create the new photo"))
        }
        // The whole point: the new photo must not carry a RAW. If it does, keep the original and say so.
        if PHAssetResource.assetResources(for: new).contains(where: { $0.type == .alternatePhoto }) {
            throw ExportError(String(localized: "Photos attached the RAW to the new photo again. The original was kept; delete the new copy in Photos."))
        }
        // A rendered JPEG must really be a JPEG: Photos could keep the RAW's type for it.
        if item.isRawOnly, PHAssetResource.assetResources(for: new).first(where: { $0.type == .photo })?.uniformTypeIdentifier != UTType.jpeg.identifier {
            throw ExportError(String(localized: "The new photo isn't a JPEG. The original was kept; delete the new copy in Photos."))
        }
        return ReplaceImported(oldID: old.localIdentifier, newID: newID, path: files.savedPath ?? item.exportedPath!, jpegHash: files.jpegHash, size: files.data.count)
    }

    /// Records the import (coalesced with the other photos finishing), then copies title, caption and keywords. The photo counts as
    /// replaced, and its original may go to the trash, only after the record is written: a retry must never import a second copy.
    private func finishReplace(_ job: ReplaceJob, _ imp: ReplaceImported, _ run: ReplaceRun) async {
        do {
            let newUUID = String(imp.newID.prefix { $0 != "/" })
            let entry = replaceEntry(uuid: job.item.uuid, newUUID: newUUID, size: imp.size, path: imp.path, sha256: imp.jpegHash)
            let (code, lastLine) = await submitMark(entry, command: "mark-replaced-batch")
            guard code == 0 else {
                throw ExportError(String(localized: "The JPEG-only photo was created but couldn't be recorded (\(lastLine)). The original was kept."))
            }
            #if !APP_STORE
            job.state = .copyingInfo
            try await copyInfo(from: imp.oldID, to: imp.newID)
            #endif
            run.toDelete.append(job.item.uuid)
            job.state = .done
            replaceLog.append("✓ \(job.item.filename)")
            recordReplaced(job.item.totalSize)
        } catch {
            run.failed += 1
            job.state = .failed(error.localizedDescription)
            replaceLog.append("✗ \(job.item.filename): \(error.localizedDescription)")
        }
    }

    private func recordReplaced(_ size: Int64) {
        replaceBytes += size
        replaceSamples.append((.now, replaceBytes))
        replaceSamples.removeAll { $0.date < .now.addingTimeInterval(-etaWindow) }
    }

    #if !APP_STORE
    /// Title, caption and keywords: PhotoKit can't write them; Photos' AppleScript can. Nothing to copy means no write and no waiting.
    private func copyInfo(from oldID: String, to newID: String) async throws {
        let hasInfo = try appleScript("""
        tell application "Photos"
            set o to media item id "\(oldID)"
            set t to name of o
            set d to description of o
            set k to keywords of o
            if t is missing value and d is missing value and (k is missing value or k is {}) then return "none"
            return "copy"
        end tell
        """)
        guard hasInfo == "copy" else { return }
        // The new item can take a moment to show up in Photos' AppleScript.
        let copy = """
        tell application "Photos"
            set o to media item id "\(oldID)"
            set n to media item id "\(newID)"
            set t to name of o
            if t is not missing value then set name of n to t
            set d to description of o
            if d is not missing value then set description of n to d
            set k to keywords of o
            if k is not missing value then set keywords of n to k
        end tell
        """
        for attempt in 1...5 {
            do { try appleScript(copy); return } catch where attempt < 5 { try await Task.sleep(for: .seconds(2)) }
        }
    }

    /// Limit: NSAppleScript runs on the main thread (a fraction of a second per photo); move it off if big batches stutter.
    @discardableResult
    private func appleScript(_ source: String) throws -> String? {
        var error: NSDictionary?
        let result = NSAppleScript(source: source)?.executeAndReturnError(&error)
        if let error {
            throw ExportError(String(localized: "Couldn't read or write the title in Photos (\(error[NSAppleScript.errorMessage] as? String ?? "?")). Allow Spare Roll in System Settings → Privacy & Security → Automation."))
        }
        return result?.stringValue
    }
    #endif
}

/// Caption and keywords of the photo being replaced, for the App Store build (PhotoKit, macOS 27+).
struct ReplaceInfo: Equatable {
    var caption: String?
    var keywords: [String]
    init(caption: String?, keywords: [String]) {
        let c = caption?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.caption = c?.isEmpty == false ? c : nil
        self.keywords = keywords.filter { !$0.isEmpty }
    }
    init(of asset: PHAsset) {
        #if compiler(>=6.4)  // SDK 27 (Xcode 27) only
        if #available(macOS 27, *) {
            let m = asset.extendedMetadata
            self.init(caption: m.caption, keywords: m.keywords)
            return
        }
        #endif
        self.init(caption: nil, keywords: [])
    }
}

struct ReplaceSheet: View {
    @Environment(Store.self) private var store
    @Environment(\.dismiss) private var dismiss
    let plan: ReplacePlan
    private enum EditedChoice: Hashable { case skip, replace, keep }
    @State private var editedChoice = EditedChoice.skip
    @State private var confirmEdited = false
    private var includeEdited: Bool { editedChoice == .replace }
    private var allRawOnly: Bool { plan.edited.allSatisfy(\.isRawOnly) }
    private var rawOnly: Int { (plan.replace + plan.retryDelete).filter(\.isRawOnly).count }
    private var pairs: Int { plan.replace.count + plan.retryDelete.count - rawOnly }

    private func note(_ symbol: String, _ text: LocalizedStringKey) -> some View {
        Label { Text(text).fixedSize(horizontal: false, vertical: true) } icon: { Image(systemName: symbol).foregroundStyle(Color.accentColor) }
    }

    var body: some View {
        let count = plan.replace.count + plan.retryDelete.count + (includeEdited ? plan.edited.count : 0)
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Replace with JPEG").font(.title2.bold())
                Text("Free up iCloud space").foregroundStyle(.secondary)
            }
            Label { Text("The RAW file will exist only on your Backup Location.").bold() }
                icon: { Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange) }
            if pairs > 0 { note("checkmark.circle.fill", "\(pairs) RAW + JPEG pairs: the camera JPEG is imported, with its date, place and albums kept") }
            if rawOnly > 0 { note("r.square", "\(rawOnly) RAW-only photos: Photos renders a JPEG, saved beside the RAW") }
            #if APP_STORE
            note("text.badge.checkmark", "The title is not copied: apps can't write it in Photos. Before macOS 27, the caption and keywords aren't copied either.")
            #endif
            note("exclamationmark.shield", "A backup is a second copy. Keep one more copy somewhere else too, before you free any iCloud space.")
            if count > 0 || plan.edited.isEmpty { note("icloud", "Frees about \(bytes(plan.rawBytes + (includeEdited ? plan.edited.reduce(0) { $0 + $1.replaceFreedBytes } : 0))) in iCloud after Recently Deleted clears (30 days). Originals go to Recently Deleted; macOS asks you to confirm.") }
            if plan.withPeople > 0 {
                Label("\(plan.withPeople) have people with names: Photos finds the faces again, but may not name them.", systemImage: "person.crop.circle.badge.exclamationmark")
                    .foregroundStyle(.orange)
            }
            if !plan.edited.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    Label("\(plan.edited.count) of these photos were edited in Photos", systemImage: "wand.and.stars")
                        .font(.headline).foregroundStyle(.orange)
                    if allRawOnly {
                        Text("Photos renders the JPEG with your edits included. Choose what to do with them:").fixedSize(horizontal: false, vertical: true)
                    } else {
                        Text("Replacing uses the JPEG as it came out of the camera, so what you changed in Photos (crop, light, color, filters) would be lost. Choose what to do with them:")
                            .fixedSize(horizontal: false, vertical: true)
                        if plan.edited.contains(where: \.isRawOnly) {
                            Text("For RAW-only photos, Replace anyway makes the JPEG with your edits included.").fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    Text(plan.edited.map(\.filename).joined(separator: ", ")).font(.caption.monospaced()).foregroundStyle(.secondary).lineLimit(3)
                    Picker("Edited photos", selection: $editedChoice) {
                        Label("Skip for now", systemImage: "forward").tag(EditedChoice.skip)
                        Label(allRawOnly ? "Replace anyway (edits baked into the JPEG)" : plan.edited.contains(where: \.isRawOnly) ? "Replace anyway" : "Replace anyway (the edits are lost)", systemImage: "pencil.slash").tag(EditedChoice.replace)
                        Label("Keep JPEG + RAW and don't offer them again", systemImage: "camera.aperture").tag(EditedChoice.keep)
                    }
                    .pickerStyle(.radioGroup).labelsHidden()
                }
                .padding(12)
                .background(.orange.opacity(0.1), in: RoundedRectangle(cornerRadius: 8))
                .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(.orange.opacity(0.4)))
            }
            if !plan.skipped.isEmpty {
                Text("Skipped: \(plan.skipped.count)").font(.headline)
                List(plan.skipped, id: \.item.id) { s in
                    VStack(alignment: .leading, spacing: 1) {
                        Text(s.item.filename).fontWeight(.medium)
                        Text(s.why).font(.caption).foregroundStyle(.secondary)
                    }
                }
                .frame(minHeight: 120, maxHeight: 220)
            }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button(count == 0 && editedChoice == .keep ? String(localized: "Keep \(plan.edited.count)") : String(localized: "Replace \(count)")) {
                    if includeEdited { confirmEdited = true; return }
                    let keep = editedChoice == .keep ? plan.edited : []
                    Task { await store.keepRaw(keep); if count > 0 { store.runReplace(plan) } }
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .disabled((count == 0 && editedChoice != .keep) || store.exporting || store.syncing || store.replacing)
            }
        }
        .alert("Replace \(plan.edited.count) edited photos?", isPresented: $confirmEdited) {
            Button("Cancel", role: .cancel) {}
            Button("Replace and Lose Edits", role: .destructive) { store.runReplace(plan, includeEdited: true); dismiss() }
        } message: {
            Text("The new photo is the camera's JPEG as it came out, without what you changed in Photos (crop, light, color, filters, straightening). The edited version goes to Recently Deleted with the original and is gone for good when you empty it. The original JPEG and RAW stay on the backup location, so you can edit them again.")
        }
        .padding(24)
        .frame(width: 560)
    }
}

/// The Replace run at the top of the Exports panel.
struct ReplaceQueueSection: View {
    @Environment(Store.self) private var store

    var body: some View {
        let jobs = store.replaceJobs
        let work = jobs.filter { if case .skipped = $0.state { false } else { true } }
        let finished = work.filter { [.done, .onlyDelete, .cancelled].contains($0.state) || { if case .failed = $0.state { true } else { false } }($0) }.count
        let failed = work.filter { if case .failed = $0.state { true } else { false } }.count
        // Bytes still to read: what the export-style estimate divides by the speed.
        let remaining = work.filter { [.queued, .checking, .importing, .copyingInfo].contains($0.state) }.reduce(Int64(0)) { $0 + $1.item.totalSize }
        VStack(alignment: .leading, spacing: 8) {
            Label { Text("Replace with JPEG · \(finished) of \(work.count)") } icon: {
                if store.replacing { Image(systemName: "arrow.triangle.2.circlepath").foregroundStyle(.blue) }
                else if failed > 0 { Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange) }
                else { Image(systemName: "checkmark.circle.fill").foregroundStyle(.green) }
            }.font(.headline)
            ProgressView(value: work.isEmpty ? 1 : Double(finished) / Double(work.count))
            if store.replacing && !store.replaceStopRequested {
                if store.replacePaused {
                    Text("Paused").font(.subheadline).foregroundStyle(.secondary)
                } else if let e = exportEstimate(samples: store.replaceSamples, now: .now, remaining: remaining) {
                    Text("About \(timeLeftText(e.seconds)) left").font(.subheadline).foregroundStyle(.secondary)
                } else if finished < work.count {
                    Text("Calculating time left…").font(.subheadline).foregroundStyle(.secondary)
                }
            }
            if let problem = store.replaceProblem { ErrorCard(error: problem) }
            if let finish = store.replaceFinish {
                Text(finish).font(.callout).foregroundStyle(.secondary)  // no fixedSize: it made the window size itself for a 0-wide column (1,500+ pt tall)
            }
            HStack {
                if store.replacing {
                    if store.replacePaused { Button("Resume") { store.resumeReplace() } } else { Button("Pause") { store.pauseReplace() } }
                    Button("Stop", role: .destructive) { store.stopReplace() }.disabled(store.replaceStopRequested)
                } else {
                    Button("Clear") { store.replaceJobs = []; store.replaceFinish = nil; store.replaceProblem = nil }
                }
                Spacer()
                Button("History") { store.showActivity = true }.buttonStyle(.link)
            }
            List(jobs) { ReplaceJobRow(job: $0) }.listStyle(.inset).frame(minHeight: 120, maxHeight: 280)
        }
    }
}

struct ReplaceJobRow: View {
    let job: ReplaceJob

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(job.item.filename).fontWeight(.medium)
            switch job.state {
            case .queued: Text("Waiting").font(.caption).foregroundStyle(.secondary)
            case .checking: step("Checking the files on the backup location…")
            case .importing: step("Importing the JPEG into Photos…")
            case .copyingInfo: step("Copying title, caption and keywords…")
            case .done: Label("Replaced", systemImage: "checkmark.circle.fill").font(.caption).foregroundStyle(.green)
            case .onlyDelete: Label("Already imported: only the original is deleted", systemImage: "checkmark.circle").font(.caption).foregroundStyle(.green)
            case .skipped(let why): Label(why, systemImage: "forward.fill").font(.caption).foregroundStyle(.orange)
            case .failed(let msg): Label(msg, systemImage: "exclamationmark.triangle.fill").font(.caption).foregroundStyle(.red)
            case .cancelled: Label("Cancelled", systemImage: "xmark.circle").font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 2)
        .contextMenu { Button("Copy Name") { copyNames([job.item.filename]) } }
    }

    private func step(_ text: LocalizedStringKey) -> some View {
        HStack(spacing: 6) { ProgressView().controlSize(.mini); Text(text).font(.caption).foregroundStyle(.secondary) }
    }
}

/// Photos' own full-size render of an asset (edits included), as JPEG. For an unedited RAW-only asset the "current" image data
/// can be the RAW bytes themselves, so there are three sources, each refused when it is RAW (ImageIO would decode a RAW without
/// Photos' adjustments, which is not the picture Photos shows): the image data, the content-editing input's full-size file, and a
/// full-size `requestImage` bitmap encoded with the metadata of the bytes from the first step.
/// Whatever the source of the render, the result gets the camera metadata of `metadataFrom` (the RAW file), because the renders
/// come back without Model, exposure, lens or date.
func renderedJPEG(of asset: PHAsset, metadataFrom file: URL) async throws -> Data {
    let jpeg = try await renderedJPEG(of: asset, rawFile: file)
    guard let merged = jpegData(jpeg, withMetadataOf: file) else {
        throw ExportError(String(localized: "Couldn't copy the camera info to the JPEG"))
    }
    return merged
}

/// What went wrong in one source, in a few words: PhotoKit's error, degraded, cancelled and in-iCloud flags from an info dictionary.
func photoKitNote(_ info: [AnyHashable: Any]?) -> String {
    guard let info else { return "" }
    var parts: [String] = []
    if let e = (info[PHImageErrorKey] ?? info[PHContentEditingInputErrorKey]) as? NSError { parts.append("error \(e.domain) \(e.code)") }
    if info[PHImageResultIsDegradedKey] as? Bool == true { parts.append("degraded") }
    if info[PHImageCancelledKey] as? Bool == true || info[PHContentEditingInputCancelledKey] as? Bool == true { parts.append("cancelled") }
    if info[PHImageResultIsInCloudKey] as? Bool == true || info[PHContentEditingInputResultIsInCloudKey] as? Bool == true { parts.append("in iCloud") }
    return parts.joined(separator: ", ")
}

/// "1500×1000, too small" or "6000×4000, ok" against the asset's stored size.
func sizeNote(width: Int, height: Int, expectedWidth: Int, expectedHeight: Int) -> String {
    "\(width)×\(height), " + (isFullSize(width: width, height: height, expectedWidth: expectedWidth, expectedHeight: expectedHeight) ? "ok" : "too small") + " (asset \(expectedWidth)×\(expectedHeight))"
}

/// The error text: the fixed sentence plus one short reason per source that was tried, empty reasons left out.
func renderFailureMessage(_ notes: [(source: String, why: String)]) -> String {
    let base = String(localized: "Photos couldn't render the photo as a JPEG")
    let reasons = notes.filter { !$0.why.isEmpty }.map { "\($0.source): \($0.why)" }
    return reasons.isEmpty ? base : base + " (" + reasons.joined(separator: "; ") + ")"
}

private func renderedJPEG(of asset: PHAsset, rawFile: URL) async throws -> Data {
    var notes: [(source: String, why: String)] = []
    let (ew, eh) = (asset.pixelWidth, asset.pixelHeight)
    let options = PHImageRequestOptions()
    options.version = .current
    options.deliveryMode = .highQualityFormat
    options.isNetworkAccessAllowed = true
    let (data, uti, dataInfo): (Data?, String?, [AnyHashable: Any]?) = await withCheckedContinuation { cont in
        PHImageManager.default().requestImageDataAndOrientation(for: asset, options: options) { data, uti, _, info in cont.resume(returning: (data, uti, info)) }
    }
    if let data, !isRaw(uti), let jpeg = jpegData(from: data, uti: uti), isFullSize(jpeg, of: asset) { return jpeg }
    notes.append(("data", data == nil ? ["no data", photoKitNote(dataInfo)].filter { !$0.isEmpty }.joined(separator: ", ")
                  : isRaw(uti) ? "RAW" : ["\(uti ?? "unknown type") not full size or not decodable", photoKitNote(dataInfo)].filter { !$0.isEmpty }.joined(separator: ", ")))

    let editing = PHContentEditingInputRequestOptions()
    editing.isNetworkAccessAllowed = true
    editing.canHandleAdjustmentData = { _ in false }
    let (url, editInfo): (URL?, [AnyHashable: Any]) = await withCheckedContinuation { cont in
        asset.requestContentEditingInput(with: editing) { input, info in cont.resume(returning: (input?.fullSizeImageURL, info)) }
    }
    let editFile = url.flatMap { try? Data(contentsOf: $0) }
    if let file = editFile, let src = CGImageSourceCreateWithData(file as CFData, nil),
       let type = CGImageSourceGetType(src) as String?, !isRaw(type), let jpeg = jpegData(from: file, uti: type), isFullSize(jpeg, of: asset) { return jpeg }
    notes.append(("editing input", url == nil ? ["no file", photoKitNote(editInfo)].filter { !$0.isEmpty }.joined(separator: ", ")
                  : editFile == nil ? "file unreadable" : "RAW or not full size"))

    options.resizeMode = .none
    let (image, imageInfo): (NSImage?, [AnyHashable: Any]?) = await withCheckedContinuation { cont in
        PHImageManager.default().requestImage(for: asset, targetSize: PHImageManagerMaximumSize, contentMode: .default, options: options) { image, info in cont.resume(returning: (image, info)) }
    }
    var rect = CGRect(origin: .zero, size: image?.size ?? .zero)
    if let cg = image?.cgImage(forProposedRect: &rect, context: nil, hints: nil) {
        if isFullSize(width: cg.width, height: cg.height, of: asset), let jpeg = jpegData(from: cg, metadataFrom: data) { return jpeg }
        notes.append(("bitmap", [sizeNote(width: cg.width, height: cg.height, expectedWidth: ew, expectedHeight: eh), photoKitNote(imageInfo)].filter { !$0.isEmpty }.joined(separator: ", ")))
    } else {
        notes.append(("bitmap", ["none", photoKitNote(imageInfo)].filter { !$0.isEmpty }.joined(separator: ", ")))
    }

    // Last resort for an unedited photo: decode the backed-up RAW ourselves. An edited one would lose its edits this way.
    if asset.hasAdjustments {
        notes.append(("backup RAW decode", "skipped, photo is edited"))
    } else {
        do { return try decodedRawJPEG(at: rawFile, expectedWidth: ew, expectedHeight: eh) }
        catch { notes.append(("backup RAW decode", error.localizedDescription)) }
    }
    throw ExportError(renderFailureMessage(notes))
}

/// Develops a RAW file with Core Image at full size (upright) and encodes it as JPEG 0.92.
private func decodedRawJPEG(at url: URL, expectedWidth: Int, expectedHeight: Int) throws -> Data {
    guard let filter = CIRAWFilter(imageURL: url), let image = filter.outputImage else { throw ExportError("can't open the RAW") }
    let (w, h) = (Int(image.extent.width), Int(image.extent.height))
    guard isFullSize(width: w, height: h, expectedWidth: expectedWidth, expectedHeight: expectedHeight) else {
        throw ExportError(sizeNote(width: w, height: h, expectedWidth: expectedWidth, expectedHeight: expectedHeight))
    }
    let space = CGColorSpace(name: CGColorSpace.sRGB)!
    guard let jpeg = CIContext().jpegRepresentation(of: image, colorSpace: space, options: [kCGImageDestinationLossyCompressionQuality as CIImageRepresentationOption: 0.92]) else {
        throw ExportError("can't encode the JPEG")
    }
    return jpeg
}

/// A preview or thumbnail must never stand in for the original: the render needs at least 90% of the asset's pixels per side.
func isFullSize(width: Int, height: Int, of asset: PHAsset) -> Bool { isFullSize(width: width, height: height, expectedWidth: asset.pixelWidth, expectedHeight: asset.pixelHeight) }
func isFullSize(width: Int, height: Int, expectedWidth: Int, expectedHeight: Int) -> Bool {
    // The render may be rotated against the asset's stored size, so compare the long and short sides.
    let (w, h) = (max(width, height), min(width, height)), (ew, eh) = (max(expectedWidth, expectedHeight), min(expectedWidth, expectedHeight))
    return ew > 0 && w * 10 >= ew * 9 && h * 10 >= eh * 9
}
private func isFullSize(_ jpeg: Data, of asset: PHAsset) -> Bool {
    guard let src = CGImageSourceCreateWithData(jpeg as CFData, nil), let p = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any],
          let w = p[kCGImagePropertyPixelWidth] as? Int, let h = p[kCGImagePropertyPixelHeight] as? Int else { return false }
    return isFullSize(width: w, height: h, of: asset)
}
private func isRaw(_ uti: String?) -> Bool { uti.flatMap { UTType($0)?.conforms(to: .rawImage) } == true }

/// A rendered bitmap as JPEG, with the EXIF, GPS and TIFF tags of `source` (orientation dropped: the bitmap is already upright).
func jpegData(from image: CGImage, metadataFrom source: Data?, quality: Double = 0.92) -> Data? {
    var props: [CFString: Any] = [kCGImageDestinationLossyCompressionQuality: quality]
    if let source, let src = CGImageSourceCreateWithData(source as CFData, nil),
       let meta = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any] {
        for key in [kCGImagePropertyExifDictionary, kCGImagePropertyGPSDictionary] { props[key] = meta[key] }
        if var tiff = meta[kCGImagePropertyTIFFDictionary] as? [CFString: Any] { tiff[kCGImagePropertyTIFFOrientation] = nil; props[kCGImagePropertyTIFFDictionary] = tiff }
    }
    let out = NSMutableData()
    guard let dest = CGImageDestinationCreateWithData(out, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
    CGImageDestinationAddImage(dest, image, props as CFDictionary)
    return CGImageDestinationFinalize(dest) ? out as Data : nil
}

/// JPEG as it is when Photos already gives one (no second compression); anything else is re-encoded at high quality with the
/// source's metadata (EXIF, GPS, orientation) copied over by ImageIO.
func jpegData(from data: Data, uti: String?, quality: Double = 0.92) -> Data? {
    if let uti, UTType(uti)?.conforms(to: .jpeg) == true { return data }
    guard let src = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
    let out = NSMutableData()
    guard let dest = CGImageDestinationCreateWithData(out, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
    CGImageDestinationAddImageFromSource(dest, src, 0, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
    return CGImageDestinationFinalize(dest) ? out as Data : nil
}

/// Lossless: rewrites only the metadata of `jpeg` (no re-compression), merging the EXIF, TIFF, lens, GPS and IPTC tags that ImageIO
/// reads from `file`. The image's own orientation and size win over the source's, since the render is already upright and a
/// different size; MakerNote and thumbnails are not metadata tags, so they are not carried over.
func jpegData(_ jpeg: Data, withMetadataOf file: URL) -> Data? {
    guard let raw = CGImageSourceCreateWithURL(file as CFURL, nil), let meta = CGImageSourceCopyMetadataAtIndex(raw, 0, nil),
          let mine = CGImageSourceCreateWithData(jpeg as CFData, nil), let type = CGImageSourceGetType(mine),
          let p = CGImageSourceCopyPropertiesAtIndex(mine, 0, nil) as? [CFString: Any],
          let w = p[kCGImagePropertyPixelWidth] as? Int, let h = p[kCGImagePropertyPixelHeight] as? Int,
          let merged = CGImageMetadataCreateMutableCopy(meta) else { return nil }
    let orientation = p[kCGImagePropertyOrientation] as? Int ?? 1
    for (path, value) in [("tiff:Orientation", orientation), ("exif:PixelXDimension", w), ("exif:PixelYDimension", h)] {
        guard CGImageMetadataSetValueWithPath(merged, nil, path as CFString, value as CFNumber) else { return nil }
    }
    // Raw-sensor layout tags that mean nothing (or something wrong) on a JPEG.
    for path in ["tiff:Compression", "tiff:PhotometricInterpretation", "exif:CFAPattern"] { CGImageMetadataRemoveTagWithPath(merged, nil, path as CFString) }
    let out = NSMutableData()
    guard let dest = CGImageDestinationCreateWithData(out, type, 1, nil) else { return nil }
    let opts: [CFString: Any] = [kCGImageDestinationMetadata: merged, kCGImageDestinationMergeMetadata: true]
    return CGImageDestinationCopyImageSource(dest, mine, opts as CFDictionary, nil) ? out as Data : nil
}
