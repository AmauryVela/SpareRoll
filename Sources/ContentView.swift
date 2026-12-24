import SwiftUI

/// Fixed decimals so sizes line up ("1.35 GB" next to "70.0 MB"); 0 reads "0 bytes", never "Zero KB".
let bytes: (Int64) -> String = { n in
    let v = Double(n)
    func fixed(_ x: Double, _ digits: Int, _ unit: String) -> String { x.formatted(.number.precision(.fractionLength(digits))) + " " + unit }
    return n <= 0 ? "0 bytes" : v >= 1e12 ? fixed(v / 1e12, 2, "TB") : v >= 1e9 ? fixed(v / 1e9, 2, "GB")
        : v >= 1e6 ? fixed(v / 1e6, 1, "MB") : ByteCountFormatter.string(fromByteCount: n, countStyle: .file)
}
/// A row's size: "—" when Photos has none (a "Zero KB" would look like an empty file).
func sizeText(_ n: Int64) -> String { n > 0 ? bytes(n) : "—" }

/// What "Back Up" queues with nothing selected: the shown rows the app counts as pending (never shared-album copies,
/// replaced originals or unavailable items) that aren't already queued.
func backUpCandidates(_ rows: [Item], active: [String: Job]) -> [Item] { rows.filter { $0.isPending && active[$0.id] == nil } }

struct ContentView: View {
    @Environment(Store.self) private var store
    @Environment(\.openSettings) private var openSettings
    @State private var selection = Set<String>()
    @State private var notice: String?
    /// Launch sheets wait for this: a sheet attached to a window that isn't on screen yet keeps the whole window hidden.
    @State private var windowShown = false
    @State private var sortOrder = [KeyPathComparator(\Item.totalSize, order: .reverse)]
    @State private var kind = "all"
    @State private var filter = "pending"
    @State private var refine = Set<String>()  // toolbar "Filter": scopes (see inScope) every row must also match
    @State private var search = ""
    @State private var showQueue = false
    @AppStorage(immichURLKey) private var immichURL = ""
    @State private var immichKeySet = immichKeyStored()
    @State private var immichExplainer = false
    @State private var rawExplainer = false
    @State private var scope: String? = "library"
    @AppStorage(viewModeKey) private var viewMode = ViewMode.list
    @AppStorage(tileSizeKey) private var tileSize = TileSize.medium

    /// Items queued or exporting right now, by uuid.
    private var activeJobs: [String: Job] { store.activeJobs }

    /// Computed once per change of data/filters/sort (see `.task(id:)`), never per render: libraries can be very large.
    // In a class, not a [Item] @State: SwiftUI compares the closures that capture this view field by field, and each
    // changed huge array was walked item by item (seconds of main thread per exported file). rowsVersion redraws.
    private final class RowsBox { var items: [Item] = [] }
    @State private var rowsBox = RowsBox()
    private var rows: [Item] { get { rowsBox.items } nonmutating set { rowsBox.items = newValue } }
    @State private var rowsBytes: Int64 = 0
    @State private var toBackUp = (count: 0, bytes: Int64(0))  // the toolbar subtitle
    @State private var rowsVersion = 0

    private struct RowsInputs: Hashable {
        let version: Int, scope: String?, kind: String, filter: String, refine: Set<String>, search: String
        let sort: [KeyPathComparator<Item>], active: Set<String>
    }

    /// The drive picked in the sidebar, if any: its results replace the photo table.
    private var selectedDrive: Drive? { store.drives.first { "drive:" + $0.id == scope } }

    private func refreshRows() {
        guard selectedDrive == nil else { return }
        let active = activeJobs
        let scope = scope ?? "library"
        rows = sortRows(store.items.filter { item in
            inScope(item, scope)
            && (kind == "all" || item.type == kind)
            && (filter == "all"
                || (filter == "pending" && item.isPending && active[item.id] == nil)
                || (filter == "exported" && item.isExported)
                || (filter == "deleted" && item.inLibrary == false && item.replacedBy == nil)
                || (filter == "recentlyDeleted" && item.trashedInPhotos == true && item.replacedBy == nil)
                || (filter == "sharedWithYou" && item.sharedWithYou == true)
                || (filter == "replaced" && item.replacedBy != nil))
            && (filter == "replaced" || item.replacedBy == nil)  // a replaced original shows only under its own status
            && refine.allSatisfy { inScope(item, $0) }
            && (search.isEmpty || item.filename.localizedCaseInsensitiveContains(search))
        }, by: sortOrder)
        rowsBytes = rows.reduce(0) { $0 + $1.totalSize }
        let queue = backUpCandidates(rows, active: active)
        toBackUp = (queue.count, queue.reduce(0) { $0 + $1.totalSize })
        rowsVersion += 1
        // Rows that left the view can't stay selected, or Export would include items you can't see.
        let visible = Set(rows.map(\.id))
        if !selection.isSubset(of: visible) { selection.formIntersection(visible) }
    }

    private var selectedItems: [Item] { selection.compactMap { store.byID[$0] } }

    var body: some View {
        @Bindable var store = store
        NavigationSplitView {
            sidebar.navigationSplitViewColumnWidth(min: 180, ideal: 220)
        } detail: {
            table
        }
        .sheet(isPresented: $store.showOnboarding) { OnboardingSheet() }
        .safeAreaInset(edge: .top) { if let problem = store.migrationError { ErrorCard(error: problem).padding([.horizontal, .top]) } }
        .sheet(isPresented: $store.showHelp) { HelpSheet() }
        .sheet(isPresented: $store.showWhatsNew) { WhatsNewSheet() }
        .task { await mainWindowShown(); windowShown = true }
        .task(id: store.loaded && windowShown) {
            guard !isRunningTests, store.loaded, windowShown else { return }  // before the DB is read, a fresh install can't be told from an update
            let fresh = store.onboardingPending
            if whatsNewDue(lastSeen: UserDefaults.standard.string(forKey: whatsNewSeenKey), current: appVersion, freshInstall: fresh) { store.showWhatsNew = true }
            // A new install has nothing new to read: record the version so the first update after it is the first What's New.
            else if fresh { UserDefaults.standard.set(appVersion, forKey: whatsNewSeenKey) }
            if fresh { store.showOnboarding = true }
        }
        .focusedSceneValue(\.showTasks, $showQueue)  // lets the Tasks menu command toggle the panel
    }

    @AppStorage("sidebarLibrary") private var showLibrary = true
    @AppStorage("sidebarKinds") private var showKinds = true
    @AppStorage("sidebarAlbums") private var showAlbums = true
    @AppStorage("sidebarShared") private var showShared = false
    @AppStorage("sidebarDrives") private var showDrives = true
    @State private var hoveredDrive: String?

    /// Photos' media types we can read, in Photos' order (kind key, label, SF Symbol).
    private static let kindRows: [(key: String, label: LocalizedStringKey, icon: String)] = [
        ("video", "Videos", "video"), ("selfie", "Selfies", "person.crop.square"), ("live_photo", "Live Photos", "livephoto"),
        ("portrait", "Portrait", "f.cursive.circle"), ("panorama", "Panoramas", "pano"),
        ("time_lapse", "Time-lapse", "timelapse"), ("slow_mo", "Slo-mo", "slowmo"),
        ("burst", "Bursts", "square.stack.3d.down.right"), ("screen_recording", "Screen Recordings", "record.circle"),
        ("gif", "Animated", "square.stack.3d.forward.dottedline"), ("raw", "RAW", "r.square"),
        ("raw_jpeg", "RAW + JPEG", "r.square.on.square"),
    ]

    /// Narrows whatever the sidebar shows, e.g. RAW + JPEG → only favorites. Checked options must all match.
    private var filterMenu: some View {
        let toggle = { (key: String) in Binding(get: { refine.contains(key) }, set: { on in if on { refine.insert(key) } else { refine.remove(key) } }) }
        return Menu {
            Toggle("Favorites", isOn: toggle("favorites"))
            Toggle("Screenshots", isOn: toggle("screenshots"))
            Toggle("Hidden", isOn: toggle("hidden"))
            Toggle("In an Album", isOn: toggle("in_album"))
            Toggle("Not in Any Album", isOn: toggle("no_album"))
            Toggle("Edited in Photos", isOn: toggle("edited"))
            Menu("Media Types") {
                ForEach(Self.kindRows.filter { store.hasRaw || !$0.key.hasPrefix("raw") }, id: \.key) { k in Toggle(k.label, isOn: toggle("kind:" + k.key)) }
            }
            Divider()
            Button("Clear Filters") { refine = [] }.disabled(refine.isEmpty)
        } label: {
            Label(refine.isEmpty ? String(localized: "More Filters") : String(localized: "More Filters (\(refine.count))"),
                  systemImage: refine.isEmpty ? "line.3.horizontal.decrease.circle" : "line.3.horizontal.decrease.circle.fill")
                .labelStyle(.titleAndIcon)
        }
        .help("Show only items that also match these")
    }

    private var sidebar: some View {
        List(selection: $scope) {
            Section("Library", isExpanded: $showLibrary) {
                Label("Library", systemImage: "photo.on.rectangle").tag("library")
                Label("Favorites", systemImage: "heart").tag("favorites")
                Label("Screenshots", systemImage: "camera.viewfinder").tag("screenshots")
                Label("Hidden", systemImage: "eye.slash").tag("hidden")
            }
            if !store.kinds.isEmpty {
                Section("Media Types", isExpanded: $showKinds) {
                    ForEach(Self.kindRows.filter { store.kinds[$0.key] != nil }, id: \.key) { k in
                        Label(k.label, systemImage: k.icon).badge(store.kinds[k.key] ?? 0).tag("kind:" + k.key)
                    }
                }
            }
            if !store.albums.isEmpty {
                Section("Albums", isExpanded: $showAlbums) {
                    ForEach(store.albums, id: \.name) { a in
                        Label(a.name, systemImage: "rectangle.stack").badge(a.count).tag("album:" + a.name)
                    }
                }
            }
            if !store.sharedAlbums.isEmpty {
                Section("Shared Albums", isExpanded: $showShared) {
                    Label("All Shared", systemImage: "person.2").tag("shared")
                    ForEach(store.sharedAlbums, id: \.name) { a in
                        Label(a.name, systemImage: "person.2.crop.square.stack").badge(a.count).tag("shared:" + a.name)
                    }
                }
            }
            Section("Old Drives", isExpanded: $showDrives) {
                ForEach(store.drives) { d in driveRow(d).tag("drive:" + d.id) }
                Button { analyzeDrive() } label: {
                    if store.comparing {
                        HStack(spacing: 6) { ProgressView().controlSize(.small); Text(store.compareProgress ?? String(localized: "Analyzing…")) }
                    } else {
                        Label("Compare with Backup…", systemImage: "plus.circle").lineLimit(1)
                    }
                }
                .buttonStyle(.link).frame(maxWidth: .infinity, alignment: .leading).disabled(store.comparing || !store.ssdConnected)
                .help(store.ssdConnected ? String(localized: "See which files of an old drive are already on the backup location or in Photos") : String(localized: "Connect \(destinationName(exportRoot.path))"))
            }
        }
    }

    private func driveRow(_ d: Drive) -> some View {
        let connected = store.connectedDrives.contains(d.id)
        return HStack {
            Image(systemName: "externaldrive").foregroundStyle(.secondary).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                Text(d.folder.isEmpty ? d.volume : "\(d.volume) · \(d.folder)").lineLimit(1)
                Text(connected ? "\(d.analyzed.formatted(date: .abbreviated, time: .omitted)) · \(d.results.count) files"
                               : "\(d.analyzed.formatted(date: .abbreviated, time: .omitted)) · \(d.results.count) files · disconnected")
                    .font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            .opacity(connected ? 1 : 0.5)
            Spacer()
            if hoveredDrive == d.id || scope == "drive:" + d.id {
                Button { removeDrive(d) } label: { Image(systemName: "xmark.circle.fill") }
                    .buttonStyle(.plain).foregroundStyle(.secondary)
                    .help("Remove from Sidebar").accessibilityLabel("Remove from Sidebar")
            }
        }
        .onHover { hoveredDrive = $0 ? d.id : (hoveredDrive == d.id ? nil : hoveredDrive) }
        .contextMenu {
            Button("Analyze Again") { store.analyze(URL(fileURLWithPath: d.root, isDirectory: true)) }.disabled(!connected || store.comparing || !store.ssdConnected)
            Button("Remove from Sidebar") { removeDrive(d) }
        }
    }

    private func removeDrive(_ d: Drive) {
        store.removeDrive(d)
        if scope == "drive:" + d.id { scope = "library" }
    }

    private func analyzeDrive() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = String(localized: "Analyze")
        panel.message = String(localized: "Choose an old drive or a folder on it. Nothing in it will be changed.")
        if panel.runModal() == .OK, let url = panel.url { store.analyze(url) { scope = "drive:" + $0 } }
    }

    private var table: some View {
        Group {
            if let drive = selectedDrive {
                DriveView(drive: drive, search: search) { notice = $0 }
            } else { libraryTable }
        }
        .searchable(text: $search, prompt: "Search files")
        .toolbar(removing: .title)  // the window keeps its app name (other code finds the window by it); the scope shows here instead
        .toolbar {
            ToolbarItem(placement: .principal) { scopeTitleView }
            if selectedDrive == nil {
                ToolbarItem(placement: .navigation) {
                    Picker("Type", selection: $kind) {
                        Text("All").tag("all"); Text("Videos").tag("video"); Text("Photos").tag("photo")
                    }.pickerStyle(.segmented)
                }
                ToolbarItem { backUpButton }
            }
            ToolbarItem { scanMenu }
            ToolbarItem { checkMenu }
            if selectedDrive == nil {
                ToolbarItem {
                    Picker("View", selection: $viewMode) {
                        Label("List", systemImage: "list.bullet").tag(ViewMode.list)
                        Label("Grid", systemImage: "square.grid.2x2").tag(ViewMode.grid)
                    }
                    .pickerStyle(.segmented).labelStyle(.iconOnly).help("List or Grid")
                }
            }
            ToolbarItem { TasksToggle(shown: $showQueue) }
        }
        .onChange(of: scope) { if selectedDrive != nil { selection = [] } }
        .task(id: RowsInputs(version: store.itemsVersion, scope: scope, kind: kind, filter: filter, refine: refine, search: search,
                             sort: sortOrder, active: Set(activeJobs.keys))) {
            // Debounce: a newer change cancels this task, so fast typing filters a huge list once, not per key.
            try? await Task.sleep(for: .milliseconds(150))
            guard !Task.isCancelled else { return }
            refreshRows()
        }
        .sheet(isPresented: Bindable(store).showSyncSheet) { SyncSheet() }
        .sheet(isPresented: $immichExplainer) { ImmichExplainerSheet { store.syncAlbumsToImmich() } }
        .sheet(isPresented: $rawExplainer) { RawExplainerSheet() }
        // That status is hidden without RAW; rawCount is 0 until the DB loads, so wait for it.
        .onChange(of: store.hasRaw, initial: true) { _, has in if store.loaded && !has && filter == "replaced" { filter = "pending" } }
        .onChange(of: store.rawExplainerDue, initial: true) { _, due in if due && windowShown { rawExplainer = true } }
        .onChange(of: windowShown) { _, shown in if shown && store.rawExplainerDue { rawExplainer = true } }
        .onAppear { store.openSettingsWindow = { openSettings() } }
        .sheet(isPresented: Bindable(store).showVerifySheet) { VerifySheet() }
        .sheet(isPresented: Bindable(store).showActivity) { ActivitySheet() }
        .sheet(isPresented: Bindable(store).showStatistics) { StatisticsSheet() }
        .sheet(item: Bindable(store).replacePlanned) { ReplaceSheet(plan: $0) }
        .alert(notice ?? "", isPresented: Binding(get: { notice != nil }, set: { if !$0 { notice = nil } })) {}
        .onChange(of: store.jobs.isEmpty) { _, empty in if !empty { showQueue = true } }
        .onChange(of: store.immichSyncing) { _, running in if running && !store.immichAutomatic { showQueue = true } }
        .onReceive(NotificationCenter.default.publisher(for: .immichKeyChanged)) { _ in immichKeySet = immichKeyStored() }
        .onChange(of: store.replaceJobs.isEmpty) { _, empty in if !empty { showQueue = true } }
        .safeAreaInset(edge: .bottom, spacing: 0) { FooterBar(info: footerInfo) }
        // After the inset on purpose: the inspector gets its own full-height column instead of sitting under the status bar.
        .inspector(isPresented: $showQueue) {
            TasksPanel().inspectorColumnWidth(min: 280, ideal: 340)
        }
    }

    private var scopeTitle: Text {
        switch scope ?? "library" {
        case "library": Text("Library")
        case "favorites": Text("Favorites")
        case "screenshots": Text("Screenshots")
        case "hidden": Text("Hidden")
        case "shared": Text("All Shared")
        case let s where s.hasPrefix("kind:"): Self.kindRows.first { "kind:" + $0.key == s }.map { Text($0.label) } ?? Text(verbatim: s)
        case let s where s.hasPrefix("album:"): Text(verbatim: String(s.dropFirst(6)))
        case let s where s.hasPrefix("shared:"): Text(verbatim: String(s.dropFirst(7)))
        default: selectedDrive.map { Text(verbatim: $0.volume) } ?? Text("Library")
        }
    }

    private var scopeSubtitle: String {
        if let d = selectedDrive { return String(localized: "\(d.results.count) files") }
        let base = toBackUp.count == 0 ? String(localized: "Nothing to back up") : String(localized: "\(toBackUp.count) to back up · \(bytes(toBackUp.bytes))")
        return selection.isEmpty ? base : base + " " + String(localized: "· \(selection.count) selected")
    }

    private var scopeTitleView: some View {
        VStack(spacing: 0) {
            scopeTitle.font(.headline).lineLimit(1)
            Text(scopeSubtitle).font(.caption).foregroundStyle(.secondary).lineLimit(1)
        }
    }

    private var libraryTable: some View {
        VStack(spacing: 0) {
            filterBar
            Divider()
            Group {
                if viewMode == .grid {
                    ItemGrid(rows: rows, rowsVersion: rowsVersion, scrollKey: scrollKey, liveJobs: activeJobs, tileSize: tileSize,
                             destination: destinationIcon(link: store.ssdLink),
                             selection: $selection, open: { $0.forEach(store.openInPhotos) }, menu: itemMenu)
                } else {
                    ItemTable(rows: rows, rowsVersion: rowsVersion, scrollKey: scrollKey,
                              liveJobs: activeJobs, selection: $selection, sortOrder: $sortOrder,
                              open: { $0.forEach(store.openInPhotos) }, menu: itemMenu)
                }
            }
            .overlay {
                if let state = emptyState(loaded: store.loaded, scanned: store.lastSync != nil, rowsEmpty: rowsVersion > 0 && rows.isEmpty && !store.syncing,
                                          locationConnected: store.ssdConnected || !store.ssdChecked, pendingList: filter == "pending" && search.isEmpty) {
                    BackupEmptyState(state: state).frame(maxWidth: .infinity, maxHeight: .infinity).background(.background)
                }
            }
        }
    }

    private var scrollKey: String { "\(scope ?? "")|\(kind)|\(filter)|\(refine.sorted())|\(search)" }

    /// The context menu, shared by the table and the grid.
    private func itemMenu(_ ids: Set<String>) -> [ItemTable.MenuEntry] {
        let hasFiles = store.ssdConnected && !store.exportedFiles(ids).isEmpty
        let exportedCount = ids.filter { store.byID[$0]?.isExported == true }.count  // items, not files: a Live Photo is two files
        return [
            .init(title: String(localized: "Open in Photos"), enabled: true) { ids.forEach(store.openInPhotos) },
            .init(title: String(localized: "Copy Name"), enabled: true, key: .copyName) { copyNames(rows.filter { ids.contains($0.id) }.map(\.filename)) },
            .init(title: String(localized: "Back Up"), enabled: store.ssdConnected, key: .backUp) { startExport(ids.compactMap { store.byID[$0] }) },
            .init(title: String(localized: "Show \(exportedCount) in Finder (backup location)"),
                  enabled: hasFiles) { store.showInFinder(ids, rootName: destinationName(exportRoot.path)) },
            .init(title: String(localized: "Open Backup Copy"),
                  enabled: hasFiles) { store.openBackupCopies(ids, rootName: destinationName(exportRoot.path)) },
        ] + (store.hasRaw && hasReplaceable(ids.compactMap { store.byID[$0] }, byID: store.byID) ? [.init(title: String(localized: "Replace with JPEG…"), enabled: !store.replacing,
                                   action: { if explained(.replace) { store.planReplace(Array(ids)) } })] : []) + [
            .init(title: String(localized: "Delete \(ids.count) from Photos…"), enabled: true) { store.deleteFromPhotos(Array(ids)) },
        ] + trashMenu(ids)
    }

    /// The status and "more" filters moved out of the toolbar so it keeps seven controls at most.
    private var filterBar: some View {
        HStack(spacing: 10) {
            Picker("Status", selection: $filter) {
                // Symbols match the Status column (statusLook).
                Text("All Backup States").tag("all")
                Divider()
                Label("To Back Up", systemImage: "arrow.up.circle").tag("pending")
                Label("Backed Up", systemImage: "checkmark.circle.fill").tag("exported")
                Label("Only on Backup", systemImage: "externaldrive.fill").tag("deleted")
                if store.hasRaw { Label("JPEG Replaced", systemImage: "arrow.triangle.swap").tag("replaced") }
                Label("In Recently Deleted", systemImage: "trash").tag("recentlyDeleted")
                Label("Shared with You", systemImage: "person.2").tag("sharedWithYou")
            }.labelsHidden().fixedSize()
            filterMenu.fixedSize()
            if viewMode == .grid { GridSortMenu(order: $sortOrder).fixedSize() }
            Spacer()
            if viewMode == .grid { TileSizeSlider(size: $tileSize) }
        }
        .padding(.horizontal, 12).padding(.vertical, 8)
    }

    private var backUpButton: some View {
        let ready = pending(in: selectedItems), skipped = selectedItems.filter(\.isExported).count
        let title = selection.isEmpty ? String(localized: "Back Up")
            : ready.count == selection.count ? String(localized: "Back Up \(ready.count) Selected") : String(localized: "Back Up \(ready.count)")
        // Nothing selected: back up what the table shows, so the filters and search still mean something. Scanned on click, never per render (very large lists).
        return Button { startExport(selection.isEmpty ? backUpCandidates(rows, active: activeJobs) : ready) } label: {
            Label(title, systemImage: "arrow.up.circle.fill").labelStyle(.titleAndIcon)
        }
        .buttonStyle(.borderedProminent)
        .help(!store.ssdConnected ? String(localized: "Connect \(destinationName(exportRoot.path))")
              : skipped > 0 ? String(localized: "\(skipped) already backed up, skipped") : String(localized: "Back up to the backup location"))
        .disabled((!selection.isEmpty && ready.isEmpty) || !store.ssdConnected || store.syncing || store.verifying || store.replacing)
    }

    private var scanMenu: some View {
        Menu {
            Button("Scan Photos") { store.sync() }.disabled(!store.canScan)
            if immichConfigured(url: immichURL, keyStored: immichKeySet) {
                Button(store.immichSyncing ? "Updating Immich…" : "Update Immich") { store.updateImmich(explainer: $immichExplainer) }.disabled(store.immichSyncing || store.replacing)
            }
            Divider()
            Button("History…") { store.showActivity = true }
            Button("Statistics…") { store.showStatistics = true }
        } label: {
            if store.syncing { HStack(spacing: 6) { ProgressView().controlSize(.small); Text("Scanning…") } } else { Label("Scan", systemImage: "arrow.triangle.2.circlepath").labelStyle(.titleAndIcon) }
        }
        .help("Scan the Photos library, update Immich, or open History and Statistics")
    }

    private var checkMenu: some View {
        Menu {
            Button("Quick Check (size, name and date)") { store.verify(rehash: false) }
            Button("Full Check (rereads every file, ~1 hour)") { store.verify(rehash: true) }
        } label: {
            if store.verifying { HStack(spacing: 6) { ProgressView().controlSize(.small); Text("Checking…") } } else { Label("Check", systemImage: "checkmark.shield").labelStyle(.titleAndIcon) }
        }
        .disabled(store.verifying || store.syncing || store.exporting || !store.ssdConnected)
        .help(store.ssdConnected ? String(localized: "Compare the backup location with Photos: every video is there and identical") : String(localized: "Connect \(destinationName(exportRoot.path))"))
    }

    /// What the table shows, for the footer: count and size, plus the selection.
    private var footerInfo: String {
        let sel = selectedItems
        let base = selectedDrive.map { String(localized: "\($0.results.count) files · \(bytes($0.results.reduce(0) { $0 + $1.size }))") }
            ?? String(localized: "\(rows.count) items · \(bytes(rowsBytes))")
        return sel.isEmpty ? base : base + " " + String(localized: "· \(sel.count) selected (\(bytes(sel.reduce(0) { $0 + $1.totalSize })))")
    }

    /// Items that can still be exported (not exported, still in Photos, not already queued).
    private func pending(in items: [Item]) -> [Item] {
        let active = activeJobs
        return items.filter { !$0.isExported && $0.inLibrary != false && !$0.isUnavailable && active[$0.id] == nil }
    }

    /// Only what applies to the selection: items deleted from Photos (SSD trash, restore) or never exported (remove from list).
    private func trashMenu(_ ids: Set<String>) -> [ItemTable.MenuEntry] {
        let sel = ids.compactMap { store.byID[$0] }
        let trash = sel.filter(\.canTrash), trashed = sel.filter { $0.trashedAt != nil }, forget = sel.filter(\.canForget)
        var menu: [ItemTable.MenuEntry] = []
        if !trash.isEmpty {
            menu.append(.init(title: String(localized: "Move \(trash.count) to Backup Trash…"), enabled: store.ssdConnected) {
                if confirm(String(localized: "Move \(trash.count) to the Backup Trash?"),
                           String(localized: "They're no longer in Photos, so the copy on the backup location is the only one left. The files go to the Backup Trash and are deleted for good in \(ssdTrashDays) days. Until then you can restore them."),
                           String(localized: "Move to Trash")) { store.trashOnSSD(trash.map(\.uuid)) }
            })
        }
        if !trashed.isEmpty {
            menu.append(.init(title: String(localized: "Restore \(trashed.count) from Backup Trash"), enabled: store.ssdConnected) {
                store.restoreFromTrash(trashed.map(\.uuid))
            })
        }
        if !forget.isEmpty {
            menu.append(.init(title: String(localized: "Remove \(forget.count) from the List…"), enabled: true) {
                if confirm(String(localized: "Remove \(forget.count) from the list?"),
                           String(localized: "They were never backed up and are no longer in Photos: nothing of them is left. If one comes back to Photos, the next scan adds it again."),
                           String(localized: "Remove")) { store.forget(forget.map(\.uuid)) }
            })
        }
        return menu
    }

    /// Pending items are queued; exported ones missing their RAW or Live Photo video are exported again, complete.
    private func startExport(_ items: [Item]) {
        let incomplete = items.filter { $0.missingCompanion != nil && $0.shared != true }
        let pending = items.filter { !$0.isExported && $0.inLibrary != false && !$0.isUnavailable }
        // Replace, sync and check all write the DB: never two writers. A running export may still queue more.
        if store.replacing || store.syncing || store.verifying || (!incomplete.isEmpty && store.exporting) {
            notice = String(localized: "Wait until the current backup, scan or check finishes, then try again.")
            return
        }
        if !incomplete.isEmpty {
            store.reexport(paths: Set(incomplete.compactMap(\.exportedPath)), alsoExport: Set(pending.map(\.uuid)))
        } else if !pending.isEmpty {
            store.export(pending)
        } else {
            notice = String(localized: "Already backed up, complete: nothing to do.")
            return
        }
        showQueue = true
    }
}

/// One name per line, as plain text.
func copyNames(_ names: [String]) {
    NSPasteboard.general.clearContents()
    NSPasteboard.general.setString(names.joined(separator: "\n"), forType: .string)
}
