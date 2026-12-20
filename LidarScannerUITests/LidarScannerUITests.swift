import UIKit
import XCTest

/// The simulator has no LiDAR or camera, so these cover navigation, the unsupported-device path, the scan library and printing (with a stand-in photo).
final class LidarScannerUITests: XCTestCase {
    override func setUp() {
        continueAfterFailure = false
    }

    private func launch(_ arguments: [String] = [], usdFixture: Data? = nil, sketchFixture: Data? = nil, inspectSharedSTL: Bool = false) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-UITestResetScans"] + arguments
        if inspectSharedSTL {
            app.launchArguments.append("-UITestInspectSharedSTL")
        }
        if let usdFixture {
            app.launchEnvironment["UITestUSDZFixture"] = usdFixture.base64EncodedString()
        }
        if let sketchFixture {
            app.launchEnvironment["UITestSketchFixture"] = sketchFixture.base64EncodedString()
        }
        app.launch()
        return app
    }

    func testMarketingVideoExports() throws {
        // Software rendering in the simulator needs minutes for a full-size video; VideoRendererTests covers the render there.
        try XCTSkipIf(ProcessInfo.processInfo.environment["SIMULATOR_DEVICE_NAME"] != nil)
        let app = launch(["-UITestSeedSampleScans"])
        app.buttons["myScansLink"].tap()
        let roomScan = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'scan-Room '")).firstMatch
        XCTAssertTrue(roomScan.waitForExistence(timeout: 10))
        roomScan.tap()
        let marketing = app.buttons["marketingVideoButton"]
        XCTAssertTrue(marketing.waitForExistence(timeout: 10))
        marketing.tap()
        XCTAssertTrue(app.navigationBars["Marketing Video"].waitForExistence(timeout: 30))
        let export = app.buttons["exportMarketingVideoButton"]
        for _ in 0..<6 where !export.exists { app.swipeUp() }
        XCTAssertTrue(export.waitForExistence(timeout: 20))
        export.tap()
        // Share Video only appears once the render finished, so this fails if the app is killed mid-render.
        XCTAssertTrue(app.buttons["Share Video"].waitForExistence(timeout: 180))
    }

    func testHomeShowsBothScanModesAndLibrary() {
        let app = launch()
        XCTAssertTrue(app.navigationBars["LiDAR Scanner"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.buttons["roomScanButton"].exists)
        XCTAssertTrue(app.buttons["objectScanButton"].exists)
        XCTAssertTrue(app.buttons["photoPrintButton"].exists)
        XCTAssertTrue(app.buttons["faceScanButton"].exists)
        XCTAssertTrue(app.buttons["myScansLink"].exists)
        XCTAssertEqual(app.staticTexts["scanCount"].label, "0")
        let space = app.buttons["spaceScanButton"]
        if !space.isHittable { app.swipeUp() }
        XCTAssertTrue(space.isHittable)
        let record = app.buttons["sensorRecordButton"]
        if !record.isHittable { app.swipeUp() }
        XCTAssertTrue(record.isHittable)
    }

    func testFeatureMarketplaceMinimalDefaultAddPresetAndPersist() {
        let app = launch(["-UITestResetFeatures"])
        XCTAssertTrue(app.navigationBars["LiDAR Scanner"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.buttons["roomScanButton"].exists)
        XCTAssertTrue(app.buttons["objectScanButton"].exists)
        XCTAssertTrue(app.buttons["myScansLink"].exists)
        XCTAssertTrue(app.buttons["featureMarketplaceButton"].exists)
        XCTAssertFalse(app.buttons["photoPrintButton"].exists)
        XCTAssertFalse(app.buttons["sensorRecordButton"].exists)

        app.buttons["featureMarketplaceButton"].tap()
        XCTAssertTrue(app.navigationBars["Feature Marketplace"].waitForExistence(timeout: 5))
        let sensorToggle = app.buttons["marketplaceToggle-sensorRecording"]
        homeScrollTo(sensorToggle, in: app)
        XCTAssertTrue(sensorToggle.isHittable)
        sensorToggle.tap()
        app.buttons["marketplaceDoneButton"].tap()

        XCTAssertTrue(app.buttons["sensorRecordButton"].waitForExistence(timeout: 5))

        app.terminate()
        let relaunched = launch(["-UITestPreserveFeatures"])
        XCTAssertTrue(relaunched.buttons["sensorRecordButton"].waitForExistence(timeout: 10))
        XCTAssertFalse(relaunched.buttons["photoPrintButton"].exists)

        relaunched.buttons["marketplaceToolbarButton"].tap()
        XCTAssertTrue(relaunched.navigationBars["Feature Marketplace"].waitForExistence(timeout: 5))
        let printingPreset = relaunched.buttons["preset-printing3D"]
        XCTAssertTrue(printingPreset.waitForExistence(timeout: 5))
        printingPreset.tap()
        relaunched.buttons["marketplaceDoneButton"].tap()

        XCTAssertTrue(relaunched.buttons["photoPrintButton"].waitForExistence(timeout: 5))
        XCTAssertFalse(relaunched.buttons["sensorRecordButton"].exists)
    }

    func testHomeRowsRemainTappableWithRunningPrint() throws {
        try assertHomeRowsRemainTappableWithPrint(finished: false)
    }

    func testHomeRowsRemainTappableWithFinishedPrint() throws {
        try assertHomeRowsRemainTappableWithPrint(finished: true)
    }

    private func assertHomeRowsRemainTappableWithPrint(finished: Bool) throws {
        try requirePrintStub()
        let app = launch(["-UITestSeedSampleScans", "-printBaseURL", Self.stubURL, "-printAPIToken", Self.stubToken,
                          "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryXS"])
        app.buttons["myScansLink"].tap()
        app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'print-Room '")).firstMatch.tap()
        XCTAssertTrue(app.scrollViews["printJobBanner"].waitForExistence(timeout: 10))
        if finished {
            XCTAssertTrue(app.buttons["printResultButton"].firstMatch.waitForExistence(timeout: 30))
        }
        app.navigationBars.buttons.element(boundBy: 0).tap()
        XCTAssertTrue(app.navigationBars["LiDAR Scanner"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.scrollViews["printJobBanner"].waitForExistence(timeout: 5))
        if !finished {
            XCTAssertTrue(app.progressIndicators["printProgressBar"].exists)
        }
        saveScreenshot(app, name: finished ? "home-banner-finished" : "home-banner-running")
        for identifier in ["roomScanButton", "objectScanButton", "photoPrintButton", "faceScanButton", "settingsButton", "myScansLink"] {
            XCTAssertTrue(app.buttons[identifier].isHittable, "Home row \(identifier) is blocked by the banner")
        }
        app.buttons["myScansLink"].tap()
        XCTAssertTrue(app.navigationBars["My Scans"].waitForExistence(timeout: 5))
        app.navigationBars.buttons.element(boundBy: 0).tap()
        XCTAssertTrue(app.navigationBars["LiDAR Scanner"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.collectionViews.firstMatch.waitForExistence(timeout: 5))
        let space = app.buttons["spaceScanButton"]
        homeScrollTo(space, in: app)
        XCTAssertTrue(space.isHittable, "Home row spaceScanButton is blocked by the banner")
        XCTAssertTrue(app.scrollViews["printJobBanner"].exists)
        let record = app.buttons["sensorRecordButton"]
        homeScrollTo(record, in: app)
        XCTAssertTrue(record.isHittable, "Home row sensorRecordButton is blocked by the banner")
    }

    /// Scrolls the Home list until the row is hittable, retrying a bounded number of times.
    private func homeScrollTo(_ element: XCUIElement, in app: XCUIApplication, maxSwipes: Int = 8) {
        var swipes = 0
        // Lazy list rows below the fold don't exist yet, so keep scrolling until the row is real and hittable.
        while !(element.exists && element.isHittable) && swipes < maxSwipes {
            if app.collectionViews.firstMatch.exists {
                app.collectionViews.firstMatch.swipeUp()
            } else {
                app.swipeUp()
            }
            swipes += 1
        }
    }

    func testSketchTo3DRejectsBlankPage() throws {
        let app = launch(["-UITestSketchFixture"], sketchFixture: try Self.blankSketchPNG())
        let sketch = app.buttons["sketchButton"]
        if !sketch.isHittable { app.swipeUp() }
        XCTAssertTrue(sketch.isHittable)
        sketch.tap()
        XCTAssertTrue(app.buttons["buildSketchButton"].waitForExistence(timeout: 10))
        app.buttons["buildSketchButton"].tap()
        XCTAssertTrue(app.alerts.firstMatch.waitForExistence(timeout: 10))
        XCTAssertTrue(app.alerts.staticTexts["No drawing found. Use dark lines on plain paper and fill the frame with the page."].exists)
        app.buttons["OK"].tap()
        XCTAssertTrue(app.buttons["buildSketchButton"].waitForExistence(timeout: 5))
        app.buttons["closeSketchButton"].tap()
        XCTAssertTrue(app.navigationBars["LiDAR Scanner"].waitForExistence(timeout: 5))
    }

    /// A plain white page: SketchImageProcessor finds no ink, so Build shows the no-drawing alert.
    private static func blankSketchPNG() throws -> Data {
        let width = 200, height = 160
        let context = try XCTUnwrap(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                              bytesPerRow: width, space: CGColorSpaceCreateDeviceGray(),
                                              bitmapInfo: CGImageAlphaInfo.none.rawValue))
        context.setFillColor(gray(246))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let image = try XCTUnwrap(context.makeImage())
        return try XCTUnwrap(UIImage(cgImage: image).pngData())
    }

    private static func gray(_ level: CGFloat) -> CGColor {
        CGColor(colorSpace: CGColorSpaceCreateDeviceGray(), components: [level / 255, 1])!
    }

    func testSpaceScanExplainsMissingLiDAR() {
        // The simulator has no LiDAR, so Space Scan always takes the unsupported path there.
        let app = launch(["-UITestForceUnsupported"])
        let space = app.buttons["spaceScanButton"]
        if !space.isHittable { app.swipeUp() }
        space.tap()
        XCTAssertTrue(app.staticTexts["Space Scan Unavailable"].waitForExistence(timeout: 5))
        app.buttons["closeButton"].tap()
        XCTAssertTrue(app.navigationBars["LiDAR Scanner"].waitForExistence(timeout: 5))
    }

    func testSensorRecordingExplainsMissingLiDAR() {
        // The simulator has no LiDAR, so Sensor Recording always takes the unsupported path there.
        let app = launch(["-UITestForceUnsupported"])
        let record = app.buttons["sensorRecordButton"]
        if !record.isHittable { app.swipeUp() }
        record.tap()
        XCTAssertTrue(app.staticTexts["Sensor Recording Unavailable"].waitForExistence(timeout: 5))
        app.buttons["closeButton"].tap()
        XCTAssertTrue(app.navigationBars["LiDAR Scanner"].waitForExistence(timeout: 5))
    }

    func testRoomScanExplainsMissingLiDAR() {
        let app = launch(["-UITestForceUnsupported"])
        app.buttons["roomScanButton"].tap()
        XCTAssertTrue(app.staticTexts["Room Scan Unavailable"].waitForExistence(timeout: 5))
        app.buttons["closeButton"].tap()
        XCTAssertTrue(app.buttons["roomScanButton"].waitForExistence(timeout: 5))
    }

    func testObjectDistanceExplainsMissingLiDAR() {
        let app = launch(["-UITestForceUnsupported"])
        let distance = app.buttons["objectDistanceButton"]
        if !distance.isHittable { app.swipeUp() }
        if !distance.isHittable { app.swipeUp() }
        XCTAssertTrue(distance.isHittable)
        distance.tap()
        XCTAssertTrue(app.staticTexts["Object Distance Unavailable"].waitForExistence(timeout: 5))
        app.buttons["closeButton"].tap()
        XCTAssertTrue(app.navigationBars["LiDAR Scanner"].waitForExistence(timeout: 5))
    }

    func testObjectScanExplainsMissingLiDAR() {
        let app = launch(["-UITestForceUnsupported"])
        app.buttons["objectScanButton"].tap()
        XCTAssertTrue(app.buttons["guideSkipButton"].waitForExistence(timeout: 5))
        app.buttons["guideSkipButton"].tap()
        XCTAssertTrue(app.staticTexts["Object Scan Unavailable"].waitForExistence(timeout: 5))
        app.buttons["closeButton"].tap()
        XCTAssertTrue(app.buttons["objectScanButton"].waitForExistence(timeout: 5))
    }

    func testObjectScanGuideStepsAndStart() throws {
        let app = launch(["-UITestForceUnsupported"])
        app.buttons["objectScanButton"].tap()
        let label = app.staticTexts["guideStepLabel"]
        XCTAssertTrue(label.waitForExistence(timeout: 5))
        for step in 1...5 {
            XCTAssertEqual(label.label, "Step \(step) of 5")
            let shot = XCUIScreen.main.screenshot()
            let attachment = XCTAttachment(screenshot: shot)
            attachment.name = "guide-\(step)"
            attachment.lifetime = .keepAlways
            add(attachment)
            if let directory = ProcessInfo.processInfo.environment["GUIDE_SCREENSHOT_DIR"] {
                try shot.pngRepresentation.write(to: URL(fileURLWithPath: directory).appendingPathComponent("guide-\(step).png"))
            }
            if step < 5 { app.buttons["guideNextButton"].tap() }
        }
        app.buttons["guideBackButton"].tap()
        XCTAssertEqual(label.label, "Step 4 of 5")
        app.buttons["guideNextButton"].tap()
        app.buttons["guideStartButton"].tap()
        XCTAssertTrue(app.staticTexts["Object Scan Unavailable"].waitForExistence(timeout: 5))
    }

    func testObjectScanShowsSurfaceTypesBeforeCapture() throws {
        let bundle = Bundle(for: Self.self)
        let closed = try Data(contentsOf: XCTUnwrap(bundle.url(forResource: "ClosedBox", withExtension: "usdz")))
        let app = XCUIApplication()
        app.launchArguments = ["-UITestResetScans", "-UITestFakeObjectCapture", "-UITestFakeObjectSurfacePreview"]
        app.launchEnvironment["UITestObjectModelFixture"] = closed.base64EncodedString()
        app.launch()

        startObjectScanFromGuide(in: app)
        let preview = app.staticTexts["Live Surface Types"]
        XCTAssertTrue(preview.waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Table"].exists)
        let result = app.staticTexts["gapCheckResult"]
        XCTAssertFalse(result.exists)

        app.buttons["continueToObjectCapture"].tap()
        XCTAssertTrue(result.waitForExistence(timeout: 30))
        XCTAssertFalse(preview.exists)
    }

    func testObjectScanShowsMissingPartAndRescanFillsIt() throws {
        let bundle = Bundle(for: Self.self)
        let open = try Data(contentsOf: XCTUnwrap(bundle.url(forResource: "OpenBox", withExtension: "usdz")))
        let closed = try Data(contentsOf: XCTUnwrap(bundle.url(forResource: "ClosedBox", withExtension: "usdz")))
        let app = XCUIApplication()
        app.launchArguments = ["-UITestResetScans", "-UITestFakeObjectCapture"]
        app.launchEnvironment["UITestObjectModelFixture"] = open.base64EncodedString()
        app.launchEnvironment["UITestObjectRescanFixture"] = closed.base64EncodedString()
        app.launch()

        startObjectScanFromGuide(in: app)
        let title = app.staticTexts["gapTitle"]
        XCTAssertTrue(title.waitForExistence(timeout: 30), "Object Scan did not show its gap review: \(app.debugDescription)")
        XCTAssertEqual(title.label, "1 part wasn't captured")
        XCTAssertTrue(app.staticTexts["gapSummary"].label.contains("on the side, about 13 cm across"))
        XCTAssertTrue(app.otherElements["gapModelView"].exists || app.descendants(matching: .any)["gapModelView"].exists)
        XCTAssertTrue(app.buttons["exportFilledSTLButton"].exists)
        sleep(2)
        let shot = XCUIScreen.main.screenshot()
        let attachment = XCTAttachment(screenshot: shot)
        attachment.name = "object-gap"
        attachment.lifetime = .keepAlways
        add(attachment)
        if let directory = ProcessInfo.processInfo.environment["GAP_SCREENSHOT_DIR"] {
            try shot.pngRepresentation.write(to: URL(fileURLWithPath: directory).appendingPathComponent("object-gap.png"))
        }

        app.buttons["rescanGapButton"].tap()
        let result = app.staticTexts["gapCheckResult"]
        XCTAssertTrue(result.waitForExistence(timeout: 30))
        XCTAssertEqual(result.label, "No gaps found. Every side was captured.")
        if let directory = ProcessInfo.processInfo.environment["GAP_SCREENSHOT_DIR"] {
            try XCUIScreen.main.screenshot().pngRepresentation
                .write(to: URL(fileURLWithPath: directory).appendingPathComponent("object-no-gap.png"))
        }
        app.buttons["Close"].tap()
        XCTAssertTrue(app.buttons["objectScanButton"].waitForExistence(timeout: 5))
        XCTAssertEqual(app.staticTexts["scanCount"].label, "1")
    }

    func testObjectScanGuideCloseReturnsHome() {
        let app = launch()
        app.buttons["objectScanButton"].tap()
        XCTAssertTrue(app.buttons["guideCloseButton"].waitForExistence(timeout: 5))
        app.buttons["guideCloseButton"].tap()
        XCTAssertTrue(app.buttons["objectScanButton"].waitForExistence(timeout: 5))
    }

    func testEmptyLibrary() {
        let app = launch()
        openMyScans(in: app)
        XCTAssertTrue(app.staticTexts["No Scans Yet"].waitForExistence(timeout: 5))
    }

    func testLibraryListsAndDeletesScans() {
        let app = launch(["-UITestSeedSampleScans"])
        XCTAssertEqual(app.staticTexts["scanCount"].label, "2")
        openMyScans(in: app)

        XCTAssertTrue(app.staticTexts["Room Scans"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Object Scans"].exists)
        let roomScan = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'scan-Room '")).firstMatch
        XCTAssertTrue(roomScan.exists)

        roomScan.swipeLeft()
        app.buttons["Delete"].tap()
        XCTAssertTrue(roomScan.waitForNonExistence(timeout: 5))
        XCTAssertFalse(app.staticTexts["Room Scans"].exists)

        app.navigationBars.buttons.element(boundBy: 0).tap()
        XCTAssertEqual(app.staticTexts["scanCount"].label, "1")
    }

    func testDeleteScanFromDetail() {
        let app = launch(["-UITestSeedSampleScans"])
        XCTAssertEqual(app.staticTexts["scanCount"].label, "2")
        openMyScans(in: app)

        let roomScan = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'scan-Room '")).firstMatch
        XCTAssertTrue(roomScan.waitForExistence(timeout: 5))
        roomScan.tap()

        let deleteButton = app.buttons["deleteScanButton"]
        XCTAssertTrue(deleteButton.waitForExistence(timeout: 5))
        deleteButton.tap()

        let confirm = app.buttons.matching(NSPredicate(format: "identifier == 'confirmDeleteScan' OR label == 'Delete Scan'")).firstMatch
        XCTAssertTrue(confirm.waitForExistence(timeout: 5))
        confirm.tap()

        XCTAssertTrue(roomScan.waitForNonExistence(timeout: 5))
        app.navigationBars.buttons.element(boundBy: 0).tap()
        XCTAssertEqual(app.staticTexts["scanCount"].label, "1")
    }

    func testRoomAndObjectScansOfferSTLExport() throws {
        let fixture = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "ExportSample", withExtension: "usdz"))
        let app = launch(["-UITestSeedSampleScans"], usdFixture: try Data(contentsOf: fixture))
        openMyScans(in: app)

        for kind in ["Room", "Object"] {
            let menu = shareMenu(for: kind, in: app)
            XCTAssertTrue(menu.waitForExistence(timeout: 5))
            menu.tap()
            XCTAssertTrue(app.buttons["Share USDZ"].waitForExistence(timeout: 5))
            let export = app.buttons["Export as STL"]
            XCTAssertTrue(export.waitForExistence(timeout: 5))
            let tappable = XCTNSPredicateExpectation(predicate: NSPredicate(format: "isHittable == true"), object: export)
            XCTAssertEqual(XCTWaiter.wait(for: [tappable], timeout: 5), .completed, "Export as STL was not tappable")
            export.tap()
            homeSaveExportedSTL(in: app)
            XCTAssertTrue(menu.waitForExistence(timeout: 5))
        }
    }

    /// Saves the STL document picker opened by Export as STL, opening a writable folder first if Save starts disabled.
    private func homeSaveExportedSTL(in app: XCUIApplication) {
        // The picker's labels follow the device language, so prefer its stable identifier for Save.
        let identified = app.buttons["DOCPicker.actionButton"].firstMatch
        let labelled = app.buttons["Save"].firstMatch
        let appeared = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            identified.exists || labelled.exists
        }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [appeared], timeout: 60), .completed, "The STL save picker did not appear (menu open: \(app.buttons["Export as STL"].exists)): \(app.debugDescription)")
        let save = identified.exists ? identified : labelled
        if !save.isEnabled {
            // Any location cell gives the picker a writable destination; try them in order, bounded.
            let cells = app.cells
            var index = 0
            while !save.isEnabled && index < min(cells.count, 6) {
                cells.element(boundBy: index).tap()
                index += 1
            }
        }
        let enabled = XCTNSPredicateExpectation(predicate: NSPredicate(format: "isEnabled == true"), object: save)
        XCTAssertEqual(XCTWaiter.wait(for: [enabled], timeout: 10), .completed, "The save picker's Save button stayed disabled")
        save.tap()
        XCTAssertTrue(save.waitForNonExistence(timeout: 10))
    }

    func testInvalidScanShowsExportErrorAndKeepsOriginal() {
        let app = launch(["-UITestSeedSampleScans"], usdFixture: Data("not a usdz".utf8))
        openMyScans(in: app)
        let menu = shareMenu(for: "Room", in: app)
        XCTAssertTrue(menu.waitForExistence(timeout: 5))
        menu.tap()
        app.buttons["Export as STL"].tap()

        let alert = app.alerts["Couldn't export STL"]
        XCTAssertTrue(alert.waitForExistence(timeout: 10))
        XCTAssertTrue(alert.staticTexts["This scan could not be opened as a 3D model."].exists)
        alert.buttons["OK"].tap()
        XCTAssertTrue(menu.exists)
    }

    private func shareMenu(for kind: String, in app: XCUIApplication) -> XCUIElement {
        app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "share-\(kind) ")).firstMatch
    }

    func testSettingsShowsPrintServerURL() {
        let app = launch(["-printBaseURL", "http://192.168.1.5:9000"])
        app.buttons["settingsButton"].tap()
        let field = app.textFields["printBaseURLField"]
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        XCTAssertEqual(field.value as? String, "http://192.168.1.5:9000")
        XCTAssertTrue(app.staticTexts.containing(NSPredicate(format: "label CONTAINS 'http://192.168.1.5:9000/print'")).firstMatch.exists)
        app.buttons["settingsDoneButton"].tap()
        XCTAssertTrue(app.buttons["roomScanButton"].waitForExistence(timeout: 5))
    }

    func testRoomScanDetailExcludesRecordingCADAndOpensMarketingVideo() throws {
        let fixture = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "ExportSample", withExtension: "usdz"))
        let app = launch(["-UITestSeedSampleScans"], usdFixture: try Data(contentsOf: fixture))
        openMyScans(in: app)

        let roomScan = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'scan-Room '")).firstMatch
        XCTAssertTrue(roomScan.waitForExistence(timeout: 10))
        roomScan.tap()

        XCTAssertTrue(app.buttons["shareOnlineButton"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.buttons["exportPDFButton"].exists)
        XCTAssertTrue(app.buttons["exportImageButton"].exists)
        // CAD export reads Sensor Recording ZIPs, so a USDZ Room scan must not show it.
        XCTAssertFalse(app.buttons["exportCADButton"].exists)

        let marketing = app.buttons["marketingVideoButton"]
        homeScrollTo(marketing, in: app)
        XCTAssertTrue(marketing.exists)
        marketing.tap()
        XCTAssertTrue(app.navigationBars["Marketing Video"].waitForExistence(timeout: 10))
        let exportVideo = app.buttons["exportMarketingVideoButton"]
        homeScrollTo(exportVideo, in: app)
        XCTAssertTrue(exportVideo.exists)
        app.navigationBars["Marketing Video"].buttons["Done"].tap()
        XCTAssertTrue(marketing.waitForExistence(timeout: 10))

        // Without tokens configured, Share Online and Upload to Cloudflare report actionable alerts.
        let shareOnline = app.buttons["shareOnlineButton"]
        if !shareOnline.isHittable { app.swipeDown() }
        shareOnline.tap()
        let shareAlert = app.alerts["Couldn't Share Online"]
        XCTAssertTrue(shareAlert.waitForExistence(timeout: 10))
        shareAlert.buttons["OK"].tap()

        let upload = app.buttons["uploadToCloudflareButton"]
        homeScrollTo(upload, in: app)
        XCTAssertTrue(upload.exists)
        upload.tap()
        let uploadAlert = app.alerts["Couldn't upload"]
        XCTAssertTrue(uploadAlert.waitForExistence(timeout: 10))
        uploadAlert.buttons["OK"].tap()
    }

    func testCloudflareUploadsAndSettingsSections() {
        let app = launch()
        openMyScans(in: app)
        let manageUploads = app.buttons["manageUploadsButton"]
        XCTAssertTrue(manageUploads.waitForExistence(timeout: 10))
        manageUploads.tap()
        XCTAssertTrue(app.navigationBars["Cloudflare Uploads"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["No Uploads"].waitForExistence(timeout: 5))

        app.navigationBars.buttons.element(boundBy: 0).tap()
        app.navigationBars.buttons.element(boundBy: 0).tap()
        XCTAssertTrue(app.buttons["settingsButton"].waitForExistence(timeout: 10))
        app.buttons["settingsButton"].tap()

        let shareField = app.textFields["Share server URL"]
        homeScrollTo(shareField, in: app)
        XCTAssertTrue(shareField.exists)
        let storageField = app.textFields["Storage server URL"]
        homeScrollTo(storageField, in: app)
        XCTAssertTrue(storageField.exists)
        app.buttons["settingsDoneButton"].tap()
        XCTAssertTrue(app.buttons["roomScanButton"].waitForExistence(timeout: 5))
    }

    /// Needs the stub server: `python3 scripts/print_stub.py` (port 8765).
    func testPrintUploadsScanAndOpensSTLInShareSheet() throws {
        try requirePrintStub()
        let app = launch(["-UITestSeedSampleScans", "-printBaseURL", Self.stubURL, "-printAPIToken", Self.stubToken])
        openMyScans(in: app)

        let printButton = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'print-Room '")).firstMatch
        XCTAssertTrue(printButton.waitForExistence(timeout: 5))
        let scanName = String(printButton.identifier.dropFirst("print-".count))
        printButton.tap()

        XCTAssertTrue(app.progressIndicators["printProgressBar"].waitForExistence(timeout: 5))
        let stage = app.staticTexts["printStage"]
        XCTAssertTrue(stage.waitForExistence(timeout: 5))
        XCTAssertTrue(stage.label.contains("Processing:"), stage.label)
        savePrintScreenshot("print-progress", app: app)

        tapSharePrintResult(in: app, timeout: 30)

        let shareSheet = app.otherElements["ActivityListView"]
        XCTAssertTrue(shareSheet.waitForExistence(timeout: 15), "STL share sheet did not open")
        let caption = shareSheet.otherElements["LP.CaptionBar.TopCaption"]
        XCTAssertTrue(caption.waitForExistence(timeout: 5))
        XCTAssertEqual(caption.label, scanName, "Share sheet should be sharing \(scanName).stl")
        XCTAssertFalse(app.alerts["Couldn't print scan"].exists)
    }

    func testObjectPrintCanOptInToMaterialSavings() throws {
        try requirePrintStub()
        let app = launch(["-UITestSeedSampleScans", "-printBaseURL", Self.stubURL, "-printAPIToken", Self.stubToken])
        defer { app.terminate(); disableMaterialSavings() }
        enableMaterialSavings(in: app, takeScreenshot: true)

        openMyScans(in: app)
        let printButton = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'print-Object '")).firstMatch
        XCTAssertTrue(printButton.waitForExistence(timeout: 5))
        printButton.tap()
        openPrintResult(in: app, timeout: 30)
        let result = app.staticTexts["printOptimisationSummary"]
        XCTAssertTrue(result.waitForExistence(timeout: 5))
        XCTAssertTrue(result.label.contains("less model volume"))
        savePrintScreenshot("material-savings-result", app: app)

        let received = try lastStubRequest()
        XCTAssertEqual(received["optimise"] as? Bool, true)
        XCTAssertEqual(received["uploaded"] as? [String], ["mesh"])
    }

    func testMultipartPhotoPrintExplainsSkippedOptimisation() throws {
        try requirePrintStub()
        let app = launch(["-UITestFakePhotoCapture", "-UITestFakePitch", "5", "-printBaseURL", Self.stubHost + "/legacy-skipopt", "-printAPIToken", Self.stubToken])
        defer { app.terminate(); disableMaterialSavings() }
        enableMaterialSavings(in: app)

        app.buttons["photoPrintButton"].tap()
        let capture = app.buttons["takePhotoAndPrintButton"]
        XCTAssertTrue(capture.waitForExistence(timeout: 5))
        capture.tap()
        openPrintResult(in: app, timeout: 30)
        let result = app.staticTexts["printOptimisationSummary"]
        XCTAssertTrue(result.waitForExistence(timeout: 5))
        XCTAssertEqual(result.label, "Skipped: No material could be safely removed.")

        let received = try lastStubRequest()
        XCTAssertEqual(received["optimise"] as? Bool, true)
        XCTAssertNil(received["uploaded"])
    }

    private func enableMaterialSavings(in app: XCUIApplication, takeScreenshot: Bool = false) {
        app.buttons["settingsButton"].tap()
        let toggle = app.switches["printOptimiseToggle"]
        XCTAssertTrue(toggle.waitForExistence(timeout: 5))
        XCTAssertEqual(toggle.value as? String, "0")
        tapSwitchControl(toggle)
        XCTAssertEqual(toggle.value as? String, "1")
        if takeScreenshot { savePrintScreenshot("material-savings-setting", app: app) }
        app.buttons["settingsDoneButton"].tap()
    }

    private func disableMaterialSavings() {
        let app = launch()
        app.buttons["settingsButton"].tap()
        let toggle = app.switches["printOptimiseToggle"]
        if toggle.value as? String == "1" { tapSwitchControl(toggle) }
    }

    private func tapSwitchControl(_ toggle: XCUIElement) {
        // SwiftUI exposes the full row; only the trailing switch changes the value.
        toggle.coordinate(withNormalizedOffset: CGVector(dx: 0.94, dy: 0.5)).tap()
    }

    func testPrintSavesSTLWithItsSourceScan() throws {
        try requirePrintStub()
        let app = launch(["-UITestSeedSampleScans", "-printBaseURL", Self.stubURL, "-printAPIToken", Self.stubToken])
        openMyScans(in: app)

        let printButton = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'print-Room '")).firstMatch
        XCTAssertTrue(printButton.waitForExistence(timeout: 5))
        let scanName = String(printButton.identifier.dropFirst("print-".count))
        printButton.tap()

        openPrintResult(in: app, timeout: 15)
        let save = app.buttons["Save to Scan"]
        XCTAssertTrue(save.waitForExistence(timeout: 15))
        save.tap()
        XCTAssertTrue(app.staticTexts["Saved to My Scans"].waitForExistence(timeout: 5))
        app.buttons["Done"].tap()

        app.terminate()
        app.launchArguments = []
        app.launch()
        openMyScans(in: app)
        app.buttons["scan-\(scanName)"].tap()

        let fileName = app.staticTexts["savedSTLFilename"]
        XCTAssertTrue(fileName.waitForExistence(timeout: 5))
        XCTAssertEqual(fileName.label, "\(scanName).stl")
        XCTAssertTrue(app.buttons["Preview USDZ"].exists)
        XCTAssertTrue(app.buttons["Share STL"].exists)
        attachScreenshot(app, name: "saved-scan-stl")
        app.buttons["Share STL"].tap()
        let shareSheet = app.otherElements["ActivityListView"]
        XCTAssertTrue(shareSheet.waitForExistence(timeout: 5))
        XCTAssertEqual(shareSheet.otherElements["LP.CaptionBar.TopCaption"].label, scanName)
    }

    func testPrintReportsUnreachableServer() {
        let app = launch(["-UITestSeedSampleScans", "-printBaseURL", "http://127.0.0.1:9"])
        openMyScans(in: app)

        let printButton = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'print-Object '")).firstMatch
        XCTAssertTrue(printButton.waitForExistence(timeout: 5))
        printButton.tap()

        XCTAssertTrue(app.staticTexts["printError"].waitForExistence(timeout: 15))
        app.buttons["Dismiss"].tap()
        XCTAssertTrue(printButton.waitForExistence(timeout: 5))
        XCTAssertFalse(app.otherElements["ActivityListView"].exists)
    }

    func testPhotoPrintExplainsMissingLiDAR() {
        let app = launch(["-UITestForceUnsupported"])
        app.buttons["photoPrintButton"].tap()
        XCTAssertTrue(app.staticTexts["Photo Print Unavailable"].waitForExistence(timeout: 5))
        app.buttons["closeButton"].tap()
        XCTAssertTrue(app.buttons["photoPrintButton"].waitForExistence(timeout: 5))
    }

    func testPrintStreamFailureShowsDetailAndRetry() throws {
        try requirePrintStub()
        let app = launch(["-UITestSeedSampleScans", "-printBaseURL", Self.stubHost + "/compat-fail", "-printAPIToken", Self.stubToken])
        openMyScans(in: app)
        let button = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'print-Room '")).firstMatch
        XCTAssertTrue(button.waitForExistence(timeout: 5))
        button.tap()
        let error = app.staticTexts["printError"]
        XCTAssertTrue(error.waitForExistence(timeout: 15))
        XCTAssertEqual(error.label, "Stub failed during repair")
        XCTAssertTrue(app.buttons["retryPrintButton"].exists)
        savePrintScreenshot("print-failure", app: app)
        app.buttons["retryPrintButton"].tap()
        XCTAssertTrue(error.waitForExistence(timeout: 15))
        app.buttons["Dismiss"].tap()
        XCTAssertTrue(button.exists)
    }

    private func savePrintScreenshot(_ name: String, app: XCUIApplication) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
        if let directory = ProcessInfo.processInfo.environment["PRINT_SHOTS_DIR"] {
            try? app.screenshot().pngRepresentation.write(to: URL(fileURLWithPath: directory).appendingPathComponent(name + ".png"))
        }
    }

    func testPhotoPrintContinuesOnRoomScreen() throws {
        try requirePrintStub()
        let app = launch(["-UITestFakePhotoCapture", "-UITestFakePitch", "5", "-printBaseURL", Self.stubURL, "-printAPIToken", Self.stubToken])
        app.buttons["photoPrintButton"].tap()
        XCTAssertTrue(app.buttons["takePhotoAndPrintButton"].waitForExistence(timeout: 5))
        app.buttons["takePhotoAndPrintButton"].tap()
        XCTAssertTrue(app.staticTexts["printStage"].waitForExistence(timeout: 5))
        app.buttons["closeButton"].tap()
        app.buttons["roomScanButton"].tap()
        XCTAssertTrue(app.staticTexts["Room Scan Unavailable"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.progressIndicators["printProgressBar"].exists)
        XCTAssertTrue(app.staticTexts["printStage"].label.contains("Processing:"))
        savePrintScreenshot("print-banner-room", app: app)
        tapSharePrintResult(in: app, timeout: 20)
        XCTAssertTrue(app.otherElements["ActivityListView"].waitForExistence(timeout: 5))
    }

    func testBadModelSideCanBeRetakenThenSuggestsWalkAroundScan() throws {
        try requirePrintStub()
        let app = launch(["-UITestFakePhotoCapture", "-UITestFakePitch", "5", "-printBaseURL", Self.stubHost + "/legacy-modelbad", "-printAPIToken", Self.stubToken])
        startPhotoPrint(in: app)
        openPrintResult(in: app, timeout: 30)
        let snap = app.buttons["snapModelSide"]
        XCTAssertTrue(snap.waitForExistence(timeout: 30))
        if !snap.isHittable { app.swipeUp() }
        waitUntilTappable(snap, message: "Snap the back was not tappable")
        snap.tap()
        let capture = app.buttons["captureModelSide"]
        waitUntilTappable(capture, message: "Retake capture was not tappable")
        capture.tap()

        // Submitting closes the retake cover, then the result sheet; tapping the banner before
        // both are gone lands on the dismissing sheet instead of the new print result.
        let retakeClosed = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            !capture.exists && !app.navigationBars["STL Ready"].exists
        }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [retakeClosed], timeout: 30), .completed, "Retake did not close its sheets")

        let results = app.buttons.matching(identifier: "printResultButton")
        let retakenResult = results.element(boundBy: 1)
        let retakeReady = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            results.count >= 2 && retakenResult.isHittable
        }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [retakeReady], timeout: 30), .completed, "The retake print result did not appear")
        retakenResult.tap()

        XCTAssertTrue(app.navigationBars["STL Ready"].waitForExistence(timeout: 10), "The retake print result did not open")
        let scan = app.buttons["tryWalkAroundScan"]
        XCTAssertTrue(retakeScrollUntilVisible(scan, in: app, timeout: 30), "The retake did not suggest a walk-around scan")
        let received = try lastStubRequest()
        let fields = received["fields"] as? [String] ?? []
        XCTAssertTrue(fields.contains("view_1_photo"))
        XCTAssertTrue(fields.contains("view_1_depth"))
        XCTAssertTrue(fields.contains("view_1_camera_transform"))
        if !scan.isHittable { app.swipeUp() }
        scan.tap()
        XCTAssertTrue(app.buttons["guideCloseButton"].waitForExistence(timeout: 5))
    }

    func testPhotoPrintSendsPhotoAndHeightAndOpensSTL() throws {
        try requirePrintStub()
        let app = launch(["-UITestFakePhotoCapture", "-UITestFakePitch", "5", "-printBaseURL", Self.stubURL,
                          "-printAPIToken", Self.stubToken, "-printOptimise", "NO"])
        app.buttons["photoPrintButton"].tap()

        XCTAssertEqual(app.staticTexts["photoHeight"].waitForExistence(timeout: 5) ? app.staticTexts["photoHeight"].label : nil, "Height: 120 mm")
        app.buttons["takePhotoAndPrintButton"].tap()
        tapSharePrintResult(in: app, timeout: 30)

        let shareSheet = app.otherElements["ActivityListView"]
        XCTAssertTrue(shareSheet.waitForExistence(timeout: 15), "STL share sheet did not open")
        let caption = shareSheet.otherElements["LP.CaptionBar.TopCaption"]
        XCTAssertTrue(caption.waitForExistence(timeout: 5))
        XCTAssertTrue(caption.label.hasPrefix("Photo "), "Unexpected shared file \(caption.label)")
        XCTAssertFalse(app.alerts["Couldn't print photo"].exists)

        let received = try lastStubRequest()
        XCTAssertEqual(received["fields"] as? [String], ["camera_transform", "depth", "depth_confidence", "depth_height", "depth_width", "height_mm", "image_orientation", "intrinsics", "job_id", "model_check", "object_points", "photo"])
        XCTAssertEqual(received["depth_width"] as? Int, 48)
        XCTAssertEqual(received["depth_height"] as? Int, 64)
        XCTAssertEqual((received["object_points"] as? [[Double]])?.count, 2)
        XCTAssertEqual(received["uploaded"] as? [String], ["photo", "depth", "depth_confidence"])
    }

    func testPhotoPrintShowsS3PreviewBeforePrintingAndOpensSTLViewer() throws {
        try requirePrintStub()
        let app = launch(["-UITestFakePhotoCapture", "-UITestFakePitch", "5", "-printBaseURL", Self.stubHost, "-printAPIToken", Self.stubToken])
        app.buttons["photoPrintButton"].tap()
        let capture = app.buttons["takePhotoAndPrintButton"]
        XCTAssertTrue(capture.waitForExistence(timeout: 5))
        capture.tap()

        let photo = app.images["uploadedPhotoPreview"]
        XCTAssertTrue(photo.waitForExistence(timeout: 15))
        let fileID = app.staticTexts["uploadedFileID"]
        XCTAssertTrue(fileID.label.hasSuffix("/photo"))
        XCTAssertTrue(app.buttons["Copy File ID"].exists)
        XCTAssertTrue(app.buttons["Copy S3 Link"].exists)
        XCTAssertFalse(app.buttons["printResultButton"].exists)
        savePrintScreenshot("s3-upload-preview", app: app)

        let jobID = try XCTUnwrap(fileID.label.split(separator: "/").first)
        var invalidate = URLRequest(url: try XCTUnwrap(URL(string: "\(Self.stubHost)/print/uploads/\(jobID)")))
        invalidate.setValue("Bearer \(Self.stubToken)", forHTTPHeaderField: "Authorization")
        let expired = expectation(description: "stub rotated signed GET to invalidate the preview URL")
        URLSession.shared.dataTask(with: invalidate) { _, response, _ in
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            expired.fulfill()
        }.resume()
        wait(for: [expired], timeout: 5)
        app.buttons["closePrintUploadPreview"].tap()
        let review = app.buttons["reviewPrintUpload"]
        XCTAssertTrue(review.waitForExistence(timeout: 5))
        review.tap()
        XCTAssertTrue(photo.waitForExistence(timeout: 15), "Preview did not recover from an expired signed GET")

        let confirm = app.buttons["confirmS3Print"]
        XCTAssertTrue(confirm.isEnabled)
        confirm.tap()

        let viewer = app.descendants(matching: .any)["stlViewer"].firstMatch
        XCTAssertTrue(viewer.waitForExistence(timeout: 25), "Downloaded STL did not render")
        XCTAssertTrue(app.buttons["Share STL"].exists)
        XCTAssertTrue(app.buttons["Save to My Scans"].exists)
        savePrintScreenshot("stl-3d-viewer", app: app)
        viewer.swipeLeft()
        savePrintScreenshot("stl-3d-viewer-orbit", app: app)
    }

    func testPhotoPrintRenewsExpiredUploadURLAndReuploadsMissingFile() throws {
        try requirePrintStub()
        try printPhoto(baseURL: Self.stubHost + "/compat-expire-drop")
        let received = try lastStubRequest()
        XCTAssertEqual(received["uploaded"] as? [String], ["photo", "depth", "depth_confidence"])
        let stats = try XCTUnwrap(received["upload_stats"] as? [String: Int])
        XCTAssertEqual(stats["rejected_puts"], 3, "each file's expired first URL should be refused once")
        XCTAssertEqual(stats["conflicts"], 1)
        XCTAssertEqual(stats["puts"], 4, "three files plus the one the server reported missing")
    }

    func testPhotoPrintFallsBackToMultipartWithoutSignedUploads() throws {
        try requirePrintStub()
        try printPhoto(baseURL: Self.stubHost + "/legacy")
        let received = try lastStubRequest()
        XCTAssertNil(received["uploaded"])
        XCTAssertEqual(received["fields"] as? [String], ["camera_transform", "depth", "depth_confidence", "depth_height", "depth_width", "height_mm", "image_orientation", "intrinsics", "job_id", "model_check", "object_points", "photo"])
    }

    func testPhotoPrintFallsBackToMultipartWhenStorageDeniesEveryUpload() throws {
        try requirePrintStub()
        try printPhoto(baseURL: Self.stubHost + "/deny")
        let received = try lastStubRequest()
        XCTAssertNil(received["uploaded"])
        XCTAssertTrue((received["fields"] as? [String])?.contains("photo") ?? false, "the photo should go in the multipart POST")
        let stats = try XCTUnwrap(received["upload_stats"] as? [String: Int])
        XCTAssertEqual(stats["puts"], 0)
        XCTAssertGreaterThan(stats["rejected_puts"] ?? 0, 0)
    }

    func testPhotoPrintFinishesAfterTheAppIsRelaunchedMidUpload() throws {
        try requirePrintStub()
        let arguments = ["-UITestFakePhotoCapture", "-UITestFakePitch", "5", "-printBaseURL", Self.stubHost + "/slow", "-printAPIToken", Self.stubToken]
        let app = launch(arguments)
        app.buttons["photoPrintButton"].tap()
        XCTAssertTrue(app.buttons["takePhotoAndPrintButton"].waitForExistence(timeout: 5))
        app.buttons["takePhotoAndPrintButton"].tap()
        printAllowNotificationsIfAsked()
        let uploading = app.staticTexts.containing(NSPredicate(format: "label CONTAINS 'Uploading'")).firstMatch
        XCTAssertTrue(uploading.waitForExistence(timeout: 10), "the print never started uploading")
        let percent = app.staticTexts["printPercent"]
        let transferred = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == true AND label != %@", "0%"), object: percent)
        XCTAssertEqual(XCTWaiter.wait(for: [transferred], timeout: 10), .completed, "no upload bytes were sent before relaunch")
        app.terminate()

        app.launchArguments = arguments
        app.launch()
        XCTAssertTrue(app.scrollViews["printJobBanner"].waitForExistence(timeout: 30), "the print job was not restored after relaunch")
        let preview = app.images["uploadedPhotoPreview"]
        let deadline = Date().addingTimeInterval(120)
        while !preview.exists, Date() < deadline {
            // The resumed print asks for notifications first; its upload waits for the answer.
            printAllowNotificationsIfAsked()
            _ = preview.waitForExistence(timeout: 2)
        }
        let stage = app.staticTexts["printStage"].firstMatch
        XCTAssertTrue(preview.exists, "the relaunched print did not finish uploading; stage: \(stage.exists ? stage.label : "none")")
        XCTAssertFalse(app.staticTexts.containing(NSPredicate(format: "label CONTAINS 'Lost contact'")).firstMatch.exists)
        app.buttons["confirmS3Print"].tap()
        XCTAssertTrue(app.descendants(matching: .any)["stlViewer"].firstMatch.waitForExistence(timeout: 45), "the relaunched print did not finish")
        attachScreenshot(app, name: "relaunched-print-finished")
        let received = try lastStubRequest()
        XCTAssertEqual(received["uploaded"] as? [String], ["photo", "depth", "depth_confidence"])
    }

    /// Answers the system notification prompt; its button labels follow the device language.
    private func printAllowNotificationsIfAsked() {
        let alert = XCUIApplication(bundleIdentifier: "com.apple.springboard").alerts.firstMatch
        guard alert.waitForExistence(timeout: 2) else { return }
        let buttons = alert.buttons
        guard buttons.count >= 2 else {
            if buttons.count == 1 { buttons.firstMatch.tap() }
            return
        }
        // "Don't Allow" comes first and "Allow" second, whatever the language.
        buttons.element(boundBy: 1).tap()
    }

    private func printPhoto(baseURL: String) throws {
        let app = launch(["-UITestFakePhotoCapture", "-UITestFakePitch", "5", "-printBaseURL", baseURL,
                          "-printAPIToken", Self.stubToken, "-printOptimise", "NO"])
        app.buttons["photoPrintButton"].tap()
        XCTAssertTrue(app.buttons["takePhotoAndPrintButton"].waitForExistence(timeout: 5))
        app.buttons["takePhotoAndPrintButton"].tap()
        tapSharePrintResult(in: app, timeout: 20)
        XCTAssertTrue(app.otherElements["ActivityListView"].waitForExistence(timeout: 15), "STL share sheet did not open")
        XCTAssertFalse(app.alerts["Couldn't print photo"].exists)
    }

    func testPhotoCheckFlagsSteepShotAndCanPrintAnyway() throws {
        try requirePrintStub()
        let app = launch(["-UITestFakePhotoCapture", "-UITestFakePitch", "50", "-printBaseURL", Self.stubURL, "-printAPIToken", Self.stubToken])
        startPhotoPrint(in: app)

        let alert = app.alerts["Retake the photo?"]
        XCTAssertTrue(alert.waitForExistence(timeout: 15), "Steep shot was not flagged")
        XCTAssertTrue(alert.staticTexts.containing(NSPredicate(format: "label CONTAINS '50° down'")).firstMatch.exists)
        saveScreenshot(app, name: "photo-check-steep-flagged")

        alert.buttons["Retake"].tap()
        XCTAssertFalse(alert.exists)
        let capture = app.buttons["takePhotoAndPrintButton"]
        XCTAssertTrue(capture.isEnabled)

        capture.tap()
        XCTAssertTrue(alert.waitForExistence(timeout: 15))
        alert.buttons["Print Anyway"].tap()
        tapSharePrintResult(in: app, timeout: 30)
        XCTAssertTrue(app.otherElements["ActivityListView"].waitForExistence(timeout: 15), "Print anyway did not print")
    }

    func testPhotoCheckPassesLevelShot() throws {
        try requirePrintStub()
        let app = launch(["-UITestFakePhotoCapture", "-UITestFakePitch", "5", "-printBaseURL", Self.stubURL, "-printAPIToken", Self.stubToken])
        startPhotoPrint(in: app)

        let result = app.buttons["printResultButton"]
        XCTAssertTrue(result.waitForExistence(timeout: 15), "Level shot did not go straight to print")
        XCTAssertFalse(app.alerts["Retake the photo?"].exists)
        saveScreenshot(app, name: "photo-check-level-passed")
    }

    /// Attaches a screenshot; with `TEST_RUNNER_SHOT_DIR` set it is also written there as `<name>.png`.
    private func saveScreenshot(_ app: XCUIApplication, name: String) {
        let screenshot = app.screenshot()
        let attachment = XCTAttachment(screenshot: screenshot)
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
        if let dir = ProcessInfo.processInfo.environment["SHOT_DIR"] {
            try? screenshot.pngRepresentation.write(to: URL(fileURLWithPath: dir).appendingPathComponent("\(name).png"))
        }
    }

    func testFaceScanExplainsMissingTrueDepth() {
        let app = launch(["-UITestForceUnsupported"])
        app.buttons["faceScanButton"].tap()
        XCTAssertTrue(app.staticTexts["Face Scan Unavailable"].waitForExistence(timeout: 5))
        app.buttons["closeButton"].tap()
        XCTAssertTrue(app.buttons["faceScanButton"].waitForExistence(timeout: 5))
    }

    /// Needs the stub server: `python3 scripts/print_stub.py` (port 8765).
    func testFaceScanUploadsFaceDepthAndOpensBustSTL() throws {
        try requirePrintStub()
        let app = launch(["-UITestFakeFaceCapture", "-printBaseURL", Self.stubURL, "-printAPIToken", Self.stubToken], inspectSharedSTL: true)
        app.buttons["faceScanButton"].tap()

        let height = app.staticTexts["bustHeight"]
        XCTAssertTrue(height.waitForExistence(timeout: 5))
        XCTAssertEqual(height.label, "Bust height: 100 mm")
        app.steppers["bustHeightStepper"].buttons.element(boundBy: 1).tap()
        XCTAssertEqual(height.label, "Bust height: 110 mm")
        tapCaptureFace(in: app)

        assertShareSheet(in: app, filenamePrefix: "Face ", errorAlert: "Couldn't print face", timeout: 15)
        attachScreenshot(app, name: "face-stl")

        let last = try lastStubRequest()
        XCTAssertEqual(last["mode"] as? String, "face")
        XCTAssertEqual(last["depth_width"] as? Int, 64)
        XCTAssertEqual(last["depth_height"] as? Int, 48)
        XCTAssertEqual(last["face_vertex_count"] as? Int, 4)
        XCTAssertEqual(last["height_mm"] as? Double, 110)
        XCTAssertEqual((last["face_transform"] as? [Double])?.count, 16)
        XCTAssertNotNil(last["depth_intrinsics"] as? [String: Any])
    }

    /// Turn-your-head capture: the fake head looks front, then turns to ±30° and ±60°, and all five views go up.
    func testTurnHeadFaceScanUploadsEveryView() throws {
        try requirePrintStub()
        let app = launch(["-UITestFakeFaceCapture", "-faceTurnHeadCapture", "YES", "-printBaseURL", Self.stubURL, "-printAPIToken", Self.stubToken], inspectSharedSTL: true)
        app.buttons["faceScanButton"].tap()
        XCTAssertTrue(app.buttons["Start Face Scan"].waitForExistence(timeout: 5))
        tapCaptureFace(in: app)

        assertShareSheet(in: app, filenamePrefix: "Face ", errorAlert: "Couldn't print face", timeout: 30)
        attachScreenshot(app, name: "face-turn-head-stl")

        let last = try lastStubRequest()
        XCTAssertEqual(last["mode"] as? String, "face")
        XCTAssertEqual(last["view_count"] as? Int, 5)
        let views = try XCTUnwrap(last["views"] as? [[String: Any]])
        XCTAssertEqual(views.compactMap { $0["yaw_deg"] as? Double }, [30, 60, -30, -60])
        XCTAssertEqual(views.compactMap { $0["depth_width"] as? Int }, [64, 64, 64, 64])
        XCTAssertTrue(views.allSatisfy { ($0["face_transform"] as? [Double])?.count == 16 })
    }

    /// Print Now finishes a turn-your-head scan early with only the views captured so far.
    func testTurnHeadFaceScanCanPrintEarly() throws {
        try requirePrintStub()
        let app = launch(["-UITestFakeFaceCapture", "-UITestFakeFaceNoTurn", "-faceTurnHeadCapture", "YES", "-printBaseURL", Self.stubURL, "-printAPIToken", Self.stubToken], inspectSharedSTL: true)
        app.buttons["faceScanButton"].tap()
        tapCaptureFace(in: app)

        let progress = app.staticTexts["faceViewProgress"]
        XCTAssertTrue(progress.waitForExistence(timeout: 5))
        XCTAssertEqual(progress.label, "1 of 5 views")
        XCTAssertTrue(app.staticTexts["Slowly turn your head to the left."].exists)
        attachScreenshot(app, name: "face-turn-head-guide")
        let printNow = app.buttons["printNowButton"]
        XCTAssertTrue(printNow.isEnabled)
        printNow.tap()

        assertShareSheet(in: app, filenamePrefix: "Face ", errorAlert: "Couldn't print face", timeout: 15)
        let last = try lastStubRequest()
        XCTAssertEqual(last["mode"] as? String, "face")
        XCTAssertNil(last["view_count"])
        XCTAssertFalse((last["fields"] as? [String] ?? []).contains { $0.hasPrefix("view_") })
    }

    func testTurnHeadCaptureIsOffByDefaultInSettings() {
        let app = launch(["-faceTurnHeadCapture", "NO"])
        app.buttons["settingsButton"].tap()
        let toggle = app.switches["faceTurnHeadToggle"]
        XCTAssertTrue(toggle.waitForExistence(timeout: 5))
        XCTAssertEqual(toggle.value as? String, "0")
    }

    func testFacePrintCanBeSavedToMyScans() throws {
        try requirePrintStub()
        let app = launch(["-UITestResetScans", "-UITestFakeFaceCapture", "-printBaseURL", Self.stubURL, "-printAPIToken", Self.stubToken])
        app.buttons["faceScanButton"].tap()
        tapCaptureFace(in: app)

        openPrintResult(in: app, timeout: 15)
        let save = app.buttons["Save to My Scans"]
        XCTAssertTrue(save.waitForExistence(timeout: 15))
        save.tap()
        XCTAssertTrue(app.staticTexts["Saved to My Scans"].waitForExistence(timeout: 5))
        app.buttons["Done"].tap()
        app.buttons["closeButton"].tap()
        openMyScans(in: app)
        XCTAssertTrue(app.staticTexts["Face Prints"].waitForExistence(timeout: 5))
        app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'scan-Face '")).firstMatch.tap()

        let fileName = app.staticTexts["savedSTLFilename"]
        XCTAssertTrue(fileName.waitForExistence(timeout: 5))
        XCTAssertTrue(fileName.label.hasSuffix(".stl"))
        XCTAssertFalse(app.buttons["Preview USDZ"].exists)
    }

    func testPhotoPrintCanBeSavedAsAStandaloneSTL() throws {
        try requirePrintStub()
        let app = launch(["-UITestFakePhotoCapture", "-UITestFakePitch", "5", "-printBaseURL", Self.stubURL, "-printAPIToken", Self.stubToken])
        startPhotoPrint(in: app)

        openPrintResult(in: app, timeout: 30)
        let save = app.buttons["Save to My Scans"]
        XCTAssertTrue(save.waitForExistence(timeout: 15))
        save.tap()
        XCTAssertTrue(app.staticTexts["Saved to My Scans"].waitForExistence(timeout: 5))
        app.buttons["Done"].tap()
        app.buttons["closeButton"].tap()
        openMyScans(in: app)
        XCTAssertTrue(app.staticTexts["Photo Prints"].waitForExistence(timeout: 5))
        let photoPrint = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'scan-Photo '")).firstMatch
        photoPrint.tap()

        let fileName = app.staticTexts["savedSTLFilename"]
        XCTAssertTrue(fileName.waitForExistence(timeout: 5))
        XCTAssertTrue(fileName.label.hasSuffix(".stl"))
        XCTAssertFalse(app.buttons["Preview USDZ"].exists)
        XCTAssertTrue(app.buttons["Share STL"].exists)
    }

    func testPrintWithWrongTokenAsksToCheckSettings() throws {
        try requirePrintStub()
        let app = launch(["-UITestSeedSampleScans", "-printBaseURL", Self.stubURL, "-printAPIToken", "wrong"])
        openMyScans(in: app)
        let printButton = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'print-Room '")).firstMatch
        XCTAssertTrue(printButton.waitForExistence(timeout: 5))
        printButton.tap()

        XCTAssertTrue(app.staticTexts["printError"].waitForExistence(timeout: 15))
        XCTAssertTrue(app.staticTexts["printError"].label.contains("print token in Settings"))
    }

    /// Runs against the deployed endpoint only when `TEST_RUNNER_PRINT_LIVE_URL` and `TEST_RUNNER_PRINT_LIVE_TOKEN` are set for `xcodebuild test`.
    func testLivePrintScanAndPhoto() throws {
        let environment = ProcessInfo.processInfo.environment
        guard let url = environment["PRINT_LIVE_URL"], let token = environment["PRINT_LIVE_TOKEN"], !url.isEmpty, !token.isEmpty else {
            throw XCTSkip("set TEST_RUNNER_PRINT_LIVE_URL and TEST_RUNNER_PRINT_LIVE_TOKEN to test the live endpoint")
        }
        let app = launch(["-UITestSeedSampleScans", "-UITestFakePhotoCapture", "-UITestFakePitch", "5", "-printBaseURL", url, "-printAPIToken", token], inspectSharedSTL: true)

        openMyScans(in: app)
        let printButton = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'print-Object '")).firstMatch
        XCTAssertTrue(printButton.waitForExistence(timeout: 5))
        let scanName = String(printButton.identifier.dropFirst("print-".count))
        printButton.tap()
        submitLiveUpload(in: app)
        assertLiveSTLViewer(in: app)
        assertShareSheet(in: app, filenamePrefix: scanName, errorAlert: "Couldn't print scan", timeout: 360, viewerOpen: true)
        attachScreenshot(app, name: "live-scan-stl")
        app.otherElements["ActivityListView"].buttons["header.closeButton"].firstMatch.tapIfExists()
        app.swipeDown(velocity: .fast)
        app.buttons["Done"].tapIfExists()

        app.buttons["Dismiss"].firstMatch.tap()
        XCTAssertFalse(app.buttons["printResultButton"].firstMatch.exists)

        app.navigationBars.buttons.element(boundBy: 0).tap()
        app.buttons["photoPrintButton"].tap()
        XCTAssertTrue(app.staticTexts["photoHeight"].waitForExistence(timeout: 5))
        let uploadStarted = Date()
        app.buttons["takePhotoAndPrintButton"].tap()
        XCTAssertTrue(app.images["uploadedPhotoPreview"].waitForExistence(timeout: 120), "Live S3 preview did not load")
        let fileID = app.staticTexts["uploadedFileID"].label
        let jobID = try XCTUnwrap(fileID.split(separator: "/").compactMap { UUID(uuidString: String($0)) }.first)
        print("[live print] S3 photo preview loaded in \(Int(Date().timeIntervalSince(uploadStarted))) s")
        savePrintScreenshot("live-s3-upload-preview", app: app)
        let printStarted = Date()
        submitLiveUpload(in: app)
        assertLiveSTLViewer(in: app)
        print("[live print] STL viewer opened in \(Int(Date().timeIntervalSince(printStarted))) s after confirmation")
        savePrintScreenshot("live-stl-3d-viewer", app: app)
        try assertLiveSTLLink(baseURL: url, token: token, jobID: jobID)
        assertShareSheet(in: app, filenamePrefix: "Photo ", errorAlert: "Couldn't print photo", timeout: 360, viewerOpen: true)
        attachScreenshot(app, name: "live-photo-stl")
    }

    private func submitLiveUpload(in app: XCUIApplication) {
        let confirm = app.buttons["confirmS3Print"]
        XCTAssertTrue(confirm.waitForExistence(timeout: 120), "Live S3 upload did not reach confirmation")
        confirm.tap()
    }

    private func assertLiveSTLViewer(in app: XCUIApplication) {
        let viewer = app.descendants(matching: .any)["stlViewer"].firstMatch
        XCTAssertTrue(viewer.waitForExistence(timeout: 360), "Live STL did not open in the 3D viewer")
    }

    private func assertLiveSTLLink(baseURL: String, token: String, jobID: UUID) throws {
        let endpoint = try XCTUnwrap(URL(string: baseURL)).appendingPathComponent("print").appendingPathComponent(jobID.uuidString)
        var request = URLRequest(url: endpoint)
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/x-ndjson", forHTTPHeaderField: "Accept")
        let replay = expectation(description: "live done event includes a signed STL")
        URLSession.shared.dataTask(with: request) { data, response, _ in
            defer { replay.fulfill() }
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            let events = String(decoding: data ?? Data(), as: UTF8.self).split(whereSeparator: \.isNewline)
            let done = events.compactMap { try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any] }
                .first { $0["type"] as? String == "done" }
            if let link = done?["stl_url"] as? String, URL(string: link)?.scheme == "https" {
                print("[live print] replayed done event included stl_url")
            } else {
                XCTFail("The live done event did not include a signed STL URL")
            }
        }.resume()
        wait(for: [replay], timeout: 60)
    }

    /// Finished print jobs in the banner can cover the My Scans row, so dismiss them first.
    private func openMyScans(in app: XCUIApplication) {
        for _ in 0..<5 where app.buttons["Dismiss"].firstMatch.exists {
            app.buttons["Dismiss"].firstMatch.tap()
        }
        app.buttons["myScansLink"].tap()
    }

    /// Runs a fake face capture against the deployed endpoint only when `TEST_RUNNER_PRINT_LIVE_URL` and `TEST_RUNNER_PRINT_LIVE_TOKEN` are set.
    func testLiveFacePrint() throws {
        let environment = ProcessInfo.processInfo.environment
        guard let url = environment["PRINT_LIVE_URL"], let token = environment["PRINT_LIVE_TOKEN"], !url.isEmpty, !token.isEmpty else {
            throw XCTSkip("set TEST_RUNNER_PRINT_LIVE_URL and TEST_RUNNER_PRINT_LIVE_TOKEN to test the live endpoint")
        }
        let app = launch(["-UITestResetScans", "-UITestFakeFaceCapture", "-printBaseURL", url, "-printAPIToken", token])
        app.buttons["faceScanButton"].tap()
        XCTAssertTrue(app.staticTexts["bustHeight"].waitForExistence(timeout: 5))
        tapCaptureFace(in: app)
        submitLiveUpload(in: app)
        assertLiveSTLViewer(in: app)
        let save = app.buttons["Save to My Scans"]
        XCTAssertTrue(save.waitForExistence(timeout: 15))
        attachScreenshot(app, name: "live-face-stl")
        save.tap()
        XCTAssertTrue(app.staticTexts["Saved to My Scans"].waitForExistence(timeout: 5))
    }

    private func startObjectScanFromGuide(in app: XCUIApplication) {
        app.buttons["objectScanButton"].tap()
        let guide = app.navigationBars["How to scan"]
        XCTAssertTrue(guide.waitForExistence(timeout: 10), "Object Scan guide did not open")
        let skip = guide.buttons["guideSkipButton"]
        waitUntilTappable(skip, message: "Object Scan guide Skip was not tappable")
        skip.tap()
        captureWaitForGuideToClose(in: app)
    }

    /// Skip swaps the guide for the capture screen. A predicate expectation over the guide's
    /// navigation bar can keep re-reading the old accessibility snapshot on a loaded simulator,
    /// so poll the live element to non-existence, then wait for the capture screen's top bar.
    private func captureWaitForGuideToClose(in app: XCUIApplication) {
        let guide = app.navigationBars["How to scan"]
        XCTAssertTrue(guide.waitForNonExistence(timeout: 60),
                      "Object Scan guide did not close after Skip: \(app.debugDescription)")
        XCTAssertTrue(app.buttons["How to scan"].waitForExistence(timeout: 10),
                      "Object Scan capture screen did not appear after Skip: \(app.debugDescription)")
    }

    private func waitUntilTappable(_ button: XCUIElement, message: String) {
        XCTAssertTrue(button.waitForExistence(timeout: 5), message)
        let ready = XCTNSPredicateExpectation(predicate: NSPredicate(format: "isEnabled == true AND isHittable == true"), object: button)
        XCTAssertEqual(XCTWaiter.wait(for: [ready], timeout: 10), .completed, message)
    }

    private func startPhotoPrint(in app: XCUIApplication) {
        app.buttons["photoPrintButton"].tap()
        XCTAssertTrue(app.navigationBars["Photo Print"].waitForExistence(timeout: 10))
        let capture = app.buttons["takePhotoAndPrintButton"]
        let ready = XCTNSPredicateExpectation(predicate: NSPredicate(format: "isEnabled == true AND isHittable == true"), object: capture)
        XCTAssertEqual(XCTWaiter.wait(for: [ready], timeout: 10), .completed, "Photo capture was not tappable")
        capture.tap()
    }

    /// The capture button stays disabled until the (fake) face is detected, and a tap before then does nothing.
    private func tapCaptureFace(in app: XCUIApplication) {
        let capture = app.buttons["captureFaceButton"]
        XCTAssertTrue(capture.waitForExistence(timeout: 5))
        let enabled = XCTNSPredicateExpectation(predicate: NSPredicate(format: "isEnabled == true"), object: capture)
        XCTAssertEqual(XCTWaiter.wait(for: [enabled], timeout: 10), .completed, "No face detected")
        capture.tap()
    }

    /// Waits for a print job in the banner to finish, then opens its Save / Share sheet.
    private func openPrintResult(in app: XCUIApplication, timeout: TimeInterval) {
        let result = app.buttons["printResultButton"].firstMatch
        let error = app.staticTexts["printError"].firstMatch
        let ready = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            result.exists || error.exists
        }, object: nil)
        _ = XCTWaiter.wait(for: [ready], timeout: timeout)
        guard result.exists else {
            let stage = app.staticTexts["printStage"].firstMatch
            let review = app.buttons["reviewPrintUpload"].firstMatch
            if error.exists {
                XCTFail("Print job failed: \(error.label)")
            } else if review.exists {
                XCTFail("Print job is waiting for upload confirmation")
            } else if stage.exists {
                XCTFail("Print job did not finish within \(Int(timeout)) s; last stage: \(stage.label)")
            } else {
                XCTFail("No print job was visible after \(Int(timeout)) s")
            }
            return
        }
        result.tap()
    }

    private func tapSharePrintResult(in app: XCUIApplication, timeout: TimeInterval) {
        openPrintResult(in: app, timeout: timeout)
        let share = app.buttons["Share STL"]
        XCTAssertTrue(share.waitForExistence(timeout: 5), "Print result did not open")
        share.tap()
    }

    private func assertShareSheet(in app: XCUIApplication, filenamePrefix: String, errorAlert: String, timeout: TimeInterval, viewerOpen: Bool = false) {
        if !viewerOpen { openPrintResult(in: app, timeout: timeout) }
        XCTAssertTrue(app.navigationBars["STL Ready"].waitForExistence(timeout: 5))
        let file = app.staticTexts["printResultFilename"]
        XCTAssertTrue(file.waitForExistence(timeout: 5), "The STL viewer did not show a file")
        let filename = file.label
        XCTAssertTrue(filename.hasPrefix(filenamePrefix) && filename.hasSuffix(".stl"), "Unexpected STL in the viewer: \(filename)")
        let share = app.buttons["Share STL"]
        waitUntilTappable(share, message: "Share STL was not tappable")
        share.tap()
        let shareSheet = shareWaitForSheet(in: app, errorAlert: errorAlert, timeout: timeout)
        guard shareSheet.exists else { return }
        let inspection = shareWaitForInspection(in: shareSheet)
        XCTAssertEqual(inspection.label, "Verify shared STL: \(filename)")
    }

    /// Waits for the system share sheet, or fails with the print error alert that replaced it.
    private func shareWaitForSheet(in app: XCUIApplication, errorAlert: String, timeout: TimeInterval) -> XCUIElement {
        let shareSheet = app.otherElements["ActivityListView"]
        let alert = app.alerts[errorAlert]
        let ready = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            shareSheet.exists || alert.exists
        }, object: nil)
        _ = XCTWaiter.wait(for: [ready], timeout: timeout)
        if alert.exists {
            XCTFail("\(errorAlert): \(alert.staticTexts.allElementsBoundByIndex.map(\.label).joined(separator: " "))")
        } else {
            XCTAssertTrue(shareSheet.exists, "STL share sheet did not open within \(Int(timeout)) s")
        }
        return shareSheet
    }

    /// The inspection activity is added after the sheet opens, so wait for its label instead of querying once.
    private func shareWaitForInspection(in shareSheet: XCUIElement, timeout: TimeInterval = 60) -> XCUIElement {
        let inspection = shareSheet.descendants(matching: .any)
            .matching(NSPredicate(format: "label BEGINSWITH %@", "Verify shared STL: ")).firstMatch
        let appeared = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == true"), object: inspection)
        XCTAssertEqual(XCTWaiter.wait(for: [appeared], timeout: timeout), .completed,
                       "Share sheet did not receive a readable STL: \(shareSheet.debugDescription)")
        return inspection
    }

    /// A result List only builds visible rows, so keep swiping while waiting for one below the fold.
    private func retakeScrollUntilVisible(_ element: XCUIElement, in app: XCUIApplication, timeout: TimeInterval) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        repeat {
            if element.waitForExistence(timeout: min(5, max(deadline.timeIntervalSinceNow, 0))) { return true }
            app.swipeUp()
        } while Date() < deadline
        return element.exists
    }

    private func attachScreenshot(_ app: XCUIApplication, name: String) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    private func lastStubRequest() throws -> [String: Any] {
        let done = expectation(description: "stub last request")
        var body = Data()
        URLSession.shared.dataTask(with: URL(string: "\(Self.stubHost)/last")!) { data, _, _ in
            body = data ?? Data()
            done.fulfill()
        }.resume()
        wait(for: [done], timeout: 5)
        return try XCTUnwrap(JSONSerialization.jsonObject(with: body) as? [String: Any], "GET /last returned no JSON")
    }

    private static let stubHost = ProcessInfo.processInfo.environment["PRINT_STUB_URL"] ?? "http://127.0.0.1:8765"
    private static let stubURL = stubHost + "/compat"
    private static let stubToken = "stub-token"

    private func requirePrintStub() throws {
        let done = expectation(description: "stub health check")
        var reachable = false
        URLSession.shared.dataTask(with: URL(string: "\(Self.stubHost)/health")!) { _, response, _ in
            reachable = (response as? HTTPURLResponse)?.statusCode == 200
            done.fulfill()
        }.resume()
        wait(for: [done], timeout: 5)
        guard reachable else {
            XCTFail("Print stub isn't running at \(Self.stubHost); start it with `python3 scripts/print_stub.py --token stub-token`.")
            throw XCTSkip("print stub not running")
        }
    }
}

private extension XCUIElement {
    func tapIfExists() {
        if exists { tap() }
    }
}
