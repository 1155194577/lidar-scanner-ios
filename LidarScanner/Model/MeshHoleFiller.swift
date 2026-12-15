import Foundation
import simd

/// Predicts the missing surface of a reconstructed model: welds the mesh, walks each boundary loop and
/// interpolates a patch over it, keeping the mesh's winding so the fill faces the same way as the
/// surface around it. Patch triangulation projects the loop onto its best-fit plane and ear-clips it;
/// a fan from the loop centroid is the fallback for degenerate or self-intersecting loops.
enum MeshHoleFiller {
    struct Result: Sendable {
        /// Welded vertices, metres, Y-up.
        let positions: [SIMD3<Float>]
        /// Every triangle (original plus fill), as welded position indices.
        let triangles: [(Int, Int, Int)]
        /// How many boundary loops were closed.
        let filledLoopCount: Int
    }

    static func fill(positions: [SIMD3<Float>], triangles rawTriangles: [(Int, Int, Int)]) -> Result {
        let triangles = rawTriangles.filter { i, j, k in
            min(i, j, k) >= 0 && max(i, j, k) < positions.count &&
                isFinite(positions[i]) && isFinite(positions[j]) && isFinite(positions[k])
        }
        guard !triangles.isEmpty else { return Result(positions: positions, triangles: [], filledLoopCount: 0) }

        var lower = SIMD3<Float>(repeating: .greatestFiniteMagnitude)
        var upper = -lower
        for (i, j, k) in triangles {
            for index in [i, j, k] {
                lower = simd_min(lower, positions[index])
                upper = simd_max(upper, positions[index])
            }
        }
        let origin = SIMD3<Double>(lower)
        let diagonal = simd_distance(origin, SIMD3<Double>(upper))
        let cell = max(diagonal * 1e-5, 1e-7)
        var welded: [SIMD3<Double>: Int] = [:]
        var weldedPositions: [SIMD3<Float>] = []
        let remap = positions.map { point -> Int in
            guard isFinite(point) else { return -1 }
            let key = ((SIMD3<Double>(point) - origin) / cell).rounded(.toNearestOrAwayFromZero)
            if let id = welded[key] { return id }
            welded[key] = weldedPositions.count
            weldedPositions.append(point)
            return weldedPositions.count - 1
        }

        struct Edge: Hashable { let a: Int, b: Int }
        var originalTriangles: [(Int, Int, Int)] = []
        originalTriangles.reserveCapacity(triangles.count)
        var uses: [Edge: Int] = [:]
        var fillEdges: [Edge: (from: Int, to: Int)] = [:]
        for (i, j, k) in triangles {
            let a = remap[i], b = remap[j], c = remap[k]
            let cross = simd_cross(weldedPositions[b] - weldedPositions[a], weldedPositions[c] - weldedPositions[a])
            let area = simd_length_squared(cross)
            guard area.isFinite, area > 0 else { continue }
            originalTriangles.append((a, b, c))
            for (u, v) in [(a, b), (b, c), (c, a)] {
                let key = Edge(a: min(u, v), b: max(u, v))
                uses[key, default: 0] += 1
                // The single triangle using this edge winds it u→v, so the patch that closes the
                // hole must wind it v→u for the fill to face the same way as the surface.
                fillEdges[key] = (from: v, to: u)
            }
        }

        var outgoing: [Int: [(to: Int, key: Edge)]] = [:]
        for (key, count) in uses where count == 1 {
            guard let fillEdge = fillEdges[key] else { continue }
            outgoing[fillEdge.from, default: []].append((fillEdge.to, key))
        }

        var used: Set<Edge> = []
        var newTriangles: [(Int, Int, Int)] = []
        var filledLoopCount = 0
        for (startKey, count) in uses where count == 1 {
            guard !used.contains(startKey), let start = fillEdges[startKey]?.from else { continue }
            var loop: [Int] = []
            var current = start
            while true {
                guard let candidates = outgoing[current],
                      let edge = candidates.first(where: { !used.contains($0.key) }) else { break }
                used.insert(edge.key)
                loop.append(current)
                current = edge.to
                if current == start { break }
            }
            guard current == start, loop.count >= 3 else { continue }
            fillLoop(loop, positions: &weldedPositions, into: &newTriangles)
            filledLoopCount += 1
        }

        return Result(positions: weldedPositions, triangles: originalTriangles + newTriangles,
                      filledLoopCount: filledLoopCount)
    }

    private static func isFinite(_ point: SIMD3<Float>) -> Bool {
        point.x.isFinite && point.y.isFinite && point.z.isFinite
    }

    private static func fillLoop(_ loop: [Int], positions: inout [SIMD3<Float>], into triangles: inout [(Int, Int, Int)]) {
        guard loop.count >= 3 else { return }
        if loop.count == 3 {
            triangles.append((loop[0], loop[1], loop[2]))
            return
        }
        let points = loop.map { positions[$0] }
        let normal = newellNormal(points)
        var clipped: [(Int, Int, Int)]?
        if simd_length_squared(normal) > 1e-16 {
            let planeNormal = simd_normalize(normal)
            let reference = abs(planeNormal.x) < 0.9 ? SIMD3<Float>(1, 0, 0) : SIMD3<Float>(0, 1, 0)
            let u = simd_normalize(simd_cross(reference, planeNormal))
            let v = simd_cross(planeNormal, u)
            let origin = points.reduce(SIMD3<Float>.zero, +) / Float(points.count)
            let flat = points.map { SIMD2<Float>(simd_dot($0 - origin, u), simd_dot($0 - origin, v)) }
            clipped = earClip(flat)
        }
        if let clipped {
            for (i, j, k) in clipped {
                triangles.append((loop[i], loop[j], loop[k]))
            }
        } else {
            let centroid = points.reduce(SIMD3<Float>.zero, +) / Float(points.count)
            let centroidIndex = positions.count
            positions.append(centroid)
            for offset in 0..<loop.count {
                triangles.append((centroidIndex, loop[offset], loop[(offset + 1) % loop.count]))
            }
        }
    }

    /// Newell's method: the polygon normal for the given vertex order, robust for non-planar loops.
    private static func newellNormal(_ points: [SIMD3<Float>]) -> SIMD3<Float> {
        var normal = SIMD3<Float>.zero
        for index in 0..<points.count {
            let a = points[index]
            let b = points[(index + 1) % points.count]
            normal.x += (a.y - b.y) * (a.z + b.z)
            normal.y += (a.z - b.z) * (a.x + b.x)
            normal.z += (a.x - b.x) * (a.y + b.y)
        }
        return normal
    }

    /// Triangulates a simple polygon, preserving the input vertex order's orientation.
    /// Returns nil when no ear can be clipped (degenerate or self-intersecting input).
    static func earClip(_ points: [SIMD2<Float>]) -> [(Int, Int, Int)]? {
        guard points.count >= 3 else { return nil }
        var area: Float = 0
        for index in 0..<points.count {
            let a = points[index]
            let b = points[(index + 1) % points.count]
            area += a.x * b.y - b.x * a.y
        }
        guard area.isFinite, abs(area) > 1e-12 else { return nil }
        let counterClockwise = area > 0
        var remaining = Array(0..<points.count)
        if !counterClockwise { remaining.reverse() }
        var output: [(Int, Int, Int)] = []
        var stalled = false
        while remaining.count > 3 && !stalled {
            stalled = true
            for position in 0..<remaining.count {
                let prev = remaining[(position + remaining.count - 1) % remaining.count]
                let current = remaining[position]
                let next = remaining[(position + 1) % remaining.count]
                guard isEar(prevIndex: prev, current: current, next: next, remaining: remaining, points: points) else { continue }
                output.append((prev, current, next))
                remaining.remove(at: position)
                stalled = false
                break
            }
        }
        guard !stalled else { return nil }
        output.append((remaining[0], remaining[1], remaining[2]))
        if !counterClockwise {
            output = output.map { ($0.0, $0.2, $0.1) }
        }
        return output
    }

    private static func isEar(prevIndex prev: Int, current: Int, next: Int, remaining: [Int], points: [SIMD2<Float>]) -> Bool {
        let a = points[prev], b = points[current], c = points[next]
        let turn = (b.x - a.x) * (c.y - b.y) - (b.y - a.y) * (c.x - b.x)
        guard turn > 1e-12 else { return false }
        for index in remaining where index != prev && index != current && index != next {
            if insideTriangle(points[index], a, b, c) { return false }
        }
        return true
    }

    private static func insideTriangle(_ p: SIMD2<Float>, _ a: SIMD2<Float>, _ b: SIMD2<Float>, _ c: SIMD2<Float>) -> Bool {
        func side(_ p: SIMD2<Float>, _ a: SIMD2<Float>, _ b: SIMD2<Float>) -> Float {
            (b.x - a.x) * (p.y - a.y) - (b.y - a.y) * (p.x - a.x)
        }
        let d1 = side(p, a, b), d2 = side(p, b, c), d3 = side(p, c, a)
        let hasNegative = d1 < -1e-12 || d2 < -1e-12 || d3 < -1e-12
        let hasPositive = d1 > 1e-12 || d2 > 1e-12 || d3 > 1e-12
        return !(hasNegative && hasPositive)
    }

    /// Loads a saved scan, fills its boundary loops and writes the result as an STL
    /// (millimetres, Z-up), ready for a slicer. The original USDZ is not modified.
    @MainActor
    static func exportFilledSTL(from source: URL, onWorkerStart: (@MainActor @Sendable () async -> Void)? = nil) async throws -> STLFile {
        let root = try await STLExporter.loadModel(at: source)
        var parts: [STLExporter.MeshPart] = []
        STLExporter.collectParts(from: root, into: &parts)
        try Task.checkCancellation()

        let meshParts = parts
        let filename = source.deletingPathExtension().lastPathComponent + " (filled).stl"
        let worker = Task.detached(priority: .userInitiated) {
            if let onWorkerStart { await onWorkerStart() }
            var positions: [SIMD3<Float>] = []
            var triangles: [(Int, Int, Int)] = []
            for part in meshParts {
                try Task.checkCancellation()
                let base = positions.count
                positions += part.positions.map { point in
                    let p = part.transform * SIMD4(point, 1)
                    return SIMD3(p.x, p.y, p.z)
                }
                let mirrored = simd_determinant(part.transform) < 0
                for offset in stride(from: 0, to: part.indices.count - 2, by: 3) {
                    let i = Int(part.indices[offset]), j = Int(part.indices[offset + 1]), k = Int(part.indices[offset + 2])
                    guard max(i, j, k) < part.positions.count else { continue }
                    triangles.append(mirrored ? (base + i, base + k, base + j) : (base + i, base + j, base + k))
                }
            }
            try Task.checkCancellation()
            let result = fill(positions: positions, triangles: triangles)
            try Task.checkCancellation()
            return try writeSTL(result, filename: filename)
        }
        return try await withTaskCancellationHandler {
            try await worker.value
        } onCancel: {
            worker.cancel()
        }
    }

    private static func writeSTL(_ result: Result, filename: String) throws -> STLFile {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        let file = STLFile(url: directory.appendingPathComponent(filename))
        try Data(count: 84).write(to: file.url)
        let handle = try FileHandle(forWritingTo: file.url)
        defer { try? handle.close() }
        try handle.seekToEnd()

        var count: UInt32 = 0
        var buffer = Data()
        buffer.reserveCapacity(64 * 1024)
        for (i, j, k) in result.triangles {
            guard max(i, j, k) < result.positions.count else { continue }
            let a = stlMillimetres(result.positions[i])
            let b = stlMillimetres(result.positions[j])
            let c = stlMillimetres(result.positions[k])
            let cross = simd_cross(b - a, c - a)
            let squaredLength = simd_length_squared(cross)
            guard squaredLength.isFinite, squaredLength > 0 else { continue }
            guard count < UInt32.max else { throw STLExporter.ExportError.tooManyTriangles }

            for point in [cross / sqrt(squaredLength), a, b, c] {
                append(point.x.bitPattern, to: &buffer)
                append(point.y.bitPattern, to: &buffer)
                append(point.z.bitPattern, to: &buffer)
            }
            append(UInt16(0), to: &buffer)
            count += 1
            if buffer.count >= 64 * 1024 {
                try Task.checkCancellation()
                try handle.write(contentsOf: buffer)
                buffer.removeAll(keepingCapacity: true)
            }
        }
        try Task.checkCancellation()
        guard count > 0 else { throw STLExporter.ExportError.noTriangles }
        try handle.write(contentsOf: buffer)
        try handle.seek(toOffset: 80)
        var countBuffer = Data()
        append(count, to: &countBuffer)
        try handle.write(contentsOf: countBuffer)
        return file
    }

    private static func stlMillimetres(_ point: SIMD3<Float>) -> SIMD3<Float> {
        // RealityKit imports USD in metres, Y-up; slicers conventionally expect millimetres, Z-up.
        SIMD3(point.x, -point.z, point.y) * 1000
    }

    private static func append<T: FixedWidthInteger>(_ value: T, to buffer: inout Data) {
        withUnsafeBytes(of: value.littleEndian) { buffer.append(contentsOf: $0) }
    }
}
