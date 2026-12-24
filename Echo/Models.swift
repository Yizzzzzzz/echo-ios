import Foundation

enum Platform: String, CaseIterable, Codable, Identifiable {
    case kugou, kuwo, netease, bilibili, migu, qq
    var id: String { rawValue }
    var displayName: String {
        switch self {
        case .kugou: return "酷狗"
        case .kuwo: return "酷我"
        case .netease: return "网易云"
        case .bilibili: return "哔哩哔哩"
        case .migu: return "咪咕"
        case .qq: return "QQ音乐"
        }
    }
    /// Android search order: 酷狗/酷我/网易云/哔哩哔哩/咪咕, others after.
    static let searchOrder: [Platform] = [.kugou, .kuwo, .netease, .bilibili, .migu, .qq]
}

struct Song: Identifiable, Codable, Equatable, Hashable {
    var id: String { "\(platform.rawValue):\(platformId)" }
    let platform: Platform
    let platformId: String
    let title: String
    let artist: String
    let album: String?
    let coverURL: URL?
    let duration: TimeInterval?
    /// Raw platform payload kept for LX script resolution (musicInfo).
    let raw: [String: String]
    let artistId: String?

    init(
        platform: Platform,
        platformId: String,
        title: String,
        artist: String,
        album: String?,
        coverURL: URL?,
        duration: TimeInterval?,
        raw: [String: String],
        artistId: String? = nil
    ) {
        self.platform = platform
        self.platformId = platformId
        self.title = Self.strippingAudioExtension(title)
        self.artist = artist
        self.album = album
        self.coverURL = coverURL
        self.duration = duration
        self.raw = raw
        self.artistId = artistId
    }

    private enum CodingKeys: String, CodingKey {
        case platform, platformId, title, artist, album, coverURL, duration, raw, artistId
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.platform = try container.decode(Platform.self, forKey: .platform)
        self.platformId = try container.decode(String.self, forKey: .platformId)
        let rawTitle = try container.decode(String.self, forKey: .title)
        self.title = Self.strippingAudioExtension(rawTitle)
        self.artist = try container.decode(String.self, forKey: .artist)
        self.album = try container.decodeIfPresent(String.self, forKey: .album)
        self.coverURL = try container.decodeIfPresent(URL.self, forKey: .coverURL)
        self.duration = try container.decodeIfPresent(TimeInterval.self, forKey: .duration)
        self.raw = try container.decode([String: String].self, forKey: .raw)
        self.artistId = try container.decodeIfPresent(String.self, forKey: .artistId)
    }

    /// Strips a trailing audio file extension (e.g. ".mp3", ".flac") from display titles
    /// without touching mid-title occurrences or non-extension words.
    static func strippingAudioExtension(_ title: String) -> String {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let range = trimmed.range(
            of: #"\.(?:mp3|flac|m4a|wav|ogg|aac)$"#,
            options: [.regularExpression, .caseInsensitive]
        ) else {
            return title
        }
        let stripped = String(trimmed[..<range.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
        return stripped.isEmpty ? title : stripped
    }
}

struct ResolvedAudio: Sendable {
    var candidateID: String?
    let url: URL
    let sourceName: String
    let headers: [String: String]
    let backupURLs: [URL]

    init(
        url: URL,
        sourceName: String,
        headers: [String: String] = [:],
        backupURLs: [URL] = []
    ) {
        self.url = url
        self.sourceName = sourceName
        self.headers = headers
        self.backupURLs = backupURLs
    }
}
