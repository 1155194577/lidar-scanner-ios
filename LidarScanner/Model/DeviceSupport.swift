import ARKit
import RealityKit
import RoomPlan
import SwiftUI

enum DeviceSupport {
    @MainActor
    static var roomScan: Bool {
        !LaunchArguments.contains(LaunchArguments.forceUnsupported) && RoomCaptureSession.isSupported
    }

    @MainActor
    static var objectScan: Bool {
        !LaunchArguments.contains(LaunchArguments.forceUnsupported)
            && ObjectCaptureSession.isSupported
            && PhotogrammetrySession.isSupported
    }

    /// Space Scan is area-mode Object Capture, which Apple added in iOS 18.
    @MainActor
    static var spaceScan: Bool {
        if #available(iOS 18.0, *) {
            return !LaunchArguments.contains(LaunchArguments.forceUnsupported)
                && ObjectCaptureSession.isSupported
                && PhotogrammetrySession.isSupported
        }
        return false
    }

    /// Photo Print measures height from LiDAR depth.
    @MainActor
    static var photoPrint: Bool {
        LaunchArguments.contains(LaunchArguments.fakePhotoCapture)
            || (!LaunchArguments.contains(LaunchArguments.forceUnsupported)
                && ARWorldTrackingConfiguration.supportsFrameSemantics(.sceneDepth))
    }

    /// Face Scan reads depth from the front TrueDepth (Face ID) camera.
    @MainActor
    static var faceScan: Bool {
        LaunchArguments.contains(LaunchArguments.fakeFaceCapture)
            || (!LaunchArguments.contains(LaunchArguments.forceUnsupported) && ARFaceTrackingConfiguration.isSupported)
    }

    static var hasLiDAR: Bool {
        ARWorldTrackingConfiguration.supportsSceneReconstruction(.mesh)
    }
}
