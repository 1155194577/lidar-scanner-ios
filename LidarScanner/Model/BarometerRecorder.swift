import CoreMotion
import Foundation

/// Streams the barometer (pressure and altitude relative to start) while a recording runs.
@MainActor
final class BarometerRecorder {
    var onSample: ((BarometricSample) -> Void)?
    var isAvailable: Bool { CMAltimeter.isRelativeAltitudeAvailable() }

    private let altimeter = CMAltimeter()
    private let queue = OperationQueue.main

    func start() {
        guard isAvailable else { return }
        altimeter.stopRelativeAltitudeUpdates()
        altimeter.startRelativeAltitudeUpdates(to: queue) { [weak self] data, _ in
            guard let self, let data else { return }
            self.onSample?(BarometricSample(
                timestamp: data.timestamp,
                unixTime: RecordingFrameClock.unixTime(capturedAt: data.timestamp,
                                                       sampledAt: ProcessInfo.processInfo.systemUptime,
                                                       unixTime: Date().timeIntervalSince1970),
                pressureKPa: data.pressure.doubleValue,
                relativeAltitudeM: data.relativeAltitude.doubleValue))
        }
    }

    func stop() {
        altimeter.stopRelativeAltitudeUpdates()
    }
}
