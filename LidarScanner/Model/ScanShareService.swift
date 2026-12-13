import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

struct ScanShareService {
    static let baseURLKey = "scanShareBaseURL"
    static let defaultBaseURL = "https://lidar-scan-share.1155194577.workers.dev"
    private static let limit = 40 * 1024 * 1024
    private static let formats = ["glb", "usdz", "obj", "stl"]

    private let endpoint: URL
    private let token: String

    init(baseURL: String, token: String?) throws {
        guard let base = Self.serverURL(baseURL) else {
            throw ShareError.invalidServer
        }
        guard let token = token?.trimmingCharacters(in: .whitespacesAndNewlines), !token.isEmpty,
              token.rangeOfCharacter(from: .whitespacesAndNewlines) == nil else { throw ShareError.missingToken }
        self.endpoint = base.appendingPathComponent("api").appendingPathComponent("upload")
        self.token = token
    }

    static func tokenAccount(for baseURL: String) -> String? {
        guard let server = serverURL(baseURL), let host = server.host?.lowercased() else { return nil }
        return "scanShareUploadToken:https://\(host):\(server.port ?? 443)"
    }

    private static func serverURL(_ input: String) -> URL? {
        guard let url = URL(string: input.trimmingCharacters(in: .whitespacesAndNewlines)),
              url.scheme?.lowercased() == "https", let host = url.host, !host.isEmpty,
              url.user == nil, url.password == nil, url.query == nil, url.fragment == nil else { return nil }
        return url
    }

    func upload(_ files: [URL], optionalSTL: URL? = nil) async throws -> URL {
        let boundary = "ScanShare-" + UUID().uuidString
        var request = URLRequest(url: endpoint)
        request.httpMethod = "POST"
        request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
        request.setValue("multipart/form-data; boundary=" + boundary, forHTTPHeaderField: "Content-Type")
        request.httpBody = try Self.multipart(files: files, optionalSTL: optionalSTL, boundary: boundary)
        let (data, response) = try await Self.send(request)
        guard let http = response as? HTTPURLResponse else { throw ShareError.invalidResponse }
        switch http.statusCode {
        case 200..<300: break
        case 401, 403: throw ShareError.unauthorized
        case 413: throw ShareError.tooLarge
        default: throw ShareError.server(http.statusCode)
        }
        guard let result = try? JSONDecoder().decode(UploadResult.self, from: data),
              result.url.scheme?.lowercased() == "https", result.url.host?.lowercased() == endpoint.host?.lowercased(),
              result.url.port == endpoint.port, result.url.user == nil, result.url.password == nil,
              result.url.path == "/m/" + result.id,
              result.id.range(of: "^[0-9a-f]{32}$", options: .regularExpression) != nil else {
            throw ShareError.invalidResponse
        }
        return result.url
    }

    static func multipart(files: [URL], optionalSTL: URL? = nil, boundary: String) throws -> Data {
        guard !files.isEmpty else { throw ShareError.invalidModel }
        let closing = "--\(boundary)--\r\n"
        var data = Data()
        var included = Set<String>()
        for (index, file) in (files + [optionalSTL].compactMap { $0 }).enumerated() {
            let format = file.pathExtension.lowercased()
            guard file.isFileURL, formats.contains(format), included.insert(format).inserted else {
                throw ShareError.invalidModel
            }
            let info = try file.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
            guard info.isRegularFile == true, let size = info.fileSize, size > 0 else { throw ShareError.invalidModel }
            let header = "--\(boundary)\r\nContent-Disposition: form-data; name=\"\(format)\"; filename=\"model.\(format)\"\r\nContent-Type: application/octet-stream\r\n\r\n"
            guard size <= limit - data.count - header.utf8.count - 2 - closing.utf8.count else {
                if index == files.count { break }
                throw ShareError.tooLarge
            }
            let bytes = try Data(contentsOf: file, options: .mappedIfSafe)
            guard bytes.count == size else { throw ShareError.invalidModel }
            data.append(contentsOf: header.utf8)
            data.append(bytes)
            data.append(contentsOf: "\r\n".utf8)
        }
        data.append(contentsOf: closing.utf8)
        return data
    }

    private struct UploadResult: Decodable {
        let id: String
        let url: URL
    }

    private static func send(_ request: URLRequest) async throws -> (Data, URLResponse) {
        let session = URLSession(configuration: .ephemeral, delegate: NoRedirects(), delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                session.dataTask(with: request) { data, response, error in
                    if let error {
                        continuation.resume(throwing: error)
                    } else if let data, let response {
                        continuation.resume(returning: (data, response))
                    } else {
                        continuation.resume(throwing: ShareError.invalidResponse)
                    }
                }.resume()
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

    enum ShareError: LocalizedError {
        case invalidServer, missingToken, invalidModel, tooLarge, unauthorized, invalidResponse, server(Int)

        var errorDescription: String? {
            switch self {
            case .invalidServer: return "Enter a valid HTTPS share server URL in Settings."
            case .missingToken: return "Enter your upload token in Settings under Online Sharing."
            case .invalidModel: return "There is no valid GLB, USDZ, OBJ or STL model to upload."
            case .tooLarge: return "The upload must be 40 MB or smaller in total."
            case .unauthorized: return "The server rejected the upload token. Check it in Settings."
            case .invalidResponse: return "The share server didn't return a valid viewer link."
            case .server(let status): return "The share server couldn't upload this model (HTTP \(status))."
            }
        }
    }
}
