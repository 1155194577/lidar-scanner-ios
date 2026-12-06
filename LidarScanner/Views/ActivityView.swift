import SwiftUI
import UIKit

/// The system share sheet, presented programmatically (ShareLink needs a tap on itself).
struct ActivityView: UIViewControllerRepresentable {
    let items: [Any]
    var onComplete: () -> Void = {}

    func makeUIViewController(context: Context) -> UIActivityViewController {
        var activities: [UIActivity]?
        #if DEBUG
        if LaunchArguments.contains("-UITestInspectSharedSTL"),
           items.count == 1, let url = items.first as? URL {
            activities = [SharedSTLInspection(url: url)]
        }
        #endif
        let controller = UIActivityViewController(activityItems: items, applicationActivities: activities)
        controller.completionWithItemsHandler = { _, _, _, _ in onComplete() }
        return controller
    }

    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}

#if DEBUG
private final class SharedSTLInspection: UIActivity {
    private let url: URL

    init(url: URL) {
        self.url = url
        super.init()
    }

    override var activityType: UIActivity.ActivityType? { UIActivity.ActivityType("lidarscanner.test.inspectSTL") }
    override var activityTitle: String? { "Verify shared STL: \(url.lastPathComponent)" }
    override var activityImage: UIImage? { UIImage(systemName: "doc") }

    override func canPerform(withActivityItems activityItems: [Any]) -> Bool {
        guard activityItems.count == 1, let item = activityItems.first as? URL,
              item == url, item.isFileURL, item.pathExtension.lowercased() == "stl",
              let size = try? item.resourceValues(forKeys: [.fileSizeKey]).fileSize else { return false }
        return size > 0
    }

    override func perform() {
        activityDidFinish(true)
    }
}
#endif
