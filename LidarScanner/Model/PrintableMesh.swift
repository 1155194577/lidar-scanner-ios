import Foundation

/// Turns a TripoSR surface (model units, Z up) into a print-ready binary STL in millimetres.
enum PrintableMesh {
    /// Scales `mesh` uniformly so it stands `heightMM` tall, centred on x/y with its base on z = 0.
    static func fitted(_ mesh: MarchingCubes.Mesh, heightMM: Float) -> MarchingCubes.Mesh {
        guard var low = mesh.positions.first else { return mesh }
        var high = low
        for p in mesh.positions {
            low = pointwiseMin(low, p)
            high = pointwiseMax(high, p)
        }
        let scale = heightMM / max(high.z - low.z, .leastNonzeroMagnitude)
        let anchor = SIMD3((low.x + high.x) / 2, (low.y + high.y) / 2, low.z)
        var out = mesh
        out.positions = mesh.positions.map { ($0 - anchor) * scale }
        return out
    }

    /// Binary STL with one facet per triangle; degenerate triangles are skipped.
    static func stl(_ mesh: MarchingCubes.Mesh) -> Data {
        var data = Data(count: 80)
        var body = Data()
        body.reserveCapacity(mesh.indices.count / 3 * 50)
        var count: UInt32 = 0
        func append(_ v: SIMD3<Float>) {
            for f in [v.x, v.y, v.z] { withUnsafeBytes(of: f.bitPattern.littleEndian) { body.append(contentsOf: $0) } }
        }
        for i in stride(from: 0, to: mesh.indices.count - 2, by: 3) {
            let a = mesh.positions[Int(mesh.indices[i])]
            let b = mesh.positions[Int(mesh.indices[i + 1])]
            let c = mesh.positions[Int(mesh.indices[i + 2])]
            let u = b - a, w = c - a
            let normal = SIMD3(u.y * w.z - u.z * w.y, u.z * w.x - u.x * w.z, u.x * w.y - u.y * w.x)
            let length = (normal * normal).sum().squareRoot()
            guard length > 0, length.isFinite else { continue }
            append(normal / length); append(a); append(b); append(c)
            body.append(contentsOf: [0, 0])
            count += 1
        }
        withUnsafeBytes(of: count.littleEndian) { data.append(contentsOf: $0) }
        data.append(body)
        return data
    }
}

/// The untextured, indexed vertex-colour GLB produced by TripoSR, in Z-up app coordinates.
struct ColourMesh {
    let surface: MarchingCubes.Mesh
    let colours: [SIMD3<Float>]

    private enum Failure: Error { case invalidMesh }

    func glb() throws -> Data {
        func append(_ n: UInt32, to data: inout Data) {
            withUnsafeBytes(of: n.littleEndian) { data.append(contentsOf: $0) }
        }
        var bin = Data()
        let positions = surface.positions.map { SIMD3($0.x, $0.z, -$0.y) }
        guard var minimum = positions.first, positions.count == colours.count,
              !surface.indices.isEmpty, surface.indices.count.isMultiple(of: 3) else {
            throw Failure.invalidMesh
        }
        var maximum = minimum
        for position in positions {
            minimum = pointwiseMin(minimum, position)
            maximum = pointwiseMax(maximum, position)
        }
        for values in [positions, colours] {
            for v in values {
                for f in [v.x, v.y, v.z] { append(f.bitPattern, to: &bin) }
            }
        }
        for index in surface.indices { append(index, to: &bin) }
        let positionBytes = positions.count * 12
        let indexOffset = positionBytes + colours.count * 12
        let description: [String: Any] = [
            "asset": ["version": "2.0"], "scene": 0, "scenes": [["nodes": [0]]], "nodes": [["mesh": 0]],
            "buffers": [["byteLength": bin.count]],
            "bufferViews": [
                ["buffer": 0, "byteOffset": 0, "byteLength": positionBytes, "target": 34962],
                ["buffer": 0, "byteOffset": positionBytes, "byteLength": colours.count * 12, "target": 34962],
                ["buffer": 0, "byteOffset": indexOffset, "byteLength": surface.indices.count * 4, "target": 34963],
            ],
            "accessors": [
                ["bufferView": 0, "componentType": 5126, "type": "VEC3", "count": positions.count,
                 "min": [minimum.x, minimum.y, minimum.z], "max": [maximum.x, maximum.y, maximum.z]],
                ["bufferView": 1, "componentType": 5126, "type": "VEC3", "count": colours.count],
                ["bufferView": 2, "componentType": 5125, "type": "SCALAR", "count": surface.indices.count],
            ],
            "meshes": [["primitives": [["attributes": ["POSITION": 0, "COLOR_0": 1], "indices": 2]]]],
        ]
        var json = try JSONSerialization.data(withJSONObject: description)
        while !json.count.isMultiple(of: 4) { json.append(0x20) }
        var file = Data()
        for n in [0x46546C67, 2, UInt32(28 + json.count + bin.count), UInt32(json.count), 0x4E4F534A] {
            append(n, to: &file)
        }
        file.append(json)
        append(UInt32(bin.count), to: &file)
        append(0x004E4942, to: &file)
        file.append(bin)
        return file
    }

    private struct GLTF: Decodable {
        struct Primitive: Decodable {
            let attributes: [String: Int]
            let indices: Int
            let mode: Int?
        }
        struct Mesh: Decodable { let primitives: [Primitive] }
        struct Accessor: Decodable {
            let bufferView, componentType, count: Int
            let type: String
            let byteOffset: Int?
            let normalized: Bool?
        }
        struct View: Decodable {
            let buffer, byteLength: Int
            let byteOffset, byteStride: Int?
        }
        let meshes: [Mesh]
        let accessors: [Accessor]
        let bufferViews: [View]
    }

    static func readGLB(_ data: Data) -> Self? {
        data.withUnsafeBytes { bytes in
            func uint32(_ i: Int) -> UInt32 {
                UInt32(littleEndian: bytes.loadUnaligned(fromByteOffset: i, as: UInt32.self))
            }
            guard bytes.count >= 28, uint32(0) == 0x46546C67, uint32(4) == 2,
                  Int(uint32(8)) == bytes.count, uint32(16) == 0x4E4F534A else { return nil }
            let endJSON = 20 + Int(uint32(12))
            guard endJSON <= bytes.count - 8, uint32(endJSON + 4) == 0x004E4942,
                  let gltf = try? JSONDecoder().decode(GLTF.self, from: Data(bytes[20..<endJSON])),
                  let primitive = gltf.meshes.first?.primitives.first, (primitive.mode ?? 4) == 4,
                  let position = primitive.attributes["POSITION"], let colour = primitive.attributes["COLOR_0"] else { return nil }
            let startBIN = endJSON + 8
            let binSize = Int(uint32(endJSON))
            guard binSize <= bytes.count - startBIN else { return nil }

            func accessor(_ index: Int, types: [String], components: [Int]) -> (GLTF.Accessor, Int, Int, Int)? {
                guard gltf.accessors.indices.contains(index) else { return nil }
                let a = gltf.accessors[index]
                guard types.contains(a.type), components.contains(a.componentType),
                      gltf.bufferViews.indices.contains(a.bufferView) else { return nil }
                let v = gltf.bufferViews[a.bufferView]
                let offset = v.byteOffset ?? 0, inner = a.byteOffset ?? 0
                let width = a.componentType == 5121 ? 1 : a.componentType == 5123 ? 2 : 4
                let length = (a.type == "SCALAR" ? 1 : a.type == "VEC3" ? 3 : 4) * width
                let stride = v.byteStride ?? length
                guard v.buffer == 0, offset >= 0, offset <= binSize,
                      v.byteLength >= length, v.byteLength <= binSize - offset,
                      inner >= 0, inner <= v.byteLength - length, stride >= length, a.count > 0,
                      (a.count - 1) <= (v.byteLength - inner - length) / stride else { return nil }
                return (a, startBIN + offset + inner, stride, width)
            }

            guard let (p, pOffset, pStride, _) = accessor(position, types: ["VEC3"], components: [5126]),
                  let (c, cOffset, cStride, width) = accessor(colour, types: ["VEC3", "VEC4"], components: [5121, 5123, 5126]),
                  let (i, iOffset, iStride, _) = accessor(primitive.indices, types: ["SCALAR"], components: [5121, 5123, 5125]),
                  p.count == c.count, i.count.isMultiple(of: 3),
                  c.componentType == 5126 || c.normalized == true else { return nil }
            func scalar(_ offset: Int, _ component: Int) -> UInt32 {
                switch component {
                case 5121: return UInt32(bytes[offset])
                case 5123: return UInt32(UInt16(littleEndian: bytes.loadUnaligned(fromByteOffset: offset, as: UInt16.self)))
                default: return uint32(offset)
                }
            }
            func channel(_ offset: Int) -> Float {
                let bits = scalar(offset, c.componentType)
                switch c.componentType {
                case 5121: return Float(bits) / 255
                case 5123: return Float(bits) / 65535
                default: return Float(bitPattern: bits)
                }
            }
            var positions = [SIMD3<Float>](), colours = [SIMD3<Float>]()
            positions.reserveCapacity(p.count)
            colours.reserveCapacity(c.count)
            for index in 0..<p.count {
                let j = pOffset + index * pStride, k = cOffset + index * cStride
                let v = SIMD3(Float(bitPattern: uint32(j)), -Float(bitPattern: uint32(j + 8)), Float(bitPattern: uint32(j + 4)))
                let rgb = SIMD3(channel(k), channel(k + width), channel(k + 2 * width))
                guard [v.x, v.y, v.z].allSatisfy(\.isFinite), [rgb.x, rgb.y, rgb.z].allSatisfy({ (0...1).contains($0) }) else { return nil }
                positions.append(v)
                colours.append(rgb)
            }
            let indices = (0..<i.count).map { scalar(iOffset + $0 * iStride, i.componentType) }
            guard indices.allSatisfy({ Int($0) < positions.count }) else { return nil }
            return Self(surface: MarchingCubes.Mesh(positions: positions, indices: indices), colours: colours)
        }
    }
}
