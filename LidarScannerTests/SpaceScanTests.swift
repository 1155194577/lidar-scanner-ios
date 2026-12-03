import XCTest
@testable import LidarScanner

final class SpaceScanTests: XCTestCase {
    func testFinishAvailabilityAtPhotoLimits() {
        typealias Finish = SpaceScanModel.CaptureFinish
        XCTAssertEqual(Finish(shots: 4, limit: 150), .unavailable)
        XCTAssertEqual(Finish(shots: 5, limit: 150), .early)
        XCTAssertEqual(Finish(shots: 149, limit: 150), .early)
        XCTAssertEqual(Finish(shots: 150, limit: 150), .atLimit)
    }
}
