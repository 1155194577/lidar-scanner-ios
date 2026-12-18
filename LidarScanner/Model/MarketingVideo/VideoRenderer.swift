import AVFoundation
import CoreImage
import Metal
import SceneKit
import UIKit
import simd

/// Renders a USDZ/STL model to an H.264 MP4 with a moving camera and text overlays.
enum VideoRenderer {
    enum Background: String, CaseIterable {
        case dark, studio, light

        var color: UIColor {
            switch self {
            case .dark: return UIColor(white: 0.07, alpha: 1)
            case .studio: return UIColor(white: 0.45, alpha: 1)
            case .light: return UIColor(white: 0.95, alpha: 1)
            }
        }
    }

    struct Options {
        var template: CameraTemplate = .orbit360
        var aspect: AspectRatio = .portrait
        var duration: TimeInterval = 8
        var title: String = ""
        var subtitle: String? = nil
        var titlePosition: OverlayPosition = .bottom
        var watermark: Bool = true
        var background: Background = .dark
        var fps: Int = 30
    }

    enum RenderError: LocalizedError {
        case cannotLoadModel, cannotCreateWriter, cancelled, diskFull, renderingUnavailable

        var errorDescription: String? {
            switch self {
            case .cannotLoadModel: return "This file could not be opened as a 3D model."
            case .cannotCreateWriter: return "The video could not be written."
            case .cancelled: return "The video was cancelled."
            case .diskFull: return "There is not enough free space to write the video."
            case .renderingUnavailable: return "This device could not render the video."
            }
        }
    }

    /// Average H.264 bitrate, also used for the estimated file size.
    static let bitrate = 10_000_000

    static func estimatedByteCount(options: Options) -> Int64 {
        Int64(max(options.duration, 0) * Double(bitrate) / 8)
    }

    private static func frameCount(options: Options) -> Int {
        max(1, Int((options.duration * Double(max(options.fps, 1))).rounded()))
    }

    /// Renders the model to an H.264 MP4 at `options.aspect.size`.
    @discardableResult
    static func render(model: URL, options: Options, to output: URL,
                       onProgress: @escaping @Sendable (Double) -> Void) async throws -> URL {
        try await render(model: model, options: options, size: options.aspect.size, to: output, onProgress: onProgress)
    }

    /// The same render at an explicit size, so tests can use a small frame.
    @discardableResult
    static func render(model: URL, options: Options, size: CGSize, to output: URL,
                       onProgress: @escaping @Sendable (Double) -> Void) async throws -> URL {
        guard !Task.isCancelled else { throw RenderError.cancelled }
        let width = Int(size.width.rounded()), height = Int(size.height.rounded())
        guard width > 0, height > 0 else { throw RenderError.cannotCreateWriter }
        let target = CGRect(x: 0, y: 0, width: width, height: height)

        let scene = try loadScene(model)
        guard let bounds = boundingSphere(of: scene.rootNode), bounds.radius.isFinite, bounds.radius > 0 else {
            throw RenderError.cannotLoadModel
        }
        guard let device = MTLCreateSystemDefaultDevice() else { throw RenderError.renderingUnavailable }

        scene.background.contents = options.background.color
        addLighting(to: scene)
        let cameraNode = SCNNode()
        cameraNode.camera = SCNCamera()
        scene.rootNode.addChildNode(cameraNode)

        let renderer = SCNRenderer(device: device, options: nil)
        renderer.scene = scene
        renderer.pointOfView = cameraNode

        let fps = max(options.fps, 1)
        let frames = frameCount(options: options)
        let writer: AVAssetWriter
        do {
            try? FileManager.default.createDirectory(at: output.deletingLastPathComponent(),
                                                     withIntermediateDirectories: true)
            try? FileManager.default.removeItem(at: output)
            writer = try AVAssetWriter(outputURL: output, fileType: .mp4)
        } catch {
            throw RenderError.cannotCreateWriter
        }

        let input = AVAssetWriterInput(mediaType: .video, outputSettings: videoSettings(size: size, fps: fps))
        input.expectsMediaDataInRealTime = false
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: width,
            kCVPixelBufferHeightKey as String: height,
            kCVPixelBufferMetalCompatibilityKey as String: true,
        ])
        guard writer.canAdd(input) else { throw RenderError.cannotCreateWriter }
        writer.add(input)
        guard writer.startWriting() else {
            try? FileManager.default.removeItem(at: output)
            throw RenderError.cannotCreateWriter
        }
        writer.startSession(atSourceTime: .zero)

        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        let context = CIContext(options: [.workingColorSpace: colorSpace, .outputColorSpace: colorSpace])
        // The overlay is identical for every frame; drawing it once keeps hundreds of full-size images out of memory.
        let overlay = TextOverlay.render(title: options.title, subtitle: options.subtitle,
                                         position: options.titlePosition, watermark: options.watermark,
                                         size: size)

        do {
            for frame in 0..<frames {
                try Task.checkCancellation()
                while !input.isReadyForMoreMediaData {
                    try Task.checkCancellation()
                    if writer.status == .failed { throw writerError(writer) }
                    try await Task.sleep(for: .milliseconds(5))
                }
                let t = frames > 1 ? Double(frame) / Double(frames - 1) : 0
                let pose = options.template.pose(at: t, bounds: bounds, aspect: options.aspect)
                configure(cameraNode, for: pose, bounds: bounds)
                let time = CMTime(value: CMTimeValue(frame), timescale: CMTimeScale(fps))

                // Without a pool per frame the snapshots pile up until iOS kills the app for memory.
                try autoreleasepool {
                    let snapshot = renderer.snapshot(atTime: Double(frame) / Double(fps), with: size,
                                                     antialiasingMode: .multisampling4X)
                    guard let frameImage = CIImage(image: snapshot) else { throw RenderError.cannotCreateWriter }
                    let image = overlay.composited(over: fitted(frameImage, to: target))

                    guard let pool = adaptor.pixelBufferPool else { throw RenderError.cannotCreateWriter }
                    var buffer: CVPixelBuffer?
                    guard CVPixelBufferPoolCreatePixelBuffer(nil, pool, &buffer) == kCVReturnSuccess, let buffer else {
                        throw RenderError.cannotCreateWriter
                    }
                    context.render(image, to: buffer, bounds: target, colorSpace: colorSpace)
                    guard adaptor.append(buffer, withPresentationTime: time) else { throw writerError(writer) }
                }
                onProgress(Double(frame + 1) / Double(frames))
            }
            input.markAsFinished()
            await finish(writer)
        } catch {
            writer.cancelWriting()
            try? FileManager.default.removeItem(at: output)
            if error is CancellationError { throw RenderError.cancelled }
            throw error
        }

        guard writer.status == .completed else {
            try? FileManager.default.removeItem(at: output)
            throw writerError(writer)
        }
        return output
    }

    // MARK: - Pure parts

    static func videoSettings(aspect: AspectRatio, fps: Int) -> [String: Any] {
        videoSettings(size: aspect.size, fps: fps)
    }

    static func videoSettings(size: CGSize, fps: Int) -> [String: Any] {
        [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: Int(size.width.rounded()),
            AVVideoHeightKey: Int(size.height.rounded()),
            AVVideoCompressionPropertiesKey: [
                AVVideoAverageBitRateKey: bitrate,
                AVVideoExpectedSourceFrameRateKey: max(fps, 1),
                AVVideoMaxKeyFrameIntervalKey: max(fps, 1) * 2,
                AVVideoProfileLevelKey: AVVideoProfileLevelH264HighAutoLevel,
            ],
            AVVideoColorPropertiesKey: [
                AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2,
                AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2,
                AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2,
            ],
        ]
    }

    /// Bounding sphere of every geometry in the hierarchy, in world space.
    static func boundingSphere(of node: SCNNode) -> BoundingSphere? {
        var minimum = SIMD3<Float>(repeating: .greatestFiniteMagnitude)
        var maximum = SIMD3<Float>(repeating: -.greatestFiniteMagnitude)
        var found = false
        node.enumerateHierarchy { child, _ in
            guard child.geometry != nil else { return }
            let (localMin, localMax) = child.boundingBox
            for x in [localMin.x, localMax.x] {
                for y in [localMin.y, localMax.y] {
                    for z in [localMin.z, localMax.z] {
                        let point = child.convertPosition(SCNVector3(x, y, z), to: nil)
                        let vector = SIMD3<Float>(Float(point.x), Float(point.y), Float(point.z))
                        minimum = simd_min(minimum, vector)
                        maximum = simd_max(maximum, vector)
                        found = true
                    }
                }
            }
        }
        guard found else { return nil }
        let size = maximum - minimum
        return BoundingSphere(center: minimum + size * 0.5, radius: simd_length(size) * 0.5)
    }

    /// Places the camera node at `pose` and fits its near/far planes to the model.
    static func configure(_ node: SCNNode, for pose: MarketingCameraPose, bounds: BoundingSphere) {
        let camera = node.camera ?? SCNCamera()
        node.camera = camera
        // MarketingCameraPose.fovY is radians; SCNCamera.fieldOfView is vertical degrees.
        camera.fieldOfView = CGFloat(pose.fovY * 180 / .pi)
        camera.zNear = Double(max(bounds.radius * 0.01, 0.001))
        camera.zFar = Double(max(bounds.radius * 100, Float(camera.zNear) * 10))
        node.position = SCNVector3(pose.position.x, pose.position.y, pose.position.z)
        node.look(at: SCNVector3(pose.lookAt.x, pose.lookAt.y, pose.lookAt.z),
                  up: SCNVector3(pose.up.x, pose.up.y, pose.up.z),
                  localFront: SCNVector3(0, 0, -1))
    }

    // MARK: - Helpers

    private static func loadScene(_ url: URL) throws -> SCNScene {
        if let scene = try? SCNScene(url: url, options: [.checkConsistency: false]) { return scene }
        if let scene = stlScene(url) { return scene }
        throw RenderError.cannotLoadModel
    }

    /// SceneKit has no STL loader, so build the mesh with the same parser the STL preview uses.
    private static func stlScene(_ url: URL) -> SCNScene? {
        guard url.pathExtension.lowercased() == "stl",
              let data = try? Data(contentsOf: url, options: .mappedIfSafe),
              let mesh = STLMesh(data: data) else { return nil }
        let element = SCNGeometryElement(indices: mesh.vertices.indices.map { UInt32($0) }, primitiveType: .triangles)
        var sources = [
            SCNGeometrySource(vertices: mesh.vertices.map { SCNVector3($0.x, $0.y, $0.z) }),
            SCNGeometrySource(normals: mesh.normals.map { SCNVector3($0.x, $0.y, $0.z) }),
        ]
        if let colours = mesh.colours {
            let rgba = colours.map { SIMD4($0.x, $0.y, $0.z, 1) }
            sources.append(SCNGeometrySource(data: rgba.withUnsafeBytes { Data($0) }, semantic: .color,
                                             vectorCount: rgba.count, usesFloatComponents: true,
                                             componentsPerVector: 4, bytesPerComponent: 4,
                                             dataOffset: 0, dataStride: MemoryLayout<SIMD4<Float>>.stride))
        }
        let geometry = SCNGeometry(sources: sources, elements: [element])
        geometry.firstMaterial?.diffuse.contents = mesh.colours == nil ? UIColor.systemTeal : UIColor.white
        geometry.firstMaterial?.isDoubleSided = true
        let node = SCNNode(geometry: geometry)
        node.eulerAngles.x = -Float.pi / 2
        let scene = SCNScene()
        scene.rootNode.addChildNode(node)
        return scene
    }

    private static func addLighting(to scene: SCNScene) {
        let ambient = SCNNode()
        ambient.light = SCNLight()
        ambient.light?.type = .ambient
        ambient.light?.intensity = 350
        scene.rootNode.addChildNode(ambient)

        let key = SCNNode()
        key.light = SCNLight()
        key.light?.type = .directional
        key.light?.intensity = 800
        key.eulerAngles = SCNVector3(-Float.pi / 3, Float.pi / 4, 0)
        scene.rootNode.addChildNode(key)
    }

    /// Scales and crops a snapshot to exactly `target`, whatever size the renderer produced.
    private static func fitted(_ image: CIImage, to target: CGRect) -> CIImage {
        let extent = image.extent
        guard extent.width > 0, extent.height > 0 else { return image }
        let transform = CGAffineTransform(translationX: -extent.minX, y: -extent.minY)
            .concatenating(CGAffineTransform(scaleX: target.width / extent.width, y: target.height / extent.height))
        return image.transformed(by: transform).cropped(to: target)
    }

    private static func finish(_ writer: AVAssetWriter) async {
        await withCheckedContinuation { continuation in
            writer.finishWriting { continuation.resume() }
        }
    }

    private static func writerError(_ writer: AVAssetWriter) -> RenderError {
        (writer.error as? CocoaError)?.code == .fileWriteOutOfSpace ? .diskFull : .cannotCreateWriter
    }
}
