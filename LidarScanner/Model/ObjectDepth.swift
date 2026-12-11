import Foundation

enum CameraImageRotation {
    case up, right, down, left

    // Vision's boxes are lower-left normalized in the rotated image. Scene depth is
    // registered to the original camera image, with rows starting at the top.
    func sensorBox(for box: CGRect) -> CGRect {
        guard box.origin.x.isFinite, box.origin.y.isFinite,
              box.size.width.isFinite, box.size.height.isFinite,
              box.size.width > 0, box.size.height > 0 else { return .null }
        let x = box.minX, y = box.minY, w = box.width, h = box.height
        let sensorBox: CGRect
        switch self {
        case .up: sensorBox = CGRect(x: x, y: 1 - box.maxY, width: w, height: h)
        case .right: sensorBox = CGRect(x: 1 - box.maxY, y: 1 - box.maxX, width: h, height: w)
        case .down: sensorBox = CGRect(x: 1 - box.maxX, y: y, width: w, height: h)
        case .left: sensorBox = CGRect(x: y, y: x, width: h, height: w)
        }
        return sensorBox.intersection(ObjectDepth.imageBounds)
    }
}

struct ObjectDepth {
    struct Sample: Sendable {
        let position: CGPoint
        let metres: Float
    }

    static let imageBounds = CGRect(x: 0, y: 0, width: 1, height: 1)

    let width: Int
    let height: Int
    let depth: [Float]
    let confidence: [UInt8]?

    func medianMetres(in sensorBox: CGRect, minimumConfidence: UInt8) -> Float? {
        guard hasDepth, let confidence, confidence.count == depth.count else { return nil }
        let box = sensorBox.intersection(Self.imageBounds)
        guard !box.isEmpty else { return nil }
        let columns = sampledIndices(from: box.minX, through: box.maxX, count: width)
        let rows = sampledIndices(from: box.minY, through: box.maxY, count: height)
        var values: [Float] = []
        for y in rows {
            for x in columns {
                let index = y * width + x
                if confidence[index] >= minimumConfidence, let value = validDepth(at: index) {
                    values.append(value)
                }
            }
        }
        guard !values.isEmpty else { return nil }
        values.sort()
        let middle = values.count / 2
        let upper = values[middle]
        if values.count.isMultiple(of: 2) {
            let lower = values[middle - 1]
            return lower + (upper - lower) / 2
        }
        return upper
    }

    func samples(every step: Int) -> [Sample] {
        guard hasDepth, step > 0 else { return [] }
        var samples: [Sample] = []
        for y in stride(from: step / 2, to: height, by: step) {
            for x in stride(from: step / 2, to: width, by: step) {
                if let value = validDepth(at: y * width + x) {
                    samples.append(Sample(
                        position: CGPoint(x: (CGFloat(x) + 0.5) / CGFloat(width),
                                          y: (CGFloat(y) + 0.5) / CGFloat(height)),
                        metres: value
                    ))
                }
            }
        }
        return samples
    }

    private var hasDepth: Bool {
        let count = width.multipliedReportingOverflow(by: height)
        return width > 0 && height > 0 && !count.overflow && count.partialValue == depth.count
    }

    private func validDepth(at index: Int) -> Float? {
        let value = depth[index]
        return value.isFinite && value > 0 ? value : nil
    }

    // Only include depth pixel centers inside the box, not pixels it merely touches.
    private func sampledIndices(from min: CGFloat, through max: CGFloat, count: Int) -> Range<Int> {
        let start = Swift.max(0, Int(ceil(min * CGFloat(count) - 0.5)))
        let end = Swift.min(count, Int(floor(max * CGFloat(count) - 0.5)) + 1)
        return start..<Swift.max(start, end)
    }
}
