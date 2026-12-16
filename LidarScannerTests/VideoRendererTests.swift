import AVFoundation
import Metal
import SceneKit
import simd
import XCTest
@testable import LidarScanner

final class VideoRendererTests: XCTestCase {
    func testBoundingSphereCoversTransformedChildren() throws {
        let parent = SCNNode()
        let child = SCNNode(geometry: SCNBox(width: 2, height: 2, length: 2, chamferRadius: 0))
        child.position = SCNVector3(5, 0, 0)
        child.scale = SCNVector3(2, 2, 2)
        parent.addChildNode(child)

        let sphere = try XCTUnwrap(VideoRenderer.boundingSphere(of: parent))
        XCTAssertEqual(sphere.center.x, 5, accuracy: 0.0001)
        XCTAssertEqual(sphere.center.y, 0, accuracy: 0.0001)
        XCTAssertEqual(sphere.center.z, 0, accuracy: 0.0001)
        // Half the diagonal of a 4×4×4 box.
        XCTAssertEqual(sphere.radius, sqrt(12), accuracy: 0.0001)
    }

    func testBoundingSphereIsNilWithoutGeometry() {
        XCTAssertNil(VideoRenderer.boundingSphere(of: SCNNode()))
    }

    func testCameraConfigurationFromPose() throws {
        let pose = MarketingCameraPose(position: SIMD3(0, 2, 5), lookAt: .zero, up: SIMD3(0, 1, 0),
                              fovY: Float(50) * .pi / 180)
        let node = SCNNode()
        VideoRenderer.configure(node, for: pose, bounds: BoundingSphere(center: .zero, radius: 2))

        let camera = try XCTUnwrap(node.camera)
        XCTAssertEqual(camera.fieldOfView, 50, accuracy: 0.001)
        XCTAssertEqual(node.position.x, 0, accuracy: 0.001)
        XCTAssertEqual(node.position.y, 2, accuracy: 0.001)
        XCTAssertEqual(node.position.z, 5, accuracy: 0.001)
        XCTAssertEqual(camera.zNear, 0.02, accuracy: 0.0001)
        XCTAssertEqual(camera.zFar, 200, accuracy: 0.001)

        let expected = simd_normalize(SIMD3<Float>(0, 0, 0) - SIMD3<Float>(0, 2, 5))
        XCTAssertGreaterThan(simd_dot(node.simdWorldFront, expected), 0.99)
    }

    func testVideoSettingsForEveryAspect() {
        for aspect in AspectRatio.allCases {
            let settings = VideoRenderer.videoSettings(aspect: aspect, fps: 30)
            XCTAssertEqual(settings[AVVideoWidthKey] as? Int, Int(aspect.size.width))
            XCTAssertEqual(settings[AVVideoHeightKey] as? Int, Int(aspect.size.height))
            XCTAssertEqual(settings[AVVideoCodecKey] as? AVVideoCodecType, .h264)
            let compression = settings[AVVideoCompressionPropertiesKey] as? [String: Any]
            XCTAssertEqual(compression?[AVVideoAverageBitRateKey] as? Int, VideoRenderer.bitrate)
            let colors = settings[AVVideoColorPropertiesKey] as? [String: Any]
            XCTAssertEqual(colors?[AVVideoColorPrimariesKey] as? String, AVVideoColorPrimaries_ITU_R_709_2)
        }
    }

    func testEstimatedFileSizeFollowsBitrate() {
        var options = VideoRenderer.Options()
        options.duration = 8
        XCTAssertEqual(VideoRenderer.estimatedByteCount(options: options), 10_000_000)
    }

    /// Renders a half-second, 5-frame 320×320 video and checks the MP4 it writes.
    func testRendersShortVideo() async throws {
        #if !targetEnvironment(simulator)
        throw XCTSkip("The rendering test runs on the simulator.")
        #endif
        guard MTLCreateSystemDefaultDevice() != nil else {
            throw XCTSkip("Metal is unavailable, so SceneKit cannot render here.")
        }
        let source = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "ExportSample", withExtension: "usdz"))
        let output = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString).appendingPathExtension("mp4")
        defer { try? FileManager.default.removeItem(at: output) }

        var options = VideoRenderer.Options()
        options.aspect = .square
        options.duration = 0.5
        options.fps = 10
        options.title = "Test"
        do {
            _ = try await VideoRenderer.render(model: source, options: options,
                                               size: CGSize(width: 320, height: 320), to: output) { _ in }
        } catch VideoRenderer.RenderError.renderingUnavailable {
            throw XCTSkip("SceneKit cannot render in this environment.")
        }

        XCTAssertTrue(FileManager.default.fileExists(atPath: output.path))
        let attributes = try FileManager.default.attributesOfItem(atPath: output.path)
        XCTAssertGreaterThan((attributes[.size] as? Int) ?? 0, 0)

        let asset = AVURLAsset(url: output)
        let tracks = try await asset.loadTracks(withMediaType: .video)
        XCTAssertEqual(tracks.count, 1)
        let duration = try await asset.load(.duration)
        XCTAssertEqual(duration.seconds, 0.5, accuracy: 0.2)
        let track = try XCTUnwrap(tracks.first)
        let size = try await track.load(.naturalSize)
        XCTAssertEqual(size.width, 320, accuracy: 1)
        XCTAssertEqual(size.height, 320, accuracy: 1)
    }
}
