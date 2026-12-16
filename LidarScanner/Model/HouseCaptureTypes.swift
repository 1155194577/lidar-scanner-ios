import Foundation

/// JSON shapes of a house-capture/5 session (3D Model Anything compatible).
enum HouseCapture {
    static let format = "house-capture/5"

    /// Identity alignment, 16 column-major floats.
    static let identityToZone: [Float] = [1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1]

    /// Keys a CapturedRoom JSON has; written when a session has no RoomPlan structure.
    ///
    /// The exact empty shape is unverified against a real RoomPlan encoder; Room mode
    /// writes the real CapturedRoom JSON.
    static let emptyStructureJSON: String =
        #"{"doors":[],"floors":[],"objects":[],"openings":[],"rooms":[],"sections":[],"version":0,"walls":[],"windows":[]}"#

    struct Manifest: Encodable {
        var format: String
        var convertedFrom: ConvertedFrom
        var device: Device
        var rooms: [RoomInfo]
        var files: Files
        var alignment: Alignment
        var worldMap: WorldMap
        var diagnostics: Diagnostics
    }

    struct ConvertedFrom: Encodable { var app: String; var formatVersion: Int; var converter: String }

    struct Device: Encodable { var model: String; var systemVersion: String }

    struct RoomInfo: Encodable {
        var index: Int
        var name: String
        var id: String
        var file: String
        var photoCount: Int
        var photoCoverage: Int?

        enum CodingKeys: String, CodingKey { case index, name, id, file, photoCount, photoCoverage }

        // Custom encode so a nil photoCoverage is written as null, not dropped.
        func encode(to encoder: Encoder) throws {
            var container = encoder.container(keyedBy: CodingKeys.self)
            try container.encode(index, forKey: .index)
            try container.encode(name, forKey: .name)
            try container.encode(id, forKey: .id)
            try container.encode(file, forKey: .file)
            try container.encode(photoCount, forKey: .photoCount)
            try container.encode(photoCoverage, forKey: .photoCoverage)
        }
    }

    struct Files: Encodable {
        var photos: String
        var depth: String
        var structure: String
        var mesh: String?
        var worldmap: String?

        enum CodingKeys: String, CodingKey { case photos, depth, structure, mesh, worldmap }

        // Custom encode so nil mesh/worldmap are written as null, not dropped.
        func encode(to encoder: Encoder) throws {
            var container = encoder.container(keyedBy: CodingKeys.self)
            try container.encode(photos, forKey: .photos)
            try container.encode(depth, forKey: .depth)
            try container.encode(structure, forKey: .structure)
            try container.encode(mesh, forKey: .mesh)
            try container.encode(worldmap, forKey: .worldmap)
        }
    }

    struct Alignment: Encodable { var method: String; var toZone: [Float] }

    struct WorldMap: Encodable {
        var status: String
        var note: String?

        enum CodingKeys: String, CodingKey { case status, note }

        // Custom encode so a nil note is written as null, not dropped.
        func encode(to encoder: Encoder) throws {
            var container = encoder.container(keyedBy: CodingKeys.self)
            try container.encode(status, forKey: .status)
            try container.encode(note, forKey: .note)
        }
    }

    struct Diagnostics: Encodable {
        var sourceFrameCount: Int
        var poseSegment: Int
        var photosExported: Int
        var depthFramesExported: Int
        var gaps: [String]
    }

    struct Photo: Encodable {
        var file: String
        var room: Int
        var timestamp: Double
        var width: Int
        var height: Int
        var transform: [Float]
        var intrinsics: [Float]
        var tracking: String
        var manual: Bool
        var exposure: Exposure
        var blurPixels: Double?
        var pass: Int
        var highRes: Bool
        var camera: String
        var exifOrientation: Int

        enum CodingKeys: String, CodingKey {
            case file, room, timestamp, width, height, transform, intrinsics, tracking, manual,
                 exposure, blurPixels, pass, highRes, camera, exifOrientation
        }

        // Custom encode so a nil blurPixels is written as null, not dropped.
        func encode(to encoder: Encoder) throws {
            var container = encoder.container(keyedBy: CodingKeys.self)
            try container.encode(file, forKey: .file)
            try container.encode(room, forKey: .room)
            try container.encode(timestamp, forKey: .timestamp)
            try container.encode(width, forKey: .width)
            try container.encode(height, forKey: .height)
            try container.encode(transform, forKey: .transform)
            try container.encode(intrinsics, forKey: .intrinsics)
            try container.encode(tracking, forKey: .tracking)
            try container.encode(manual, forKey: .manual)
            try container.encode(exposure, forKey: .exposure)
            try container.encode(blurPixels, forKey: .blurPixels)
            try container.encode(pass, forKey: .pass)
            try container.encode(highRes, forKey: .highRes)
            try container.encode(camera, forKey: .camera)
            try container.encode(exifOrientation, forKey: .exifOrientation)
        }
    }

    struct Exposure: Encodable {
        var durationSeconds: Double
        var iso: Float?
        var locked: Bool
        var whiteBalanceGains: [Float]?

        enum CodingKeys: String, CodingKey { case durationSeconds, iso, locked, whiteBalanceGains }

        // Custom encode so nil iso/whiteBalanceGains are written as null, not dropped.
        func encode(to encoder: Encoder) throws {
            var container = encoder.container(keyedBy: CodingKeys.self)
            try container.encode(durationSeconds, forKey: .durationSeconds)
            try container.encode(iso, forKey: .iso)
            try container.encode(locked, forKey: .locked)
            try container.encode(whiteBalanceGains, forKey: .whiteBalanceGains)
        }
    }

    struct DepthFrame: Encodable {
        var file: String
        var confidence: String?
        var rgb: String
        var rgbIntrinsics: [Float]
        var camera: String
        var room: Int
        var timestamp: Double
        var width: Int
        var height: Int
        var transform: [Float]
        var intrinsics: [Float]

        enum CodingKeys: String, CodingKey {
            case file, confidence, rgb, rgbIntrinsics, camera, room, timestamp, width, height,
                 transform, intrinsics
        }

        // Custom encode so a nil confidence is written as null, not dropped.
        func encode(to encoder: Encoder) throws {
            var container = encoder.container(keyedBy: CodingKeys.self)
            try container.encode(file, forKey: .file)
            try container.encode(confidence, forKey: .confidence)
            try container.encode(rgb, forKey: .rgb)
            try container.encode(rgbIntrinsics, forKey: .rgbIntrinsics)
            try container.encode(camera, forKey: .camera)
            try container.encode(room, forKey: .room)
            try container.encode(timestamp, forKey: .timestamp)
            try container.encode(width, forKey: .width)
            try container.encode(height, forKey: .height)
            try container.encode(transform, forKey: .transform)
            try container.encode(intrinsics, forKey: .intrinsics)
        }
    }
}
