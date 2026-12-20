import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Stores scans and recordings in the Cloudflare Worker's R2 bucket: `POST /sign` returns a signed URL
/// for a PUT or GET of one object key, and the file is streamed to the signed URL from disk.
struct CloudflareStorageService {
    static let baseURLKey = "cloudflareStorageBaseURL"
    static let defaultBaseURL = "https://lidar-scan-storage.1155194577.workers.dev"
    /// The Worker caps signed URLs at 7 days; only the read-only download link needs that.
    private static let downloadExpiry = 604_800
    private static let writeExpiry = 900
    private static let extensions: Set<String> = ["usdz", "stl", "zip", "glb"]

    private let endpoint: URL
    private let token: String
    private let origin: String
    private let configuration: URLSessionConfiguration

    init(baseURL: String, token: String?, configuration: URLSessionConfiguration = .ephemeral) throws {
        guard let base = Self.serverURL(baseURL) else {
            throw StorageError.invalidServer
        }
        guard let token = token?.trimmingCharacters(in: .whitespacesAndNewlines), !token.isEmpty,
              token.rangeOfCharacter(from: .whitespacesAndNewlines) == nil else { throw StorageError.missingToken }
        self.endpoint = base.appendingPathComponent("sign")
        self.token = token
        self.origin = Self.origin(for: base)
        self.configuration = configuration
    }

    static func tokenAccount(for baseURL: String) -> String? {
        guard let server = serverURL(baseURL) else { return nil }
        return "cloudflareStorageUploadToken:\(origin(for: server))"
    }

    /// Scheme, host and port only: the same server under different paths keeps one token and one list.
    private static func origin(for server: URL) -> String {
        "https://\(server.host?.lowercased() ?? ""):\(server.port ?? 443)"
    }

    private static func serverURL(_ input: String) -> URL? {
        guard let url = URL(string: input.trimmingCharacters(in: .whitespacesAndNewlines)),
              url.scheme?.lowercased() == "https", let host = url.host, !host.isEmpty,
              url.user == nil, url.password == nil, url.query == nil, url.fragment == nil,
              url.path.isEmpty || url.path == "/" else { return nil }
        return url
    }

    static func objectKey(for file: URL, kind: ScanKind, id: UUID = UUID()) -> String {
        let name = sanitize(file.deletingPathExtension().lastPathComponent)
        let ext = file.pathExtension.lowercased()
        let suffix = id.uuidString.prefix(8).lowercased()
        return ext.isEmpty ? "\(prefix(for: kind))/\(name)-\(suffix)" : "\(prefix(for: kind))/\(name)-\(suffix).\(ext)"
    }

    /// Keeps the Worker's allowed characters, collapses dot runs (no `..`), trims and caps the
    /// length so `name-<8 hex>.<ext>` stays under the Worker's 200-character name limit.
    private static func sanitize(_ name: String) -> String {
        let allowed = Set("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789 .()_-")
        var collapsed = ""
        for character in name.map({ allowed.contains($0) ? $0 : "-" }) {
            if character == ".", collapsed.last == "." { continue }
            collapsed.append(character)
        }
        let trimmed = collapsed.trimmingCharacters(in: CharacterSet(charactersIn: " ."))
        return trimmed.isEmpty ? "file" : String(trimmed.prefix(180))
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
        case .splat: return "splat"
        }
    }

    /// Uploads one file and remembers it; the caller asks for a download link with `downloadURL(for:)`.
    /// `onProgress` receives the fraction of bytes sent, from a background queue.
    @discardableResult
    func upload(_ file: URL, kind: ScanKind, id: UUID = UUID(),
                onProgress: (@Sendable (Double) -> Void)? = nil) async throws -> UploadedObject {
        guard Self.extensions.contains(file.pathExtension.lowercased()) else { throw StorageError.unsupportedFile }
        let key = Self.objectKey(for: file, kind: kind, id: id)
        var request = URLRequest(url: try await signedURL(key: key, method: "PUT"))
        request.httpMethod = "PUT"
        let type = file.pathExtension.lowercased() == "zip" ? "application/zip" : "application/octet-stream"
        request.setValue(type, forHTTPHeaderField: "Content-Type")
        let (_, response) = try await send(request, fromFile: file, onProgress: onProgress)
        try Self.check(response, signing: false)
        // shortcut: a cancel between the PUT and this response can leave the object in R2 with no local
        // entry; add a bucket LIST route or a reconcile step when orphaned objects matter.
        let object = UploadedObject(key: key, name: file.lastPathComponent, kind: kind, uploadedAt: Date())
        Self.remember(object, for: origin)
        return object
    }

    /// Removes one uploaded object from the bucket and from the local list.
    func delete(_ object: UploadedObject) async throws {
        var request = URLRequest(url: try await signedURL(key: object.key, method: "DELETE"))
        request.httpMethod = "DELETE"
        let (_, response) = try await send(request)
        // A 404 means the object is already gone, so the local entry can go too.
        if (response as? HTTPURLResponse)?.statusCode != 404 {
            try Self.check(response, signing: false)
        }
        Self.forget(key: object.key, for: origin)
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

    private static let uploadsKeyPrefix = "cloudflareStorageUploads"
    /// Upload and delete can finish at the same time (from different screens), and each
    /// list update is a read-modify-write on UserDefaults, so they take turns.
    private static let uploadsLock = NSLock()

    /// One list per server origin, so switching servers in Settings never mixes or loses entries.
    static func uploadsKey(for baseURL: String) -> String {
        guard let server = serverURL(baseURL) else { return uploadsKeyPrefix }
        return "\(uploadsKeyPrefix):\(origin(for: server))"
    }

    static func uploadedObjects(for baseURL: String, in defaults: UserDefaults = .standard) -> [UploadedObject] {
        uploadsLock.withLock { load(key: uploadsKey(for: baseURL), in: defaults) }
    }

    static func remember(_ object: UploadedObject, for baseURL: String, in defaults: UserDefaults = .standard) {
        let key = uploadsKey(for: baseURL)
        uploadsLock.withLock {
            save(load(key: key, in: defaults).filter { $0.key != object.key } + [object], key: key, in: defaults)
        }
    }

    static func forget(key objectKey: String, for baseURL: String, in defaults: UserDefaults = .standard) {
        let key = uploadsKey(for: baseURL)
        uploadsLock.withLock {
            save(load(key: key, in: defaults).filter { $0.key != objectKey }, key: key, in: defaults)
        }
    }

    private static func load(key: String, in defaults: UserDefaults) -> [UploadedObject] {
        guard let data = defaults.data(forKey: key),
              let objects = try? JSONDecoder().decode([UploadedObject].self, from: data) else { return [] }
        return objects.sorted { $0.uploadedAt > $1.uploadedAt }
    }

    private static func save(_ objects: [UploadedObject], key: String, in defaults: UserDefaults) {
        defaults.set(try? JSONEncoder().encode(objects), forKey: key)
    }

    private func signedURL(key: String, method: String) async throws -> URL {
        var request = URLRequest(url: endpoint)
        request.httpMethod = "POST"
        request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let expiresIn = method == "GET" ? Self.downloadExpiry : Self.writeExpiry
        request.httpBody = try JSONSerialization.data(withJSONObject: ["key": key, "method": method, "expiresIn": expiresIn])
        let (data, response) = try await send(request)
        try Self.check(response, signing: true)
        guard let result = try? JSONDecoder().decode(SignedURL.self, from: data),
              result.url.scheme?.lowercased() == "https", result.url.host?.isEmpty == false,
              result.url.user == nil, result.url.password == nil else {
            throw StorageError.invalidResponse
        }
        return result.url
    }

    private struct SignedURL: Decodable {
        let url: URL
    }

    private static func check(_ response: URLResponse, signing: Bool) throws {
        guard let http = response as? HTTPURLResponse else { throw StorageError.invalidResponse }
        switch http.statusCode {
        case 200..<300: break
        case 401, 403: throw signing ? StorageError.unauthorized : StorageError.rejectedLink
        default: throw StorageError.server(http.statusCode)
        }
    }

    private func send(_ request: URLRequest, fromFile file: URL? = nil,
                      onProgress: (@Sendable (Double) -> Void)? = nil) async throws -> (Data, URLResponse) {
        let delegate = UploadDelegate(onProgress: onProgress)
        let session = URLSession(configuration: configuration, delegate: delegate, delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        if let file {
            return try await session.upload(for: request, fromFile: file, delegate: delegate)
        }
        return try await session.data(for: request, delegate: delegate)
    }

    private final class UploadDelegate: NSObject, URLSessionTaskDelegate, Sendable {
        let onProgress: (@Sendable (Double) -> Void)?

        init(onProgress: (@Sendable (Double) -> Void)?) {
            self.onProgress = onProgress
        }

        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
            completionHandler(nil)
        }

        func urlSession(_ session: URLSession, task: URLSessionTask, didSendBodyData bytesSent: Int64,
                        totalBytesSent: Int64, totalBytesExpectedToSend: Int64) {
            guard totalBytesExpectedToSend > 0 else { return }
            onProgress?(min(1, Double(totalBytesSent) / Double(totalBytesExpectedToSend)))
        }
    }

    enum StorageError: LocalizedError {
        case invalidServer, missingToken, invalidResponse, unauthorized, rejectedLink, unsupportedFile, server(Int)

        var errorDescription: String? {
            switch self {
            case .invalidServer: return "Enter a valid HTTPS storage server URL in Settings."
            case .missingToken: return "Enter your storage upload token in Settings under Cloudflare Storage."
            case .invalidResponse: return "The storage server didn't return a valid signed link."
            case .unauthorized: return "The storage server rejected the upload token. Check it in Settings."
            case .rejectedLink: return "The signed storage link was rejected or has expired. Try again."
            case .unsupportedFile: return "Only USDZ, STL, ZIP and GLB files can be uploaded to storage."
            case .server(let status): return "The storage server couldn't save this file (HTTP \(status))."
            }
        }
    }
}
