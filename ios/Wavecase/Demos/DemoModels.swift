import CryptoKit
import Foundation

struct AudioMeasurements: Decodable, Sendable {
    let lufs: Double?
    let peak: Double?
    let truePeak: Double?
    let lra: Double?

    var gainDB: Double {
        guard let lufs, lufs.isFinite else { return 0 }
        return min(-16 - lufs, peak.flatMap { $0.isFinite ? -$0 : nil } ?? 0,
                   truePeak.flatMap { $0.isFinite ? -$0 - 0.01 : nil } ?? 0)
    }
}

struct DemoListing: Decodable {
    let tracks: [DemoListRow]
    let playable: [DemoPlayable]
    let availableSources: [String]
    var artists: [DemoArtistChoice]?
}

struct DemoArtistChoice: Decodable, Identifiable {
    let id: String
    let name: String
    let slug: String
}

struct DemoListRow: Decodable, Identifiable {
    let id: String
    let artistId: String?
    let title: String
    let artist: String
    let cover: Bool
    var favorite: Bool
    let versionCount: Int
    let updatedAt: String?
    let createdAt: String
    let latestVersion: String?
    let latestStatus: String?
    let latestState: String?
}

struct DemoPlayable: Decodable {
    let id: String
    let trackId: String
    let name: String
    let duration: Double?
    let revision: String
    let metadata: AudioMeasurements

    func item(for track: DemoListRow, using client: NativeClient) -> WavecaseAudioItem {
        WavecaseAudioItem(
            id: id, scopeID: trackId, title: track.title, artist: track.artist, version: name,
            source: client.endpoint("media/\(id)", query: [.init(name: "source", value: revision)]),
            artwork: track.cover ? client.endpoint("artwork/\(track.id)") : nil,
            workspaceDemoID: trackId,
            installation: client.installation.origin, authorization: client.authorization,
            gainDB: metadata.gainDB, duration: duration
        )
    }
}

struct DemoPage: Decodable {
    struct Track: Decodable {
        let id: String
        let title: String
        let artist: String
        let description: String
        let cover: Bool
        let coverRevision: String?
        let artistId: String?
        let createdAt: String?
    }

    struct Version: Decodable, Identifiable {
        let id: String
        let name: String
        let description: String
        let status: String
        let state: String
        let duration: Double?
        let uploadedAt: String?
        let peaks: [Double]?
        let metadata: AudioMeasurements
        let revision: String
        let canDownload: Bool
        let wavDownload: Bool
        let position: Int?
        let filename: String?
        let error: String?
        let download: Bool?
        let processing: Bool?

        var ready: Bool { state == "ready" && duration.map { $0 > 0 } == true }
    }

    struct Share: Decodable, Identifiable {
        let id: String
        let label: String
        let active: Bool
        let download: Bool
        let fromOrder: Int?
        let pinnedOrder: Int?
        let plays: Int?
        let downloads: Int?
    }

    struct Request: Decodable, Identifiable {
        let linkId: String
        let name: String?
        var id: String { linkId }
    }

    let track: Track
    let versions: [Version]
    let artists: [DemoArtistChoice]
    let requests: [Request]
    let links: [Share]
    let owner: Bool
    let preview: Bool
    let share: String?
    let shareUrl: URL?
    let artistUrl: String?
    let fingerprint: String

    var scopeQuery: [URLQueryItem] {
        var items: [URLQueryItem] = []
        if let share { items.append(.init(name: "share", value: share)) }
        if preview { items.append(.init(name: "preview", value: "1")) }
        return items
    }

    var coverQuery: [URLQueryItem] {
        scopeQuery + (track.coverRevision.map { [.init(name: "v", value: $0)] } ?? [])
    }

    func item(_ version: Version, client: NativeClient) -> WavecaseAudioItem {
        let query = scopeQuery + [.init(name: "source", value: version.revision)]
        return WavecaseAudioItem(
            id: version.id, scopeID: track.id, title: track.title, artist: track.artist,
            version: version.name, source: client.endpoint("media/\(version.id)", query: query),
            artwork: track.cover ? client.endpoint("artwork/\(track.id)", query: coverQuery) : nil,
            workspaceDemoID: owner && share == nil && !preview ? track.id : nil,
            installation: client.installation.origin, authorization: client.authorization,
            gainDB: version.metadata.gainDB, duration: version.duration
        )
    }
}

struct NativeFeedback: Decodable, Identifiable {
    let id: String
    let versionId: String
    let threadId: String?
    let linkId: String?
    let name: String
    let body: String?
    let start: Double?
    let end: Double?
    let owner: Bool
    let createdAt: String
    let canDelete: Bool
}

struct FeedbackSubmission: Encodable {
    let browser: UUID?
    let name: String
    let body: String
    let secret: String
    let threadId: String?
    let start: Double?
    let end: Double?

    func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encodeIfPresent(browser, forKey: .browser)
        try container.encode(name, forKey: .name)
        try container.encode(body, forKey: .body)
        try container.encode(secret, forKey: .secret)
        try container.encodeIfPresent(threadId, forKey: .threadId)
        try container.encode(start, forKey: .start)
        try container.encode(end, forKey: .end)
    }

    private enum CodingKeys: String, CodingKey { case browser, name, body, secret, threadId, start, end }
}

@MainActor
enum ConsumerIdentity {
    private static let defaults = UserDefaults.standard
    private static func key(_ client: NativeClient, _ field: String) -> String {
        "listener.\(client.installation.id).\(field)"
    }

    static func browser(for client: NativeClient) -> UUID {
        let key = key(client, "browser")
        if let stored = defaults.string(forKey: key), let id = UUID(uuidString: stored) { return id }
        let id = UUID()
        defaults.set(id.uuidString, forKey: key)
        return id
    }

    static func secret(for client: NativeClient) -> String {
        let key = key(client, "deleteSecret")
        if let stored = defaults.string(forKey: key) { return stored }
        let secret = UUID().uuidString + UUID().uuidString
        defaults.set(secret, forKey: key)
        return secret
    }

    static func name(for client: NativeClient) -> String {
        defaults.string(forKey: key(client, "name")) ?? ""
    }

    static func setName(_ name: String, for client: NativeClient) {
        defaults.set(name, forKey: key(client, "name"))
    }

    static func markSeen(_ feedback: [NativeFeedback], page: DemoPage, client: NativeClient) -> Set<String> {
        let context = page.owner ? "workspace.\(page.track.id)" : "share.\(page.share ?? "")"
        let scope = SHA256.hash(data: Data(context.utf8)).description
        var unread: Set<String> = []
        for (version, items) in Dictionary(grouping: feedback, by: \.versionId) {
            let marker = key(client, "feedback.\(scope).\(version)")
            let prior = defaults.string(forKey: marker)
            if let prior {
                unread.formUnion(items.lazy.filter { $0.createdAt > prior && $0.owner != page.owner }.map(\.id))
            }
            if let latest = items.map(\.createdAt).max(), prior.map({ latest > $0 }) ?? true {
                defaults.set(latest, forKey: marker)
            }
        }
        return unread
    }
}

func wavecaseDate(_ value: String) -> Date? {
    (try? Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse(value)) ??
        (try? Date.ISO8601FormatStyle().parse(value))
}

func elapsedText(_ value: Double) -> String {
    let seconds = Int(value.isFinite ? min(max(value, 0), 86_400_000) : 0)
    return "\(seconds / 60):\(String(format: "%02d", seconds % 60))"
}
