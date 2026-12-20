import Foundation

/// Builds a robotics-ready export bundle from a metric Z-up room or space scan:
/// 1. A ROS 2 / Nav2 2D occupancy grid (`map.pgm` + `map.yaml`) sliced at robot navigation height.
/// 2. A physics-ready Z-up 3D simulation scene with the floor leveled at z = 0
///    (`room_collision.stl`, `scene.xml` for MuJoCo, `room.urdf` for URDF/Isaac Sim/ROS, `README.txt`).
///
/// Pure Foundation + Swift standard library so it can be unit-tested on both macOS and Linux.
enum RoboticsBundle {
    enum ExportError: LocalizedError, Equatable {
        case emptyScan
        case invalidResolution
        case invalidSliceHeight
        case tooManyTriangles

        var errorDescription: String? {
            switch self {
            case .emptyScan:
                return "This scan does not contain enough valid geometry to build a robotics bundle."
            case .invalidResolution:
                return "Map resolution must be a positive finite value in meters."
            case .invalidSliceHeight:
                return "Obstacle slice minimum height must be less than maximum height."
            case .tooManyTriangles:
                return "This scan has too many triangles for a binary STL collision mesh."
            }
        }
    }

    enum RobotProfile: String, CaseIterable, Equatable, Sendable {
        case low
        case standard
        case tall

        var title: String {
            switch self {
            case .low: return "Low Rover (0.10–0.80 m)"
            case .standard: return "Standard (0.15–1.50 m)"
            case .tall: return "Tall / Humanoid (0.15–2.00 m)"
            }
        }

        var minHeight: Float {
            switch self {
            case .low: return 0.10
            case .standard: return 0.15
            case .tall: return 0.15
            }
        }

        var maxHeight: Float {
            switch self {
            case .low: return 0.80
            case .standard: return 1.50
            case .tall: return 2.00
            }
        }
    }

    struct Options: Equatable, Sendable {
        /// 2D occupancy grid resolution in meters per pixel (default: 5 cm, standard for ROS 2 / Nav2).
        var resolutionMeters: Double = 0.05
        /// Lower bound of the obstacle height slice above the leveled floor (z = 0), in meters.
        var obstacleMinHeight: Float = 0.15
        /// Upper bound of the obstacle height slice above the leveled floor (z = 0), in meters.
        var obstacleMaxHeight: Float = 1.50
        /// Half-thickness around z = 0 treated as navigable floor, in meters.
        var floorTolerance: Float = 0.10
        /// Unknown-cell border padding around the scan footprint, in cells.
        var paddingCells: Int = 2

        init(resolutionMeters: Double = 0.05,
             obstacleMinHeight: Float = 0.15,
             obstacleMaxHeight: Float = 1.50,
             floorTolerance: Float = 0.10,
             paddingCells: Int = 2) {
            self.resolutionMeters = resolutionMeters
            self.obstacleMinHeight = obstacleMinHeight
            self.obstacleMaxHeight = obstacleMaxHeight
            self.floorTolerance = floorTolerance
            self.paddingCells = paddingCells
        }

        init(resolutionMeters: Double, profile: RobotProfile) {
            self.resolutionMeters = resolutionMeters
            self.obstacleMinHeight = profile.minHeight
            self.obstacleMaxHeight = profile.maxHeight
        }
    }

    /// A triangle in right-handed Z-up metric coordinates (meters).
    struct Triangle: Equatable, Sendable {
        var a: SIMD3<Float>
        var b: SIMD3<Float>
        var c: SIMD3<Float>

        var isFinite: Bool {
            isFiniteVec(a) && isFiniteVec(b) && isFiniteVec(c)
        }

        /// Unnormalized cross product `(b - a) × (c - a)`.
        var cross: SIMD3<Float> {
            crossProduct(b - a, c - a)
        }

        /// Twice the triangle's area.
        var doubleArea: Float {
            lengthOf(cross)
        }

        var unitNormal: SIMD3<Float>? {
            let n = cross
            let len = lengthOf(n)
            guard len.isFinite, len > 1e-12 else { return nil }
            return n / len
        }
    }

    /// A 3D point in right-handed Z-up metric coordinates (meters), with optional ARKit class id.
    /// ARKit classification: 0 unknown, 1 wall, 2 floor, 3 ceiling, 4 table, 5 seat, 6 window, 7 door.
    struct Point: Equatable, Sendable {
        var position: SIMD3<Float>
        var classification: UInt8

        init(position: SIMD3<Float>, classification: UInt8 = 0) {
            self.position = position
            self.classification = classification
        }
    }

    /// Standard ROS 2 / Nav2 `trinary` PGM pixel values (with `negate: 0`, `occupied_thresh: 0.65`, `free_thresh: 0.196`).
    enum GridValue {
        static let occupied: UInt8 = 0
        static let unknown: UInt8 = 205
        static let free: UInt8 = 254
    }

    struct OccupancyGrid: Equatable, Sendable {
        let width: Int
        let height: Int
        let resolution: Double
        /// World-frame X coordinate (meters) of the lower-left pixel `(col = 0, rowFromBottom = 0)`.
        let originX: Double
        /// World-frame Y coordinate (meters) of the lower-left pixel `(col = 0, rowFromBottom = 0)`.
        let originY: Double
        /// Row-major PGM pixels: row 0 is the top of the image (max Y), row `height - 1` is the bottom (min Y).
        let pixels: [UInt8]
        let occupiedCells: Int
        let freeCells: Int

        /// Encodes this occupancy grid as a binary P5 PGM file.
        func pgmData() -> Data {
            var data = Data("P5\n\(width) \(height)\n255\n".utf8)
            data.append(contentsOf: pixels)
            return data
        }

        /// Encodes the companion ROS 2 / Nav2 `map.yaml` file.
        func yamlString(imageFilename: String = "map.pgm") -> String {
            let res = formatDouble(resolution)
            let ox = formatDouble(originX)
            let oy = formatDouble(originY)
            return """
            image: \(imageFilename)
            mode: trinary
            resolution: \(res)
            origin: [\(ox), \(oy), 0.000000]
            negate: 0
            occupied_thresh: 0.65
            free_thresh: 0.196
            """ + "\n"
        }

        /// Returns the pixel at world coordinates `(x, y)`, or nil if outside the grid.
        func pixel(atWorldX x: Double, y: Double) -> UInt8? {
            let col = Int(floor((x - originX) / resolution))
            let rowFromBottom = Int(floor((y - originY) / resolution))
            guard col >= 0, col < width, rowFromBottom >= 0, rowFromBottom < height else { return nil }
            let pgmRow = (height - 1) - rowFromBottom
            return pixels[pgmRow * width + col]
        }
    }

    struct Result: Equatable, Sendable {
        let output: URL
        let floorZ: Float
        let centerOffset: SIMD3<Float>
        let triangleCount: Int
        let gridWidth: Int
        let gridHeight: Int
        let resolution: Double
        let occupiedCells: Int
        let freeCells: Int
    }

    /// Maximum grid cell count before resolution is automatically coarsened to bound memory.
    private static let maxGridCells = 4_000_000
    private static let floorClassID: UInt8 = 2
    private static let ceilingClassID: UInt8 = 3

    // MARK: - Bundle Writer

    /// Writes `map.pgm`, `map.yaml`, `room_collision.stl`, `scene.xml`, `room.urdf`, and `README.txt`
    /// into `output` (creating the directory if needed).
    @discardableResult
    static func write(
        triangles rawTriangles: [Triangle],
        points rawPoints: [Point] = [],
        scanName: String,
        to output: URL,
        options: Options = Options()
    ) throws -> Result {
        guard options.resolutionMeters.isFinite, options.resolutionMeters > 0 else {
            throw ExportError.invalidResolution
        }
        guard options.obstacleMinHeight.isFinite,
              options.obstacleMaxHeight.isFinite,
              options.obstacleMinHeight < options.obstacleMaxHeight else {
            throw ExportError.invalidSliceHeight
        }

        let validTriangles = rawTriangles.filter { $0.isFinite && $0.unitNormal != nil }
        let validPoints = rawPoints.filter { isFiniteVec($0.position) }
        guard !validTriangles.isEmpty else {
            throw ExportError.emptyScan
        }

        let floorZ = estimateFloorZ(triangles: validTriangles, points: validPoints)

        // Compute XY center so both the 3D scene and 2D map share the same world origin near (0, 0, 0).
        var minX = Float.greatestFiniteMagnitude
        var maxX = -Float.greatestFiniteMagnitude
        var minY = Float.greatestFiniteMagnitude
        var maxY = -Float.greatestFiniteMagnitude
        for tri in validTriangles {
            for v in [tri.a, tri.b, tri.c] {
                minX = min(minX, v.x); maxX = max(maxX, v.x)
                minY = min(minY, v.y); maxY = max(maxY, v.y)
            }
        }
        for pt in validPoints {
            minX = min(minX, pt.position.x); maxX = max(maxX, pt.position.x)
            minY = min(minY, pt.position.y); maxY = max(maxY, pt.position.y)
        }
        let centerX = (minX + maxX) * 0.5
        let centerY = (minY + maxY) * 0.5
        let shift = SIMD3<Float>(centerX, centerY, floorZ)

        let leveledTriangles = validTriangles.map { tri in
            Triangle(a: tri.a - shift, b: tri.b - shift, c: tri.c - shift)
        }
        let leveledPoints = validPoints.map { pt in
            Point(position: pt.position - shift, classification: pt.classification)
        }

        let grid = try buildOccupancyGrid(
            leveledTriangles: leveledTriangles,
            leveledPoints: leveledPoints,
            options: options
        )

        let files = FileManager.default
        try files.createDirectory(at: output, withIntermediateDirectories: true)

        let ownedFiles = [
            "map.pgm", "map.yaml", "room_collision.stl", "scene.xml", "room.urdf", "README.txt"
        ]
        for name in ownedFiles {
            try? files.removeItem(at: output.appendingPathComponent(name))
        }

        try grid.pgmData().write(to: output.appendingPathComponent("map.pgm"), options: .atomic)
        try Data(grid.yamlString().utf8).write(to: output.appendingPathComponent("map.yaml"), options: .atomic)

        let writtenTriangles = try writeBinarySTL(
            triangles: leveledTriangles,
            to: output.appendingPathComponent("room_collision.stl")
        )

        let modelSlug = sanitizedIdentifier(scanName)
        try Data(mujocoSceneXML(modelName: modelSlug, meshFilename: "room_collision.stl").utf8)
            .write(to: output.appendingPathComponent("scene.xml"), options: .atomic)
        try Data(urdfXML(robotName: modelSlug, meshFilename: "room_collision.stl").utf8)
            .write(to: output.appendingPathComponent("room.urdf"), options: .atomic)
        try Data(readme(scanName: scanName, grid: grid, options: options, triangleCount: writtenTriangles).utf8)
            .write(to: output.appendingPathComponent("README.txt"), options: .atomic)

        return Result(
            output: output,
            floorZ: floorZ,
            centerOffset: shift,
            triangleCount: writtenTriangles,
            gridWidth: grid.width,
            gridHeight: grid.height,
            resolution: grid.resolution,
            occupiedCells: grid.occupiedCells,
            freeCells: grid.freeCells
        )
    }

    // MARK: - Floor Elevation Estimation

    /// Estimates the floor Z elevation in meters from Z-up points and/or mesh triangles.
    static func estimateFloorZ(triangles: [Triangle], points: [Point]) -> Float {
        // 1. Prefer ARKit floor-classified points when enough are present.
        let floorPointZs = points
            .filter { $0.classification == floorClassID && $0.position.z.isFinite }
            .map(\.position.z)
        if floorPointZs.count >= 20 {
            return median(floorPointZs)
        }

        // 2. Otherwise inspect horizontal triangles in the lower portion of the scan, weighted by area.
        var minZ = Float.greatestFiniteMagnitude
        var maxZ = -Float.greatestFiniteMagnitude
        var horizontalSamples: [(z: Float, weight: Float)] = []
        var allZs: [Float] = []
        allZs.reserveCapacity(triangles.count * 3 + points.count)

        for tri in triangles {
            guard tri.isFinite else { continue }
            for v in [tri.a, tri.b, tri.c] {
                minZ = min(minZ, v.z)
                maxZ = max(maxZ, v.z)
                allZs.append(v.z)
            }
            if let normal = tri.unitNormal, abs(normal.z) >= 0.7 {
                let area = tri.doubleArea * 0.5
                let centroidZ = (tri.a.z + tri.b.z + tri.c.z) / 3.0
                if area.isFinite, area > 0 {
                    horizontalSamples.append((z: centroidZ, weight: area))
                }
            }
        }
        for pt in points where pt.position.z.isFinite {
            minZ = min(minZ, pt.position.z)
            maxZ = max(maxZ, pt.position.z)
            allZs.append(pt.position.z)
        }

        guard minZ.isFinite, maxZ.isFinite else { return 0 }
        let span = max(maxZ - minZ, 0)
        // Search the bottom 35% of the scan height (at least 0.50 m above minZ) so ceilings are excluded.
        let searchCeiling = minZ + max(span * 0.35, 0.50)

        let lowerHorizontal = horizontalSamples.filter { $0.z <= searchCeiling }
        if !lowerHorizontal.isEmpty {
            return dominantBinMean(samples: lowerHorizontal, binSize: 0.02)
        }

        // 3. Fallback when no horizontal faces exist (e.g. point-only or vertical-wall-only meshes).
        let lowerZs = allZs.filter { $0 <= searchCeiling }
        if lowerZs.count >= 20 {
            let weighted = lowerZs.map { (z: $0, weight: Float(1)) }
            return dominantBinMean(samples: weighted, binSize: 0.02)
        }
        return minZ
    }

    private static func dominantBinMean(samples: [(z: Float, weight: Float)], binSize: Float) -> Float {
        var binWeights: [Int: Float] = [:]
        var binWeightedSum: [Int: Float] = [:]
        for sample in samples {
            let bin = Int(floor(sample.z / binSize))
            binWeights[bin, default: 0] += sample.weight
            binWeightedSum[bin, default: 0] += sample.z * sample.weight
        }
        // Pick the bin with the highest weight; break ties toward the lower elevation (closer to floor).
        guard let bestBin = binWeights.max(by: { lhs, rhs in
            lhs.value != rhs.value ? lhs.value < rhs.value : lhs.key > rhs.key
        })?.key else {
            return samples.first?.z ?? 0
        }
        // Average over the peak bin and its immediate neighbors (±1 bin) for a smooth floor plane estimate.
        var totalWeight: Float = 0
        var weightedSum: Float = 0
        for bin in (bestBin - 1)...(bestBin + 1) {
            if let w = binWeights[bin], let s = binWeightedSum[bin] {
                totalWeight += w
                weightedSum += s
            }
        }
        return totalWeight > 0 ? weightedSum / totalWeight : (samples.first?.z ?? 0)
    }

    private static func median(_ values: [Float]) -> Float {
        let sorted = values.sorted()
        let mid = sorted.count / 2
        if sorted.count.isMultiple(of: 2) {
            return (sorted[mid - 1] + sorted[mid]) * 0.5
        }
        return sorted[mid]
    }

    // MARK: - 2D Occupancy Grid

    /// Builds a ROS 2 / Nav2 2D occupancy grid from floor-leveled (z = 0) Z-up triangles and points.
    static func buildOccupancyGrid(
        leveledTriangles: [Triangle],
        leveledPoints: [Point] = [],
        options: Options = Options()
    ) throws -> OccupancyGrid {
        guard options.resolutionMeters.isFinite, options.resolutionMeters > 0 else {
            throw ExportError.invalidResolution
        }
        guard options.obstacleMinHeight < options.obstacleMaxHeight else {
            throw ExportError.invalidSliceHeight
        }

        var minX = Double.greatestFiniteMagnitude
        var maxX = -Double.greatestFiniteMagnitude
        var minY = Double.greatestFiniteMagnitude
        var maxY = -Double.greatestFiniteMagnitude

        for tri in leveledTriangles where tri.isFinite {
            for v in [tri.a, tri.b, tri.c] {
                minX = min(minX, Double(v.x)); maxX = max(maxX, Double(v.x))
                minY = min(minY, Double(v.y)); maxY = max(maxY, Double(v.y))
            }
        }
        for pt in leveledPoints where isFiniteVec(pt.position) {
            minX = min(minX, Double(pt.position.x)); maxX = max(maxX, Double(pt.position.x))
            minY = min(minY, Double(pt.position.y)); maxY = max(maxY, Double(pt.position.y))
        }
        guard minX.isFinite, maxX.isFinite, minY.isFinite, maxY.isFinite else {
            throw ExportError.emptyScan
        }

        let padding = max(0, options.paddingCells)
        var resolution = options.resolutionMeters
        let spanX = max(maxX - minX, resolution)
        let spanY = max(maxY - minY, resolution)

        var width = max(1, Int(ceil(spanX / resolution)) + padding * 2)
        var height = max(1, Int(ceil(spanY / resolution)) + padding * 2)
        if width * height > maxGridCells {
            let scale = sqrt(Double(width * height) / Double(maxGridCells))
            resolution *= scale
            width = max(1, Int(ceil(spanX / resolution)) + padding * 2)
            height = max(1, Int(ceil(spanY / resolution)) + padding * 2)
        }

        let originX = minX - Double(padding) * resolution
        let originY = minY - Double(padding) * resolution

        var freeMask = [Bool](repeating: false, count: width * height)
        var occupiedMask = [Bool](repeating: false, count: width * height)

        let floorMin = -abs(options.floorTolerance)
        let floorMax = abs(options.floorTolerance)
        let obsMin = options.obstacleMinHeight
        let obsMax = options.obstacleMaxHeight

        @inline(__always)
        func markCell(col: Int, rowFromBottom: Int, occupied: Bool) {
            guard col >= 0, col < width, rowFromBottom >= 0, rowFromBottom < height else { return }
            let pgmRow = (height - 1) - rowFromBottom
            let idx = pgmRow * width + col
            if occupied {
                occupiedMask[idx] = true
            } else {
                freeMask[idx] = true
            }
        }

        func rasterizeWorldPoint(x: Double, y: Double, occupied: Bool) {
            let col = Int(floor((x - originX) / resolution))
            let rowFromBottom = Int(floor((y - originY) / resolution))
            markCell(col: col, rowFromBottom: rowFromBottom, occupied: occupied)
        }

        /// Supercover 2D grid traversal (Amanatides-Woo DDA) so thin diagonal walls never leak across cell corners.
        func rasterizeSegment2D(_ p0: SIMD2<Double>, _ p1: SIMD2<Double>, occupied: Bool) {
            let x0 = (p0.x - originX) / resolution
            let y0 = (p0.y - originY) / resolution
            let x1 = (p1.x - originX) / resolution
            let y1 = (p1.y - originY) / resolution

            var col = Int(floor(x0))
            var row = Int(floor(y0))
            let endCol = Int(floor(x1))
            let endRow = Int(floor(y1))
            markCell(col: col, rowFromBottom: row, occupied: occupied)
            guard col != endCol || row != endRow else { return }

            let dx = x1 - x0
            let dy = y1 - y0
            let stepX = dx > 0 ? 1 : (dx < 0 ? -1 : 0)
            let stepY = dy > 0 ? 1 : (dy < 0 ? -1 : 0)
            let tDeltaX = dx != 0 ? abs(1.0 / dx) : Double.infinity
            let tDeltaY = dy != 0 ? abs(1.0 / dy) : Double.infinity
            var tMaxX: Double = if dx > 0 {
                (Double(col + 1) - x0) / dx
            } else if dx < 0 {
                (Double(col) - x0) / dx
            } else {
                Double.infinity
            }
            var tMaxY: Double = if dy > 0 {
                (Double(row + 1) - y0) / dy
            } else if dy < 0 {
                (Double(row) - y0) / dy
            } else {
                Double.infinity
            }

            let maxSteps = abs(endCol - col) + abs(endRow - row) + 2
            var steps = 0
            while (col != endCol || row != endRow) && steps < maxSteps {
                steps += 1
                let canStepX = col != endCol
                let canStepY = row != endRow
                let nextTX = canStepX ? tMaxX : Double.infinity
                let nextTY = canStepY ? tMaxY : Double.infinity
                if canStepX && canStepY && abs(nextTX - nextTY) <= 1e-9 {
                    // Exact corner crossing: mark both adjacent cells to keep walls 4-connected.
                    markCell(col: col + stepX, rowFromBottom: row, occupied: occupied)
                    markCell(col: col, rowFromBottom: row + stepY, occupied: occupied)
                    col += stepX
                    row += stepY
                    tMaxX += tDeltaX
                    tMaxY += tDeltaY
                } else if nextTX < nextTY {
                    col += stepX
                    tMaxX += tDeltaX
                } else if canStepY {
                    row += stepY
                    tMaxY += tDeltaY
                } else {
                    break
                }
                markCell(col: col, rowFromBottom: row, occupied: occupied)
            }
            markCell(col: endCol, rowFromBottom: endRow, occupied: occupied)
        }

        func rasterizeTriangle2D(_ a: SIMD2<Double>, _ b: SIMD2<Double>, _ c: SIMD2<Double>, occupied: Bool) {
            // Always rasterize edges so vertical walls (zero 2D area) are never missed.
            rasterizeSegment2D(a, b, occupied: occupied)
            rasterizeSegment2D(b, c, occupied: occupied)
            rasterizeSegment2D(c, a, occupied: occupied)

            let area2 = (b.x - a.x) * (c.y - a.y) - (b.y - a.y) * (c.x - a.x)
            guard abs(area2) > 1e-10 else { return }

            let triMinX = min(a.x, min(b.x, c.x))
            let triMaxX = max(a.x, max(b.x, c.x))
            let triMinY = min(a.y, min(b.y, c.y))
            let triMaxY = max(a.y, max(b.y, c.y))

            let colStart = max(0, Int(floor((triMinX - originX) / resolution)))
            let colEnd = min(width - 1, Int(floor((triMaxX - originX) / resolution)))
            let rowStart = max(0, Int(floor((triMinY - originY) / resolution)))
            let rowEnd = min(height - 1, Int(floor((triMaxY - originY) / resolution)))
            guard colStart <= colEnd, rowStart <= rowEnd else { return }

            let invArea2 = 1.0 / area2
            for row in rowStart...rowEnd {
                let py = originY + (Double(row) + 0.5) * resolution
                for col in colStart...colEnd {
                    let px = originX + (Double(col) + 0.5) * resolution
                    let w0 = ((b.x - px) * (c.y - py) - (b.y - py) * (c.x - px)) * invArea2
                    let w1 = ((c.x - px) * (a.y - py) - (c.y - py) * (a.x - px)) * invArea2
                    let w2 = 1.0 - w0 - w1
                    if w0 >= -1e-6 && w1 >= -1e-6 && w2 >= -1e-6 {
                        markCell(col: col, rowFromBottom: row, occupied: occupied)
                    }
                }
            }
        }

        func rasterizeClippedPolygon(_ polygon: [SIMD3<Float>], occupied: Bool) {
            guard !polygon.isEmpty else { return }
            if polygon.count == 1 {
                rasterizeWorldPoint(x: Double(polygon[0].x), y: Double(polygon[0].y), occupied: occupied)
                return
            }
            if polygon.count == 2 {
                rasterizeSegment2D(
                    SIMD2(Double(polygon[0].x), Double(polygon[0].y)),
                    SIMD2(Double(polygon[1].x), Double(polygon[1].y)),
                    occupied: occupied
                )
                return
            }
            let p0 = SIMD2(Double(polygon[0].x), Double(polygon[0].y))
            for i in 1..<(polygon.count - 1) {
                let p1 = SIMD2(Double(polygon[i].x), Double(polygon[i].y))
                let p2 = SIMD2(Double(polygon[i + 1].x), Double(polygon[i + 1].y))
                rasterizeTriangle2D(p0, p1, p2, occupied: occupied)
            }
        }

        // Rasterize mesh triangles into floor (free) and obstacle height slice (occupied).
        for tri in leveledTriangles where tri.isFinite {
            let triMinZ = min(tri.a.z, min(tri.b.z, tri.c.z))
            let triMaxZ = max(tri.a.z, max(tri.b.z, tri.c.z))

            if triMaxZ >= floorMin && triMinZ <= floorMax {
                let clippedFloor = clipPolygonToZSlab([tri.a, tri.b, tri.c], zMin: floorMin, zMax: floorMax)
                rasterizeClippedPolygon(clippedFloor, occupied: false)
            }

            if triMaxZ >= obsMin && triMinZ <= obsMax {
                let clippedObstacle = clipPolygonToZSlab([tri.a, tri.b, tri.c], zMin: obsMin, zMax: obsMax)
                rasterizeClippedPolygon(clippedObstacle, occupied: true)
            }
        }

        // Incorporate LiDAR points when available.
        for pt in leveledPoints where isFiniteVec(pt.position) {
            let z = pt.position.z
            let x = Double(pt.position.x)
            let y = Double(pt.position.y)
            if z >= floorMin && z <= floorMax {
                rasterizeWorldPoint(x: x, y: y, occupied: false)
            }
            if pt.classification != floorClassID && pt.classification != ceilingClassID && z >= obsMin && z <= obsMax {
                rasterizeWorldPoint(x: x, y: y, occupied: true)
            }
        }

        // Combine masks: occupied always overrides free; untouched cells remain unknown.
        var pixels = [UInt8](repeating: GridValue.unknown, count: width * height)
        var occupiedCount = 0
        var freeCount = 0
        for i in 0..<(width * height) {
            if occupiedMask[i] {
                pixels[i] = GridValue.occupied
                occupiedCount += 1
            } else if freeMask[i] {
                pixels[i] = GridValue.free
                freeCount += 1
            }
        }

        return OccupancyGrid(
            width: width,
            height: height,
            resolution: resolution,
            originX: originX,
            originY: originY,
            pixels: pixels,
            occupiedCells: occupiedCount,
            freeCells: freeCount
        )
    }

    /// Clips a convex 3D polygon to the horizontal slab `zMin <= z <= zMax` via Sutherland-Hodgman.
    static func clipPolygonToZSlab(_ polygon: [SIMD3<Float>], zMin: Float, zMax: Float) -> [SIMD3<Float>] {
        let aboveMin = clipPolygon(polygon) { $0.z >= zMin } intersect: { a, b in
            let dz = b.z - a.z
            guard abs(dz) > 1e-12 else { return a }
            let t = (zMin - a.z) / dz
            return a + (b - a) * t
        }
        guard !aboveMin.isEmpty else { return [] }
        return clipPolygon(aboveMin) { $0.z <= zMax } intersect: { a, b in
            let dz = b.z - a.z
            guard abs(dz) > 1e-12 else { return a }
            let t = (zMax - a.z) / dz
            return a + (b - a) * t
        }
    }

    private static func clipPolygon(
        _ polygon: [SIMD3<Float>],
        isInside: (SIMD3<Float>) -> Bool,
        intersect: (SIMD3<Float>, SIMD3<Float>) -> SIMD3<Float>
    ) -> [SIMD3<Float>] {
        guard !polygon.isEmpty else { return [] }
        var output: [SIMD3<Float>] = []
        output.reserveCapacity(polygon.count + 1)
        var prev = polygon[polygon.count - 1]
        var prevInside = isInside(prev)
        for current in polygon {
            let currentInside = isInside(current)
            if currentInside {
                if !prevInside {
                    output.append(intersect(prev, current))
                }
                output.append(current)
            } else if prevInside {
                output.append(intersect(prev, current))
            }
            prev = current
            prevInside = currentInside
        }
        return output
    }

    // MARK: - Metric Binary STL Writer

    /// Writes a Z-up, metric (1 unit = 1 meter), floor-leveled binary STL mesh.
    @discardableResult
    static func writeBinarySTL(triangles: [Triangle], to url: URL) throws -> Int {
        guard triangles.count <= Int(UInt32.max) else { throw ExportError.tooManyTriangles }

        var header = Data("LiDAR Scanner Robotics Collision Mesh (meters, Z-up, floor z=0)".utf8)
        if header.count < 80 {
            header.append(Data(count: 80 - header.count))
        } else if header.count > 80 {
            header = header.prefix(80)
        }

        var data = Data()
        data.reserveCapacity(84 + triangles.count * 50)
        data.append(header)
        appendLE(UInt32(0), to: &data)

        var count: UInt32 = 0
        for tri in triangles {
            guard tri.isFinite, let normal = tri.unitNormal else { continue }
            guard count < UInt32.max else { throw ExportError.tooManyTriangles }
            for vec in [normal, tri.a, tri.b, tri.c] {
                appendLE(vec.x.bitPattern, to: &data)
                appendLE(vec.y.bitPattern, to: &data)
                appendLE(vec.z.bitPattern, to: &data)
            }
            appendLE(UInt16(0), to: &data)
            count += 1
        }
        guard count > 0 else { throw ExportError.emptyScan }

        var countLE = count.littleEndian
        withUnsafeBytes(of: &countLE) { bytes in
            data.replaceSubrange(80..<84, with: bytes)
        }
        try data.write(to: url, options: .atomic)
        return Int(count)
    }

    // MARK: - Scene Descriptors & README

    static func mujocoSceneXML(modelName: String, meshFilename: String = "room_collision.stl") -> String {
        let safeModel = xmlEscaped(modelName)
        let safeMesh = xmlEscaped(meshFilename)
        return """
        <mujoco model="\(safeModel)">
          <compiler angle="radian" meshdir="."/>
          <option gravity="0 0 -9.81" timestep="0.002"/>

          <visual>
            <headlight diffuse="0.6 0.6 0.6" ambient="0.3 0.3 0.3" specular="0 0 0"/>
          </visual>

          <asset>
            <texture type="skybox" builtin="gradient" rgb1="0.85 0.90 0.95" rgb2="0.45 0.55 0.65" width="512" height="512"/>
            <texture name="grid" type="2d" builtin="checker" rgb1="0.90 0.90 0.90" rgb2="0.82 0.82 0.82" width="512" height="512"/>
            <material name="floor_mat" texture="grid" texrepeat="10 10" reflectance="0.1"/>
            <material name="room_mat" rgba="0.78 0.78 0.80 1"/>
            <mesh name="room_mesh" file="\(safeMesh)" scale="1 1 1"/>
          </asset>

          <worldbody>
            <light pos="0 0 4" dir="0 0 -1" directional="true"/>
            <geom name="ground_plane" type="plane" size="0 0 0.05" pos="0 0 0" material="floor_mat"/>
            <body name="room" pos="0 0 0">
              <geom name="room_collision" type="mesh" mesh="room_mesh" material="room_mat"/>
            </body>
          </worldbody>
        </mujoco>
        """ + "\n"
    }

    static func urdfXML(robotName: String, meshFilename: String = "room_collision.stl") -> String {
        let safeName = xmlEscaped(robotName)
        let safeMesh = xmlEscaped(meshFilename)
        return """
        <?xml version="1.0"?>
        <robot name="\(safeName)">
          <link name="world"/>
          <link name="room_link">
            <visual>
              <origin xyz="0 0 0" rpy="0 0 0"/>
              <geometry>
                <mesh filename="\(safeMesh)" scale="1 1 1"/>
              </geometry>
              <material name="room_gray">
                <color rgba="0.78 0.78 0.80 1.0"/>
              </material>
            </visual>
            <collision>
              <origin xyz="0 0 0" rpy="0 0 0"/>
              <geometry>
                <mesh filename="\(safeMesh)" scale="1 1 1"/>
              </geometry>
            </collision>
          </link>
          <joint name="world_to_room" type="fixed">
            <parent link="world"/>
            <child link="room_link"/>
            <origin xyz="0 0 0" rpy="0 0 0"/>
          </joint>
        </robot>
        """ + "\n"
    }

    static func readme(
        scanName: String,
        grid: OccupancyGrid,
        options: Options,
        triangleCount: Int
    ) -> String {
        let resCM = String(format: "%.1f", grid.resolution * 100.0)
        let sliceMin = String(format: "%.2f", options.obstacleMinHeight)
        let sliceMax = String(format: "%.2f", options.obstacleMaxHeight)
        return """
        Export for Robotics — \(scanName)
        ================================================

        Coordinate Frame
        - Units: meters (metric scale)
        - Axes: right-handed Z-up (+Z is up)
        - Floor: leveled at z = 0.0 m
        - Alignment: map.yaml origin and the 3D scene share the same world frame.

        Included Files
        1. 2D Navigation Map (ROS 2 / Nav2)
           - map.pgm: \(grid.width) x \(grid.height) px grayscale occupancy grid (\(resCM) cm/px)
             (black = obstacle in \(sliceMin)–\(sliceMax) m slice, white = free floor, gray = unknown)
           - map.yaml: Nav2 map_server metadata (trinary mode, metric resolution and origin)

        2. 3D Physics Simulation Scene (Z-up, floor at z = 0)
           - room_collision.stl: metric Z-up collision mesh (\(triangleCount) triangles)
           - scene.xml: MuJoCo MJCF scene with ground plane at z = 0 and room mesh
           - room.urdf: fixed-base URDF for ROS 2, Gazebo, PyBullet, and NVIDIA Isaac Sim

        Quick Start
        -----------
        ROS 2 / Nav2 (2D Map Server):
          ros2 run nav2_map_server map_server --ros-args -p yaml_filename:=map.yaml
          ros2 lifecycle set /map_server configure
          ros2 lifecycle set /map_server activate

        MuJoCo:
          python3 -m mujoco.viewer --mjcf=scene.xml
          (Note: MuJoCo collides raw meshes as convex hulls by default. For concave
           interior navigation, decompose room_collision.stl with CoACD / obj2mjcf.)

        NVIDIA Isaac Sim:
          File -> Import -> select room.urdf
          Enable "Fix Base Link" (static environment); units are already meters, Z-up.
        """ + "\n"
    }

    // MARK: - Helpers

    static func sanitizedIdentifier(_ raw: String) -> String {
        let mapped = raw.unicodeScalars.map { scalar -> Character in
            let isAlnum = CharacterSet.alphanumerics.contains(scalar)
            return isAlnum ? Character(scalar) : "_"
        }
        let collapsed = String(mapped)
            .split(separator: "_", omittingEmptySubsequences: true)
            .joined(separator: "_")
        if collapsed.isEmpty { return "room_scene" }
        if let first = collapsed.first, first.isNumber { return "room_" + collapsed }
        return collapsed
    }

    private static func xmlEscaped(_ string: String) -> String {
        string
            .replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
            .replacingOccurrences(of: "'", with: "&apos;")
    }

    private static func isFiniteVec(_ v: SIMD3<Float>) -> Bool {
        v.x.isFinite && v.y.isFinite && v.z.isFinite
    }

    private static func crossProduct(_ u: SIMD3<Float>, _ v: SIMD3<Float>) -> SIMD3<Float> {
        SIMD3<Float>(
            u.y * v.z - u.z * v.y,
            u.z * v.x - u.x * v.z,
            u.x * v.y - u.y * v.x
        )
    }

    private static func lengthOf(_ v: SIMD3<Float>) -> Float {
        (v.x * v.x + v.y * v.y + v.z * v.z).squareRoot()
    }

    private static func appendLE<T: FixedWidthInteger>(_ value: T, to data: inout Data) {
        var little = value.littleEndian
        withUnsafeBytes(of: &little) { data.append(contentsOf: $0) }
    }

    private static func formatDouble(_ value: Double) -> String {
        let clean = abs(value) < 1e-9 ? 0.0 : value
        return String(format: "%.6f", clean)
    }
}
