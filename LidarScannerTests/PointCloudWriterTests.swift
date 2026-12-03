import XCTest
@testable import LidarScanner

final class PointCloudWriterTests: XCTestCase {
    private let points = [
        ScanPoint(position: [-1.25, 2.5, -3.75], color: [255, 128, 0], classification: 2),
        ScanPoint(position: [4, -5, 6], color: [1, 2, 3]),
    ]

    func testPLYExportsXYZRGBAndClassification() throws {
        let ascii = try export(.plyASCII)
        let binary = try export(.plyBinary)
        let end = Data("end_header\n".utf8)
        let asciiRange = try XCTUnwrap(ascii.range(of: end))
        let binaryRange = try XCTUnwrap(binary.range(of: end))
        XCTAssertTrue(String(decoding: ascii[..<asciiRange.upperBound], as: UTF8.self).contains("property uchar classification"))
        XCTAssertEqual(String(decoding: ascii[asciiRange.upperBound...], as: UTF8.self),
                       "-1.25 2.5 -3.75 255 128 0 2\n4.0 -5.0 6.0 1 2 3 0\n")
        let rows = Data(binary[binaryRange.upperBound...])
        XCTAssertEqual(rows.count, 32)
        XCTAssertEqual(read(UInt32.self, from: rows, at: 0), Float(-1.25).bitPattern)
        XCTAssertEqual(rows[12..<16], Data([255, 128, 0, 2]))
        XCTAssertEqual(rows[28..<32], Data([1, 2, 3, 0]))
    }

    func testLAS14RGBPointRecordsAndBounds() throws {
        let las = try export(.las)
        XCTAssertEqual(las.prefix(4), Data("LASF".utf8))
        XCTAssertEqual(las[24..<26], Data([1, 4]))
        XCTAssertEqual(las[104], 7)
        XCTAssertEqual(read(UInt16.self, from: las, at: 105), 36)
        XCTAssertEqual(read(UInt32.self, from: las, at: 107), 0)
        XCTAssertEqual(read(UInt64.self, from: las, at: 247), 2)
        XCTAssertEqual(read(UInt64.self, from: las, at: 255), 2)
        let start = Int(read(UInt32.self, from: las, at: 96))
        XCTAssertEqual(las.count, start + 72)
        let scale = Double(bitPattern: read(UInt64.self, from: las, at: 131))
        let offset = Double(bitPattern: read(UInt64.self, from: las, at: 155))
        let x = Double(read(Int32.self, from: las, at: start)) * scale + offset
        XCTAssertEqual(x, -1.25, accuracy: 0.0005)
        XCTAssertEqual(Double(bitPattern: read(UInt64.self, from: las, at: 187)), x)
        XCTAssertEqual(las[start + 16], 65)
        XCTAssertEqual(las[start + 36 + 16], 0)
        XCTAssertEqual(read(UInt16.self, from: las, at: start + 30), 65_535)
        XCTAssertEqual(read(UInt16.self, from: las, at: start + 32), 32_896)
    }

    func testE57PageChecksumsAndMultiPacketLayout() throws {
        let e57 = try export(.e57, points: Array(repeating: points[0], count: 4001))
        XCTAssertEqual(e57.prefix(8), Data("ASTM-E57".utf8))
        XCTAssertEqual(read(UInt64.self, from: e57, at: 16), UInt64(e57.count))
        XCTAssertEqual(read(UInt64.self, from: e57, at: 40), 1024)
        for offset in stride(from: 0, to: e57.count, by: 1024) {
            var crc = UInt32.max
            for byte in e57[offset..<(offset + 1020)] {
                crc ^= UInt32(byte)
                for _ in 0..<8 { crc = (crc >> 1) ^ (crc & 1 == 0 ? 0 : 0x82F63B78) }
            }
            XCTAssertEqual(read(UInt32.self, from: e57, at: offset + 1020).byteSwapped, ~crc)
        }
        let dataOffset = Int(read(UInt64.self, from: e57, at: 64))
        let indexOffset = Int(read(UInt64.self, from: e57, at: 72))
        let xmlOffset = Int(read(UInt64.self, from: e57, at: 24))
        XCTAssertEqual(dataOffset, 80)
        XCTAssertEqual(e57[dataOffset], 1)
        XCTAssertEqual(e57[indexOffset], 0)
        XCTAssertEqual(e57[xmlOffset], UInt8(ascii: "<"))
        let firstPacketLength = Int(read(UInt16.self, from: e57, at: dataOffset + 2)) + 1
        let secondPacketOffset = dataOffset + firstPacketLength + (dataOffset + firstPacketLength) / 1020 * 4
        XCTAssertEqual(e57[secondPacketOffset], 1)
        XCTAssertEqual(read(UInt16.self, from: e57, at: secondPacketOffset + 6), 4)
    }

    func testCaptureRoundTripAndMalformedInput() throws {
        let url = temporaryURL()
        defer { try? FileManager.default.removeItem(at: url) }
        try PointCloudWriter.writeCapture(points, to: url)
        XCTAssertEqual(try PointCloudWriter.readCapture(at: url), points)
        try Data("LSP1x".utf8).write(to: url)
        XCTAssertThrowsError(try PointCloudWriter.readCapture(at: url))
    }

    func testCaptureFollowsRenameAndRestoreButNotDifferentContents() throws {
        let directory = temporaryURL()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        let original = directory.appendingPathComponent("Original.usdz")
        let renamed = directory.appendingPathComponent("Renamed.usdz")
        let restored = directory.appendingPathComponent("Restored.usdz")
        try Data([1]).write(to: original)
        let capture = try XCTUnwrap(PointCloudWriter.captureURL(for: original))
        try PointCloudWriter.writeCapture(points, to: capture)

        try FileManager.default.moveItem(at: original, to: renamed)
        try Data([2]).write(to: original)
        try FileManager.default.copyItem(at: renamed, to: restored)

        XCTAssertEqual(PointCloudWriter.captureURL(for: renamed), capture)
        XCTAssertEqual(PointCloudWriter.captureURL(for: restored), capture)
        XCTAssertNotEqual(PointCloudWriter.captureURL(for: original), capture)
    }

    func testRejectsEmptyAndInvalidClouds() {
        XCTAssertThrowsError(try export(.e57, points: []))
        XCTAssertThrowsError(try export(.plyASCII, points: [ScanPoint(position: [.nan, 0, 0])]))
        XCTAssertThrowsError(try export(.las, points: [ScanPoint(position: [1e10, 0, 0]), ScanPoint(position: .zero)]))
    }

    private func export(_ format: PointCloudFormat, points: [ScanPoint]? = nil) throws -> Data {
        let url = temporaryURL()
        defer { try? FileManager.default.removeItem(at: url) }
        try PointCloudWriter.write(points ?? self.points, format: format, to: url)
        return try Data(contentsOf: url)
    }

    private func temporaryURL() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    }

    private func read<T: FixedWidthInteger>(_ type: T.Type, from data: Data, at offset: Int) -> T {
        T(littleEndian: data.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: offset, as: T.self) })
    }
}
