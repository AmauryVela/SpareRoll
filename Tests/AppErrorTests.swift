import Photos
import XCTest
@testable import PhotosTracker

final class AppErrorTests: XCTestCase {
    private struct Case { let error: Error, title: String, fix: AppError.Fix?; var note = "" }

    func testEachErrorMapsToItsMessageAndFix() throws {
        let cocoa256 = NSError(domain: NSCocoaErrorDomain, code: NSFileReadUnknownError)
        let cases = [
            Case(error: NSError(domain: PHPhotosErrorDomain, code: 3169), title: "iCloud didn't respond", fix: .retryFailed),
            Case(error: NSError(domain: "CloudPhotoLibraryErrorDomain", code: 1005), title: "iCloud didn't respond", fix: .retryFailed),
            Case(error: NSError(domain: PHPhotosErrorDomain, code: PHPhotosError.accessUserDenied.rawValue), title: "Spare Roll can't read your photos yet", fix: .systemSettings(pane: "Privacy_Photos")),
            Case(error: NSError(domain: NSCocoaErrorDomain, code: NSFileWriteOutOfSpaceError), title: "The backup location is full", fix: .chooseLocation),
            Case(error: StepError(step: "Couldn't write", underlying: NSError(domain: NSPOSIXErrorDomain, code: Int(ENOSPC))), title: "The backup location is full", fix: .chooseLocation),
            Case(error: ImmichError(errorDescription: "x", status: 403), title: "Your Immich key can't do this", fix: .immichSettings),
            Case(error: ImmichError(errorDescription: "x"), title: "Can't reach Immich at the saved address", fix: .immichSettings),
            Case(error: ExportError("Size doesn't match"), title: "Size doesn't match", fix: .retryFailed),
            Case(error: StepError(step: "Couldn't write to the backup disk", underlying: cocoa256), title: "Couldn't write to the backup disk", fix: .retryFailed),
            Case(error: NSError(domain: "X", code: 7), title: "Couldn't back up this file", fix: .retryFailed),
        ]
        for c in cases {
            let e = AppError(c.error)
            XCTAssertEqual(e.title, c.title)
            XCTAssertEqual(e.fix, c.fix)
            XCTAssertFalse(e.safe.isEmpty)
        }
    }

    func testRowTextKeepsTheRawReason() {
        XCTAssertTrue(AppError(NSError(domain: "X", code: 7)).rowText.hasSuffix("(X 7)"))
        let cocoa256 = NSError(domain: NSCocoaErrorDomain, code: NSFileReadUnknownError)
        XCTAssertTrue(AppError(StepError(step: "Couldn't write", underlying: cocoa256)).rowText.hasSuffix("(NSCocoaErrorDomain 256)"))
    }

    func testScriptFailuresNeedFullDiskAccessOnlyWhenTheLogSaysSo() {
        XCTAssertEqual(AppError.scanFailed(code: 1, log: ["PermissionError: Operation not permitted"]).fix, .systemSettings(pane: "Privacy_AllFiles"))
        XCTAssertEqual(AppError.scanFailed(code: 1, log: ["boom"]).fix, .scanAgain)
        XCTAssertEqual(AppError.checkFailed(code: 1, log: []).fix, .checkAgain)
        XCTAssertNil(verifyFailure(code: 0, cancelled: false, log: []))
        XCTAssertNil(verifyFailure(code: 15, cancelled: true, log: []))
        XCTAssertNotNil(verifyFailure(code: 1, cancelled: false, log: []))
    }

    func testSummaryCountsOnlyMoreThanOneFailure() {
        let e = AppError.iCloud(details: "x")
        XCTAssertEqual(e.summarizing(1), e)
        XCTAssertEqual(e.summarizing(3).title, "3 files couldn't be backed up")
        XCTAssertEqual(e.summarizing(3).fix, e.fix)
    }
}
