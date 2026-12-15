import XCTest
@testable import LidarScanner

final class TrainingPoseTests: XCTestCase {
    func testIdentityPoseMapsWorldYToZ() {
        let identity: [Float] = [1, 0, 0, 0,  0, 1, 0, 0,  0, 0, 1, 0,  0, 0, 0, 1]
        let blender = TrainingPose.blenderCameraToWorld(arkitPose: identity)
        XCTAssertEqual(blender, [1, 0, 0, 0,  0, 0, 1, 0,  0, -1, 0, 0,  0, 0, 0, 1])
        // The world +Y axis (column 1) becomes +Z; the world +Z axis (column 2) becomes -Y.
        XCTAssertEqual(Array(blender[4..<7]), [0, 0, 1])
        XCTAssertEqual(Array(blender[8..<11]), [0, -1, 0])
    }

    func testTranslationIsRotatedNotKept() {
        let pose: [Float] = [1, 0, 0, 0,  0, 1, 0, 0,  0, 0, 1, 0,  1, 2, 3, 1]
        let blender = TrainingPose.blenderCameraToWorld(arkitPose: pose)
        XCTAssertEqual(Array(blender[12..<15]), [1, -3, 2])
    }

    func testWrongLengthPoseIsReturnedUnchanged() {
        XCTAssertEqual(TrainingPose.blenderCameraToWorld(arkitPose: [1, 2, 3]), [1, 2, 3])
        XCTAssertEqual(TrainingPose.blenderCameraToWorld(arkitPose: []), [])
    }

    func testResultStaysARotation() {
        // A tilted, twisted pose: rotation about a generic axis plus translation (column-major).
        let pose: [Float] = [0.36, -0.8, -0.48, 0,
                             0.48, 0.6, -0.64, 0,
                             0.8, 0, 0.6, 0,
                             1, 2, 3, 1]
        let blender = TrainingPose.blenderCameraToWorld(arkitPose: pose)
        let columns = (0..<3).map { Array(blender[($0 * 4)..<($0 * 4 + 3)]) }
        for column in columns {
            XCTAssertEqual(column.reduce(0) { $0 + $1 * $1 }, 1, accuracy: 1e-5)
        }
        for (a, b) in [(0, 1), (0, 2), (1, 2)] {
            XCTAssertEqual(zip(columns[a], columns[b]).reduce(0) { $0 + $1.0 * $1.1 }, 0, accuracy: 1e-5)
        }
        // Right-handed: det = c0 · (c1 × c2) = 1.
        let (c0, c1, c2) = (columns[0], columns[1], columns[2])
        let cross = [c1[1] * c2[2] - c1[2] * c2[1],
                     c1[2] * c2[0] - c1[0] * c2[2],
                     c1[0] * c2[1] - c1[1] * c2[0]]
        XCTAssertEqual(zip(c0, cross).reduce(0) { $0 + $1.0 * $1.1 }, 1, accuracy: 1e-5)
        XCTAssertEqual(Array(blender[12..<15]), [1, -3, 2])
    }

    func testKnownRotationMatchesManualProduct() {
        // 90° rotation about world Z, then translate by (1, 2, 3). Column-major.
        let pose: [Float] = [0, 1, 0, 0,
                             -1, 0, 0, 0,
                             0, 0, 1, 0,
                             1, 2, 3, 1]
        // R · M where R = [[1,0,0],[0,0,-1],[0,1,0]] and M = [[0,-1,0],[1,0,0],[0,0,1]]:
        // [[0,-1,0],[0,0,-1],[1,0,0]], translation (1, 2, 3) -> (1, -3, 2).
        XCTAssertEqual(TrainingPose.blenderCameraToWorld(arkitPose: pose),
                       [0, 0, 1, 0,
                        -1, 0, 0, 0,
                        0, -1, 0, 0,
                        1, -3, 2, 1])
    }

    private let intrinsics = CameraIntrinsics(fx: 500, fy: 600, cx: 100.5, cy: 200.25, width: 400, height: 300)

    /// The documented stored-pixel to upright-pixel mapping (origin top-left).
    private func uprightPixel(_ x: Double, _ y: Double, orientation: Int,
                              width: Double, height: Double) -> (x: Double, y: Double) {
        switch orientation {
        case 3: return (width - 1 - x, height - 1 - y)
        case 6: return (height - 1 - y, x)
        case 8: return (y, width - 1 - x)
        default: return (x, y)
        }
    }

    func testUprightPrincipalPointFollowsPixelMappingForEveryOrientation() {
        for orientation in [1, 3, 6, 8] {
            let result = TrainingPose.upright(intrinsics, exifOrientation: orientation)
            let expected = uprightPixel(intrinsics.cx, intrinsics.cy, orientation: orientation,
                                        width: Double(intrinsics.width), height: Double(intrinsics.height))
            XCTAssertEqual(result.cx, expected.x, accuracy: 1e-9, "orientation \(orientation)")
            XCTAssertEqual(result.cy, expected.y, accuracy: 1e-9, "orientation \(orientation)")
        }
    }

    func testUprightMapsAllFourCornersConsistently() {
        let width = Double(intrinsics.width)
        let height = Double(intrinsics.height)
        let storedCorners = [(0.0, 0.0), (width - 1, 0), (0, height - 1), (width - 1, height - 1)]
        for orientation in [1, 3, 6, 8] {
            let result = TrainingPose.upright(intrinsics, exifOrientation: orientation)
            let uprightWidth = Double(result.width)
            let uprightHeight = Double(result.height)
            let mapped = storedCorners.map {
                uprightPixel($0.0, $0.1, orientation: orientation, width: width, height: height)
            }
            let expectedCorners = [(0.0, 0.0), (uprightWidth - 1, 0), (0, uprightHeight - 1),
                                   (uprightWidth - 1, uprightHeight - 1)]
            for corner in mapped {
                XCTAssertTrue((0...uprightWidth - 1).contains(corner.x)
                              && (0...uprightHeight - 1).contains(corner.y),
                              "orientation \(orientation): \(corner) outside upright image")
                XCTAssertTrue(expectedCorners.contains { abs($0.0 - corner.x) < 1e-9 && abs($0.1 - corner.y) < 1e-9 },
                              "orientation \(orientation): \(corner) is not an upright corner")
            }
        }
    }

    func testUprightSwapsAxesAndDimensionsForQuarterTurns() {
        for orientation in [6, 8] {
            let result = TrainingPose.upright(intrinsics, exifOrientation: orientation)
            XCTAssertEqual(result.fx, intrinsics.fy)
            XCTAssertEqual(result.fy, intrinsics.fx)
            XCTAssertEqual(result.width, intrinsics.height)
            XCTAssertEqual(result.height, intrinsics.width)
        }
        let rotated = TrainingPose.upright(intrinsics, exifOrientation: 3)
        XCTAssertEqual(rotated.fx, intrinsics.fx)
        XCTAssertEqual(rotated.fy, intrinsics.fy)
        XCTAssertEqual(rotated.width, intrinsics.width)
        XCTAssertEqual(rotated.height, intrinsics.height)
    }

    func testUprightHalfTurnIsItsOwnInverse() {
        let once = TrainingPose.upright(intrinsics, exifOrientation: 3)
        XCTAssertEqual(TrainingPose.upright(once, exifOrientation: 3), intrinsics)
    }

    func testUprightQuarterTurnsInvertEachOther() {
        let six = TrainingPose.upright(intrinsics, exifOrientation: 6)
        XCTAssertEqual(TrainingPose.upright(six, exifOrientation: 8), intrinsics)
    }

    func testUprightIsIdentityForOrientationOneAndUnknownValues() {
        XCTAssertEqual(TrainingPose.upright(intrinsics, exifOrientation: 1), intrinsics)
        XCTAssertEqual(TrainingPose.upright(intrinsics, exifOrientation: 5), intrinsics)
        XCTAssertEqual(TrainingPose.upright(intrinsics, exifOrientation: 0), intrinsics)
    }

    /// A generic tilted, twisted rotation (orthonormal, right-handed) plus translation, column-major.
    private let tiltedPose: [Float] = [0.36, -0.8, -0.48, 0,
                                       0.48, 0.6, -0.64, 0,
                                       0.8, 0, 0.6, 0,
                                       1, 2, 3, 1]

    func testUprightCameraRotatesColumnsForEachOrientation() {
        // Identity camera axes plus a translation, so each expected column is readable by hand.
        let pose: [Float] = [1, 0, 0, 0,  0, 1, 0, 0,  0, 0, 1, 0,  1, 2, 3, 1]
        XCTAssertEqual(TrainingPose.uprightCamera(arkitPose: pose, exifOrientation: 1), pose)
        XCTAssertEqual(TrainingPose.uprightCamera(arkitPose: pose, exifOrientation: 3),
                       [-1, 0, 0, 0,  0, -1, 0, 0,  0, 0, 1, 0,  1, 2, 3, 1])
        XCTAssertEqual(TrainingPose.uprightCamera(arkitPose: pose, exifOrientation: 6),
                       [0, 1, 0, 0,  -1, 0, 0, 0,  0, 0, 1, 0,  1, 2, 3, 1])
        XCTAssertEqual(TrainingPose.uprightCamera(arkitPose: pose, exifOrientation: 8),
                       [0, -1, 0, 0,  1, 0, 0, 0,  0, 0, 1, 0,  1, 2, 3, 1])
    }

    func testUprightCameraQuarterTurnsInvertEachOther() {
        let six = TrainingPose.uprightCamera(arkitPose: tiltedPose, exifOrientation: 6)
        for (actual, expected) in zip(TrainingPose.uprightCamera(arkitPose: six, exifOrientation: 8), tiltedPose) {
            XCTAssertEqual(actual, expected, accuracy: 1e-6)
        }
        let half = TrainingPose.uprightCamera(arkitPose: tiltedPose, exifOrientation: 3)
        for (actual, expected) in zip(TrainingPose.uprightCamera(arkitPose: half, exifOrientation: 3), tiltedPose) {
            XCTAssertEqual(actual, expected, accuracy: 1e-6)
        }
    }

    func testUprightCameraStaysARotationForEveryOrientation() {
        for orientation in [1, 3, 6, 8] {
            let upright = TrainingPose.uprightCamera(arkitPose: tiltedPose, exifOrientation: orientation)
            let columns = (0..<3).map { Array(upright[($0 * 4)..<($0 * 4 + 3)]) }
            for column in columns {
                XCTAssertEqual(column.reduce(0) { $0 + $1 * $1 }, 1, accuracy: 1e-5, "orientation \(orientation)")
            }
            for (a, b) in [(0, 1), (0, 2), (1, 2)] {
                XCTAssertEqual(zip(columns[a], columns[b]).reduce(0) { $0 + $1.0 * $1.1 }, 0,
                               accuracy: 1e-5, "orientation \(orientation)")
            }
            // Right-handed: det = c0 · (c1 × c2) = 1.
            let (c0, c1, c2) = (columns[0], columns[1], columns[2])
            let cross = [c1[1] * c2[2] - c1[2] * c2[1],
                         c1[2] * c2[0] - c1[0] * c2[2],
                         c1[0] * c2[1] - c1[1] * c2[0]]
            XCTAssertEqual(zip(c0, cross).reduce(0) { $0 + $1.0 * $1.1 }, 1,
                           accuracy: 1e-5, "orientation \(orientation)")
            XCTAssertEqual(Array(upright[12..<16]), [1, 2, 3, 1])
        }
    }

    func testUprightCameraIsIdentityForUnknownOrientationAndWrongLength() {
        let pose: [Float] = [1, 0, 0, 0,  0, 1, 0, 0,  0, 0, 1, 0,  1, 2, 3, 1]
        XCTAssertEqual(TrainingPose.uprightCamera(arkitPose: pose, exifOrientation: 0), pose)
        XCTAssertEqual(TrainingPose.uprightCamera(arkitPose: pose, exifOrientation: 5), pose)
        XCTAssertEqual(TrainingPose.uprightCamera(arkitPose: [1, 2, 3], exifOrientation: 6), [1, 2, 3])
        XCTAssertEqual(TrainingPose.uprightCamera(arkitPose: [], exifOrientation: 6), [])
    }

    /// Camera-space ray through a pixel: x right, y up (pixel y grows down). The image centre is
    /// at (W - 1) / 2, the same centre `TrainingPose.upright` reflects the principal point about.
    private func ray(cx: Double, cy: Double, width: Int, height: Int) -> (x: Double, y: Double) {
        (cx - (Double(width) - 1) / 2, -(cy - (Double(height) - 1) / 2))
    }

    func testUprightCameraMatchesUprightIntrinsics() {
        let stored = ray(cx: intrinsics.cx, cy: intrinsics.cy,
                         width: intrinsics.width, height: intrinsics.height)
        // A camera axis (x right, y up, z forward) as the identity pose's columns.
        let identity: [Float] = [1, 0, 0, 0,  0, 1, 0, 0,  0, 0, 1, 0,  0, 0, 0, 1]
        for orientation in [1, 3, 6, 8] {
            // Express the stored ray in the upright camera axes from uprightCamera.
            let pose = TrainingPose.uprightCamera(arkitPose: identity, exifOrientation: orientation)
            let uprightX = (x: Double(pose[0]), y: Double(pose[1]))
            let uprightY = (x: Double(pose[4]), y: Double(pose[5]))
            let mapped = (x: stored.x * uprightX.x + stored.y * uprightX.y,
                          y: stored.x * uprightY.x + stored.y * uprightY.y)
            // The same ray from the upright intrinsics.
            let uprightIntrinsics = TrainingPose.upright(intrinsics, exifOrientation: orientation)
            let upright = ray(cx: uprightIntrinsics.cx, cy: uprightIntrinsics.cy,
                              width: uprightIntrinsics.width, height: uprightIntrinsics.height)
            XCTAssertEqual(mapped.x, upright.x, accuracy: 1e-6, "orientation \(orientation)")
            XCTAssertEqual(mapped.y, upright.y, accuracy: 1e-6, "orientation \(orientation)")
        }
    }
}
