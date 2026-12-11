import XCTest
@testable import PhotosTracker

final class ImmichPlanTests: XCTestCase {
    private let decoder: JSONDecoder = { let d = JSONDecoder(); d.keyDecodingStrategy = .convertFromSnakeCase; return d }()

    private func item(_ uuid: String, _ path: String?, _ albums: [String]?, shared: Bool? = nil) -> Item {
        let json = ["uuid": uuid, "filename": "x.jpg", "type": "photo", "size_bytes": 1] as [String: Any]
        var d = json
        if let path { d["exported_path"] = path }
        if let albums { d["albums"] = albums }
        if let shared { d["shared"] = shared }
        return try! decoder.decode(Item.self, from: JSONSerialization.data(withJSONObject: d))
    }

    func testFavoritesMirrorPhotos() {
        func fav(_ uuid: String, _ path: String, _ favorite: Bool?) -> Item {
            var d: [String: Any] = ["uuid": uuid, "filename": "x.jpg", "type": "photo", "size_bytes": 1, "exported_path": path]
            if let favorite { d["favorite"] = favorite }
            return try! decoder.decode(Item.self, from: JSONSerialization.data(withJSONObject: d))
        }
        let items = [fav("1", "/V/a.jpg", true), fav("2", "/V/b.jpg", true), fav("3", "/V/c.jpg", false), fav("4", "/V/d.jpg", false),
                     fav("5", "/V/e.jpg", nil), fav("6", "/V/missing.jpg", true)]
        let assets = ["/V/a.jpg": "A", "/V/b.jpg": "B", "/V/c.jpg": "C", "/V/d.jpg": "D", "/V/e.jpg": "E", "/V/other.jpg": "O"]
        // B and C are favorites in Immich already, E too (unknown in Photos), O is unmapped.
        let plan = immichPlan(items, exportRoot: "/V", immichRoot: "", assets: assets, existing: [], alreadyFavorite: ["B", "C", "E", "O"])
        XCTAssertEqual(plan.mark, ["A"])  // B already marked, 6 isn't in Immich
        XCTAssertEqual(plan.unmark, ["C"])  // D already unmarked, E (nil) and O (unmapped) untouched
        XCTAssertTrue(plan.notFound.isEmpty)
    }

    func testMapsPathsAndSplitsAlbums() {
        let items = [
            item("1", "/Volumes/Library/Photos/a.jpg", ["Trip", "Kids"]),
            item("2", "/Volumes/Library/Photos/b.jpg", ["Trip"]),
            item("3", "/Volumes/Library/Photos/c.jpg", ["Lost"]),  // not in Immich yet
            item("4", "/Volumes/Other/d.jpg", ["Trip"]),  // outside the export root
            item("5", nil, ["Trip"]),  // not exported
            item("6", "/Volumes/Library/Photos/e.jpg", nil),  // no album
            item("7", "/Volumes/Library/Photos/f.jpg", ["Trip"], shared: true),
        ]
        let assets = ["/mnt/library/Photos/a.jpg": "A", "/mnt/library/Photos/b.jpg": "B"]
        let plan = immichPlan(items, exportRoot: "/Volumes/Library", immichRoot: "/mnt/library/", assets: assets, existing: ["Kids"])
        XCTAssertEqual(plan.create, ["Trip"])
        XCTAssertEqual(plan.add, ["Trip": ["A", "B"], "Kids": ["A"]])
        XCTAssertEqual(plan.notFound, ["/Volumes/Library/Photos/c.jpg"])
    }

    func testEmptyImmichRootMeansSamePath() {
        let plan = immichPlan([item("1", "/mnt/x/a.jpg", ["Al"])], exportRoot: "/mnt/x", immichRoot: "", assets: ["/mnt/x/a.jpg": "A"], existing: [])
        XCTAssertEqual(plan.add, ["Al": ["A"]])
    }
}

final class ImmichMediaTagTests: XCTestCase {
    private func item(_ uuid: String, kinds: [String]?, screenshot: Bool = false, inLibrary: Bool? = nil, replacedBy: String? = nil, trashedAt: String? = nil) -> Item {
        var d: [String: Any] = ["uuid": uuid, "filename": "x.jpg", "type": "photo", "size_bytes": 1, "exported_path": "/V/\(uuid).jpg", "screenshot": screenshot]
        if let kinds { d["kinds"] = kinds }
        if let inLibrary { d["in_library"] = inLibrary }
        if let replacedBy { d["replaced_by"] = replacedBy }
        if let trashedAt { d["trashed_at"] = trashedAt }
        let dec = JSONDecoder(); dec.keyDecodingStrategy = .convertFromSnakeCase
        return try! dec.decode(Item.self, from: JSONSerialization.data(withJSONObject: d))
    }
    private let assets = ["/V/1.jpg": "A", "/V/2.jpg": "B", "/V/3.jpg": "C"]
    private func tag(_ n: String) -> String { n }

    func testKindToTagMapping() {
        let all = ["selfie", "live_photo", "portrait", "panorama", "time_lapse", "slow_mo", "burst", "screen_recording", "gif", "raw", "raw_jpeg", "unknown"]
        XCTAssertEqual(mediaTags(of: item("1", kinds: all, screenshot: true)).sorted(),
                       ["Animated", "Bursts", "Live Photos", "Panoramas", "Portrait", "RAW", "RAW + JPEG", "Screen Recordings", "Screenshots", "Selfies", "Slo-mo", "Time-lapse"])
    }

    func testPlanWantsTagsOnlyForKnownKinds() {
        let items = [item("1", kinds: ["live_photo"]), item("2", kinds: []), item("3", kinds: nil)]
        let on = immichPlan(items, exportRoot: "/V", immichRoot: "", assets: assets, existing: [], mediaTagsOn: true)
        XCTAssertEqual(on.wantedTags, ["A": [tag("Live Photos")], "B": []])  // C has no kinds yet: untouched
        XCTAssertTrue(immichPlan(items, exportRoot: "/V", immichRoot: "", assets: assets, existing: [], mediaTagsOn: false).wantedTags.isEmpty)  // off: no tag operations
    }

    func testDeletedTagOnlyForDeletedExportedNotReplacedNotTrashed() {
        let items = [item("1", kinds: nil, inLibrary: false),  // deleted, kinds unknown: still tagged
                     item("2", kinds: [], inLibrary: false, replacedBy: "9"),
                     item("3", kinds: [], inLibrary: false, trashedAt: "2026-12-01"),
                     item("4", kinds: nil, inLibrary: true)]
        let assets = ["/V/1.jpg": "A", "/V/2.jpg": "B", "/V/3.jpg": "C", "/V/4.jpg": "D"]
        let p = immichPlan(items, exportRoot: "/V", immichRoot: "", assets: assets, existing: [], deletedTagOn: true)
        XCTAssertEqual(p.wantedTags, ["A": [deletedTag]])
        XCTAssertEqual(p.managedTags, ["A": [deletedTag], "B": [deletedTag], "C": [deletedTag], "D": [deletedTag]])  // media tags untouched without kinds
        XCTAssertTrue(immichPlan(items, exportRoot: "/V", immichRoot: "", assets: assets, existing: [], deletedTagOn: false).managedTags.isEmpty)  // off: no ops
        // With media tags on too, unknown kinds still leave the media tags alone.
        let both = immichPlan(items, exportRoot: "/V", immichRoot: "", assets: assets, existing: [], mediaTagsOn: true, deletedTagOn: true)
        XCTAssertEqual(both.managedTags["A"], [deletedTag])
        XCTAssertEqual(both.managedTags["B"], mediaTagValues.union([deletedTag]))
    }

    func testRestoredItemLosesDeletedTagAndUnmappedIsUntouched() {
        // A is restored (managed, not wanted) and tagged now; Z is tagged but unmapped; B is newly deleted.
        let c = immichTagChanges(wanted: ["B": [deletedTag]], managed: ["A": [deletedTag], "B": [deletedTag]], current: [deletedTag: ["A", "Z"]])
        XCTAssertEqual(c.add, [deletedTag: ["B"]])
        XCTAssertEqual(c.remove, [deletedTag: ["A"]])
        XCTAssertEqual(immichTagCreateBodies(adding: [deletedTag], existing: []), [["name": deletedTag, "color": "#FF453A"]])
    }

    func testChangesAddRemoveUnchangedAndOnlyMediaTags() {
        let wanted = ["A": Set([tag("Portrait"), tag("Selfies")]), "B": Set<String>()]
        let current = [tag("Portrait"): Set(["A", "B", "Z"]), tag("Selfies"): Set<String>(), tag("RAW"): Set(["B"]), "Family": Set(["A", "B"])]
        let managed = wanted.mapValues { _ in mediaTagValues }
        let c = immichTagChanges(wanted: wanted, managed: managed, current: current)
        XCTAssertEqual(c.add, [tag("Selfies"): ["A"]])  // Portrait on A is unchanged
        XCTAssertEqual(c.remove, [tag("Portrait"): ["B"], tag("RAW"): ["B"]])  // Z is unmapped, Family isn't ours
        XCTAssertEqual(c.memberships, 3)
    }

    func testColorOnlyForNewlyCreatedTags() {
        XCTAssertEqual(immichTagCreateBodies(adding: ["Selfies", "RAW"], existing: ["RAW"]), [["name": "Selfies", "color": "#0A84FF"]])
        XCTAssertTrue(immichTagCreateBodies(adding: ["RAW"], existing: ["RAW"]).isEmpty)
    }

    func testBrake() {
        XCTAssertFalse(immichBrake(10, of: 20))  // small run: always fine
        XCTAssertTrue(immichBrake(60, of: 200))  // more than 50 and over 20%
        XCTAssertFalse(immichBrake(60, of: 1000))
        XCTAssertTrue(immichBrake(501, of: 100_000))
    }
}

final class ImmichRemovalTests: XCTestCase {
    private func plan(add: [String: [String]], albums: Set<String>? = nil, mapped: Set<String>) -> ImmichPlan {
        var p = ImmichPlan(); p.add = add; p.photosAlbums = albums ?? Set(add.keys); p.mapped = mapped; return p
    }

    func testRemovesMappedAssetsNoLongerInThePhotosAlbum() {
        let p = plan(add: ["Trip": ["A"]], mapped: ["A", "B", "C"])
        // A stays, B left the album in Photos, C was never in this Photos album but is mapped, H was added by hand in Immich.
        let r = immichRemovals(p, albums: [("1", "Trip", ["A", "B", "H"])], created: [:])
        XCTAssertEqual(r.removals, [ImmichRemoval(id: "1", name: "Trip", ids: ["B"], deleteAlbum: false)])
        XCTAssertEqual(r.mappedMemberships, 2)
    }

    func testOnlyAppCreatedAlbumsAreDeletedAndOnlyWhenEmpty() {
        let p = plan(add: [:], albums: [], mapped: ["A", "B"])
        let albums: [(id: String, name: String, members: Set<String>)] = [("1", "Old", ["A"]), ("2", "Mine", ["A"]), ("3", "Hand", ["A", "H"]), ("4", "Renamed", ["A"])]
        let r = immichRemovals(p, albums: albums, created: ["1": "Old", "3": "Hand", "4": "Other"])
        XCTAssertEqual(r.removals, [ImmichRemoval(id: "1", name: "Old", ids: ["A"], deleteAlbum: true),
                                    ImmichRemoval(id: "3", name: "Hand", ids: ["A"], deleteAlbum: false)])  // "Mine" wasn't created here, "Renamed" no longer has the stored name
    }

    func testBrakes() {
        XCTAssertFalse(immichBrake(3, of: 10))  // small sets are normal use
        XCTAssertFalse(immichBrake(50, of: 100))  // 50 never trips
        XCTAssertTrue(immichBrake(51, of: 170))  // over 50 and about 30%
        XCTAssertFalse(immichBrake(51, of: 1000))  // over 50 but only 5%
        XCTAssertTrue(immichBrake(501, of: 1_000_000))  // over 500 always
        XCTAssertFalse(immichBrake(0, of: 0))
    }
}

final class ImmichPagingTests: XCTestCase {
    private func page(_ ids: [String], next: String?) -> [String: Any] {
        ["assets": ["items": ids.map { ["id": $0, "originalPath": "/p/\($0).jpg"] }, "nextPage": next as Any, "nextCursor": NSNull()] as [String: Any]]
    }

    func testReadsAllPagesViaNextPage() async throws {
        var bodies: [[String: Any]] = []
        let pages = [page(["a", "b"], next: "2"), page(["c"], next: "3"), page(["d"], next: nil)]
        let (assets, _) = try await readImmichAssets(search: { body in bodies.append(body); return pages[body["page"] as! Int - 1] }, progress: { _ in })
        XCTAssertEqual(Set(assets.values), ["a", "b", "c", "d"])
        XCTAssertEqual(bodies.map { $0["page"] as? Int }, [1, 2, 3])
    }

    func testStopsWhenServerRepeatsAPage() async throws {
        var calls = 0
        let (assets, _) = try await readImmichAssets(search: { _ in calls += 1; return self.page(["a"], next: "2") }, progress: { _ in })
        XCTAssertEqual(assets.count, 1)
        XCTAssertEqual(calls, 2)
    }

    func testMostlyMissingHint() {
        XCTAssertTrue(immichMostlyMissing(notFound: 13079, matched: 218))
        XCTAssertFalse(immichMostlyMissing(notFound: 10, matched: 990))
    }
}

final class ImmichProgressTests: XCTestCase {
    func testBatchesSplitEvenlyWithRemainder() {
        XCTAssertEqual(immichBatches(Array(0..<1200), size: 500).map(\.count), [500, 500, 200])
        XCTAssertTrue(immichBatches([Int]()).isEmpty)
        XCTAssertEqual(immichBatches(Array(0..<500), size: 500).count, 1)
    }

    func testTagUnitsEstimateCountsReadsAndBatches() {
        let wanted = (0..<600).reduce(into: [String: Set<String>]()) { $0["a\($1)"] = ["T1"] }.merging(["b": ["T2"]]) { $1 }
        XCTAssertEqual(immichTagUnitsEstimate(wanted), 2 + 2 + 1)  // 2 reads, T1 in 2 batches, T2 in 1
    }

    func testFractionIsMonotonicAndCapped() {
        var p = ImmichProgress(total: 4)
        XCTAssertEqual(p.advance(), 0.25)
        p.total = 8  // the real work turned out bigger: the bar must not go back
        XCTAssertEqual(p.advance(), 0.25)
        XCTAssertEqual(p.advance(6), 1)
        XCTAssertEqual(p.advance(), 1)
    }
}
