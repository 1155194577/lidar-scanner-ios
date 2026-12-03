import XCTest
@testable import LidarScanner

final class RoomBlueprintTests: XCTestCase {
    /// A 4 × 3 m room: two long walls, two short walls.
    private let boxWalls: [(center: CGPoint, direction: CGPoint, length: Double)] = [
        (CGPoint(x: 2, y: 0), CGPoint(x: 1, y: 0), 4),
        (CGPoint(x: 2, y: 3), CGPoint(x: 1, y: 0), 4),
        (CGPoint(x: 0, y: 1.5), CGPoint(x: 0, y: 1), 3),
        (CGPoint(x: 4, y: 1.5), CGPoint(x: 0, y: 1), 3),
    ]

    func testPlanUsesFloorDimensionsWhenKnown() {
        let blueprint = RoomBlueprint.plan(walls: boxWalls, floorSize: CGSize(width: 4, height: 3), wallHeight: 2.7)
        XCTAssertEqual(blueprint.width, 4, accuracy: 0.001)
        XCTAssertEqual(blueprint.depth, 3, accuracy: 0.001)
        XCTAssertEqual(blueprint.height, 2.7, accuracy: 0.001)
        XCTAssertEqual(blueprint.walls.count, 4)
        XCTAssertEqual(blueprint.walls[2].label, "Wall 3 · 3.0 m")
    }

    func testPlanFallsBackToWallExtentWithoutFloor() {
        let blueprint = RoomBlueprint.plan(walls: boxWalls)
        XCTAssertEqual(blueprint.width, 4, accuracy: 0.001)
        XCTAssertEqual(blueprint.depth, 3, accuracy: 0.001)
    }

    func testZeroDirectionFallsBackToUnitX() {
        let blueprint = RoomBlueprint.plan(walls: [(center: CGPoint(x: 0, y: 0), direction: CGPoint(x: 0, y: 0), length: 2)])
        XCTAssertEqual(blueprint.walls[0].direction.x, 1, accuracy: 0.001)
        XCTAssertEqual(blueprint.walls[0].direction.y, 0, accuracy: 0.001)
        XCTAssertEqual(blueprint.width, 2, accuracy: 0.001)
        XCTAssertEqual(blueprint.depth, 1, accuracy: 0.001, "a single wall has no depth; the panel should still read sensibly")
    }

    func testEveryWallSegmentStaysInsideTheReportedExtent() {
        let blueprint = RoomBlueprint.plan(walls: boxWalls)
        let extent = RoomBlueprint.extent(of: blueprint.walls)!
        for wall in blueprint.walls {
            for point in [wall.start, wall.end] {
                XCTAssertTrue(extent.contains(point), "\(point) outside \(extent)")
            }
        }
    }

    func testWallSegmentsFitInsideASmallPanelCanvas() {
        let blueprint = RoomBlueprint.plan(walls: boxWalls)
        let extent = RoomBlueprint.extent(of: blueprint.walls)!
        let view = CGSize(width: 320, height: 130)
        let inset: CGFloat = 20
        let scale = min((view.width - inset * 2) / extent.width, (view.height - inset * 2) / extent.height)
        XCTAssertGreaterThan(scale, 0)
        for wall in blueprint.walls {
            for point in [wall.start, wall.end] {
                let x = inset + (point.x - extent.minX) * scale
                let y = inset + (point.y - extent.minY) * scale
                XCTAssertTrue((0...view.width).contains(x) && (0...view.height).contains(y),
                              "endpoint \(point) maps outside the panel")
            }
        }
    }

    func testWallCompletionTracksTheChecklist() {
        var blueprint = RoomBlueprint.plan(walls: boxWalls, floorSize: CGSize(width: 4, height: 3))
        XCTAssertEqual(blueprint.walls.filter(\.done).count, 0)
        blueprint.walls[0].done = true
        blueprint.walls[1].done = true
        XCTAssertEqual(blueprint.walls.filter(\.done).count, 2)
        XCTAssertFalse(blueprint.walls.allSatisfy(\.done))
        blueprint.walls[2].done = true
        blueprint.walls[3].done = true
        XCTAssertTrue(blueprint.walls.allSatisfy(\.done))
    }
}
