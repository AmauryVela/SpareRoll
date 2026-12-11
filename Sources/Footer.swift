import SwiftUI

/// The destination chip's text: "NAS · connected".
func destinationChipText(name: String, checked: Bool, connected: Bool) -> String {
    !checked ? String(localized: "Checking \(name)…")
        : connected ? String(localized: "\(name) · connected") : String(localized: "\(name) · not connected")
}

/// One status line: how much is backed up (with a thin bar), what the table shows, and the destination chip whose
/// popover holds the rest (last scan, backup and check, Backup Trash, History, Statistics).
struct FooterBar: View {
    @Environment(Store.self) private var store
    let info: String  // what the table shows: item count, size, selection
    @State private var showChip = false

    var body: some View {
        let all = store.totalBytes, done = store.exportedBytes
        let name = destinationName(exportRoot.path), connected = store.ssdConnected, checked = store.ssdChecked
        HStack(spacing: 12) {
            HStack(spacing: 10) {
                Text("\(bytes(done)) of \(bytes(all)) backed up").lineLimit(1).fixedSize().layoutPriority(2)
                ProgressView(value: Double(done), total: Double(max(all, 1))).frame(minWidth: 24, maxWidth: 140)
            }
            .accessibilityElement(children: .combine)
            .help(all > 0 ? String(localized: "\(Int(Double(done) / Double(all) * 100))% of everything tracked is on the backup location") : "")
            Text(info).lineLimit(1).foregroundStyle(.secondary)
            Spacer(minLength: 0)
            if store.comparing {
                HStack(spacing: 6) { ProgressView().controlSize(.small); Text(store.compareProgress ?? String(localized: "Analyzing…")) }
            }
            Text(store.status).lineLimit(1).truncationMode(.middle).foregroundStyle(.secondary).layoutPriority(-1)
            Button { showChip.toggle() } label: {
                Label {
                    Text(destinationChipText(name: name, checked: checked, connected: connected)).lineLimit(1)
                } icon: {
                    if checked && connected { DestinationIconView(icon: destinationIcon(link: store.ssdLink)).foregroundStyle(.green) }
                    else { Image(systemName: checked ? "externaldrive.badge.xmark" : "externaldrive").foregroundStyle(checked ? Color.orange : .secondary) }
                }
            }
            .buttonStyle(.bordered).controlSize(.small).fixedSize().layoutPriority(3)
            .help(store.ssdInfo ?? String(localized: "Connect \(name)"))
            .popover(isPresented: $showChip, arrowEdge: .top) { DestinationPopover() }
        }
        .font(.callout)
        .padding(.horizontal, 12).padding(.vertical, 6)
        .background(.bar)
        .sheet(isPresented: Bindable(store).showTrash) { BackupTrashSheet() }
    }
}

private struct DestinationPopover: View {
    @Environment(Store.self) private var store
    @Environment(\.dismiss) private var dismiss

    /// Closes the popover, then runs the action (sheets open on the window behind it).
    private func go(_ action: @escaping () -> Void) -> () -> Void { { dismiss(); action() } }

    private func row<V: View>(_ label: LocalizedStringKey, @ViewBuilder _ value: () -> V) -> some View {
        HStack { Text(label).foregroundStyle(.secondary); Spacer(); value() }
    }

    var body: some View {
        let name = destinationName(exportRoot.path), icon = destinationIcon(link: store.ssdLink)
        let relative = { (d: Date) in d.formatted(.relative(presentation: .named)) }
        VStack(alignment: .leading, spacing: 10) {
            if store.ssdConnected {
                Button(action: go { NSWorkspace.shared.open(exportRoot) }) { Label(name, systemImage: "folder") }
                    .buttonStyle(.link).font(.headline).help("Show in Finder")
                Text(icon == .wifi ? String(localized: "\(name) connected over Wi-Fi")
                     : icon == .ethernet ? String(localized: "\(name) connected over Ethernet") : String(localized: "\(name) connected"))
                    .font(.callout)
                if let info = store.ssdInfo { Text(info).font(.caption).foregroundStyle(.secondary) }
            } else {
                Label(String(localized: "\(name) not connected"), systemImage: "externaldrive.badge.xmark").font(.headline)
                Text("Backups wait until it's back.").font(.callout)
            }
            Divider()
            row("Last scan") {
                if store.syncing { Button("Scanning… show details", action: go { store.showSyncSheet = true }).buttonStyle(.link) }
                else { Text(store.lastSync.map(relative) ?? String(localized: "Never")) }
            }
            row("Last backup") { Text(store.lastBackupFinished.map(relative) ?? String(localized: "Never")) }
            if store.verifying {
                Button("Checking… show details", action: go { store.showVerifySheet = true }).buttonStyle(.link)
            } else if store.verifyEnded != nil {
                Button(store.verifyProblems.isEmpty ? String(localized: "Last check: no problems") : String(localized: "Last check: \(store.verifyProblems.count) problems"),
                       action: go { store.showVerifySheet = true }).buttonStyle(.link)
            }
            if store.trashCount > 0 {
                Button("Backup Trash: \(store.trashCount)", action: go { store.showTrash = true })
                .buttonStyle(.link)
                .help("Deleted from Photos and moved to the Backup Trash. Click to see them; each item is deleted for good after 30 days.")
            }
            Divider()
            HStack {
                Button("History…", action: go { store.showActivity = true })
                Button("Statistics…", action: go { store.showStatistics = true })
                Spacer()
                if !store.ssdConnected { Button(AppError.Fix.connectLocation.label, action: go { store.perform(.connectLocation) }) }
            }
        }
        .padding(14).frame(width: 340)
    }
}
