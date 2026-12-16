import XCTest
@testable import LidarScanner

final class ColmapExportTests: XCTestCase {
    func testWritesColmapModelFromNerfstudioExport() throws {
        let export = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: export) }
        // Frame 1 is a 90° rotation about world Y with translation (1, 2, 3).
        try writeTransforms([
            [1, 0, 0, 0],
            [0, 1, 0, 0],
            [0, 0, 1, 0],
            [0, 0, 0, 1],
        ], [
            [0, 0, 1, 1],
            [0, 1, 0, 2],
            [-1, 0, 0, 3],
            [0, 0, 0, 1],
        ], to: export)
        try writePLY("""
            ply
            format ascii 1.0
            element vertex 3
            property float x
            property float y
            property float z
            end_header
            1.0 2.0 3.0
            -1.5 0.5 4.25
            0 0 0

            """, to: export)

        let output = export.appendingPathComponent("colmap", isDirectory: true)
        try ColmapExport.lichtfeld(fromNerfstudio: export, to: output)

        let manager = FileManager.default
        for file in ["images/000000.jpg", "images/000001.jpg", "sparse/0/cameras.txt",
                     "sparse/0/images.txt", "sparse/0/points3D.txt"] {
            XCTAssertTrue(manager.fileExists(atPath: output.appendingPathComponent(file).path), file)
        }

        let cameras = try lines(output.appendingPathComponent("sparse/0/cameras.txt"))
        XCTAssertEqual(cameras[0], "# Camera list with one line of data per camera:")
        XCTAssertEqual(cameras[1], "1 PINHOLE 800 600 700 710 400 300")
        XCTAssertEqual(cameras.count, 2)

        let images = try lines(output.appendingPathComponent("sparse/0/images.txt"))
        XCTAssertEqual(images[0], "# Image list with two lines of data per image:")
        XCTAssertTrue(images[1].hasPrefix("#"))
        // An identity OpenGL camera looks down -Z, which is a 180° turn about x in COLMAP's
        // OpenCV camera (looking down +Z): qvec (0, 1, 0, 0), tvec (0, 0, 0).
        XCTAssertEqual(images[2], "1 0 1 0 0 0 0 0 1 000000.jpg")
        XCTAssertEqual(images[3], "")
        let second = images[4].split(separator: " ").map(String.init)
        XCTAssertEqual(second.count, 10)
        XCTAssertEqual(second[0], "2")
        XCTAssertEqual(second[8], "1")
        XCTAssertEqual(second[9], "000001.jpg")
        // Flipping the camera y/z axes gives R' = [[0,0,-1],[0,-1,0],[-1,0,0]]; the inverse rotation is
        // R'ᵀ and t_w2c = -R'ᵀt = -(-3, -2, -1) = (3, 2, 1).
        XCTAssertEqual(second[5...7].map { Double($0) ?? .nan }, [3, 2, 1])
        let q = second[1...4].compactMap { Double($0) }
        XCTAssertEqual(q.count, 4)
        XCTAssertEqual(q[0], 0, accuracy: 1e-9, "w is non-negative")
        XCTAssertEqual(abs(q[1]), 0.5.squareRoot(), accuracy: 1e-9)
        XCTAssertEqual(q[2], 0, accuracy: 1e-9)
        XCTAssertEqual(abs(q[3]), 0.5.squareRoot(), accuracy: 1e-9)
        XCTAssertEqual(q.map { $0 * $0 }.reduce(0, +), 1, accuracy: 1e-9, "the quaternion is normalized")

        let points = try lines(output.appendingPathComponent("sparse/0/points3D.txt"))
        XCTAssertTrue(points[0].hasPrefix("#"))
        XCTAssertTrue(points[1].hasPrefix("#"))
        XCTAssertEqual(Array(points[2...]), ["1 1 2 3 128 128 128 0", "2 -1.5 0.5 4.25 128 128 128 0", "3 0 0 0 128 128 128 0"])
    }

    func testPerFrameIntrinsicsWinAndCreateASecondCamera() throws {
        let export = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: export) }
        let identity = [[1, 0, 0, 0], [0, 1, 0, 0], [0, 0, 1, 0], [0, 0, 0, 1]]
        let json: [String: Any] = [
            "fl_x": 700, "fl_y": 710, "cx": 400, "cy": 300, "w": 800, "h": 600,
            "frames": [
                ["file_path": "images/000000.jpg", "transform_matrix": identity],
                ["file_path": "images/000001.jpg", "transform_matrix": identity, "cx": 401],
            ],
        ]
        try write(json, to: export)
        try writeImages(["000000.jpg", "000001.jpg"], to: export)

        let output = export.appendingPathComponent("colmap", isDirectory: true)
        try ColmapExport.lichtfeld(fromNerfstudio: export, to: output)

        let cameras = try lines(output.appendingPathComponent("sparse/0/cameras.txt"))
        XCTAssertEqual(cameras[1], "1 PINHOLE 800 600 700 710 400 300")
        XCTAssertEqual(cameras[2], "2 PINHOLE 800 600 700 710 401 300")
        let images = try lines(output.appendingPathComponent("sparse/0/images.txt"))
        XCTAssertEqual(images[2].split(separator: " ")[8], "1")
        XCTAssertEqual(images[4].split(separator: " ")[8], "2")
    }

    func testMissingTransformsThrows() throws {
        let export = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: export) }
        XCTAssertThrowsError(try ColmapExport.lichtfeld(fromNerfstudio: export,
                                                       to: export.appendingPathComponent("colmap")))
    }

    func testNon4x4MatrixThrows() throws {
        let export = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: export) }
        let json: [String: Any] = [
            "fl_x": 700, "fl_y": 710, "cx": 400, "cy": 300, "w": 800, "h": 600,
            "frames": [["file_path": "images/000000.jpg", "transform_matrix": [[1, 0, 0], [0, 1, 0], [0, 0, 1]]]],
        ]
        try write(json, to: export)
        try writeImages(["000000.jpg"], to: export)
        XCTAssertThrowsError(try ColmapExport.lichtfeld(fromNerfstudio: export,
                                                       to: export.appendingPathComponent("colmap")))
    }

    /// Proves the nerfstudio → COLMAP conversion is geometrically faithful, not just
    /// self-consistent: one world point projects to the same pixel through the
    /// transforms.json camera-to-world (OpenGL) and through the COLMAP world-to-camera
    /// (OpenCV) that `ColmapExport` wrote out.
    func testNerfstudioConversionPreservesProjection() throws {
        let export = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: export) }
        let flX = 700.0, flY = 710.0, centerX = 400.0, centerY = 300.0, width = 800, height = 600

        // A non-trivial rigid c2w. transforms.json stores camera-to-world in the OpenGL
        // camera frame (x right, y up, z towards the viewer), so the columns of R are the
        // camera's right/up/back axes in world space and t is the camera centre.
        let R = rotation((w: 0.5, x: -0.3, y: 0.8, z: 0.1))
        let t = [1.5, -2.0, 3.0]
        let c2w = [
            [R[0][0], R[0][1], R[0][2], t[0]],
            [R[1][0], R[1][1], R[1][2], t[1]],
            [R[2][0], R[2][1], R[2][2], t[2]],
            [0.0, 0.0, 0.0, 1.0],
        ]
        try write([
            "fl_x": flX, "fl_y": flY, "cx": centerX, "cy": centerY, "w": width, "h": height,
            "frames": [["file_path": "images/000000.jpg", "transform_matrix": c2w]],
        ], to: export)
        try writeImages(["000000.jpg"], to: export)

        let output = export.appendingPathComponent("colmap", isDirectory: true)
        try ColmapExport.lichtfeld(fromNerfstudio: export, to: output)

        // cameras.txt: "<id> PINHOLE w h fx fy cx cy".
        let camera = try lines(output.appendingPathComponent("sparse/0/cameras.txt"))[1]
            .split(separator: " ").map(String.init)
        XCTAssertEqual(camera[1], "PINHOLE")
        let fx = try XCTUnwrap(Double(camera[4]))
        let fy = try XCTUnwrap(Double(camera[5]))
        let cx = try XCTUnwrap(Double(camera[6]))
        let cy = try XCTUnwrap(Double(camera[7]))
        XCTAssertEqual(fx, flX, accuracy: 1e-9)
        XCTAssertEqual(fy, flY, accuracy: 1e-9)
        XCTAssertEqual(cx, centerX, accuracy: 1e-9)
        XCTAssertEqual(cy, centerY, accuracy: 1e-9)

        // images.txt: "<id> QW QX QY QZ TX TY TZ <camera_id> <name>", then an empty line.
        // COLMAP's qvec/tvec are world-to-camera: p_cam = R_w2c P + t_w2c.
        let image = try lines(output.appendingPathComponent("sparse/0/images.txt"))[2]
            .split(separator: " ").map(String.init)
        let qw = try XCTUnwrap(Double(image[1]))
        let qx = try XCTUnwrap(Double(image[2]))
        let qy = try XCTUnwrap(Double(image[3]))
        let qz = try XCTUnwrap(Double(image[4]))
        let tx = try XCTUnwrap(Double(image[5]))
        let ty = try XCTUnwrap(Double(image[6]))
        let tz = try XCTUnwrap(Double(image[7]))
        let R_w2c = rotation((w: qw, x: qx, y: qy, z: qz))
        let t_w2c = [tx, ty, tz]

        // Camera centre plus an offset expressed in the OpenGL camera frame: a little to
        // the right, a little down, and 5 units along the viewing direction (-z). The
        // point is in front of the camera and projects off-centre but inside 800x600.
        let offset = [0.8, -0.5, -5.0]
        let P = (0..<3).map { row in
            t[row] + (0..<3).reduce(0) { $0 + R[row][$1] * offset[$1] }
        }

        // (a) transforms.json path. OpenGL camera: x right, y up, z towards the viewer,
        // so a visible point has z < 0 and depth = -z. Columns grow with camera x, while
        // rows grow down as y grows up:
        //   u = cx + fx x / depth = cx - fx x / z
        //   v = cy - fy y / depth = cy + fy y / z
        let d = (0..<3).map { P[$0] - t[$0] }
        let pGL = (0..<3).map { row in
            (0..<3).reduce(0) { $0 + R[$1][row] * d[$1] } // (Rᵀ d)[row]
        }
        XCTAssertLessThan(pGL[2], 0, "z < 0 means in front of an OpenGL camera")
        let uGL = cx - fx * pGL[0] / pGL[2]
        let vGL = cy + fy * pGL[1] / pGL[2]

        // (b) COLMAP path. OpenCV camera: x right, y down, z forward, so depth = z and
        // both image axes line up with the camera axes:
        //   u = cx + fx x / z
        //   v = cy + fy y / z
        let pCV = (0..<3).map { row in
            t_w2c[row] + (0..<3).reduce(0) { $0 + R_w2c[row][$1] * P[$1] }
        }
        XCTAssertGreaterThan(pCV[2], 0, "z > 0 means in front of an OpenCV camera")
        let uCV = cx + fx * pCV[0] / pCV[2]
        let vCV = cy + fy * pCV[1] / pCV[2]

        XCTAssertGreaterThan(uGL, 0)
        XCTAssertLessThan(uGL, Double(width))
        XCTAssertGreaterThan(vGL, 0)
        XCTAssertLessThan(vGL, Double(height))
        XCTAssertEqual(uGL, uCV, accuracy: 1e-6)
        XCTAssertEqual(vGL, vCV, accuracy: 1e-6)
    }

    /// Unit quaternion (w, x, y, z) to a rotation matrix, the convention COLMAP uses for
    /// qvec: p_cam = R P + t.
    private func rotation(_ q: (w: Double, x: Double, y: Double, z: Double)) -> [[Double]] {
        let n = (q.w * q.w + q.x * q.x + q.y * q.y + q.z * q.z).squareRoot()
        let w = q.w / n, x = q.x / n, y = q.y / n, z = q.z / n
        return [
            [1 - 2 * (y * y + z * z), 2 * (x * y - w * z), 2 * (x * z + w * y)],
            [2 * (x * y + w * z), 1 - 2 * (x * x + z * z), 2 * (y * z - w * x)],
            [2 * (x * z - w * y), 2 * (y * z + w * x), 1 - 2 * (x * x + y * y)],
        ]
    }

    private func makeDirectory() throws -> URL {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        return directory
    }

    private func writeTransforms(_ first: [[Double]], _ second: [[Double]], to directory: URL) throws {
        try write([
            "fl_x": 700, "fl_y": 710, "cx": 400, "cy": 300, "w": 800, "h": 600,
            "frames": [
                ["file_path": "images/000000.jpg", "transform_matrix": first],
                ["file_path": "images/000001.jpg", "transform_matrix": second],
            ],
        ], to: directory)
        try writeImages(["000000.jpg", "000001.jpg"], to: directory)
    }

    private func writeImages(_ names: [String], to directory: URL) throws {
        let images = directory.appendingPathComponent("images", isDirectory: true)
        try FileManager.default.createDirectory(at: images, withIntermediateDirectories: true)
        for name in names { try Data("jpeg".utf8).write(to: images.appendingPathComponent(name)) }
    }

    private func write(_ json: [String: Any], to directory: URL) throws {
        try JSONSerialization.data(withJSONObject: json)
            .write(to: directory.appendingPathComponent("transforms.json"))
    }

    private func writePLY(_ text: String, to directory: URL) throws {
        try Data(text.utf8).write(to: directory.appendingPathComponent("sparse_points.ply"))
    }

    private func lines(_ url: URL) throws -> [String] {
        var lines = try String(contentsOf: url, encoding: .utf8)
            .split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        if lines.last == "" { lines.removeLast() }
        return lines
    }
}
