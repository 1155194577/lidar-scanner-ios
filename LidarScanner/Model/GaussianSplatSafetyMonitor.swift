import os
import UIKit

enum GaussianSplatSafetyReason: String, Equatable, Sendable {
    case thermalSerious = "Training paused while the device cools down."
    case thermalCritical = "Training stopped because the device is too hot."
    case lowAvailableMemory = "Training stopped because the app is running low on available memory."
    case memoryWarning = "Training stopped after iOS reported a memory warning."
    case appBackgrounded = "Training stopped because the app moved to the background."
    case appInactive = "Training paused while the app is inactive."
}

enum GaussianSplatSafetyDecision: Equatable, Sendable {
    case running(throttleMs: UInt32)
    case throttled(throttleMs: UInt32)
    case paused(GaussianSplatSafetyReason)
    case abort(GaussianSplatSafetyReason)
}

struct GaussianSplatSafetyPolicy {
    var minAvailableMemoryBytes: UInt64 = 256 * 1024 * 1024

    func decision(thermalState: ProcessInfo.ThermalState, availableMemoryBytes: UInt64,
                  appState: UIApplication.State = .active,
                  receivedMemoryWarning: Bool = false) -> GaussianSplatSafetyDecision {
        if receivedMemoryWarning { return .abort(.memoryWarning) }
        if appState == .background { return .abort(.appBackgrounded) }
        if thermalState == .critical { return .abort(.thermalCritical) }
        if availableMemoryBytes < minAvailableMemoryBytes { return .abort(.lowAvailableMemory) }
        if appState != .active { return .paused(.appInactive) }
        switch thermalState {
        case .nominal: return .running(throttleMs: 0)
        case .fair: return .throttled(throttleMs: 50)
        case .serious: return .paused(.thermalSerious)
        case .critical: return .abort(.thermalCritical)
        @unknown default: return .paused(.thermalSerious)
        }
    }
}

@MainActor
final class GaussianSplatSafetyMonitor {
    private let policy: GaussianSplatSafetyPolicy
    private let availableMemory: () -> UInt64
    private let notificationCenter: NotificationCenter
    private var observers: [NSObjectProtocol] = []
    private var timer: Timer?
    private var appState: UIApplication.State = .inactive
    private var lastDecision: GaussianSplatSafetyDecision?
    private var onDecision: ((GaussianSplatSafetyDecision) -> Void)?

    init(policy: GaussianSplatSafetyPolicy = .init(),
         availableMemory: @escaping () -> UInt64 = { UInt64(os_proc_available_memory()) },
         notificationCenter: NotificationCenter = .default) {
        self.policy = policy
        self.availableMemory = availableMemory
        self.notificationCenter = notificationCenter
    }

    func start(onDecision: @escaping (GaussianSplatSafetyDecision) -> Void) {
        stop()
        self.onDecision = onDecision
        appState = UIApplication.shared.applicationState
        observe(ProcessInfo.thermalStateDidChangeNotification) { $0.evaluate() }
        observe(UIApplication.didReceiveMemoryWarningNotification) { $0.evaluate(memoryWarning: true) }
        observe(UIApplication.willResignActiveNotification) { $0.updateAppState(.inactive) }
        observe(UIApplication.didBecomeActiveNotification) { $0.updateAppState(.active) }
        observe(UIApplication.didEnterBackgroundNotification) { $0.updateAppState(.background) }
        let timer = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.evaluate() }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
        evaluate()
    }

    func stop() {
        timer?.invalidate()
        timer = nil
        observers.forEach(notificationCenter.removeObserver)
        observers.removeAll()
        lastDecision = nil
        onDecision = nil
    }

    deinit {
        timer?.invalidate()
        observers.forEach(notificationCenter.removeObserver)
    }

    private func observe(_ name: Notification.Name, action: @escaping @MainActor (GaussianSplatSafetyMonitor) -> Void) {
        observers.append(notificationCenter.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                if let self { action(self) }
            }
        })
    }

    private func updateAppState(_ state: UIApplication.State) {
        appState = state
        evaluate()
    }

    private func evaluate(memoryWarning: Bool = false) {
        let decision = policy.decision(thermalState: ProcessInfo.processInfo.thermalState,
                                       availableMemoryBytes: availableMemory(),
                                       appState: appState, receivedMemoryWarning: memoryWarning)
        guard lastDecision != decision else { return }
        lastDecision = decision
        let callback = onDecision
        if case .abort = decision { stop() }
        callback?(decision)
    }
}
