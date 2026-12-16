import Compression
import XCTest
@testable import LidarScanner

final class HouseCaptureExportTests: XCTestCase {
    private let intrinsics = CameraIntrinsics(fx: 1500, fy: 1200, cx: 960, cy: 720,
                                              width: 1920, height: 1440)

    private func makeFrame() -> SensorFrame {
        SensorFrame(timestamp: 10, unixTime: 1_700_000_000, elapsedSeconds: 2.5,
                    pose: HouseCapture.identityToZone, intrinsics: intrinsics, imageOrientation: 1,
                    trackingState: "normal", worldMapping: "mapped",
                    exposureDurationSeconds: 0.01, exposureOffset: 0,
                    depthOffset: 0, depthBytes: 0, depthConfidenceBytes: 0, gps: nil)
    }

    private func summary() -> RecordingSummary {
        RecordingSummary(startedUnixTime: 0, endedUnixTime: 10, frameCount: 5,
                         droppedFrames: 0, droppedCaptureFrames: 0,
                         imageFormat: "jpeg", imageWidth: 1920, imageHeight: 1440,
                         depthWidth: 256, depthHeight: 192, depthFormat: "float32",
                         deviceModel: "iPhone Test", systemVersion: "iOS 17", appVersion: "1.0")
    }

    private func info(_ index: Int, segment: Int, elapsed: Double,
                      written: Bool = true) -> TrainingExport.FrameInfo {
        TrainingExport.FrameInfo(index: index, imageIndex: written ? index : -1, segment: segment,
                                 elapsedSeconds: elapsed, imageWritten: written)
    }

    // MARK: - Intrinsics

    func testIntrinsicsMatrixIsRowMajor() {
        XCTAssertEqual(HouseCaptureExport.intrinsicsMatrix(intrinsics),
                       [1500, 0, 0, 0, 1200, 0, 960, 720, 1])
    }

    func testDepthIntrinsicsScaleToDepthSize() {
        // 1500 * 256/1920 = 200, 1200 * 192/1440 = 160, 960 * 256/1920 = 128, 720 * 192/1440 = 96.
        XCTAssertEqual(HouseCaptureExport.scaledIntrinsics(intrinsics, width: 256, height: 192),
                       [200, 0, 0, 0, 160, 0, 128, 96, 1])
    }

    func testRGBIntrinsicsScaleTo640x480() {
        // 1500 * 640/1920 = 500, 1200 * 480/1440 = 400, 960 * 640/1920 = 320, 720 * 480/1440 = 240.
        XCTAssertEqual(HouseCaptureExport.scaledIntrinsics(intrinsics, width: 640, height: 480),
                       [500, 0, 0, 0, 400, 0, 320, 240, 1])
    }

    // MARK: - Float16

    func testHalfBitsMatchFloat16() {
        XCTAssertEqual(HouseCaptureExport.halfBits(1.0), Float16(1.0).bitPattern)
        XCTAssertEqual(HouseCaptureExport.halfBits(0.5), Float16(0.5).bitPattern)
        XCTAssertEqual(HouseCaptureExport.halfBits(0), Float16(0).bitPattern)
        XCTAssertEqual(HouseCaptureExport.halfBits(-2.0), Float16(-2).bitPattern)
    }

    func testHalfBitsZeroNonFiniteValues() {
        XCTAssertEqual(HouseCaptureExport.halfBits(.nan), 0)
        XCTAssertEqual(HouseCaptureExport.halfBits(.infinity), 0)
        XCTAssertEqual(HouseCaptureExport.halfBits(-.infinity), 0)
    }

    func testHalfFloatDataIsLittleEndian() {
        XCTAssertEqual([UInt8](HouseCaptureExport.halfFloatData([1.0])), [0x00, 0x3C])
        XCTAssertEqual([UInt8](HouseCaptureExport.halfFloatData([0.5, .nan])), [0x00, 0x38, 0x00, 0x00])
    }

    // MARK: - Raw DEFLATE

    func testRawDeflateRoundTrips() {
        let input = Data((0..<4096).map { UInt8(truncatingIfNeeded: $0 % 7) })
        let compressed = HouseCaptureExport.rawDeflate(input)
        var output = Data(count: input.count)
        let written = output.withUnsafeMutableBytes { destination in
            compressed.withUnsafeBytes { source in
                compression_decode_buffer(destination.bindMemory(to: UInt8.self).baseAddress!, input.count,
                                          source.bindMemory(to: UInt8.self).baseAddress!, compressed.count,
                                          nil, COMPRESSION_ZLIB)
            }
        }
        XCTAssertEqual(written, input.count)
        XCTAssertEqual(output, input)
        XCTAssertLessThan(compressed.count, input.count)
    }

    func testRawDeflateOfEmptyInputInflatesToNothing() {
        let compressed = HouseCaptureExport.rawDeflate(Data())
        var output = Data(count: 1)
        let written = output.withUnsafeMutableBytes { destination in
            compressed.withUnsafeBytes { source in
                compression_decode_buffer(destination.bindMemory(to: UInt8.self).baseAddress!, 1,
                                          source.bindMemory(to: UInt8.self).baseAddress!, compressed.count,
                                          nil, COMPRESSION_ZLIB)
            }
        }
        XCTAssertEqual(written, 0)
    }

    // MARK: - Selection

    func testSelectionKeepsTheLargestWrittenSegment() {
        let frames = [info(0, segment: 0, elapsed: 0), info(1, segment: 1, elapsed: 1),
                      info(2, segment: 1, elapsed: 3), info(3, segment: 1, elapsed: 5),
                      info(4, segment: 1, elapsed: 7), info(5, segment: 0, elapsed: 9)]
        let selection = HouseCaptureExport.selectPhotos(frames, maxPhotos: 3)
        XCTAssertEqual(selection?.segment, 1)
        XCTAssertEqual(selection?.frames.map(\.index), [1, 3, 4])
    }

    func testSelectionSubsampleKeepsFirstAndLast() {
        let frames = (0..<10).map { info($0, segment: 0, elapsed: Double($0)) }
        let selection = HouseCaptureExport.selectPhotos(frames, maxPhotos: 4)
        XCTAssertEqual(selection?.frames.map(\.index), [0, 3, 6, 9])
        XCTAssertEqual(selection?.frames.first?.index, 0)
        XCTAssertEqual(selection?.frames.last?.index, 9)
    }

    func testSelectionLeavesShortInputAlone() {
        let frames = (0..<3).map { info($0, segment: 0, elapsed: Double($0)) }
        XCTAssertEqual(HouseCaptureExport.selectPhotos(frames, maxPhotos: 300)?.frames.map(\.index), [0, 1, 2])
    }

    func testSelectionSkipsFramesWithoutImages() {
        let frames = [info(0, segment: 0, elapsed: 0, written: false),
                      info(1, segment: 0, elapsed: 1),
                      info(2, segment: 1, elapsed: 2, written: false)]
        XCTAssertEqual(HouseCaptureExport.selectPhotos(frames, maxPhotos: 300)?.frames.map(\.index), [1])
    }

    // MARK: - photos.json / depth frames.json

    func testPhotoKeepsTheStoredPoseAndWritesNulls() throws {
        let pose: [Float] = [0, 0, -1, 0,
                             0, 1, 0, 0,
                             1, 0, 0, 0,
                             4, 5, 6, 1]
        var frame = makeFrame()
        frame.pose = pose
        frame.imageOrientation = 6

        let photo = HouseCaptureExport.photo(file: "0000.jpg", frame: frame)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(photo)) as? [String: Any])

        XCTAssertEqual((json["transform"] as? [NSNumber])?.map(\.floatValue), pose)
        // Not uprighted: the camera z column is the stored one, not a rotated image axis.
        XCTAssertEqual(Array(pose[8..<11]), [1, 0, 0])
        XCTAssertEqual((json["intrinsics"] as? [NSNumber])?.map(\.floatValue),
                       [1500, 0, 0, 0, 1200, 0, 960, 720, 1])
        XCTAssertEqual(json["file"] as? String, "0000.jpg")
        XCTAssertEqual((json["room"] as? NSNumber)?.intValue, 0)
        XCTAssertEqual((json["timestamp"] as? NSNumber)?.doubleValue, 2.5)
        XCTAssertEqual((json["width"] as? NSNumber)?.intValue, 1920)
        XCTAssertEqual((json["height"] as? NSNumber)?.intValue, 1440)
        XCTAssertEqual(json["tracking"] as? String, "normal")
        XCTAssertEqual(json["manual"] as? Bool, false)
        XCTAssertEqual(json["camera"] as? String, "wide")
        XCTAssertEqual((json["pass"] as? NSNumber)?.intValue, 0)
        XCTAssertEqual(json["highRes"] as? Bool, false)
        XCTAssertEqual((json["exifOrientation"] as? NSNumber)?.intValue, 6)
        XCTAssertTrue(json["blurPixels"] is NSNull, "nil blurPixels must be written as null")

        let exposure = try XCTUnwrap(json["exposure"] as? [String: Any])
        XCTAssertEqual((exposure["durationSeconds"] as? NSNumber)?.doubleValue, 0.01)
        XCTAssertEqual(exposure["locked"] as? Bool, false)
        XCTAssertTrue(exposure["iso"] is NSNull)
        XCTAssertTrue(exposure["whiteBalanceGains"] is NSNull)
    }

    func testDepthFrameEntry() throws {
        let frame = makeFrame()
        let entry = HouseCaptureExport.depthFrame(stem: "00003", hasConfidence: false,
                                                 frame: frame, depthWidth: 256, depthHeight: 192)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(entry)) as? [String: Any])

        XCTAssertEqual(json["file"] as? String, "00003.f16z")
        XCTAssertTrue(json["confidence"] is NSNull, "no confidence file means null")
        XCTAssertEqual(json["rgb"] as? String, "depth/00003.jpg")
        XCTAssertEqual(json["camera"] as? String, "wide")
        XCTAssertEqual((json["width"] as? NSNumber)?.intValue, 256)
        XCTAssertEqual((json["height"] as? NSNumber)?.intValue, 192)
        XCTAssertEqual((json["transform"] as? [NSNumber])?.map(\.floatValue), frame.pose)
        XCTAssertEqual((json["intrinsics"] as? [NSNumber])?.map(\.floatValue),
                       [200, 0, 0, 0, 160, 0, 128, 96, 1])
        XCTAssertEqual((json["rgbIntrinsics"] as? [NSNumber])?.map(\.floatValue),
                       [500, 0, 0, 0, 400, 0, 320, 240, 1])

        let withConfidence = HouseCaptureExport.depthFrame(stem: "00003", hasConfidence: true,
                                                           frame: frame, depthWidth: 256, depthHeight: 192)
        XCTAssertEqual(withConfidence.confidence, "00003.conf")
    }

    // MARK: - manifest.json

    func testManifestDescribesTheSession() throws {
        let manifest = HouseCaptureExport.manifest(
            summary: summary(), segment: 2, segmentCount: 3, sourceFrameCount: 5,
            photoCount: 4, depthFrameCount: 2, hasWorldMap: false, hasDepth: true)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(manifest)) as? [String: Any])

        XCTAssertEqual(json["format"] as? String, HouseCapture.format)
        let converted = try XCTUnwrap(json["convertedFrom"] as? [String: Any])
        XCTAssertEqual(converted["app"] as? String, "lidar-scanner-ios Sensor Recording")
        XCTAssertEqual((converted["formatVersion"] as? NSNumber)?.intValue, 2)
        XCTAssertEqual(converted["converter"] as? String, "HouseCaptureExport")

        let device = try XCTUnwrap(json["device"] as? [String: Any])
        XCTAssertEqual(device["model"] as? String, "iPhone Test")
        XCTAssertEqual(device["systemVersion"] as? String, "iOS 17")

        let files = try XCTUnwrap(json["files"] as? [String: Any])
        XCTAssertEqual(files["photos"] as? String, "photos/photos.json")
        XCTAssertEqual(files["depth"] as? String, "depth/frames.json")
        XCTAssertEqual(files["structure"] as? String, "structure.json")
        XCTAssertTrue(files["mesh"] is NSNull)
        XCTAssertTrue(files["worldmap"] is NSNull)

        let alignment = try XCTUnwrap(json["alignment"] as? [String: Any])
        XCTAssertEqual(alignment["method"] as? String, "first")
        XCTAssertEqual((alignment["toZone"] as? [NSNumber])?.map(\.floatValue), HouseCapture.identityToZone)

        let worldMap = try XCTUnwrap(json["worldMap"] as? [String: Any])
        XCTAssertEqual(worldMap["status"] as? String, "unavailable")
        XCTAssertEqual(worldMap["note"] as? String, "No ARWorldMap in this recording.")

        let rooms = try XCTUnwrap(json["rooms"] as? [[String: Any]])
        XCTAssertEqual(rooms.count, 1)
        XCTAssertEqual((rooms[0]["index"] as? NSNumber)?.intValue, 0)
        XCTAssertEqual(rooms[0]["name"] as? String, "Room 1")
        XCTAssertEqual(rooms[0]["file"] as? String, "rooms/room-0.json")
        XCTAssertEqual((rooms[0]["photoCount"] as? NSNumber)?.intValue, 4)
        XCTAssertTrue(rooms[0]["photoCoverage"] is NSNull)

        let diagnostics = try XCTUnwrap(json["diagnostics"] as? [String: Any])
        XCTAssertEqual((diagnostics["sourceFrameCount"] as? NSNumber)?.intValue, 5)
        XCTAssertEqual((diagnostics["poseSegment"] as? NSNumber)?.intValue, 2)
        XCTAssertEqual((diagnostics["photosExported"] as? NSNumber)?.intValue, 4)
        XCTAssertEqual((diagnostics["depthFramesExported"] as? NSNumber)?.intValue, 2)
        let gaps = try XCTUnwrap(diagnostics["gaps"] as? [String])
        XCTAssertTrue(gaps.contains("RoomPlan structure not included (exported from Sensor Recording)"))
        XCTAssertTrue(gaps.contains("world map unavailable"))
        XCTAssertTrue(gaps.contains { $0.contains("pose segments") && $0.contains("segment 2") })
    }

    func testManifestNamesASavedWorldMap() throws {
        let manifest = HouseCaptureExport.manifest(
            summary: summary(), segment: 0, segmentCount: 1, sourceFrameCount: 5,
            photoCount: 1, depthFrameCount: 0, hasWorldMap: true, hasDepth: false)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(manifest)) as? [String: Any])

        let files = try XCTUnwrap(json["files"] as? [String: Any])
        XCTAssertEqual(files["worldmap"] as? String, HouseCaptureExport.worldMapFilename)
        let worldMap = try XCTUnwrap(json["worldMap"] as? [String: Any])
        XCTAssertEqual(worldMap["status"] as? String, "saved")
        XCTAssertTrue(worldMap["note"] is NSNull)
        let gaps = try XCTUnwrap((json["diagnostics"] as? [String: Any])?["gaps"] as? [String])
        XCTAssertFalse(gaps.contains("world map unavailable"))
        XCTAssertTrue(gaps.contains { $0.contains("depth.raw is missing") })
        XCTAssertFalse(gaps.contains { $0.contains("pose segments") })
    }
}
