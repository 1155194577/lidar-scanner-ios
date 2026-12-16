import CoreGraphics
import simd
import XCTest
@testable import LidarScanner

final class CameraTemplateTests: XCTestCase {
    private let bounds = BoundingSphere(center: SIMD3<Float>(3, -2, 5), radius: 2)
    private let up = SIMD3<Float>(0, 1, 0)
    private let fovY = Float(50) * .pi / 180

    private func fovX(_ aspect: AspectRatio) -> Float {
        2 * atan(tan(fovY / 2) * Float(aspect.value))
    }

    private func distance(_ pose: MarketingCameraPose) -> Float {
        simd_length(pose.position - pose.lookAt)
    }

    private func assertFinite(_ pose: MarketingCameraPose, _ label: String) {
        XCTAssertTrue(pose.position.x.isFinite && pose.position.y.isFinite && pose.position.z.isFinite, label)
        XCTAssertTrue(pose.fovY.isFinite && pose.fovY > 0, label)
    }

    // MARK: - Poses

    func testEveryTemplateLooksAtTheModelFromOutside() {
        for template in CameraTemplate.allCases {
            for t in [0.0, 0.5, 1.0] {
                for aspect in AspectRatio.allCases {
                    let pose = template.pose(at: t, bounds: bounds, aspect: aspect)
                    let label = "\(template) t=\(t) \(aspect)"
                    assertFinite(pose, label)
                    XCTAssertEqual(pose.lookAt, bounds.center, label)
                    XCTAssertEqual(pose.up, up, label)
                    XCTAssertGreaterThanOrEqual(distance(pose), bounds.radius, label)
                }
            }
        }
    }

    func testOrbit360LoopsExactly() {
        for aspect in AspectRatio.allCases {
            XCTAssertEqual(CameraTemplate.orbit360.pose(at: 0, bounds: bounds, aspect: aspect),
                           CameraTemplate.orbit360.pose(at: 1, bounds: bounds, aspect: aspect))
        }
    }

    func testModelStaysInsideTheFrustum() {
        for aspect in AspectRatio.allCases {
            let limit = min(fovY, fovX(aspect)) / 2
            for template in CameraTemplate.allCases {
                for step in 0...10 {
                    let t = Double(step) / 10
                    let pose = template.pose(at: t, bounds: bounds, aspect: aspect)
                    let angularRadius = asin(min(bounds.radius / distance(pose), 1))
                    XCTAssertLessThanOrEqual(angularRadius, limit + 1e-5,
                                             "\(template) \(aspect) t=\(t)")
                }
            }
        }
    }

    func testDegenerateBoundsStayFinite() {
        for radius in [Float(0), 1e-6, .nan, -1] {
            let sphere = BoundingSphere(center: SIMD3<Float>(1, 2, 3), radius: radius)
            for template in CameraTemplate.allCases {
                assertFinite(template.pose(at: 0.5, bounds: sphere, aspect: .portrait),
                             "\(template) radius=\(radius)")
            }
        }
    }

    func testTimeClampsToThePath() {
        for template in CameraTemplate.allCases {
            XCTAssertEqual(template.pose(at: -2, bounds: bounds, aspect: .square),
                           template.pose(at: 0, bounds: bounds, aspect: .square))
            XCTAssertEqual(template.pose(at: 7, bounds: bounds, aspect: .square),
                           template.pose(at: 1, bounds: bounds, aspect: .square))
        }
    }

    // MARK: - Metadata

    func testTitlesAndDurations() {
        for template in CameraTemplate.allCases {
            XCTAssertFalse(template.title.isEmpty)
            XCTAssertGreaterThan(template.defaultDuration, 0)
        }
    }

    func testAspectRatioSizes() {
        XCTAssertEqual(AspectRatio.portrait.size, CGSize(width: 1080, height: 1920))
        XCTAssertEqual(AspectRatio.square.size, CGSize(width: 1080, height: 1080))
        XCTAssertEqual(AspectRatio.landscape.size, CGSize(width: 1920, height: 1080))
        XCTAssertEqual(AspectRatio.square.value, 1)
    }
}
