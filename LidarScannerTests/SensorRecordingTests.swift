import CoreLocation
import UIKit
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
                                                    speed: 1.2, course: 90), poseSegment: 2)
        let data = try JSONEncoder().encode(frame)
        let decoded = try JSONDecoder().decode(SensorFrame.self, from: data)
        XCTAssertEqual(decoded, frame)
    }

    func testPoseSegmentsSplitAtInterruptionAndRelocalization() {
        var segments = RecordingPoseSegments()
        XCTAssertEqual(segments.segmentForFrame(isRelocalizing: false), 0)
        segments.markInterruption()
        XCTAssertEqual(segments.segmentForFrame(isRelocalizing: false), 1)
        XCTAssertEqual(segments.segmentForFrame(isRelocalizing: true), 2)
        XCTAssertEqual(segments.segmentForFrame(isRelocalizing: true), 2)
        XCTAssertEqual(segments.segmentForFrame(isRelocalizing: false), 3)
    }

    func testFrameWallClockTimeExcludesDelegateDeliveryDelay() {
        let unixTime = RecordingFrameClock.unixTime(capturedAt: 10.100, sampledAt: 10.180, unixTime: 100.180)
        XCTAssertEqual(unixTime, 100.100, accuracy: 0.000_001)
        // The frame belongs to the earlier of fixes at 100.080 and 100.200.
        XCTAssertLessThan(unixTime, 100.140)
    }

    func testFrameEXIFUsesPhysicalOrientationWithInterfaceFallback() {
        XCTAssertEqual(SensorRecordingSession.exifOrientation(device: .landscapeLeft, interface: .portrait), 1)
        XCTAssertEqual(SensorRecordingSession.exifOrientation(device: .landscapeRight, interface: .portrait), 3)
        XCTAssertEqual(SensorRecordingSession.exifOrientation(device: .portrait, interface: .landscapeLeft), 6)
        XCTAssertEqual(SensorRecordingSession.exifOrientation(device: .portraitUpsideDown, interface: .portrait), 8)
        XCTAssertEqual(SensorRecordingSession.exifOrientation(device: .faceUp, interface: .portrait), 6)
        XCTAssertEqual(SensorRecordingSession.exifOrientation(device: .faceDown, interface: .landscapeLeft), 3)
        XCTAssertEqual(SensorRecordingSession.exifOrientation(device: .unknown, interface: .landscapeRight), 1)
        XCTAssertEqual(SensorRecordingSession.exifOrientation(device: .unknown, interface: .unknown), 6)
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
        XCTAssertThrowsError(try RecordingZip.zip(directory: directory, to: destination))
        XCTAssertEqual(try Data(contentsOf: destination), data)
        try? FileManager.default.removeItem(at: directory)
        try? FileManager.default.removeItem(at: destination)
    }

    func testRecordingZipListsInMyScans() {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let store = ScanStore(directory: directory)
        try? Data("zip".utf8).write(to: store.newScanURL(kind: .record))
        store.reload()
        XCTAssertEqual(store.scans(of: .record).count, 1)
        XCTAssertEqual(store.scans(of: .record).first?.url.pathExtension.lowercased(), "zip")
    }

    func testOutOfSpaceDuringZIPKeepsFinalizedFiles() throws {
        let parent = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: parent) }
        let working = parent.appendingPathComponent(".capture", isDirectory: true)
        try FileManager.default.createDirectory(at: working, withIntermediateDirectories: false)
        let video = Data("finalized video".utf8)
        try video.write(to: working.appendingPathComponent("video.mp4"))
        let destination = parent.appendingPathComponent("Recording test.zip")

        XCTAssertThrowsError(try RecordingArchive.publish(directory: working, to: destination) { _, _ in
            throw CocoaError(.fileWriteOutOfSpace)
        }) {
            guard let error = $0 as? RecordingArchive.RecoveryError else {
                return XCTFail("Unexpected error: \($0)")
            }
            XCTAssertFalse(error.recoveryDirectory.lastPathComponent.hasPrefix("."))
            XCTAssertEqual(try? Data(contentsOf: error.recoveryDirectory.appendingPathComponent("video.mp4")), video)
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: destination.path))
    }

    func testLaunchReconcilesOnlyAbandonedRecordingWork() throws {
        let scans = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: scans) }
        let incomplete = try RecordingArchive.makeWorkingDirectory(in: scans)
        let finalized = try RecordingArchive.makeWorkingDirectory(in: scans)
        let stagedZIP = incomplete.deletingLastPathComponent().appendingPathComponent(UUID().uuidString + ".zip")
        let unrelated = scans.appendingPathComponent(".\(UUID().uuidString)", isDirectory: true)
        let legacy = scans.appendingPathComponent(".\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: unrelated, withIntermediateDirectories: false)
        try FileManager.default.createDirectory(at: legacy, withIntermediateDirectories: false)
        let archive = scans.appendingPathComponent("Recording saved.zip")
        let video = finalized.appendingPathComponent("video.mp4")
        for file in [incomplete.appendingPathComponent("depth.raw"), stagedZIP, archive,
                     finalized.appendingPathComponent("summary.json"), video,
                     legacy.appendingPathComponent("metadata.jsonl"), legacy.appendingPathComponent("gps.jsonl")] {
            try Data("fixture".utf8).write(to: file)
        }

        RecordingArchive.reconcileAbandonedWork(in: scans)

        for removed in [incomplete, finalized, stagedZIP, legacy] {
            XCTAssertFalse(FileManager.default.fileExists(atPath: removed.path))
        }
        let recovered = scans.appendingPathComponent("Recovered Recording \(finalized.lastPathComponent)", isDirectory: true)
        XCTAssertEqual(try Data(contentsOf: recovered.appendingPathComponent("video.mp4")), Data("fixture".utf8))
        XCTAssertTrue(FileManager.default.fileExists(atPath: unrelated.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: archive.path))
    }

    func testLaunchRecoversCompleteSourceStreamsFromInterruptedAlignment() throws {
        let scans = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: scans) }
        let working = try RecordingArchive.makeWorkingDirectory(in: scans)
        let writer = try RecordingBundleWriter(directory: working)
        let video = Data("finalized video".utf8)
        try video.write(to: working.appendingPathComponent("video.mp4"))
        writer.write(frame(101), depth: RecordingDepth(values: [1], confidence: nil, width: 1, height: 1))
        writer.writeLocations([fix(102)], in: 100...140)
        let partial = working.appendingPathComponent("aligned.jsonl")
        try Data("{".utf8).write(to: partial)
        XCTAssertThrowsError(try writer.finalize(summary(frameCount: 1)))

        RecordingArchive.reconcileAbandonedWork(in: scans)

        XCTAssertFalse(FileManager.default.fileExists(atPath: working.path))
        let recovered = scans.appendingPathComponent("Recovered Recording \(working.lastPathComponent)", isDirectory: true)
        XCTAssertFalse(FileManager.default.fileExists(atPath: recovered.appendingPathComponent("aligned.jsonl").path))
        XCTAssertEqual(try Data(contentsOf: recovered.appendingPathComponent("video.mp4")), video)
        let frames: [SensorFrame] = try readLines("metadata.jsonl", from: recovered)
        let locations: [SensorLocation] = try readLines("gps.jsonl", from: recovered)
        XCTAssertEqual(frames.map(\.unixTime), [101])
        XCTAssertNil(frames.first?.gps)
        XCTAssertEqual(locations.map(\.unixTime), [102])
    }

    func testNewScanURLUsesRecordingPrefix() {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let store = ScanStore(directory: directory)
        let url = store.newScanURL(kind: .record)
        XCTAssertTrue(url.lastPathComponent.hasPrefix("Recording "))
    }

    func testRecordingURLsAreUniqueZIPsAndDeletionLeavesOtherFiles() throws {
        let directory = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = ScanStore(directory: directory)
        let date = Date(timeIntervalSince1970: 1_770_000_000)
        let zip = store.newScanURL(kind: .record, date: date)
        let base = zip.deletingPathExtension()
        let model = base.appendingPathExtension("usdz")
        let stl = base.appendingPathExtension("stl")
        let gcode = base.appendingPathExtension("gcode")
        for file in [zip, model, stl, gcode] { try Data("fixture".utf8).write(to: file) }
        let next = store.newScanURL(kind: .record, date: date)
        XCTAssertEqual(zip.pathExtension, "zip")
        XCTAssertEqual(next.pathExtension, "zip")
        XCTAssertNotEqual(next, zip)
        store.reload()
        XCTAssertEqual(store.scans(of: .object).first?.url, model)
        try store.delete(XCTUnwrap(store.scans(of: .record).first))
        XCTAssertFalse(FileManager.default.fileExists(atPath: zip.path))
        for file in [model, stl, gcode] {
            XCTAssertTrue(FileManager.default.fileExists(atPath: file.path))
        }
    }

    func testBundleAlignsEveryFrameWithNearestInWindowFix() throws {
        let directory = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let writer = try RecordingBundleWriter(directory: directory)
        try Data("video".utf8).write(to: directory.appendingPathComponent("video.mp4"))

        let window = 100.0...140.0
        writer.writeLocations([fix(99), fix(130), fix(110)], in: window)
        writer.writeLocations([fix(115, accuracy: -1), fix(141)], in: window)
        let times: [Double] = [101, 110, 120, 126, 139]
        let depth = RecordingDepth(values: [1.5], confidence: [2], width: 1, height: 1)
        for index in 0..<300 {
            writer.write(frame(times[index % times.count], videoFrameWritten: index != 3), depth: depth)
        }
        try writer.finalize(summary(frameCount: 300))

        let locations: [SensorLocation] = try readLines("gps.jsonl", from: directory)
        XCTAssertEqual(locations.map(\.unixTime), [130, 110])
        let frames: [SensorFrame] = try readLines("metadata.jsonl", from: directory)
        XCTAssertEqual(frames.count, 300)
        let expected: [Double] = [110, 110, 110, 130, 130]
        XCTAssertEqual(frames.map { $0.gps?.unixTime }, (0..<300).map { expected[$0 % expected.count] })
        XCTAssertFalse(frames[3].videoFrameWritten)
        XCTAssertEqual(frames.last?.depthOffset, 16 + 299 * 5)
        let savedSummary = try JSONDecoder().decode(RecordingSummary.self,
                                                   from: Data(contentsOf: directory.appendingPathComponent("summary.json")))
        XCTAssertEqual(savedSummary.startLocation?.unixTime, 110)
        XCTAssertEqual(savedSummary.endLocation?.unixTime, 130)
        XCTAssertEqual(savedSummary.depthWidth, 1)
    }

    func testBundleDoesNotFinalizeWithoutVideoOrDepth() throws {
        let directory = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let writer = try RecordingBundleWriter(directory: directory)
        defer { writer.close() }
        writer.write(frame(101), depth: nil)
        XCTAssertThrowsError(try writer.finalize(summary(frameCount: 1))) {
            guard case RecordingFileError.missingOutput("LiDAR depth") = $0 else {
                return XCTFail("Unexpected error: \($0)")
            }
        }
        writer.write(frame(102), depth: RecordingDepth(values: [1], confidence: nil, width: 1, height: 1))
        XCTAssertThrowsError(try writer.finalize(summary(frameCount: 2))) {
            guard case RecordingFileError.missingOutput("video.mp4") = $0 else {
                return XCTFail("Unexpected error: \($0)")
            }
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: directory.appendingPathComponent("summary.json").path))
    }

    func testBundleDoesNotSwallowMetadataEncodingFailure() throws {
        let directory = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let writer = try RecordingBundleWriter(directory: directory)
        defer { writer.close() }
        writer.write(frame(.nan), depth: nil)
        XCTAssertThrowsError(try writer.finalize(summary(frameCount: 1))) {
            XCTAssertTrue($0 is EncodingError)
        }
    }

    func testBundleFinalizesWithoutGPSPermissionOrFixes() throws {
        let directory = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let writer = try RecordingBundleWriter(directory: directory)
        try Data("video".utf8).write(to: directory.appendingPathComponent("video.mp4"))
        writer.write(frame(101), depth: RecordingDepth(values: [1], confidence: nil, width: 1, height: 1))
        try writer.finalize(summary(frameCount: 1))
        XCTAssertTrue(try Data(contentsOf: directory.appendingPathComponent("gps.jsonl")).isEmpty)
        let frames: [SensorFrame] = try readLines("metadata.jsonl", from: directory)
        XCTAssertEqual(frames.count, 1)
        XCTAssertNil(frames.first?.gps)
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

    private func makeDirectory() throws -> URL {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        return directory
    }

    private func fix(_ time: Double, accuracy: Double = 5) -> SensorLocation {
        SensorLocation(unixTime: time, latitude: 22, longitude: 114, horizontalAccuracy: accuracy,
                       altitude: 10, verticalAccuracy: 3, speed: 1, course: 90)
    }

    private func frame(_ time: Double, videoFrameWritten: Bool = true) -> SensorFrame {
        SensorFrame(timestamp: time, unixTime: time, videoSeconds: 0, pose: (0..<16).map(Float.init),
                    intrinsics: CameraIntrinsics(fx: 1, fy: 1, cx: 0, cy: 0, width: 1, height: 1),
                    imageOrientation: 6, trackingState: "normal", worldMapping: "mapped",
                    exposureDurationSeconds: 0.01, exposureOffset: 0, depthOffset: 0, depthBytes: 0,
                    depthConfidenceBytes: 0, gps: nil, videoFrameWritten: videoFrameWritten)
    }

    private func summary(frameCount: Int) -> RecordingSummary {
        RecordingSummary(startedUnixTime: 100, endedUnixTime: 140, frameCount: frameCount, droppedFrames: 1,
                         droppedCaptureFrames: 0, videoCodec: "hevc", videoWidth: 1, videoHeight: 1,
                         videoOrientationDegrees: 90, depthWidth: 0, depthHeight: 0, depthFormat: "LSDEPTH1",
                         deviceModel: "", systemVersion: "", appVersion: "", startLocation: nil, endLocation: nil)
    }

    private func readLines<T: Decodable>(_ name: String, from directory: URL) throws -> [T] {
        let data = try Data(contentsOf: directory.appendingPathComponent(name))
        return try data.split(separator: 0x0a).map { try JSONDecoder().decode(T.self, from: Data($0)) }
    }
}
