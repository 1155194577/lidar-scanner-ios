import XCTest
@testable import LidarScanner

final class SpaceScanTests: XCTestCase {
    func testCoverageRequiresAtLeastOnePhotoInAnActiveCapture() {
        XCTAssertFalse(SpaceScanModel.canReviewCoverage(state: .ready, shots: 0))
        XCTAssertFalse(SpaceScanModel.canReviewCoverage(state: .capturing, shots: 0))
        XCTAssertTrue(SpaceScanModel.canReviewCoverage(state: .capturing, shots: 1))
        XCTAssertFalse(SpaceScanModel.canReviewCoverage(state: .finishing, shots: 20))
    }

    func testLiveCoverageContrastRequiresAnActiveTrackingCaptureWithPhotos() {
        let highlight = SpaceScanModel.shouldHighlightCoverage
        XCTAssertTrue(highlight(.capturing, 1, true, false, true))
        XCTAssertFalse(highlight(.capturing, 0, true, false, true))
        XCTAssertFalse(highlight(.capturing, 1, false, false, true))
        XCTAssertFalse(highlight(.capturing, 1, true, true, true))
        XCTAssertFalse(highlight(.capturing, 1, true, false, false))
        XCTAssertFalse(highlight(.finishing, 1, true, false, true))
    }

    func testFinishAvailabilityAtPhotoLimits() {
        typealias Finish = SpaceScanModel.CaptureFinish
        XCTAssertEqual(Finish(shots: 4, limit: 150), .unavailable)
        XCTAssertEqual(Finish(shots: 5, limit: 150), .early)
        XCTAssertEqual(Finish(shots: 149, limit: 150), .early)
        XCTAssertEqual(Finish(shots: 150, limit: 150), .atLimit)
    }
}
