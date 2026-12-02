import RealityKit
import SwiftUI

struct SpaceScanView: View {
    @EnvironmentObject private var store: ScanStore
    @Environment(\.dismiss) private var dismiss
    @StateObject private var model = SpaceScanModel()
    @State private var previewURL: URL?

    var body: some View {
        Group {
            if let capture = model.capture {
                SpaceScanLiveView(capture: capture, build: model.finish)
            } else {
                ScrollView {
                    VStack(spacing: 20) {
                        status
                    }
                    .padding()
                    .padding(.top, 72)
                    .frame(maxWidth: .infinity)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .overlay(alignment: .top) { topBar }
        .onDisappear { model.cancel() }
        .onChange(of: model.phase) { _, phase in
            if case .done = phase { store.reload() }
        }
        .quickLookPreview($previewURL)
    }

    private var topBar: some View {
        HStack {
            Button(model.isFinished ? "Close" : "Cancel") {
                model.cancel()
                dismiss()
            }
            .buttonStyle(.bordered)
            if model.capture != nil {
                Label("Green: photographed", systemImage: "circle.fill")
                    .foregroundStyle(.green)
                    .font(.footnote.weight(.semibold))
                    .padding(8)
                    .background(.black.opacity(0.75), in: Capsule())
            }
            Spacer()
        }
        .padding()
    }

    @ViewBuilder
    private var status: some View {
        switch model.phase {
        case .ready:
            Image(systemName: "arkit").font(.system(size: 64))
            Text("Space Scan").font(.title2.bold())
            Text("Move slowly around the room. Green surfaces have been seen in a photo. Sweep untinted areas from more angles.")
                .multilineTextAlignment(.center)
                .foregroundStyle(.secondary)
            Button("Start Capture") { model.start(outputURL: store.newScanURL(kind: .space)) }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
        case .capturing:
            ProgressView()
        case .reconstructing(let fraction):
            Image(systemName: "arkit").font(.system(size: 64))
            Text("Building 3D model").font(.title2.bold())
            ProgressView(value: fraction)
            Text("\(Int(fraction * 100))% — keep the app open; big areas can take a while.")
                .font(.footnote)
                .foregroundStyle(.secondary)
        case .done(let url):
            Image(systemName: "checkmark.circle.fill").font(.system(size: 64)).foregroundStyle(.green)
            Text("Model saved").font(.title2.bold())
            Text("Find it under My Scans, or look around it now.")
                .foregroundStyle(.secondary)
            Button("View in 3D") { previewURL = url }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
        case .failed(let message):
            Image(systemName: "exclamationmark.triangle.fill").font(.system(size: 64)).foregroundStyle(.orange)
            Text(message).multilineTextAlignment(.center)
            Button("Try Again") { model.start(outputURL: store.newScanURL(kind: .space)) }
                .buttonStyle(.borderedProminent)
        }
    }
}

private struct SpaceScanLiveView: View {
    @ObservedObject var capture: SpaceScanCapture
    let build: () -> Void
    @State private var confirmsEarlyFinish = false

    var body: some View {
        SpaceScanCamera(capture: capture)
            .ignoresSafeArea()
            .overlay(alignment: .bottom) {
                VStack(spacing: 10) {
                    Text(hint)
                        .font(.footnote)
                        .multilineTextAlignment(.center)
                    HStack {
                        Text("\(capture.photoCount) / \(capture.photoLimit) photos")
                            .font(.footnote.monospacedDigit())
                        Spacer()
                        Button("Take Photo", systemImage: "camera", action: capture.takePhoto)
                            .labelStyle(.iconOnly)
                            .buttonStyle(.bordered)
                            .disabled(!capture.canTakePhoto)
                        if finish != .unavailable {
                            Button("Finish & Build") {
                                if finish == .atLimit { build() } else { confirmsEarlyFinish = true }
                            }
                            .buttonStyle(.borderedProminent)
                        }
                    }
                }
                .padding(12)
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16))
                .padding()
            }
            .alert("Finish with fewer photos?", isPresented: $confirmsEarlyFinish) {
                Button("Keep Scanning", role: .cancel) {}
                Button("Build Anyway") { build() }
            } message: {
                Text("Green is an estimate of where photos have seen the room. For a better model, take overlapping photos from several angles.")
            }
    }

    private var finish: SpaceScanModel.CaptureFinish {
        .init(shots: capture.photoCount, limit: capture.photoLimit)
    }

    private var hint: String {
        if finish == .atLimit { return "Photo limit reached. Build this scan or scan more of the room separately." }
        if !capture.isTracking { return "Move slowly and aim at a well-lit surface to restore tracking." }
        return "Photos are taken as you move. Sweep untinted areas from different angles for better coverage."
    }
}

@MainActor
final class SpaceScanModel: ObservableObject {
    enum CaptureFinish: Equatable {
        case unavailable, early, atLimit

        init(shots: Int, limit: Int) {
            if shots >= limit {
                self = .atLimit
            } else if shots >= 5 {
                self = .early
            } else {
                self = .unavailable
            }
        }
    }

    enum Phase: Equatable {
        case ready, capturing
        case reconstructing(Double)
        case done(URL)
        case failed(String)
    }

    @Published private(set) var phase: Phase = .ready
    @Published private(set) var capture: SpaceScanCapture?
    private var workspace: URL?
    private var outputURL: URL?
    private var buildTask: Task<Void, Never>?
    private var photogrammetry: PhotogrammetrySession?

    var isFinished: Bool {
        switch phase {
        case .done, .failed: return true
        default: return false
        }
    }

    func start(outputURL: URL) {
        cancel()
        let workspace = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("SpaceCapture/\(UUID().uuidString)", isDirectory: true)
        let images = workspace.appendingPathComponent("Images", isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: images, withIntermediateDirectories: true)
        } catch {
            phase = .failed("Couldn't prepare storage: \(error.localizedDescription)")
            return
        }
        self.workspace = workspace
        self.outputURL = outputURL
        let photoLimit = PhotogrammetrySession.limits.maximumNumberOfInputImages
        capture = SpaceScanCapture(images: images, photoLimit: photoLimit) { [weak self] message in
            self?.cancel()
            self?.phase = .failed(message)
        }
        phase = .capturing
    }

    func cancel() {
        let pendingBuild = buildTask
        pendingBuild?.cancel()
        buildTask = nil
        photogrammetry?.cancel()
        photogrammetry = nil
        let pendingWrite = capture?.cancel()
        capture = nil
        if let workspace {
            Task {
                await pendingWrite?.value
                await pendingBuild?.value
                try? FileManager.default.removeItem(at: workspace)
            }
        }
        workspace = nil
        outputURL = nil
    }

    func finish() {
        guard phase == .capturing, let capture, let workspace, let outputURL,
              CaptureFinish(shots: capture.photoCount, limit: capture.photoLimit) != .unavailable else { return }
        phase = .reconstructing(0)
        buildTask = Task { [weak self] in
            await capture.finish()
            guard !Task.isCancelled, let self else { return }
            self.capture = nil
            await self.reconstruct(in: workspace, to: outputURL)
        }
    }

    private func reconstruct(in workspace: URL, to outputURL: URL) async {
        let images = workspace.appendingPathComponent("Images", isDirectory: true)
        let built = workspace.appendingPathComponent("Space.usdz")
        var configuration = PhotogrammetrySession.Configuration()
        configuration.sampleOrdering = .sequential
        configuration.isObjectMaskingEnabled = false

        do {
            let session = try PhotogrammetrySession(input: images, configuration: configuration)
            photogrammetry = session
            try session.process(requests: [.modelFile(url: built)])
            for try await output in session.outputs {
                guard !Task.isCancelled else { return }
                switch output {
                case .requestProgress(_, let fraction):
                    phase = .reconstructing(fraction)
                case .requestComplete:
                    photogrammetry = nil
                    save(built, to: outputURL)
                    return
                case .requestError(_, let error):
                    photogrammetry = nil
                    phase = .failed("Reconstruction failed: \(error.localizedDescription)")
                    return
                case .processingCancelled:
                    photogrammetry = nil
                    phase = .failed("Reconstruction was cancelled.")
                    return
                default:
                    break
                }
            }
            if !Task.isCancelled {
                photogrammetry = nil
                phase = .failed("Reconstruction ended before saving a model.")
            }
        } catch {
            if !Task.isCancelled {
                photogrammetry = nil
                phase = .failed("Reconstruction failed: \(error.localizedDescription)")
            }
        }
    }

    private func save(_ built: URL, to outputURL: URL) {
        do {
            try FileManager.default.moveItem(at: built, to: outputURL)
            phase = .done(outputURL)
        } catch {
            phase = .failed("Couldn't save the model: \(error.localizedDescription)")
        }
    }
}
