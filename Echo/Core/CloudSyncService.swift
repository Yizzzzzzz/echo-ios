import Foundation

struct GitHubSyncConfig: Equatable, Sendable {
    var owner: String
    var repo: String
    var path: String
    var token: String

    var isValid: Bool {
        !owner.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
        !repo.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
        !path.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
        !token.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var endpointURL: URL? {
        let cleanOwner = owner.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanRepo = repo.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanPath = path.trimmingCharacters(in: .whitespacesAndNewlines).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard !cleanOwner.isEmpty, !cleanRepo.isEmpty, !cleanPath.isEmpty else { return nil }
        let encodedPath = cleanPath.split(separator: "/")
            .map { $0.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? String($0) }
            .joined(separator: "/")
        return URL(string: "https://api.github.com/repos/\(cleanOwner)/\(cleanRepo)/contents/\(encodedPath)")
    }
}

struct WebDAVSyncConfig: Equatable, Sendable {
    var urlString: String
    var username: String
    var password: String

    var isValid: Bool {
        endpointURL != nil
    }

    var endpointURL: URL? {
        guard let url = URL(string: urlString.trimmingCharacters(in: .whitespacesAndNewlines)),
              let scheme = url.scheme?.lowercased(),
              ["http", "https"].contains(scheme),
              !(url.host ?? "").isEmpty else { return nil }
        return url
    }

    var basicAuthHeader: String? {
        guard !username.isEmpty || !password.isEmpty else { return nil }
        let raw = "\(username):\(password)"
        return "Basic " + Data(raw.utf8).base64EncodedString()
    }
}

enum CloudSyncError: LocalizedError, Equatable {
    case invalidConfig
    case httpError(Int, String)
    case invalidResponse

    var errorDescription: String? {
        switch self {
        case .invalidConfig: return "同步配置不完整或地址无效"
        case .httpError(let code, let detail): return "服务器返回错误 (\(code))：\(detail)"
        case .invalidResponse: return "无法解析服务器响应"
        }
    }
}

struct GitHubContentPayload: Codable, Equatable {
    let sha: String?
    let content: String?
}

struct CloudSyncService: Sendable {
    // MARK: - GitHub Contents API

    static func parseGitHubContent(_ data: Data) throws -> (data: Data, sha: String?) {
        let decoded = try JSONDecoder().decode(GitHubContentPayload.self, from: data)
        guard let encoded = decoded.content else { throw CloudSyncError.invalidResponse }
        let cleaned = encoded.replacingOccurrences(of: "\n", with: "").replacingOccurrences(of: "\r", with: "")
        guard let raw = Data(base64Encoded: cleaned) else { throw CloudSyncError.invalidResponse }
        return (raw, decoded.sha)
    }

    static func makeGitHubPutBody(content: Data, sha: String?, message: String = "Echo library sync") throws -> Data {
        var body: [String: Any] = [
            "message": message,
            "content": content.base64EncodedString()
        ]
        if let sha, !sha.isEmpty {
            body["sha"] = sha
        }
        return try JSONSerialization.data(withJSONObject: body)
    }

    func pullGitHub(_ config: GitHubSyncConfig) async throws -> (data: Data?, sha: String?) {
        guard config.isValid, let url = config.endpointURL else { throw CloudSyncError.invalidConfig }
        var req = URLRequest(url: url, timeoutInterval: 20)
        req.httpMethod = "GET"
        req.setValue("Bearer \(config.token.trimmingCharacters(in: .whitespacesAndNewlines))", forHTTPHeaderField: "Authorization")
        req.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        req.setValue("Echo-iOS", forHTTPHeaderField: "User-Agent")

        let (data, response) = try await URLSession.shared.data(for: req)
        guard let http = response as? HTTPURLResponse else { throw CloudSyncError.invalidResponse }
        if http.statusCode == 404 {
            return (nil, nil)
        }
        guard (200...299).contains(http.statusCode) else {
            throw CloudSyncError.httpError(http.statusCode, String(data: data.prefix(200), encoding: .utf8) ?? "")
        }
        let parsed = try Self.parseGitHubContent(data)
        return (parsed.data, parsed.sha)
    }

    func pushGitHub(_ config: GitHubSyncConfig, data: Data, sha: String?) async throws {
        guard config.isValid, let url = config.endpointURL else { throw CloudSyncError.invalidConfig }
        var req = URLRequest(url: url, timeoutInterval: 30)
        req.httpMethod = "PUT"
        req.setValue("Bearer \(config.token.trimmingCharacters(in: .whitespacesAndNewlines))", forHTTPHeaderField: "Authorization")
        req.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("Echo-iOS", forHTTPHeaderField: "User-Agent")
        req.httpBody = try Self.makeGitHubPutBody(content: data, sha: sha)

        let (respData, response) = try await URLSession.shared.data(for: req)
        guard let http = response as? HTTPURLResponse else { throw CloudSyncError.invalidResponse }
        guard (200...299).contains(http.statusCode) else {
            throw CloudSyncError.httpError(http.statusCode, String(data: respData.prefix(200), encoding: .utf8) ?? "")
        }
    }

    // MARK: - WebDAV

    func pullWebDAV(_ config: WebDAVSyncConfig) async throws -> Data? {
        guard config.isValid, let url = config.endpointURL else { throw CloudSyncError.invalidConfig }
        var req = URLRequest(url: url, timeoutInterval: 20)
        req.httpMethod = "GET"
        if let auth = config.basicAuthHeader {
            req.setValue(auth, forHTTPHeaderField: "Authorization")
        }

        let (data, response) = try await URLSession.shared.data(for: req)
        guard let http = response as? HTTPURLResponse else { throw CloudSyncError.invalidResponse }
        if http.statusCode == 404 {
            return nil
        }
        guard (200...299).contains(http.statusCode) else {
            throw CloudSyncError.httpError(http.statusCode, String(data: data.prefix(200), encoding: .utf8) ?? "")
        }
        return data.isEmpty ? nil : data
    }

    func pushWebDAV(_ config: WebDAVSyncConfig, data: Data) async throws {
        guard config.isValid, let url = config.endpointURL else { throw CloudSyncError.invalidConfig }
        var req = URLRequest(url: url, timeoutInterval: 30)
        req.httpMethod = "PUT"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if let auth = config.basicAuthHeader {
            req.setValue(auth, forHTTPHeaderField: "Authorization")
        }
        req.httpBody = data

        let (respData, response) = try await URLSession.shared.data(for: req)
        guard let http = response as? HTTPURLResponse else { throw CloudSyncError.invalidResponse }
        guard (200...299).contains(http.statusCode) else {
            throw CloudSyncError.httpError(http.statusCode, String(data: respData.prefix(200), encoding: .utf8) ?? "")
        }
    }
}
