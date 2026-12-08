import Foundation
import os
import UniformTypeIdentifiers

struct Installation: Equatable, Codable, Sendable {
    let origin: URL

    var id: String { origin.absoluteString }

    init(address: String) throws {
        let input = address.trimmingCharacters(in: .whitespacesAndNewlines)
        let candidate = input.contains("://") ? input : "https://\(input)"
        guard var parts = URLComponents(string: candidate),
              let host = parts.host?.lowercased(), !host.isEmpty,
              parts.user == nil, parts.password == nil, parts.query == nil, parts.fragment == nil,
              parts.path.isEmpty || parts.path == "/",
              parts.port.map({ 1...65535 ~= $0 }) ?? true
        else { throw ConnectionError.invalidAddress }

        let scheme = parts.scheme?.lowercased()
        #if DEBUG
        let isLocalDevelopment = scheme == "http" && ["localhost", "127.0.0.1", "[::1]", "::1"].contains(host)
        #else
        let isLocalDevelopment = false
        #endif
        guard scheme == "https" || isLocalDevelopment else { throw ConnectionError.httpsRequired }
        parts.scheme = scheme
        parts.host = host
        if parts.port == 443 && scheme == "https" { parts.port = nil }
        parts.path = ""
        guard let url = parts.url else { throw ConnectionError.invalidAddress }
        origin = url
    }

    func matches(_ url: URL) -> Bool {
        func port(_ url: URL) -> Int? { url.port ?? (url.scheme?.lowercased() == "https" ? 443 : 80) }
        return url.scheme?.lowercased() == origin.scheme &&
            url.host?.lowercased() == origin.host?.lowercased() &&
            port(url) == port(origin) && url.user == nil && url.password == nil
    }
}

enum ConnectionError: LocalizedError {
    case invalidAddress, httpsRequired, unsupportedServer, notWavecase, newerServer
    case invalidResponse, invalidCallback, sessionStorage, uploadTooLarge(Int), http(Int, String)

    var errorDescription: String? {
        switch self {
        case .invalidAddress: "Enter the server address, such as music.example.com."
        case .httpsRequired: "Connect using the server’s HTTPS address."
        case .unsupportedServer: "This server doesn’t offer Wavecase app support. Ask its operator to update Wavecase."
        case .notWavecase: "This address didn’t identify itself as a Wavecase installation."
        case .newerServer: "Update the Wavecase app to connect to this server."
        case .invalidResponse: "Wavecase didn’t return the expected information."
        case .invalidCallback: "Couldn’t verify the sign-in response. Try signing in again."
        case .sessionStorage: "Couldn’t save the session securely on this device."
        case let .uploadTooLarge(bytes): "Choose a file under \(ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file))."
        case let .http(_, message): message
        }
    }

    var sessionExpired: Bool {
        if case .http(401, _) = self { return true }
        return false
    }
}

struct NativeUpload: Sendable {
    let field: String
    let url: URL
}

enum NativeTransferProgress: Sendable {
    typealias Handler = @MainActor @Sendable (NativeTransferProgress) -> Void

    case preparing
    case transferring(bytes: Int64, total: Int64?)
    case finishing
}

struct NativeResult: Decodable, Sendable {
    let ok: Bool?
    let location: String?
    let saved: Bool?
    let requested: Bool?
}

struct NativeAccount: Codable, Equatable, Sendable {
    let id: String
    let name: String
    let email: String
    let admin: Bool
}

struct NativeDiscovery: Decodable, Sendable {
    let product: String
    let apiVersions: [Int]
    let capabilities: [String]
    let maxUploadBytes: Int
}

private final class NativeTaskDelegate: NSObject, URLSessionDownloadDelegate {
    typealias Updates = AsyncStream<NativeTransferProgress>.Continuation
    typealias Download = (URL, URLResponse)

    private let updates: Updates?
    private let uploadBytes: Int64?
    private let completion: CheckedContinuation<Download, Error>?
    private let download = OSAllocatedUnfairLock(initialState: Optional<Result<Download, Error>>.none)

    init(updates: Updates? = nil, uploadBytes: Int64? = nil,
         completion: CheckedContinuation<Download, Error>? = nil) {
        self.updates = updates
        self.uploadBytes = uploadBytes
        self.completion = completion
    }

    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest,
                    completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(nil)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didSendBodyData bytesSent: Int64,
                    totalBytesSent: Int64, totalBytesExpectedToSend: Int64) {
        guard task is URLSessionUploadTask else { return }
        let total = totalBytesExpectedToSend > 0 ? totalBytesExpectedToSend : uploadBytes
        if let total, totalBytesSent >= total {
            updates?.yield(.finishing)
        } else {
            updates?.yield(.transferring(bytes: totalBytesSent, total: total))
        }
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64,
                    totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        guard let response = downloadTask.response as? HTTPURLResponse,
              (200..<300).contains(response.statusCode), response.mimeType == "application/zip" else { return }
        let total = totalBytesExpectedToWrite > 0 ? totalBytesExpectedToWrite : nil
        updates?.yield(.transferring(bytes: totalBytesWritten, total: total))
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        guard completion != nil else { return }
        let staged = Result<Download, Error> {
            guard let response = downloadTask.response else { throw ConnectionError.invalidResponse }
            let temporary = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
            try FileManager.default.moveItem(at: location, to: temporary)
            return (temporary, response)
        }
        download.withLock { $0 = staged }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard let completion else { return }
        let staged = download.withLock { $0 }
        if let error {
            if case let .success((url, _)) = staged { try? FileManager.default.removeItem(at: url) }
            completion.resume(throwing: error)
        } else {
            completion.resume(with: staged ?? .failure(ConnectionError.invalidResponse))
        }
    }
}

final class NativeClient: Sendable {
    let installation: Installation
    let token: String?
    let maxUploadBytes: Int?
    private let onSessionExpired: (@Sendable () -> Void)?

    private static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.urlCredentialStorage = nil
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        return URLSession(configuration: configuration, delegate: NativeTaskDelegate(), delegateQueue: nil)
    }()

    init(installation: Installation, token: String? = nil, maxUploadBytes: Int? = nil,
         onSessionExpired: (@Sendable () -> Void)? = nil) {
        self.installation = installation
        self.token = token
        self.maxUploadBytes = maxUploadBytes
        self.onSessionExpired = onSessionExpired
    }

    var authorization: String? { token.map { "Bearer \($0)" } }

    func endpoint(_ path: String, query: [URLQueryItem] = []) -> URL {
        url("/api/native/v1/" + path, query: query)
    }

    private func url(_ path: String, query: [URLQueryItem] = []) -> URL {
        var components = URLComponents(url: installation.origin, resolvingAgainstBaseURL: false)!
        components.path = path
        components.queryItems = query.isEmpty ? nil : query
        return components.url!
    }

    private func request(_ url: URL, method: String = "GET", headers: [String: String] = [:]) -> URLRequest {
        precondition(installation.matches(url))
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.setValue(authorization, forHTTPHeaderField: "Authorization")
        for (key, value) in headers { request.setValue(value, forHTTPHeaderField: key) }
        return request
    }

    func discover() async throws -> NativeDiscovery {
        let (data, response) = try await Self.session.data(for: request(url("/api/native")))
        guard let http = response as? HTTPURLResponse else { throw ConnectionError.invalidResponse }
        if http.statusCode == 404 {
            if await identifiesLegacyWavecase() { throw ConnectionError.unsupportedServer }
            throw ConnectionError.notWavecase
        }
        try check(response, data: data)
        guard let info = try? JSONDecoder().decode(NativeDiscovery.self, from: data),
              info.product == "wavecase", info.maxUploadBytes > 0 else { throw ConnectionError.notWavecase }
        guard info.apiVersions.contains(1) else {
            if info.apiVersions.contains(where: { $0 > 1 }) { throw ConnectionError.newerServer }
            throw ConnectionError.unsupportedServer
        }
        return info
    }

    private func identifiesLegacyWavecase() async -> Bool {
        struct Manifest: Decodable {
            let name: String?
            let short_name: String?
        }
        guard let (data, response) = try? await Self.session.data(for: URLRequest(url: url("/manifest.webmanifest"))),
              let http = response as? HTTPURLResponse, http.statusCode == 200,
              let manifest = try? JSONDecoder().decode(Manifest.self, from: data) else { return false }
        return [manifest.name, manifest.short_name].contains("Wavecase")
    }

    func get<T: Decodable>(_ path: String, query: [URLQueryItem] = [],
                           headers: [String: String] = [:]) async throws -> T {
        try await decode(request(endpoint(path, query: query), headers: headers))
    }

    func post<T: Decodable>(_ path: String, fields: [String: String], file: NativeUpload? = nil,
                            query: [URLQueryItem] = [], onProgress: NativeTransferProgress.Handler? = nil) async throws -> T {
        let destination = endpoint(path, query: query)
        guard let file else { return try await decode(formRequest(destination, fields: fields)) }
        let boundary = UUID().uuidString
        let preparation = Task.detached(priority: .userInitiated) { [maxUploadBytes] in
            try Self.multipart(fields: fields, file: file, boundary: boundary, limit: maxUploadBytes)
        }
        let body = try await withTaskCancellationHandler {
            try await preparation.value
        } onCancel: {
            preparation.cancel()
        }
        defer { try? FileManager.default.removeItem(at: body) }
        try Task.checkCancellation()
        var upload = request(destination, method: "POST")
        upload.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        let size = (try? body.resourceValues(forKeys: [.fileSizeKey]).fileSize).flatMap { $0 > 0 ? Int64($0) : nil }
        await onProgress?(.transferring(bytes: 0, total: size))
        let (data, response) = try await withTransferProgress(onProgress) { updates in
            let delegate = updates.map { NativeTaskDelegate(updates: $0, uploadBytes: size) }
            return try await Self.session.upload(for: upload, fromFile: body, delegate: delegate)
        }
        try Task.checkCancellation()
        await onProgress?(.finishing)
        try check(response, data: data)
        return try JSONDecoder().decode(T.self, from: data)
    }

    func postJSON<T: Decodable, Body: Encodable>(_ path: String, body: Body,
                                                query: [URLQueryItem] = []) async throws -> T {
        try await decode(jsonRequest(path, body: body, query: query))
    }

    func submitForm(_ path: String, fields: [String: String], query: [URLQueryItem] = []) async throws {
        let (data, response) = try await Self.session.data(for: formRequest(endpoint(path, query: query), fields: fields))
        try check(response, data: data)
    }

    func submitJSON<Body: Encodable>(_ path: String, body: Body,
                                     query: [URLQueryItem] = []) async throws {
        let (data, response) = try await Self.session.data(for: jsonRequest(path, body: body, query: query))
        try check(response, data: data)
    }

    func signOut() async throws {
        let (data, response) = try await Self.session.data(for: request(endpoint("auth/logout"), method: "POST"))
        try check(response, data: data)
    }

    func asset(_ path: String, query: [URLQueryItem] = []) async throws -> Data {
        let (data, response) = try await Self.session.data(for: request(endpoint(path, query: query)))
        try check(response, data: data)
        return data
    }

    func download(_ path: String, fields: [String: String], query: [URLQueryItem] = [],
                  onProgress: NativeTransferProgress.Handler? = nil) async throws -> URL {
        let request = formRequest(endpoint(path, query: query), fields: fields)
        let (temporary, response) = try await withTransferProgress(onProgress) { updates in
            guard let updates else { return try await Self.session.download(for: request) }
            return try await Self.downloadFile(for: request, updates: updates)
        }
        defer { try? FileManager.default.removeItem(at: temporary) }
        try Task.checkCancellation()
        await onProgress?(.finishing)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        if !(200..<300).contains(status) {
            let stream = try FileHandle(forReadingFrom: temporary)
            defer { try? stream.close() }
            try check(response, data: (try? stream.read(upToCount: 4096)) ?? Data())
        }
        try check(response, data: Data())
        guard response.mimeType == "application/zip" else { throw ConnectionError.invalidResponse }
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        do {
            let suggested = response.suggestedFilename ?? "Wavecase.zip"
            let safeName = URL(fileURLWithPath: suggested).lastPathComponent
            let output = directory.appending(path: safeName.lowercased().hasSuffix(".zip") ? safeName : "Wavecase.zip")
            try FileManager.default.moveItem(at: temporary, to: output)
            try Task.checkCancellation()
            return output
        } catch {
            try? FileManager.default.removeItem(at: directory)
            throw error
        }
    }

    private static func downloadFile(for request: URLRequest, updates: NativeTaskDelegate.Updates) async throws -> NativeTaskDelegate.Download {
        // The async download convenience method does not deliver incremental download callbacks.
        let pending = OSAllocatedUnfairLock(initialState: (task: URLSessionDownloadTask?.none, cancelled: false))
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { completion in
                let task = session.downloadTask(with: request)
                task.delegate = NativeTaskDelegate(updates: updates, completion: completion)
                let cancelled = pending.withLock { state in
                    state.task = task
                    return state.cancelled
                }
                if cancelled { task.cancel() } else { task.resume() }
            }
        } onCancel: {
            let task = pending.withLock { state in
                state.cancelled = true
                return state.task
            }
            task?.cancel()
        }
    }

    private func withTransferProgress<Value>(_ onProgress: NativeTransferProgress.Handler?,
                                             operation: (NativeTaskDelegate.Updates?) async throws -> Value) async throws -> Value {
        guard let onProgress else { return try await operation(nil) }
        let (events, updates) = AsyncStream<NativeTransferProgress>.makeStream(bufferingPolicy: .bufferingNewest(1))
        return try await withThrowingTaskGroup(of: Void.self) { observers in
            observers.addTask {
                for await event in events { await onProgress(event) }
            }
            defer { updates.finish() }
            return try await operation(updates)
        }
    }

    private func check(_ response: URLResponse, data: Data) throws {
        guard let http = response as? HTTPURLResponse,
              let receivedURL = http.url, installation.matches(receivedURL)
        else { throw ConnectionError.invalidResponse }
        guard !(200..<300).contains(http.statusCode) else { return }
        struct APIError: Decodable { let error: String }
        let detail = (try? JSONDecoder().decode(APIError.self, from: data))?.error
        let status = http.statusCode
        if status == 401, token != nil { onSessionExpired?() }
        let fallback = switch status {
        case 401: "Sign in again to continue."
        case 403: "You don’t have access to this action."
        case 404: "This item is unavailable."
        case 409: "This item changed. Reload and try again."
        case 413: "This file is larger than the server allows."
        case 429: "Too many requests. Wait a moment and try again."
        default: "Wavecase couldn’t complete the request."
        }
        let plaintext = http.mimeType == "text/plain" && status < 500
            ? String(data: data.prefix(500), encoding: .utf8) : nil
        throw ConnectionError.http(status, detail ?? plaintext ?? fallback)
    }

    private func decode<T: Decodable>(_ request: URLRequest) async throws -> T {
        let (data, response) = try await Self.session.data(for: request)
        try check(response, data: data)
        return try JSONDecoder().decode(T.self, from: data)
    }

    private func formRequest(_ url: URL, fields: [String: String]) -> URLRequest {
        var request = request(url, method: "POST")
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        let allowed = CharacterSet.alphanumerics.intersection(.init(charactersIn: UnicodeScalar(0)!...UnicodeScalar(127)!))
            .union(.init(charactersIn: "-._~"))
        func encode(_ value: String) -> String {
            value.addingPercentEncoding(withAllowedCharacters: allowed)!
        }
        request.httpBody = Data(fields.sorted(by: { $0.key < $1.key }).map { "\(encode($0.key))=\(encode($0.value))" }.joined(separator: "&").utf8)
        return request
    }

    private func jsonRequest<Body: Encodable>(_ path: String, body: Body,
                                               query: [URLQueryItem]) throws -> URLRequest {
        var request = request(endpoint(path, query: query), method: "POST")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONEncoder().encode(body)
        return request
    }

    nonisolated private static func multipart(fields: [String: String], file: NativeUpload,
                                               boundary: String, limit: Int?) throws -> URL {
        let accessible = file.url.startAccessingSecurityScopedResource()
        defer { if accessible { file.url.stopAccessingSecurityScopedResource() } }
        if let limit, let size = try file.url.resourceValues(forKeys: [.fileSizeKey]).fileSize, size > limit {
            throw ConnectionError.uploadTooLarge(limit)
        }
        let temporary = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        FileManager.default.createFile(atPath: temporary.path, contents: nil, attributes: [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication])
        do {
            let output = try FileHandle(forWritingTo: temporary)
            defer { try? output.close() }
            let input = try FileHandle(forReadingFrom: file.url)
            defer { try? input.close() }
            func write(_ value: String) throws { try output.write(contentsOf: Data(value.utf8)) }
            func safe(_ value: String) -> String {
                value.replacingOccurrences(of: "\r", with: "_").replacingOccurrences(of: "\n", with: "_")
                    .replacingOccurrences(of: "\"", with: "_").replacingOccurrences(of: "\\", with: "_")
            }
            for (key, value) in fields {
                try write("--\(boundary)\r\nContent-Disposition: form-data; name=\"\(safe(key))\"\r\n\r\n\(value)\r\n")
            }
            let type = UTType(filenameExtension: file.url.pathExtension)?.preferredMIMEType ?? "application/octet-stream"
            try write("--\(boundary)\r\nContent-Disposition: form-data; name=\"\(safe(file.field))\"; filename=\"\(safe(file.url.lastPathComponent))\"\r\nContent-Type: \(type)\r\n\r\n")
            var size = 0
            while let chunk = try input.read(upToCount: 256 * 1024), !chunk.isEmpty {
                try Task.checkCancellation()
                size += chunk.count
                if let limit, size > limit { throw ConnectionError.uploadTooLarge(limit) }
                try output.write(contentsOf: chunk)
            }
            try write("\r\n--\(boundary)--\r\n")
            return temporary
        } catch {
            try? FileManager.default.removeItem(at: temporary)
            throw error
        }
    }
}
