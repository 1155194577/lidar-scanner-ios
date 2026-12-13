import Foundation
import XCTest
@testable import LidarScanner

final class ScanShareServiceTests: XCTestCase {
    func testMultipartIncludesGLBAndUSDZWithoutLocalFilenames() throws {
        try withFiles { directory in
            let glb = directory.appendingPathComponent("original.GLB")
            let usdz = directory.appendingPathComponent("private capture.usdz")
            try Data("GLB payload".utf8).write(to: glb)
            try Data("USDZ payload".utf8).write(to: usdz)

            let body = try ScanShareService.multipart(files: [glb, usdz], boundary: "test-boundary")
            let text = String(decoding: body, as: UTF8.self)
            XCTAssertEqual(text, """
            --test-boundary\r
            Content-Disposition: form-data; name="glb"; filename="model.glb"\r
            Content-Type: application/octet-stream\r
            \r
            GLB payload\r
            --test-boundary\r
            Content-Disposition: form-data; name="usdz"; filename="model.usdz"\r
            Content-Type: application/octet-stream\r
            \r
            USDZ payload\r
            --test-boundary--\r

            """)
        }
    }

    func testRejectsDuplicateFormatsAndUnsupportedFiles() throws {
        try withFiles { directory in
            let stl = directory.appendingPathComponent("shape.stl")
            try Data([1]).write(to: stl)
            let zip = directory.appendingPathComponent("recording.zip")
            for files in [[stl, stl], [zip], []] {
                XCTAssertThrowsError(try ScanShareService.multipart(files: files, boundary: "boundary")) {
                    guard case ScanShareService.ShareError.invalidModel = $0 else { return XCTFail("Unexpected error: \($0)") }
                }
            }
        }
    }

    func testRejectsOversizedFileBeforeReading() throws {
        try withFiles { directory in
            let file = directory.appendingPathComponent("large.obj")
            try Data([0]).write(to: file)
            let handle = try FileHandle(forWritingTo: file)
            try handle.truncate(atOffset: 40 * 1024 * 1024)
            try handle.close()
            XCTAssertThrowsError(try ScanShareService.multipart(files: [file], boundary: "boundary")) {
                guard case ScanShareService.ShareError.tooLarge = $0 else { return XCTFail("Unexpected error: \($0)") }
            }
        }
    }

    func testRequiresHTTPSAndAnUploadToken() throws {
        XCTAssertThrowsError(try ScanShareService(baseURL: "http://example.com", token: "example")) {
            guard case ScanShareService.ShareError.invalidServer = $0 else { return XCTFail("Unexpected error: \($0)") }
        }
        XCTAssertThrowsError(try ScanShareService(baseURL: "https://example.com", token: " ")) {
            guard case ScanShareService.ShareError.missingToken = $0 else { return XCTFail("Unexpected error: \($0)") }
        }
    }

    func testOptionalSTLIsIncludedOnlyWhenMultipartBodyFits() throws {
        try withFiles { directory in
            let usdz = directory.appendingPathComponent("scan.usdz")
            let stl = directory.appendingPathComponent("print.stl")
            try Data("USDZ".utf8).write(to: usdz)
            try Data("STL".utf8).write(to: stl)
            let boundary = "boundary"
            let primary = try ScanShareService.multipart(files: [usdz], boundary: boundary)
            let combined = try ScanShareService.multipart(files: [usdz], optionalSTL: stl, boundary: boundary)
            XCTAssertTrue(String(decoding: combined, as: UTF8.self).contains("filename=\"model.stl\""))

            let oversized = directory.appendingPathComponent("oversized.stl")
            try Data("STL".utf8).write(to: oversized)
            let handle = try FileHandle(forWritingTo: oversized)
            try handle.truncate(atOffset: UInt64(40 * 1024 * 1024 - combined.count + 4))
            try handle.close()
            XCTAssertEqual(try ScanShareService.multipart(files: [usdz], optionalSTL: oversized, boundary: boundary), primary)
        }
    }

    func testUploadTokenAccountsUseHTTPSOriginOnly() throws {
        let original = try XCTUnwrap(ScanShareService.tokenAccount(for: "https://example.com"))
        XCTAssertEqual(original, ScanShareService.tokenAccount(for: " HTTPS://EXAMPLE.COM:443/path "))
        XCTAssertNotEqual(original, ScanShareService.tokenAccount(for: "https://other.example.com"))
        XCTAssertNotEqual(original, ScanShareService.tokenAccount(for: "https://example.com:8443"))
        XCTAssertNil(ScanShareService.tokenAccount(for: "http://example.com"))
        XCTAssertNil(ScanShareService.tokenAccount(for: "https://example.com@other.example.com"))
    }

    private func withFiles(_ body: (URL) throws -> Void) throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        try body(directory)
    }
}
