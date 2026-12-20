import Foundation
import XCTest
@testable import LidarScanner

final class WebShowcaseBundleTests: XCTestCase {
    private let mesh = WebShowcaseBundle.Mesh(
        positions: [SIMD3(-2, 0, 1), SIMD3(4, 0, 1), SIMD3(4, 3, -2)], indices: [0, 1, 2])
    private let poster = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+aC10AAAAASUVORK5CYII=")!

    func testWritesOfflineBundleAndGLBWithMetreBounds() throws {
        let output = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: output) }
        let annotation = WebShowcaseBundle.Annotation(kind: .window, center: SIMD3(1, 2, 3), size: SIMD3(2, 1, 0))
        let invalid = WebShowcaseBundle.Annotation(kind: .door, center: .zero, size: SIMD3(.nan, 1, 0))
        let name = "空間 </script><script>alert(1)</script>"
        try WebShowcaseBundle.write(name: name, mesh: mesh, poster: poster, annotations: [annotation, invalid], to: output)
        XCTAssertEqual(Set(try FileManager.default.contentsOfDirectory(atPath: output.path)),
                       ["index.html", "model.glb", "poster.png", "manifest.json"])
        XCTAssertEqual(try Data(contentsOf: output.appendingPathComponent("poster.png")), poster)
        let manifest = try Data(contentsOf: output.appendingPathComponent("manifest.json"))
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: manifest) as? [String: Any])
        XCTAssertEqual(json["name"] as? String, name)
        XCTAssertEqual(json["version"] as? Int, 1)
        XCTAssertEqual(json["minimum"] as? [Double], [-2, 0, -2])
        XCTAssertEqual(json["maximum"] as? [Double], [4, 3, 1])
        let annotations = try XCTUnwrap(json["annotations"])
        XCTAssertEqual(try JSONDecoder().decode([WebShowcaseBundle.Annotation].self,
                                                from: JSONSerialization.data(withJSONObject: annotations)), [annotation])
        let glb = try Data(contentsOf: output.appendingPathComponent("model.glb"))
        func word(_ offset: Int) -> UInt32 {
            (0..<4).reduce(0) { $0 | UInt32(glb[offset + $1]) << ($1 * 8) }
        }
        XCTAssertEqual(word(0), 0x46546C67)
        XCTAssertEqual(word(4), 2)
        XCTAssertEqual(Int(word(8)), glb.count)
        XCTAssertEqual(word(16), 0x4E4F534A)
        let bin = 20 + Int(word(12))
        XCTAssertEqual(word(bin), 48)
        XCTAssertEqual(word(bin + 4), 0x004E4942)
        XCTAssertEqual(word(bin + 8), Float(-2).bitPattern)
        XCTAssertEqual(word(bin + 8 + 36 + 8), 2)
        let html = try String(contentsOf: output.appendingPathComponent("index.html"), encoding: .utf8)
        XCTAssertTrue(html.contains(glb.base64EncodedString()))
        XCTAssertTrue(html.contains(manifest.base64EncodedString()))
        XCTAssertTrue(html.contains("src=\"poster.png\""))
        XCTAssertFalse(html.contains(name))
        XCTAssertFalse(html.contains("https://"))
    }

    func testBadGeometryDoesNotCreateBundle() throws {
        let output = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let badMeshes: [WebShowcaseBundle.Mesh] = [
            .init(positions: mesh.positions, indices: [0, 1, 3]),
            .init(positions: [SIMD3(.infinity, 0, 0), .zero, SIMD3(1, 1, 0)], indices: [0, 1, 2]),
            .init(positions: mesh.positions, indices: []),
        ]
        for mesh in badMeshes {
            XCTAssertThrowsError(try WebShowcaseBundle.write(name: "Scan", mesh: mesh, poster: poster,
                                                            annotations: [], to: output)) {
                XCTAssertEqual($0 as? WebShowcaseBundle.ExportError, .invalidMesh)
            }
            XCTAssertFalse(FileManager.default.fileExists(atPath: output.path))
        }
    }
}
