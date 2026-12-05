import Foundation

struct CatalogLink: Decodable, Hashable {
    let label: String
    let url: URL
    let service: String?

    var serviceName: String? {
        switch service {
        case "spotify": "Spotify"
        case "deezer": "Deezer"
        case "soundcloud": "SoundCloud"
        case "amazon-music": "Amazon Music"
        case "qobuz": "Qobuz"
        case "youtube": "YouTube"
        case "apple-music": "Apple Music"
        case "tidal": "Tidal"
        case "tiktok": "TikTok"
        default: nil
        }
    }

    var symbol: String {
        switch service {
        case "youtube", "tiktok": "play.rectangle"
        case nil: "link"
        default: "music.note"
        }
    }
}

struct CatalogArtist: Decodable, Identifiable {
    let id: String
    let name: String
    let slug: String?
    let image: Bool
    let releases: Int?
    let bio: String?
    let links: [CatalogLink]?
}

struct CatalogArtistIndex: Decodable {
    let artists: [CatalogArtist]
}

struct CatalogArtistDetail: Decodable {
    struct Member: Decodable, Identifiable {
        let id: String
        let name: String
    }

    struct Invitation: Decodable, Identifiable {
        let id: String
        let label: String
        let expires: String
        let url: URL
    }

    let artist: CatalogArtist
    let demos: DemoListing
    let releases: [CatalogRelease]
    let membershipManager: Bool
    let manager: String
    let members: [Member]
    let invitations: [Invitation]
}

struct CatalogRelease: Decodable, Identifiable {
    let id: String
    let title: String
    let slug: String
    let kind: String
    let cover: Bool?
    let published: Bool?
    let releaseDate: String?
    let description: String?
    let metadata: [String: String]?
    let links: [CatalogLink]?
    let audioEnabled: Bool?

    var kindLabel: String {
        kind == "ep" ? "EP" : kind.capitalized
    }

    var summary: String {
        [kindLabel, (releaseDate ?? metadata?["releaseDate"]).flatMap { day in
            CatalogCalendarDate.date(day)?.formatted(date: .abbreviated, time: .omitted) ?? day
        }]
            .compactMap { $0 }
            .filter { !$0.isEmpty }
            .joined(separator: " · ")
    }
}

enum CatalogCalendarDate {
    private static func formatter() -> DateFormatter {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter
    }

    static func date(_ value: String) -> Date? { formatter().date(from: value) }
    static func text(_ date: Date) -> String { formatter().string(from: date) }
}

struct CatalogReleaseIndex: Decodable {
    struct Entry: Decodable, Identifiable {
        let artist: CatalogArtist
        let release: CatalogRelease
        var id: String { release.id }
    }

    let artists: [CatalogArtist]
    let releases: [Entry]
}

struct CatalogTrack: Decodable, Identifiable {
    struct Credits: Decodable {
        let artist: String?
        let guests: String?
        let version: String?
        let isrc: String?
        let songwriters: String?
        let producers: String?
        let credits: String?
        let explicit: Bool?

        var fields: [(String, String?)] {
            [("artist", artist), ("guests", guests), ("version", version), ("isrc", isrc),
             ("songwriters", songwriters), ("producers", producers), ("credits", credits)]
        }
    }

    let id: String
    let title: String
    let position: Int
    let metadata: Credits
    let duration: Double?
    let sampleRate: Int?
    let bitDepth: Int?
    let available: Bool
    let processing: Bool?
    let error: String?
    let revision: String?
    let audioMeasurements: AudioMeasurements?

    var durationText: String? {
        guard let duration, duration.isFinite, duration >= 0, duration <= Double(Int32.max) else { return nil }
        let seconds = Int(duration.rounded())
        return "\(seconds / 60):\(String(format: "%02d", seconds % 60))"
    }
}

struct CatalogReleaseDetail: Decodable {
    struct Stat: Decodable {
        let kind: String
        let trackId: String?
        let detail: String?
        let count: Int
    }

    struct Download: Decodable, Identifiable {
        let id: String
        let email: String?
        let detail: String?
        let createdAt: String
    }

    let artist: CatalogArtist
    let release: CatalogRelease
    let tracks: [CatalogTrack]
    let stats: [Stat]
    let page: Int
    let downloads: [Download]
}

struct CatalogPublicArtist: Decodable {
    let artist: CatalogArtist
    let releases: [CatalogRelease]
    let owner: Bool
    let preview: Bool
    let canonical: URL
}

struct CatalogArtistCredit: Decodable {
    let name: String
    let slug: String
}

struct CatalogPublicRelease: Decodable {
    let artist: CatalogArtistCredit
    let release: CatalogRelease
    let tracks: [CatalogTrack]
    let preview: Bool
    let owner: Bool
    let canonical: URL
}

struct CatalogSongwriter: Decodable {
    struct Entry: Decodable, Identifiable {
        let id: String
        let title: String
        let slug: String
        let kind: String
        let releaseDate: String?
        let artist: CatalogArtistCredit
    }

    let name: String
    let releases: [Entry]
}

struct CatalogActionResult: Decodable {
    let ok: Bool?
    let saved: Bool?
    let error: String?
    let location: String?
    let invitation: URL?
}

struct CatalogPerson: Decodable, Identifiable {
    let id: String
    let name: String
    let email: String
    let admin: Bool?
    let disabled: Bool?
}

struct CatalogAccount: Decodable {
    struct Key: Decodable, Identifiable {
        let id: String
        let createdAt: String?
        let lastUsedAt: String?
    }

    let user: CatalogPerson
    let keys: [Key]
}

struct CatalogAdministration: Decodable {
    struct Invitation: Decodable, Identifiable {
        let id: String
        let used: Bool
        let expires: String
    }

    let user: CatalogPerson
    let openRegistration: Bool
    let users: [CatalogPerson]
    let invitations: [Invitation]
}

struct CatalogArtistInvitation: Decodable {
    struct Artist: Decodable {
        let id: String
        let name: String
    }

    let artist: Artist
    let account: CatalogPerson
    let alreadyConnected: Bool
}

struct CatalogDownloadInfo: Decodable {
    struct Format: Decodable {
        let bytes: Double?
        let bitDepths: [Int]
        let sampleRates: [Int]

        var summary: String {
            var parts: [String] = []
            if let bytes, bytes.isFinite, bytes >= 0, bytes < Double(Int64.max) {
                let megabytes = bytes / 1_000_000
                let size = megabytes < 0.1 ? "<0.1" : megabytes.formatted(.number.precision(.fractionLength(0...1)))
                parts.append("About \(size) MB ZIP")
            } else {
                parts.append("Size available after preparation")
            }
            if let minimum = bitDepths.min(), let maximum = bitDepths.max() {
                parts.append(minimum == maximum ? "\(minimum)-bit" : "\(minimum)–\(maximum)-bit")
            }
            if let minimum = sampleRates.min(), let maximum = sampleRates.max() {
                let rate = (Double(minimum) / 1000).formatted()
                let endRate = (Double(maximum) / 1000).formatted()
                parts.append(minimum == maximum ? "\(rate) kHz" : "\(rate)–\(endRate) kHz")
            }
            return parts.joined(separator: " · ")
        }
    }

    let wav: Format?
    let flac: Format?
    let mp3: Format
    let original: Format

    subscript(format: String) -> Format? {
        switch format {
        case "wav": wav
        case "flac": flac
        case "mp3": mp3
        case "original": original
        default: nil
        }
    }
}

struct CatalogDownloadPackage: Decodable {
    struct Track: Decodable, Identifiable {
        let id: String
        let title: String
        let position: Int
    }

    let available: [Track]
    let included: [Track]
    let total: Int
    let revision: String?
    let formats: CatalogDownloadInfo?
}

func catalogDate(_ value: String) -> Date? {
    (try? Date(value, strategy: .iso8601.time(includingFractionalSeconds: true)))
        ?? (try? Date(value, strategy: .iso8601))
}

func catalogDateLabel(_ value: String) -> String {
    catalogDate(value)?.formatted(date: .abbreviated, time: .shortened) ?? value
}

func catalogActivityDateLabel(_ value: String) -> String {
    guard let date = catalogDate(value) else { return value }
    return date.formatted(Date.FormatStyle(date: .abbreviated, time: .shortened, timeZone: .gmt)) + " UTC"
}

func catalogSlug(_ value: String) -> String {
    let ascii = value.decomposedStringWithCompatibilityMapping
        .folding(options: [.diacriticInsensitive], locale: Locale(identifier: "en_US_POSIX"))
        .lowercased()
    let parts = ascii.split(whereSeparator: { character in
        !(character.isASCII && (character.isLetter || character.isNumber))
    })
    return String(parts.joined(separator: "-").prefix(100)).trimmingCharacters(in: CharacterSet(charactersIn: "-"))
}
