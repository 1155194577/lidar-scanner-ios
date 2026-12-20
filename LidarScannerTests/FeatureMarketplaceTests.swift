import Foundation
import XCTest
@testable import LidarScanner

final class FeatureMarketplaceTests: XCTestCase {
    private var suiteName: String!
    private var defaults: UserDefaults!

    override func setUp() {
        super.setUp()
        suiteName = "FeatureMarketplaceTests-\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)!
        defaults.removePersistentDomain(forName: suiteName)
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: suiteName)
        defaults = nil
        suiteName = nil
        super.tearDown()
    }

    func testDefaultConfigurationIsMinimal() {
        let config = FeatureConfiguration(userDefaults: defaults)
        XCTAssertEqual(config.enabledModules, [.roomScan, .objectScan])
        XCTAssertEqual(config.homeTools, [.roomScan, .objectScan])
        XCTAssertEqual(config.capabilities, [])
        XCTAssertEqual(config.activePreset, .minimal)
        XCTAssertTrue(config.isEnabled(.roomScan))
        XCTAssertTrue(config.isEnabled(.objectScan))
        XCTAssertFalse(config.isEnabled(.sensorRecording))
        XCTAssertFalse(config.isEnabled(.print3D))
    }

    func testAddRemoveAndPersistModules() {
        var config = FeatureConfiguration(userDefaults: defaults)
        config.setEnabled(.sensorRecording, true)
        config.setEnabled(.marketingVideo, true)
        config.setEnabled(.roomScan, false)
        config.save(to: defaults)

        let reloaded = FeatureConfiguration(userDefaults: defaults)
        XCTAssertEqual(reloaded.enabledModules, [.objectScan, .sensorRecording, .marketingVideo])
        XCTAssertEqual(reloaded.homeTools, [.objectScan, .sensorRecording])
        XCTAssertEqual(reloaded.capabilities, [.marketingVideo])
        XCTAssertNil(reloaded.activePreset)
    }

    func testEmptySelectionPersistsWithoutRevertingToDefault() {
        var config = FeatureConfiguration(userDefaults: defaults)
        config.setEnabled(.roomScan, false)
        config.setEnabled(.objectScan, false)
        config.save(to: defaults)

        let reloaded = FeatureConfiguration(userDefaults: defaults)
        XCTAssertTrue(reloaded.enabledModules.isEmpty)
        XCTAssertTrue(reloaded.homeTools.isEmpty)
    }

    func testUnknownStoredModuleIDsAreIgnoredAndDeduplicated() {
        defaults.set(["roomScan", "removedLegacyTool", "roomScan", "cadExport"], forKey: FeatureConfiguration.defaultsKey)

        let config = FeatureConfiguration(userDefaults: defaults)
        XCTAssertEqual(config.enabledModules, [.roomScan, .cadExport])
    }

    func testMoveHomeToolsReordersOnlyHomeToolsAndPersists() {
        var config = FeatureConfiguration(enabledModules: [.roomScan, .objectScan, .sensorRecording, .print3D, .cloudShare])
        config.moveHomeTools(fromOffsets: IndexSet(integer: 2), toOffset: 0)
        config.save(to: defaults)

        let reloaded = FeatureConfiguration(userDefaults: defaults)
        XCTAssertEqual(reloaded.homeTools, [.sensorRecording, .roomScan, .objectScan])
        XCTAssertEqual(reloaded.capabilities, [.print3D, .cloudShare])
    }

    func testMoveHomeToolDownward() {
        var config = FeatureConfiguration(enabledModules: [.roomScan, .objectScan, .spaceScan])
        config.moveHomeTools(fromOffsets: IndexSet(integer: 0), toOffset: 3)
        XCTAssertEqual(config.homeTools, [.objectScan, .spaceScan, .roomScan])
    }

    func testPresetsApplyAndMatchActivePreset() {
        var config = FeatureConfiguration(userDefaults: defaults)
        for preset in FeaturePreset.allCases {
            config.apply(preset)
            XCTAssertEqual(config.enabledModules, preset.modules)
            XCTAssertEqual(config.activePreset, preset)
        }
        config.resetToDefault()
        XCTAssertEqual(config.activePreset, .minimal)
        XCTAssertEqual(config.enabledModules, [.roomScan, .objectScan])
    }

    func testSearchMatchesTitleCategoryAndKeywords() {
        XCTAssertEqual(FeatureConfiguration.search("").count, FeatureModule.allCases.count)
        XCTAssertEqual(FeatureConfiguration.search("   ").count, FeatureModule.allCases.count)

        let nerf = FeatureConfiguration.search("nerfstudio")
        XCTAssertEqual(nerf, [.trainingExport])

        let truedepth = FeatureConfiguration.search("TrueDepth bust")
        XCTAssertEqual(truedepth, [.faceScan])

        let cloud = FeatureConfiguration.search("cloudflare")
        XCTAssertEqual(cloud, [.cloudShare])

        let none = FeatureConfiguration.search("nonexistent-feature-xyz")
        XCTAssertTrue(none.isEmpty)
    }

    func testEveryHomeModuleHasAccessibilityIdentifier() {
        for module in FeatureModule.homeModules {
            XCTAssertNotNil(module.homeAccessibilityIdentifier, "\(module.rawValue) should have a home accessibility identifier")
        }
        for module in FeatureModule.capabilityModules {
            XCTAssertNil(module.homeAccessibilityIdentifier, "\(module.rawValue) should not have a home accessibility identifier")
        }
    }

    func testWebShowcaseIsDiscoverableInCreatorAndCanBeDisabled() {
        XCTAssertEqual(FeatureConfiguration.search("daylight"), [.webShowcase])
        XCTAssertEqual(FeatureModule.webShowcase.category, .exportAndSharing)
        var config = FeatureConfiguration(userDefaults: defaults)
        XCTAssertFalse(config.isEnabled(.webShowcase))
        config.apply(.creator)
        XCTAssertTrue(config.capabilities.contains(.webShowcase))
        config.setEnabled(.webShowcase, false)
        config.save(to: defaults)
        XCTAssertFalse(FeatureConfiguration(userDefaults: defaults).isEnabled(.webShowcase))
    }
}
