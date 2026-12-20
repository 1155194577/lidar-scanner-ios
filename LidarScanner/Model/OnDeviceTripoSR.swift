import CoreImage
import CoreML
import Foundation
import os
import Vision

/// Photo -> STL on the iPhone, with no network, using the quantized TripoSR Core ML models
/// from https://github.com/1155194577/3d-print/tree/main/edge (encoder: image -> triplanes,
/// decoder: triplanes + points -> density).
enum OnDeviceTripoSR {
    static let enabledKey = "onDevicePhotoPrint"
    static var isEnabled: Bool {
        FeatureConfiguration(userDefaults: .standard).isEnabled(.offlinePhotoPrint)
            && UserDefaults.standard.bool(forKey: enabledKey)
    }
    static var isAvailable: Bool { isEnabled && OnDeviceModelStore.isInstalled }

    static let imageSize = 512
    static let foregroundRatio: CGFloat = 0.85
    static let radius: Float = 0.87
    static let densityThreshold: Float = 25
    static let decoderPoints = 65536
    static let rgbPoints = 8192
    static let resolution = 256

    static let log = Logger(subsystem: "com.lidarscanner.app", category: "OnDeviceTripoSR")

    /// Wall-clock seconds since a `ContinuousClock` instant, for timing logs.
    private static func seconds(since start: ContinuousClock.Instant) -> Double {
        let duration = ContinuousClock.now - start
        return Double(duration.components.seconds) + Double(duration.components.attoseconds) * 1e-18
    }

    enum Failure: LocalizedError {
        case modelsMissing, unreadablePhoto, noObject, noSurface

        var errorDescription: String? {
            switch self {
            case .modelsMissing: return "Download the on-device model in Settings first."
            case .unreadablePhoto: return "Couldn't read the photo."
            case .noObject: return "Couldn't find the object in the photo. Retake it against a plain background."
            case .noSurface: return "The model found no solid shape in the photo. Retake it closer to the object."
            }
        }
    }

    /// Builds the object in `photo` (upright JPEG) and writes it as an STL `heightMM` tall, Z up, base on z = 0.
    static func makeSTL(photo: Data, heightMM: Double, onProgress: @escaping @Sendable (PrintProgress) -> Void) async throws -> URL {
        onProgress(PrintProgress(stage: "background", message: "Cutting out the object", progress: nil))
        let image = try preprocess(photo)
        return try await makeSTL(processed: image, heightMM: heightMM, onProgress: onProgress)
    }

    /// Builds an already-framed input image (as `preprocess` or `SketchImageProcessor` produce)
    /// into an STL `heightMM` tall, Z up, base on z = 0.
    static func makeSTL(processed: CGImage, heightMM: Double, onProgress: @escaping @Sendable (PrintProgress) -> Void) async throws -> URL {
        guard let urls = OnDeviceModelStore.compiledURLs else { throw Failure.modelsMissing }
        try Task.checkCancellation()

        onProgress(PrintProgress(stage: "reconstruct", message: "Building the shape on this iPhone", progress: nil))
        let configuration = MLModelConfiguration()
        configuration.computeUnits = .all
        let encoder = try await MLModel.load(contentsOf: urls.encoder, configuration: configuration)
        let input = try MLFeatureValue(cgImage: processed, constraint: encoder.modelDescription.inputDescriptionsByName["image"]!.imageConstraint!)
        let encoderStart = ContinuousClock.now
        let encoded = try await encoder.prediction(from: MLDictionaryFeatureProvider(dictionary: ["image": input]))
        log.info("TripoSR encoder finished in \(seconds(since: encoderStart), format: .fixed(precision: 2)) s (computeUnits: all)")
        guard let triplanes = encoded.featureValue(for: "triplanes")?.multiArrayValue else { throw Failure.noSurface }
        try Task.checkCancellation()

        // The decoder interpolates the triplanes at arbitrary query points; the Neural Engine keeps
        // falling back to the CPU for that pattern, so it runs on CPU and GPU only.
        let decoderConfiguration = MLModelConfiguration()
        decoderConfiguration.computeUnits = .cpuAndGPU
        let decoder = try await MLModel.load(contentsOf: urls.decoder, configuration: decoderConfiguration)
        let decoderStart = ContinuousClock.now
        let density = try await densityGrid(decoder: decoder, triplanes: triplanes, onProgress: onProgress)
        log.info("TripoSR decoder finished in \(seconds(since: decoderStart), format: .fixed(precision: 2)) s (computeUnits: cpuAndGPU, resolution \(resolution))")
        onProgress(PrintProgress(stage: "mesh", message: "Making the mesh", progress: nil))
        let meshStart = ContinuousClock.now
        let surface: MarchingCubes.Mesh
        let usedMetal: Bool
        if let gpu = MetalMarchingCubes.extract(density, resolution: resolution, isovalue: densityThreshold, lower: -radius, upper: radius) {
            surface = gpu
            usedMetal = true
        } else {
            surface = MarchingCubes.extract(density, resolution: resolution, isovalue: densityThreshold, lower: -radius, upper: radius)
            usedMetal = false
        }
        log.info("Marching Cubes finished in \(seconds(since: meshStart), format: .fixed(precision: 2)) s (resolution \(resolution), \(usedMetal ? "Metal" : "CPU", privacy: .public))")
        guard !surface.indices.isEmpty else { throw Failure.noSurface }
        let fitted = PrintableMesh.fitted(surface, heightMM: Float(heightMM))
        let stl = PrintableMesh.stl(fitted)
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).appendingPathExtension("stl")
        try stl.write(to: url, options: .atomic)
        if let rgbURL = await OnDeviceModelStore.shared.colourDecoderURL() {
            do {
                let colours = try await vertexColours(surface.positions, decoderURL: rgbURL, triplanes: triplanes)
                let metres = MarchingCubes.Mesh(positions: fitted.positions.map { $0 / 1000 }, indices: fitted.indices)
                try ColourMesh(surface: metres, colours: colours).glb().write(to: url.colourSidecar, options: .atomic)
            } catch {
                log.error("TripoSR colour preview unavailable: \(error.localizedDescription, privacy: .public)")
            }
        }
        return url
    }

    private static func vertexColours(_ vertices: [SIMD3<Float>], decoderURL: URL,
                                      triplanes: MLMultiArray) async throws -> [SIMD3<Float>] {
        let configuration = MLModelConfiguration()
        configuration.computeUnits = .cpuAndGPU
        let decoder = try await MLModel.load(contentsOf: decoderURL, configuration: configuration)
        var colours = [SIMD3<Float>]()
        colours.reserveCapacity(vertices.count)
        for start in stride(from: 0, to: vertices.count, by: rgbPoints) {
            try Task.checkCancellation()
            let count = min(rgbPoints, vertices.count - start)
            let points = try MLMultiArray(shape: [NSNumber(value: rgbPoints), 3], dataType: .float32)
            points.withUnsafeMutableBufferPointer(ofType: Float.self) { buffer, strides in
                for i in 0..<rgbPoints {
                    let v = vertices[start + min(i, count - 1)]
                    for axis in 0..<3 { buffer[i * strides[0] + axis * strides[1]] = v[axis] }
                }
            }
            let output = try await decoder.prediction(from: MLDictionaryFeatureProvider(dictionary: [
                "triplanes": MLFeatureValue(multiArray: triplanes), "points": MLFeatureValue(multiArray: points),
            ]))
            guard let rgb = output.featureValue(for: "rgb")?.multiArrayValue,
                  rgb.shape.map(\.intValue) == [rgbPoints, 3], rgb.dataType == .float32 else { throw Failure.noSurface }
            let row = rgb.strides[0].intValue, column = rgb.strides[1].intValue
            try rgb.withUnsafeBufferPointer(ofType: Float.self) { buffer in
                for i in 0..<count {
                    let p = i * row
                    let value = SIMD3(buffer[p], buffer[p + column], buffer[p + 2 * column])
                    guard [value.x, value.y, value.z].allSatisfy({ (0...1).contains($0) }) else { throw Failure.noSurface }
                    colours.append(value)
                }
            }
        }
        return colours
    }

    /// Density at every vertex of a `resolution`^3 grid over [-radius, radius]^3, x-major, in decoder-sized chunks.
    private static func densityGrid(decoder: MLModel, triplanes: MLMultiArray,
                                    onProgress: @escaping @Sendable (PrintProgress) -> Void) async throws -> [Float] {
        let n = resolution, total = n * n * n
        let step = 2 * radius / Float(n - 1)
        var density = [Float](repeating: 0, count: total)
        let chunks = (total + decoderPoints - 1) / decoderPoints
        for chunk in 0..<chunks {
            try Task.checkCancellation()
            let start = chunk * decoderPoints
            let count = min(decoderPoints, total - start)
            let points = try MLMultiArray(shape: [NSNumber(value: decoderPoints), 3], dataType: .float32)
            points.withUnsafeMutableBufferPointer(ofType: Float.self) { buffer, _ in
                for i in 0..<decoderPoints {
                    let index = start + min(i, count - 1)
                    buffer[3 * i] = -radius + Float(index / (n * n)) * step
                    buffer[3 * i + 1] = -radius + Float(index / n % n) * step
                    buffer[3 * i + 2] = -radius + Float(index % n) * step
                }
            }
            let output = try await decoder.prediction(from: MLDictionaryFeatureProvider(dictionary: [
                "triplanes": MLFeatureValue(multiArray: triplanes), "points": MLFeatureValue(multiArray: points),
            ]))
            guard let logits = output.featureValue(for: "density_logit")?.multiArrayValue else { throw Failure.noSurface }
            logits.withUnsafeBufferPointer(ofType: Float.self) { buffer in
                for i in 0..<count { density[start + i] = exp(buffer[i]) }
            }
            if chunk % 16 == 15 {
                onProgress(PrintProgress(stage: "reconstruct", message: "Building the shape on this iPhone",
                                         progress: Double(chunk + 1) / Double(chunks)))
            }
        }
        return density
    }

    /// The input TripoSR was trained on: the object cut out, centred at 85 % of a 512 x 512 frame, on 50 % grey.
    static func preprocess(_ photo: Data) throws -> CGImage {
        guard let oriented = CIImage(data: photo, options: [.applyOrientationProperty: true]) else { throw Failure.unreadablePhoto }
        let image = oriented.transformed(by: CGAffineTransform(translationX: -oriented.extent.minX, y: -oriented.extent.minY))
        let handler = VNImageRequestHandler(ciImage: image)
        let request = VNGenerateForegroundInstanceMaskRequest()
        try handler.perform([request])
        guard let observation = request.results?.first, !observation.allInstances.isEmpty else { throw Failure.noObject }
        let maskBuffer = try observation.generateScaledMaskForImage(forInstances: observation.allInstances, from: handler)
        guard let box = foregroundBox(maskBuffer) else { throw Failure.noObject }

        let mask = CIImage(cvPixelBuffer: maskBuffer)
        let grey = CIImage(color: CIColor(red: 0.5, green: 0.5, blue: 0.5)).cropped(to: .infinite)
        let cutout = image.applyingFilter("CIBlendWithRedMask", parameters: [
            kCIInputBackgroundImageKey: grey, kCIInputMaskImageKey: mask,
        ])
        let side = max(box.width, box.height) / foregroundRatio
        let frame = CGRect(x: box.midX - side / 2, y: box.midY - side / 2, width: side, height: side)
        let scale = CGFloat(imageSize) / side
        let framed = cutout.composited(over: grey)
            .cropped(to: frame)
            .transformed(by: CGAffineTransform(translationX: -frame.minX, y: -frame.minY).concatenating(CGAffineTransform(scaleX: scale, y: scale)))
        // No colour management, so the grey stays exactly 0.5 as in training.
        let context = CIContext(options: [.workingColorSpace: NSNull(), .outputColorSpace: NSNull()])
        guard let output = context.createCGImage(framed, from: CGRect(x: 0, y: 0, width: imageSize, height: imageSize)) else {
            throw Failure.unreadablePhoto
        }
        return output
    }

    /// Bounding box of mask values above 0.5, in Core Image coordinates (origin bottom left).
    private static func foregroundBox(_ mask: CVPixelBuffer) -> CGRect? {
        CVPixelBufferLockBaseAddress(mask, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(mask, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(mask) else { return nil }
        let width = CVPixelBufferGetWidth(mask), height = CVPixelBufferGetHeight(mask)
        let rowBytes = CVPixelBufferGetBytesPerRow(mask)
        var minX = width, minY = height, maxX = -1, maxY = -1
        for y in 0..<height {
            let row = (base + y * rowBytes).assumingMemoryBound(to: Float32.self)
            for x in 0..<width where row[x] > 0.5 {
                minX = min(minX, x); maxX = max(maxX, x)
                minY = min(minY, y); maxY = max(maxY, y)
            }
        }
        guard maxX >= minX else { return nil }
        return CGRect(x: minX, y: height - 1 - maxY, width: maxX - minX + 1, height: maxY - minY + 1)
    }
}

/// Downloads the TripoSR Core ML models from the 3d-print GitHub release and compiles them on the phone.
@MainActor
final class OnDeviceModelStore: ObservableObject {
    enum State: Equatable { case missing, downloading(Double), installing, ready, failed(String) }

    static let shared = OnDeviceModelStore()
    static let releaseURL = URL(string: "https://github.com/1155194577/3d-print/releases/download/triposr-coreml-v1/")!
    static let fallbackQuantization = "int8"
    static let models = ["TripoSREncoder", "TripoSRDecoder"]

    /// Full-precision fp16 keeps the geometry sharp and runs natively on the Neural Engine;
    /// devices with at least 8 GB of RAM use it, everyone else stays on the smaller int8 build.
    nonisolated static var preferredQuantization: String {
        preferredQuantization(physicalMemory: ProcessInfo.processInfo.physicalMemory)
    }

    nonisolated static func preferredQuantization(physicalMemory: UInt64) -> String {
        physicalMemory >= 7 << 30 ? "fp16" : fallbackQuantization
    }

    /// Approximate combined download size of both release assets, for the progress bar.
    nonisolated static func downloadMB(for quantization: String) -> Int {
        quantization == "fp16" ? 822 : 411
    }

    /// Download size for the quantization this device prefers.
    nonisolated static var downloadMB: Int { downloadMB(for: preferredQuantization) }

    /// Release asset suffix -> path inside the .mlpackage.
    private static let parts = [("Manifest.json", "Manifest.json", "manifest"),
                                ("model.mlmodel", "Data/com.apple.CoreML/model.mlmodel", "model"),
                                ("weight.bin", "Data/com.apple.CoreML/weights/weight.bin", "weights")]
    @Published private(set) var state: State = OnDeviceModelStore.isInstalled ? .ready : .missing
    private var task: Task<Void, Never>?
    private var colourTask: Task<URL?, Never>?
    private var progress: [Int: (token: UUID, written: Int64, expected: Int64)] = [:]
    private var activeDownloadMB = 0

    nonisolated static var directory: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("TripoSR", isDirectory: true)
    }

    nonisolated static var compiledURLs: (encoder: URL, decoder: URL)? {
        let encoder = directory.appendingPathComponent("TripoSREncoder.mlmodelc")
        let decoder = directory.appendingPathComponent("TripoSRDecoder.mlmodelc")
        let fm = FileManager.default
        return fm.fileExists(atPath: encoder.path) && fm.fileExists(atPath: decoder.path) ? (encoder, decoder) : nil
    }

    nonisolated static var isInstalled: Bool { compiledURLs != nil }

    func download() {
        guard task == nil else { return }
        state = .downloading(0)
        progress = [:]
        task = Task {
            do {
                let preferred = Self.preferredQuantization
                do {
                    try await install(quantization: preferred)
                } catch let error as AssetMissingError where preferred != Self.fallbackQuantization {
                    // The full-precision build is not published (yet); use the smaller int8 release.
                    OnDeviceTripoSR.log.info("fp16 release assets missing (\(error.assetName, privacy: .public)); falling back to \(Self.fallbackQuantization, privacy: .public)")
                    try await install(quantization: Self.fallbackQuantization)
                }
                state = .ready
                _ = await colourDecoderURL()
            } catch where Task.isCancelled || error is CancellationError || (error as? URLError)?.code == .cancelled {
                state = Self.isInstalled ? .ready : .missing
            } catch {
                state = .failed(error.localizedDescription)
            }
            task = nil
        }
    }

    func cancel() { task?.cancel() }

    func delete() {
        task?.cancel()
        colourTask?.cancel()
        try? FileManager.default.removeItem(at: Self.directory)
        state = .missing
    }

    func colourDecoderURL() async -> URL? {
        let name = "TripoSRRGBDecoder"
        let target = Self.directory.appendingPathComponent(name).appendingPathExtension("mlmodelc")
        if FileManager.default.fileExists(atPath: target.path) { return target }
        if let colourTask { return await colourTask.value }
        let download = Task<URL?, Never> {
            let staging = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
                .appendingPathExtension("mlpackage")
            defer { try? FileManager.default.removeItem(at: staging) }
            do {
                for (suffix, path, _) in Self.parts {
                    let asset = Self.releaseURL.appendingPathComponent("\(name)-fp16-\(suffix)")
                    let request = URLRequest(url: asset, timeoutInterval: 8)
                    let (data, response) = try await URLSession.shared.data(for: request)
                    guard (response as? HTTPURLResponse)?.statusCode == 200 else { return nil }
                    let file = staging.appendingPathComponent(path)
                    try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
                    try data.write(to: file)
                }
                let compiled = try await MLModel.compileModel(at: staging)
                defer { try? FileManager.default.removeItem(at: compiled) }
                try Task.checkCancellation()
                try FileManager.default.moveItem(at: compiled, to: target)
                return target
            } catch {
                return nil
            }
        }
        colourTask = download
        let result = await download.value
        colourTask = nil
        return result
    }

    /// A release asset returned HTTP 404; carries the asset file name for diagnostics and fallback.
    struct AssetMissingError: Error, LocalizedError {
        let assetName: String
        var errorDescription: String? { "\(assetName) was not found in the model release." }
    }

    private func install(quantization: String) async throws {
        progress = [:]
        activeDownloadMB = Self.downloadMB(for: quantization)
        state = .downloading(0)
        let failFastOn404 = quantization != Self.fallbackQuantization
        let staging = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: staging) }
        let session = URLSession(configuration: .default)
        defer { session.invalidateAndCancel() }
        var downloads: [(asset: URL, target: URL, name: String)] = []
        for model in Self.models {
            for (suffix, path, name) in Self.parts {
                downloads.append((Self.releaseURL.appendingPathComponent("\(model)-\(quantization)-\(suffix)"),
                                  staging.appendingPathComponent("\(model).mlpackage").appendingPathComponent(path),
                                  "\(model) \(name)"))
            }
        }
        try await withThrowingTaskGroup(of: Void.self) { group in
            for (index, item) in downloads.enumerated() {
                group.addTask {
                    let file = try await self.fetchAsset(item.asset, name: item.name, index: index,
                                                         session: session, failFastOn404: failFastOn404)
                    defer { try? FileManager.default.removeItem(at: file) }
                    try Task.checkCancellation()
                    try FileManager.default.createDirectory(at: item.target.deletingLastPathComponent(), withIntermediateDirectories: true)
                    try FileManager.default.moveItem(at: file, to: item.target)
                }
            }
            try await group.waitForAll()
        }
        state = .installing
        var directory = Self.directory
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? directory.setResourceValues(values)
        for model in Self.models {
            try Task.checkCancellation()
            let compiled = try await MLModel.compileModel(at: staging.appendingPathComponent("\(model).mlpackage"))
            let target = directory.appendingPathComponent("\(model).mlmodelc")
            try? FileManager.default.removeItem(at: target)
            try FileManager.default.moveItem(at: compiled, to: target)
        }
    }

    private func fetchAsset(_ asset: URL, name: String, index: Int, session: URLSession,
                            failFastOn404: Bool = false) async throws -> URL {
        let request = URLRequest(url: asset)
        var attempt = 1
        while true {
            try Task.checkCancellation()
            let token = UUID()
            progress[index] = (token, 0, 0)
            let tracker = ProgressTracker { written, expected in
                Task { @MainActor in self.record(index, token: token, written: written, expected: expected) }
            }
            do {
                let (file, response) = try await session.download(for: request, delegate: tracker)
                let status = (response as? HTTPURLResponse)?.statusCode
                guard status == 200 else {
                    try? FileManager.default.removeItem(at: file)
                    if status == 404 && failFastOn404 {
                        throw AssetMissingError(assetName: asset.lastPathComponent)
                    }
                    throw AssetDownloadFailure(asset: name, status: status)
                }
                return file
            } catch {
                progress.removeValue(forKey: index)
                updateProgress()
                try Task.checkCancellation()
                if error is AssetMissingError || error is CancellationError || (error as? URLError)?.code == .cancelled {
                    throw error
                }
                guard let delay = Self.retryDelay(after: error, attempt: attempt) else {
                    throw (error as? AssetDownloadFailure) ?? AssetDownloadFailure(asset: name, status: nil)
                }
                try await Task.sleep(for: .seconds(delay))
                attempt += 1
            }
        }
    }

    struct AssetDownloadFailure: LocalizedError {
        let asset: String
        let status: Int?

        var errorDescription: String? {
            let detail = status.map { " (HTTP \($0))" } ?? ""
            return "Couldn't download \(asset)\(detail). Check your connection and try again."
        }
    }

    nonisolated static func retryDelay(after error: Error, attempt: Int) -> Int? {
        let isRetryable: Bool
        if let failure = error as? AssetDownloadFailure {
            isRetryable = failure.status.map { $0 != 200 } ?? false
        } else if let code = (error as? URLError)?.code {
            isRetryable = [.timedOut, .networkConnectionLost, .notConnectedToInternet].contains(code)
        } else {
            isRetryable = false
        }
        guard isRetryable else { return nil }
        switch attempt {
        case 1: return 1
        case 2: return 3
        default: return nil
        }
    }

    private func record(_ index: Int, token: UUID, written: Int64, expected: Int64) {
        guard let current = progress[index], current.token == token, written >= current.written else { return }
        progress[index] = (token, written, max(expected, written))
        updateProgress()
    }

    private func updateProgress() {
        guard case .downloading = state else { return }
        let total = progress.values.reduce(0) { $0 + $1.written }
        let size = max(Int64(activeDownloadMB) << 20, progress.values.reduce(0) { $0 + $1.expected })
        state = .downloading(Double(total) / Double(size))
    }

    private final class ProgressTracker: NSObject, URLSessionDownloadDelegate, Sendable {
        let report: @Sendable (Int64, Int64) -> Void
        init(report: @escaping @Sendable (Int64, Int64) -> Void) { self.report = report }

        func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64,
                        totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
            guard (downloadTask.response as? HTTPURLResponse)?.statusCode == 200 else { return }
            report(totalBytesWritten, totalBytesExpectedToWrite)
        }

        func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {}
    }
}
