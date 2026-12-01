import CoreImage
import CoreImage.CIFilterBuiltins
import Foundation
import UIKit
import Vision

/// Turns a photo of a drawing on paper into a TripoSR input image: the ink becomes the object,
/// framed like `OnDeviceTripoSR.preprocess` produces (centred at 85 % of a 512 x 512 frame, on 50 % grey).
enum SketchImageProcessor {
    enum Failure: LocalizedError {
        case unreadablePhoto, noDrawing

        var errorDescription: String? {
            switch self {
            case .unreadablePhoto: return "This image could not be read."
            case .noDrawing: return "No drawing found. Use dark lines on plain paper and fill the frame with the page."
            }
        }
    }

    static func process(_ photo: Data) throws -> CGImage {
        guard let oriented = CIImage(data: photo, options: [.applyOrientationProperty: true]) else {
            throw Failure.unreadablePhoto
        }
        return try process(oriented)
    }

    static func process(_ photo: UIImage) throws -> CGImage {
        guard let image = photo.cgImage else { throw Failure.unreadablePhoto }
        let exif: Int32
        switch photo.imageOrientation {
        case .up: exif = 1
        case .upMirrored: exif = 2
        case .down: exif = 3
        case .downMirrored: exif = 4
        case .leftMirrored: exif = 5
        case .right: exif = 6
        case .rightMirrored: exif = 7
        case .left: exif = 8
        @unknown default: exif = 1
        }
        return try process(CIImage(cgImage: image).oriented(forExifOrientation: exif))
    }

    private static func process(_ oriented: CIImage) throws -> CGImage {
        var page = oriented.transformed(by: CGAffineTransform(translationX: -oriented.extent.minX, y: -oriented.extent.minY))
        if let straightened = straightened(page) {
            page = straightened.transformed(by: CGAffineTransform(translationX: -straightened.extent.minX, y: -straightened.extent.minY))
        }
        let gray = try grayscale(page)
        let threshold = otsuThreshold(values: gray.values)
        guard let inkBox = inkBox(values: gray.values, width: gray.width, height: gray.height, threshold: threshold) else {
            throw Failure.noDrawing
        }
        return framed(gray: gray, inkBox: inkBox, threshold: threshold)
    }

    /// Looks for the page in the photo and perspective-corrects to it; returns nil when no clear rectangle is found.
    private static func straightened(_ image: CIImage) -> CIImage? {
        let handler = VNImageRequestHandler(ciImage: image)
        let request = VNDetectRectanglesRequest()
        request.minimumConfidence = 0.6
        request.minimumSize = 0.3
        request.minimumAspectRatio = 0.3
        request.maximumAspectRatio = 1.0
        request.quadratureTolerance = 25
        try? handler.perform([request])
        guard let rectangle = (request.results ?? []).max(by: { $0.confidence < $1.confidence }) else { return nil }

        let extent = image.extent
        func absolute(_ normalized: CGPoint) -> CGPoint {
            CGPoint(x: extent.minX + normalized.x * extent.width, y: extent.minY + normalized.y * extent.height)
        }
        let correction = CIFilter.perspectiveCorrection()
        correction.inputImage = image
        correction.topLeft = absolute(rectangle.topLeft)
        correction.topRight = absolute(rectangle.topRight)
        correction.bottomLeft = absolute(rectangle.bottomLeft)
        correction.bottomRight = absolute(rectangle.bottomRight)
        return correction.outputImage
    }

    /// 8-bit grayscale pixels, row-major with row 0 at the top, downscaled so the longest side is at most 1024.
    static func grayscale(_ image: CIImage) throws -> (values: [UInt8], width: Int, height: Int) {
        let extent = image.extent
        guard extent.width >= 1, extent.height >= 1 else { throw Failure.unreadablePhoto }
        guard let rendered = CIContext(options: nil).createCGImage(image, from: extent) else {
            throw Failure.unreadablePhoto
        }
        let longest = max(extent.width, extent.height)
        let scale = longest > 1024 ? CGFloat(1024) / longest : 1
        let width = max(1, Int((extent.width * scale).rounded()))
        let height = max(1, Int((extent.height * scale).rounded()))
        var values = [UInt8](repeating: 0, count: width * height)
        let drawn = values.withUnsafeMutableBytes { pointer -> Bool in
            guard let context = CGContext(data: pointer.baseAddress, width: width, height: height,
                                          bitsPerComponent: 8, bytesPerRow: width,
                                          space: CGColorSpaceCreateDeviceGray(),
                                          bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return false }
            context.draw(rendered, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard drawn else { throw Failure.unreadablePhoto }
        return (values, width, height)
    }

    /// Otsu's method: the threshold that minimises within-class variance; ink is at or below it.
    static func otsuThreshold(values: [UInt8]) -> UInt8 {
        var histogram = [Int](repeating: 0, count: 256)
        for value in values { histogram[Int(value)] += 1 }
        let total = values.count
        guard total > 0 else { return 128 }

        var sum: Int = 0
        for level in 0..<256 { sum += level * histogram[level] }
        var backgroundCount = 0, backgroundSum = 0
        var best = 0.0, threshold = 128
        for level in 0..<256 {
            backgroundCount += histogram[level]
            guard backgroundCount > 0, backgroundCount < total else { continue }
            backgroundSum += level * histogram[level]
            let foregroundCount = total - backgroundCount
            let foregroundSum = sum - backgroundSum
            let between = Double(backgroundSum) / Double(backgroundCount) - Double(foregroundSum) / Double(foregroundCount)
            let variance = Double(backgroundCount) * Double(foregroundCount) * between * between
            if variance > best {
                best = variance
                threshold = level
            }
        }
        return UInt8(threshold)
    }

    /// Bounding box of ink (values at or below `threshold`), in pixel coordinates with origin top left.
    static func inkBox(values: [UInt8], width: Int, height: Int, threshold: UInt8) -> CGRect? {
        guard width > 0, height > 0, values.count == width * height,
              values.contains(where: { $0 > threshold }) else { return nil }
        var minX = width, minY = height, maxX = -1, maxY = -1
        for y in 0..<height {
            let row = y * width
            for x in 0..<width where values[row + x] <= threshold {
                minX = min(minX, x); maxX = max(maxX, x)
                minY = min(minY, y); maxY = max(maxY, y)
            }
        }
        guard maxX >= minX, maxY >= minY else { return nil }
        return CGRect(x: minX, y: minY, width: maxX - minX + 1, height: maxY - minY + 1)
    }

    /// Renders the binarized drawing framed like the TripoSR input: the ink bounding box centred
    /// at `OnDeviceTripoSR.foregroundRatio` of the frame, ink black, paper replaced by 50 % grey.
    private static func framed(gray: (values: [UInt8], width: Int, height: Int), inkBox: CGRect, threshold: UInt8) -> CGImage {
        let size = OnDeviceTripoSR.imageSize
        var rgba = framedPixels(gray: gray, inkBox: inkBox, threshold: threshold)
        return rgba.withUnsafeMutableBytes { pointer -> CGImage in
            let context = CGContext(data: pointer.baseAddress, width: size, height: size,
                                    bitsPerComponent: 8, bytesPerRow: size * 4,
                                    space: CGColorSpaceCreateDeviceRGB(),
                                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            return context.makeImage()!
        }
    }

    private static func framedPixels(gray: (values: [UInt8], width: Int, height: Int), inkBox: CGRect, threshold: UInt8) -> [UInt8] {
        let size = OnDeviceTripoSR.imageSize
        let ratio = OnDeviceTripoSR.foregroundRatio
        let source = CGRect(x: 0, y: 0, width: gray.width, height: gray.height)
        let side = max(inkBox.width, inkBox.height) / ratio
        let frame = CGRect(x: inkBox.midX - side / 2, y: inkBox.midY - side / 2, width: side, height: side)

        var rgba = [UInt8](repeating: 128, count: size * size * 4)
        for index in stride(from: 3, to: rgba.count, by: 4) { rgba[index] = 255 }
        for y in 0..<size {
            // The buffer is top-row-first, so output row y maps to the y-th row of the frame.
            let sourceY = frame.minY + (CGFloat(y) + 0.5) * frame.height / CGFloat(size)
            guard source.contains(CGPoint(x: frame.midX, y: sourceY)) else { continue }
            let sy = min(gray.height - 1, max(0, Int(sourceY)))
            for x in 0..<size {
                let sourceX = frame.minX + (CGFloat(x) + 0.5) * frame.width / CGFloat(size)
                guard source.contains(CGPoint(x: sourceX, y: sourceY)) else { continue }
                let sx = min(gray.width - 1, max(0, Int(sourceX)))
                if gray.values[sy * gray.width + sx] <= threshold {
                    let offset = (y * size + x) * 4
                    rgba[offset] = 0
                    rgba[offset + 1] = 0
                    rgba[offset + 2] = 0
                }
            }
        }
        return rgba
    }
}
