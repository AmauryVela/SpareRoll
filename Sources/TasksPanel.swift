import SwiftUI

/// What the Tasks panel shows of the backup queue. A List of every job froze the window, so each list is
/// capped to what needs eyes; the totals still count the whole queue.
struct QueueSections {
    var running: [Job] = [], waiting: [Job] = [], failed: [Job] = [], done: [Job] = []
    var total: Int64 = 0, doneBytes: Int64 = 0, count = 0, queued = 0, finished = 0, failedCount = 0
    var firstProblem: AppError?
}

/// One pass over the queue: the lists, the byte totals and the first failure's advice.
func queueSections(_ jobs: [Job], limit: Int = 100) -> QueueSections {
    var s = QueueSections()
    for job in jobs {
        s.count += 1
        s.total += job.item.totalSize
        switch job.state {
        case .queued:
            s.queued += 1
            if s.waiting.count < limit { s.waiting.append(job) }
        case .downloading, .saving, .retrying: s.running.append(job)
        case .failed:
            s.failedCount += 1
            s.firstProblem = s.firstProblem ?? job.problem
            if s.failed.count < limit { s.failed.append(job) }
        case .done: s.finished += 1; s.doneBytes += job.item.totalSize; s.done.append(job)
        case .cancelled: s.done.append(job)
        }
    }
    s.done = Array(s.done.suffix(limit))
    return s
}

/// The toolbar button. Its own view, so only it redraws when a job changes state.
struct TasksToggle: View {
    @Environment(Store.self) private var store
    @Binding var shown: Bool

    var body: some View {
        let _ = Job.changes.count
        let n = [store.jobs.contains { !$0.isFinished }, store.replacing, store.immichSyncing,
                 store.jobs.contains { if case .failed = $0.state { true } else { false } }].filter { $0 }.count
        Button { shown.toggle() } label: {
            Label("Tasks", systemImage: n > 0 ? "\(n).circle.fill" : "sidebar.trailing").labelStyle(.titleAndIcon)
        }
        .help("Show running and finished tasks")
        .accessibilityValue("\(n)")
    }
}

/// Replaces the Exports panel: what is running, what needs a fix and what finished.
struct TasksPanel: View {
    @Environment(Store.self) private var store

    private func title(_ key: LocalizedStringKey, _ icon: String, _ tint: Color) -> some View {
        Label { Text(key).foregroundStyle(.secondary) } icon: { Image(systemName: icon).foregroundStyle(tint) }
            .font(.subheadline.bold()).padding(.top, 8).accessibilityAddTraits(.isHeader)
    }

    var body: some View {
        let jobs = store.jobs
        let _ = Job.changes.count  // job states aren't observed one by one
        let s = queueSections(jobs)
        let immich = store.immichSyncing || !store.immichRows.isEmpty
        let replace = !store.replaceJobs.isEmpty
        let busy = !(s.running + s.waiting).isEmpty
        VStack(spacing: 0) {
            HStack {
                Text("Tasks").font(.headline).accessibilityAddTraits(.isHeader)
                Spacer()
                Button("Clear Finished") { store.clearFinished() }.buttonStyle(.link).disabled(!jobs.contains(where: \.isFinished))
            }
            .padding(12)
            Divider()
            if jobs.isEmpty && !replace && !immich {
                ContentUnavailableView("No Tasks", systemImage: "list.bullet.rectangle", description: Text("Backups, checks and Immich updates show up here. Results stay in History."))
            } else {
                // Not a List: NSTableView crashed while measuring row heights during fast row diffs.
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 4) {
                        if store.replacing || store.immichSyncing || busy {
                            title("Running", "arrow.triangle.2.circlepath", .blue)
                            if store.replacing { ReplaceQueueSection(); Divider() }
                            if store.immichSyncing { ImmichQueueSection(); Divider() }
                            if busy { runningBackup(s) }
                        }
                        if store.pauseReason != nil || s.failedCount > 0 {
                            title("Needs Attention", "exclamationmark.triangle.fill", .orange)
                            if let reason = store.pauseReason { ErrorCard(error: reason) }
                            if let problem = s.firstProblem { ErrorCard(error: problem.summarizing(s.failedCount)) }
                            // The card's fix may be something else (choose another location); the failed files still need a retry.
                            if s.failedCount > 0 && s.firstProblem?.fix != .retryFailed {
                                Button("Retry Failed") { store.perform(.retryFailed) }.disabled(!store.canPerform(.retryFailed))
                            }
                            rows(s.failed)
                        }
                        if (!store.replacing && replace) || (!store.immichSyncing && immich) || !s.done.isEmpty {
                            title("Done", "checkmark.circle.fill", .green)
                            if !store.replacing && replace { ReplaceQueueSection(); Divider() }
                            if !store.immichSyncing && immich { ImmichQueueSection(); Divider() }
                            rows(s.done)
                        }
                        HStack {
                            Button("History…") { store.showActivity = true }.buttonStyle(.link)
                            Spacer()
                            if FileManager.default.fileExists(atPath: errorLogURL.path) {
                                Button("Show Error Log") { NSWorkspace.shared.open(errorLogURL) }.buttonStyle(.link)
                            }
                        }
                        .padding(.top, 8)
                    }
                    .padding(12)
                }
            }
        }
    }

    private func rows(_ jobs: [Job]) -> some View {
        ForEach(jobs) { job in
            JobRow(job: job, state: job.state)
            Divider()
        }
    }

    @ViewBuilder private func runningBackup(_ s: QueueSections) -> some View {
        RunningBackupRow(s: s, paused: store.paused, samples: store.rateSamples)
        HStack {
            if store.paused {
                Button { store.resume() } label: { Label("Resume", systemImage: "play.fill") }.disabled(store.dbBusy)
            } else {
                Button { store.pause() } label: { Label("Pause", systemImage: "pause.fill") }.disabled(!store.exporting)
            }
            Button("Stop", role: .destructive) { store.cancelAll() }.disabled(!store.exporting && !store.paused)
        }
        .padding(.vertical, 4)
        DisclosureGroup("Show Files") {
            rows(s.running + s.waiting)
            if s.queued > s.waiting.count {
                Text("\(s.queued - s.waiting.count) more not shown").font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}

/// "17 of 66 · 48 MB/s · about 6 min left". The speed and time come from the store's finished-bytes samples, so they
/// appear once there is enough data; until then the line says it is calculating.
func backupSummary(finished: Int, count: Int, paused: Bool, estimate: (bytesPerSecond: Double, seconds: TimeInterval)?) -> String {
    var parts = [String(localized: "\(finished) of \(count)")]
    if paused {
        parts.append(String(localized: "Paused"))
    } else if let e = estimate {
        parts += ["\(bytes(Int64(e.bytesPerSecond)))/s", String(localized: "about \(timeLeftText(e.seconds)) left")]
    } else if finished < count {
        parts.append(String(localized: "Calculating time left…"))
    }
    return parts.joined(separator: " · ")
}

private struct RunningBackupRow: View {
    let s: QueueSections, paused: Bool
    let samples: [(date: Date, bytes: Int64)]

    var body: some View {
        // job.progress spans all files of a job, so done ~ totalSize x progress.
        let done = Double(s.doneBytes) + s.running.filter { $0.state == .downloading || $0.state == .saving }
            .reduce(0.0) { $0 + Double($1.item.totalSize) * $1.progress }
        let estimate = paused ? nil : exportEstimate(samples: samples, now: .now, remaining: s.total - Int64(done))
        Label { Text("Backing Up to \(destinationName(exportRoot.path))") } icon: {
            Image(systemName: paused ? "pause.circle" : "arrow.triangle.2.circlepath").foregroundStyle(.blue)
        }.font(.body.weight(.medium))
        ProgressView(value: s.total > 0 ? done / Double(s.total) : 0)
        Text(backupSummary(finished: s.finished, count: s.count, paused: paused, estimate: estimate))
            .font(.callout).foregroundStyle(.secondary).monospacedDigit()
    }
}

struct JobRow: View {
    @Environment(Store.self) private var store
    let job: Job
    let state: Job.State  // passed in, so the row redraws when it changes (Job.state isn't observed)

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(job.item.filename).fontWeight(.medium)
                Spacer()
                Text(sizeText(job.item.totalSize)).foregroundStyle(.secondary).monospacedDigit()
            }
            switch state {
            case .queued:
                Text("Waiting").foregroundStyle(.secondary)
            case .retrying(let s):
                Label("iCloud didn't respond. Retry \(job.attempts) of 3 in \(s) s…", systemImage: "arrow.clockwise")
                    .font(.caption).foregroundStyle(.orange)
            case .downloading:
                ProgressView(value: job.progress)
                Text(job.progress > 0 ? String(localized: "Downloading from iCloud · \(Int(job.progress * 100))%") : String(localized: "Preparing…"))
                    .font(.caption).foregroundStyle(.secondary).monospacedDigit()
            case .saving:
                ProgressView(value: 1)
                Text("Verifying and saving…").font(.caption).foregroundStyle(.secondary)
            case .done(let name):
                Label("Done · \(name)", systemImage: "checkmark.circle.fill").foregroundStyle(.green).font(.caption)
            case .failed(let msg):
                Label(msg, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.red).font(.caption)
            case .cancelled:
                Label("Cancelled", systemImage: "xmark.circle").foregroundStyle(.secondary).font(.caption)
            }
        }
        .padding(.vertical, 2)
        .contextMenu {
            Button("Copy Name") { copyNames([job.item.filename]) }
            if case .done = state {
                Button("Open Backup Copy") { store.openBackupCopies([job.item.id], rootName: destinationName(exportRoot.path)) }
            }
        }
    }
}
