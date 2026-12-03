import RealityKit
import RoomPlan
import SwiftUI

/// Space Scan with a room blueprint: optionally run a quick Room Scan first to learn the room's
/// shape, then use area-mode Object Capture (iOS 18) to "paint" that room photorealistically.
/// The blueprint appears during capture as a floor plan with a per-wall checklist, and the
/// finished model is checked for uncaptured patches like Object Scan models are.
struct SpaceScanView: View {
    @EnvironmentObject private var store: ScanStore
    @Environment(\.dismiss) private var dismiss
    @StateObject private var model = SpaceScanModel()
    @StateObject private var shapeController = RoomBlueprintController()
    @State private var blueprint: RoomBlueprint?
    @State private var showsShapeCapture = false
    @State private var previewURL: URL?

    var body: some View {
        ZStack {
            if let session = model.session {
                captureArea(session)
            } else if model.phase == .idle {
                ScrollView {
                    VStack(spacing: 20) {
                        preScreen
                    }
                    .padding()
                    .padding(.top, 72)
                    .frame(maxWidth: .infinity)
                }
                .overlay(alignment: .top) { topBar }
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
                .overlay(alignment: .top) { topBar }
            }
        }
        .onDisappear { model.cancel() }
        .onChange(of: model.phase) { _, phase in
            if case .done = phase { store.reload() }
        }
        .onChange(of: shapeController.phase) { _, phase in
            if case .captured(let captured) = phase {
                blueprint = captured
                showsShapeCapture = false
            }
        }
        .quickLookPreview($previewURL)
        .sheet(isPresented: $showsShapeCapture) {
            RoomBlueprintCaptureView(controller: shapeController)
        }
    }

    // MARK: Pre-screen

    private var preScreen: some View {
        VStack(spacing: 16) {
            Image(systemName: "arkit").font(.system(size: 64))
            Text("Paint your room in 3D").font(.title2.bold()).multilineTextAlignment(.center)
            VStack(alignment: .leading, spacing: 10) {
                Label("Optional: run a quick Room Scan so the app knows the room's shape and walls.", systemImage: "house")
                Label("Then sweep slowly along every surface like a paint brush — the floor first, then higher rows.", systemImage: "paintbrush")
                Label("Diffuse light works best; avoid harsh shadows and glass.", systemImage: "sun.max")
            }
            .font(.footnote)
            .frame(maxWidth: .infinity, alignment: .leading)

            if DeviceSupport.roomScan {
                Button {
                    showsShapeCapture = true
                } label: {
                    Label(blueprint == nil ? "Scan Room Shape First" : "Rescan Room Shape",
                          systemImage: "house.and.flag")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .accessibilityIdentifier("spaceShapeButton")
                if let blueprint {
                    Text("Blueprint ready: \(blueprint.walls.count) walls, about \(Int(blueprint.width)) × \(Int(blueprint.depth)) m.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
            Button {
                model.start(outputURL: store.newScanURL(kind: .space))
            } label: {
                Text(blueprint == nil ? "Start Space Scan" : "Start Painting This Room").frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .accessibilityIdentifier("startSpaceScanButton")
        }
    }

    // MARK: Capture

    private func captureArea(_ session: ObjectCaptureSession) -> some View {
        Group {
            if #available(iOS 18.0, *) {
                // Hides the object-selection reticle so the start button reads as entering area mode.
                ObjectCaptureView(session: session)
                    .hideObjectReticle()
                    .ignoresSafeArea()
            } else {
                ObjectCaptureView(session: session)
                    .ignoresSafeArea()
            }
        }
        VStack {
            topBar
                .overlay(alignment: .topTrailing) {
                    if session.state == .capturing {
                        CapturedPointsPreview(session: session)
                            .padding()
                    }
                }
            Spacer()
            if session.state == .capturing, let blueprint = Binding($blueprint) {
                SpaceBlueprintPanel(blueprint: blueprint)
                    .padding(.horizontal)
            }
            SpaceCaptureControls(session: session, paintedWalls: paintedWalls, remainingWalls: remainingWalls)
                .padding()
        }
    }

    private var paintedWalls: Int { blueprint?.walls.filter(\.done).count ?? 0 }
    private var remainingWalls: Int { (blueprint?.walls.count ?? 0) - paintedWalls }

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

    // MARK: Build status

    @ViewBuilder
    private var status: some View {
        switch model.phase {
        case .idle:
            EmptyView()
        case .preparing, .capturing:
            ProgressView()
        case .reconstructing(let fraction):
            Image(systemName: "arkit").font(.system(size: 64))
            Text("Building 3D model").font(.title2.bold())
            ProgressView(value: fraction)
            Text("\(Int(fraction * 100))% — keep the app open; big areas can take a while.")
                .font(.footnote)
                .foregroundStyle(.secondary)
        case .checking:
            ProgressView()
            Text("Checking the model for gaps…").font(.title3)
        case .done(let url, let report):
            if let report, let biggest = report.holes.first {
                gapReview(url: url, report: report, biggest: biggest)
            } else {
                saved(url: url, report: report)
            }
        case .failed(let message):
            Image(systemName: "exclamationmark.triangle.fill").font(.system(size: 64)).foregroundStyle(.orange)
            Text(message).multilineTextAlignment(.center)
            Button("Try Again") { model.start(outputURL: store.newScanURL(kind: .space)) }
                .buttonStyle(.borderedProminent)
        }
    }

    private func saved(url: URL, report: MeshGapReport?) -> some View {
        VStack(spacing: 14) {
            Image(systemName: "checkmark.circle.fill").font(.system(size: 64)).foregroundStyle(.green)
            Text("Model saved").font(.title2.bold())
            Text(report == nil ? "Couldn't check the model for gaps." : "No gaps found. Every surface was captured.")
                .foregroundStyle(.secondary)
                .accessibilityIdentifier("spaceCheckResult")
            Button("View in 3D") { previewURL = url }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
        }
    }

    private func gapReview(url: URL, report: MeshGapReport, biggest: MeshHole) -> some View {
        VStack(spacing: 14) {
            Text(report.holes.count == 1 ? "1 part wasn't captured" : "\(report.holes.count) parts weren't captured")
                .font(.title2.bold())
                .accessibilityIdentifier("spaceGapTitle")
            ModelGapView(modelURL: url, report: report)
                .frame(height: 320)
                .clipShape(RoundedRectangle(cornerRadius: 16))
                .accessibilityIdentifier("spaceGapModelView")
            Text("Red shows the missing part: \(Self.place(biggest.side)), \(biggest.widthDescription) across. Drag to turn the model.")
                .multilineTextAlignment(.center)
                .accessibilityIdentifier("spaceGapSummary")
            Text("Run Space Scan again and sweep that area, or keep the model as is.")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            Button("View in 3D") { previewURL = url }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
            Button("Keep As Is") { dismiss() }
                .buttonStyle(.bordered)
                .accessibilityIdentifier("keepSpaceModelButton")
        }
    }

    private static func place(_ side: MeshHole.Side) -> String {
        switch side {
        case .top: return "on the top"
        case .bottom: return "underneath"
        case .side: return "on the side"
        }
    }
}

/// The captured room shape as a floor plan plus a per-wall painting checklist.
struct RoomBlueprint: Equatable {
    struct Wall: Identifiable, Equatable {
        let id: Int
        /// Wall centre on the floor plan, metres (x, z of the RoomPlan world).
        let center: CGPoint
        /// Unit vector along the wall, in the same plan coordinates.
        let direction: CGPoint
        let length: Double
        var done = false

        var label: String { "Wall \(id + 1) · \(String(format: "%.1f", length)) m" }
        var start: CGPoint { CGPoint(x: center.x - direction.x * length / 2, y: center.y - direction.y * length / 2) }
        var end: CGPoint { CGPoint(x: center.x + direction.x * length / 2, y: center.y + direction.y * length / 2) }
    }

    let width: Double
    let depth: Double
    let height: Double
    var walls: [Wall]

    /// Builds the plan from wall centres, in-plane directions and lengths (metres). The floor
    /// footprint (width × depth) and the tallest wall supply the room dimensions when known.
    static func plan(walls: [(center: CGPoint, direction: CGPoint, length: Double)],
                     floorSize: CGSize? = nil, wallHeight: Double = 0) -> RoomBlueprint {
        let mapped = walls.enumerated().map { index, wall -> Wall in
            let direction = normalized(wall.direction) ?? CGPoint(x: 1, y: 0)
            return Wall(id: index, center: wall.center, direction: direction, length: max(wall.length, 0.1))
        }
        var width = floorSize.map { Double($0.width) } ?? 0
        var depth = floorSize.map { Double($0.height) } ?? 0
        if width == 0 || depth == 0, let extent = extent(of: mapped) {
            width = max(width, Double(extent.width))
            depth = max(depth, Double(extent.height))
        }
        if mapped.count == 1, let only = mapped.first {
            // One wall has no depth of its own; show at least a metre so the panel reads sensibly.
            width = max(width, only.length)
            depth = max(depth, 1)
        }
        return RoomBlueprint(width: width, depth: depth, height: max(wallHeight, 0), walls: mapped)
    }

    /// Bounding rectangle of the wall segments on the plan; nil when there are no walls.
    static func extent(of walls: [Wall]) -> CGRect? {
        guard let first = walls.first else { return nil }
        var minX = first.start.x, maxX = first.start.x, minY = first.start.y, maxY = first.start.y
        for wall in walls {
            for point in [wall.start, wall.end] {
                minX = min(minX, point.x); maxX = max(maxX, point.x)
                minY = min(minY, point.y); maxY = max(maxY, point.y)
            }
        }
        return CGRect(x: minX, y: minY,
                      width: max(maxX - minX, 0.1), height: max(maxY - minY, 0.1))
    }

    static func normalized(_ value: CGPoint) -> CGPoint? {
        let length = hypot(value.x, value.y)
        guard length > 1e-6 else { return nil }
        return CGPoint(x: value.x / length, y: value.y / length)
    }
}

/// Floor plan with the walls numbered; painted walls show green.
private struct SpaceBlueprintPanel: View {
    @Binding var blueprint: RoomBlueprint

    var body: some View {
        VStack(spacing: 8) {
            BlueprintPlanView(blueprint: blueprint)
                .frame(height: 130)
            let painted = blueprint.walls.filter(\.done).count
            Text("\(painted) of \(blueprint.walls.count) walls painted · about \(Int(blueprint.width)) × \(Int(blueprint.depth)) m")
                .font(.footnote.monospacedDigit())
            ScrollView(.horizontal, showsIndicators: false) {
                HStack {
                    ForEach($blueprint.walls) { $wall in
                        Button {
                            $wall.done.wrappedValue.toggle()
                        } label: {
                            Label(wall.label, systemImage: wall.done ? "checkmark.circle.fill" : "circle")
                                .font(.caption)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 6)
                                .background(wall.done ? Color.green.opacity(0.25) : Color.gray.opacity(0.2),
                                            in: Capsule())
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 4)
            }
            Text(blueprint.walls.allSatisfy(\.done)
                 ? "Every wall is painted — finish for the best model."
                 : "Tap a wall when you have swept it completely, including that wall from higher angles.")
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
        .padding(10)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16))
    }
}

private struct BlueprintPlanView: View {
    let blueprint: RoomBlueprint

    var body: some View {
        Canvas { context, size in
            guard let extent = RoomBlueprint.extent(of: blueprint.walls) else { return }
            let inset: CGFloat = 20
            let scale = min((size.width - inset * 2) / max(extent.width, 0.1),
                            (size.height - inset * 2) / max(extent.height, 0.1))
            func plan(_ point: CGPoint) -> CGPoint {
                CGPoint(x: inset + (point.x - extent.minX) * scale,
                        y: inset + (point.y - extent.minY) * scale)
            }
            for wall in blueprint.walls {
                var path = Path()
                path.move(to: plan(wall.start))
                path.addLine(to: plan(wall.end))
                context.stroke(path, with: .color(wall.done ? .green : .secondary),
                               style: StrokeStyle(lineWidth: 4, lineCap: .round))
                let mid = plan(CGPoint(x: (wall.start.x + wall.end.x) / 2, y: (wall.start.y + wall.end.y) / 2))
                let index = Text("\(wall.id + 1)").font(.caption2.bold())
                context.draw(context.resolve(index), at: mid)
            }
        }
    }
}

/// The points Object Capture has reconstructed so far; gaps in the cloud still need photos.
private struct CapturedPointsPreview: View {
    let session: ObjectCaptureSession

    var body: some View {
        VStack(spacing: 6) {
            ObjectCapturePointCloudView(session: session)
                .frame(width: 96, height: 96)
                .clipped()
            Text("Coverage")
                .font(.caption)
        }
        .padding(10)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16))
    }
}

private struct SpaceCaptureControls: View {
    let session: ObjectCaptureSession
    let paintedWalls: Int
    let remainingWalls: Int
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
        .alert(finishTitle, isPresented: $confirmsEarlyFinish) {
            Button("Keep Scanning", role: .cancel) {}
            Button("Build Anyway") { session.finish() }
        } message: {
            Text(finishMessage)
        }
    }

    private var finish: SpaceScanModel.CaptureFinish {
        SpaceScanModel.CaptureFinish(shots: session.numberOfShotsTaken, limit: session.maximumNumberOfInputImages)
    }

    private var finishTitle: String {
        remainingWalls > 0 ? "Finish with walls left?" : "Finish with fewer photos?"
    }

    private var finishMessage: String {
        var parts: [String] = []
        if remainingWalls > 0 {
            parts.append("\(remainingWalls) of \(paintedWalls + remainingWalls) walls aren't painted yet, so those surfaces may be missing.")
        }
        if finish == .unavailable {
            parts.append("Areas captured with fewer photos come out worse.")
        }
        if parts.isEmpty {
            parts.append("You can keep sweeping for a more complete model.")
        }
        return parts.joined(separator: " ")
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
            return "Move slowly along the walls, painting every surface like a brush. Include the floor, then raise the phone for a second row."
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
        case idle, preparing, capturing
        case reconstructing(Double)
        case checking
        /// `report` is nil when the model couldn't be checked for gaps.
        case done(URL, MeshGapReport?)
        case failed(String)
    }

    @Published private(set) var phase: Phase = .idle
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
        phase = .preparing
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

    private func check(_ model: URL) async {
        phase = .checking
        let report = try? await MeshHoleFinder.analyze(model)
        guard !Task.isCancelled else { return }
        phase = .done(model, report)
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
        await check(outputURL)
    }
}

// MARK: - Room shape pre-step (RoomPlan)

/// Short RoomPlan capture that only extracts the room's shape for guidance — nothing is saved to the library.
@MainActor
final class RoomBlueprintController: NSObject, ObservableObject, @preconcurrency RoomCaptureViewDelegate {
    enum Phase: Equatable {
        case idle, scanning, processing
        case captured(RoomBlueprint)
        case failed(String)
    }

    @Published private(set) var phase: Phase = .idle
    let captureView: RoomCaptureView
    private var capturedRoom: CapturedRoom?

    override init() {
        captureView = RoomCaptureView(frame: .zero)
        super.init()
        captureView.delegate = self
    }

    func start() {
        capturedRoom = nil
        captureView.captureSession.run(configuration: RoomCaptureSession.Configuration())
        phase = .scanning
    }

    func finish() {
        captureView.captureSession.stop()
        phase = .processing
    }

    func cancel() {
        captureView.captureSession.stop()
        phase = .idle
    }

    nonisolated func captureView(shouldPresent roomDataForProcessing: CapturedRoomData, error: Error?) -> Bool {
        true
    }

    nonisolated func captureView(didPresent processedResult: CapturedRoom, error: Error?) {
        Task { @MainActor in
            guard self.phase == .scanning || self.phase == .processing else { return }
            if let error {
                self.phase = .failed("Scanning failed: \(error.localizedDescription)")
            } else {
                self.capturedRoom = processedResult
                self.phase = .captured(Self.blueprint(from: processedResult))
            }
        }
    }

    /// Projects the captured walls and floor onto a floor plan.
    static func blueprint(from room: CapturedRoom) -> RoomBlueprint {
        let walls: [(center: CGPoint, direction: CGPoint, length: Double)] = room.walls.map { surface in
            let transform = surface.transform
            let xAxis = CGPoint(x: Double(transform.columns.0.x), y: Double(transform.columns.0.z))
            let zAxis = CGPoint(x: Double(transform.columns.2.x), y: Double(transform.columns.2.z))
            return (CGPoint(x: Double(transform.columns.3.x), y: Double(transform.columns.3.z)),
                    RoomBlueprint.normalized(xAxis) ?? zAxis,
                    Double(surface.dimensions.x))
        }
        let floor = room.floor.map { surface in
            CGSize(width: Double(surface.dimensions.x), height: Double(surface.dimensions.z))
        }
        let wallHeight = room.walls.map { Double($0.dimensions.y) }.max() ?? 0
        return RoomBlueprint.plan(walls: walls, floorSize: floor, wallHeight: wallHeight)
    }
}

/// Full-screen RoomPlan capture used only to build the blueprint.
private struct RoomBlueprintCaptureView: View {
    @StateObject private var controller: RoomBlueprintController
    @Environment(\.dismiss) private var dismiss

    init(controller: RoomBlueprintController) {
        _controller = StateObject(wrappedValue: controller)
    }

    var body: some View {
        ZStack {
            RoomCaptureContainer(captureView: controller.captureView)
                .ignoresSafeArea()
            VStack {
                HStack {
                    Button("Cancel") {
                        controller.cancel()
                        dismiss()
                    }
                    .buttonStyle(.bordered)
                    Spacer()
                }
                .padding()
                Spacer()
                bottomPanel.padding()
            }
        }
        .onAppear { controller.start() }
    }

    @ViewBuilder
    private var bottomPanel: some View {
        switch controller.phase {
        case .scanning:
            VStack(spacing: 10) {
                Text("Walk around the room once, pointing at every wall.")
                    .font(.footnote)
                    .padding(10)
                    .background(.thinMaterial, in: Capsule())
                Button("Use This Shape") { controller.finish() }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
            }
        case .processing:
            ProgressView("Reading the room shape…")
                .padding()
                .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 12))
        case .captured:
            ProgressView()
        case .failed(let message):
            VStack(spacing: 10) {
                Text(message).font(.footnote).multilineTextAlignment(.center)
                Button("Try Again") { controller.start() }
                    .buttonStyle(.borderedProminent)
            }
            .padding()
            .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 12))
        case .idle:
            EmptyView()
        }
    }
}

private struct RoomCaptureContainer: UIViewRepresentable {
    let captureView: RoomCaptureView

    func makeUIView(context: Context) -> RoomCaptureView { captureView }
    func updateUIView(_ uiView: RoomCaptureView, context: Context) {}
}
