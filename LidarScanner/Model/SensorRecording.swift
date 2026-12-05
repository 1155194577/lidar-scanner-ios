import AVFoundation
import CoreLocation
import Foundation
import simd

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
        FileManager.default.createFile(atPath: url.path, contents: nil)
        file = try FileHandle(forWritingTo: url)
        var header = Data(Self.magic.utf8)
        header.append(contentsOf: withUnsafeBytes(of: UInt32(width).littleEndian) { Data($0) })
        header.append(contentsOf: withUnsafeBytes(of: UInt32(height).littleEndian) { Data($0) })
        try file.write(contentsOf: header)
    }

    /// Writes one frame and returns the byte range to record in `SensorFrame`.
    func append(depth: [Float32], confidence: [UInt8]?) throws -> (offset: Int, depthBytes: Int, confidenceBytes: Int) {
        precondition(depth.count == width * height)
        let offset = Int(file.offsetInFile)
        try file.write(contentsOf: depth.withUnsafeBufferPointer { Data(buffer: $0) })
        let depthBytes = depth.count * MemoryLayout<Float32>.size
        var confidenceBytes = 0
        if let confidence {
            precondition(confidence.count == width * height)
            try file.write(contentsOf: confidence.withUnsafeBufferPointer { Data(buffer: $0) })
            confidenceBytes = confidence.count
        }
        frameCount += 1
        return (offset, depthBytes, confidenceBytes)
    }

    func finalize() throws { try file.close() }
}

/// Zips a recording directory with the system's coordinated-copy zip support, so the bundle
/// (video, depth, metadata, GPS log) is one shareable file in My Scans.
enum RecordingZip {
    static func zip(directory: URL, to destination: URL) throws {
        try? FileManager.default.removeItem(at: destination)
        let coordinator = NSFileCoordinator()
        var coordinationError: NSError?
        var copyError: Error?
        coordinator.coordinate(readingItemAt: directory, options: .forUploading,
                               writingItemAt: destination, options: [], error: &coordinationError) { zipped, output in
            do { try FileManager.default.copyItem(at: zipped, to: output) } catch { copyError = error }
        }
        if let coordinationError { throw coordinationError }
        if let copyError { throw copyError }
    }
}

/// GPS fixes for a recording, logged to `gps.jsonl` one JSON object per line.
final class LocationRecorder: NSObject, ObservableObject, CLLocationManagerDelegate {
    @Published private(set) var location: CLLocation?
    @Published private(set) var isDenied = false
    private let manager = CLLocationManager()
    private var file: FileHandle?
    private let encoder = JSONEncoder()

    override init() {
        super.init()
        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyBest
    }

    var isAvailable: Bool { location != nil && !isDenied }

    func start(logTo url: URL) {
        FileManager.default.createFile(atPath: url.path, contents: nil)
        file = try? FileHandle(forWritingTo: url)
        manager.requestWhenInUseAuthorization()
        manager.startUpdatingLocation()
    }

    func stop() {
        manager.stopUpdatingLocation()
        try? file?.close()
        file = nil
    }

    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard let location = locations.last, location.horizontalAccuracy >= 0 else { return }
        self.location = location
        guard let file, let line = try? encoder.encode(SensorLocation(location: location)) else { return }
        try? file.write(contentsOf: line + Data("\n".utf8))
    }

    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        isDenied = manager.authorizationStatus == .denied || manager.authorizationStatus == .restricted
    }
}
