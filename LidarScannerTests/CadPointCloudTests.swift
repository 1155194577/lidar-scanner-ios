import XCTest
@testable import LidarScanner

final class CadPointCloudTests: XCTestCase {
    private let identityPose: [Float] = [
        1, 0, 0, 0,
        0, 1, 0, 0,
        0, 0, 1, 0,
        0, 0, 0, 1,
    ]

    func testZUpMappingAndInverse() {
        let point = SIMD3<Float>(1, 2, 3)
        let up = CadPointCloud.zUp(point)
        XCTAssertEqual(up, SIMD3<Float>(1, 3, -2))
        let back = SIMD3<Float>(up.x, -up.z, up.y)
        XCTAssertEqual(back, point)
    }

    func testBackProjectsKnownPixelsWithIdentityPose() {
        var depth = [Float32](repeating: 0, count: 4 * 3)
        depth[0] = 2              // u = 0, v = 0: left of and above centre
        depth[2 * 4 + 3] = 2      // u = 3, v = 2: right of and below centre
        let points = CadPointCloud.points(from: frame(depth: depth))
        XCTAssertEqual(points.count, 2)
        XCTAssertEqual(points[0].position, SIMD3<Float>(-1.5, 1, -2))
        XCTAssertEqual(points[1].position, SIMD3<Float>(1.5, -1, -2))
        XCTAssertGreaterThan(points[1].position.x, 0)
        XCTAssertLessThan(points[1].position.y, 0)
    }

    func testDropsInvalidDepthAndNoReadingConfidence() {
        let depth: [Float32] = [1, 0, -1, .nan, 2, .infinity, 1, 1, 1, 1, 1, 1]
        var confidence = [UInt8](repeating: 2, count: depth.count)
        confidence[6] = 255
        confidence[7] = 0
        let points = CadPointCloud.points(from: frame(depth: depth, confidence: confidence))
        XCTAssertEqual(points.count, 6)

        let withoutConfidence = CadPointCloud.points(from: frame(depth: depth))
        XCTAssertEqual(withoutConfidence.count, 8)
    }

    func testSamplesColorFromScaledImagePixel() {
        var depth = [Float32](repeating: 0, count: 4 * 3)
        depth[2 * 4 + 3] = 1
        var requested: (Int, Int)?
        let points = CadPointCloud.points(from: frame(depth: depth, imageWidth: 7, imageHeight: 5,
                                                     imageColor: { x, y in
            requested = (x, y)
            return [10, 20, 30]
        }))
        XCTAssertEqual(points.count, 1)
        // u_img = (3 + 0.5) * 7 / 4 - 0.5 = 5.625 -> 6; v_img = (2 + 0.5) * 5 / 3 - 0.5 = 3.67 -> 4.
        XCTAssertEqual(requested?.0, 6)
        XCTAssertEqual(requested?.1, 4)
        XCTAssertEqual(points[0].color, SIMD3<UInt8>(10, 20, 30))
    }

    func testVoxelAveragingMergesNearbyAndKeepsDistantPoints() {
        let samples = [
            CadPointCloud.Sample(position: [0.1, 0.1, 0.1], color: [10, 20, 30]),
            CadPointCloud.Sample(position: [0.2, 0.2, 0.2], color: [20, 40, 60]),
            CadPointCloud.Sample(position: [5.5, 0, 0], color: [1, 2, 3]),
        ]
        let result = CadPointCloud.voxelized(samples, voxelSize: 1)
        XCTAssertEqual(result.count, 2)
        XCTAssertEqual(result[0].position.x, 0.15, accuracy: 1e-6)
        XCTAssertEqual(result[0].position.y, 0.15, accuracy: 1e-6)
        XCTAssertEqual(result[0].position.z, 0.15, accuracy: 1e-6)
        XCTAssertEqual(result[0].color, SIMD3<UInt8>(15, 30, 45))
        XCTAssertEqual(result[1].position, SIMD3<Float>(5.5, 0, 0))
        XCTAssertEqual(result[1].color, SIMD3<UInt8>(1, 2, 3))
    }

    func testVoxelResultSortsByIndex() {
        let samples = [
            CadPointCloud.Sample(position: [0.5, 0, 3.5], color: [1, 1, 1]),
            CadPointCloud.Sample(position: [0.5, 2.5, 0], color: [2, 2, 2]),
            CadPointCloud.Sample(position: [1.5, 0, 0], color: [3, 3, 3]),
            CadPointCloud.Sample(position: [0.5, 0, 1.5], color: [4, 4, 4]),
        ]
        let result = CadPointCloud.voxelized(samples, voxelSize: 1)
        XCTAssertEqual(result.map(\.color), [[4, 4, 4], [1, 1, 1], [2, 2, 2], [3, 3, 3]])
    }

    func testVoxelGridDoesNotGrowWithDuplicateSamples() {
        var grid = CadPointCloud.VoxelGrid(size: 1)
        let samples = (0..<10_000).map { index in
            CadPointCloud.Sample(position: [0.25 + Float(index % 100) * 0.005, 0.5, 0.5],
                                 color: [1, 2, 3])
        }
        grid.add(samples)
        let result = grid.result()
        XCTAssertEqual(result.count, 1)
        XCTAssertEqual(result[0].position.x, 0.4975, accuracy: 1e-6)
    }

    func testWritesBinaryPLYHeaderSizeAndLittleEndianFloats() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".ply")
        defer { try? FileManager.default.removeItem(at: url) }
        let samples = [
            CadPointCloud.Sample(position: [1, 2, 3], color: [1, 2, 3]),
            CadPointCloud.Sample(position: [4, 5, 6], color: [4, 5, 6]),
        ]
        try CadPointCloud.writePLY(samples, to: url)

        let data = try Data(contentsOf: url)
        let header = """
        ply
        format binary_little_endian 1.0
        element vertex 2
        property float x
        property float y
        property float z
        property uchar red
        property uchar green
        property uchar blue
        end_header

        """
        let headerData = Data(header.utf8)
        XCTAssertEqual(data.prefix(headerData.count), headerData)
        XCTAssertEqual(data.count, headerData.count + 2 * 15)

        let rows = data.subdata(in: headerData.count..<data.count)
        // Z-up: (1, 2, 3) -> (1, 3, -2); (4, 5, 6) -> (4, 6, -5).
        XCTAssertEqual(readFloat(rows, at: 0), 1)
        XCTAssertEqual(readFloat(rows, at: 4), 3)
        XCTAssertEqual(readFloat(rows, at: 8), -2)
        XCTAssertEqual(rows[12..<15], Data([1, 2, 3]))
        XCTAssertEqual(readFloat(rows, at: 15), 4)
        XCTAssertEqual(readFloat(rows, at: 19), 6)
        XCTAssertEqual(readFloat(rows, at: 23), -5)
        XCTAssertEqual(rows[27..<30], Data([4, 5, 6]))

        let missingDirectory = URL(fileURLWithPath: "/nonexistent/directory/out.ply")
        XCTAssertThrowsError(try CadPointCloud.writePLY(samples, to: missingDirectory))
    }

    private func frame(depth: [Float32], confidence: [UInt8]? = nil,
                       width: Int = 4, height: Int = 3,
                       intrinsics: CameraIntrinsics = CameraIntrinsics(fx: 2, fy: 2, cx: 2, cy: 1.5,
                                                                      width: 4, height: 3),
                       pose: [Float]? = nil,
                       imageWidth: Int = 7, imageHeight: Int = 5,
                       imageColor: @escaping (Int, Int) -> SIMD3<UInt8> = { _, _ in [255, 255, 255] })
        -> CadPointCloud.FrameInput {
        CadPointCloud.FrameInput(depth: depth, confidence: confidence, width: width, height: height,
                                 intrinsics: intrinsics, pose: pose ?? identityPose,
                                 imageWidth: imageWidth, imageHeight: imageHeight, imageColor: imageColor)
    }

    private func readFloat(_ data: Data, at offset: Int) -> Float {
        Float(bitPattern: UInt32(littleEndian: data.withUnsafeBytes {
            $0.loadUnaligned(fromByteOffset: offset, as: UInt32.self)
        }))
    }
}
