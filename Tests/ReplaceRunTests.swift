import ImageIO
import Photos
import UniformTypeIdentifiers
import XCTest
@testable import PhotosTracker

final class ReplaceRunTests: XCTestCase {
    func testGateStopBeatsPause() {
        XCTAssertEqual(replaceGate(paused: false, stopRequested: false), .run)
        XCTAssertEqual(replaceGate(paused: true, stopRequested: false), .hold)
        XCTAssertEqual(replaceGate(paused: true, stopRequested: true), .stop)
        XCTAssertEqual(replaceGate(paused: false, stopRequested: true), .stop)
    }

    func testPrefetchWindowKeepsOrderAndSkipsStarted() {
        XCTAssertEqual(nextToPrefetch(queued: ["a", "b", "c", "d", "e"], started: [], window: 3), ["a", "b", "c"])
        XCTAssertEqual(nextToPrefetch(queued: ["b", "c", "d", "e"], started: ["b", "c"], window: 3), ["d"])
        XCTAssertEqual(nextToPrefetch(queued: ["e"], started: [], window: 3), ["e"])
        XCTAssertEqual(nextToPrefetch(queued: [], started: [], window: 3), [])
    }

    func testMarkResultMapsBatchFailures() {
        let failures = ["B": "UUID B not found"]
        XCTAssertEqual(markResult(code: 0, lastLine: "x", failures: failures, uuid: "A").code, 0)
        let b = markResult(code: 0, lastLine: "x", failures: failures, uuid: "B")
        XCTAssertEqual(b.code, 1); XCTAssertEqual(b.line, "UUID B not found")
        // A failed script fails every record, so none of those originals may be deleted.
        let all = markResult(code: 2, lastLine: "disk full", failures: [:], uuid: "A")
        XCTAssertEqual(all.code, 2); XCTAssertEqual(all.line, "disk full")
    }

    func testTimeLeftText() {
        XCTAssertEqual(timeLeftText(90 * 60), Duration.seconds(5400).formatted(.units(allowed: [.days, .hours, .minutes], width: .abbreviated, maximumUnitCount: 2)))
    }

    /// Photos' own JPEG is kept byte for byte; another format is re-encoded to JPEG with its orientation and pixel size.
    func testFullSizeGuard() {
        XCTAssertTrue(isFullSize(width: 6000, height: 4000, expectedWidth: 6000, expectedHeight: 4000))
        XCTAssertTrue(isFullSize(width: 4000, height: 6000, expectedWidth: 6000, expectedHeight: 4000))  // rotated
        XCTAssertFalse(isFullSize(width: 1500, height: 1000, expectedWidth: 6000, expectedHeight: 4000))  // preview
        XCTAssertFalse(isFullSize(width: 10, height: 10, expectedWidth: 0, expectedHeight: 0))
    }

    /// Orientation 8: the asset reports 4000x6000 while the original file is 6000x4000; either render passes, a preview never does.
    func testFullSizeGuardOrientationSwapped() {
        XCTAssertTrue(isFullSize(width: 6000, height: 4000, expectedWidth: 4000, expectedHeight: 6000))
        XCTAssertTrue(isFullSize(width: 4000, height: 6000, expectedWidth: 4000, expectedHeight: 6000))
        XCTAssertFalse(isFullSize(width: 1000, height: 1500, expectedWidth: 4000, expectedHeight: 6000))
    }

    func testRenderFailureMessage() {
        XCTAssertEqual(renderFailureMessage([("data", "")]), "Photos couldn't render the photo as a JPEG")
        XCTAssertEqual(renderFailureMessage([("data", "RAW"), ("editing input", "no file, in iCloud"), ("bitmap", sizeNote(width: 1500, height: 1000, expectedWidth: 4000, expectedHeight: 6000))]),
                       "Photos couldn't render the photo as a JPEG (data: RAW; editing input: no file, in iCloud; bitmap: 1500×1000, too small (asset 4000×6000))")
        let info: [AnyHashable: Any] = [PHImageErrorKey: NSError(domain: "PHPhotosErrorDomain", code: 3164), PHImageResultIsDegradedKey: true, PHImageCancelledKey: false]
        XCTAssertEqual(photoKitNote(info), "error PHPhotosErrorDomain 3164, degraded")
        XCTAssertEqual(photoKitNote(nil), "")
    }

    func testJPEGData() throws {
        let png = NSMutableData()
        let dest = CGImageDestinationCreateWithData(png, UTType.png.identifier as CFString, 1, nil)!
        let ctx = CGContext(data: nil, width: 8, height: 4, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        CGImageDestinationAddImage(dest, ctx.makeImage()!, [kCGImagePropertyOrientation: 6] as CFDictionary)
        XCTAssertTrue(CGImageDestinationFinalize(dest))
        let out = try XCTUnwrap(jpegData(from: png as Data, uti: UTType.png.identifier))
        let src = try XCTUnwrap(CGImageSourceCreateWithData(out as CFData, nil))
        XCTAssertEqual(CGImageSourceGetType(src) as String?, UTType.jpeg.identifier)
        let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any]
        XCTAssertEqual(props?[kCGImagePropertyPixelWidth] as? Int, 8)
        XCTAssertEqual(props?[kCGImagePropertyOrientation] as? Int, 6)
        XCTAssertEqual(jpegData(from: out, uti: UTType.jpeg.identifier), out)
        XCTAssertNil(jpegData(from: Data([1, 2, 3]), uti: nil))
        // A bitmap keeps the source's EXIF but not its orientation.
        let cg = try XCTUnwrap(ctx.makeImage())
        let exifSource = try XCTUnwrap(jpegWithExif())
        let bmp = try XCTUnwrap(jpegData(from: cg, metadataFrom: exifSource))
        let p2 = CGImageSourceCopyPropertiesAtIndex(try XCTUnwrap(CGImageSourceCreateWithData(bmp as CFData, nil)), 0, nil) as? [CFString: Any]
        XCTAssertEqual((p2?[kCGImagePropertyExifDictionary] as? [CFString: Any])?[kCGImagePropertyExifLensModel] as? String, "L1")
    }

    func testMetadataCopiedLosslessly() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        func make(_ w: Int, _ h: Int, _ props: [CFString: Any]?) -> Data {
            let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
            ctx.setFillColor(CGColor(red: 1, green: 0.5, blue: 0, alpha: 1)); ctx.fill(CGRect(x: 0, y: 0, width: w / 2, height: h))
            let out = NSMutableData()
            let dest = CGImageDestinationCreateWithData(out, UTType.jpeg.identifier as CFString, 1, nil)!
            CGImageDestinationAddImage(dest, ctx.makeImage()!, props as CFDictionary?)
            CGImageDestinationFinalize(dest)
            return out as Data
        }
        let source = dir.appendingPathComponent("src.jpg")
        try make(80, 60, [kCGImagePropertyTIFFDictionary: [kCGImagePropertyTIFFModel: "ILCE-7M2", kCGImagePropertyTIFFOrientation: 6],
                          kCGImagePropertyExifDictionary: [kCGImagePropertyExifFNumber: 1.4, kCGImagePropertyExifExposureTime: 0.01, kCGImagePropertyExifISOSpeedRatings: [1250],
                                                           kCGImagePropertyExifLensModel: "FE 24", kCGImagePropertyExifDateTimeOriginal: "2022:03:06 17:56:43"]]).write(to: source)
        let plain = make(40, 30, nil)
        let out = try XCTUnwrap(jpegData(plain, withMetadataOf: source))
        let p = try XCTUnwrap(CGImageSourceCopyPropertiesAtIndex(try XCTUnwrap(CGImageSourceCreateWithData(out as CFData, nil)), 0, nil) as? [CFString: Any])
        let exif = try XCTUnwrap(p[kCGImagePropertyExifDictionary] as? [CFString: Any]), tiff = try XCTUnwrap(p[kCGImagePropertyTIFFDictionary] as? [CFString: Any])
        XCTAssertEqual(tiff[kCGImagePropertyTIFFModel] as? String, "ILCE-7M2")
        XCTAssertEqual(exif[kCGImagePropertyExifFNumber] as? Double, 1.4)
        XCTAssertEqual(exif[kCGImagePropertyExifExposureTime] as? Double, 0.01)
        XCTAssertEqual(exif[kCGImagePropertyExifISOSpeedRatings] as? [Int], [1250])
        XCTAssertEqual(exif[kCGImagePropertyExifLensModel] as? String, "FE 24")
        XCTAssertEqual(exif[kCGImagePropertyExifDateTimeOriginal] as? String, "2022:03:06 17:56:43")
        XCTAssertEqual(p[kCGImagePropertyOrientation] as? Int, 1)  // the source's rotation is not applied to an upright image
        XCTAssertEqual(exif[kCGImagePropertyExifPixelXDimension] as? Int, 40)
        XCTAssertEqual(exif[kCGImagePropertyExifPixelYDimension] as? Int, 30)
        // Same pixels: only the metadata was rewritten.
        func pixels(_ d: Data) -> Data? {
            CGImageSourceCreateImageAtIndex(CGImageSourceCreateWithData(d as CFData, nil)!, 0, nil)?.dataProvider?.data as Data?
        }
        XCTAssertEqual(pixels(out), pixels(plain))
        XCTAssertNil(jpegData(plain, withMetadataOf: dir.appendingPathComponent("missing.arw")))
    }

    private func jpegWithExif() -> Data? {
        let ctx = CGContext(data: nil, width: 2, height: 2, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        let out = NSMutableData()
        let dest = CGImageDestinationCreateWithData(out, UTType.jpeg.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(dest, ctx.makeImage()!, [kCGImagePropertyExifDictionary: [kCGImagePropertyExifLensModel: "L1"]] as CFDictionary)
        return CGImageDestinationFinalize(dest) ? out as Data : nil
    }
}
