import UIKit
import XCTest
@testable import LidarScanner

@MainActor
final class CadExportTests: XCTestCase {
    // MARK: - Fixture

    /// A recording with three written frames in one pose segment and one dropped frame.
    private func makeBundle() throws -> URL {
        let parent = try makeDirectory()
        let bundle = parent.appendingPathComponent("Recording", isDirectory: true)
        let frames = bundle.appendingPathComponent("frames", isDirectory: true)
        try FileManager.default.createDirectory(at: frames, withIntermediateDirectories: true)

        let writer = try DepthRecordingWriter(url: bundle.appendingPathComponent("depth.raw"), width: 4, height: 3)
        let encoder = JSONEncoder()
        var metadata = Data()
        for index in 0..<4 {
            var depth = [Float32](repeating: 1.5, count: 12)
            depth[index] = 0.75 + Float(index) * 0.25
            let range = try writer.append(depth: depth, confidence: [UInt8](repeating: 2, count: 12))
            var pose: [Float] = [1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1]
            pose[12] = Float(index) * 0.1
            pose[13] = Float(index) * 0.05
            let written = index < 3
            let frame = SensorFrame(
                timestamp: Double(index), unixTime: 1_000 + Double(index), elapsedSeconds: Double(index),
                pose: pose,
                intrinsics: CameraIntrinsics(fx: 8, fy: 6, cx: 4, cy: 3, width: 8, height: 6),
                imageOrientation: 1, trackingState: index == 3 ? "limited" : "normal",
                worldMapping: "mapped", exposureDurationSeconds: 0.01, exposureOffset: 0,
                depthOffset: range.offset, depthBytes: range.depthBytes,
                depthConfidenceBytes: range.confidenceBytes, gps: nil,
                imageWritten: written, poseSegment: 0)
            metadata.append(try encoder.encode(frame))
            metadata.append(0x0a)
            if written {
                try jpeg(width: 8, height: 6)
                    .write(to: frames.appendingPathComponent(String(format: "%06d.jpg", index)))
            }
        }
        try writer.finalize()
        try metadata.write(to: bundle.appendingPathComponent("metadata.jsonl"))

        let summary = RecordingSummary(
            startedUnixTime: 1_000, endedUnixTime: 1_003, frameCount: 4, droppedFrames: 1,
            droppedCaptureFrames: 0, imageFormat: "jpeg", imageWidth: 8, imageHeight: 6,
            depthWidth: 4, depthHeight: 3, depthFormat: DepthRecordingWriter.magic,
            deviceModel: "test", systemVersion: "test", appVersion: "test",
            startLocation: nil, endLocation: nil)
        try encoder.encode(summary).write(to: bundle.appendingPathComponent("summary.json"))

        var gps = Data()
        gps.append(try encoder.encode(SensorLocation(
            unixTime: 1_000, latitude: 22.3193, longitude: 114.1694, horizontalAccuracy: 5,
            altitude: 10, verticalAccuracy: 3, speed: 0, course: 0)))
        gps.append(0x0a)
        try gps.write(to: bundle.appendingPathComponent("gps.jsonl"))
        return bundle
    }

    private func export(_ bundle: URL, options: CadExport.Options = CadExport.Options(),
                        roomStructure: URL? = nil) async throws -> (result: CadExport.Result, output: URL) {
        let parent = bundle.deletingLastPathComponent()
        let zip = parent.appendingPathComponent("recording.zip")
        try RecordingZip.zip(directory: bundle, to: zip)
        let output = parent.appendingPathComponent("export", isDirectory: true)
        let result = try await CadExport.bundle(fromRecording: zip, to: output, options: options,
                                               roomStructure: roomStructure)
        return (result, output)
    }

    // MARK: - Bundle contents

    func testBundleWritesEveryFileAndCountsFrames() async throws {
        let bundle = try makeBundle()
        defer { try? FileManager.default.removeItem(at: bundle.deletingLastPathComponent()) }
        let (result, output) = try await export(bundle)

        for name in ["pointcloud.ply", "cameras.json", "measurements.json", "manifest.json", "README.md"] {
            XCTAssertTrue(FileManager.default.fileExists(atPath: output.appendingPathComponent(name).path), name)
        }
        XCTAssertTrue(FileManager.default.fileExists(atPath: output.appendingPathComponent("frames/0000.jpg").path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: output.appendingPathComponent("gps.jsonl").path))
        XCTAssertEqual(result.frameCount, 3)
        XCTAssertEqual(result.droppedFrames, 1)

        let manifest = try manifest(output)
        XCTAssertEqual((manifest["frameCount"] as? NSNumber)?.intValue, 3)
        XCTAssertEqual((manifest["droppedFrames"] as? NSNumber)?.intValue, 1)
        XCTAssertEqual((manifest["voxelSizeCM"] as? NSNumber)?.intValue, 2)
        XCTAssertEqual((manifest["formatVersion"] as? NSNumber)?.intValue, 1)
    }

    func testPLYHeaderAndVertexCountMatchManifest() async throws {
        let bundle = try makeBundle()
        defer { try? FileManager.default.removeItem(at: bundle.deletingLastPathComponent()) }
        let (_, output) = try await export(bundle)

        let ply = try Data(contentsOf: output.appendingPathComponent("pointcloud.ply"))
        XCTAssertEqual([UInt8](ply.prefix(3)), Array("ply".utf8))
        let header = String(decoding: ply.prefix(1024), as: UTF8.self)
        let vertexLine = try XCTUnwrap(header.split(separator: "\n").first { $0.hasPrefix("element vertex ") })
        let vertices = try XCTUnwrap(vertexLine.split(whereSeparator: \.isWhitespace).last.flatMap { Int($0) })
        let pointCount = (try manifest(output)["pointCount"] as? NSNumber)?.intValue
        XCTAssertGreaterThan(vertices, 0)
        XCTAssertEqual(vertices, pointCount)
    }

    func testCamerasAreEveryTenthFrameWithNormalizedQuaternion() async throws {
        let bundle = try makeBundle()
        defer { try? FileManager.default.removeItem(at: bundle.deletingLastPathComponent()) }
        let (_, output) = try await export(bundle)

        let cameras = try XCTUnwrap(JSONSerialization.jsonObject(
            with: Data(contentsOf: output.appendingPathComponent("cameras.json"))) as? [[String: Any]])
        XCTAssertEqual(cameras.count, Int(ceil(3.0 / 10.0)))
        let frameFiles = try FileManager.default.contentsOfDirectory(
            atPath: output.appendingPathComponent("frames").path)
        XCTAssertEqual(frameFiles.count, cameras.count)
        for camera in cameras {
            let quaternion = try XCTUnwrap(camera["quaternion"] as? [NSNumber]).map(\.doubleValue)
            XCTAssertEqual(quaternion.count, 4)
            XCTAssertEqual((quaternion.reduce(0) { $0 + $1 * $1 }).squareRoot(), 1, accuracy: 1e-5)
            let file = try XCTUnwrap(camera["file"] as? String)
            XCTAssertTrue(FileManager.default.fileExists(atPath: output.appendingPathComponent(file).path))
            let intrinsics = try XCTUnwrap(camera["intrinsics"] as? [String: Any])
            XCTAssertEqual((intrinsics["width"] as? NSNumber)?.intValue, 8)
        }
    }

    func testMeasurementsWithoutRoomStructureAreEmpty() async throws {
        let bundle = try makeBundle()
        defer { try? FileManager.default.removeItem(at: bundle.deletingLastPathComponent()) }
        let (_, output) = try await export(bundle)

        let document = try XCTUnwrap(JSONSerialization.jsonObject(
            with: Data(contentsOf: output.appendingPathComponent("measurements.json"))) as? [String: Any])
        XCTAssertEqual(document["source"] as? String, "none")
        XCTAssertEqual((document["measurements"] as? [Any])?.count, 0)
    }

    func testReadmeCarriesTheApprovalSentences() async throws {
        let bundle = try makeBundle()
        defer { try? FileManager.default.removeItem(at: bundle.deletingLastPathComponent()) }
        let (_, output) = try await export(bundle)

        let readme = try String(contentsOf: output.appendingPathComponent("README.md"), encoding: .utf8)
        XCTAssertTrue(readme.contains("Verify critical dimensions"))
        XCTAssertTrue(readme.contains("For layout and estimation. Verify critical dimensions before fabrication."))
    }

    // MARK: - Location

    func testLocationIsStrippedByDefault() async throws {
        let bundle = try makeBundle()
        defer { try? FileManager.default.removeItem(at: bundle.deletingLastPathComponent()) }
        let (_, output) = try await export(bundle)

        XCTAssertFalse(FileManager.default.fileExists(atPath: output.appendingPathComponent("gps.jsonl").path))
        for file in allFiles(in: output) {
            let text = String(decoding: try Data(contentsOf: file), as: UTF8.self)
            XCTAssertFalse(text.contains("gps.jsonl"), file.lastPathComponent)
            // The binary point cloud may contain any byte pattern; only text output is checked for the fix.
            if file.pathExtension != "ply" {
                XCTAssertFalse(text.contains("22.3193"), file.lastPathComponent)
            }
        }
    }

    func testGPSIsCopiedWhenRequested() async throws {
        let bundle = try makeBundle()
        defer { try? FileManager.default.removeItem(at: bundle.deletingLastPathComponent()) }
        let (_, output) = try await export(bundle, options: CadExport.Options(voxelSizeCM: 2, includeGPS: true))

        XCTAssertTrue(FileManager.default.fileExists(atPath: output.appendingPathComponent("gps.jsonl").path))
        let readme = try String(contentsOf: output.appendingPathComponent("README.md"), encoding: .utf8)
        XCTAssertTrue(readme.contains("gps.jsonl"))
    }

    // MARK: - Failure

    func testFailureRemovesPartialOutput() async throws {
        let bundle = try makeBundle()
        let parent = bundle.deletingLastPathComponent()
        defer { try? FileManager.default.removeItem(at: parent) }
        // The export starts writing, then fails reading the (now empty) depth file.
        try Data().write(to: bundle.appendingPathComponent("depth.raw"))
        let zip = parent.appendingPathComponent("recording.zip")
        try RecordingZip.zip(directory: bundle, to: zip)
        let output = parent.appendingPathComponent("export", isDirectory: true)
        do {
            _ = try await CadExport.bundle(fromRecording: zip, to: output)
            XCTFail("truncated depth should throw")
        } catch {}
        XCTAssertFalse(FileManager.default.fileExists(atPath: output.path))
    }

    func testCorruptZipThrows() async throws {
        let parent = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: parent) }
        let zip = parent.appendingPathComponent("corrupt.zip")
        try Data("definitely not a zip".utf8).write(to: zip)
        let output = parent.appendingPathComponent("export", isDirectory: true)
        do {
            _ = try await CadExport.bundle(fromRecording: zip, to: output)
            XCTFail("corrupt zip should throw")
        } catch {}
        XCTAssertFalse(FileManager.default.fileExists(atPath: output.path))
    }

    // MARK: - Helpers

    private func manifest(_ output: URL) throws -> [String: Any] {
        try XCTUnwrap(JSONSerialization.jsonObject(
            with: Data(contentsOf: output.appendingPathComponent("manifest.json"))) as? [String: Any])
    }

    private func allFiles(in directory: URL) -> [URL] {
        let enumerator = FileManager.default.enumerator(at: directory, includingPropertiesForKeys: [.isRegularFileKey])
        var urls: [URL] = []
        while let url = enumerator?.nextObject() as? URL {
            if (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true { urls.append(url) }
        }
        return urls
    }

    private func jpeg(width: Int, height: Int) -> Data {
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: width, height: height))
        return renderer.jpegData(withCompressionQuality: 0.9) { context in
            UIColor.systemTeal.setFill()
            context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        }
    }

    private func makeDirectory() throws -> URL {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        return directory
    }
}
