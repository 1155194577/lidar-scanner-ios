import Foundation

struct ScanPoint: Equatable, Sendable {
    let position: SIMD3<Float>
    var color: SIMD3<UInt8> = [166, 166, 166]
    var classification: UInt8 = 0

    static func zUp(_ p: SIMD3<Float>) -> SIMD3<Float> {
        [p.x, -p.z, p.y]
    }
}

enum PointCloudFormat: String, CaseIterable, Sendable {
    case plyBinary, plyASCII, las, e57

    var title: String {
        switch self {
        case .plyBinary: return "PLY (Binary)"
        case .plyASCII: return "PLY (ASCII)"
        default: return rawValue.uppercased()
        }
    }

    var fileExtension: String {
        switch self {
        case .plyBinary, .plyASCII: return "ply"
        default: return rawValue
        }
    }
}

enum PointCloudWriter {
    static func captureURL(for scanURL: URL, fileManager: FileManager = .default) -> URL? {
        guard let attributes = try? fileManager.attributesOfItem(atPath: scanURL.path),
              let inode = (attributes[.systemFileNumber] as? NSNumber)?.uint64Value,
              let modified = attributes[.modificationDate] as? Date else { return nil }
        // The inode survives a rename; the timestamps distinguish replaced or rewritten files.
        let created = attributes[.creationDate] as? Date
        let creationBits = created?.timeIntervalSinceReferenceDate.bitPattern ?? 0
        let modificationBits = modified.timeIntervalSinceReferenceDate.bitPattern
        let key = [inode, creationBits, modificationBits].map { String($0, radix: 16) }.joined(separator: "-")
        return scanURL.deletingLastPathComponent().appendingPathComponent(".capture-\(key).lidarpoints")
    }

    enum ExportError: LocalizedError {
        case noPoints, invalidCoordinates, lasRange, invalidSidecar

        var errorDescription: String? {
            switch self {
            case .noPoints: return "This scan does not contain any points to export."
            case .invalidCoordinates: return "This scan contains invalid point coordinates."
            case .lasRange: return "This scan is too large for millimeter-precision LAS coordinates."
            case .invalidSidecar: return "The saved LiDAR points could not be read."
            }
        }
    }

    static func write(_ points: [ScanPoint], format: PointCloudFormat, to url: URL) throws {
        let bounds = try bounds(of: points)
        try Data().write(to: url)
        do {
            let file = try FileHandle(forWritingTo: url)
            do {
                switch format {
                case .las: try writeLAS(points, bounds: bounds, to: file)
                case .e57: try writeE57(points, bounds: bounds, to: file)
                case .plyASCII, .plyBinary: try writePLY(points, ascii: format == .plyASCII, to: file)
                }
            } catch {
                try? file.close()
                throw error
            }
            try file.close()
        } catch {
            try? FileManager.default.removeItem(at: url)
            throw error
        }
    }

    static func writeCapture(_ points: [ScanPoint], to url: URL) throws {
        guard !points.isEmpty else { return }
        var data = Data("LSP1".utf8)
        data.reserveCapacity(4 + points.count * 16)
        for (index, point) in points.enumerated() {
            if index.isMultiple(of: 4096) { try Task.checkCancellation() }
            data.appendPosition(point.position)
            data.append(contentsOf: [point.color.x, point.color.y, point.color.z, point.classification])
        }
        try data.write(to: url, options: .atomic)
    }

    static func readCapture(at url: URL) throws -> [ScanPoint] {
        let data = try Data(contentsOf: url, options: .mappedIfSafe)
        guard data.starts(with: "LSP1".utf8), (data.count - 4).isMultiple(of: 16) else {
            throw ExportError.invalidSidecar
        }
        return try data.withUnsafeBytes { bytes in
            try stride(from: 4, to: bytes.count, by: 16).map { offset in
                if (offset - 4).isMultiple(of: 65_536) { try Task.checkCancellation() }
                func component(_ index: Int) -> Float {
                    Float(bitPattern: UInt32(littleEndian: bytes.loadUnaligned(fromByteOffset: offset + index, as: UInt32.self)))
                }
                return ScanPoint(position: [component(0), component(4), component(8)],
                                 color: [bytes[offset + 12], bytes[offset + 13], bytes[offset + 14]],
                                 classification: bytes[offset + 15])
            }
        }
    }

    struct Bounds {
        var min: SIMD3<Float>
        var max: SIMD3<Float>
    }

    private static func bounds(of points: [ScanPoint]) throws -> Bounds {
        guard let first = points.first else { throw ExportError.noPoints }
        var bounds = Bounds(min: first.position, max: first.position)
        for (index, point) in points.enumerated() {
            if index.isMultiple(of: 4096) { try Task.checkCancellation() }
            for axis in 0..<3 {
                let value = point.position[axis]
                guard value.isFinite else { throw ExportError.invalidCoordinates }
                bounds.min[axis] = min(bounds.min[axis], value)
                bounds.max[axis] = max(bounds.max[axis], value)
            }
        }
        return bounds
    }

    private static func writePLY(_ points: [ScanPoint], ascii: Bool, to file: FileHandle) throws {
        let encoding = ascii ? "ascii" : "binary_little_endian"
        var buffer = Data("""
            ply
            format \(encoding) 1.0
            comment Coordinates in meters, Z up
            comment ARKit classification: 0 unknown, 1 wall, 2 floor, 3 ceiling, 4 table, 5 seat, 6 window, 7 door
            element vertex \(points.count)
            property float x
            property float y
            property float z
            property uchar red
            property uchar green
            property uchar blue
            property uchar classification
            end_header

            """.utf8)

        for point in points {
            let p = point.position
            let c = point.color
            if ascii {
                buffer.append(contentsOf: "\(p.x) \(p.y) \(p.z) \(c.x) \(c.y) \(c.z) \(point.classification)\n".utf8)
            } else {
                buffer.appendPosition(p)
                buffer.append(contentsOf: [c.x, c.y, c.z, point.classification])
            }
            try flush(&buffer, to: file)
        }
        try flush(&buffer, to: file, final: true)
    }

    private static func writeLAS(_ points: [ScanPoint], bounds: Bounds, to file: FileHandle) throws {
        let scale = 0.001
        let wkt = Data("""
            LOCAL_CS["Scanner local coordinates",LOCAL_DATUM["Scanner origin",0],UNIT["metre",1],AXIS["X",EAST],AXIS["Y",NORTH],AXIS["Z",UP]]
            """.utf8) + Data([0])
        let offsets = (0..<3).map { (Double(bounds.min[$0]) + Double(bounds.max[$0])) / 2 }
        func quantized(_ value: Float, _ axis: Int) throws -> Int32 {
            guard let result = Int32(exactly: ((Double(value) - offsets[axis]) / scale).rounded()) else {
                throw ExportError.lasRange
            }
            return result
        }

        var buffer = Data("LASF".utf8)
        buffer.appendLE(UInt16(0)) // File source ID
        buffer.appendLE(UInt16(16)) // WKT coordinate reference system
        buffer.append(Data(count: 16)) // Project ID
        buffer.append(contentsOf: [1, 4])
        for label in ["OTHER", "LiDAR Scanner"] {
            buffer.append(contentsOf: label.utf8)
            buffer.append(Data(count: 32 - label.utf8.count))
        }
        buffer.appendLE(UInt16(0)) // File creation day (unspecified)
        buffer.appendLE(UInt16(0)) // File creation year (unspecified)
        buffer.appendLE(UInt16(375))
        buffer.appendLE(UInt32(375 + 54 + wkt.count))
        buffer.appendLE(UInt32(1))
        buffer.append(7) // LAS 1.4 point format 7 (RGB)
        buffer.appendLE(UInt16(36))
        buffer.append(Data(count: 24)) // Legacy point counts are zero for format 7.
        for _ in 0..<3 { buffer.appendLE(scale.bitPattern) }
        for offset in offsets { buffer.appendLE(offset.bitPattern) }
        for axis in 0..<3 {
            for value in [bounds.max[axis], bounds.min[axis]] {
                let stored = try Double(quantized(value, axis)) * scale + offsets[axis]
                buffer.appendLE(stored.bitPattern)
            }
        }
        buffer.append(Data(count: 20)) // Waveform and EVLR offsets and EVLR count
        buffer.appendLE(UInt64(points.count))
        buffer.appendLE(UInt64(points.count)) // All points are single returns.
        buffer.append(Data(count: 14 * 8))

        buffer.appendLE(UInt16(0)) // VLR reserved
        buffer.append(contentsOf: "LASF_Projection".utf8)
        buffer.append(0)
        buffer.appendLE(UInt16(2112)) // OGC Coordinate System WKT
        buffer.appendLE(UInt16(wkt.count))
        buffer.append(Data(count: 32)) // VLR description
        buffer.append(wkt)

        for point in points {
            for axis in 0..<3 { buffer.appendLE(try quantized(point.position[axis], axis)) }
            buffer.appendLE(UInt16(0)) // No intensity measurement.
            buffer.append(contentsOf: [0x11, 0, lasClassification(point.classification), 0])
            buffer.append(Data(count: 12)) // Scan angle, source ID and GPS time.
            for channel in [point.color.x, point.color.y, point.color.z] {
                buffer.appendLE(UInt16(channel) * 257)
            }
            try flush(&buffer, to: file)
        }
        try flush(&buffer, to: file, final: true)
    }

    // LAS reserves classes 64...255 for user-defined classifications.
    private static func lasClassification(_ surface: UInt8) -> UInt8 {
        (1...7).contains(surface) ? 63 + surface : 0
    }

    private static func flush(_ buffer: inout Data, to file: FileHandle, final: Bool = false) throws {
        guard final || buffer.count >= 65_536 else { return }
        try Task.checkCancellation()
        try file.write(contentsOf: buffer)
        buffer.removeAll(keepingCapacity: true)
    }
}

extension Data {
    fileprivate mutating func appendPosition(_ p: SIMD3<Float>) {
        appendLE(p.x.bitPattern)
        appendLE(p.y.bitPattern)
        appendLE(p.z.bitPattern)
    }

    mutating func appendLE<T: FixedWidthInteger>(_ value: T) {
        Swift.withUnsafeBytes(of: value.littleEndian) { append(contentsOf: $0) }
    }
}
