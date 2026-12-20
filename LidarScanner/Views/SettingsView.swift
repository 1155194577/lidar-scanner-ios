import SwiftUI

struct SettingsView: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var featureStore: FeatureStore
    @AppStorage(PrintService.baseURLKey) private var printBaseURL = PrintService.defaultBaseURL
    @AppStorage(FaceScanModel.turnHeadKey) private var faceTurnHead = false
    @AppStorage(PrintService.optimiseKey) private var optimise = false
    @AppStorage(OnDeviceTripoSR.enabledKey) private var onDevicePrint = false
    @ObservedObject private var onDeviceModel = OnDeviceModelStore.shared
    @State private var printToken = KeychainStore.read(PrintService.tokenKey) ?? ""
    @AppStorage(ScanShareService.baseURLKey) private var shareBaseURL = ScanShareService.defaultBaseURL
    @AppStorage(CloudflareStorageService.baseURLKey) private var storageBaseURL = CloudflareStorageService.defaultBaseURL
    @State private var showsMarketplace = false

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Button {
                        showsMarketplace = true
                    } label: {
                        LabeledContent {
                            Text("\(featureStore.enabledModules.count) enabled")
                                .foregroundStyle(.secondary)
                        } label: {
                            Label("Feature Marketplace", systemImage: "square.grid.2x2")
                        }
                    }
                    .accessibilityIdentifier("settingsMarketplaceButton")
                } footer: {
                    Text("Enable or disable optional scanning, printing, sensor, and export features. Only settings for enabled modules are shown below.")
                }
                if featureStore.isEnabled(.print3D) || featureStore.isEnabled(.photoPrint) || featureStore.isEnabled(.faceScan) {
                    Section {
                        TextField("Print server URL", text: $printBaseURL)
                            .keyboardType(.URL)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .accessibilityIdentifier("printBaseURLField")
                        Button("Reset to Default") { printBaseURL = PrintService.defaultBaseURL }
                            .disabled(printBaseURL == PrintService.defaultBaseURL)
                        SecureField("Print token", text: $printToken)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .accessibilityIdentifier("printTokenField")
                            .onChange(of: printToken) { _, token in
                                KeychainStore.write(token.trimmingCharacters(in: .whitespacesAndNewlines), account: PrintService.tokenKey)
                            }
                    } header: {
                        Text("Print Server")
                    } footer: {
                        Text("Print uploads the scan to \(endpointPreview). You can save the returned STL in My Scans or share it with a slicer app. The token is sent as a Bearer token and kept in the Keychain.")
                    }
                    Section {
                        Toggle("Save print material", isOn: $optimise)
                            .accessibilityIdentifier("printOptimiseToggle")
                    } header: {
                        Text("Print Options")
                    } footer: {
                        Text("Ask a compatible print server to remove material from object scans and Photo Prints. Check strength before using an optimised part under load.")
                    }
                }
                if featureStore.isEnabled(.offlinePhotoPrint) || featureStore.isEnabled(.sketchTo3D) || onDeviceModel.state != .missing {
                    Section {
                        if featureStore.isEnabled(.offlinePhotoPrint) {
                            Toggle("Build photo prints on this iPhone", isOn: $onDevicePrint)
                                .accessibilityIdentifier("onDevicePrintToggle")
                        }
                        onDeviceModelRow
                    } header: {
                        Text(featureStore.isEnabled(.offlinePhotoPrint) ? "Offline Photo Print" : "On-Device 3D Model")
                    } footer: {
                        Text("Runs the TripoSR model on the iPhone with no internet: a one-time \(OnDeviceModelStore.downloadMB) MB download. It sizes the print from your height measurement only; the print server also fits it to the LiDAR depth and repairs the mesh.")
                    }
                }
                if featureStore.isEnabled(.faceScan) {
                    Section {
                        Toggle("Turn-your-head capture", isOn: $faceTurnHead)
                            .accessibilityIdentifier("faceTurnHeadToggle")
                    } header: {
                        Text("Face Scan")
                    } footer: {
                        Text("Face Scan also captures your head turned left and right, so the print server only has to guess the back of the head. Needs a print server with multi-view face support.")
                    }
                }
                if featureStore.isEnabled(.cloudShare) {
                    Section {
                        TextField("Share server URL", text: $shareBaseURL)
                            .keyboardType(.URL)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                        Button("Reset Share Server to Default") { shareBaseURL = ScanShareService.defaultBaseURL }
                            .disabled(shareBaseURL == ScanShareService.defaultBaseURL)
                        if let account = ScanShareService.tokenAccount(for: shareBaseURL) {
                            ShareTokenField(account: account).id(account)
                        }
                    } header: {
                        Text("Online Sharing")
                    } footer: {
                        Text("Share Online uploads your model to this server. Anyone with the viewer link can view and download the model. The upload token is kept in the Keychain.")
                    }
                    Section {
                        TextField("Storage server URL", text: $storageBaseURL)
                            .keyboardType(.URL)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                        Button("Reset Storage Server to Default") { storageBaseURL = CloudflareStorageService.defaultBaseURL }
                            .disabled(storageBaseURL == CloudflareStorageService.defaultBaseURL)
                        if let account = CloudflareStorageService.tokenAccount(for: storageBaseURL) {
                            ShareTokenField(account: account).id(account)
                        }
                    } header: {
                        Text("Cloudflare Storage")
                    } footer: {
                        Text("Upload to Cloudflare sends scans and recordings to your private storage bucket. Download links are signed and expire after 7 days. The upload token is kept in the Keychain.")
                    }
                }
            }
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                        .accessibilityIdentifier("settingsDoneButton")
                }
            }
            .sheet(isPresented: $showsMarketplace) {
                FeatureMarketplaceView()
            }
        }
    }

    @ViewBuilder private var onDeviceModelRow: some View {
        switch onDeviceModel.state {
        case .missing:
            Button("Download Model (\(OnDeviceModelStore.downloadMB) MB)") { onDeviceModel.download() }
                .accessibilityIdentifier("downloadOnDeviceModel")
        case .downloading(let fraction):
            HStack {
                ProgressView(value: fraction)
                Button("Cancel") { onDeviceModel.cancel() }
            }
        case .installing:
            HStack { ProgressView(); Text("Preparing the model") }
        case .ready:
            Button("Delete Model", role: .destructive) { onDeviceModel.delete() }
        case .failed(let message):
            Text(message).foregroundStyle(.red)
            Button("Try Again") { onDeviceModel.download() }
        }
    }

    private var endpointPreview: String {
        (try? PrintService(baseURL: printBaseURL).endpoint.absoluteString) ?? "<server>/print"
    }
}

private struct ShareTokenField: View {
    let account: String
    @State private var token: String

    init(account: String) {
        self.account = account
        _token = State(initialValue: KeychainStore.read(account) ?? "")
    }

    var body: some View {
        SecureField("Upload token", text: Binding(get: { token }, set: { value in
            token = value
            KeychainStore.write(value.trimmingCharacters(in: .whitespacesAndNewlines), account: account)
        }))
        .textInputAutocapitalization(.never)
        .autocorrectionDisabled()
    }
}
