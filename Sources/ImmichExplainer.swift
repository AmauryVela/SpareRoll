import SwiftUI

let immichExplainerSeenKey = "seenImmichExplainer"

/// Immich UI exists only once a server URL and an API key are saved.
func immichConfigured(url: String, keyStored: Bool) -> Bool { keyStored && !url.trimmingCharacters(in: .whitespaces).isEmpty }

/// The first Update Immich shows the explainer instead of running; every later one runs at once.
func shouldExplainImmich(seen: Bool) -> Bool { !seen }

extension Store {
    /// Runs Update Immich, or opens the explainer first if it was never shown. The caller owns the sheet's flag.
    func updateImmich(explainer: Binding<Bool>) {
        if shouldExplainImmich(seen: UserDefaults.standard.bool(forKey: immichExplainerSeenKey)) { explainer.wrappedValue = true } else { syncAlbumsToImmich() }
    }
}

/// `onUpdate` nil = information only (Settings → "What does Update Immich do?").
struct ImmichExplainerSheet: View {
    var onUpdate: (() -> Void)?
    @Environment(\.dismiss) private var dismiss

    private func point(_ symbol: String, _ text: LocalizedStringKey) -> some View {
        Label { Text(text).fixedSize(horizontal: false, vertical: true) } icon: { Image(systemName: symbol).foregroundStyle(.tint).frame(width: 22) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Label("Update Immich", systemImage: "arrow.triangle.2.circlepath").font(.title2.bold()).accessibilityAddTraits(.isHeader)
            Text("Make Immich match your Photos library").font(.headline)
            point("rectangle.stack", "Albums are mirrored. Photos you removed from an album are removed from the Immich album, and Spare Roll deletes only albums it created, once empty.")
            point("heart", "Favorites are copied both ways.")
            point("tag", "Photos are tagged by media type (Selfies, Live Photos, RAW…), and backed-up photos you later deleted get a “Deleted from Photos” tag.")
            point("hand.raised", "Safety brakes: if more than 500 removals (or over 20%) would happen, Spare Roll skips them and tells you.")
            point("clock.arrow.circlepath", "Optional: update automatically about 2 minutes after each backup, once Immich has scanned the new files.")
            point("key", "Your API key needs library.read and library.update to scan the library, plus album, tag and asset permissions.")
            Text("It never deletes photos and never uploads originals. Immich reads your backup folder as an external library.").bold().fixedSize(horizontal: false, vertical: true)
            HStack {
                Spacer()
                if let onUpdate {
                    Button("Not Now") { dismiss() }.keyboardShortcut(.cancelAction)
                    Button("Update Immich") { dismiss(); onUpdate() }.keyboardShortcut(.defaultAction).buttonStyle(.borderedProminent)
                } else {
                    Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
                }
            }
        }
        .padding(24).frame(width: 520)
        .onDisappear { UserDefaults.standard.set(true, forKey: immichExplainerSeenKey) }
    }
}
