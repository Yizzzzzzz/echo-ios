import Foundation

enum Platform: String, CaseIterable, Codable, Identifiable {
    case kugou, kuwo, netease, bilibili, migu, qq, ximalaya
    var id: String { rawValue }
    var displayName: String {
        switch self {
        case .kugou: return "酷狗"
        case .kuwo: return "酷我"
        case .netease: return "网易云"
        case .bilibili: return "哔哩哔哩"
        case .migu: return "咪咕"
        case .qq: return "QQ音乐"
        case .ximalaya: return "喜马拉雅"
        }
    }
    /// Android search order: 酷狗/酷我/网易云/哔哩哔哩/咪咕, others after.
    static let searchOrder: [Platform] = [.kugou, .kuwo, .netease, .bilibili, .migu, .qq, .ximalaya]

    /// Platform source code matching LX scripts & Android PlaybackSources.kt.
    var sourceCode: String {
        switch self {
        case .kugou: return "kg"
        case .kuwo: return "kw"
        case .netease: return "wy"
        case .bilibili: return "bilibili"
        case .migu: return "mg"
        case .qq: return "tx"
        case .ximalaya: return "xm"
        }
    }

    static func from(sourceCode: String) -> Platform? {
        switch sourceCode.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "kg", "kugou": return .kugou
        case "kw", "kuwo": return .kuwo
        case "wy", "netease": return .netease
        case "bilibili", "bili": return .bilibili
        case "mg", "migu": return .migu
        case "tx", "qq": return .qq
        case "xm", "ximalaya": return .ximalaya
        default: return nil
        }
    }
}

struct Song: Identifiable, Codable, Equatable, Hashable {
    var id: String { "\(platform.rawValue):\(platform == .bilibili ? biliPartKey : platformId)" }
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

    /// 剥离喜马拉雅长文本 `raw["intro"]`，避免批量导入本地歌单时导致 `library.json` 膨胀。
    func strippingXimalayaIntro() -> Song {
        guard platform == .ximalaya, raw["intro"] != nil else { return self }
        var cleanedRaw = raw
        cleanedRaw.removeValue(forKey: "intro")
        return Song(
            platform: platform,
            platformId: platformId,
            title: title,
            artist: artist,
            album: album,
            coverURL: coverURL,
            duration: duration,
            raw: cleanedRaw,
            artistId: artistId
        )
    }
}

enum PlaybackSourceKind: String, Codable, Hashable, Sendable {
    case direct
    case imported = "import"
    case cross
    case gd
}

struct PlaybackSource: Codable, Hashable, Sendable {
    let kind: PlaybackSourceKind
    let platform: String
    let trackId: String

    init(kind: PlaybackSourceKind, platform: String = "", trackId: String = "") {
        self.kind = kind
        self.platform = platform
        self.trackId = trackId
    }

    var isPinnable: Bool {
        kind != .gd
    }

    var targetPlatform: Platform? {
        Platform.from(sourceCode: platform)
    }

    func encodeString() -> String {
        "1:\(kind.rawValue):\(platform):\(trackId)"
    }

    static func decodeString(_ raw: String?) -> PlaybackSource? {
        guard let raw else { return nil }
        let parts = raw.split(separator: ":", omittingEmptySubsequences: false).map(String.init)
        guard parts.count == 4, parts[0] == "1" else { return nil }
        let kindRaw = parts[1]
        let platform = parts[2]
        let track = parts[3]
        guard let kind = PlaybackSourceKind(rawValue: kindRaw), kind != .gd else { return nil }
        guard ["tx", "kg", "kw", "wy", "mg"].contains(platform) else { return nil }
        switch kind {
        case .cross:
            if !track.isEmpty {
                guard track.range(of: #"^[A-Za-z0-9_.\-]{1,256}$"#, options: .regularExpression) != nil else {
                    return nil
                }
            }
        case .direct:
            guard track.isEmpty else { return nil }
        case .imported:
            guard track.isEmpty else { return nil }
        case .gd:
            return nil
        }
        return PlaybackSource(kind: kind, platform: platform, trackId: track)
    }
}

extension URL {
    var isAudioPlaylist: Bool {
        ["m3u8", "m3u"].contains(pathExtension.lowercased())
    }
}

struct ResolvedAudio: Sendable {
    var candidateID: String?
    // Only set on the winner of the isolated automatic pin attempt.
    var attemptedPin: PlaybackSource?
    let url: URL
    let sourceName: String
    let headers: [String: String]
    let backupURLs: [URL]
    private(set) var playbackSource: PlaybackSource?
    private(set) var probedDuration: TimeInterval?

    init(
        url: URL,
        sourceName: String,
        headers: [String: String] = [:],
        backupURLs: [URL] = [],
        playbackSource: PlaybackSource? = nil,
        probedDuration: TimeInterval? = nil
    ) {
        self.url = url
        self.sourceName = sourceName
        self.headers = headers
        self.backupURLs = backupURLs
        self.playbackSource = playbackSource
        self.probedDuration = probedDuration
    }

    func withSource(_ source: PlaybackSource?) -> ResolvedAudio {
        var copy = self
        copy.playbackSource = source
        return copy
    }

    func withSourceName(_ name: String) -> ResolvedAudio {
        var copy = ResolvedAudio(
            url: url,
            sourceName: name,
            headers: headers,
            backupURLs: backupURLs,
            playbackSource: playbackSource,
            probedDuration: probedDuration
        )
        copy.candidateID = candidateID
        copy.attemptedPin = attemptedPin
        return copy
    }

    func withProbedDuration(_ duration: TimeInterval?) -> ResolvedAudio {
        var copy = self
        copy.probedDuration = duration
        return copy
    }

    func replacingURL(_ url: URL, backups: [URL]) -> ResolvedAudio {
        var copy = ResolvedAudio(url: url, sourceName: sourceName, headers: headers,
                                 backupURLs: backups, playbackSource: playbackSource)
        copy.candidateID = candidateID
        copy.attemptedPin = attemptedPin
        return copy
    }
}
