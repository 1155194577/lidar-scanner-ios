import XCTest
@testable import LidarScanner

final class HouseCaptureTypesTests: XCTestCase {
    private func jsonObject<T: Encodable>(_ value: T) throws -> [String: Any] {
        let data = try JSONEncoder().encode(value)
        return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    private func jsonString<T: Encodable>(_ value: T) throws -> String {
        try XCTUnwrap(String(data: JSONEncoder().encode(value), encoding: .utf8))
    }

    private func manifest() -> HouseCapture.Manifest {
        HouseCapture.Manifest(
            format: HouseCapture.format,
            convertedFrom: .init(app: "LidarScanner", formatVersion: 2, converter: "house-capture/5"),
            device: .init(model: "iPhone 15 Pro", systemVersion: "17.0"),
            rooms: [.init(index: 0, name: "Living Room", id: "room-0", file: "rooms/0.json",
                         photoCount: 10, photoCoverage: nil)],
            files: .init(photos: "photos", depth: "depth", structure: "structure", mesh: nil, worldmap: nil),
            alignment: .init(method: "identity", toZone: HouseCapture.identityToZone),
            worldMap: .init(status: "unavailable", note: nil),
            diagnostics: .init(sourceFrameCount: 120, poseSegment: 1, photosExported: 10,
                               depthFramesExported: 100, gaps: []))
    }

    // MARK: - Manifest

    func testManifestEncodesEveryKeyAndNullOptionals() throws {
        let object = try jsonObject(manifest())
        XCTAssertEqual(Set(object.keys), ["format", "convertedFrom", "device", "rooms", "files",
                                          "alignment", "worldMap", "diagnostics"])
        XCTAssertEqual(object["format"] as? String, "house-capture/5")

        let files = try XCTUnwrap(object["files"] as? [String: Any])
        XCTAssertEqual(Set(files.keys), ["photos", "depth", "structure", "mesh", "worldmap"])
        XCTAssertTrue(files["mesh"] is NSNull)
        XCTAssertTrue(files["worldmap"] is NSNull)

        let worldMap = try XCTUnwrap(object["worldMap"] as? [String: Any])
        XCTAssertEqual(Set(worldMap.keys), ["status", "note"])
        XCTAssertTrue(worldMap["note"] is NSNull)

        let room = try XCTUnwrap((object["rooms"] as? [[String: Any]])?.first)
        XCTAssertEqual(Set(room.keys), ["index", "name", "id", "file", "photoCount", "photoCoverage"])
        XCTAssertTrue(room["photoCoverage"] is NSNull)

        let alignment = try XCTUnwrap(object["alignment"] as? [String: Any])
        XCTAssertEqual((alignment["toZone"] as? [Any])?.count, 16)

        let json = try jsonString(manifest())
        XCTAssertTrue(json.contains(#""mesh":null"#))
        XCTAssertTrue(json.contains(#""worldmap":null"#))
        XCTAssertTrue(json.contains(#""photoCoverage":null"#))
    }

    // MARK: - Photo

    func testPhotoEncodesEveryKeyAndNullOptionals() throws {
        let photo = HouseCapture.Photo(
            file: "photos/0.jpg", room: 0, timestamp: 1234.5, width: 1920, height: 1440,
            transform: HouseCapture.identityToZone, intrinsics: [1500, 1500, 960, 720],
            tracking: "normal", manual: false,
            exposure: .init(durationSeconds: 0.008, iso: nil, locked: true, whiteBalanceGains: nil),
            blurPixels: nil, pass: 1, highRes: true, camera: "back", exifOrientation: 6)

        let object = try jsonObject(photo)
        XCTAssertEqual(Set(object.keys), ["file", "room", "timestamp", "width", "height", "transform",
                                          "intrinsics", "tracking", "manual", "exposure", "blurPixels",
                                          "pass", "highRes", "camera", "exifOrientation"])
        XCTAssertTrue(object["blurPixels"] is NSNull)
        XCTAssertEqual((object["transform"] as? [Any])?.count, 16)

        let exposure = try XCTUnwrap(object["exposure"] as? [String: Any])
        XCTAssertEqual(Set(exposure.keys), ["durationSeconds", "iso", "locked", "whiteBalanceGains"])
        XCTAssertTrue(exposure["iso"] is NSNull)
        XCTAssertTrue(exposure["whiteBalanceGains"] is NSNull)
    }

    // MARK: - Depth frame

    func testDepthFrameEncodesEveryKeyAndNullConfidence() throws {
        let frame = HouseCapture.DepthFrame(
            file: "depth/0.bin", confidence: nil, rgb: "photos/0.jpg",
            rgbIntrinsics: [1500, 1500, 960, 720], camera: "lidar", room: 0, timestamp: 1234.5,
            width: 256, height: 192, transform: HouseCapture.identityToZone,
            intrinsics: [200, 200, 128, 96])

        let object = try jsonObject(frame)
        XCTAssertEqual(Set(object.keys), ["file", "confidence", "rgb", "rgbIntrinsics", "camera",
                                          "room", "timestamp", "width", "height", "transform",
                                          "intrinsics"])
        XCTAssertTrue(object["confidence"] is NSNull)
    }

    // MARK: - Constants

    func testIdentityToZoneRoundTripsAs16Numbers() throws {
        XCTAssertEqual(HouseCapture.identityToZone.count, 16)
        let data = try JSONEncoder().encode(HouseCapture.identityToZone)
        let numbers = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [NSNumber])
        XCTAssertEqual(numbers.count, 16)
        XCTAssertEqual(numbers.map(\.floatValue), HouseCapture.identityToZone)
        XCTAssertEqual(numbers.map(\.floatValue),
                       [1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1])
    }

    func testEmptyStructureJSONHasCapturedRoomKeys() throws {
        let data = try XCTUnwrap(HouseCapture.emptyStructureJSON.data(using: .utf8))
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(Set(object.keys), ["doors", "floors", "objects", "openings", "rooms",
                                          "sections", "version", "walls", "windows"])
        XCTAssertEqual(object["version"] as? Int, 0)
        for key in ["doors", "floors", "objects", "openings", "rooms", "sections", "walls", "windows"] {
            XCTAssertEqual((object[key] as? [Any])?.count, 0, key)
        }
    }
}
