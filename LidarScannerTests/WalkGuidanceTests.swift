import XCTest
@testable import LidarScanner

final class WalkGuidanceTests: XCTestCase {
    func testWalkingLabelWhileCapturing() {
        XCTAssertEqual(WalkGuidance.label(isCapturing: true, isPaused: false, hasTrackingIssue: false,
                                          feedbackMessage: nil, passCompleted: false),
                       "Keep walking round the object")
    }

    func testPassCompletedBeatsCoaching() {
        XCTAssertEqual(WalkGuidance.label(isCapturing: true, isPaused: false, hasTrackingIssue: false,
                                          feedbackMessage: "Move a bit closer", passCompleted: true),
                       "Ready — finish the pass or keep walking")
    }

    func testTrackingIssueWinsOverEverything() {
        XCTAssertEqual(WalkGuidance.label(isCapturing: true, isPaused: true, hasTrackingIssue: true,
                                          feedbackMessage: "Move a bit closer", passCompleted: true),
                       "Hold still while tracking recovers")
    }

    func testPausedWhileCapturing() {
        XCTAssertEqual(WalkGuidance.label(isCapturing: true, isPaused: true, hasTrackingIssue: false,
                                          feedbackMessage: nil, passCompleted: false),
                       "Capture paused — keep the object in view")
    }

    func testNonCapturingStateFallsBackToStepInstructions() {
        XCTAssertEqual(WalkGuidance.label(isCapturing: false, isPaused: false, hasTrackingIssue: false,
                                          feedbackMessage: nil, passCompleted: false),
                       "Follow the on-screen steps")
    }

    func testArrowSweepsOneTurnPerOrbitAndKeepsTurningForward() {
        // 100 maximum shots -> ~33 shots per orbit, so shot 10 sits a third of the way round.
        XCTAssertEqual(WalkGuidance.arrowDegrees(shotsTaken: 10, maximumShots: 100),
                       Double(10) / 33.0 * 360, accuracy: 0.001)
        // One orbit later the arrow points the same way, one full forward turn on, so the
        // animation never spins backwards when a turn completes.
        let first = WalkGuidance.arrowDegrees(shotsTaken: 10, maximumShots: 100)
        let nextTurn = WalkGuidance.arrowDegrees(shotsTaken: 43, maximumShots: 100)
        XCTAssertEqual(nextTurn - first, 360, accuracy: 0.001)
        XCTAssertGreaterThan(WalkGuidance.arrowDegrees(shotsTaken: 33, maximumShots: 100),
                             WalkGuidance.arrowDegrees(shotsTaken: 32, maximumShots: 100))
        // Degenerate maximum still yields a valid angle.
        XCTAssertEqual(WalkGuidance.arrowDegrees(shotsTaken: 5, maximumShots: 0), 0)
    }

    func testProgressFormatsShotCounts() {
        XCTAssertEqual(WalkGuidance.progress(shotsTaken: 12, maximumShots: 100), "12 / 100 photos")
        XCTAssertEqual(WalkGuidance.progress(shotsTaken: 0, maximumShots: 100), "0 / 100 photos")
    }
}
