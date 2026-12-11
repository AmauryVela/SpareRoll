import AppKit
import SwiftUI

/// AppKit table. SwiftUI's `Table` keeps state per row: switching between 0 and a very large number of rows froze the app for seconds
/// (measured with a very large library). NSTableView only builds the rows on screen, so any number of rows is instant.
struct ItemTable: NSViewRepresentable {
    /// `key`: the entry also answers a table key (Return = Back Up, ⌘C = Copy Name) on the selection.
    struct MenuEntry {
        enum Key { case backUp, copyName }
        let title: String; let enabled: Bool; var key: Key? = nil; let action: () -> Void
    }

    let rows: [Item]
    let rowsVersion: Int            // bumped by ContentView on every new `rows`, so we only reload when they change
    let scrollKey: String           // section/filters: back to the top when it changes
    let liveJobs: [String: Job]     // queued/exporting jobs by uuid, shown in Estado instead of the DB status
    @Binding var selection: Set<String>
    @Binding var sortOrder: [KeyPathComparator<Item>]
    let open: (Set<String>) -> Void
    let menu: (Set<String>) -> [MenuEntry]

    private static let columns: [(id: String, title: String, width: CGFloat, sortKey: String?)] = [
        ("filename", String(localized: "File"), 220, "filename"), ("size", String(localized: "Size"), 90, "size"),
        ("date", String(localized: "Date"), 105, "date"), ("type", String(localized: "Type"), 90, nil),
        ("duration", String(localized: "Duration"), 65, nil), ("icloud", "iCloud", 45, nil),
        ("status", String(localized: "Status"), 230, "status"), ("exported", String(localized: "Backed Up"), 125, "exported"),
    ]
    /// Columns the user can hide: off by default on a new install (the table reads File, Size, Date, Type, Status).
    static let optionalColumns = ["duration", "icloud", "exported"]
    static let hiddenColumnsKey = "hiddenColumns"  // comma-separated column ids
    @AppStorage(hiddenColumnsKey) private var hiddenColumns = ""

    /// Call once at launch. A table that already saved its columns belongs to an existing user: keep every column showing.
    static func seedHiddenColumns(_ defaults: UserDefaults = .standard) {
        guard defaults.object(forKey: hiddenColumnsKey) == nil else { return }
        let hadTable = defaults.object(forKey: "NSTableView Columns v3 ItemTable") != nil
        defaults.set(hadTable ? "" : optionalColumns.joined(separator: ","), forKey: hiddenColumnsKey)
    }

    static func columnTitle(_ id: String) -> String { columns.first { $0.id == id }?.title ?? id }

    // Looked up once: cells are drawn constantly while scrolling.
    private static let yesText = String(localized: "Yes")
    static let queuedText = String(localized: "Waiting")
    private static let savingText = String(localized: "Saving…"), retryingText = String(localized: "Retrying…")
    private static let exportingText = String(localized: "Backing up…")

    static func status(_ job: Job) -> String {
        switch job.state {
        case .downloading: job.progress > 0 ? String(localized: "Backing up \(Int(job.progress * 100))%") : exportingText
        case .saving: savingText
        case .retrying: retryingText
        default: queuedText
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSScrollView {
        let table = KeyTable()
        table.setAccessibilityLabel(String(localized: "Photos and videos"))
        table.style = .inset
        table.usesAlternatingRowBackgroundColors = true
        table.allowsMultipleSelection = true
        table.rowHeight = NameCell.side + 12  // room for the file-name thumbnail
        for c in Self.columns {
            let col = NSTableColumn(identifier: .init(c.id))
            col.title = c.title
            col.width = c.width
            col.minWidth = 40
            if let key = c.sortKey { col.sortDescriptorPrototype = NSSortDescriptor(key: key, ascending: key == "filename") }
            table.addTableColumn(col)
        }
        let coordinator = context.coordinator
        table.autosaveName = "ItemTable"  // remembers column widths and order
        table.autosaveTableColumns = true
        table.headerView?.menu = NSMenu()  // right-click a header: show or hide columns
        table.headerView?.menu?.delegate = coordinator
        table.headerView?.menu?.autoenablesItems = false
        table.sortDescriptors = sortOrder.compactMap(descriptor)
        table.dataSource = coordinator
        table.delegate = coordinator
        table.target = coordinator
        table.doubleAction = #selector(Coordinator.doubleClick)
        let menu = NSMenu()
        menu.delegate = coordinator
        menu.autoenablesItems = false
        table.menu = menu
        table.coordinator = coordinator
        coordinator.table = table

        let scroll = NSScrollView()
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        let c = context.coordinator
        c.parent = self
        guard let table = c.table else { return }
        c.updating = true
        defer { c.updating = false }
        let hidden = Set(hiddenColumns.split(separator: ",").map(String.init))
        for col in table.tableColumns where col.isHidden != hidden.contains(col.identifier.rawValue) {
            col.isHidden.toggle()
        }

        // Progress is read here, not in ContentView: each tick re-runs only this update, not the whole window's body.
        // Queued jobs all say "Queued", so only the few in progress are diffed (diffing many statuses per tick was slow).
        let liveStatus = liveJobs.compactMapValues { $0.state == .queued ? nil : Self.status($0) }
        c.liveJobs = liveJobs
        if c.rowsVersion != rowsVersion {
            c.rowsVersion = rowsVersion
            c.rows = rows
            c.index = Dictionary(rows.enumerated().map { ($1.id, $0) }, uniquingKeysWith: { a, _ in a })
            c.liveStatus = liveStatus
            table.reloadData()
            if c.scrollKey != scrollKey { c.scrollKey = scrollKey; table.scrollRowToVisible(0) }
        } else if c.liveStatus != liveStatus {
            // Only the Estado cells of jobs that changed (progress ticks often).
            let changed = Set(c.liveStatus.keys).union(liveStatus.keys).filter { c.liveStatus[$0] != liveStatus[$0] }
            c.liveStatus = liveStatus
            let rowsToReload = IndexSet(changed.compactMap { c.index[$0] })
            if let col = table.tableColumns.firstIndex(where: { $0.identifier.rawValue == "status" }), !rowsToReload.isEmpty {
                table.reloadData(forRowIndexes: rowsToReload, columnIndexes: [col])
            }
        }
        let wanted = IndexSet(selection.compactMap { c.index[$0] })
        if table.selectedRowIndexes != wanted { table.selectRowIndexes(wanted, byExtendingSelection: false) }
        let sort = sortOrder.compactMap(descriptor)
        if table.sortDescriptors != sort { table.sortDescriptors = sort }
    }

    final class Coordinator: NSObject, NSTableViewDataSource, NSTableViewDelegate, NSMenuDelegate {
        var parent: ItemTable
        weak var table: NSTableView?
        var rows: [Item] = []
        var index: [String: Int] = [:]
        var liveJobs: [String: Job] = [:]
        var liveStatus: [String: String] = [:]  // jobs in progress only
        var rowsVersion = -1
        var scrollKey = ""
        var updating = false  // true while we push SwiftUI state into the table, so its callbacks don't echo it back
        let thumbs = ThumbnailLoader()
        private var thumbScale: CGFloat = 0

        init(_ parent: ItemTable) { self.parent = parent }

        func numberOfRows(in tableView: NSTableView) -> Int { rows.count }

        func tableView(_ tableView: NSTableView, viewFor column: NSTableColumn?, row: Int) -> NSView? {
            guard let id = column?.identifier, row < rows.count else { return nil }
            let cell = tableView.makeView(withIdentifier: id, owner: nil) as? NSTableCellView ?? makeCell(id)
            let item = rows[row]
            let field = cell.textField!
            switch id.rawValue {
            case "filename":
                field.stringValue = item.filename
                showThumbnail(item, in: cell as! NameCell, scale: tableView.window?.backingScaleFactor ?? 2)
            case "size": field.stringValue = sizeText(item.totalSize)
            case "date": field.stringValue = dateLabel(item.dateText)
            case "type": field.stringValue = itemTypeLabel(item)
            case "duration":
                field.stringValue = item.durationSeconds.map { Duration.seconds($0).formatted(.time(pattern: .minuteSecond)) } ?? ""
            case "icloud": field.stringValue = item.inIcloud == true ? ItemTable.yesText : ""
            case "status":
                let look = statusLook(item, job: liveJobs[item.id])
                field.stringValue = look.text
                cell.imageView?.image = NSImage(systemSymbolName: look.symbol, accessibilityDescription: nil)
                cell.imageView?.contentTintColor = look.tint
            case "exported": field.stringValue = item.exportedAtText
            default: field.stringValue = ""
            }
            return cell
        }

        /// Visible rows only; a picture that is not on this Mac keeps the glyph (the loader never downloads).
        private func showThumbnail(_ item: Item, in cell: NameCell, scale: CGFloat) {
            if thumbScale != scale { thumbScale = scale; thumbs.setSize(NameCell.side, scale: scale) }
            cell.request?.cancel()
            cell.request = nil
            cell.uuid = item.uuid
            cell.glyph.image = NSImage(systemSymbolName: item.isVideo ? "video" : "photo", accessibilityDescription: nil)
            cell.setPicture(thumbs.cached(item.uuid))
            guard hasPictureInPhotos(item), thumbs.cached(item.uuid) == nil else { return }
            cell.request = thumbs.load(item.uuid) { [weak cell] image in
                if cell?.uuid == item.uuid { cell?.setPicture(image) }
            }
        }

        private func makeCell(_ id: NSUserInterfaceItemIdentifier) -> NSTableCellView {
            let cell = id.rawValue == "filename" ? NameCell() : NSTableCellView()
            cell.identifier = id
            let field = NSTextField(labelWithString: "")
            field.font = .monospacedDigitSystemFont(ofSize: NSFont.systemFontSize, weight: .regular)
            field.lineBreakMode = id.rawValue == "filename" ? .byTruncatingMiddle : .byTruncatingTail
            field.translatesAutoresizingMaskIntoConstraints = false
            cell.addSubview(field)
            cell.textField = field
            var leading = field.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 2)
            if id.rawValue == "status" {
                // Decorative: the word next to it says the same, so VoiceOver skips the symbol.
                let icon = NSImageView()
                icon.setAccessibilityElement(false)
                icon.translatesAutoresizingMaskIntoConstraints = false
                cell.addSubview(icon)
                cell.imageView = icon
                NSLayoutConstraint.activate([
                    icon.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 2),
                    icon.widthAnchor.constraint(equalToConstant: 16),
                    icon.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
                ])
                leading = field.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 4)
            }
            if let name = cell as? NameCell { leading = name.install(field) }
            NSLayoutConstraint.activate([
                leading,
                field.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -2),
                field.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
            ])
            return cell
        }

        func tableViewSelectionDidChange(_ notification: Notification) {
            guard !updating, let table else { return }
            parent.selection = Set(table.selectedRowIndexes.map { rows[$0].id })
        }

        func tableView(_ tableView: NSTableView, sortDescriptorsDidChange oldDescriptors: [NSSortDescriptor]) {
            guard !updating, let first = tableView.sortDescriptors.first, let c = comparator(first) else { return }
            parent.sortOrder = [c]
        }

        @objc func doubleClick() {
            guard let table, table.clickedRow >= 0, table.clickedRow < rows.count else { return }
            parent.open([rows[table.clickedRow].id])
        }

        /// The context menu and the VoiceOver actions act on the selection if the row is in it, else on that row only (Finder's rule).
        func entries(forRow row: Int) -> [MenuEntry] {
            guard let table, rows.indices.contains(row) else { return [] }
            return parent.menu(table.selectedRowIndexes.contains(row) ? Set(table.selectedRowIndexes.map { rows[$0].id }) : [rows[row].id])
        }

        func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
            let id = NSUserInterfaceItemIdentifier("row")
            let view = tableView.makeView(withIdentifier: id, owner: nil) as? ActionRow ?? ActionRow()
            view.identifier = id
            view.coordinator = self
            return view
        }

        /// A table key on the selection: runs the menu entry that owns it, if it is enabled.
        func run(_ key: MenuEntry.Key) {
            guard let table, let first = table.selectedRowIndexes.first else { return }
            if let entry = entries(forRow: first).first(where: { $0.key == key }), entry.enabled { entry.action() }
        }

        func menuNeedsUpdate(_ menu: NSMenu) {
            menu.removeAllItems()
            guard let table else { return }
            if menu === table.headerView?.menu {
                for col in table.tableColumns where ItemTable.optionalColumns.contains(col.identifier.rawValue) {
                    let mi = NSMenuItem(title: col.title, action: #selector(toggleColumn(_:)), keyEquivalent: "")
                    mi.target = self
                    mi.state = col.isHidden ? .off : .on
                    mi.representedObject = col.identifier.rawValue
                    menu.addItem(mi)
                }
                return
            }
            for entry in entries(forRow: table.clickedRow) {
                let mi = NSMenuItem(title: entry.title, action: #selector(runMenu(_:)), keyEquivalent: "")
                mi.target = self
                mi.isEnabled = entry.enabled
                mi.representedObject = entry.action
                menu.addItem(mi)
            }
        }

        @objc func toggleColumn(_ sender: NSMenuItem) {
            if let id = sender.representedObject as? String { toggleTableColumn(id) }
        }

        @objc func runMenu(_ sender: NSMenuItem) { (sender.representedObject as? () -> Void)?() }
    }
}

/// File-name cell: a small square picture (cropped, rounded) left of the name. The glyph shows until the picture arrives.
private final class NameCell: NSTableCellView {
    static let side: CGFloat = 36
    var uuid = ""
    var request: ThumbnailLoader.Request?
    let glyph = NSImageView()
    private let picture = NSView()

    override func prepareForReuse() {
        super.prepareForReuse()
        request?.cancel()
        request = nil
        uuid = ""
    }

    func setPicture(_ image: NSImage?) {
        picture.layer?.contents = image
        glyph.isHidden = image != nil
    }

    /// Adds the picture and glyph; returns the constraint that puts the name after them.
    func install(_ field: NSTextField) -> NSLayoutConstraint {
        picture.wantsLayer = true
        picture.layer?.contentsGravity = .resizeAspectFill
        picture.layer?.masksToBounds = true
        picture.layer?.cornerRadius = 4
        picture.layer?.backgroundColor = NSColor.unemphasizedSelectedContentBackgroundColor.cgColor
        glyph.contentTintColor = .secondaryLabelColor
        for v in [picture, glyph] as [NSView] {  // decorative: the name beside it says it all
            v.setAccessibilityElement(false)
            v.translatesAutoresizingMaskIntoConstraints = false
            addSubview(v)
        }
        imageView = glyph
        NSLayoutConstraint.activate([
            picture.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 2),
            picture.widthAnchor.constraint(equalToConstant: Self.side), picture.heightAnchor.constraint(equalToConstant: Self.side),
            picture.centerYAnchor.constraint(equalTo: centerYAnchor),
            glyph.centerXAnchor.constraint(equalTo: picture.centerXAnchor), glyph.centerYAnchor.constraint(equalTo: picture.centerYAnchor),
        ])
        return field.leadingAnchor.constraint(equalTo: picture.trailingAnchor, constant: 6)
    }
}

private final class KeyTable: NSTableView {
    weak var coordinator: ItemTable.Coordinator?
    override func keyDown(with event: NSEvent) {
        if event.keyCode == 36 || event.keyCode == 76 { coordinator?.run(.backUp) } else { super.keyDown(with: event) }
    }
    @objc func copy(_ sender: Any?) { coordinator?.run(.copyName) }
}

/// Exposes the row's context-menu actions to VoiceOver (Actions rotor). Built on request: a huge list never pays for it.
private final class ActionRow: NSTableRowView {
    weak var coordinator: ItemTable.Coordinator?
    override func accessibilityCustomActions() -> [NSAccessibilityCustomAction]? {
        guard let table = superview as? NSTableView else { return nil }
        return coordinator?.entries(forRow: table.row(for: self)).filter(\.enabled).map { entry in
            NSAccessibilityCustomAction(name: entry.title) { entry.action(); return true }
        }
    }
}

/// What the Status column shows. The symbol's shape and tint go with the word, so state is never color alone;
/// the word stays in the label color for contrast.
struct StatusLook: Equatable {
    let symbol: String, tint: NSColor, text: String
}

let backedUpSymbol = "checkmark.circle.fill"

func statusLook(_ item: Item, job: Job?) -> StatusLook {
    if let job {
        let waiting = job.state == .queued
        return StatusLook(symbol: waiting ? "clock" : "arrow.triangle.2.circlepath", tint: waiting ? .secondaryLabelColor : .systemBlue, text: ItemTable.status(job))
    }
    let (symbol, tint): (String, NSColor) =
        if item.trashedAt != nil { ("trash", .secondaryLabelColor) }
        else if item.replacedBy != nil { ("arrow.triangle.swap", .systemTeal) }
        else if item.isExported {
            if item.inLibrary == false { ("externaldrive.fill", .systemPurple) }
            else if item.missingCompanion != nil { ("exclamationmark.triangle.fill", .systemOrange) }
            else { (backedUpSymbol, .systemGreen) }
        }
        else if item.trashedInPhotos == true { ("trash", .secondaryLabelColor) }
        else if item.sharedWithYou == true { ("person.2", .secondaryLabelColor) }
        else if item.inLibrary == false { ("exclamationmark.triangle.fill", .systemOrange) }
        else { (item.hidden == true ? "eye.slash" : "arrow.up.circle", .secondaryLabelColor) }
    return StatusLook(symbol: symbol, tint: tint, text: item.statusText)
}

/// Column sort key ↔ the comparators `sortRows` understands.
func comparator(_ d: NSSortDescriptor) -> KeyPathComparator<Item>? {
    let order: SortOrder = d.ascending ? .forward : .reverse
    switch d.key {
    case "filename": return KeyPathComparator(\Item.filename, order: order)
    case "size": return KeyPathComparator(\Item.totalSize, order: order)
    case "date": return KeyPathComparator(\Item.dateText, order: order)
    case "status": return KeyPathComparator(\Item.statusText, order: order)
    case "exported": return KeyPathComparator(\Item.exportedAtText, order: order)
    default: return nil
    }
}

func descriptor(_ c: KeyPathComparator<Item>) -> NSSortDescriptor? {
    let keys: [PartialKeyPath<Item>: String] = [\Item.filename: "filename", \Item.totalSize: "size", \Item.dateText: "date",
                                                \Item.statusText: "status", \Item.exportedAtText: "exported"]
    return keys[c.keyPath].map { NSSortDescriptor(key: $0, ascending: c.order == .forward) }
}

/// Hides or shows an optional column; the table, its header menu and the View menu all read this one setting.
func toggleTableColumn(_ id: String, _ defaults: UserDefaults = .standard) {
    var ids = Set((defaults.string(forKey: ItemTable.hiddenColumnsKey) ?? "").split(separator: ",").map(String.init))
    if !ids.insert(id).inserted { ids.remove(id) }
    defaults.set(ids.sorted().joined(separator: ","), forKey: ItemTable.hiddenColumnsKey)
}

private let photoText = String(localized: "Photo"), videoText = String(localized: "Video"), liveText = String(localized: "Live Photo")
private let rawJPEGText = String(localized: "RAW + JPEG"), screenshotText = String(localized: "Screenshot")

/// Type column: the most specific kind wins (a RAW + JPEG pair that is also a screenshot reads RAW + JPEG).
func itemTypeLabel(_ item: Item) -> String {
    if item.isVideo { return videoText }
    let kinds = item.kinds ?? []
    if kinds.contains("raw_jpeg") { return rawJPEGText }
    if kinds.contains("live_photo") { return liveText }
    if item.screenshot == true || kinds.contains("screenshot") { return screenshotText }
    return photoText
}

private var dateFormatters: [String: DateFormatter] = [:]  // main thread only (cells draw there)

/// "2026-09-18" to "Sep 18, 2026" / "18 sept 2026" in the given language. Sorting keeps using the ISO text.
func dateLabel(_ iso: String, locale: Locale = .current) -> String {
    var cal = Calendar(identifier: .gregorian)  // not the user's calendar: the DB date is Gregorian
    cal.timeZone = TimeZone(identifier: "UTC")!
    let f = dateFormatters[locale.identifier] ?? {
        let f = DateFormatter()
        f.locale = locale; f.calendar = cal; f.timeZone = cal.timeZone
        f.setLocalizedDateFormatFromTemplate("yMMMd")
        dateFormatters[locale.identifier] = f
        return f
    }()
    let parsed = iso.split(separator: "-").compactMap { Int($0) }
    guard parsed.count == 3, let date = cal.date(from: DateComponents(year: parsed[0], month: parsed[1], day: parsed[2])) else { return iso }
    return f.string(from: date)
}
