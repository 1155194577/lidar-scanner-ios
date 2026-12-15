import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Stores scans and recordings in the Cloudflare Worker's R2 bucket: `POST /sign` returns a signed URL
/// for a PUT or GET of one object key, and the file is streamed to the signed URL from disk.
struct CloudflareStorageService {
    static let baseURLKey = "cloudflareStorageBaseURL"
    static let defaultBaseURL = "https://lidar-scan-storage.1155194577.workers.dev"
    private static let expiresIn = 604_800

    /// URLProtocol subclasses the tests stub network calls with; empty in the app.
    nonisolated(unsafe) static var protocolClasses: [AnyClass] = []

    private let endpoint: URL
    private let token: String

    init(baseURL: String, token: String?) throws {
        guard let base = Self.serverURL(baseURL) else {
            throw StorageError.invalidServer
        }
        guard let token = token?.trimmingCharacters(in: .whitespacesAndNewlines), !token.isEmpty,
              token.rangeOfCharacter(from: .whitespacesAndNewlines) == nil else { throw StorageError.missingToken }
        self.endpoint = base.appendingPathComponent("sign")
        self.token = token
    }

    static func tokenAccount(for baseURL: String) -> String? {
        guard let server = serverURL(baseURL), let host = server.host?.lowercased() else { return nil }
        return "cloudflareStorageUploadToken:https://\(host):\(server.port ?? 443)"
    }

    private static func serverURL(_ input: String) -> URL? {
        guard let url = URL(string: input.trimmingCharacters(in: .whitespacesAndNewlines)),
              url.scheme?.lowercased() == "https", let host = url.host, !host.isEmpty,
              url.user == nil, url.password == nil, url.query == nil, url.fragment == nil else { return nil }
        return url
    }

    static func objectKey(for file: URL, kind: ScanKind, id: UUID = UUID()) -> String {
        let name = sanitize(file.deletingPathExtension().lastPathComponent)
        let ext = file.pathExtension.lowercased()
        let suffix = id.uuidString.prefix(8).lowercased()
        return ext.isEmpty ? "\(prefix(for: kind))/\(name)-\(suffix)" : "\(prefix(for: kind))/\(name)-\(suffix).\(ext)"
    }

    /// The Worker only accepts [A-Za-z0-9 .()_-] in a key.
    private static func sanitize(_ name: String) -> String {
        let allowed = Set("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789 .()_-")
        return String(name.map { allowed.contains($0) ? $0 : "-" })
    }

    private static func prefix(for kind: ScanKind) -> String {
        switch kind {
        case .room: return "room"
        case .object: return "object"
        case .space: return "space"
        case .record: return "record"
        case .photo: return "photo"
        case .face: return "face"
        case .sketch: return "sketch"
        }
    }

    func upload(_ file: URL, kind: ScanKind, id: UUID = UUID()) async throws -> URL {
        let key = Self.objectKey(for: file, kind: kind, id: id)
        var request = URLRequest(url: try await signedURL(key: key, method: "PUT"))
        request.httpMethod = "PUT"
        let type = file.pathExtension.lowercased() == "zip" ? "application/zip" : "application/octet-stream"
        request.setValue(type, forHTTPHeaderField: "Content-Type")
        let (_, response) = try await Self.send(request, fromFile: file)
        try Self.check(response)
        Self.remember(UploadedObject(key: key, name: file.lastPathComponent, kind: kind, uploadedAt: Date()))
        return try await signedURL(key: key, method: "GET")
    }

    /// Removes one uploaded object from the bucket and from the local list.
    func delete(_ object: UploadedObject) async throws {
        var request = URLRequest(url: try await signedURL(key: object.key, method: "DELETE"))
        request.httpMethod = "DELETE"
        let (_, response) = try await Self.send(request)
        try Self.check(response)
        Self.forget(key: object.key)
    }

    func downloadURL(for object: UploadedObject) async throws -> URL {
        try await signedURL(key: object.key, method: "GET")
    }

    /// An object this app uploaded; the signed download URL is fetched again when needed.
    struct UploadedObject: Codable, Identifiable, Equatable {
        let key: String
        let name: String
        let kind: ScanKind
        let uploadedAt: Date

        var id: String { key }
    }

    private static let uploadsKey = "cloudflareStorageUploads"

    static func uploadedObjects(in defaults: UserDefaults = .standard) -> [UploadedObject] {
        guard let data = defaults.data(forKey: uploadsKey),
              let objects = try? JSONDecoder().decode([UploadedObject].self, from: data) else { return [] }
        return objects.sorted { $0.uploadedAt > $1.uploadedAt }
    }

    static func remember(_ object: UploadedObject, in defaults: UserDefaults = .standard) {
        save((uploadedObjects(in: defaults).filter { $0.key != object.key }) + [object], in: defaults)
    }

    static func forget(key: String, in defaults: UserDefaults = .standard) {
        save(uploadedObjects(in: defaults).filter { $0.key != key }, in: defaults)
    }

    private static func save(_ objects: [UploadedObject], in defaults: UserDefaults) {
        defaults.set(try? JSONEncoder().encode(objects), forKey: uploadsKey)
    }

    private func signedURL(key: String, method: String) async throws -> URL {
        var request = URLRequest(url: endpoint)
        request.httpMethod = "POST"
        request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: ["key": key, "method": method, "expiresIn": Self.expiresIn])
        let (data, response) = try await Self.send(request)
        try Self.check(response)
        guard let result = try? JSONDecoder().decode(SignedURL.self, from: data),
              result.url.scheme?.lowercased() == "https", result.url.host?.isEmpty == false else {
            throw StorageError.invalidResponse
        }
        return result.url
    }

    private struct SignedURL: Decodable {
        let url: URL
    }

    private static func check(_ response: URLResponse) throws {
        guard let http = response as? HTTPURLResponse else { throw StorageError.invalidResponse }
        switch http.statusCode {
        case 200..<300: break
        case 401, 403: throw StorageError.unauthorized
        default: throw StorageError.server(http.statusCode)
        }
    }

    private static func send(_ request: URLRequest, fromFile file: URL? = nil) async throws -> (Data, URLResponse) {
        let configuration = URLSessionConfiguration.ephemeral
        if !protocolClasses.isEmpty { configuration.protocolClasses = protocolClasses }
        let session = URLSession(configuration: configuration, delegate: NoRedirects(), delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                let completion: (Data?, URLResponse?, Error?) -> Void = { data, response, error in
                    if let error {
                        continuation.resume(throwing: error)
                    } else if let data, let response {
                        continuation.resume(returning: (data, response))
                    } else {
                        continuation.resume(throwing: StorageError.invalidResponse)
                    }
                }
                if let file {
                    session.uploadTask(with: request, fromFile: file, completionHandler: completion).resume()
                } else {
                    session.dataTask(with: request, completionHandler: completion).resume()
                }
            }
        } onCancel: {
            session.invalidateAndCancel()
        }
    }

    private final class NoRedirects: NSObject, URLSessionTaskDelegate, Sendable {
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
            completionHandler(nil)
        }
    }

    enum StorageError: LocalizedError {
        case invalidServer, missingToken, invalidResponse, unauthorized, server(Int)

        var errorDescription: String? {
            switch self {
            case .invalidServer: return "Enter a valid HTTPS storage server URL in Settings."
            case .missingToken: return "Enter your storage upload token in Settings under Cloudflare Storage."
            case .invalidResponse: return "The storage server didn't return a valid signed link."
            case .unauthorized: return "The storage server rejected the upload token. Check it in Settings."
            case .server(let status): return "The storage server couldn't save this file (HTTP \(status))."
            }
        }
    }
}
