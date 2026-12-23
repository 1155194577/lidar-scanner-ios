import Foundation

enum UnsplatExport {
    static let fileName = "Unsplat Reference.zip"

    static func archive(fromRecording recording: URL, to destination: URL) async throws {
        let files = FileManager.default
        let work = files.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? files.removeItem(at: work) }
        let training = work.appendingPathComponent("Training", isDirectory: true)
        let result = try await TrainingExport.nerfstudio(fromRecording: recording, to: training)
        try Task.checkCancellation()

        let reference = work.appendingPathComponent("Unsplat Reference", isDirectory: true)
        try files.createDirectory(at: reference, withIntermediateDirectories: true)
        for name in ["images", "transforms.json", "sparse_points.ply"] {
            let source = result.output.appendingPathComponent(name)
            if name == "sparse_points.ply" && !files.fileExists(atPath: source.path) { continue }
            try files.moveItem(at: source, to: reference.appendingPathComponent(name))
        }
        try Data(handoff.utf8).write(to: reference.appendingPathComponent("UNSPLAT.md"), options: .atomic)
        try RecordingZip.zip(directory: reference, to: destination)
    }

    private static let handoff = """
    # Unsplat reference capture

    Give this extracted folder and [Unsplat's SKILL.md](https://github.com/bhqanhuit/unsplat/blob/main/SKILL.md)
    to an agent connected to Blender. Follow its **Reference rig** steps; this is source
    material for the rebuild, not a scene you can open in the Unsplat editor.

    1. In Blender, use metres and keep the capture's right-handed, Z-up world frame.
       Make a `0_Reference` collection that is hidden from rendering.
    2. Read `transforms.json` and create one perspective camera per entry in `frames`.
       Assign the row-major `transform_matrix` directly to the camera's world matrix
       (camera-to-world, Blender camera axes: +X right, +Y up, looking down −Z).
       Do not invert the matrix or apply another up-axis conversion.
    3. Use the frame's `w`, `h`, `fl_x`, `fl_y`, `cx`, and `cy` when present, or
       read them from the top level. They describe an upright image in pixels,
       modeled as a pinhole without distortion coefficients. Use horizontal sensor fit and a focal length of
       `sensor_width * fl_x / w`. For the active reference camera, set the render
       size to `w` × `h` and pixel aspect Y/X to `fl_x / fl_y`. Set lens shifts to
       `(w/2 - cx) / w` for X and `(cy - h/2) * (fl_x / fl_y) / w` for Y.
       Load the image at `file_path` as that camera's background.
    4. If present, import `sparse_points.ply` without changing axes or scale. It
       contains ARKit feature points in the same frame, not a surface or collision
       mesh. Check that the reference lines up with the photos through three
       widely separated cameras before rebuilding.

    The export uses one consistent tracking segment. It does not include a trained
    Gaussian splat or generate a USD scene; Unsplat rebuilds the scene in Blender.
    """
}
