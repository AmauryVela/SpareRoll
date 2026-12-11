import SwiftUI

let rawExplainerSeenKey = "seenRawExplainer"

/// RAW photos in the library, from what the scan already recorded: RAW + JPEG pairs and RAW-only photos. A photo whose RAW was
/// replaced still counts, so the RAW filters stay available. Shared-album copies and photos deleted from Photos don't.
func rawPhotoCount(_ items: [Item]) -> Int {
    items.filter {
        $0.shared != true && ($0.replacedBy != nil || $0.inLibrary != false && ($0.kinds?.contains { $0 == "raw" || $0 == "raw_jpeg" } == true))
    }.count
}

/// The explainer shows once, after a scan found RAW photos, and never over another sheet.
func shouldExplainRaw(count: Int, seen: Bool, blocked: Bool) -> Bool { count > 0 && !seen && !blocked }

extension Store {
    /// Every RAW control (Replace with JPEG, RAW filters, JPEG Replaced, RAW settings) exists only when this is true.
    var hasRaw: Bool { rawCount > 0 }
    var rawExplainerDue: Bool {
        shouldExplainRaw(count: rawCount, seen: UserDefaults.standard.bool(forKey: rawExplainerSeenKey), blocked: showOnboarding || showSyncSheet)
    }
}

struct RawExplainerSheet: View {
    @Environment(Store.self) private var store
    @Environment(\.dismiss) private var dismiss

    private func point(_ symbol: String, _ text: LocalizedStringKey) -> some View {
        Label { Text(text).fixedSize(horizontal: false, vertical: true) } icon: { Image(systemName: symbol).foregroundStyle(.tint).frame(width: 22) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Label("Your library has \(store.rawCount) RAW photos", systemImage: "r.square.on.square").font(.title2.bold()).accessibilityAddTraits(.isHeader)
            Text("Photos shows a RAW + JPEG pair as one photo, but your camera saved two files: the JPEG and the RAW original for editing.").fixedSize(horizontal: false, vertical: true)
            point("doc.on.doc", "Back Up saves both files. Pairs take about twice the space.")
            point("icloud", "Replace with JPEG can free iCloud space: the JPEG stays in Photos and the RAW stays on your backup. Right-click a photo to use it.")
            Text("Nothing changes until you choose.").bold()
            HStack {
                Spacer()
                Button("Continue") { dismiss() }.keyboardShortcut(.defaultAction).buttonStyle(.borderedProminent)
            }
        }
        .padding(24).frame(width: 520)
        .onDisappear { UserDefaults.standard.set(true, forKey: rawExplainerSeenKey) }
    }
}
