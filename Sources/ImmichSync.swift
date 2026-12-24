import AppKit
import Security
import SwiftUI

let immichURLKey = "immichURL"
let immichAwayURLKey = "immichAwayURL"
let immichRootKey = "immichRoot"
let immichMediaTagsKey = "immichMediaTags"
let immichDeletedTagKey = "immichDeletedTag"
let immichAutoSyncKey = "immichAutoSync"

/// Photos' "Media Types" sidebar names (English, as Photos shows them) for each tracker kind. Kinds without an entry have no Photos
/// equivalent and are skipped.
let mediaTypeNames: [String: String] = [
    "selfie": "Selfies", "live_photo": "Live Photos", "portrait": "Portrait", "panorama": "Panoramas", "time_lapse": "Time-lapse",
    "slow_mo": "Slo-mo", "burst": "Bursts", "screen_recording": "Screen Recordings", "gif": "Animated", "raw": "RAW", "raw_jpeg": "RAW + JPEG",
]
let mediaTagValues = Set(mediaTypeNames.values).union(["Screenshots"])
let deletedTag = "Deleted from Photos"
/// The only tags the sync ever adds or removes in Immich. They are top-level; a tag that already has the same name is reused.
let managedTagValues = mediaTagValues.union([deletedTag])

let mediaTagColor = "#0A84FF"  // Photos' sidebar blue
let deletedTagColor = "#FF453A"

/// POST /tags bodies for the tags that don't exist yet, so the color is set only on creation.
func immichTagCreateBodies(adding: Set<String>, existing: Set<String>) -> [[String: String]] {
    adding.subtracting(existing).sorted().map { ["name": $0, "color": $0 == deletedTag ? deletedTagColor : mediaTagColor] }
}

/// Same rule as the "Deleted from Photos" filter, minus the items whose files are in the backup-disk trash.
func isTaggedDeleted(_ item: Item) -> Bool { item.inLibrary == false && item.replacedBy == nil && item.trashedAt == nil }

/// The Media Type tags an item should carry.
func mediaTags(of item: Item) -> Set<String> {
    Set((item.kinds ?? []).compactMap { mediaTypeNames[$0] } + (item.screenshot == true ? ["Screenshots"] : []))
}

/// A Debug build (bundle id ending ".debug") has its own Keychain item, so it never reads the installed app's key.
/// The service name stays "Photos Tracker Immich" after the rename on purpose: the key saved by the old app is found as is, nothing to copy.
private let keychainItem: [String: Any] = [
    kSecClass as String: kSecClassGenericPassword,
    kSecAttrService as String: "Photos Tracker Immich" + ((Bundle.main.bundleIdentifier ?? "").hasSuffix(".debug") ? ".debug" : ""),
    kSecAttrAccount as String: "api-key",
]

/// Under XCTest the key lives in memory: touching the real Keychain pops a permission alert on screen.
private var testImmichKey = ""

/// The API key lives in the Keychain, never in UserDefaults.
func immichAPIKey() -> String {
    if isRunningTests { return testImmichKey }
    var found: AnyObject?
    guard SecItemCopyMatching(keychainItem.merging([kSecReturnData as String: true]) { $1 } as CFDictionary, &found) == errSecSuccess,
          let data = found as? Data else { return "" }
    return String(decoding: data, as: UTF8.self)
}

func setImmichAPIKey(_ key: String) {
    if isRunningTests { testImmichKey = key } else {
        SecItemDelete(keychainItem as CFDictionary)
        if !key.isEmpty { SecItemAdd(keychainItem.merging([kSecValueData as String: Data(key.utf8)]) { $1 } as CFDictionary, nil) }
    }
    NotificationCenter.default.post(name: .immichKeyChanged, object: nil)
}

extension Notification.Name { static let immichKeyChanged = Notification.Name("immichKeyChanged") }

/// Whether a key is stored. Asks for attributes only, never the secret, so the Keychain can't show a prompt.
func immichKeyStored() -> Bool { isRunningTests ? !testImmichKey.isEmpty : SecItemCopyMatching(keychainItem as CFDictionary, nil) == errSecSuccess }

/// What a sync does: albums to create, asset ids to put in each album, exported files Immich doesn't know (yet), and the
/// assets whose favorite flag must follow Photos (mark / unmark).
struct ImmichPlan: Equatable {
    var create: [String] = []
    var add: [String: [String]] = [:]
    var notFound: [String] = []
    var mark: [String] = []
    var unmark: [String] = []
    var photosAlbums: Set<String> = []  // every album title the tracker knows, exported or not
    var mapped: Set<String> = []  // Immich ids of every asset that maps to a tracker item
    var mappedFavorites = 0  // mapped assets that are favorites in Immich now
    var wantedTags: [String: Set<String>] = [:]  // Immich id to the managed tags it should carry
    var managedTags: [String: Set<String>] = [:]  // Immich id to the tags the sync may add or remove on it (media types need known kinds)
}

/// One album's removals: asset ids to take out, and whether the album itself goes (only when nothing is left in it).
struct ImmichRemoval: Equatable { var id: String, name: String, ids: [String], deleteAlbum: Bool }

/// The safety brake for removals and unmarks: more than 500, or more than 50 and over 20% of what is mapped, means Photos is probably
/// half synced or the path is wrong, so nothing is removed.
/// Assets per request: small enough that one call never nears the 120 s timeout, and that progress moves between calls.
let immichBatchSize = 500
func immichBatches<T>(_ a: [T], size: Int = immichBatchSize) -> [ArraySlice<T>] {
    stride(from: 0, to: a.count, by: size).map { a[$0..<min($0 + size, a.count)] }
}

/// The whole run's bar: one unit per album check, favorite batch, album, tag read and tag batch. The total gets corrected as the
/// real work becomes known, so the bar never moves backwards.
struct ImmichProgress {
    var total: Int, done = 0
    private var shown = 0.0
    init(total: Int) { self.total = total }
    mutating func advance(_ n: Int = 1) -> Double {
        done += n
        shown = max(shown, min(1, Double(done) / Double(max(total, 1))))
        return shown
    }
}

/// Tag work known before the tags are read: one read per wanted tag and one add batch per `immichBatchSize` assets.
func immichTagUnitsEstimate(_ wanted: [String: Set<String>]) -> Int {
    var counts: [String: Int] = [:]
    for tags in wanted.values { for t in tags { counts[t, default: 0] += 1 } }
    return counts.values.reduce(counts.count) { $0 + ($1 + immichBatchSize - 1) / immichBatchSize }
}

enum ImmichAutoAction { case skip, schedule, restart }

/// Whether a finished backup run should (re)start the automatic Immich sync. Nothing exported, a paused queue, the toggle off or Immich
/// not configured never sync; a second run while one is waiting restarts the wait (one pending sync at a time) so the new files get scanned.
func immichAutoAction(enabled: Bool, configured: Bool, exported: Int, paused: Bool, pending: Bool) -> ImmichAutoAction {
    guard enabled, configured, exported > 0, !paused else { return .skip }
    return pending ? .restart : .schedule
}

/// One retry only, and only when the first run still missed files (Immich may not have finished scanning).
func immichAutoRetryDue(notFound: Int?, attempt: Int) -> Bool { attempt == 0 && (notFound ?? 0) > 0 }

/// External libraries whose import paths contain the backup folder or sit inside it.
func immichLibraryIDs(_ libraries: [[String: Any]], root: String) -> [String] {
    func trim(_ p: String) -> String { p.count > 1 && p.hasSuffix("/") ? String(p.dropLast()) : p }
    let root = trim(root)
    return libraries.compactMap { lib in
        let paths = (lib["importPaths"] as? [String] ?? []).map(trim)
        guard let id = lib["id"] as? String, paths.contains(where: { root == $0 || root.hasPrefix($0 + "/") || $0.hasPrefix(root + "/") }) else { return nil }
        return id
    }
}

/// Asks Immich to scan the library that holds the backup folder (GET /libraries needs library.read, POST /libraries/{id}/scan needs
/// library.update) so fresh exports exist before the sync reads. Returns a note only when it had to skip; the scan itself is queued, not awaited.
private func immichScanLibrary(base: String, key: String, root: String) async -> String? {
    var needs = "library.read"
    do {
        let ids = immichLibraryIDs(try await immichRequest(base, key, "GET", "/libraries") as? [[String: Any]] ?? [], root: root)
        guard !ids.isEmpty else { return String(localized: "Library scan skipped: no Immich library has the backup folder as its import path") }
        needs = "library.update"
        for id in ids { _ = try await immichRequest(base, key, "POST", "/libraries/\(id)/scan") }
        return nil
    } catch let e as ImmichError where e.status == 401 || e.status == 403 {
        return String(localized: "Library scan skipped: the API key needs \(needs)")
    } catch { return nil }  // unreachable or similar: the sync right after reports it
}

func immichBrake(_ n: Int, of mapped: Int) -> Bool { n > 500 || (n > 50 && n * 5 > mapped) }

/// What to take out of Immich's albums. `albums` are the Immich albums to consider with their current members. An album whose
/// name is a Photos album loses the mapped assets no longer in it. An album this app created (`created`: id to name) whose
/// Photos album is gone loses all its mapped assets and is deleted when nothing else is left. Unmapped assets are never touched.
func immichRemovals(_ plan: ImmichPlan, albums: [(id: String, name: String, members: Set<String>)], created: [String: String]) -> (removals: [ImmichRemoval], mappedMemberships: Int) {
    var out: [ImmichRemoval] = [], mappedMemberships = 0
    for a in albums {
        let inPhotos = plan.photosAlbums.contains(a.name)
        guard inPhotos || created[a.id] == a.name else { continue }
        let mappedHere = a.members.intersection(plan.mapped)
        mappedMemberships += mappedHere.count
        let gone = inPhotos ? mappedHere.subtracting(plan.add[a.name] ?? []) : mappedHere
        let deleteAlbum = !inPhotos && a.members.subtracting(gone).isEmpty
        if !gone.isEmpty || deleteAlbum { out.append(ImmichRemoval(id: a.id, name: a.name, ids: gone.sorted(), deleteAlbum: deleteAlbum)) }
    }
    return (out, mappedMemberships)
}

/// `assets` maps Immich's original path to its asset id. Only each item's main exported file is looked up: Immich keeps a
/// Live Photo's video and a RAW's companion with the main asset. Albums none of whose files are in Immich yet are left out.
/// Favorites mirror Photos for every asset that maps to an item with a known favorite flag; other assets are never touched.
func immichPlan(_ items: [Item], exportRoot: String, immichRoot: String, assets: [String: String], existing: Set<String>, alreadyFavorite: Set<String> = [], mediaTagsOn: Bool = false, deletedTagOn: Bool = false) -> ImmichPlan {
    // Names can differ in Unicode form between macOS and the NAS.
    let norm = { (s: String) in s.precomposedStringWithCanonicalMapping }
    let ids = Dictionary(assets.map { (norm($0.key), $0.value) }, uniquingKeysWith: { a, _ in a })
    let from = exportRoot.hasSuffix("/") ? String(exportRoot.dropLast()) : exportRoot
    let to = immichRoot.isEmpty ? from : (immichRoot.hasSuffix("/") ? String(immichRoot.dropLast()) : immichRoot)
    var plan = ImmichPlan()
    var seen: [String: Set<String>] = [:], wanted: [String: Bool] = [:], wantedOrder: [String] = []
    for item in items where item.shared != true {
        let albums = item.albums ?? []
        plan.photosAlbums.formUnion(albums)
        guard let path = item.exportedPath, path.hasPrefix(from + "/") else { continue }
        guard let id = ids[norm(to + path.dropFirst(from.count))] else { if !albums.isEmpty { plan.notFound.append(path) }; continue }
        plan.mapped.insert(id)
        if mediaTagsOn, item.kinds != nil {
            plan.managedTags[id, default: []].formUnion(mediaTagValues)
            plan.wantedTags[id, default: []].formUnion(mediaTags(of: item))
        }
        if deletedTagOn {
            plan.managedTags[id, default: []].insert(deletedTag)
            if isTaggedDeleted(item) { plan.wantedTags[id, default: []].insert(deletedTag) }
        }
        if let fav = item.favorite {
            if wanted[id] == nil { wantedOrder.append(id) }
            wanted[id] = (wanted[id] ?? false) || fav  // two items on one asset: a favorite wins
        }
        for album in albums where seen[album, default: []].insert(id).inserted { plan.add[album, default: []].append(id) }
    }
    plan.mark = wantedOrder.filter { wanted[$0] == true && !alreadyFavorite.contains($0) }
    plan.unmark = wantedOrder.filter { wanted[$0] == false && alreadyFavorite.contains($0) }
    plan.mappedFavorites = wantedOrder.filter { alreadyFavorite.contains($0) }.count
    plan.create = plan.add.keys.filter { !existing.contains($0) }.sorted()
    return plan
}

/// Tag changes: `wanted` is the tag set per asset, `managed` the tags the sync may touch on each asset, `current` the members of each
/// managed tag now. Only the fixed managed tags, and only on assets that manage them, are touched. `memberships` counts those current
/// memberships (the brake's base).
func immichTagChanges(wanted: [String: Set<String>], managed: [String: Set<String>], current: [String: Set<String>]) -> (add: [String: [String]], remove: [String: [String]], memberships: Int) {
    var add: [String: [String]] = [:], remove: [String: [String]] = [:], memberships = 0
    for tag in managedTagValues.sorted() {
        let have = current[tag] ?? []
        let mine = Set(managed.filter { $0.value.contains(tag) }.keys)
        memberships += have.intersection(mine).count
        let want = Set(wanted.filter { $0.value.contains(tag) }.keys)
        if !want.subtracting(have).isEmpty { add[tag] = want.subtracting(have).sorted() }
        let gone = have.filter { mine.contains($0) && !want.contains($0) }
        if !gone.isEmpty { remove[tag] = gone.sorted() }
    }
    return (add, remove, memberships)
}

struct ImmichError: LocalizedError { let errorDescription: String?; var status = 0 }

private func immichRequest(_ base: String, _ key: String, _ method: String, _ path: String, _ body: [String: Any]? = nil) async throws -> Any {
    guard let url = URL(string: base.trimmingCharacters(in: CharacterSet(charactersIn: "/ ")) + "/api" + path) else {
        throw ImmichError(errorDescription: String(localized: "Can't reach Immich: check the server URL."))
    }
    var request = URLRequest(url: url)
    request.httpMethod = method
    request.timeoutInterval = 120
    request.setValue(key, forHTTPHeaderField: "x-api-key")
    if let body {
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
    }
    let data: Data, response: URLResponse
    do { (data, response) = try await URLSession.shared.data(for: request) } catch let e as URLError {
        if e.code == .cancelled { throw CancellationError() }
        throw ImmichError(errorDescription: String(localized: "Can't reach Immich: check the server URL."))
    }
    let code = (response as? HTTPURLResponse)?.statusCode ?? 0
    if code == 401 { throw ImmichError(errorDescription: String(localized: "Immich refused the API key: check the API key."), status: 401) }
    guard (200..<300).contains(code) else { throw ImmichError(errorDescription: String(localized: "Immich answered with error \(code)."), status: code) }
    return data.isEmpty ? [:] : try JSONSerialization.jsonObject(with: data)  // 204 answers have no body
}

/// The address to sync with: home first, then the away one if set. With neither answering it returns home, so the usual
/// "can't reach Immich" error shows.
func immichPickBase(home: String, away: String, reachable: (String) async -> Bool) async -> String {
    let away = away.trimmingCharacters(in: .whitespaces)
    if away.isEmpty || home.isEmpty { return home }
    if await reachable(home) { return home }
    return await reachable(away) ? away : home
}

/// Immich's unauthenticated ping, with a short timeout so a missing home network doesn't stall the sync.
func immichPing(_ base: String) async -> Bool {
    guard let url = URL(string: base.trimmingCharacters(in: CharacterSet(charactersIn: "/ ")) + "/api/server/ping") else { return false }
    var request = URLRequest(url: url)
    request.timeoutInterval = 4
    guard let (_, response) = try? await URLSession.shared.data(for: request) else { return false }
    return (response as? HTTPURLResponse)?.statusCode == 200
}

/// True when 90% or more of the exported items are missing in Immich: almost always a wrong path or an unfinished scan.
func immichMostlyMissing(notFound: Int, matched: Int) -> Bool { notFound > 0 && notFound * 10 >= (notFound + matched) * 9 }

/// One line of the activity panel's Immich section.
struct ImmichRow: Identifiable, Equatable {
    enum Kind { case ok, info, warning, failed }
    let id = UUID()
    var kind: Kind, text: String, details: [String] = []
    var problem: AppError?  // shown as an error card instead of one line
}

extension ImmichRow {
    init(_ problem: AppError, kind: Kind = .warning) { self.init(kind: kind, text: problem.title, problem: problem) }
}

/// What the running sync tells the panel: progress text, bar fraction (nil = unknown), or a finished line.
enum ImmichEvent { case text(String), fraction(Double?), row(ImmichRow) }

struct ImmichResult { var removed = 0, albumsDeleted = 0, removalsSkipped = 0, unmarkSkipped = 0, removalsDenied = false, marked = 0, unmarked = 0, favoritesSkipped = false, read = 0, matched = 0, created = 0, added = 0, already = 0, failed = 0, cancelled = false, tagsAdded = 0, tagsRemoved = 0, tagsSkipped = 0, tagsDenied = false; var notFound: [String] = [] }

/// Reads every asset path Immich knows. Immich v3.4 answers a plain `page` request with `assets.nextPage` (the string page
/// number, null at the end); `cursor`/`nextCursor` only exists in the new request shape, which can't be mixed with `page`,
/// so the cursor is only a fallback for servers that answer with it alone. `search` sends one POST /search/metadata body.
/// No `visibility` filter is sent: that returns timeline, archived and hidden assets of the key's user.
func readImmichAssets(search: ([String: Any]) async throws -> Any, progress: (Int) -> Void) async throws -> (assets: [String: String], favorites: Set<String>) {
    var assets: [String: String] = [:], ids = Set<String>(), favorites = Set<String>()
    var next: [String: Any]? = ["page": 1]
    while let paging = next, !Task.isCancelled {
        let body = paging.merging(["size": 1000, "withStacked": true]) { $1 }  // stacked RAW+JPEG members are assets too
        let page = ((try await search(body)) as? [String: Any])?["assets"] as? [String: Any]
        var fresh = 0
        for a in page?["items"] as? [[String: Any]] ?? [] {
            guard let p = a["originalPath"] as? String, let id = a["id"] as? String else { continue }
            assets[p] = id
            if a["isFavorite"] as? Bool == true { favorites.insert(id) }
            if ids.insert(id).inserted { fresh += 1 }
        }
        progress(ids.count)
        // A page with nothing new means the server ignored the paging: stop instead of looping forever.
        if fresh == 0 { break }
        if let n = (page?["nextPage"] as? String).flatMap({ Int($0) }) { next = ["page": n] }
        else if let c = page?["nextCursor"] as? String { next = ["cursor": c] }
        else { next = nil }
    }
    return (assets, favorites)
}

func immichHint(_ r: ImmichResult) -> String? {
    immichMostlyMissing(notFound: r.notFound.count, matched: r.matched) ? String(localized: "Check \"Path in Immich\" (for example /mnt/library) and that Immich finished scanning.") : nil
}

let immichCreatedKey = "immichCreatedAlbums"

/// Makes the Media Type tags follow Photos. The tags' members come from one paged search per existing tag (`tagIds`): the plain
/// asset search doesn't return reliable tag lists. Missing tags are created with the upsert.
private func syncMediaTags(_ plan: ImmichPlan, base: String, key: String, result: inout ImmichResult, progress: inout ImmichProgress, emit: @escaping (ImmichEvent) async -> Void) async throws {
    let wanted = plan.wantedTags, managed = plan.managedTags
    let used = Set(managed.values.flatMap { $0 })  // tags no asset manages (a toggle is off) are neither read nor created
    let estimate = immichTagUnitsEstimate(wanted)
    await emit(.text(String(localized: "Checking media type tags…")))
    var ids: [String: String] = [:]
    for t in (try await immichRequest(base, key, "GET", "/tags")) as? [[String: Any]] ?? [] {
        if let v = t["value"] as? String, let id = t["id"] as? String, used.contains(v) { ids[v] = id }
    }
    progress.total += ids.count - estimate  // the reads are known now; batches are added once the changes are
    var current: [String: Set<String>] = [:]
    for (i, (value, id)) in ids.sorted(by: { $0.key < $1.key }).enumerated() {
        try Task.checkCancellation()
        let (n, total, name) = (i + 1, ids.count, value)
        let found = try await readImmichAssets(search: { try await immichRequest(base, key, "POST", "/search/metadata", $0.merging(["tagIds": [id]]) { $1 }) }) { count in
            Task { await emit(.text(String(localized: "Reading tag \(name) (\(n) of \(total))… \(count.formatted())"))) }
        }
        current[value] = Set(found.assets.values)
        await emit(.fraction(progress.advance()))
    }
    let changes = immichTagChanges(wanted: wanted, managed: managed, current: current)
    var remove = changes.remove
    let removing = remove.values.reduce(0) { $0 + $1.count }
    if immichBrake(removing, of: changes.memberships) {
        result.tagsSkipped = removing
        remove = [:]
        await emit(.row(ImmichRow(kind: .warning, text: String(localized: "Media type tag removals skipped: \(removing) would be removed — check that the last scan finished"))))
    }
    progress.total += (Array(changes.add.values) + Array(remove.values)).reduce(0) { $0 + immichBatches($1).count }
    // Only tags missing from Immich are created, with the default color; existing ones keep whatever color they have.
    for body in immichTagCreateBodies(adding: Set(changes.add.keys), existing: Set(ids.keys)) {
        if let t = (try await immichRequest(base, key, "POST", "/tags", body)) as? [String: Any], let id = t["id"] as? String, let v = t["name"] as? String { ids[v] = id }
    }
    var unchanged = 0
    for tag in managedTagValues.sorted() {
        let (adds, removes) = (changes.add[tag] ?? [], remove[tag] ?? [])
        guard let id = ids[tag], !adds.isEmpty || !removes.isEmpty else { unchanged += 1; continue }
        var added = 0, removed = 0, failed = 0
        for (list, isAdd) in [(adds, true), (removes, false)] {
            var sent = 0
            for batch in immichBatches(list) {
                try Task.checkCancellation()
                let name = tag, (done, total) = (sent.formatted(), list.count.formatted())
                await emit(.text(isAdd ? String(localized: "Tagging \(name): \(done) of \(total)") : String(localized: "Untagging \(name): \(done) of \(total)")))
                let reply = try await immichRequest(base, key, isAdd ? "PUT" : "DELETE", "/tags/\(id)/assets", ["ids": Array(batch)]) as? [[String: Any]] ?? []
                let ok = reply.filter { $0["success"] as? Bool == true }.count
                if isAdd { added += ok } else { removed += ok }
                failed += batch.count - ok
                sent += batch.count
                await emit(.fraction(progress.advance()))
            }
        }
        result.tagsAdded += added
        result.tagsRemoved += removed
        let parts = [tag, String(localized: "\(added.formatted()) added"), String(localized: "\(removed.formatted()) removed")] + (failed > 0 ? [String(localized: "\(failed) failed")] : [])
        await emit(.row(ImmichRow(kind: failed > 0 ? .failed : .ok, text: parts.joined(separator: " · "))))
    }
    if unchanged > 0 { await emit(.row(ImmichRow(kind: .info, text: String(localized: "\(unchanged) tags unchanged")))) }
}

/// Reads Immich's library once, then makes its albums and favorites follow Photos. Only assets that map to a tracker item are
/// ever removed or unmarked.
private func immichSync(_ items: [Item], root: String, immichRoot: String, base: String, key: String, mediaTagsOn: Bool, deletedTagOn: Bool, emit: @escaping (ImmichEvent) async -> Void) async throws -> ImmichResult {
    await emit(.fraction(nil))
    let (assets, favorites) = try await readImmichAssets(search: { try await immichRequest(base, key, "POST", "/search/metadata", $0) }) { n in
        Task { await emit(.text(String(localized: "Reading the Immich library… \(n)"))) }
    }
    try Task.checkCancellation()  // a cancelled read is partial: don't report its "not found" as real
    var albumIDs: [String: String] = [:], listed: [(id: String, name: String)] = []
    for a in (try await immichRequest(base, key, "GET", "/albums")) as? [[String: Any]] ?? [] {
        if let name = a["albumName"] as? String, let id = a["id"] as? String { albumIDs[name] = albumIDs[name] ?? id; listed.append((id, name)) }
    }
    // Ids of albums this app made (a deleted one drops out); only those may be deleted later.
    var created = (UserDefaults.standard.dictionary(forKey: immichCreatedKey) as? [String: String] ?? [:]).filter { c in listed.contains { $0.id == c.key } }
    let plan = immichPlan(items, exportRoot: root, immichRoot: immichRoot, assets: assets, existing: Set(albumIDs.keys), alreadyFavorite: favorites, mediaTagsOn: mediaTagsOn, deletedTagOn: deletedTagOn)
    var result = ImmichResult(read: Set(assets.values).count, matched: Set(plan.add.values.joined()).count, notFound: plan.notFound)
    await emit(.row(ImmichRow(kind: .ok, text: String(localized: "Read \(result.read) assets from Immich"))))
    // Favorites follow Photos, both ways. Needs the asset.update permission on the key.
    let unmarkBraked = immichBrake(plan.unmark.count, of: plan.mappedFavorites)
    if unmarkBraked {
        result.unmarkSkipped = plan.unmark.count
        await emit(.row(ImmichRow(kind: .warning, text: String(localized: "Favorites unmark skipped: \(plan.unmark.count) would be unmarked — check that the last scan finished"))))
    }
    // Albums to check are known now, so the bar can cover the whole run from here; the read before it has no known total.
    let candidates = listed.filter { albumIDs[$0.name] == $0.id || created[$0.id] == $0.name }
    let favoriteLists = [(plan.mark, true), (plan.unmark, false)].filter { $0.1 || !unmarkBraked }
    var progress = ImmichProgress(total: favoriteLists.reduce(0) { $0 + immichBatches($1.0).count } + candidates.count + plan.add.count + immichTagUnitsEstimate(plan.wantedTags))
    let favoriteTotal = favoriteLists.reduce(0) { $0 + $1.0.count }
    do {
        for (ids, flag) in favoriteLists {
            for batch in immichBatches(ids) {
                try Task.checkCancellation()
                await emit(.text(String(localized: "Updating favorites: \((result.marked + result.unmarked).formatted()) of \(favoriteTotal.formatted())")))
                _ = try await immichRequest(base, key, "PUT", "/assets", ["ids": Array(batch), "isFavorite": flag])
                if flag { result.marked += batch.count } else { result.unmarked += batch.count }
                await emit(.fraction(progress.advance()))
            }
        }
        await emit(.row(ImmichRow(kind: .ok, text: String(localized: "\(result.marked) favorites marked · \(result.unmarked) unmarked"))))
    } catch let e as ImmichError where e.status == 403 {
        result.favoritesSkipped = true
        await emit(.row(ImmichRow(.immichKey(needs: "asset.update"))))
    }
    // Current members of the albums that may lose assets, then the brake over the whole run.
    var members: [(id: String, name: String, members: Set<String>)] = []
    for (i, c) in candidates.enumerated() {
        try Task.checkCancellation()
        await emit(.text(String(localized: "Checking albums… \(i + 1) of \(candidates.count)")))
        let detail = try await immichRequest(base, key, "GET", "/albums/\(c.id)") as? [String: Any]
        members.append((c.id, c.name, Set((detail?["assets"] as? [[String: Any]] ?? []).compactMap { $0["id"] as? String })))
        await emit(.fraction(progress.advance()))
    }
    let (planned, mappedMemberships) = immichRemovals(plan, albums: members, created: created)
    var removals = planned
    let removing = removals.reduce(0) { $0 + $1.ids.count }
    if immichBrake(removing, of: mappedMemberships) {
        result.removalsSkipped = removing
        removals = []
        await emit(.row(ImmichRow(kind: .warning, text: String(localized: "Album removals skipped: \(removing) would be removed — check that the last scan finished"))))
    }
    // Removes one album's assets, then the album if it is left empty. A 403 stops all removals without failing the sync.
    func apply(_ r: ImmichRemoval) async throws -> Int {
        guard !result.removalsDenied else { return 0 }
        var done = 0
        do {
            for start in stride(from: 0, to: r.ids.count, by: 500) {
                let reply = try await immichRequest(base, key, "DELETE", "/albums/\(r.id)/assets", ["ids": Array(r.ids[start..<min(start + 500, r.ids.count)])]) as? [[String: Any]] ?? []
                done += reply.filter { $0["success"] as? Bool == true }.count
            }
            if r.deleteAlbum, done == r.ids.count {
                _ = try await immichRequest(base, key, "DELETE", "/albums/\(r.id)")
                result.albumsDeleted += 1
                created[r.id] = nil
                UserDefaults.standard.set(created, forKey: immichCreatedKey)
            }
        } catch let e as ImmichError where e.status == 403 {
            result.removalsDenied = true
            await emit(.row(ImmichRow(.immichKey(needs: "albumAsset.delete / album.delete"))))
        }
        result.removed += done
        return done
    }
    progress.total += removals.filter { r in plan.add[r.name] == nil }.count  // removal-only albums
    var handled = Set<String>(), unchangedAlbums = 0
    for (i, name) in plan.add.keys.sorted().enumerated() {
        if Task.isCancelled { result.cancelled = true; break }
        let (n, total) = (i + 1, plan.add.count)
        await emit(.text(String(localized: "Album \(n) of \(total)")))
        let (added0, already0, failed0) = (result.added, result.already, result.failed)
        if albumIDs[name] == nil {
            let made = try await immichRequest(base, key, "POST", "/albums", ["albumName": name]) as? [String: Any]
            albumIDs[name] = made?["id"] as? String
            result.created += 1
            if let id = albumIDs[name] { created[id] = name; UserDefaults.standard.set(created, forKey: immichCreatedKey) }
        }
        guard let id = albumIDs[name] else { result.failed += plan.add[name]!.count; continue }
        let ids = plan.add[name]!
        for start in stride(from: 0, to: ids.count, by: 500) {
            let reply = try await immichRequest(base, key, "PUT", "/albums/\(id)/assets", ["ids": Array(ids[start..<min(start + 500, ids.count)])]) as? [[String: Any]] ?? []
            for r in reply {
                if r["success"] as? Bool == true { result.added += 1 } else if r["error"] as? String == "duplicate" { result.already += 1 } else { result.failed += 1 }
            }
        }
        var removed = 0
        if let r = removals.first(where: { $0.id == id }) { handled.insert(id); removed = try await apply(r) }
        let (added, already, failed) = (result.added - added0, result.already - already0, result.failed - failed0)
        await emit(.fraction(progress.advance()))
        if added == 0, removed == 0, failed == 0 { unchangedAlbums += 1; continue }  // only changed or failed albums get a row
        let parts = [name, String(localized: "\(added) photos added"), String(localized: "\(removed) removed")] + (already > 0 ? [String(localized: "\(already) already there")] : []) + (failed > 0 ? [String(localized: "\(failed) failed")] : [])
        await emit(.row(ImmichRow(kind: failed > 0 ? .failed : .ok, text: parts.joined(separator: " · "))))
    }
    // Albums with removals but nothing to add: renamed or emptied in Photos.
    for r in removals where !handled.contains(r.id) && !result.cancelled {
        if Task.isCancelled { result.cancelled = true; break }
        let removed = try await apply(r), gone = r.deleteAlbum && created[r.id] == nil
        await emit(.fraction(progress.advance()))
        if removed == 0, !gone { unchangedAlbums += 1; continue }
        let parts = [r.name, String(localized: "\(removed) removed")] + (gone ? [String(localized: "Album deleted")] : [])
        await emit(.row(ImmichRow(kind: .ok, text: parts.joined(separator: " · "))))
    }
    if unchangedAlbums > 0 { await emit(.row(ImmichRow(kind: .info, text: String(localized: "\(unchangedAlbums) albums unchanged")))) }
    if !result.cancelled, !plan.managedTags.isEmpty {
        do {
            try await syncMediaTags(plan, base: base, key: key, result: &result, progress: &progress, emit: emit)
        } catch let e as ImmichError where e.status == 403 {
            result.tagsDenied = true
            await emit(.row(ImmichRow(.immichKey(needs: "tag.read, tag.create, tag.asset"))))
        }
    }
    if result.cancelled { await emit(.row(ImmichRow(kind: .info, text: String(localized: "Cancelled")))) }
    else { await emit(.fraction(1)) }
    await emit(.row(ImmichRow(kind: .info, text: String(localized: "\(result.created) albums created") + " · " + String(localized: "\(result.removed) removed") + " · " + String(localized: "\(result.albumsDeleted) albums deleted"))))
    await emit(.row(ImmichRow(kind: result.notFound.isEmpty ? .ok : .warning, text: String(localized: "\(result.notFound.count) photos are not in Immich yet. It may still be scanning."), details: activityPaths(result.notFound))))
    if let hint = immichHint(result) { await emit(.row(ImmichRow(kind: .warning, text: hint))) }
    return result
}

extension Store {
    func immichApply(_ event: ImmichEvent) {
        switch event {
        case .text(let t): immichProgress = t
        case .fraction(let f): immichFraction = f
        case .row(let r): immichRows.append(r)
        }
    }

    /// Settings → Immich → Sync Albums to Immich. Re-runnable: albums and favorites follow Photos, but only for assets that map to a tracker item.
    @discardableResult func syncAlbumsToImmich(automatic: Bool = false, note: String? = nil) -> Task<Void, Never>? {
        let defaults = UserDefaults.standard
        let home = defaults.string(forKey: immichURLKey) ?? "", away = defaults.string(forKey: immichAwayURLKey) ?? "", key = immichAPIKey()
        guard !immichSyncing, !replacing else { return nil }
        guard !home.isEmpty, !key.isEmpty else { if !automatic { status = String(localized: "Enter the Immich server URL and API key in Settings.") }; return nil }
        let snapshot = items, root = exportRoot.path, immichRoot = defaults.string(forKey: immichRootKey) ?? ""
        let mediaTagsOn = defaults.object(forKey: immichMediaTagsKey) as? Bool ?? true
        let deletedTagOn = defaults.object(forKey: immichDeletedTagKey) as? Bool ?? true
        immichSyncing = true
        immichAutomatic = automatic
        immichNotFound = nil
        immichProgress = String(localized: "Reading the Immich library…")
        immichResult = nil
        immichRows = []
        immichFraction = nil
        immichTask = Task.detached {
            let title = automatic ? String(localized: "Automatic Immich update") : String(localized: "Update Immich")
            var summary: String, lines: [String] = [], hint: String?, ok = false, thrown: ImmichRow?, notFound: Int?
            do {
                let base = await immichPickBase(home: home, away: away, reachable: immichPing)
                let r = try await immichSync(snapshot, root: root, immichRoot: immichRoot, base: base, key: key, mediaTagsOn: mediaTagsOn, deletedTagOn: deletedTagOn) { event in await MainActor.run { self.immichApply(event) } }
                summary = [String(localized: "Read \(r.read) assets from Immich"), String(localized: "\(r.created) albums created"), String(localized: "\(r.marked) favorites marked · \(r.unmarked) unmarked"), String(localized: "\(r.added) photos added"), String(localized: "\(r.removed) removed"), String(localized: "\(r.already) already there"),
                           String(localized: "Media type tags: \(r.tagsAdded) added · \(r.tagsRemoved) removed"),
                           String(localized: "\(r.notFound.count) photos are not in Immich yet. It may still be scanning.")]
                    .joined(separator: " · ") + (r.failed > 0 ? " · " + String(localized: "\(r.failed) failed") : "") + (r.cancelled ? " · " + String(localized: "Cancelled") : "")
                    + (r.removalsSkipped > 0 ? " · " + String(localized: "Album removals skipped: \(r.removalsSkipped) would be removed — check that the last scan finished") : "")
                    + (r.unmarkSkipped > 0 ? " · " + String(localized: "Favorites unmark skipped: \(r.unmarkSkipped) would be unmarked — check that the last scan finished") : "")
                    + (r.removalsDenied ? " · " + String(localized: "Album removals skipped: the API key needs albumAsset.delete / album.delete") : "")
                    + (r.tagsSkipped > 0 ? " · " + String(localized: "Media type tag removals skipped: \(r.tagsSkipped) would be removed — check that the last scan finished") : "")
                    + (r.tagsDenied ? " · " + String(localized: "Media type tags skipped: the API key needs tag.read, tag.create and tag.asset") : "")
                    + (r.favoritesSkipped ? " · " + String(localized: "Favorites skipped: the API key needs the asset.update permission") : "")
                notFound = r.notFound.count
                lines = activityPaths(r.notFound)
                hint = immichHint(r)
                ok = r.failed == 0 && !r.cancelled
            } catch is CancellationError { summary = String(localized: "Cancelled"); thrown = ImmichRow(kind: .info, text: summary)
            } catch { let problem = AppError(error); summary = problem.title; thrown = ImmichRow(problem, kind: .failed) }
            if let note { summary += " · " + note }
            let (text, details, extra, good, row, missing) = (summary, lines, hint, ok, thrown, notFound)
            await MainActor.run {
                if let row { self.immichRows.append(row) }
                self.immichSyncing = false
                self.immichAutomatic = false
                self.immichNotFound = missing
                self.immichProgress = nil
                self.status = text
                self.immichResult = [text, extra].compactMap { $0 }.joined(separator: "\n")
                self.logActivity(title, summary: text, symbol: "photo.on.rectangle.angled", details)
                if !automatic { NSSound(named: good ? "Glass" : "Basso")?.play() }
            }
        }
        return immichTask
    }

    /// After a backup run: one pending automatic sync at a time. It scans Immich's library now, syncs ~2 min later, and once more
    /// 10 min later if files were still missing. Exports never wait for it; a manual sync or a pause when the time comes skips it.
    func scheduleImmichAutoSync(exported: Int) {
        let d = UserDefaults.standard
        let configured = immichConfigured(url: d.string(forKey: immichURLKey) ?? "", keyStored: immichKeyStored())
        guard immichAutoAction(enabled: d.bool(forKey: immichAutoSyncKey), configured: configured, exported: exported, paused: paused, pending: immichAutoTask != nil) != .skip else { return }
        immichAutoTask?.cancel()
        immichAutoTask = Task { await runImmichAuto() }
    }

    private func runImmichAuto() async {
        defer { if !Task.isCancelled { immichAutoTask = nil } }
        let d = UserDefaults.standard
        let key = immichAPIKey()
        let base = await immichPickBase(home: d.string(forKey: immichURLKey) ?? "", away: d.string(forKey: immichAwayURLKey) ?? "", reachable: immichPing)
        let immichRoot = d.string(forKey: immichRootKey) ?? ""
        let root = immichRoot.isEmpty ? exportRoot.path : immichRoot
        let note = await immichScanLibrary(base: base, key: key, root: root)
        for attempt in 0...1 {
            guard (try? await Task.sleep(for: .seconds(attempt == 0 ? 120 : 600))) != nil else { return }
            guard !immichSyncing, !paused, let run = syncAlbumsToImmich(automatic: true, note: attempt == 0 ? note : nil) else { return }
            await run.value
            guard !Task.isCancelled, immichAutoRetryDue(notFound: immichNotFound, attempt: attempt) else { return }
        }
    }
}

/// The Immich sync at the top of the Exports panel (same layout as ReplaceQueueSection).
struct ImmichQueueSection: View {
    @Environment(Store.self) private var store

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label { Text("Update Immich") } icon: {
                if store.immichSyncing { Image(systemName: "arrow.triangle.2.circlepath").foregroundStyle(.blue) }
                else if store.immichRows.contains(where: { $0.kind == .failed }) { Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange) }
                else { Image(systemName: "checkmark.circle.fill").foregroundStyle(.green) }
            }.font(.headline)
            if store.immichSyncing {
                ProgressView(value: store.immichFraction)
                Text(store.immichProgress ?? "").font(.subheadline).foregroundStyle(.secondary)
            }
            HStack {
                if store.immichSyncing {
                    Button("Stop", role: .destructive) { store.immichTask?.cancel() }
                } else {
                    Button("Clear") { store.immichRows = [] }
                }
                Spacer()
                Button("History") { store.showActivity = true }.buttonStyle(.link)
            }
            List(store.immichRows) { ImmichRowView(row: $0) }.listStyle(.inset).frame(minHeight: 120, maxHeight: 280)
        }
    }
}

struct ImmichRowView: View {
    let row: ImmichRow
    @State private var expanded = false

    @ViewBuilder private var line: some View {
        switch row.kind {
        case .ok: Label(row.text, systemImage: "checkmark.circle.fill").font(.caption).foregroundStyle(.green)
        case .info: Text(row.text).font(.caption).foregroundStyle(.secondary)
        case .warning: Label(row.text, systemImage: "exclamationmark.triangle.fill").font(.caption).foregroundStyle(.orange)
        case .failed: Label(row.text, systemImage: "exclamationmark.triangle.fill").font(.caption).foregroundStyle(.red)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            if let problem = row.problem { ErrorCard(error: problem) } else { line }
            if !row.details.isEmpty {
                // A plain button: DisclosureGroup doesn't respond to clicks inside a List row on macOS.
                HStack(spacing: 10) {
                    Button { expanded.toggle() } label: {
                        Label("Show files", systemImage: expanded ? "chevron.down" : "chevron.right")
                    }
                    .buttonStyle(.plain)
                    Button("Copy") { copyNames(row.details) }.buttonStyle(.link)
                }
                .font(.caption)
                if expanded { Text(row.details.joined(separator: "\n")).font(.caption).textSelection(.enabled) }
            }
        }
        .padding(.vertical, 2)
        .contextMenu { Button("Copy") { copyNames(row.details.isEmpty ? [row.text] : row.details) } }
    }
}
