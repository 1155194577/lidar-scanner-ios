import XCTest
@testable import LidarScanner

final class CadMeasurementsTests: XCTestCase {
    /// One of each element kind; the floor has no dimensions to check that missing is 0.
    private static let capturedRoomFixture = """
    {
      "version": 2,
      "rooms": [],
      "sections": [],
      "doors": [
        {
          "identifier": "11111111-1111-1111-1111-111111111111",
          "category": { "door": { "isOpen": false } },
          "dimensions": [0.9, 2.1, 0.1],
          "transform": [1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, 4, 1, 0, 1]
        }
      ],
      "floors": [
        {
          "category": { "floor": {} },
          "transform": [1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1]
        }
      ],
      "objects": [
        {
          "category": { "chair": {} },
          "dimensions": [0.5, 0.9, 0.5],
          "transform": [1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, 2, 0, 1, 1]
        }
      ],
      "openings": [],
      "walls": [
        {
          "category": { "wall": {} },
          "dimensions": [2.5, 2.8, 0],
          "transform": [1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, 1, 2, 3, 1]
        }
      ],
      "windows": [
        {
          "category": { "window": {} },
          "dimensions": [1.2, 1.0, 0.05],
          "transform": [1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, 3, 1.5, 0, 1]
        }
      ]
    }
    """

    private func measurements() throws -> [CadMeasurements.Measurement] {
        try CadMeasurements.measurements(fromCapturedRoomJSON: Data(Self.capturedRoomFixture.utf8))
    }

    func testReadsEveryElementKindInArrayOrder() throws {
        let measurements = try measurements()
        XCTAssertEqual(measurements.count, 5)
        XCTAssertEqual(measurements.map(\.kind), ["door", "floor", "object", "wall", "window"])
        XCTAssertEqual(measurements.map(\.label), ["door", "floor", "chair", "wall", "window"])
    }

    func testKeepsDimensionsAndMissingOnesAreZero() throws {
        let measurements = try measurements()
        let wall = try XCTUnwrap(measurements.first { $0.label == "wall" })
        XCTAssertEqual(wall.widthM, 2.5)
        XCTAssertEqual(wall.heightM, 2.8)
        XCTAssertEqual(wall.depthM, 0)
        let floor = try XCTUnwrap(measurements.first { $0.label == "floor" })
        XCTAssertEqual([floor.widthM, floor.heightM, floor.depthM], [0, 0, 0])
    }

    func testCenterIsZUp() throws {
        let wall = try XCTUnwrap(try measurements().first { $0.label == "wall" })
        // ARKit's +Y-up translation (1, 2, 3) maps to (x, z, -y).
        XCTAssertEqual(wall.center, [1, 3, -2])
    }

    func testEveryTransformIsSixteenNumbers() throws {
        for measurement in try measurements() {
            XCTAssertEqual(measurement.transform.count, 16)
        }
    }

    func testEncodesToJSONWithExpectedKeys() throws {
        let data = try JSONEncoder().encode(try measurements())
        let entries = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [[String: Any]])
        XCTAssertEqual(entries.count, 5)
        XCTAssertEqual(Set(entries[0].keys),
                       ["kind", "label", "widthM", "heightM", "depthM", "center", "transform"])
        XCTAssertEqual(entries[0]["kind"] as? String, "door")
    }

    func testEmptyStructureGivesNoMeasurements() throws {
        let empty = """
        {"version": 2, "rooms": [], "sections": [], "doors": [], "floors": [], "objects": [],
         "openings": [], "walls": [], "windows": []}
        """
        XCTAssertEqual(try CadMeasurements.measurements(fromCapturedRoomJSON: Data(empty.utf8)), [])
    }

    func testInvalidJSONThrows() {
        XCTAssertThrowsError(try CadMeasurements.measurements(fromCapturedRoomJSON: Data("not json".utf8)))
    }
}
