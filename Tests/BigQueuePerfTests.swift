import SwiftUI
import XCTest
@testable import PhotosTracker

/// Main-thread cost of a very large export queue over a very large library.
/// Opt-in, it takes ~20 s and opens a window: `TEST_RUNNER_PERF=1 xcodebuild test ... -only-testing:PhotosTrackerTests/BigQueuePerfTests`.
/// Never touches UserDefaults.standard: the test host shares the installed app's defaults (its live `exportQueue`).
@MainActor
final class BigQueuePerfTests: XCTestCase {
    private func item(_ i: Int) -> Item {
        Item(uuid: "U\(i)", filename: "IMG_\(i).HEIC", type: i % 10 == 0 ? "video" : "photo", sizeBytes: Int64(1_000_000 + i), date: "2024-01-01",
             inIcloud: true, durationSeconds: nil, inLibrary: true, exported: nil, exportedPath: nil, lastSeen: nil, exportedAt: nil,
             albums: nil, favorite: nil, screenshot: nil, shared: nil, kinds: nil, hidden: nil)
    }
    private func spin(_ s: Double) { RunLoop.main.run(until: Date().addingTimeInterval(s)) }
    private func cpuMs(_ work: () -> Void) -> Double {
        let t = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
        work()
        return Double(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) - t) / 1e6
    }
    private func wallMs(_ work: () -> Void) -> Double {
        let t = Date(); work(); return Date().timeIntervalSince(t) * 1000
    }

    func testBigQueueMainThreadCost() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["PERF"] != nil, "opt-in perf harness")
        let store = Store()
        store.items = (0..<100_000).map(item)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1200, height: 750), styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: ContentView().environment(store))
        window.orderFront(nil)
        defer { window.orderOut(nil) }
        spin(1.5)

        // Mid-run: 25k done (and marked in the DB), one downloading, 25k queued.
        let jobs = store.items.prefix(50_000).map(Job.init)
        for j in jobs.prefix(25_000) { j.state = .done("Photos/x") }
        store.items = store.items.enumerated().map { i, it in var it = it; if i < 25_000 { it.exported = true; it.exportedPath = "/x/\(i)" }; return it }
        store.jobs = jobs
        spin(3)

        var current = 25_000
        jobs[current].state = .downloading
        spin(1)
        let idle = cpuMs { spin(2) }
        let ticks = cpuMs { for p in 1...20 { jobs[current].progress = Double(p) / 20; spin(0.1) } }
        // What the runner + markExported do per finished file, 10 files at ~1 per 0.5 s.
        let perItem = cpuMs {
            for _ in 0..<10 {
                let job = jobs[current]
                var it = store.byID[job.id]!; it.exported = true; store.replaceItem(it)
                job.state = .done("Photos/x")
                current += 1
                jobs[current].state = .downloading
                spin(0.5)
            }
        }
        print("PERF view: idle 2 s = \(Int(idle)) ms CPU; 20 progress ticks over 2 s = \(Int(ticks)) ms CPU; 10 finished files over 5 s = \(Int(perItem)) ms CPU")

        // Pieces of the runner's per-file work, outside any view.
        let firstQueued = wallMs { for _ in 0..<10 { _ = store.jobs.first(where: { $0.state == .queued }) } } / 10
        let lookup = wallMs { for _ in 0..<10 { _ = store.items.firstIndex(where: { $0.id == "U115999" }) } } / 10
        let didSet = wallMs { for k in 0..<5 { store.items[k].exportedAt = "t" } } / 5
        let patch = wallMs { for k in 0..<5 { var it = store.items[store.items.count - 1 - k]; it.exportedAt = "p"; store.replaceItem(it) } } / 5
        let defaults = UserDefaults(suiteName: "PhotosTrackerPerfTests")!
        let save = wallMs { for _ in 0..<5 { defaults.set(store.jobs.filter { !$0.isFinished }.map(\.id), forKey: "q") } } / 5
        defaults.removePersistentDomain(forName: "PhotosTrackerPerfTests")
        print("PERF per file: first queued \(String(format: "%.1f", firstQueued)) ms; items.firstIndex \(String(format: "%.1f", lookup)) ms; items didSet \(String(format: "%.1f", didSet)) ms; replaceItem \(String(format: "%.1f", patch)) ms; saveQueue \(String(format: "%.1f", save)) ms")
    }
}
