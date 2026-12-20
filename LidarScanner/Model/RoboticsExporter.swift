import Foundation
import simd

/// A finished robotics bundle ZIP in a temporary directory, cleaned up when the share sheet closes.
final class RoboticsBundleFile: Identifiable, Sendable {
    let url: URL
    let summary: RoboticsBundle.Result

    var id: URL { url }

    fileprivate init(url: URL, summary: RoboticsBundle.Result) {
        self.url = url
        self.summary = summary
    }

    deinit {
        try? FileManager.default.removeItem(at: url.deletingLastPathComponent())
    }
}

/// Extracts metric Z-up geometry from a saved room/space USDZ scan (and its optional `.lidarpoints`
/// sidecar) and packages a robotics export bundle ZIP via `RoboticsBundle`.
enum RoboticsExporter {
    @MainActor
    static func export(
        _ source: URL,
        options: RoboticsBundle.Options = RoboticsBundle.Options()
    ) async throws -> RoboticsBundleFile {
        let root = try await STLExporter.loadModel(at: source)
        var meshParts: [STLExporter.MeshPart] = []
        STLExporter.collectParts(from: root, into: &meshParts)
        try Task.checkCancellation()

        let parts = meshParts
        let scanName = source.deletingPathExtension().lastPathComponent
        let writer = Task.detached(priority: .userInitiated) { () throws -> RoboticsBundleFile in
            let triangles = try zUpTriangles(from: parts)
            try Task.checkCancellation()

            let points: [RoboticsBundle.Point]
            if let captureURL = PointCloudWriter.captureURL(for: source),
               FileManager.default.fileExists(atPath: captureURL.path),
               let captured = try? PointCloudWriter.readCapture(at: captureURL) {
                points = captured.map { RoboticsBundle.Point(position: $0.position, classification: $0.classification) }
            } else {
                points = []
            }
            try Task.checkCancellation()

            let container = FileManager.default.temporaryDirectory
                .appendingPathComponent(UUID().uuidString, isDirectory: true)
            try FileManager.default.createDirectory(at: container, withIntermediateDirectories: true)
            do {
                let folderName = "\(scanName)-robotics"
                let staging = container.appendingPathComponent(folderName, isDirectory: true)
                let result = try RoboticsBundle.write(
                    triangles: triangles,
                    points: points,
                    scanName: scanName,
                    to: staging,
                    options: options
                )
                try Task.checkCancellation()
                let zipURL = container.appendingPathComponent("\(folderName).zip")
                try RecordingZip.zip(directory: staging, to: zipURL)
                try? FileManager.default.removeItem(at: staging)
                try Task.checkCancellation()
                return RoboticsBundleFile(url: zipURL, summary: result)
            } catch {
                try? FileManager.default.removeItem(at: container)
                throw error
            }
        }
        return try await withTaskCancellationHandler {
            try await writer.value
        } onCancel: {
            writer.cancel()
        }
    }

    private static func zUpTriangles(from parts: [STLExporter.MeshPart]) throws -> [RoboticsBundle.Triangle] {
        var triangles: [RoboticsBundle.Triangle] = []
        for part in parts {
            let mirrored = simd_determinant(part.transform) < 0
            for offset in stride(from: 0, to: max(0, part.indices.count - 2), by: 3) {
                if offset.isMultiple(of: 12_288) { try Task.checkCancellation() }
                let i = Int(part.indices[offset])
                let j = Int(part.indices[offset + (mirrored ? 2 : 1)])
                let k = Int(part.indices[offset + (mirrored ? 1 : 2)])
                guard max(i, j, k) < part.positions.count else { continue }

                let a = zUpPosition(part.positions[i], transform: part.transform)
                let b = zUpPosition(part.positions[j], transform: part.transform)
                let c = zUpPosition(part.positions[k], transform: part.transform)
                triangles.append(RoboticsBundle.Triangle(a: a, b: b, c: c))
            }
        }
        return triangles
    }

    private static func zUpPosition(_ point: SIMD3<Float>, transform: simd_float4x4) -> SIMD3<Float> {
        let p = transform * SIMD4(point.x, point.y, point.z, 1)
        // RealityKit imports USD in meters, Y-up. Robotics tools (ROS 2, MuJoCo, Isaac Sim) expect meters, Z-up.
        return SIMD3<Float>(p.x, -p.z, p.y)
    }
}
