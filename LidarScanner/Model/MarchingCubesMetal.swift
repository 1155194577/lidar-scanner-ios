import Metal
import simd

/// Marching cubes on the GPU, producing the same mesh topology as `MarchingCubes.extract`
/// (same tables, same winding) without the CPU's shared-edge deduplication: STL is a triangle
/// soup, so duplicated vertices along cell borders cost memory, not correctness. Returns `nil`
/// when Metal or the kernels are unavailable (simulator, CI); callers fall back to the CPU.
enum MetalMarchingCubes {
    private static let device = MTLCreateSystemDefaultDevice()

    static var isSupported: Bool { device != nil }

    static func extract(_ values: [Float], resolution n: Int, isovalue: Float,
                        lower: Float, upper: Float) -> MarchingCubes.Mesh? {
        guard n >= 2, values.count == n * n * n, let device else { return nil }
        guard let library = device.makeDefaultLibrary(),
              let countFunction = library.makeFunction(name: "marchingCubesCount"),
              let fillFunction = library.makeFunction(name: "marchingCubesFill"),
              let queue = device.makeCommandQueue(),
              let countPipeline = try? device.makeComputePipelineState(function: countFunction),
              let fillPipeline = try? device.makeComputePipelineState(function: fillFunction) else { return nil }

        // The 256-entry triangle table flattened to 15 edge indices per case (the longest case),
        // plus the per-case triangle count and the (a, b) corner pairs of the 12 grid edges.
        var triangleTable = [UInt8](repeating: 0, count: 256 * 15)
        var triangleCounts = [UInt8](repeating: 0, count: 256)
        for (caseIndex, triangles) in MarchingCubes.triangleTable.enumerated() {
            triangleCounts[caseIndex] = UInt8(triangles.count / 3)
            for (offset, edge) in triangles.enumerated() {
                triangleTable[caseIndex * 15 + offset] = UInt8(edge)
            }
        }
        var edgeCorners = [UInt8]()
        edgeCorners.reserveCapacity(MarchingCubes.edges.count * 2)
        for (a, b) in MarchingCubes.edges {
            edgeCorners.append(UInt8(a))
            edgeCorners.append(UInt8(b))
        }

        guard let valuesBuffer = device.makeBuffer(bytes: values, length: values.count * MemoryLayout<Float>.stride),
              let triangleTableBuffer = device.makeBuffer(bytes: triangleTable, length: triangleTable.count),
              let countsBuffer = device.makeBuffer(bytes: triangleCounts, length: triangleCounts.count),
              let edgeCornersBuffer = device.makeBuffer(bytes: edgeCorners, length: edgeCorners.count),
              let totalBuffer = device.makeBuffer(length: MemoryLayout<UInt32>.size),
              let cursorBuffer = device.makeBuffer(length: MemoryLayout<UInt32>.size) else { return nil }
        memset(totalBuffer.contents(), 0, MemoryLayout<UInt32>.size)
        memset(cursorBuffer.contents(), 0, MemoryLayout<UInt32>.size)

        let cells = (n - 1) * (n - 1) * (n - 1)
        let threadgroups = MTLSize(width: (cells + 63) / 64, height: 1, depth: 1)
        let threadgroupSize = MTLSize(width: 64, height: 1, depth: 1)
        var n32 = UInt32(n)
        var iso = isovalue
        var lowerValue = lower
        var step = (upper - lower) / Float(n - 1)

        /// Encodes one kernel pass and waits for it; returns false if the GPU work failed.
        func run(_ pipeline: MTLComputePipelineState, _ setBuffers: (MTLComputeCommandEncoder) -> Void) -> Bool {
            guard let commandBuffer = queue.makeCommandBuffer(),
                  let encoder = commandBuffer.makeComputeCommandEncoder() else { return false }
            encoder.setComputePipelineState(pipeline)
            setBuffers(encoder)
            encoder.dispatchThreadgroups(threadgroups, threadsPerThreadgroup: threadgroupSize)
            encoder.endEncoding()
            commandBuffer.commit()
            commandBuffer.waitUntilCompleted()
            return commandBuffer.status == .completed
        }

        let counted = run(countPipeline) { encoder in
            encoder.setBuffer(valuesBuffer, offset: 0, index: 0)
            encoder.setBuffer(countsBuffer, offset: 0, index: 1)
            encoder.setBuffer(totalBuffer, offset: 0, index: 2)
            encoder.setBytes(&n32, length: MemoryLayout<UInt32>.size, index: 3)
            encoder.setBytes(&iso, length: MemoryLayout<Float>.size, index: 4)
        }
        guard counted else { return nil }

        let triangleTotal = Int(totalBuffer.contents().assumingMemoryBound(to: UInt32.self).pointee)
        guard triangleTotal > 0 else { return MarchingCubes.Mesh() }
        guard let verticesBuffer = device.makeBuffer(length: triangleTotal * 9 * MemoryLayout<Float>.stride),
              let indicesBuffer = device.makeBuffer(length: triangleTotal * 3 * MemoryLayout<UInt32>.stride) else { return nil }

        let filled = run(fillPipeline) { encoder in
            encoder.setBuffer(valuesBuffer, offset: 0, index: 0)
            encoder.setBuffer(triangleTableBuffer, offset: 0, index: 1)
            encoder.setBuffer(countsBuffer, offset: 0, index: 2)
            encoder.setBuffer(edgeCornersBuffer, offset: 0, index: 3)
            encoder.setBuffer(verticesBuffer, offset: 0, index: 4)
            encoder.setBuffer(indicesBuffer, offset: 0, index: 5)
            encoder.setBuffer(cursorBuffer, offset: 0, index: 6)
            encoder.setBytes(&n32, length: MemoryLayout<UInt32>.size, index: 7)
            encoder.setBytes(&iso, length: MemoryLayout<Float>.size, index: 8)
            encoder.setBytes(&lowerValue, length: MemoryLayout<Float>.size, index: 9)
            encoder.setBytes(&step, length: MemoryLayout<Float>.size, index: 10)
        }
        guard filled else { return nil }

        let floats = UnsafeBufferPointer<Float>(start: verticesBuffer.contents().assumingMemoryBound(to: Float.self),
                                                count: triangleTotal * 9)
        let indices = UnsafeBufferPointer<UInt32>(start: indicesBuffer.contents().assumingMemoryBound(to: UInt32.self),
                                                  count: triangleTotal * 3)
        var positions = [SIMD3<Float>]()
        positions.reserveCapacity(triangleTotal * 3)
        for vertex in 0..<(triangleTotal * 3) {
            positions.append(SIMD3(floats[vertex * 3], floats[vertex * 3 + 1], floats[vertex * 3 + 2]))
        }
        return MarchingCubes.Mesh(positions: positions, indices: [UInt32](indices))
    }
}
