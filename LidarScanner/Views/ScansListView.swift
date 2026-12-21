import QuickLook
import SwiftUI
import UIKit

struct ScansListView: View {
    private enum ExportRequest: Equatable {
        case stl(ScanFile)
        case filledSTL(ScanFile)
        case pointCloud(ScanFile, PointCloudFormat)
        case training(ScanFile, TrainingShareFormat)
        case strippedRecording(ScanFile)
        case houseCapture(ScanFile)
        case robotics(ScanFile)

        var title: String {
            switch self {
            case .stl, .filledSTL: return "STL"
            case .pointCloud(_, let format): return format.title
            case .training(_, let format): return format.rawValue
            case .strippedRecording: return "Recording without GPS"
            case .houseCapture: return "House-Capture Session"
            case .robotics: return "Robotics Bundle"
            }
        }
    }

    @EnvironmentObject private var store: ScanStore
    @EnvironmentObject private var featureStore: FeatureStore
    @EnvironmentObject private var printJobs: PrintJobManager
    @AppStorage(CloudflareStorageService.baseURLKey) private var storageBaseURL = CloudflareStorageService.defaultBaseURL
    @State private var selectedScan: ScanFile?
    @State private var webShowcaseSource: URL?
    @State private var splatRecording: ScanFile?
    @State private var sharedSplat: ScanFile?
    @State private var error: (title: String, message: String)?
    @State private var pendingExport: ExportRequest?
    @State private var pendingUpload: ScanFile?
    @State private var uploadProgress = 0.0
    @State private var uploadedURL: UploadResult?
    @State private var stlFile: STLFile?
    @State private var pointCloudFile: PointCloudFile?
    @State private var trainingData: TemporaryShareFile?
    @State private var strippedRecording: TemporaryShareFile?
    @State private var houseCaptureSession: HouseCaptureSessionFile?
    @State private var roboticsBundle: RoboticsBundleFile?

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
                            Section(kind.isMeshScan ? "\(kind.rawValue) Scans" : kind.folderName) {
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
        .disabled(pendingExport != nil || pendingUpload != nil)
        .onDisappear { pendingUpload = nil }
        .navigationTitle("My Scans")
        .onAppear(perform: store.reload)
        .navigationDestination(item: $selectedScan) { scan in
            ScanDetailView(scan: scan)
        }
        .webShowcaseExport($webShowcaseSource)
        .safeAreaInset(edge: .bottom) {
            if let pendingExport {
                ProgressView("Preparing \(pendingExport.title)…")
                    .padding()
                    .frame(maxWidth: .infinity)
                    .background(.regularMaterial)
            } else if let pendingUpload {
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text("Uploading \(pendingUpload.name)…")
                        Spacer()
                        Text("\(Int(uploadProgress * 100))%").monospacedDigit()
                        Button("Cancel") { self.pendingUpload = nil }
                    }
                    ProgressView(value: uploadProgress)
                }
                .padding()
                .background(.regularMaterial)
            }
        }
        .task(id: pendingExport) {
            if let request = pendingExport {
                await export(request)
            }
        }
        .task(id: pendingUpload) {
            if let scan = pendingUpload {
                await upload(scan)
            }
        }
        .sheet(item: $stlFile) { file in
            STLDocumentPicker(file: file) { stlFile = nil }
        }
        .sheet(item: $splatRecording) { scan in
            GaussianSplatView(recording: scan)
        }
        .sheet(item: $sharedSplat) { scan in
            ActivityView(items: [scan.url]) { sharedSplat = nil }
        }
        .sheet(item: $pointCloudFile) { file in
            ActivityView(items: [file.url]) { pointCloudFile = nil }
        }
        .sheet(item: $trainingData) { data in
            ActivityView(items: [data.url]) { trainingData = nil }
        }
        .sheet(item: $strippedRecording) { file in
            ActivityView(items: [file.url]) { strippedRecording = nil }
        }
        .sheet(item: $houseCaptureSession) { file in
            ActivityView(items: [file.url]) { houseCaptureSession = nil }
        }
        .sheet(item: $roboticsBundle) { file in
            ActivityView(items: [file.url]) { roboticsBundle = nil }
        }
        .sheet(item: $uploadedURL) { result in
            UploadedLinkSheet(url: result.url) { uploadedURL = nil }
        }
        .alert(error?.title ?? "", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(error?.message ?? "")
        }
        .toolbar {
            if featureStore.isEnabled(.cloudShare) {
                ToolbarItem(placement: .navigationBarTrailing) {
                    NavigationLink {
                        ManageUploadsView()
                    } label: {
                        Label("Cloudflare Uploads", systemImage: "icloud")
                    }
                    .accessibilityIdentifier("manageUploadsButton")
                    .disabled(pendingUpload != nil)
                }
            }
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
                    if featureStore.isEnabled(.trainingExport) {
                        Button {
                            pendingExport = .training(scan, .nerfstudio)
                        } label: {
                            Label("Export for Training", systemImage: "square.and.arrow.down")
                        }
                        Button {
                            pendingExport = .training(scan, .unsplat)
                        } label: {
                            Label("Export for Unsplat", systemImage: "square.and.arrow.down")
                        }
                        Button {
                            pendingExport = .houseCapture(scan)
                        } label: {
                            Label("Export House-Capture Session", systemImage: "house.and.flag")
                        }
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

                Menu {
                    Button {
                        pendingExport = .strippedRecording(scan)
                    } label: {
                        Label("Share without GPS", systemImage: "location.slash")
                    }
                    if featureStore.isEnabled(.trainingExport) {
                        Button {
                            splatRecording = scan
                        } label: {
                            Label("Train Gaussian Splat (Brush)", systemImage: "sparkles")
                        }
                    }
                    if featureStore.isEnabled(.cloudShare) {
                        uploadButton(for: scan)
                    }
                } label: {
                    Image(systemName: "ellipsis.circle")
                        .foregroundStyle(Color.accentColor)
                }
                .buttonStyle(.borderless)
                .accessibilityLabel("More options for \(scan.name)")
                .accessibilityIdentifier("more-\(scan.name)")
            } else if scan.kind == .splat {
                Button {
                    sharedSplat = scan
                } label: {
                    Image(systemName: "square.and.arrow.up")
                }
                .buttonStyle(.borderless)
                .accessibilityLabel("Share PLY")
            } else if scan.kind.isMeshScan {
                if featureStore.isEnabled(.print3D) {
                    Button {
                        startPrint(scan)
                    } label: {
                        Image(systemName: "printer")
                            .foregroundStyle(Color.accentColor)
                    }
                    .buttonStyle(.borderless)
                    .accessibilityLabel("Print")
                    .accessibilityIdentifier("print-\(scan.name)")
                }

                Menu {
                    ShareLink(item: scan.url) {
                        Label("Share USDZ", systemImage: "square.and.arrow.up")
                    }
                    if scan.kind.supportsWebShowcase {
                        WebShowcaseButton(url: scan.url, source: $webShowcaseSource)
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
                    if featureStore.isEnabled(.trainingExport) {
                        Menu {
                            ForEach(PointCloudFormat.allCases, id: \.self) { format in
                                Button(format.title) { pendingExport = .pointCloud(scan, format) }
                            }
                        } label: {
                            Label("Export Point Cloud", systemImage: "point.3.connected.trianglepath.dotted")
                        }
                    }
                    if scan.kind == .room || scan.kind == .space {
                        Button {
                            pendingExport = .robotics(scan)
                        } label: {
                            Label("Export for Robotics", systemImage: "cpu")
                        }
                    }
                    if featureStore.isEnabled(.cloudShare) {
                        uploadButton(for: scan)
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
                    if featureStore.isEnabled(.cloudShare) {
                        uploadButton(for: scan)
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
        .contextMenu {
            if scan.kind == .record && featureStore.isEnabled(.trainingExport) {
                Button {
                    splatRecording = scan
                } label: {
                    Label("Train Gaussian Splat (Brush)", systemImage: "sparkles")
                }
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
            case .training(let scan, let format):
                trainingData = try await format.export(scan.url)
            case .strippedRecording(let scan):
                let source = scan.url
                let output = FileManager.default.temporaryDirectory
                    .appendingPathComponent("\(UUID().uuidString).zip")
                try await Task.detached { try RecordingPrivacy.strippedCopy(of: source, to: output) }.value
                try Task.checkCancellation()
                strippedRecording = TemporaryShareFile(url: output)
            case .houseCapture(let scan):
                houseCaptureSession = try await HouseCaptureSessionFile.export(scan)
            case .robotics(let scan):
                let file = try await RoboticsExporter.export(scan.url)
                try Task.checkCancellation()
                roboticsBundle = file
            }
        } catch {
            if !Task.isCancelled {
                self.error = ("Couldn't export \(request.title)", error.localizedDescription)
            }
        }
    }

    private func upload(_ scan: ScanFile) async {
        defer { if !Task.isCancelled { pendingUpload = nil } }
        uploadProgress = 0
        do {
            let token = CloudflareStorageService.tokenAccount(for: storageBaseURL).flatMap(KeychainStore.read)
            let service = try CloudflareStorageService(baseURL: storageBaseURL, token: token)
            let object = try await service.upload(scan.url, kind: scan.kind) { fraction in
                Task { @MainActor in uploadProgress = fraction }
            }
            try Task.checkCancellation()
            do {
                uploadedURL = UploadResult(url: try await service.downloadURL(for: object))
            } catch {
                if !Task.isCancelled {
                    self.error = ("Uploaded, but couldn't get the link", error.localizedDescription)
                }
            }
        } catch {
            if !Task.isCancelled {
                self.error = ("Couldn't upload \(scan.name)", error.localizedDescription)
            }
        }
    }

    private func uploadButton(for scan: ScanFile) -> some View {
        Button {
            pendingUpload = scan
        } label: {
            Label("Upload to Cloudflare", systemImage: "icloud.and.arrow.up")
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
    @EnvironmentObject private var featureStore: FeatureStore
    @Environment(\.dismiss) private var dismiss
    @AppStorage(CloudflareStorageService.baseURLKey) private var storageBaseURL = CloudflareStorageService.defaultBaseURL
    @State private var previewURL: URL?
    @State private var webShowcaseSource: URL?
    @State private var pendingPlanExport: RoomPlanExportFormat?
    @State private var pendingUpload = false
    @State private var uploadProgress = 0.0
    @State private var uploadedURL: UploadResult?
    @State private var shareURL: URL?
    @State private var showingPlanShare = false
    @State private var pendingTrainingExport: TrainingShareFormat?
    @State private var showingSplatTraining = false
    @State private var showingSplatShare = false
    @State private var trainingData: TemporaryShareFile?
    @State private var pendingStrip = false
    @State private var strippedRecording: TemporaryShareFile?
    @State private var pendingHouseCaptureExport = false
    @State private var houseCaptureSession: HouseCaptureSessionFile?
    @State private var showingCadOptions = false
    @State private var pendingCadExport: CadExport.Options?
    @State private var cadProgress = 0.0
    @State private var cadBundle: TemporaryShareFile?
    @State private var showingRoboticsOptions = false
    @State private var pendingRoboticsExport: RoboticsBundle.Options?
    @State private var roboticsBundle: RoboticsBundleFile?
    @State private var showingMarketingVideo = false
    @State private var confirmingDelete = false
    @State private var error: (title: String, message: String)?

    var body: some View {
        List {
            if scan.kind != .record && scan.kind != .splat && featureStore.isEnabled(.cloudShare) {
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
                        pendingStrip = true
                    } label: {
                        Label("Share without GPS", systemImage: "location.slash")
                    }
                    if featureStore.isEnabled(.trainingExport) {
                        Button {
                            pendingTrainingExport = .nerfstudio
                        } label: {
                            Label("Export for Training", systemImage: "square.and.arrow.down")
                        }
                        Button {
                            pendingTrainingExport = .unsplat
                        } label: {
                            Label("Export for Unsplat", systemImage: "square.and.arrow.down")
                        }
                    }
                    if featureStore.isEnabled(.trainingExport) {
                        Button {
                            showingSplatTraining = true
                        } label: {
                            Label("Train Gaussian Splat (Brush)", systemImage: "sparkles")
                        }
                    }
                    Text("This recording includes GPS location history. Use Share without GPS to leave it out.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    if featureStore.isEnabled(.trainingExport) {
                        Button {
                            pendingHouseCaptureExport = true
                        } label: {
                            Label("Export House-Capture Session", systemImage: "house.and.flag")
                        }
                    }
                }
            } else if scan.kind == .splat {
                Section("Gaussian Splat") {
                    Button {
                        showingSplatShare = true
                    } label: {
                        Label("Share PLY", systemImage: "square.and.arrow.up")
                    }
                }
            } else if scan.kind.isMeshScan {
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
                    if scan.kind.supportsWebShowcase {
                        WebShowcaseButton(url: scan.url, source: $webShowcaseSource)
                    }
                }
            }
            if scan.kind == .record && featureStore.isEnabled(.cadExport) {
                Section("CAD") {
                    Button {
                        showingCadOptions = true
                    } label: {
                        Label("Export for CAD", systemImage: "cube.transparent")
                    }
                    .accessibilityIdentifier("exportCADButton")
                }
            }
            if scan.kind != .record && scan.kind != .splat && featureStore.isEnabled(.marketingVideo) {
                Section("Marketing") {
                    Button {
                        showingMarketingVideo = true
                    } label: {
                        Label("Marketing Video", systemImage: "film")
                    }
                    .accessibilityIdentifier("marketingVideoButton")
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
            if scan.kind == .room || scan.kind == .space {
                Section("Robotics") {
                    Button {
                        showingRoboticsOptions = true
                    } label: {
                        Label("Export for Robotics", systemImage: "cpu")
                    }
                    .accessibilityIdentifier("exportRoboticsButton")
                }
            }
            if scan.kind != .splat && featureStore.isEnabled(.cloudShare) {
                Section("Cloudflare") {
                    Button {
                        pendingUpload = true
                    } label: {
                        Label("Upload to Cloudflare", systemImage: "icloud.and.arrow.up")
                    }
                    .accessibilityIdentifier("uploadToCloudflareButton")
                }
            }
        }
        .disabled(pendingPlanExport != nil || pendingTrainingExport != nil || pendingUpload || pendingStrip || pendingHouseCaptureExport || pendingCadExport != nil || pendingRoboticsExport != nil)
        .navigationTitle(scan.name)
        .webShowcaseExport($webShowcaseSource)
        .navigationBarTitleDisplayMode(.inline)
        .overlay {
            if pendingPlanExport != nil || pendingTrainingExport != nil || pendingStrip || pendingHouseCaptureExport || pendingRoboticsExport != nil {
                ProgressView(pendingRoboticsExport != nil ? "Preparing Robotics Bundle\u{2026}" : "Preparing\u{2026}")
                    .padding()
                    .background(.regularMaterial)
                    .clipShape(RoundedRectangle(cornerRadius: 12))
            } else if pendingCadExport != nil {
                VStack(spacing: 6) {
                    HStack {
                        Text("Preparing CAD Bundle\u{2026}")
                        Text("\(Int(cadProgress * 100))%").monospacedDigit()
                        Button("Cancel") { pendingCadExport = nil }
                    }
                    ProgressView(value: cadProgress)
                }
                .padding()
                .background(.regularMaterial)
                .clipShape(RoundedRectangle(cornerRadius: 12))
            } else if pendingUpload {
                VStack(spacing: 6) {
                    HStack {
                        Text("Uploading\u{2026}")
                        Text("\(Int(uploadProgress * 100))%").monospacedDigit()
                        Button("Cancel") { pendingUpload = false }
                    }
                    ProgressView(value: uploadProgress)
                }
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
            guard let format = pendingTrainingExport else { return }
            defer { pendingTrainingExport = nil }
            do {
                trainingData = try await format.export(scan.url)
            } catch {
                if !Task.isCancelled {
                    let name = format == .nerfstudio ? "training data" : format.rawValue
                    self.error = ("Couldn't export \(name)", error.localizedDescription)
                }
            }
        }
        .task(id: pendingStrip) {
            guard pendingStrip else { return }
            defer { pendingStrip = false }
            do {
                let source = scan.url
                let output = FileManager.default.temporaryDirectory
                    .appendingPathComponent("\(UUID().uuidString).zip")
                try await Task.detached { try RecordingPrivacy.strippedCopy(of: source, to: output) }.value
                try Task.checkCancellation()
                strippedRecording = TemporaryShareFile(url: output)
            } catch {
                if !Task.isCancelled {
                    self.error = ("Couldn't prepare the recording", error.localizedDescription)
                }
            }
        }
        .task(id: pendingHouseCaptureExport) {
            guard pendingHouseCaptureExport else { return }
            defer { pendingHouseCaptureExport = false }
            do {
                houseCaptureSession = try await HouseCaptureSessionFile.export(scan)
            } catch {
                if !Task.isCancelled {
                    self.error = ("Couldn't export house-capture session", error.localizedDescription)
                }
            }
        }
        .task(id: pendingCadExport) {
            guard let options = pendingCadExport else { return }
            defer { pendingCadExport = nil }
            cadProgress = 0
            do {
                let directory = FileManager.default.temporaryDirectory
                    .appendingPathComponent(UUID().uuidString, isDirectory: true)
                let result = try await CadExport.bundle(
                    fromRecording: scan.url,
                    to: directory,
                    options: options,
                    roomStructure: roomStructureURL
                ) { fraction in
                    Task { @MainActor in cadProgress = fraction }
                }
                try Task.checkCancellation()
                let zip = FileManager.default.temporaryDirectory
                    .appendingPathComponent("\(UUID().uuidString).zip")
                try RecordingZip.zip(directory: result.output, to: zip)
                try? FileManager.default.removeItem(at: result.output)
                try Task.checkCancellation()
                cadBundle = TemporaryShareFile(url: zip)
            } catch {
                if !Task.isCancelled {
                    self.error = ("Couldn't export CAD bundle", error.localizedDescription)
                }
            }
        }
        .task(id: pendingRoboticsExport) {
            guard let options = pendingRoboticsExport else { return }
            defer { pendingRoboticsExport = nil }
            do {
                let file = try await RoboticsExporter.export(scan.url, options: options)
                try Task.checkCancellation()
                roboticsBundle = file
            } catch {
                if !Task.isCancelled {
                    self.error = ("Couldn't export robotics bundle", error.localizedDescription)
                }
            }
        }
        .task(id: pendingUpload) {
            guard pendingUpload else { return }
            defer { if !Task.isCancelled { pendingUpload = false } }
            uploadProgress = 0
            do {
                let token = CloudflareStorageService.tokenAccount(for: storageBaseURL).flatMap(KeychainStore.read)
                let service = try CloudflareStorageService(baseURL: storageBaseURL, token: token)
                let object = try await service.upload(scan.url, kind: scan.kind) { fraction in
                    Task { @MainActor in uploadProgress = fraction }
                }
                try Task.checkCancellation()
                do {
                    uploadedURL = UploadResult(url: try await service.downloadURL(for: object))
                } catch {
                    if !Task.isCancelled {
                        self.error = ("Uploaded, but couldn't get the link", error.localizedDescription)
                    }
                }
            } catch {
                if !Task.isCancelled {
                    self.error = ("Couldn't upload", error.localizedDescription)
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
        .sheet(item: $strippedRecording) { file in
            ActivityView(items: [file.url]) { strippedRecording = nil }
        }
        .sheet(item: $houseCaptureSession) { file in
            ActivityView(items: [file.url]) { houseCaptureSession = nil }
        }
        .sheet(isPresented: $showingCadOptions) {
            CadExportOptionsSheet { options in
                pendingCadExport = options
            }
        }
        .sheet(isPresented: $showingSplatTraining) {
            GaussianSplatView(recording: scan)
        }
        .sheet(isPresented: $showingSplatShare) {
            ActivityView(items: [scan.url]) { showingSplatShare = false }
        }
        .sheet(item: $cadBundle) { file in
            ActivityView(items: [file.url]) { cadBundle = nil }
        }
        .sheet(isPresented: $showingRoboticsOptions) {
            RoboticsExportOptionsSheet { options in
                pendingRoboticsExport = options
            }
        }
        .sheet(item: $roboticsBundle) { file in
            ActivityView(items: [file.url]) { roboticsBundle = nil }
        }
        .sheet(isPresented: $showingMarketingVideo) {
            MarketingVideoView(scan: scan)
        }
        .sheet(item: $uploadedURL) { result in
            UploadedLinkSheet(url: result.url) { uploadedURL = nil }
        }
        .toolbar {
            ToolbarItem(placement: .navigationBarTrailing) {
                Button(role: .destructive) {
                    confirmingDelete = true
                } label: {
                    Label("Delete", systemImage: "trash")
                }
                .disabled(pendingPlanExport != nil || pendingTrainingExport != nil || pendingHouseCaptureExport || pendingUpload || pendingStrip || pendingCadExport != nil || pendingRoboticsExport != nil)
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
            Text(!scan.kind.isMeshScan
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

    /// Optional RoomPlan structure saved beside a scan under `HouseCapture/<name>/room_0.json`.
    private var roomStructureURL: URL? {
        let url = store.directory
            .appendingPathComponent("HouseCapture", isDirectory: true)
            .appendingPathComponent(scan.name, isDirectory: true)
            .appendingPathComponent(HouseCaptureBundleFiles.roomFilename(0))
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }
}

private struct CadExportOptionsSheet: View {
    let onExport: (CadExport.Options) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var options = CadExport.Options()

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Picker("Voxel size", selection: $options.voxelSizeCM) {
                        ForEach([1, 2, 5], id: \.self) { size in
                            Text("\(size) cm").tag(size)
                        }
                    }
                } footer: {
                    Text("For layout and estimation. Verify critical dimensions before fabrication.")
                }
                Section {
                    Toggle("Include GPS location", isOn: $options.includeGPS)
                } footer: {
                    Text("A recording contains precise location history. Leaving this off keeps it out of the exported bundle.")
                }
            }
            .navigationTitle("Export for CAD")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Export") {
                        onExport(options)
                        dismiss()
                    }
                }
            }
        }
        .presentationDetents([.medium])
    }
}

private struct RoboticsExportOptionsSheet: View {
    let onExport: (RoboticsBundle.Options) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var resolutionCM = 5
    @State private var profile: RoboticsBundle.RobotProfile = .standard

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Picker("Grid resolution", selection: $resolutionCM) {
                        ForEach([2, 5, 10], id: \.self) { size in
                            Text("\(size) cm").tag(size)
                        }
                    }
                    Picker("Obstacle height slice", selection: $profile) {
                        ForEach(RoboticsBundle.RobotProfile.allCases, id: \.self) { item in
                            Text(item.title).tag(item)
                        }
                    }
                } header: {
                    Text("2D Occupancy Map (ROS 2 / Nav2)")
                } footer: {
                    Text("Exports a ZIP with a Nav2 2D map (map.pgm + map.yaml) and a Z-up, floor-leveled 3D simulation scene (scene.xml for MuJoCo, room.urdf for Isaac Sim / ROS, and room_collision.stl).")
                }
            }
            .navigationTitle("Export for Robotics")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Export") {
                        onExport(RoboticsBundle.Options(
                            resolutionMeters: Double(resolutionCM) / 100.0,
                            profile: profile
                        ))
                        dismiss()
                    }
                }
            }
        }
        .presentationDetents([.medium])
    }
}

private enum TrainingShareFormat: String {
    case nerfstudio = "Training Data"
    case unsplat = "Unsplat Reference"

    func export(_ recording: URL) async throws -> TemporaryShareFile {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        let file: TemporaryShareFile
        switch self {
        case .nerfstudio:
            file = TemporaryShareFile(url: directory)
            try await TrainingExport.nerfstudio(fromRecording: recording, to: directory)
        case .unsplat:
            let archive = directory.appendingPathComponent(UnsplatExport.fileName)
            file = TemporaryShareFile(url: archive, cleanupURL: directory)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try await UnsplatExport.archive(fromRecording: recording, to: archive)
        }
        try Task.checkCancellation()
        return file
    }
}

/// A finished export in a temporary directory, cleaned up when the share sheet closes.
private final class TemporaryShareFile: Identifiable {
    let url: URL
    private let cleanupURL: URL

    var id: URL { url }

    init(url: URL, cleanupURL: URL? = nil) {
        self.url = url
        self.cleanupURL = cleanupURL ?? url
    }

    deinit {
        try? FileManager.default.removeItem(at: cleanupURL)
    }
}

/// A finished house-capture session ZIP in a temporary directory, cleaned up when the share
/// sheet closes. The ZIP's parent holds only the exported session and the ZIP.
private final class HouseCaptureSessionFile: Identifiable {
    let url: URL

    var id: URL { url }

    init(url: URL) {
        self.url = url
    }

    deinit {
        try? FileManager.default.removeItem(at: url.deletingLastPathComponent())
    }
}

private extension HouseCaptureSessionFile {
    /// Runs the semantic export into a unique temp directory, zips the result beside it and
    /// returns the shareable ZIP.
    static func export(_ scan: ScanFile) async throws -> HouseCaptureSessionFile {
        let container = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: container, withIntermediateDirectories: true)
        let directory = container.appendingPathComponent("session", isDirectory: true)
        let result = try await HouseCaptureExport.session(fromRecording: scan.url, to: directory)
        try Task.checkCancellation()
        let zip = container.appendingPathComponent("house-capture-session.zip")
        try RecordingZip.zip(directory: result.output, to: zip)
        return HouseCaptureSessionFile(url: zip)
    }
}

private struct UploadResult: Identifiable {
    let url: URL
    var id: URL { url }
}

/// Lists the objects this app uploaded and lets the user download or delete each one.
// shortcut: the list is device-local with no bucket LIST route, so uploads from another device or before a reinstall are invisible; add a token-protected /list when that matters.
private struct ManageUploadsView: View {
    @AppStorage(CloudflareStorageService.baseURLKey) private var storageBaseURL = CloudflareStorageService.defaultBaseURL
    @State private var objects: [CloudflareStorageService.UploadedObject] = []
    @State private var busy: String?
    @State private var link: UploadResult?
    @State private var confirmingDelete: CloudflareStorageService.UploadedObject?
    @State private var error: (title: String, message: String)?

    var body: some View {
        List {
            if objects.isEmpty {
                ContentUnavailableView("No Uploads", systemImage: "icloud.slash",
                                       description: Text("Files you upload to Cloudflare Storage appear here."))
            }
            ForEach(objects) { object in
                Button {
                    Task { await open(object) }
                } label: {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(object.name)
                        Text("\(object.kind.rawValue) · \(object.uploadedAt.formatted(date: .abbreviated, time: .shortened))")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .swipeActions {
                    Button(role: .destructive) {
                        confirmingDelete = object
                    } label: {
                        Label("Delete", systemImage: "trash")
                    }
                }
                .contextMenu {
                    Button {
                        Task { await open(object) }
                    } label: {
                        Label("Get Download Link", systemImage: "link")
                    }
                    Button(role: .destructive) {
                        confirmingDelete = object
                    } label: {
                        Label("Delete from Cloudflare", systemImage: "trash")
                    }
                }
            }
        }
        .onAppear { objects = CloudflareStorageService.uploadedObjects(for: storageBaseURL) }
        .disabled(busy != nil)
        .navigationTitle("Cloudflare Uploads")
        .navigationBarTitleDisplayMode(.inline)
        .overlay {
            if let busy {
                ProgressView(busy == "delete" ? "Deleting\u{2026}" : "Preparing link\u{2026}")
                    .padding()
                    .background(.regularMaterial)
                    .clipShape(RoundedRectangle(cornerRadius: 12))
            }
        }
        .sheet(item: $link) { result in
            UploadedLinkSheet(url: result.url) { link = nil }
        }
        .confirmationDialog("Delete \u{201c}\(confirmingDelete?.name ?? "")\u{201d} from Cloudflare?",
                            isPresented: Binding(get: { confirmingDelete != nil }, set: { if !$0 { confirmingDelete = nil } }),
                            titleVisibility: .visible) {
            Button("Delete Upload", role: .destructive) {
                if let object = confirmingDelete { Task { await delete(object) } }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("The file is removed from storage and its links stop working. This cannot be undone.")
        }
        .alert(error?.title ?? "", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(error?.message ?? "")
        }
    }

    private func service() throws -> CloudflareStorageService {
        let token = CloudflareStorageService.tokenAccount(for: storageBaseURL).flatMap(KeychainStore.read)
        return try CloudflareStorageService(baseURL: storageBaseURL, token: token)
    }

    private func open(_ object: CloudflareStorageService.UploadedObject) async {
        defer { busy = nil }
        busy = "link"
        do {
            link = UploadResult(url: try await service().downloadURL(for: object))
        } catch {
            self.error = ("Couldn't get the link", error.localizedDescription)
        }
    }

    private func delete(_ object: CloudflareStorageService.UploadedObject) async {
        defer {
            busy = nil
            objects = CloudflareStorageService.uploadedObjects(for: storageBaseURL)
        }
        busy = "delete"
        do {
            try await service().delete(object)
        } catch {
            self.error = ("Couldn't delete upload", error.localizedDescription)
        }
    }
}

private struct UploadedLinkSheet: View {
    let url: URL
    let onDismiss: () -> Void

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 16) {
                Label("Uploaded to Cloudflare", systemImage: "checkmark.icloud")
                Text(url.absoluteString)
                    .font(.footnote)
                    .textSelection(.enabled)
                Button {
                    UIPasteboard.general.url = url
                } label: {
                    Label("Copy Link", systemImage: "doc.on.doc")
                }
                ShareLink(item: url) {
                    Label("Share Link", systemImage: "square.and.arrow.up")
                }
                Spacer(minLength: 0)
            }
            .padding()
            .frame(maxWidth: .infinity, alignment: .leading)
            .navigationTitle("Download Link")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done", action: onDismiss)
                }
            }
        }
        .presentationDetents([.medium, .large])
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
