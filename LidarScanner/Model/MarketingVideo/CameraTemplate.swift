import CoreGraphics
import Foundation
import simd

/// Output aspect ratios for a marketing video.
enum AspectRatio: String, CaseIterable, Codable {
    case portrait = "9:16"
    case square = "1:1"
    case landscape = "16:9"

    /// Export pixel size: 1080x1920, 1080x1080, 1920x1080.
    var size: CGSize {
        switch self {
        case .portrait: return CGSize(width: 1080, height: 1920)
        case .square: return CGSize(width: 1080, height: 1080)
        case .landscape: return CGSize(width: 1920, height: 1080)
        }
    }

    var value: CGFloat { size.width / size.height }
}

/// The model's bounding sphere in world space.
struct BoundingSphere: Equatable {
    var center: SIMD3<Float>
    var radius: Float
}

/// Where a frame's camera is.
struct MarketingCameraPose: Equatable {
    var position: SIMD3<Float>
    var lookAt: SIMD3<Float>
    var up: SIMD3<Float>
    var fovY: Float
}

/// A camera path over the model, normalised to t in 0...1.
enum CameraTemplate: String, CaseIterable, Identifiable {
    case orbit360
    case orbit180
    case dollyIn

    var id: String { rawValue }

    var title: String {
        switch self {
        case .orbit360: return "Orbit 360°"
        case .orbit180: return "Orbit 180°"
        case .dollyIn: return "Dolly In"
        }
    }

    /// Seconds at the default speed; a requested duration scales the path speed, not the path.
    var defaultDuration: TimeInterval {
        switch self {
        case .orbit360: return 12
        case .orbit180: return 8
        case .dollyIn: return 6
        }
    }

    func pose(at t: Double, bounds: BoundingSphere, aspect: AspectRatio) -> MarketingCameraPose {
        let t = min(max(t, 0), 1)
        let radius: Float = bounds.radius.isFinite && bounds.radius > 0 ? bounds.radius : 0.001
        let fovY = Float(50) * .pi / 180
        let fovX = 2 * atan(tan(fovY / 2) * Float(aspect.value))
        let fitDistance = radius / tan(min(fovY, fovX) / 2) * 1.15

        let azimuth: Double
        let elevation: Double
        var dolly = 1.0
        switch self {
        case .orbit360:
            azimuth = 360 * Self.easedOrbit(t)
            elevation = 20
        case .orbit180:
            azimuth = -60 + 120 * sin(.pi * t)
            elevation = 20
        case .dollyIn:
            azimuth = 30 * t
            elevation = 10 + 15 * t
            dolly = 1 + 1.2 * (1 - Self.smoothstep(t))
        }

        // Wrap before converting so a full turn lands on the exact same direction as t = 0.
        let az = Float(azimuth.truncatingRemainder(dividingBy: 360) * .pi / 180)
        let el = Float(elevation * .pi / 180)
        let offset = SIMD3<Float>(cos(el) * sin(az), sin(el), cos(el) * cos(az))
            * (fitDistance * Float(dolly))
        return MarketingCameraPose(position: bounds.center + offset, lookAt: bounds.center,
                          up: SIMD3(0, 1, 0), fovY: fovY)
    }

    private static func smoothstep(_ t: Double) -> Double {
        let t = min(max(t, 0), 1)
        return t * t * (3 - 2 * t)
    }

    /// Constant angular speed, eased in and out over the first and last 15% of the path.
    private static func easedOrbit(_ t: Double) -> Double {
        let t = min(max(t, 0), 1)
        if t == 0 { return 0 }
        if t == 1 { return 1 }
        let ease = 0.15
        let travelled: Double
        if t < ease {
            let u = t / ease
            travelled = ease * (u * u * u - u * u * u * u / 2)
        } else if t <= 1 - ease {
            travelled = ease / 2 + (t - ease)
        } else {
            let u = (t - (1 - ease)) / ease
            travelled = ease / 2 + (1 - 2 * ease) + ease * (u - (u * u * u - u * u * u * u / 2))
        }
        return travelled / (1 - ease)
    }
}
