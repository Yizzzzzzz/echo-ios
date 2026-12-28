import Foundation

enum AppVersionInfo {
    static let fallbackVersion = "1.0.1"
}

struct SemanticVersion: Comparable, Equatable, Sendable {
    let major: Int
    let minor: Int
    let patch: Int
    let prerelease: String?

    init?(parsing raw: String) {
        var trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("v") || trimmed.hasPrefix("V") {
            trimmed.removeFirst()
        }
        guard !trimmed.isEmpty else { return nil }
        let parts = trimmed.split(separator: "-", maxSplits: 1, omittingEmptySubsequences: false)
        let coreParts = parts[0].split(separator: ".").map(String.init)
        guard !coreParts.isEmpty, coreParts.count <= 3 else { return nil }
        guard let maj = Int(coreParts[0]), maj >= 0 else { return nil }
        let minVal = coreParts.count > 1 ? Int(coreParts[1]) : 0
        let patVal = coreParts.count > 2 ? Int(coreParts[2]) : 0
        guard let min = minVal, let pat = patVal, min >= 0, pat >= 0 else { return nil }
        self.major = maj
        self.minor = min
        self.patch = pat
        self.prerelease = parts.count > 1 && !parts[1].isEmpty ? String(parts[1]) : nil
    }

    static func < (lhs: SemanticVersion, rhs: SemanticVersion) -> Bool {
        if lhs.major != rhs.major { return lhs.major < rhs.major }
        if lhs.minor != rhs.minor { return lhs.minor < rhs.minor }
        if lhs.patch != rhs.patch { return lhs.patch < rhs.patch }
        switch (lhs.prerelease, rhs.prerelease) {
        case (nil, nil): return false
        case (_?, nil): return true
        case (nil, _?): return false
        case (let l?, let r?): return l.localizedStandardCompare(r) == .orderedAscending
        }
    }

    static func isUpdateAvailable(current: String, latest: String) -> Bool {
        guard let cur = SemanticVersion(parsing: current),
              let lat = SemanticVersion(parsing: latest) else {
            return false
        }
        return cur < lat
    }
}

struct UpdateReleaseInfo: Codable, Equatable, Sendable {
    let version: String
    let notes: String
    let url: String?
}

enum UpdateCheckError: LocalizedError, Equatable {
    case feedNotConfigured
    case invalidFeedURL
    case httpError(Int)
    case invalidPayload

    var errorDescription: String? {
        switch self {
        case .feedNotConfigured:
            return "未配置更新源 URL。iOS 独立版本发布源尚未确定，暂不自动请求远端。"
        case .invalidFeedURL:
            return "更新源 URL 格式无效，请使用 http 或 https 链接。"
        case .httpError(let code):
            return "检查更新失败，服务器返回状态码 \(code)。"
        case .invalidPayload:
            return "无法解析更新 JSON（需要包含 version 与 notes 字段）。"
        }
    }
}

struct UpdateCheckService: Sendable {
    static let autoCheckKey = "echo.update.autoCheck"
    static let feedURLKey = "echo.update.feedURL"

    static var currentAppVersion: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? AppVersionInfo.fallbackVersion
    }

    func fetchRelease(from urlString: String) async throws -> UpdateReleaseInfo {
        let trimmed = urlString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw UpdateCheckError.feedNotConfigured }
        guard let url = URL(string: trimmed),
              let scheme = url.scheme?.lowercased(),
              ["http", "https"].contains(scheme),
              !(url.host ?? "").isEmpty else {
            throw UpdateCheckError.invalidFeedURL
        }
        let req = URLRequest(url: url, timeoutInterval: 15)
        let (data, response) = try await URLSession.shared.data(for: req)
        guard let http = response as? HTTPURLResponse else { throw UpdateCheckError.invalidPayload }
        guard (200...299).contains(http.statusCode) else { throw UpdateCheckError.httpError(http.statusCode) }
        guard let release = try? JSONDecoder().decode(UpdateReleaseInfo.self, from: data) else {
            throw UpdateCheckError.invalidPayload
        }
        return release
    }
}
