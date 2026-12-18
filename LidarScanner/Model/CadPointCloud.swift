import Foundation
import simd

/// Fuses LiDAR depth frames with their camera poses into one coloured point cloud.
enum CadPointCloud {
    struct Sample: Equatable {
        var position: SIMD3<Float>
        var color: SIMD3<UInt8>
    }

    struct FrameInput {
        /// LiDAR depth in metres, row-major, `width` x `height`.
        var depth: [Float32]
        var confidence: [UInt8]?
        var width: Int
        var height: Int
        /// Pinhole intrinsics for the depth map's own pixel grid.
        var intrinsics: CameraIntrinsics
        /// Column-major camera-to-world, ARKit world (+Y up), OpenGL camera axes.
        var pose: [Float]
        /// Size of the stored camera image that `imageColor` indexes.
        var imageWidth: Int
        var imageHeight: Int
        /// RGB for a pixel of the camera image.
        var imageColor: (Int, Int) -> SIMD3<UInt8>
    }

    /// Back-projects one depth frame into world space (+Y up), dropping zero, negative, non-finite
    /// or no-reading (confidence 255) pixels, and samples each point's colour from the image.
    static func points(from frame: FrameInput) -> [Sample] {
        let width = frame.width
        let height = frame.height
        let intrinsics = frame.intrinsics
        guard width > 0, height > 0, intrinsics.fx != 0, intrinsics.fy != 0,
              frame.depth.count >= width * height, frame.pose.count == 16 else { return [] }

        let pose = simd_float4x4(columns: (
            SIMD4<Float>(frame.pose[0], frame.pose[1], frame.pose[2], frame.pose[3]),
            SIMD4<Float>(frame.pose[4], frame.pose[5], frame.pose[6], frame.pose[7]),
            SIMD4<Float>(frame.pose[8], frame.pose[9], frame.pose[10], frame.pose[11]),
            SIMD4<Float>(frame.pose[12], frame.pose[13], frame.pose[14], frame.pose[15])
        ))
        let fx = Float(intrinsics.fx)
        let fy = Float(intrinsics.fy)
        let cx = Float(intrinsics.cx)
        let cy = Float(intrinsics.cy)

        var result: [Sample] = []
        result.reserveCapacity(width * height)
        for v in 0..<height {
            for u in 0..<width {
                let index = v * width + u
                let depth = frame.depth[index]
                guard depth > 0, depth.isFinite else { continue }
                if let confidence = frame.confidence {
                    guard index < confidence.count else { continue }
                    let level = confidence[index]
                    guard level > 0, level < 255 else { continue }
                }
                // OpenGL camera axes: x right, y up, z towards the viewer.
                let camera = SIMD3<Float>((Float(u) + 0.5 - cx) / fx * depth,
                                          -(Float(v) + 0.5 - cy) / fy * depth,
                                          -depth)
                let world = pose * SIMD4<Float>(camera.x, camera.y, camera.z, 1)
                let position = SIMD3<Float>(world.x, world.y, world.z)
                guard position.x.isFinite, position.y.isFinite, position.z.isFinite else { continue }
                result.append(Sample(position: position, color: color(at: u, v: v, in: frame)))
            }
        }
        return result
    }

    /// ARKit's +Y-up world to the CAD +Z-up convention: (x, y, z) -> (x, z, -y).
    static func zUp(_ point: SIMD3<Float>) -> SIMD3<Float> {
        [point.x, point.z, -point.y]
    }

    /// Accumulates samples into a voxel grid without keeping every sample in memory.
    struct VoxelGrid {
        private struct Index: Hashable {
            var x: Int32
            var y: Int32
            var z: Int32
        }

        private struct Accumulator {
            var position = SIMD3<Double>.zero
            var color = SIMD3<Double>.zero
            var count = 0
        }

        private let size: Float
        private var voxels: [Index: Accumulator] = [:]

        init(size: Float) {
            self.size = size > 0 ? size : 0.01
        }

        mutating func add(_ samples: [Sample]) {
            for sample in samples {
                guard let index = voxelIndex(sample.position) else { continue }
                var accumulator = voxels[index] ?? Accumulator()
                accumulator.position += SIMD3<Double>(Double(sample.position.x),
                                                     Double(sample.position.y),
                                                     Double(sample.position.z))
                accumulator.color += SIMD3<Double>(Double(sample.color.x),
                                                  Double(sample.color.y),
                                                  Double(sample.color.z))
                accumulator.count += 1
                voxels[index] = accumulator
            }
        }

        /// One averaged sample per occupied voxel, sorted by voxel index (x, then y, then z).
        func result() -> [Sample] {
            voxels.keys.sorted { ($0.x, $0.y, $0.z) < ($1.x, $1.y, $1.z) }.compactMap { key in
                guard let accumulator = voxels[key], accumulator.count > 0 else { return nil }
                let count = Double(accumulator.count)
                let position = accumulator.position / count
                let color = accumulator.color / count
                return Sample(position: SIMD3<Float>(Float(position.x), Float(position.y), Float(position.z)),
                              color: SIMD3<UInt8>(channel(color.x), channel(color.y), channel(color.z)))
            }
        }

        private func voxelIndex(_ position: SIMD3<Float>) -> Index? {
            let scaled = position / size
            guard scaled.x.isFinite, scaled.y.isFinite, scaled.z.isFinite else { return nil }
            func index(_ value: Float) -> Int32 {
                Int32(min(max(Double(value.rounded(.down)), Double(Int32.min)), Double(Int32.max)))
            }
            return Index(x: index(scaled.x), y: index(scaled.y), z: index(scaled.z))
        }

        private func channel(_ value: Double) -> UInt8 {
            UInt8(min(max(value.rounded(), 0), 255))
        }
    }

    /// Convenience: voxelize a fixed array.
    static func voxelized(_ samples: [Sample], voxelSize: Float) -> [Sample] {
        var grid = VoxelGrid(size: voxelSize)
        grid.add(samples)
        return grid.result()
    }

    enum WriteError: LocalizedError {
        case cannotCreate
    }

    /// Binary little-endian PLY in the CAD convention (metres, Z-up):
    /// x y z float, red green blue uchar per vertex.
    static func writePLY(_ samples: [Sample], to url: URL) throws {
        try? FileManager.default.removeItem(at: url)
        guard FileManager.default.createFile(atPath: url.path, contents: nil) else {
            throw WriteError.cannotCreate
        }
        let file: FileHandle
        do {
            file = try FileHandle(forWritingTo: url)
        } catch {
            throw WriteError.cannotCreate
        }
        do {
            var buffer = Data()
            buffer.reserveCapacity(64 * 1024)
            buffer.append(contentsOf: header(samples.count).utf8)
            for sample in samples {
                let point = zUp(sample.position)
                buffer.appendLE(point.x.bitPattern)
                buffer.appendLE(point.y.bitPattern)
                buffer.appendLE(point.z.bitPattern)
                buffer.append(contentsOf: [sample.color.x, sample.color.y, sample.color.z])
                if buffer.count >= 64 * 1024 {
                    try file.write(contentsOf: buffer)
                    buffer.removeAll(keepingCapacity: true)
                }
            }
            if !buffer.isEmpty { try file.write(contentsOf: buffer) }
            try file.close()
        } catch {
            try? file.close()
            try? FileManager.default.removeItem(at: url)
            throw error
        }
    }

    private static func header(_ count: Int) -> String {
        """
        ply
        format binary_little_endian 1.0
        element vertex \(count)
        property float x
        property float y
        property float z
        property uchar red
        property uchar green
        property uchar blue
        end_header

        """
    }

    private static func color(at u: Int, v: Int, in frame: FrameInput) -> SIMD3<UInt8> {
        guard frame.imageWidth > 0, frame.imageHeight > 0 else { return .zero }
        func imageIndex(_ value: Int, _ count: Int, _ imageCount: Int) -> Int {
            let mapped = (Float(value) + 0.5) * Float(imageCount) / Float(count) - 0.5
            return min(max(Int(mapped.rounded()), 0), imageCount - 1)
        }
        return frame.imageColor(imageIndex(u, frame.width, frame.imageWidth),
                                imageIndex(v, frame.height, frame.imageHeight))
    }
}
