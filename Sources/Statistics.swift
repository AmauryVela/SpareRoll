import SwiftUI

struct StatsBucket: Equatable { var items = 0; var bytes: Int64 = 0 }
struct BackupSplit: Equatable {
    var done = StatsBucket(), pending = StatsBucket()
    var total: StatsBucket { StatsBucket(items: done.items + pending.items, bytes: done.bytes + pending.bytes) }
}
/// Originals Replace moved to Recently Deleted that Apple empties by itself on `freesOn`.
struct FreeBatch: Equatable { let freesOn: Date; var count = 0; var bytes: Int64 = 0 }

enum StatsKind: CaseIterable { case video, live, rawJpeg, photo }

struct LibraryStats {
    var waiting: [FreeBatch] = []  // soonest first
    var freed = StatsBucket()
    var waitingTotal: StatsBucket { waiting.reduce(into: StatsBucket()) { $0.items += $1.count; $0.bytes += $1.bytes } }
    var backup = BackupSplit()
    var byKind: [StatsKind: BackupSplit] = [:]
    var byYear: [(year: String, split: BackupSplit)] = []
    /// Deleted from Photos before they were ever backed up: they can never be, so they are not "pending".
    var lost = StatsBucket()
}

/// Recently Deleted keeps items 30 days (Apple's rule); only then does iCloud get the space back.
let recentlyDeletedDays = 30

/// One pass over the items. Backup totals use the footer's rule (shared-album copies out, `totalSize` per item), so the numbers agree.
/// Replaced originals only free their RAW: the JPEG was re-imported as a new item.
func libraryStats(_ items: [Item], now: Date, calendar: Calendar = .current) -> LibraryStats {
    var s = LibraryStats()
    let f = DateFormatter()
    f.calendar = calendar; f.timeZone = calendar.timeZone; f.locale = Locale(identifier: "en_US_POSIX")
    f.dateFormat = "yyyy-MM-dd'T'HH:mm:ss"
    var batches: [Date: FreeBatch] = [:]
    var years: [String: BackupSplit] = [:]
    for item in items where item.shared != true && !item.isUnavailable {
        if item.replacedBy != nil {
            let raw = item.rawSize ?? 0
            // Limit: a replaced item with no readable deleted_at counts as freed (every one in the DB has it), revisit if that changes.
            if let at = item.deletedAt.flatMap(f.date(from:)),
               let frees = calendar.date(byAdding: .day, value: recentlyDeletedDays, to: at), frees > now {
                let day = calendar.startOfDay(for: frees)
                batches[day, default: FreeBatch(freesOn: day)].count += 1
                batches[day]!.bytes += raw
            } else { s.freed.items += 1; s.freed.bytes += raw }
        }
        if !item.isExported && !item.isPending { s.lost.items += 1; s.lost.bytes += item.totalSize; continue }
        let kind: StatsKind = item.isVideo ? .video
            : item.kinds?.contains("live_photo") == true ? .live
            : item.replacedBy != nil || item.kinds?.contains("raw_jpeg") == true ? .rawJpeg : .photo
        let year = item.dateText.count >= 4 ? String(item.dateText.prefix(4)) : "?"
        let size = item.totalSize
        func add(_ b: inout BackupSplit) {
            if item.isExported { b.done.items += 1; b.done.bytes += size } else { b.pending.items += 1; b.pending.bytes += size }
        }
        add(&s.backup); add(&s.byKind[kind, default: BackupSplit()]); add(&years[year, default: BackupSplit()])
    }
    s.waiting = batches.values.sorted { $0.freesOn < $1.freesOn }
    s.byYear = years.sorted { $0.key > $1.key }.map { ($0.key, $0.value) }
    return s
}

private extension StatsKind {
    var label: String {
        switch self {
        case .video: String(localized: "Videos")
        case .live: String(localized: "Live Photos")
        case .rawJpeg: String(localized: "RAW + JPEG")
        case .photo: String(localized: "Photos")
        }
    }
}

/// Read-only numbers: computed once when it opens, never per render.
struct StatisticsSheet: View {
    @Environment(Store.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var stats: LibraryStats?
    @State private var disk: (free: Int64, total: Int64)?
    @State private var diskChecked = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Statistics").font(.title2.weight(.semibold))
                Text("Totals cover the tracked library. Shared copies are separate.").foregroundStyle(.secondary)
            }
            if let stats {
                Form {
                    backupProgress(stats)
                    savings(stats)
                    years(stats)
                }.formStyle(.grouped)
            } else {
                ProgressView().controlSize(.small)
            }
            Spacer(minLength: 0)
            HStack { Spacer(); Button("Done") { dismiss() }.keyboardShortcut(.defaultAction).buttonStyle(.borderedProminent) }.controlSize(.large)
        }
        .padding(24)
        .frame(width: 620, height: 640)
        .task {
            let items = store.items
            stats = await Task.detached { libraryStats(items, now: Date()) }.value
            let path = exportRoot.path
            // The share can stall: never stat it on the main thread.
            disk = await offMain(timeout: 15, fallback: nil as (free: Int64, total: Int64)?) {
                guard let v = try? URL(fileURLWithPath: path).resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey, .volumeTotalCapacityKey]),
                      let free = v.volumeAvailableCapacityForImportantUsage, let total = v.volumeTotalCapacity else { return nil }
                return (free, Int64(total))
            }
            diskChecked = true
        }
    }

    private func row(_ label: String, _ value: String) -> some View {
        LabeledContent(label) { Text(value).monospacedDigit() }
    }

    private func savings(_ s: LibraryStats) -> some View {
        let waiting = s.waitingTotal
        return Section("iCloud space from Replace with JPEG") {
            row(String(localized: "Items replaced"), (waiting.items + s.freed.items).formatted())
            row(String(localized: "Moved to Recently Deleted"), "\(waiting.items.formatted()) · \(bytes(waiting.bytes))")
            ForEach(s.waiting, id: \.freesOn) { b in
                row(String(localized: "Frees when you empty Recently Deleted, or by itself on \(b.freesOn.formatted(date: .abbreviated, time: .omitted))"), "\(b.count.formatted()) · \(bytes(b.bytes))")
                    .font(.callout)
            }
            row(String(localized: "Freed"), "\(s.freed.items.formatted()) · \(bytes(s.freed.bytes))")
            Text("Replace moves the originals to Recently Deleted in Photos. iCloud only gets the space back when Recently Deleted is emptied, or after 30 days. Emptying it in Photos frees it sooner.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    private func split(_ label: String, _ b: BackupSplit) -> some View {
        row(label, String(localized: "\(b.done.items.formatted()) backed up · \(b.pending.items.formatted()) to back up (\(bytes(b.pending.bytes)) of \(bytes(b.total.bytes)))"))
    }

    private func backupProgress(_ s: LibraryStats) -> some View {
        let all = s.backup
        return Group {
            Section("Backup") {
                row(String(localized: "Coverage"), all.total.items > 0 ? (Double(all.done.items) / Double(all.total.items)).formatted(.percent.precision(.fractionLength(0))) : "—")
                row(String(localized: "Ready to back up"), "\(all.pending.items.formatted()) · \(bytes(all.pending.bytes))")
                if let disk {
                    row(String(localized: "Space on Backup Location"), String(localized: "\(bytes(disk.free)) free of \(bytes(disk.total))"))
                } else {
                    row(String(localized: "Backup Location"), diskChecked ? String(localized: "Backup location not reachable") : String(localized: "Checking…"))
                }
                if s.lost.items > 0 {
                    Text("\(s.lost.items.formatted()) deleted from Photos before they were backed up (\(bytes(s.lost.bytes)))")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            Section("Backup progress") {
                split(String(localized: "Everything"), all).fontWeight(.medium)
                ForEach(StatsKind.allCases, id: \.self) { k in
                    if let b = s.byKind[k] { split(k.label, b) }
                }
            }
        }
    }

    private func years(_ s: LibraryStats) -> some View {
        Section("By year") {
            ForEach(s.byYear, id: \.year) { y in
                let total = y.split.total.bytes
                HStack {
                    Text(y.year).monospacedDigit().frame(width: 44, alignment: .leading)
                    ProgressView(value: total > 0 ? Double(y.split.done.bytes) / Double(total) : 1)
                    Text("\(y.split.done.items.formatted()) / \(y.split.total.items.formatted()) · \(bytes(y.split.pending.bytes)) to back up")
                        .font(.callout).monospacedDigit().foregroundStyle(.secondary).frame(width: 230, alignment: .trailing)
                }
            }
        }
    }
}
