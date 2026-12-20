import Combine
import Foundation

#if canImport(BrushCore)
import BrushCore
#endif

struct BrushTrainingProgress: Equatable, Sendable {
    enum Kind: UInt32, Sendable {
        case starting = 0
        case trainingStep
        case exporting
        case done
        case paused
    }

    let kind: Kind
    let iteration: UInt32
    let totalIterations: UInt32
    let splatCount: UInt32
}

enum BrushTrainingOutcome: Equatable, Sendable {
    case success(URL)
    case cancelled
    case failed(String)
}

protocol BrushTrainingBackend: Sendable {
    var unavailableMessage: String? { get }
    func setPaused(_ paused: Bool)
    func setThrottle(milliseconds: UInt32)
    func cancel()
    func train(dataset: URL, output: URL, config: GaussianSplatConfig,
               progress: @escaping @Sendable (BrushTrainingProgress) -> Void) async -> BrushTrainingOutcome
}

extension BrushTrainingBackend {
    var unavailableMessage: String? { nil }
}

struct UnavailableBrushBackend: BrushTrainingBackend {
    var unavailableMessage: String? {
        "Brush is not linked in this build. Run scripts/build_brush_xcframework.sh and link BrushIOS.xcframework."
    }

    func setPaused(_ paused: Bool) {}
    func setThrottle(milliseconds: UInt32) {}
    func cancel() {}

    func train(dataset: URL, output: URL, config: GaussianSplatConfig,
               progress: @escaping @Sendable (BrushTrainingProgress) -> Void) async -> BrushTrainingOutcome {
        .failed(unavailableMessage ?? "Brush is not available.")
    }
}

#if canImport(BrushCore)
final class NativeBrushBackend: BrushTrainingBackend, @unchecked Sendable {
    private static let worker = DispatchQueue(label: "com.lidarscanner.brush", qos: .utility)
    private let control = brush_train_control_new()

    deinit { brush_train_control_free(control) }

    func setPaused(_ paused: Bool) { brush_train_control_set_paused(control, paused) }
    func setThrottle(milliseconds: UInt32) { brush_train_control_set_throttle_ms(control, milliseconds) }
    func cancel() { brush_train_control_cancel(control) }

    func train(dataset: URL, output: URL, config: GaussianSplatConfig,
               progress: @escaping @Sendable (BrushTrainingProgress) -> Void) async -> BrushTrainingOutcome {
        await withCheckedContinuation { continuation in
            Self.worker.async {
                continuation.resume(returning: self.run(dataset: dataset, output: output, config: config,
                                                        progress: progress))
            }
        }
    }

    private func run(dataset: URL, output: URL, config: GaussianSplatConfig,
                     progress: @escaping @Sendable (BrushTrainingProgress) -> Void) -> BrushTrainingOutcome {
        let context = Unmanaged.passRetained(ProgressRelay(progress))
        defer { context.release() }
        let result = dataset.path.withCString { datasetPath in
            output.deletingLastPathComponent().path.withCString { outputPath in
                output.lastPathComponent.withCString { exportName in
                    var options = BrushTrainOptions(
                        total_train_steps: config.totalTrainSteps, refine_every: config.refineEvery,
                        max_splats: config.maxSplats, max_resolution: config.maxResolution,
                        max_frames: config.maxFrames, max_scene_batch_cache_bytes: config.maxSceneBatchCacheBytes,
                        sh_degree: config.shDegree, export_every: config.exportEvery,
                        output_path: outputPath, export_name: exportName
                    )
                    return brush_train_and_save(datasetPath, &options, control, { event, context in
                        guard let context, let kind = BrushTrainingProgress.Kind(rawValue: event.kind) else { return }
                        let relay = Unmanaged<ProgressRelay>.fromOpaque(context).takeUnretainedValue()
                        relay.progress(.init(kind: kind, iteration: event.iter,
                                             totalIterations: event.total_iters, splatCount: event.splat_count))
                    }, context.toOpaque())
                }
            }
        }
        switch result {
        case BrushExitCode(BrushExitCodeSuccess): return .success(output)
        case BrushExitCode(BrushExitCodeCancelled): return .cancelled
        default: return .failed("Brush could not finish training or write the Gaussian splat.")
        }
    }

    private final class ProgressRelay {
        let progress: @Sendable (BrushTrainingProgress) -> Void

        init(_ progress: @escaping @Sendable (BrushTrainingProgress) -> Void) {
            self.progress = progress
        }
    }
}
#endif

@MainActor
final class GaussianSplatTrainer: ObservableObject {
    typealias Export = @Sendable (URL, URL, Int, @escaping @Sendable () async throws -> Void) async throws -> Void

    @Published private(set) var isRunning = false
    @Published private(set) var isPaused = false
    @Published private(set) var safetyDecision: GaussianSplatSafetyDecision = .running(throttleMs: 0)
    @Published private(set) var progress: BrushTrainingProgress?
    @Published private(set) var outcome: BrushTrainingOutcome?

    private let store: ScanStore?
    private let capabilityCheck: () -> String?
    private let makeBackend: () -> any BrushTrainingBackend
    private let safetyMonitor: GaussianSplatSafetyMonitor
    private let export: Export
    private let temporaryDirectory: URL
    private var backend: (any BrushTrainingBackend)?
    private var task: Task<BrushTrainingOutcome, Never>?
    private var runID: UUID?
    private var manuallyPaused = false
    private var cancellationRequested = false
    private var abortReason: GaussianSplatSafetyReason?

    init(store: ScanStore? = nil,
         capabilityCheck: @escaping @MainActor () -> String? = { DeviceSupport.gaussianSplatUnavailableMessage },
         backendFactory: (@MainActor () -> any BrushTrainingBackend)? = nil,
         safetyMonitor: GaussianSplatSafetyMonitor? = nil,
         temporaryDirectory: URL = FileManager.default.temporaryDirectory,
         export: @escaping Export = { recording, dataset, maxFrames, beforeFrame in
             try await TrainingExport.nerfstudio(fromRecording: recording, to: dataset, maxFrames: maxFrames,
                                                 beforeFrame: beforeFrame)
         }) {
        self.store = store
        self.capabilityCheck = capabilityCheck
        self.makeBackend = backendFactory ?? Self.defaultBackend
        self.safetyMonitor = safetyMonitor ?? GaussianSplatSafetyMonitor()
        self.temporaryDirectory = temporaryDirectory
        self.export = export
    }

    static var brushUnavailableMessage: String? {
        #if canImport(BrushCore)
        return nil
        #else
        return UnavailableBrushBackend().unavailableMessage
        #endif
    }

    @discardableResult
    func train(recording: URL, config: GaussianSplatConfig, store: ScanStore? = nil) async -> BrushTrainingOutcome {
        guard !isRunning else { return .failed("Gaussian splat training is already running.") }
        if let message = capabilityCheck() {
            return complete(.failed(message))
        }
        let backend = makeBackend()
        if let message = backend.unavailableMessage {
            return complete(.failed(message))
        }
        guard let store = store ?? self.store else {
            return complete(.failed("The scan library is unavailable."))
        }
        progress = nil
        outcome = nil
        isRunning = true
        manuallyPaused = false
        cancellationRequested = false
        abortReason = nil
        safetyDecision = .running(throttleMs: 0)
        self.backend = backend
        let id = UUID()
        runID = id
        let task = Task {
            await run(recording: recording, config: config, backend: backend, store: store, id: id)
        }
        self.task = task
        return await withTaskCancellationHandler {
            await task.value
        } onCancel: {
            backend.cancel()
            task.cancel()
        }
    }

    func pause() {
        guard isRunning, !cancellationRequested else { return }
        manuallyPaused = true
        applyControls()
    }

    func resume() {
        guard isRunning, !cancellationRequested else { return }
        manuallyPaused = false
        applyControls()
    }

    func cancel() {
        guard isRunning, !cancellationRequested else { return }
        cancellationRequested = true
        backend?.cancel()
        task?.cancel()
    }

    private static func defaultBackend() -> any BrushTrainingBackend {
        #if canImport(BrushCore)
        return NativeBrushBackend()
        #else
        return UnavailableBrushBackend()
        #endif
    }

    private func run(recording: URL, config: GaussianSplatConfig,
                     backend: any BrushTrainingBackend, store: ScanStore, id: UUID) async -> BrushTrainingOutcome {
        let work = temporaryDirectory.appendingPathComponent(id.uuidString, isDirectory: true)
        let dataset = work.appendingPathComponent("Dataset", isDirectory: true)
        let output = work.appendingPathComponent("Output", isDirectory: true).appendingPathComponent("Splat.ply")
        defer {
            safetyMonitor.stop()
            try? FileManager.default.removeItem(at: work)
            self.backend = nil
            task = nil
            runID = nil
            isPaused = false
            isRunning = false
        }
        safetyMonitor.start { [weak self] decision in
            self?.apply(decision)
        }

        do {
            try await waitUntilRunnable()
            try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
            try await export(recording, dataset, Int(config.maxFrames)) {
                try await self.waitUntilRunnable()
            }
            try await waitUntilRunnable()
            let result = await backend.train(dataset: dataset, output: output, config: config) { [weak self] update in
                Task { @MainActor in
                    guard let self, self.runID == id, !self.cancellationRequested else { return }
                    self.progress = update
                }
            }
            try Task.checkCancellation()
            switch result {
            case .success(let file):
                guard file == output,
                      let values = try? file.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
                      values.isRegularFile == true, (values.fileSize ?? 0) > 0 else {
                    return complete(.failed("Brush did not produce a non-empty PLY file."))
                }
                return complete(.success(try store.saveSplat(file)))
            case .cancelled, .failed:
                return complete(result)
            }
        } catch {
            if let abortReason { return complete(.failed(abortReason.rawValue)) }
            if Task.isCancelled || error is CancellationError { return complete(.cancelled) }
            return complete(.failed(error.localizedDescription))
        }
    }

    private func waitUntilRunnable() async throws {
        while isPaused {
            try await Task.sleep(for: .milliseconds(100))
        }
        try Task.checkCancellation()
    }

    private func apply(_ decision: GaussianSplatSafetyDecision) {
        guard !cancellationRequested else { return }
        safetyDecision = decision
        if case .abort(let reason) = decision {
            abortReason = reason
            cancel()
        } else {
            applyControls()
        }
    }

    private func applyControls() {
        let throttle: UInt32
        switch safetyDecision {
        case .running(let milliseconds), .throttled(let milliseconds):
            isPaused = manuallyPaused
            throttle = milliseconds
        case .paused:
            isPaused = true
            throttle = 0
        case .abort:
            return
        }
        backend?.setThrottle(milliseconds: throttle)
        backend?.setPaused(isPaused)
    }

    private func complete(_ result: BrushTrainingOutcome) -> BrushTrainingOutcome {
        outcome = result
        return result
    }
}
