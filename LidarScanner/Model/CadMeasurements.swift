import Foundation
import simd

/// RoomPlan structure turned into plain measurements for the CAD bundle.
enum CadMeasurements {
    struct Measurement: Equatable, Encodable {
        /// "wall", "door", "window", "opening", "object" or "floor".
        var kind: String
        /// RoomPlan's element category, e.g. "wall" or "door".
        var label: String
        var widthM: Double
        var heightM: Double
        var depthM: Double
        /// World-space centre in metres, Z-up (the point cloud's convention).
        var center: [Float]
        /// 16 floats column-major, Z-up.
        var transform: [Float]
    }

    private enum ParseError: Error {
        case notAnObject
    }

    /// CapturedRoom's element arrays, in the order their measurements are returned.
    private static let elementKeys = ["doors", "floors", "objects", "openings", "walls", "windows"]

    /// Reads walls, doors, windows, openings, objects and floors from CapturedRoom JSON.
    /// Throws on unreadable JSON. Never invents values: a missing dimension is 0.
    static func measurements(fromCapturedRoomJSON data: Data) throws -> [Measurement] {
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw ParseError.notAnObject
        }
        var measurements: [Measurement] = []
        for key in elementKeys {
            guard let elements = root[key] as? [Any] else { continue }
            // Only arrays of objects count; rooms, sections and version are ignored.
            for case let element as [String: Any] in elements {
                measurements.append(measurement(from: element))
            }
        }
        return measurements
    }

    private static func measurement(from element: [String: Any]) -> Measurement {
        // The category is a single-key object such as {"wall": {}} or {"door": {"isOpen": true}}.
        let label = (element["category"] as? [String: Any])?.keys.first ?? ""
        let dimensions = element["dimensions"] as? [Double] ?? []
        func dimension(_ index: Int) -> Double { index < dimensions.count ? dimensions[index] : 0 }
        let transform = zUp(columns: element["transform"] as? [Double] ?? [])
        return Measurement(
            kind: kind(for: label), label: label,
            widthM: dimension(0), heightM: dimension(1), depthM: dimension(2),
            center: [transform[12], transform[13], transform[14]],
            transform: transform)
    }

    private static func kind(for label: String) -> String {
        switch label {
        case "wall", "window", "door", "opening", "floor": return label
        default: return "object"
        }
    }

    /// ARKit is +Y-up, the point cloud is +Z-up: (x, y, z) -> (x, z, -y), applied to every
    /// column of the column-major matrix (translation included), w left alone.
    private static func zUp(columns transform: [Double]) -> [Float] {
        func value(_ index: Int) -> Float { index < transform.count ? Float(transform[index]) : 0 }
        var result = [Float](repeating: 0, count: 16)
        for column in 0..<4 {
            let base = column * 4
            result[base] = value(base)
            result[base + 1] = value(base + 2)
            result[base + 2] = -value(base + 1)
            result[base + 3] = value(base + 3)
        }
        return result
    }
}
