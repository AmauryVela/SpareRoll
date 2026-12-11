import Photos

/// The PhotoKit half of the scan (docs/PHOTOKIT-PARITY.md): reads the library into `ScanAsset`s for `PhotoKitMapping.swift`.
/// It never asks for Photos access itself (the onboarding step and the "Allow Photos Access" fix button do) and never writes the DB.
enum PhotoKitScan {
    /// `defaults write com.amauryvela.PhotosTracker photoKitParity -bool true`, then launch: one report, key reset to false.
    static let parityKey = "photoKitParity"

    struct Failure: LocalizedError { let errorDescription: String? }

    /// Blocking: call it off the main thread. one resource lookup each (PhotoKit has no batch call for those);
    /// albums and selfies are one fetch per album, not per asset.
    /// `shouldStop` is polled between assets (the cancel flag); a stopped scan throws, so a partial list is never merged.
    static func scan(shouldStop: @escaping () -> Bool = { false }) throws -> [ScanAsset] {
        let status = PHPhotoLibrary.authorizationStatus(for: .readWrite)
        // Limited access lists only the photos the user picked: a scan of that subset would look like a smaller library.
        guard status == .authorized else { throw Failure(errorDescription: "Photos access is not granted (status \(status.rawValue))") }
        let opts = PHFetchOptions()
        opts.includeHiddenAssets = true
        opts.includeAllBurstAssets = true
        opts.includeAssetSourceTypes = [.typeUserLibrary, .typeCloudShared, .typeiTunesSynced]

        func members(of kind: PHAssetCollectionType, _ sub: PHAssetCollectionSubtype, _ add: @escaping (String, String) -> Void) {
            PHAssetCollection.fetchAssetCollections(with: kind, subtype: sub, options: nil).enumerateObjects { c, _, _ in
                PHAsset.fetchAssets(in: c, options: opts).enumerateObjects { a, _, _ in add(a.localIdentifier, c.localizedTitle ?? "") }
            }
        }
        var albums: [String: [String]] = [:], selfies = Set<String>()
        members(of: .album, .any) { albums[$0, default: []].append($1) }
        members(of: .smartAlbum, .smartAlbumSelfPortraits) { id, _ in selfies.insert(id) }

        var out: [ScanAsset] = []
        let all = PHAsset.fetchAssets(with: opts)
        out.reserveCapacity(all.count)
        all.enumerateObjects { a, _, stop in
            if shouldStop() { stop.pointee = true; return }
            autoreleasepool {
                var subs = Set<ScanSubtype>()
                for (flag, sub) in [(PHAssetMediaSubtype.photoLive, ScanSubtype.live), (.photoDepthEffect, .portrait), (.photoPanorama, .panorama),
                                    (.photoScreenshot, .screenshot), (.videoScreenRecording, .screenRecording), (.videoHighFrameRate, .slowMo),
                                    (.videoTimelapse, .timeLapse)] where a.mediaSubtypes.contains(flag) { subs.insert(sub) }
                if a.burstIdentifier != nil { subs.insert(.burst) }
                if selfies.contains(a.localIdentifier) { subs.insert(.selfie) }
                out.append(ScanAsset(localIdentifier: a.localIdentifier, isVideo: a.mediaType == .video, date: a.creationDate, duration: a.duration,
                                     favorite: a.isFavorite, hidden: a.isHidden, inSharedAlbum: a.sourceType.contains(.typeCloudShared),
                                     subtypes: subs, albums: albums[a.localIdentifier] ?? [],
                                     resources: PHAssetResource.assetResources(for: a).map(resource)))
            }
        }
        if shouldStop() { throw Failure(errorDescription: "Cancelled.") }
        return out
    }

    private static func resource(_ r: PHAssetResource) -> ScanResource {
        let roles: [PHAssetResourceType: ScanRole] = [.photo: .photo, .video: .video, .alternatePhoto: .alternatePhoto, .pairedVideo: .pairedVideo,
                                                      .adjustmentData: .adjustmentData, .fullSizePhoto: .fullSizePhoto]
        // fileSize is undocumented (no public way to read a resource's size without downloading it); responds(to:) keeps a
        // future removal from raising an Objective-C exception, and the size just becomes unknown.
        let size = r.responds(to: NSSelectorFromString("fileSize")) ? (r.value(forKey: "fileSize") as? NSNumber)?.int64Value : nil
        return ScanResource(role: roles[r.type] ?? .other, filename: r.originalFilename, uti: r.uniformTypeIdentifier, size: size)
    }

    /// The hidden developer run: scan, compare with the DB, write a text report. Read-only on the DB and on Photos.
    static func runParityIfRequested(dbURL: URL, reportURL: URL) async {
        let d = UserDefaults.standard
        guard d.bool(forKey: parityKey) else { return }
        d.set(false, forKey: parityKey)  // one shot: a crash must not loop on a very long scan
        let t = SyncThresholds(videoBytes: Int64(d.object(forKey: "minVideoMB") as? Int ?? defaultMinVideoMB) << 20,
                               photoBytes: Int64(d.object(forKey: "minPhotoMB") as? Int ?? defaultMinPhotoMB) << 20)
        let report = await Task.detached(priority: .utility) { () -> String in
            let start = Date()
            do {
                let scanned = try scan()
                let db = (try? JSONSerialization.jsonObject(with: Data(contentsOf: dbURL)) as? [String: DBEntry]) ?? [:]
                let text = parityReport(scan: scanned.map { scanRecord($0, now: "dry-run") }, db: db, thresholds: t)
                return text + String(format: "\nScan took %.0f s for %d assets.\n", Date().timeIntervalSince(start), scanned.count)
            } catch {
                return "PhotoKit parity failed: \(error.localizedDescription)\n"
            }
        }.value
        try? FileManager.default.createDirectory(at: reportURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? report.write(to: reportURL, atomically: true, encoding: .utf8)
    }
}
