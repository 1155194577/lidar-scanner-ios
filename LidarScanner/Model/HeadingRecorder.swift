import CoreLocation
import Foundation
import UIKit

/// Streams compass headings while a recording runs.
@MainActor
final class HeadingRecorder: NSObject {
    var onSample: ((HeadingSample) -> Void)?
    var isAvailable: Bool { CLLocationManager.headingAvailable() }

    private let manager = CLLocationManager()

    override init() {
        super.init()
        manager.headingFilter = 1
        manager.headingOrientation = Self.deviceOrientation(UIDevice.current.orientation)
    }

    func start() {
        guard isAvailable else { return }
        manager.delegate = self
        manager.startUpdatingHeading()
    }

    func stop() {
        manager.stopUpdatingHeading()
    }

    /// CLDeviceOrientation is the reverse of UIDeviceOrientation (same raw values); unknown → portrait.
    private static func deviceOrientation(_ orientation: UIDeviceOrientation) -> CLDeviceOrientation {
        switch orientation {
        case .portraitUpsideDown: return .portraitUpsideDown
        case .landscapeLeft: return .landscapeLeft
        case .landscapeRight: return .landscapeRight
        default: return .portrait
        }
    }
}

extension HeadingRecorder: CLLocationManagerDelegate {
    nonisolated func locationManager(_ manager: CLLocationManager, didUpdateHeading newHeading: CLHeading) {
        MainActor.assumeIsolated {
            // CLHeading.timestamp is a wall-clock Date; convert it to the uptime clock IMUSample uses.
            let now = Date()
            let sampledAt = ProcessInfo.processInfo.systemUptime
            let capturedAt = sampledAt - now.timeIntervalSince(newHeading.timestamp)
            onSample?(HeadingSample(
                timestamp: capturedAt,
                unixTime: RecordingFrameClock.unixTime(capturedAt: capturedAt, sampledAt: sampledAt,
                                                      unixTime: now.timeIntervalSince1970),
                trueHeading: newHeading.trueHeading,
                magneticHeading: newHeading.magneticHeading,
                accuracy: newHeading.headingAccuracy))
        }
    }
}
