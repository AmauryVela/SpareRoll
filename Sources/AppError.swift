import AppKit
import Photos
import SwiftUI

/// Every problem the user sees has the same four parts: what happened, whether the data is safe (with what to do),
/// and the one button that fixes it. The raw system text goes behind "Show Details" and into the error log.
struct AppError: Error, Equatable {
    enum Fix: Equatable {
        case retryFailed, resume, scanAgain, checkAgain, connectLocation, chooseLocation, immichSettings, allowPhotos
        case systemSettings(pane: String)

        var label: String {
            switch self {
            case .retryFailed: String(localized: "Retry Failed")
            case .resume: String(localized: "Resume")
            case .scanAgain: String(localized: "Scan Again")
            case .checkAgain: String(localized: "Check Again")
            case .connectLocation: String(localized: "Connect Backup Location")
            case .chooseLocation: String(localized: "Choose Another Location")
            case .allowPhotos: String(localized: "Allow Photos Access")
            case .immichSettings: String(localized: "Open Immich Settings")
            case .systemSettings: String(localized: "Open System Settings")
            }
        }
    }

    var title: String
    var safe: String
    var fix: Fix?
    var details: String?

    /// One line for a queue row or the log: the title plus the raw reason, so nothing the system said is lost.
    var rowText: String { details.map { "\(title): \($0)" } ?? title }

    /// The card for `n` failed files: the first failure's advice under a count title.
    func summarizing(_ n: Int) -> AppError {
        n > 1 ? AppError(title: String(localized: "\(n) files couldn't be backed up"), safe: safe, fix: fix, details: details) : self
    }

    func with(details: String) -> AppError { var e = self; e.details = details; return e }

    // MARK: Known problems

    static func macDiskFull(free: String) -> AppError {
        AppError(title: String(localized: "Your Mac is almost full"),
                 safe: String(localized: "Only \(free) is free, so iCloud downloads are paused. Nothing was lost. Free up space, then resume."), fix: .resume)
    }
    static func backupLocationLost(_ name: String) -> AppError {
        AppError(title: String(localized: "\(name) isn't connected"),
                 safe: String(localized: "Files copied so far are safe. Backups continue by themselves when it's back."), fix: .connectLocation)
    }
    static let backupDiskFull = AppError(title: String(localized: "The backup location is full"),
                                         safe: String(localized: "Nothing was lost. Free up space there or choose another location."), fix: .chooseLocation)
    static let photosDenied = AppError(title: String(localized: "Spare Roll can't read your photos yet"),
                                       safe: String(localized: "Nothing was changed. Allow Photos access in System Settings."), fix: .systemSettings(pane: "Privacy_Photos"))
    static let automationDenied = AppError(title: String(localized: "Spare Roll can't control Photos yet"),
                                           safe: String(localized: "Nothing was changed. Allow it in System Settings → Privacy & Security → Automation."),
                                           fix: .systemSettings(pane: "Privacy_Automation"))
    static let fullDiskAccess = AppError(title: String(localized: "Scanning needs Full Disk Access"),
                                         safe: String(localized: "Spare Roll only reads your library list. Turn it on in System Settings, then reopen the app."),
                                         fix: .systemSettings(pane: "Privacy_AllFiles"))
    static func iCloud(details: String) -> AppError {
        AppError(title: String(localized: "iCloud didn't respond"),
                 safe: String(localized: "The photo is still in Photos. This is often temporary: try again."), fix: .retryFailed, details: details)
    }
    /// A failed scan; the script log says whether macOS refused to let it read the library.
    static func scanFailed(code: Int32, log: [String]) -> AppError {
        #if APP_STORE
        // The PhotoKit scan needs Photos access, not Full Disk Access; the button asks for it (or opens System Settings once refused).
        if log.contains(where: { $0.contains("Photos access is not granted") }) { var e = photosDenied; e.fix = .allowPhotos; return e }
        #else
        if log.contains(where: { $0.contains("Operation not permitted") }) { return .fullDiskAccess }
        #endif
        return AppError(title: String(localized: "Couldn't read your Photos library"), safe: String(localized: "Your backup is unchanged."),
                        fix: .scanAgain, details: scriptDetails(code, log))
    }
    static func checkFailed(code: Int32, log: [String]) -> AppError {
        #if !APP_STORE
        if log.contains(where: { $0.contains("Operation not permitted") }) { return .fullDiskAccess }
        #endif
        return AppError(title: String(localized: "The check couldn't finish"), safe: String(localized: "Your files were not changed."),
                        fix: .checkAgain, details: scriptDetails(code, log))
    }
    /// `needs` is the missing Immich permission when the app knows it.
    static func immichKey(needs: String?) -> AppError {
        AppError(title: String(localized: "Your Immich key can't do this"),
                 safe: needs.map { String(localized: "It needs “\($0)”. Your photos were not changed.") }
                    ?? String(localized: "The key may be wrong or missing a permission. Your photos were not changed."), fix: .immichSettings)
    }
    static let immichUnreachable = AppError(title: String(localized: "Can't reach Immich at the saved address"),
                                            safe: String(localized: "Your backup isn't affected."), fix: .immichSettings)
    static func autoBackupFailed(_ n: Int) -> AppError {
        AppError(title: String(localized: "\(n) files couldn't be backed up"),
                 safe: String(localized: "They are still in Photos. Open Spare Roll and use Retry Failed."), fix: .retryFailed)
    }

    private static func scriptDetails(_ code: Int32, _ log: [String]) -> String {
        (log.suffix(5) + [String(localized: "Exit code \(code)")]).joined(separator: "\n")
    }
}

extension AppError {
    /// Maps whatever an export, scan or Immich call threw.
    init(_ error: Error) {
        if let e = error as? AppError { self = e; return }
        if let e = error as? ImmichError {
            switch e.status {
            case 0: self = .immichUnreachable
            case 401, 403: self = .immichKey(needs: nil)
            default: self = AppError(title: String(localized: "Immich answered with an error"), safe: String(localized: "Your backup isn't affected."),
                                     fix: .immichSettings, details: e.errorDescription)
            }
            return
        }
        let step = (error as? StepError)?.step
        let ns = rootError(error)
        let raw = "\(ns.localizedDescription) (\(ns.domain) \(ns.code))"
        let underlying = ns.userInfo[NSUnderlyingErrorKey] as? NSError
        if [ns, underlying].contains(where: { $0?.domain == NSCocoaErrorDomain && $0?.code == NSFileWriteOutOfSpaceError || $0?.domain == NSPOSIXErrorDomain && $0?.code == Int(ENOSPC) }) {
            self = .backupDiskFull
        } else if ns.domain == PHPhotosErrorDomain, ns.code == PHPhotosError.accessUserDenied.rawValue || ns.code == PHPhotosError.accessRestricted.rawValue {
            self = .photosDenied
        } else if ns.domain == "CloudPhotoLibraryErrorDomain"
                    || ns.domain == PHPhotosErrorDomain && [PHPhotosError.networkError.rawValue, PHPhotosError.networkAccessRequired.rawValue].contains(ns.code) {
            self = .iCloud(details: "\(ns.domain) \(ns.code)")
        } else if error is ExportError {
            self = AppError(title: error.localizedDescription, safe: String(localized: "Your original is still in Photos."), fix: .retryFailed)
        } else {
            self = AppError(title: step ?? String(localized: "Couldn't back up this file"), safe: String(localized: "Your original is still in Photos."),
                            fix: .retryFailed, details: raw)
        }
    }
}

extension Store {
    /// Resume and Retry change the queue before exporting, so they stay off while another job writes the DB.
    var dbBusy: Bool { replacing || syncing || verifying }

    func canPerform(_ fix: AppError.Fix) -> Bool {
        switch fix {
        case .retryFailed, .resume: !dbBusy
        default: true
        }
    }

    func perform(_ fix: AppError.Fix) {
        switch fix {
        case .retryFailed: retryFailed()
        case .resume: resume()
        case .scanAgain: sync()
        case .checkAgain: verify(rehash: verifyRehash)
        case .allowPhotos:
            Task {
                let status = await PHPhotoLibrary.requestAuthorization(for: .readWrite)
                if status == .authorized { sync() } else { perform(.systemSettings(pane: "Privacy_Photos")) }
            }
        case .connectLocation: Task { await reconnectBackupLocation() }
        case .chooseLocation:
            if let url = pickBackupFolder(startingAt: exportRoot) { changeBackupDisk(to: url) }
        case .immichSettings: NSApp.sendAction(Selector(("showSettingsWindow:")), to: nil, from: nil)
        case .systemSettings(let pane):
            NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?\(pane)")!)
        }
    }
}

/// The one way a problem is shown: title, what is safe and what to do, one fix button, raw text on demand.
struct ErrorCard: View {
    @Environment(Store.self) private var store
    let error: AppError
    @State private var showDetails = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Label {
                Text(error.title).font(.headline).accessibilityAddTraits(.isHeader)
            } icon: {
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange).accessibilityHidden(true)
            }
            Text(error.safe).font(.callout)
            HStack {
                if let fix = error.fix {
                    Button(fix.label) { store.perform(fix) }
                        .buttonStyle(.borderedProminent).controlSize(.small).disabled(!store.canPerform(fix))
                }
                Spacer()
                if error.details != nil {
                    Button(showDetails ? "Hide Details" : "Show Details") { showDetails.toggle() }.buttonStyle(.link).font(.caption)
                }
            }
            if showDetails, let details = error.details {
                Text(details).font(.caption.monospaced()).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(.vertical, 4)
    }
}
