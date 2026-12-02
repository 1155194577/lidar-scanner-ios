import XCTest
import simd
@testable import LidarScanner

final class SpaceScanTests: XCTestCase {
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
