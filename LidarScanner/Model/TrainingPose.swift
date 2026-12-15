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
