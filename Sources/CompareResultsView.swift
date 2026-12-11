import SwiftUI

/// Filterable, sortable table of comparison results: no sheet chrome, so any window can host it.
struct CompareResultsView: View {
    let results: [CompareResult]
    let root: String?  // the compared folder, to show paths relative to it
    var onTrash: (([CompareResult]) -> Void)?  // "Move to this drive's Trash": offered for "Already on the SSD" rows only
    var canTrash = true
    var onCopy: (([CompareResult]) -> Void)?  // "Copy N To…": copies the files elsewhere, verified
    var canCopy = true
    let driveName: String  // volume name of the analyzed drive, for "Show in Finder on …"
    var ssdConnected = true
    var onDecide: (([CompareResult], String?) -> Void)?  // settle "Probably" rows: "unique", "same", or nil to undo
    @State private var filter = "nowhere"
    @State private var sortOrder = [KeyPathComparator(\CompareResult.path)]
    @State private var selection = Set<String>()
    @State private var shown: [CompareResult] = []  // filtered and sorted once per change, not on every redraw
    @State private var matching: [CompareResult] = []

    /// Groups from photos_tracker.py `compare_folder`, most important first.
    private static let groups = ["nowhere", "probably", "in_icloud", "on_ssd"]

    /// Table rows beyond this make the window sluggish; the report has them all.
    private static let maxRows = 5000

    private func label(_ group: String) -> String {
        switch group {
        case "nowhere": String(localized: "Not backed up")
        case "probably": String(localized: "Maybe the same photo")
        case "in_icloud": String(localized: "In Photos, not on the backup")
        default: String(localized: "Already backed up")
        }
    }

    private func resultLabel(_ r: CompareResult) -> String {
        switch r.decided {
        case "unique": String(localized: "Unique (you decided)")
        case "same": String(localized: "Same (you decided)")
        default: label(r.group)
        }
    }

    private func color(_ group: String) -> Color {
        switch group {
        case "nowhere": .red
        case "probably": .orange
        case "in_icloud": .blue
        default: .green
        }
    }

    private func refresh() {
        matching = filter == "all" ? results : results.filter { $0.group == filter }
        shown = Array(matching.sorted(using: sortOrder).prefix(Self.maxRows))
        selection = selection.intersection(shown.map(\.id))
    }

    /// Selected rows, or every shown row when none is selected.
    private var targets: [CompareResult] { selection.isEmpty ? shown : shown.filter { selection.contains($0.id) } }

    /// For copying: selected rows, or every matching row when none is selected (not only the first 5,000 shown).
    private var copyTargets: [CompareResult] { selection.isEmpty ? matching : targets }

    private func showInFinder() { NSWorkspace.shared.activateFileViewerSelecting(targets.map { URL(fileURLWithPath: $0.path, isDirectory: false) }) }

    private func showOnSSD(_ paths: [String]) {
        Task {
            let found = await offMain(timeout: 15, fallback: [String]()) { paths.filter { FileManager.default.fileExists(atPath: $0) } }
            if !found.isEmpty { NSWorkspace.shared.activateFileViewerSelecting(found.map { URL(fileURLWithPath: $0, isDirectory: false) }) }
        }
    }

    private func trashable(_ ids: Set<String>) -> [CompareResult] { shown.filter { ids.contains($0.id) && $0.group == "on_ssd" } }

    private func rows(_ ids: Set<String>) -> [CompareResult] { shown.filter { ids.contains($0.id) } }

    /// Opens the drive file and its SSD copy so you can look at both. One pair at a time: opening many files at once is a mess.
    private func compare(_ r: CompareResult) {
        NSWorkspace.shared.open(URL(fileURLWithPath: r.path, isDirectory: false))
        NSWorkspace.shared.open(URL(fileURLWithPath: r.ssdPath, isDirectory: false))
    }

    @ViewBuilder private func decisionButtons(_ ids: Set<String>) -> some View {
        let picked = rows(ids)
        let open = picked.filter { $0.group == "probably" && $0.decided == nil }, decided = picked.filter { $0.decided != nil }
        if let onDecide {
            if !open.isEmpty || !decided.isEmpty { Divider() }
            if picked.count == 1, let r = picked.first, r.group == "probably" || r.decided != nil {
                Button("Compare") { compare(r) }.disabled(r.ssdPath.isEmpty || !canTrash)
            }
            if !open.isEmpty {
                Button("It's Unique") { onDecide(open, "unique") }
                Button("It's the Same") { onDecide(open, "same") }
            }
            if !decided.isEmpty { Button("Undo Decision") { onDecide(decided, nil) } }
        }
    }

    private func folder(_ r: CompareResult) -> String {
        let dir = (r.path as NSString).deletingLastPathComponent
        guard let root = root, dir.hasPrefix(root) else { return dir }
        return String(dir.dropFirst(root.count)).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
    }

    var body: some View {
        let counts = Dictionary(grouping: results, by: \.group).mapValues(\.count)
        VStack(alignment: .leading, spacing: 14) {
            Picker("Show", selection: $filter) {
                Text("All").tag("all")
                ForEach(Self.groups, id: \.self) { g in Text("\(label(g)) (\(counts[g] ?? 0))").tag(g) }
            }
            .pickerStyle(.segmented).labelsHidden()

            Table(shown, selection: $selection, sortOrder: $sortOrder) {
                TableColumn("File", value: \.path) { r in Text((r.path as NSString).lastPathComponent) }
                TableColumn("Result", value: \.group) { r in Text(resultLabel(r)).foregroundStyle(color(r.group)) }
                TableColumn("Size", value: \.size) { r in Text(bytes(r.size)).monospacedDigit() }.width(min: 60, ideal: 80)
                TableColumn("Match", value: \.detail) { r in Text(r.detail).foregroundStyle(.secondary) }
                TableColumn("Folder", value: \.path) { r in Text(folder(r)).foregroundStyle(.secondary) }
            }
            .contextMenu(forSelectionType: String.self) { ids in
                Button("Show in Finder on \(driveName)") { showInFinder() }
                let matches = rows(ids).map(\.ssdPath).filter { !$0.isEmpty }
                if !matches.isEmpty {
                    Button("Show Match on the Backup Location") { showOnSSD(matches) }
                        .disabled(!ssdConnected)
                }
                if let onCopy { Button("Copy \(copyTargets.count) To…") { onCopy(copyTargets) }.disabled(!canCopy) }
                decisionButtons(ids)
                let safe = trashable(ids)
                if let onTrash, !safe.isEmpty {
                    Divider()
                    Button("Move \(safe.count) to This Drive's Trash…") { onTrash(safe) }.disabled(!canTrash)
                }
            }
            .frame(minHeight: 260)

            HStack {
                Text("\(shown.count) files · \(bytes(shown.reduce(0) { $0 + $1.size }))").foregroundStyle(.secondary)
                if matching.count > shown.count {
                    Text("… and \(matching.count - shown.count) more in the report").foregroundStyle(.secondary)
                }
                Spacer()
                let picked = rows(selection)
                if picked.contains(where: { $0.group == "probably" || $0.decided != nil }) {
                    Menu("Decide") { decisionButtons(selection) }
                }
                if let onTrash {
                    let safe = trashable(selection)
                    Button("Move \(safe.count) to This Drive's Trash…") { onTrash(safe) }.disabled(safe.isEmpty || !canTrash)
                }
                if let onCopy { Button("Copy \(copyTargets.count) To…") { onCopy(copyTargets) }.disabled(!canCopy) }
                Button(selection.isEmpty ? "Show all in Finder" : "Show \(selection.count) in Finder") { showInFinder() }
            }
            .disabled(shown.isEmpty)
        }
        .onAppear(perform: refresh)
        .onChange(of: filter) { refresh() }
        .onChange(of: sortOrder) { refresh() }
        .onChange(of: results) { refresh() }
    }
}
