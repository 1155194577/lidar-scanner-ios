import SwiftUI

struct HomeView: View {
    @EnvironmentObject private var store: ScanStore
    @EnvironmentObject private var featureStore: FeatureStore
    @State private var activeMode: ScanKind?
    @State private var showsObjectDistance = false
    @State private var showsSettings = false
    @State private var marketplaceTab: FeatureMarketplaceView.Tab?

    var body: some View {
        GeometryReader { geometry in
            home(compact: geometry.size.height < 700)
        }
    }

    private func home(compact: Bool) -> some View {
        NavigationStack {
            List {
                Section("Library") {
                    NavigationLink {
                        ScansListView()
                    } label: {
                        LabeledContent {
                            Text("\(store.scans.count)")
                                .accessibilityIdentifier("scanCount")
                        } label: {
                            Label("My Scans", systemImage: "square.stack.3d.up")
                        }
                    }
                    .accessibilityIdentifier("myScansLink")
                }

                Section {
                    if featureStore.homeTools.isEmpty {
                        VStack(alignment: .leading, spacing: 8) {
                            Text("No tools added yet")
                                .font(.headline)
                            Text("Open the Feature Marketplace to pick the scanning, printing, or sensor tools you need.")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                            Button("Browse Feature Marketplace") {
                                marketplaceTab = .browse
                            }
                            .buttonStyle(.borderedProminent)
                            .padding(.top, 4)
                            .accessibilityIdentifier("emptyHomeMarketplaceButton")
                        }
                        .padding(.vertical, 6)
                    } else {
                        ForEach(featureStore.homeTools) { module in
                            ModeRow(
                                systemImage: module.systemImage,
                                title: module.title,
                                subtitle: module.subtitle,
                                identifier: module.homeAccessibilityIdentifier ?? "feature-\(module.rawValue)",
                                compact: compact
                            ) {
                                launch(module)
                            }
                        }
                    }
                } header: {
                    HStack {
                        Text("Tools")
                        Spacer()
                        Button("Customize") {
                            marketplaceTab = .myUI
                        }
                        .font(.subheadline)
                        .textCase(nil)
                        .accessibilityIdentifier("customizeToolsButton")
                    }
                } footer: {
                    if !DeviceSupport.hasLiDAR {
                        Text("This device has no LiDAR sensor. Scanning needs an iPhone or iPad Pro with LiDAR.")
                            .accessibilityIdentifier("noLidarFooter")
                    }
                }

                Section {
                    Button {
                        marketplaceTab = .browse
                    } label: {
                        HStack(spacing: 16) {
                            Image(systemName: "square.grid.2x2")
                                .font(.title2)
                                .foregroundStyle(.tint)
                                .frame(width: 44)
                            VStack(alignment: .leading, spacing: 3) {
                                Text("Feature Marketplace")
                                    .font(.headline)
                                    .foregroundStyle(.primary)
                                Text("Add, remove, or reorder tools (\(featureStore.enabledModules.count) of \(FeatureModule.allCases.count) enabled)")
                                    .font(.subheadline)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            Image(systemName: "chevron.right")
                                .foregroundStyle(.tertiary)
                        }
                        .padding(.vertical, compact ? 2 : 4)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("featureMarketplaceButton")
                }
            }
            .navigationTitle("LiDAR Scanner")
            .navigationBarTitleDisplayMode(compact ? .inline : .large)
            .toolbar {
                ToolbarItemGroup(placement: .primaryAction) {
                    Button {
                        marketplaceTab = .browse
                    } label: {
                        Label("Marketplace", systemImage: "square.grid.2x2")
                    }
                    .accessibilityIdentifier("marketplaceToolbarButton")

                    Button {
                        showsSettings = true
                    } label: {
                        Label("Settings", systemImage: "gearshape")
                    }
                    .accessibilityIdentifier("settingsButton")
                }
            }
        }
        .printJobBanner(visible: activeMode == nil && !showsObjectDistance && !showsSettings && marketplaceTab == nil)
        .sheet(isPresented: $showsSettings) { SettingsView().printJobBanner() }
        .sheet(item: $marketplaceTab) { tab in
            FeatureMarketplaceView(initialTab: tab)
                .printJobBanner()
        }
        .fullScreenCover(item: $activeMode, onDismiss: store.reload) { kind in
            ScanModeView(kind: kind)
                .printJobBanner()
        }
        .fullScreenCover(isPresented: $showsObjectDistance) {
            Group {
                if DeviceSupport.objectDistance {
                    ObjectDistanceView()
                } else {
                    UnsupportedView(feature: "Object Distance", requirement: "an iPhone or iPad with a LiDAR sensor")
                }
            }
            .printJobBanner()
        }
    }

    private func launch(_ module: FeatureModule) {
        switch module {
        case .roomScan: activeMode = .room
        case .objectScan: activeMode = .object
        case .photoPrint: activeMode = .photo
        case .faceScan: activeMode = .face
        case .spaceScan: activeMode = .space
        case .sketchTo3D: activeMode = .sketch
        case .sensorRecording: activeMode = .record
        case .objectDistance: showsObjectDistance = true
        case .print3D, .offlinePhotoPrint, .marketingVideo, .cadExport, .trainingExport, .cloudShare, .webShowcase:
            break
        }
    }
}

private struct ScanModeView: View {
    @EnvironmentObject private var store: ScanStore
    let kind: ScanKind

    var body: some View {
        switch kind {
        case .room:
            if DeviceSupport.roomScan {
                RoomScanView()
            } else {
                UnsupportedView(feature: "Room Scan", requirement: "an iPhone or iPad with a LiDAR sensor")
            }
        case .object:
            ObjectScanEntryView()
        case .photo:
            if DeviceSupport.photoPrint {
                PhotoPrintView()
            } else {
                UnsupportedView(feature: "Photo Print", requirement: "an iPhone or iPad with a LiDAR sensor")
            }
        case .face:
            if DeviceSupport.faceScan {
                FaceScanView()
            } else {
                UnsupportedView(feature: "Face Scan", requirement: "an iPhone or iPad with Face ID (TrueDepth camera)")
            }
        case .sketch:
            SketchView()
        case .record:
            if DeviceSupport.sensorRecording {
                SensorRecordView(store: store)
            } else {
                UnsupportedView(feature: "Sensor Recording",
                                requirement: "an iPhone or iPad with a LiDAR sensor")
            }
        case .space:
            if DeviceSupport.spaceScan {
                SpaceScanView()
            } else {
                UnsupportedView(feature: "Space Scan",
                                requirement: "an iPhone Pro or iPad Pro with a LiDAR sensor, running iOS 18 or later")
            }
        case .splat:
            EmptyView()
        }
    }
}

extension ScanKind: Identifiable {
    var id: String { rawValue }
}

private struct ModeRow: View {
    let systemImage: String
    let title: String
    let subtitle: String
    let identifier: String
    let compact: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 16) {
                Image(systemName: systemImage)
                    .font(.title)
                    .foregroundStyle(.tint)
                    .frame(width: 44)
                VStack(alignment: .leading, spacing: 4) {
                    Text(title).font(.headline).foregroundStyle(.primary)
                    Text(subtitle).font(.subheadline).foregroundStyle(.secondary)
                        .lineLimit(compact ? 2 : nil)
                }
                Spacer()
                Image(systemName: "chevron.right").foregroundStyle(.tertiary)
            }
            .padding(.vertical, compact ? 2 : 6)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier(identifier)
    }
}

struct UnsupportedView: View {
    @Environment(\.dismiss) private var dismiss
    let feature: String
    let requirement: String

    var body: some View {
        NavigationStack {
            ContentUnavailableView {
                Label("\(feature) Unavailable", systemImage: "sensor.tag.radiowaves.forward")
            } description: {
                Text("\(feature) needs \(requirement). Open the app on an iPhone Pro to scan.")
            }
            .accessibilityIdentifier("unsupportedView")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close") { dismiss() }
                        .accessibilityIdentifier("closeButton")
                }
            }
        }
    }
}
