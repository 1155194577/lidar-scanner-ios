import Foundation

/// Converts a nerfstudio export into a COLMAP text model for LichtFeld Studio.
enum ColmapExport {
    enum ExportError: LocalizedError {
        case missingTransforms
        case invalidMatrix(String)
        case missingIntrinsics(String)
        case missingImage(String)

        var errorDescription: String? {
            switch self {
            case .missingTransforms: return "The export has no transforms.json."
            case .invalidMatrix(let name): return "The frame \(name) has no 4×4 transform matrix."
            case .missingIntrinsics(let name): return "The frame \(name) has no camera intrinsics."
            case .missingImage(let name): return "The image \(name) is missing from the export."
            }
        }
    }

    /// Writes images/ (hard link or copy), sparse/0/cameras.txt, images.txt and points3D.txt into `output`.
    static func lichtfeld(fromNerfstudio export: URL, to output: URL) throws {
        let transformsURL = export.appendingPathComponent("transforms.json")
        guard FileManager.default.fileExists(atPath: transformsURL.path) else { throw ExportError.missingTransforms }
        let transforms = try JSONDecoder().decode(Transforms.self, from: Data(contentsOf: transformsURL))

        var cameras: [Camera] = []
        var entries: [Entry] = []
        for frame in transforms.frames {
            guard frame.transformMatrix.count == 4, frame.transformMatrix.allSatisfy({ $0.count == 4 }) else {
                throw ExportError.invalidMatrix(frame.filePath)
            }
            guard let fx = frame.flX ?? transforms.flX, let fy = frame.flY ?? transforms.flY,
                  let cx = frame.cx ?? transforms.cx, let cy = frame.cy ?? transforms.cy,
                  let width = frame.w ?? transforms.w, let height = frame.h ?? transforms.h else {
                throw ExportError.missingIntrinsics(frame.filePath)
            }
            let camera = Camera(width: width, height: height, fx: fx, fy: fy, cx: cx, cy: cy)
            let cameraID: Int
            if let index = cameras.firstIndex(of: camera) {
                cameraID = index + 1
            } else {
                cameras.append(camera)
                cameraID = cameras.count
            }

            // COLMAP's OpenCV camera has y down and z forward; the OpenGL camera has y up and z towards the viewer.
            var c2w = frame.transformMatrix
            for row in 0..<3 {
                c2w[row][1] *= -1
                c2w[row][2] *= -1
            }
            let w2c = worldToCamera(c2w)
            var q = quaternion(w2c)
            let length = (q.w * q.w + q.x * q.x + q.y * q.y + q.z * q.z).squareRoot()
            q = (q.w / length, q.x / length, q.y / length, q.z / length)
            if q.w < 0 { q = (-q.w, -q.x, -q.y, -q.z) }
            entries.append(Entry(name: imageName(frame.filePath),
                                 source: export.appendingPathComponent(frame.filePath),
                                 cameraID: cameraID,
                                 quaternion: q,
                                 translation: (w2c[0][3], w2c[1][3], w2c[2][3])))
        }

        let manager = FileManager.default
        let imagesDirectory = output.appendingPathComponent("images", isDirectory: true)
        let modelDirectory = output.appendingPathComponent("sparse/0", isDirectory: true)
        try manager.createDirectory(at: imagesDirectory, withIntermediateDirectories: true)
        try manager.createDirectory(at: modelDirectory, withIntermediateDirectories: true)

        for entry in entries {
            guard manager.fileExists(atPath: entry.source.path) else { throw ExportError.missingImage(entry.name) }
            let destination = imagesDirectory.appendingPathComponent(entry.name)
            try manager.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? manager.removeItem(at: destination)
            do {
                try manager.linkItem(at: entry.source, to: destination)
            } catch {
                try manager.copyItem(at: entry.source, to: destination)
            }
        }

        var camerasText = "# Camera list with one line of data per camera:\n"
        for (index, camera) in cameras.enumerated() {
            camerasText += "\(index + 1) PINHOLE \(camera.width) \(camera.height) "
                + "\(number(camera.fx)) \(number(camera.fy)) \(number(camera.cx)) \(number(camera.cy))\n"
        }
        try write(camerasText, to: modelDirectory.appendingPathComponent("cameras.txt"))

        var imagesText = "# Image list with two lines of data per image:\n"
            + "#   IMAGE_ID, QW, QX, QY, QZ, TX, TY, TZ, CAMERA_ID, NAME\n"
        for (index, entry) in entries.enumerated() {
            let q = entry.quaternion
            let t = entry.translation
            imagesText += "\(index + 1) \(number(q.w)) \(number(q.x)) \(number(q.y)) \(number(q.z)) "
                + "\(number(t.0)) \(number(t.1)) \(number(t.2)) \(entry.cameraID) \(entry.name)\n\n"
        }
        try write(imagesText, to: modelDirectory.appendingPathComponent("images.txt"))

        var pointsText = "# 3D point list with one line of data per point:\n"
            + "#   POINT_ID, X, Y, Z, R, G, B, ERROR, TRACK[] as (IMAGE_ID, POINT2D_IDX)\n"
        let pointsURL = export.appendingPathComponent("sparse_points.ply")
        if manager.fileExists(atPath: pointsURL.path) {
            for (index, point) in try asciiPoints(at: pointsURL).enumerated() {
                pointsText += "\(index + 1) \(number(point.0)) \(number(point.1)) \(number(point.2)) 128 128 128 0\n"
            }
        }
        try write(pointsText, to: modelDirectory.appendingPathComponent("points3D.txt"))
    }

    private struct Camera: Equatable {
        var width: Int
        var height: Int
        var fx: Double
        var fy: Double
        var cx: Double
        var cy: Double
    }

    private struct Entry {
        var name: String
        var source: URL
        var cameraID: Int
        var quaternion: (w: Double, x: Double, y: Double, z: Double)
        var translation: (Double, Double, Double)
    }

    private struct Transforms: Decodable {
        var flX: Double?
        var flY: Double?
        var cx: Double?
        var cy: Double?
        var w: Int?
        var h: Int?
        var frames: [Frame]

        struct Frame: Decodable {
            var filePath: String
            var transformMatrix: [[Double]]
            var flX: Double?
            var flY: Double?
            var cx: Double?
            var cy: Double?
            var w: Int?
            var h: Int?

            enum CodingKeys: String, CodingKey {
                case filePath = "file_path"
                case transformMatrix = "transform_matrix"
                case flX = "fl_x"
                case flY = "fl_y"
                case cx, cy, w, h
            }
        }

        enum CodingKeys: String, CodingKey {
            case flX = "fl_x"
            case flY = "fl_y"
            case cx, cy, w, h, frames
        }
    }

    /// `images/000000.jpg` becomes `000000.jpg`, the name COLMAP stores relative to images/.
    private static func imageName(_ path: String) -> String {
        path.hasPrefix("images/") ? String(path.dropFirst("images/".count)) : (path as NSString).lastPathComponent
    }

    /// The rigid inverse of a camera-to-world matrix, as world-to-camera.
    private static func worldToCamera(_ c2w: [[Double]]) -> [[Double]] {
        // shortcut: assumes a rigid transform (no scale), which nerfstudio c2w matrices are; upgrade if a scaled export appears.
        var w2c = [[Double]](repeating: [0, 0, 0, 0], count: 4)
        for row in 0..<3 {
            for column in 0..<3 { w2c[row][column] = c2w[column][row] }
            w2c[row][3] = -(0..<3).reduce(0) { $0 + w2c[row][$1] * c2w[$1][3] }
        }
        w2c[3][3] = 1
        return w2c
    }

    private static func quaternion(_ m: [[Double]]) -> (w: Double, x: Double, y: Double, z: Double) {
        let trace = m[0][0] + m[1][1] + m[2][2]
        if trace > 0 {
            let s = (trace + 1).squareRoot() * 2
            return (0.25 * s, (m[2][1] - m[1][2]) / s, (m[0][2] - m[2][0]) / s, (m[1][0] - m[0][1]) / s)
        } else if m[0][0] > m[1][1] && m[0][0] > m[2][2] {
            let s = (1 + m[0][0] - m[1][1] - m[2][2]).squareRoot() * 2
            return ((m[2][1] - m[1][2]) / s, 0.25 * s, (m[0][1] + m[1][0]) / s, (m[0][2] + m[2][0]) / s)
        } else if m[1][1] > m[2][2] {
            let s = (1 + m[1][1] - m[0][0] - m[2][2]).squareRoot() * 2
            return ((m[0][2] - m[2][0]) / s, (m[0][1] + m[1][0]) / s, 0.25 * s, (m[1][2] + m[2][1]) / s)
        } else {
            let s = (1 + m[2][2] - m[0][0] - m[1][1]).squareRoot() * 2
            return ((m[1][0] - m[0][1]) / s, (m[0][2] + m[2][0]) / s, (m[1][2] + m[2][1]) / s, 0.25 * s)
        }
    }

    /// ASCII PLY with x y z properties: the header up to end_header, then one point per line.
    private static func asciiPoints(at url: URL) throws -> [(Double, Double, Double)] {
        let text = try String(contentsOf: url, encoding: .utf8)
        var inHeader = true
        var points: [(Double, Double, Double)] = []
        for line in text.split(whereSeparator: \.isNewline) {
            if inHeader {
                if line.hasPrefix("end_header") { inHeader = false }
                continue
            }
            let values = line.split(separator: " ").compactMap { Double($0) }
            guard values.count >= 3 else { continue }
            points.append((values[0], values[1], values[2]))
        }
        return points
    }

    /// Integers without a fractional part, so COLMAP output stays readable.
    private static func number(_ value: Double) -> String {
        value == value.rounded() && abs(value) < 1e15 ? String(Int64(value)) : "\(value)"
    }

    private static func write(_ text: String, to url: URL) throws {
        try Data(text.utf8).write(to: url)
    }
}
