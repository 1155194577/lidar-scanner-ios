import UIKit
import XCTest
@testable import LidarScanner

final class UnsplatExportTests: XCTestCase {
    func testArchiveContainsOnlyCalibratedReferenceDataAndHandoff() async throws {
        let reference = try await exportFixture(featurePoints: FeaturePoints(ids: [1], points: [[1, 2, 3]]))
        let files = FileManager.default
        XCTAssertEqual(Set(try files.subpathsOfDirectory(atPath: reference.path)),
                       ["images", "images/000000.jpg", "transforms.json", "sparse_points.ply", "UNSPLAT.md"])
        let data = try Data(contentsOf: reference.appendingPathComponent("transforms.json"))
        let document = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(document["fl_x"] as? Double, 6)
        XCTAssertEqual(document["fl_y"] as? Double, 7)
        let frames = try XCTUnwrap(document["frames"] as? [[String: Any]])
        XCTAssertEqual(frames.count, 1)
        XCTAssertEqual(frames.first?["file_path"] as? String, "images/000000.jpg")
        let matrix = try XCTUnwrap(frames.first?["transform_matrix"] as? [[Double]])
        XCTAssertEqual(matrix, [[1, 0, 0, 1], [0, 0, -1, -3], [0, 1, 0, 2], [0, 0, 0, 1]])
        let points = try String(contentsOf: reference.appendingPathComponent("sparse_points.ply"), encoding: .utf8)
        XCTAssertTrue(points.hasSuffix("1.000000 -3.000000 2.000000\n"))
        let handoff = try String(contentsOf: reference.appendingPathComponent("UNSPLAT.md"), encoding: .utf8)
        XCTAssertTrue(handoff.contains("SKILL.md"))
        XCTAssertTrue(handoff.contains("Z-up"))
        XCTAssertTrue(handoff.contains("one perspective camera per entry"))
    }

    func testArchiveWorksWithoutFeaturePointsOrLiDAR() async throws {
        let reference = try await exportFixture(featurePoints: nil)
        XCTAssertEqual(Set(try FileManager.default.subpathsOfDirectory(atPath: reference.path)),
                       ["images", "images/000000.jpg", "transforms.json", "UNSPLAT.md"])
    }

    private func exportFixture(featurePoints: FeaturePoints?) async throws -> URL {
        let files = FileManager.default
        let root = files.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try files.createDirectory(at: root, withIntermediateDirectories: true)
        addTeardownBlock { try files.removeItem(at: root) }

        let image = UIGraphicsImageRenderer(size: CGSize(width: 8, height: 8)).image { context in
            context.fill(CGRect(x: 0, y: 0, width: 8, height: 8))
        }
        let frame = SensorFrame(timestamp: 10, unixTime: 10, elapsedSeconds: 0,
                                pose: [1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, 1, 2, 3, 1],
                                intrinsics: CameraIntrinsics(fx: 6, fy: 7, cx: 4, cy: 4, width: 8, height: 8),
                                imageOrientation: 1, trackingState: "normal", worldMapping: "mapped",
                                exposureDurationSeconds: 0.01, exposureOffset: 0, featurePoints: featurePoints,
                                depthOffset: 0, depthBytes: 0, depthConfidenceBytes: 0, gps: nil)
        var metadata = try JSONEncoder().encode(frame)
        metadata.append(0x0a)
        let recording = root.appendingPathComponent("Recording.zip")
        try SpaceScanUpright.storedArchive([
            .init(name: "Recording/metadata.jsonl", data: metadata),
            .init(name: "Recording/frames/000000.jpg", data: try XCTUnwrap(image.jpegData(compressionQuality: 0.9))),
            .init(name: "Recording/gps.jsonl", data: Data("private location".utf8)),
            .init(name: "Recording/motion.jsonl", data: Data("motion telemetry".utf8))
        ]).write(to: recording)

        let archive = root.appendingPathComponent(UnsplatExport.fileName)
        XCTAssertEqual(archive.lastPathComponent, "Unsplat Reference.zip")
        try await UnsplatExport.archive(fromRecording: recording, to: archive)
        let extracted = root.appendingPathComponent("Extracted", isDirectory: true)
        try RecordingUnzip.extract(archive, to: extracted)
        let wrapped = extracted.appendingPathComponent("Unsplat Reference", isDirectory: true)
        if files.fileExists(atPath: wrapped.path) {
            XCTAssertEqual(try files.contentsOfDirectory(atPath: extracted.path), ["Unsplat Reference"])
            return wrapped
        }
        return extracted
    }
}
