import QuickLook
import SwiftUI
import UIKit

struct ScansListView: View {
    private enum ExportRequest: Equatable {
        case stl(ScanFile)
        case filledSTL(ScanFile)
        case pointCloud(ScanFile, PointCloudFormat)
        case training(ScanFile)

        var title: String {
            switch self {
            case .stl, .filledSTL: return "STL"
            case .pointCloud(_, let format): return format.title
            case .training: return "Training Data"
            }
        }
    }

    @EnvironmentObject private var store: ScanStore
    @EnvironmentObject private var printJobs: PrintJobManager
    @State private var selectedScan: ScanFile?
    @State private var error: (title: String, message: String)?
    @State private var pendingExport: ExportRequest?
    @State private var stlFile: STLFile?
    @State private var pointCloudFile: PointCloudFile?
    @State private var trainingData: TrainingDatasetFile?

    var body: some View {
        Group {
            if store.scans.isEmpty {
                ContentUnavailableView(
                    "No Scans Yet",
                    systemImage: "cube.transparent",
                    description: Text("Room scans, object scans, and photo and face prints you save appear here.")
                )
                .accessibilityIdentifier("emptyScans")
            } else {
                List {
                    ForEach(ScanKind.allCases) { kind in
                        let scans = store.scans(of: kind)
                        if !scans.isEmpty {
                            Section(kind.isStandalonePrint || kind == .record ? kind.folderName : "\(kind.rawValue) Scans") {
                                ForEach(scans) { scan in
                                    row(for: scan)
                                }
                                .onDelete { offsets in
                                    delete(offsets.map { scans[$0] })
                                }
                            }
                        }
                    }
                }
            }
        }
        .disabled(pendingExport != nil)
        .navigationTitle("My Scans")
        .onAppear(perform: store.reload)
        .navigationDestination(item: $selectedScan) { scan in
            ScanDetailView(scan: scan)
        }
        .safeAreaInset(edge: .bottom) {
            if let pendingExport {
                ProgressView("Preparing \(pendingExport.title)…")
                    .padding()
                    .frame(maxWidth: .infinity)
                    .background(.regularMaterial)
            }
        }
        .task(id: pendingExport) {
            if let request = pendingExport {
                await export(request)
            }
        }
        .sheet(item: $stlFile) { file in
            STLDocumentPicker(file: file) { stlFile = nil }
        }
        .sheet(item: $pointCloudFile) { file in
            ActivityView(items: [file.url]) { pointCloudFile = nil }
        }
        .sheet(item: $trainingData) { data in
            ActivityView(items: [data.url]) { trainingData = nil }
        }
        .alert(error?.title ?? "", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(error?.message ?? "")
        }
    }

    private func row(for scan: ScanFile) -> some View {
        HStack {
            Button {
                selectedScan = scan
            } label: {
                Label {
                    VStack(alignment: .leading) {
                        Text(scan.name).foregroundStyle(.primary)
                        Text(ByteCountFormatter.string(fromByteCount: scan.byteCount, countStyle: .file))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                } icon: {
                    Image(systemName: scan.kind.systemImage)
                        .foregroundStyle(Color.accentColor)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("scan-\(scan.name)")

            if scan.kind == .record {
                Menu {
                    ShareLink(item: scan.url) {
                        Label("Share ZIP", systemImage: "square.and.arrow.up")
                    }
                    Button {
                        pendingExport = .training(scan)
                    } label: {
                        Label("Export for Training", systemImage: "square.and.arrow.down")
                    }
                    Divider()
                    Button(role: .destructive) {
                        delete([scan])
                    } label: {
                        Label("Delete", systemImage: "trash")
                    }
                } label: {
                    Image(systemName: "square.and.arrow.up")
                        .foregroundStyle(Color.accentColor)
                }
                .buttonStyle(.borderless)
                .accessibilityLabel("Share or export \(scan.name)")
                .accessibilityIdentifier("share-\(scan.name)")
            } else if !scan.kind.isStandalonePrint {
                Button {
                    startPrint(scan)
                } label: {
                    Image(systemName: "printer")
                        .foregroundStyle(Color.accentColor)
                }
                .buttonStyle(.borderless)
                .accessibilityLabel("Print")
                .accessibilityIdentifier("print-\(scan.name)")

                Menu {
                    ShareLink(item: scan.url) {
                        Label("Share USDZ", systemImage: "square.and.arrow.up")
                    }
                    Button {
                        pendingExport = .stl(scan)
                    } label: {
                        Label("Export as STL", systemImage: "square.and.arrow.down")
                    }
                    Button {
                        pendingExport = .filledSTL(scan)
                    } label: {
                        Label("Export as STL (Fill Holes)", systemImage: "arrow.down.to.line.compact")
                    }
                    Menu {
                        ForEach(PointCloudFormat.allCases, id: \.self) { format in
                            Button(format.title) { pendingExport = .pointCloud(scan, format) }
                        }
                    } label: {
                        Label("Export Point Cloud", systemImage: "point.3.connected.trianglepath.dotted")
                    }
                    Divider()
                    Button(role: .destructive) {
                        delete([scan])
                    } label: {
                        Label("Delete", systemImage: "trash")
                    }
                } label: {
                    Image(systemName: "square.and.arrow.up")
                        .foregroundStyle(Color.accentColor)
                }
                .buttonStyle(.borderless)
                .accessibilityLabel("Share or export \(scan.name)")
                .accessibilityIdentifier("share-\(scan.name)")
            } else {
                Menu {
                    ShareLink(item: scan.url) {
                        Label("Share STL", systemImage: "square.and.arrow.up")
                    }
                    Divider()
                    Button(role: .destructive) {
                        delete([scan])
                    } label: {
                        Label("Delete", systemImage: "trash")
                    }
                } label: {
                    Image(systemName: "ellipsis.circle")
                        .foregroundStyle(Color.accentColor)
                }
                .buttonStyle(.borderless)
                .accessibilityLabel("More options for \(scan.name)")
                .accessibilityIdentifier("more-\(scan.name)")
            }
        }
        .swipeActions {
            Button(role: .destructive) {
                delete([scan])
            } label: {
                Label("Delete", systemImage: "trash")
            }
        }
    }

    private func export(_ request: ExportRequest) async {
        defer { pendingExport = nil }
        do {
            switch request {
            case .stl(let scan):
                let file = try await STLExporter.export(scan.url)
                try Task.checkCancellation()
                stlFile = file
            case .filledSTL(let scan):
                let file = try await MeshHoleFiller.exportFilledSTL(from: scan.url)
                try Task.checkCancellation()
                stlFile = file
            case .pointCloud(let scan, let format):
                let file = try await PointCloudExporter.export(scan.url, format: format)
                try Task.checkCancellation()
                pointCloudFile = file
            case .training(let scan):
                let directory = FileManager.default.temporaryDirectory
                    .appendingPathComponent(UUID().uuidString, isDirectory: true)
                let result = try await TrainingExport.nerfstudio(fromRecording: scan.url, to: directory)
                try Task.checkCancellation()
                trainingData = TrainingDatasetFile(url: result.output)
            }
        } catch {
            if !Task.isCancelled {
                self.error = ("Couldn't export \(request.title)", error.localizedDescription)
            }
        }
    }

    private func startPrint(_ scan: ScanFile) {
        printJobs.start(input: .mesh(scan.url), name: scan.name, kind: "scan", allowsOptimisation: scan.kind == .object)
    }

    private func delete(_ scans: [ScanFile]) {
        do {
            for scan in scans {
                try store.delete(scan)
            }
        } catch {
            self.error = ("Couldn't delete scan", error.localizedDescription)
        }
    }
}

private enum RoomPlanExportFormat {
    case pdf, image
}

private struct ScanDetailView: View {
    let scan: ScanFile
    @EnvironmentObject private var store: ScanStore
    @Environment(\.dismiss) private var dismiss
    @State private var previewURL: URL?
    @State private var pendingPlanExport: RoomPlanExportFormat?
    @State private var shareURL: URL?
    @State private var showingPlanShare = false
    @State private var pendingTrainingExport = false
    @State private var trainingData: TrainingDatasetFile?
    @State private var confirmingDelete = false
    @State private var error: (title: String, message: String)?

    var body: some View {
        List {
            if scan.kind != .record {
                Section {
                    OnlineShareButton(files: scan.onlineShareFiles, optionalSTL: scan.optionalShareSTL)
                }
            }
            if scan.kind == .record {
                Section("Recording") {
                    ShareLink(item: scan.url) {
                        Label("Share ZIP", systemImage: "square.and.arrow.up")
                    }
                    Button {
                        pendingTrainingExport = true
                    } label: {
                        Label("Export for Training", systemImage: "square.and.arrow.down")
                    }
                }
            } else if !scan.kind.isStandalonePrint {
                Section("Source Scan") {
                    Button {
                        previewURL = scan.url
                    } label: {
                        Label("Preview USDZ", systemImage: "cube")
                    }
                }
                Section("Export") {
                    Button {
                        pendingPlanExport = .pdf
                    } label: {
                        Label("Export as PDF", systemImage: "doc.richtext")
                    }
                    .accessibilityIdentifier("exportPDFButton")

                    Button {
                        pendingPlanExport = .image
                    } label: {
                        Label("Export as Image", systemImage: "photo")
                    }
                    .accessibilityIdentifier("exportImageButton")
                }
            }
            if let stl = scan.printedSTLURL {
                if let colour = scan.printedColourURL {
                    Section("Colour Model") {
                        STLPreview(url: stl)
                            .listRowInsets(EdgeInsets())
                        ShareLink(item: colour) {
                            Label("Share Colour Model (GLB)", systemImage: "square.and.arrow.up")
                        }
                    }
                }
                Section("Saved STL") {
                    Label(stl.lastPathComponent, systemImage: "doc")
                        .accessibilityIdentifier("savedSTLFilename")
                    ShareLink(item: stl) {
                        Label("Share STL", systemImage: "square.and.arrow.up")
                    }
                    if let gcode = scan.printedGCodeURL {
                        ShareLink(item: gcode) {
                            Label("Share G-code (MakerSpace K1C)", systemImage: "printer")
                        }
                        .accessibilityIdentifier("shareGCode")
                    }
                }
            }
        }
        .disabled(pendingPlanExport != nil || pendingTrainingExport)
        .navigationTitle(scan.name)
        .navigationBarTitleDisplayMode(.inline)
        .overlay {
            if pendingPlanExport != nil || pendingTrainingExport {
                ProgressView("Preparing\u{2026}")
                    .padding()
                    .background(.regularMaterial)
                    .clipShape(RoundedRectangle(cornerRadius: 12))
            }
        }
        .task(id: pendingPlanExport) {
            guard let format = pendingPlanExport else { return }
            defer { pendingPlanExport = nil }
            do {
                switch format {
                case .pdf: shareURL = try await RoomPlanExporter.exportPDF(scan: scan)
                case .image: shareURL = try await RoomPlanExporter.exportImage(scan: scan)
                }
                try Task.checkCancellation()
                showingPlanShare = true
            } catch {
                removePlanExport()
                if !Task.isCancelled {
                    self.error = ("Couldn't export", error.localizedDescription)
                }
            }
        }
        .task(id: pendingTrainingExport) {
            guard pendingTrainingExport else { return }
            defer { pendingTrainingExport = false }
            do {
                let directory = FileManager.default.temporaryDirectory
                    .appendingPathComponent(UUID().uuidString, isDirectory: true)
                let result = try await TrainingExport.nerfstudio(fromRecording: scan.url, to: directory)
                try Task.checkCancellation()
                trainingData = TrainingDatasetFile(url: result.output)
            } catch {
                if !Task.isCancelled {
                    self.error = ("Couldn't export training data", error.localizedDescription)
                }
            }
        }
        .sheet(isPresented: $showingPlanShare, onDismiss: removePlanExport) {
            if let url = shareURL {
                ActivityView(items: [url]) {
                    showingPlanShare = false
                }
            }
        }
        .sheet(item: $trainingData) { data in
            ActivityView(items: [data.url]) { trainingData = nil }
        }
        .toolbar {
            ToolbarItem(placement: .navigationBarTrailing) {
                Button(role: .destructive) {
                    confirmingDelete = true
                } label: {
                    Label("Delete", systemImage: "trash")
                }
                .disabled(pendingPlanExport != nil || pendingTrainingExport)
                .accessibilityIdentifier("deleteScanButton")
            }
        }
        .confirmationDialog("Delete \u{201c}\(scan.name)\u{201d}?", isPresented: $confirmingDelete, titleVisibility: .visible) {
            Button("Delete Scan", role: .destructive) {
                do {
                    try store.delete(scan)
                    dismiss()
                } catch {
                    self.error = ("Couldn't delete scan", error.localizedDescription)
                }
            }
            .accessibilityIdentifier("confirmDeleteScan")
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(scan.kind.isStandalonePrint || scan.kind == .record
                 ? "This permanently deletes the saved file. This cannot be undone."
                 : "This permanently deletes the scan, its LiDAR points, saved STL and G-code. This cannot be undone.")
        }
        .quickLookPreview($previewURL)
        .alert(error?.title ?? "", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(error?.message ?? "")
        }
    }

    private func removePlanExport() {
        if let shareURL {
            try? FileManager.default.removeItem(at: shareURL.deletingLastPathComponent())
        }
        shareURL = nil
    }
}

/// A finished training export in a temporary directory, cleaned up when the share sheet closes.
private final class TrainingDatasetFile: Identifiable {
    let url: URL

    var id: URL { url }

    init(url: URL) {
        self.url = url
    }

    deinit {
        try? FileManager.default.removeItem(at: url)
    }
}

struct STLDocumentPicker: UIViewControllerRepresentable {
    let file: STLFile
    let onDismiss: () -> Void

    func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
        let picker = UIDocumentPickerViewController(forExporting: [file.url], asCopy: true)
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ picker: UIDocumentPickerViewController, context: Context) {}

    func makeCoordinator() -> Coordinator { Coordinator(onDismiss: onDismiss) }

    final class Coordinator: NSObject, UIDocumentPickerDelegate {
        let onDismiss: () -> Void

        init(onDismiss: @escaping () -> Void) {
            self.onDismiss = onDismiss
        }

        func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
            onDismiss()
        }

        func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
            onDismiss()
        }
    }
}
