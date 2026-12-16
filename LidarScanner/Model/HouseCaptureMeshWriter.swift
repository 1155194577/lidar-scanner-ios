import ARKit
import Foundation
import simd

/// Writes ARKit scene-mesh anchors as a binary PLY for a house-capture/5 session.
///
/// The exact property types are inferred from the consumer's field list
/// (`x y z nx ny nz coverage red green blue inroom` per vertex and
/// `vertex_indices class` per face) and must be checked against a real
/// house-capture bundle before claiming compatibility.
enum HouseCaptureMeshWriter {
    struct Vertex: Equatable {
        var position: SIMD3<Float>
        var normal: SIMD3<Float>
        var coverage: Float
        var color: SIMD3<UInt8>
        var inRoom: UInt8
    }

    struct Face: Equatable {
        var indices: SIMD3<UInt32>
        var classification: UInt8
    }

    enum WriteError: LocalizedError {
        case cannotCreate

        var errorDescription: String? {
            switch self {
            case .cannotCreate: return "The mesh file could not be created."
            }
        }
    }

    /// Maps ARKit's classification to the consumer's class id.
    static func classID(_ classification: ARMeshClassification) -> UInt8 {
        switch classification {
        case .none: return 0
        case .wall: return 1
        case .floor: return 2
        case .ceiling: return 3
        case .table: return 4
        case .seat: return 5
        case .window: return 6
        case .door: return 7
        @unknown default: return 0
        }
    }

    /// Rotates a normal into world space and renormalises it.
    static func worldNormal(_ normal: SIMD3<Float>, transform: simd_float4x4) -> SIMD3<Float> {
        // w = 0 drops the translation, so only the rotation part is applied.
        let rotated = transform * SIMD4(normal, 0)
        let direction = SIMD3(rotated.x, rotated.y, rotated.z)
        let length = simd_length(direction)
        return length > 0 ? direction / length : direction
    }

    /// One anchor's geometry, transformed into world space.
    static func verticesAndFaces(from anchor: ARMeshAnchor) -> (vertices: [Vertex], faces: [Face]) {
        let geometry = anchor.geometry
        let transform = anchor.transform

        let positionSource = geometry.vertices
        let normalSource = geometry.normals
        let positionBytes = positionSource.buffer.contents().advanced(by: positionSource.offset)
        let normalBytes = normalSource.buffer.contents().advanced(by: normalSource.offset)
        var vertices: [Vertex] = []
        vertices.reserveCapacity(positionSource.count)
        for index in 0..<positionSource.count {
            let position = readFloat3(positionBytes, stride: positionSource.stride, at: index)
            let normal = readFloat3(normalBytes, stride: normalSource.stride, at: index)
            let world = transform * SIMD4(position, 1)
            vertices.append(Vertex(position: SIMD3(world.x, world.y, world.z),
                                   normal: worldNormal(normal, transform: transform),
                                   coverage: 0,
                                   color: .zero,
                                   inRoom: 1))
        }

        let faceElement = geometry.faces
        let faceBytes = faceElement.buffer.contents()
        // ARMeshGeometry always exposes a classification source, but it is only
        // meaningful when the session ran with .meshWithClassification; otherwise
        // it is nil or empty and every face is written as class 0.
        let classification = geometry.classification
        let classificationBytes = classification.map { $0.buffer.contents().advanced(by: $0.offset) }
        func vertexIndex(at element: Int) -> UInt32 {
            if faceElement.bytesPerIndex == 2 {
                return UInt32(faceBytes.loadUnaligned(fromByteOffset: element * 2, as: UInt16.self))
            }
            return faceBytes.loadUnaligned(fromByteOffset: element * 4, as: UInt32.self)
        }
        var faces: [Face] = []
        faces.reserveCapacity(faceElement.count)
        for faceIndex in 0..<faceElement.count {
            let base = faceIndex * faceElement.indexCountPerPrimitive
            var id: UInt8 = 0
            if let classification, let classificationBytes, classification.count == faceElement.count {
                let byte = classificationBytes.load(fromByteOffset: faceIndex * classification.stride, as: UInt8.self)
                id = classID(ARMeshClassification(rawValue: Int(byte)) ?? .none)
            }
            faces.append(Face(indices: SIMD3(vertexIndex(at: base),
                                            vertexIndex(at: base + 1),
                                            vertexIndex(at: base + 2)),
                              classification: id))
        }
        return (vertices, faces)
    }

    /// Binary little-endian PLY; streamed to a file handle for large meshes.
    static func write(vertices: [Vertex], faces: [Face], to url: URL) throws {
        guard FileManager.default.createFile(atPath: url.path, contents: nil) else {
            throw WriteError.cannotCreate
        }
        let file = try FileHandle(forWritingTo: url)
        do {
            var buffer = Data(header(vertexCount: vertices.count, faceCount: faces.count).utf8)
            for vertex in vertices {
                buffer.appendLE(vertex.position.x.bitPattern)
                buffer.appendLE(vertex.position.y.bitPattern)
                buffer.appendLE(vertex.position.z.bitPattern)
                buffer.appendLE(vertex.normal.x.bitPattern)
                buffer.appendLE(vertex.normal.y.bitPattern)
                buffer.appendLE(vertex.normal.z.bitPattern)
                buffer.appendLE(vertex.coverage.bitPattern)
                buffer.append(contentsOf: [vertex.color.x, vertex.color.y, vertex.color.z, vertex.inRoom])
                try flush(&buffer, to: file)
            }
            for face in faces {
                buffer.appendLE(face.indices.x)
                buffer.appendLE(face.indices.y)
                buffer.appendLE(face.indices.z)
                buffer.append(face.classification)
                try flush(&buffer, to: file)
            }
            try flush(&buffer, to: file, final: true)
            try file.close()
        } catch {
            try? file.close()
            try? FileManager.default.removeItem(at: url)
            throw error
        }
    }

    private static func readFloat3(_ bytes: UnsafeMutableRawPointer, stride: Int, at index: Int) -> SIMD3<Float> {
        let pointer = bytes.advanced(by: stride * index)
        return SIMD3(pointer.loadUnaligned(as: Float.self),
                     pointer.loadUnaligned(fromByteOffset: 4, as: Float.self),
                     pointer.loadUnaligned(fromByteOffset: 8, as: Float.self))
    }

    private static func header(vertexCount: Int, faceCount: Int) -> String {
        """
        ply
        format binary_little_endian 1.0
        element vertex \(vertexCount)
        property float x
        property float y
        property float z
        property float nx
        property float ny
        property float nz
        property float coverage
        property uchar red
        property uchar green
        property uchar blue
        property uchar inroom
        element face \(faceCount)
        property list uchar uint vertex_indices
        property uchar class
        end_header
        """ + "\n"
    }

    // Flush in ~2K-vertex chunks so a 100k+ vertex mesh never becomes one in-memory array.
    private static func flush(_ buffer: inout Data, to file: FileHandle, final: Bool = false) throws {
        guard final || buffer.count >= 65_536 else { return }
        try file.write(contentsOf: buffer)
        buffer.removeAll(keepingCapacity: true)
    }
}
