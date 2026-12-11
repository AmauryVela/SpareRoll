import SwiftUI

/// Results of "Verify": progress while it runs, then the problems grouped by kind.
struct VerifySheet: View {
    @Environment(Store.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var toDeletePlan: ToDeletePlan?
    @State private var toDeleteConfirm = false
    @State private var toDeleteStrong = false
    @State private var toDeleteWorking = false
    @State private var toDeleteResult: String?

    /// What each problem kind from photos_tracker.py `check_export` means, in plain words.
    private static let explain: [String: String] = [
        "missing_video": String(localized: "Video that is in Photos but not on the backup location"),
        "missing_file": String(localized: "Marked as backed up, but the file isn't where the database says (moved or deleted?)"),
        "size": String(localized: "The file's size doesn't match the original in Photos"),
        "unreadable": String(localized: "The file couldn't be read from the backup location (possible damage, or it was disconnected)"),
        "hash": String(localized: "The content changed since it was backed up (possible disk damage)"),
        "no_hash": String(localized: "Backed up without a SHA-256 fingerprint (before v0.14): only the size could be compared"),
        "name": String(localized: "The name doesn't match the one in Photos"),
        "date": String(localized: "The file's date isn't the one in Photos"),
        "duplicate": String(localized: "Two Photos items point to the same file"),
        "orphan": String(localized: "File on the backup location that no item in the database owns"),
        "missing_live_video": String(localized: "Live Photo whose short video isn't on the backup location"),
        "missing_raw": String(localized: "RAW + JPEG photo whose RAW isn't on the backup location"),
        "to_delete": String(localized: "In the “\(toDeleteAlbumTitle)” album, waiting for you to delete in Photos"),
        "same_content": String(localized: "Same file twice: Photos has it as two items (clean up in Photos → Duplicates)"),
    ]

    /// Kinds where the copy on the SSD can't be trusted and exporting again from Photos fixes it.
    private static let fixable: Set<String> = ["size", "hash", "unreadable", "missing_file", "missing_live_video", "missing_raw"]

    private func title(problems: Int) -> String {
        if store.verifying { return String(localized: "Checking the backup location") }
        if store.verifyCancelled { return String(localized: "Check cancelled") }
        if store.verifyError != nil { return String(localized: "Check failed") }
        return problems > 0 ? String(localized: "Check found \(problems) problems") : String(localized: "Check finished")
    }

    private func addToDeleteAlbum(missing: [String], confirmedAdds: Int) {
        toDeleteWorking = true
        Task {  // checks again with fresh stats: the plan on screen may be minutes old
            toDeleteResult = await store.addToDeleteAlbum(paths: Set(missing), confirmedAdds: confirmedAdds)
            toDeleteWorking = false
        }
    }

    var body: some View {
        let groups = Dictionary(grouping: store.verifyProblems, by: \.kind).sorted { $0.value.count > $1.value.count }
        let fixable = Set(store.verifyProblems.filter { Self.fixable.contains($0.kind) }.map(\.path))
        let missing = Set(store.verifyProblems.filter { $0.kind == "missing_file" }.map(\.path))
        let canFix = !store.verifying && !fixable.isEmpty
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 4) {
                Label(title(problems: store.verifyProblems.count), systemImage: "checkmark.shield").font(.title2.bold())
                if let ok = store.verifyOK, store.verifyError == nil {
                    let files = ok + Set(store.verifyProblems.map(\.path)).count
                    Text(verbatim: "\(store.verifyRehash ? String(localized: "Full check") : String(localized: "Quick check")) · \(String(localized: "\(files) files"))")
                        .foregroundStyle(.secondary)
                }
            }

            if store.verifying {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text(store.verifyProgress ?? String(localized: "Reading the Photos library…")).foregroundStyle(.secondary)
                }
            }
            ForEach(store.verifySkipped, id: \.self) { Label($0, systemImage: "externaldrive.badge.xmark").foregroundStyle(.orange) }
            if let err = store.verifyError { ErrorCard(error: err) }
            if store.verifyCancelled {
                Label("Cancelled. Only the files checked so far are listed.", systemImage: "xmark.circle").foregroundStyle(.secondary)
            } else if !store.verifying && store.verifyError == nil && groups.isEmpty {
                Text("No problems: everything from Photos is on the backup location and identical.").foregroundStyle(.secondary)
            }

            if !groups.isEmpty || store.verifyOK != nil {
                Form {
                    if !groups.isEmpty {
                        Section("Needs a fix") {
                            ForEach(groups, id: \.key) { kind, problems in
                                DisclosureGroup {
                                    ForEach(problems, id: \.self) { p in
                                        VStack(alignment: .leading, spacing: 1) {
                                            Text((p.path as NSString).lastPathComponent).fontWeight(.medium)
                                            Text(p.detail).font(.caption).foregroundStyle(.secondary)
                                        }
                                        .contextMenu {
                                            Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: p.path, isDirectory: false)]) }
                                                .disabled(!store.ssdConnected)
                                        }
                                    }
                                } label: {
                                    LabeledContent(Self.explain[kind] ?? kind) { Text(problems.count.formatted()) }
                                }
                            }
                        }
                    }
                    if let ok = store.verifyOK {
                        Section { LabeledContent("\(ok) files passed") { Image(systemName: "checkmark.circle.fill").foregroundStyle(.green) } }
                    }
                }
                .formStyle(.grouped)
                .frame(minHeight: 260)
            }

            if canFix {
                Text("The current copies go to the Backup Trash (recoverable for 30 days) and are backed up again from Photos. Shared-album copies only stop counting as backed up.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if !store.verifying && !missing.isEmpty {
                Text("Deleted these files on purpose? Add their photos to the “\(toDeleteAlbumTitle)” album in Photos to review and delete them there. The app deletes nothing.")
                    .font(.caption).foregroundStyle(.secondary)
                if let toDeleteResult { Text(toDeleteResult).font(.caption).foregroundStyle(.secondary) }
            }

            DisclosureGroup("Details") {
                ScrollView {
                    Text(store.verifyLog.isEmpty ? String(localized: "No messages yet.") : store.verifyLog.joined(separator: "\n"))
                        .font(.caption.monospaced()).textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(height: 80)
            }

            HStack {
                if store.verifying {
                    Text("You can close this; the check keeps running in the background.").font(.caption).foregroundStyle(.secondary)
                }
                if let log = store.verifyLogFile, !store.verifying {
                    Button("Open Report") { NSWorkspace.shared.open(URL(fileURLWithPath: log, isDirectory: false)) }
                }
                if !store.verifying && !missing.isEmpty {
                    if toDeleteWorking { ProgressView().controlSize(.small) }
                    Button("Review in Photos…") {
                        guard explained(.toDelete) else { return }
                        toDeleteWorking = true
                        Task {
                            toDeletePlan = await store.planToDelete(paths: missing)
                            toDeleteWorking = false
                            if toDeletePlan == nil { toDeleteResult = String(localized: "The backup location isn't answering, so nothing was changed.") } else { toDeleteConfirm = true }
                        }
                    }
                    .disabled(toDeleteWorking || store.exporting || store.syncing || store.markingToDelete)
                }
                Spacer()
                if store.verifyProcess != nil {
                    Button("Cancel Check") { store.cancelVerify() }.disabled(store.verifyCancelled)
                }
                // Return must not start the re-backup (it moves files to the Backup Trash), so Done only takes Return when there is nothing to fix.
                Button(store.verifying ? String(localized: "Hide") : String(localized: "Done")) { dismiss() }
                    .keyboardShortcut(canFix ? .cancelAction : .defaultAction)
                if canFix {
                    Button("Back Up \(fixable.count) Again") { store.reexport(paths: fixable) }
                        .buttonStyle(.borderedProminent)
                        .disabled(store.exporting || store.syncing)
                }
            }
        }
        .padding(24)
        .frame(width: 620)
        .alert("Add to the “\(toDeleteAlbumTitle)” album?", isPresented: $toDeleteConfirm, presenting: toDeletePlan) { plan in
            Button("Add to Album") {
                if plan.needsStrongWarning(exportedCount: store.exportedCount) { toDeleteStrong = true } else { addToDeleteAlbum(missing: store.verifyProblems.filter { $0.kind == "missing_file" }.map(\.path), confirmedAdds: plan.add.count) }
            }
            Button("Cancel", role: .cancel) {}
        } message: { plan in
            Text("Photos to add: \(plan.add.count). Another copy on the backup location (re-pointed, not added): \(plan.repoint.count). Left alone: \(plan.skipped).\n\nNothing is deleted. Review the album in Photos and delete from there.")
        }
        .alert("That's a lot of photos", isPresented: $toDeleteStrong, presenting: toDeletePlan) { plan in
            Button("Add Anyway", role: .destructive) { addToDeleteAlbum(missing: store.verifyProblems.filter { $0.kind == "missing_file" }.map(\.path), confirmedAdds: plan.add.count) }
            Button("Cancel", role: .cancel) {}
        } message: { plan in
            Text("Photos to add: \(plan.add.count). The backup location may have been moved or renamed rather than files deleted by hand. Add them anyway?")
        }
    }
}
