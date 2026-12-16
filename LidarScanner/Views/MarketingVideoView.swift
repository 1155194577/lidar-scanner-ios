import Photos
import SwiftUI

/// Configures and renders a marketing video for one scan, then shares or saves it.
struct MarketingVideoView: View {
    let scan: ScanFile
    @Environment(\.dismiss) private var dismiss

    @State private var template: CameraTemplate = .orbit360
    @State private var aspect: AspectRatio = .portrait
    @State private var title = ""
    @State private var subtitle = ""
    @State private var titlePosition: OverlayPosition = .bottom
    @State private var watermark = true
    @State private var background: VideoRenderer.Background = .dark

    @State private var renderTask: Task<Void, Never>?
    @State private var progress: Double = 0
    @State private var rendered: RenderedVideo?
    @State private var sharing = false
    @State private var savingToPhotos = false
    @State private var savedToPhotos = false
    @State private var error: (title: String, message: String)?

    private var options: VideoRenderer.Options {
        var options = VideoRenderer.Options()
        options.template = template
        options.aspect = aspect
        options.title = title
        options.subtitle = subtitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : subtitle
        options.titlePosition = titlePosition
        options.watermark = watermark
        options.background = background
        return options
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("Camera") {
                    Picker("Template", selection: $template) {
                        ForEach(CameraTemplate.allCases) { template in
                            Text(template.title).tag(template)
                        }
                    }
                    .pickerStyle(.inline)
                    Picker("Aspect Ratio", selection: $aspect) {
                        ForEach(AspectRatio.allCases, id: \.self) { aspect in
                            Text(aspect.rawValue).tag(aspect)
                        }
                    }
                    .pickerStyle(.segmented)
                    Picker("Background", selection: $background) {
                        ForEach(VideoRenderer.Background.allCases, id: \.self) { background in
                            Text(background.rawValue.capitalized).tag(background)
                        }
                    }
                }

                Section("Text") {
                    TextField("Title", text: $title)
                    TextField("Subtitle", text: $subtitle)
                    Picker("Title Position", selection: $titlePosition) {
                        ForEach(OverlayPosition.allCases, id: \.self) { position in
                            Text(position.rawValue.capitalized).tag(position)
                        }
                    }
                    .pickerStyle(.segmented)
                    Toggle("Watermark", isOn: $watermark)
                }

                Section {
                    LabeledContent("Estimated File Size",
                                   value: ByteCountFormatter.string(fromByteCount: VideoRenderer.estimatedByteCount(options: options),
                                                                    countStyle: .file))
                    if renderTask != nil {
                        ProgressView(value: progress) {
                            Text("Rendering…")
                        }
                        Button("Cancel", role: .cancel) { renderTask?.cancel() }
                            .accessibilityIdentifier("cancelMarketingVideoButton")
                    } else {
                        Button {
                            export()
                        } label: {
                            Label("Export Video", systemImage: "film")
                        }
                        .accessibilityIdentifier("exportMarketingVideoButton")
                    }
                    if let rendered {
                        Button {
                            sharing = true
                        } label: {
                            Label("Share Video", systemImage: "square.and.arrow.up")
                        }
                        Button {
                            Task { @MainActor in await saveToPhotos(rendered.url) }
                        } label: {
                            Label(savedToPhotos ? "Saved to Photos" : "Save to Photos",
                                  systemImage: savedToPhotos ? "checkmark" : "photo.on.rectangle")
                        }
                        .disabled(savingToPhotos || savedToPhotos)
                    }
                } footer: {
                    Text("Renders \(Int(aspect.size.width)) × \(Int(aspect.size.height)) at 30 fps.")
                }
            }
            .navigationTitle("Marketing Video")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") { dismiss() }
                        .disabled(renderTask != nil)
                }
            }
            .sheet(isPresented: $sharing) {
                if let rendered {
                    ActivityView(items: [rendered.url]) { sharing = false }
                }
            }
            .alert(error?.title ?? "", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(error?.message ?? "")
            }
            .onDisappear { renderTask?.cancel() }
        }
    }

    private func export() {
        let options = options
        let model = scan.url
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let output = directory.appendingPathComponent("\(scan.name)-marketing.mp4")
        progress = 0
        savedToPhotos = false
        rendered = nil
        renderTask = Task { @MainActor in
            defer { renderTask = nil }
            do {
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                _ = try await VideoRenderer.render(model: model, options: options, to: output) { value in
                    Task { @MainActor in progress = value }
                }
                rendered = RenderedVideo(url: output)
                sharing = true
            } catch VideoRenderer.RenderError.cancelled {
                try? FileManager.default.removeItem(at: directory)
            } catch {
                try? FileManager.default.removeItem(at: directory)
                self.error = ("Couldn't Export Video", error.localizedDescription)
            }
        }
    }

    @MainActor
    private func saveToPhotos(_ url: URL) async {
        savingToPhotos = true
        defer { savingToPhotos = false }
        let status: PHAuthorizationStatus = await withCheckedContinuation { continuation in
            PHPhotoLibrary.requestAuthorization(for: .addOnly) { continuation.resume(returning: $0) }
        }
        guard status == .authorized || status == .limited else {
            error = ("Photos Access Needed", "Allow adding to your photo library in Settings to save the video.")
            return
        }
        do {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                PHPhotoLibrary.shared().performChanges {
                    PHAssetChangeRequest.creationRequestForAssetFromVideo(atFileURL: url)
                } completionHandler: { success, error in
                    if success {
                        continuation.resume()
                    } else {
                        continuation.resume(throwing: error ?? CocoaError(.fileWriteUnknown))
                    }
                }
            }
            savedToPhotos = true
        } catch {
            self.error = ("Couldn't Save to Photos", error.localizedDescription)
        }
    }
}

/// A rendered MP4 in a temporary directory, cleaned up when the sheet closes.
private final class RenderedVideo: Identifiable {
    let url: URL

    var id: URL { url }

    init(url: URL) {
        self.url = url
    }

    deinit {
        try? FileManager.default.removeItem(at: url.deletingLastPathComponent())
    }
}
