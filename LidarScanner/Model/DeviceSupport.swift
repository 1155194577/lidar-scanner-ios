import ARKit
import Metal
import RealityKit
import RoomPlan
import SwiftUI

enum DeviceSupport {
    static func gaussianSplatUnavailableReason(isSimulator: Bool, hasMetalDevice: Bool,
                                               physicalMemory: UInt64) -> String? {
        if isSimulator {
            return "On-device Brush Gaussian Splatting requires a physical iPhone or iPad with a Metal GPU. It is not available in Simulator."
        }
        if !hasMetalDevice {
            return "On-device Brush Gaussian Splatting requires a Metal GPU. No Metal device was found."
        }
        if GaussianSplatMemoryTier(physicalMemory: physicalMemory) == .unsupported {
            return "On-device Brush Gaussian Splatting requires at least 4 GiB of RAM."
        }
        return nil
    }

    @MainActor
    static var gaussianSplat: Bool { gaussianSplatUnavailableMessage == nil }

    static var gaussianSplatUnavailableMessage: String? {
        #if targetEnvironment(simulator)
        return gaussianSplatUnavailableReason(isSimulator: true, hasMetalDevice: false, physicalMemory: 0)
        #else
        return gaussianSplatUnavailableReason(isSimulator: false, hasMetalDevice: MTLCreateSystemDefaultDevice() != nil,
                                              physicalMemory: ProcessInfo.processInfo.physicalMemory)
        #endif
    }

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
