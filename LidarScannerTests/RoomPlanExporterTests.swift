import XCTest
@testable import LidarScanner

@MainActor
final class RoomPlanExporterTests: XCTestCase {
    func testExportsPDFAndImageFromSampleScan() throws {
        let source = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "ExportSample", withExtension: "usdz"))
        let scan = ScanFile(url: source, kind: .room, createdAt: Date(), byteCount: 0, printedSTLURL: nil)

        let pdf = try RoomPlanExporter.exportPDF(scan: scan)
        defer { try? FileManager.default.removeItem(at: pdf) }
        XCTAssertEqual(pdf.lastPathComponent, "ExportSample.pdf")
        let pdfData = try Data(contentsOf: pdf)
        XCTAssertTrue(pdfData.starts(with: Data("%PDF".utf8)))
        XCTAssertGreaterThan(pdfData.count, 1000)

        let image = try RoomPlanExporter.exportImage(scan: scan)
        defer { try? FileManager.default.removeItem(at: image) }
        XCTAssertEqual(image.lastPathComponent, "ExportSample.png")
        let pngData = try Data(contentsOf: image)
        XCTAssertTrue(pngData.starts(with: Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])))
        XCTAssertGreaterThan(pngData.count, 1000)
    }

    func testUnreadableScanThrows() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("not-a-scan.usdz")
        try Data("not a usdz".utf8).write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        let scan = ScanFile(url: url, kind: .room, createdAt: Date(), byteCount: 0, printedSTLURL: nil)

        do {
            _ = try await RoomPlanExporter.exportImage(scan: scan)
            XCTFail("expected unreadableScan error")
        } catch {
            XCTAssertEqual(error as? RoomPlanExporter.ExportError, .unreadableScan)
        }
    }
}
