import Foundation

enum ScanKind: String, CaseIterable, Codable {
    case room = "Room"
    case object = "Object"
    case photo = "Photo Print"
    case face = "Face Print"
    case sketch = "Sketch"
    case space = "Space"
    case record = "Recording"
    case splat = "Splat"

    var systemImage: String {
        switch self {
        case .room: return "house"
        case .object: return "cube"
        case .photo: return "camera.viewfinder"
        case .face: return "face.smiling"
        case .sketch: return "pencil.and.outline"
        case .space: return "arkit"
        case .record: return "video"
        case .splat: return "sparkles"
        }
    }

    /// Prints made straight from the camera, saved as STLs without a source scan.
    var isStandalonePrint: Bool { self == .photo || self == .face || self == .sketch }

    var isMeshScan: Bool { !isStandalonePrint && self != .record && self != .splat }

    var supportsWebShowcase: Bool { self == .room || self == .space }

    /// Library folder name for standalone prints; "Sketch" would pluralise to "Sketchs".
    var folderName: String { self == .sketch ? "Sketches" : "\(rawValue)s" }
}

struct ScanFile: Identifiable, Hashable {
    let url: URL
    let kind: ScanKind
    let createdAt: Date
    let byteCount: Int64
    let printedSTLURL: URL?

    var id: URL { url }
    var name: String { url.deletingPathExtension().lastPathComponent }
    /// The server's G-code for the CUHK MakerSpace Creality K1C, saved beside the STL.
    var printedGCodeURL: URL? {
        printedSTLURL.map(\.gcodeSidecar).flatMap { FileManager.default.fileExists(atPath: $0.path) ? $0 : nil }
    }
    var printedColourURL: URL? { printedSTLURL?.existingColourSidecar }

    var onlineShareFiles: [URL] {
        [url] + [printedColourURL].compactMap { $0 }
    }

    var optionalShareSTL: URL? { printedSTLURL == url ? nil : printedSTLURL }
}

/// Scans and saved print files live in Documents/Scans and also show up in Files.
@MainActor
final class ScanStore: ObservableObject {
    @Published private(set) var scans: [ScanFile] = []

    let directory: URL
    private let fileManager: FileManager
    private func printDirectory(for kind: ScanKind) -> URL {
        directory.appendingPathComponent(kind.folderName, isDirectory: true)
    }

    init(directory: URL? = nil, fileManager: FileManager = .default) {
        self.fileManager = fileManager
        self.directory = directory ?? fileManager.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Scans", isDirectory: true)
        try? fileManager.createDirectory(at: self.directory, withIntermediateDirectories: true)
        reload()
    }

    func reload() {
        let keys: [URLResourceKey] = [.creationDateKey, .fileSizeKey]
        let urls = (try? fileManager.contentsOfDirectory(at: directory, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles])) ?? []
        let meshes = urls.filter { $0.pathExtension.lowercased() == "usdz" }.map { url in
            let stl = Self.sidecarURL(for: url)
            return Self.scanFile(at: url, kind: Self.kind(forFileName: url.lastPathComponent),
                                 printedSTLURL: fileManager.fileExists(atPath: stl.path) ? stl : nil)
        }
        let prints = ScanKind.allCases.filter(\.isStandalonePrint).flatMap { kind in
            let printURLs = (try? fileManager.contentsOfDirectory(at: printDirectory(for: kind), includingPropertiesForKeys: keys, options: [.skipsHiddenFiles])) ?? []
            return printURLs.filter { $0.pathExtension.lowercased() == "stl" }.map {
                Self.scanFile(at: $0, kind: kind, printedSTLURL: $0)
            }
        }
        let recordings = urls.filter { $0.pathExtension.lowercased() == "zip" && Self.kind(forFileName: $0.lastPathComponent) == .record }
            .map { Self.scanFile(at: $0, kind: .record, printedSTLURL: nil) }
        let splats = urls.filter {
            Self.kind(forFileName: $0.lastPathComponent) == .splat
                && (try? $0.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true
        }.map { Self.scanFile(at: $0, kind: .splat, printedSTLURL: nil) }
        scans = (meshes + prints + recordings + splats).sorted { $0.createdAt > $1.createdAt }
    }

    func scans(of kind: ScanKind) -> [ScanFile] {
        scans.filter { $0.kind == kind }
    }

    func newScanURL(kind: ScanKind, date: Date = Date()) -> URL {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd HH.mm.ss"
        let fileExtension: String
        switch kind {
        case .record: fileExtension = "zip"
        case .splat: fileExtension = "ply"
        default: fileExtension = "usdz"
        }
        return uniqueURL(in: directory, name: "\(kind.rawValue) \(formatter.string(from: date))",
                         extension: fileExtension)
    }

    @discardableResult
    func saveSplat(_ source: URL, date: Date = Date()) throws -> URL {
        let values = try source.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
        guard source.pathExtension.lowercased() == "ply", values.isRegularFile == true,
              (values.fileSize ?? 0) > 0 else {
            throw CocoaError(.fileReadCorruptFile)
        }
        let destination = newScanURL(kind: .splat, date: date)
        try fileManager.copyItem(at: source, to: destination)
        reload()
        return destination
    }

    @discardableResult
    func savePrintedSTL(_ source: URL, for scan: ScanFile) throws -> URL {
        guard scans.contains(where: { $0.id == scan.id && $0.kind.isMeshScan }),
              fileManager.fileExists(atPath: scan.url.path) else {
            throw CocoaError(.fileNoSuchFile)
        }
        let stl = Self.sidecarURL(for: scan.url)
        try Data(contentsOf: source, options: .mappedIfSafe).write(to: stl, options: .atomic)
        copySidecars(from: source, to: stl)
        reload()
        return stl
    }

    @discardableResult
    func savePrint(_ source: URL, kind: ScanKind) throws -> URL {
        precondition(kind.isStandalonePrint)
        let folder = printDirectory(for: kind)
        try fileManager.createDirectory(at: folder, withIntermediateDirectories: true)
        let destination = uniqueURL(in: folder, name: source.deletingPathExtension().lastPathComponent, extension: "stl")
        try Data(contentsOf: source, options: .mappedIfSafe).write(to: destination, options: .atomic)
        copySidecars(from: source, to: destination)
        reload()
        return destination
    }

    private func copySidecars(from sourceSTL: URL, to stl: URL) {
        for (source, destination) in [(sourceSTL.gcodeSidecar, stl.gcodeSidecar),
                                      (sourceSTL.colourSidecar, stl.colourSidecar)] {
            try? fileManager.removeItem(at: destination)
            if fileManager.fileExists(atPath: source.path) {
                try? fileManager.copyItem(at: source, to: destination)
            }
        }
    }

    private func uniqueURL(in directory: URL, name: String, extension fileExtension: String) -> URL {
        var url = directory.appendingPathComponent(name).appendingPathExtension(fileExtension)
        var suffix = 2
        while fileManager.fileExists(atPath: url.path) {
            url = directory.appendingPathComponent("\(name) (\(suffix))").appendingPathExtension(fileExtension)
            suffix += 1
        }
        return url
    }

    func delete(_ scan: ScanFile) throws {
        defer { reload() }
        try removeFiles(for: scan)
    }

    func deleteAll() {
        for scan in scans {
            try? removeFiles(for: scan)
        }
        reload()
    }

    private func removeFiles(for scan: ScanFile) throws {
        if scan.kind == .record || scan.kind == .splat {
            try fileManager.removeItem(at: scan.url)
            return
        }
        let isStandalone = scan.kind.isStandalonePrint
        if !isStandalone,
           let capture = PointCloudWriter.captureURL(for: scan.url),
           fileManager.fileExists(atPath: capture.path) {
            let sizeKeys: Set<URLResourceKey> = [.fileSizeKey]
            let modelSize = try? scan.url.resourceValues(forKeys: sizeKeys).fileSize
            let siblings = try fileManager.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.fileSizeKey],
                                                               options: .skipsHiddenFiles)
            let hasCopy = siblings.contains { url in
                guard url.path != scan.url.path, url.pathExtension.lowercased() == "usdz" else { return false }
                if let modelSize, let size = try? url.resourceValues(forKeys: sizeKeys).fileSize,
                   size != modelSize { return false }
                return PointCloudWriter.captureURL(for: url) == capture
            }
            if !hasCopy {
                try fileManager.removeItem(at: capture)
            }
        }
        let stl = isStandalone ? scan.url : Self.sidecarURL(for: scan.url)
        if isStandalone || fileManager.fileExists(atPath: stl.path) {
            if !isStandalone {
                try fileManager.removeItem(at: stl)
            }
            let gcode = stl.gcodeSidecar
            if fileManager.fileExists(atPath: gcode.path) {
                try? fileManager.removeItem(at: gcode)
            }
            if let colour = stl.existingColourSidecar {
                try? fileManager.removeItem(at: colour)
            }
        }
        if scan.kind == .room {
            let annotations = WebShowcaseExporter.annotationsURL(for: scan.url)
            if fileManager.fileExists(atPath: annotations.path) {
                try fileManager.removeItem(at: annotations)
            }
        }
        try fileManager.removeItem(at: scan.url)
    }

    /// Creates placeholder scans so the library can be exercised on the simulator, which has no LiDAR.
    func seedSamples(contents: Data? = nil) {
        let now = Date()
        let sample = contents != nil ? nil : Bundle.main.url(forResource: "SampleCube", withExtension: "usdz").flatMap { try? Data(contentsOf: $0) }
        for (offset, kind) in [ScanKind.room, .object].enumerated() {
            let url = newScanURL(kind: kind, date: now.addingTimeInterval(TimeInterval(-60 * offset)))
            fileManager.createFile(atPath: url.path, contents: contents ?? sample ?? Data("sample".utf8))
        }
        reload()
    }

    nonisolated static func kind(forFileName name: String) -> ScanKind {
        if name.hasPrefix(ScanKind.room.rawValue + " ") { return .room }
        if name.hasPrefix(ScanKind.space.rawValue + " ") { return .space }
        if name.hasPrefix(ScanKind.record.rawValue + " "),
           (name as NSString).pathExtension.lowercased() == "zip" { return .record }
        if name.hasPrefix(ScanKind.splat.rawValue + " "),
           (name as NSString).pathExtension.lowercased() == "ply" { return .splat }
        return .object
    }

    nonisolated private static func sidecarURL(for url: URL) -> URL {
        url.deletingPathExtension().appendingPathExtension("stl")
    }

    nonisolated private static func scanFile(at url: URL, kind: ScanKind, printedSTLURL: URL?) -> ScanFile {
        let values = try? url.resourceValues(forKeys: [.creationDateKey, .fileSizeKey])
        return ScanFile(
            url: url,
            kind: kind,
            createdAt: values?.creationDate ?? .distantPast,
            byteCount: Int64(values?.fileSize ?? 0),
            printedSTLURL: printedSTLURL
        )
    }
}
