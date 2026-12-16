import CoreImage
import XCTest
@testable import LidarScanner

final class TextOverlayTests: XCTestCase {
    /// Alpha bytes of the rendered overlay, row-major from the top row.
    private func alpha(of image: CIImage) throws -> [UInt8] {
        let width = Int(image.extent.width), height = Int(image.extent.height)
        let rendered = try XCTUnwrap(CIContext().createCGImage(image, from: image.extent))
        var rgba = [UInt8](repeating: 0, count: width * height * 4)
        rgba.withUnsafeMutableBytes { pointer in
            let context = CGContext(data: pointer.baseAddress, width: width, height: height, bitsPerComponent: 8,
                                    bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
                                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            context.draw(rendered, in: CGRect(x: 0, y: 0, width: width, height: height))
        }
        return stride(from: 3, to: rgba.count, by: 4).map { rgba[$0] }
    }

    func testSafeAreaKeepsPortraitClearOfPlatformUI() {
        let size = CGSize(width: 1080, height: 1920)
        let safe = TextOverlay.safeArea(for: size)
        // Documented in top-left image coordinates: 10% top inset, 20% bottom inset.
        XCTAssertEqual(safe, CGRect(x: 0, y: 192, width: 1080, height: 1344))
        // CGContext draws from the bottom left, so the same region starts at 384 there.
        let inContext = CGRect(x: safe.minX, y: size.height - safe.maxY, width: safe.width, height: safe.height)
        XCTAssertEqual(inContext, CGRect(x: 0, y: 384, width: 1080, height: 1344))
    }

    func testSafeAreaUsesFivePercentMarginsForOtherAspects() {
        XCTAssertEqual(TextOverlay.safeArea(for: CGSize(width: 1920, height: 1080)),
                       CGRect(x: 96, y: 54, width: 1728, height: 972))
    }

    func testFontSizeFittingShrinksLongTextAndNeverExceedsMaximum() {
        let maximum: CGFloat = 100
        let short = TextOverlay.fontSizeFitting("Hi", in: 300, maximum: maximum)
        let long = TextOverlay.fontSizeFitting(String(repeating: "Long title ", count: 20), in: 300, maximum: maximum)
        XCTAssertLessThanOrEqual(short, maximum)
        XCTAssertLessThanOrEqual(long, maximum)
        XCTAssertLessThan(long, short)
        XCTAssertGreaterThan(TextOverlay.fontSizeFitting("掃描", in: 300, maximum: maximum), 0)
    }

    func testRenderDrawsCJKTitle() throws {
        let size = CGSize(width: 540, height: 960)
        let image = TextOverlay.render(title: "掃描", subtitle: "測試字幕", position: .top,
                                      watermark: true, size: size)
        XCTAssertEqual(image.extent, CGRect(origin: .zero, size: size))
        let alpha = try alpha(of: image)
        XCTAssertGreaterThan(alpha.reduce(0) { $0 + Int($1) }, 0)
    }

    func testWatermarkAddsPixelsAndEmptyOverlayIsTransparent() throws {
        let size = CGSize(width: 540, height: 960)
        let off = TextOverlay.render(title: "", subtitle: nil, position: .bottom, watermark: false, size: size)
        let on = TextOverlay.render(title: "", subtitle: nil, position: .bottom, watermark: true, size: size)
        XCTAssertEqual(off.extent, CGRect(origin: .zero, size: size))
        let offAlpha = try alpha(of: off)
        let onAlpha = try alpha(of: on)
        XCTAssertEqual(offAlpha.filter { $0 > 0 }.count, 0)
        XCTAssertGreaterThan(onAlpha.filter { $0 > 0 }.count, offAlpha.filter { $0 > 0 }.count)
    }

    func testTitlePositionMovesAlphaCentroid() throws {
        let size = CGSize(width: 540, height: 960)
        func centroid(_ position: OverlayPosition) throws -> CGFloat {
            let alpha = try alpha(of: TextOverlay.render(title: "Title", subtitle: nil, position: position,
                                                         watermark: false, size: size))
            let width = Int(size.width)
            var total = 0.0, weighted = 0.0
            for (index, value) in alpha.enumerated() where value > 0 {
                total += Double(value)
                weighted += Double(value) * Double(index / width)
            }
            return weighted / total
        }
        XCTAssertLessThan(try centroid(.top), size.height / 2)
        XCTAssertGreaterThan(try centroid(.bottom), size.height / 2)
    }
}
