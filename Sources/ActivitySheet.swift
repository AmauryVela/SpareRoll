import SwiftUI

/// Recent actions (Replace with JPEG, Delete from Photos): pick one to see what happened to each photo.
struct ActivitySheet: View {
    @Environment(Store.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var selected: ActivityEntry.ID?
    @State private var confirmClear = false

    var body: some View {
        let entry = store.activity.first { $0.id == (selected ?? store.activity.first?.id) }
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 2) {
                Text("History").font(.title2.weight(.semibold))
                Text("Results stay here after you close any window").foregroundStyle(.secondary)
            }.padding([.horizontal, .top], 22).padding(.bottom, 12)
            HSplitView {
                List(store.activity, selection: $selected) { e in
                    Label {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(e.title).fontWeight(.medium)
                            Text(e.summary).font(.caption).foregroundStyle(.secondary)
                            Text(e.date.formatted(date: .abbreviated, time: .shortened)).font(.caption2).foregroundStyle(.tertiary)
                        }
                    } icon: { Image(systemName: e.symbol ?? "clock").foregroundStyle(.tint) }
                    .padding(.vertical, 2)
                }
                .frame(minWidth: 220, idealWidth: 240)
                .overlay { if store.activity.isEmpty { ContentUnavailableView("No History Yet", systemImage: "clock") } }

                Group {
                    if let entry {
                        List {
                            Section {
                                ForEach(Array(entry.lines.enumerated()), id: \.offset) { _, line in ActivityLine(line: line) }
                            } header: {
                                Text(verbatim: "\(entry.title) · \(entry.date.formatted(date: .abbreviated, time: .standard))")
                            }
                        }
                    } else {
                        Color.clear
                    }
                }
                .frame(minWidth: 360)
            }
            Divider()
            HStack {
                Button("Clear History…") { confirmClear = true }.disabled(store.activity.isEmpty)
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction).buttonStyle(.borderedProminent)
            }.controlSize(.large).padding(12)
        }
        .alert("Clear History?", isPresented: $confirmClear) {
            Button("Cancel", role: .cancel) {}
            Button("Clear", role: .destructive) { store.clearActivity() }
        } message: {
            Text("This removes all \(store.activity.count) entries. Your photos and backups aren't affected.")
        }
        .frame(width: 760, height: 480)
    }
}

private struct ActivityLine: View {
    let line: String

    var body: some View {
        let (icon, color, text): (String?, Color, String) =
            line.hasPrefix("✓ ") ? ("checkmark.circle.fill", .green, String(line.dropFirst(2)))
            : line.hasPrefix("✗ ") ? ("exclamationmark.triangle.fill", .red, String(line.dropFirst(2)))
            : line.hasPrefix("– ") ? ("forward.fill", .orange, String(line.dropFirst(2)))
            : (nil, .secondary, line)
        if let icon {
            Label { Text(text).textSelection(.enabled) } icon: { Image(systemName: icon).foregroundStyle(color) }
        } else {
            Text(text).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }
}
