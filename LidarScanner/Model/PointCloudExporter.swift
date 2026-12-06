import Foundation
import simd

final class PointCloudFile: Identifiable, Sendable {
    let url: URL

    fileprivate init(url: URL) {
        self.url = url
    }

    deinit {
        try? FileManager.default.removeItem(at: url.deletingLastPathComponent())
    }
}

enum PointCloudExporter {
    @MainActor
    static func export(_ source: URL, format: PointCloudFormat) async throws -> PointCloudFile {
        let capture = await Task.detached(priority: .userInitiated) {
            PointCloudWriter.captureURL(for: source).flatMap {
                FileManager.default.fileExists(atPath: $0.path) ? $0 : nil
            }
        }.value
        try Task.checkCancellation()
        let parts: [STLExporter.MeshPart]
        if capture != nil {
            parts = []
        } else {
            let root = try await STLExporter.loadModel(at: source)
            var meshParts: [STLExporter.MeshPart] = []
            STLExporter.collectParts(from: root, into: &meshParts)
            parts = meshParts
        }
        try Task.checkCancellation()

        let name = source.deletingPathExtension().lastPathComponent
        let writer = Task.detached(priority: .userInitiated) {
            let points = try capture.map(PointCloudWriter.readCapture(at:)) ?? meshVertices(parts)
            let directory = FileManager.default.temporaryDirectory
                .appendingPathComponent(UUID().uuidString, isDirectory: true)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
            let file = PointCloudFile(url: directory.appendingPathComponent(name).appendingPathExtension(format.fileExtension))
            try PointCloudWriter.write(points, format: format, to: file.url)
            return file
        }
        return try await withTaskCancellationHandler {
            try await writer.value
        } onCancel: {
            writer.cancel()
        }
    }

    private static func meshVertices(_ parts: [STLExporter.MeshPart]) throws -> [ScanPoint] {
        var points: [ScanPoint] = []
        for part in parts {
            for (index, position) in part.positions.enumerated() {
                if index.isMultiple(of: 4096) { try Task.checkCancellation() }
                let p = part.transform * SIMD4(position, 1)
                let world = ScanPoint.zUp([p.x, p.y, p.z])
                guard world.x.isFinite, world.y.isFinite, world.z.isFinite else { continue }
                points.append(ScanPoint(position: world))
            }
        }
        return points
    }
}
