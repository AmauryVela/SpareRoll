import Foundation

// The pure half of the PhotoKit scan (docs/PHOTOKIT-PARITY.md): plain values in, the same per-item records the Python scan
// writes into heavy_photos_db.json out. No Photos calls here, so tests feed it fakes. Records are JSON dictionaries (not
// `Item`) so merging keeps every field the scan doesn't own (exported_path, sha256, first_seen, ...).

typealias DBEntry = [String: Any]

enum ScanSubtype { case live, portrait, panorama, screenshot, screenRecording, slowMo, timeLapse, burst, selfie }
enum ScanRole { case photo, video, alternatePhoto, pairedVideo, adjustmentData, fullSizePhoto, other }

struct ScanResource {
    var role: ScanRole
    var filename: String
    var uti: String = ""
    var size: Int64?  // nil when PhotoKit's undocumented fileSize isn't there
}

/// What PhotoKit tells us about one asset, copied out so the mapping never touches a PHAsset.
struct ScanAsset {
    var localIdentifier: String
    var isVideo: Bool
    var date: Date?
    var duration: Double = 0
    var favorite = false
    var hidden = false
    var inSharedAlbum = false  // PHAsset.sourceType == cloud shared: the reduced copy, not an original
    var subtypes: Set<ScanSubtype> = []
    var albums: [String] = []
    var resources: [ScanResource] = []
}

private let rawExtensions: Set<String> = ["raf", "arw", "cr2", "cr3", "nef", "dng", "orf", "rw2", "raw", "srw", "pef"]
func isRawFilename(_ name: String) -> Bool { rawExtensions.contains((name as NSString).pathExtension.lowercased()) }

/// "<uuid>/L0/001" -> "<uuid>": the DB is keyed by the bare Photos UUID.
func uuidFromLocalIdentifier(_ id: String) -> String { id.components(separatedBy: "/").first ?? id }

// One formatter for a very large number of assets (they are costly to create); ISO8601DateFormatter is thread-safe.
private let isoFormatter: ISO8601DateFormatter = {
    let f = ISO8601DateFormatter()
    f.timeZone = .current
    return f
}()
private func isoDate(_ d: Date) -> String { isoFormatter.string(from: d) }

/// The record the Python scan would write for this asset. Keys PhotoKit can't know (in_icloud, named_people) are left out.
func scanRecord(_ a: ScanAsset, now: String) -> DBEntry {
    let main = a.resources.first { $0.role == (a.isVideo ? .video : .photo) } ?? a.resources.first
    let alt = a.resources.first { $0.role == .alternatePhoto }
    let live = a.resources.first { $0.role == .pairedVideo }
    let name = main?.filename ?? ""
    var kinds: [String] = []  // same order as MEDIA_KINDS in the script
    for (sub, label) in [(ScanSubtype.live, "live_photo"), (.portrait, "portrait"), (.selfie, "selfie"), (.screenRecording, "screen_recording"),
                         (.burst, "burst"), (.panorama, "panorama"), (.slowMo, "slow_mo"), (.timeLapse, "time_lapse")] where a.subtypes.contains(sub) {
        kinds.append(label)
    }
    let uti = main?.uti ?? ""
    if isRawFilename(name) || uti == "public.camera-raw-image" { kinds.append("raw") }
    if uti == "com.compuserve.gif" { kinds.append("gif") }
    if alt != nil { kinds.append("raw_jpeg") }
    var r: DBEntry = [
        "uuid": uuidFromLocalIdentifier(a.localIdentifier),
        "filename": name,
        "size_bytes": main?.size ?? 0,
        "type": a.isVideo ? "video" : "photo",
        "date": a.date.map(isoDate) ?? NSNull(),
        "duration_seconds": a.isVideo ? a.duration : NSNull(),
        "in_library": true,
        "last_seen": now,
        "trashed_in_photos": false,  // Recently Deleted assets aren't fetchable, so anything we see isn't in it
        "shared_with_you": false,
        "albums": Array(Set(a.albums)).sorted(),
        "favorite": a.favorite,
        "screenshot": a.subtypes.contains(.screenshot),
        "shared": a.inSharedAlbum,
        "kinds": kinds,
        "hidden": a.hidden,
        "edited": a.resources.contains { $0.role == .adjustmentData || $0.role == .fullSizePhoto },
    ]
    if let s = alt?.size { r["raw_size"] = s }
    if let s = live?.size { r["live_video_size"] = s }
    return r
}

struct SyncThresholds { var videoBytes: Int64 = 0, photoBytes: Int64 = 0 }

/// Same rule as the script: videos and photos need their threshold, RAW files are always tracked.
func passesThreshold(_ e: DBEntry, _ t: SyncThresholds) -> Bool {
    let size = (e["size_bytes"] as? NSNumber)?.int64Value ?? 0
    if size == 0 { return true }  // unknown size (shared-album items have none via PhotoKit): tracked, never dropped on a guess
    if e["type"] as? String == "video" { return size >= t.videoBytes }
    if (e["kinds"] as? [String])?.contains("raw") == true { return true }
    return size >= t.photoBytes
}

struct MergeResult { var db: [String: DBEntry]; var added = 0, updated = 0, newlyDeleted = 0 }

/// The script's sync merge, in memory (nothing is written here). Items the scan can't see for a reason of its own, a Recently
/// Deleted photo or an unsaved Shared with You one, are left as they were instead of being marked deleted.
/// `markMissingDeleted: false` (the App Store build): PhotoKit never says "this asset was deleted", it only stops listing it, which
/// is also what a trashed or Shared with You item looks like, so absence alone must not change the DB.
func mergeScan(_ records: [DBEntry], into old: [String: DBEntry], now: String, thresholds: SyncThresholds, markMissingDeleted: Bool = true) -> MergeResult {
    var res = MergeResult(db: old)
    var seen = Set<String>()
    for r in records {
        guard let id = r["uuid"] as? String else { continue }
        seen.insert(id)
        guard passesThreshold(r, thresholds) else { continue }
        var e = res.db[id] ?? [:]
        if res.db[id] == nil { res.added += 1 } else { res.updated += 1 }
        let oldSize = (e["size_bytes"] as? NSNumber)?.int64Value ?? 0
        e.merge(r) { $1 }
        // A scan size of 0 means unknown (Item needs the key, so it is written as 0): keep the stored real size.
        if (r["size_bytes"] as? NSNumber)?.int64Value ?? 0 == 0, oldSize > 0 { e["size_bytes"] = oldSize }
        for key in ["raw_size", "live_video_size"] where r[key] == nil { e[key] = nil }
        if e["first_seen"] == nil { e["first_seen"] = now }
        if e["exported"] == nil { e["exported"] = false }
        for key in ["exported_at", "exported_path"] where e[key] == nil { e[key] = NSNull() }
        e["deleted_at"] = nil
        res.db[id] = e
    }
    for (id, var e) in res.db where markMissingDeleted && !seen.contains(id) && e["in_library"] as? Bool != false {
        if e["trashed_in_photos"] as? Bool == true || e["shared_with_you"] as? Bool == true { continue }
        e["in_library"] = false
        e["deleted_at"] = now
        res.db[id] = e
        res.newlyDeleted += 1
    }
    return res
}

// MARK: Parity report

private let comparedFields = ["filename", "type", "size_bytes", "raw_size", "live_video_size", "favorite", "hidden", "shared", "screenshot",
                              "edited", "albums", "kinds", "duration_seconds", "date"]

/// A comparable form of a DB value: nil/null/false-ish absent sizes compare equal to 0, lists compare as sets, numbers by value.
private func normalized(_ v: Any?, _ field: String) -> String {
    if v == nil || v is NSNull { return field.hasSuffix("_size") ? "0" : "" }
    if let a = v as? [String] { return a.sorted().joined(separator: "|") }
    if field == "duration_seconds", let n = v as? NSNumber { return String(Int(n.doubleValue.rounded())) }
    if let n = v as? NSNumber { return n.stringValue }
    return "\(v!)"
}

private let fractionalFormatter: ISO8601DateFormatter = {
    let f = ISO8601DateFormatter()
    f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    return f
}()

private func sameInstant(_ a: Any?, _ b: Any?) -> Bool {
    func parse(_ v: Any?) -> Date? { (v as? String).flatMap { fractionalFormatter.date(from: $0) ?? isoFormatter.date(from: $0) } }
    guard let x = parse(a), let y = parse(b) else { return parse(a) == nil && parse(b) == nil }
    return abs(x.timeIntervalSince(y)) <= 1  // Python keeps the photo's own time zone, PhotoKit gives an instant
}

/// Diffs a PhotoKit scan against the current DB: what the maintainer reads to decide whether the scan can replace osxphotos.
func parityReport(scan: [DBEntry], db: [String: DBEntry], thresholds: SyncThresholds) -> String {
    let scanned = Dictionary(scan.filter { passesThreshold($0, thresholds) }.compactMap { r in (r["uuid"] as? String).map { ($0, r) } },
                             uniquingKeysWith: { a, _ in a })
    let tracked = db.filter { $0.value["in_library"] as? Bool != false }
    func counts(_ items: [DBEntry]) -> [String: Int] {
        var c: [String: Int] = [:]
        for e in items {
            c["type:\(e["type"] as? String ?? "?")", default: 0] += 1
            for k in e["kinds"] as? [String] ?? [] { c["kind:\(k)", default: 0] += 1 }
            if e["shared"] as? Bool == true { c["shared", default: 0] += 1 }
            if e["hidden"] as? Bool == true { c["hidden", default: 0] += 1 }
        }
        return c
    }
    let a = counts(Array(tracked.values)), b = counts(Array(scanned.values))
    var out = ["PhotoKit parity: DB \(tracked.count) items in library, scan \(scanned.count) (thresholds \(thresholds.videoBytes)/\(thresholds.photoBytes) bytes)", "", "Counts (DB / scan)"]
    for k in Set(a.keys).union(b.keys).sorted() { out.append("  \(k): \(a[k] ?? 0) / \(b[k] ?? 0)") }

    func label(_ e: DBEntry) -> String { "\(e["uuid"] as? String ?? "?") \(e["filename"] as? String ?? "")" }
    let missing = tracked.filter { scanned[$0.key] == nil }.map(\.value)
    func isExpected(_ e: DBEntry) -> Bool { e["trashed_in_photos"] as? Bool == true || e["shared_with_you"] as? Bool == true }
    let expected = missing.filter(isExpected), unexpected = missing.filter { !isExpected($0) }
    out += ["", "In DB, missing from scan: \(missing.count) (\(expected.count) expected: Recently Deleted or Shared with You)"]
    out += unexpected.prefix(20).map { "  " + label($0) }
    let extra = scanned.filter { db[$0.key] == nil }
    out += ["", "In scan, not in DB: \(extra.count)"] + extra.values.prefix(20).map { "  " + label($0) }

    out += ["", "Field mismatches on items in both"]
    for f in comparedFields {
        var bad: [String] = []
        for (id, r) in scanned {
            guard let e = tracked[id] else { continue }
            let same = f == "date" ? sameInstant(e[f], r[f]) : normalized(e[f], f) == normalized(r[f], f)
            if !same { bad.append("\(id) db=\(normalized(e[f], f)) scan=\(normalized(r[f], f))") }
        }
        out.append("  \(f): \(bad.count)")
        out += bad.sorted().prefix(5).map { "      " + $0 }
    }
    let merged = mergeScan(scan, into: db, now: "dry-run", thresholds: thresholds)
    out += ["", "Dry-run merge (nothing written): \(merged.added) new, \(merged.updated) updated, \(merged.newlyDeleted) would be marked deleted"]
    return out.joined(separator: "\n") + "\n"
}
