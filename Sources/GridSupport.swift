import AppKit
import Photos
import SwiftUI

/// Stored in UserDefaults by raw value, so the names below must not change.
enum ViewMode: String { case list, grid }
let viewModeKey = "viewMode", tileSizeKey = "tileSize"

/// Thumbnail edge in points. Three stops keep the badge layouts simple.
enum TileSize: Int, CaseIterable {
    case small = 72, medium = 120, large = 180

    var title: String {
        switch self {
        case .small: String(localized: "Small")
        case .medium: String(localized: "Medium")
        case .large: String(localized: "Large")
        }
    }

    /// One stop larger (+1) or smaller (-1); stops at the ends.
    func zoomed(_ step: Int) -> TileSize {
        let all = Self.allCases
        return all[min(max(all.firstIndex(of: self)! + step, 0), all.count - 1)]
    }
}

// MARK: Tile content (pure, so it can be tested)

/// Only items still in Photos have a picture; Only on Backup / Deleted from Photos get a placeholder.
func hasPictureInPhotos(_ item: Item) -> Bool { item.inLibrary != false && !item.isUnavailable }

enum TileBadge: Equatable { case none, video(String), live, raw, rawJPEG }

func tileBadge(_ item: Item) -> TileBadge {
    if item.isVideo { return .video(durationText(item.durationSeconds)) }
    if item.kinds?.contains("raw_jpeg") == true { return .rawJPEG }
    if item.kinds?.contains("raw") == true { return .raw }
    if item.kinds?.contains("live_photo") == true { return .live }
    return .none
}

/// "0:42", "12:05", "1:02:03".
func durationText(_ seconds: Double?) -> String {
    guard let seconds else { return "" }
    let pattern: Duration.TimeFormatStyle.Pattern = seconds >= 3600 ? .hourMinuteSecond(padHourToLength: 1) : .minuteSecond(padMinuteToLength: 1)
    return Duration.seconds(seconds).formatted(.time(pattern: pattern))
}

private let videoWord = String(localized: "Video"), photoWord = String(localized: "Photo")

/// One VoiceOver line per tile: "IMG_0003, Video, 42 seconds, To Back Up".
func tileLabel(_ item: Item, status: String) -> String {
    var parts = [item.filename, item.isVideo ? videoWord : photoWord]
    if let s = item.durationSeconds, item.isVideo { parts.append(Duration.seconds(s.rounded()).formatted(.units(allowed: [.hours, .minutes, .seconds], width: .wide))) }
    return (parts + [status]).joined(separator: ", ")
}

/// The tooltip: name, status word, size, date.
func tileTooltip(_ item: Item, status: String) -> String {
    [item.filename, status, sizeText(item.totalSize), item.dateText].filter { !$0.isEmpty }.joined(separator: "\n")
}

// MARK: Sort shared with the table headers

let sortKeys: [(key: String, title: String)] = [
    ("filename", String(localized: "File Name")), ("size", String(localized: "Size")), ("date", String(localized: "Date")),
    ("status", String(localized: "Status")), ("exported", String(localized: "Backed Up")),
]

func sortChoice(_ order: [KeyPathComparator<Item>]) -> (key: String, ascending: Bool)? {
    order.first.flatMap(descriptor).flatMap { d in d.key.map { ($0, d.ascending) } }
}

func sortOrder(key: String, ascending: Bool) -> [KeyPathComparator<Item>] {
    comparator(NSSortDescriptor(key: key, ascending: ascending)).map { [$0] } ?? []
}

// MARK: Controls

/// The grid has no column headers: this edits the same `sortOrder` the table's headers do.
struct GridSortMenu: View {
    @Binding var order: [KeyPathComparator<Item>]

    var body: some View {
        let choice = sortChoice(order) ?? ("size", false)
        let key = Binding(get: { choice.0 }, set: { order = sortOrder(key: $0, ascending: choice.1) })
        let ascending = Binding(get: { choice.1 }, set: { order = sortOrder(key: choice.0, ascending: $0) })
        Menu {
            Picker("Sort", selection: key) { ForEach(sortKeys, id: \.key) { Text($0.title).tag($0.key) } }.pickerStyle(.inline)
            Divider()
            Picker("Order", selection: ascending) { Text("Ascending").tag(true); Text("Descending").tag(false) }.pickerStyle(.inline)
        } label: {
            let name = sortKeys.first { $0.key == choice.0 }?.title ?? ""
            Label("Sort: \(name)", systemImage: choice.1 ? "arrow.up" : "arrow.down").labelStyle(.titleAndIcon)
        }
        .help("Sort the thumbnails")
    }
}

/// Three stops, S / M / L.
struct TileSizeSlider: View {
    @Binding var size: TileSize

    var body: some View {
        let index = Binding(get: { Double(TileSize.allCases.firstIndex(of: size) ?? 1) }, set: { size = TileSize.allCases[Int($0)] })
        Slider(value: index, in: 0...Double(TileSize.allCases.count - 1), step: 1) {
            EmptyView()
        } minimumValueLabel: {
            Image(systemName: "photo").imageScale(.small).accessibilityHidden(true)
        } maximumValueLabel: {
            Image(systemName: "photo").imageScale(.large).accessibilityHidden(true)
        }
        .frame(width: 100)
        .fixedSize()
        .accessibilityLabel("Thumbnail Size")
        .accessibilityValue(size.title)
        .help("Thumbnail Size")
    }
}

// MARK: Thumbnails

/// Photos pictures for the visible tiles. Never downloads from iCloud: a tile whose picture is not on this Mac keeps its placeholder.
/// Used from the main thread only; the lookups run on a private queue.
final class ThumbnailLoader {
    final class Request {
        fileprivate(set) var cancelled = false
        fileprivate var id: PHImageRequestID?
        fileprivate weak var loader: ThumbnailLoader?
        func cancel() {
            cancelled = true
            if let id { loader?.manager.cancelImageRequest(id) }
        }
    }

    private let manager = PHCachingImageManager()
    private let queue = DispatchQueue(label: "thumbnail-assets", qos: .userInitiated)
    private let images = NSCache<NSString, NSImage>()   // ~120 MB of pixels
    private let assets = NSCache<NSString, PHAsset>()
    private(set) var pixels = CGSize(width: 240, height: 240)
    private let options: PHImageRequestOptions = {
        let o = PHImageRequestOptions()
        o.deliveryMode = .opportunistic
        o.resizeMode = .fast
        o.isNetworkAccessAllowed = false
        return o
    }()

    init() { images.totalCostLimit = 120 << 20 }

    /// A new size drops the pictures made for the old one.
    func setSize(_ points: CGFloat, scale: CGFloat) {
        pixels = CGSize(width: points * scale, height: points * scale)
        images.removeAllObjects()
        manager.stopCachingImagesForAllAssets()
    }

    func cached(_ uuid: String) -> NSImage? { images.object(forKey: uuid as NSString) }

    /// `done` runs on the main thread, possibly twice (a rough picture first, then the sharp one).
    func load(_ uuid: String, done: @escaping (NSImage) -> Void) -> Request {
        let request = Request()
        request.loader = self
        let target = pixels
        queue.async { [self] in
            guard !request.cancelled else { return }
            let asset = lookup(uuid)
            DispatchQueue.main.async { [self] in
                guard !request.cancelled, let asset else { return }
                request.id = manager.requestImage(for: asset, targetSize: target, contentMode: .aspectFill, options: options) { [self] image, info in
                    guard !request.cancelled, let image, target == pixels else { return }
                    // A rough first picture is shown but not kept: a cache hit later would skip the sharp one.
                    if (info?[PHImageResultIsDegradedKey] as? Bool) != true {
                        images.setObject(image, forKey: uuid as NSString, cost: Int(target.width * target.height * 4))
                    }
                    done(image)
                }
            }
        }
        return request
    }

    /// Looks up the next screens' assets in one batch and lets Photos warm its cache for them.
    func prefetch(_ uuids: [String]) {
        let target = pixels
        queue.async { [self] in
            let missing = uuids.filter { assets.object(forKey: $0 as NSString) == nil }
            guard !missing.isEmpty else { return }
            PHAsset.fetchAssets(localIDs: missing.map { $0 + "/L0/001" }).enumerateObjects { [self] a, _, _ in
                assets.setObject(a, forKey: String(a.localIdentifier.prefix { $0 != "/" }) as NSString)
            }
            let found = uuids.compactMap { assets.object(forKey: $0 as NSString) }
            DispatchQueue.main.async { [self] in
                if target == pixels { manager.startCachingImages(for: found, targetSize: target, contentMode: .aspectFill, options: options) }
            }
        }
    }

    /// Tiles that scrolled away: Photos stops warming their pictures.
    func stopPrefetch(_ uuids: [String]) {
        let found = uuids.compactMap { assets.object(forKey: $0 as NSString) }
        manager.stopCachingImages(for: found, targetSize: pixels, contentMode: .aspectFill, options: options)
    }

    private func lookup(_ uuid: String) -> PHAsset? {
        if let a = assets.object(forKey: uuid as NSString) { return a }
        let a = PHAsset.fetchAssets(localIDs: [uuid + "/L0/001"]).firstObject
        if let a { assets.setObject(a, forKey: uuid as NSString) }
        return a
    }
}

private var destinationBadgeCache: [DestinationIcon: NSImage] = [:]

/// The footer chip's destination icon (drive, Wi-Fi, Ethernet, network), drawn in green for a tile badge.
@MainActor func destinationBadgeImage(_ icon: DestinationIcon) -> NSImage? {
    if let hit = destinationBadgeCache[icon] { return hit }
    let view = DestinationIconView(icon: icon).font(.system(size: 14, weight: .semibold)).foregroundStyle(.green).padding(.bottom, 6)
    let renderer = ImageRenderer(content: view)
    renderer.scale = 3
    let image = renderer.nsImage
    destinationBadgeCache[icon] = image
    return image
}
