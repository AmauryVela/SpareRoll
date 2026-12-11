import Foundation

/// The sandboxed (App Store) build can only reopen the Backup Location after a relaunch through a security-scoped bookmark.
/// The path key (`exportRootKey`) stays what the rest of the app and the scripts read; the bookmark only carries the permission.
let backupBookmarkKey = "exportRootBookmark"

func saveBackupBookmark(_ url: URL, defaults: UserDefaults = .standard) {
    guard let data = try? url.bookmarkData(options: .withSecurityScope, includingResourceValuesForKeys: nil, relativeTo: nil) else { return }
    defaults.set(data, forKey: backupBookmarkKey)
}

/// nil when nothing is saved (existing installs) or it no longer resolves (folder gone, disk erased): the caller falls back to
/// the path, and the usual "Connect Backup Location" error shows when that path can't be reached. A stale bookmark is renewed here.
func resolveBackupBookmark(defaults: UserDefaults = .standard) -> URL? {
    guard let data = defaults.data(forKey: backupBookmarkKey) else { return nil }
    var stale = false
    guard let url = try? URL(resolvingBookmarkData: data, options: .withSecurityScope, relativeTo: nil, bookmarkDataIsStale: &stale) else { return nil }
    if stale { saveBackupBookmark(url, defaults: defaults) }
    return url
}

#if APP_STORE
/// Holds sandbox access to the Backup Location from launch to quit. The Developer ID build isn't sandboxed and reads the path
/// directly, so it skips this and keeps its diff and behavior unchanged.
enum BackupAccess {
    private static var url: URL?
    static func start() {
        stop()
        guard let u = resolveBackupBookmark(), u.startAccessingSecurityScopedResource() else { return }
        url = u
    }
    static func stop() { url?.stopAccessingSecurityScopedResource(); url = nil }
}
#endif
