import Metal
import SceneKit
import UIKit

/// Renders a saved room or object scan (USDZ) to orbit-view snapshots, a PNG image and a PDF plan sheet.
enum RoomPlanExporter {
    enum ExportError: LocalizedError {
        case unreadableScan, renderingUnavailable

        var errorDescription: String? {
            switch self {
            case .unreadableScan: return "This scan could not be opened as a 3D model."
            case .renderingUnavailable: return "This device could not render the scan for export."
            }
        }
    }

    static let viewCount = 4

    @MainActor
    static func exportPDF(scan: ScanFile) async throws -> URL {
        let images = try await renderOrbitViews(scan.url)
        let data = pdfData(scanName: scan.name, images: images)
        return try write(data, name: scan.name, fileExtension: "pdf")
    }

    @MainActor
    static func exportImage(scan: ScanFile) async throws -> URL {
        let data = try await posterPNG(for: scan.url)
        return try write(data, name: scan.name, fileExtension: "png")
    }

    @MainActor
    static func posterPNG(for source: URL) async throws -> Data {
        let images = try await renderOrbitViews(source, count: 1)
        guard let data = images.first?.pngData() else { throw ExportError.unreadableScan }
        return data
    }

    @MainActor
    private static func renderOrbitViews(_ url: URL, count: Int = viewCount) async throws -> [UIImage] {
        await Task.yield()
        try Task.checkCancellation()
        guard let scene = try? SCNScene(url: url, options: [.checkConsistency: false]) else {
            throw ExportError.unreadableScan
        }
        let (minBound, maxBound) = scene.rootNode.boundingBox
        let size = SCNVector3(maxBound.x - minBound.x, maxBound.y - minBound.y, maxBound.z - minBound.z)
        let center = SCNVector3((minBound.x + maxBound.x) / 2, (minBound.y + maxBound.y) / 2, (minBound.z + maxBound.z) / 2)
        let radius = hypot(hypot(size.x, size.y), size.z) / 2
        guard radius.isFinite, radius > 0 else { throw ExportError.unreadableScan }

        guard let device = MTLCreateSystemDefaultDevice() else { throw ExportError.renderingUnavailable }
        let renderer = SCNRenderer(device: device, options: nil)
        renderer.scene = scene
        renderer.autoenablesDefaultLighting = true
        scene.background.contents = UIColor.white

        let camera = SCNCamera()
        camera.fieldOfView = 60
        let distance = radius / sin(Float(camera.fieldOfView * .pi / 360)) * 1.15
        camera.zNear = Double(distance - radius) * 0.5
        camera.zFar = Double(distance + radius) * 1.5
        let cameraNode = SCNNode()
        cameraNode.camera = camera
        scene.rootNode.addChildNode(cameraNode)
        renderer.pointOfView = cameraNode

        let snapshotSize = CGSize(width: 1024, height: 1024)
        let elevation: Float = .pi * 0.18
        var images: [UIImage] = []
        for index in 0..<count {
            try Task.checkCancellation()
            let angle = Float(index) * 2 * .pi / Float(count)
            cameraNode.position = SCNVector3(
                center.x + distance * cos(elevation) * sin(angle),
                center.y + distance * sin(elevation),
                center.z + distance * cos(elevation) * cos(angle)
            )
            cameraNode.look(at: center)
            images.append(renderer.snapshot(atTime: 0, with: snapshotSize, antialiasingMode: .multisampling4X))
            if index < count - 1 { await Task.yield() }
        }
        return images
    }

    @MainActor
    private static func pdfData(scanName: String, date: Date = Date(), images: [UIImage]) -> Data {
        let pageRect = CGRect(x: 0, y: 0, width: 612, height: 792)
        let format = UIGraphicsPDFRendererFormat()
        format.documentInfo = [
            kCGPDFContextTitle as String: scanName,
            kCGPDFContextCreator as String: "LiDAR Scanner",
        ]
        let formatter = DateFormatter()
        formatter.dateStyle = .long
        formatter.timeStyle = .none
        return UIGraphicsPDFRenderer(bounds: pageRect, format: format).pdfData { context in
            context.beginPage()
            drawText(scanName, at: CGRect(x: 36, y: 36, width: 540, height: 28), size: 20, weight: .semibold)
            drawText("Exported \(formatter.string(from: date))", at: CGRect(x: 36, y: 66, width: 540, height: 20), size: 11, weight: .regular)
            if let hero = images.first {
                hero.draw(in: CGRect(x: 36, y: 96, width: 540, height: 540))
            }
            context.beginPage()
            for (index, image) in images.enumerated() {
                let column = CGFloat(index % 2)
                let row = CGFloat(index / 2)
                image.draw(in: CGRect(x: 36 + column * 276, y: 36 + row * 276, width: 264, height: 264))
            }
        }
    }

    @MainActor
    private static func drawText(_ text: String, at rect: CGRect, size: CGFloat, weight: UIFont.Weight) {
        let attributes: [NSAttributedString.Key: Any] = [
            .font: UIFont.systemFont(ofSize: size, weight: weight),
            .foregroundColor: UIColor.black,
        ]
        (text as NSString).draw(in: rect, withAttributes: attributes)
    }

    private static func write(_ data: Data, name: String, fileExtension: String) throws -> URL {
        try Task.checkCancellation()
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        let url = directory.appendingPathComponent(name).appendingPathExtension(fileExtension)
        do {
            try data.write(to: url, options: .atomic)
            return url
        } catch {
            try? FileManager.default.removeItem(at: directory)
            throw error
        }
    }
}
