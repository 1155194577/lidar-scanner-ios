import Combine
import Foundation

@MainActor
final class FeatureStore: ObservableObject {
    @Published private(set) var configuration: FeatureConfiguration

    private let userDefaults: UserDefaults

    init(userDefaults: UserDefaults = .standard) {
        self.userDefaults = userDefaults
        self.configuration = FeatureConfiguration(userDefaults: userDefaults)
    }

    var enabledModules: [FeatureModule] { configuration.enabledModules }
    var homeTools: [FeatureModule] { configuration.homeTools }
    var capabilities: [FeatureModule] { configuration.capabilities }
    var activePreset: FeaturePreset? { configuration.activePreset }

    func isEnabled(_ module: FeatureModule) -> Bool {
        configuration.isEnabled(module)
    }

    func setEnabled(_ module: FeatureModule, _ enabled: Bool) {
        configuration.setEnabled(module, enabled)
        configuration.save(to: userDefaults)
    }

    func toggle(_ module: FeatureModule) {
        configuration.toggle(module)
        configuration.save(to: userDefaults)
    }

    func moveHomeTools(fromOffsets source: IndexSet, toOffset destination: Int) {
        configuration.moveHomeTools(fromOffsets: source, toOffset: destination)
        configuration.save(to: userDefaults)
    }

    func apply(_ preset: FeaturePreset) {
        configuration.apply(preset)
        configuration.save(to: userDefaults)
    }

    func resetToDefault() {
        configuration.resetToDefault()
        configuration.save(to: userDefaults)
    }
}
