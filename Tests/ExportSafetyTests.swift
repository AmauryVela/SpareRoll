import XCTest
@testable import PhotosTracker

final class ExportSafetyTests: XCTestCase {
    private func tempDir() throws -> URL {
        let d = FileManager.default.temporaryDirectory.appendingPathComponent("ExportSafety-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }

    func testConcurrentJobsGetDifferentNames() throws {
        let dir = try tempDir()
        var reserved = Set<String>()
        let a = planDestination(dir: dir, names: ["IMG_1.HEIC", "IMG_1.MOV"], claimable: false, expectedSize: 1, reserved: &reserved)
        let b = planDestination(dir: dir, names: ["IMG_1.HEIC", "IMG_1.MOV"], claimable: false, expectedSize: 1, reserved: &reserved)
        XCTAssertEqual(a, .fresh([dir.appendingPathComponent("IMG_1.HEIC"), dir.appendingPathComponent("IMG_1.MOV")]))
        XCTAssertEqual(b, .fresh([dir.appendingPathComponent("IMG_1 (1).HEIC"), dir.appendingPathComponent("IMG_1 (1).MOV")]))
    }

    /// The share is case-insensitive: a name another running job reserved in different case counts as taken (IMG_0002.JPG vs .jpg).
    func testReservedNamesCompareCaseInsensitively() throws {
        let dir = try tempDir()
        var reserved = Set<String>()
        _ = planDestination(dir: dir, names: ["IMG_0002.JPG"], claimable: false, expectedSize: 1, reserved: &reserved)
        XCTAssertEqual(planDestination(dir: dir, names: ["IMG_0002.jpg"], claimable: false, expectedSize: 1, reserved: &reserved),
                       .fresh([dir.appendingPathComponent("IMG_0002 (1).jpg")]))
        // shot: base and (1)...(3) taken in mixed case, new item arrives upper-case.
        _ = planDestination(dir: dir, names: ["shot_1.jpg"], claimable: false, expectedSize: 1, reserved: &reserved)
        for n in 1...3 { _ = planDestination(dir: dir, names: ["SHOT_1 (\(n)).JPG"], claimable: false, expectedSize: 1, reserved: &reserved) }
        XCTAssertEqual(planDestination(dir: dir, names: ["shot_1.JPG"], claimable: false, expectedSize: 1, reserved: &reserved),
                       .fresh([dir.appendingPathComponent("shot_1 (4).JPG")]))
    }

    func testExistingFileIsClaimedByOneJobOnly() throws {
        let dir = try tempDir()
        let file = dir.appendingPathComponent("A.MOV")
        try Data(count: 10).write(to: file)
        var reserved = Set<String>()
        XCTAssertEqual(planDestination(dir: dir, names: ["A.MOV"], claimable: true, expectedSize: 10, reserved: &reserved), .alreadyThere(file))
        // A second item with the same name and size must not adopt the same file.
        XCTAssertEqual(planDestination(dir: dir, names: ["A.MOV"], claimable: true, expectedSize: 10, reserved: &reserved),
                       .fresh([dir.appendingPathComponent("A (1).MOV")]))
        // Wrong size: never adopted.
        reserved = []
        XCTAssertEqual(planDestination(dir: dir, names: ["A.MOV"], claimable: true, expectedSize: 11, reserved: &reserved),
                       .fresh([dir.appendingPathComponent("A (1).MOV")]))
    }

    func testOnlyExistsErrorCountsAsNameTaken() {
        XCTAssertTrue(isNameTaken(NSError(domain: NSCocoaErrorDomain, code: NSFileWriteFileExistsError)))
        XCTAssertFalse(isNameTaken(NSError(domain: NSCocoaErrorDomain, code: NSFileWriteOutOfSpaceError)))
    }

    /// A fake share: names are case-insensitive, and a rename onto a taken name fails like the real one.
    private func probe(names: [String], taken: Set<String>, reserved: Set<String> = [], limit: Int = 1000) throws -> [String] {
        let dir = URL(fileURLWithPath: "/share")
        var res = reserved
        let urls = try probeSuffixes(dir: dir, names: names, reserved: &res, limit: limit, move: { _, url in
            if taken.contains(url.lastPathComponent.lowercased()) { throw NSError(domain: NSCocoaErrorDomain, code: NSFileWriteFileExistsError) }
        }, undo: { _, _ in })
        return urls.map(\.lastPathComponent)
    }

    func testProbeLandsAfterCaseInsensitiveTwins() throws {
        var taken: Set<String> = ["shot_1.jpg"]
        for n in 1...12 { taken.insert("shot_1 (\(n)).jpg") }
        XCTAssertEqual(try probe(names: ["shot_1.JPG"], taken: taken), ["shot_1 (13).JPG"])
    }

    func testProbeMovesLivePairTogetherWhenTheVideoNameIsTaken() throws {
        XCTAssertEqual(try probe(names: ["IMG_1.HEIC", "IMG_1.MOV"], taken: ["img_1 (1).mov"]), ["IMG_1 (2).HEIC", "IMG_1 (2).MOV"])
    }

    func testProbeSkipsReservedAndGivesUpAtTheLimit() throws {
        XCTAssertEqual(try probe(names: ["A.JPG"], taken: [], reserved: ["/share/a (1).jpg"]), ["A (2).JPG"])
        XCTAssertThrowsError(try probe(names: ["A.JPG"], taken: Set((1...5).map { "a (\($0)).jpg" }), limit: 5))
    }

    func testVolumeGonePausesInsteadOfFailing() {
        func act(paused: Bool = false, cancelled: Bool = false, reachable: Bool) -> FailureAction {
            failureAction(paused: paused, jobCancelled: cancelled, userCancelError: false, rootReachable: reachable,
                          autoRetry: true, retryable: true, attempts: 0)
        }
        XCTAssertEqual(act(reachable: false), .volumeGone)
        XCTAssertEqual(act(reachable: true), .retry)  // a real per-file error keeps its old handling
        XCTAssertEqual(act(paused: true, reachable: true), .requeueForPause)
        XCTAssertEqual(act(cancelled: true, reachable: false), .cancel)
        XCTAssertEqual(failureAction(paused: false, jobCancelled: false, userCancelError: false, rootReachable: true,
                                     autoRetry: false, retryable: true, attempts: 0), .fail)
    }

    func testPartialCleanupKeepsFilesInFlight() throws {
        XCTAssertEqual(partialsToDelete(found: ["/r/Videos/a.mov.partial", "/r/Videos/b.mov", "/r/RAW+JPEG/c.arw.partial"],
                                        inFlight: ["/r/Videos/a.mov.partial"]), ["/r/RAW+JPEG/c.arw.partial"])
        // Only listed paths are ever candidates (the sweep no longer lists folders), duplicates collapse, non-partials are never deleted.
        XCTAssertEqual(partialsToDelete(found: ["/r/a.partial", "/r/a.partial", "/r/keep.mov"], inFlight: []), ["/r/a.partial"])
        XCTAssertEqual(partialsToDelete(found: [], inFlight: []), [])
    }

    /// A stalled share (simulated by a slow write) must not block main, and the write is awaited to the end, never abandoned.
    @MainActor func testOffMainWriteKeepsMainFreeAndWaitsForTheWrite() async throws {
        var mainTicks = 0
        let timer = Timer.scheduledTimer(withTimeInterval: 0.02, repeats: true) { _ in MainActor.assumeIsolated { mainTicks += 1 } }
        defer { timer.invalidate() }
        let wasMain = try await offMainWrite { Thread.sleep(forTimeInterval: 0.5); return Thread.isMainThread }
        XCTAssertFalse(wasMain)
        XCTAssertGreaterThan(mainTicks, 5, "main run loop should keep running during the write")
        do { _ = try await offMainWrite { throw CocoaError(.fileWriteVolumeReadOnly) } as Int; XCTFail("should throw") }
        catch { XCTAssertEqual((error as? CocoaError)?.code, .fileWriteVolumeReadOnly) }
    }
}

final class SSDDecisionTests: XCTestCase {
    func testSlowNASKeepsConnectedUntilThirdMiss() {
        var d = ssdDecision(connected: true, checked: true, answer: nil, misses: 0)
        XCTAssertEqual(d.connected, true); XCTAssertEqual(d.misses, 1)
        d = ssdDecision(connected: d.connected, checked: true, answer: nil, misses: d.misses)
        XCTAssertEqual(d.connected, true)
        d = ssdDecision(connected: d.connected, checked: true, answer: nil, misses: d.misses)
        XCTAssertEqual(d.connected, false); XCTAssertEqual(d.misses, 3)
    }

    func testRealAnswersActAtOnceAndResetCount() {
        XCTAssertEqual(ssdDecision(connected: true, checked: true, answer: false, misses: 1).connected, false)
        XCTAssertEqual(ssdDecision(connected: false, checked: true, answer: true, misses: 2).misses, 0)
    }

    func testFirstCheckWithoutAnswerReportsDisconnected() {
        XCTAssertEqual(ssdDecision(connected: false, checked: false, answer: nil, misses: 0).connected, false)
    }
}

final class ConcurrentSettingTests: XCTestCase {
    func testClamp() {
        let d = UserDefaults(suiteName: "ConcurrentSettingTests")!
        d.removePersistentDomain(forName: "ConcurrentSettingTests")
        XCTAssertEqual(maxConcurrentExports(d), 3)
        d.set(0, forKey: maxConcurrentExportsKey); XCTAssertEqual(maxConcurrentExports(d), 1)
        d.set(99, forKey: maxConcurrentExportsKey); XCTAssertEqual(maxConcurrentExports(d), 8)
        d.set(5, forKey: maxConcurrentExportsKey); XCTAssertEqual(maxConcurrentExports(d), 5)
    }

    func testAutoSyncDue() {
        let now = Date(), old = now.addingTimeInterval(-7 * 3600), recent = now.addingTimeInterval(-3600)
        XCTAssertTrue(autoSyncDue(hours: 6, lastSync: old, now: now, busy: false))
        XCTAssertTrue(autoSyncDue(hours: 6, lastSync: nil, now: now, busy: false))
        XCTAssertFalse(autoSyncDue(hours: 6, lastSync: recent, now: now, busy: false))
        XCTAssertFalse(autoSyncDue(hours: 6, lastSync: old, now: now, busy: true))
        XCTAssertFalse(autoSyncDue(hours: 0, lastSync: old, now: now, busy: false))
    }

    func testAutoBackupDecision() {
        let now = Date(), yesterday = now.addingTimeInterval(-86400 * 1.5)
        func run(enabled: Bool = true, last: Date? = nil, power: Bool = true, onlyPower: Bool = true,
                 tm: Bool = false, waitTM: Bool = false, connected: Bool = true, hours: Int = 24) -> Bool {
            autoBackupShouldRun(enabled: enabled, lastRun: last, intervalHours: hours, now: now, onPower: power, onlyOnPower: onlyPower,
                                timeMachineRunning: tm, waitForTimeMachine: waitTM, destinationConnected: connected)
        }
        XCTAssertTrue(run())
        XCTAssertTrue(run(last: yesterday))
        XCTAssertFalse(run(enabled: false))
        XCTAssertFalse(run(last: now))
        XCTAssertFalse(run(power: false))
        XCTAssertTrue(run(power: false, onlyPower: false))
        XCTAssertFalse(run(tm: true, waitTM: true))
        XCTAssertTrue(run(tm: true, waitTM: false))
        XCTAssertFalse(run(connected: false))
    }

    func testAutoBackupInterval() {
        var cal = Calendar(identifier: .gregorian); cal.timeZone = TimeZone(identifier: "UTC")!
        let now = cal.date(from: DateComponents(year: 2026, month: 12, day: 1, hour: 15, minute: 6))!
        func due(_ ago: TimeInterval, _ hours: Int) -> Bool {
            autoBackupShouldRun(enabled: true, lastRun: now.addingTimeInterval(-ago), intervalHours: hours, now: now, calendar: cal,
                                onPower: true, onlyOnPower: true, timeMachineRunning: false, waitForTimeMachine: false, destinationConnected: true)
        }
        for h in [1, 3, 6] {
            XCTAssertFalse(due(Double(h) * 3600 - 1, h))
            XCTAssertTrue(due(Double(h) * 3600, h))
        }
        // Once a day is the calendar day, not 24 hours: 15:06 today is blocked, 23 hours ago (yesterday 16:06) is due.
        XCTAssertFalse(due(15 * 3600, 24))
        XCTAssertTrue(due(23 * 3600, 24))
        XCTAssertEqual(autoBackupIntervalHours(UserDefaults(suiteName: "autoBackupIntervalTest")!), 3)
        XCTAssertTrue(autoBackupShouldRun(enabled: true, lastRun: nil, intervalHours: 1, now: now, onPower: true, onlyOnPower: true,
                                          timeMachineRunning: false, waitForTimeMachine: false, destinationConnected: true))
        XCTAssertFalse(autoBackupShouldRun(enabled: true, lastRun: now.addingTimeInterval(-7200), intervalHours: 1, now: now, onPower: false, onlyOnPower: true,
                                           timeMachineRunning: false, waitForTimeMachine: false, destinationConnected: true))
    }

    func testConcurrencyOverride() {
        XCTAssertEqual(effectiveConcurrency(setting: 4, automatic: true, windowOpen: false), 1)
        XCTAssertEqual(effectiveConcurrency(setting: 4, automatic: true, windowOpen: true), 4)
        XCTAssertEqual(effectiveConcurrency(setting: 4, automatic: false, windowOpen: false), 4)
    }

    func testDestinationAlert() {
        let now = Date()
        XCTAssertTrue(destinationAlertDue(enabled: true, lastSeen: now.addingTimeInterval(-3 * 86400), now: now, alreadyAlerted: false))
        XCTAssertFalse(destinationAlertDue(enabled: true, lastSeen: now.addingTimeInterval(-2 * 86400), now: now, alreadyAlerted: false))
        XCTAssertFalse(destinationAlertDue(enabled: true, lastSeen: now.addingTimeInterval(-4 * 86400), now: now, alreadyAlerted: true))
        XCTAssertFalse(destinationAlertDue(enabled: false, lastSeen: now.addingTimeInterval(-4 * 86400), now: now, alreadyAlerted: false))
    }

    func testResumeForVolumeNeedsAnAnswer() {
        XCTAssertTrue(shouldResumeForVolume(pausedForVolume: true, answer: true))
        XCTAssertFalse(shouldResumeForVolume(pausedForVolume: true, answer: nil))
        XCTAssertFalse(shouldResumeForVolume(pausedForVolume: true, answer: false))
        XCTAssertFalse(shouldResumeForVolume(pausedForVolume: false, answer: true))
    }

    func testRemountOnlyWhenPausedGoneKnownAndNotTriedRecently() {
        let now = Date.now, url = "smb://nas/photos"
        XCTAssertTrue(shouldRemount(pausedForVolume: true, answer: false, shareURL: url, lastTry: nil, now: now))
        XCTAssertTrue(shouldRemount(pausedForVolume: true, answer: false, shareURL: url, lastTry: now - 61, now: now))
        XCTAssertFalse(shouldRemount(pausedForVolume: true, answer: false, shareURL: url, lastTry: now - 30, now: now))
        XCTAssertFalse(shouldRemount(pausedForVolume: true, answer: nil, shareURL: url, lastTry: nil, now: now))
        XCTAssertFalse(shouldRemount(pausedForVolume: true, answer: false, shareURL: nil, lastTry: nil, now: now))
        XCTAssertFalse(shouldRemount(pausedForVolume: false, answer: false, shareURL: url, lastTry: nil, now: now))
    }
}
