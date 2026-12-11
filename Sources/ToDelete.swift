import Photos

/// The regular Photos album the app fills with photos whose backup file the user deleted on purpose. The user reviews it in Photos.app
/// and deletes from there: the app never deletes anything. Must equal TO_DELETE_ALBUM in photos_tracker.py.
let toDeleteAlbumTitle = "To Delete"
let toDeleteMaxItems = 500
let toDeleteMaxFraction = 0.05
let toDeleteCopyNames = 5  // the exporter's " (1)" ... " (5)" names are tried for a same-size copy

enum FileProbe: Equatable { case exists(Int64), missing, unknown }

/// One stat of an exact path. "Missing" is only a clean not-found: any other error (stale or hung share) is unknown.
func probeFile(_ path: String) -> FileProbe {
    var st = stat()
    if stat(path, &st) == 0 { return .exists(Int64(st.st_size)) }
    return errno == ENOENT || errno == ENOTDIR ? .missing : .unknown
}

struct ToDeleteCandidate: Sendable {
    let uuid: String, path: String
    let expectedSize: Int64?
    let inLibrary: Bool?, shared: Bool?
}

struct ToDeletePlan: Equatable, Sendable {
    struct Repoint: Equatable, Sendable { let uuid: String, path: String }
    var add: [String] = []
    var repoint: [Repoint] = []
    var skipped = 0
    var refused = false  // the disk can't be reached: nothing may be concluded about its files

    /// Many at once usually means the disk was moved or renamed, not that the user deleted that many files by hand.
    func needsStrongWarning(exportedCount: Int) -> Bool {
        add.count > toDeleteMaxItems || Double(add.count) > toDeleteMaxFraction * Double(exportedCount)
    }
}

/// Decides, item by item, what to do with exported files that Verify can't find. `probe` is a stat; nothing else is read.
/// Add only when the disk answers, the folder is there, the exact file is cleanly missing and the photo is a library photo.
func decideToDelete(_ candidates: [ToDeleteCandidate], rootReachable: Bool, probe: (String) -> FileProbe) -> ToDeletePlan {
    var plan = ToDeletePlan()
    guard rootReachable else { plan.refused = true; return plan }
    for c in candidates {
        let dir = (c.path as NSString).deletingLastPathComponent
        guard c.inLibrary != false, c.shared != true, probe(dir) != .missing, probe(dir) != .unknown, probe(c.path) == .missing else {
            plan.skipped += 1; continue
        }
        var copy: String?, undecided = false
        if let size = c.expectedSize {
            for n in 1...toDeleteCopyNames {
                let p = (dir as NSString).appendingPathComponent(suffixedName((c.path as NSString).lastPathComponent, n))
                let r = probe(p)
                if r == .exists(size) { copy = p; break }
                if r == .unknown { undecided = true; break }
            }
        }
        if undecided { plan.skipped += 1 } else if let copy { plan.repoint.append(.init(uuid: c.uuid, path: copy)) } else { plan.add.append(c.uuid) }
    }
    return plan
}

extension Store {
    private func toDeleteCandidates(paths: Set<String>) -> [ToDeleteCandidate] {
        items.compactMap { i in
            guard let p = i.exportedPath, paths.contains(p), i.replacedBy == nil else { return nil }
            return ToDeleteCandidate(uuid: i.uuid, path: p, expectedSize: i.exportedSize ?? (i.replaces == nil ? i.sizeBytes : nil),
                                     inLibrary: i.inLibrary, shared: i.shared)
        }
    }

    /// Fresh stats off the main thread. nil: the disk didn't answer in time, so nothing is concluded.
    func planToDelete(paths: Set<String>) async -> ToDeletePlan? {
        let cs = toDeleteCandidates(paths: paths), root = exportRoot.path, connected = ssdConnected
        var plan = await offMain(timeout: 60, fallback: nil as ToDeletePlan?) {
            decideToDelete(cs, rootReachable: connected && probeFile(root) != .missing && probeFile(root) != .unknown, probe: probeFile)
        }
        if plan?.refused == true { plan = nil }
        return plan
    }

    var exportedCount: Int { items.lazy.filter(\.isExported).count }

    /// Adds the planned photos to the "To Delete" album (created if missing), then records them in the DB. Never deletes.
    func addToDeleteAlbum(paths: Set<String>, confirmedAdds: Int) async -> String {
        guard !exporting, !syncing, !replacing, !markingToDelete else { return String(localized: "Wait for the current task to finish.") }
        markingToDelete = true
        defer { markingToDelete = false }
        guard var plan = await planToDelete(paths: paths) else { return String(localized: "The backup location isn't answering, so nothing was changed.") }
        // The fresh check may find more than the user confirmed (the disk changed meanwhile): then the user has to confirm again.
        guard plan.add.count <= confirmedAdds else { return String(localized: "The result changed while you were confirming. Nothing was changed; try again.") }
        guard await PHPhotoLibrary.requestAuthorization(for: .readWrite) == .authorized else {
            return "\(AppError.photosDenied.title). \(AppError.photosDenied.safe)"
        }
        let added = try? await addToAlbum(plan.add)
        guard let added else { return String(localized: "Photos couldn't add them to the album. Nothing was changed.") }
        plan.skipped += plan.add.count - added.count
        let entries = added.map { ["uuid": $0] } + plan.repoint.map { ["uuid": $0.uuid, "path": $0.path] }
        var failed = false
        await withTaskGroup(of: Int32.self) { g in
            for e in entries { g.addTask { await self.submitMark(e, command: "mark-to-delete").code } }
            for await code in g where code != 0 { failed = true }
        }
        await load()
        if failed { return String(localized: "The photos are in the album, but the database couldn't be updated. Run Check again.") }
        return String(localized: "Added to the “\(toDeleteAlbumTitle)” album: \(added.count). Re-pointed to another copy: \(plan.repoint.count). Left alone: \(plan.skipped).")
    }

    /// Returns the uuids that are now in the album; nil on failure. Adds only: PHAssetChangeRequest.deleteAssets is never used.
    private func addToAlbum(_ uuids: [String]) async throws -> Set<String>? {
        var assets: [PHAsset] = []
        PHAsset.fetchAssets(localIDs: uuids.map { $0 + "/L0/001" }).enumerateObjects { a, _, _ in
            if !a.sourceType.contains(.typeCloudShared) { assets.append(a) }
        }
        guard !assets.isEmpty else { return [] }
        let options = PHFetchOptions()
        options.predicate = NSPredicate(format: "title = %@", toDeleteAlbumTitle)
        let album = PHAssetCollection.fetchAssetCollections(with: .album, subtype: .albumRegular, options: options).firstObject
        let found = assets
        try await PHPhotoLibrary.shared().performChanges {
            let request = album.flatMap { PHAssetCollectionChangeRequest(for: $0) }
                ?? PHAssetCollectionChangeRequest.creationRequestForAssetCollection(withTitle: toDeleteAlbumTitle)
            request.addAssets(found as NSArray)
        }
        return Set(found.map { String($0.localIdentifier.prefix { $0 != "/" }) })
    }
}
