import CoreLocation
import XCTest
@testable import LidarScanner

@MainActor
final class SensorRecordingTests: XCTestCase {
    func testFrameMetadataRoundTrips() throws {
        let frame = SensorFrame(timestamp: 123.456, unixTime: 1_770_000_000, videoSeconds: 1.5,
                                pose: (0..<16).map(Float.init),
                                intrinsics: CameraIntrinsics(fx: 1000, fy: 1000, cx: 480, cy: 360, width: 960, height: 720),
                                imageOrientation: 6, trackingState: "normal", worldMapping: "extending",
                                exposureDurationSeconds: 0.01, exposureOffset: 0.5,
                                depthOffset: 24, depthBytes: 256, depthConfidenceBytes: 64,
                                gps: SensorLocation(unixTime: 1_770_000_001, latitude: 22.3, longitude: 114.2,
                                                    horizontalAccuracy: 5, altitude: 10, verticalAccuracy: 3,
                                                    speed: 1.2, course: 90))
        let data = try JSONEncoder().encode(frame)
        let decoded = try JSONDecoder().decode(SensorFrame.self, from: data)
        XCTAssertEqual(decoded, frame)
    }

    func testDepthWriterHeaderAndFrames() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".raw")
        let writer = try DepthRecordingWriter(url: url, width: 4, height: 3)
        var first = [Float32](repeating: 0, count: 12)
        first[5] = 1.5
        let range = try writer.append(depth: first, confidence: [UInt8](repeating: 2, count: 12))
        XCTAssertEqual(range.offset, 16, "header is magic (8) + width (4) + height (4)")
        XCTAssertEqual(range.depthBytes, 48)
        XCTAssertEqual(range.confidenceBytes, 12)
        _ = try writer.append(depth: [Float32](repeating: 2, count: 12), confidence: nil)
        XCTAssertEqual(writer.frameCount, 2)
        try writer.finalize()

        let data = try Data(contentsOf: url)
        XCTAssertEqual(String(data: data[0..<8], encoding: .utf8), DepthRecordingWriter.magic)
        XCTAssertEqual(Array(data[8..<12]), [4, 0, 0, 0], "little-endian width")
        XCTAssertEqual(Array(data[12..<16]), [3, 0, 0, 0], "little-endian height")
        XCTAssertEqual(data.count, 16 + (48 + 12) + 48)
        let second = data[(16 + 60)..<(16 + 60 + 48)].withUnsafeBytes { $0.load(as: Float32.self) }
        XCTAssertEqual(second, 2, accuracy: 0.001)
    }

    func testZipBundlesDirectory() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try Data("frame".utf8).write(to: directory.appendingPathComponent("metadata.jsonl"))
        try Data([1, 2, 3]).write(to: directory.appendingPathComponent("depth.raw"))
        let destination = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".zip")
        try RecordingZip.zip(directory: directory, to: destination)
        let data = try Data(contentsOf: destination)
        XCTAssertGreaterThan(data.count, 0)
        XCTAssertEqual([UInt8](data.prefix(2)), [0x50, 0x4B], "a zip archive starts with PK")
        try? FileManager.default.removeItem(at: directory)
        try? FileManager.default.removeItem(at: destination)
    }

    func testRecordingZipListsInMyScans() {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let store = ScanStore(directory: directory)
        try? Data("zip".utf8).write(to: store.newScanURL(kind: .record).appendingPathExtension("zip"))
        store.reload()
        XCTAssertEqual(store.scans(of: .record).count, 1)
        XCTAssertEqual(store.scans(of: .record).first?.url.pathExtension.lowercased(), "zip")
    }

    func testNewScanURLUsesRecordingPrefix() {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let store = ScanStore(directory: directory)
        let url = store.newScanURL(kind: .record)
        XCTAssertTrue(url.lastPathComponent.hasPrefix("Recording "))
    }

    func testLocationSummaryFormatsAccuracy() {
        var location = SensorLocation(unixTime: 0, latitude: 22.3193, longitude: 114.1694,
                                      horizontalAccuracy: 5, altitude: 10, verticalAccuracy: 3, speed: 0, course: 0)
        XCTAssertEqual(location.summary, "22.319300, 114.169400 ±5 m")
        location.horizontalAccuracy = -1
        XCTAssertEqual(location.summary, "22.319300, 114.169400")
    }

    func testLocationFromCLLocation() {
        let coordinate = CLLocationCoordinate2D(latitude: 22.4, longitude: 114.3)
        let raw = CLLocation(coordinate: coordinate, altitude: 12, horizontalAccuracy: 8, verticalAccuracy: 4,
                             course: 45, speed: 2, timestamp: Date(timeIntervalSince1970: 1_770_000_002))
        let location = SensorLocation(location: raw)
        XCTAssertEqual(location.latitude, 22.4, accuracy: 1e-9)
        XCTAssertEqual(location.longitude, 114.3, accuracy: 1e-9)
        XCTAssertEqual(location.horizontalAccuracy, 8)
        XCTAssertEqual(location.unixTime, 1_770_000_002, accuracy: 0.001)
    }
}
