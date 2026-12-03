import ARKit
import RealityKit
import SwiftUI
import UIKit
import simd

@MainActor
final class ScanMeshOverlay {
    static var supportsClassification: Bool {
        ARWorldTrackingConfiguration.supportsSceneReconstruction(.meshWithClassification)
    }

    private weak var view: ARView?
    private let surfaceMaterials: [UnlitMaterial]
    private let coverageMaterial: UnlitMaterial
    private var anchors: [UUID: ARMeshAnchor] = [:]
    private var overlays: [UUID: AnchorEntity] = [:]
    private var dirty: Set<UUID> = []
    private var pending: [UUID] = []
    private var meshWorker: Task<[ScanMeshSnapshot.Patch], Never>?
    private var lastMeshUpdate = -Double.infinity

    init(view: ARView) {
        self.view = view
        surfaceMaterials = ScanSurfaceClass.allCases.map { Self.material(color: $0.color) }
        coverageMaterial = Self.material(color: .systemGreen)
        view.environment.sceneUnderstanding.options.insert(.occlusion)
    }

    func update(anchors: [ARAnchor]) {
        for case let mesh as ARMeshAnchor in anchors {
            self.anchors[mesh.identifier] = mesh
            queueMesh(mesh.identifier)
        }
    }

    func remove(anchors: [ARAnchor]) {
        for anchor in anchors {
            self.anchors.removeValue(forKey: anchor.identifier)
            if let overlay = overlays.removeValue(forKey: anchor.identifier) { view?.scene.removeAnchor(overlay) }
        }
    }

    func refresh() {
        anchors.keys.forEach(queueMesh)
    }

    func pointCloudSnapshots(classifiesFaces: Bool) -> [ScanMeshSnapshot] {
        anchors.values.map { ScanMeshSnapshot(anchor: $0, classifiesFaces: classifiesFaces) }
    }

    func clearRenderedMeshes() {
        meshWorker?.cancel()
        meshWorker = nil
        overlays.values.forEach { view?.scene.removeAnchor($0) }
        overlays.removeAll()
    }

    private func queueMesh(_ id: UUID) {
        if dirty.insert(id).inserted { pending.append(id) }
    }

    func renderUpdates(at time: Double, photoCoverage: [SpaceScanCoverage.Photo]? = nil) {
        guard photoCoverage?.isEmpty != true, meshWorker == nil,
              !pending.isEmpty, time - lastMeshUpdate >= 0.12 else { return }
        lastMeshUpdate = time
        let ids = Array(pending.prefix(4))
        pending.removeFirst(ids.count)
        dirty.subtract(ids)
        let snapshots = ids.compactMap { id in
            anchors[id].map { ScanMeshSnapshot(anchor: $0, classifiesFaces: photoCoverage == nil) }
        }
        let worker = Task.detached(priority: .userInitiated) {
            snapshots.map { $0.patch(covering: photoCoverage ?? []) }
        }
        meshWorker = worker
        Task { [weak self] in
            let patches = await worker.value
            guard !worker.isCancelled, let self else { return }
            self.meshWorker = nil
            patches.forEach(self.render)
        }
    }

    private func render(_ patch: ScanMeshSnapshot.Patch) {
        guard anchors[patch.id] != nil, let view else { return }
        if patch.indices.isEmpty {
            if let overlay = overlays.removeValue(forKey: patch.id) { view.scene.removeAnchor(overlay) }
            return
        }
        var descriptor = MeshDescriptor(name: patch.surfaceClasses.isEmpty ? "Photo Coverage" : "Surface Types")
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

    private static func material(color: UIColor) -> UnlitMaterial {
        var material = UnlitMaterial(color: color)
        material.blending = .transparent(opacity: .init(floatLiteral: 0.35))
        return material
    }
}

struct ScanSurfaceLegend: View {
    private let columns = [GridItem(.adaptive(minimum: 90), alignment: .leading)]

    var body: some View {
        LazyVGrid(columns: columns) {
            ForEach(ScanSurfaceClass.allCases, id: \.self) { surface in
                Label {
                    Text(surface.title)
                } icon: {
                    Image(systemName: "circle.fill")
                        .foregroundStyle(Color(uiColor: surface.color))
                }
                .font(.caption)
            }
        }
    }
}

struct ScanMeshSnapshot: Sendable {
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

    func appendPoints(to points: inout [ScanPoint]) throws {
        let world = vertices.map { SpaceScanCoverage.xyz(transform * SIMD4($0, 1)) }
        for face in 0..<(indices.count / 3) {
            if face.isMultiple(of: 4096) { try Task.checkCancellation() }
            let offset = face * 3
            let i = Int(indices[offset]), j = Int(indices[offset + 1]), k = Int(indices[offset + 2])
            guard max(i, j, k) < world.count else { continue }
            let a = world[i], b = world[j], c = world[k]
            let area = simd_length_squared(simd_cross(b - a, c - a))
            guard area.isFinite, area > 0 else { continue }
            let surface = faceClasses?[face] ?? .none
            let rgb = surface.rgb
            points.append(ScanPoint(
                position: ScanPoint.zUp((a + b + c) / 3),
                color: [UInt8((rgb.x * 255).rounded()), UInt8((rgb.y * 255).rounded()), UInt8((rgb.z * 255).rounded())],
                classification: surface.rawValue
            ))
        }
    }
}

private extension ScanSurfaceClass {
    var color: UIColor {
        UIColor(red: CGFloat(rgb.x), green: CGFloat(rgb.y), blue: CGFloat(rgb.z), alpha: 1)
    }
}
