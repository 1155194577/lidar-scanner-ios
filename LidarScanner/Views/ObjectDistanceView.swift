import ARKit
import ImageIO
import RealityKit
import SwiftUI
import Vision

struct ObjectDistanceView: View {
    @Environment(\.dismiss) private var dismiss
    @StateObject private var camera = ObjectDistanceCamera()
    @State private var showsPoints = true

    var body: some View {
        NavigationStack {
            ZStack(alignment: .bottom) {
                ObjectDistancePreview(camera: camera)
                if let frame = camera.frame {
                    GeometryReader { geometry in
                        if showsPoints {
                            Canvas { context, size in
                                for sample in frame.samples {
                                    let point = sample.position.applying(frame.displayTransform)
                                    guard ObjectDepth.imageBounds.contains(point) else { continue }
                                    let dot = CGRect(x: point.x * size.width - 2, y: point.y * size.height - 2,
                                                     width: 4, height: 4)
                                    let fraction = min(Double(sample.metres) / 5, 1)
                                    context.fill(Path(ellipseIn: dot),
                                                 with: .color(Color(hue: 0.92 - 0.42 * fraction,
                                                                    saturation: 0.78, brightness: 1)))
                                }
                            }
                            .accessibilityHidden(true)
                        }
                        ForEach(frame.detections.indices, id: \.self) { index in
                            let detection = frame.detections[index]
                            let box = detection.sensorBox.applying(frame.displayTransform)
                                .intersection(ObjectDepth.imageBounds)
                            if !box.isEmpty {
                                detectionBox(detection, box: box, size: geometry.size)
                            }
                        }
                    }
                    .allowsHitTesting(false)
                }
                VStack(spacing: 4) {
                    Text(camera.message ?? "Detects people, cats and dogs")
                    if showsPoints && camera.message == nil {
                        HStack {
                            Label("Near", systemImage: "circle.fill").foregroundStyle(.pink)
                            Label("Far", systemImage: "circle.fill").foregroundStyle(.cyan)
                        }
                    }
                }
                .font(.footnote)
                .foregroundStyle(.white)
                .padding(10)
                .background(.black.opacity(0.8), in: RoundedRectangle(cornerRadius: 10))
                .padding()
            }
            .clipped()
            .navigationTitle("Object Distance")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close") { dismiss() }
                }
                ToolbarItem(placement: .primaryAction) {
                    Button {
                        showsPoints.toggle()
                    } label: {
                        Label("LiDAR points", systemImage: showsPoints ? "circle.grid.3x3.fill" : "circle.grid.3x3")
                    }
                    .accessibilityValue(showsPoints ? "Shown" : "Hidden")
                }
            }
        }
    }

    private func detectionBox(_ detection: ObjectDistanceFrame.Detection, box: CGRect, size: CGSize) -> some View {
        let confidence = detection.confidence.formatted(.number.precision(.fractionLength(2)))
        let distance = detection.metres.map {
            "\($0.formatted(.number.precision(.fractionLength(1)))) m"
        } ?? "No depth"
        return Rectangle()
            .strokeBorder(.mint, lineWidth: 2)
            .frame(width: box.width * size.width, height: box.height * size.height)
            .overlay(alignment: box.midX > 0.5 ? .topTrailing : .topLeading) {
                Text("\(detection.label) \(confidence) · \(distance)")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.white)
                    .fixedSize()
                    .padding(4)
                    .background(.black.opacity(0.8), in: RoundedRectangle(cornerRadius: 4))
            }
            .position(x: box.midX * size.width, y: box.midY * size.height)
    }
}

private struct ObjectDistancePreview: UIViewRepresentable {
    let camera: ObjectDistanceCamera

    func makeUIView(context: Context) -> ARView {
        let view = ARView(frame: .zero, cameraMode: .ar, automaticallyConfigureSession: false)
        camera.start(in: view)
        return view
    }

    func updateUIView(_ view: ARView, context: Context) {}

    func makeCoordinator() -> ObjectDistanceCamera { camera }

    static func dismantleUIView(_ view: ARView, coordinator: ObjectDistanceCamera) {
        coordinator.stop(view)
    }
}

@MainActor
private final class ObjectDistanceCamera: NSObject, ObservableObject, ARSessionDelegate {
    @Published private(set) var frame: ObjectDistanceFrame?
    @Published private(set) var message: String?

    private weak var view: ARView?
    private var lastTimestamp = -Double.infinity
    private var processing = false
    private var generation = 0

    func start(in view: ARView) {
        self.view = view
        let configuration = ARWorldTrackingConfiguration()
        configuration.frameSemantics.insert(.sceneDepth)
        view.session.delegateQueue = .main
        view.session.delegate = self
        view.session.run(configuration)
    }

    func stop(_ view: ARView) {
        view.session.delegate = nil
        view.session.pause()
        guard self.view === view else { return }
        self.view = nil
        generation += 1
    }

    nonisolated func session(_ session: ARSession, didUpdate frame: ARFrame) {
        MainActor.assumeIsolated { update(session, frame: frame) }
    }

    private func update(_ session: ARSession, frame: ARFrame) {
        guard let view, view.session === session, !processing, message == nil,
              frame.timestamp - lastTimestamp >= 1.0 / 6.0,
              let orientation = view.window?.windowScene?.interfaceOrientation,
              !view.bounds.isEmpty else { return }
        let size = view.bounds.size
        let transform = frame.displayTransform(for: orientation, viewportSize: size)
        let rotation: CameraImageRotation
        switch orientation {
        case .landscapeRight: rotation = .up
        case .landscapeLeft: rotation = .down
        case .portraitUpsideDown: rotation = .left
        default: rotation = .right
        }
        let input = ObjectDistanceFrame.Input(image: frame.capturedImage, depth: frame.sceneDepth, rotation: rotation)
        let generation = self.generation
        lastTimestamp = frame.timestamp
        processing = true
        let work = Task.detached(priority: .userInitiated) { input.process(displayTransform: transform) }
        Task { [weak self] in
            let result = await work.value
            guard let self else { return }
            processing = false
            guard generation == self.generation, let view = self.view,
                  view.bounds.size == size, view.window?.windowScene?.interfaceOrientation == orientation else { return }
            self.frame = result
        }
    }

    nonisolated func sessionWasInterrupted(_ session: ARSession) {
        MainActor.assumeIsolated { suspend(session, message: "Camera interrupted") }
    }

    nonisolated func sessionInterruptionEnded(_ session: ARSession) {
        MainActor.assumeIsolated {
            guard view?.session === session else { return }
            message = nil
        }
    }

    nonisolated func session(_ session: ARSession, didFailWithError error: Error) {
        MainActor.assumeIsolated { suspend(session, message: "Camera unavailable: \(error.localizedDescription)") }
    }

    private func suspend(_ session: ARSession, message: String) {
        guard view?.session === session else { return }
        generation += 1
        frame = nil
        self.message = message
    }
}

private struct ObjectDistanceFrame: Sendable {
    struct Detection: Sendable {
        let sensorBox: CGRect
        let label: String
        let confidence: Float
        let metres: Float?
    }

    let displayTransform: CGAffineTransform
    let detections: [Detection]
    let samples: [ObjectDepth.Sample]

    struct Input: @unchecked Sendable {
        let image: CVPixelBuffer
        let depth: ARDepthData?
        let rotation: CameraImageRotation

        func process(displayTransform: CGAffineTransform) -> ObjectDistanceFrame {
            let depth = depth.flatMap(Self.depthGrid)
            let humans = VNDetectHumanRectanglesRequest()
            humans.upperBodyOnly = false
            let animals = VNRecognizeAnimalsRequest()
            let handler = VNImageRequestHandler(cvPixelBuffer: image, orientation: visionOrientation, options: [:])
            var detections: [Detection] = []

            func add(_ box: CGRect, label: String, confidence: Float) {
                let sensorBox = rotation.sensorBox(for: box)
                guard !sensorBox.isEmpty else { return }
                let metres = depth?.medianMetres(in: sensorBox, minimumConfidence: UInt8(ARConfidenceLevel.medium.rawValue))
                detections.append(Detection(sensorBox: sensorBox, label: label, confidence: confidence, metres: metres))
            }

            if (try? handler.perform([humans, animals])) != nil {
                for human in humans.results ?? [] {
                    add(human.boundingBox, label: "person", confidence: human.confidence)
                }
                for animal in animals.results ?? [] {
                    guard let label = animal.labels.first else { continue }
                    add(animal.boundingBox, label: label.identifier.lowercased(), confidence: label.confidence)
                }
            }
            return ObjectDistanceFrame(displayTransform: displayTransform, detections: detections,
                                       samples: depth?.samples(every: 6) ?? [])
        }

        private var visionOrientation: CGImagePropertyOrientation {
            switch rotation {
            case .up: return .up
            case .right: return .right
            case .down: return .down
            case .left: return .left
            }
        }

        private static func depthGrid(_ source: ARDepthData) -> ObjectDepth? {
            let map = source.depthMap
            let width = CVPixelBufferGetWidth(map), height = CVPixelBufferGetHeight(map)
            guard let depth = values(Float.self, from: map) else { return nil }
            let confidence = source.confidenceMap.flatMap { map -> [UInt8]? in
                guard CVPixelBufferGetWidth(map) == width, CVPixelBufferGetHeight(map) == height else { return nil }
                return values(UInt8.self, from: map)
            }
            return ObjectDepth(width: width, height: height, depth: depth, confidence: confidence)
        }

        private static func values<T>(_ type: T.Type, from map: CVPixelBuffer) -> [T]? {
            guard CVPixelBufferLockBaseAddress(map, .readOnly) == kCVReturnSuccess else { return nil }
            defer { CVPixelBufferUnlockBaseAddress(map, .readOnly) }
            guard let base = CVPixelBufferGetBaseAddress(map) else { return nil }
            let width = CVPixelBufferGetWidth(map), height = CVPixelBufferGetHeight(map)
            let rowBytes = CVPixelBufferGetBytesPerRow(map)
            var values: [T] = []
            values.reserveCapacity(width * height)
            for row in 0..<height {
                let start = (base + row * rowBytes).assumingMemoryBound(to: T.self)
                values.append(contentsOf: UnsafeBufferPointer(start: start, count: width))
            }
            return values
        }
    }
}
