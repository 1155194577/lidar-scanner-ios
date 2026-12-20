import Foundation

enum WebShowcaseBundle {
    struct Mesh: Sendable {
        let positions: [SIMD3<Float>]
        let indices: [UInt32]
    }

    struct Annotation: Sendable, Codable, Equatable {
        enum Kind: String, Sendable, Codable {
            case wall, door, window, opening, object
        }

        let kind: Kind
        let center: SIMD3<Float>
        let size: SIMD3<Float>

        var isValid: Bool {
            [center.x, center.y, center.z, size.x, size.y, size.z].allSatisfy(\.isFinite)
                && size.x > 0 && size.y > 0 && size.z >= 0
        }
    }

    struct Manifest: Encodable {
        let version = 1
        let model = "model.glb"
        let poster = "poster.png"
        let name: String
        let minimum: SIMD3<Float>
        let maximum: SIMD3<Float>
        let annotations: [Annotation]
    }

    enum ExportError: LocalizedError {
        case invalidMesh, missingPoster, tooLarge

        var errorDescription: String? {
            switch self {
            case .invalidMesh: return "This scan does not contain a usable 3D mesh."
            case .missingPoster: return "The showcase poster could not be generated."
            case .tooLarge: return "This scan is too large for the Web Showcase exporter."
            }
        }
    }

    static func write(name: String, mesh: Mesh, poster: Data, annotations: [Annotation], to directory: URL) throws {
        guard !poster.isEmpty else { throw ExportError.missingPoster }
        let (model, minimum, maximum) = try glb(mesh)
        let manifest = Manifest(name: name, minimum: minimum, maximum: maximum,
                                annotations: annotations.filter(\.isValid))
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let metadata = try encoder.encode(manifest)
        let html = WebShowcasePage.html(replacing: [
            "SHOWCASE_MANIFEST": metadata.base64EncodedString(),
            "SHOWCASE_MODEL": model.base64EncodedString(),
        ])
        try Task.checkCancellation()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        try metadata.write(to: directory.appendingPathComponent(manifestFilename))
        try model.write(to: directory.appendingPathComponent(manifest.model))
        try poster.write(to: directory.appendingPathComponent(manifest.poster))
        try html.write(to: directory.appendingPathComponent("index.html"), atomically: true, encoding: .utf8)
    }

    static let manifestFilename = "manifest.json"

    private static func glb(_ mesh: Mesh) throws -> (Data, SIMD3<Float>, SIMD3<Float>) {
        guard var minimum = mesh.positions.first, !mesh.indices.isEmpty, mesh.indices.count.isMultiple(of: 3)
        else { throw ExportError.invalidMesh }
        // Limit browser memory as the HTML and GLB contain the same geometry.
        let maxBytes = 48 * 1024 * 1024
        guard mesh.positions.count <= maxBytes / 12,
              mesh.indices.count <= (maxBytes - mesh.positions.count * 12) / 4
        else { throw ExportError.tooLarge }
        let positionBytes = mesh.positions.count * 12
        var maximum = minimum
        var bin = Data()
        bin.reserveCapacity(positionBytes + mesh.indices.count * 4)
        for (index, p) in mesh.positions.enumerated() {
            if index.isMultiple(of: 65_536) { try Task.checkCancellation() }
            for axis in 0..<3 {
                guard p[axis].isFinite else { throw ExportError.invalidMesh }
                minimum[axis] = min(minimum[axis], p[axis])
                maximum[axis] = max(maximum[axis], p[axis])
                append(p[axis].bitPattern, to: &bin)
            }
        }
        let extent = maximum - minimum
        guard [extent.x, extent.y, extent.z].allSatisfy(\.isFinite), minimum != maximum else {
            throw ExportError.invalidMesh
        }
        for (offset, index) in mesh.indices.enumerated() {
            if offset.isMultiple(of: 65_536) { try Task.checkCancellation() }
            guard Int(index) < mesh.positions.count else { throw ExportError.invalidMesh }
            append(index, to: &bin)
        }

        let document: [String: Any] = [
            "asset": ["version": "2.0", "generator": "LiDAR Scanner"], "scene": 0,
            "scenes": [["nodes": [0]]], "nodes": [["mesh": 0]],
            "buffers": [["byteLength": bin.count]],
            "bufferViews": [
                ["buffer": 0, "byteLength": positionBytes, "target": 34962],
                ["buffer": 0, "byteOffset": positionBytes, "byteLength": bin.count - positionBytes, "target": 34963],
            ],
            "accessors": [
                ["bufferView": 0, "componentType": 5126, "type": "VEC3", "count": mesh.positions.count,
                 "min": [minimum.x, minimum.y, minimum.z], "max": [maximum.x, maximum.y, maximum.z]],
                ["bufferView": 1, "componentType": 5125, "type": "SCALAR", "count": mesh.indices.count],
            ],
            "materials": [["doubleSided": true, "pbrMetallicRoughness": ["metallicFactor": 0]]],
            "meshes": [["primitives": [["attributes": ["POSITION": 0], "indices": 1, "material": 0]]]],
        ]
        var json = try JSONSerialization.data(withJSONObject: document, options: [.sortedKeys])
        while !json.count.isMultiple(of: 4) { json.append(0x20) }
        var data = Data()
        data.reserveCapacity(28 + json.count + bin.count)
        for n in [0x46546C67, 2, UInt32(28 + json.count + bin.count), UInt32(json.count), 0x4E4F534A] {
            append(n, to: &data)
        }
        data.append(json)
        append(UInt32(bin.count), to: &data)
        append(0x004E4942, to: &data)
        data.append(bin)
        return (data, minimum, maximum)
    }

    private static func append(_ value: UInt32, to data: inout Data) {
        withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) }
    }
}
