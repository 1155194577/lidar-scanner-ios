import CoreImage
import CoreImage.CIFilterBuiltins
import UIKit
import Vision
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
        return try png((gray, width, height))
    }

    private func png(_ gray: SketchImageProcessor.GrayImage) throws -> Data {
        let (_, width, height) = gray
        var values = gray.values
        let context = CGContext(data: &values, width: width, height: height, bitsPerComponent: 8,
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

    private func shadedPaper() -> SketchImageProcessor.GrayImage {
        let width = 200, height = 160
        let values = (0..<(width * height)).map { pixel -> UInt8 in
            let x = pixel % width
            return x < width / 2 ? UInt8(120 + x / 10) : UInt8(230 + x / 20)
        }
        return (values, width, height)
    }

    func testShadedDrawingBoundsExcludeShadow() throws {
        var gray = shadedPaper()
        for y in 35...44 { for x in 70...129 { gray.values[y * gray.width + x] = 30 } }
        let normalized = SketchImageProcessor.normalizedIllumination(gray)
        let threshold = try XCTUnwrap(SketchImageProcessor.inkThreshold(values: normalized.values))
        XCTAssertEqual(SketchImageProcessor.inkBox(values: normalized.values, width: gray.width,
                                                    height: gray.height, threshold: threshold),
                       CGRect(x: 70, y: 35, width: 60, height: 10))
        XCTAssertNoThrow(try SketchImageProcessor.process(png(gray)))
    }

    func testShadedBlankPageThrowsNoDrawing() throws {
        let data = try png(shadedPaper())
        XCTAssertThrowsError(try SketchImageProcessor.process(data)) { error in
            XCTAssertEqual(error as? SketchImageProcessor.Failure, .noDrawing)
        }
    }

    func testFaintPencilSurvivesFraming() throws {
        let data = try png(paper: 250, ink: [(76...82, 45...154, 205)])
        let output = try SketchImageProcessor.process(data)
        let pixels = try XCTUnwrap(output.dataProvider?.data) as Data
        let middle = (output.height / 2) * output.bytesPerRow
        XCTAssertGreaterThan((0..<output.width).filter { pixels[middle + $0 * 4] == 0 }.count, 400)
        XCTAssertEqual(pixels[0], 128)
    }

    func testIlluminationNormalizationKeepsSolidBlackInk() throws {
        let data = try png(paper: 240, ink: [(30...119, 40...149, 0)])
        let output = try SketchImageProcessor.process(data)
        let pixels = try XCTUnwrap(output.dataProvider?.data) as Data
        XCTAssertEqual(pixels[(output.height / 2) * output.bytesPerRow + (output.width / 2) * 4], 0)
    }

    func testIlluminationNormalizationKeepsLargeDarkFill() throws {
        let data = try png(paper: 240, ink: [(35...124, 55...144, 60)])
        try printCropDiagnostics(data, fixture: "fill")
        let output = try SketchImageProcessor.process(data)
        let pixels = try XCTUnwrap(output.dataProvider?.data) as Data
        let middle = (output.height / 2) * output.bytesPerRow
        XCTAssertEqual(pixels[middle + (output.width / 2) * 4], 0)
        XCTAssertGreaterThan((0..<output.width).filter { pixels[middle + $0 * 4] == 0 }.count, 400)
        XCTAssertEqual(pixels[0], 128)
    }

    private let candidateCorners = [CGPoint(x: 40, y: 30), CGPoint(x: 160, y: 30),
                                    CGPoint(x: 160, y: 130), CGPoint(x: 40, y: 130)]

    func testInkRectangleDoesNotCropMarksOutside() throws {
        let width = 200, height = 160
        var values = [UInt8](repeating: 240, count: width * height)
        for y in 30...130 { for x in 40...160 where x < 42 || x > 158 || y < 32 || y > 128 {
            values[y * width + x] = 0
        } }
        for y in 65...75 { for x in 15...25 { values[y * width + x] = 0 } }
        let gray = (values, width, height)
        XCTAssertFalse(SketchImageProcessor.looksLikePage(gray: gray, corners: candidateCorners))
        let insetCorners = [CGPoint(x: 44, y: 34), CGPoint(x: 156, y: 34),
                            CGPoint(x: 156, y: 126), CGPoint(x: 44, y: 126)]
        XCTAssertFalse(SketchImageProcessor.looksLikePage(gray: gray, corners: insetCorners))

        let data = try png(gray)
        try printCropDiagnostics(data, fixture: "outline")
        let output = try SketchImageProcessor.process(data)
        let pixels = try XCTUnwrap(output.dataProvider?.data) as Data
        let stride = output.bytesPerRow
        XCTAssertTrue((0..<output.height).contains { y in
            (0..<(output.width / 6)).contains { x in pixels[y * stride + x * 4] == 0 }
        })
        // The outside mark is separated from the rectangular outline by a blank column.
        XCTAssertTrue((0..<output.height).allSatisfy { pixels[$0 * stride + (output.width / 5) * 4] == 128 })
    }

    private func printCropDiagnostics(_ data: Data, fixture: String) throws {
        let oriented = try XCTUnwrap(CIImage(data: data, options: [.applyOrientationProperty: true]))
        let image = oriented.transformed(by: CGAffineTransform(translationX: -oriented.extent.minX,
                                                                 y: -oriented.extent.minY))
        func gray(_ image: CIImage) throws -> SketchImageProcessor.GrayImage {
            let rendered = try XCTUnwrap(CIContext().createCGImage(image, from: image.extent))
            let width = Int(image.extent.width.rounded()), height = Int(image.extent.height.rounded())
            var values = [UInt8](repeating: 0, count: width * height)
            let drawn = values.withUnsafeMutableBytes { pointer -> Bool in
                guard let context = CGContext(data: pointer.baseAddress, width: width, height: height,
                                              bitsPerComponent: 8, bytesPerRow: width,
                                              space: CGColorSpaceCreateDeviceGray(),
                                              bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return false }
                context.draw(rendered, in: CGRect(x: 0, y: 0, width: width, height: height))
                return true
            }
            XCTAssertTrue(drawn)
            return (values, width, height)
        }
        func printInk(_ image: CIImage, label: String) throws {
            let processed = SketchImageProcessor.normalizedIllumination(try gray(image))
            let threshold = SketchImageProcessor.inkThreshold(values: processed.values)
            let bounds = threshold.flatMap {
                SketchImageProcessor.inkBox(values: processed.values, width: processed.width,
                                            height: processed.height, threshold: $0)
            }
            print("SKETCH-CROP \(fixture) \(label): extent=\(image.extent) threshold=\(String(describing: threshold)) bounds=\(String(describing: bounds))")
        }
        let fullGray = try gray(image)
        try printInk(image, label: "full")
        let request = VNDetectRectanglesRequest()
        request.minimumConfidence = 0.6
        request.minimumSize = 0.3
        request.minimumAspectRatio = 0.3
        request.maximumAspectRatio = 1.0
        request.quadratureTolerance = 25
        request.maximumObservations = 8
        try VNImageRequestHandler(ciImage: image).perform([request])
        var firstAccepted = true
        for candidate in (request.results ?? []).sorted(by: { $0.confidence > $1.confidence }) {
            let normalized = [candidate.topLeft, candidate.topRight, candidate.bottomRight, candidate.bottomLeft]
            let corners = normalized.map {
                CGPoint(x: $0.x * CGFloat(fullGray.width), y: (1 - $0.y) * CGFloat(fullGray.height))
            }
            let accepted = SketchImageProcessor.looksLikePage(gray: fullGray, corners: corners)
            print("SKETCH-CROP \(fixture) confidence=\(candidate.confidence) corners=\(corners) looksLikePage=\(accepted)")
            if accepted && firstAccepted {
                firstAccepted = false
                let filter = CIFilter.perspectiveCorrection()
                filter.inputImage = image
                let points = normalized.map {
                    CGPoint(x: $0.x * image.extent.width, y: $0.y * image.extent.height)
                }
                filter.topLeft = points[0]
                filter.topRight = points[1]
                filter.bottomRight = points[2]
                filter.bottomLeft = points[3]
                if let corrected = filter.outputImage {
                    try printInk(corrected, label: "first accepted crop")
                }
            }
        }
    }

    func testPageBoundaryRecognizedAgainstDarkerBackground() {
        let width = 200, height = 160
        var values = [UInt8](repeating: 70, count: width * height)
        for y in 30..<130 { for x in 40..<160 { values[y * width + x] = 220 } }
        XCTAssertTrue(SketchImageProcessor.looksLikePage(gray: (values, width, height), corners: candidateCorners))
    }

    func testDarkerPageBoundaryRecognizedAgainstLighterBackground() {
        let width = 200, height = 160
        var values = [UInt8](repeating: 230, count: width * height)
        for y in 30..<130 { for x in 40..<160 { values[y * width + x] = 150 } }
        XCTAssertTrue(SketchImageProcessor.looksLikePage(gray: (values, width, height), corners: candidateCorners))
    }

    func testTightlyFramedPageRecognizedAtImageEdges() {
        let width = 200, height = 160
        var values = [UInt8](repeating: 70, count: width * height)
        for y in 0..<130 { for x in 0..<194 { values[y * width + x] = 220 } }
        let corners = [CGPoint(x: 0, y: 0), CGPoint(x: 194, y: 0),
                       CGPoint(x: 194, y: 130), CGPoint(x: 0, y: 130)]
        XCTAssertTrue(SketchImageProcessor.looksLikePage(gray: (values, width, height), corners: corners))
    }

    func testThinHorizontalLineSurvivesFraming() throws {
        let data = try png(paper: 240, ink: [(49...49, 50...949, 0)], width: 1000, height: 100)
        let output = try SketchImageProcessor.process(data)
        let pixels = try XCTUnwrap(output.dataProvider?.data) as Data
        let middle = (output.height / 2) * output.bytesPerRow
        XCTAssertEqual(pixels[middle + (output.width / 2) * 4], 0)
        XCTAssertGreaterThan((0..<output.width).filter { pixels[middle + $0 * 4] == 0 }.count, 400)
        XCTAssertEqual(pixels[0], 128)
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
