import UIKit
import XCTest
@testable import LidarScanner

final class TrainingExportTests: XCTestCase {
    func testNerfstudioIgnoresCorruptDepthEntries() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let depth = Data("unused depth stream".utf8)
        let zip = try makeRecording(in: root, extraEntries: [
            .init(name: "Recording/depth.raw", data: depth)
        ])
        var archive = try Data(contentsOf: zip)
        let depthPayload = try XCTUnwrap(archive.range(of: depth))
        archive[depthPayload.lowerBound] ^= 1
        try archive.write(to: zip)
        XCTAssertThrowsError(try RecordingUnzip.extract(zip, to: root.appendingPathComponent("Full"))) {
            guard case RecordingUnzip.ExtractError.corrupt(let detail) = $0 else {
                return XCTFail("Expected corrupt depth payload, got \($0)")
            }
            XCTAssertTrue(detail.contains("depth.raw"))
        }

        let output = root.appendingPathComponent("Training")
        let result = try await TrainingExport.nerfstudio(fromRecording: zip, to: output)
        XCTAssertEqual(result.frameCount, 1)
        XCTAssertTrue(FileManager.default.fileExists(atPath: output.appendingPathComponent("images/000000.jpg").path))
    }

    private func makeRecording(in root: URL, extraEntries: [SpaceScanUpright.Entry] = []) throws -> URL {
        let image = UIGraphicsImageRenderer(size: CGSize(width: 8, height: 8)).image { context in
            context.fill(CGRect(x: 0, y: 0, width: 8, height: 8))
        }
        let frame = SensorFrame(timestamp: 10, unixTime: 10, elapsedSeconds: 0,
                                pose: HouseCapture.identityToZone, intrinsics: intrinsics, imageOrientation: 1,
                                trackingState: "normal", worldMapping: "mapped",
                                exposureDurationSeconds: 0.01, exposureOffset: 0, depthOffset: 0,
                                depthBytes: 0, depthConfidenceBytes: 0, gps: nil)
        var metadata = try JSONEncoder().encode(frame)
        metadata.append(0x0a)
        let zip = root.appendingPathComponent("recording.zip")
        try SpaceScanUpright.storedArchive([
            .init(name: "Recording/metadata.jsonl", data: metadata),
            .init(name: "Recording/frames/000000.jpg", data: try XCTUnwrap(image.jpegData(compressionQuality: 0.9)))
        ] + extraEntries).write(to: zip)
        return zip
    }

    // MARK: - Segment and subsample selection

    private func info(_ index: Int, segment: Int, elapsed: Double,
                      written: Bool = true) -> TrainingExport.FrameInfo {
        TrainingExport.FrameInfo(index: index, imageIndex: written ? index : -1, segment: segment,
                                 elapsedSeconds: elapsed, imageWritten: written)
    }

    func testKeepsLargestWrittenSegment() {
        let frames = [info(0, segment: 0, elapsed: 0), info(1, segment: 1, elapsed: 1),
                      info(2, segment: 1, elapsed: 2), info(3, segment: 1, elapsed: 3),
                      info(4, segment: 0, elapsed: 4)]
        let selection = TrainingExport.selectFrames(frames)
        XCTAssertEqual(selection?.segment, 1)
        XCTAssertEqual(selection?.frames.map(\.index), [1, 2, 3])
    }

    func testUnwrittenFramesDoNotCountTowardsSegmentSize() {
        let frames = [info(0, segment: 0, elapsed: 0, written: false), info(1, segment: 0, elapsed: 1),
                      info(2, segment: 1, elapsed: 2, written: false), info(3, segment: 1, elapsed: 3, written: false)]
        let selection = TrainingExport.selectFrames(frames)
        XCTAssertEqual(selection?.segment, 0)
        XCTAssertEqual(selection?.frames.map(\.index), [1])
    }

    func testSegmentTiesGoToLowestSegment() {
        let frames = [info(0, segment: 2, elapsed: 0), info(1, segment: 1, elapsed: 1)]
        XCTAssertEqual(TrainingExport.selectFrames(frames)?.segment, 1)
    }

    func testFramesAreSortedByElapsedTime() {
        let frames = [info(0, segment: 0, elapsed: 9), info(1, segment: 0, elapsed: 1),
                      info(2, segment: 0, elapsed: 5)]
        XCTAssertEqual(TrainingExport.selectFrames(frames)?.frames.map(\.index), [1, 2, 0])
    }

    func testSubsampleKeepsFirstAndLastEvenly() {
        let frames = (0..<10).map { info($0, segment: 0, elapsed: Double($0)) }
        XCTAssertEqual(TrainingExport.selectFrames(frames, maxFrames: 4)?.frames.map(\.index), [0, 3, 6, 9])
    }

    func testSubsampleRoundsUnevenSpacing() {
        let frames = (0..<11).map { info($0, segment: 0, elapsed: Double($0)) }
        XCTAssertEqual(TrainingExport.selectFrames(frames, maxFrames: 4)?.frames.map(\.index), [0, 3, 7, 10])
    }

    func testSubsampleLeavesShortInputAlone() {
        let frames = (0..<3).map { info($0, segment: 0, elapsed: Double($0)) }
        XCTAssertEqual(TrainingExport.selectFrames(frames, maxFrames: 5)?.frames.map(\.index), [0, 1, 2])
        XCTAssertEqual(TrainingExport.selectFrames(frames, maxFrames: 1)?.frames.map(\.index), [0])
    }

    func testNoWrittenFramesSelectsNothing() {
        XCTAssertNil(TrainingExport.selectFrames([info(0, segment: 0, elapsed: 0, written: false)]))
    }

    // MARK: - transforms.json

    private let intrinsics = CameraIntrinsics(fx: 1000, fy: 900, cx: 480, cy: 360, width: 960, height: 720)

    private func frame(_ path: String, translation: [Float] = [0, 0, 0], orientation: Int = 1,
                       intrinsics: CameraIntrinsics? = nil) -> TrainingExport.TrainingFrame {
        var transform = TrainingExport.trainingPose(
            [1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1], exifOrientation: orientation)
        transform[12] = translation[0]
        transform[13] = translation[1]
        transform[14] = translation[2]
        return TrainingExport.TrainingFrame(filePath: path, transform: transform,
                                            intrinsics: intrinsics ?? self.intrinsics)
    }

    private func json(_ frames: [TrainingExport.TrainingFrame]) throws -> [String: Any] {
        try XCTUnwrap(JSONSerialization.jsonObject(with: TrainingExport.transformsJSON(frames: frames)) as? [String: Any])
    }

    private func entries(_ document: [String: Any]) throws -> [[String: Any]] {
        try XCTUnwrap(document["frames"] as? [[String: Any]])
    }

    private func matrix(_ entry: [String: Any]) throws -> [[Double]] {
        try XCTUnwrap(entry["transform_matrix"] as? [[NSNumber]]).map { $0.map(\.doubleValue) }
    }

    func testTransformsJSONSharesIntrinsicsAtTopLevel() throws {
        let document = try json([frame("images/000000.jpg"), frame("images/000001.jpg")])
        XCTAssertEqual(document["camera_model"] as? String, "OPENCV")
        XCTAssertEqual((document["fl_x"] as? NSNumber)?.doubleValue, 1000)
        XCTAssertEqual((document["fl_y"] as? NSNumber)?.doubleValue, 900)
        XCTAssertEqual((document["cx"] as? NSNumber)?.doubleValue, 480)
        XCTAssertEqual((document["cy"] as? NSNumber)?.doubleValue, 360)
        XCTAssertEqual((document["w"] as? NSNumber)?.intValue, 960)
        XCTAssertEqual((document["h"] as? NSNumber)?.intValue, 720)

        let frames = try entries(document)
        XCTAssertEqual(frames.count, 2)
        XCTAssertEqual(frames[0]["file_path"] as? String, "images/000000.jpg")
        XCTAssertEqual(frames[1]["file_path"] as? String, "images/000001.jpg")
        XCTAssertNil(frames[0]["fl_x"], "shared intrinsics live at the top level only")
    }

    func testTransformMatrixIsRowMajor() throws {
        // Column-major: column 0 = (1,2,3), column 1 = (4,5,6), column 2 = (7,8,9), translation (10,11,12).
        let transform: [Float] = [1, 2, 3, 0, 4, 5, 6, 0, 7, 8, 9, 0, 10, 11, 12, 1]
        let document = try json([TrainingExport.TrainingFrame(filePath: "images/000000.jpg",
                                                              transform: transform,
                                                              intrinsics: intrinsics)])
        let rows = try matrix(XCTUnwrap(entries(document).first))
        XCTAssertEqual(rows[0], [1, 4, 7, 10])
        XCTAssertEqual(rows[1], [2, 5, 8, 11])
        XCTAssertEqual(rows[2], [3, 6, 9, 12])
        XCTAssertEqual(rows[3], [0, 0, 0, 1])
    }

    func testUprightPoseKeepsCameraRightAlongWorldX() throws {
        let rows = try matrix(XCTUnwrap(entries(try json([frame("images/000000.jpg", orientation: 1)])).first))
        XCTAssertEqual([rows[0][0], rows[1][0], rows[2][0]], [1, 0, 0])
    }

    func testPortraitPosePointsCameraRightAlongWorldUp() throws {
        // EXIF 6 turns the frame upright: image right becomes world +Z, image up becomes -X.
        let rows = try matrix(XCTUnwrap(entries(try json([frame("images/000000.jpg", orientation: 6)])).first))
        XCTAssertEqual([rows[0][0], rows[1][0], rows[2][0]], [0, 0, 1])
        XCTAssertEqual([rows[0][1], rows[1][1], rows[2][1]], [-1, 0, 0])
    }

    func testTrainingPoseAppliesTheWorldRotationOutsideTheCameraRotation() {
        // Camera uprighting right-multiplies (pose · M), the world rotation left-multiplies
        // (G · pose): the result must be G · pose · M. Applying M on the world side would
        // rotate the camera about a world axis instead of its own, which tilts the view.
        let c = Float(0.5).squareRoot()
        let tilted: [Float] = [1, 0, 0, 0,
                               0, c, c, 0,
                               0, -c, c, 0,
                               1, 2, 3, 1]
        let expected = TrainingPose.blenderCameraToWorld(
            arkitPose: TrainingPose.uprightCamera(arkitPose: tilted, exifOrientation: 6))
        XCTAssertEqual(TrainingExport.trainingPose(tilted, exifOrientation: 6), expected)
        // The camera keeps its view direction; a world-side camera rotation would change it.
        XCTAssertEqual(Array(expected[8..<11]),
                       Array(TrainingPose.blenderCameraToWorld(arkitPose: tilted)[8..<11]))
    }

    func testDifferingIntrinsicsGoIntoEveryFrame() throws {
        let other = CameraIntrinsics(fx: 500, fy: 500, cx: 100, cy: 100, width: 200, height: 200)
        let document = try json([frame("images/000000.jpg"), frame("images/000001.jpg", intrinsics: other)])
        XCTAssertNil(document["fl_x"], "no top-level intrinsics when frames disagree")
        XCTAssertEqual(document["camera_model"] as? String, "PINHOLE")
        let frames = try entries(document)
        XCTAssertEqual((frames[0]["fl_x"] as? NSNumber)?.doubleValue, 1000)
        XCTAssertEqual((frames[0]["h"] as? NSNumber)?.intValue, 720)
        XCTAssertEqual((frames[1]["fl_x"] as? NSNumber)?.doubleValue, 500)
        XCTAssertEqual((frames[1]["w"] as? NSNumber)?.intValue, 200)
    }

    func testTransformsJSONNeedsAFrame() {
        XCTAssertThrowsError(try TrainingExport.transformsJSON(frames: []))
    }

    // MARK: - Sparse points

    func testSparsePointsPLYHeaderAndVertices() {
        let lines = TrainingExport.sparsePointsPLY(points: [[1, 2, 3], [4, 5, 6]])
            .split(separator: "\n", omittingEmptySubsequences: false)
            .map(String.init)
        XCTAssertEqual(Array(lines.prefix(7)), [
            "ply", "format ascii 1.0", "element vertex 2",
            "property float x", "property float y", "property float z", "end_header"
        ])
        XCTAssertEqual(lines[7], "1.000000 2.000000 3.000000")
        XCTAssertEqual(lines[8], "4.000000 5.000000 6.000000")
        XCTAssertEqual(lines[9], "", "file ends with a newline")
    }

    func testWorldPointUsesTheSameRotationAsThePoses() {
        // TrainingPose maps world +Y to +Z and +Z to -Y: (x, y, z) -> (x, -z, y).
        XCTAssertEqual(TrainingExport.rotatedWorldPoint([1, 2, 3]), [1, -3, 2])
        XCTAssertEqual(TrainingExport.rotatedWorldPoint([0, 1, 0]), [0, 0, 1])
        XCTAssertEqual(TrainingExport.rotatedWorldPoint([0, 0, 1]), [0, -1, 0])
    }
}
