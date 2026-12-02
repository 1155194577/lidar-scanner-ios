import RealityKit
import SwiftUI

/// Area-mode Object Capture (iOS 18): walk slowly around a room or area and rebuild it
/// as a textured, metric-scale USDZ entirely on-device. There is no bounding box and no
/// scan passes — capture one continuous sweep, then reconstruct from all the photos.
struct SpaceScanView: View {
    @EnvironmentObject private var store: ScanStore
    @Environment(\.dismiss) private var dismiss
    @StateObject private var model = SpaceScanModel()
    @State private var previewURL: URL?
    @State private var highlightsCoverage = true

    var body: some View {
        ZStack {
            if let session = model.session {
                captureArea(session)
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
                .overlay(alignment: .top) { topBar() }
            }
        }
        .onAppear { model.start(outputURL: store.newScanURL(kind: .space)) }
        .onDisappear { model.cancel() }
        .onChange(of: model.phase) { _, phase in
            if case .done = phase { store.reload() }
        }
        .quickLookPreview($previewURL)
    }

    @ViewBuilder
    private func captureArea(_ session: ObjectCaptureSession) -> some View {
        if #available(iOS 18.0, *) {
            // Hides the object-selection reticle so the start button reads as entering area mode.
            ObjectCaptureView(session: session, cameraFeedOverlay: {
                SpaceCoverageContrast(session: session, isEnabled: $highlightsCoverage)
            })
            .hideObjectReticle()
            .ignoresSafeArea()
        } else {
            ObjectCaptureView(session: session)
                .ignoresSafeArea()
        }
        VStack {
            topBar(session: session)
            Spacer()
            SpaceCaptureControls(session: session)
                .padding()
        }
    }

    private func topBar(session: ObjectCaptureSession? = nil) -> some View {
        HStack {
            Button(model.isFinished ? "Close" : "Cancel") {
                model.cancel()
                dismiss()
            }
            .buttonStyle(.bordered)
            Spacer()
            if #available(iOS 18.0, *), let session,
               SpaceScanModel.canReviewCoverage(state: session.state, shots: session.numberOfShotsTaken) {
                Toggle(isOn: $highlightsCoverage) {
                    Label("Coverage contrast", systemImage: "circle.lefthalf.filled")
                        .labelStyle(.iconOnly)
                }
                .toggleStyle(.button)
                SpaceCoverageButton(session: session)
            }
        }
        .padding()
    }

    @ViewBuilder
    private var status: some View {
        switch model.phase {
        case .preparing, .capturing:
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

private struct SpaceCoverageContrast: View {
    let session: ObjectCaptureSession
    @Binding var isEnabled: Bool

    var body: some View {
        let highlight = SpaceScanModel.shouldHighlightCoverage(
            state: session.state, shots: session.numberOfShotsTaken, enabled: isEnabled,
            paused: session.isPaused, trackingNormally: session.cameraTracking == .normal
        )
        Color.black.opacity(highlight ? 0.38 : 0)
            .ignoresSafeArea()
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

@available(iOS 18.0, *)
private struct SpaceCoverageButton: View {
    let session: ObjectCaptureSession
    @State private var isReviewing = false

    var body: some View {
        Button("Coverage") {
            session.pause()
            isReviewing = true
        }
        .buttonStyle(.bordered)
        .sheet(isPresented: $isReviewing, onDismiss: resumeCapture) {
            VStack(spacing: 16) {
                Text("Capture Coverage")
                    .font(.title2.bold())
                GeometryReader { geometry in
                    let side = min(geometry.size.width, geometry.size.height)
                    ObjectCapturePointCloudView(session: session)
                        .showShotLocations()
                        .frame(width: side, height: side)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                Text("Markers show where you took photos, not whether every surface is covered. Drag to look around.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                Button("Resume Capture") { isReviewing = false }
                    .buttonStyle(.borderedProminent)
            }
            .padding()
        }
    }

    private func resumeCapture() {
        if session.state == .capturing { session.resume() }
    }
}

private struct SpaceCaptureControls: View {
    let session: ObjectCaptureSession
    @State private var confirmsEarlyFinish = false

    var body: some View {
        VStack(spacing: 12) {
            if let hint {
                Text(hint)
                    .font(.footnote)
                    .multilineTextAlignment(.center)
                    .padding(10)
                    .background(.thinMaterial, in: Capsule())
            }
            HStack {
                switch session.state {
                case .ready:
                    primaryButton("Start Capture") { session.startCapturing() }
                case .capturing:
                    photoCount
                    Spacer()
                    switch finish {
                    case .unavailable:
                        EmptyView()
                    case .early:
                        Button("Finish & Build") { confirmsEarlyFinish = true }
                            .buttonStyle(.borderedProminent)
                    case .atLimit:
                        Button("Finish & Build") { session.finish() }
                            .buttonStyle(.borderedProminent)
                    }
                case .finishing:
                    ProgressView("Saving photos…")
                default:
                    EmptyView()
                }
            }
        }
        .padding(12)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16))
        .alert("Finish with fewer photos?", isPresented: $confirmsEarlyFinish) {
            Button("Keep Scanning", role: .cancel) {}
            Button("Build Anyway") { session.finish() }
        } message: {
            Text("Areas captured with fewer photos can come out with missing surfaces. Keep sweeping until every side is covered.")
        }
    }

    private var finish: SpaceScanModel.CaptureFinish {
        SpaceScanModel.CaptureFinish(shots: session.numberOfShotsTaken, limit: session.maximumNumberOfInputImages)
    }

    private var photoCount: some View {
        Text("\(session.numberOfShotsTaken) / \(session.maximumNumberOfInputImages) photos")
            .font(.footnote.monospacedDigit())
            .padding(10)
            .background(.thinMaterial, in: Capsule())
    }

    private var hint: String? {
        switch session.state {
        case .ready:
            return "Aim anywhere in the space and tap Start Capture — no box needed."
        case .capturing:
            if finish == .atLimit {
                return "Photo limit reached. Build this scan now. For more coverage, scan a smaller area separately."
            }
            return "Bright dots show collected LiDAR points. Sweep sparse areas slowly from another angle, including the floor."
        default:
            return nil
        }
    }

    private func primaryButton(_ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title).frame(maxWidth: .infinity)
        }
        .buttonStyle(.borderedProminent)
        .controlSize(.large)
    }
}

/// Runs the area-mode capture and reconstructs the USDZ on-device with PhotogrammetrySession.
/// Unlike Object Scan there is no bounding box, no scan passes and no gap rescan; object masking
/// stays off because the whole scene is the subject.
@MainActor
final class SpaceScanModel: ObservableObject {
    nonisolated static func canReviewCoverage(state: ObjectCaptureSession.CaptureState, shots: Int) -> Bool {
        state == .capturing && shots > 0
    }

    nonisolated static func shouldHighlightCoverage(
        state: ObjectCaptureSession.CaptureState, shots: Int, enabled: Bool, paused: Bool, trackingNormally: Bool
    ) -> Bool {
        enabled && !paused && trackingNormally && canReviewCoverage(state: state, shots: shots)
    }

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
        case preparing, capturing
        case reconstructing(Double)
        case done(URL)
        case failed(String)
    }

    @Published private(set) var phase: Phase = .preparing
    @Published private(set) var session: ObjectCaptureSession?

    private var workspace: URL?
    private var outputURL: URL?
    private var tasks: [Task<Void, Never>] = []
    private var photogrammetry: PhotogrammetrySession?

    var isFinished: Bool {
        switch phase {
        case .done, .failed: return true
        default: return false
        }
    }

    private var imagesDirectory: URL? {
        workspace?.appendingPathComponent("Images", isDirectory: true)
    }

    func start(outputURL: URL) {
        cancel()
        let workspace = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("SpaceCapture/\(UUID().uuidString)", isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: workspace.appendingPathComponent("Images", isDirectory: true),
                                                    withIntermediateDirectories: true)
        } catch {
            phase = .failed("Couldn't prepare storage: \(error.localizedDescription)")
            return
        }
        self.workspace = workspace
        self.outputURL = outputURL
        beginCapture()
    }

    func cancel() {
        tasks.forEach { $0.cancel() }
        tasks.removeAll()
        photogrammetry?.cancel()
        photogrammetry = nil
        session?.cancel()
        session = nil
        if let workspace {
            try? FileManager.default.removeItem(at: workspace)
        }
        workspace = nil
    }

    private func beginCapture() {
        guard let workspace else { return }
        let images = workspace.appendingPathComponent("Images", isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: images, withIntermediateDirectories: true)
        } catch {
            phase = .failed("Couldn't prepare storage: \(error.localizedDescription)")
            return
        }

        let session = ObjectCaptureSession()
        // Area mode: skip startDetecting() entirely and go straight to capturing.
        var configuration = ObjectCaptureSession.Configuration()
        configuration.isOverCaptureEnabled = false
        session.start(imagesDirectory: images, configuration: configuration)
        self.session = session
        phase = .capturing

        tasks.append(Task { [weak self] in
            for await state in session.stateUpdates {
                self?.handle(state, images: images)
            }
        })
    }

    private func handle(_ state: ObjectCaptureSession.CaptureState, images: URL) {
        switch state {
        case .completed:
            session = nil
            reconstruct(images: images)
        case .failed(let error):
            if case ObjectCaptureSession.Error.cancelled = error { return }
            session = nil
            phase = .failed("Capture failed: \(error.localizedDescription)")
        default:
            break
        }
    }

    private func reconstruct(images: URL) {
        guard let workspace, let outputURL else { return }
        phase = .reconstructing(0)
        var configuration = PhotogrammetrySession.Configuration()
        configuration.sampleOrdering = .sequential
        configuration.isObjectMaskingEnabled = false
        let built = workspace.appendingPathComponent("Space.usdz")

        tasks.append(Task { [weak self] in
            do {
                let photogrammetry = try PhotogrammetrySession(input: images, configuration: configuration)
                self?.photogrammetry = photogrammetry
                try photogrammetry.process(requests: [.modelFile(url: built)])
                for try await output in photogrammetry.outputs {
                    guard let self else { return }
                    switch output {
                    case .requestProgress(_, let fraction):
                        self.phase = .reconstructing(fraction)
                    case .requestComplete:
                        self.photogrammetry = nil
                        await self.save(built, to: outputURL)
                    case .requestError(_, let error):
                        self.phase = .failed("Reconstruction failed: \(error.localizedDescription)")
                    case .processingCancelled:
                        self.phase = .failed("Reconstruction was cancelled.")
                    default:
                        break
                    }
                }
            } catch {
                self?.phase = .failed("Reconstruction failed: \(error.localizedDescription)")
            }
        })
    }

    private func save(_ built: URL, to outputURL: URL) async {
        let manager = FileManager.default
        do {
            if manager.fileExists(atPath: outputURL.path) {
                _ = try manager.replaceItemAt(outputURL, withItemAt: built)
            } else {
                try manager.moveItem(at: built, to: outputURL)
            }
        } catch {
            phase = .failed("Couldn't save the model: \(error.localizedDescription)")
            return
        }
        phase = .done(outputURL)
    }
}
