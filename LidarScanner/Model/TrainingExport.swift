import CoreImage
import Foundation
import ImageIO

/// Turns a Sensor Recording ZIP into a dataset 3D training tools can read.
enum TrainingExport {
    struct Result: Equatable {
        let frameCount: Int
        /// The pose segment used; poses are only comparable within one segment.
        let segment: Int
        let output: URL
    }

    /// One metadata frame, reduced to what segment and subsample selection needs.
    struct FrameInfo: Equatable {
        /// Metadata line ordinal.
        let index: Int
        /// Index of the frame's JPEG in `frames/`, or -1 when no image was written.
        let imageIndex: Int
        let segment: Int
        let elapsedSeconds: Double
        let imageWritten: Bool
    }

    struct Selection: Equatable {
        let segment: Int
        let frames: [FrameInfo]
    }

    /// One entry of transforms.json.
    struct TrainingFrame: Equatable {
        let filePath: String
        /// Column-major camera-to-world, as `TrainingPose` returns it.
        let transform: [Float]
        let intrinsics: CameraIntrinsics
    }

    /// Writes images/, transforms.json, sparse_points.ply (when feature points exist) and README.txt.
    /// Keeps only the largest pose segment and frames whose JPEG was written, at most `maxFrames`.
    @discardableResult
    static func nerfstudio(fromRecording zip: URL, to output: URL, maxFrames: Int? = nil,
                           beforeFrame: (@Sendable () async throws -> Void)? = nil) async throws -> Result {
        let files = FileManager.default
        let work = files.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? files.removeItem(at: work) }
        try RecordingUnzip.extract(zip, to: work, shouldExtract: isTrainingEntry)

        // A recording is zipped from its working directory, so the bundle may sit one level down.
        let bundle = try bundleRoot(in: work)
        let metadataURL = bundle.appendingPathComponent("metadata.jsonl")
        let framesURL = bundle.appendingPathComponent(RecordingBundleWriter.framesFilename)
        let summary = try? JSONDecoder().decode(
            RecordingSummary.self,
            from: Data(contentsOf: bundle.appendingPathComponent(RecordingBundleWriter.summaryFilename)))

        // First pass: index the frames without ever holding the whole metadata file in memory.
        var infos: [FrameInfo] = []
        var written = 0
        try await forEachFrame(in: metadataURL, beforeFrame: beforeFrame) { frame in
            try Task.checkCancellation()
            let imageIndex = frame.imageWritten ? written : -1
            if frame.imageWritten { written += 1 }
            infos.append(FrameInfo(index: infos.count, imageIndex: imageIndex, segment: frame.poseSegment,
                                   elapsedSeconds: frame.elapsedSeconds, imageWritten: frame.imageWritten))
        }
        if let summary, summary.frameCount != infos.count { throw RecordingFileError.incompleteMetadata }
        guard let selection = selectFrames(infos, maxFrames: maxFrames) else {
            throw RecordingFileError.incompleteMetadata
        }
        try Task.checkCancellation()

        // Second pass: keep the full metadata of the selected frames only.
        let wanted = Set(selection.frames.map(\.index))
        var kept: [Int: SensorFrame] = [:]
        var ordinal = 0
        try await forEachFrame(in: metadataURL, beforeFrame: beforeFrame) { frame in
            try Task.checkCancellation()
            if wanted.contains(ordinal) { kept[ordinal] = frame }
            ordinal += 1
        }

        let existed = files.fileExists(atPath: output.path)
        var completed = false
        defer { if !completed && !existed { try? files.removeItem(at: output) } }

        // Replace only the files this export owns; a caller's other files stay.
        for name in ["images", "transforms.json", "sparse_points.ply", "README.txt"] {
            try? files.removeItem(at: output.appendingPathComponent(name))
        }
        try files.createDirectory(at: output.appendingPathComponent("images", isDirectory: true),
                                  withIntermediateDirectories: true)

        let context = CIContext(options: [.cacheIntermediates: false])
        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        let encoder: [CIImageRepresentationOption: Any] = [
            kCGImageDestinationLossyCompressionQuality as CIImageRepresentationOption: 0.9
        ]
        var trainingFrames: [TrainingFrame] = []
        var seenPoints = Set<UInt64>()
        var points: [[Float]] = []
        for info in selection.frames {
            try await beforeFrame?()
            try Task.checkCancellation()
            guard let frame = kept[info.index] else { continue }
            let pose = trainingPose(frame.pose, exifOrientation: frame.imageOrientation)
            guard pose.count == 16 else { continue }
            let jpegURL = framesURL.appendingPathComponent(String(format: "%06d.jpg", info.imageIndex))
            let orientation = [1, 3, 6, 8].contains(frame.imageOrientation)
                ? CGImagePropertyOrientation(rawValue: UInt32(frame.imageOrientation)) ?? .up : .up
            guard let data = try? Data(contentsOf: jpegURL),
                  let image = CIImage(data: data)?.oriented(orientation),
                  let jpeg = context.jpegRepresentation(of: image, colorSpace: colorSpace, options: encoder)
            else { continue }
            let path = String(format: "images/%06d.jpg", trainingFrames.count)
            try jpeg.write(to: output.appendingPathComponent(path), options: .atomic)
            trainingFrames.append(TrainingFrame(
                filePath: path, transform: pose,
                intrinsics: TrainingPose.upright(frame.intrinsics, exifOrientation: frame.imageOrientation)))
            if let featurePoints = frame.featurePoints {
                for (index, id) in featurePoints.ids.enumerated() where !seenPoints.contains(id) {
                    guard index < featurePoints.points.count else { break }
                    seenPoints.insert(id)
                    points.append(rotatedWorldPoint(featurePoints.points[index]))
                }
            }
        }
        guard let first = trainingFrames.first else { throw RecordingFileError.missingOutput("frames/") }

        try transformsJSON(frames: trainingFrames)
            .write(to: output.appendingPathComponent("transforms.json"), options: .atomic)
        if !points.isEmpty {
            try Data(sparsePointsPLY(points: points).utf8)
                .write(to: output.appendingPathComponent("sparse_points.ply"), options: .atomic)
        }
        let perFrameIntrinsics = trainingFrames.contains { $0.intrinsics != first.intrinsics }
        try Data(readme(frameCount: trainingFrames.count, totalFrames: infos.count,
                        segment: selection.segment, summary: summary,
                        perFrameIntrinsics: perFrameIntrinsics).utf8)
            .write(to: output.appendingPathComponent("README.txt"), options: .atomic)

        completed = true
        return Result(frameCount: trainingFrames.count, segment: selection.segment, output: output)
    }

    // MARK: - Selection

    /// Picks the pose segment with the most written images, then that segment's frames in time
    /// order, evenly thinned to `maxFrames` (first and last always kept).
    static func selectFrames(_ frames: [FrameInfo], maxFrames: Int? = nil) -> Selection? {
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
        return Selection(segment: segment, frames: subsample(segmentFrames, maxFrames: maxFrames))
    }

    static func subsample(_ frames: [FrameInfo], maxFrames: Int?) -> [FrameInfo] {
        guard let maxFrames, maxFrames > 0, frames.count > maxFrames else { return frames }
        guard maxFrames > 1 else { return [frames[0]] }
        let step = Double(frames.count - 1) / Double(maxFrames - 1)
        return (0..<maxFrames).map { frames[Int((Double($0) * step).rounded())] }
    }

    // MARK: - Output

    /// nerfstudio transforms.json. Intrinsics are shared at the top level when every frame agrees,
    /// otherwise every frame carries its own.
    static func transformsJSON(frames: [TrainingFrame]) throws -> Data {
        guard let first = frames.first else { throw RecordingFileError.incompleteMetadata }
        let perFrame = frames.contains { $0.intrinsics != first.intrinsics }
        var document: [String: Any] = ["camera_model": "OPENCV"]
        if !perFrame { document.merge(intrinsicsFields(first.intrinsics)) { _, new in new } }
        document["frames"] = frames.map { frame in
            var entry: [String: Any] = [
                "file_path": frame.filePath,
                "transform_matrix": rowMajor(frame.transform)
            ]
            if perFrame { entry.merge(intrinsicsFields(frame.intrinsics)) { _, new in new } }
            return entry
        }
        return try JSONSerialization.data(withJSONObject: document, options: [.prettyPrinted, .sortedKeys])
    }

    private static func intrinsicsFields(_ intrinsics: CameraIntrinsics) -> [String: Any] {
        ["fl_x": intrinsics.fx, "fl_y": intrinsics.fy, "cx": intrinsics.cx, "cy": intrinsics.cy,
         "w": intrinsics.width, "h": intrinsics.height]
    }

    /// The training pose of a stored frame: rotate the camera axes upright with the image
    /// orientation first, then apply the world rotation.
    static func trainingPose(_ pose: [Float], exifOrientation: Int) -> [Float] {
        TrainingPose.blenderCameraToWorld(
            arkitPose: TrainingPose.uprightCamera(arkitPose: pose, exifOrientation: exifOrientation))
    }

    /// nerfstudio wants transform_matrix row-major, but the poses are column-major.
    static func rowMajor(_ matrix: [Float]) -> [[Float]] {
        guard matrix.count == 16 else { return [matrix] }
        return (0..<4).map { row in (0..<4).map { column in matrix[column * 4 + row] } }
    }

    /// ASCII PLY, one vertex per unique feature point.
    static func sparsePointsPLY(points: [[Float]]) -> String {
        let valid = points.filter { $0.count == 3 }
        var lines = [
            "ply", "format ascii 1.0", "element vertex \(valid.count)",
            "property float x", "property float y", "property float z", "end_header"
        ]
        lines += valid.map { String(format: "%.6f %.6f %.6f", $0[0], $0[1], $0[2]) }
        return lines.joined(separator: "\n") + "\n"
    }

    /// The world rotation the poses get, taken from `TrainingPose` itself so the point cloud
    /// cannot drift from the cameras.
    private static let worldRotation: [Float] =
        TrainingPose.blenderCameraToWorld(arkitPose: [1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1])

    /// Rotates a world-space point into the training world (+Z up). `TrainingPose` has no point
    /// helper, so this applies its identity-pose rotation, i.e. the documented world mapping
    /// (x, y, z) -> (x, -z, y).
    static func rotatedWorldPoint(_ point: [Float]) -> [Float] {
        guard point.count == 3 else { return point }
        return (0..<3).map { row in
            (0..<3).reduce(0) { sum, column in sum + worldRotation[column * 4 + row] * point[column] }
        }
    }

    private static func readme(frameCount: Int, totalFrames: Int, segment: Int, summary: RecordingSummary?,
                               perFrameIntrinsics: Bool) -> String {
        var lines = [
            "Sensor Recording training export",
            "",
            "\(frameCount) of \(totalFrames) frames (pose segment \(segment)). Images are upright JPEGs",
            "in images/; transforms.json is a nerfstudio dataset with camera_model OPENCV and no distortion."
        ]
        if let summary {
            lines.append("Source recording: \(summary.imageWidth)×\(summary.imageHeight), "
                         + "\(summary.frameCount) frames, \(summary.deviceModel).")
        }
        if perFrameIntrinsics {
            lines.append("Intrinsics differ between frames, so every frame carries its own fl_x, fl_y, cx, cy, w, h.")
        }
        lines += [
            "",
            "nerfstudio:",
            "  ns-train splatfacto --data <dir>",
            "Brush (https://github.com/ArthurBrussee/brush) loads this nerfstudio dataset.",
            "LichtFeld-Studio (reads transforms.json):",
            "  LichtFeld-Studio -d <dir> -o <out>",
            "",
            "GPS positions and absolute timestamps are not exported."
        ]
        return lines.joined(separator: "\n") + "\n"
    }

    // MARK: - Streaming

    private static func isTrainingEntry(_ name: String) -> Bool {
        let parts = name.split(separator: "/").filter { $0 != "." }
        guard let filename = parts.last else { return false }
        if parts.count <= 2, filename == "metadata.jsonl" || filename == RecordingBundleWriter.summaryFilename {
            return true
        }
        return (2...3).contains(parts.count)
            && parts[parts.count - 2] == RecordingBundleWriter.framesFilename
            && filename.hasSuffix(".jpg")
    }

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
    private static func forEachFrame(in url: URL, beforeFrame: (@Sendable () async throws -> Void)?,
                                     _ body: (SensorFrame) throws -> Void) async throws {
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
                try await beforeFrame?()
                try body(decoder.decode(SensorFrame.self, from: pending[start..<end]))
                start = pending.index(after: end)
            }
            pending.removeSubrange(..<start)
        }
        guard pending.isEmpty else { throw RecordingFileError.incompleteMetadata }
    }
}
