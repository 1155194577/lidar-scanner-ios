import RoomPlan
import SwiftUI

struct RoomScanView: View {
    @EnvironmentObject private var store: ScanStore
    @Environment(\.dismiss) private var dismiss
    @StateObject private var controller = RoomScanController()
    @State private var savedURL: URL?
    @State private var webShowcaseSource: URL?
    @State private var bundleURL: URL?
    @State private var bundleError: String?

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
                    if controller.phase == .scanning {
                        Button("Done") { controller.finishScanning() }
                            .buttonStyle(.borderedProminent)
                    }
                }
                .padding()

                Spacer()

                bottomPanel
                    .padding()
            }
        }
        .onAppear { controller.start() }
        .quickLookPreview($savedURL)
        .webShowcaseExport($webShowcaseSource)
    }

    @ViewBuilder
    private var bottomPanel: some View {
        switch controller.phase {
        case .scanning:
            Text("Move slowly around the room, pointing at walls, floor and furniture.")
                .font(.footnote)
                .padding(10)
                .background(.thinMaterial, in: Capsule())
        case .processing:
            ProgressView("Building 3D model…")
                .padding()
                .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 12))
        case .processed:
            VStack(spacing: 12) {
                if let saveError = controller.saveError {
                    Text(saveError)
                        .font(.footnote)
                        .multilineTextAlignment(.center)
                        .padding(10)
                        .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 12))
                }
                Button {
                    save()
                } label: {
                    Label("Save Scan", systemImage: "square.and.arrow.down")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                bundleControls
            }
        case .saved(let url):
            VStack {
                OnlineShareButton(files: [url])
                    .buttonStyle(.bordered)
                    .id(url)
                WebShowcaseButton(url: url, source: $webShowcaseSource)
                    .buttonStyle(.bordered)
                HStack {
                    Button("View in 3D") { savedURL = url }
                        .buttonStyle(.bordered)
                    Button("New Scan") { newScan() }
                        .buttonStyle(.bordered)
                    Button("Close") { dismiss() }
                        .buttonStyle(.borderedProminent)
                }
                bundleControls
            }
            .controlSize(.large)
        case .failed(let message):
            VStack(spacing: 12) {
                Text(message).font(.footnote).multilineTextAlignment(.center)
                Button("Try Again") { newScan() }
                    .buttonStyle(.borderedProminent)
            }
            .padding()
            .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 12))
        case .idle:
            EmptyView()
        }
    }

    /// A second, opt-in save: the semantic RoomPlan bundle in Scans/HouseCapture/, next to the
    /// regular USDZ scan, which keeps working exactly as before.
    @ViewBuilder
    private var bundleControls: some View {
        Button {
            saveHouseCaptureBundle()
        } label: {
            Label("Save House-Capture Bundle", systemImage: "square.stack.3d.up")
                .frame(maxWidth: .infinity)
        }
        .buttonStyle(.bordered)
        .controlSize(.large)
        if let bundleError {
            Text(bundleError)
                .font(.footnote)
                .multilineTextAlignment(.center)
                .padding(10)
                .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 12))
        } else if let bundleURL {
            Text("House-capture bundle saved to \(displayPath(bundleURL)).")
                .font(.footnote)
                .multilineTextAlignment(.center)
                .padding(10)
                .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 12))
        }
    }

    private func save() {
        let url = store.newScanURL(kind: .room)
        controller.export(to: url)
        store.reload()
    }

    private func newScan() {
        bundleURL = nil
        bundleError = nil
        controller.start()
    }

    private func saveHouseCaptureBundle() {
        do {
            bundleURL = try controller.saveHouseCaptureBundle(in: store.directory)
            bundleError = nil
        } catch {
            bundleURL = nil
            bundleError = "Couldn't save the house-capture bundle: \(error.localizedDescription)"
        }
    }

    /// "Scans/HouseCapture/…" rather than the whole Documents path.
    private func displayPath(_ url: URL) -> String {
        url.path.replacingOccurrences(of: store.directory.deletingLastPathComponent().path + "/", with: "")
    }
}

private struct RoomCaptureContainer: UIViewRepresentable {
    let captureView: RoomCaptureView

    func makeUIView(context: Context) -> RoomCaptureView { captureView }
    func updateUIView(_ uiView: RoomCaptureView, context: Context) {}
}

@MainActor
final class RoomScanController: NSObject, ObservableObject, @preconcurrency RoomCaptureViewDelegate {
    enum Phase: Equatable {
        case idle, scanning, processing, processed
        case saved(URL)
        case failed(String)
    }

    @Published private(set) var phase: Phase = .idle
    @Published private(set) var saveError: String?
    let captureView: RoomCaptureView
    private var capturedRoom: CapturedRoom?
    private var capturedRoomData: CapturedRoomData?

    override init() {
        captureView = RoomCaptureView(frame: .zero)
        super.init()
        captureView.delegate = self
    }

    required init?(coder: NSCoder) {
        return nil
    }

    nonisolated func encode(with coder: NSCoder) {}

    func start() {
        capturedRoom = nil
        capturedRoomData = nil
        saveError = nil
        captureView.captureSession.run(configuration: RoomCaptureSession.Configuration())
        phase = .scanning
    }

    func finishScanning() {
        captureView.captureSession.stop()
        phase = .processing
    }

    func cancel() {
        captureView.captureSession.stop()
        phase = .idle
    }

    func export(to url: URL) {
        guard let capturedRoom else { return }
        do {
            try capturedRoom.export(to: url, exportOptions: .parametric)
            try? WebShowcaseExporter.saveAnnotations(for: capturedRoom, beside: url)
            saveError = nil
            phase = .saved(url)
        } catch {
            try? FileManager.default.removeItem(at: url)
            saveError = "Couldn't save the scan: \(error.localizedDescription)"
        }
    }

    /// Writes the semantic RoomPlan bundle under `<scans>/HouseCapture/<name>/`:
    /// `rooms/room-0.json` (the CapturedRoom), `structure.json` (the same bytes; a structure
    /// with one room is that room), `rooms/room-0-data.json` (the raw CapturedRoomData) and
    /// `rooms/room-0.usdz` (the parametric export). The regular My Scans USDZ is untouched.
    func saveHouseCaptureBundle(in scans: URL) throws -> URL {
        guard let capturedRoom else { throw HouseCaptureBundleError.noRoom }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd HH.mm.ss"
        let name = "Room \(formatter.string(from: Date()))"
        let root = scans.appendingPathComponent("HouseCapture", isDirectory: true)
        var bundle = root.appendingPathComponent(name, isDirectory: true)
        var suffix = 2
        while FileManager.default.fileExists(atPath: bundle.path) {
            bundle = root.appendingPathComponent("\(name) (\(suffix))", isDirectory: true)
            suffix += 1
        }
        let rooms = bundle.appendingPathComponent("rooms", isDirectory: true)
        try FileManager.default.createDirectory(at: rooms, withIntermediateDirectories: true)
        do {
            let encoder = JSONEncoder()
            // RoomPlan data can carry NaN or infinite floats, which plain JSON has no literals for.
            encoder.nonConformingFloatEncodingStrategy = .convertToString(
                positiveInfinity: "Infinity", negativeInfinity: "-Infinity", nan: "NaN")
            let roomJSON = try encoder.encode(capturedRoom)
            try roomJSON.write(to: bundle.appendingPathComponent(HouseCaptureBundleFiles.roomFilename(0)), options: .atomic)
            if let structure = HouseCaptureBundleFiles.structureJSON(rooms: [roomJSON]) {
                try structure.write(to: bundle.appendingPathComponent(HouseCaptureBundleFiles.structureFilename), options: .atomic)
            }
            if let capturedRoomData {
                // shortcut: CapturedRoomData is raw sensor data and not always JSON-encodable; the room JSON above is the essential part.
                if let data = try? encoder.encode(capturedRoomData) {
                    try data.write(to: rooms.appendingPathComponent("room-0-data.json"), options: .atomic)
                }
            }
            try capturedRoom.export(to: rooms.appendingPathComponent("room-0.usdz"), exportOptions: .parametric)
            return bundle
        } catch {
            // Don't leave a half-written bundle the exporter would read as valid.
            try? FileManager.default.removeItem(at: bundle)
            throw error
        }
    }

    nonisolated func captureView(shouldPresent roomDataForProcessing: CapturedRoomData, error: Error?) -> Bool {
        // Keep the raw RoomPlan data; it is written into the house-capture bundle on demand.
        if error == nil {
            Task { @MainActor in self.capturedRoomData = roomDataForProcessing }
        }
        return true
    }

    nonisolated func captureView(didPresent processedResult: CapturedRoom, error: Error?) {
        Task { @MainActor in
            guard self.phase == .scanning || self.phase == .processing else { return }
            if let error {
                self.phase = .failed("Scanning failed: \(error.localizedDescription)")
            } else {
                self.capturedRoom = processedResult
                self.phase = .processed
            }
        }
    }
}

enum HouseCaptureBundleError: LocalizedError {
    case noRoom

    var errorDescription: String? { "Scan a room before saving the house-capture bundle." }
}

/// Layout of a house-capture room bundle. `structure.json` holds the whole structure, and a
/// structure with a single room is exactly that room's JSON, so both files are the same bytes.
enum HouseCaptureBundleFiles {
    static let structureFilename = "structure.json"

    static func roomFilename(_ index: Int) -> String { "rooms/room-\(index).json" }

    static func structureJSON(rooms: [Data]) -> Data? { rooms.count == 1 ? rooms[0] : nil }
}
