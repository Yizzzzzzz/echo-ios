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

    func gitBlobURL(sha: String) -> URL? {
        let cleanOwner = owner.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanRepo = repo.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanSha = sha.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanOwner.isEmpty, !cleanRepo.isEmpty, !cleanSha.isEmpty else { return nil }
        return URL(string: "https://api.github.com/repos/\(cleanOwner)/\(cleanRepo)/git/blobs/\(cleanSha)")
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

struct WebDAVRemoteMeta: Equatable, Sendable {
    let etag: String?
    let lastModified: String?

    var token: String {
        [etag ?? "", lastModified ?? ""].joined(separator: "|")
    }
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
        let decoded = try JSONDecoder().decode(GitHubContentPayload.self, from: data)
        if let encoded = decoded.content, !encoded.isEmpty {
            let cleaned = encoded.replacingOccurrences(of: "\n", with: "").replacingOccurrences(of: "\r", with: "")
            guard let raw = Data(base64Encoded: cleaned) else { throw CloudSyncError.invalidResponse }
            return (raw, decoded.sha)
        }
        // GitHub Contents API 对超 1MB 文件省略内联 content，回退 Git Blobs API 拉取。
        guard let sha = decoded.sha, !sha.isEmpty, let blobURL = config.gitBlobURL(sha: sha) else {
            throw CloudSyncError.invalidResponse
        }
        var blobReq = URLRequest(url: blobURL, timeoutInterval: 30)
        blobReq.httpMethod = "GET"
        blobReq.setValue("Bearer \(config.token.trimmingCharacters(in: .whitespacesAndNewlines))", forHTTPHeaderField: "Authorization")
        blobReq.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        blobReq.setValue("Echo-iOS", forHTTPHeaderField: "User-Agent")
        let (blobData, blobResp) = try await URLSession.shared.data(for: blobReq)
        guard let blobHttp = blobResp as? HTTPURLResponse else { throw CloudSyncError.invalidResponse }
        guard (200...299).contains(blobHttp.statusCode) else {
            throw CloudSyncError.httpError(blobHttp.statusCode, String(data: blobData.prefix(200), encoding: .utf8) ?? "")
        }
        let parsedBlob = try Self.parseGitHubContent(blobData)
        return (parsedBlob.data, sha)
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

    /// 144 上传前检查远端 ETag / Last-Modified 以提供并发冲突保护
    func headWebDAV(_ config: WebDAVSyncConfig) async throws -> WebDAVRemoteMeta? {
        guard config.isValid, let url = config.endpointURL else { throw CloudSyncError.invalidConfig }
        var req = URLRequest(url: url, timeoutInterval: 15)
        req.httpMethod = "HEAD"
        if let auth = config.basicAuthHeader {
            req.setValue(auth, forHTTPHeaderField: "Authorization")
        }

        let (_, response) = try await URLSession.shared.data(for: req)
        guard let http = response as? HTTPURLResponse else { throw CloudSyncError.invalidResponse }
        if http.statusCode == 404 {
            return nil
        }
        guard (200...299).contains(http.statusCode) else {
            throw CloudSyncError.httpError(http.statusCode, "HEAD 请求失败")
        }
        let etag = http.value(forHTTPHeaderField: "ETag")
        let lastMod = http.value(forHTTPHeaderField: "Last-Modified")
        return WebDAVRemoteMeta(etag: etag, lastModified: lastMod)
    }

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

/// 145 启动与回到前台时按已有配置自动同步（未配置时不执行）
@MainActor
final class CloudSyncAutoSync {
    static let shared = CloudSyncAutoSync()
    static let autoSyncKey = "echo.sync.autoOnLaunch"

    private var isSyncing = false
    private var lastSyncAt: Date?
    private let minInterval: TimeInterval = 60

    static var isAutoSyncEnabled: Bool {
        if UserDefaults.standard.object(forKey: autoSyncKey) == nil { return true }
        return UserDefaults.standard.bool(forKey: autoSyncKey)
    }

    static func currentGitHubConfig() -> GitHubSyncConfig {
        let defaults = UserDefaults.standard
        return GitHubSyncConfig(
            owner: defaults.string(forKey: "echo.sync.gh.owner") ?? "",
            repo: defaults.string(forKey: "echo.sync.gh.repo") ?? "",
            path: defaults.string(forKey: "echo.sync.gh.path") ?? "echo-library.json",
            token: KeychainStore.load(account: "github.pat")
        )
    }

    static func currentWebDAVConfig() -> WebDAVSyncConfig {
        let defaults = UserDefaults.standard
        return WebDAVSyncConfig(
            urlString: defaults.string(forKey: "echo.sync.dav.url") ?? "",
            username: defaults.string(forKey: "echo.sync.dav.user") ?? "",
            password: KeychainStore.load(account: "webdav.password")
        )
    }

    func syncIfConfigured(library: LibraryStore) {
        guard Self.isAutoSyncEnabled, !isSyncing else { return }
        if let last = lastSyncAt, Date().timeIntervalSince(last) < minInterval { return }

        let gh = Self.currentGitHubConfig()
        let dav = Self.currentWebDAVConfig()
        guard gh.isValid || dav.isValid else { return }

        isSyncing = true
        lastSyncAt = Date()
        let service = CloudSyncService()

        Task { @MainActor in
            defer { self.isSyncing = false }
            if gh.isValid {
                do {
                    let remote = try await service.pullGitHub(gh)
                    if let remoteData = remote.data {
                        _ = try library.importData(remoteData)
                    }
                    let mergedData = try library.exportData()
                    try await service.pushGitHub(gh, data: mergedData, sha: remote.sha)
                    LogStore.shared.log("自动同步 GitHub 完成", level: .info, category: "CloudSync")
                } catch {
                    LogStore.shared.log("自动同步 GitHub 失败：\(error.localizedDescription)", level: .warning, category: "CloudSync")
                }
            }
            if dav.isValid {
                do {
                    let remoteData = try await service.pullWebDAV(dav)
                    if let remoteData {
                        _ = try library.importData(remoteData)
                    }
                    let mergedData = try library.exportData()
                    try await service.pushWebDAV(dav, data: mergedData)
                    if let meta = try? await service.headWebDAV(dav) {
                        UserDefaults.standard.set(meta.token, forKey: "echo.sync.dav.lastRemoteMeta")
                    }
                    LogStore.shared.log("自动同步 WebDAV 完成", level: .info, category: "CloudSync")
                } catch {
                    LogStore.shared.log("自动同步 WebDAV 失败：\(error.localizedDescription)", level: .warning, category: "CloudSync")
                }
            }
        }
    }
}
