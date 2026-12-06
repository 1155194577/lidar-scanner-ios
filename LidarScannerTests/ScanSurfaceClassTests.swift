import XCTest
#if canImport(ARKit)
import ARKit
#endif
@testable import LidarScanner

final class ScanSurfaceClassTests: XCTestCase {
    func testClassificationBytesMapToPaletteInMaterialOrder() {
        let classes = (UInt8(0)...7).map(ScanSurfaceClass.init(classificationByte:))
        XCTAssertEqual(classes, [.none, .wall, .floor, .ceiling, .table, .seat, .window, .door])
        XCTAssertEqual(classes, ScanSurfaceClass.allCases)

        #if canImport(ARKit)
        let classifications: [ARMeshClassification] = [.none, .wall, .floor, .ceiling, .table, .seat, .window, .door]
        XCTAssertEqual(classifications.map(\.rawValue), classes.map { Int($0.rawValue) })
        #endif
    }

    func testUnknownClassificationUsesUnclassifiedColor() {
        XCTAssertEqual(ScanSurfaceClass(classificationByte: 8), .none)
        XCTAssertEqual(ScanSurfaceClass(classificationByte: .max), .none)
    }

    func testLegendHasDistinctColorsAndLabels() {
        let classes = ScanSurfaceClass.allCases
        XCTAssertEqual(Set(classes.map(\.rgb)).count, classes.count)
        XCTAssertEqual(Set(classes.map(\.title)).count, classes.count)
        for surface in classes {
            let color = surface.rgb
            XCTAssertTrue([color.x, color.y, color.z].allSatisfy { (0...1).contains($0) })
            XCTAssertFalse(surface.title.isEmpty)
        }
    }
}
