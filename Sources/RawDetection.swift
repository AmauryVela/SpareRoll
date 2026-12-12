import SwiftUI

let rawExplainerSeenKey = "seenRawExplainer"
/// "both" (default: back up both files, nothing changes) or "later" (the sheet comes back at the next launch). Set in the sheet and in Settings.
let rawChoiceKey = "rawPairChoice"

/// RAW photos in the library, from what the scan already recorded: RAW + JPEG pairs and RAW-only photos. A photo whose RAW was
/// replaced still counts, so the RAW filters stay available. Shared-album copies and photos deleted from Photos don't.
func rawPhotoCount(_ items: [Item]) -> Int {
    items.filter {
        $0.shared != true && ($0.replacedBy != nil || $0.inLibrary != false && ($0.kinds?.contains { $0 == "raw" || $0 == "raw_jpeg" } == true))
    }.count
}

/// RAW + JPEG pairs only (the sheet's headline); RAW-only photos are not pairs.
func rawPairs(_ items: [Item]) -> Int {
    items.filter { $0.shared != true && $0.inLibrary != false && $0.kinds?.contains("raw_jpeg") == true }.count
}

/// The explainer shows once, after a scan found RAW photos, and never over another sheet. "Decide later" brings it back each launch,
/// but not again in the launch that already showed it.
func shouldExplainRaw(count: Int, seen: Bool, later: Bool = false, shownThisLaunch: Bool = false, blocked: Bool) -> Bool {
    count > 0 && (!seen || later) && !shownThisLaunch && !blocked
}

extension Store {
    /// Every RAW control (Replace with JPEG, RAW filters, JPEG Replaced, RAW settings) exists only when this is true.
    var hasRaw: Bool { rawCount > 0 }
    var rawExplainerDue: Bool {
        shouldExplainRaw(count: rawCount, seen: UserDefaults.standard.bool(forKey: rawExplainerSeenKey),
                         later: UserDefaults.standard.string(forKey: rawChoiceKey) == "later", shownThisLaunch: rawExplainerShown,
                         blocked: showOnboarding || showSyncSheet)
    }
}

struct RawExplainerSheet: View {
    @Environment(Store.self) private var store
    @Environment(\.dismiss) private var dismiss
    @AppStorage(rawChoiceKey) private var choice = "both"

    private func point(_ symbol: String, _ text: LocalizedStringKey) -> some View {
        Label { Text(text).fixedSize(horizontal: false, vertical: true) } icon: { Image(systemName: symbol).foregroundStyle(.tint).frame(width: 22) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Group {
                if store.rawPairCount > 0 { Label("We found \(store.rawPairCount) RAW + JPEG pairs", systemImage: "r.square.on.square") }
                else { Label("Your library has \(store.rawCount) RAW photos", systemImage: "r.square.on.square") }
            }
            .font(.title2.bold()).accessibilityAddTraits(.isHeader)
            Text("Photos shows a RAW + JPEG pair as one photo, but your camera saved two files: the JPEG and the RAW original for editing.").fixedSize(horizontal: false, vertical: true)
            point("doc.on.doc", "Back Up saves both files. Pairs take about twice the space.")
            point("icloud", "Replace with JPEG can free iCloud space: the JPEG stays in Photos and the RAW stays on your backup. Right-click a photo to use it.")
            Picker("RAW + JPEG", selection: $choice) {
                Text("Keep both in Photos, back up both").tag("both")
                Text("Decide later").tag("later")
            }
            .pickerStyle(.radioGroup)
            Text("You can change this any time in Settings, Backup, RAW + JPEG.").font(.callout).foregroundStyle(.secondary)
            HStack {
                Button("Open Backup Settings") {
                    UserDefaults.standard.set("backup", forKey: "settingsTab")
                    NSApp.sendAction(Selector(("showSettingsWindow:")), to: nil, from: nil)
                    dismiss()
                }.buttonStyle(.link)
                Spacer()
                Button("Continue") { dismiss() }.keyboardShortcut(.defaultAction).buttonStyle(.borderedProminent)
            }
        }
        .padding(24).frame(width: 520)
        .onAppear { store.rawExplainerShown = true }
        .onDisappear { UserDefaults.standard.set(true, forKey: rawExplainerSeenKey) }
    }
}
