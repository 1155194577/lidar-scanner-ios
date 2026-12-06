import Combine
import CoreLocation
import Foundation

/// One line of `metadata.jsonl`: everything the sensors said about a single captured frame.
/// ARKit runs in sensor orientation (landscape), like every other capture mode here; the
/// `imageOrientation` field says how to rotate the frame upright.
struct SensorFrame: Codable, Equatable {
    /// ARKit frame timestamp (seconds since system boot; monotonic within a recording).
    var timestamp: Double
    /// Wall-clock time of the frame, so the video lines up with the GPS log.
    var unixTime: Double
    /// Seconds since the recording started; matches the video track's presentation time.
    var videoSeconds: Double
    /// Column-major camera-to-world transform (4 x 4), world +Y up, like the other capture modes.
    var pose: [Float]
    var intrinsics: CameraIntrinsics
    /// EXIF orientation (1, 3, 6 or 8) that makes the sensor-landscape frame upright.
    var imageOrientation: Int
    var trackingState: String
    var worldMapping: String
    var exposureDurationSeconds: Double
    var exposureOffset: Float
    /// Byte range of this frame's depth in `depth.raw`; offset is where the float32 metres start.
    var depthOffset: Int
    var depthBytes: Int
    var depthConfidenceBytes: Int
    /// Nearest GPS fix at capture time; nil while location is unavailable.
    var gps: SensorLocation?
    /// Whether this frame was also accepted by the video encoder.
    var videoFrameWritten = true
    /// Camera poses should only be compared within the same segment.
    var poseSegment = 0
}

struct RecordingPoseSegments {
    private var segment = 0
    private var interrupted = false
    private var previousRelocalizing: Bool?

    mutating func markInterruption() { interrupted = true }

    mutating func segmentForFrame(isRelocalizing: Bool) -> Int {
        if interrupted || previousRelocalizing.map({ $0 != isRelocalizing }) == true {
            segment += 1
        }
        interrupted = false
        previousRelocalizing = isRelocalizing
        return segment
    }
}

enum RecordingFrameClock {
    static func unixTime(capturedAt frameUptime: TimeInterval, sampledAt uptime: TimeInterval,
                         unixTime: TimeInterval) -> TimeInterval {
        unixTime - (uptime - frameUptime)
    }
}

/// One GPS fix, written as a line of `gps.jsonl` and embedded into nearby frames.
struct SensorLocation: Codable, Equatable {
    var unixTime: Double
    var latitude: Double
    var longitude: Double
    var horizontalAccuracy: Double
    var altitude: Double
    var verticalAccuracy: Double
    var speed: Double
    var course: Double

    /// "37.774900, -122.419400 ±5 m" for the recording screen.
    var summary: String {
        let accuracy = horizontalAccuracy >= 0 ? String(format: " ±%.0f m", horizontalAccuracy) : ""
        return String(format: "%.6f, %.6f", latitude, longitude) + accuracy
    }
}

extension SensorLocation {
    init(location: CLLocation) {
        unixTime = location.timestamp.timeIntervalSince1970
        latitude = location.coordinate.latitude
        longitude = location.coordinate.longitude
        horizontalAccuracy = location.horizontalAccuracy
        altitude = location.altitude
        verticalAccuracy = location.verticalAccuracy
        speed = location.speed
        course = location.course
    }
}

/// Written when the recording stops, describing the whole bundle.
struct RecordingSummary: Codable {
    var startedUnixTime: Double
    var endedUnixTime: Double
    var frameCount: Int
    var droppedFrames: Int
    var droppedCaptureFrames: Int
    var videoCodec: String
    var videoWidth: Int
    var videoHeight: Int
    var videoOrientationDegrees: Double
    var depthWidth: Int
    var depthHeight: Int
    /// Metres, float32, row-major, one frame after another; byte offsets are in `metadata.jsonl`.
    var depthFormat: String
    var deviceModel: String
    var systemVersion: String
    var appVersion: String
    var startLocation: SensorLocation?
    var endLocation: SensorLocation?
}

/// Appends depth frames to `depth.raw`: an 8-byte magic, UInt32 little-endian width and height,
/// then per frame the float32 metres row-major followed by the ARKit confidence bytes (0 low,
/// 1 medium, 2 high, 255 none), same layout as the depth map.
final class DepthRecordingWriter {
    static let magic = "LSDEPTH1"
    let width: Int
    let height: Int
    private(set) var frameCount = 0
    private var file: FileHandle

    init(url: URL, width: Int, height: Int) throws {
        self.width = width
        self.height = height
        file = try openRecordingFile(at: url)
        var header = Data(Self.magic.utf8)
        header.append(contentsOf: withUnsafeBytes(of: UInt32(width).littleEndian) { Data($0) })
        header.append(contentsOf: withUnsafeBytes(of: UInt32(height).littleEndian) { Data($0) })
        try file.write(contentsOf: header)
    }

    /// Writes one frame and returns the byte range to record in `SensorFrame`.
    func append(depth: [Float32], confidence: [UInt8]?) throws -> (offset: Int, depthBytes: Int, confidenceBytes: Int) {
        guard depth.count == width * height, confidence == nil || confidence?.count == depth.count else {
            throw RecordingFileError.invalidDepth
        }
        let offset = Int(try file.offset())
        try file.write(contentsOf: depth.withUnsafeBufferPointer { Data(buffer: $0) })
        let depthBytes = depth.count * MemoryLayout<Float32>.size
        var confidenceBytes = 0
        if let confidence {
            try file.write(contentsOf: confidence.withUnsafeBufferPointer { Data(buffer: $0) })
            confidenceBytes = confidence.count
        }
        frameCount += 1
        return (offset, depthBytes, confidenceBytes)
    }

    func finalize() throws { try file.close() }
}

enum RecordingFileError: LocalizedError {
    case invalidDepth
    case incompleteMetadata
    case missingOutput(String)

    var errorDescription: String? {
        switch self {
        case .invalidDepth: return "The LiDAR depth dimensions changed or did not match the frame."
        case .incompleteMetadata: return "The recording's frame metadata is incomplete."
        case .missingOutput(let file): return "The recording did not produce \(file)."
        }
    }
}

private func openRecordingFile(at url: URL) throws -> FileHandle {
    try Data().write(to: url, options: .withoutOverwriting)
    return try FileHandle(forWritingTo: url)
}

struct RecordingDepth {
    let values: [Float32]
    let confidence: [UInt8]?
    let width: Int
    let height: Int
}

/// Used on the recording I/O queue once capture starts.
final class RecordingBundleWriter {
    static let summaryFilename = "summary.json"
    static let alignmentFilename = "aligned.jsonl"

    private let directory: URL
    private let metadataURL: URL
    private var metadataFile: FileHandle?
    private var gpsFile: FileHandle?
    private var depthWriter: DepthRecordingWriter?
    private let encoder = JSONEncoder()
    private var firstError: Error?
    private var frameCount = 0
    private var fixes: [SensorLocation] = []

    init(directory: URL) throws {
        self.directory = directory
        metadataURL = directory.appendingPathComponent("metadata.jsonl")
        metadataFile = try openRecordingFile(at: metadataURL)
        gpsFile = try openRecordingFile(at: directory.appendingPathComponent("gps.jsonl"))
    }

    func write(_ sensorFrame: SensorFrame, depth: RecordingDepth?) {
        guard firstError == nil else { return }
        do {
            var frame = sensorFrame
            if let depth {
                let writer = try depthWriter ?? DepthRecordingWriter(url: directory.appendingPathComponent("depth.raw"),
                                                                    width: depth.width, height: depth.height)
                depthWriter = writer
                guard writer.width == depth.width, writer.height == depth.height else {
                    throw RecordingFileError.invalidDepth
                }
                let range = try writer.append(depth: depth.values, confidence: depth.confidence)
                frame.depthOffset = range.offset
                frame.depthBytes = range.depthBytes
                frame.depthConfidenceBytes = range.confidenceBytes
            }
            guard let metadataFile else { throw RecordingFileError.missingOutput("metadata.jsonl") }
            try writeLine(frame, to: metadataFile)
            frameCount += 1
        } catch {
            firstError = error
        }
    }

    func writeLocations(_ locations: [SensorLocation], in window: ClosedRange<Double>) {
        guard firstError == nil else { return }
        do {
            guard let gpsFile else { throw RecordingFileError.missingOutput("gps.jsonl") }
            for fix in locations where fix.horizontalAccuracy >= 0 && window.contains(fix.unixTime) {
                try writeLine(fix, to: gpsFile)
                fixes.append(fix)
            }
        } catch {
            firstError = error
        }
    }

    func finalize(_ baseSummary: RecordingSummary) throws {
        if let firstError { throw firstError }
        guard frameCount > 0, frameCount == baseSummary.frameCount else { throw RecordingFileError.incompleteMetadata }
        guard let depthWriter, depthWriter.frameCount > 0 else { throw RecordingFileError.missingOutput("LiDAR depth") }
        let video = directory.appendingPathComponent("video.mp4")
        guard let bytes = try? video.resourceValues(forKeys: [.fileSizeKey]).fileSize, bytes > 0 else {
            throw RecordingFileError.missingOutput("video.mp4")
        }

        try depthWriter.finalize()
        self.depthWriter = nil
        try metadataFile?.close()
        metadataFile = nil
        try gpsFile?.close()
        gpsFile = nil

        var summary = baseSummary
        summary.depthWidth = depthWriter.width
        summary.depthHeight = depthWriter.height
        if !fixes.isEmpty {
            fixes.sort { $0.unixTime < $1.unixTime }
            summary.startLocation = fixes.first
            summary.endLocation = fixes.last
        }
        // The summary marks complete source streams, not completion of GPS alignment.
        try encoder.encode(summary).write(to: directory.appendingPathComponent(Self.summaryFilename), options: .atomic)
        if !fixes.isEmpty { try alignMetadata() }
    }

    func close() {
        try? depthWriter?.finalize()
        depthWriter = nil
        try? metadataFile?.close()
        metadataFile = nil
        try? gpsFile?.close()
        gpsFile = nil
    }

    private func writeLine<T: Encodable>(_ value: T, to file: FileHandle) throws {
        var data = try encoder.encode(value)
        data.append(0x0a)
        try file.write(contentsOf: data)
    }

    private func alignMetadata() throws {
        let alignedURL = directory.appendingPathComponent(Self.alignmentFilename)
        let output = try openRecordingFile(at: alignedURL)
        let input = try FileHandle(forReadingFrom: metadataURL)

        let decoder = JSONDecoder()
        var pending = Data()
        while let chunk = try input.read(upToCount: 64 * 1024), !chunk.isEmpty {
            pending.append(chunk)
            var start = pending.startIndex
            while let end = pending[start...].firstIndex(of: 0x0a) {
                var frame = try decoder.decode(SensorFrame.self, from: pending[start..<end])
                frame.gps = nearestLocation(to: frame.unixTime)
                try writeLine(frame, to: output)
                start = pending.index(after: end)
            }
            pending.removeSubrange(..<start)
        }
        guard pending.isEmpty else { throw RecordingFileError.incompleteMetadata }
        try output.close()
        try input.close()
        guard rename(alignedURL.path, metadataURL.path) == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
    }

    private func nearestLocation(to time: Double) -> SensorLocation? {
        var lower = 0
        var upper = fixes.count
        while lower < upper {
            let midpoint = lower + (upper - lower) / 2
            if fixes[midpoint].unixTime < time { lower = midpoint + 1 } else { upper = midpoint }
        }
        if lower == 0 { return fixes.first }
        if lower == fixes.count { return fixes.last }
        let before = fixes[lower - 1]
        let after = fixes[lower]
        return time - before.unixTime <= after.unixTime - time ? before : after
    }
}

enum RecordingArchive {
    private static func stagingDirectory(in scans: URL) -> URL {
        scans.appendingPathComponent(".recording-staging", isDirectory: true)
    }

    static func makeWorkingDirectory(in scans: URL) throws -> URL {
        let files = FileManager.default
        let staging = stagingDirectory(in: scans)
        try files.createDirectory(at: staging, withIntermediateDirectories: true)
        let directory = staging.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try files.createDirectory(at: directory, withIntermediateDirectories: false)
        return directory
    }

    // Called only at app launch, before a capture or save can own a staged file.
    static func reconcileAbandonedWork(in scans: URL) {
        let files = FileManager.default
        let keys: Set<URLResourceKey> = [.isDirectoryKey, .isRegularFileKey]
        let staging = stagingDirectory(in: scans)
        let staged = (try? files.contentsOfDirectory(at: staging, includingPropertiesForKeys: Array(keys))) ?? []
        let legacy = (try? files.contentsOfDirectory(at: scans, includingPropertiesForKeys: Array(keys))) ?? []
        for entry in staged {
            guard let values = try? entry.resourceValues(forKeys: keys) else { continue }
            if values.isDirectory == true, UUID(uuidString: entry.lastPathComponent) != nil {
                reconcileCapture(entry, in: scans)
            } else if values.isRegularFile == true, entry.pathExtension == "zip",
                      UUID(uuidString: entry.deletingPathExtension().lastPathComponent) != nil {
                try? files.removeItem(at: entry)
            }
        }
        for entry in legacy where entry.lastPathComponent.hasPrefix(".") {
            guard UUID(uuidString: String(entry.lastPathComponent.dropFirst())) != nil,
                  (try? entry.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true,
                  files.fileExists(atPath: entry.appendingPathComponent("metadata.jsonl").path),
                  files.fileExists(atPath: entry.appendingPathComponent("gps.jsonl").path) else { continue }
            reconcileCapture(entry, in: scans)
        }
    }

    @discardableResult
    static func reconcileCapture(_ directory: URL, in scans: URL) -> URL? {
        let files = FileManager.default
        guard let names = try? files.contentsOfDirectory(atPath: directory.path) else { return directory }
        guard names.contains(RecordingBundleWriter.summaryFilename) else {
            try? files.removeItem(at: directory)
            return nil
        }
        try? files.removeItem(at: directory.appendingPathComponent(RecordingBundleWriter.alignmentFilename))
        let name = directory.lastPathComponent.trimmingCharacters(in: CharacterSet(charactersIn: "."))
        let recovery = scans.appendingPathComponent("Recovered Recording \(name)", isDirectory: true)
        return (try? files.moveItem(at: directory, to: recovery)) == nil ? directory : recovery
    }

    struct RecoveryError: LocalizedError {
        let operation: String
        let underlying: Error
        let recoveryDirectory: URL

        var errorDescription: String? {
            let parts = recoveryDirectory.pathComponents
            let location = parts.lastIndex(of: "Scans").map { parts[$0...].joined(separator: "/") }
                ?? recoveryDirectory.lastPathComponent
            return "Couldn't \(operation): \(underlying.localizedDescription) The recording files were kept in \(location)."
        }
    }

    static func publish(directory: URL, to destination: URL, zip: (URL, URL) throws -> Void) throws {
        do {
            try zip(directory, destination)
        } catch {
            let name = destination.deletingPathExtension().lastPathComponent
            let recovery = destination.deletingLastPathComponent()
                .appendingPathComponent("\(name) (Unbundled \(directory.lastPathComponent))", isDirectory: true)
            let keptAt = (try? FileManager.default.moveItem(at: directory, to: recovery)) == nil ? directory : recovery
            throw RecoveryError(operation: "create the ZIP", underlying: error, recoveryDirectory: keptAt)
        }
        try? FileManager.default.removeItem(at: directory)
    }
}

/// Zips a recording directory with the system's coordinated-copy zip support, so the bundle
/// (video, depth, metadata, GPS log) is one shareable file in My Scans.
enum RecordingZip {
    static func zip(directory: URL, to destination: URL) throws {
        let staging = directory.deletingLastPathComponent()
            .appendingPathComponent("\(UUID().uuidString).zip")
        defer { try? FileManager.default.removeItem(at: staging) }
        let coordinator = NSFileCoordinator()
        var coordinationError: NSError?
        var copyError: Error?
        coordinator.coordinate(readingItemAt: directory, options: .forUploading,
                               writingItemAt: staging, options: [], error: &coordinationError) { zipped, output in
            do { try FileManager.default.copyItem(at: zipped, to: output) } catch { copyError = error }
        }
        if let coordinationError { throw coordinationError }
        if let copyError { throw copyError }
        try FileManager.default.moveItem(at: staging, to: destination)
    }
}

@MainActor
final class LocationRecorder: NSObject, ObservableObject, CLLocationManagerDelegate {
    @Published private(set) var location: CLLocation?
    @Published private(set) var isDenied = false
    private let manager = CLLocationManager()
    var onLocations: (([SensorLocation]) -> Void)?
    private var isRecording = false

    override init() {
        super.init()
        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyBest
    }

    func start() {
        isRecording = true
        manager.requestWhenInUseAuthorization()
        manager.startUpdatingLocation()
    }

    func stop() {
        isRecording = false
        manager.stopUpdatingLocation()
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        MainActor.assumeIsolated {
            guard isRecording else { return }
            let valid = locations.filter { $0.horizontalAccuracy >= 0 }
            if let latest = valid.last { location = latest }
            onLocations?(valid.map(SensorLocation.init(location:)))
        }
    }

    nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        MainActor.assumeIsolated {
            isDenied = manager.authorizationStatus == .denied || manager.authorizationStatus == .restricted
        }
    }
}
