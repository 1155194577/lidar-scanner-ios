import XCTest
import simd
@testable import LidarScanner

final class SpaceScanTests: XCTestCase {
    func testUprightRotationUndoesUpsideDownReconstruction() throws {
        let world = (0..<30).map { index -> SpaceScanUpright.Point in
            let angle = Double(index) * 0.3
            return [2 * cos(angle), 1.3 + 0.1 * sin(Double(index)), 1.5 * sin(angle)]
        }
        let model = world.map { SpaceScanUpright.Point($0.x, -$0.y, -$0.z) * 0.97 + [4, 1, -2] }
        let rotation = try XCTUnwrap(SpaceScanUpright.rotation(fromModel: model, toWorld: world))
        let up = rotation.apply([0, -1, 0])
        XCTAssertEqual(up.y, 1, accuracy: 1e-6)
        XCTAssertEqual(rotation.apply([1, 0, 0]).x, 1, accuracy: 1e-6)
    }

    func testUprightRotationNeedsCamerasThatPinItDown() {
        let line = (0..<10).map { SpaceScanUpright.Point(Double($0), 1, 0) }
        XCTAssertNil(SpaceScanUpright.rotation(fromModel: line, toWorld: line))
        let square: [SpaceScanUpright.Point] = [[0, 0, 0], [1, 0, 0], [1, 0, 1], [0, 0, 1]]
        XCTAssertNil(SpaceScanUpright.rotation(fromModel: Array(square.prefix(2)), toWorld: Array(square.prefix(2))))
        XCTAssertNil(SpaceScanUpright.rotation(fromModel: square, toWorld: [[0, 0, 0], [3, 0, 0], [0, 0, 0.2], [0, 2, 1]]))
    }

    func testUprightPackageKeepsOriginalFilesBehindRotatedRootLayer() throws {
        let entries = [
            SpaceScanUpright.Entry(name: "baked_mesh.usdc", data: Data(repeating: 7, count: 100)),
            SpaceScanUpright.Entry(name: "0/texture.png", data: Data((0..<255).map { UInt8($0) })),
        ]
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let source = directory.appendingPathComponent("built.usdz")
        let output = directory.appendingPathComponent("upright.usdz")
        try SpaceScanUpright.storedArchive(entries).write(to: source)
        let flip = SpaceScanUpright.Rotation(rows: [[1, 0, 0], [0, -1, 0], [0, 0, -1]])
        try SpaceScanUpright.writeUpright(source, rotation: flip, to: output)

        let archive = try Data(contentsOf: output)
        let written = try SpaceScanUpright.readStoredEntries(archive)
        XCTAssertEqual(written.map(\.name), ["Space.usda", "baked_mesh.usdc", "0/texture.png"])
        XCTAssertEqual(Array(written.dropFirst()), entries)
        let layer = String(decoding: written[0].data, as: UTF8.self)
        XCTAssertTrue(layer.contains("(1, 0, 0, 0), (0, -1, 0, 0), (0, 0, -1, 0), (0, 0, 0, 1)"))
        XCTAssertTrue(layer.contains("@./baked_mesh.usdc@"))
        for entry in written {
            let range = try XCTUnwrap(archive.range(of: entry.data))
            XCTAssertEqual((range.lowerBound - archive.startIndex) % 64, 0, entry.name)
        }
        XCTAssertEqual(SpaceScanUpright.crc32(Data("123456789".utf8)), 0xCBF4_3926)
    }

    func testPhotoCoverageRequiresVisibleFrontFacingSurfaceWithinRange() {
        let photo = makePhoto()
        XCTAssertTrue(photo.sees(center: [0, 0, -2], normal: [0, 0, 1]))
        XCTAssertFalse(photo.sees(center: [3, 0, -2], normal: [0, 0, 1]))
        XCTAssertFalse(photo.sees(center: [0, 0, -4.1], normal: [0, 0, 1]))
        XCTAssertFalse(photo.sees(center: [0, 0, 2], normal: [0, 0, -1]))
        XCTAssertFalse(photo.sees(center: [0, 0, -2], normal: [0, 0, -1]))
        XCTAssertFalse(photo.sees(center: [0, 0, -2], normal: [0.92, 0, 0.39]))
    }

    func testDepthRejectsAFaceBehindAnotherSurface() {
        let photo = makePhoto(depth: SpaceScanCoverage.Depth(width: 2, height: 2, metres: [1, 1, 1, 1]))
        XCTAssertTrue(photo.sees(center: [0, 0, -1.05], normal: [0, 0, 1]))
        XCTAssertFalse(photo.sees(center: [0, 0, -2], normal: [0, 0, 1]))
    }

    func testDepthDownsamplePreservesNearOccluderAtFurnitureEdge() throws {
        let depth = try XCTUnwrap(SpaceScanCoverage.Depth.downsample(width: 128, height: 96) { x, y in
            switch (x, y) {
            case (64, 49): return 0
            case (65, 48): return .nan
            case (65, 49): return 1
            default: return 3
            }
        })
        XCTAssertEqual(depth.distance(at: [0.5, 0.5]), 1)
        let photo = makePhoto(depth: depth)
        XCTAssertTrue(photo.sees(center: [0, 0, -1.05], normal: [0, 0, 1]))
        XCTAssertFalse(photo.sees(center: [0, 0, -2], normal: [0, 0, 1]))
    }

    func testAutomaticShotsRequireTimeAndMovementOrRotation() {
        typealias Shot = SpaceScanCoverage.Shot
        let previous = Shot(transform: matrix_identity_float4x4, time: 0)
        var shifted = matrix_identity_float4x4
        shifted.columns.3.x = 0.3
        let rotated = simd_float4x4(simd_quatf(angle: .pi / 6, axis: [0, 1, 0]))
        let rolled = simd_float4x4(simd_quatf(angle: .pi / 6, axis: [0, 0, 1]))
        XCTAssertTrue(SpaceScanCoverage.shouldTakePhoto(previous, after: nil, manual: false))
        XCTAssertFalse(SpaceScanCoverage.shouldTakePhoto(Shot(transform: shifted, time: 0.3), after: previous, manual: false))
        XCTAssertFalse(SpaceScanCoverage.shouldTakePhoto(Shot(transform: previous.transform, time: 1), after: previous, manual: false))
        XCTAssertTrue(SpaceScanCoverage.shouldTakePhoto(Shot(transform: shifted, time: 1), after: previous, manual: false))
        XCTAssertTrue(SpaceScanCoverage.shouldTakePhoto(Shot(transform: rotated, time: 1), after: previous, manual: false))
        XCTAssertTrue(SpaceScanCoverage.shouldTakePhoto(Shot(transform: rolled, time: 1), after: previous, manual: false))
        XCTAssertTrue(SpaceScanCoverage.shouldTakePhoto(previous, after: previous, manual: true))
    }

    private func makePhoto(depth: SpaceScanCoverage.Depth? = nil) -> SpaceScanCoverage.Photo {
        SpaceScanCoverage.Photo(
            shot: .init(transform: matrix_identity_float4x4, time: 0),
            worldToCamera: matrix_identity_float4x4,
            intrinsics: simd_float3x3(columns: ([100, 0, 0], [0, 100, 0], [50, 50, 1])),
            imageSize: [100, 100], depth: depth
        )
    }

    func testFinishAvailabilityAtPhotoLimits() {
        typealias Finish = SpaceScanModel.CaptureFinish
        XCTAssertEqual(Finish(shots: 4, limit: 150), .unavailable)
        XCTAssertEqual(Finish(shots: 5, limit: 150), .early)
        XCTAssertEqual(Finish(shots: 149, limit: 150), .early)
        XCTAssertEqual(Finish(shots: 150, limit: 150), .atLimit)
    }
}
