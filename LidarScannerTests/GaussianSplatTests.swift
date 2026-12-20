import UIKit
import XCTest
@testable import LidarScanner

final class GaussianSplatPolicyTests: XCTestCase {
    func testMemoryTierBoundariesAndConservativePresets() throws {
        let gib: UInt64 = 1024 * 1024 * 1024
        XCTAssertEqual(GaussianSplatMemoryTier(physicalMemory: 4 * gib - 1), .unsupported)
        XCTAssertEqual(GaussianSplatMemoryTier(physicalMemory: 4 * gib), .standard)
        XCTAssertEqual(GaussianSplatMemoryTier(physicalMemory: 7 * gib - 1), .standard)
        XCTAssertEqual(GaussianSplatMemoryTier(physicalMemory: 7 * gib), .high)
        XCTAssertNil(GaussianSplatConfig.recommended(preset: .safe, physicalMemory: 4 * gib - 1))
        let safe = try XCTUnwrap(GaussianSplatConfig.recommended(preset: .safe, physicalMemory: 4 * gib))
        let balanced = try XCTUnwrap(GaussianSplatConfig.recommended(preset: .balanced, physicalMemory: 4 * gib))
        let high = try XCTUnwrap(GaussianSplatConfig.recommended(preset: .balanced, physicalMemory: 7 * gib))
        XCTAssertLessThan(safe.maxSplats, balanced.maxSplats)
        XCTAssertLessThan(balanced.maxFrames, high.maxFrames)

        let clamped = GaussianSplatConfig(totalTrainSteps: 0, refineEvery: 0, maxSplats: .max,
                                          maxResolution: .max, maxFrames: 0, maxSceneBatchCacheBytes: .max,
                                          shDegree: .max, exportEvery: 0)
        XCTAssertEqual(clamped.maxSplats, 500_000)
        XCTAssertEqual(clamped.maxResolution, 1024)
        XCTAssertEqual(clamped.maxSceneBatchCacheBytes, 384 * 1024 * 1024)
        XCTAssertEqual(clamped.shDegree, 2)
        XCTAssertEqual(clamped.maxFrames, 1)
    }

    func testDeviceCapabilityReasons() {
        let ram: UInt64 = 4 * 1024 * 1024 * 1024
        XCTAssertTrue(DeviceSupport.gaussianSplatUnavailableReason(isSimulator: true, hasMetalDevice: true,
                                                                   physicalMemory: ram)?.contains("physical") == true)
        XCTAssertTrue(DeviceSupport.gaussianSplatUnavailableReason(isSimulator: false, hasMetalDevice: false,
                                                                   physicalMemory: ram)?.contains("Metal") == true)
        XCTAssertTrue(DeviceSupport.gaussianSplatUnavailableReason(isSimulator: false, hasMetalDevice: true,
                                                                   physicalMemory: ram - 1)?.contains("4 GiB") == true)
        XCTAssertNil(DeviceSupport.gaussianSplatUnavailableReason(isSimulator: false, hasMetalDevice: true,
                                                                  physicalMemory: ram))
    }

    func testThermalMemoryAndLifecyclePolicy() {
        let policy = GaussianSplatSafetyPolicy()
        let floor = policy.minAvailableMemoryBytes
        XCTAssertEqual(policy.decision(thermalState: .nominal, availableMemoryBytes: floor), .running(throttleMs: 0))
        XCTAssertEqual(policy.decision(thermalState: .fair, availableMemoryBytes: floor), .throttled(throttleMs: 50))
        XCTAssertEqual(policy.decision(thermalState: .serious, availableMemoryBytes: floor), .paused(.thermalSerious))
        XCTAssertEqual(policy.decision(thermalState: .critical, availableMemoryBytes: floor), .abort(.thermalCritical))
        XCTAssertEqual(policy.decision(thermalState: .nominal, availableMemoryBytes: floor - 1), .abort(.lowAvailableMemory))
        XCTAssertEqual(policy.decision(thermalState: .nominal, availableMemoryBytes: floor,
                                       receivedMemoryWarning: true), .abort(.memoryWarning))
        XCTAssertEqual(policy.decision(thermalState: .nominal, availableMemoryBytes: floor,
                                       appState: .inactive), .paused(.appInactive))
        XCTAssertEqual(policy.decision(thermalState: .nominal, availableMemoryBytes: floor,
                                       appState: .background), .abort(.appBackgrounded))
    }

    @MainActor
    func testMonitorAcceptsInjectedMemoryAndStopsAfterAbort() {
        let center = NotificationCenter()
        let monitor = GaussianSplatSafetyMonitor(availableMemory: { 0 }, notificationCenter: center)
        var decisions: [GaussianSplatSafetyDecision] = []
        monitor.start { decisions.append($0) }
        center.post(name: UIApplication.didReceiveMemoryWarningNotification, object: nil)
        XCTAssertEqual(decisions, [.abort(.lowAvailableMemory)])
    }
}

@MainActor
final class GaussianSplatTrainerTests: XCTestCase {
    func testSavesPLYAndRemovesTemporaryWork() async throws {
        try await withTrainer(payload: Data("ply".utf8)) { trainer, store, work, config in
            let result = await trainer.train(recording: work.appendingPathComponent("recording.zip"), config: config)
            guard case .success(let url) = result else { return XCTFail("Unexpected result: \(result)") }
            XCTAssertEqual(try Data(contentsOf: url), Data("ply".utf8))
            XCTAssertEqual(store.scans(of: .splat).map(\.url), [url])
            XCTAssertFalse(trainer.isRunning)
            XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: work.path), [])
        }
    }

    func testSavesToTheStoreSuppliedByTheCaller() async throws {
        try await withTrainer(payload: Data("ply".utf8), injectStore: false) { trainer, store, work, config in
            let recording = work.appendingPathComponent("recording.zip")
            let result = await trainer.train(recording: recording, config: config, store: store)
            guard case .success(let url) = result else { return XCTFail("Unexpected result: \(result)") }
            XCTAssertEqual(store.scans(of: .splat).map(\.url), [url])
        }
    }

    func testMissingStoreFailsWithoutStartingTraining() async throws {
        try await withTrainer(payload: nil, injectStore: false) { trainer, store, work, config in
            let result = await trainer.train(recording: work.appendingPathComponent("recording.zip"), config: config)
            XCTAssertEqual(result, .failed("The scan library is unavailable."))
            XCTAssertFalse(trainer.isRunning)
            XCTAssertTrue(store.scans.isEmpty)
            XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: work.path), [])
        }
    }

    func testRejectsMissingOrEmptyPLYAndRemovesTemporaryWork() async throws {
        for payload in [nil, Data()] as [Data?] {
            try await withTrainer(payload: payload) { trainer, store, work, config in
                let result = await trainer.train(recording: work.appendingPathComponent("recording.zip"), config: config)
                XCTAssertEqual(result, .failed("Brush did not produce a non-empty PLY file."))
                XCTAssertTrue(store.scans.isEmpty)
                XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: work.path), [])
            }
        }
    }

    func testBackgroundCancelsBeforeSaving() async throws {
        let center = NotificationCenter()
        let entered = expectation(description: "Backend started")
        try await withTrainer(payload: Data("ply".utf8), center: center, onTrain: {
            entered.fulfill()
            try? await Task.sleep(for: .seconds(30))
        }) { trainer, store, work, config in
            let task = Task { await trainer.train(recording: work.appendingPathComponent("recording.zip"), config: config) }
            await fulfillment(of: [entered], timeout: 3)
            center.post(name: UIApplication.didEnterBackgroundNotification, object: nil)
            let result = await task.value
            XCTAssertEqual(result, .failed(GaussianSplatSafetyReason.appBackgrounded.rawValue))
            XCTAssertTrue(store.scans.isEmpty)
            XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: work.path), [])
        }
    }

    func testPauseBlocksDatasetFrameUntilResumed() async throws {
        let enteredExport = expectation(description: "Entered dataset export")
        let approachedFrame = expectation(description: "Approached the next frame while paused")
        let wroteFrame = expectation(description: "Wrote the frame after resuming")
        let gate = FrameGate()

        try await withTrainer(payload: Data("ply".utf8), beforeExportFrame: {
            enteredExport.fulfill()
            await gate.wait()
            approachedFrame.fulfill()
        }, afterExportFrame: {
            await gate.recordFrame()
            wroteFrame.fulfill()
        }) { trainer, _, work, config in
            let task = Task { await trainer.train(recording: work.appendingPathComponent("recording.zip"), config: config) }
            await fulfillment(of: [enteredExport], timeout: 3)
            trainer.pause()
            await gate.open()
            await fulfillment(of: [approachedFrame], timeout: 3)
            try await Task.sleep(for: .milliseconds(150))
            let didWriteWhilePaused = await gate.didWriteFrame
            XCTAssertFalse(didWriteWhilePaused)
            trainer.resume()
            await fulfillment(of: [wroteFrame], timeout: 3)
            guard case .success = await task.value else { return XCTFail("Training did not resume") }
        }
    }

    private actor FrameGate {
        var continuation: CheckedContinuation<Void, Never>?
        var isOpen = false
        private(set) var didWriteFrame = false

        func wait() async {
            if !isOpen { await withCheckedContinuation { continuation = $0 } }
        }

        func open() {
            isOpen = true
            continuation?.resume()
            continuation = nil
        }

        func recordFrame() { didWriteFrame = true }
    }

    private func withTrainer(payload: Data?, injectStore: Bool = true, center: NotificationCenter = NotificationCenter(),
                             onTrain: @escaping @Sendable () async -> Void = {},
                             beforeExportFrame: @escaping @Sendable () async -> Void = {},
                             afterExportFrame: @escaping @Sendable () async -> Void = {},
                             test: (GaussianSplatTrainer, ScanStore, URL, GaussianSplatConfig) async throws -> Void) async throws {
        let files = FileManager.default
        let root = files.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? files.removeItem(at: root) }
        let work = root.appendingPathComponent("Work")
        try files.createDirectory(at: work, withIntermediateDirectories: true)
        let store = ScanStore(directory: root.appendingPathComponent("Scans"))
        let config = try XCTUnwrap(GaussianSplatConfig.recommended(preset: .safe, physicalMemory: 6 * 1024 * 1024 * 1024))
        let monitor = GaussianSplatSafetyMonitor(availableMemory: { .max }, notificationCenter: center)
        let trainer = GaussianSplatTrainer(store: injectStore ? store : nil, capabilityCheck: { nil },
                                          backendFactory: { TestBackend(payload: payload, onTrain: onTrain) },
                                          safetyMonitor: monitor, temporaryDirectory: work,
                                          export: { _, dataset, _, beforeFrame in
                                              await beforeExportFrame()
                                              try await beforeFrame()
                                              await afterExportFrame()
                                              try FileManager.default.createDirectory(at: dataset, withIntermediateDirectories: true)
                                          })
        try await test(trainer, store, work, config)
    }

    private struct TestBackend: BrushTrainingBackend {
        let payload: Data?
        let onTrain: @Sendable () async -> Void

        func setPaused(_ paused: Bool) {}
        func setThrottle(milliseconds: UInt32) {}
        func cancel() {}

        func train(dataset: URL, output: URL, config: GaussianSplatConfig,
                   progress: @escaping @Sendable (BrushTrainingProgress) -> Void) async -> BrushTrainingOutcome {
            await onTrain()
            if let payload {
                do {
                    try FileManager.default.createDirectory(at: output.deletingLastPathComponent(),
                                                            withIntermediateDirectories: true)
                    try payload.write(to: output)
                } catch { return .failed(error.localizedDescription) }
            }
            return .success(output)
        }
    }
}
