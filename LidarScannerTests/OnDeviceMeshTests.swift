import XCTest
@testable import LidarScanner

final class OnDeviceMeshTests: XCTestCase {
    func testGLBPreservesIndexedColoursAndOrientation() throws {
        let surface = MarchingCubes.Mesh(positions: [SIMD3(0, 0, 0), SIMD3(1, 0, 0), SIMD3(0, 2, 3)],
                                        indices: [2, 0, 1])
        let colours: [SIMD3<Float>] = [SIMD3(1, 0, 0), SIMD3(0, 1, 0), SIMD3(0, 0, 1)]
        let bytes = try ColourMesh(surface: surface, colours: colours).glb()
        let decoded = try XCTUnwrap(ColourMesh.readGLB(bytes))
        XCTAssertEqual(decoded.surface.positions, surface.positions)
        XCTAssertEqual(decoded.surface.indices, surface.indices)
        XCTAssertEqual(decoded.colours, colours)
        XCTAssertNil(ColourMesh.readGLB(Data(bytes.dropLast())))
    }

    private func signedVolume(_ mesh: MarchingCubes.Mesh) -> Float {
        var volume: Float = 0
        for i in stride(from: 0, to: mesh.indices.count, by: 3) {
            let a = mesh.positions[Int(mesh.indices[i])], b = mesh.positions[Int(mesh.indices[i + 1])]
            let c = mesh.positions[Int(mesh.indices[i + 2])]
            volume += (a * SIMD3(b.y * c.z - b.z * c.y, b.z * c.x - b.x * c.z, b.x * c.y - b.y * c.x)).sum() / 6
        }
        return volume
    }

    func testMarchingCubesSphereIsClosedAndFacesOutward() {
        let n = 64, radius: Float = 0.5
        var values = [Float](repeating: 0, count: n * n * n)
        for x in 0..<n { for y in 0..<n { for z in 0..<n {
            let p = SIMD3<Float>(Float(x), Float(y), Float(z)) / Float(n - 1) * 2 - 1
            values[(x * n + y) * n + z] = radius - (p * p).sum().squareRoot()
        } } }
        let mesh = MarchingCubes.extract(values, resolution: n, isovalue: 0, lower: -1, upper: 1)
        let expected = 4 / 3 * Float.pi * radius * radius * radius
        XCTAssertEqual(signedVolume(mesh), expected, accuracy: expected * 0.02)
        var uses: [UInt64: Int] = [:]
        for i in stride(from: 0, to: mesh.indices.count, by: 3) {
            let t = mesh.indices[i..<(i + 3)].map(UInt64.init)
            for (a, b) in [(t[0], t[1]), (t[1], t[2]), (t[2], t[0])] { uses[min(a, b) << 32 | max(a, b), default: 0] += 1 }
        }
        XCTAssertTrue(uses.values.allSatisfy { $0 == 2 })
    }

    func testFittedMeshStandsOnBedAtMeasuredHeight() {
        let tetra = MarchingCubes.Mesh(positions: [SIMD3(0, 0, -0.5), SIMD3(1, 0, -0.5), SIMD3(0, 1, -0.5), SIMD3(0, 0, 0.5)],
                                       indices: [0, 2, 1, 0, 1, 3, 0, 3, 2, 1, 2, 3])
        let fitted = PrintableMesh.fitted(tetra, heightMM: 120)
        XCTAssertEqual(fitted.positions.map(\.z).min()!, 0, accuracy: 1e-4)
        XCTAssertEqual(fitted.positions.map(\.z).max()!, 120, accuracy: 1e-3)
        XCTAssertEqual(fitted.positions.map(\.x).max()! + fitted.positions.map(\.x).min()!, 0, accuracy: 1e-3)
        let stl = PrintableMesh.stl(fitted)
        XCTAssertEqual(stl.count, 84 + 4 * 50)
        XCTAssertEqual(stl[80..<84], Data([4, 0, 0, 0]))
    }

    func testPreferredQuantizationFollowsDeviceMemory() {
        // 8 GB-class devices (iPhone 15 Pro / A17 Pro) get full-precision fp16; smaller ones get int8.
        XCTAssertEqual(OnDeviceModelStore.preferredQuantization(physicalMemory: 8 << 30), "fp16")
        XCTAssertEqual(OnDeviceModelStore.preferredQuantization(physicalMemory: 7 << 30), "fp16")
        XCTAssertEqual(OnDeviceModelStore.preferredQuantization(physicalMemory: 6 << 30), "int8")
        XCTAssertEqual(OnDeviceModelStore.preferredQuantization(physicalMemory: 4 << 30), "int8")
        XCTAssertEqual(OnDeviceModelStore.fallbackQuantization, "int8")
    }

    func testDownloadSizeMatchesQuantization() {
        XCTAssertEqual(OnDeviceModelStore.downloadMB(for: "int8"), 411)
        XCTAssertEqual(OnDeviceModelStore.downloadMB(for: "fp16"), 822)
        XCTAssertEqual(OnDeviceModelStore.downloadMB, OnDeviceModelStore.downloadMB(for: OnDeviceModelStore.preferredQuantization))
    }

    func testMetalMarchingCubesMatchesCPU() throws {
        guard MetalMarchingCubes.isSupported else { throw XCTSkip("No Metal device on this runner") }
        let n = 48, radius: Float = 0.5
        var values = [Float](repeating: 0, count: n * n * n)
        for x in 0..<n { for y in 0..<n { for z in 0..<n {
            let p = SIMD3<Float>(Float(x), Float(y), Float(z)) / Float(n - 1) * 2 - 1
            values[(x * n + y) * n + z] = radius - (p * p).sum().squareRoot()
        } } }
        guard let gpu = MetalMarchingCubes.extract(values, resolution: n, isovalue: 0, lower: -1, upper: 1) else {
            throw XCTSkip("Metal kernels unavailable on this runner")
        }
        let cpu = MarchingCubes.extract(values, resolution: n, isovalue: 0, lower: -1, upper: 1)
        // Same tables and same crossing rule, so the per-cell triangle counts match exactly.
        XCTAssertEqual(gpu.indices.count, cpu.indices.count)
        // Winding matches: the un-welded soup has the same signed volume as the welded CPU mesh.
        XCTAssertEqual(signedVolume(gpu), signedVolume(cpu), accuracy: abs(signedVolume(cpu)) * 0.001)
        // Same geometry: every GPU soup vertex sits on a CPU welded vertex (a crossing grid edge),
        // repeated once per incident triangle. Rounding to 1/256 with a one-step tolerance absorbs
        // the GPU's fused multiply-add differences.
        func rounded(_ mesh: MarchingCubes.Mesh) -> Set<SIMD3<Float>> {
            Set(mesh.positions.map { SIMD3(($0.x * 256).rounded(), ($0.y * 256).rounded(), ($0.z * 256).rounded()) })
        }
        let cpuPoints = rounded(cpu)
        for gpuPoint in rounded(gpu) {
            let hit = (-1...1).contains { dx in
                (-1...1).contains { dy in
                    (-1...1).contains { dz in cpuPoints.contains(gpuPoint + SIMD3(Float(dx), Float(dy), Float(dz))) }
                }
            }
            XCTAssertTrue(hit, "GPU vertex \(gpuPoint) has no CPU counterpart")
        }
    }

    func testPrintJobDecodesWithoutOnDeviceFlag() throws {
        let job = PrintJob(id: "a", name: "Old", kind: "photo", baseURL: "https://print.invalid")
        var json = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(job)) as? [String: Any])
        XCTAssertEqual(json["onDevice"] as? Bool, false)
        json.removeValue(forKey: "onDevice")
        let decoded = try JSONDecoder().decode(PrintJob.self, from: JSONSerialization.data(withJSONObject: json))
        XCTAssertFalse(decoded.onDevice)
    }
}
