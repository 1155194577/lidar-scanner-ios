import Foundation
import XCTest
#if canImport(LidarScanner)
@testable import LidarScanner
#endif

final class RoboticsBundleTests: XCTestCase {
    // MARK: - Helpers

    /// Builds a synthetic 4m x 4m room with floor at `floorZ`, ceiling at `floorZ + 2.6`,
    /// four perimeter vertical walls, and a 0.8m x 0.8m x 0.75m table centered at `(tableX, tableY)`.
    private func makeSyntheticRoom(
        floorZ: Float = -1.2,
        offsetX: Float = 5.0,
        offsetY: Float = -3.0,
        tableX: Float = 0.0,
        tableY: Float = 0.0
    ) -> [RoboticsBundle.Triangle] {
        var tris: [RoboticsBundle.Triangle] = []

        func addQuad(_ a: SIMD3<Float>, _ b: SIMD3<Float>, _ c: SIMD3<Float>, _ d: SIMD3<Float>) {
            tris.append(RoboticsBundle.Triangle(a: a, b: b, c: c))
            tris.append(RoboticsBundle.Triangle(a: a, b: c, c: d))
        }

        let x0: Float = offsetX - 2.0
        let x1: Float = offsetX + 2.0
        let y0: Float = offsetY - 2.0
        let y1: Float = offsetY + 2.0
        let z0: Float = floorZ
        let z1: Float = floorZ + 2.6

        // Floor (normal +Z)
        addQuad([x0, y0, z0], [x1, y0, z0], [x1, y1, z0], [x0, y1, z0])
        // Ceiling (normal -Z)
        addQuad([x0, y0, z1], [x0, y1, z1], [x1, y1, z1], [x1, y0, z1])

        // Four vertical walls
        addQuad([x0, y0, z0], [x1, y0, z0], [x1, y0, z1], [x0, y0, z1]) // South wall (y = y0)
        addQuad([x0, y1, z0], [x0, y1, z1], [x1, y1, z1], [x1, y1, z0]) // North wall (y = y1)
        addQuad([x0, y0, z0], [x0, y0, z1], [x0, y1, z1], [x0, y1, z0]) // West wall  (x = x0)
        addQuad([x1, y0, z0], [x1, y1, z0], [x1, y1, z1], [x1, y0, z1]) // East wall  (x = x1)

        // Table box: 0.8m x 0.8m, height 0.75m above floor
        let tx0 = offsetX + tableX - 0.4
        let tx1 = offsetX + tableX + 0.4
        let ty0 = offsetY + tableY - 0.4
        let ty1 = offsetY + tableY + 0.4
        let tz1 = floorZ + 0.75
        addQuad([tx0, ty0, tz1], [tx1, ty0, tz1], [tx1, ty1, tz1], [tx0, ty1, tz1]) // Top
        addQuad([tx0, ty0, z0], [tx1, ty0, z0], [tx1, ty0, tz1], [tx0, ty0, tz1])
        addQuad([tx0, ty1, z0], [tx0, ty1, tz1], [tx1, ty1, tz1], [tx1, ty1, z0])
        addQuad([tx0, ty0, z0], [tx0, ty0, tz1], [tx0, ty1, tz1], [tx0, ty1, z0])
        addQuad([tx1, ty0, z0], [tx1, ty1, z0], [tx1, ty1, tz1], [tx1, ty0, tz1])

        return tris
    }

    // MARK: - Floor Detection & Leveling

    func testFloorDetectionFindsRoomFloorIgnoringCeilingAndTable() {
        let room = makeSyntheticRoom(floorZ: -1.25)
        let floorZ = RoboticsBundle.estimateFloorZ(triangles: room, points: [])
        XCTAssertEqual(floorZ, -1.25, accuracy: 0.01)
    }

    func testFloorDetectionPrefersClassifiedARKitFloorPoints() {
        let room = makeSyntheticRoom(floorZ: -1.25)
        var points: [RoboticsBundle.Point] = []
        // 30 floor-classified points at z = -1.18
        for i in 0..<30 {
            points.append(RoboticsBundle.Point(
                position: [Float(i) * 0.1, 0.0, -1.18],
                classification: 2 // ARKit floor
            ))
        }
        // Plus noisy outlier below floor
        points.append(RoboticsBundle.Point(position: [0, 0, -2.5], classification: 0))

        let floorZ = RoboticsBundle.estimateFloorZ(triangles: room, points: points)
        XCTAssertEqual(floorZ, -1.18, accuracy: 0.001)
    }

    // MARK: - 2D Occupancy Grid

    func testOccupancyGridMarksWallsAndTableAsOccupiedAndOpenFloorAsFree() throws {
        let room = makeSyntheticRoom(floorZ: -1.2, offsetX: 5.0, offsetY: -3.0, tableX: 0.0, tableY: 0.0)
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let options = RoboticsBundle.Options(resolutionMeters: 0.05)
        let result = try RoboticsBundle.write(triangles: room, scanName: "Living Room", to: dir, options: options)

        XCTAssertEqual(result.floorZ, -1.2, accuracy: 0.01)
        XCTAssertEqual(result.centerOffset.x, 5.0, accuracy: 0.01)
        XCTAssertEqual(result.centerOffset.y, -3.0, accuracy: 0.01)
        XCTAssertGreaterThan(result.occupiedCells, 0)
        XCTAssertGreaterThan(result.freeCells, 0)

        // Rebuild leveled grid to inspect specific world coordinates.
        let leveled = room.map {
            RoboticsBundle.Triangle(
                a: $0.a - result.centerOffset,
                b: $0.b - result.centerOffset,
                c: $0.c - result.centerOffset
            )
        }
        let grid = try RoboticsBundle.buildOccupancyGrid(leveledTriangles: leveled, options: options)

        // Center (0, 0) is inside the 0.8m x 0.8m table -> OCCUPIED (0)
        XCTAssertEqual(grid.pixel(atWorldX: 0.0, y: 0.0), RoboticsBundle.GridValue.occupied)

        // Perimeter walls at x = ±2.0 and y = ±2.0 -> OCCUPIED (0)
        XCTAssertEqual(grid.pixel(atWorldX: -2.0, y: 0.0), RoboticsBundle.GridValue.occupied)
        XCTAssertEqual(grid.pixel(atWorldX: 2.0, y: 0.0), RoboticsBundle.GridValue.occupied)
        XCTAssertEqual(grid.pixel(atWorldX: 0.0, y: -2.0), RoboticsBundle.GridValue.occupied)
        XCTAssertEqual(grid.pixel(atWorldX: 0.0, y: 2.0), RoboticsBundle.GridValue.occupied)

        // Open floor between table (0.4m) and wall (2.0m), e.g. at (1.2, 1.2) -> FREE (254)
        XCTAssertEqual(grid.pixel(atWorldX: 1.2, y: 1.2), RoboticsBundle.GridValue.free)
        XCTAssertEqual(grid.pixel(atWorldX: -1.2, y: -1.2), RoboticsBundle.GridValue.free)

        // Outer padding cells beyond wall -> UNKNOWN (205)
        XCTAssertEqual(grid.pixels.first, RoboticsBundle.GridValue.unknown)
    }

    func testOccupancyGridPGMAndYAMLFormat() throws {
        let room = makeSyntheticRoom(floorZ: 0.0, offsetX: 0.0, offsetY: 0.0)
        let grid = try RoboticsBundle.buildOccupancyGrid(
            leveledTriangles: room,
            options: RoboticsBundle.Options(resolutionMeters: 0.10)
        )

        let pgm = grid.pgmData()
        let expectedHeader = "P5\n\(grid.width) \(grid.height)\n255\n"
        XCTAssertTrue(pgm.starts(with: Data(expectedHeader.utf8)))
        XCTAssertEqual(pgm.count, expectedHeader.utf8.count + grid.width * grid.height)

        let yaml = grid.yamlString()
        XCTAssertTrue(yaml.contains("image: map.pgm"))
        XCTAssertTrue(yaml.contains("mode: trinary"))
        XCTAssertTrue(yaml.contains("resolution: 0.100000"))
        XCTAssertTrue(yaml.contains("negate: 0"))
        XCTAssertTrue(yaml.contains("occupied_thresh: 0.65"))
        XCTAssertTrue(yaml.contains("free_thresh: 0.196"))
    }

    func testPGMOrientationPutsMaxYAtTopRow() throws {
        // Place a single obstacle at +Y (y = +1.0) and free floor at -Y (y = -1.0).
        let floor = [
            RoboticsBundle.Triangle(a: [-1, -1.5, 0], b: [1, -1.5, 0], c: [1, 1.5, 0]),
            RoboticsBundle.Triangle(a: [-1, -1.5, 0], b: [1, 1.5, 0], c: [-1, 1.5, 0])
        ]
        let northObstacle = [
            RoboticsBundle.Triangle(a: [-0.5, 1.0, 0.2], b: [0.5, 1.0, 0.2], c: [0.5, 1.0, 1.0]),
            RoboticsBundle.Triangle(a: [-0.5, 1.0, 0.2], b: [0.5, 1.0, 1.0], c: [-0.5, 1.0, 1.0])
        ]
        let grid = try RoboticsBundle.buildOccupancyGrid(
            leveledTriangles: floor + northObstacle,
            options: RoboticsBundle.Options(resolutionMeters: 0.10, paddingCells: 0)
        )

        // Obstacle at y = +1.0 must appear in the upper half of the PGM image (small pgmRow).
        var obstacleRows: [Int] = []
        for row in 0..<grid.height {
            for col in 0..<grid.width where grid.pixels[row * grid.width + col] == RoboticsBundle.GridValue.occupied {
                obstacleRows.append(row)
            }
        }
        XCTAssertFalse(obstacleRows.isEmpty)
        XCTAssertTrue(obstacleRows.allSatisfy { $0 < grid.height / 2 })
    }

    // MARK: - Complete Bundle Output (STL + MuJoCo + URDF + README)

    func testBundleWritesAllSixFilesWithMetricFloorLeveledSTL() throws {
        let room = makeSyntheticRoom(floorZ: -0.85, offsetX: 3.0, offsetY: 4.0)
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let result = try RoboticsBundle.write(
            triangles: room,
            scanName: "Room 2026-12-20 <Lab & Desk>",
            to: dir,
            options: RoboticsBundle.Options(resolutionMeters: 0.05)
        )

        let expectedFiles = ["map.pgm", "map.yaml", "room_collision.stl", "scene.xml", "room.urdf", "README.txt"]
        for name in expectedFiles {
            XCTAssertTrue(FileManager.default.fileExists(atPath: dir.appendingPathComponent(name).path), "Missing \(name)")
        }

        // Verify binary STL size, triangle count, metric scale, and z=0 floor leveling.
        let stl = try Data(contentsOf: dir.appendingPathComponent("room_collision.stl"))
        XCTAssertEqual(stl.count, 84 + result.triangleCount * 50)
        let storedCount = stl.withUnsafeBytes {
            UInt32(littleEndian: $0.loadUnaligned(fromByteOffset: 80, as: UInt32.self))
        }
        XCTAssertEqual(Int(storedCount), result.triangleCount)

        var minZ = Float.greatestFiniteMagnitude
        var maxZ = -Float.greatestFiniteMagnitude
        var minX = Float.greatestFiniteMagnitude
        var maxX = -Float.greatestFiniteMagnitude
        for face in 0..<result.triangleCount {
            let base = 84 + face * 50
            for vertexIndex in 1...3 {
                let offset = base + vertexIndex * 12
                let x = readFloatLE(stl, at: offset)
                let z = readFloatLE(stl, at: offset + 8)
                minX = min(minX, x); maxX = max(maxX, x)
                minZ = min(minZ, z); maxZ = max(maxZ, z)
            }
        }
        XCTAssertEqual(minZ, 0.0, accuracy: 0.01)
        XCTAssertEqual(maxZ, 2.6, accuracy: 0.01)
        XCTAssertEqual(maxX - minX, 4.0, accuracy: 0.01) // Metric scale (4 meters, not 4000 mm)

        // Verify MuJoCo scene.xml
        let sceneXML = try String(contentsOf: dir.appendingPathComponent("scene.xml"), encoding: .utf8)
        XCTAssertTrue(sceneXML.contains("<mujoco model=\"Room_2026_12_20_Lab_Desk\">"))
        XCTAssertTrue(sceneXML.contains("file=\"room_collision.stl\""))
        XCTAssertTrue(sceneXML.contains("gravity=\"0 0 -9.81\""))
        XCTAssertTrue(sceneXML.contains("type=\"plane\""))

        // Verify room.urdf
        let urdf = try String(contentsOf: dir.appendingPathComponent("room.urdf"), encoding: .utf8)
        XCTAssertTrue(urdf.contains("<robot name=\"Room_2026_12_20_Lab_Desk\">"))
        XCTAssertTrue(urdf.contains("<mesh filename=\"room_collision.stl\" scale=\"1 1 1\"/>"))
        XCTAssertTrue(urdf.contains("<joint name=\"world_to_room\" type=\"fixed\">"))

        // Verify README.txt
        let readme = try String(contentsOf: dir.appendingPathComponent("README.txt"), encoding: .utf8)
        XCTAssertTrue(readme.contains("nav2_map_server"))
        XCTAssertTrue(readme.contains("mujoco.viewer"))
        XCTAssertTrue(readme.contains("Isaac Sim"))
    }

    // MARK: - Validation & Error Handling

    func testRejectsEmptyScanAndInvalidOptions() {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        XCTAssertThrowsError(try RoboticsBundle.write(triangles: [], scanName: "Empty", to: dir)) { error in
            XCTAssertEqual(error as? RoboticsBundle.ExportError, .emptyScan)
        }

        let tri = RoboticsBundle.Triangle(a: [0, 0, 0], b: [1, 0, 0], c: [0, 1, 0])
        XCTAssertThrowsError(
            try RoboticsBundle.write(
                triangles: [tri],
                scanName: "BadRes",
                to: dir,
                options: RoboticsBundle.Options(resolutionMeters: 0)
            )
        ) { error in
            XCTAssertEqual(error as? RoboticsBundle.ExportError, .invalidResolution)
        }

        XCTAssertThrowsError(
            try RoboticsBundle.write(
                triangles: [tri],
                scanName: "BadSlice",
                to: dir,
                options: RoboticsBundle.Options(obstacleMinHeight: 1.5, obstacleMaxHeight: 0.5)
            )
        ) { error in
            XCTAssertEqual(error as? RoboticsBundle.ExportError, .invalidSliceHeight)
        }
    }

    func testLowerSplitLevelFloorPointsAreNotMarkedFreeAtCurrentLevel() throws {
        // Upper floor sits at z = 0 in x in [-1, 0]; a lower landing has floor-classified points at z = -0.8 in x in [0.5, 1.5].
        let upperFloor = [
            RoboticsBundle.Triangle(a: [-1, -1, 0], b: [0, -1, 0], c: [0, 1, 0]),
            RoboticsBundle.Triangle(a: [-1, -1, 0], b: [0, 1, 0], c: [-1, 1, 0])
        ]
        let lowerFloorPoints = [
            RoboticsBundle.Point(position: [1.0, 0.0, -0.8], classification: 2),
            RoboticsBundle.Point(position: [1.2, 0.2, -0.8], classification: 2)
        ]
        let grid = try RoboticsBundle.buildOccupancyGrid(
            leveledTriangles: upperFloor,
            leveledPoints: lowerFloorPoints,
            options: RoboticsBundle.Options(resolutionMeters: 0.10)
        )
        XCTAssertEqual(grid.pixel(atWorldX: -0.5, y: 0.0), RoboticsBundle.GridValue.free)
        XCTAssertEqual(grid.pixel(atWorldX: 1.0, y: 0.0), RoboticsBundle.GridValue.unknown)
    }

    func testDiagonalWallLeavesNoFourConnectedCornerLeak() throws {
        // 2m x 2m floor split diagonally by a thin vertical wall from (0, 0) to (2, 2).
        let floorTris = [
            RoboticsBundle.Triangle(a: [0, 0, 0], b: [2, 0, 0], c: [2, 2, 0]),
            RoboticsBundle.Triangle(a: [0, 0, 0], b: [2, 2, 0], c: [0, 2, 0])
        ]
        // Slightly offset so the diagonal clips cell corners by tiny fractions of a cell.
        let diagonalWall = [
            RoboticsBundle.Triangle(a: [0.01, 0.0, 0.0], b: [2.0, 1.99, 0.0], c: [2.0, 1.99, 1.5]),
            RoboticsBundle.Triangle(a: [0.01, 0.0, 0.0], b: [2.0, 1.99, 1.5], c: [0.01, 0.0, 1.5])
        ]
        let grid = try RoboticsBundle.buildOccupancyGrid(
            leveledTriangles: floorTris + diagonalWall,
            options: RoboticsBundle.Options(resolutionMeters: 0.10, paddingCells: 0)
        )

        // Verify via 4-connected BFS that a robot cannot cross from (0.2, 1.8) to (1.8, 0.2) through free cells.
        func gridCoord(_ x: Double, _ y: Double) -> (Int, Int) {
            let col = Int(floor((x - grid.originX) / grid.resolution))
            let rowFromBottom = Int(floor((y - grid.originY) / grid.resolution))
            return (col, (grid.height - 1) - rowFromBottom)
        }
        let start = gridCoord(0.2, 1.8)
        let goal = gridCoord(1.8, 0.2)
        XCTAssertEqual(grid.pixels[start.1 * grid.width + start.0], RoboticsBundle.GridValue.free)
        XCTAssertEqual(grid.pixels[goal.1 * grid.width + goal.0], RoboticsBundle.GridValue.free)

        var visited = Set<Int>([start.1 * grid.width + start.0])
        var queue = [start]
        var reachedGoal = false
        while !queue.isEmpty {
            let (c, r) = queue.removeFirst()
            if c == goal.0 && r == goal.1 {
                reachedGoal = true
                break
            }
            for (dc, dr) in [(1, 0), (-1, 0), (0, 1), (0, -1)] {
                let nc = c + dc
                let nr = r + dr
                guard nc >= 0, nc < grid.width, nr >= 0, nr < grid.height else { continue }
                let idx = nr * grid.width + nc
                guard !visited.contains(idx), grid.pixels[idx] == RoboticsBundle.GridValue.free else { continue }
                visited.insert(idx)
                queue.append((nc, nr))
            }
        }
        XCTAssertFalse(reachedGoal, "Diagonal wall must block 4-connected traversal across the room")
    }

    func testSegmentEndingNearGridCornerDoesNotOvershootIntoPhantomCells() throws {
        // Floor spans [0, 1] x [0, 1]; obstacle segment starts at (0.02, 0.02) and ends at (0.10, 0.0999999999)
        // so at 0.10m resolution, endCol == 1 and endRow == 0 while tMaxX ≈ tMaxY.
        let floorTris = [
            RoboticsBundle.Triangle(a: [0, 0, 0], b: [1, 0, 0], c: [1, 1, 0]),
            RoboticsBundle.Triangle(a: [0, 0, 0], b: [1, 1, 0], c: [0, 1, 0])
        ]
        let shortWall = [
            RoboticsBundle.Triangle(a: [0.02, 0.02, 0.2], b: [0.10, 0.09999999, 0.2], c: [0.10, 0.09999999, 0.8]),
            RoboticsBundle.Triangle(a: [0.02, 0.02, 0.2], b: [0.10, 0.09999999, 0.8], c: [0.02, 0.02, 0.8])
        ]
        let grid = try RoboticsBundle.buildOccupancyGrid(
            leveledTriangles: floorTris + shortWall,
            options: RoboticsBundle.Options(resolutionMeters: 0.10, paddingCells: 0)
        )
        // Far diagonal cells like (0.25, 0.25) and (0.35, 0.35) must remain free, never marked occupied by overshoot.
        XCTAssertEqual(grid.pixel(atWorldX: 0.25, y: 0.25), RoboticsBundle.GridValue.free)
        XCTAssertEqual(grid.pixel(atWorldX: 0.35, y: 0.35), RoboticsBundle.GridValue.free)
        XCTAssertEqual(grid.pixel(atWorldX: 0.05, y: 0.05), RoboticsBundle.GridValue.occupied)
    }

    func testSanitizedIdentifierHandlesLeadingDigitsAndPunctuation() {
        XCTAssertEqual(RoboticsBundle.sanitizedIdentifier("2026-12-20 Room!"), "room_2026_12_20_Room")
        XCTAssertEqual(RoboticsBundle.sanitizedIdentifier("   "), "room_scene")
    }

    private func readFloatLE(_ data: Data, at offset: Int) -> Float {
        let bits = data.withUnsafeBytes {
            UInt32(littleEndian: $0.loadUnaligned(fromByteOffset: offset, as: UInt32.self))
        }
        return Float(bitPattern: bits)
    }
}
