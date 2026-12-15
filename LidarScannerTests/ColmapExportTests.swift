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
