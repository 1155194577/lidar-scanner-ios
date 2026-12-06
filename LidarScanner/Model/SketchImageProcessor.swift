import CoreImage
import CoreImage.CIFilterBuiltins
import Foundation
import UIKit
import Vision

/// Turns a photo of a drawing on paper into a TripoSR input image: the ink becomes the object,
/// framed like `OnDeviceTripoSR.preprocess` produces (centred at 85 % of a 512 x 512 frame, on 50 % grey).
enum SketchImageProcessor {
    typealias GrayImage = (values: [UInt8], width: Int, height: Int)
    private static let background: UInt8 = 128
    private static let inkContrast = 24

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
        let page = oriented.transformed(by: CGAffineTransform(translationX: -oriented.extent.minX, y: -oriented.extent.minY))
        let grayscalePage = try grayscale(page)
        if let (corrected, polarity) = straightened(page, gray: grayscalePage) {
            let correctedGray = try grayscale(corrected)
            if polarity == .lighter || hasInteriorInk(correctedGray) {
                if let output = try framedDrawing(correctedGray, source: corrected) { return output }
            }
            if polarity == .lighter { throw Failure.noDrawing }
        }
        guard let output = try framedDrawing(grayscalePage, source: page) else { throw Failure.noDrawing }
        return output
    }

    private static func framedDrawing(_ grayscalePage: GrayImage, source: CIImage) throws -> CGImage? {
        let gray = normalizedIllumination(grayscalePage)
        guard let threshold = inkThreshold(values: gray.values),
              let inkBox = inkBox(values: gray.values, width: gray.width, height: gray.height, threshold: threshold) else {
            return nil
        }
        return framed(gray: gray, rgb: try rgbaPixels(source, width: gray.width, height: gray.height),
                      inkBox: inkBox, threshold: threshold)
    }

    // On a darker candidate, ink along its resampled perimeter alone can be the outline of a filled shape.
    static func hasInteriorInk(_ gray: GrayImage) -> Bool {
        let margin = max(2, min(gray.width, gray.height) / 50)
        let width = gray.width - 2 * margin, height = gray.height - 2 * margin
        guard width > 0, height > 0 else { return false }
        var interior = [UInt8]()
        interior.reserveCapacity(width * height)
        for y in margin..<(gray.height - margin) {
            let start = y * gray.width + margin
            interior.append(contentsOf: gray.values[start..<(start + width)])
        }
        return inkThreshold(values: normalizedIllumination((interior, width, height)).values) != nil
    }

    private enum PagePolarity { case lighter, darker }

    /// Looks for the page in the photo and perspective-corrects to it; returns nil when no clear rectangle is found.
    private static func straightened(_ image: CIImage, gray: GrayImage) -> (CIImage, PagePolarity)? {
        let handler = VNImageRequestHandler(ciImage: image)
        let request = VNDetectRectanglesRequest()
        request.minimumConfidence = 0.6
        request.minimumSize = 0.3
        request.minimumAspectRatio = 0.3
        request.maximumAspectRatio = 1.0
        request.quadratureTolerance = 25
        request.maximumObservations = 8
        try? handler.perform([request])
        let candidates = (request.results ?? []).sorted { $0.confidence > $1.confidence }
        let supported = candidates.lazy.compactMap { candidate -> (VNRectangleObservation, PagePolarity)? in
            let corners = [candidate.topLeft, candidate.topRight, candidate.bottomRight, candidate.bottomLeft].map {
                CGPoint(x: $0.x * CGFloat(gray.width), y: (1 - $0.y) * CGFloat(gray.height))
            }
            guard let polarity = pagePolarity(gray: gray, corners: corners) else { return nil }
            return (candidate, polarity)
        }
        guard let (rectangle, polarity) = supported.first else { return nil }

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
        guard let output = correction.outputImage else { return nil }
        return (output, polarity)
    }

    /// Samples both sides of each edge beyond the contour so an ink outline on paper isn't cropped as a page.
    static func looksLikePage(gray: GrayImage, corners: [CGPoint]) -> Bool {
        pagePolarity(gray: gray, corners: corners) != nil
    }

    private static func pagePolarity(gray: GrayImage, corners: [CGPoint]) -> PagePolarity? {
        guard corners.count == 4 else { return nil }
        let center = CGPoint(x: corners.map(\.x).reduce(0, +) / 4, y: corners.map(\.y).reduce(0, +) / 4)
        let edges = zip(corners, Array(corners.dropFirst()) + [corners[0]])
        let lengths = edges.map { hypot($1.x - $0.x, $1.y - $0.y) }
        guard let shortest = lengths.min(), shortest >= 12 else { return nil }
        let distance = max(3, shortest * 0.04)

        func sample(x: CGFloat, y: CGFloat) -> Int? {
            guard x >= 0, x < CGFloat(gray.width), y >= 0, y < CGFloat(gray.height) else { return nil }
            return Int(gray.values[Int(y) * gray.width + Int(x)])
        }

        var lighterEdges = 0, darkerEdges = 0, borderEdges = 0
        for ((a, b), length) in zip(edges, lengths) {
            let dx = b.x - a.x, dy = b.y - a.y
            let inward: CGFloat = (-dy * (center.x - a.x) + dx * (center.y - a.y)) > 0 ? 1 : -1
            let offsetX = -inward * dy / length * distance, offsetY = inward * dx / length * distance
            var brighterInside = 0, darkerInside = 0, againstBorder = 0
            for index in 1...7 {
                let t = CGFloat(index) / 8
                let x = a.x + dx * t, y = a.y + dy * t
                guard let inside = sample(x: x + offsetX, y: y + offsetY),
                      let fartherInside = sample(x: x + 2 * offsetX, y: y + 2 * offsetY) else { continue }
                guard let outside = sample(x: x - offsetX, y: y - offsetY) else {
                    againstBorder += 1
                    continue
                }
                let fartherOutside = sample(x: x - 2 * offsetX, y: y - 2 * offsetY)
                if min(inside, fartherInside) - max(outside, fartherOutside ?? outside) >= 24 {
                    brighterInside += 1
                } else if min(outside, fartherOutside ?? outside) - max(inside, fartherInside) >= 24 {
                    darkerInside += 1
                } else if fartherOutside == nil {
                    againstBorder += 1
                }
            }
            if brighterInside > darkerInside, brighterInside + againstBorder >= 5 {
                lighterEdges += 1
            } else if darkerInside > brighterInside, darkerInside + againstBorder >= 5 {
                darkerEdges += 1
            } else if againstBorder >= 5 {
                borderEdges += 1
            }
        }
        // Image borders do not supply polarity; some measured contrast must still agree.
        if lighterEdges > darkerEdges, lighterEdges + borderEdges >= 3 { return .lighter }
        if darkerEdges > lighterEdges, darkerEdges + borderEdges >= 3 { return .darker }
        return nil
    }

    /// 8-bit grayscale pixels, row-major with row 0 at the top, downscaled so the longest side is at most 1024.
    private static func grayscale(_ image: CIImage) throws -> GrayImage {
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

    static func normalizedIllumination(_ gray: GrayImage) -> GrayImage {
        let radius = max(24, max(gray.width, gray.height) / 12)
        // Closing fills dark strokes without averaging across a sharp shadow boundary.
        let horizontalMax = localExtrema(gray.values, lineCount: gray.height, length: gray.width,
                                         stride: 1, lineStep: gray.width, radius: radius, prefer: >=)
        let localMax = localExtrema(horizontalMax, lineCount: gray.width, length: gray.height,
                                    stride: gray.width, lineStep: 1, radius: radius, prefer: >=)
        let horizontalMin = localExtrema(localMax, lineCount: gray.height, length: gray.width,
                                         stride: 1, lineStep: gray.width, radius: radius, prefer: <=)
        let paper = localExtrema(horizontalMin, lineCount: gray.width, length: gray.height,
                                 stride: gray.width, lineStep: 1, radius: radius, prefer: <=)
        let brightPaper = brightPaperLevel(paper)
        let darkCutoff = UInt8(Int(brightPaper) * 2 / 3)
        let edgeShadows = darkPaperConnectedToBorder(paper, width: gray.width, height: gray.height, cutoff: darkCutoff)
        let normalized = gray.values.indices.map { index in
            // Dark regions surrounded by brighter paper may be fills too wide for closing.
            let level = paper[index] < darkCutoff && !edgeShadows[index] ? brightPaper : paper[index]
            return UInt8(clamping: Int(gray.values[index]) * 255 / max(1, Int(level)))
        }
        return (normalized, gray.width, gray.height)
    }

    private static func brightPaperLevel(_ values: [UInt8]) -> UInt8 {
        var histogram = [Int](repeating: 0, count: 256)
        for value in values { histogram[Int(value)] += 1 }
        let rank = values.count - values.count / 10
        var count = 0
        for level in histogram.indices {
            count += histogram[level]
            if count >= rank { return UInt8(level) }
        }
        return 0
    }

    private static func darkPaperConnectedToBorder(_ paper: [UInt8], width: Int, height: Int, cutoff: UInt8) -> [Bool] {
        var visited = [Bool](repeating: false, count: paper.count)
        var queue = [Int]()
        func enqueue(_ index: Int) {
            guard !visited[index], paper[index] < cutoff else { return }
            visited[index] = true
            queue.append(index)
        }
        for x in 0..<width {
            enqueue(x)
            enqueue((height - 1) * width + x)
        }
        for y in 0..<height {
            enqueue(y * width)
            enqueue((y + 1) * width - 1)
        }
        var next = 0
        while next < queue.count {
            let index = queue[next]
            next += 1
            let x = index % width
            if x > 0 { enqueue(index - 1) }
            if x + 1 < width { enqueue(index + 1) }
            if index >= width { enqueue(index - width) }
            if index + width < paper.count { enqueue(index + width) }
        }
        return visited
    }

    private static func localExtrema(_ input: [UInt8], lineCount: Int, length: Int, stride: Int, lineStep: Int,
                                     radius: Int, prefer: (UInt8, UInt8) -> Bool) -> [UInt8] {
        var output = [UInt8](repeating: 0, count: input.count)
        var queue = [Int](repeating: 0, count: length)
        for line in 0..<lineCount {
            let start = line * lineStep
            var head = 0, tail = 0, next = 0
            for position in 0..<length {
                while head < tail, queue[head] < position - radius { head += 1 }
                let last = min(length - 1, position + radius)
                while next <= last {
                    let value = input[start + next * stride]
                    while head < tail, prefer(value, input[start + queue[tail - 1] * stride]) { tail -= 1 }
                    queue[tail] = next
                    tail += 1
                    next += 1
                }
                output[start + position * stride] = input[start + queue[head] * stride]
            }
        }
        return output
    }

    static func inkThreshold(values: [UInt8]) -> UInt8? {
        let threshold = otsuThreshold(values: values)
        var inkCount = 0, inkTotal = 0, paperTotal = 0
        for value in values {
            if value <= threshold {
                inkCount += 1
                inkTotal += Int(value)
            } else {
                paperTotal += Int(value)
            }
        }
        let paperCount = values.count - inkCount
        guard inkCount > 0, paperCount > 0 else { return nil }
        let contrast = Double(paperTotal) / Double(paperCount) - Double(inkTotal) / Double(inkCount)
        return contrast >= 16 ? threshold : nil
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

    private static func rgbaPixels(_ image: CIImage, width: Int, height: Int) throws -> [UInt8] {
        guard let rendered = CIContext().createCGImage(image, from: image.extent) else {
            throw Failure.unreadablePhoto
        }
        var rgba = [UInt8](repeating: 0, count: width * height * 4)
        let drawn = rgba.withUnsafeMutableBytes { pointer -> Bool in
            guard let context = CGContext(data: pointer.baseAddress, width: width, height: height,
                                          bitsPerComponent: 8, bytesPerRow: width * 4,
                                          space: CGColorSpaceCreateDeviceRGB(),
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            context.draw(rendered, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard drawn else { throw Failure.unreadablePhoto }
        return rgba
    }

    /// Frames detected ink in its original colour and replaces the paper with 50 % grey.
    private static func framed(gray: GrayImage, rgb: [UInt8], inkBox: CGRect, threshold: UInt8) -> CGImage {
        let size = OnDeviceTripoSR.imageSize
        var rgba = framedPixels(gray: gray, rgb: rgb, inkBox: inkBox, threshold: threshold)
        return rgba.withUnsafeMutableBytes { pointer -> CGImage in
            let context = CGContext(data: pointer.baseAddress, width: size, height: size,
                                    bitsPerComponent: 8, bytesPerRow: size * 4,
                                    space: CGColorSpaceCreateDeviceRGB(),
                                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            return context.makeImage()!
        }
    }

    private static func framedPixels(gray: GrayImage, rgb: [UInt8], inkBox: CGRect, threshold: UInt8) -> [UInt8] {
        let size = OnDeviceTripoSR.imageSize
        let ratio = OnDeviceTripoSR.foregroundRatio
        let side = max(inkBox.width, inkBox.height) / ratio
        let step = side / CGFloat(size)

        var rgba = [UInt8](repeating: background, count: size * size * 4)
        for index in stride(from: 3, to: rgba.count, by: 4) { rgba[index] = 255 }
        // Preserve ink if any source pixel in the output pixel's footprint belongs to a stroke.
        func footprints(origin: CGFloat, lower: Int, upper: Int) -> [Range<Int>] {
            (0..<size).map { pixel in
                let first = max(lower, Int(floor(origin + CGFloat(pixel) * step)))
                let end = min(upper, Int(ceil(origin + CGFloat(pixel + 1) * step)))
                return first..<max(first, end)
            }
        }
        let columns = footprints(origin: inkBox.midX - side / 2, lower: Int(inkBox.minX), upper: Int(inkBox.maxX))
        let rows = footprints(origin: inkBox.midY - side / 2, lower: Int(inkBox.minY), upper: Int(inkBox.maxY))
        for y in 0..<size {
            guard !rows[y].isEmpty else { continue }
            for x in 0..<size {
                var ink: Int?
                for sy in rows[y] {
                    for sx in columns[x] {
                        let sample = sy * gray.width + sx
                        if gray.values[sample] <= threshold,
                           ink.map({ gray.values[sample] < gray.values[$0] }) ?? true {
                            ink = sample
                        }
                    }
                }
                if let ink {
                    let offset = (y * size + x) * 4
                    let source = ink * 4
                    let r = Int(rgb[source]), g = Int(rgb[source + 1]), b = Int(rgb[source + 2])
                    let grey = Int(background)
                    if max(abs(r - grey), abs(g - grey), abs(b - grey)) < inkContrast {
                        let scale = Float(grey - inkContrast) / Float(max(r, g, b))
                        for channel in 0..<3 {
                            rgba[offset + channel] = UInt8((Float(rgb[source + channel]) * scale).rounded())
                        }
                    } else {
                        for channel in 0..<3 { rgba[offset + channel] = rgb[source + channel] }
                    }
                }
            }
        }
        return rgba
    }
}
