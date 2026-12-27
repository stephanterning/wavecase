import AVFoundation
import Foundation
import UniformTypeIdentifiers

// A custom resource scheme lets AVFoundation use authenticated HTTP ranges through
// a documented API. The original URL and authorization stay within this loader.
@MainActor
final class AudioResource: NSObject, AVAssetResourceLoaderDelegate {
    enum Failure: Error {
        case invalidSource
        case invalidResponse
        case preparing
        case temporary
        case unavailable
        case accessLost(session: Bool)
    }

    let asset: AVURLAsset
    var hasEnoughAudioAhead: (@MainActor () -> Bool)?
    private let transfer: AudioTransfer
    private let accessLost: @MainActor (Bool) -> Void
    private var requests: [ObjectIdentifier: Task<Void, Never>] = [:]
    private var closed = false

    init(item: WavecaseAudioItem, accessLost: @escaping @MainActor (Bool) -> Void) throws {
        transfer = try AudioTransfer(item: item)
        asset = AVURLAsset(url: URL(string: "wavecase-audio://asset/\(UUID().uuidString)")!)
        self.accessLost = accessLost
        super.init()
        asset.resourceLoader.setDelegate(self, queue: .main)
    }

    func close() {
        closed = true
        for task in requests.values { task.cancel() }
        requests.removeAll()
        asset.cancelLoading()
    }

    func revalidate() async throws {
        _ = try await transfer.inspect()
    }

    nonisolated func resourceLoader(
        _ resourceLoader: AVAssetResourceLoader,
        shouldWaitForLoadingOfRequestedResource request: AVAssetResourceLoadingRequest
    ) -> Bool {
        // The resource loader was explicitly assigned the main queue at creation.
        MainActor.assumeIsolated { start(request) }
    }

    nonisolated func resourceLoader(
        _ resourceLoader: AVAssetResourceLoader,
        didCancel request: AVAssetResourceLoadingRequest
    ) {
        MainActor.assumeIsolated { requests.removeValue(forKey: ObjectIdentifier(request))?.cancel() }
    }

    private func start(_ request: AVAssetResourceLoadingRequest) -> Bool {
        guard !closed else { return false }
        let identity = ObjectIdentifier(request)
        requests[identity] = Task { [weak self] in
            guard let self else { return }
            defer { requests.removeValue(forKey: identity) }
            do {
                try await load(request)
                guard !Task.isCancelled, !request.isCancelled else { return }
                request.finishLoading()
            } catch {
                guard !Task.isCancelled, !request.isCancelled else { return }
                request.finishLoading(with: error)
                if case let Failure.accessLost(session) = error { accessLost(session) }
            }
        }
        return true
    }

    private func load(_ request: AVAssetResourceLoadingRequest) async throws {
        guard let dataRequest = request.dataRequest else {
            let info = try await transfer.inspect()
            try Task.checkCancellation()
            apply(info, to: request)
            return
        }

        let start = max(dataRequest.currentOffset, dataRequest.requestedOffset)
        let (end, overflow) = dataRequest.requestedOffset.addingReportingOverflow(Int64(dataRequest.requestedLength))
        guard start >= 0, !overflow else { throw Failure.invalidResponse }
        var cursor = start
        let limit = dataRequest.requestsAllDataToEndOfResource ? Int64.max : end
        if cursor >= limit, request.contentInformationRequest != nil {
            let info = try await transfer.inspect()
            try Task.checkCancellation()
            apply(info, to: request)
        }
        while cursor < limit {
            try Task.checkCancellation()
            // A new range can be a seek or a queued repeat. The outgoing item's
            // full buffer must not prevent the new range from getting started.
            while cursor - start >= 2 * 1_024 * 1_024, hasEnoughAudioAhead?() == true {
                try await Task.sleep(for: .milliseconds(150))
            }
            let length = min(limit - cursor, 512 * 1_024)
            let (info, data) = try await transfer.read(at: cursor, length: length)
            try Task.checkCancellation()
            apply(info, to: request)
            if data.isEmpty { break }
            dataRequest.respond(with: data)
            cursor += Int64(data.count)
            if cursor >= info.length { break }
        }
    }

    private func apply(_ info: AudioTransfer.Info, to request: AVAssetResourceLoadingRequest) {
        guard let content = request.contentInformationRequest else { return }
        content.contentType = UTType(mimeType: info.mime)?.identifier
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

    init(item: WavecaseAudioItem) throws {
        guard isWavecaseMediaURL(item.source, on: item.installation) else {
            throw AudioResource.Failure.invalidSource
        }
        source = item.source
        authorization = item.authorization
    }

    deinit { session.invalidateAndCancel() }

    func inspect() async throws -> Info {
        var request = makeRequest()
        request.httpMethod = "HEAD"
        let (_, rawResponse) = try await session.data(for: request)
        let response = try validate(rawResponse, expectedStatus: 200)
        guard response.value(forHTTPHeaderField: "Accept-Ranges")?.lowercased() == "bytes",
              let length = Int64(response.value(forHTTPHeaderField: "Content-Length") ?? ""),
              length > 0 else { throw AudioResource.Failure.invalidResponse }
        return try record(response, length: length)
    }

    func read(at offset: Int64, length: Int64) async throws -> (Info, Data) {
        // Keep the same AVFoundation request alive through a short outage.
        // Each attempt rechecks access and revision before delivering any bytes.
        let deadline = ContinuousClock.now.advanced(by: .seconds(12))
        var delay = 250
        while true {
            try Task.checkCancellation()
            do {
                return try await fetch(at: offset, length: length)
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
        let (bytes, rawResponse) = try await session.bytes(for: request)
        do {
            let response = try validate(rawResponse, expectedStatus: 206)
            guard let range = contentRange(response), range.start == offset,
                  range.end == min(end, range.total - 1) else {
                throw AudioResource.Failure.invalidResponse
            }
            let info = try record(response, length: range.total)
            let count = Int(range.end - range.start + 1)
            guard response.expectedContentLength == -1 || response.expectedContentLength == count else {
                throw AudioResource.Failure.invalidResponse
            }
            var data = Data(capacity: count)
            for try await byte in bytes {
                guard data.count < count else { throw AudioResource.Failure.invalidResponse }
                data.append(byte)
            }
            guard data.count == count else { throw AudioResource.Failure.invalidResponse }
            return (info, data)
        } catch {
            bytes.task.cancel()
            throw error
        }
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
