import Photos
import XCTest
@testable import PhotosTracker

final class HashTests: XCTestCase {
    func testFileHashMatchesKnownSHA256() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try Data("abc".utf8).write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        XCTAssertEqual(try sha256OfFile(url), "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
    }

    func testEmptyFile() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try Data().write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        XCTAssertEqual(try sha256OfFile(url), "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855")
    }
}

final class StepErrorTests: XCTestCase {
    /// A bare "The file couldn't be opened. (NSCocoaErrorDomain 256)" gave no hint which step failed.
    func testStepErrorNamesTheStepAndKeepsTheCode() async {
        let cocoa256 = NSError(domain: NSCocoaErrorDomain, code: NSFileReadUnknownError)
        do { _ = try await inStep("Couldn't write to the backup disk") { throw cocoa256 } } catch {
            XCTAssertTrue(AppError(error).rowText.hasPrefix("Couldn't write to the backup disk: "))
            XCTAssertTrue(AppError(error).rowText.hasSuffix("(NSCocoaErrorDomain 256)"))
            XCTAssertEqual(rootError(error).code, 256)
            return
        }
        XCTFail("inStep swallowed the error")
    }

    func testStepKeepsRetryAndSkipsCancellation() async {
        let cloud = NSError(domain: "CloudPhotoLibraryErrorDomain", code: 1005)
        let tagged = StepError(step: "Photos couldn't hand over the file", underlying: cloud)
        XCTAssertTrue(isRetryable(tagged))
        do { _ = try await inStep("x") { throw CancellationError() } } catch { XCTAssertTrue(error is CancellationError) }
    }
}

final class RetryableTests: XCTestCase {
    func testICloudRefusalIsRetried() {
        XCTAssertTrue(isRetryable(NSError(domain: "CloudPhotoLibraryErrorDomain", code: 1005)))
        XCTAssertTrue(isRetryable(NSError(domain: PHPhotosErrorDomain, code: 3169)))
    }

    func testRealFailuresAreNotRetried() {
        XCTAssertFalse(isRetryable(ExportError("Size doesn't match")))
        XCTAssertFalse(isRetryable(NSError(domain: PHPhotosErrorDomain, code: 3114)))
    }
}

final class DiskSpaceTests: XCTestCase {
    func testNeedsFileSizePlusMargin() {
        let file: Int64 = 250_000_000
        XCTAssertFalse(hasRoomToDownload(size: file, free: 4_900_000_000))  // well under the margin
        XCTAssertTrue(hasRoomToDownload(size: file, free: file + downloadMarginBytes))
        XCTAssertFalse(hasRoomToDownload(size: file, free: file + downloadMarginBytes - 1))
        XCTAssertNotNil(internalFreeBytes())
    }
}
