import ARKit
import CoreImage
import ImageIO
import RealityKit
import SwiftUI
import UIKit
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
    private let surfaceMaterials: [UnlitMaterial]
    private let coverageMaterial: UnlitMaterial
    private weak var view: ARView?
    private var isActive = false
    private var photos: [SpaceScanCoverage.Photo] = []
    /// ARKit camera position of each saved photo, keyed by its file name without extension.
    private(set) var cameraPositions: [String: SIMD3<Float>] = [:]
    private var photoWriter: Task<SpaceScanCoverage.Photo, Error>?
    private var photoObserver: Task<Void, Never>?
    private var anchors: [UUID: ARMeshAnchor] = [:]
    private var overlays: [UUID: AnchorEntity] = [:]
    private var dirty: Set<UUID> = []
    private var pending: [UUID] = []
    private var meshWorker: Task<[SpaceScanMesh.Patch], Never>?
    private var lastMeshUpdate = -Double.infinity

    init(images: URL, photoLimit: Int, onFailure: @escaping (String) -> Void) {
        self.images = images
        self.photoLimit = photoLimit
        self.onFailure = onFailure
        let supportsClassification = ARWorldTrackingConfiguration.supportsSceneReconstruction(.meshWithClassification)
        self.supportsClassification = supportsClassification
        overlay = supportsClassification ? .surfaceTypes : .photoCoverage
        surfaceMaterials = ScanSurfaceClass.allCases.map { Self.overlayMaterial(color: $0.color) }
        coverageMaterial = Self.overlayMaterial(color: .systemGreen)
    }

    var canTakePhoto: Bool { isTracking && !isSavingPhoto && photoCount < photoLimit }

    func start(in view: ARView) {
        self.view = view
        isActive = true
        let configuration = ARWorldTrackingConfiguration()
        configuration.sceneReconstruction = supportsClassification ? .meshWithClassification : .mesh
        if ARWorldTrackingConfiguration.supportsFrameSemantics(.sceneDepth) {
            configuration.frameSemantics.insert(.sceneDepth)
        }
        view.environment.sceneUnderstanding.options.insert(.occlusion)
        view.session.delegateQueue = .main
        view.session.delegate = self
        view.session.run(configuration)
    }

    func stop() {
        isActive = false
        view?.session.delegate = nil
        view?.session.pause()
        clearOverlays()
        anchors.removeAll()
        dirty.removeAll()
        pending.removeAll()
    }

    func setOverlay(_ overlay: Overlay) {
        guard supportsClassification, self.overlay != overlay else { return }
        self.overlay = overlay
        clearOverlays()
        anchors.keys.forEach(queueMesh)
    }

    private func clearOverlays() {
        meshWorker?.cancel()
        meshWorker = nil
        overlays.values.forEach { view?.scene.removeAnchor($0) }
        overlays.removeAll()
    }

    func finish() async {
        stop()
        await photoObserver?.value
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
        guard isActive else { return }
        let tracking: Bool
        if case .normal = frame.camera.trackingState { tracking = true } else { tracking = false }
        if isTracking != tracking { isTracking = tracking }
        if tracking { capture(frame, manual: false) }
        renderUpdatedMeshes(at: frame.timestamp)
    }

    private func capture(_ frame: ARFrame, manual: Bool) {
        guard isActive, canTakePhoto, case .normal = frame.camera.trackingState else { return }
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
                if self.isActive, self.overlay == .photoCoverage { self.anchors.keys.forEach(self.queueMesh) }
            } catch {
                if !writer.isCancelled {
                    self?.onFailure("Couldn't save the photo: \(error.localizedDescription)")
                }
            }
        }
    }

    private func update(anchors: [ARAnchor]) {
        guard isActive else { return }
        for case let mesh as ARMeshAnchor in anchors {
            self.anchors[mesh.identifier] = mesh
            queueMesh(mesh.identifier)
        }
    }

    private func queueMesh(_ id: UUID) {
        if dirty.insert(id).inserted { pending.append(id) }
    }

    private func remove(anchors: [ARAnchor]) {
        for anchor in anchors {
            self.anchors.removeValue(forKey: anchor.identifier)
            if let overlay = overlays.removeValue(forKey: anchor.identifier) { view?.scene.removeAnchor(overlay) }
        }
    }

    private func renderUpdatedMeshes(at time: Double) {
        guard overlay == .surfaceTypes || !photos.isEmpty,
              meshWorker == nil, !pending.isEmpty, time - lastMeshUpdate >= 0.12 else { return }
        lastMeshUpdate = time
        let ids = Array(pending.prefix(4))
        pending.removeFirst(ids.count)
        dirty.subtract(ids)
        let overlay = overlay
        let snapshots = ids.compactMap { id in
            anchors[id].map { SpaceScanMesh(anchor: $0, classifiesFaces: overlay == .surfaceTypes) }
        }
        let photos = overlay == .photoCoverage ? photos : []
        let worker = Task.detached(priority: .userInitiated) {
            snapshots.map { $0.patch(covering: photos) }
        }
        meshWorker = worker
        Task { [weak self] in
            let patches = await worker.value
            guard !worker.isCancelled, let self, self.isActive else { return }
            self.meshWorker = nil
            patches.forEach(self.render)
        }
    }

    private func render(_ patch: SpaceScanMesh.Patch) {
        guard anchors[patch.id] != nil, let view else { return }
        if patch.indices.isEmpty {
            if let overlay = overlays.removeValue(forKey: patch.id) { view.scene.removeAnchor(overlay) }
            return
        }
        var descriptor = MeshDescriptor(name: overlay.rawValue)
        descriptor.positions = MeshBuffer(patch.positions)
        descriptor.primitives = .triangles(patch.indices)
        if !patch.materialIndices.isEmpty {
            descriptor.materials = .perFace(patch.materialIndices)
        }
        guard let mesh = try? MeshResource.generate(from: [descriptor]) else { return }
        let materials = patch.surfaceClasses.isEmpty
            ? [coverageMaterial]
            : patch.surfaceClasses.map { surfaceMaterials[Int($0.rawValue)] }
        if let entity = overlays[patch.id]?.children.first as? ModelEntity {
            entity.model = ModelComponent(mesh: mesh, materials: materials)
        } else {
            let entity = ModelEntity(mesh: mesh, materials: materials)
            let overlay = AnchorEntity(world: SIMD3<Float>.zero)
            overlay.addChild(entity)
            overlays[patch.id] = overlay
            view.scene.addAnchor(overlay)
        }
    }

    private static func overlayMaterial(color: UIColor) -> UnlitMaterial {
        var material = UnlitMaterial(color: color)
        material.blending = .transparent(opacity: .init(floatLiteral: 0.35))
        return material
    }

    nonisolated func session(_ session: ARSession, didUpdate frame: ARFrame) {
        MainActor.assumeIsolated { update(frame: frame) }
    }

    nonisolated func session(_ session: ARSession, didAdd anchors: [ARAnchor]) {
        MainActor.assumeIsolated { update(anchors: anchors) }
    }

    nonisolated func session(_ session: ARSession, didUpdate anchors: [ARAnchor]) {
        MainActor.assumeIsolated { update(anchors: anchors) }
    }

    nonisolated func session(_ session: ARSession, didRemove anchors: [ARAnchor]) {
        MainActor.assumeIsolated { remove(anchors: anchors) }
    }

    nonisolated func session(_ session: ARSession, didFailWithError error: Error) {
        MainActor.assumeIsolated {
            if isActive { onFailure("Capture failed: \(error.localizedDescription)") }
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

private struct SpaceScanMesh: Sendable {
    struct Patch: Sendable {
        let id: UUID
        var positions: [SIMD3<Float>] = []
        var indices: [UInt32] = []
        var materialIndices: [UInt32] = []
        var surfaceClasses: [ScanSurfaceClass] = []
    }

    let id: UUID
    let transform: simd_float4x4
    let vertices: [SIMD3<Float>]
    let indices: [UInt32]
    let faceClasses: [ScanSurfaceClass]?

    init(anchor: ARMeshAnchor, classifiesFaces: Bool) {
        id = anchor.identifier
        transform = anchor.transform
        let source = anchor.geometry.vertices
        let start = source.buffer.contents().advanced(by: source.offset)
        vertices = (0..<source.count).map { index in
            let vertex = start.advanced(by: source.stride * index)
            return SIMD3(vertex.loadUnaligned(as: Float.self),
                         vertex.loadUnaligned(fromByteOffset: 4, as: Float.self),
                         vertex.loadUnaligned(fromByteOffset: 8, as: Float.self))
        }
        let faces = anchor.geometry.faces
        let bytes = faces.buffer.contents()
        indices = (0..<(faces.count * faces.indexCountPerPrimitive)).map { index in
            if faces.bytesPerIndex == 2 {
                return UInt32(bytes.loadUnaligned(fromByteOffset: index * 2, as: UInt16.self))
            }
            return bytes.loadUnaligned(fromByteOffset: index * 4, as: UInt32.self)
        }
        if classifiesFaces {
            if let source = anchor.geometry.classification, source.count == faces.count {
                let start = source.buffer.contents().advanced(by: source.offset)
                faceClasses = (0..<source.count).map { index in
                    ScanSurfaceClass(classificationByte: start.load(fromByteOffset: index * source.stride, as: UInt8.self))
                }
            } else {
                faceClasses = Array(repeating: .none, count: faces.count)
            }
        } else {
            faceClasses = nil
        }
    }

    func patch(covering photos: [SpaceScanCoverage.Photo]) -> Patch {
        var patch = Patch(id: id)
        let xyz = SpaceScanCoverage.xyz
        let nearby: [SpaceScanCoverage.Photo]
        if faceClasses == nil {
            let origin = xyz(transform.columns.3)
            let radius = (vertices.map { simd_length_squared($0) }.max() ?? 0).squareRoot() + SpaceScanCoverage.maximumDistance
            nearby = photos.filter { simd_distance_squared($0.shot.location, origin) <= radius * radius }
            guard !nearby.isEmpty else { return patch }
        } else {
            nearby = []
        }
        let world = vertices.map { xyz(transform * SIMD4($0, 1)) }
        var materialSlots: [ScanSurfaceClass: UInt32] = [:]
        for index in stride(from: 0, to: indices.count - 2, by: 3) {
            if Task.isCancelled { return patch }
            let a = world[Int(indices[index])]
            let b = world[Int(indices[index + 1])]
            let c = world[Int(indices[index + 2])]
            let cross = simd_cross(b - a, c - a)
            let length = simd_length(cross)
            guard length > 0.000001 else { continue }
            let normal = cross / length
            if let faceClasses {
                let surface = faceClasses[index / 3]
                if let slot = materialSlots[surface] {
                    patch.materialIndices.append(slot)
                } else {
                    let slot = UInt32(patch.surfaceClasses.count)
                    materialSlots[surface] = slot
                    patch.surfaceClasses.append(surface)
                    patch.materialIndices.append(slot)
                }
            } else {
                let center = (a + b + c) / 3
                guard nearby.contains(where: { $0.sees(center: center, normal: normal) }) else { continue }
            }
            let offset = normal * 0.015
            let start = UInt32(patch.positions.count)
            patch.positions.append(contentsOf: [a + offset, b + offset, c + offset])
            patch.indices.append(contentsOf: [start, start + 1, start + 2])
        }
        return patch
    }
}

extension ScanSurfaceClass {
    var color: UIColor {
        UIColor(red: CGFloat(rgb.x), green: CGFloat(rgb.y), blue: CGFloat(rgb.z), alpha: 1)
    }
}
