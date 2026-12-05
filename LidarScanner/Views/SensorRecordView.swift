import ARKit
import AVFoundation
import Combine
import RealityKit
import SwiftUI

/// Sensor Recording: writes everything the sensors say into one zip in My Scans —
/// `video.mp4` (the camera, HEVC), `depth.raw` (LiDAR metres + confidence per frame),
/// `metadata.jsonl` (timestamp, camera pose, intrinsics, exposure per frame) and
/// `gps.jsonl` (lat/lon fixes). ARKit runs in sensor orientation, like the other modes.
struct SensorRecordView: View {
    @EnvironmentObject private var store: ScanStore
    @Environment(\.dismiss) private var dismiss
    @StateObject private var capture: SensorRecordingSession
    @State private var showsSaved = false

    init() {
        _capture = StateObject(wrappedValue: SensorRecordingSession(outputDirectory: ScanStore().directory))
    }

    var body: some View {
        ZStack {
            SensorRecordingCamera(capture: capture)
                .ignoresSafeArea()
            VStack {
                topBar
                status
                Spacer()
                controls
            }
            .padding()
        }
        .alert("Recording saved", isPresented: $showsSaved, presenting: capture.savedURL) { _ in
            Button("Done") { dismiss() }
        } message: { url in
            Text("Saved to My Scans as \(url.lastPathComponent).")
        }
        .onChange(of: capture.savedURL) { _, url in showsSaved = url != nil }
        .alert("Recording failed", isPresented: .init(get: { capture.failure != nil }, set: { _ in })) {
            Button("Close") { dismiss() }
        } message: {
            Text(capture.failure ?? "")
        }
    }

    private var topBar: some View {
        HStack {
            Button("Cancel") { dismiss() }
                .accessibilityIdentifier("closeButton")
            Spacer()
            Text("Sensor Recording").font(.headline)
            Spacer()
            Color.clear.frame(width: 60, height: 1)
        }
    }

    private var status: some View {
        VStack(spacing: 8) {
            if capture.phase == .recording {
                Label(String(format: "%02d:%02d", Int(capture.elapsed) / 60, Int(capture.elapsed) % 60),
                      systemImage: "record.circle").font(.title2).foregroundStyle(.red)
                    .accessibilityIdentifier("recordingDuration")
            }
            Text("\(capture.frameCount) frames captured, \(capture.droppedFrames) dropped")
                .font(.footnote.monospacedDigit()).foregroundStyle(.white)
                .shadow(radius: 2)
                .accessibilityIdentifier("recordingFrames")
            Text(gpsLine).font(.footnote.monospacedDigit()).foregroundStyle(.white)
                .shadow(radius: 2)
                .accessibilityIdentifier("gpsStatus")
        }
        .padding(.top, 8)
    }

    private var gpsLine: String {
        if capture.locationDenied { return "GPS denied in Settings" }
        guard let location = capture.location else { return "Waiting for GPS…" }
        return "GPS " + SensorLocation(location: location).summary
    }

    private var controls: some View {
        VStack(spacing: 10) {
            Button {
                capture.phase == .recording ? capture.stop() : capture.startRecording()
            } label: {
                Label(capture.phase == .recording ? "Stop & Save" : "Record",
                      systemImage: capture.phase == .recording ? "stop.circle.fill" : "record.circle")
                    .font(.title3.bold())
                    .padding(.horizontal, 24).padding(.vertical, 12)
                    .background(.regularMaterial, in: Capsule())
            }
            .disabled(capture.phase == .saving)
            .accessibilityIdentifier("recordToggleButton")
            Text("Video, LiDAR depth, camera pose, timestamps and GPS are saved for every frame.")
                .font(.caption).foregroundStyle(.white).shadow(radius: 2)
                .multilineTextAlignment(.center)
        }
    }
}

private struct SensorRecordingCamera: UIViewRepresentable {
    let capture: SensorRecordingSession

    func makeCoordinator() -> SensorRecordingSession { capture }

    func makeUIView(context: Context) -> ARView {
        let view = ARView(frame: .zero, cameraMode: .ar, automaticallyConfigureSession: false)
        capture.start(in: view)
        return view
    }

    func updateUIView(_ view: ARView, context: Context) {}

    static func dismantleUIView(_ view: ARView, coordinator: SensorRecordingSession) {
        coordinator.stop()
    }
}

@MainActor
final class SensorRecordingSession: NSObject, ObservableObject, ARSessionDelegate {
    enum Phase: Equatable { case idle, recording, saving }

    @Published private(set) var phase: Phase = .idle
    @Published private(set) var frameCount = 0
    @Published private(set) var droppedFrames = 0
    @Published private(set) var elapsed: TimeInterval = 0
    @Published private(set) var isTracking = false
    @Published private(set) var location: CLLocation?
    @Published private(set) var locationDenied = false
    @Published private(set) var savedURL: URL?
    @Published private(set) var failure: String?

    private let locationRecorder = LocationRecorder()
    private var cancellables: Set<AnyCancellable> = []
    private var view: ARView?
    private var directory: URL?
    private let outputDirectory: URL
    private var writer: AVAssetWriter?
    private var input: AVAssetWriterInput?
    private var adaptor: AVAssetWriterInputPixelBufferAdaptor?
    private var videoSize = (width: 0, height: 0)
    private var metadataFile: FileHandle?
    private var depthWriter: DepthRecordingWriter?
    private var startTime: Double = 0
    private var startUnixTime = 0.0
    private var firstLocation: SensorLocation?
    private var publishedFrames = -30
    private let encoder = JSONEncoder()

    init(outputDirectory: URL) {
        self.outputDirectory = outputDirectory
        super.init()
        locationRecorder.$location.sink { [weak self] location in self?.location = location }.store(in: &cancellables)
        locationRecorder.$isDenied.sink { [weak self] denied in self?.locationDenied = denied }.store(in: &cancellables)
    }

    func start(in arView: ARView) {
        view = arView
        runConfiguration(on: arView.session)
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("Recording-\(Int(Date().timeIntervalSince1970))", isDirectory: true)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        self.directory = directory
        locationRecorder.start(logTo: directory.appendingPathComponent("gps.jsonl"))
        FileManager.default.createFile(atPath: directory.appendingPathComponent("metadata.jsonl").path, contents: nil)
        metadataFile = try? FileHandle(forWritingTo: directory.appendingPathComponent("metadata.jsonl"))
    }

    func startRecording() {
        guard let view, phase == .idle else { return }
        runConfiguration(on: view.session)
        phase = .recording
    }

    private func runConfiguration(on session: ARSession) {
        let configuration = ARWorldTrackingConfiguration()
        if ARWorldTrackingConfiguration.supportsFrameSemantics(.sceneDepth) {
            configuration.frameSemantics.insert(.sceneDepth)
        }
        session.delegateQueue = .main
        session.delegate = self
        session.run(configuration)
    }

    /// Finishes the video, depth and metadata files and zips the bundle into My Scans.
    func stop() {
        guard phase == .recording, let directory else { return }
        phase = .saving
        locationRecorder.stop()
        input?.markAsFinished()
        let writer = self.writer
        let depthWriter = self.depthWriter
        let metadataFile = self.metadataFile
        Task { [weak self] in
            if let writer {
                await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                    writer.finishWriting { continuation.resume() }
                }
            }
            try? depthWriter?.finalize()
            try? metadataFile?.close()
            self?.finish(directory: directory, writer: writer)
        }
    }

    nonisolated func session(_ session: ARSession, didUpdate frame: ARFrame) {
        MainActor.assumeIsolated { handle(frame) }
    }

    private func handle(_ frame: ARFrame) {
        guard phase == .recording else { return }
        if writer == nil, !setUpVideoWriter(frame) {
            fail("Couldn't start the video writer. Free up storage and try again.")
            return
        }
        isTracking = {
            if case .normal = frame.camera.trackingState { return true }
            return false
        }()
        guard startTime > 0 else { return }
        let videoSeconds = frame.timestamp - startTime

        var appended = false
        if let input, let adaptor, input.isReadyForMoreMediaData, writer?.status == .writing {
            appended = adaptor.append(frame.capturedImage,
                                      withPresentationTime: CMTime(seconds: frame.timestamp, preferredTimescale: 600))
        }
        if !appended { droppedFrames += 1 }

        var depthRange = (offset: 0, depthBytes: 0, confidenceBytes: 0)
        if let sceneDepth = frame.sceneDepth, let depth = Self.values(Float32.self, of: sceneDepth.depthMap) {
            if depthWriter == nil, !setUpDepthWriter(width: CVPixelBufferGetWidth(sceneDepth.depthMap),
                                                     height: CVPixelBufferGetHeight(sceneDepth.depthMap)) {
                fail("Couldn't write the depth file. Free up storage and try again.")
                return
            }
            depthRange = (try? depthWriter?.append(depth: depth,
                                                   confidence: sceneDepth.confidenceMap.flatMap { Self.values(UInt8.self, of: $0) }))
                ?? (0, 0, 0)
        }

        let k = frame.camera.intrinsics
        let resolution = frame.camera.imageResolution
        let sensorFrame = SensorFrame(
            timestamp: frame.timestamp,
            unixTime: Date().timeIntervalSince1970,
            videoSeconds: videoSeconds,
            pose: frame.camera.transform.columnMajor,
            intrinsics: CameraIntrinsics(fx: Double(k[0][0]), fy: Double(k[1][1]), cx: Double(k[2][0]), cy: Double(k[2][1]),
                                         width: Int(resolution.width), height: Int(resolution.height)),
            imageOrientation: Self.exifOrientation,
            trackingState: Self.describe(frame.camera.trackingState),
            worldMapping: Self.describe(frame.worldMappingStatus),
            exposureDurationSeconds: frame.camera.exposureDuration,
            exposureOffset: frame.camera.exposureOffset,
            depthOffset: depthRange.offset, depthBytes: depthRange.depthBytes, depthConfidenceBytes: depthRange.confidenceBytes,
            gps: locationRecorder.location.flatMap { SensorLocation(location: $0) })
        if let line = try? encoder.encode(sensorFrame) {
            try? metadataFile?.write(contentsOf: line + Data("\n".utf8))
        }
        if firstLocation == nil { firstLocation = sensorFrame.gps }

        frameCount += 1
        if frameCount - publishedFrames >= 30 {
            publishedFrames = frameCount
            elapsed = videoSeconds
        }
    }

    private func setUpVideoWriter(_ frame: ARFrame) -> Bool {
        guard let directory else { return false }
        let width = CVPixelBufferGetWidth(frame.capturedImage)
        let height = CVPixelBufferGetHeight(frame.capturedImage)
        videoSize = (width, height)
        writer = try? AVAssetWriter(outputURL: directory.appendingPathComponent("video.mp4"), fileType: .mp4)
        input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.hevc,
            AVVideoWidthKey: width,
            AVVideoHeightKey: height,
            AVVideoCompressionPropertiesKey: [AVVideoAverageBitRateKey: 12_000_000],
        ])
        input?.transform = CGAffineTransform(rotationAngle: .pi / 2)
        guard let writer, let input else { return false }
        adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: nil)
        writer.add(input)
        writer.startWriting()
        writer.startSession(atSourceTime: CMTime(seconds: frame.timestamp, preferredTimescale: 600))
        startTime = frame.timestamp
        startUnixTime = Date().timeIntervalSince1970
        return writer.status == .writing
    }

    private func setUpDepthWriter(width: Int, height: Int) -> Bool {
        guard let directory else { return false }
        depthWriter = try? DepthRecordingWriter(url: directory.appendingPathComponent("depth.raw"), width: width, height: height)
        return depthWriter != nil
    }

    private func finish(directory: URL, writer: AVAssetWriter?) {
        let summary = RecordingSummary(
            startedUnixTime: startUnixTime, endedUnixTime: Date().timeIntervalSince1970,
            frameCount: frameCount, droppedFrames: droppedFrames,
            videoCodec: "hevc", videoWidth: videoSize.width, videoHeight: videoSize.height,
            videoOrientationDegrees: 90, depthWidth: depthWriter?.width ?? 0, depthHeight: depthWriter?.height ?? 0,
            depthFormat: DepthRecordingWriter.magic + " float32 metres row-major + confidence bytes",
            deviceModel: Self.deviceModel,
            systemVersion: UIDevice.current.systemVersion,
            appVersion: Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "",
            startLocation: firstLocation, endLocation: locationRecorder.location.flatMap { SensorLocation(location: $0) })
        if let data = try? encoder.encode(summary) {
            try? data.write(to: directory.appendingPathComponent("summary.json"))
        }
        let name = Self.dateFormatter.string(from: Date())
        let destination = outputDirectory.appendingPathComponent("\(ScanKind.record.rawValue) \(name).zip")
        do {
            try RecordingZip.zip(directory: directory, to: destination)
            try? FileManager.default.removeItem(at: directory)
            savedURL = destination
        } catch {
            failure = "Couldn't bundle the recording: \(error.localizedDescription)"
        }
        phase = .idle
        view?.session.pause()
    }

    private func fail(_ message: String) {
        phase = .idle
        failure = message
        view?.session.pause()
    }

    /// The sensor is landscape-right natively; a portrait phone needs a 90° CW rotation (EXIF 6).
    private static var exifOrientation: Int {
        switch UIDevice.current.orientation {
        case .portrait: return 6
        case .portraitUpsideDown: return 8
        case .landscapeLeft: return 3
        default: return 1
        }
    }

    private static func describe(_ tracking: ARCamera.TrackingState) -> String {
        switch tracking {
        case .normal: return "normal"
        case .notAvailable: return "notAvailable"
        case .limited(let reason): return "limited(\(describe(reason)))"
        }
    }

    private static func describe(_ reason: ARCamera.TrackingState.Reason) -> String {
        switch reason {
        case .excessiveMotion: return "excessiveMotion"
        case .insufficientFeatures: return "insufficientFeatures"
        case .initializing: return "initializing"
        case .relocalizing: return "relocalizing"
        @unknown default: return "unknown"
        }
    }

    private static func describe(_ status: ARFrame.WorldMappingStatus) -> String {
        switch status {
        case .notAvailable: return "notAvailable"
        case .limited: return "limited"
        case .extending: return "extending"
        case .mapped: return "mapped"
        @unknown default: return "unknown"
        }
    }

    static func values<T>(_ type: T.Type, of buffer: CVPixelBuffer) -> [T]? {
        CVPixelBufferLockBaseAddress(buffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(buffer) else { return nil }
        let width = CVPixelBufferGetWidth(buffer), height = CVPixelBufferGetHeight(buffer), rowBytes = CVPixelBufferGetBytesPerRow(buffer)
        var out: [T] = []
        out.reserveCapacity(width * height)
        for row in 0..<height {
            let pointer = (base + row * rowBytes).assumingMemoryBound(to: T.self)
            out.append(contentsOf: UnsafeBufferPointer(start: pointer, count: width))
        }
        return out
    }

    private static let dateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd HH-mm-ss"
        return formatter
    }()

    private static let deviceModel: String = {
        var systemInfo = utsname()
        uname(&systemInfo)
        return withUnsafeBytes(of: &systemInfo.machine) { raw in
            String(cString: raw.baseAddress!.assumingMemoryBound(to: CChar.self))
        }
    }()
}

private extension simd_float4x4 {
    /// Column-major, matching `CameraPose.cameraTransform` in DepthCapture.
    var columnMajor: [Float] {
        [columns.0, columns.1, columns.2, columns.3].flatMap { [$0.x, $0.y, $0.z, $0.w] }
    }
}
