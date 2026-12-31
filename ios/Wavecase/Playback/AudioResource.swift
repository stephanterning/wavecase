import AVFoundation
import Foundation
import UniformTypeIdentifiers

// All AVFoundation loading callbacks and request mutations run on this queue.
// The player's UI and media-clock queries must never block the byte supply.
@globalActor
actor AudioLoading {
    static let shared = AudioLoading()
    nonisolated let queue = DispatchSerialQueue(label: "Wavecase.AudioLoading", qos: .userInitiated)
    nonisolated var unownedExecutor: UnownedSerialExecutor { queue.asUnownedSerialExecutor() }
}

// A custom resource scheme lets AVFoundation use authenticated HTTP ranges through
// a documented API. The original URL and authorization stay within this loader.
@AudioLoading
final class AudioResource: NSObject, @preconcurrency AVAssetResourceLoaderDelegate {
    enum Failure: Error {
        case invalidSource
        case invalidResponse
        case preparing
        case temporary
        case unavailable
        case accessLost(session: Bool)
    }

    private let transfer: AudioTransfer
    private let accessLost: @MainActor (Bool) -> Void
    private var requests: [ObjectIdentifier: Task<Void, Never>] = [:]
    private var closed = false

    nonisolated init(item: WavecaseAudioItem, accessLost: @escaping @MainActor (Bool) -> Void) throws {
        transfer = try AudioTransfer(item: item)
        self.accessLost = accessLost
        super.init()
    }

    nonisolated func makeAsset() -> AVURLAsset {
        let asset = AVURLAsset(url: URL(string: "wavecase-audio://asset/\(UUID().uuidString)")!)
        asset.resourceLoader.setDelegate(self, queue: AudioLoading.shared.queue)
        return asset
    }

    nonisolated func close() {
        Task { @AudioLoading in cancelRequests() }
    }

    private func cancelRequests() {
        closed = true
        for task in requests.values { task.cancel() }
        requests.removeAll()
    }

    func revalidate() async throws {
        _ = try await transfer.inspect()
    }

    func resourceLoader(
        _ resourceLoader: AVAssetResourceLoader,
        didCancel request: AVAssetResourceLoadingRequest
    ) {
        requests.removeValue(forKey: ObjectIdentifier(request))?.cancel()
    }

    func resourceLoader(
        _ resourceLoader: AVAssetResourceLoader,
        shouldWaitForLoadingOfRequestedResource request: AVAssetResourceLoadingRequest
    ) -> Bool {
        guard !closed else { return false }
        let identity = ObjectIdentifier(request)
        // An accepted request needs a result even when we close the player.
        // Only AVFoundation's own cancellation releases that obligation.
        requests[identity] = Task { [self] in
            defer { requests.removeValue(forKey: identity) }
            do {
                try Task.checkCancellation()
                try await load(request)
                try Task.checkCancellation()
                guard !request.isCancelled, !request.isFinished else { return }
                request.finishLoading()
            } catch {
                guard !request.isCancelled, !request.isFinished else { return }
                if Task.isCancelled {
                    request.finishLoading(with: URLError(.cancelled))
                    return
                }
                request.finishLoading(with: error)
                if case let Failure.accessLost(session) = error { await accessLost(session) }
            }
        }
        return true
    }

    private func load(_ request: AVAssetResourceLoadingRequest) async throws {
        guard let dataRequest = request.dataRequest else {
            let info = try await transfer.inspect()
            try Task.checkCancellation()
            try apply(info, to: request)
            return
        }

        let start = max(dataRequest.currentOffset, dataRequest.requestedOffset)
        guard start >= 0 else { throw Failure.invalidResponse }
        let limit: Int64
        if dataRequest.requestsAllDataToEndOfResource {
            // requestedLength is undefined for this kind of request.
            limit = Int64.max
        } else {
            let (end, overflow) = dataRequest.requestedOffset.addingReportingOverflow(Int64(dataRequest.requestedLength))
            guard !overflow, end >= start else { throw Failure.invalidResponse }
            limit = end
        }
        var cursor = start
        if cursor >= limit, request.contentInformationRequest != nil {
            let info = try await transfer.inspect()
            try Task.checkCancellation()
            try apply(info, to: request)
        }
        while cursor < limit {
            try Task.checkCancellation()
            // AVFoundation cancels its request when its read-ahead is full.
            // Never gate a seek or a queued pass on another item's buffer.
            let length = min(limit - cursor, cursor == start ? 512 * 1_024 : 1_024 * 1_024)
            let (info, data) = try await transfer.read(at: cursor, length: length)
            try Task.checkCancellation()
            guard !request.isCancelled else { return }
            try apply(info, to: request)
            if data.isEmpty { break }
            dataRequest.respond(with: data)
            cursor += Int64(data.count)
            if cursor >= info.length { break }
        }
    }

    private func apply(_ info: AudioTransfer.Info, to request: AVAssetResourceLoadingRequest) throws {
        guard let content = request.contentInformationRequest else { return }
        guard let type = UTType(mimeType: info.mime)?.identifier else { throw Failure.invalidResponse }
        if let types = content.allowedContentTypes, !types.isEmpty, !types.contains(type) {
            throw Failure.invalidResponse
        }
        content.contentType = type
        content.contentLength = info.length
        content.isByteRangeAccessSupported = true
    }
}

/// Shared by the audio and artwork requests. Redirects could forward private
/// playback secrets or content references to a different origin.
final class WavecaseNoRedirects: NSObject, URLSessionTaskDelegate, Sendable {
    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping @Sendable (URLRequest?) -> Void
    ) {
        completionHandler(nil)
    }
}

func isWavecaseMediaURL(_ url: URL, on installation: URL) -> Bool {
    // Compare canonical URL components, never a partial host or URL string.
    url.scheme?.lowercased() == "https"
        && installation.scheme?.lowercased() == "https"
        && url.host != nil
        && url.host?.lowercased() == installation.host?.lowercased()
        && (url.port ?? 443) == (installation.port ?? 443)
        && url.user == nil && url.password == nil && url.fragment == nil
}

func wavecaseMediaSession() -> URLSession {
    let configuration = URLSessionConfiguration.ephemeral
    configuration.urlCache = nil
    configuration.httpCookieStorage = nil
    configuration.httpShouldSetCookies = false
    configuration.urlCredentialStorage = nil
    configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
    configuration.timeoutIntervalForRequest = 20
    configuration.timeoutIntervalForResource = 35
    return URLSession(configuration: configuration, delegate: WavecaseNoRedirects(), delegateQueue: nil)
}

// Deliver whole network buffers instead of iterating once per audio byte.
// Bound the stream at the producer even if a server ignores Range.
private final class RangeBody: NSObject, URLSessionDataDelegate, Sendable {
    private let chunks = AsyncThrowingStream.makeStream(of: Data.self)
    private let limit: Int64

    init(limit: Int64) { self.limit = limit }

    func urlSession(
        _ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse
    ) async -> URLSession.ResponseDisposition {
        guard let http = response as? HTTPURLResponse, http.statusCode == 206 else {
            // Let the caller handle the status immediately, without reading an error body.
            chunks.continuation.finish()
            return .cancel
        }
        let encoding = http.value(forHTTPHeaderField: "Content-Encoding")?.lowercased()
        guard http.expectedContentLength <= limit, encoding == nil || encoding == "identity" else {
            chunks.continuation.finish(throwing: AudioResource.Failure.invalidResponse)
            return .cancel
        }
        return .allow
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive chunk: Data) {
        guard dataTask.countOfBytesReceived <= limit else {
            chunks.continuation.finish(throwing: AudioResource.Failure.invalidResponse)
            dataTask.cancel()
            return
        }
        chunks.continuation.yield(chunk)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        chunks.continuation.finish(throwing: error)
    }

    func read(_ task: URLSessionDataTask) async throws -> (Data, URLResponse) {
        task.delegate = self
        task.resume()
        defer { task.cancel() }
        var data = Data()
        for try await chunk in chunks.stream {
            guard chunk.count <= limit - Int64(data.count) else { throw AudioResource.Failure.invalidResponse }
            data.append(chunk)
        }
        try Task.checkCancellation()
        guard let response = task.response else { throw AudioResource.Failure.invalidResponse }
        return (data, response)
    }
}

private actor AudioTransfer {
    struct Info: Equatable {
        let length: Int64
        let mime: String
        let tag: String?
    }

    private let source: URL
    private let authorization: String?
    private let session = wavecaseMediaSession()
    private var identity: Info?
    // Keep the opening in memory for replay. At the maximum playback rate
    // this bridges about 29 seconds without competing with the outgoing tail.
    private let openingLimit = 8 * 1_024 * 1_024
    private var opening = Data()

    init(item: WavecaseAudioItem) throws {
        guard isWavecaseMediaURL(item.source, on: item.installation) else {
            throw AudioResource.Failure.invalidSource
        }
        source = item.source
        authorization = item.authorization
    }

    deinit { session.invalidateAndCancel() }

    func inspect() async throws -> Info {
        try await retry(for: .seconds(8)) { try await inspectOnce() }
    }

    private func inspectOnce() async throws -> Info {
        var request = makeRequest()
        request.httpMethod = "HEAD"
        request.timeoutInterval = 5
        let (_, rawResponse) = try await session.data(for: request)
        let response = try validate(rawResponse, expectedStatus: 200)
        guard response.value(forHTTPHeaderField: "Accept-Ranges")?.lowercased() == "bytes",
              let length = Int64(response.value(forHTTPHeaderField: "Content-Length") ?? ""),
              length > 0 else { throw AudioResource.Failure.invalidResponse }
        return try record(response, length: length)
    }

    func read(at offset: Int64, length: Int64) async throws -> (Info, Data) {
        if offset < opening.count {
            // Recheck the grant and source revision before reusing protected bytes.
            let info = try await inspect()
            let start = Int(offset)
            let end = min(start + Int(length), opening.count)
            return (info, opening.subdata(in: start..<end))
        }
        let (info, data) = try await retry(for: .seconds(30)) { try await fetch(at: offset, length: length) }
        try Task.checkCancellation()
        if offset == opening.count, opening.count < openingLimit, data.count > 2 {
            opening.append(data.prefix(openingLimit - opening.count))
        }
        return (info, data)
    }

    private func retry<T: Sendable>(for duration: Duration, _ operation: () async throws -> T) async throws -> T {
        let deadline = ContinuousClock.now.advanced(by: duration)
        var delay = 250
        while true {
            try Task.checkCancellation()
            do {
                return try await operation()
            } catch AudioResource.Failure.temporary, URLError.networkConnectionLost, URLError.timedOut,
                    URLError.notConnectedToInternet, URLError.cannotConnectToHost, URLError.cannotFindHost {
                guard ContinuousClock.now.advanced(by: .milliseconds(delay)) < deadline else {
                    throw AudioResource.Failure.temporary
                }
                try await Task.sleep(for: .milliseconds(delay))
                delay = min(delay * 2, 2_000)
            }
        }
    }

    private func fetch(at offset: Int64, length: Int64) async throws -> (Info, Data) {
        if let identity, offset >= identity.length { return (identity, Data()) }
        let (end, overflow) = offset.addingReportingOverflow(length - 1)
        guard !overflow else { throw AudioResource.Failure.invalidResponse }
        var request = makeRequest()
        // A silent connection must not consume the entire forward buffer.
        request.timeoutInterval = 5
        request.setValue("bytes=\(offset)-\(end)", forHTTPHeaderField: "Range")
        let (data, rawResponse) = try await RangeBody(limit: length).read(session.dataTask(with: request))
        let response = try validate(rawResponse, expectedStatus: 206)
        guard let range = contentRange(response), range.start == offset,
              range.end == min(end, range.total - 1) else {
            throw AudioResource.Failure.invalidResponse
        }
        let info = try record(response, length: range.total)
        let count = Int(range.end - range.start + 1)
        guard response.expectedContentLength == -1 || response.expectedContentLength == count,
              data.count <= count else { throw AudioResource.Failure.invalidResponse }
        guard data.count == count else { throw AudioResource.Failure.temporary }
        return (info, data)
    }

    private func makeRequest() -> URLRequest {
        var request = URLRequest(url: source)
        request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
        request.setValue("no-cache", forHTTPHeaderField: "Cache-Control")
        if let authorization { request.setValue(authorization, forHTTPHeaderField: "Authorization") }
        if let tag = identity?.tag, !tag.hasPrefix("W/") {
            request.setValue(tag, forHTTPHeaderField: "If-Match")
        }
        return request
    }

    private func validate(_ response: URLResponse, expectedStatus: Int) throws -> HTTPURLResponse {
        guard let response = response as? HTTPURLResponse,
              response.url == source else { throw AudioResource.Failure.invalidResponse }
        switch response.statusCode {
        case expectedStatus: return response
        case 202: throw AudioResource.Failure.preparing
        case 401: throw AudioResource.Failure.accessLost(session: authorization != nil)
        case 403, 404, 409, 410, 412: throw AudioResource.Failure.accessLost(session: false)
        case 502...504: throw AudioResource.Failure.temporary
        default: throw AudioResource.Failure.unavailable
        }
    }

    private func record(_ response: HTTPURLResponse, length: Int64) throws -> Info {
        let mime = response.mimeType?.lowercased() ?? ""
        guard mime.hasPrefix("audio/"), UTType(mimeType: mime) != nil else {
            throw AudioResource.Failure.invalidResponse
        }
        let info = Info(length: length, mime: mime, tag: response.value(forHTTPHeaderField: "ETag"))
        if let identity, info != identity { throw AudioResource.Failure.accessLost(session: false) }
        identity = info
        return info
    }

    private func contentRange(_ response: HTTPURLResponse) -> (start: Int64, end: Int64, total: Int64)? {
        guard let value = response.value(forHTTPHeaderField: "Content-Range"),
              value.hasPrefix("bytes ") else { return nil }
        let parts = value.dropFirst(6).split(separator: "/", omittingEmptySubsequences: false)
        guard parts.count == 2, let total = Int64(parts[1]) else { return nil }
        let range = parts[0].split(separator: "-", omittingEmptySubsequences: false)
        guard range.count == 2, let start = Int64(range[0]), let end = Int64(range[1]),
              start >= 0, end >= start, total > end else { return nil }
        return (start, end, total)
    }
}
