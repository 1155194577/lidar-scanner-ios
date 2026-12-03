import ARKit
import CoreImage
import ImageIO
import RealityKit
import SwiftUI
import simd

struct SpaceScanCamera: UIViewRepresentable {
    let capture: SpaceScanCapture

    func makeCoordinator() -> SpaceScanCapture { capture }

    func makeUIView(context: Context) -> ARView {
        let view = ARView(frame: .zero, cameraMode: .ar, automaticallyConfigureSession: false)
        capture.start(in: view)
        return view
    }

    func updateUIView(_ view: ARView, context: Context) {}

    static func dismantleUIView(_ view: ARView, coordinator: SpaceScanCapture) {
        coordinator.stop()
    }
}

@MainActor
final class SpaceScanCapture: NSObject, ObservableObject, ARSessionDelegate {
    enum Overlay: String, Sendable {
        case surfaceTypes = "Surface Types"
        case photoCoverage = "Photo Coverage"
    }

    @Published private(set) var photoCount = 0
    @Published private(set) var isTracking = false
    @Published private(set) var isSavingPhoto = false
    @Published private(set) var overlay: Overlay

    let photoLimit: Int
    let supportsClassification: Bool
    private let images: URL
    private let onFailure: (String) -> Void
    private weak var view: ARView?
    private var meshOverlay: ScanMeshOverlay?
    private var photos: [SpaceScanCoverage.Photo] = []
    /// ARKit camera position of each saved photo, keyed by its file name without extension.
    private(set) var cameraPositions: [String: SIMD3<Float>] = [:]
    private var photoWriter: Task<SpaceScanCoverage.Photo, Error>?
    private var photoObserver: Task<Void, Never>?

    init(images: URL, photoLimit: Int, onFailure: @escaping (String) -> Void) {
        self.images = images
        self.photoLimit = photoLimit
        self.onFailure = onFailure
        let supportsClassification = ScanMeshOverlay.supportsClassification
        self.supportsClassification = supportsClassification
        overlay = supportsClassification ? .surfaceTypes : .photoCoverage
    }

    var canTakePhoto: Bool { isTracking && !isSavingPhoto && photoCount < photoLimit }

    func start(in view: ARView) {
        self.view = view
        meshOverlay = ScanMeshOverlay(view: view)
        let configuration = ARWorldTrackingConfiguration()
        configuration.sceneReconstruction = supportsClassification ? .meshWithClassification : .mesh
        if ARWorldTrackingConfiguration.supportsFrameSemantics(.sceneDepth) {
            configuration.frameSemantics.insert(.sceneDepth)
        }
        view.session.delegateQueue = .main
        view.session.delegate = self
        view.session.run(configuration)
    }

    func stop() {
        view?.session.delegate = nil
        view?.session.pause()
        view = nil
        meshOverlay?.clearRenderedMeshes()
        meshOverlay = nil
    }

    func setOverlay(_ overlay: Overlay) {
        guard supportsClassification, self.overlay != overlay else { return }
        self.overlay = overlay
        meshOverlay?.clearRenderedMeshes()
        meshOverlay?.refresh()
    }

    func finish(pointCloudURL: URL) async {
        let snapshots = meshOverlay?.pointCloudSnapshots(classifiesFaces: supportsClassification) ?? []
        stop()
        await photoObserver?.value
        guard !Task.isCancelled, !snapshots.isEmpty else { return }
        let writer = Task.detached(priority: .userInitiated) {
            var points: [ScanPoint] = []
            for snapshot in snapshots { try snapshot.appendPoints(to: &points) }
            try PointCloudWriter.writeCapture(points, to: pointCloudURL)
        }
        await withTaskCancellationHandler {
            _ = try? await writer.value
        } onCancel: {
            writer.cancel()
        }
    }

    func cancel() -> Task<Void, Never>? {
        stop()
        photoWriter?.cancel()
        return photoObserver
    }

    func takePhoto() {
        if let frame = view?.session.currentFrame { capture(frame, manual: true) }
    }

    private func update(frame: ARFrame) {
        guard let meshOverlay else { return }
        let tracking: Bool
        if case .normal = frame.camera.trackingState { tracking = true } else { tracking = false }
        if isTracking != tracking { isTracking = tracking }
        if tracking { capture(frame, manual: false) }
        meshOverlay.renderUpdates(at: frame.timestamp, photoCoverage: overlay == .photoCoverage ? photos : nil)
    }

    private func capture(_ frame: ARFrame, manual: Bool) {
        guard meshOverlay != nil, canTakePhoto, case .normal = frame.camera.trackingState else { return }
        let shot = SpaceScanCoverage.Shot(transform: frame.camera.transform, time: frame.timestamp)
        guard SpaceScanCoverage.shouldTakePhoto(shot, after: photos.last?.shot, manual: manual) else { return }
        let frame = SpaceScanPhoto(frame: frame, shot: shot)
        let name = String(format: "%04d", photoCount + 1)
        let url = images.appendingPathComponent(name)
        isSavingPhoto = true
        let writer = Task.detached(priority: .userInitiated) { try frame.save(to: url) }
        photoWriter = writer
        photoObserver = Task { [weak self] in
            defer {
                self?.photoWriter = nil
                self?.photoObserver = nil
                self?.isSavingPhoto = false
            }
            do {
                let photo = try await writer.value
                guard !writer.isCancelled, let self else { return }
                self.photos.append(photo)
                self.cameraPositions[name] = photo.shot.location
                self.photoCount = self.photos.count
                if self.overlay == .photoCoverage { self.meshOverlay?.refresh() }
            } catch {
                if !writer.isCancelled {
                    self?.onFailure("Couldn't save the photo: \(error.localizedDescription)")
                }
            }
        }
    }

    nonisolated func session(_ session: ARSession, didUpdate frame: ARFrame) {
        MainActor.assumeIsolated { update(frame: frame) }
    }

    nonisolated func session(_ session: ARSession, didAdd anchors: [ARAnchor]) {
        MainActor.assumeIsolated { meshOverlay?.update(anchors: anchors) }
    }

    nonisolated func session(_ session: ARSession, didUpdate anchors: [ARAnchor]) {
        MainActor.assumeIsolated { meshOverlay?.update(anchors: anchors) }
    }

    nonisolated func session(_ session: ARSession, didRemove anchors: [ARAnchor]) {
        MainActor.assumeIsolated { meshOverlay?.remove(anchors: anchors) }
    }

    nonisolated func session(_ session: ARSession, didFailWithError error: Error) {
        MainActor.assumeIsolated {
            if meshOverlay != nil { onFailure("Capture failed: \(error.localizedDescription)") }
        }
    }

    nonisolated func sessionWasInterrupted(_ session: ARSession) {
        MainActor.assumeIsolated { isTracking = false }
    }

    nonisolated func sessionShouldAttemptRelocalization(_ session: ARSession) -> Bool { true }
}

private struct SpaceScanPhoto: @unchecked Sendable {
    private static let context = CIContext()
    let shot: SpaceScanCoverage.Shot
    let image: CVPixelBuffer
    let depth: CVPixelBuffer?
    let intrinsics: simd_float3x3
    let imageSize: SIMD2<Float>

    init(frame: ARFrame, shot: SpaceScanCoverage.Shot) {
        self.shot = shot
        image = frame.capturedImage
        depth = frame.sceneDepth?.depthMap
        intrinsics = frame.camera.intrinsics
        imageSize = SIMD2(Float(frame.camera.imageResolution.width), Float(frame.camera.imageResolution.height))
    }

    func save(to baseURL: URL) throws -> SpaceScanCoverage.Photo {
        try Task.checkCancellation()
        let image = CIImage(cvPixelBuffer: image)
        let space = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        var options: [CIImageRepresentationOption: Any] = [
            CIImageRepresentationOption(rawValue: kCGImageDestinationLossyCompressionQuality as String): 0.90
        ]
        if let depth {
            options[.depthImage] = CIImage(cvPixelBuffer: depth, options: [.colorSpace: NSNull()])
        }
        if let data = Self.context.heifRepresentation(of: image, format: .RGBA8, colorSpace: space, options: options) {
            try data.write(to: baseURL.appendingPathExtension("heic"), options: .atomic)
        } else {
            options.removeValue(forKey: .depthImage)
            guard let data = Self.context.jpegRepresentation(of: image, colorSpace: space, options: options) else {
                throw CocoaError(.fileWriteUnknown)
            }
            try data.write(to: baseURL.appendingPathExtension("jpg"), options: .atomic)
        }
        return SpaceScanCoverage.Photo(
            shot: shot, worldToCamera: shot.transform.inverse, intrinsics: intrinsics, imageSize: imageSize,
            depth: depth.flatMap(Self.coverageDepth)
        )
    }

    private static func coverageDepth(_ buffer: CVPixelBuffer) -> SpaceScanCoverage.Depth? {
        guard CVPixelBufferLockBaseAddress(buffer, .readOnly) == kCVReturnSuccess else { return nil }
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        guard let bytes = CVPixelBufferGetBaseAddress(buffer) else { return nil }
        let sourceWidth = CVPixelBufferGetWidth(buffer)
        let sourceHeight = CVPixelBufferGetHeight(buffer)
        let stride = CVPixelBufferGetBytesPerRow(buffer)
        return SpaceScanCoverage.Depth.downsample(width: sourceWidth, height: sourceHeight) { x, y in
            let row = bytes.advanced(by: y * stride).assumingMemoryBound(to: Float.self)
            return row[x]
        }
    }
}
