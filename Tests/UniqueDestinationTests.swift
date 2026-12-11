import XCTest
@testable import PhotosTracker

final class UniqueDestinationTests: XCTestCase {
    func testNeverOverwrites() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        XCTAssertEqual(uniqueDestination(dir: dir, filename: "IMG_1.MOV").lastPathComponent, "IMG_1.MOV")
        FileManager.default.createFile(atPath: dir.appendingPathComponent("IMG_1.MOV").path, contents: Data([1]))
        XCTAssertEqual(uniqueDestination(dir: dir, filename: "IMG_1.MOV").lastPathComponent, "IMG_1 (1).MOV")
        FileManager.default.createFile(atPath: dir.appendingPathComponent("IMG_1 (1).MOV").path, contents: Data([1]))
        XCTAssertEqual(uniqueDestination(dir: dir, filename: "IMG_1.MOV").lastPathComponent, "IMG_1 (2).MOV")
    }

    /// A Live Photo pair keeps one shared suffix: if either name is taken, both move on to the next free number.
    func testPairSharesTheSuffix() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        FileManager.default.createFile(atPath: dir.appendingPathComponent("IMG_1.MOV").path, contents: Data([1]))  // only the video name is taken
        XCTAssertEqual(uniqueDestinations(dir: dir, filenames: ["IMG_1.HEIC", "IMG_1.MOV"]).map(\.lastPathComponent),
                       ["IMG_1 (1).HEIC", "IMG_1 (1).MOV"])
    }
}
