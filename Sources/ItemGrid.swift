import AppKit
import SwiftUI

/// AppKit thumbnail grid, built like `ItemTable` for the same reason: only the tiles on screen exist, so very large lists are instant.
/// Square tiles of one fixed size, so tile N sits at row N / columns with no layout pass.
struct ItemGrid: NSViewRepresentable {
    let rows: [Item]
    let rowsVersion: Int
    let scrollKey: String
    let liveJobs: [String: Job]
    let tileSize: TileSize
    let destination: DestinationIcon
    @Binding var selection: Set<String>
    let open: (Set<String>) -> Void
    let menu: (Set<String>) -> [ItemTable.MenuEntry]

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSScrollView {
        let grid = KeyGrid()
        let layout = NSCollectionViewFlowLayout()
        layout.minimumInteritemSpacing = 8
        layout.minimumLineSpacing = 8
        layout.sectionInset = NSEdgeInsets(top: 12, left: 12, bottom: 12, right: 12)
        grid.collectionViewLayout = layout
        grid.isSelectable = true
        grid.allowsMultipleSelection = true
        grid.backgroundColors = [.clear]
        grid.setAccessibilityLabel(String(localized: "Photos and videos"))
        grid.register(TileItem.self, forItemWithIdentifier: TileItem.id)
        let c = context.coordinator
        grid.dataSource = c
        grid.delegate = c
        grid.prefetchDataSource = c
        grid.coordinator = c
        c.grid = grid

        let scroll = NSScrollView()
        scroll.documentView = grid
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        let c = context.coordinator
        c.parent = self
        guard let grid = c.grid else { return }
        c.updating = true
        defer { c.updating = false }

        // Same diffing as the table: only the few jobs in progress are compared per tick.
        let liveStatus = liveJobs.compactMapValues { $0.state == .queued ? nil : ItemTable.status($0) }
        c.liveJobs = liveJobs
        let destinationChanged = c.destination != destination
        c.destination = destination
        let resized = c.tileSize != tileSize
        if resized { c.setSize(tileSize) }
        if c.rowsVersion != rowsVersion || resized || destinationChanged {
            // Keep the top row in view when only the size changed.
            let top = resized && c.rowsVersion == rowsVersion ? grid.indexPathsForVisibleItems().min() : nil
            c.rowsVersion = rowsVersion
            c.rows = rows
            c.index = Dictionary(rows.enumerated().map { ($1.id, $0) }, uniquingKeysWith: { a, _ in a })
            c.liveStatus = liveStatus
            grid.reloadData()
            if let top { grid.scrollToItems(at: [top], scrollPosition: .top) }
            if c.scrollKey != scrollKey {
                c.scrollKey = scrollKey
                scroll.contentView.scroll(to: .zero)
                scroll.reflectScrolledClipView(scroll.contentView)
            }
        } else if c.liveStatus != liveStatus {
            let changed = Set(c.liveStatus.keys).union(liveStatus.keys).filter { c.liveStatus[$0] != liveStatus[$0] }
            c.liveStatus = liveStatus
            for id in changed {
                if let row = c.index[id], let tile = grid.item(at: IndexPath(item: row, section: 0)) as? TileItem { c.configure(tile, row: row) }
            }
        }
        let wanted = Set(selection.compactMap { c.index[$0] }.map { IndexPath(item: $0, section: 0) })
        if grid.selectionIndexPaths != wanted { grid.selectionIndexPaths = wanted }
    }

    final class Coordinator: NSObject, NSCollectionViewDataSource, NSCollectionViewDelegate, NSCollectionViewPrefetching {
        var parent: ItemGrid
        weak var grid: KeyGrid?
        var rows: [Item] = []
        var index: [String: Int] = [:]
        var liveJobs: [String: Job] = [:]
        var liveStatus: [String: String] = [:]
        var destination = DestinationIcon.disk
        var rowsVersion = -1
        var scrollKey = ""
        var tileSize: TileSize?
        var updating = false  // true while we push SwiftUI state into the grid, so its callbacks don't echo it back
        let thumbs = ThumbnailLoader()

        init(_ parent: ItemGrid) { self.parent = parent }

        func setSize(_ size: TileSize) {
            tileSize = size
            (grid?.collectionViewLayout as? NSCollectionViewFlowLayout)?.itemSize = NSSize(width: size.rawValue, height: size.rawValue)
            thumbs.setSize(CGFloat(size.rawValue), scale: grid?.window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2)
        }

        func collectionView(_ collectionView: NSCollectionView, numberOfItemsInSection section: Int) -> Int { rows.count }

        func collectionView(_ collectionView: NSCollectionView, itemForRepresentedObjectAt indexPath: IndexPath) -> NSCollectionViewItem {
            let tile = collectionView.makeItem(withIdentifier: TileItem.id, for: indexPath) as! TileItem
            configure(tile, row: indexPath.item)
            return tile
        }

        func configure(_ tile: TileItem, row: Int) {
            guard rows.indices.contains(row) else { return }
            let item = rows[row]
            let look = statusLook(item, job: liveJobs[item.id])
            tile.row = row
            tile.coordinator = self
            tile.show(item, look: look, destination: destination, side: CGFloat(tileSize?.rawValue ?? 120), picture: thumbs.cached(item.uuid))
            guard hasPictureInPhotos(item), thumbs.cached(item.uuid) == nil else { return }
            tile.request?.cancel()
            tile.request = thumbs.load(item.uuid) { [weak tile] image in
                if tile?.uuid == item.uuid { tile?.tileView.setPicture(image) }
            }
        }

        func collectionView(_ collectionView: NSCollectionView, prefetchItemsAt indexPaths: [IndexPath]) {
            thumbs.prefetch(indexPaths.compactMap { rows.indices.contains($0.item) ? rows[$0.item] : nil }.filter(hasPictureInPhotos).map(\.uuid))
        }

        func collectionView(_ collectionView: NSCollectionView, cancelPrefetchingForItemsAt indexPaths: [IndexPath]) {
            thumbs.stopPrefetch(indexPaths.compactMap { rows.indices.contains($0.item) ? rows[$0.item].uuid : nil })
        }

        func collectionView(_ collectionView: NSCollectionView, didSelectItemsAt indexPaths: Set<IndexPath>) { push() }
        func collectionView(_ collectionView: NSCollectionView, didDeselectItemsAt indexPaths: Set<IndexPath>) { push() }

        private func push() {
            guard !updating, let grid else { return }
            parent.selection = Set(grid.selectionIndexPaths.compactMap { rows.indices.contains($0.item) ? rows[$0.item].id : nil })
        }

        /// The context menu and the VoiceOver actions act on the selection if the tile is in it, else on that tile only (Finder's rule).
        func entries(forRow row: Int) -> [ItemTable.MenuEntry] {
            guard let grid, rows.indices.contains(row) else { return [] }
            let at = IndexPath(item: row, section: 0)
            return parent.menu(grid.selectionIndexPaths.contains(at) ? Set(grid.selectionIndexPaths.map { rows[$0.item].id }) : [rows[row].id])
        }

        func run(_ key: ItemTable.MenuEntry.Key) {
            guard let grid, let first = grid.selectionIndexPaths.min() else { return }
            if let entry = entries(forRow: first.item).first(where: { $0.key == key }), entry.enabled { entry.action() }
        }

        func openTile(at row: Int) {
            if rows.indices.contains(row) { parent.open([rows[row].id]) }
        }

        @objc func runMenu(_ sender: NSMenuItem) { (sender.representedObject as? () -> Void)?() }
    }
}

final class KeyGrid: NSCollectionView {
    weak var coordinator: ItemGrid.Coordinator?

    private func row(for event: NSEvent) -> Int? { indexPathForItem(at: convert(event.locationInWindow, from: nil))?.item }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 36 || event.keyCode == 76 { coordinator?.run(.backUp) } else { super.keyDown(with: event) }
    }

    override func mouseDown(with event: NSEvent) {
        super.mouseDown(with: event)
        if event.clickCount == 2, let row = row(for: event) { coordinator?.openTile(at: row) }
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        guard let coordinator, let row = row(for: event) else { return nil }
        let menu = NSMenu()
        menu.autoenablesItems = false
        for entry in coordinator.entries(forRow: row) {
            let mi = NSMenuItem(title: entry.title, action: #selector(ItemGrid.Coordinator.runMenu(_:)), keyEquivalent: "")
            mi.target = coordinator
            mi.isEnabled = entry.enabled
            mi.representedObject = entry.action
            menu.addItem(mi)
        }
        return menu
    }

    @objc func copy(_ sender: Any?) { coordinator?.run(.copyName) }
}

final class TileItem: NSCollectionViewItem {
    static let id = NSUserInterfaceItemIdentifier("tile")
    var tileView: TileView { view as! TileView }
    var uuid = "", row = 0
    weak var coordinator: ItemGrid.Coordinator?
    var request: ThumbnailLoader.Request?

    override func loadView() { view = TileView() }

    override var isSelected: Bool { didSet { tileView.setSelected(isSelected) } }

    override func prepareForReuse() {
        super.prepareForReuse()
        request?.cancel()
        request = nil
        uuid = ""
    }

    func show(_ item: Item, look: StatusLook, destination: DestinationIcon, side: CGFloat, picture: NSImage?) {
        uuid = item.uuid
        tileView.show(item, look: look, destination: destination, side: side, picture: picture)
        tileView.setSelected(isSelected)
        tileView.actions = { [weak self] in
            guard let self, let c = coordinator else { return [] }
            return c.entries(forRow: row).filter(\.enabled).map { e in NSAccessibilityCustomAction(name: e.title) { e.action(); return true } }
        }
    }
}

/// A dark round badge, readable over any picture.
private final class Disc: NSView {
    let icon = NSImageView()
    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        icon.setAccessibilityElement(false)
        addSubview(icon)
    }
    required init?(coder: NSCoder) { fatalError() }

    func set(symbol: String, tint: NSColor, background: NSColor? = nil) {
        set(image: NSImage(systemSymbolName: symbol, accessibilityDescription: nil), tint: tint, background: background)
    }

    func set(image: NSImage?, tint: NSColor?, background: NSColor? = nil) {
        icon.image = image
        icon.contentTintColor = tint
        let contrast = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
        layer?.backgroundColor = (background ?? NSColor.black.withAlphaComponent(contrast ? 0.85 : 0.65)).cgColor
        layer?.borderWidth = contrast && background == nil ? 1 : 0
        layer?.borderColor = NSColor.white.cgColor
    }

    override func layout() {
        super.layout()
        layer?.cornerRadius = bounds.height / 2
        icon.symbolConfiguration = .init(pointSize: bounds.height * 0.55, weight: .semibold)
        icon.frame = bounds
    }
}

/// The picture, the kind badge (video time, RAW, Live), the status badge and the selection check.
final class TileView: NSView {
    private let picture = NSView(), glyph = NSImageView(), name = NSTextField(labelWithString: "")
    private let status = Disc(), check = Disc(), live = Disc()
    private let pill = NSView(), pillIcon = NSImageView(), pillText = NSTextField(labelWithString: "")
    private var badge = TileBadge.none
    var actions: () -> [NSAccessibilityCustomAction] = { [] }
    private var selected = false

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.cornerRadius = 6
        picture.wantsLayer = true
        picture.layer?.contentsGravity = .resizeAspectFill  // square tile, picture cropped to fill
        picture.layer?.masksToBounds = true
        picture.layer?.cornerRadius = 6
        glyph.contentTintColor = .secondaryLabelColor
        name.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        name.textColor = .secondaryLabelColor
        name.alignment = .center
        name.lineBreakMode = .byTruncatingMiddle
        pill.wantsLayer = true
        pillText.font = .systemFont(ofSize: 11, weight: .bold)
        pillText.textColor = .white
        pillIcon.contentTintColor = .white
        pill.addSubview(pillIcon)
        pill.addSubview(pillText)
        for v in [picture, glyph, name, pill, live, status, check] as [NSView] { addSubview(v) }
        for v in [glyph, name, pill, live, status, check] as [NSView] { v.setAccessibilityElement(false) }
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
    }
    required init?(coder: NSCoder) { fatalError() }

    func show(_ item: Item, look: StatusLook, destination: DestinationIcon, side: CGFloat, picture image: NSImage?) {
        setPicture(image)
        picture.layer?.backgroundColor = NSColor.unemphasizedSelectedContentBackgroundColor.cgColor
        glyph.image = NSImage(systemSymbolName: item.isVideo ? "video" : "photo", accessibilityDescription: nil)
        name.stringValue = item.filename
        // The secondary label color is dark in light mode: unreadable on the black badge.
        // Backed Up shows the backup location's icon (as in the footer), not a check that looks like the selection check.
        if look.symbol == backedUpSymbol { status.set(image: destinationBadgeImage(destination), tint: nil) }
        else { status.set(symbol: look.symbol, tint: look.tint == .secondaryLabelColor ? .white : look.tint) }
        check.set(symbol: "checkmark", tint: .white, background: .controlAccentColor)
        badge = tileBadge(item)
        live.isHidden = badge != .live
        live.set(symbol: "livephoto", tint: .white)
        pill.layer?.backgroundColor = NSColor.black.withAlphaComponent(0.65).cgColor
        switch badge {
        case .video(let t): pillText.stringValue = t; pillIcon.image = NSImage(systemSymbolName: "video.fill", accessibilityDescription: nil)
        case .raw: pillText.stringValue = "RAW"; pillIcon.image = nil
        case .rawJPEG: pillText.stringValue = "RAW+J"; pillIcon.image = nil
        default: pillText.stringValue = ""; pillIcon.image = nil
        }
        pill.isHidden = !(badge.isPill)
        toolTip = tileTooltip(item, status: look.text)
        setAccessibilityLabel(tileLabel(item, status: look.text))
        placeholderNeeded = image == nil
        updatePlaceholder(showsName: side >= 100)
        needsLayout = true
    }

    private var placeholderNeeded = true
    private func updatePlaceholder(showsName: Bool) {
        glyph.isHidden = !placeholderNeeded
        name.isHidden = !placeholderNeeded || !showsName
    }

    func setPicture(_ image: NSImage?) {
        picture.layer?.contents = image
        placeholderNeeded = image == nil
        updatePlaceholder(showsName: bounds.width >= 100)
    }

    func setSelected(_ on: Bool) {
        selected = on
        layer?.borderWidth = on ? 3 : 0
        layer?.borderColor = NSColor.controlAccentColor.cgColor
        check.isHidden = !on
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        effectiveAppearance.performAsCurrentDrawingAppearance {
            picture.layer?.backgroundColor = NSColor.unemphasizedSelectedContentBackgroundColor.cgColor
            layer?.borderColor = NSColor.controlAccentColor.cgColor
        }
    }

    override func layout() {
        super.layout()
        let small = bounds.width < 100, disc: CGFloat = small ? 20 : 26, gap: CGFloat = small ? 4 : 6
        picture.frame = bounds
        status.frame = NSRect(x: bounds.maxX - disc - gap, y: gap, width: disc, height: disc)
        live.frame = NSRect(x: gap, y: gap, width: disc, height: disc)
        check.frame = NSRect(x: gap, y: bounds.maxY - gap - 22, width: 22, height: 22)
        pillText.font = .systemFont(ofSize: small ? 9 : 11, weight: .bold)
        let text = pillText.intrinsicContentSize, iconW: CGFloat = pillIcon.image == nil ? 0 : (small ? 12 : 16)
        let w = min(text.width + iconW + 12, bounds.width - disc - gap * 3)
        pill.frame = NSRect(x: gap, y: gap, width: max(w, 0), height: disc)
        pill.layer?.cornerRadius = disc / 2
        pillIcon.frame = NSRect(x: 6, y: (disc - iconW) / 2, width: iconW, height: iconW)
        pillText.frame = NSRect(x: 6 + iconW + (iconW > 0 ? 2 : 0), y: (disc - text.height) / 2, width: max(w - 12 - iconW, 0), height: text.height)
        glyph.frame = NSRect(x: bounds.midX - 16, y: bounds.midY - 8, width: 32, height: 32)
        name.frame = NSRect(x: 6, y: bounds.midY - 28, width: bounds.width - 12, height: 16)
    }

    override func isAccessibilitySelected() -> Bool { selected }
    override func accessibilityCustomActions() -> [NSAccessibilityCustomAction]? { actions() }
}

private extension TileBadge {
    var isPill: Bool {
        switch self { case .video, .raw, .rawJPEG: true; default: false }
    }
}
