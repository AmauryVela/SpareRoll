import SwiftUI

/// The Backup Trash as a list: what is set aside, when each file goes for good, restore and empty.
/// Opened from the footer chip's popover (and the Backup menu).
struct BackupTrashSheet: View {
    @Environment(Store.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var selection = Set<String>()

    /// Same rule as `Store.trashCount`, soonest to expire first.
    private var trashed: [Item] {
        store.items.filter { $0.trashedAt != nil && $0.inLibrary == false }
            .sorted { ($0.trashPurgeDate ?? .distantFuture) < ($1.trashPurgeDate ?? .distantFuture) }
    }

    private func expiry(_ item: Item) -> String {
        guard let date = item.trashPurgeDate else { return "" }
        // Relative text ("in 3 days", "tomorrow") gets plurals and Spanish right without catalog variations.
        return String(localized: "Expires \(date.formatted(.relative(presentation: .named, unitsStyle: .wide)))")
    }

    private func emptyNow(_ count: Int) {
        if explained(.emptyTrash), confirm(String(localized: "Empty the Backup Trash now?"),
                   String(localized: "\(count) items are deleted for good from the backup location. They're no longer in Photos either, so they can't be recovered.")
                        + " " + String(localized: "Old copies set aside by Back Up Again in the Backup Trash are deleted too."),
                   String(localized: "Empty Trash")) { store.emptyTrash(days: 0) }
    }

    var body: some View {
        let items = trashed
        VStack(alignment: .leading, spacing: 14) {
            Label("Backup Trash", systemImage: "trash").font(.title2.weight(.semibold))
            Text("Files set aside on the backup. Deleted for good after \(ssdTrashDays) days.")
            List(items, selection: $selection) { item in
                HStack(spacing: 10) {
                    Image(systemName: item.isVideo ? "video" : "photo").foregroundStyle(.secondary).frame(width: 28, height: 28)
                        .background(.quaternary, in: RoundedRectangle(cornerRadius: 4)).accessibilityHidden(true)
                    VStack(alignment: .leading) {
                        Text(item.filename).lineLimit(1).truncationMode(.middle)
                        Text(expiry(item)).font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Text(bytes(item.totalSize)).foregroundStyle(.secondary)
                }
            }
            .frame(height: 230)
            .overlay { if items.isEmpty { ContentUnavailableView("Backup Trash Is Empty", systemImage: "trash") } }
            Label("A file here may be your last copy. Restore it before it expires.", systemImage: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
            if !store.ssdConnected {
                Label("Connect the backup location to restore or empty.", systemImage: "externaldrive.badge.xmark").foregroundStyle(.secondary)
            }
            HStack {
                Button("Empty Backup Trash…") { emptyNow(items.count) }.disabled(items.isEmpty || !store.ssdConnected)
                Button("Show in Finder") {
                    NSWorkspace.shared.open(FileManager.default.fileExists(atPath: ssdTrashFolder.path) ? ssdTrashFolder : exportRoot)
                }
                Spacer()
                Button("Restore Selected") { store.restoreFromTrash(Array(selection)); selection = [] }
                    .buttonStyle(.borderedProminent).disabled(selection.isEmpty || !store.ssdConnected)
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
            }
        }
        .padding(22).frame(width: 580)
    }
}
