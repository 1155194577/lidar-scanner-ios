import Foundation
import XCTest
@testable import LidarScanner

final class OnDeviceModelStoreTests: XCTestCase {
    func testHTTPFailureRetriesTwiceWithBackoff() {
        for status in [404, 429, 503] {
            let error = OnDeviceModelStore.AssetDownloadFailure(asset: "TripoSREncoder weights", status: status)
            XCTAssertEqual(OnDeviceModelStore.retryDelay(after: error, attempt: 1), 1)
            XCTAssertEqual(OnDeviceModelStore.retryDelay(after: error, attempt: 2), 3)
            XCTAssertNil(OnDeviceModelStore.retryDelay(after: error, attempt: 3))
        }
    }

    func testTransientNetworkFailuresRetryButCancellationAndOtherErrorsDoNot() {
        for code: URLError.Code in [.timedOut, .networkConnectionLost, .notConnectedToInternet] {
            XCTAssertEqual(OnDeviceModelStore.retryDelay(after: URLError(code), attempt: 1), 1)
            XCTAssertNil(OnDeviceModelStore.retryDelay(after: URLError(code), attempt: 3))
        }
        XCTAssertNil(OnDeviceModelStore.retryDelay(after: CancellationError(), attempt: 1))
        XCTAssertNil(OnDeviceModelStore.retryDelay(after: URLError(.cancelled), attempt: 1))
        XCTAssertNil(OnDeviceModelStore.retryDelay(after: URLError(.badURL), attempt: 1))
        let missingStatus = OnDeviceModelStore.AssetDownloadFailure(asset: "TripoSREncoder weights", status: nil)
        XCTAssertNil(OnDeviceModelStore.retryDelay(after: missingStatus, attempt: 1))
    }

    func testDownloadMessageIncludesAssetAndAvailableHTTPStatus() {
        let httpError = OnDeviceModelStore.AssetDownloadFailure(asset: "TripoSREncoder weights", status: 503)
        XCTAssertEqual(httpError.localizedDescription,
                       "Couldn't download TripoSREncoder weights (HTTP 503). Check your connection and try again.")
        let networkError = OnDeviceModelStore.AssetDownloadFailure(asset: "TripoSRDecoder manifest", status: nil)
        XCTAssertEqual(networkError.localizedDescription,
                       "Couldn't download TripoSRDecoder manifest. Check your connection and try again.")
    }
}
