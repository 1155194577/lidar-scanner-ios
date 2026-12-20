import RealityKit
import SwiftUI

struct SpaceScanView: View {
    @EnvironmentObject private var store: ScanStore
    @Environment(\.dismiss) private var dismiss
    @StateObject private var model = SpaceScanModel()
    @State private var previewURL: URL?
    @State private var webShowcaseSource: URL?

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
        .webShowcaseExport($webShowcaseSource)
    }

    private var topBar: some View {
        HStack {
            Button(model.isFinished ? "Close" : "Cancel") {
                model.cancel()
                dismiss()
            }
            .buttonStyle(.bordered)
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
            Text("Move slowly around the room. In Photo Coverage, green marks surfaces seen in a photo. Sweep untinted areas from more angles.")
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
            OnlineShareButton(files: [url])
                .buttonStyle(.bordered)
                .id(url)
            WebShowcaseButton(url: url, source: $webShowcaseSource)
                .buttonStyle(.bordered)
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
                    if capture.supportsClassification {
                        Picker("Scan Overlay", selection: Binding(get: { capture.overlay }, set: capture.setOverlay)) {
                            Text(SpaceScanCapture.Overlay.surfaceTypes.rawValue).tag(SpaceScanCapture.Overlay.surfaceTypes)
                            Text(SpaceScanCapture.Overlay.photoCoverage.rawValue).tag(SpaceScanCapture.Overlay.photoCoverage)
                        }
                        .pickerStyle(.segmented)
                    }
                    if capture.overlay == .surfaceTypes {
                        ScanSurfaceLegend()
                    } else {
                        Label {
                            Text("Green: photographed")
                        } icon: {
                            Image(systemName: "circle.fill")
                                .foregroundStyle(Color(uiColor: .systemGreen))
                        }
                        .font(.caption)
                    }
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
                Text("Photo Coverage estimates where photos have seen the room. For a better model, take overlapping photos from several angles.")
            }
    }

    private var finish: SpaceScanModel.CaptureFinish {
        .init(shots: capture.photoCount, limit: capture.photoLimit)
    }

    private var hint: String {
        if finish == .atLimit { return "Photo limit reached. Build this scan or scan more of the room separately." }
        if !capture.isTracking { return "Move slowly and aim at a well-lit surface to restore tracking." }
        if capture.overlay == .surfaceTypes { return "Photos are taken as you move. Switch to Photo Coverage to see where more photos are needed." }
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
            await capture.finish(pointCloudURL: workspace.appendingPathComponent("Capture.lidarpoints"))
            guard !Task.isCancelled, let self else { return }
            let cameras = capture.cameraPositions
            self.capture = nil
            await self.reconstruct(in: workspace, to: outputURL, cameras: cameras)
        }
    }

    private func reconstruct(in workspace: URL, to outputURL: URL, cameras: [String: SIMD3<Float>]) async {
        let images = workspace.appendingPathComponent("Images", isDirectory: true)
        let built = workspace.appendingPathComponent("Space.usdz")
        var configuration = PhotogrammetrySession.Configuration()
        configuration.sampleOrdering = .sequential
        configuration.isObjectMaskingEnabled = false

        do {
            let session = try PhotogrammetrySession(input: images, configuration: configuration)
            photogrammetry = session
            try session.process(requests: [.modelFile(url: built), .poses])
            var poses: PhotogrammetrySession.Poses?
            var modelBuilt = false
            var posesFinished = false
            for try await output in session.outputs {
                guard !Task.isCancelled else { return }
                switch output {
                case .requestProgress(let request, let fraction):
                    if case .modelFile = request { phase = .reconstructing(fraction) }
                case .requestComplete(let request, let result):
                    if case .poses(let estimated) = result { poses = estimated }
                    if case .modelFile = request { modelBuilt = true } else if case .poses = request { posesFinished = true }
                case .requestError(let request, let error):
                    if case .poses = request {
                        posesFinished = true
                    } else {
                        photogrammetry = nil
                        phase = .failed("Reconstruction failed: \(error.localizedDescription)")
                        return
                    }
                case .processingComplete:
                    posesFinished = true
                case .processingCancelled:
                    photogrammetry = nil
                    phase = .failed("Reconstruction was cancelled.")
                    return
                default:
                    break
                }
                if modelBuilt && posesFinished {
                    photogrammetry = nil
                    await save(built, from: workspace, to: outputURL, upright: Self.upright(poses, cameras: cameras))
                    return
                }
            }
            if !Task.isCancelled {
                photogrammetry = nil
                if modelBuilt {
                    await save(built, from: workspace, to: outputURL, upright: Self.upright(poses, cameras: cameras))
                } else {
                    phase = .failed("Reconstruction ended before saving a model.")
                }
            }
        } catch {
            if !Task.isCancelled {
                photogrammetry = nil
                phase = .failed("Reconstruction failed: \(error.localizedDescription)")
            }
        }
    }

    private static func upright(_ poses: PhotogrammetrySession.Poses?,
                                cameras: [String: SIMD3<Float>]) -> SpaceScanUpright.Rotation? {
        guard let poses else { return nil }
        var model: [SpaceScanUpright.Point] = []
        var world: [SpaceScanUpright.Point] = []
        for (sample, pose) in poses.posesBySample {
            guard let name = poses.urlsBySample[sample]?.deletingPathExtension().lastPathComponent,
                  let camera = cameras[name] else { continue }
            model.append(SpaceScanUpright.Point(pose.translation))
            world.append(SpaceScanUpright.Point(camera))
        }
        return SpaceScanUpright.rotation(fromModel: model, toWorld: world)
    }

    private func save(_ built: URL, from workspace: URL, to outputURL: URL, upright: SpaceScanUpright.Rotation?) async {
        func complete() async {
            let capture = workspace.appendingPathComponent("Capture.lidarpoints")
            if FileManager.default.fileExists(atPath: capture.path) {
                let destination = await Task.detached(priority: .userInitiated) {
                    PointCloudWriter.captureURL(for: outputURL)
                }.value
                guard !Task.isCancelled else {
                    try? FileManager.default.removeItem(at: outputURL)
                    return
                }
                if let destination {
                    try? FileManager.default.moveItem(at: capture, to: destination)
                }
            }
            phase = .done(outputURL)
        }
        if let upright {
            let written = await Task.detached(priority: .userInitiated) {
                (try? SpaceScanUpright.writeUpright(built, rotation: upright, to: outputURL)) != nil
            }.value
            guard !Task.isCancelled else {
                if written { try? FileManager.default.removeItem(at: outputURL) }
                return
            }
            if written {
                try? FileManager.default.removeItem(at: built)
                await complete()
                return
            }
            try? FileManager.default.removeItem(at: outputURL)
        }
        do {
            try FileManager.default.moveItem(at: built, to: outputURL)
            await complete()
        } catch {
            phase = .failed("Couldn't save the model: \(error.localizedDescription)")
        }
    }
}
