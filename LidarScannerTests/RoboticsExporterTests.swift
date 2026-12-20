import XCTest
@testable import LidarScanner

@MainActor
final class RoboticsExporterTests: XCTestCase {
    func testExportsUSDZToRoboticsBundleZIP() async throws {
        let source = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "ClosedBox", withExtension: "usdz"))
        let exported = try await RoboticsExporter.export(source)
        XCTAssertEqual(exported.url.lastPathComponent, "ClosedBox-robotics.zip")
        XCTAssertTrue(FileManager.default.fileExists(atPath: exported.url.path))
        XCTAssertGreaterThan(exported.summary.triangleCount, 0)
        XCTAssertGreaterThan(exported.summary.gridWidth, 0)
        XCTAssertGreaterThan(exported.summary.gridHeight, 0)

        let extracted = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: extracted) }
        try RecordingUnzip.extract(exported.url, to: extracted)

        let bundleDir = extracted.appendingPathComponent("ClosedBox-robotics", isDirectory: true)
        let rootDir = FileManager.default.fileExists(atPath: bundleDir.path) ? bundleDir : extracted
        for name in ["map.pgm", "map.yaml", "room_collision.stl", "scene.xml", "room.urdf", "README.txt"] {
            XCTAssertTrue(
                FileManager.default.fileExists(atPath: rootDir.appendingPathComponent(name).path),
                "Missing \(name) in robotics export ZIP"
            )
        }
    }
}
