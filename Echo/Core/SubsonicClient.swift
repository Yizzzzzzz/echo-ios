import CryptoKit
import Foundation

/// 032 Navidrome / Subsonic 音乐服务器配置与基础客户端
struct SubsonicServerConfig: Codable, Equatable, Sendable {
    var baseURL: String
    var username: String

    static let configStorageKey = "echo.subsonic.config.v1"
    static let passwordKeychainAccount = "subsonic.password"

    var isValid: Bool {
        normalizedBaseURL != nil && !username.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var normalizedBaseURL: URL? {
        let trimmed = baseURL.trimmingCharacters(in: .whitespacesAndNewlines).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard let url = URL(string: trimmed),
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              !(url.host ?? "").isEmpty else {
            return nil
        }
        return url
    }
}

struct SubsonicArtist: Identifiable, Codable, Equatable, Sendable {
    let id: String
    let name: String
    let albumCount: Int
}

struct SubsonicAlbum: Identifiable, Codable, Equatable, Sendable {
    let id: String
    let name: String
    let artist: String
    let songCount: Int
    let year: Int?
}

struct SubsonicTrack: Identifiable, Codable, Equatable, Sendable {
    let id: String
    let title: String
    let artist: String
    let album: String
    let duration: Int
    let track: Int?
}

enum SubsonicError: LocalizedError {
    case invalidConfig
    case httpError(Int)
    case apiError(Int, String)
    case invalidResponse

    var errorDescription: String? {
        switch self {
        case .invalidConfig: return "服务器地址、用户名或密码不完整"
        case .httpError(let code): return "HTTP 请求失败（状态码 \(code)）"
        case .apiError(let code, let message): return "Subsonic 错误 (\(code))：\(message)"
        case .invalidResponse: return "无法解析 Subsonic 服务器响应"
        }
    }
}

struct SubsonicClient: Sendable {
    static let apiVersion = "1.16.1"
    static let clientName = "Echo-iOS"

    static func md5Hex(_ input: String) -> String {
        let digest = Insecure.MD5.hash(data: Data(input.utf8))
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    private func buildURL(config: SubsonicServerConfig, password: String, endpoint: String, extraQuery: [URLQueryItem] = []) throws -> URL {
        guard let base = config.normalizedBaseURL else { throw SubsonicError.invalidConfig }
        let user = config.username.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !user.isEmpty, !password.isEmpty else { throw SubsonicError.invalidConfig }

        let salt = String(UUID().uuidString.prefix(8)).lowercased()
        let token = Self.md5Hex(password + salt)

        var components = URLComponents(url: base.appendingPathComponent("rest/\(endpoint)"), resolvingAgainstBaseURL: false)
        var items: [URLQueryItem] = [
            URLQueryItem(name: "u", value: user),
            URLQueryItem(name: "t", value: token),
            URLQueryItem(name: "s", value: salt),
            URLQueryItem(name: "v", value: Self.apiVersion),
            URLQueryItem(name: "c", value: Self.clientName),
            URLQueryItem(name: "f", value: "json")
        ]
        items.append(contentsOf: extraQuery)
        components?.queryItems = items
        guard let finalURL = components?.url else { throw SubsonicError.invalidConfig }
        return finalURL
    }

    private func requestJSON(config: SubsonicServerConfig, password: String, endpoint: String, extraQuery: [URLQueryItem] = []) async throws -> [String: Any] {
        let url = try buildURL(config: config, password: password, endpoint: endpoint, extraQuery: extraQuery)
        let req = URLRequest(url: url, timeoutInterval: 15)
        let (data, response) = try await URLSession.shared.data(for: req)
        guard let http = response as? HTTPURLResponse else { throw SubsonicError.invalidResponse }
        guard (200...299).contains(http.statusCode) else { throw SubsonicError.httpError(http.statusCode) }
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let subsonic = root["subsonic-response"] as? [String: Any] else {
            throw SubsonicError.invalidResponse
        }
        if let status = subsonic["status"] as? String, status != "ok" {
            let err = subsonic["error"] as? [String: Any]
            let code = err?["code"] as? Int ?? -1
            let message = err?["message"] as? String ?? "未知错误"
            throw SubsonicError.apiError(code, message)
        }
        return subsonic
    }

    func ping(config: SubsonicServerConfig, password: String) async throws -> String {
        let body = try await requestJSON(config: config, password: password, endpoint: "ping.view")
        let version = body["version"] as? String ?? "unknown"
        let serverType = body["type"] as? String ?? "Subsonic"
        return "\(serverType) (API \(version))"
    }

    func getArtists(config: SubsonicServerConfig, password: String) async throws -> [SubsonicArtist] {
        let body = try await requestJSON(config: config, password: password, endpoint: "getArtists.view")
        guard let artistsRoot = body["artists"] as? [String: Any],
              let indexes = artistsRoot["index"] as? [[String: Any]] else {
            return []
        }
        var result: [SubsonicArtist] = []
        for index in indexes {
            guard let list = index["artist"] as? [[String: Any]] else { continue }
            for item in list {
                let id = String(describing: item["id"] ?? "")
                let name = item["name"] as? String ?? ""
                let albumCount = item["albumCount"] as? Int ?? 0
                if !id.isEmpty, !name.isEmpty {
                    result.append(SubsonicArtist(id: id, name: name, albumCount: albumCount))
                }
            }
        }
        return result
    }

    func getArtistAlbums(config: SubsonicServerConfig, password: String, artistId: String) async throws -> [SubsonicAlbum] {
        let body = try await requestJSON(
            config: config,
            password: password,
            endpoint: "getArtist.view",
            extraQuery: [URLQueryItem(name: "id", value: artistId)]
        )
        guard let artistObj = body["artist"] as? [String: Any],
              let albums = artistObj["album"] as? [[String: Any]] else {
            return []
        }
        return albums.compactMap { item in
            let id = String(describing: item["id"] ?? "")
            let name = item["name"] as? String ?? ""
            guard !id.isEmpty, !name.isEmpty else { return nil }
            return SubsonicAlbum(
                id: id,
                name: name,
                artist: item["artist"] as? String ?? "",
                songCount: item["songCount"] as? Int ?? 0,
                year: item["year"] as? Int
            )
        }
    }

    func getAlbumTracks(config: SubsonicServerConfig, password: String, albumId: String) async throws -> [SubsonicTrack] {
        let body = try await requestJSON(
            config: config,
            password: password,
            endpoint: "getAlbum.view",
            extraQuery: [URLQueryItem(name: "id", value: albumId)]
        )
        guard let albumObj = body["album"] as? [String: Any],
              let songs = albumObj["song"] as? [[String: Any]] else {
            return []
        }
        return songs.compactMap { item in
            let id = String(describing: item["id"] ?? "")
            let title = item["title"] as? String ?? ""
            guard !id.isEmpty, !title.isEmpty else { return nil }
            return SubsonicTrack(
                id: id,
                title: title,
                artist: item["artist"] as? String ?? "",
                album: item["album"] as? String ?? "",
                duration: item["duration"] as? Int ?? 0,
                track: item["track"] as? Int
            )
        }
    }

    // MARK: - Export Helpers (JSON / M3U)

    static func exportM3U(title: String, tracks: [SubsonicTrack]) -> String {
        var lines = ["#EXTM3U", "#PLAYLIST:\(title)"]
        for track in tracks {
            lines.append("#EXTINF:\(track.duration),\(track.artist) - \(track.title)")
            lines.append("subsonic://track/\(track.id)")
        }
        return lines.joined(separator: "\n") + "\n"
    }

    static func writeTempExportFile(filename: String, content: Data) throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("EchoExports", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let safe = filename.replacingOccurrences(of: "/", with: "_")
        let url = dir.appendingPathComponent(safe)
        try content.write(to: url, options: .atomic)
        return url
    }
}
