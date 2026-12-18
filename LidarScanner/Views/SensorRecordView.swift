import ARKit
import AVFoundation
import Combine
import CoreMotion
import RealityKit
import SwiftUI

/// Sensor Recording: writes everything the sensors say into one zip in My Scans —
/// `frames/` (full-resolution JPEGs, one per frame), `depth.raw` (LiDAR metres + confidence per frame),
/// optional `depth_smoothed.raw`, `metadata.jsonl` (timestamp, pose, intrinsics, exposure, light,
/// feature points per frame) and `gps.jsonl` (lat/lon fixes). ARKit runs in sensor orientation,
/// like the other modes.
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
            } else if capture.phase == .saving {
                VStack(spacing: 6) {
                    ProgressView(value: capture.saveProgress) {
                        Text("Saving recording")
                    } currentValueLabel: {
                        Text("\(Int(capture.saveProgress * 100))%")
                    }
                    .tint(.white)
                    .accessibilityIdentifier("savingProgress")
                }
                .padding(12)
                .background(.black.opacity(0.45), in: RoundedRectangle(cornerRadius: 12))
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
            Text("Full-resolution images, LiDAR depth, camera pose, timestamps and GPS are saved for every frame.")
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
        // Teardown happens mid SwiftUI update; mutating @Published state synchronously here re-enters the graph and trips the exclusivity checker.
        Task { @MainActor in coordinator.cancel() }
    }
}

@MainActor
final class SensorRecordingSession: NSObject, ObservableObject, ARSessionDelegate {
    enum Phase: Equatable { case idle, recording, saving }

    @Published private(set) var phase: Phase = .idle
    /// 0...1 while the recording is finalized and zipped.
    @Published private(set) var saveProgress: Double = 0
    @Published private(set) var frameCount = 0
    @Published private(set) var droppedFrames = 0
    @Published private(set) var elapsed: TimeInterval = 0
    @Published private(set) var location: CLLocation?
    @Published private(set) var locationDenied = false
    @Published private(set) var savedURL: URL?
    @Published private(set) var failure: String?

    private let locationRecorder = LocationRecorder()
    private let motion = CMMotionManager()
    private let motionQueue = OperationQueue()
    private var captureDevice: AVCaptureDevice?
    private var exposureLocked = false
    private var cancellables: Set<AnyCancellable> = []
    private weak var view: ARView?
    private var directory: URL?
    private let store: ScanStore
    private var bundleWriter: RecordingBundleWriter?
    private let ioQueue = DispatchQueue(label: "com.lidarscanner.recording-io", qos: .utility)
    private let frameSlots = DispatchSemaphore(value: 8)
    private let gpsSlots = DispatchSemaphore(value: 8)
    private let imuSlots = DispatchSemaphore(value: 16)
    private let auxSlots = DispatchSemaphore(value: 8)
    private let barometer = BarometerRecorder()
    private let heading = HeadingRecorder()
    private var droppedCaptureFrames = 0
    private var startTime: Double?
    private var startUnixTime = 0.0
    private var worldMappingStatus: ARFrame.WorldMappingStatus = .notAvailable
    private var publishedFrames = -30
    private var sessionInterrupted = false
    private var poseSegments = RecordingPoseSegments()
    private var observesDeviceOrientation = false
    private var firstFrameImageSize = (width: 0, height: 0)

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
        if ARWorldTrackingConfiguration.supportsFrameSemantics(.smoothedSceneDepth) {
            configuration.frameSemantics.insert(.smoothedSceneDepth)
        }
        configuration.isLightEstimationEnabled = true
        configuration.planeDetection = [.horizontal, .vertical]
        if ARWorldTrackingConfiguration.supportsSceneReconstruction(.mesh) {
            configuration.sceneReconstruction = .mesh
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
        startTime = nil
        firstFrameImageSize = (0, 0)
        phase = .recording
        UIDevice.current.beginGeneratingDeviceOrientationNotifications()
        observesDeviceOrientation = true
        locationRecorder.start()
        captureDevice = ARWorldTrackingConfiguration.configurableCaptureDeviceForPrimaryCamera
        exposureLocked = captureDevice.map(lockCamera) ?? false
        startMotionUpdates()
        startAuxiliarySensors()
    }

    func stop() {
        guard phase == .recording, let directory, let bundleWriter else { return }
        guard frameCount > 0 else {
            fail("No frames were captured.")
            return
        }
        let endedUnixTime = Date().timeIntervalSince1970
        saveProgress = 0
        phase = .saving
        let worldMap = beginWorldMapSave()
        stopCapture()
        let destination = store.newScanURL(kind: .record)
        let summary = RecordingSummary(
            startedUnixTime: startUnixTime, endedUnixTime: endedUnixTime,
            frameCount: frameCount, droppedFrames: droppedFrames, droppedCaptureFrames: droppedCaptureFrames,
            imageFormat: "jpeg", imageWidth: firstFrameImageSize.width, imageHeight: firstFrameImageSize.height,
            depthWidth: 0, depthHeight: 0, depthFormat: DepthRecordingWriter.magic + " float32 metres row-major + confidence bytes",
            deviceModel: Self.deviceModel,
            systemVersion: UIDevice.current.systemVersion,
            appVersion: Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "",
            startLocation: nil, endLocation: nil)
        let ioQueue = self.ioQueue
        self.directory = nil
        self.bundleWriter = nil
        ioQueue.async {
            if let worldMap {
                // Never hold the save open on the map: ARKit may not answer, and the exporter
                // reports worldmap.arworldmap as unavailable when it is missing.
                if worldMap.0.wait(timeout: .now() + 3) == .success, let data = worldMap.1.data {
                    try? data.write(to: directory.appendingPathComponent("worldmap.arworldmap"), options: .atomic)
                }
            }
            let result = Result {
                do {
                    try bundleWriter.finalize(summary)
                } catch {
                    bundleWriter.close()
                    try? FileManager.default.removeItem(at: directory.appendingPathComponent(RecordingBundleWriter.alignmentFilename))
                    let recovery = destination.deletingLastPathComponent()
                        .appendingPathComponent("Recovered Recording \(directory.lastPathComponent)", isDirectory: true)
                    let keptAt = (try? FileManager.default.moveItem(at: directory, to: recovery)) == nil ? directory : recovery
                    throw RecordingArchive.RecoveryError(operation: "finish the recording", underlying: error, recoveryDirectory: keptAt)
                }
                // shortcut: the ZIP copy reports no byte progress, so the bar sits at 0.95 until it finishes; use a manual zipper if a stuck bar at large sizes matters
                self.progress(0.95)
                try RecordingArchive.publish(directory: directory, to: destination, zip: RecordingZip.zip)
            }
            Task { @MainActor [weak self] in
                guard let self else { return }
                switch result {
                case .success:
                    saveProgress = 1
                    savedURL = destination
                case .failure(let error): failure = "Couldn't save the recording: \(error.localizedDescription)"
                }
                phase = .idle
            }
        }
    }

    /// Asks ARKit for the current world map once the session has mapped enough space.
    /// The map holds the user's surrounding features; it stays inside the local recording
    /// bundle. Returns a waiter that the ZIP step blocks on with a short timeout.
    private func beginWorldMapSave() -> (DispatchSemaphore, WorldMapBox)? {
        guard worldMappingStatus == .mapped || worldMappingStatus == .extending,
              let session = view?.session else { return nil }
        let semaphore = DispatchSemaphore(value: 0)
        let box = WorldMapBox()
        session.getCurrentWorldMap { map, error in
            defer { semaphore.signal() }
            guard error == nil, let map,
                  let data = try? NSKeyedArchiver.archivedData(withRootObject: map, requiringSecureCoding: true) else { return }
            box.data = data
        }
        return (semaphore, box)
    }

    private func progress(_ value: Double) {
        Task { @MainActor [weak self] in self?.saveProgress = value }
    }

    func cancel() {
        stopCapture()
        guard phase != .saving else { return }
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
        motion.stopDeviceMotionUpdates()
        barometer.stop()
        barometer.onSample = nil
        heading.stop()
        heading.onSample = nil
        if observesDeviceOrientation {
            UIDevice.current.endGeneratingDeviceOrientationNotifications()
            observesDeviceOrientation = false
        }
        view?.session.delegate = nil
        view?.session.pause()
        view = nil
        if let device = captureDevice, (try? device.lockForConfiguration()) != nil {
            if device.isExposureModeSupported(.continuousAutoExposure) {
                device.exposureMode = .continuousAutoExposure
            }
            if device.isWhiteBalanceModeSupported(.continuousAutoWhiteBalance) {
                device.whiteBalanceMode = .continuousAutoWhiteBalance
            }
            device.unlockForConfiguration()
        }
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
        guard phase == .recording, !sessionInterrupted else { return }
        worldMappingStatus = frame.worldMappingStatus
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
        if startTime == nil { startTime = frame.timestamp }
        let elapsedSeconds = frame.timestamp - startTime!

        let sampledUnixTime = Date().timeIntervalSince1970
        let captureUnixTime = RecordingFrameClock.unixTime(capturedAt: frame.timestamp,
                                                          sampledAt: ProcessInfo.processInfo.systemUptime,
                                                          unixTime: sampledUnixTime)
        let pose = frame.camera.transform.columnMajor
        let k = frame.camera.intrinsics
        let resolution = frame.camera.imageResolution
        if firstFrameImageSize == (0, 0) { firstFrameImageSize = (Int(resolution.width), Int(resolution.height)) }

        let sensorFrame = SensorFrame(
            timestamp: frame.timestamp,
            unixTime: captureUnixTime,
            elapsedSeconds: elapsedSeconds,
            pose: pose,
            poseOpenCV: RecordingPoseConverter.opencvPose(pose),
            intrinsics: CameraIntrinsics(fx: Double(k[0][0]), fy: Double(k[1][1]), cx: Double(k[2][0]), cy: Double(k[2][1]),
                                         width: Int(resolution.width), height: Int(resolution.height)),
            imageOrientation: Self.exifOrientation(device: UIDevice.current.orientation,
                                                   interface: view?.window?.windowScene?.interfaceOrientation ?? .portrait),
            trackingState: Self.describe(tracking),
            worldMapping: Self.describe(frame.worldMappingStatus),
            exposureDurationSeconds: frame.camera.exposureDuration,
            exposureOffset: frame.camera.exposureOffset,
            // shortcut: assumes ARFrame.timestamp is the exposure start; verify against ARKit docs if rolling-shutter correction matters.
            exposureMidTimestamp: frame.timestamp + frame.camera.exposureDuration / 2,
            lightAmbientIntensity: frame.lightEstimate.map { Double($0.ambientIntensity) },
            lightAmbientColorTemperature: frame.lightEstimate.map { Double($0.ambientColorTemperature) },
            iso: captureDevice?.iso,
            whiteBalanceGains: captureDevice.map { let g = $0.deviceWhiteBalanceGains; return [g.redGain, g.greenGain, g.blueGain] },
            exposureLocked: exposureLocked,
            featurePoints: Self.featurePoints(of: frame.rawFeaturePoints),
            depthOffset: 0, depthBytes: 0, depthConfidenceBytes: 0,
            depthSmoothedOffset: 0, depthSmoothedBytes: 0,
            planes: Self.planeDigests(in: frame.anchors),
            meshAnchorCount: Self.meshAnchorCount(in: frame.anchors),
            gps: nil,
            imageWritten: true,
            poseSegment: poseSegment)

        // Copy the depth out on the main actor (the pixel buffer is recycled by ARKit);
        // JPEG encoding and file writes happen on `ioQueue`.
        var depthCopy: RecordingDepth?
        if let sceneDepth = frame.sceneDepth, let depth = Self.values(Float32.self, of: sceneDepth.depthMap) {
            depthCopy = RecordingDepth(values: depth,
                                       confidence: sceneDepth.confidenceMap.flatMap { Self.values(UInt8.self, of: $0) },
                                       width: CVPixelBufferGetWidth(sceneDepth.depthMap),
                                       height: CVPixelBufferGetHeight(sceneDepth.depthMap))
        }
        var smoothedDepthCopy: RecordingDepth?
        if let smoothed = frame.smoothedSceneDepth, let depth = Self.values(Float32.self, of: smoothed.depthMap) {
            smoothedDepthCopy = RecordingDepth(values: depth,
                                               confidence: smoothed.confidenceMap.flatMap { Self.values(UInt8.self, of: $0) },
                                               width: CVPixelBufferGetWidth(smoothed.depthMap),
                                               height: CVPixelBufferGetHeight(smoothed.depthMap))
        }

        // Capturing the buffer keeps it alive until the queue finishes encoding it.
        let image = frame.capturedImage

        // Increment before enqueueing: the queue may run immediately.
        frameCount += 1
        if frameCount - publishedFrames >= 30 {
            publishedFrames = frameCount
            elapsed = elapsedSeconds
        }

        let job = FrameJob(sensorFrame: sensorFrame, image: image, depth: depthCopy, smoothedDepth: smoothedDepthCopy)
        let bundleWriter = self.bundleWriter
        ioQueue.async {
            defer { frameSlots.signal() }
            bundleWriter?.write(job)
        }
    }

    /// Locks exposure and white balance at their current values. Returns whether anything locked.
    private func lockCamera(_ device: AVCaptureDevice) -> Bool {
        guard (try? device.lockForConfiguration()) != nil else { return false }
        defer { device.unlockForConfiguration() }
        var locked = false
        if device.isExposureModeSupported(.custom) {
            // The running ISO/exposure can sit outside the active format's range; AVCaptureDevice throws otherwise.
            let format = device.activeFormat
            let duration = min(max(device.exposureDuration, format.minExposureDuration), format.maxExposureDuration)
            let iso = min(max(device.iso, format.minISO), format.maxISO)
            device.setExposureModeCustom(duration: duration, iso: iso, completionHandler: nil)
            locked = true
        }
        if device.isWhiteBalanceModeSupported(.locked) {
            device.whiteBalanceMode = .locked
            locked = true
        }
        return locked
    }

    private func startMotionUpdates() {
        guard motion.isDeviceMotionAvailable else { return }
        let writer = bundleWriter
        let ioQueue = self.ioQueue
        let imuSlots = self.imuSlots
        motion.deviceMotionUpdateInterval = 1.0 / 60.0
        motion.startDeviceMotionUpdates(using: .xArbitraryZVertical, to: motionQueue) { data, _ in
            guard let data else { return }
            let q = data.attitude.quaternion
            let sample = IMUSample(timestamp: data.timestamp,
                                  gyro: [Float(data.rotationRate.x), Float(data.rotationRate.y), Float(data.rotationRate.z)],
                                  accel: [Float(data.userAcceleration.x), Float(data.userAcceleration.y), Float(data.userAcceleration.z)],
                                  gravity: [Float(data.gravity.x), Float(data.gravity.y), Float(data.gravity.z)],
                                  quaternion: [Float(q.w), Float(q.x), Float(q.y), Float(q.z)])
            guard imuSlots.wait(timeout: .now()) == .success else { return }
            ioQueue.async {
                defer { imuSlots.signal() }
                writer?.writeIMU(sample)
            }
        }
    }

    private func startAuxiliarySensors() {
        let writer = bundleWriter
        let ioQueue = self.ioQueue
        let auxSlots = self.auxSlots
        if barometer.isAvailable {
            barometer.onSample = { sample in
                guard auxSlots.wait(timeout: .now()) == .success else { return }
                ioQueue.async {
                    defer { auxSlots.signal() }
                    writer?.writeBarometer(sample)
                }
            }
            barometer.start()
        }
        if heading.isAvailable {
            heading.onSample = { sample in
                guard auxSlots.wait(timeout: .now()) == .success else { return }
                ioQueue.async {
                    defer { auxSlots.signal() }
                    writer?.writeHeading(sample)
                }
            }
            heading.start()
        }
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

    private static func featurePoints(of cloud: ARPointCloud?) -> FeaturePoints? {
        guard let cloud else { return nil }
        let points = Array(cloud.points)
        let ids = Array(cloud.identifiers)
        guard !points.isEmpty else { return nil }
        return FeaturePoints(ids: ids, points: points.map { [$0.x, $0.y, $0.z] })
    }

    private static func planeDigests(in anchors: [ARAnchor]) -> [PlaneAnchorDigest]? {
        var digests: [PlaneAnchorDigest] = []
        for anchor in anchors {
            guard let plane = anchor as? ARPlaneAnchor else { continue }
            digests.append(PlaneAnchorDigest(
                classification: String(describing: plane.classification),
                alignment: String(describing: plane.alignment)))
        }
        return digests.isEmpty ? nil : digests
    }

    private static func meshAnchorCount(in anchors: [ARAnchor]) -> Int {
        anchors.reduce(0) { $0 + ($1 is ARMeshAnchor ? 1 : 0) }
    }

    private static let deviceModel: String = {
        var systemInfo = utsname()
        uname(&systemInfo)
        return withUnsafeBytes(of: &systemInfo.machine) { raw in
            String(cString: raw.baseAddress!.assumingMemoryBound(to: CChar.self))
        }
    }()
}

/// Carries the archived world map from the ARKit callback to the recording I/O queue;
/// the semaphore in `beginWorldMapSave` orders the two accesses.
private final class WorldMapBox: @unchecked Sendable {
    var data: Data?
}

private extension simd_float4x4 {
    /// Column-major, matching `CameraPose.cameraTransform` in DepthCapture.
    var columnMajor: [Float] {
        [columns.0, columns.1, columns.2, columns.3].flatMap { [$0.x, $0.y, $0.z, $0.w] }
    }
}
