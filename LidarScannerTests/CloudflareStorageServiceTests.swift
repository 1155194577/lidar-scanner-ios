import Foundation
import XCTest
@testable import LidarScanner

final class CloudflareStorageServiceTests: XCTestCase {
    override func tearDown() {
        StubProtocol.handler = nil
        super.tearDown()
    }

    private func makeService(_ baseURL: String = "https://storage.test", token: String? = "secret") throws -> CloudflareStorageService {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubProtocol.self]
        return try CloudflareStorageService(baseURL: baseURL, token: token, configuration: configuration)
    }

    func testObjectKeyUsesKindPrefixExtensionAndShortID() {
        let id = UUID(uuidString: "01234567-89AB-CDEF-0123-456789ABCDEF")!
        let file = URL(fileURLWithPath: "/tmp/scan.GLB")
        let prefixes: [ScanKind: String] = [
            .room: "room", .object: "object", .space: "space", .record: "record",
            .photo: "photo", .face: "face", .sketch: "sketch",
        ]
        for (kind, prefix) in prefixes {
            XCTAssertEqual(CloudflareStorageService.objectKey(for: file, kind: kind, id: id), "\(prefix)/scan-01234567.glb")
        }
    }

    func testObjectKeySanitizesBasenameAndKeepsAllowedCharacters() {
        let id = UUID(uuidString: "01234567-89AB-CDEF-0123-456789ABCDEF")!
        let file = URL(fileURLWithPath: "/tmp/My capture #1 (v2)_final+.zip")
        XCTAssertEqual(CloudflareStorageService.objectKey(for: file, kind: .record, id: id),
                       "record/My capture -1 (v2)_final--01234567.zip")
    }

    func testObjectKeyNeverContainsDotRunsAndFitsTheWorkerLimit() {
        let id = UUID(uuidString: "01234567-89AB-CDEF-0123-456789ABCDEF")!
        let dotted = CloudflareStorageService.objectKey(for: URL(fileURLWithPath: "/tmp/Room .. copy.usdz"), kind: .room, id: id)
        XCTAssertFalse(dotted.contains(".."))
        XCTAssertEqual(dotted, "room/Room . copy-01234567.usdz")
        let long = String(repeating: "a", count: 500)
        let key = CloudflareStorageService.objectKey(for: URL(fileURLWithPath: "/tmp/\(long).zip"), kind: .record, id: id)
        let name = key.dropFirst("record/".count)
        XCTAssertLessThanOrEqual(name.count, 200)
        XCTAssertEqual(CloudflareStorageService.objectKey(for: URL(fileURLWithPath: "/tmp/... .usdz"), kind: .room, id: id),
                       "room/file-01234567.usdz")
    }

    func testRequiresHTTPSAndAnUploadToken() throws {
        XCTAssertThrowsError(try CloudflareStorageService(baseURL: "http://example.com", token: "example")) {
            guard case CloudflareStorageService.StorageError.invalidServer = $0 else { return XCTFail("Unexpected error: \($0)") }
        }
        XCTAssertThrowsError(try CloudflareStorageService(baseURL: "https://example.com?path=1", token: "example")) {
            guard case CloudflareStorageService.StorageError.invalidServer = $0 else { return XCTFail("Unexpected error: \($0)") }
        }
        XCTAssertThrowsError(try CloudflareStorageService(baseURL: "https://example.com/sign", token: "example")) {
            guard case CloudflareStorageService.StorageError.invalidServer = $0 else { return XCTFail("Unexpected error: \($0)") }
        }
        XCTAssertThrowsError(try CloudflareStorageService(baseURL: "https://example.com", token: " ")) {
            guard case CloudflareStorageService.StorageError.missingToken = $0 else { return XCTFail("Unexpected error: \($0)") }
        }
    }

    func testTokenAccountAndUploadsKeyIgnorePathsAndCase() throws {
        let original = try XCTUnwrap(CloudflareStorageService.tokenAccount(for: "https://example.com"))
        XCTAssertEqual(original, CloudflareStorageService.tokenAccount(for: " HTTPS://EXAMPLE.COM:443/ "))
        XCTAssertEqual(CloudflareStorageService.uploadsKey(for: "https://example.com"),
                       CloudflareStorageService.uploadsKey(for: " HTTPS://EXAMPLE.COM:443/ "))
        XCTAssertNotEqual(CloudflareStorageService.uploadsKey(for: "https://example.com"),
                          CloudflareStorageService.uploadsKey(for: "https://other.example.com"))
    }

    func testUploadTokenAccountsUseHTTPSOriginOnly() throws {
        let original = try XCTUnwrap(CloudflareStorageService.tokenAccount(for: "https://example.com"))
        XCTAssertEqual(original, CloudflareStorageService.tokenAccount(for: " HTTPS://EXAMPLE.COM:443/ "))
        XCTAssertNotEqual(original, CloudflareStorageService.tokenAccount(for: "https://other.example.com"))
        XCTAssertNotEqual(original, CloudflareStorageService.tokenAccount(for: "https://example.com:8443"))
        XCTAssertNil(CloudflareStorageService.tokenAccount(for: "http://example.com"))
        XCTAssertNil(CloudflareStorageService.tokenAccount(for: "https://example.com@other.example.com"))
    }

    func testUploadSignsPUTStreamsFileThenSignsGET() async throws {
        try await withFile { file in
            let recorder = Recorder()
            StubProtocol.handler = { request in
                recorder.record(request)
                guard request.url?.path == "/sign" else { return (200, "application/octet-stream", Data()) }
                let sign = recorder.requests.filter { $0.url?.path == "/sign" }.count
                let path = sign == 1 ? "upload" : "download"
                return (200, "application/json", Data("{\"url\":\"https://bucket.test/\(path)\",\"key\":\"k\",\"method\":\"PUT\",\"expiresAt\":0}".utf8))
            }

            let service = try makeService()
            let object = try await service.upload(file, kind: .record)
            let url = try await service.downloadURL(for: object)

            XCTAssertEqual(url.absoluteString, "https://bucket.test/download")
            XCTAssertTrue(object.key.hasPrefix("record/recording-"))
            let requests = recorder.requests
            XCTAssertEqual(requests.map { $0.url?.path }, ["/sign", "/upload", "/sign"])
            XCTAssertEqual(requests[1].httpMethod, "PUT")
            XCTAssertEqual(requests[1].value(forHTTPHeaderField: "Content-Type"), "application/zip")
            XCTAssertEqual(requests[0].value(forHTTPHeaderField: "Authorization"), "Bearer secret")
            XCTAssertEqual(requests[2].value(forHTTPHeaderField: "Authorization"), "Bearer secret")
            XCTAssertEqual(try expiresIn(of: requests[0]), 900)
            XCTAssertEqual(try expiresIn(of: requests[2]), 604_800)
        }
    }

    private func expiresIn(of request: URLRequest) throws -> Int {
        let body = try XCTUnwrap(request.httpBody)
        let json = try JSONSerialization.jsonObject(with: body) as? [String: Any]
        return try XCTUnwrap(json?["expiresIn"] as? Int)
    }

    private let origin = "https://storage.test"

    func testUploadedObjectsAreNewestFirstAndReplaceTheSameKey() {
        let defaults = UserDefaults(suiteName: "CloudflareStorageServiceTests-\(UUID().uuidString)")!
        XCTAssertTrue(CloudflareStorageService.uploadedObjects(for: origin, in: defaults).isEmpty)
        let older = CloudflareStorageService.UploadedObject(key: "room/a.usdz", name: "a.usdz", kind: .room, uploadedAt: Date(timeIntervalSince1970: 1))
        let newer = CloudflareStorageService.UploadedObject(key: "record/b.zip", name: "b.zip", kind: .record, uploadedAt: Date(timeIntervalSince1970: 2))
        CloudflareStorageService.remember(older, for: origin, in: defaults)
        CloudflareStorageService.remember(newer, for: origin, in: defaults)
        XCTAssertEqual(CloudflareStorageService.uploadedObjects(for: origin, in: defaults).map(\.key), ["record/b.zip", "room/a.usdz"])
        let replaced = CloudflareStorageService.UploadedObject(key: "room/a.usdz", name: "a.usdz", kind: .room, uploadedAt: Date(timeIntervalSince1970: 3))
        CloudflareStorageService.remember(replaced, for: origin, in: defaults)
        XCTAssertEqual(CloudflareStorageService.uploadedObjects(for: origin, in: defaults).map(\.key), ["room/a.usdz", "record/b.zip"])
        CloudflareStorageService.forget(key: "room/a.usdz", for: origin, in: defaults)
        XCTAssertEqual(CloudflareStorageService.uploadedObjects(for: origin, in: defaults).map(\.key), ["record/b.zip"])
    }

    func testDeleteSignsAndSendsDeleteThenForgetsTheObject() async throws {
        let defaults = UserDefaults.standard
        let object = CloudflareStorageService.UploadedObject(key: "record/x-1234abcd.zip", name: "x.zip", kind: .record, uploadedAt: Date())
        CloudflareStorageService.remember(object, for: origin)
        defer { CloudflareStorageService.forget(key: object.key, for: origin) }
        let recorder = Recorder()
        StubProtocol.handler = { request in
            recorder.record(request)
            if request.url?.path == "/sign" {
                return (200, "application/json", Data("{\"url\":\"https://bucket.test/object\",\"key\":\"k\",\"method\":\"DELETE\",\"expiresAt\":0}".utf8))
            }
            return (204, "text/plain", Data())
        }
        let service = try makeService()
        try await service.delete(object)
        XCTAssertEqual(recorder.requests.map { $0.url?.path }, ["/sign", "/object"])
        XCTAssertEqual(recorder.requests[1].httpMethod, "DELETE")
        XCTAssertFalse(CloudflareStorageService.uploadedObjects(for: origin, in: defaults).contains { $0.key == object.key })
    }

    func testUploadThrowsUnauthorizedWhenSigningIsRejected() async throws {
        for status in [401, 403] {
            try await withFile { file in
                StubProtocol.handler = { _ in (status, "text/plain", Data()) }
                let service = try makeService()
                do {
                    _ = try await service.upload(file, kind: .room)
                    XCTFail("Expected unauthorized for \(status)")
                } catch CloudflareStorageService.StorageError.unauthorized {
                }
            }
        }
    }

    func testDeleteTreatsNotFoundAsGone() async throws {
        let object = CloudflareStorageService.UploadedObject(key: "record/gone-1234abcd.zip", name: "gone.zip",
                                                             kind: .record, uploadedAt: Date())
        CloudflareStorageService.remember(object, for: origin)
        defer { CloudflareStorageService.forget(key: object.key, for: origin) }
        StubProtocol.handler = { request in
            if request.url?.path == "/sign" {
                return (200, "application/json", Data("{\"url\":\"https://bucket.test/object\",\"key\":\"k\",\"method\":\"DELETE\",\"expiresAt\":0}".utf8))
            }
            return (404, "text/plain", Data())
        }
        try await makeService().delete(object)
        XCTAssertFalse(CloudflareStorageService.uploadedObjects(for: origin).contains { $0.key == object.key })
    }

    func testFailedDeleteKeepsTheEntryAndListsArePerServer() async throws {
        let object = CloudflareStorageService.UploadedObject(key: "record/kept-1234abcd.zip", name: "kept.zip",
                                                             kind: .record, uploadedAt: Date())
        CloudflareStorageService.remember(object, for: origin)
        defer { CloudflareStorageService.forget(key: object.key, for: origin) }
        XCTAssertTrue(CloudflareStorageService.uploadedObjects(for: "https://other.test").isEmpty)
        StubProtocol.handler = { request in
            if request.url?.path == "/sign" {
                return (200, "application/json", Data("{\"url\":\"https://bucket.test/object\",\"key\":\"k\",\"method\":\"DELETE\",\"expiresAt\":0}".utf8))
            }
            return (403, "text/plain", Data())
        }
        do {
            try await makeService().delete(object)
            XCTFail("Expected rejectedLink")
        } catch CloudflareStorageService.StorageError.rejectedLink {
        }
        XCTAssertTrue(CloudflareStorageService.uploadedObjects(for: origin).contains { $0.key == object.key })
    }

    func testUploadRejectsUnsupportedExtensionsBeforeNetwork() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("notes.txt")
        try Data("hello".utf8).write(to: file)
        StubProtocol.handler = { _ in
            XCTFail("No request expected")
            return (500, "text/plain", Data())
        }
        let service = try makeService()
        do {
            _ = try await service.upload(file, kind: .object)
            XCTFail("Expected unsupportedFile")
        } catch CloudflareStorageService.StorageError.unsupportedFile {
        }
    }

    func testSignedLinkRejectionIsNotReportedAsATokenProblem() async throws {
        try await withFile { file in
            StubProtocol.handler = { request in
                if request.url?.path == "/sign" {
                    return (200, "application/json", Data("{\"url\":\"https://bucket.test/upload\",\"key\":\"k\",\"method\":\"PUT\",\"expiresAt\":0}".utf8))
                }
                return (403, "text/plain", Data())
            }
            let service = try makeService()
            do {
                _ = try await service.upload(file, kind: .record)
                XCTFail("Expected rejectedLink")
            } catch CloudflareStorageService.StorageError.rejectedLink {
            }
        }
    }

    func testUploadAcceptsEverySupportedExtensionWithItsContentType() async throws {
        let cases = [("scan.usdz", "application/octet-stream"), ("part.stl", "application/octet-stream"),
                     ("model.glb", "application/octet-stream"), ("recording.zip", "application/zip")]
        for (name, type) in cases {
            try await withFile(name) { file in
                let recorder = Recorder()
                StubProtocol.handler = { request in
                    recorder.record(request)
                    if request.url?.path == "/sign" {
                        return (200, "application/json", Data("{\"url\":\"https://bucket.test/object\",\"key\":\"k\",\"method\":\"PUT\",\"expiresAt\":0}".utf8))
                    }
                    return (200, "text/plain", Data())
                }
                _ = try await makeService().upload(file, kind: .object)
                XCTAssertEqual(recorder.requests[1].value(forHTTPHeaderField: "Content-Type"), type, name)
            }
        }
    }

    func testSignedLinkResponseMustBeHTTPSWithoutUserinfo() async throws {
        for url in ["http://bucket.test/x", "https://user@bucket.test/x"] {
            StubProtocol.handler = { _ in
                (200, "application/json", Data("{\"url\":\"\(url)\",\"key\":\"k\",\"method\":\"GET\",\"expiresAt\":0}".utf8))
            }
            let service = try makeService()
            do {
                _ = try await service.downloadURL(for: .init(key: "room/a.usdz", name: "a.usdz", kind: .room, uploadedAt: Date()))
                XCTFail("Expected invalidResponse for \(url)")
            } catch CloudflareStorageService.StorageError.invalidResponse {
            }
        }
    }

    private func withFile(_ name: String = "recording.zip", _ body: (URL) async throws -> Void) async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent(name)
        try Data("PK payload".utf8).write(to: file)
        try await body(file)
    }
}

private final class Recorder: @unchecked Sendable {
    private let lock = NSLock()
    private var recorded: [URLRequest] = []
    var requests: [URLRequest] { lock.withLock { recorded } }
    func record(_ request: URLRequest) {
        var request = request
        if request.httpBody == nil, let stream = request.httpBodyStream {
            request.httpBody = Self.read(stream)
        }
        lock.withLock { recorded.append(request) }
    }

    private static func read(_ stream: InputStream) -> Data? {
        stream.open()
        defer { stream.close() }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        while stream.hasBytesAvailable {
            let count = stream.read(&buffer, maxLength: buffer.count)
            guard count > 0 else { break }
            data.append(buffer, count: count)
        }
        return data.isEmpty ? nil : data
    }
}

private final class StubProtocol: URLProtocol {
    nonisolated(unsafe) static var handler: ((URLRequest) -> (Int, String, Data))?

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let handler = Self.handler else {
            client?.urlProtocol(self, didFailWithError: URLError(.cannotConnectToHost))
            return
        }
        let (status, contentType, data) = handler(request)
        let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: "HTTP/1.1", headerFields: ["Content-Type": contentType])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: data)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}
