import SwiftUI

struct FeatureMarketplaceView: View {
    enum Tab: String, CaseIterable, Identifiable {
        case browse = "Browse"
        case myUI = "My UI"

        var id: String { rawValue }
    }

    @EnvironmentObject private var featureStore: FeatureStore
    @Environment(\.dismiss) private var dismiss
    @State private var selectedTab: Tab
    @State private var searchText = ""

    init(initialTab: Tab = .browse) {
        _selectedTab = State(initialValue: initialTab)
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                Picker("Marketplace Section", selection: $selectedTab) {
                    Text("Browse")
                        .tag(Tab.browse)
                    Text("My UI (\(featureStore.enabledModules.count))")
                        .tag(Tab.myUI)
                }
                .pickerStyle(.segmented)
                .padding(.horizontal)
                .padding(.vertical, 8)
                .accessibilityIdentifier("marketplaceTabPicker")

                switch selectedTab {
                case .browse:
                    browseList
                case .myUI:
                    myUIList
                }
            }
            .navigationTitle("Feature Marketplace")
            .navigationBarTitleDisplayMode(.inline)
            .searchable(text: $searchText, placement: .navigationBarDrawer(displayMode: .always), prompt: "Search tools and features")
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                        .accessibilityIdentifier("marketplaceDoneButton")
                }
            }
        }
    }

    private var browseList: some View {
        let filtered = FeatureConfiguration.search(searchText)
        return List {
            if searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                Section {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 12) {
                            ForEach(FeaturePreset.allCases) { preset in
                                presetCard(preset)
                            }
                        }
                        .padding(.vertical, 4)
                    }
                    .listRowInsets(EdgeInsets(top: 6, leading: 16, bottom: 6, trailing: 16))
                    .listRowBackground(Color.clear)
                } header: {
                    Text("Starter Presets")
                } footer: {
                    Text("Pick a preset to set up your UI in one tap, or add and remove individual tools below.")
                }
            }

            if filtered.isEmpty {
                ContentUnavailableView.search(text: searchText)
            } else {
                ForEach(FeatureCategory.allCases) { category in
                    let modules = filtered.filter { $0.category == category }
                    if !modules.isEmpty {
                        Section {
                            ForEach(modules) { module in
                                catalogRow(module)
                            }
                        } header: {
                            Label(category.title, systemImage: category.systemImage)
                        }
                    }
                }
            }
        }
        .listStyle(.insetGrouped)
    }

    private var myUIList: some View {
        List {
            Section {
                if featureStore.homeTools.isEmpty {
                    Text("No Home screen tools enabled. Switch to Browse to add the tools you want.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .accessibilityIdentifier("emptyHomeToolsMessage")
                } else {
                    ForEach(featureStore.homeTools) { module in
                        HStack(spacing: 12) {
                            moduleIcon(module, size: 32)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(module.title)
                                    .font(.headline)
                                Text(module.category.title)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .accessibilityIdentifier("myUIHomeRow-\(module.rawValue)")
                    }
                    .onMove { source, destination in
                        featureStore.moveHomeTools(fromOffsets: source, toOffset: destination)
                    }
                    .onDelete { offsets in
                        let current = featureStore.homeTools
                        for index in offsets where current.indices.contains(index) {
                            featureStore.setEnabled(current[index], false)
                        }
                    }
                }
            } header: {
                Text("Home Screen Tools")
            } footer: {
                Text("Drag to reorder how tools appear on your Home screen, or tap the minus button to remove them.")
            }

            Section {
                if featureStore.capabilities.isEmpty {
                    Text("No Library or Settings add-ons enabled.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(featureStore.capabilities) { module in
                        HStack(spacing: 12) {
                            moduleIcon(module, size: 32)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(module.title)
                                    .font(.headline)
                                Text(module.subtitle)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(2)
                            }
                        }
                        .accessibilityIdentifier("myUICapabilityRow-\(module.rawValue)")
                    }
                    .onDelete { offsets in
                        let current = featureStore.capabilities
                        for index in offsets where current.indices.contains(index) {
                            featureStore.setEnabled(current[index], false)
                        }
                    }
                }
            } header: {
                Text("Library & Settings Tools")
            }

            Section {
                Button(role: .destructive) {
                    featureStore.resetToDefault()
                } label: {
                    Label("Reset to Minimal", systemImage: "arrow.counterclockwise")
                }
                .accessibilityIdentifier("marketplaceResetButton")
            }
        }
        .listStyle(.insetGrouped)
        .environment(\.editMode, .constant(.active))
    }

    private func presetCard(_ preset: FeaturePreset) -> some View {
        let isActive = featureStore.activePreset == preset
        return Button {
            featureStore.apply(preset)
        } label: {
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Image(systemName: preset.systemImage)
                        .font(.headline)
                        .foregroundStyle(isActive ? Color.accentColor : Color.secondary)
                    Spacer()
                    if isActive {
                        Image(systemName: "checkmark.circle.fill")
                            .foregroundStyle(Color.accentColor)
                    } else {
                        Text("\(preset.modules.count)")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                    }
                }
                Text(preset.title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.primary)
                Text(preset.subtitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
            }
            .padding(12)
            .frame(width: 156, alignment: .leading)
            .background(Color(.secondarySystemGroupedBackground))
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .stroke(isActive ? Color.accentColor : Color(.separator).opacity(0.3), lineWidth: isActive ? 2 : 1)
            )
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("preset-\(preset.rawValue)")
    }

    private func catalogRow(_ module: FeatureModule) -> some View {
        let enabled = featureStore.isEnabled(module)
        return HStack(alignment: .top, spacing: 12) {
            moduleIcon(module, size: 38)
                .padding(.top, 2)

            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text(module.title)
                        .font(.headline)
                    Text(module.placement.badgeTitle)
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Color(.tertiarySystemFill))
                        .clipShape(Capsule())
                }
                Text(module.subtitle)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }

            Spacer(minLength: 8)

            Button {
                featureStore.toggle(module)
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: enabled ? "checkmark" : "plus")
                        .font(.caption.weight(.bold))
                    Text(enabled ? "Added" : "Add")
                        .font(.subheadline.weight(.semibold))
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .foregroundStyle(enabled ? Color.accentColor : Color.white)
                .background(enabled ? Color.accentColor.opacity(0.14) : Color.accentColor)
                .clipShape(Capsule())
            }
            .buttonStyle(.borderless)
            .accessibilityLabel(enabled ? "Remove \(module.title)" : "Add \(module.title)")
            .accessibilityIdentifier("marketplaceToggle-\(module.rawValue)")
        }
        .padding(.vertical, 4)
    }

    private func moduleIcon(_ module: FeatureModule, size: CGFloat) -> some View {
        Image(systemName: module.systemImage)
            .font(.system(size: size * 0.48, weight: .semibold))
            .foregroundStyle(Color.accentColor)
            .frame(width: size, height: size)
            .background(Color.accentColor.opacity(0.12))
            .clipShape(RoundedRectangle(cornerRadius: size * 0.24, style: .continuous))
    }
}
