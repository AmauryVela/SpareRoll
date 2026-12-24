import AppKit
import CryptoKit
import Photos
import os

struct Item: Codable, Identifiable, Hashable {
    let uuid: String
    let filename: String
    let type: String
    let sizeBytes: Int64
    let date: String?
    let inIcloud: Bool?
    let durationSeconds: Double?
    let inLibrary: Bool?
    var exported: Bool?
    var exportedPath: String?
    let lastSeen: String?
    var exportedAt: String?
    var exportedSize: Int64?  // bytes of the file as exported (the original's size at export time)
    // From Photos at sync time (nil until the first sync with v0.19+).
    let albums: [String]?
    let favorite: Bool?
    let screenshot: Bool?
    let shared: Bool?  // only in a shared album: a reduced copy, not an original
    let kinds: [String]?  // Photos media types: live_photo, portrait, selfie, raw, gif... (see MEDIA_KINDS in the script)
    let hidden: Bool?
    var liveVideoPath: String?  // a Live Photo's paired video, exported next to the photo (v0.27+)
    var rawPath: String?  // a RAW+JPEG pair's RAW, exported next to the JPEG (v0.27+)
    var rawSize: Int64?  // from Photos at sync time: sizes of the originals behind the main file
    var liveVideoSize: Int64?
    var sha256: String?  // fingerprints stored at export (main file, RAW)
    var rawSha256: String?
    var edited: Bool?  // has edits in Photos
    var namedPeople: Int?  // faces with a name in Photos
    var replacedBy: String?  // "Replace with JPEG": this RAW+JPEG was replaced by the JPEG-only item with this uuid
    var replaces: String?  // ...and this is that JPEG-only item, pointing back
    var trashedAt: String?  // its SSD files are in the SSD trash since then (deleted from Photos on purpose); see SSDTrash.swift
    var deletedAt: String?  // when it left the Photos library (for a replaced original: moved to Recently Deleted)
    var trashedInPhotos: Bool?  // in Photos' Recently Deleted: can still be recovered, so not deleted yet and nothing to back up
    var sharedWithYou: Bool?  // a Messages photo shown in Photos but never saved to the library: PhotoKit can't fetch it, so it can't be backed up
    var keepRaw: Bool?  // the user chose to keep this RAW+JPEG as is: out of the RAW + JPEG list, never offered for Replace
    /// Everything this item takes in iCloud and on the SSD: main file plus its RAW and Live Photo video.
    /// A replaced pair keeps only its RAW: its JPEG is counted on the new JPEG-only item.
    var totalSize: Int64 { replacedBy != nil ? (rawSize ?? 0) : sizeBytes + (rawSize ?? 0) + (liveVideoSize ?? 0) }

    var id: String { uuid }
    var isVideo: Bool { type == "video" }
    var isExported: Bool { exported == true }
    /// Still can be backed up: not exported and still in Photos. One rule for the Pending list, Export All, the footer and Statistics.
    var isPending: Bool { shared != true && !isExported && inLibrary != false && replacedBy == nil && !isUnavailable }
    /// Not in the library for real (Recently Deleted, or Shared with You and unsaved): never queued, counted as pending or called lost.
    var isUnavailable: Bool { trashedInPhotos == true || sharedWithYou == true }
    var dateText: String { String((date ?? "").prefix(10)) }
    /// "2026-01-07 14:31" from the DB's ISO timestamp; sorts correctly as text.
    var exportedAtText: String { String((exportedAt ?? "").replacingOccurrences(of: "T", with: " ").prefix(16)) }
    var statusText: String { hidden == true ? String(localized: "\(baseStatusText) · Hidden") : baseStatusText }
    private var baseStatusText: String {
        if let trashedAt { return Item.trashText(trashedAt) }
        if replacedBy != nil { return Item.replacedText }
        if isExported {
            if inLibrary == false { return Item.exportedDeletedText }
            if let missing = missingCompanion { return missing }
            if keepRaw == true { return Item.keptRawText }
            guard replaces != nil else { return Item.exportedText }
            // v0.30 imports that Photos paired with the RAW again still carry it (Sync marks them raw_jpeg).
            return kinds?.contains("raw_jpeg") == true ? Item.stillRawText : Item.importedText
        }
        if trashedInPhotos == true { return Item.trashedInPhotosText }
        if sharedWithYou == true { return Item.sharedWithYouText }
        return inLibrary == false ? Item.deletedText : Item.pendingText
    }
    /// Marked exported, but a second original Verify expects isn't on the SSD (e.g. exported before v0.27 exported RAWs).
    /// Same rule as `check_export` in photos_tracker.py. Replace items have their own statuses.
    var missingCompanion: String? {
        guard isExported, inLibrary != false, replacedBy == nil, replaces == nil else { return nil }
        if (rawSize ?? 0) > 0 && rawPath == nil { return Item.rawMissingText }
        if kinds?.contains("live_photo") == true && liveVideoPath == nil { return Item.videoMissingText }
        return nil
    }
    // Looked up once: sorting a huge list by status calls statusText millions of times.
    private static let exportedText = String(localized: "Backed Up"), exportedDeletedText = String(localized: "Only on Backup")
    private static let deletedText = String(localized: "Deleted from Photos"), pendingText = String(localized: "To Back Up")
    private static let trashedInPhotosText = String(localized: "In Recently Deleted")
    private static let sharedWithYouText = String(localized: "Shared with You — not saved to library")
    private static let replacedText = String(localized: "JPEG Replaced"), importedText = String(localized: "Backed Up · imported as JPEG")
    private static let rawMissingText = String(localized: "Backed Up · RAW missing on the backup location")
    private static let videoMissingText = String(localized: "Backed Up · Live Photo video missing on the backup location")
    private static let keptRawText = String(localized: "Backed Up · kept with its RAW")
    private static let stillRawText = String(localized: "Backed Up · RAW still in Photos: Replace again")
}

@Observable final class Job: Identifiable {
    enum State: Equatable { case queued, downloading, saving, retrying(Int), done(String), failed(String), cancelled }
    /// One counter for the state of every job. Views read it instead of tracking `state` on each job: registering
    /// A huge number of observed jobs on every render kept the main thread busy and froze the window.
    @Observable final class Changes { var count = 0 }
    static let changes = Changes()
    let item: Item
    @ObservationIgnored var state = State.queued { didSet { if state != oldValue { Job.changes.count += 1 } } }
    var progress = 0.0
    @ObservationIgnored var problem: AppError?  // set when the job fails; the queue summary reads its fix
    var attempts = 0  // automatic retries used after iCloud refused the download
    var requestID: PHAssetResourceDataRequestID?
    var id: String { item.uuid }
    var isFinished: Bool {
        switch state { case .queued, .downloading, .saving, .retrying: false; default: true }
    }
    init(item: Item) { self.item = item }
}

// Limit: the export folder and SSD paths are fixed; add a settings screen if they ever need to change.
/// photos.sh + photos_tracker.py ship inside the app (Resources), so each install runs the scripts of its own version.
let scriptsFolder = Bundle.main.resourceURL!
/// Unit tests launch the app as host; they must never read or write the production DB.
let isRunningTests = ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
/// Production DB, the Debug one, or a throwaway one under tests. Passed to the script as PHOTOS_TRACKER_DB so both always agree.
let dbURL = launchMigration.dataFolder.appendingPathComponent("heavy_photos_db.json")
/// Default sync thresholds (Settings → "Only large files"); one place so the script, Settings and the sync sheet agree.
let defaultMinVideoMB = 200
let defaultMinPhotoMB = 10
let exportRootKey = "exportRoot"
#if APP_STORE
let defaultExportRoot = NSHomeDirectory() + "/Backup Location"  // never exists: the user must pick a folder first
#else
let defaultExportRoot = "/Volumes/Backup"
#endif
/// Where new exports go (Settings → Export). Read each time so a change applies at once; existing exports keep their own paths.
var exportRoot: URL {
    let saved = UserDefaults.standard.string(forKey: exportRootKey) ?? ""
    return URL(fileURLWithPath: saved.isEmpty ? defaultExportRoot : saved, isDirectory: true)
}
/// Short label of a destination: the volume name for /Volumes/<name>/…, else the last folder.
func destinationName(_ path: String) -> String {
    let parts = path.split(separator: "/").map(String.init)
    return parts.count >= 2 && parts[0] == "Volumes" ? parts[1] : (parts.last ?? path)
}
/// Language for the script's messages that the app shows (verify details): the app's own UI language.
let scriptLanguage = Bundle.main.preferredLocalizations.first ?? "en"

func hex(_ digest: SHA256.Digest) -> String { digest.map { String(format: "%02x", $0) }.joined() }

/// SHA-256 of a file, read in chunks with the cache off so it comes from the disk where possible, not RAM.
func sha256OfFile(_ url: URL) throws -> String {
    let h = try FileHandle(forReadingFrom: url)
    defer { try? h.close() }
    _ = fcntl(h.fileDescriptor, F_NOCACHE, 1)
    var hasher = SHA256()
    while let chunk = try h.read(upToCount: 8 << 20), !chunk.isEmpty { hasher.update(data: chunk) }
    return hex(hasher.finalize())
}

/// What Replace with JPEG and Delete from Photos did: one entry per run, newest first, shown in the Activity window.
struct ActivityEntry: Codable, Identifiable, Hashable {
    var id = UUID()
    let date: Date
    let title: String
    let summary: String
    let lines: [String]  // "✓ name", "✗ name: why", "– name: why" (skipped), or a plain sentence
    var symbol: String?  // SF Symbol for the category; nil on entries saved before icons existed
}
let activityURL = dbURL.deletingLastPathComponent().appendingPathComponent("activity.json")
func loadActivity() -> [ActivityEntry] {
    (try? JSONDecoder().decode([ActivityEntry].self, from: Data(contentsOf: activityURL))) ?? []
}

/// Every failed export is appended here (one line each), so errors survive clearing the queue or quitting.
let errorLogURL = launchMigration.logFolder.appendingPathComponent("export-errors.log")

func logError(_ item: Item, _ message: String, _ error: Error?) {
    guard !isRunningTests else { return }
    let ns = error.map(rootError)
    let line = [ISO8601DateFormatter.string(from: .now, timeZone: .current, formatOptions: [.withFullDate, .withTime, .withColonSeparatorInTime, .withDashSeparatorInDate, .withSpaceBetweenDateAndTime]),
                item.filename, item.uuid, bytes(item.sizeBytes),
                ns.map { "\($0.domain) \($0.code)" } ?? "-", message].joined(separator: "\t") + "\n"
    let fm = FileManager.default
    try? fm.createDirectory(at: errorLogURL.deletingLastPathComponent(), withIntermediateDirectories: true)
    if let h = try? FileHandle(forWritingTo: errorLogURL) {
        _ = try? h.seekToEnd(); try? h.write(contentsOf: Data(line.utf8)); try? h.close()
    } else {
        try? Data(line.utf8).write(to: errorLogURL)
    }
}

/// Temporary iCloud/network failures worth waiting out.
func isRetryable(_ error: Error) -> Bool {
    let ns = rootError(error)
    return ns.domain == "CloudPhotoLibraryErrorDomain" || ns.domain == NSURLErrorDomain
        || (ns.domain == PHPhotosErrorDomain && [PHPhotosError.networkError.rawValue, PHPhotosError.networkAccessRequired.rawValue].contains(ns.code))
}

/// Sorts with plain closures: `sorted(using: KeyPathComparator)` took 0.5 s (size) to 2.4 s (name, localized compare)
/// on a huge list; these take 10–30 ms. Text columns compare as plain strings (uppercase before lowercase).
func sortRows(_ rows: [Item], by order: [KeyPathComparator<Item>]) -> [Item] {
    guard let c = order.first else { return rows }
    let asc = c.order == .forward
    func by<T: Comparable>(_ key: (Item) -> T) -> [Item] { rows.sorted { asc ? key($0) < key($1) : key($0) > key($1) } }
    switch c.keyPath {
    case \Item.totalSize: return by { $0.totalSize }
    case \Item.filename: return by { $0.filename }
    case \Item.dateText: return by { $0.date ?? "" }
    case \Item.statusText: return by { $0.statusText }
    case \Item.exportedAtText: return by { $0.exportedAt ?? "" }
    default: return rows.sorted(using: order)
    }
}

/// Sidebar scopes (and toolbar Filter options): "in_album", "no_album", "library", "favorites", "hidden", "screenshots", "kind:<kind>", "album:<name>", "shared", "shared:<name>".
/// Shared-album copies stay out of the library views: they aren't originals and don't use your iCloud space.
func inScope(_ item: Item, _ scope: String) -> Bool {
    let shared = item.shared == true
    switch scope {
    case "library": return !shared
    case "favorites": return !shared && item.favorite == true
    case "screenshots": return !shared && item.screenshot == true
    case "hidden": return !shared && item.hidden == true
    case "kind:video": return !shared && item.type == "video"
    case "edited": return item.edited == true
    case "in_album": return item.albums?.isEmpty == false
    case "no_album": return item.albums?.isEmpty != false
    case "shared": return shared
    default:
        if scope == "kind:raw_jpeg" && item.keepRaw == true { return false }  // settled: the user keeps it as JPEG + RAW
        if scope.hasPrefix("kind:") { return !shared && item.kinds?.contains(String(scope.dropFirst(5))) == true }
        if scope.hasPrefix("album:") { return !shared && item.albums?.contains(String(scope.dropFirst(6))) == true }
        if scope.hasPrefix("shared:") { return shared && item.albums?.contains(String(scope.dropFirst(7))) == true }
        return true
    }
}

/// Album title → item count, for the sidebar.
func albumCounts(_ items: [Item], shared: Bool) -> [(name: String, count: Int)] {
    var counts: [String: Int] = [:]
    for item in items where (item.shared == true) == shared { item.albums?.forEach { counts[$0, default: 0] += 1 } }
    return counts.map { ($0.key, $0.value) }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
}

/// PhotoKit downloads from iCloud onto the Mac's internal disk before we copy to the SSD. With little free space, iCloud refused
/// every download with CloudPhotoLibraryErrorDomain 1005.
/// Limit: the 5 GB margin is a guess from that one incident; tune it if 1005 bursts still happen with more free space.
let downloadMarginBytes: Int64 = 5_000_000_000
func hasRoomToDownload(size: Int64, free: Int64) -> Bool { free >= size + downloadMarginBytes }

/// Free bytes on the Mac's internal disk (same number as `df`, not counting purgeable space).
func internalFreeBytes() -> Int64? {
    (try? URL(fileURLWithPath: NSHomeDirectory()).resourceValues(forKeys: [.volumeAvailableCapacityKey]))?
        .volumeAvailableCapacity.map(Int64.init)
}

/// Media type → item count (originals only), for the sidebar's "Media Types".
func kindCounts(_ items: [Item]) -> [String: Int] {
    var counts: [String: Int] = [:]
    for item in items where item.shared != true && item.replacedBy == nil {
        if item.type == "video" { counts["video", default: 0] += 1 }
        item.kinds?.forEach { if !($0 == "raw_jpeg" && item.keepRaw == true) { counts[$0, default: 0] += 1 } }
    }
    return counts
}

/// Names compare case-insensitively: the share (SMB, APFS) treats IMG_1.JPG and IMG_1.jpg as one file. Safe on case-sensitive volumes too (just an extra " (n)").
func nameKey(_ path: String) -> String { path.lowercased() }

/// Never overwrite: IMG_xxxx names repeat across years, so a clash gets " (1)", " (2)"...
func uniqueDestination(dir: URL, filename: String, fm: FileManager = .default) -> URL {
    uniqueDestinations(dir: dir, filenames: [filename], fm: fm)[0]
}

/// Free names for files that must keep the same " (n)" suffix, like a Live Photo's photo and video
/// (IMG_1.HEIC + IMG_1.MOV, or IMG_1 (1).HEIC + IMG_1 (1).MOV): none of them may exist yet.
/// `reserved`: `nameKey`s of paths concurrent jobs already picked but may not have written yet.
func suffixedName(_ name: String, _ n: Int) -> String {
    let base = (name as NSString).deletingPathExtension, ext = (name as NSString).pathExtension
    return n == 0 ? name : "\(base) (\(n))" + (ext.isEmpty ? "" : ".\(ext)")
}

func uniqueDestinations(dir: URL, filenames: [String], fm: FileManager = .default, reserved: Set<String> = []) -> [URL] {
    var n = 0
    while true {
        let urls = filenames.map { dir.appendingPathComponent(suffixedName($0, n)) }
        if !urls.contains(where: { reserved.contains(nameKey($0.path)) || fm.fileExists(atPath: $0.path) }) { return urls }
        n += 1
    }
}

/// Settings → Live Photos: photo + video go into Photos/Live Photos (default) or straight into Photos.
let livePhotosSubfolderKey = "livePhotosSubfolder"
var livePhotosInSubfolder: Bool { UserDefaults.standard.object(forKey: livePhotosSubfolderKey) as? Bool ?? true }
/// Settings → RAW + JPEG pairs: "" = with the other photos, else a folder the user picked (can be on another disk).
let rawPairsFolderKey = "rawPairsFolder"
var rawPairsFolder: String { UserDefaults.standard.string(forKey: rawPairsFolderKey) ?? "" }

enum CompanionKind { case liveVideo, raw }
struct ExportedCompanion { let kind: CompanionKind; let url: URL; let sha256: String }

/// Where an item's files go. nil: the RAW + JPEG folder from Settings isn't there (its disk unplugged?).
func exportFolder(isVideo: Bool, live: Bool, rawPair: Bool, fm: FileManager = .default) -> URL? {
    if rawPair && !rawPairsFolder.isEmpty {
        var isDir: ObjCBool = false
        return fm.fileExists(atPath: rawPairsFolder, isDirectory: &isDir) && isDir.boolValue ? URL(fileURLWithPath: rawPairsFolder) : nil
    }
    let dir = exportRoot.appendingPathComponent(isVideo ? "Videos" : "Photos")
    return live && livePhotosInSubfolder ? dir.appendingPathComponent("Live Photos") : dir
}

@MainActor @Observable final class Store {
    /// With the whole library this can be huge: views must never scan or sort it on every render.
    var items: [Item] = [] {
        didSet {
            itemsVersion += 1
            guard !patchingOne else { return }  // markExported keeps the index and totals itself
            byID = Dictionary(items.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
            totalBytes = items.reduce(0) { $0 + Self.originalSize($1) }
            exportedBytes = items.reduce(0) { $0 + Self.exportedSize($1) }
            pendingCount = items.reduce(0) { $0 + ($1.isPending ? 1 : 0) }
        }
    }
    // Footer totals count originals only: no shared-album copies, and nothing deleted from Photos before it was backed up (it can't be).
    private static func originalSize(_ x: Item) -> Int64 { x.shared == true || !(x.isExported || x.isPending) ? 0 : x.totalSize }
    private static func exportedSize(_ x: Item) -> Int64 { x.isExported ? originalSize(x) : 0 }

    /// Replaces one item, patching the index and totals instead of rebuilding them: a rebuild (plus @Observable comparing
    /// the old and new full index) took ~140 ms of main thread per exported file.
    func replaceItem(_ new: Item) {
        guard let i = items.firstIndex(where: { $0.id == new.id }) else { return }
        let old = items[i]
        patchingOne = true
        items[i] = new
        patchingOne = false
        byID[new.id] = new
        totalBytes += Self.originalSize(new) - Self.originalSize(old)
        exportedBytes += Self.exportedSize(new) - Self.exportedSize(old)
        pendingCount += (new.isPending ? 1 : 0) - (old.isPending ? 1 : 0)
    }
    private(set) var itemsVersion = 0
    @ObservationIgnored private var patchingOne = false
    private(set) var byID: [String: Item] = [:]
    @ObservationIgnored var exportedPathOwners: [String: Set<String>] = [:]
    private(set) var totalBytes: Int64 = 0
    private(set) var exportedBytes: Int64 = 0
    /// Cached like the byte totals: the menu bar reads it, and it must never scan every item.
    private(set) var pendingCount = 0
    private(set) var albums: [(name: String, count: Int)] = []
    private(set) var sharedAlbums: [(name: String, count: Int)] = []
    private(set) var kinds: [String: Int] = [:]
    private(set) var rawCount = 0  // see RawDetection.swift
    private(set) var rawPairCount = 0
    var rawExplainerShown = false
    var jobs: [Job] = [] { didSet { activeCache = nil } }
    @ObservationIgnored private var activeCache: (changes: Int, jobs: [String: Job])?
    /// Queued and exporting jobs by uuid. Cached per job change: views ask several times per render and it walks every job.
    var activeJobs: [String: Job] {
        _ = jobs  // observed like any read; job states are observed through Job.changes
        if let c = activeCache, c.changes == Job.changes.count { return c.jobs }
        let active = Dictionary(jobs.filter { !$0.isFinished }.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        activeCache = (Job.changes.count, active)
        return active
    }
    var status = ""
    var syncing = false
    var lastSync: Date?
    private(set) var loaded = false  // the first read of the DB finished (an empty DB is a fresh install)
    var showOnboarding = false
    var showHelp = false
    var showWhatsNew = false
    /// When the last queue run (automatic or Back Up Now) ended clean; shown in the menu bar.
    var lastBackupFinished = UserDefaults.standard.object(forKey: "lastBackupFinished") as? Date {
        didSet { if !isRunningTests { UserDefaults.standard.set(lastBackupFinished, forKey: "lastBackupFinished") } }
    }
    /// From the last automatic check, only while "wait for Time Machine" is on; the menu uses it to explain a held backup.
    var timeMachineBusy = false
    /// When the last automatic sync started, even if it failed: a failing one must not retry every 10 minutes.
    @ObservationIgnored var lastAutoSyncAttempt: Date?
    // Sync sheet state
    var showSyncSheet = false
    var syncStarted: Date?
    var syncEnded: Date?
    var syncLoaded: Int?
    var syncResult: String?
    var syncError: AppError?
    var migrationError: AppError?  // the old list couldn't be copied to Spare Roll's folder; the app keeps using the old one
    var syncLog: [String] = []
    private var runner: Task<Void, Never>?
    /// Paused queues stay paused across relaunches (the saved queue is shown but not started).
    var paused = UserDefaults.standard.bool(forKey: "exportPaused") {
        didSet { UserDefaults.standard.set(paused, forKey: "exportPaused") }
    }

    /// Why the queue paused itself (low disk space); nil when the user paused it.
    var pauseReason: AppError?
    var exporting: Bool { runner != nil }
    /// The running queue was started by the automatic backup; a main window open at the same time gets the user's Files at Once.
    var autoRun = false
    var windowOpen = false
    /// Cached, refreshed off the main thread (mount notifications + every 10 s): a synchronous stat of a stale SMB share hung the app.
    private(set) var ssdConnected = false
    private(set) var ssdChecked = false  // false until the first check answers: the UI shows "checking…"
    private(set) var ssdLink: LinkKind?  // nil: local disk; set only while the destination is a network share
    private(set) var ssdInfo: String?  // "name: X free" while connected
    @ObservationIgnored private var pausedForVolume = false
    @ObservationIgnored private var lastRemount: Date?
    @ObservationIgnored private var ssdMisses = 0  // consecutive probes that got no answer

    /// The "Connect Backup Location" button: asks again now instead of waiting for the next 10-second check.
    func reconnectBackupLocation() async {
        lastRemount = nil
        await refreshSSD()
    }

    func refreshSSD() async {
        let path = exportRoot.path
        let r = await offMain(fallback: nil as (Bool, String?, Int?, URL?)?) {
            guard FileManager.default.fileExists(atPath: path) else { return (false, nil, nil, nil) }
            let v = try? URL(fileURLWithPath: path).resourceValues(forKeys: [.volumeLocalizedNameKey, .volumeAvailableCapacityKey, .volumeURLForRemountingKey])
            return (true, v?.volumeLocalizedName, v?.volumeAvailableCapacity, v?.volumeURLForRemounting)
        }
        // Remember where a network share lives while it is mounted, so it can be mounted again if it drops.
        let shareKey = "shareURL." + destinationName(path)
        if let u = r?.3, !u.isFileURL, UserDefaults.standard.string(forKey: shareKey) != u.absoluteString {
            UserDefaults.standard.set(u.absoluteString, forKey: shareKey)
        }
        let waitingForShare = pausedForVolume || (switchResume != nil && !linkSwitching)
        if shouldRemount(pausedForVolume: waitingForShare, answer: r?.0, shareURL: UserDefaults.standard.string(forKey: shareKey), lastTry: lastRemount) {
            lastRemount = .now
            Task { await mountShare(UserDefaults.standard.string(forKey: shareKey) ?? "") }
        }
        let d = ssdDecision(connected: ssdConnected, checked: ssdChecked, answer: r?.0, misses: ssdMisses)
        ssdMisses = d.misses
        if let r {  // no answer: keep the last info too
            let info = r.1.flatMap { name in r.2.map { String(localized: "\(name): \(bytes(Int64($0))) free") } }
            if ssdInfo != info { ssdInfo = info }
        } else if !d.connected, ssdInfo != nil { ssdInfo = nil }
        if ssdConnected != d.connected { ssdConnected = d.connected }
        if !ssdChecked { ssdChecked = true }
        if shouldResumeForVolume(pausedForVolume: pausedForVolume, answer: r?.0) { resume() }  // the disk answers again: carry on by itself
        #if !APP_STORE
        if let s = switchResume, !linkSwitching, r?.0 == true { finishLinkSwitch(s) }  // a switch that couldn't mount at first
        #endif
        // Last, so a slow name lookup never delays resuming the work above.
        if r != nil {  // no answer: keep the last link too
            let isNetwork = r?.3.map { !$0.isFileURL } ?? false
            let link = isNetwork ? await offMain(timeout: 8, fallback: LinkKind.other, { currentLinkKind(root: path) ?? .other }) : nil
            if ssdLink != link { ssdLink = link }
        }
    }

    /// Call once at launch: checks now (awaited), then on every mount/unmount and every 10 s.
    func startSSDWatch() async {
        for name in [NSWorkspace.didMountNotification, NSWorkspace.didUnmountNotification] {
            NSWorkspace.shared.notificationCenter.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor in await self?.refreshSSD(); await self?.refreshDrives() }
            }
        }
        Task { while true { try? await Task.sleep(for: .seconds(10)); await refreshSSD(); await refreshDrives() } }
        await refreshSSD()
        await refreshDrives()
        #if !APP_STORE
        startFasterLinkWatch()
        #endif
    }

    /// Decoding a big DB takes about a second, so it runs off the main thread and the window stays responsive.
    func load() async {
        defer { loaded = true }
        do {
            items = try await Task.detached {
                let dec = JSONDecoder()
                dec.keyDecodingStrategy = .convertFromSnakeCase
                return Array(try dec.decode([String: Item].self, from: Data(contentsOf: dbURL)).values)
            }.value
            // Album membership only changes on load (launch, after a sync), not on each export mark.
            albums = albumCounts(items, shared: false)
            sharedAlbums = albumCounts(items, shared: true)
            kinds = kindCounts(items)
            rawCount = rawPhotoCount(items)
            rawPairCount = rawPairs(items)
            trashCount = items.filter { $0.trashedAt != nil && $0.inLibrary == false }.count
            // Every sync stamps last_seen on all items still in Photos, so the newest one is the last sync time.
            lastSync = items.compactMap(\.lastSeen).max().flatMap(DateFormatter.dbLocal.date(from:))
        } catch {
            status = String(localized: "Couldn't read the database: \(error.localizedDescription)")
        }
    }

    /// Checks at launch and then every 10 minutes whether an automatic sync is due. Quiet: the footer's "last sync" is the only sign.
    func startAutoSync() {
        Task {
            while true {
                // A first run still open must not start its own scan with the default scope before the user has chosen one.
                let busy = renameBlocked || immichSyncing || onboardingPending || showOnboarding
                if autoSyncDue(hours: autoSyncHours(), lastSync: [lastSync, lastAutoSyncAttempt].compactMap { $0 }.max(), now: Date(), busy: busy) { sync(quiet: true) }
                try? await Task.sleep(for: .seconds(600))
            }
        }
    }

    /// A scan loads and saves the whole DB, so it must never overlap another DB writer (Replace, Re-export, To Delete...):
    /// its save would erase their records. Every entry point checks this; `sync()` enforces it.
    /// Not blocked: a paused queue (`exporting` stays true until its last in-flight file is marked, then drops) and Compare (read-only).
    /// `verifying` also covers Re-export, Forget and Purge, which rewrite the DB, so it stays in.
    var canScan: Bool { !(exporting || replacing || syncing || verifying || copying || trashing || markingToDelete) }

    /// `quiet`: no sync sheet (automatic runs and the menu bar). The task ends when the sync does.
    @discardableResult func sync(quiet: Bool = false) -> Task<Void, Never>? {
        guard canScan else { return nil }
        syncing = true
        if quiet { lastAutoSyncAttempt = Date() }
        showSyncSheet = !quiet
        syncStarted = Date(); syncEnded = nil
        syncLoaded = nil; syncResult = nil; syncError = nil
        syncLog = []
        status = ""
        return Task {
            let d = UserDefaults.standard
            let code = await runScript(["sync",
                                        "--min-video-mb", String(d.object(forKey: "minVideoMB") as? Int ?? defaultMinVideoMB),
                                        "--min-photo-mb", String(d.object(forKey: "minPhotoMB") as? Int ?? defaultMinPhotoMB)]) { line in
                switch parseSyncLine(line) {
                case .warning: return
                case .loaded(let n): self.syncLoaded = n
                case let .done(new, updated, deleted):
                    self.syncResult = String(localized: "\(new) new · \(updated) updated · \(deleted) no longer in Photos")
                case .other: break
                }
                self.syncLog.append(line)
            }
            if code != 0 {
                syncError = .scanFailed(code: code, log: syncLog)
                status = String(localized: "Scan failed")
                showSyncSheet = !quiet
            }
            syncEnded = Date()
            await load()
            syncing = false
        }
    }

    // MARK: verify

    var verifying = false
    var verifyRehash = false  // Full Check (rereads every file) vs Quick Check
    var showVerifySheet = false
    // "Replace with JPEG" (ReplaceWithJPEG.swift)
    var replacePlanned: ReplacePlan?
    var replacing = false
    var replaceProblem: AppError?  // the run couldn't start (e.g. no permission to control Photos)
    var markingToDelete = false  // adding photos to the To Delete album and flagging them in the DB
    var trashCount = 0  // items in the SSD trash, counted on load (the status bar redraws often)
    var replaceLog: [String] = []
    var replaceJobs: [ReplaceJob] = []
    var replaceFinish: String?  // the delete step's result, shown above the list
    var replaceStopRequested = false
    var replacePaused = false
    /// Pause is on and nothing of Replace is still reading or writing the share (see the hold loop in `runReplace`).
    @ObservationIgnored var replaceHeld = false
    /// Switching the share to a faster connection: true while the flow runs, and `switchResume` stays set until the share is back
    /// and what was running (export queue, Replace) has been resumed.
    @ObservationIgnored var linkSwitching = false
    @ObservationIgnored var switchResume: (export: Bool, replace: Bool)?
    @ObservationIgnored var fasterLinkAsked = false
    @ObservationIgnored var fasterLinkChecking = false
    var replaceQuitAfter = false  // Quit was chosen while Replace ran: quit once its delete step is done
    @ObservationIgnored var replaceSamples: [(date: Date, bytes: Int64)] = []  // same shape as the export ETA's
    @ObservationIgnored var replaceBytes: Int64 = 0
    var activity = loadActivity()
    var showActivity = false
    var showStatistics = false
    var showTrash = false
    /// Filled by the main window, which owns SwiftUI's openSettings action; the old showSettingsWindow: selector is ignored on macOS 14+.
    @ObservationIgnored var openSettingsWindow: (() -> Void)?

    /// Opens Settings, on `tab` when given ("general", "backup", "immich", "advanced").
    func showSettings(tab: String? = nil) {
        if let tab { UserDefaults.standard.set(tab, forKey: "settingsTab") }
        NSApp.activate(ignoringOtherApps: true)
        openSettingsWindow?()
    }

    func logActivity(_ title: String, summary: String, symbol: String, _ lines: [String]) {
        activity.insert(ActivityEntry(date: .now, title: title, summary: summary, lines: lines, symbol: symbol), at: 0)
        saveActivity()
    }
    func clearActivity() {
        activity = []
        saveActivity()
    }
    private func saveActivity() {
        // A new user's first run has no data folder yet; without it the write fails silently and the entry is lost.
        try? FileManager.default.createDirectory(at: activityURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? JSONEncoder().encode(activity).write(to: activityURL, options: .atomic)
    }
    var verifyEnded: Date?
    var verifyProgress: String?
    var verifyProblems: [VerifyProblem] = []
    var verifyOK: Int?
    var verifyLogFile: String?
    var verifyError: AppError?
    var verifyCancelled = false
    /// The running `verify` script (read-only, so killing it is safe); nil when none. Not set for the DB-writing reexport run.
    private(set) var verifyProcess: Process?
    /// The App Store build's stand-in for killing the process: the in-process verify polls it between files.
    @ObservationIgnored private var verifyCancel: CancelFlag?
    var verifyLog: [String] = []
    var verifySkipped: [String] = []  // volumes not plugged in: their items weren't checked

    /// Read-only check of the SSD against Photos and the DB (photos_tracker.py verify). `rehash` re-reads every file (slow).
    func verify(rehash: Bool) {
        guard !verifying, !syncing, !exporting, ssdConnected else { return }
        verifying = true
        verifyRehash = rehash
        showVerifySheet = true
        verifyEnded = nil
        verifyProgress = nil; verifyProblems = []; verifyOK = nil; verifyLogFile = nil; verifyError = nil; verifyLog = []; verifySkipped = []; verifyCancelled = false
        let cancel = CancelFlag()
        verifyCancel = cancel
        Task {
            let code = await runScript(["verify", "--root", exportRoot.path] + (rehash ? [] : ["--no-hash"])
                                       + (rawPairsFolder.isEmpty ? [] : ["--scan", rawPairsFolder]),
                                       onStart: { self.verifyProcess = $0 }, cancel: cancel) { line in
                switch parseVerifyLine(line) {
                case .problem(let p): self.verifyProblems.append(p); return
                case .progress(let text): self.verifyProgress = text; return
                case .skipped(let text): self.verifySkipped.append(text); return
                case let .done(ok, log): self.verifyOK = ok; self.verifyLogFile = log
                case .other: break
                }
                if !line.contains(" - WARNING - ") { self.verifyLog.append(line) }
            }
            verifyProcess = nil
            verifyCancelled = verifyCancelled && code != 0  // it finished on its own before the kill landed
            verifyError = verifyFailure(code: code, cancelled: verifyCancelled, log: verifyLog)
            verifyEnded = Date()
            verifying = false
            if verifyCancelled { return }  // the user asked for it: no sheet pop-up, sound or Dock bounce
            showVerifySheet = true  // the result must be seen even if the sheet was closed while it ran
            NSSound(named: verifyError == nil && verifyProblems.isEmpty ? "Glass" : "Basso")?.play()
            NSApp.requestUserAttention(.criticalRequest)  // Dock bounces until the user comes back (no-op if the app is in front)
        }
    }

    /// Stops the running check. Verify only reads, so nothing is left half-written (the report file is written at the very end).
    func cancelVerify() {
        #if APP_STORE
        guard verifying, let flag = verifyCancel else { return }
        verifyCancelled = true
        flag.set()
        #else
        guard let proc = verifyProcess, proc.isRunning else { return }
        verifyCancelled = true
        proc.terminate()
        let pid = proc.processIdentifier
        DispatchQueue.main.asyncAfter(deadline: .now() + 5) { if proc.isRunning { kill(pid, SIGKILL) } }
        #endif
    }

    // MARK: drives (see Drives.swift)
    var comparing = false
    var compareProgress: String?
    var copying = false
    var copyProgress: String?
    var trashing = false  // a move to a drive's Trash is running
    var copyTask: Task<Void, Never>?
    var immichSyncing = false
    var immichProgress: String?
    var immichResult: String?
    var immichRows: [ImmichRow] = []  // the Exports panel's Immich section
    var immichFraction: Double?
    var immichTask: Task<Void, Never>?
    var immichAutomatic = false  // the running Immich sync was started by the automatic after-backup sync
    var immichNotFound: Int?  // "not found in Immich" count of the last finished sync; nil when it failed
    @ObservationIgnored var immichAutoTask: Task<Void, Never>?
    var drives = loadDrives()
    /// Ids of the saved drives that are mounted; refreshed off the main thread because a stat of a stale share can hang.
    var connectedDrives = Set<String>()

    /// Verify found these exported files wrong (size, fingerprint, unreadable, missing): their items go back to pending,
    /// the old copies are moved to today's folder in the backup disk trash (deleted for good after 30 days), and the originals are queued again.
    /// Shared-album copies are only unmarked: they aren't originals and the app doesn't export them.
    /// `alsoExport`: pending items queued after the set-aside, so the two DB writers never overlap.
    func reexport(paths: Set<String>, alsoExport: Set<String> = []) {
        guard !verifying, !syncing, !exporting, !replacing else { return }  // export also writes the DB: never two writers
        let ids = items.filter { [$0.exportedPath, $0.liveVideoPath, $0.rawPath].contains { $0.map(paths.contains) == true } }.map(\.uuid)
        guard !ids.isEmpty else { return }
        showVerifySheet = false
        verifyProblems = []; verifyEnded = nil  // that result is stale now: its paths will hold the new, good copies
        verifying = true  // keeps Export/Sync disabled while the script rewrites the DB
        Task {
            let day = Date.ISO8601FormatStyle(timeZone: .current).year().month().day().format(.now)
            let aside = ssdTrashFolder.appendingPathComponent(day).path
            let code = await runScript(["unmark-exported"] + ids + ["--set-aside", aside])
            await load()
            verifying = false
            guard code == 0 else { status = String(localized: "Couldn't mark them as To Back Up (code \(code)): \(status)"); return }
            let again = Set(ids).union(alsoExport)
            export(items.filter { again.contains($0.uuid) && $0.shared != true && $0.inLibrary != false && !$0.isUnavailable })
        }
    }

    /// Exported copies of these items as the DB records them. No stat (`isDirectory:` is explicit, otherwise URL lstats the path): the share can be a slow network mount, so
    /// callers that build UI use this, and `showInFinder` checks existence off the main thread.
    func exportedFiles(_ ids: Set<String>) -> [URL] {
        ids.compactMap { byID[$0] }
            .flatMap { [$0.exportedPath, $0.liveVideoPath, $0.rawPath].compactMap { $0 }.map { URL(fileURLWithPath: $0, isDirectory: false) } }
    }

    /// Reveals the exported copies that exist. The stat of every file runs off the main thread; if the share doesn't
    /// answer in time nothing is revealed and the status asks to reconnect (better than a Finder window of dead paths).
    func showInFinder(_ ids: Set<String>, rootName: String) {
        let urls = exportedFiles(ids)
        Task {
            let found = await offMain(timeout: 15, fallback: []) { urls.filter { FileManager.default.fileExists(atPath: $0.path) } }
            if found.isEmpty { status = String(localized: "Connect \(rootName)") } else { NSWorkspace.shared.activateFileViewerSelecting(found) }
        }
    }

    static let previewID = "com.apple.Preview", quickTimeID = "com.apple.QuickTimePlayerX"

    /// The main exported file of each item, grouped by the app that opens it: stills in Preview, videos in QuickTime Player.
    /// A Live Photo's video and a RAW companion are left out on purpose (the still is what the user wants to look at).
    static func viewerGroups(_ items: [Item]) -> [(bundleID: String, urls: [URL])] {
        func urls(_ video: Bool) -> [URL] {
            items.filter { $0.isVideo == video }.compactMap(\.exportedPath).map { URL(fileURLWithPath: $0, isDirectory: false) }
        }
        return [(previewID, urls(false)), (quickTimeID, urls(true))].filter { !$0.1.isEmpty }.map { (bundleID: $0.0, urls: $0.1) }
    }

    /// Opens the backup copies straight in their viewer: revealing in Finder lists the whole (slow, networked) folder.
    /// Same off-main existence check and "Connect" fallback as `showInFinder`.
    func openBackupCopies(_ ids: Set<String>, rootName: String) {
        let groups = Store.viewerGroups(ids.compactMap { byID[$0] })
        Task {
            var opened = false
            for g in groups {
                let found = await offMain(timeout: 15, fallback: []) { g.urls.filter { FileManager.default.fileExists(atPath: $0.path) } }
                guard !found.isEmpty, let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: g.bundleID) else { continue }
                _ = try? await NSWorkspace.shared.open(found, withApplicationAt: app, configuration: NSWorkspace.OpenConfiguration())
                opened = true
            }
            if !opened { status = String(localized: "Connect \(rootName)") }
        }
    }

    /// A replaced RAW+JPEG is gone from Photos, so open its replacement; follows the chain, bounded against loops.
    static func photosUUID(for uuid: String, in byID: [String: Item]) -> String {
        var current = uuid
        for _ in 0..<5 { guard let next = byID[current]?.replacedBy else { break }; current = next }
        return current
    }

    func openInPhotos(_ uuid: String) {
        let target = Store.photosUUID(for: uuid, in: byID)
        if byID[target]?.inLibrary == false { status = String(localized: "No longer in Photos"); return }
        // Photos can't show a hidden photo until the Hidden album is unlocked, so the link would do nothing.
        if byID[target]?.hidden == true { status = String(localized: "It's in the Hidden album in Photos"); return }
        if let url = URL(string: "photos://asset?identifier=\(target)") { NSWorkspace.shared.open(url) }
    }

    /// Moves the items to Photos' Recently Deleted (both files of a RAW+JPEG pair go together). macOS asks to confirm;
    /// files on the SSD aren't touched. The App Store build marks them "Deleted from Photos" right away; otherwise the next Sync does.
    func deleteFromPhotos(_ ids: [String]) {
        #if APP_STORE
        // The delete is recorded in the DB, and the DB has one writer at a time (same rule as export).
        guard !replacing, !syncing, !verifying, runner == nil else {
            status = String(localized: "Wait until the current backup, scan or check finishes, then try again.")
            return
        }
        #endif
        let assets = PHAsset.fetchAssets(localIDs: ids.map { $0 + "/L0/001" })
        guard assets.count > 0 else { status = String(localized: "Not found in Photos (shared-album copies can't be deleted from here)"); return }
        let found = (0..<assets.count).map { assets.object(at: $0).localIdentifier.replacingOccurrences(of: "/L0/001", with: "") }
        Task {
            do {
                try await PHPhotoLibrary.shared().performChanges { PHAssetChangeRequest.deleteAssets(assets) }
                #if APP_STORE
                // The scan here never marks deletions, so record what Photos just deleted (only reached when it confirmed).
                _ = await runScript(["mark-deleted"] + found, onLine: { _ in })
                await load()
                status = String(localized: "Moved \(assets.count) to Recently Deleted in Photos.")
                #else
                status = String(localized: "Moved \(assets.count) to Recently Deleted in Photos. Scan Photos to update the list.")
                #endif
                logActivity(String(localized: "Delete from Photos"), summary: String(localized: "\(assets.count) moved to Recently Deleted"), symbol: "trash",
                            ids.compactMap { byID[$0].map { "✓ " + $0.filename } })
            } catch {
                // Cancel in macOS' confirmation lands here too.
                status = String(localized: "Nothing deleted: \(error.localizedDescription)")
            }
        }
    }

    // MARK: export

    /// `automatic`: started by the daily automatic backup (one file at a time while no window is open, quiet at the end).
    func export(_ selected: [Item], automatic: Bool = false) {
        // Every export path (Resume, Retry failed, menus) ends here: never two DB writers.
        guard !replacing, !syncing, !verifying else {
            status = String(localized: "Wait until the current backup, scan or check finishes, then try again.")
            return
        }
        if !selected.isEmpty { autoRun = automatic }  // a file the user queues makes it a normal run
        let active = Set(jobs.filter { !$0.isFinished }.map(\.id))
        for item in selected where !item.isExported && !active.contains(item.id) {
            jobs.append(Job(item: item))
        }
        saveQueue()
        guard runner == nil else { return }
        runner = Task {
            exportedPathOwners = Self.pathOwners(items)
            runFailed = 0; runDone = 0
            runBytes = 0; rateSamples = [(.now, 0)]  // a pause or a long gap mustn't drag the speed down
            defer {
                // Finished backup = ended clean with no failed or cancelled job left in the queue (a paused run is not).
                if runFailed == 0, !paused, pauseReason == nil,
                   jobs.allSatisfy({ if case .failed = $0.state { false } else { $0.state != .cancelled } }) { lastBackupFinished = Date() }
                if autoRun { finishAutomaticRun(failed: runFailed) } else { alertQueueEnded() }
                scheduleImmichAutoSync(exported: runDone)
            }
            if await PHPhotoLibrary.requestAuthorization(for: .readWrite) != .authorized {
                for job in jobs where job.state == .queued { fail(job, AppError.photosDenied) }
            } else {
                await runQueue()
            }
            saveQueue()
            runner = nil
            await load()
        }
    }

    /// Lowercased exported path → ids of the items that own it, built once per run so each job's "already on the disk" check is a lookup.
    /// Limit: lowercased() instead of caseInsensitiveCompare differs only for exotic Unicode case rules (Turkish İ); it errs toward "owned", the safe side.
    static func pathOwners(_ items: [Item]) -> [String: Set<String>] {
        var owners: [String: Set<String>] = [:]
        for it in items { if let p = it.exportedPath { owners[nameKey(p), default: []].insert(it.id) } }
        return owners
    }

    func ownedByAnother(_ path: String, than id: String) -> Bool { exportedPathOwners[nameKey(path)]?.contains { $0 != id } ?? false }

    /// Up to `maxConcurrentExports()` jobs at once. Each job leaves `.queued` the moment it starts, so the next pick can't take it.
    private func runQueue() async {
        await withTaskGroup(of: String.self) { group in
            var inFlight: [String: Int64] = [:]  // job id → bytes it may still need on the Mac
            while true {
                while !paused, inFlight.count < effectiveConcurrency(setting: maxConcurrentExports(), automatic: autoRun, windowOpen: windowOpen), let job = jobs.first(where: { $0.state == .queued }) {
                    if !ssdConnected { pauseForVolume(job); break }
                    let need = inFlight.values.reduce(0, +) + job.item.totalSize
                    if let free = internalFreeBytes(), !hasRoomToDownload(size: need, free: free) {
                        // With files in flight just wait for one to finish; pause only when nothing is left to free space.
                        if inFlight.isEmpty {
                            paused = true
                            pauseReason = .macDiskFull(free: bytes(free))
                        }
                        break
                    }
                    job.state = .downloading
                    inFlight[job.id] = job.item.totalSize
                    group.addTask { @MainActor in await self.exportOne(job); self.settle(job); return job.id }
                }
                guard !inFlight.isEmpty, let id = await group.next() else { break }
                inFlight[id] = nil
                // Every 30 s, not per file (one id per exported item in every write). A crash loses nothing: resume skips what the DB marks exported.
                if Date.now.timeIntervalSince(queueSavedAt) > 30 { saveQueue() }
            }
        }
    }

    /// The backup disk is gone: put the job back, pause, and say how to continue (it also resumes by itself when the disk mounts).
    private func pauseForVolume(_ job: Job) {
        job.state = .queued; job.progress = 0
        guard !pausedForVolume else { return }
        pausedForVolume = true
        paused = true
        pauseReason = .backupLocationLost(destinationName(exportRoot.path))
    }

    // MARK: leftover .partial files
    /// Every `.partial` the exporter started and hasn't seen renamed, saved so a crash or a dead disk can't lose track of it.
    /// The sweep touches only these exact paths: listing the backup folders (a big folder) over SMB blocks the
    /// share's session for minutes, and everything else on the share (even `ls`) queues behind it.
    private let partialsKey = "knownPartials"
    var knownPartials: Set<String> {
        get { Set(UserDefaults.standard.stringArray(forKey: partialsKey) ?? []) }
        set { UserDefaults.standard.set(Array(newValue), forKey: partialsKey) }
    }
    var inFlightPartials = Set<String>()
    private var sweep: Task<Void, Never>?

    /// Deletes the listed partials no job is writing, one path at a time, each off the main thread with its own timeout.
    /// Launch only, in the background: the queue never waits for it. A path that can't be reached stays listed for next time.
    func cleanupPartials() async {
        guard sweep == nil, ssdConnected else { return }
        let t = Task {
            for path in partialsToDelete(found: Array(knownPartials), inFlight: inFlightPartials) {
                guard !inFlightPartials.contains(path) else { continue }  // a retry may have reused a stale name since the list was made
                let gone = await offMain(fallback: false) {
                    do { try FileManager.default.removeItem(atPath: path); return true }
                    catch { return (error as NSError).code == NSFileNoSuchFileError }
                }
                if gone { knownPartials.remove(path) }
            }
        }
        sweep = t
        await t.value
        sweep = nil
    }

    // Counted per queue run (not from `jobs`, which "Clear Finished" can empty mid-run).
    private var runFailed = 0
    private var runDone = 0
    @ObservationIgnored private var runBytes: Int64 = 0
    /// (time, bytes finished this run) for the ETA; read only by the queue header.
    @ObservationIgnored private(set) var rateSamples: [(date: Date, bytes: Int64)] = []

    private func recordFinished(_ size: Int64) {
        runBytes += size
        rateSamples.append((.now, runBytes))
        rateSamples.removeAll { $0.date < .now.addingTimeInterval(-etaWindow) }
    }

    /// Once per queue run, not per file: sound when it ends, Dock bounce when something needs the user (failures, low-disk pause).
    private func alertQueueEnded() {
        if runFailed > 0 || pauseReason != nil {
            NSSound(named: "Basso")?.play()
            NSApp.requestUserAttention(.criticalRequest)  // bounces until the app is focused; no-op if it's in front
        } else if runDone > 0 && !paused {
            NSSound(named: "Glass")?.play()
        }
    }

    /// Stops right away: the file downloading now goes back to the front of the queue and restarts from zero on resume.
    func pause() {
        paused = true
        for job in jobs where job.state == .downloading {
            if let id = job.requestID { PHAssetResourceManager.default().cancelDataRequest(id) }
        }
    }

    func resume() {
        paused = false
        pausedForVolume = false
        pauseReason = nil
        export([])  // restarts the runner on the jobs already queued
    }

    func cancelAll() {
        for job in jobs where job.state == .queued { job.state = .cancelled }
        for job in jobs { if case .retrying = job.state { job.state = .cancelled } }
        for job in jobs where job.state == .downloading {
            job.state = .cancelled
            if let id = job.requestID { PHAssetResourceManager.default().cancelDataRequest(id) }
        }
        saveQueue()
    }

    func clearFinished() { jobs.removeAll { $0.isFinished } }

    /// Puts failed jobs back in the queue (e.g. after an iCloud network error).
    func retryFailed() {
        let isFailed: (Job) -> Bool = { if case .failed = $0.state { true } else { false } }
        let failed = jobs.filter(isFailed)
        jobs.removeAll(where: isFailed)
        export(currentItems(of: failed))
    }

    /// A failed job holds the item as it was when queued; a size fixed by a later scan only shows in `byID`.
    func currentItems(of jobs: [Job]) -> [Item] { jobs.map { byID[$0.id] ?? $0.item } }

    /// A job `exportOne` has finished with is never left mid-flight, or the Tasks panel would show it working forever.
    /// Every normal path already sets a final state (done, failed, cancelled) or puts it back in the queue; this catches one that forgot.
    func settle(_ job: Job) {
        switch job.state {
        case .downloading, .saving, .retrying:
            fail(job, ExportError(String(localized: "The backup stopped before this file was recorded. Back it up again.")))
        default: break
        }
    }

    private func fail(_ job: Job, _ error: Error) {
        let problem = AppError(error)
        job.problem = problem
        job.state = .failed(problem.rowText)
        runFailed += 1
        logError(job.item, problem.rowText, error)
    }

    private let queueKey = "exportQueue"
    /// Unfinished jobs survive a quit or crash and are resumed on the next launch.
    private func saveQueue() {
        UserDefaults.standard.set(jobs.filter { !$0.isFinished }.map(\.id), forKey: queueKey)
        queueSavedAt = .now
    }
    @ObservationIgnored private var queueSavedAt = Date.distantPast

    /// Run once at launch: delete .partial files left by a run that died mid-download, then resume the saved queue.
    func resumeAfterLaunch() async {
        // .task re-runs when the window reopens; with a queue running, a .partial on disk is a live download.
        guard jobs.isEmpty, ssdConnected else { return }  // keep the saved queue until the SSD is back
        Task { await cleanupPartials() }  // background: the queue must never wait on the share for this
        let byID = Dictionary(items.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let resume = (UserDefaults.standard.stringArray(forKey: queueKey) ?? []).compactMap { byID[$0] }.filter { !$0.isExported && !$0.isUnavailable }
        // Limit: the expired-trash purge only runs on a launch with no queue to resume (one DB writer at a time); a later launch catches up.
        guard !resume.isEmpty else { emptyTrash(days: ssdTrashDays); return }
        export(resume)
        status = paused ? String(localized: "\(resume.count) backups paused (Resume in Tasks)")
                        : String(localized: "Resuming \(resume.count) unfinished backups")
    }

    private func exportOne(_ job: Job) async {
        let item = job.item
        guard ssdConnected else { pauseForVolume(job); return }
        guard let asset = PHAsset.fetchAssets(localIDs: [item.uuid + "/L0/001"]).firstObject else {
            fail(job, AppError(title: String(localized: "No longer in Photos"), safe: String(localized: "Nothing was changed. Only the backup has this file."))); return
        }
        let resources = PHAssetResource.assetResources(for: asset)
        let wanted: [PHAssetResourceType] = item.isVideo ? [.video] : [.photo, .alternatePhoto]
        guard let res = resources.first(where: { $0.originalFilename == item.filename })
                ?? resources.first(where: { wanted.contains($0.type) }) else {
            fail(job, AppError(title: String(localized: "Couldn't find the original file"), safe: String(localized: "Nothing was changed."), fix: .retryFailed)); return
        }

        // Originals Photos keeps behind the main file: a Live Photo's short video, a RAW+JPEG pair's RAW. They are exported
        // next to the main file under its name (IMG_1.HEIC + IMG_1.MOV, PHOTO1.JPG + PHOTO1.ARW) so importers pair them again.
        var companions: [(res: PHAssetResource, kind: CompanionKind)] = []
        if !item.isVideo {
            if let video = resources.first(where: { $0.type == .pairedVideo }) { companions.append((video, .liveVideo)) }
            let otherType: PHAssetResourceType = res.type == .alternatePhoto ? .photo : .alternatePhoto
            if let raw = resources.first(where: { $0 !== res && $0.type == otherType }) { companions.append((raw, .raw)) }
        }
        let rawPair = companions.contains { $0.kind == .raw }
        let live = companions.contains { $0.kind == .liveVideo }, isVideo = item.isVideo
        // Only a custom RAW + JPEG folder touches the disk here; off the main thread like every other check of the share.
        let folder = rawPair ? await offMain(fallback: nil as URL?) { exportFolder(isVideo: isVideo, live: live, rawPair: true) }
                             : exportFolder(isVideo: isVideo, live: live, rawPair: false)

        // Every file takes the main file's name and the same " (n)" if that name is taken.
        let base = (res.originalFilename as NSString).deletingPathExtension
        let names = [res.originalFilename] + companions.map { base + "." + ($0.res.originalFilename as NSString).pathExtension }
        var finals: [URL] = [], partials: [URL] = []
        var reservedPaths: [String] = []
        defer {
            let release = reservedPaths
            reservedDestinations.withLock { $0.subtract(release.map(nameKey)) }  // after the DB mark: the mark is what makes the file "owned"
            inFlightPartials.subtract(partials.map(\.path))
        }
        // A slow share can time the folder check out; that is handled like any transient error below (pause or retry), not failed at once.
        var diskUnavailable = false
        do {
            guard let dir = folder else {
                diskUnavailable = true
                throw ExportError(String(localized: "The folder for RAW + JPEG pairs isn't available: \(rawPairsFolder). Connect its disk or change it in Settings."))
            }
            // Already on the SSD from an earlier run whose DB mark failed: same name, byte-exact size, and no other item owns that file.
            // Just mark it, don't copy again. Names repeat in Photos, so the ownership check is what keeps two items from sharing one file.
            // Limit: not for Live Photos or RAW+JPEG (two files to match); a failed mark there means a second copy with " (1)".
            let existing = dir.appendingPathComponent(res.originalFilename)
            let claimable = companions.isEmpty && item.sizeBytes > 0 && !ownedByAnother(existing.path, than: item.id)
            // Folder, name choice and reservation off the main thread, the name choice under one lock so two jobs never pick the same name.
            // Up to 8 jobs queue on that lock while the share is busy writing, so the wait is long: the old 4 s limit failed jobs with a
            // bare 256  A timeout here is the disk being slow, not a bad file: retried like a missing folder.
            let size = item.sizeBytes
            let abandoned = OSAllocatedUnfairLock(initialState: false)
            let planned = await offMain(timeout: 30, fallback: nil as Result<DestinationPlan, NSError>?) {
                do { try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true) } catch { return .failure(error as NSError) }
                return reservedDestinations.withLock { reserved in
                    let plan = planDestination(dir: dir, names: names, claimable: claimable, expectedSize: size, reserved: &reserved)
                    // The job gave up while this waited: nobody will release these names, so don't keep them.
                    // Limit: a plan that finishes in the same instant as the timeout can still leak its names; a relaunch clears them.
                    if abandoned.withLock({ $0 }) {
                        switch plan { case .alreadyThere(let f): reserved.remove(nameKey(f.path)); case .fresh(let u): reserved.subtract(u.map { nameKey($0.path) }) }
                        return nil
                    }
                    return .success(plan)
                }
            }
            guard let planned else {
                abandoned.withLock { $0 = true }
                diskUnavailable = true
                throw ExportError(String(localized: "The backup location didn't answer in time while choosing the file name (it is busy or slow)"))
            }
            let plan = try await inStep(String(localized: "Couldn't prepare the folder on the backup location")) { try planned.get() }
            switch plan {
            case .alreadyThere(let file):
                reservedPaths = [file.path]
                job.state = .saving
                // Nothing to compare it to (the original download is gone); record what's on disk for a later "Verify".
                await markExported(job, at: file, sha256: try? await offMainWrite { try sha256OfFile(file) })
                return
            case .fresh(let urls):
                finals = urls
            }
            reservedPaths = finals.map(\.path)
            partials = finals.map { $0.appendingPathExtension("partial") }
            inFlightPartials.formUnion(partials.map(\.path))
            knownPartials.formUnion(partials.map(\.path))
            if job.state == .cancelled { throw CancellationError() }  // cancelled while the destination was being chosen
            let share = 1 / Double(names.count)  // progress bar: an equal slice per file
            let (written, sourceHash) = try await download(res, to: partials[0], job: job, from: 0, share: share)
            // Photos' recorded size should match the original byte-for-byte; a mismatch means don't trust this copy.
            if item.sizeBytes > 0 && written != item.sizeBytes {
                throw ExportError(String(localized: "Size doesn't match (\(written) vs \(item.sizeBytes) bytes)"))
            }
            var extras: [ExportedCompanion] = []
            for (i, c) in companions.enumerated() {
                let (cWritten, cHash) = try await download(c.res, to: partials[i + 1], job: job, from: share * Double(i + 1), share: share)
                if let expected = c.kind == .raw ? item.rawSize : item.liveVideoSize, expected > 0, cWritten != expected {
                    throw ExportError(String(localized: "Size doesn't match (\(cWritten) vs \(expected) bytes)"))
                }
                extras.append(ExportedCompanion(kind: c.kind, url: finals[i + 1], sha256: cHash))
            }
            let taken = asset.creationDate
            // The rename is the only atomic check that a name is free: if it says the name exists (the share showed it free at
            // planning time, or another writer took it since), pick the next free suffix and try again. Never overwrites.
            // The share's "does it exist" answer can't be trusted (SMB caches not-found per spelling while the server ignores case),
            // so after a name clash the rename itself probes each next suffix.
            let moveOne: (Int, URL) throws -> Void = { i, final in
                try moveAndStamp(partials[i], to: final, taken: taken)
            }
            let undoOne: (Int, URL) -> Void = { i, final in try? FileManager.default.moveItem(at: final, to: partials[i]) }
            let current = finals
            let renameStep = String(localized: "Couldn't rename the finished file on the backup location")
            do {
                try await inStep(renameStep) {
                    try await offMainWrite {
                        try moveSetOrUndo(current, move: moveOne, undo: undoOne)
                    }
                }
            } catch let e as StepError where isNameTaken(rootError(e)) {
                let fresh = try await inStep(renameStep) { try await offMainWrite {
                    try reservedDestinations.withLock { reserved in
                        try probeSuffixes(dir: dir, names: names, reserved: &reserved, move: moveOne, undo: undoOne)
                    }
                } }
                inFlightPartials.subtract(partials.map(\.path))
                finals = fresh
                reservedPaths += fresh.map(\.path)
            }

            // A rename retry may have moved the set to new names: record where the companions really are.
            extras = zip(extras, finals.dropFirst()).map { ExportedCompanion(kind: $0.kind, url: $1, sha256: $0.sha256) }
            knownPartials.subtract(partials.map(\.path))  // renamed: nothing left to sweep
            await markExported(job, at: finals[0], sha256: sourceHash, companions: extras)
        } catch {
            let doomed = partials, moved = finals
            // A set moved halfway (photo in place, video or RAW not): take the moved ones back out so no half pair stays behind.
            // They are ours: the reserved names didn't exist. Off the main thread and bounded: the share may be gone.
            await offMain(fallback: ()) {
                let fm = FileManager.default
                doomed.forEach { try? fm.removeItem(at: $0) }
                if moved.count > 1, moved.contains(where: { !fm.fileExists(atPath: $0.path) }) { moved.forEach { try? fm.removeItem(at: $0) } }
            }
            let root = exportRoot.path
            let reachable = await offMain(fallback: false) { FileManager.default.fileExists(atPath: root) }
            switch failureAction(paused: paused, jobCancelled: job.state == .cancelled, userCancelError: rootError(error).code == NSUserCancelledError,
                                 rootReachable: reachable, autoRetry: diskUnavailable || UserDefaults.standard.bool(forKey: "autoRetry"),
                                 retryable: diskUnavailable || isRetryable(error), attempts: job.attempts) {
            case .requeueForPause:
                job.state = .queued; job.progress = 0
            case .cancel:
                job.state = .cancelled
            case .volumeGone:
                logError(item, String(localized: "The backup location disconnected; the queue was paused"), error)
                pauseForVolume(job)
            case .retry:
                // iCloud sometimes refuses downloads for a while (seen: 102 instant failures in 15 s). Wait here, which
                // holds this slot, instead of burning through the queue.
                job.attempts += 1
                let wait = 30 * job.attempts
                logError(item, String(localized: "Retry \(job.attempts) of 3 in \(wait) s: \(AppError(error).rowText)"), error)
                job.state = .retrying(wait); job.progress = 0
                try? await Task.sleep(for: .seconds(wait))
                if case .retrying = job.state { job.state = .queued }
            case .fail:
                fail(job, error)
            }
        }
    }

    /// Downloads one original resource into `partial` and checks the copy on the SSD is bit-identical to what Photos delivered.
    /// Returns its size and SHA-256. `from`/`share`: the slice of the job's progress bar this file fills.
    private func download(_ res: PHAssetResource, to partial: URL, job: Job, from: Double, share: Double) async throws -> (Int64, String) {
        let handle = try await inStep(String(localized: "Couldn't create the temporary file on the backup location")) {
            try await offMainWrite {
                FileManager.default.createFile(atPath: partial.path, contents: nil)
                return try FileHandle(forWritingTo: partial)
            }
        }
        // Cancelled while the share was opening the file (no request to cancel yet): stop here, the catch removes the partial.
        if job.state == .cancelled { try? await offMainWrite { try handle.close() }; throw CancellationError() }
        job.state = .downloading
        let opts = PHAssetResourceRequestOptions()
        opts.isNetworkAccessAllowed = true
        opts.progressHandler = { p in DispatchQueue.main.async { job.progress = from + p * share } }
        var writeError: Error?
        var hasher = SHA256()  // fingerprint of the bytes exactly as Photos delivered them
        let requestError: Error? = await withCheckedContinuation { cont in
            // PhotoKit calls these on its own serial queue (PHAssetResourceManager.h), so each chunk's write stays off main.
            job.requestID = PHAssetResourceManager.default().requestData(for: res, options: opts, dataReceivedHandler: { data in
                guard writeError == nil else { return }
                do { try handle.write(contentsOf: data); hasher.update(data: data) } catch { writeError = error }
            }, completionHandler: { cont.resume(returning: $0) })
        }
        job.requestID = nil
        if job.state != .cancelled { job.state = .saving }  // before the await: Cancel only touches .downloading jobs, so it can't be lost during the fsync
        let written = try await offMainWrite {
            _ = fcntl(handle.fileDescriptor, F_FULLFSYNC)  // push it to the SSD itself before re-reading
            try? handle.close()
            // Which side failed: the disk we write to, or Photos handing the bytes over.
            if let err = writeError { throw StepError(step: String(localized: "Couldn't write to the backup location"), underlying: err) }
            if let err = requestError { throw StepError(step: String(localized: "Photos couldn't hand over the file"), underlying: err) }
            return (try FileManager.default.attributesOfItem(atPath: partial.path)[.size] as? NSNumber)?.int64Value ?? 0
        }
        guard written > 0 else { throw ExportError(String(localized: "The file came out empty")) }
        // Re-read the copy from the SSD: its fingerprint must equal what Photos delivered, bit for bit.
        let sourceHash = hex(hasher.finalize())
        // Off the main thread: hashing a multi-GB video would freeze the window.
        guard try await offMainWrite({ try sha256OfFile(partial) }) == sourceHash else {
            throw ExportError(String(localized: "The copy on the backup location isn't identical to the original (different fingerprint). It was deleted; back it up again."))
        }
        return (written, sourceHash)
    }

    private struct MarkRequest {
        let entry: [String: String]
        let command: String
        let done: CheckedContinuation<(code: Int32, line: String), Never>
    }
    @ObservationIgnored private var pendingMarks: [MarkRequest] = []
    @ObservationIgnored private var markWriting = false

    /// Queues one mark. Writing the DB costs a full load + dump (~1 s), so while one write runs, finished files pile
    /// up and the next write takes all of them at once. That is also the "one DB writer at a time" guarantee.
    func submitMark(_ entry: [String: String], command: String = "mark-exported-batch") async -> (code: Int32, line: String) {
        await withCheckedContinuation { cont in
            pendingMarks.append(MarkRequest(entry: entry, command: command, done: cont))
            if !markWriting { markWriting = true; Task { await drainMarks() } }
        }
    }

    private func drainMarks() async {
        while !pendingMarks.isEmpty {
            // Exports and Replace never run together, but one script call can only do one kind.
            let command = pendingMarks[0].command
            let batch = pendingMarks.filter { $0.command == command }
            pendingMarks.removeAll { $0.command == command }
            // A file, not argv: a batch can hold hundreds of paths.
            let file = FileManager.default.temporaryDirectory.appendingPathComponent("mark-batch-\(UUID().uuidString).json")
            var failures: [String: String] = [:]
            var lastLine = ""
            var code: Int32 = -1
            if let data = try? JSONSerialization.data(withJSONObject: batch.map(\.entry)), (try? data.write(to: file)) != nil {
                code = await runScript([command, file.path]) { line in
                    lastLine = line
                    let f = line.components(separatedBy: "\t")
                    if f.count >= 3, f[0] == "FAIL" { failures[f[1]] = f[2] }
                }
                try? FileManager.default.removeItem(at: file)
            }
            for r in batch { r.done.resume(returning: markResult(code: code, lastLine: lastLine, failures: failures, uuid: r.entry["uuid"] ?? "")) }
        }
        markWriting = false
    }

    private func markExported(_ job: Job, at file: URL, sha256: String?, companions: [ExportedCompanion] = []) async {
        var entry = ["uuid": job.item.uuid, "path": file.path]
        if let sha256 { entry["sha256"] = sha256 }
        for c in companions {
            entry[c.kind == .raw ? "raw_path" : "video_path"] = c.url.path
            entry[c.kind == .raw ? "raw_sha256" : "video_sha256"] = c.sha256
        }
        let (code, lastLine) = await submitMark(entry)
        if code == 0, var it = byID[job.id] {
            // Mirror the DB now, not at the end of the queue: the item leaves Pendientes, the footer total moves,
            // and the "already on the SSD" check sees this file as owned (exact duplicates in one batch get their own copy).
            it.exported = true
            it.exportedPath = file.path
            exportedPathOwners[nameKey(file.path), default: []].insert(it.id)
            it.liveVideoPath = companions.first { $0.kind == .liveVideo }?.url.path
            it.rawPath = companions.first { $0.kind == .raw }?.url.path
            it.exportedAt = ISO8601DateFormatter.string(from: .now, timeZone: .current, formatOptions: [.withFullDate, .withTime, .withColonSeparatorInTime, .withDashSeparatorInDate])
            replaceItem(it)
        }
        if code == 0 { job.state = .done(file.deletingLastPathComponent().lastPathComponent + "/" + file.lastPathComponent); runDone += 1; recordFinished(job.item.totalSize) } else {
            fail(job, AppError(title: String(localized: "\(file.lastPathComponent) is on the backup but not recorded yet"),
                               safe: String(localized: "It won't be copied twice. Back it up again to record it."), fix: .retryFailed, details: "\(lastLine) (code \(code))"))
        }
    }

    /// Runs photos.sh with args. Each output line goes to `onLine` (on the main thread), or to `status` if none.
    /// `cancel` only matters in the App Store build, where the command runs in-process and polls it (no Process to kill).
    func runScript(_ args: [String], onStart: ((Process) -> Void)? = nil, cancel: CancelFlag? = nil, onLine: ((String) -> Void)? = nil) async -> Int32 {
        #if APP_STORE
        // The sandbox can't run Python: the ported commands and the PhotoKit scan run in-process, and their lines arrive as they are produced.
        let lang = scriptLanguage, root = exportRoot
        let portedLine: (String) -> Void = { line in DispatchQueue.main.async { if let onLine { onLine(line) } else { self.status = line } } }
        let code = await Task.detached { () -> Int32? in
            let command = args.first ?? ""
            let code: Int32?
            if command == "sync" {
                func mb(_ flag: String) -> Int64 { args.firstIndex(of: flag).flatMap { Int64(args[$0 + 1]) } ?? 0 }
                code = PhotoKitSync.run(dbURL: dbURL, thresholds: SyncThresholds(videoBytes: mb("--min-video-mb") << 20, photoBytes: mb("--min-photo-mb") << 20),
                                        cancel: cancel, emit: portedLine)
            } else {
                code = TrackerCommands.run(args, dbURL: dbURL, lang: lang, cancel: cancel, emit: portedLine)?.code
            }
            // The copy the script keeps in iCloud Drive; here it goes next to the backup (DBBackup). Reads never change the DB.
            if code == 0, !isRunningTests, !["verify", "compare-folder"].contains(command) {
                DBBackup.write(db: dbURL, backupRoot: root, force: command == "sync")
            }
            return code
        }.value
        if let code {
            await TrackerCommands.drainMainQueue()  // the last lines must reach `onLine` before the caller reads them
            return code
        }
        #endif
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/bin/bash")
        // --lang goes right after the command so every status line comes out in the app's language.
        proc.arguments = [scriptsFolder.appendingPathComponent("photos.sh").path] + args.prefix(1) + ["--lang", scriptLanguage] + args.dropFirst()
        var env = ["PYTHONUNBUFFERED": "1", "PHOTOS_TRACKER_DB": dbURL.path, "PHOTOS_TRACKER_LOG_DIR": launchMigration.logFolder.path]
        if !isRunningTests, ICloudListBackup.isOn() {
            ICloudListBackup.prepare(icon: NSApp.applicationIconImage)
            env["PHOTOS_TRACKER_ICLOUD_BACKUP"] = "1"
        }
        proc.environment = ProcessInfo.processInfo.environment.merging(env) { $1 }
        let pipe = Pipe()
        proc.standardOutput = pipe
        proc.standardError = pipe
        let queue = DispatchQueue(label: "photos.sh.output")
        var pending = ""
        let emit: (String) -> Void = { line in
            DispatchQueue.main.async { if let onLine { onLine(line) } else { self.status = line } }
        }
        let consume: (Data, Bool) -> Void = { data, flush in
            pending += String(decoding: data, as: UTF8.self)
            var lines = pending.components(separatedBy: .newlines)
            pending = flush ? "" : lines.removeLast()
            lines.filter { !$0.isEmpty }.forEach(emit)
        }
        pipe.fileHandleForReading.readabilityHandler = { h in
            let data = h.availableData
            queue.sync { consume(data, false) }
        }
        return await withCheckedContinuation { cont in
            proc.terminationHandler = { p in
                pipe.fileHandleForReading.readabilityHandler = nil
                // Read what's left so the final lines ("Sync complete…") aren't lost.
                let rest = pipe.fileHandleForReading.readDataToEndOfFile()
                queue.sync { consume(rest, true) }
                DispatchQueue.main.async { cont.resume(returning: p.terminationStatus) }
            }
            do { try proc.run(); onStart?(proc) } catch {
                pipe.fileHandleForReading.readabilityHandler = nil
                cont.resume(returning: -1)
            }
        }
    }
}

enum SyncEvent: Equatable {
    case loaded(Int)
    case done(new: Int, updated: Int, deleted: Int)
    case warning
    case other
}

/// Maps photos_tracker.py sync output lines to progress events.
func parseSyncLine(_ line: String) -> SyncEvent {
    if line.contains(" - WARNING - ") { return .warning }
    let nums = line.split(whereSeparator: { !$0.isNumber }).compactMap { Int($0) }
    if line.hasPrefix("Loaded "), let n = nums.first { return .loaded(n) }
    if line.hasPrefix("Sync complete:"), nums.count >= 3 { return .done(new: nums[0], updated: nums[1], deleted: nums[2]) }
    return .other
}

/// The error shown for a finished verify run: nil when it succeeded or the user cancelled it.
func verifyFailure(code: Int32, cancelled: Bool, log: [String]) -> AppError? {
    code == 0 || cancelled ? nil : .checkFailed(code: code, log: log)
}

struct VerifyProblem: Hashable {
    let kind: String, path: String, detail: String
}

enum VerifyEvent: Equatable {
    case problem(VerifyProblem)
    case progress(String)
    case skipped(String)
    case done(ok: Int, log: String)
    case other
}

/// Maps photos_tracker.py verify output lines to events. Problems are tab-separated: PROBLEM, kind, path, detail.
func parseVerifyLine(_ line: String) -> VerifyEvent {
    let parts = line.components(separatedBy: "\t")
    if parts.count == 4, parts[0] == "PROBLEM" { return .problem(VerifyProblem(kind: parts[1], path: parts[2], detail: parts[3])) }
    if line.hasPrefix("SKIPPED\t") { return .skipped(String(line.dropFirst(8))) }
    if line.hasPrefix("Checked "), let nums = line.split(separator: " ").dropFirst().first?.split(separator: "/"), nums.count == 2 {
        let sizes = (line.components(separatedBy: " · ").last ?? "").components(separatedBy: " of ")
        let (done, total) = sizes.count == 2 ? (sizes[0], sizes[1]) : ("", "")
        return .progress(String(localized: "\(String(nums[0])) of \(String(nums[1])) files · \(done) of \(total)"))
    }
    if line.hasPrefix("Verify complete:"), let ok = Int(line.split(separator: " ")[2]) {
        return .done(ok: ok, log: line.components(separatedBy: "Log: ").last ?? "")
    }
    return .other
}

struct CompareResult: Hashable, Identifiable, Codable {
    var group: String  // a decision moves it
    let path: String, size: Int64, detail: String
    var ssdPath = ""  // for "on_ssd": the identical copy on the backup SSD; for "probably", the same-name file there
    var decided: String?  // "unique" or "same" when you decided this "Probably" row (set by `Drive.effective`, never by the script)
    var ssdSize: Int64?  // size of the SSD copy when you decided "same"
    var id: String { path }
}

/// "12 already on the SSD (1 GB) · 3 nowhere else (2 GB) · …", the counts of a finished comparison.
func compareSummary(_ rows: [CompareResult]) -> String {
    func stat(_ group: String) -> (n: Int, size: String) {
        let r = rows.filter { $0.group == group }
        return (r.count, bytes(r.reduce(0) { $0 + $1.size }))
    }
    let ssd = stat("on_ssd"), none = stat("nowhere")
    return [String(localized: "\(ssd.n) already on the backup location (\(ssd.size))"),
            String(localized: "\(none.n) nowhere else (\(none.size))"),
            String(localized: "\(stat("probably").n) probably"),
            String(localized: "\(stat("in_icloud").n) only in iCloud")].joined(separator: " · ")
}

enum CompareEvent: Equatable {
    case result(CompareResult)
    case progress(String)
    case done(log: String)
    case other
}

/// Maps photos_tracker.py compare-folder output lines to events. Results are tab-separated: RESULT, group, path, size, detail, SSD path.
func parseCompareLine(_ line: String) -> CompareEvent {
    let parts = line.components(separatedBy: "\t")
    if parts.count == 6, parts[0] == "RESULT", let size = Int64(parts[3]) {
        return .result(CompareResult(group: parts[1], path: parts[2], size: size, detail: parts[4], ssdPath: parts[5]))
    }
    if line.hasPrefix("Compared "), let nums = line.split(separator: " ").dropFirst().first?.split(separator: "/"), nums.count == 2 {
        return .progress(String(localized: "\(String(nums[0])) of \(String(nums[1])) files"))
    }
    if line.hasPrefix("Compare complete:") { return .done(log: line.components(separatedBy: "Log: ").last ?? "") }
    return .other
}

/// An error tagged with the export step it came from, so the queue says "Couldn't write to the backup disk: ..." and not a bare
/// "The file couldn't be opened. (NSCocoaErrorDomain 256)". Retry and log logic look through it with `rootError`.
struct StepError: LocalizedError {
    let step: String
    let underlying: Error
    var errorDescription: String? { AppError(self).rowText }
}

func rootError(_ error: Error) -> NSError { ((error as? StepError)?.underlying ?? error) as NSError }

/// Runs one step of an export and tags whatever it throws with `step`. Cancellation and errors that already explain themselves pass through.
func inStep<T>(_ step: String, _ work: () async throws -> T) async throws -> T {
    do { return try await work() } catch is CancellationError { throw CancellationError() } catch let e as ExportError { throw e } catch let e as StepError { throw e } catch { throw StepError(step: step, underlying: error) }
}

struct ExportError: LocalizedError {
    let errorDescription: String?
    init(_ message: String) { errorDescription = message }
}

/// What one record in a batch gets back: a failed script fails all of them, a FAIL line fails only its uuid.
func markResult(code: Int32, lastLine: String, failures: [String: String], uuid: String) -> (code: Int32, line: String) {
    if code != 0 { return (code, lastLine) }
    if let why = failures[uuid] { return (1, why) }
    return (0, "")
}

/// "3 hours, 5 min" style, as in the export queue header.
func timeLeftText(_ seconds: TimeInterval) -> String {
    Duration.seconds(seconds.rounded()).formatted(.units(allowed: [.days, .hours, .minutes], width: .abbreviated, maximumUnitCount: 2))
}

/// How long the speed looks back, and the least data before an ETA is worth showing.
let etaWindow: TimeInterval = 600

/// Speed from bytes finished inside the window; nil until there are 2 minutes or 3 samples of data.
func exportEstimate(samples: [(date: Date, bytes: Int64)], now: Date, remaining: Int64) -> (bytesPerSecond: Double, seconds: TimeInterval)? {
    let recent = samples.filter { $0.date >= now.addingTimeInterval(-etaWindow) }
    guard let first = recent.first, let last = recent.last else { return nil }
    let span = last.date.timeIntervalSince(first.date), done = last.bytes - first.bytes
    guard span > 0, done > 0, span >= 120 || recent.count >= 3 else { return nil }
    let rate = Double(done) / span
    return (rate, Double(max(remaining, 0)) / rate)
}
