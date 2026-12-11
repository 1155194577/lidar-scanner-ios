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

    /// Space Scan needs LiDAR scene reconstruction and on-device photogrammetry.
    @MainActor
    static var spaceScan: Bool {
        if #available(iOS 18.0, *) {
            return !LaunchArguments.contains(LaunchArguments.forceUnsupported)
                && hasLiDAR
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

    /// Sensor Recording streams camera, LiDAR depth and camera pose per frame.
    @MainActor
    static var sensorRecording: Bool {
        LaunchArguments.contains(LaunchArguments.fakeSensorRecording)
            || (!LaunchArguments.contains(LaunchArguments.forceUnsupported)
                && ARWorldTrackingConfiguration.supportsFrameSemantics(.sceneDepth))
    }

    @MainActor
    static var objectDistance: Bool {
        !LaunchArguments.contains(LaunchArguments.forceUnsupported)
            && ARWorldTrackingConfiguration.supportsFrameSemantics(.sceneDepth)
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
