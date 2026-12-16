import Compression
import CoreImage
import Foundation

/// Writes a house-capture/5 session from a Sensor Recording bundle.
enum HouseCaptureExport {
    struct Options: Equatable {
        var maxPhotos: Int = 300
        var depthEvery: Int = 6
    }

    struct Result: Equatable {
        let output: URL
        let photoCount: Int
        let depthFrameCount: Int
        let segment: Int
    }

    /// Size of the RGB copy stored beside each depth frame.
    static let depthRGBWidth = 640
    static let depthRGBHeight = 480
    /// Written by Sensor Recording when the session saved an ARWorldMap.
    static let worldMapFilename = "worldmap.arworldmap"
    /// Depth size used when the recording has no summary.
    static let fallbackDepthWidth = 256
    static let fallbackDepthHeight = 192

    private static let imageContext = CIContext(options: [.cacheIntermediates: false])

    /// Writes manifest.json, photos/, depth/, structure.json, rooms/, README.txt and the world
    /// map into `output`. Keeps the largest pose segment and at most `options.maxPhotos` frames.
    @discardableResult
    static func session(fromRecording zip: URL, to output: URL,
                        options: Options = Options()) async throws -> Result {
        let files = FileManager.default
        let work = files.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? files.removeItem(at: work) }
        try RecordingUnzip.extract(zip, to: work)

        // A recording is zipped from its working directory, so the bundle may sit one level down.
        let bundle = try bundleRoot(in: work)
        let metadataURL = bundle.appendingPathComponent("metadata.jsonl")
        let framesURL = bundle.appendingPathComponent(RecordingBundleWriter.framesFilename)
        let summary = try? JSONDecoder().decode(
            RecordingSummary.self,
            from: Data(contentsOf: bundle.appendingPathComponent(RecordingBundleWriter.summaryFilename)))

        // First pass: index the frames, never holding the whole metadata file in memory.
        var infos: [TrainingExport.FrameInfo] = []
        var written = 0
        try forEachFrame(in: metadataURL) { frame in
            let imageIndex = frame.imageWritten ? written : -1
            if frame.imageWritten { written += 1 }
            infos.append(TrainingExport.FrameInfo(index: infos.count, imageIndex: imageIndex,
                                                 segment: frame.poseSegment,
                                                 elapsedSeconds: frame.elapsedSeconds,
                                                 imageWritten: frame.imageWritten))
        }
        guard let selection = selectPhotos(infos, maxPhotos: options.maxPhotos) else {
            throw RecordingFileError.incompleteMetadata
        }
        try Task.checkCancellation()

        // Second pass: keep the full metadata of the selected frames only.
        let wanted = Set(selection.frames.map(\.index))
        var kept: [Int: SensorFrame] = [:]
        var ordinal = 0
        try forEachFrame(in: metadataURL) { frame in
            if wanted.contains(ordinal) { kept[ordinal] = frame }
            ordinal += 1
        }

        let existed = files.fileExists(atPath: output.path)
        var completed = false
        defer { if !completed && !existed { try? files.removeItem(at: output) } }

        // Replace only the files this export owns; a caller's other files stay.
        for name in ["photos", "depth", "rooms", "structure.json", "manifest.json", "README.txt",
                     worldMapFilename] {
            try? files.removeItem(at: output.appendingPathComponent(name))
        }
        let photosDirectory = output.appendingPathComponent("photos", isDirectory: true)
        let depthDirectory = output.appendingPathComponent("depth", isDirectory: true)
        let roomsDirectory = output.appendingPathComponent("rooms", isDirectory: true)
        for directory in [photosDirectory, depthDirectory, roomsDirectory] {
            try files.createDirectory(at: directory, withIntermediateDirectories: true)
        }

        let depthWidth = summary?.depthWidth ?? fallbackDepthWidth
        let depthHeight = summary?.depthHeight ?? fallbackDepthHeight
        let depthURL = bundle.appendingPathComponent(RecordingBundleWriter.depthFileName)
        let depthFile = files.fileExists(atPath: depthURL.path) ? try? FileHandle(forReadingFrom: depthURL) : nil
        defer { try? depthFile?.close() }

        var photos: [HouseCapture.Photo] = []
        var depthFrames: [HouseCapture.DepthFrame] = []
        var depthMismatches = 0
        for info in selection.frames {
            try Task.checkCancellation()
            guard let frame = kept[info.index] else { continue }
            let source = framesURL.appendingPathComponent(String(format: "%06d.jpg", info.imageIndex))
            let photoFile = String(format: "%04d.jpg", photos.count)
            // Byte for byte; the EXIF orientation stays in the file, the image is not uprighted.
            try files.copyItem(at: source, to: photosDirectory.appendingPathComponent(photoFile))
            let photoIndex = photos.count
            photos.append(photo(file: photoFile, frame: frame))

            guard options.depthEvery > 0, photoIndex % options.depthEvery == 0,
                  frame.depthBytes > 0, let depthFile else { continue }
            let values = try depthValues(from: depthFile, offset: frame.depthOffset, count: frame.depthBytes)
            guard values.count == depthWidth * depthHeight else {
                depthMismatches += 1
                continue
            }
            let stem = String(format: "%05d", photoIndex / options.depthEvery)
            try rawDeflate(halfFloatData(values))
                .write(to: depthDirectory.appendingPathComponent(stem + ".f16z"))
            let confidence = frame.depthConfidenceBytes > 0
                ? try readBytes(from: depthFile, offset: frame.depthOffset + frame.depthBytes,
                                count: frame.depthConfidenceBytes)
                : nil
            if let confidence {
                try confidence.write(to: depthDirectory.appendingPathComponent(stem + ".conf"))
            }
            let jpeg = try Data(contentsOf: source, options: .mappedIfSafe)
            guard let small = downscaledJPEG(jpeg, width: depthRGBWidth, height: depthRGBHeight) else {
                throw RecordingFileError.imageEncodingFailed
            }
            try small.write(to: depthDirectory.appendingPathComponent(stem + ".jpg"))
            depthFrames.append(depthFrame(stem: stem, hasConfidence: confidence != nil, frame: frame,
                                          depthWidth: depthWidth, depthHeight: depthHeight))
        }

        let structure = Data(HouseCapture.emptyStructureJSON.utf8)
        try structure.write(to: output.appendingPathComponent("structure.json"), options: .atomic)
        try structure.write(to: roomsDirectory.appendingPathComponent("room-0.json"), options: .atomic)

        let worldMapURL = bundle.appendingPathComponent(worldMapFilename)
        let hasWorldMap = files.fileExists(atPath: worldMapURL.path)
        if hasWorldMap {
            try files.copyItem(at: worldMapURL, to: output.appendingPathComponent(worldMapFilename))
        }

        var manifest = manifest(
            summary: summary, segment: selection.segment,
            segmentCount: Set(infos.map(\.segment)).count,
            sourceFrameCount: summary?.frameCount ?? infos.count,
            photoCount: photos.count, depthFrameCount: depthFrames.count,
            hasWorldMap: hasWorldMap, hasDepth: depthFile != nil)
        if depthMismatches > 0 {
            manifest.diagnostics.gaps.append(
                "\(depthMismatches) depth frames did not match \(depthWidth)x\(depthHeight) and were skipped")
        }

        let encoder = JSONEncoder()
        try encoder.encode(photos)
            .write(to: photosDirectory.appendingPathComponent("photos.json"), options: .atomic)
        try encoder.encode(depthFrames)
            .write(to: depthDirectory.appendingPathComponent("frames.json"), options: .atomic)
        try encoder.encode(manifest)
            .write(to: output.appendingPathComponent("manifest.json"), options: .atomic)
        try Data(readme(photoCount: photos.count, depthFrameCount: depthFrames.count,
                        depthWidth: depthWidth, depthHeight: depthHeight).utf8)
            .write(to: output.appendingPathComponent("README.txt"), options: .atomic)

        completed = true
        return Result(output: output, photoCount: photos.count,
                      depthFrameCount: depthFrames.count, segment: selection.segment)
    }

    // MARK: - Selection

    /// The largest pose segment with written images, in time order, thinned to `maxPhotos`
    /// (first and last kept). Reuses the training export's selection.
    static func selectPhotos(_ frames: [TrainingExport.FrameInfo],
                             maxPhotos: Int) -> TrainingExport.Selection? {
        TrainingExport.selectFrames(frames, maxFrames: maxPhotos)
    }

    // MARK: - JSON entries

    /// Intrinsics as a row-major 3x3: [fx,0,0, 0,fy,0, cx,cy,1].
    static func intrinsicsMatrix(_ intrinsics: CameraIntrinsics) -> [Float] {
        [Float(intrinsics.fx), 0, 0,
         0, Float(intrinsics.fy), 0,
         Float(intrinsics.cx), Float(intrinsics.cy), 1]
    }

    /// The same matrix scaled to another image size (fx and cx by width, fy and cy by height).
    static func scaledIntrinsics(_ intrinsics: CameraIntrinsics, width: Int, height: Int) -> [Float] {
        guard intrinsics.width > 0, intrinsics.height > 0 else { return intrinsicsMatrix(intrinsics) }
        let x = Double(width) / Double(intrinsics.width)
        let y = Double(height) / Double(intrinsics.height)
        return [Float(intrinsics.fx * x), 0, 0,
                0, Float(intrinsics.fy * y), 0,
                Float(intrinsics.cx * x), Float(intrinsics.cy * y), 1]
    }

    /// One photo entry. The pose is stored as captured: no uprighting, so the z column is unchanged.
    static func photo(file: String, frame: SensorFrame) -> HouseCapture.Photo {
        HouseCapture.Photo(
            file: file, room: 0, timestamp: frame.elapsedSeconds,
            width: frame.intrinsics.width, height: frame.intrinsics.height,
            transform: frame.pose, intrinsics: intrinsicsMatrix(frame.intrinsics),
            tracking: frame.trackingState, manual: false,
            exposure: HouseCapture.Exposure(durationSeconds: frame.exposureDurationSeconds,
                                           iso: frame.iso, locked: frame.exposureLocked,
                                           whiteBalanceGains: frame.whiteBalanceGains),
            blurPixels: nil, pass: 0, highRes: false, camera: "wide",
            exifOrientation: frame.imageOrientation)
    }

    /// One depth entry; `intrinsics` is the colour intrinsics scaled to the depth size.
    static func depthFrame(stem: String, hasConfidence: Bool, frame: SensorFrame,
                           depthWidth: Int, depthHeight: Int) -> HouseCapture.DepthFrame {
        HouseCapture.DepthFrame(
            file: stem + ".f16z", confidence: hasConfidence ? stem + ".conf" : nil,
            rgb: "depth/" + stem + ".jpg",
            rgbIntrinsics: scaledIntrinsics(frame.intrinsics, width: depthRGBWidth, height: depthRGBHeight),
            camera: "wide", room: 0, timestamp: frame.elapsedSeconds,
            width: depthWidth, height: depthHeight,
            transform: frame.pose,
            intrinsics: scaledIntrinsics(frame.intrinsics, width: depthWidth, height: depthHeight))
    }

    static func manifest(summary: RecordingSummary?, segment: Int, segmentCount: Int,
                         sourceFrameCount: Int, photoCount: Int, depthFrameCount: Int,
                         hasWorldMap: Bool, hasDepth: Bool) -> HouseCapture.Manifest {
        var gaps = [
            "RoomPlan structure not included (exported from Sensor Recording)",
            "depth intrinsics are scaled colour intrinsics",
        ]
        if !hasWorldMap { gaps.append("world map unavailable") }
        if !hasDepth { gaps.append("depth.raw is missing; no depth frames were exported") }
        if segmentCount > 1 {
            gaps.append("\(segmentCount) pose segments in the recording; only segment \(segment) was exported")
        }
        return HouseCapture.Manifest(
            format: HouseCapture.format,
            convertedFrom: HouseCapture.ConvertedFrom(app: "lidar-scanner-ios Sensor Recording",
                                                      formatVersion: 2, converter: "HouseCaptureExport"),
            device: HouseCapture.Device(model: summary?.deviceModel ?? "unknown",
                                        systemVersion: summary?.systemVersion ?? "unknown"),
            rooms: [HouseCapture.RoomInfo(index: 0, name: "Room 1", id: UUID().uuidString,
                                          file: "rooms/room-0.json", photoCount: photoCount,
                                          photoCoverage: nil)],
            files: HouseCapture.Files(photos: "photos/photos.json", depth: "depth/frames.json",
                                      structure: "structure.json", mesh: nil,
                                      worldmap: hasWorldMap ? worldMapFilename : nil),
            alignment: HouseCapture.Alignment(method: "first", toZone: HouseCapture.identityToZone),
            worldMap: HouseCapture.WorldMap(status: hasWorldMap ? "saved" : "unavailable",
                                            note: hasWorldMap ? nil : "No ARWorldMap in this recording."),
            diagnostics: HouseCapture.Diagnostics(sourceFrameCount: sourceFrameCount,
                                                  poseSegment: segment, photosExported: photoCount,
                                                  depthFramesExported: depthFrameCount, gaps: gaps))
    }

    // MARK: - Depth

    /// IEEE 754 half bit pattern; non-finite values map to 0 so the raw stream stays finite.
    static func halfBits(_ value: Float) -> UInt16 {
        value.isFinite ? Float16(value).bitPattern : Float16(0).bitPattern
    }

    /// Little-endian Float16 for every value, the layout of a .f16z frame before compression.
    static func halfFloatData(_ values: [Float32]) -> Data {
        var data = Data(capacity: values.count * 2)
        for value in values {
            withUnsafeBytes(of: halfBits(value).littleEndian) { data.append(contentsOf: $0) }
        }
        return data
    }

    /// Raw DEFLATE (no zlib header), which is what COMPRESSION_ZLIB produces on Apple platforms.
    /// The buffer grows until the encoder fits, so an unusual input cannot truncate the stream.
    static func rawDeflate(_ input: Data) -> Data {
        guard !input.isEmpty else { return Data([0x03, 0x00]) }
        var capacity = input.count + 1024
        while true {
            var output = Data(count: capacity)
            let written = output.withUnsafeMutableBytes { destination in
                input.withUnsafeBytes { source in
                    compression_encode_buffer(destination.bindMemory(to: UInt8.self).baseAddress!, capacity,
                                              source.bindMemory(to: UInt8.self).baseAddress!, input.count,
                                              nil, COMPRESSION_ZLIB)
                }
            }
            if written > 0 {
                output.count = written
                return output
            }
            capacity *= 2
        }
    }

    private static func readBytes(from file: FileHandle, offset: Int, count: Int) throws -> Data {
        try file.seek(toOffset: UInt64(offset))
        return try file.read(upToCount: count) ?? Data()
    }

    private static func depthValues(from file: FileHandle, offset: Int, count: Int) throws -> [Float32] {
        let data = try readBytes(from: file, offset: offset, count: count)
        var values = [Float32](repeating: 0, count: data.count / MemoryLayout<Float32>.size)
        _ = values.withUnsafeMutableBytes { data.copyBytes(to: $0) }
        return values
    }

    /// The stored JPEG at 640x480; the EXIF orientation is not applied, matching the photo copy.
    static func downscaledJPEG(_ jpeg: Data, width: Int, height: Int) -> Data? {
        guard let image = CIImage(data: jpeg), image.extent.width > 0, image.extent.height > 0 else {
            return nil
        }
        let scaled = image.transformed(by: CGAffineTransform(
            scaleX: CGFloat(width) / image.extent.width,
            y: CGFloat(height) / image.extent.height))
        return imageContext.jpegRepresentation(
            of: scaled,
            colorSpace: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
            options: [kCGImageDestinationLossyCompressionQuality as CIImageRepresentationOption: 0.8])
    }

    // MARK: - Text

    static func readme(photoCount: Int, depthFrameCount: Int, depthWidth: Int, depthHeight: Int) -> String {
        """
        house-capture/5 session from a Sensor Recording

        \(photoCount) photos in photos/ (indexed by photos/photos.json) and \(depthFrameCount) LiDAR
        depth frames in depth/ (indexed by depth/frames.json). structure.json and rooms/room-0.json
        hold the RoomPlan structure; it is empty here because the recording was captured without
        RoomPlan.

        Fields that are approximate:
        - depth intrinsics are the colour camera intrinsics scaled to the depth size, and
          rgbIntrinsics are the colour intrinsics scaled to 640x480.
        - timestamps are seconds since the recording started, not absolute time.
        - the empty structure says nothing about the walls and rooms that were recorded.

        Consuming it:
        - transform is the ARKit camera-to-world pose, column-major, world +Y up. Ignore the
          JPEG EXIF orientation when projecting: the pose and intrinsics describe the stored image.
        - depth is \(depthWidth)x\(depthHeight) float16 metres, row-major, one raw DEFLATE stream
          per frame (zlib: decompress with windowBits -15). The .conf bytes are ARKit confidence
          (0 low, 1 medium, 2 high, 255 none), one per pixel.
        - GPS, absolute timestamps and IMU samples are not exported.
        """
    }

    // MARK: - Bundle reading

    /// The extracted bundle root: the directory itself, or its single top-level folder.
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
}
