import PDFKit
import UIKit
import XCTest
@testable import LidarScanner

@MainActor
final class RoomPlanExporterTests: XCTestCase {
    func testExportsPDFAndImageFromSampleScan() async throws {
        let source = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "ExportSample", withExtension: "usdz"))
        let scan = ScanFile(url: source, kind: .room, createdAt: Date(), byteCount: 0, printedSTLURL: nil)

        let pdf = try await RoomPlanExporter.exportPDF(scan: scan)
        defer { try? FileManager.default.removeItem(at: pdf.deletingLastPathComponent()) }
        XCTAssertEqual(pdf.lastPathComponent, "ExportSample.pdf")
        let pdfData = try Data(contentsOf: pdf)
        XCTAssertTrue(pdfData.starts(with: Data("%PDF".utf8)))
        XCTAssertGreaterThan(pdfData.count, 1000)
        let document = try XCTUnwrap(PDFDocument(data: pdfData))
        XCTAssertEqual(document.pageCount, 2)
        XCTAssertEqual(document.page(at: 0)?.bounds(for: .mediaBox).size, CGSize(width: 612, height: 792))
        XCTAssertEqual(document.documentAttributes?[PDFDocumentAttribute.titleAttribute] as? String, scan.name)
        for pageIndex in 0..<document.pageCount {
            let page = try XCTUnwrap(document.page(at: pageIndex))
            let bounds = page.bounds(for: .mediaBox)
            let sampleSize = 256
            let sampleRect = CGRect(x: 0, y: 0, width: CGFloat(sampleSize), height: CGFloat(sampleSize))
            let context = try XCTUnwrap(CGContext(
                data: nil, width: sampleSize, height: sampleSize, bitsPerComponent: 8, bytesPerRow: sampleSize,
                space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue
            ))
            context.setFillColor(gray: 1, alpha: 1)
            context.fill(sampleRect)
            context.scaleBy(x: sampleRect.width / bounds.width, y: sampleRect.height / bounds.height)
            if pageIndex == 0 {
                // PDF page coordinates start at the bottom; the export layout starts at the top.
                let heroRect = CGRect(x: 36, y: bounds.maxY - 96 - 540, width: 540, height: 540)
                context.clip(to: heroRect)
            }
            page.draw(with: .mediaBox, to: context)
            let pixels = try XCTUnwrap(context.data).assumingMemoryBound(to: UInt8.self)
            let samples = UnsafeBufferPointer(start: pixels, count: context.bytesPerRow * sampleSize)
            let hasContent = withExtendedLifetime(context) { samples.contains { $0 < 245 } }
            XCTAssertTrue(hasContent, pageIndex == 0 ? "The PDF hero image should not be blank." : "PDF page \(pageIndex + 1) should not be blank.")
        }

        let image = try await RoomPlanExporter.exportImage(scan: scan)
        defer { try? FileManager.default.removeItem(at: image.deletingLastPathComponent()) }
        XCTAssertEqual(image.lastPathComponent, "ExportSample.png")
        let pngData = try Data(contentsOf: image)
        XCTAssertTrue(pngData.starts(with: Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])))
        XCTAssertGreaterThan(pngData.count, 1000)
        let bitmap = try XCTUnwrap(UIImage(data: pngData)?.cgImage)
        XCTAssertEqual(bitmap.width, 1024)
        XCTAssertEqual(bitmap.height, 1024)

        let sampleSize = 128
        let context = try XCTUnwrap(CGContext(
            data: nil, width: sampleSize, height: sampleSize, bitsPerComponent: 8, bytesPerRow: sampleSize,
            space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue
        ))
        context.draw(bitmap, in: CGRect(x: 0, y: 0, width: CGFloat(sampleSize), height: CGFloat(sampleSize)))
        let pixels = try XCTUnwrap(context.data).assumingMemoryBound(to: UInt8.self)
        let samples = UnsafeBufferPointer(start: pixels, count: context.bytesPerRow * sampleSize)
        XCTAssertTrue(samples.contains { $0 >= 250 }, "The PNG should have a white background.")
        XCTAssertTrue(samples.contains { $0 < 245 }, "The PNG should show the scan, not just the background.")
    }

    func testExportsShowcaseArchiveFromSampleScan() async throws {
        let source = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "ExportSample", withExtension: "usdz"))
        let archive = try await WebShowcaseExporter.export(source)
        let work = archive.url.deletingLastPathComponent().appendingPathComponent("Unzipped")
        try RecordingUnzip.extract(archive.url, to: work)
        let entries = try XCTUnwrap(FileManager.default.enumerator(at: work, includingPropertiesForKeys: nil))
        let names = Set(entries.compactMap { ($0 as? URL)?.lastPathComponent })
        XCTAssertTrue(names.isSuperset(of: ["index.html", "model.glb", "manifest.json", "poster.png"]))
        XCTAssertEqual(archive.url.lastPathComponent, "ExportSample Web Showcase.zip")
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
