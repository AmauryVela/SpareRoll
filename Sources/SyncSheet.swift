import SwiftUI

struct SyncSheet: View {
    @Environment(Store.self) private var store
    // Same keys Store.sync() passes to the script, so the sheet always describes what this sync really scans.
    @AppStorage("minVideoMB") private var minVideoMB = defaultMinVideoMB
    @AppStorage("minPhotoMB") private var minPhotoMB = defaultMinPhotoMB
    @Environment(\.dismiss) private var dismiss

    private enum StepState { case pending, running, done, failed }

    private var title: String {
        if store.syncing { return String(localized: "Scanning Photos") }
        return store.syncError == nil ? String(localized: "Scan finished") : String(localized: "Scan failed")
    }

    private var readLibraryDetail: String {
        #if APP_STORE
        String(localized: "Reads your library list through Photos access. Usually takes a few minutes.")
        #else
        String(localized: "Reads the library's database directly; the Photos app isn't needed. Usually takes 1 to 2 minutes.")
        #endif
    }

    var body: some View {
        let loaded = store.syncLoaded != nil, saved = store.syncResult != nil, failed = store.syncError != nil
        VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .firstTextBaseline) {
                Text(title).font(.title2.bold())
                Spacer()
                if let start = store.syncStarted {
                    TimelineView(.periodic(from: .now, by: 1)) { ctx in
                        Text(Duration.seconds((store.syncEnded ?? ctx.date).timeIntervalSince(start))
                            .formatted(.time(pattern: .minuteSecond)))
                            .monospacedDigit().foregroundStyle(.secondary)
                    }
                }
            }

            step(String(localized: "Read the Photos library"),
                 detail: store.syncLoaded.map { String(localized: "\($0.formatted()) items in your library") }
                    ?? readLibraryDetail,
                 state: loaded ? .done : failed ? .failed : store.syncing ? .running : .pending)
            step(minVideoMB == 0 && minPhotoMB == 0 ? String(localized: "Find every photo and video") : String(localized: "Find large photos and videos"),
                 detail: syncScopeText(videoMB: minVideoMB, photoMB: minPhotoMB),
                 state: saved ? .done : (loaded && failed) ? .failed : (loaded && store.syncing) ? .running : .pending)
            step(String(localized: "Save results"),
                 detail: store.syncResult ?? String(localized: "Updates the app's list"),
                 state: (saved && !store.syncing) ? .done : saved ? .running : .pending)

            if let err = store.syncError { ErrorCard(error: err) }

            DisclosureGroup("Details") {
                ScrollView {
                    Text(store.syncLog.isEmpty ? String(localized: "No messages yet.") : store.syncLog.joined(separator: "\n"))
                        .font(.caption.monospaced())
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(height: 110)
            }

            HStack {
                if store.syncing {
                    Text("You can close this; the scan keeps running in the background.").font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Button(store.syncing ? String(localized: "Hide") : String(localized: "Done")) { dismiss() }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(24)
        .frame(width: 500)
    }

    private func step(_ title: String, detail: String, state: StepState) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Group {
                switch state {
                case .pending: Image(systemName: "circle").foregroundStyle(.tertiary)
                case .running: ProgressView().controlSize(.small)
                case .done: Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                case .failed: Image(systemName: "xmark.octagon.fill").foregroundStyle(.red)
                }
            }
            .frame(width: 18, height: 18)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).fontWeight(.medium).foregroundStyle(state == .pending ? .secondary : .primary)
                Text(detail).font(.callout).foregroundStyle(.secondary)
            }
        }
    }
}

/// What a sync tracks, from the Settings thresholds (0 = everything of that kind).
func syncScopeText(videoMB: Int, photoMB: Int) -> String {
    switch (videoMB <= 0, photoMB <= 0) {
    case (true, true): String(localized: "Whole library: every photo and video")
    case (true, false): String(localized: "All videos, photos of \(photoMB) MB or more, and all RAW files")
    case (false, true): String(localized: "Videos of \(videoMB) MB or more, all photos, and all RAW files")
    case (false, false): String(localized: "Videos of \(videoMB) MB or more, photos of \(photoMB) MB or more, and all RAW files")
    }
}
