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
    @Environment(\.dismiss) private var dismiss
    @StateObject private var capture: SensorRecordingSession
    @State private var showsSaved = false

    init(store: ScanStore) {
        _capture = StateObject(wrappedValue: SensorRecordingSession(store: store))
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
        .interactiveDismissDisabled(capture.phase != .idle)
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
            Button("Cancel") {
                capture.cancel()
                dismiss()
            }
                .disabled(capture.phase == .saving)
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
        coordinator.cancel()
    }
}

@MainActor
final class SensorRecordingSession: NSObject, ObservableObject, ARSessionDelegate {
    enum Phase: Equatable { case idle, recording, saving }

    @Published private(set) var phase: Phase = .idle
    @Published private(set) var frameCount = 0
    @Published private(set) var droppedFrames = 0
    @Published private(set) var elapsed: TimeInterval = 0
    @Published private(set) var location: CLLocation?
    @Published private(set) var locationDenied = false
    @Published private(set) var savedURL: URL?
    @Published private(set) var failure: String?

    private let locationRecorder = LocationRecorder()
    private var cancellables: Set<AnyCancellable> = []
    private weak var view: ARView?
    private var directory: URL?
    private let store: ScanStore
    private var writer: AVAssetWriter?
    private var input: AVAssetWriterInput?
    private var adaptor: AVAssetWriterInputPixelBufferAdaptor?
    private var videoSize = (width: 0, height: 0)
    private var bundleWriter: RecordingBundleWriter?
    private let ioQueue = DispatchQueue(label: "com.lidarscanner.recording-io", qos: .utility)
    private let frameSlots = DispatchSemaphore(value: 8)
    private let gpsSlots = DispatchSemaphore(value: 8)
    private var writtenVideoFrames = 0
    private var droppedCaptureFrames = 0
    private var startTime: Double?
    private var startUnixTime = 0.0
    private var publishedFrames = -30
    private var sessionInterrupted = false
    private var poseSegments = RecordingPoseSegments()
    private var observesDeviceOrientation = false

    init(store: ScanStore) {
        self.store = store
        super.init()
        locationRecorder.$location.sink { [weak self] location in self?.location = location }.store(in: &cancellables)
        locationRecorder.$isDenied.sink { [weak self] denied in self?.locationDenied = denied }.store(in: &cancellables)
        locationRecorder.onLocations = { [weak self] fixes in self?.recordLocations(fixes) }
    }

    func start(in arView: ARView) {
        view = arView
        let configuration = ARWorldTrackingConfiguration()
        if ARWorldTrackingConfiguration.supportsFrameSemantics(.sceneDepth) {
            configuration.frameSemantics.insert(.sceneDepth)
        }
        arView.session.delegateQueue = .main
        arView.session.delegate = self
        arView.session.run(configuration)
    }

    func startRecording() {
        guard view != nil, phase == .idle else { return }
        do {
            let directory = try RecordingArchive.makeWorkingDirectory(in: store.directory)
            self.directory = directory
            bundleWriter = try RecordingBundleWriter(directory: directory)
        } catch {
            fail("Couldn't prepare the recording: \(error.localizedDescription)")
            return
        }
        startUnixTime = Date().timeIntervalSince1970
        phase = .recording
        UIDevice.current.beginGeneratingDeviceOrientationNotifications()
        observesDeviceOrientation = true
        locationRecorder.start()
    }

    func stop() {
        guard phase == .recording, let directory, let bundleWriter else { return }
        guard let writer, writer.status == .writing, writtenVideoFrames > 0 else {
            fail(writer?.error?.localizedDescription ?? "No video frames were recorded.")
            return
        }
        let endedUnixTime = Date().timeIntervalSince1970
        phase = .saving
        stopCapture()
        input?.markAsFinished()
        let destination = store.newScanURL(kind: .record)
        let summary = RecordingSummary(
            startedUnixTime: startUnixTime, endedUnixTime: endedUnixTime,
            frameCount: frameCount, droppedFrames: droppedFrames, droppedCaptureFrames: droppedCaptureFrames,
            videoCodec: "hevc", videoWidth: videoSize.width, videoHeight: videoSize.height,
            videoOrientationDegrees: 90, depthWidth: 0, depthHeight: 0,
            depthFormat: DepthRecordingWriter.magic + " float32 metres row-major + confidence bytes",
            deviceModel: Self.deviceModel,
            systemVersion: UIDevice.current.systemVersion,
            appVersion: Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "",
            startLocation: nil, endLocation: nil)
        let ioQueue = self.ioQueue
        self.directory = nil
        self.bundleWriter = nil
        self.writer = nil
        input = nil
        adaptor = nil
        writer.finishWriting { [weak self] in
            ioQueue.async {
                let result = Result {
                    do {
                        guard writer.status == .completed else {
                            throw writer.error ?? RecordingFileError.missingOutput("video.mp4")
                        }
                        try bundleWriter.finalize(summary)
                    } catch {
                        bundleWriter.close()
                        if let recovery = RecordingArchive.reconcileCapture(directory, in: destination.deletingLastPathComponent()) {
                            throw RecordingArchive.RecoveryError(operation: "finish the recording", underlying: error,
                                                                 recoveryDirectory: recovery)
                        }
                        throw error
                    }
                    try RecordingArchive.publish(directory: directory, to: destination, zip: RecordingZip.zip)
                }
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    switch result {
                    case .success: savedURL = destination
                    case .failure(let error): failure = "Couldn't save the recording: \(error.localizedDescription)"
                    }
                    phase = .idle
                }
            }
        }
    }

    func cancel() {
        stopCapture()
        guard phase != .saving else { return }
        if let writer, writer.status == .writing { writer.cancelWriting() }
        writer = nil
        input = nil
        adaptor = nil
        let bundleWriter = self.bundleWriter
        self.bundleWriter = nil
        if let directory {
            self.directory = nil
            ioQueue.async {
                bundleWriter?.close()
                try? FileManager.default.removeItem(at: directory)
            }
        }
        phase = .idle
    }

    private func stopCapture() {
        locationRecorder.stop()
        if observesDeviceOrientation {
            UIDevice.current.endGeneratingDeviceOrientationNotifications()
            observesDeviceOrientation = false
        }
        view?.session.delegate = nil
        view?.session.pause()
        view = nil
    }

    private func recordLocations(_ fixes: [SensorLocation]) {
        guard phase == .recording, let bundleWriter, !fixes.isEmpty else { return }
        let gpsSlots = self.gpsSlots
        guard gpsSlots.wait(timeout: .now()) == .success else {
            fail("Couldn't keep up with GPS writes.")
            return
        }
        let window = startUnixTime...max(startUnixTime, Date().timeIntervalSince1970)
        ioQueue.async {
            defer { gpsSlots.signal() }
            bundleWriter.writeLocations(fixes, in: window)
        }
    }

    nonisolated func session(_ session: ARSession, didUpdate frame: ARFrame) {
        MainActor.assumeIsolated { handle(frame) }
    }

    nonisolated func sessionWasInterrupted(_ session: ARSession) {
        MainActor.assumeIsolated {
            guard view?.session === session else { return }
            sessionInterrupted = true
            if phase == .recording { poseSegments.markInterruption() }
        }
    }

    nonisolated func sessionInterruptionEnded(_ session: ARSession) {
        MainActor.assumeIsolated {
            guard view?.session === session else { return }
            sessionInterrupted = false
        }
    }

    nonisolated func session(_ session: ARSession, didFailWithError error: Error) {
        MainActor.assumeIsolated {
            guard view?.session === session, phase != .saving else { return }
            fail("The camera session failed: \(error.localizedDescription)")
        }
    }

    private func handle(_ frame: ARFrame) {
        guard phase == .recording, !sessionInterrupted, let bundleWriter else { return }
        let tracking = frame.camera.trackingState
        let isRelocalizing: Bool
        if case .limited(.relocalizing) = tracking { isRelocalizing = true } else { isRelocalizing = false }
        let poseSegment = poseSegments.segmentForFrame(isRelocalizing: isRelocalizing)
        let frameSlots = self.frameSlots
        guard frameSlots.wait(timeout: .now()) == .success else {
            droppedFrames += 1
            droppedCaptureFrames += 1
            return
        }
        let sampledUnixTime = Date().timeIntervalSince1970
        let captureUnixTime = RecordingFrameClock.unixTime(capturedAt: frame.timestamp,
                                                           sampledAt: ProcessInfo.processInfo.systemUptime,
                                                           unixTime: sampledUnixTime)
        do {
            if writer == nil { try setUpVideoWriter(frame) }
        } catch {
            frameSlots.signal()
            fail("Couldn't start the video writer: \(error.localizedDescription)")
            return
        }
        guard let startTime, let writer, writer.status == .writing else {
            frameSlots.signal()
            fail(self.writer?.error?.localizedDescription ?? "The video writer stopped unexpectedly.")
            return
        }
        let presentationTime = CMTime(seconds: frame.timestamp - startTime, preferredTimescale: 60_000)
        let videoSeconds = presentationTime.seconds

        let appended = input?.isReadyForMoreMediaData == true
            && adaptor?.append(frame.capturedImage, withPresentationTime: presentationTime) == true
        if appended {
            writtenVideoFrames += 1
        } else {
            droppedFrames += 1
        }

        // Copy the depth out on the main actor (the pixel buffer is recycled by ARKit);
        // the file writes happen on `ioQueue` below.
        var depthCopy: RecordingDepth?
        if let sceneDepth = frame.sceneDepth, let depth = Self.values(Float32.self, of: sceneDepth.depthMap) {
            depthCopy = RecordingDepth(values: depth,
                                       confidence: sceneDepth.confidenceMap.flatMap { Self.values(UInt8.self, of: $0) },
                                       width: CVPixelBufferGetWidth(sceneDepth.depthMap),
                                       height: CVPixelBufferGetHeight(sceneDepth.depthMap))
        }

        let k = frame.camera.intrinsics
        let resolution = frame.camera.imageResolution
        let sensorFrame = SensorFrame(
            timestamp: frame.timestamp,
            unixTime: captureUnixTime,
            videoSeconds: videoSeconds,
            pose: frame.camera.transform.columnMajor,
            intrinsics: CameraIntrinsics(fx: Double(k[0][0]), fy: Double(k[1][1]), cx: Double(k[2][0]), cy: Double(k[2][1]),
                                         width: Int(resolution.width), height: Int(resolution.height)),
            imageOrientation: Self.exifOrientation(device: UIDevice.current.orientation,
                                                   interface: view?.window?.windowScene?.interfaceOrientation ?? .portrait),
            trackingState: Self.describe(tracking),
            worldMapping: Self.describe(frame.worldMappingStatus),
            exposureDurationSeconds: frame.camera.exposureDuration,
            exposureOffset: frame.camera.exposureOffset,
            depthOffset: 0, depthBytes: 0, depthConfidenceBytes: 0,
            gps: nil, videoFrameWritten: appended, poseSegment: poseSegment)

        frameCount += 1
        if frameCount - publishedFrames >= 30 {
            publishedFrames = frameCount
            elapsed = videoSeconds
        }

        // The depth range is filled in on `ioQueue`, in frame order, right before the
        // metadata line is written, so offsets stay contiguous without blocking the UI.
        let depth = depthCopy
        ioQueue.async {
            defer { frameSlots.signal() }
            bundleWriter.write(sensorFrame, depth: depth)
        }
    }

    private func setUpVideoWriter(_ frame: ARFrame) throws {
        guard let directory else { throw RecordingFileError.missingOutput("video.mp4") }
        let width = CVPixelBufferGetWidth(frame.capturedImage)
        let height = CVPixelBufferGetHeight(frame.capturedImage)
        videoSize = (width, height)
        let writer = try AVAssetWriter(outputURL: directory.appendingPathComponent("video.mp4"), fileType: .mp4)
        let settings: [String: Any] = [
            AVVideoCodecKey: AVVideoCodecType.hevc,
            AVVideoWidthKey: width,
            AVVideoHeightKey: height,
            AVVideoCompressionPropertiesKey: [AVVideoAverageBitRateKey: 12_000_000],
        ]
        guard writer.canApply(outputSettings: settings, forMediaType: .video) else {
            throw RecordingFileError.missingOutput("HEVC video")
        }
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: settings)
        input.expectsMediaDataInRealTime = true
        input.transform = CGAffineTransform(rotationAngle: .pi / 2)
        guard writer.canAdd(input) else { throw RecordingFileError.missingOutput("HEVC video") }
        writer.add(input)
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: nil)
        guard writer.startWriting() else { throw writer.error ?? RecordingFileError.missingOutput("video.mp4") }
        writer.startSession(atSourceTime: .zero)
        self.writer = writer
        self.input = input
        self.adaptor = adaptor
        startTime = frame.timestamp
    }

    private func fail(_ message: String) {
        cancel()
        failure = message
    }

    /// The sensor is landscape-right natively; a portrait phone needs a 90° CW rotation (EXIF 6).
    static func exifOrientation(device: UIDeviceOrientation, interface: UIInterfaceOrientation) -> Int {
        switch device {
        case .portrait: return 6
        case .portraitUpsideDown: return 8
        case .landscapeLeft: return 1
        case .landscapeRight: return 3
        default:
            switch interface {
            case .portraitUpsideDown: return 8
            case .landscapeLeft: return 3
            case .landscapeRight: return 1
            default: return 6
            }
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
        guard CVPixelBufferLockBaseAddress(buffer, .readOnly) == kCVReturnSuccess else { return nil }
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
