import Foundation
import RoomPlan
import simd

final class WebShowcaseArchive: Identifiable, Sendable {
    let url: URL

    init(url: URL) {
        self.url = url
    }

    deinit {
        try? FileManager.default.removeItem(at: url.deletingLastPathComponent())
    }
}

enum WebShowcaseExporter {
    static func annotationsURL(for model: URL) -> URL {
        model.deletingPathExtension().appendingPathExtension("webshowcase.json")
    }

    static func saveAnnotations(for room: CapturedRoom, beside model: URL) throws {
        typealias Annotation = WebShowcaseBundle.Annotation
        func surfaces(_ items: [CapturedRoom.Surface], _ kind: Annotation.Kind) -> [Annotation] {
            items.map {
                let p = $0.transform.columns.3
                return Annotation(kind: kind, center: SIMD3(p.x, p.y, p.z), size: $0.dimensions)
            }
        }
        let annotations = surfaces(room.walls, .wall) + surfaces(room.doors, .door)
            + surfaces(room.windows, .window) + surfaces(room.openings, .opening)
        let objects = room.objects.map {
            let p = $0.transform.columns.3
            return Annotation(kind: .object, center: SIMD3(p.x, p.y, p.z), size: $0.dimensions)
        }
        try JSONEncoder().encode((annotations + objects).filter(\.isValid))
            .write(to: annotationsURL(for: model), options: .atomic)
    }

    @MainActor
    static func export(_ source: URL) async throws -> WebShowcaseArchive {
        let poster = try await RoomPlanExporter.posterPNG(for: source)
        let model = try await STLExporter.loadModel(at: source)
        var parts: [STLExporter.MeshPart] = []
        STLExporter.collectParts(from: model, into: &parts)
        let meshParts = parts
        let writer = Task.detached(priority: .userInitiated) {
            try write(source: source, poster: poster, parts: meshParts)
        }
        return try await withTaskCancellationHandler {
            try await writer.value
        } onCancel: {
            writer.cancel()
        }
    }

    private static func write(source: URL, poster: Data, parts: [STLExporter.MeshPart]) throws -> WebShowcaseArchive {
        var positions: [SIMD3<Float>] = []
        var indices: [UInt32] = []
        for part in parts where !part.indices.isEmpty {
            try Task.checkCancellation()
            guard part.indices.count.isMultiple(of: 3),
                  part.indices.allSatisfy({ Int($0) < part.positions.count }),
                  let offset = UInt32(exactly: positions.count),
                  part.positions.count <= Int(UInt32.max - offset)
            else { throw WebShowcaseBundle.ExportError.invalidMesh }
            positions.append(contentsOf: part.positions.lazy.map { point in
                let p = part.transform * SIMD4(point.x, point.y, point.z, 1)
                return SIMD3(p.x, p.y, p.z)
            })
            indices.append(contentsOf: part.indices.lazy.map { $0 + offset })
        }

        let annotations = (try? Data(contentsOf: annotationsURL(for: source)))
            .flatMap { try? JSONDecoder().decode([WebShowcaseBundle.Annotation].self, from: $0) } ?? []
        let name = source.deletingPathExtension().lastPathComponent
        let files = FileManager.default
        let work = files.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try files.createDirectory(at: work, withIntermediateDirectories: false)
        let bundle = work.appendingPathComponent("3D Web Showcase", isDirectory: true)
        let archive = WebShowcaseArchive(url: work.appendingPathComponent(name + " Web Showcase.zip"))
        try WebShowcaseBundle.write(name: name, mesh: .init(positions: positions, indices: indices),
                                    poster: poster, annotations: annotations, to: bundle)
        try Task.checkCancellation()
        try RecordingZip.zip(directory: bundle, to: archive.url)
        try files.removeItem(at: bundle)
        try Task.checkCancellation()
        return archive
    }
}
