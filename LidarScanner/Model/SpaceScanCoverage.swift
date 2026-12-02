import simd

enum SpaceScanCoverage {
    static let maximumDistance: Float = 4

    struct Shot: Sendable {
        let transform: simd_float4x4
        let time: Double

        var location: SIMD3<Float> { xyz(transform.columns.3) }
    }

    struct Depth: Sendable {
        let width: Int
        let height: Int
        let metres: [Float]

        static func downsample(width sourceWidth: Int, height sourceHeight: Int,
                               sample: (Int, Int) -> Float) -> Self? {
            guard sourceWidth > 0, sourceHeight > 0 else { return nil }
            let width = min(sourceWidth, 64)
            let height = min(sourceHeight, 48)
            var metres: [Float] = []
            metres.reserveCapacity(width * height)
            for y in 0..<height {
                let top = y * sourceHeight / height
                let bottom = ((y + 1) * sourceHeight + height - 1) / height
                for x in 0..<width {
                    let left = x * sourceWidth / width
                    let right = ((x + 1) * sourceWidth + width - 1) / width
                    var nearest = Float.infinity
                    for row in top..<bottom {
                        for col in left..<right {
                            let value = sample(col, row)
                            if value.isFinite && value > 0 { nearest = min(nearest, value) }
                        }
                    }
                    metres.append(nearest)
                }
            }
            return Self(width: width, height: height, metres: metres)
        }

        func distance(at uv: SIMD2<Float>) -> Float? {
            let x = min(Int(uv.x * Float(width)), width - 1)
            let y = min(Int(uv.y * Float(height)), height - 1)
            let value = metres[y * width + x]
            return value.isFinite && value > 0 ? value : nil
        }
    }

    struct Photo: Sendable {
        let shot: Shot
        let worldToCamera: simd_float4x4
        let intrinsics: simd_float3x3
        let imageSize: SIMD2<Float>
        let depth: Depth?

        func sees(center: SIMD3<Float>, normal: SIMD3<Float>) -> Bool {
            let toCamera = shot.location - center
            let distanceSquared = simd_length_squared(toCamera)
            guard distanceSquared > 0.01, distanceSquared <= maximumDistance * maximumDistance,
                  simd_dot(normal, toCamera) >= 0.5 * distanceSquared.squareRoot() else { return false }

            let cameraPoint = worldToCamera * SIMD4(center, 1)
            let z = -cameraPoint.z
            guard z > 0.1 else { return false }
            let uv = SIMD2(intrinsics[0].x * cameraPoint.x / z + intrinsics[2].x,
                           -intrinsics[1].y * cameraPoint.y / z + intrinsics[2].y) / imageSize
            guard uv.x >= 0, uv.x < 1, uv.y >= 0, uv.y < 1 else { return false }

            if let nearest = depth?.distance(at: uv), z > nearest + max(0.15, nearest * 0.08) { return false }
            return true
        }
    }

    static func shouldTakePhoto(_ shot: Shot, after previous: Shot?, manual: Bool) -> Bool {
        guard let previous else { return true }
        if manual { return true }
        guard shot.time - previous.time >= 0.65 else { return false }
        if simd_distance_squared(shot.location, previous.location) >= 0.22 * 0.22 { return true }
        let a = shot.transform.columns
        let b = previous.transform.columns
        let trace = simd_dot(a.0, b.0) + simd_dot(a.1, b.1) + simd_dot(a.2, b.2)
        return trace <= 1 + 2 * 0.9659258
    }

    static func xyz(_ vector: SIMD4<Float>) -> SIMD3<Float> {
        SIMD3(vector.x, vector.y, vector.z)
    }
}
