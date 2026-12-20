import SwiftUI

@main
struct LidarScannerApp: App {
    @UIApplicationDelegateAdaptor(PrintAppDelegate.self) private var appDelegate
    @StateObject private var store: ScanStore
    @StateObject private var featureStore: FeatureStore
    @StateObject private var printJobs = PrintJobManager.shared
    @Environment(\.scenePhase) private var scenePhase

    init() {
        let store = ScanStore()
        let featureStore = FeatureStore()
        RecordingArchive.reconcileAbandonedWork(in: store.directory)
        LaunchArguments.apply(to: store, featureStore: featureStore)
        _store = StateObject(wrappedValue: store)
        _featureStore = StateObject(wrappedValue: featureStore)
    }

    var body: some Scene {
        WindowGroup {
            HomeView()
                .environmentObject(store)
                .environmentObject(featureStore)
                .environmentObject(printJobs)
                .onChange(of: scenePhase, initial: true) { _, phase in printJobs.sceneChanged(phase) }
        }
    }
}
