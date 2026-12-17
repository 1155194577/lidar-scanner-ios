import CoreGraphics
import Foundation
import ImageIO

/// Writes a CAD-ready bundle from a Sensor Recording ZIP.
enum CadExport {
    struct Options: Equatable {
        /// Voxel edge in centimetres: 1, 2 (default) or 5.
        var voxelSizeCM: Int = 2
        /// Off by default: GPS is stripped from the bundle unless explicitly requested.
        var includeGPS = false
    }

    struct Result: Equatable {
        let output: URL
        let pointCount: Int
        let frameCount: Int
        let droppedFrames: Int
    }

    /// Writes pointcloud.ply, frames/ + cameras.json, measurements.json, manifest.json and README.md.
    /// `roomStructure` is an optional CapturedRoom JSON file to copy measurements from.
    @discardableResult
    static func bundle(fromRecording zip: URL, to output: URL, options: Options = Options(),
                       roomStructure: URL? = nil,
                       onProgress: (@Sendable (Double) -> Void)? = nil) async throws -> Result {
        let files = FileManager.default
        let work = files.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? files.removeItem(at: work) }
        try RecordingUnzip.extract(zip, to: work)
        let bundle = try bundleRoot(in: work)
        let metadataURL = bundle.appendingPathComponent("metadata.jsonl")
        let framesURL = bundle.appendingPathComponent(RecordingBundleWriter.framesFilename)
        let summary = try? JSONDecoder().decode(
            RecordingSummary.self,
            from: Data(contentsOf: bundle.appendingPathComponent(RecordingBundleWriter.summaryFilename)))
        guard let summary, summary.depthWidth > 0, summary.depthHeight > 0 else {
            throw RecordingFileError.missingOutput("LiDAR depth")
        }

        // First pass: index the frames without holding metadata.jsonl in memory.
        var infos: [FrameInfo] = []
        var written = 0
        try forEachFrame(in: metadataURL) { frame in
            let imageIndex = frame.imageWritten ? written : -1
            if frame.imageWritten { written += 1 }
            infos.append(FrameInfo(index: infos.count, imageIndex: imageIndex, segment: frame.poseSegment,
                                   elapsedSeconds: frame.elapsedSeconds, imageWritten: frame.imageWritten,
                                   trackingState: frame.trackingState))
        }
        if summary.frameCount != infos.count { throw RecordingFileError.incompleteMetadata }
        guard let selection = selectFrames(infos) else { throw RecordingFileError.incompleteMetadata }
        try Task.checkCancellation()

        // Second pass: keep the full metadata of the selected frames only.
        let wanted = Set(selection.frames.map(\.index))
        var kept: [Int: SensorFrame] = [:]
        var ordinal = 0
        try forEachFrame(in: metadataURL) { frame in
            if wanted.contains(ordinal) { kept[ordinal] = frame }
            ordinal += 1
        }

        var completed = false
        defer { if !completed { try? files.removeItem(at: output) } }
        for name in ["pointcloud.ply", "frames", "cameras.json", "measurements.json", "manifest.json",
                     "README.md", "gps.jsonl"] {
            try? files.removeItem(at: output.appendingPathComponent(name))
        }
        let framesOutput = output.appendingPathComponent("frames", isDirectory: true)
        try files.createDirectory(at: framesOutput, withIntermediateDirectories: true)

        let depthFile = try FileHandle(forReadingFrom: bundle.appendingPathComponent(RecordingBundleWriter.depthFileName))
        defer { try? depthFile.close() }

        var grid = CadPointCloud.VoxelGrid(size: Float(options.voxelSizeCM) / 100)
        var cameras: [[String: Any]] = []
        let total = selection.frames.count
        var processed = 0
        for (keptIndex, info) in selection.frames.enumerated() {
            try Task.checkCancellation()
            guard let frame = kept[info.index] else { continue }
            guard frame.pose.count == 16 else { throw RecordingFileError.incompleteMetadata }

            let count = frame.depthBytes / MemoryLayout<Float32>.size
            let depth = try readFloats(from: depthFile, offset: frame.depthOffset, count: count)
            guard depth.count == summary.depthWidth * summary.depthHeight else {
                throw RecordingFileError.invalidDepth
            }
            let confidence = frame.depthConfidenceBytes > 0
                ? try readBytes(from: depthFile, offset: frame.depthOffset + frame.depthBytes,
                                count: frame.depthConfidenceBytes)
                : nil

            let jpegURL = framesURL.appendingPathComponent(String(format: "%06d.jpg", info.imageIndex))
            let jpeg = try Data(contentsOf: jpegURL)
            let imageWidth = frame.intrinsics.width
            let imageHeight = frame.intrinsics.height
            guard let pixels = rgbaPixels(of: jpeg, width: imageWidth, height: imageHeight) else {
                throw RecordingFileError.imageEncodingFailed
            }
            let input = CadPointCloud.FrameInput(
                depth: depth, confidence: confidence,
                width: summary.depthWidth, height: summary.depthHeight,
                intrinsics: scaledIntrinsics(frame.intrinsics, width: summary.depthWidth, height: summary.depthHeight),
                pose: frame.pose, imageWidth: imageWidth, imageHeight: imageHeight,
                imageColor: { x, y in
                    guard x >= 0, y >= 0, x < imageWidth, y < imageHeight else { return SIMD3<UInt8>(0, 0, 0) }
                    let index = (y * imageWidth + x) * 4
                    return SIMD3<UInt8>(pixels[index], pixels[index + 1], pixels[index + 2])
                })
            grid.add(CadPointCloud.points(from: input))

            if keptIndex % 10 == 0 {
                let copyIndex = cameras.count
                let name = String(format: "%04d.jpg", copyIndex)
                try files.copyItem(at: jpegURL, to: framesOutput.appendingPathComponent(name))
                cameras.append(cameraEntry(file: "frames/" + name, frame: frame))
            }

            processed += 1
            onProgress?(Double(processed) / Double(total))
        }

        let samples = grid.result()
        try CadPointCloud.writePLY(samples, to: output.appendingPathComponent("pointcloud.ply"))
        try JSONSerialization.data(withJSONObject: cameras, options: [.prettyPrinted, .sortedKeys])
            .write(to: output.appendingPathComponent("cameras.json"), options: .atomic)

        let measurements: [CadMeasurements.Measurement]
        let source: String
        if let roomStructure {
            measurements = try CadMeasurements.measurements(fromCapturedRoomJSON: Data(contentsOf: roomStructure))
            source = "roomplan"
        } else {
            measurements = []
            source = "none"
        }
        struct MeasurementsDocument: Encodable {
            var source: String
            var measurements: [CadMeasurements.Measurement]
        }
        try JSONEncoder().encode(MeasurementsDocument(source: source, measurements: measurements))
            .write(to: output.appendingPathComponent("measurements.json"), options: .atomic)

        // Location never leaves the recording unless it is asked for.
        let gps = bundle.appendingPathComponent("gps.jsonl")
        let hasGPS = options.includeGPS && files.fileExists(atPath: gps.path)
        if hasGPS { try files.copyItem(at: gps, to: output.appendingPathComponent("gps.jsonl")) }

        var quality = ["normal": 0, "limited": 0, "notAvailable": 0]
        for frame in selection.frames {
            switch frame.trackingState {
            case "normal": quality["normal"]! += 1
            case "limited": quality["limited"]! += 1
            default: quality["notAvailable"]! += 1
            }
        }
        let dropped = infos.count - selection.frames.count
        let manifest: [String: Any] = [
            "formatVersion": 1,
            "appVersion": appVersion,
            "frameCount": selection.frames.count,
            "pointCount": samples.count,
            "voxelSizeCM": options.voxelSizeCM,
            "droppedFrames": dropped,
            "trackingQuality": quality
        ]
        try JSONSerialization.data(withJSONObject: manifest, options: [.prettyPrinted, .sortedKeys])
            .write(to: output.appendingPathComponent("manifest.json"), options: .atomic)
        try Data(readme(options: options, hasGPS: hasGPS).utf8)
            .write(to: output.appendingPathComponent("README.md"), options: .atomic)

        completed = true
        return Result(output: output, pointCount: samples.count, frameCount: selection.frames.count,
                      droppedFrames: dropped)
    }

    // MARK: - Frame selection

    /// One metadata frame, reduced to what segment selection needs.
    struct FrameInfo: Equatable {
        /// Metadata line ordinal.
        let index: Int
        /// Index of the frame's JPEG in `frames/`, or -1 when no image was written.
        let imageIndex: Int
        let segment: Int
        let elapsedSeconds: Double
        let imageWritten: Bool
        let trackingState: String
    }

    struct Selection: Equatable {
        let segment: Int
        let frames: [FrameInfo]
    }

    /// Picks the pose segment with the most written images, then that segment's frames in time order.
    static func selectFrames(_ frames: [FrameInfo]) -> Selection? {
        var counts: [Int: Int] = [:]
        for frame in frames where frame.imageWritten {
            counts[frame.segment, default: 0] += 1
        }
        // Ties go to the lowest segment number so the choice is deterministic.
        guard let segment = counts.max(by: { pair, other in
            pair.value != other.value ? pair.value < other.value : pair.key > other.key
        })?.key else { return nil }
        let segmentFrames = frames
            .filter { $0.segment == segment && $0.imageWritten }
            .sorted { ($0.elapsedSeconds, $0.index) < ($1.elapsedSeconds, $1.index) }
        return Selection(segment: segment, frames: segmentFrames)
    }

    // MARK: - Output

    /// The camera pose in the Z-up export frame, as cameras.json stores it.
    private static func cameraEntry(file: String, frame: SensorFrame) -> [String: Any] {
        let pose = frame.pose
        let translation = CadPointCloud.zUp(SIMD3<Float>(pose[12], pose[13], pose[14]))
        // zUp is a rotation, so rotating every column rotates the whole camera rotation.
        var rotation = [Float](repeating: 0, count: 9)
        for column in 0..<3 {
            let axis = CadPointCloud.zUp(SIMD3<Float>(pose[column * 4], pose[column * 4 + 1], pose[column * 4 + 2]))
            rotation[column * 3] = axis.x
            rotation[column * 3 + 1] = axis.y
            rotation[column * 3 + 2] = axis.z
        }
        let q = quaternion(rotation)
        return [
            "file": file,
            "position": [Double(translation.x), Double(translation.y), Double(translation.z)],
            "quaternion": [q.w, q.x, q.y, q.z],
            "intrinsics": ["fx": frame.intrinsics.fx, "fy": frame.intrinsics.fy,
                           "cx": frame.intrinsics.cx, "cy": frame.intrinsics.cy,
                           "width": frame.intrinsics.width, "height": frame.intrinsics.height],
            "timestamp": frame.elapsedSeconds
        ]
    }

    /// Normalized (w, x, y, z) from a column-major 3x3 rotation.
    private static func quaternion(_ rotation: [Float]) -> (w: Double, x: Double, y: Double, z: Double) {
        let m00 = Double(rotation[0]), m10 = Double(rotation[1]), m20 = Double(rotation[2])
        let m01 = Double(rotation[3]), m11 = Double(rotation[4]), m21 = Double(rotation[5])
        let m02 = Double(rotation[6]), m12 = Double(rotation[7]), m22 = Double(rotation[8])
        let result: (w: Double, x: Double, y: Double, z: Double)
        let trace = m00 + m11 + m22
        if trace > 0 {
            let s = (trace + 1).squareRoot() * 2
            result = (0.25 * s, (m21 - m12) / s, (m02 - m20) / s, (m10 - m01) / s)
        } else if m00 > m11 && m00 > m22 {
            let s = (1 + m00 - m11 - m22).squareRoot() * 2
            result = ((m21 - m12) / s, 0.25 * s, (m01 + m10) / s, (m02 + m20) / s)
        } else if m11 > m22 {
            let s = (1 + m11 - m00 - m22).squareRoot() * 2
            result = ((m02 - m20) / s, (m01 + m10) / s, 0.25 * s, (m12 + m21) / s)
        } else {
            let s = (1 + m22 - m00 - m11).squareRoot() * 2
            result = ((m10 - m01) / s, (m02 + m20) / s, (m12 + m21) / s, 0.25 * s)
        }
        let length = (result.w * result.w + result.x * result.x
            + result.y * result.y + result.z * result.z).squareRoot()
        guard length > 0 else { return (1, 0, 0, 0) }
        return (result.w / length, result.x / length, result.y / length, result.z / length)
    }

    private static var appVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
    }

    private static func readme(options: Options, hasGPS: Bool) -> String {
        var lines = [
            "CAD export",
            "",
            "Point cloud, camera poses and measurements from a LiDAR Scanner recording,",
            "ready for CAD and 3D tools.",
            "",
            "Units",
            "Everything is in metres; pointcloud.ply and cameras.json share the same frame.",
            "",
            "Axes",
            "Z-up, right-handed: +X is east-ish, +Y is north-ish in the rotated ARKit frame, +Z is up.",
            "The recording is ARKit +Y-up; the export rotates every point, position and rotation",
            "with (x, y, z) -> (x, z, -y).",
            "",
            "Pose convention",
            "cameras.json stores each camera's orientation as a camera-to-world quaternion (w, x, y, z)",
            "in OpenGL camera axes: x right, y up, z towards the viewer. position is the camera centre.",
            "timestamp is the frame's elapsed seconds in the recording.",
            "",
            "Files",
            "- pointcloud.ply: binary little-endian PLY, Z-up, xyz float32 + rgb uint8,",
            "  voxel-downsampled at \(options.voxelSizeCM) cm.",
            "- frames/: every 10th kept frame, byte for byte as captured.",
            "- cameras.json: one entry per image in frames/: file, position, quaternion, intrinsics, timestamp.",
            "- measurements.json: RoomPlan measurements, or source \"none\" with an empty list.",
            "- manifest.json: frame and point counts, voxel size, dropped frames and tracking quality."
        ]
        if hasGPS {
            lines += [
                "- gps.jsonl: the recording's GPS log.",
                "  WARNING: it contains your location history; share it only with people you trust."
            ]
        }
        lines += [
            "",
            "Accuracy",
            "1. Point cloud vs tape: unknown until you measure a known wall against it.",
            "2. Model vs point cloud: not applicable; this export is raw data, nothing is fitted.",
            "3. Export vs the real wall: verify on site; tracking drifts and depth is noisy at edges.",
            "",
            "Verify critical dimensions on site before fabrication.",
            "",
            "For layout and estimation. Verify critical dimensions before fabrication."
        ]
        return lines.joined(separator: "\n") + "\n"
    }

    // MARK: - Reading

    /// The extracted bundle root: the directory itself, or its single top-level folder when the
    /// ZIP was made from the recording's working directory.
    private static func bundleRoot(in work: URL) throws -> URL {
        let files = FileManager.default
        if files.fileExists(atPath: work.appendingPathComponent("metadata.jsonl").path) { return work }
        let entries = (try? files.contentsOfDirectory(at: work, includingPropertiesForKeys: [.isDirectoryKey])) ?? []
        if let nested = entries.first(where: {
            (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
                && files.fileExists(atPath: $0.appendingPathComponent("metadata.jsonl").path)
        }) { return nested }
        throw RecordingFileError.missingOutput("metadata.jsonl")
    }

    /// Reads metadata.jsonl line by line, so a long recording never has to fit in memory.
    private static func forEachFrame(in url: URL, _ body: (SensorFrame) throws -> Void) throws {
        guard let input = try? FileHandle(forReadingFrom: url) else {
            throw RecordingFileError.missingOutput("metadata.jsonl")
        }
        defer { try? input.close() }
        let decoder = JSONDecoder()
        var pending = Data()
        while let chunk = try input.read(upToCount: 64 * 1024), !chunk.isEmpty {
            pending.append(chunk)
            var start = pending.startIndex
            while let end = pending[start...].firstIndex(of: 0x0a) {
                try body(decoder.decode(SensorFrame.self, from: pending[start..<end]))
                start = pending.index(after: end)
            }
            pending.removeSubrange(..<start)
        }
        guard pending.isEmpty else { throw RecordingFileError.incompleteMetadata }
    }

    private static func readBytes(from file: FileHandle, offset: Int, count: Int) throws -> [UInt8] {
        guard offset >= 0, count >= 0 else { throw RecordingFileError.invalidDepth }
        try file.seek(toOffset: UInt64(offset))
        guard let data = try file.read(upToCount: count), data.count == count else {
            throw RecordingFileError.invalidDepth
        }
        return [UInt8](data)
    }

    private static func readFloats(from file: FileHandle, offset: Int, count: Int) throws -> [Float32] {
        let data = try readBytes(from: file, offset: offset, count: count * MemoryLayout<Float32>.size)
        var values = [Float32](repeating: 0, count: count)
        _ = values.withUnsafeMutableBytes { data.copyBytes(to: $0) }
        return values
    }

    /// The depth map shares the camera's field of view, so its intrinsics are the image ones scaled.
    private static func scaledIntrinsics(_ intrinsics: CameraIntrinsics, width: Int, height: Int) -> CameraIntrinsics {
        guard intrinsics.width > 0, intrinsics.height > 0 else { return intrinsics }
        let x = Double(width) / Double(intrinsics.width)
        let y = Double(height) / Double(intrinsics.height)
        return CameraIntrinsics(fx: intrinsics.fx * x, fy: intrinsics.fy * y,
                                cx: intrinsics.cx * x, cy: intrinsics.cy * y,
                                width: width, height: height)
    }

    /// The JPEG as RGBA bytes, row 0 at the top, drawn into `width` × `height`.
    private static func rgbaPixels(of jpeg: Data, width: Int, height: Int) -> [UInt8]? {
        guard width > 0, height > 0,
              let source = CGImageSourceCreateWithData(jpeg as CFData, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return nil }
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        let drawn = pixels.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(data: buffer.baseAddress, width: width, height: height,
                                          bitsPerComponent: 8, bytesPerRow: width * 4,
                                          space: CGColorSpaceCreateDeviceRGB(),
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
            else { return false }
            context.interpolationQuality = .high
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        return drawn ? pixels : nil
    }
}
