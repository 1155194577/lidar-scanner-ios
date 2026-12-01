import UIKit
import XCTest
@testable import LidarScanner

@MainActor
final class SketchImageProcessorTests: XCTestCase {
    private var directory: URL!

    override func setUp() async throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: directory)
    }

    private func png(paper: UInt8, ink: [(yRange: ClosedRange<Int>, xRange: ClosedRange<Int>, value: UInt8)],
                     width: Int = 200, height: Int = 160) throws -> Data {
        var gray = [UInt8](repeating: paper, count: width * height)
        for stroke in ink {
            for y in stroke.yRange {
                for x in stroke.xRange { gray[y * width + x] = stroke.value }
            }
        }
        let context = CGContext(data: &gray, width: width, height: height, bitsPerComponent: 8,
                                bytesPerRow: width, space: CGColorSpaceCreateDeviceGray(),
                                bitmapInfo: CGImageAlphaInfo.none.rawValue)!
        let image = context.makeImage()!
        return try XCTUnwrap(UIImage(cgImage: image).pngData())
    }

    /// Ink drawn more heavily at the top than the bottom, so any vertical flip shows up in the halves.
    private let bigTopBlob = (yRange: 8...40, xRange: 20...62, value: UInt8(0))
    private let smallBottomBlob = (yRange: 120...128, xRange: 140...152, value: UInt8(0))

    func testOtsuSplitsBimodalHistogram() {
        var values = [UInt8](repeating: 240, count: 800)
        values.append(contentsOf: [UInt8](repeating: 30, count: 200))
        let threshold = SketchImageProcessor.otsuThreshold(values: values)
        XCTAssertTrue((30..<240).contains(Int(threshold)), "expected a threshold between the modes, got \(threshold)")
    }

    func testProcessFramesUprightInkCentredOnGrey() throws {
        let data = try png(paper: 232, ink: [bigTopBlob, smallBottomBlob])
        let output = try SketchImageProcessor.process(data)

        XCTAssertEqual(output.width, 512)
        XCTAssertEqual(output.height, 512)

        let size = 512
        var rgba = [UInt8](repeating: 0, count: size * size * 4)
        let drawn = rgba.withUnsafeMutableBytes { pointer -> Bool in
            guard let context = CGContext(data: pointer.baseAddress, width: size, height: size, bitsPerComponent: 8,
                                          bytesPerRow: size * 4, space: CGColorSpaceCreateDeviceRGB(),
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            context.draw(output, in: CGRect(x: 0, y: 0, width: size, height: size))
            return true
        }
        XCTAssertTrue(drawn)

        func pixel(_ x: Int, _ y: Int) -> (r: UInt8, g: UInt8, b: UInt8, a: UInt8) {
            let offset = (y * size + x) * 4
            return (rgba[offset], rgba[offset + 1], rgba[offset + 2], rgba[offset + 3])
        }

        for corner in [(0, 0), (511, 0), (0, 511), (511, 511)] {
            XCTAssertEqual(pixel(corner.0, corner.1).r, 128, "empty paper must become 50 % grey")
        }
        XCTAssertEqual(pixel(0, 0).a, 255, "the frame must be opaque")

        func isInk(_ x: Int, _ y: Int) -> Bool { pixel(x, y).r == 0 }
        var topInk = 0, bottomInk = 0
        for y in 0..<size {
            for x in 0..<size where isInk(x, y) {
                if y < size / 2 { topInk += 1 } else { bottomInk += 1 }
            }
        }
        XCTAssertGreaterThan(topInk, bottomInk, "the ink drawn at the top of the page must stay at the top of the frame")
        XCTAssertGreaterThan(topInk + bottomInk, 0, "the ink must survive into the framed image")
    }

    func testProcessKeepsBinaryDrawings() throws {
        let data = try png(paper: 255, ink: [bigTopBlob, smallBottomBlob])
        let output = try SketchImageProcessor.process(data)
        XCTAssertEqual(output.width, OnDeviceTripoSR.imageSize)
        XCTAssertEqual(output.height, OnDeviceTripoSR.imageSize)
    }

    func testBlankPageThrowsNoDrawing() throws {
        let data = try png(paper: 246, ink: [])
        XCTAssertThrowsError(try SketchImageProcessor.process(data)) { error in
            XCTAssertEqual(error as? SketchImageProcessor.Failure, .noDrawing)
        }
    }

    func testUniformDarkPhotoThrowsNoDrawing() throws {
        let data = try png(paper: 20, ink: [])
        XCTAssertThrowsError(try SketchImageProcessor.process(data)) { error in
            XCTAssertEqual(error as? SketchImageProcessor.Failure, .noDrawing)
        }
    }

    func testProcessUsesCameraOrientation() throws {
        let data = try png(paper: 255, ink: [bigTopBlob])
        let unrotated = try XCTUnwrap(UIImage(data: data)?.cgImage)
        let rotated = UIImage(cgImage: unrotated, scale: 1, orientation: .right)
        let landscapeFrame = try SketchImageProcessor.process(data)
        let portraitFrame = try SketchImageProcessor.process(rotated)
        let landscapePixels = try XCTUnwrap(landscapeFrame.dataProvider?.data)
        let portraitPixels = try XCTUnwrap(portraitFrame.dataProvider?.data)
        XCTAssertNotEqual(landscapePixels as Data, portraitPixels as Data)
    }

    func testGarbageDataThrowsUnreadablePhoto() {
        XCTAssertThrowsError(try SketchImageProcessor.process(Data("not an image".utf8))) { error in
            XCTAssertEqual(error as? SketchImageProcessor.Failure, .unreadablePhoto)
        }
    }

    func testSketchPrintsAreSavedInTheirOwnFolder() throws {
        let store = ScanStore(directory: directory)
        let source = directory.appendingPathComponent("Sketch sample.stl")
        try Data("sketch STL".utf8).write(to: source)
        try store.savePrint(source, kind: .sketch)

        let reloaded = ScanStore(directory: directory)
        XCTAssertEqual(reloaded.scans(of: .sketch).map(\.name), ["Sketch sample"])
        XCTAssertTrue(reloaded.scans(of: .photo).isEmpty)
        XCTAssertEqual(reloaded.scans(of: .sketch).first?.url.deletingLastPathComponent().lastPathComponent, "Sketches")
        XCTAssertTrue(ScanKind.sketch.isStandalonePrint)
        reloaded.deleteAll()
        XCTAssertTrue(reloaded.scans.isEmpty)
    }
}
