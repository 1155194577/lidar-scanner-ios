import XCTest
@testable import LidarScanner

final class ObjectDepthTests: XCTestCase {
    func testVisionBoxMapsToSensorCoordinatesInAllOrientations() {
        let box = CGRect(x: 0.125, y: 0.25, width: 0.25, height: 0.125)
        XCTAssertEqual(CameraImageRotation.up.sensorBox(for: box),
                       CGRect(x: 0.125, y: 0.625, width: 0.25, height: 0.125))
        XCTAssertEqual(CameraImageRotation.right.sensorBox(for: box),
                       CGRect(x: 0.625, y: 0.625, width: 0.125, height: 0.25))
        XCTAssertEqual(CameraImageRotation.down.sensorBox(for: box),
                       CGRect(x: 0.625, y: 0.25, width: 0.25, height: 0.125))
        XCTAssertEqual(CameraImageRotation.left.sensorBox(for: box),
                       CGRect(x: 0.25, y: 0.125, width: 0.125, height: 0.25))
    }

    func testPortraitBoxSamplesMatchingPartOfNonSquareDepthMap() {
        let grid = ObjectDepth(width: 4, height: 2, depth: [50, 50, 50, 50, 2, 6, 50, 50],
                               confidence: Array(repeating: 2, count: 8))
        let box = CameraImageRotation.right.sensorBox(for: CGRect(x: 0, y: 0.5, width: 0.5, height: 0.5))
        XCTAssertEqual(grid.medianMetres(in: box, minimumConfidence: 1), 4)
    }

    func testMedianIncludesOnlyValidConfidentSamplesInsideBox() {
        let grid = ObjectDepth(width: 4, height: 3, depth: [100, 100, 100, 100, 9, 1, 500, 999, 3, 5, 0, 999],
                               confidence: [2, 2, 2, 2, 2, 1, 0, 2, 2, 2, 2, 2])
        let box = CGRect(x: 0, y: 1.0 / 3, width: 0.75, height: 2.0 / 3)
        XCTAssertEqual(grid.medianMetres(in: box, minimumConfidence: 1), 4)
        XCTAssertEqual(grid.medianMetres(in: box, minimumConfidence: 2), 5)
    }

    func testBoxesClipToImageAndEmptyBoxesHaveNoDepth() {
        let box = CameraImageRotation.up.sensorBox(for: CGRect(x: -0.25, y: 0.25, width: 0.75, height: 0.5))
        XCTAssertEqual(box, CGRect(x: 0, y: 0.25, width: 0.5, height: 0.5))
        let grid = ObjectDepth(width: 2, height: 1, depth: [2, 6], confidence: [2, 2])
        XCTAssertEqual(grid.medianMetres(in: box, minimumConfidence: 1), 2)
        XCTAssertNil(grid.medianMetres(in: .null, minimumConfidence: 1))
        XCTAssertNil(grid.medianMetres(in: .zero, minimumConfidence: 1))
        XCTAssertNil(grid.medianMetres(in: CGRect(x: 2, y: 0, width: 1, height: 1), minimumConfidence: 1))
        XCTAssertNil(grid.medianMetres(in: CGRect(x: 0, y: 0, width: 0.1, height: 1), minimumConfidence: 1))
    }

    func testInvalidDepthOrMissingConfidenceDoesNotProduceDistance() {
        let grid = ObjectDepth(width: 5, height: 1, depth: [0, -1, .nan, .infinity, 8],
                               confidence: [2, 2, 2, 2, 0])
        XCTAssertNil(grid.medianMetres(in: ObjectDepth.imageBounds, minimumConfidence: 1))
        let unconfirmed = ObjectDepth(width: 1, height: 1, depth: [3], confidence: nil)
        XCTAssertNil(unconfirmed.medianMetres(in: ObjectDepth.imageBounds, minimumConfidence: 1))
    }

    func testDepthPointsUseSubsampledPixelCentersAndDropInvalidValues() {
        let grid = ObjectDepth(width: 4, height: 4, depth: [1, 1, 1, 1, 1, 2, 1, .nan, 1, 1, 1, 1, 1, -1, 1, 5],
                               confidence: nil)
        let samples = grid.samples(every: 2)
        XCTAssertEqual(samples.map(\.position), [CGPoint(x: 0.375, y: 0.375), CGPoint(x: 0.875, y: 0.875)])
        XCTAssertEqual(samples.map(\.metres), [2, 5])
    }
}
