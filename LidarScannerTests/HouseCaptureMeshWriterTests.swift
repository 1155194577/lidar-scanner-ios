import ARKit
import Foundation
import simd
import XCTest
@testable import LidarScanner

final class HouseCaptureMeshWriterTests: XCTestCase {
    private let vertices = [
        HouseCaptureMeshWriter.Vertex(position: [1, 2, 3], normal: [0, 0, 1], coverage: 0, color: [10, 20, 30], inRoom: 1),
        HouseCaptureMeshWriter.Vertex(position: [-1.5, 0.25, 4], normal: [1, 0, 0], coverage: 0, color: [0, 0, 0], inRoom: 1),
    ]
    private let faces = [
        HouseCaptureMeshWriter.Face(indices: [0, 1, 0], classification: 2),
    ]

    func testHeaderIsExact() throws {
        let data = try write()
        let header = Data(expectedHeader(vertexCount: 2, faceCount: 1).utf8)
        XCTAssertEqual(data.prefix(header.count), header)
    }

    func testFileSizeMatchesHeaderAndRecordStrides() throws {
        let data = try write()
        let headerSize = expectedHeader(vertexCount: 2, faceCount: 1).utf8.count
        let vertexStride = 6 * 4 + 4 + 4 // 6 floats, coverage, 4 bytes
        let faceStride = 3 * 4 + 1 // 3 indices, class
        XCTAssertEqual(data.count, headerSize + 2 * vertexStride + 1 * faceStride)
    }

    func testRecordsAreLittleEndianAndOrdered() throws {
        let data = try write()
        let start = expectedHeader(vertexCount: 2, faceCount: 1).utf8.count

        XCTAssertEqual(readFloat(from: data, at: start + 0), 1)
        XCTAssertEqual(readFloat(from: data, at: start + 4), 2)
        XCTAssertEqual(readFloat(from: data, at: start + 8), 3)
        XCTAssertEqual(readFloat(from: data, at: start + 12), 0)
        XCTAssertEqual(readFloat(from: data, at: start + 16), 0)
        XCTAssertEqual(readFloat(from: data, at: start + 20), 1)
        XCTAssertEqual(readFloat(from: data, at: start + 24), 0)
        XCTAssertEqual(Array(data[(start + 28)..<(start + 32)]), [10, 20, 30, 1])

        XCTAssertEqual(readFloat(from: data, at: start + 32), -1.5)
        XCTAssertEqual(readFloat(from: data, at: start + 32 + 12), 1)

        let face = start + 2 * 32
        XCTAssertEqual(read(UInt32.self, from: data, at: face), 0)
        XCTAssertEqual(read(UInt32.self, from: data, at: face + 4), 1)
        XCTAssertEqual(read(UInt32.self, from: data, at: face + 8), 0)
        XCTAssertEqual(data[face + 12], 2)
    }

    func testClassIDMatchesConsumerIDs() {
        let cases: [(classification: ARMeshClassification, id: UInt8)] = [
            (.none, 0),
            (.wall, 1),
            (.floor, 2),
            (.ceiling, 3),
            (.table, 4),
            (.seat, 5),
            (.window, 6),
            (.door, 7),
        ]
        let ids = cases.map { HouseCaptureMeshWriter.classID($0.classification) }
        XCTAssertEqual(ids, cases.map { $0.id })
        XCTAssertEqual(ids, [0, 1, 2, 3, 4, 5, 6, 7])
        XCTAssertEqual(Set(ids).count, ids.count)
        XCTAssertTrue(ids.allSatisfy { (0...7).contains($0) })
    }

    func testTranslationLeavesNormalUnchanged() {
        var transform = matrix_identity_float4x4
        transform.columns.3 = SIMD4<Float>(12, -3, 5, 1)
        let normal = simd_normalize(SIMD3<Float>(1, 2, 3))
        assertEqual(HouseCaptureMeshWriter.worldNormal(normal, transform: transform), normal)
    }

    func testRotationRotatesNormalByNinetyDegrees() {
        var transform = matrix_identity_float4x4
        transform.columns.0 = SIMD4<Float>(0, 1, 0, 0)
        transform.columns.1 = SIMD4<Float>(-1, 0, 0, 0)
        transform.columns.3 = SIMD4<Float>(7, 8, 9, 1) // Translation must not affect a normal.
        assertEqual(HouseCaptureMeshWriter.worldNormal(SIMD3<Float>(1, 0, 0), transform: transform),
                    SIMD3<Float>(0, 1, 0))
    }

    private func write() throws -> Data {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        try HouseCaptureMeshWriter.write(vertices: vertices, faces: faces, to: url)
        return try Data(contentsOf: url)
    }

    private func expectedHeader(vertexCount: Int, faceCount: Int) -> String {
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

    private func assertEqual(_ actual: SIMD3<Float>, _ expected: SIMD3<Float>, accuracy: Float = 1e-6,
                             file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(actual.x, expected.x, accuracy: accuracy, file: file, line: line)
        XCTAssertEqual(actual.y, expected.y, accuracy: accuracy, file: file, line: line)
        XCTAssertEqual(actual.z, expected.z, accuracy: accuracy, file: file, line: line)
    }

    private func readFloat(from data: Data, at offset: Int) -> Float {
        Float(bitPattern: read(UInt32.self, from: data, at: offset))
    }

    private func read<T: FixedWidthInteger>(_ type: T.Type, from data: Data, at offset: Int) -> T {
        T(littleEndian: data.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: offset, as: T.self) })
    }
}
