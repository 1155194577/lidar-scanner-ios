import XCTest
@testable import LidarScanner

@MainActor
final class ScanStoreTests: XCTestCase {
    private var directory: URL!

    override func setUp() async throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: directory)
    }

    func testSketchColourCompanionSurvivesReloadAndIsDeletedWithSTL() throws {
        let store = ScanStore(directory: directory)
        let source = directory.appendingPathComponent("Sketch result.stl")
        try Data("stl".utf8).write(to: source)
        let colourData = Data("glb".utf8)
        try colourData.write(to: source.colourSidecar)
        try store.savePrint(source, kind: .sketch)
        let reopened = ScanStore(directory: directory)
        let scan = try XCTUnwrap(reopened.scans(of: .sketch).first)
        let colour = try XCTUnwrap(scan.printedColourURL)
        XCTAssertEqual(try Data(contentsOf: colour), colourData)
        XCTAssertEqual(scan.onlineShareFiles, [scan.url, colour])
        XCTAssertNil(scan.optionalShareSTL)
        try reopened.delete(scan)
        XCTAssertFalse(FileManager.default.fileExists(atPath: colour.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: scan.url.path))
    }

    func testCreatesDirectoryAndStartsEmpty() {
        let store = ScanStore(directory: directory)
        XCTAssertTrue(FileManager.default.fileExists(atPath: directory.path))
        XCTAssertTrue(store.scans.isEmpty)
    }

    func testNewScanURLIsUniqueAndNamedByKind() throws {
        let store = ScanStore(directory: directory)
        let date = Date(timeIntervalSince1970: 0)
        let first = store.newScanURL(kind: .room, date: date)
        XCTAssertTrue(first.lastPathComponent.hasPrefix("Room "))
        XCTAssertEqual(first.pathExtension, "usdz")
        try Data().write(to: first)
        let second = store.newScanURL(kind: .room, date: date)
        XCTAssertNotEqual(first, second)
        XCTAssertTrue(second.lastPathComponent.hasSuffix(" (2).usdz"))
    }

    func testReloadListsOnlyUSDZFilesWithKinds() throws {
        let store = ScanStore(directory: directory)
        try Data().write(to: store.newScanURL(kind: .room))
        try Data().write(to: store.newScanURL(kind: .object))
        let spaceURL = store.newScanURL(kind: .space)
        try Data().write(to: spaceURL)
        try Data().write(to: directory.appendingPathComponent("notes.txt"))
        store.reload()
        XCTAssertEqual(store.scans.count, 3)
        XCTAssertEqual(store.scans(of: .room).count, 1)
        XCTAssertEqual(store.scans(of: .object).count, 1)
        XCTAssertEqual(store.scans(of: .space).map(\.url), [spaceURL])
    }

    func testDeleteRemovesFile() throws {
        let store = ScanStore(directory: directory)
        store.seedSamples()
        XCTAssertEqual(store.scans.count, 2)
        let scan = try XCTUnwrap(store.scans.first)
        try store.delete(scan)
        XCTAssertFalse(FileManager.default.fileExists(atPath: scan.url.path))
        XCTAssertEqual(store.scans.count, 1)
        store.deleteAll()
        XCTAssertTrue(store.scans.isEmpty)
    }

    func testShowcaseAnnotationsFollowRoomScanThroughRenameAndDeletion() throws {
        let store = ScanStore(directory: directory)
        store.seedSamples()
        let room = try XCTUnwrap(store.scans(of: .room).first)
        let annotation = WebShowcaseBundle.Annotation(kind: .wall, center: .zero, size: SIMD3(4, 3, 0))
        try WebShowcaseExporter.saveAnnotations([annotation], in: room.url)
        let renamed = directory.appendingPathComponent("Room Renamed.usdz")
        try FileManager.default.moveItem(at: room.url, to: renamed)
        store.reload()
        XCTAssertEqual(store.scans(of: .room).count, 1)
        let renamedScan = try XCTUnwrap(store.scans(of: .room).first)
        XCTAssertEqual(renamedScan.url, renamed)
        XCTAssertEqual(WebShowcaseExporter.annotations(in: renamedScan.url), [annotation])
        try store.delete(renamedScan)
        XCTAssertEqual(WebShowcaseExporter.annotations(in: renamed), [])
        XCTAssertFalse(try FileManager.default.contentsOfDirectory(atPath: directory.path)
            .contains { $0.hasPrefix("Room ") })
    }

    func testSplatStorageSkipsUnrelatedPLYsAndDeletesOnlyTheSplat() throws {
        let store = ScanStore(directory: directory)
        let source = directory.appendingPathComponent("brush.ply")
        let data = Data("ply".utf8)
        try data.write(to: source)
        let date = Date(timeIntervalSince1970: 0)
        let saved = try store.saveSplat(source, date: date)
        XCTAssertTrue(saved.lastPathComponent.hasPrefix("Splat "))
        XCTAssertEqual(saved.pathExtension, "ply")
        XCTAssertNotEqual(try store.saveSplat(source, date: date), saved)
        let reopened = ScanStore(directory: directory)
        XCTAssertEqual(reopened.scans.count, 2)
        let scan = try XCTUnwrap(reopened.scans(of: .splat).first { $0.url == saved })
        XCTAssertEqual(try Data(contentsOf: scan.url), data)
        XCTAssertNil(scan.printedSTLURL)
        try reopened.delete(scan)
        XCTAssertTrue(FileManager.default.fileExists(atPath: source.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: saved.path))
    }

    func testCapturedPointsStayWithSpaceScanAndAreRemovedWhenDeleted() throws {
        let store = ScanStore(directory: directory)
        let source = store.newScanURL(kind: .space)
        try Data().write(to: source)
        let capture = try XCTUnwrap(PointCloudWriter.captureURL(for: source))
        let points = [ScanPoint(position: [1, 2, 3], classification: 2)]
        try PointCloudWriter.writeCapture(points, to: capture)

        let renamed = directory.appendingPathComponent("Renamed.usdz")
        try FileManager.default.moveItem(at: source, to: renamed)
        let reloaded = ScanStore(directory: directory)
        XCTAssertEqual(reloaded.scans.map(\.url), [renamed])
        XCTAssertEqual(try PointCloudWriter.readCapture(at: capture), points)
        let restored = directory.appendingPathComponent("Restored.usdz")
        try FileManager.default.copyItem(at: renamed, to: restored)
        reloaded.reload()

        try reloaded.delete(XCTUnwrap(reloaded.scans.first { $0.url == renamed }))
        XCTAssertTrue(FileManager.default.fileExists(atPath: capture.path))
        try reloaded.delete(XCTUnwrap(reloaded.scans.first { $0.url == restored }))
        XCTAssertFalse(FileManager.default.fileExists(atPath: capture.path))
    }

    func testDeleteRemovesPrintSidecarsSavedAfterScanWasLoaded() throws {
        let store = ScanStore(directory: directory)
        store.seedSamples()
        let scan = try XCTUnwrap(store.scans(of: .room).first)
        XCTAssertNil(scan.printedSTLURL)

        let source = directory.appendingPathComponent("server-download.stl")
        try Data("solid".utf8).write(to: source)
        try Data("START_PRINT".utf8).write(to: source.gcodeSidecar)
        try store.savePrintedSTL(source, for: scan)
        let updated = try XCTUnwrap(store.scans(of: .room).first)
        let stl = try XCTUnwrap(updated.printedSTLURL)
        let gcode = try XCTUnwrap(updated.printedGCodeURL)

        try store.delete(scan)

        XCTAssertFalse(FileManager.default.fileExists(atPath: scan.url.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: stl.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: gcode.path))
    }

    func testDeletePreservesIndependentGCodeWhenScanHasNoSTL() throws {
        let store = ScanStore(directory: directory)
        let chair = directory.appendingPathComponent("Chair.usdz")
        let gcode = directory.appendingPathComponent("Chair.gcode")
        let slicerOutput = Data("START_PRINT".utf8)
        try Data().write(to: chair)
        try slicerOutput.write(to: gcode)
        store.reload()
        let scan = try XCTUnwrap(store.scans(of: .object).first)
        XCTAssertNil(scan.printedSTLURL)

        try store.delete(scan)

        XCTAssertFalse(FileManager.default.fileExists(atPath: chair.path))
        XCTAssertEqual(try Data(contentsOf: gcode), slicerOutput)
    }

    func testPrintedSTLStaysWithItsScanAcrossReloadAndCanBeReplaced() throws {
        let store = ScanStore(directory: directory)
        store.seedSamples()
        let scan = try XCTUnwrap(store.scans(of: .room).first)
        let model = scan.url.deletingPathExtension().appendingPathExtension("stl")
        let source = directory.appendingPathComponent("server-download.tmp")
        let originalScan = try Data(contentsOf: scan.url)
        let firstPrint = Data("first STL".utf8)
        try firstPrint.write(to: source)
        try store.savePrintedSTL(source, for: scan)

        let reloaded = ScanStore(directory: directory)
        XCTAssertEqual(reloaded.scans(of: .room).first?.printedSTLURL, model)
        XCTAssertEqual(reloaded.scans(of: .room).first?.onlineShareFiles, [scan.url])
        XCTAssertEqual(reloaded.scans(of: .room).first?.optionalShareSTL, model)
        XCTAssertNil(reloaded.scans(of: .object).first?.printedSTLURL)
        XCTAssertEqual(reloaded.scans.count, 2)
        XCTAssertEqual(try Data(contentsOf: model), firstPrint)

        let secondPrint = Data("second STL".utf8)
        try secondPrint.write(to: source)
        try reloaded.savePrintedSTL(source, for: scan)
        XCTAssertEqual(try Data(contentsOf: model), secondPrint)
        XCTAssertEqual(try Data(contentsOf: scan.url), originalScan)

        try reloaded.delete(scan)
        XCTAssertFalse(FileManager.default.fileExists(atPath: model.path))
    }

    func testFacePrintsAreSavedInTheirOwnSection() throws {
        let store = ScanStore(directory: directory)
        let source = directory.appendingPathComponent("Face sample.stl")
        try Data("face STL".utf8).write(to: source)
        try store.savePrint(source, kind: .face)

        let reloaded = ScanStore(directory: directory)
        XCTAssertEqual(reloaded.scans(of: .face).map(\.name), ["Face sample"])
        XCTAssertTrue(reloaded.scans(of: .photo).isEmpty)
        XCTAssertEqual(reloaded.scans(of: .face).first?.url.deletingLastPathComponent().lastPathComponent, "Face Prints")
        reloaded.deleteAll()
        XCTAssertTrue(reloaded.scans.isEmpty)
    }

    func testPhotoPrintsAreStandaloneAndDoNotOverwriteEachOther() throws {
        let store = ScanStore(directory: directory)
        let source = directory.appendingPathComponent("Photo sample.stl")
        let contents = Data("photo STL".utf8)
        try contents.write(to: source)
        try store.savePrint(source, kind: .photo)
        try store.savePrint(source, kind: .photo)

        let reloaded = ScanStore(directory: directory)
        let photos = reloaded.scans(of: .photo)
        XCTAssertEqual(photos.count, 2)
        XCTAssertEqual(Set(photos.map(\.name)), ["Photo sample", "Photo sample (2)"])
        for photo in photos {
            XCTAssertEqual(photo.printedSTLURL, photo.url)
            XCTAssertEqual(try Data(contentsOf: photo.url), contents)
        }
        reloaded.deleteAll()
        XCTAssertTrue(reloaded.scans.isEmpty)
        XCTAssertTrue(FileManager.default.fileExists(atPath: source.path))
    }

    func testServerGCodeTravelsWithTheSavedSTLAndIsDeletedWithIt() throws {
        let store = ScanStore(directory: directory)
        let work = directory.appendingPathComponent("work", isDirectory: true)
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        let source = work.appendingPathComponent("mug.stl")
        try Data("solid".utf8).write(to: source)
        try Data("START_PRINT".utf8).write(to: source.gcodeSidecar)
        try store.savePrint(source, kind: .photo)
        let saved = try XCTUnwrap(store.scans(of: .photo).first)
        XCTAssertEqual(saved.printedGCodeURL?.lastPathComponent, "mug.gcode")
        XCTAssertEqual(try Data(contentsOf: XCTUnwrap(saved.printedGCodeURL)), Data("START_PRINT".utf8))
        try store.delete(saved)
        XCTAssertFalse(FileManager.default.fileExists(atPath: saved.url.gcodeSidecar.path))

        try FileManager.default.removeItem(at: source.gcodeSidecar)
        try store.savePrint(source, kind: .photo)
        XCTAssertNil(try XCTUnwrap(store.scans(of: .photo).first).printedGCodeURL)
    }

    func testKindFromFileName() {
        XCTAssertEqual(ScanStore.kind(forFileName: "Room 2026-01-01.usdz"), .room)
        XCTAssertEqual(ScanStore.kind(forFileName: "Object 2026-01-01.usdz"), .object)
        XCTAssertEqual(ScanStore.kind(forFileName: "imported.usdz"), .object)
    }
}
