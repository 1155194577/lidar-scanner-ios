import PhotosUI
import SwiftUI
import UIKit

/// Sketch to 3D: photograph a drawing on paper; the ink becomes the object and the on-device
/// TripoSR model builds a printable STL. No LiDAR and no print server needed.
struct SketchView: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var onDeviceModel = OnDeviceModelStore.shared
    @State private var sourceImage: UIImage?
    @State private var processedImage: CGImage?
    @State private var heightMM: Double = 100
    @State private var libraryPhoto: PhotosPickerItem?
    @State private var showsCamera = false
    @State private var building = false
    @State private var error: String?

    var body: some View {
        NavigationStack {
            content
                .navigationTitle("Sketch to 3D")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Close") { dismiss() }
                            .accessibilityIdentifier("closeSketchButton")
                    }
                }
        }
    }

    private var content: some View {
        ScrollView {
            VStack(spacing: 20) {
                imageArea
                HStack(spacing: 12) {
                    PhotosPicker(selection: $libraryPhoto, matching: .images) {
                        Label("Photo Library", systemImage: "photo.on.rectangle")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                    .accessibilityIdentifier("sketchLibraryButton")

                    if UIImagePickerController.isSourceTypeAvailable(.camera) {
                        Button {
                            showsCamera = true
                        } label: {
                            Label("Take Photo", systemImage: "camera")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.bordered)
                        .accessibilityIdentifier("sketchCameraButton")
                    }
                }
                .padding(.horizontal)

                LabeledContent {
                    Stepper("\(Int(heightMM)) mm", value: $heightMM, in: 50...300, step: 10)
                        .accessibilityIdentifier("sketchHeight")
                } label: {
                    Text("Print height")
                }
                .padding(.horizontal)

                modelReadiness

                Button {
                    Task { await build() }
                } label: {
                    Text(building ? "Building\u{2026}" : "Build 3D Model")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .disabled(sourceImage == nil || building)
                .accessibilityIdentifier("buildSketchButton")
                .padding(.horizontal)

                Text("The shape is built on this iPhone from the drawing alone: dark ink becomes the object, blank paper is ignored. Thick, closed outlines give the best models.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal)
            }
            .padding(.vertical)
        }
        .onAppear(perform: loadFixtureIfNeeded)
        .task(id: libraryPhoto) {
            guard let item = libraryPhoto else { return }
            do {
                let data = try await item.loadTransferable(type: Data.self)
                guard !Task.isCancelled, item == libraryPhoto else { return }
                guard let data, let image = UIImage(data: data) else {
                    throw SketchImageProcessor.Failure.unreadablePhoto
                }
                setSource(image)
            } catch {
                guard !Task.isCancelled, item == libraryPhoto else { return }
                self.error = error.localizedDescription
            }
            libraryPhoto = nil
        }
        .sheet(isPresented: $showsCamera) {
            SketchCameraPicker { image in
                showsCamera = false
                guard let image else { return }
                libraryPhoto = nil
                setSource(image)
            }
        }
        .alert("Couldn't build the model", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(error ?? "")
        }
    }

    @ViewBuilder
    private var imageArea: some View {
        if let processedImage {
            VStack(spacing: 8) {
                Image(uiImage: UIImage(cgImage: processedImage))
                    .resizable()
                    .aspectRatio(1, contentMode: .fit)
                    .frame(maxHeight: 320)
                    .clipShape(RoundedRectangle(cornerRadius: 16))
                    .accessibilityIdentifier("sketchProcessedImage")
                Text("What the model sees: the ink cut out of the paper.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal)
        } else if let sourceImage {
            Image(uiImage: sourceImage)
                .resizable()
                .scaledToFit()
                .frame(maxHeight: 320)
                .clipShape(RoundedRectangle(cornerRadius: 16))
                .accessibilityIdentifier("sketchSourceImage")
                .padding(.horizontal)
        } else {
            ContentUnavailableView {
                Label("No Drawing Yet", systemImage: "pencil.and.outline")
            } description: {
                Text("Photograph or choose a picture of a drawing on plain paper.")
            }
            .accessibilityIdentifier("sketchEmpty")
        }
    }

    @ViewBuilder
    private var modelReadiness: some View {
        if onDeviceModel.state != .ready {
            VStack(spacing: 8) {
                switch onDeviceModel.state {
                case .missing:
                    Text("Building the model needs the TripoSR model: a one-time \(OnDeviceModelStore.downloadMB) MB download.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                    Button("Download Model (\(OnDeviceModelStore.downloadMB) MB)") { onDeviceModel.download() }
                        .buttonStyle(.bordered)
                        .accessibilityIdentifier("sketchDownloadModelButton")
                case .downloading(let fraction):
                    ProgressView(value: fraction)
                        .padding(.horizontal)
                case .installing:
                    ProgressView("Preparing the model\u{2026}")
                case .failed(let message):
                    Text(message).font(.footnote).foregroundStyle(.secondary)
                    Button("Try Download Again") { onDeviceModel.download() }
                        .buttonStyle(.bordered)
                case .ready:
                    EmptyView()
                }
            }
            .padding(.horizontal)
        }
    }

    private func setSource(_ image: UIImage?) {
        guard let image else { return }
        sourceImage = image
        processedImage = nil
    }

    private func loadFixtureIfNeeded() {
        guard sourceImage == nil, LaunchArguments.contains(LaunchArguments.sketchFixture),
              let base64 = ProcessInfo.processInfo.environment["UITestSketchFixture"],
              let data = Data(base64Encoded: base64) else { return }
        sourceImage = UIImage(data: data)
    }

    @MainActor
    private func build() async {
        guard let image = sourceImage else { return }
        building = true
        defer { building = false }
        do {
            let processed = try SketchImageProcessor.process(image)
            processedImage = processed
            guard onDeviceModel.state == .ready else { throw OnDeviceTripoSR.Failure.modelsMissing }
            PrintJobManager.shared.startOnDeviceSketch(processed: processed, heightMM: heightMM, name: Self.fileName())
        } catch {
            self.error = error.localizedDescription
        }
    }

    private static func fileName() -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd HH.mm.ss"
        return "Sketch \(formatter.string(from: Date()))"
    }
}

private struct SketchCameraPicker: UIViewControllerRepresentable {
    let onImage: (UIImage?) -> Void

    func makeUIViewController(context: Context) -> UIImagePickerController {
        let picker = UIImagePickerController()
        picker.sourceType = .camera
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ picker: UIImagePickerController, context: Context) {}

    func makeCoordinator() -> Coordinator { Coordinator(onImage: onImage) }

    final class Coordinator: NSObject, UIImagePickerControllerDelegate, UINavigationControllerDelegate {
        let onImage: (UIImage?) -> Void

        init(onImage: @escaping (UIImage?) -> Void) {
            self.onImage = onImage
        }

        func imagePickerController(_ picker: UIImagePickerController, didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]) {
            onImage(info[.originalImage] as? UIImage)
        }

        func imagePickerControllerDidCancel(_ picker: UIImagePickerController) {
            onImage(nil)
        }
    }
}
