import Foundation

/// Turns a reconstructed room so it matches the ARKit world frame it was captured in.
///
/// Photogrammetry picks its own axes when it builds a model from a folder of photos, so "up"
/// can come out wrong. The estimated camera positions it reports are matched against the
/// ARKit positions recorded at capture time, and the model is wrapped in a transform that
/// puts gravity back along -Y.
enum SpaceScanUpright {
    typealias Point = SIMD3<Double>

    struct Rotation: Equatable, Sendable {
        /// Row-major 3x3 matrix taking model coordinates to ARKit world coordinates.
        let rows: [Point]

        func apply(_ point: Point) -> Point {
            Point((rows[0] * point).sum(), (rows[1] * point).sum(), (rows[2] * point).sum())
        }
    }

    enum PackageError: Error {
        case notAZipArchive
        case compressedEntry(String)
        case missingRootLayer
    }

    /// Best rotation taking `model` camera positions onto matching `world` camera positions,
    /// or nil when the two sets don't pin the rotation down (too few, collinear or inconsistent).
    static func rotation(fromModel model: [Point], toWorld world: [Point]) -> Rotation? {
        guard model.count == world.count, model.count >= 3 else { return nil }
        let count = Double(model.count)
        let modelCentre = model.reduce(Point.zero, +) / count
        let worldCentre = world.reduce(Point.zero, +) / count
        let m = model.map { $0 - modelCentre }
        let w = world.map { $0 - worldCentre }
        let modelSpread = m.reduce(0) { $0 + length2($1) }
        let worldSpread = w.reduce(0) { $0 + length2($1) }
        guard modelSpread > 1e-9, worldSpread / count > 0.01 else { return nil }

        var s = [[Double]](repeating: [0, 0, 0], count: 3)
        for (a, b) in zip(m, w) {
            for row in 0..<3 { for col in 0..<3 { s[row][col] += a[row] * b[col] } }
        }
        let n: [[Double]] = [
            [s[0][0] + s[1][1] + s[2][2], s[1][2] - s[2][1], s[2][0] - s[0][2], s[0][1] - s[1][0]],
            [s[1][2] - s[2][1], s[0][0] - s[1][1] - s[2][2], s[0][1] + s[1][0], s[2][0] + s[0][2]],
            [s[2][0] - s[0][2], s[0][1] + s[1][0], -s[0][0] + s[1][1] - s[2][2], s[1][2] + s[2][1]],
            [s[0][1] - s[1][0], s[2][0] + s[0][2], s[1][2] + s[2][1], -s[0][0] - s[1][1] + s[2][2]],
        ]
        let (values, vectors) = symmetricEigen(n)
        let order = values.indices.sorted { values[$0] > values[$1] }
        let best = values[order[0]]
        let scaleOfFit = zip(m, w).reduce(0) { $0 + ($1.0 * $1.0).sum().squareRoot() * ($1.1 * $1.1).sum().squareRoot() }
        guard best > 0, (best - values[order[1]]) > 0.05 * scaleOfFit else { return nil }

        let q = (0..<4).map { vectors[$0][order[0]] }
        let (qw, qx, qy, qz) = (q[0], q[1], q[2], q[3])
        let rotation = Rotation(rows: [
            Point(1 - 2 * (qy * qy + qz * qz), 2 * (qx * qy - qw * qz), 2 * (qx * qz + qw * qy)),
            Point(2 * (qx * qy + qw * qz), 1 - 2 * (qx * qx + qz * qz), 2 * (qy * qz - qw * qx)),
            Point(2 * (qx * qz - qw * qy), 2 * (qy * qz + qw * qx), 1 - 2 * (qx * qx + qy * qy)),
        ])

        let scale = best / modelSpread
        let residual = zip(m, w).reduce(0) { $0 + length2($1.1 - rotation.apply($1.0) * scale) }
        guard residual < 0.0225 * worldSpread else { return nil }
        return rotation
    }

    /// Writes a copy of the USDZ at `source` whose new root layer applies `rotation` to the original scene.
    static func writeUpright(_ source: URL, rotation: Rotation, to destination: URL) throws {
        let entries = try readStoredEntries(Data(contentsOf: source))
        guard let root = entries.first, root.name.hasSuffix(".usdc") || root.name.hasSuffix(".usda"),
              !root.name.contains("/") else { throw PackageError.missingRootLayer }
        let layer = Entry(name: "Space.usda", data: Data(rootLayer(referencing: root.name, rotation: rotation).utf8))
        try storedArchive([layer] + entries).write(to: destination, options: .atomic)
    }

    static func rootLayer(referencing layer: String, rotation: Rotation) -> String {
        func number(_ value: Double) -> String { String(format: "%.9g", abs(value) < 1e-12 ? 0 : value) }
        // USD uses row vectors, so each matrix row is a column of `rotation`.
        let rows = (0..<3).map { col in
            "(\((0..<3).map { number(rotation.rows[$0][col]) }.joined(separator: ", ")), 0)"
        }
        return """
        #usda 1.0
        (
            defaultPrim = "Space"
            metersPerUnit = 1
            upAxis = "Y"
        )

        def Xform "Space"
        {
            matrix4d xformOp:transform = ( \(rows.joined(separator: ", ")), (0, 0, 0, 1) )
            uniform token[] xformOpOrder = ["xformOp:transform"]

            def "Scan" (
                prepend references = @./\(layer)@
            )
            {
            }
        }

        """
    }

    struct Entry: Equatable {
        let name: String
        let data: Data
    }

    static func readStoredEntries(_ archive: Data) throws -> [Entry] {
        let bytes = [UInt8](archive)
        func u16(_ at: Int) -> Int { Int(bytes[at]) | Int(bytes[at + 1]) << 8 }
        func u32(_ at: Int) -> Int { u16(at) | u16(at + 2) << 16 }
        guard bytes.count >= 22,
              let end = stride(from: bytes.count - 22, through: max(0, bytes.count - 65_557), by: -1)
                .first(where: { u32($0) == 0x0605_4b50 }) else { throw PackageError.notAZipArchive }
        var cursor = u32(end + 16)
        var entries: [Entry] = []
        for _ in 0..<u16(end + 10) {
            guard cursor + 46 <= bytes.count, u32(cursor) == 0x0201_4b50 else { throw PackageError.notAZipArchive }
            let nameLength = u16(cursor + 28)
            let name = String(decoding: bytes[(cursor + 46)..<(cursor + 46 + nameLength)], as: UTF8.self)
            guard u16(cursor + 10) == 0 else { throw PackageError.compressedEntry(name) }
            let size = u32(cursor + 24)
            let local = u32(cursor + 42)
            guard local + 30 <= bytes.count, u32(local) == 0x0403_4b50 else { throw PackageError.notAZipArchive }
            let start = local + 30 + u16(local + 26) + u16(local + 28)
            guard start + size <= bytes.count else { throw PackageError.notAZipArchive }
            entries.append(Entry(name: name, data: archive.subdata(in: (archive.startIndex + start)..<(archive.startIndex + start + size))))
            cursor += 46 + nameLength + u16(cursor + 30) + u16(cursor + 32)
        }
        return entries
    }

    /// Uncompressed zip with every file's data aligned to 64 bytes, as USDZ requires.
    static func storedArchive(_ entries: [Entry]) -> Data {
        var archive = Data()
        var directory = Data()
        func put16(_ value: Int, _ data: inout Data) { data.append(contentsOf: [UInt8(value & 0xff), UInt8(value >> 8 & 0xff)]) }
        func put32(_ value: Int, _ data: inout Data) { put16(value & 0xffff, &data); put16(value >> 16 & 0xffff, &data) }
        for entry in entries {
            let name = Data(entry.name.utf8)
            let offset = archive.count
            var padding = (64 - (offset + 30 + name.count) % 64) % 64
            if padding > 0 && padding < 4 { padding += 64 }
            var extra = Data()
            if padding > 0 {
                put16(0x1986, &extra)
                put16(padding - 4, &extra)
                extra.append(Data(count: padding - 4))
            }
            let crc = crc32(entry.data)
            func common(_ data: inout Data) {
                put16(20, &data); put16(0, &data); put16(0, &data)
                put16(0, &data); put16(0x21, &data)
                put32(Int(crc), &data); put32(entry.data.count, &data); put32(entry.data.count, &data)
                put16(name.count, &data)
            }
            put32(0x0403_4b50, &archive)
            common(&archive)
            put16(extra.count, &archive)
            archive.append(name)
            archive.append(extra)
            archive.append(entry.data)

            put32(0x0201_4b50, &directory)
            put16(20, &directory)
            common(&directory)
            put16(0, &directory); put16(0, &directory); put16(0, &directory); put16(0, &directory)
            put32(0, &directory); put32(offset, &directory)
            directory.append(name)
        }
        let directoryOffset = archive.count
        archive.append(directory)
        put32(0x0605_4b50, &archive)
        put16(0, &archive); put16(0, &archive)
        put16(entries.count, &archive); put16(entries.count, &archive)
        put32(directory.count, &archive); put32(directoryOffset, &archive)
        put16(0, &archive)
        return archive
    }

    private static let crcTable: [UInt32] = (0..<256).map { index in
        (0..<8).reduce(UInt32(index)) { value, _ in value & 1 == 1 ? 0xEDB8_8320 ^ (value >> 1) : value >> 1 }
    }

    static func crc32(_ data: Data) -> UInt32 {
        ~data.reduce(~UInt32(0)) { crcTable[Int(($0 ^ UInt32($1)) & 0xff)] ^ ($0 >> 8) }
    }

    private static func length2(_ point: Point) -> Double { (point * point).sum() }

    /// Jacobi eigen-decomposition of a small symmetric matrix; eigenvectors are the columns of the second result.
    private static func symmetricEigen(_ matrix: [[Double]]) -> ([Double], [[Double]]) {
        var a = matrix
        let size = a.count
        var v = (0..<size).map { row in (0..<size).map { $0 == row ? 1.0 : 0.0 } }
        for _ in 0..<100 {
            var off = 0.0
            for p in 0..<size { for q in (p + 1)..<size { off += a[p][q] * a[p][q] } }
            if off < 1e-24 { break }
            for p in 0..<size {
                for q in (p + 1)..<size where abs(a[p][q]) > 1e-300 {
                    let theta = (a[q][q] - a[p][p]) / (2 * a[p][q])
                    let t = (theta >= 0 ? 1 : -1) / (abs(theta) + (theta * theta + 1).squareRoot())
                    let c = 1 / (t * t + 1).squareRoot()
                    let s = t * c
                    for k in 0..<size {
                        let akp = a[k][p], akq = a[k][q]
                        a[k][p] = c * akp - s * akq
                        a[k][q] = s * akp + c * akq
                    }
                    for k in 0..<size {
                        let apk = a[p][k], aqk = a[q][k]
                        a[p][k] = c * apk - s * aqk
                        a[q][k] = s * apk + c * aqk
                    }
                    for k in 0..<size {
                        let vkp = v[k][p], vkq = v[k][q]
                        v[k][p] = c * vkp - s * vkq
                        v[k][q] = s * vkp + c * vkq
                    }
                }
            }
        }
        return ((0..<size).map { a[$0][$0] }, v)
    }
}
