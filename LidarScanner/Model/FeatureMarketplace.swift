import Foundation

enum FeatureCategory: String, CaseIterable, Identifiable, Codable, Hashable {
    case scanning
    case printing
    case sensors
    case exportAndSharing

    var id: String { rawValue }

    var title: String {
        switch self {
        case .scanning: return "3D Scanning"
        case .printing: return "3D Printing & Creation"
        case .sensors: return "Sensors & Measurement"
        case .exportAndSharing: return "Export & Sharing"
        }
    }

    var systemImage: String {
        switch self {
        case .scanning: return "viewfinder.rectangular"
        case .printing: return "printer"
        case .sensors: return "sensor.tag.radiowaves.forward"
        case .exportAndSharing: return "square.and.arrow.up"
        }
    }

    var modules: [FeatureModule] {
        FeatureModule.allCases.filter { $0.category == self }
    }
}

enum FeaturePlacement: String, Codable, Hashable {
    case homeTool
    case capability

    var badgeTitle: String {
        switch self {
        case .homeTool: return "Home Screen"
        case .capability: return "Library & Settings"
        }
    }
}

enum FeatureModule: String, CaseIterable, Identifiable, Codable, Hashable {
    case roomScan
    case objectScan
    case photoPrint
    case faceScan
    case spaceScan
    case sketchTo3D
    case sensorRecording
    case objectDistance
    case print3D
    case offlinePhotoPrint
    case marketingVideo
    case cadExport
    case trainingExport
    case cloudShare
    case webShowcase

    var id: String { rawValue }

    var title: String {
        switch self {
        case .roomScan: return "Room Scan"
        case .objectScan: return "Object Scan"
        case .photoPrint: return "Photo Print"
        case .faceScan: return "Face Scan"
        case .spaceScan: return "Space Scan"
        case .sketchTo3D: return "Sketch to 3D"
        case .sensorRecording: return "Sensor Recording"
        case .objectDistance: return "Object Distance"
        case .print3D: return "3D Print"
        case .offlinePhotoPrint: return "Offline Photo Print"
        case .marketingVideo: return "Marketing Video"
        case .cadExport: return "CAD Export"
        case .trainingExport: return "Training Export"
        case .cloudShare: return "Cloud Share"
        case .webShowcase: return "3D Web Showcase"
        }
    }

    var subtitle: String {
        switch self {
        case .roomScan:
            return "Walls, doors, windows and furniture as a 3D floor model (RoomPlan)."
        case .objectScan:
            return "A textured, photoreal 3D model of an object you walk around (Object Capture)."
        case .photoPrint:
            return "One photo plus the object's LiDAR-measured height, turned into a printable STL."
        case .faceScan:
            return "Your face from the front TrueDepth camera, made into a printable bust STL."
        case .spaceScan:
            return "Walk slowly around a room or area and rebuild it as a textured 3D model you can view, share and print from."
        case .sketchTo3D:
            return "Photograph a drawing on paper and the ink becomes a printable 3D model. No LiDAR needed."
        case .sensorRecording:
            return "Record full-resolution frames with timestamps, GPS, camera pose, IMU and LiDAR depth, saved as one bundle."
        case .objectDistance:
            return "See live LiDAR depth and measure the distance to people, cats and dogs."
        case .print3D:
            return "Send scans to a 3D print server to generate printable STLs and G-code."
        case .offlinePhotoPrint:
            return "Run the on-device TripoSR model for Photo Prints without an internet connection."
        case .marketingVideo:
            return "Render fly-around showcase videos with text overlays from your 3D scans."
        case .webShowcase:
            return "Share room and space scans as offline websites with a scroll tour, lighting controls, and a 3D explorer."
        case .cadExport:
            return "Export measured CAD bundles and floor drawings from room scans and recordings."
        case .trainingExport:
            return "Export Nerfstudio datasets, House-Capture sessions, and PLY/XYZ/E57 point clouds."
        case .cloudShare:
            return "Share interactive 3D web links and upload scans to Cloudflare storage."
        }
    }

    var systemImage: String {
        switch self {
        case .roomScan: return "house"
        case .objectScan: return "cube"
        case .photoPrint: return "camera.viewfinder"
        case .faceScan: return "face.smiling"
        case .spaceScan: return "arkit"
        case .sketchTo3D: return "pencil.and.outline"
        case .sensorRecording: return "video"
        case .objectDistance: return "viewfinder"
        case .print3D: return "printer"
        case .offlinePhotoPrint: return "cpu"
        case .marketingVideo: return "film"
        case .cadExport: return "cube.transparent"
        case .trainingExport: return "square.and.arrow.down.on.square"
        case .cloudShare: return "icloud.and.arrow.up"
        case .webShowcase: return "globe"
        }
    }

    var category: FeatureCategory {
        switch self {
        case .roomScan, .objectScan, .spaceScan:
            return .scanning
        case .photoPrint, .faceScan, .sketchTo3D, .print3D, .offlinePhotoPrint:
            return .printing
        case .sensorRecording, .objectDistance:
            return .sensors
        case .marketingVideo, .cadExport, .trainingExport, .cloudShare, .webShowcase:
            return .exportAndSharing
        }
    }

    var placement: FeaturePlacement {
        switch self {
        case .roomScan, .objectScan, .photoPrint, .faceScan, .spaceScan, .sketchTo3D, .sensorRecording, .objectDistance:
            return .homeTool
        case .print3D, .offlinePhotoPrint, .marketingVideo, .cadExport, .trainingExport, .cloudShare, .webShowcase:
            return .capability
        }
    }

    var homeAccessibilityIdentifier: String? {
        switch self {
        case .roomScan: return "roomScanButton"
        case .objectScan: return "objectScanButton"
        case .photoPrint: return "photoPrintButton"
        case .faceScan: return "faceScanButton"
        case .spaceScan: return "spaceScanButton"
        case .sketchTo3D: return "sketchButton"
        case .sensorRecording: return "sensorRecordButton"
        case .objectDistance: return "objectDistanceButton"
        case .print3D, .offlinePhotoPrint, .marketingVideo, .cadExport, .trainingExport, .cloudShare, .webShowcase:
            return nil
        }
    }

    var keywords: [String] {
        switch self {
        case .roomScan: return ["roomplan", "floor", "walls", "furniture", "indoor", "lidar"]
        case .objectScan: return ["photogrammetry", "object capture", "mesh", "3d model", "usdz"]
        case .photoPrint: return ["stl", "height", "single photo", "3d print", "triposr"]
        case .faceScan: return ["truedepth", "bust", "selfie", "head", "stl", "3d print"]
        case .spaceScan: return ["arkit", "textured", "area", "walk", "mesh", "room"]
        case .sketchTo3D: return ["drawing", "paper", "ink", "extrude", "stl", "no lidar"]
        case .sensorRecording: return ["gps", "imu", "barometer", "compass", "depth", "bundle", "zip"]
        case .objectDistance: return ["measure", "depth", "people", "cats", "dogs", "live"]
        case .print3D: return ["printer", "stl", "gcode", "slicer", "server", "material"]
        case .offlinePhotoPrint: return ["triposr", "coreml", "local", "on-device", "model"]
        case .marketingVideo: return ["video", "film", "showcase", "fly-around", "overlay", "mp4"]
        case .cadExport: return ["cad", "dxf", "measurements", "architecture", "drawings"]
        case .trainingExport: return ["nerfstudio", "colmap", "point cloud", "ply", "xyz", "e57", "house-capture", "research"]
        case .cloudShare: return ["cloudflare", "upload", "web link", "share online", "r2", "storage"]
        case .webShowcase: return ["html", "glb", "offline", "daylight", "blackout", "web tour"]
        }
    }

    static var homeModules: [FeatureModule] {
        allCases.filter { $0.placement == .homeTool }
    }

    static var capabilityModules: [FeatureModule] {
        allCases.filter { $0.placement == .capability }
    }
}

enum FeaturePreset: String, CaseIterable, Identifiable, Codable, Hashable {
    case minimal
    case printing3D
    case research
    case creator
    case allTools

    var id: String { rawValue }

    var title: String {
        switch self {
        case .minimal: return "Minimal"
        case .printing3D: return "3D Printing"
        case .research: return "Research"
        case .creator: return "Creator"
        case .allTools: return "All Tools"
        }
    }

    var subtitle: String {
        switch self {
        case .minimal: return "Core Room & Object scanning only"
        case .printing3D: return "Scanning, photo/face/sketch & 3D print tools"
        case .research: return "Sensors, distance, CAD & training exports"
        case .creator: return "3D spaces, web showcases, marketing video & cloud sharing"
        case .allTools: return "Every feature enabled"
        }
    }

    var systemImage: String {
        switch self {
        case .minimal: return "sparkles"
        case .printing3D: return "printer.filled.and.paper"
        case .research: return "waveform.path.ecg"
        case .creator: return "film.stack"
        case .allTools: return "square.grid.2x2.fill"
        }
    }

    var modules: [FeatureModule] {
        switch self {
        case .minimal:
            return [.roomScan, .objectScan]
        case .printing3D:
            return [.roomScan, .objectScan, .photoPrint, .faceScan, .sketchTo3D, .print3D, .offlinePhotoPrint]
        case .research:
            return [.roomScan, .spaceScan, .sensorRecording, .objectDistance, .cadExport, .trainingExport]
        case .creator:
            return [.roomScan, .objectScan, .spaceScan, .marketingVideo, .cloudShare, .webShowcase]
        case .allTools:
            return FeatureModule.allCases
        }
    }
}

struct FeatureConfiguration: Equatable {
    static let defaultsKey = "enabledFeatureModules"
    static let defaultModules: [FeatureModule] = FeaturePreset.minimal.modules

    private(set) var enabledModules: [FeatureModule]

    init(enabledModules: [FeatureModule] = FeatureConfiguration.defaultModules) {
        self.enabledModules = Self.deduplicated(enabledModules)
    }

    init(userDefaults: UserDefaults) {
        if userDefaults.object(forKey: Self.defaultsKey) == nil {
            self.enabledModules = Self.defaultModules
        } else if let rawValues = userDefaults.stringArray(forKey: Self.defaultsKey) {
            let parsed = rawValues.compactMap(FeatureModule.init(rawValue:))
            self.enabledModules = Self.deduplicated(parsed)
        } else {
            self.enabledModules = Self.defaultModules
        }
    }

    var homeTools: [FeatureModule] {
        enabledModules.filter { $0.placement == .homeTool }
    }

    var capabilities: [FeatureModule] {
        enabledModules.filter { $0.placement == .capability }
    }

    var activePreset: FeaturePreset? {
        let current = Set(enabledModules)
        return FeaturePreset.allCases.first { Set($0.modules) == current }
    }

    func isEnabled(_ module: FeatureModule) -> Bool {
        enabledModules.contains(module)
    }

    mutating func setEnabled(_ module: FeatureModule, _ enabled: Bool) {
        if enabled {
            if !enabledModules.contains(module) {
                enabledModules.append(module)
            }
        } else {
            enabledModules.removeAll { $0 == module }
        }
    }

    mutating func toggle(_ module: FeatureModule) {
        setEnabled(module, !isEnabled(module))
    }

    mutating func moveHomeTools(fromOffsets source: IndexSet, toOffset destination: Int) {
        var reordered = homeTools
        Self.moveElements(in: &reordered, fromOffsets: source, toOffset: destination)
        enabledModules = reordered + capabilities
    }

    mutating func apply(_ preset: FeaturePreset) {
        enabledModules = Self.deduplicated(preset.modules)
    }

    mutating func resetToDefault() {
        apply(.minimal)
    }

    func save(to userDefaults: UserDefaults) {
        userDefaults.set(enabledModules.map(\.rawValue), forKey: Self.defaultsKey)
    }

    static func search(_ query: String, in modules: [FeatureModule] = FeatureModule.allCases) -> [FeatureModule] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return modules }
        let terms = trimmed.lowercased().split(whereSeparator: \.isWhitespace).map(String.init)
        return modules.filter { module in
            let haystack = (
                [module.title, module.subtitle, module.category.title, module.placement.badgeTitle] + module.keywords
            ).joined(separator: " ").lowercased()
            return terms.allSatisfy { haystack.contains($0) }
        }
    }

    private static func deduplicated(_ modules: [FeatureModule]) -> [FeatureModule] {
        var seen = Set<FeatureModule>()
        return modules.filter { seen.insert($0).inserted }
    }

    private static func moveElements<T>(in array: inout [T], fromOffsets source: IndexSet, toOffset destination: Int) {
        let validSource = source.filter { $0 >= 0 && $0 < array.count }.sorted()
        guard !validSource.isEmpty else { return }
        let clampedDestination = max(0, min(destination, array.count))
        let movedItems = validSource.map { array[$0] }
        let offsetAdjustment = validSource.filter { $0 < clampedDestination }.count
        for index in validSource.reversed() {
            array.remove(at: index)
        }
        let insertIndex = max(0, min(clampedDestination - offsetAdjustment, array.count))
        array.insert(contentsOf: movedItems, at: insertIndex)
    }
}
