import XCTest
@testable import LidarScanner

/// Pure checks on the semantic RoomPlan bundle: the JSON shape we write and the rule that a
/// single-room structure.json is the room's own bytes. No RoomCaptureView or UIKit needed.
final class HouseCaptureRoomTests: XCTestCase {
    /// A realistic CapturedRoom encoding: one wall whose category is a single-key object,
    /// plus dimensions, a 4x4 transform, a parent identifier and polygon corners.
    private static let roomFixture = """
    {
      "identifier": "11111111-1111-1111-1111-111111111111",
      "version": 2,
      "walls": [
        {
          "identifier": "22222222-2222-2222-2222-222222222222",
          "category": { "wall": {} },
          "dimensions": [3.5, 2.4, 0.1],
          "transform": [1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, 0, 1.2, 0, 1],
          "parentIdentifier": "33333333-3333-3333-3333-333333333333",
          "polygonCorners": [[-1.75, 0, 0], [1.75, 0, 0], [1.75, 2.4, 0], [-1.75, 2.4, 0]],
          "confidence": { "high": {} }
        }
      ],
      "doors": [],
      "windows": [],
      "openings": [],
      "objects": [],
      "floors": []
    }
    """

    private func jsonObject(_ string: String) throws -> Any {
        try JSONSerialization.jsonObject(with: Data(string.utf8))
    }

    func testCapturedRoomFixtureRoundTripsUnchanged() throws {
        let original = try jsonObject(Self.roomFixture)
        let rewritten = try JSONSerialization.data(withJSONObject: original, options: [.sortedKeys])
        let roundTripped = try jsonObject(String(decoding: rewritten, as: UTF8.self))
        XCTAssertEqual(roundTripped as? NSDictionary, original as? NSDictionary)

        let document = try XCTUnwrap(roundTripped as? [String: Any])
        XCTAssertEqual(document["version"] as? Int, 2)
        let wall = try XCTUnwrap((document["walls"] as? [[String: Any]])?.first)

        // The category must survive as a single-key object, not as a bare string.
        let category = try XCTUnwrap(wall["category"] as? [String: Any])
        XCTAssertEqual(Array(category.keys), ["wall"])
        XCTAssertEqual((category["wall"] as? [String: Any])?.isEmpty, true)

        XCTAssertEqual((wall["dimensions"] as? [Double])?.count, 3)
        XCTAssertEqual((wall["transform"] as? [Double])?.count, 16)
        XCTAssertNotNil(wall["parentIdentifier"] as? String)
        XCTAssertEqual((wall["polygonCorners"] as? [[Double]])?.count, 4)
    }

    func testSingleRoomStructureJSONIsTheRoomBytes() throws {
        let room = try JSONSerialization.data(withJSONObject: jsonObject(Self.roomFixture), options: [.sortedKeys])
        XCTAssertEqual(HouseCaptureBundleFiles.structureJSON(rooms: [room]), room)
        XCTAssertEqual(HouseCaptureBundleFiles.roomFilename(0), "rooms/room-0.json")
        XCTAssertEqual(HouseCaptureBundleFiles.structureFilename, "structure.json")
    }

    func testStructureJSONNeedsExactlyOneRoom() throws {
        let room = try JSONSerialization.data(withJSONObject: jsonObject(Self.roomFixture), options: [.sortedKeys])
        XCTAssertNil(HouseCaptureBundleFiles.structureJSON(rooms: []))
        XCTAssertNil(HouseCaptureBundleFiles.structureJSON(rooms: [room, room]))
    }
}
