import Foundation

/// Launch arguments used by the UI tests to put the app in a known state.
enum LaunchArguments {
    static let resetScans = "-UITestResetScans"
    static let seedSampleScans = "-UITestSeedSampleScans"
    static let forceUnsupported = "-UITestForceUnsupported"
    static let fakePhotoCapture = "-UITestFakePhotoCapture"
    static let fakeFaceCapture = "-UITestFakeFaceCapture"
    /// With turn-your-head capture on, the fake head stays facing front after the first view, so only Print Now finishes.
    static let fakeFaceNoTurn = "-UITestFakeFaceNoTurn"
    /// Object Scan skips capture and reconstruction and "builds" the base64 USDZ in `UITestObjectModelFixture`; a rescan builds `UITestObjectRescanFixture`.
    static let fakeObjectCapture = "-UITestFakeObjectCapture"
    static let fakeObjectSurfacePreview = "-UITestFakeObjectSurfacePreview"
    /// Sketch to 3D loads the base64 PNG in `UITestSketchFixture` as the chosen drawing.
    static let sketchFixture = "-UITestSketchFixture"
    /// Sensor Recording is offered even where the simulator has no LiDAR; the recording screen
    /// itself still needs real sensors, so tests only exercise the row and the unsupported screen.
    static let fakeSensorRecording = "-UITestFakeSensorRecord"
    /// Pass as `-UITestFakePitch <degrees>`; launch arguments in this form land in UserDefaults.
    static let fakePitchKey = "UITestFakePitch"
    /// Reset enabled features to the default Minimal preset for Marketplace UI tests.
    static let resetFeatures = "-UITestResetFeatures"
    /// Enable every feature module (also used automatically when `-UITestResetScans` is passed unless `-UITestPreserveFeatures` is set).
    static let enableAllFeatures = "-UITestEnableAllFeatures"
    /// Keep persisted feature selections across launches even when `-UITestResetScans` is present.
    static let preserveFeatures = "-UITestPreserveFeatures"

    static func contains(_ argument: String) -> Bool {
        ProcessInfo.processInfo.arguments.contains(argument)
    }

    @MainActor
    static func apply(to store: ScanStore, featureStore: FeatureStore? = nil) {
        if contains(resetScans) {
            store.deleteAll()
        }
        if contains(seedSampleScans) {
            let fixture = ProcessInfo.processInfo.environment["UITestUSDZFixture"]
                .flatMap { Data(base64Encoded: $0) }
            store.seedSamples(contents: fixture)
        }
        if let featureStore {
            if contains(resetFeatures) {
                featureStore.apply(.minimal)
            } else if contains(enableAllFeatures) || (contains(resetScans) && !contains(preserveFeatures)) {
                featureStore.apply(.allTools)
            }
        }
    }
}
