import Foundation

struct WavecaseAudioItem: Equatable, Sendable, Identifiable {
    let id: String
    let scopeID: String
    let title: String
    let artist: String
    let version: String?
    let source: URL
    let artwork: URL?
    let workspaceDemoID: String?
    let installation: URL
    let authorization: String?
    let gainDB: Double
    let duration: Double?

    init(
        id: String,
        scopeID: String,
        title: String,
        artist: String = "",
        version: String? = nil,
        source: URL,
        artwork: URL? = nil,
        workspaceDemoID: String? = nil,
        installation: URL,
        authorization: String? = nil,
        gainDB: Double = 0,
        duration: Double? = nil
    ) {
        self.id = id
        self.scopeID = scopeID
        self.title = title
        self.artist = artist
        self.version = version
        self.source = source
        self.artwork = artwork
        self.workspaceDemoID = workspaceDemoID
        self.installation = installation
        self.authorization = authorization
        self.gainDB = gainDB
        self.duration = duration
    }

    func sameSource(as other: Self) -> Bool {
        id == other.id && scopeID == other.scopeID && source == other.source
            && installation == other.installation && authorization == other.authorization
    }

    func sharesScope(with other: Self) -> Bool {
        scopeID == other.scopeID && installation == other.installation && authorization == other.authorization
            && accessContext == other.accessContext
    }

    private var accessContext: [URLQueryItem] {
        let values = URLComponents(url: source, resolvingAgainstBaseURL: false)?.queryItems ?? []
        return values.filter { $0.name == "share" || $0.name == "preview" }.sorted { $0.name < $1.name }
    }
}
