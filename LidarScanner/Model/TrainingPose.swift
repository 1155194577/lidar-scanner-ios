import Foundation

/// Converts recording camera data into the conventions 3D training tools use.
enum TrainingPose {
    /// Rotates an ARKit column-major camera-to-world pose (world +Y up, OpenGL camera)
    /// into the Blender/nerfstudio convention (world +Z up, same camera axes).
    /// The rotation maps world (x, y, z) to (x, -z, y).
    static func blenderCameraToWorld(arkitPose: [Float]) -> [Float] {
        guard arkitPose.count == 16 else { return arkitPose }
        // Left-multiply by R = [[1,0,0],[0,0,-1],[0,1,0]]: every column's (x, y, z) becomes (x, -z, y).
        var out = arkitPose
        for column in 0..<4 {
            let index = column * 4
            let y = arkitPose[index + 1]
            let z = arkitPose[index + 2]
            out[index + 1] = -z
            out[index + 2] = y
        }
        return out
    }

    /// Rotates the camera axes by the stored EXIF orientation so the pose matches the upright image.
    /// Only the rotation columns change; the camera centre (column 3) does not.
    ///
    /// With EXIF 6 the upright pixel (x, y) is (H - 1 - stored y, stored x), so the upright image
    /// x direction is the stored -y and the upright image y is the stored x. The camera y points up
    /// rather than pixel y down, so the camera x becomes the old y and the camera y becomes -old x.
    /// This is the same mapping `upright` applies to the intrinsics, so image and pose stay consistent.
    static func uprightCamera(arkitPose: [Float], exifOrientation: Int) -> [Float] {
        guard arkitPose.count == 16 else { return arkitPose }
        // Column-major: columns 0, 1, 2 are the camera x, y, z axes in world space.
        func axis(_ column: Int) -> [Float] { Array(arkitPose[(column * 4)..<(column * 4 + 3)]) }
        let (c0, c1, c2) = (axis(0), axis(1), axis(2))
        let rotated: [[Float]]
        switch exifOrientation {
        case 3: rotated = [c0.map { -$0 }, c1.map { -$0 }, c2]
        case 6: rotated = [c1, c0.map { -$0 }, c2]
        case 8: rotated = [c1.map { -$0 }, c0, c2]
        default: return arkitPose
        }
        var out = arkitPose
        for (column, values) in rotated.enumerated() {
            for row in 0..<3 { out[column * 4 + row] = values[row] }
        }
        return out
    }

    /// Intrinsics in the pixels of the upright image, i.e. after the stored EXIF orientation
    /// (1, 3, 6 or 8) has been applied for display. Other values return `intrinsics`.
    static func upright(_ intrinsics: CameraIntrinsics, exifOrientation: Int) -> CameraIntrinsics {
        let width = Double(intrinsics.width)
        let height = Double(intrinsics.height)
        switch exifOrientation {
        case 3:
            return CameraIntrinsics(fx: intrinsics.fx, fy: intrinsics.fy,
                                    cx: width - 1 - intrinsics.cx, cy: height - 1 - intrinsics.cy,
                                    width: intrinsics.width, height: intrinsics.height)
        case 6:
            return CameraIntrinsics(fx: intrinsics.fy, fy: intrinsics.fx,
                                    cx: height - 1 - intrinsics.cy, cy: intrinsics.cx,
                                    width: intrinsics.height, height: intrinsics.width)
        case 8:
            return CameraIntrinsics(fx: intrinsics.fy, fy: intrinsics.fx,
                                    cx: intrinsics.cy, cy: width - 1 - intrinsics.cx,
                                    width: intrinsics.height, height: intrinsics.width)
        default:
            return intrinsics
        }
    }
}
