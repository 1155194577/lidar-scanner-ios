import Foundation
import XCTest
@testable import LidarScanner

final class RecordingUnzipTests: XCTestCase {
    func testExtractsZippedRecordingTree() throws {
        let root = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appendingPathComponent("Recording", isDirectory: true)
        try FileManager.default.createDirectory(at: source.appendingPathComponent("frames"), withIntermediateDirectories: true)
        let text = Data("{\"frame\":1}\n".utf8)
        let binary = Data((0..<1024).map { UInt8(truncatingIfNeeded: $0 &* 31) })
        let image = Data([0xff, 0xd8, 0xff, 0x00, 0x10])
        try text.write(to: source.appendingPathComponent("metadata.jsonl"))
        try binary.write(to: source.appendingPathComponent("depth.raw"))
        try image.write(to: source.appendingPathComponent("frames").appendingPathComponent("000000.jpg"))
        let zip = root.appendingPathComponent("Recording.zip")
        try RecordingZip.zip(directory: source, to: zip)

        let output = root.appendingPathComponent("Extracted", isDirectory: true)
        try RecordingUnzip.extract(zip, to: output)

        // The system zipper archives the folder itself, so the tree is nested under "Recording".
        let extracted = output.appendingPathComponent("Recording")
        XCTAssertEqual(try Data(contentsOf: extracted.appendingPathComponent("metadata.jsonl")), text)
        XCTAssertEqual(try Data(contentsOf: extracted.appendingPathComponent("depth.raw")), binary)
        XCTAssertEqual(try Data(contentsOf: extracted.appendingPathComponent("frames").appendingPathComponent("000000.jpg")), image)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: extracted.path).sorted(),
                       ["depth.raw", "frames", "metadata.jsonl"])
    }

    func testTruncatedZipThrows() throws {
        let root = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appendingPathComponent("Recording", isDirectory: true)
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
        try Data("frame".utf8).write(to: source.appendingPathComponent("metadata.jsonl"))
        let zip = root.appendingPathComponent("Recording.zip")
        try RecordingZip.zip(directory: source, to: zip)
        let data = try Data(contentsOf: zip)
        let truncated = root.appendingPathComponent("Truncated.zip")
        try data.prefix(data.count / 2).write(to: truncated)

        XCTAssertThrowsError(try RecordingUnzip.extract(truncated, to: root.appendingPathComponent("Extracted"))) {
            XCTAssertTrue($0 is RecordingUnzip.ExtractError, "Unexpected error: \($0)")
        }
    }

    func testRejectsParentDirectoryEntry() throws {
        let root = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        // The system zipper never emits "../", so the archive is built with the app's stored-entry writer.
        let zip = root.appendingPathComponent("Unsafe.zip")
        try SpaceScanUpright.storedArchive([
            SpaceScanUpright.Entry(name: "../escape.txt", data: Data("evil".utf8)),
            SpaceScanUpright.Entry(name: "safe.txt", data: Data("fine".utf8)),
        ]).write(to: zip)
        let output = root.appendingPathComponent("Extracted", isDirectory: true)

        XCTAssertThrowsError(try RecordingUnzip.extract(zip, to: output)) {
            guard case RecordingUnzip.ExtractError.unsafePath(let path) = $0 else {
                return XCTFail("Unexpected error: \($0)")
            }
            XCTAssertEqual(path, "../escape.txt")
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent("escape.txt").path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: output.appendingPathComponent("safe.txt").path),
                       "nothing is written when an entry is unsafe")
    }

    private func makeDirectory() throws -> URL {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        return directory
    }
}
