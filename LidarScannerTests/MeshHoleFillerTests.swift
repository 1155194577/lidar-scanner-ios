import XCTest
import simd
@testable import LidarScanner

final class MeshHoleFillerTests: XCTestCase {
    func testFillClosesCubeWithMissingTopFace() {
        let (positions, triangles) = Self.cubeWithoutTopFace()

        let result = MeshHoleFiller.fill(positions: positions, triangles: triangles)

        XCTAssertEqual(result.filledLoopCount, 1)
        XCTAssertEqual(result.triangles.count, 12)
        XCTAssertTrue(Self.isClosed(result))
        XCTAssertEqual(result.positions.count, 8)

        for (i, j, k) in result.triangles.suffix(2) {
            let a = result.positions[i], b = result.positions[j], c = result.positions[k]
            let normal = simd_cross(b - a, c - a)
            XCTAssertEqual(normal.x, 0, accuracy: 0.001)
            XCTAssertEqual(normal.y, 4, accuracy: 0.001)
            XCTAssertEqual(normal.z, 0, accuracy: 0.001)
        }
    }

    func testWatertightMeshIsLeftUnchanged() {
        let (positions, triangles) = Self.cube()

        let result = MeshHoleFiller.fill(positions: positions, triangles: triangles)

        XCTAssertEqual(result.filledLoopCount, 0)
        XCTAssertEqual(result.triangles.count, triangles.count)
        XCTAssertTrue(Self.isClosed(result))
    }

    func testFillClosesTranslatedMeshWithInvalidVerticesAndFaces() {
        let (positions, triangles) = Self.cubeWithoutTopFace()
        let translated = positions.map { $0 + SIMD3<Float>(100_000, 0, 0) }
        let result = MeshHoleFiller.fill(
            positions: translated + [SIMD3(.nan, 0, 0), (translated[3] + translated[7]) / 2],
            triangles: triangles + [(3, 7, 8), (3, 7, 9)]
        )

        XCTAssertEqual(result.filledLoopCount, 1)
        XCTAssertEqual(result.triangles.count, 12)
        XCTAssertTrue(Self.isClosed(result))
    }

    func testFillInterpolatesConcaveLoopWithoutAddingVertices() {
        // An L-shaped prism with its top cap missing: one concave 6-vertex boundary loop.
        let polygon: [SIMD2<Float>] = [
            SIMD2(0, 0), SIMD2(2, 0), SIMD2(2, 1), SIMD2(1, 1), SIMD2(1, 2), SIMD2(0, 2),
        ]
        var positions: [SIMD3<Float>] = polygon.map { SIMD3($0.x, $0.y, 0) }
        positions += polygon.map { SIMD3($0.x, $0.y, 1) }
        var triangles: [(Int, Int, Int)] = [(2, 1, 0), (3, 2, 0), (4, 3, 0), (5, 4, 0)]
        for index in 0..<6 {
            let next = (index + 1) % 6
            triangles.append((index, next, next + 6))
            triangles.append((index, next + 6, index + 6))
        }

        let result = MeshHoleFiller.fill(positions: positions, triangles: triangles)

        XCTAssertEqual(result.filledLoopCount, 1)
        XCTAssertEqual(result.triangles.count, triangles.count + 4)
        XCTAssertEqual(result.positions.count, 12, "the planar loop needs no extra vertices")
        XCTAssertTrue(Self.isClosed(result))
        for (i, j, k) in result.triangles.suffix(4) {
            let a = result.positions[i], b = result.positions[j], c = result.positions[k]
            XCTAssertEqual(a.z, 1, accuracy: 0.001)
            XCTAssertEqual(b.z, 1, accuracy: 0.001)
            XCTAssertEqual(c.z, 1, accuracy: 0.001)
            let normal = simd_cross(b - a, c - a)
            XCTAssertGreaterThan(normal.z, 0, "fill must face the same way as the walls below it")
        }
    }

    func testFillClosesNonPlanarLoop() {
        // Four side walls over a warped base: the base loop is not planar.
        let base: [SIMD3<Float>] = [
            SIMD3(0, 0, 0), SIMD3(1, 0, 0.3), SIMD3(1, 1, 0), SIMD3(0, 1, 0.3),
        ]
        let apex = SIMD3<Float>(0.5, 0.5, 1)
        let positions = base + [apex]
        let triangles: [(Int, Int, Int)] = [(0, 1, 4), (1, 2, 4), (2, 3, 4), (3, 0, 4)]

        let result = MeshHoleFiller.fill(positions: positions, triangles: triangles)

        XCTAssertEqual(result.filledLoopCount, 1)
        XCTAssertGreaterThanOrEqual(result.triangles.count, 6)
        XCTAssertTrue(Self.isClosed(result))
    }

    func testEarClipHandlesClockwiseAndConcavePolygons() {
        let convex: [SIMD2<Float>] = [SIMD2(0, 0), SIMD2(2, 0), SIMD2(2, 2), SIMD2(0, 2)]
        XCTAssertEqual(MeshHoleFiller.earClip(convex)?.count, 2)

        let clockwise = Array(convex.reversed())
        let clockwiseResult = MeshHoleFiller.earClip(clockwise)
        XCTAssertEqual(clockwiseResult?.count, 2)
        for (triangles, points, expectedSign) in [(MeshHoleFiller.earClip(convex), convex, Float(1)),
                                                  (clockwiseResult, clockwise, Float(-1))] {
            guard let triangles else { continue }
            let signedArea = triangles.map { i, j, k -> Float in
                let a = points[i], b = points[j], c = points[k]
                return (b.x - a.x) * (c.y - a.y) - (b.y - a.y) * (c.x - a.x)
            }.reduce(0, +)
            XCTAssertEqual(signedArea * expectedSign, 8, accuracy: 0.001, "orientation must be preserved")
        }

        let concave: [SIMD2<Float>] = [
            SIMD2(0, 0), SIMD2(2, 0), SIMD2(2, 1), SIMD2(1, 1), SIMD2(1, 2), SIMD2(0, 2),
        ]
        XCTAssertEqual(MeshHoleFiller.earClip(concave)?.count, 4)

        XCTAssertNil(MeshHoleFiller.earClip([SIMD2(0, 0), SIMD2(1, 0), SIMD2(2, 0)]))
        XCTAssertNil(MeshHoleFiller.earClip([]))
    }

    func testExportFilledSTLClosesSampleAndKeepsClosedSampleUnchanged() async throws {
        for (name, originalTriangleCount) in [("OpenBox", 10), ("ClosedBox", 12)] {
            let source = try XCTUnwrap(Bundle(for: Self.self).url(forResource: name, withExtension: "usdz"))
            let original = try await STLExporter.export(source)
            let file = try await MeshHoleFiller.exportFilledSTL(from: source)
            XCTAssertEqual(file.url.lastPathComponent, "\(name) (filled).stl")
            XCTAssertEqual(try Data(contentsOf: original.url).count, 84 + originalTriangleCount * 50)
            XCTAssertEqual(try Data(contentsOf: file.url).count, 84 + 12 * 50, name)
        }
    }

    func testExportFilledSTLThrowsWhenCancelled() async throws {
        let source = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "OpenBox", withExtension: "usdz"))
        let (started, signalStarted) = AsyncStream<Void>.makeStream()
        let (release, resumeWorker) = AsyncStream<Void>.makeStream()
        let export = Task {
            defer { signalStarted.finish() }
            return try await MeshHoleFiller.exportFilledSTL(from: source) {
                signalStarted.yield(())
                var gate = release.makeAsyncIterator()
                _ = await gate.next()
            }
        }
        var workerStarted = started.makeAsyncIterator()
        let signal = await workerStarted.next()
        XCTAssertNotNil(signal, "Export finished before the worker started")
        export.cancel()
        resumeWorker.finish()

        do {
            _ = try await export.value
            XCTFail("Cancelled export returned an STL file")
        } catch is CancellationError {
        }
    }

    private static func cube() -> ([SIMD3<Float>], [(Int, Int, Int)]) {
        let corners: [SIMD3<Float>] = [
            SIMD3(-1, -1, -1), SIMD3(1, -1, -1), SIMD3(1, 1, -1), SIMD3(-1, 1, -1),
            SIMD3(-1, -1, 1), SIMD3(1, -1, 1), SIMD3(1, 1, 1), SIMD3(-1, 1, 1),
        ]
        let faces: [[Int]] = [
            [1, 0, 3, 2], [4, 5, 6, 7], [0, 4, 7, 3], [5, 1, 2, 6], [3, 7, 6, 2], [0, 1, 5, 4],
        ]
        var triangles: [(Int, Int, Int)] = []
        for face in faces {
            triangles.append((face[0], face[1], face[2]))
            triangles.append((face[0], face[2], face[3]))
        }
        return (corners, triangles)
    }

    private static func cubeWithoutTopFace() -> ([SIMD3<Float>], [(Int, Int, Int)]) {
        let (positions, triangles) = cube()
        return (positions, triangles.filter { i, j, k in
            [i, j, k].contains { positions[$0].y < 1 }
        })
    }

    private static func isClosed(_ result: MeshHoleFiller.Result) -> Bool {
        var uses: [Set<Int>: Int] = [:]
        for (i, j, k) in result.triangles {
            for edge in [Set([i, j]), Set([j, k]), Set([k, i])] {
                uses[edge, default: 0] += 1
            }
        }
        return uses.values.allSatisfy { $0 == 2 }
    }
}
