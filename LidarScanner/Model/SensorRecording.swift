import Combine
import CoreImage
import CoreLocation
import Foundation

/// One line of `metadata.jsonl`: everything the sensors said about a single captured frame.
/// ARKit runs in sensor orientation (landscape), like every other capture mode here; the
/// `imageOrientation` field says how to rotate the frame upright.
/// v2 writes full-resolution JPEGs into `frames/` instead of video.mp4.
struct SensorFrame: Codable, Equatable {
    /// ARKit frame timestamp (seconds since system boot; monotonic within a recording).
    var timestamp: Double
    /// Wall-clock time of the frame, so the video lines up with the GPS log.
    var unixTime: Double
    /// Seconds since the recording started.
    var elapsedSeconds: Double
    /// Column-major camera-to-world transform (4 x 4), world +Y up, like the other capture modes.
    var pose: [Float]
    /// Same pose in OpenCV convention (camera x right, y down, z away from camera).
    /// Derived from `pose` (flips the camera-y and z axes); always populated by the capture code.
    var poseOpenCV: [Float]? = nil
    var intrinsics: CameraIntrinsics
    /// EXIF orientation (1, 3, 6 or 8) that makes the sensor-landscape frame upright.
    var imageOrientation: Int
    var trackingState: String
    var worldMapping: String
    var exposureDurationSeconds: Double
    var exposureOffset: Float
    /// Timestamp of the middle of the exposure window (not the exposure start).
    var exposureMidTimestamp: Double = 0
    /// Estimated ambient light intensity in lumens and color temperature in Kelvin (if enabled).
    var lightAmbientIntensity: Double? = nil
    var lightAmbientColorTemperature: Double? = nil
    /// Camera ISO and white-balance gains (red, green, blue) when the capture device was readable.
    var iso: Float? = nil
    var whiteBalanceGains: [Float]? = nil
    /// Whether exposure and white balance were locked for this recording.
    var exposureLocked = false
    /// Sparse raw feature points ARKit detected (world space, ids match across frames).
    var featurePoints: FeaturePoints? = nil
    /// Byte range of this frame's depth in `depth.raw`.
    var depthOffset: Int
    var depthBytes: Int
    var depthConfidenceBytes: Int
    /// Byte range of this frame's smoothed depth in `depth_smoothed.raw` (optional file).
    var depthSmoothedOffset: Int = 0
    var depthSmoothedBytes: Int = 0
    var depthSmoothedConfidenceBytes: Int = 0
    /// Plane-anchor digest for the frame, for the downstream mesh/map passes.
    var planes: [PlaneAnchorDigest]? = nil
    var meshAnchorCount: Int = 0
    /// Nearest GPS fix at capture time; nil while location is unavailable.
    var gps: SensorLocation?
    /// Whether this frame's JPEG was written to `frames/`.
    var imageWritten = true
    /// Camera poses should only be compared within the same segment.
    var poseSegment = 0
    /// Bundle format version; v2 bundles write 2 and older ones have no value.
    var formatVersion: Int? = nil
}

/// Sparse ARKit feature points for one frame, in world space.
struct FeaturePoints: Codable, Equatable {
    /// Unique id of the point, as reported by ARKit.
    var ids: [UInt64]
    /// World-space position of each point, same index as the id.
    var points: [[Float]]
}

/// One plane anchor, in the frame.
struct PlaneAnchorDigest: Codable, Equatable {
    var classification: String
    var alignment: String
}

/// ARKit's camera-to-world pose is (x right, y up, z away from camera); OpenCV uses y down, z forward.
/// Keep world +Y up; the camera y and z axes flip. Origin is unchanged.
enum RecordingPoseConverter {
    /// Column-major input and output; flips the camera-y and camera-z axes.
    static func opencvPose(_ pose: [Float]) -> [Float] {
        guard pose.count == 16 else { return pose }
        var out = pose
        for index in 4..<12 {
            out[index] *= -1
        }
        return out
    }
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

/// One IMU sample, written as a line of `imu.jsonl`. Timestamps share ARKit's uptime clock.
struct IMUSample: Codable, Equatable {
    var timestamp: Double
    /// Rotation rate in radians per second (x, y, z).
    var gyro: [Float]
    /// User acceleration in g, gravity removed (x, y, z).
    var accel: [Float]
    /// Gravity vector in g (x, y, z).
    var gravity: [Float]
    /// Attitude quaternion (w, x, y, z).
    var quaternion: [Float]
}

/// One barometer reading, written as a line of `barometer.jsonl`.
struct BarometricSample: Codable, Equatable {
    /// CMAltitudeData timestamp on the uptime clock, like IMUSample.
    var timestamp: Double
    var unixTime: Double
    /// Atmospheric pressure in kilopascals.
    var pressureKPa: Double
    /// Height change in metres since the updates started.
    var relativeAltitudeM: Double
}

/// One compass reading, written as a line of `heading.jsonl`.
struct HeadingSample: Codable, Equatable {
    /// CLHeading timestamp on the uptime clock.
    var timestamp: Double
    var unixTime: Double
    /// Degrees clockwise from true north; negative when unavailable.
    var trueHeading: Double
    /// Degrees clockwise from magnetic north.
    var magneticHeading: Double
    /// Degrees of possible error; negative when invalid.
    var accuracy: Double
}

/// Written when the recording stops, describing the whole bundle.
struct RecordingSummary: Codable {
    var formatVersion: Int? = nil
    var startedUnixTime: Double
    var endedUnixTime: Double
    var frameCount: Int
    var droppedFrames: Int
    var droppedCaptureFrames: Int
    /// Full-resolution stills; no video stream in v2.
    var imageFormat: String
    var imageWidth: Int
    var imageHeight: Int
    var depthWidth: Int
    var depthHeight: Int
    var smoothedDepthWidth: Int = 0
    var smoothedDepthHeight: Int = 0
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
    case imageEncodingFailed

    var errorDescription: String? {
        switch self {
        case .invalidDepth: return "The LiDAR depth dimensions changed or did not match the frame."
        case .incompleteMetadata: return "The recording's frame metadata is incomplete."
        case .missingOutput(let file): return "The recording did not produce \(file)."
        case .imageEncodingFailed: return "The camera image could not be encoded."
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

/// A frame waiting on the recording I/O queue: the metadata plus any buffers to write.
struct FrameJob {
    let sensorFrame: SensorFrame
    /// Held by the job until the recording queue finishes writing it.
    let image: CVPixelBuffer?
    let depth: RecordingDepth?
    let smoothedDepth: RecordingDepth?
}

/// Used on the recording I/O queue once capture starts.
final class RecordingBundleWriter {
    static let summaryFilename = "summary.json"
    static let alignmentFilename = "aligned.jsonl"
    static let framesFilename = "frames"
    static let depthFileName = "depth.raw"
    static let smoothedDepthFileName = "depth_smoothed.raw"

    private let directory: URL
    private let metadataURL: URL
    private var metadataFile: FileHandle?
    private var gpsFile: FileHandle?
    private var imuFile: FileHandle?
    private var barometerFile: FileHandle?
    private var headingFile: FileHandle?
    private var depthWriter: DepthRecordingWriter?
    private var smoothedDepthWriter: DepthRecordingWriter?
    private var writtenImages = 0
    private let encoder = JSONEncoder()
    private var firstError: Error?
    private var frameCount = 0
    private var fixes: [SensorLocation] = []

    private static let imageContext = CIContext(options: [.cacheIntermediates: false])

    init(directory: URL) throws {
        self.directory = directory
        try FileManager.default.createDirectory(at: directory.appendingPathComponent(Self.framesFilename),
                                                withIntermediateDirectories: true)
        metadataURL = directory.appendingPathComponent("metadata.jsonl")
        metadataFile = try openRecordingFile(at: metadataURL)
        gpsFile = try openRecordingFile(at: directory.appendingPathComponent("gps.jsonl"))
        imuFile = try openRecordingFile(at: directory.appendingPathComponent("imu.jsonl"))
        barometerFile = try openRecordingFile(at: directory.appendingPathComponent("barometer.jsonl"))
        headingFile = try openRecordingFile(at: directory.appendingPathComponent("heading.jsonl"))
    }

    /// Encodes the frame's JPEG and appends the depth frames, then writes one metadata line.
    /// Intended to run on the recording I/O queue.
    func write(_ job: FrameJob) {
        guard firstError == nil else { return }
        do {
            var frame = job.sensorFrame
            if let image = job.image {
                frame.imageWritten = false
                try Self.writeJPEG(image, to: directory.appendingPathComponent(Self.framesFilename),
                                   index: writtenImages)
                frame.imageWritten = true
                writtenImages += 1
            } else {
                frame.imageWritten = false
            }
            if let depth = job.depth {
                let writer = try depthWriter ?? DepthRecordingWriter(
                    url: directory.appendingPathComponent(Self.depthFileName),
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
            if let smoothedDepth = job.smoothedDepth {
                let writer = try smoothedDepthWriter ?? DepthRecordingWriter(
                    url: directory.appendingPathComponent(Self.smoothedDepthFileName),
                    width: smoothedDepth.width, height: smoothedDepth.height)
                smoothedDepthWriter = writer
                guard writer.width == smoothedDepth.width, writer.height == smoothedDepth.height else {
                    throw RecordingFileError.invalidDepth
                }
                let range = try writer.append(depth: smoothedDepth.values, confidence: smoothedDepth.confidence)
                frame.depthSmoothedOffset = range.offset
                frame.depthSmoothedBytes = range.depthBytes
                frame.depthSmoothedConfidenceBytes = range.confidenceBytes
            }
            guard let metadataFile else { throw RecordingFileError.missingOutput("metadata.jsonl") }
            frame.formatVersion = 2
            try writeLine(frame, to: metadataFile)
            frameCount += 1
        } catch {
            firstError = error
        }
    }

    func writeIMU(_ sample: IMUSample) {
        guard firstError == nil else { return }
        do {
            guard let imuFile else { throw RecordingFileError.missingOutput("imu.jsonl") }
            try writeLine(sample, to: imuFile)
        } catch {
            firstError = error
        }
    }

    func writeBarometer(_ sample: BarometricSample) {
        guard firstError == nil else { return }
        do {
            guard let barometerFile else { throw RecordingFileError.missingOutput("barometer.jsonl") }
            try writeLine(sample, to: barometerFile)
        } catch {
            firstError = error
        }
    }

    func writeHeading(_ sample: HeadingSample) {
        guard firstError == nil else { return }
        do {
            guard let headingFile else { throw RecordingFileError.missingOutput("heading.jsonl") }
            try writeLine(sample, to: headingFile)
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
        let framesDirectory = directory.appendingPathComponent(Self.framesFilename)
        let frameFiles = (try? FileManager.default.contentsOfDirectory(atPath: framesDirectory.path)) ?? []
        guard !frameFiles.isEmpty, frameFiles.count == writtenImages else {
            throw RecordingFileError.missingOutput("frames/")
        }

        try depthWriter.finalize()
        let smoothedWidth = smoothedDepthWriter?.width ?? 0
        let smoothedHeight = smoothedDepthWriter?.height ?? 0
        self.depthWriter = nil
        try smoothedDepthWriter?.finalize()
        smoothedDepthWriter = nil
        try metadataFile?.close()
        metadataFile = nil
        try gpsFile?.close()
        gpsFile = nil
        try imuFile?.close()
        imuFile = nil
        try barometerFile?.close()
        barometerFile = nil
        try headingFile?.close()
        headingFile = nil

        var summary = baseSummary
        summary.formatVersion = 2
        summary.depthWidth = depthWriter.width
        summary.depthHeight = depthWriter.height
        summary.smoothedDepthWidth = smoothedWidth
        summary.smoothedDepthHeight = smoothedHeight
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
        try? smoothedDepthWriter?.finalize()
        smoothedDepthWriter = nil
        try? metadataFile?.close()
        metadataFile = nil
        try? gpsFile?.close()
        gpsFile = nil
        try? imuFile?.close()
        imuFile = nil
        try? barometerFile?.close()
        barometerFile = nil
        try? headingFile?.close()
        headingFile = nil
    }

    private static func writeJPEG(_ buffer: CVPixelBuffer, to directory: URL, index: Int) throws {
        let image = CIImage(cvPixelBuffer: buffer, options: [.colorSpace: NSNull()])
        guard let data = imageContext.jpegRepresentation(of: image, colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!,
                                                         options: [kCGImageDestinationLossyCompressionQuality as CIImageRepresentationOption: 0.9])
        else { throw RecordingFileError.imageEncodingFailed }
        try data.write(to: directory.appendingPathComponent(String(format: "%06d.jpg", index)), options: [])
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
        // Keep a recording that crashed mid-capture: it has frames but no summary yet.
        guard names.contains(RecordingBundleWriter.summaryFilename)
            || names.contains(RecordingBundleWriter.framesFilename) else {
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

/// Privacy helpers for sharing a recording.
enum RecordingPrivacy {
    enum StripError: LocalizedError {
        case missingBundle

        var errorDescription: String? {
            "The recording ZIP does not contain a recording bundle."
        }
    }

    /// Copies a recording ZIP to `output` without location data: drops gps.jsonl,
    /// clears each frame's `gps` and the summary's start/end locations.
    static func strippedCopy(of zip: URL, to output: URL) throws {
        let files = FileManager.default
        let work = files.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? files.removeItem(at: work) }
        try RecordingUnzip.extract(zip, to: work)
        let bundle = try bundleRoot(in: work)
        let gps = bundle.appendingPathComponent("gps.jsonl")
        if files.fileExists(atPath: gps.path) { try files.removeItem(at: gps) }
        try stripLocations(fromMetadata: bundle.appendingPathComponent("metadata.jsonl"))
        let summaryURL = bundle.appendingPathComponent(RecordingBundleWriter.summaryFilename)
        var summary = try JSONDecoder().decode(RecordingSummary.self, from: Data(contentsOf: summaryURL))
        summary.startLocation = nil
        summary.endLocation = nil
        try JSONEncoder().encode(summary).write(to: summaryURL, options: .atomic)
        try RecordingZip.zip(directory: bundle, to: output)
    }

    /// The extracted bundle root: the directory itself, or its single top-level folder when the
    /// ZIP was made from the recording's working directory.
    static func bundleRoot(in work: URL) throws -> URL {
        let files = FileManager.default
        if files.fileExists(atPath: work.appendingPathComponent("metadata.jsonl").path) { return work }
        let entries = (try? files.contentsOfDirectory(at: work, includingPropertiesForKeys: [.isDirectoryKey])) ?? []
        if let nested = entries.first(where: {
            (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
                && files.fileExists(atPath: $0.appendingPathComponent("metadata.jsonl").path)
        }) { return nested }
        throw StripError.missingBundle
    }

    /// Rewrites metadata.jsonl in place, clearing each frame's embedded GPS fix.
    private static func stripLocations(fromMetadata url: URL) throws {
        let files = FileManager.default
        let temporary = url.deletingLastPathComponent().appendingPathComponent("metadata.jsonl.stripped")
        try? files.removeItem(at: temporary)
        let output = try openRecordingFile(at: temporary)
        let input = try FileHandle(forReadingFrom: url)
        defer { try? input.close() }
        let decoder = JSONDecoder()
        let encoder = JSONEncoder()
        var pending = Data()
        while let chunk = try input.read(upToCount: 64 * 1024), !chunk.isEmpty {
            pending.append(chunk)
            var start = pending.startIndex
            while let end = pending[start...].firstIndex(of: 0x0a) {
                var frame = try decoder.decode(SensorFrame.self, from: pending[start..<end])
                frame.gps = nil
                var line = try encoder.encode(frame)
                line.append(0x0a)
                try output.write(contentsOf: line)
                start = pending.index(after: end)
            }
            pending.removeSubrange(..<start)
        }
        try output.close()
        guard pending.isEmpty else { throw RecordingFileError.incompleteMetadata }
        // Replace the original only once the whole file is written.
        if (try? files.replaceItemAt(url, withItemAt: temporary)) == nil {
            try files.removeItem(at: url)
            try files.moveItem(at: temporary, to: url)
        }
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
