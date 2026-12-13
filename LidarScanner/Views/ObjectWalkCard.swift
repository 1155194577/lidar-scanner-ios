import RealityKit
import SwiftUI

/// Pure mapping from Object Capture session values to the walk-guidance card's label,
/// arrow angle and progress line. Kept free of RealityKit types so it can be unit tested.
enum WalkGuidance {
    /// The one-line instruction under the arrow.
    static func label(isCapturing: Bool, isPaused: Bool, hasTrackingIssue: Bool,
                      feedbackMessage: String?, passCompleted: Bool) -> String {
        if hasTrackingIssue { return "Hold still while tracking recovers" }
        guard isCapturing else { return "Follow the on-screen steps" }
        if passCompleted { return "Ready — finish the pass or keep walking" }
        if isPaused { return "Capture paused — keep the object in view" }
        if let feedbackMessage { return feedbackMessage }
        return "Keep walking round the object"
    }

    /// Arrow angle around the object: one full turn per roughly one scan pass of photos.
    /// Not wrapped to 0..<360, so the animated arrow keeps turning forward past each full turn.
    static func arrowDegrees(shotsTaken: Int, maximumShots: Int) -> Double {
        guard maximumShots > 0 else { return 0 }
        let orbit = max(8, maximumShots / 3)
        return Double(shotsTaken) / Double(orbit) * 360
    }

    /// "12 / 100 photos" style progress line.
    static func progress(shotsTaken: Int, maximumShots: Int) -> String {
        "\(shotsTaken) / \(maximumShots) photos"
    }
}

/// The compact walk-guidance card on the capture screen: a live point-cloud preview of
/// the object being scanned, an arrow that advances around it as photos are taken, and a
/// one-line instruction — inspired by stockpile-style "keep walking" coaching, adapted to
/// Object Capture's guided passes.
struct WalkGuidanceCard: View {
    let session: ObjectCaptureSession

    var body: some View {
        VStack(spacing: 6) {
            ZStack {
                ObjectCapturePointCloudView(session: session)
                    .frame(width: 84, height: 84)
                    .clipShape(RoundedRectangle(cornerRadius: 10))
                Image(systemName: session.userCompletedScanPass ? "checkmark.circle.fill" : "arrow.up")
                    .font(.system(size: 20, weight: .bold))
                    .foregroundStyle(.white)
                    .shadow(color: .black.opacity(0.7), radius: 2)
                    .rotationEffect(.degrees(WalkGuidance.arrowDegrees(shotsTaken: session.numberOfShotsTaken,
                                                                       maximumShots: session.maximumNumberOfInputImages)))
                    .animation(.easeInOut(duration: 0.4), value: session.numberOfShotsTaken)
            }
            Text(label)
                .font(.caption2.bold())
                .multilineTextAlignment(.center)
                .foregroundStyle(.white)
                .shadow(color: .black.opacity(0.7), radius: 2)
            Text(WalkGuidance.progress(shotsTaken: session.numberOfShotsTaken,
                                       maximumShots: session.maximumNumberOfInputImages))
                .font(.caption2.monospacedDigit())
                .foregroundStyle(.white.opacity(0.85))
                .shadow(color: .black.opacity(0.7), radius: 2)
        }
        .padding(8)
        .frame(width: 108)
        .background(.black.opacity(0.55), in: RoundedRectangle(cornerRadius: 14))
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("walkGuidanceCard")
    }

    private var label: String {
        var hasTrackingIssue = false
        if case .normal = session.cameraTracking {} else { hasTrackingIssue = true }
        return WalkGuidance.label(isCapturing: session.state == .capturing,
                                  isPaused: session.isPaused,
                                  hasTrackingIssue: hasTrackingIssue,
                                  feedbackMessage: ObjectScanCoaching.feedbackMessage(session.feedback),
                                  passCompleted: session.userCompletedScanPass)
    }
}
