import os
import SwiftUI

@MainActor
struct GaussianSplatView: View {
    let recording: ScanFile
    @StateObject private var trainer = GaussianSplatTrainer()
    @EnvironmentObject private var store: ScanStore
    @Environment(\.dismiss) private var dismiss
    @State private var preset = GaussianSplatPreset.safe
    @State private var trainingTask: Task<Void, Never>?
    @State private var isCancelling = false
    @State private var showingShare = false

    private var config: GaussianSplatConfig? {
        GaussianSplatConfig.recommended(preset: preset)
    }

    private var canStart: Bool {
        DeviceSupport.gaussianSplat && GaussianSplatTrainer.brushUnavailableMessage == nil
            && config != nil && trainingTask == nil && !trainer.isRunning
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("Training Preset") {
                    Picker("Preset", selection: $preset) {
                        ForEach(GaussianSplatPreset.allCases) { preset in
                            Text(preset.title).tag(preset)
                        }
                    }
                    .pickerStyle(.segmented)
                    .disabled(trainingTask != nil)
                    Text(preset.description)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    if let config {
                        LabeledContent("Max splats", value: config.maxSplats.formatted())
                        LabeledContent("Max resolution", value: "\(config.maxResolution.formatted()) px (long edge)")
                        LabeledContent("Max frames", value: config.maxFrames.formatted())
                        LabeledContent("Batch cache", value: "\(config.maxSceneBatchCacheBytes / (1024 * 1024)) MiB")
                        LabeledContent("SH degree", value: config.shDegree.formatted())
                    } else {
                        Text("No training preset is available for this device.")
                            .foregroundStyle(.secondary)
                    }
                }
                Section("Device Safety") {
                    TimelineView(.periodic(from: .now, by: 1)) { _ in
                        VStack(alignment: .leading, spacing: 8) {
                            LabeledContent("Thermal state", value: thermalStateTitle)
                            LabeledContent("Available memory", value: "\(os_proc_available_memory() / (1024 * 1024)) MiB")
                        }
                    }
                    if let message = DeviceSupport.gaussianSplatUnavailableMessage {
                        Label(message, systemImage: "exclamationmark.triangle")
                    }
                    if let message = GaussianSplatTrainer.brushUnavailableMessage {
                        Label(message, systemImage: "exclamationmark.triangle")
                    }
                }
                if trainingTask != nil || trainer.outcome == nil {
                    Section {
                        Button("Start Training", action: startTraining)
                            .disabled(!canStart)
                    }
                    if trainingTask != nil {
                        trainingProgress
                    }
                } else if let outcome = trainer.outcome {
                    result(outcome)
                }
            }
            .navigationTitle("Train Gaussian Splat")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close") { dismiss() }
                }
            }
            .sheet(isPresented: $showingShare) {
                if case .success(let url) = trainer.outcome {
                    ActivityView(items: [url]) { showingShare = false }
                }
            }
        }
        .onDisappear(perform: cancelTraining)
    }

    private var thermalStateTitle: String {
        switch ProcessInfo.processInfo.thermalState {
        case .nominal: return "Nominal"
        case .fair: return "Fair"
        case .serious: return "Serious"
        case .critical: return "Critical"
        @unknown default: return "Unknown"
        }
    }

    private var phase: String {
        switch trainer.progress?.kind {
        case nil: return "Exporting dataset"
        case .starting, .trainingStep, .paused: return "Training"
        case .exporting, .done: return "Saving"
        }
    }

    private var safetyPause: Bool {
        if case .paused = trainer.safetyDecision { return true }
        return false
    }

    private var trainingProgress: some View {
        Section("Progress") {
            let step = trainer.progress?.iteration ?? 0
            let total = trainer.progress?.totalIterations ?? config?.totalTrainSteps ?? 0
            ProgressView(value: Double(min(step, total)), total: Double(max(total, 1))) {
                Text(isCancelling ? "Cancelling…" : phase)
            } currentValueLabel: {
                Text("Step \(step.formatted()) / \(total.formatted())")
            }
            LabeledContent("Splats", value: trainer.progress?.splatCount.formatted() ?? "—")
            switch trainer.safetyDecision {
            case .running: EmptyView()
            case .throttled(let milliseconds):
                Label("Training slowed to limit heat (\(milliseconds) ms delay).", systemImage: "thermometer.medium")
            case .paused(let reason), .abort(let reason):
                Label(reason.rawValue, systemImage: "exclamationmark.triangle")
            }
            Button(trainer.isPaused ? "Resume" : "Pause") {
                if trainer.isPaused { trainer.resume() } else { trainer.pause() }
            }
            .disabled(!trainer.isRunning || safetyPause || isCancelling)
            Button("Cancel", role: .destructive, action: cancelTraining)
                .disabled(isCancelling)
        }
    }

    private func result(_ outcome: BrushTrainingOutcome) -> some View {
        Section("Result") {
            switch outcome {
            case .success(let url):
                Label("Saved \(url.lastPathComponent)", systemImage: "checkmark.circle")
                Button {
                    showingShare = true
                } label: {
                    Label("Share PLY", systemImage: "square.and.arrow.up")
                }
                Button("Start Training", action: startTraining)
                    .disabled(!canStart)
            case .cancelled:
                Label("Training was cancelled. No splat was saved.", systemImage: "xmark.circle")
                Button("Retry", action: startTraining)
                    .disabled(!canStart)
            case .failed(let message):
                Label(message, systemImage: "exclamationmark.triangle")
                Button("Retry", action: startTraining)
                    .disabled(!canStart)
            }
        }
    }

    private func startTraining() {
        guard canStart, let config else { return }
        trainingTask = Task {
            defer {
                trainingTask = nil
                isCancelling = false
            }
            guard !Task.isCancelled else { return }
            await trainer.train(recording: recording.url, config: config, store: store)
        }
    }

    private func cancelTraining() {
        guard let trainingTask else { return }
        isCancelling = true
        trainer.cancel()
        trainingTask.cancel()
    }
}
