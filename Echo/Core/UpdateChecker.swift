import Foundation

enum AppVersionInfo {
    static let fallbackVersion = "1.0.7"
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

    static func normalized(_ raw: String) -> String {
        var trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("v") || trimmed.hasPrefix("V") {
            trimmed.removeFirst()
        }
        return trimmed.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

struct UpdateReleaseInfo: Codable, Equatable, Sendable {
    let version: String
    let notes: String
    let url: String?
    let versionCode: Int?
    let sha256: String?
    let ipaURL: String?
    let sourceName: String?
    let fallbackNotice: String?

    init(
        version: String,
        notes: String,
        url: String?,
        versionCode: Int? = nil,
        sha256: String? = nil,
        ipaURL: String? = nil,
        sourceName: String? = nil,
        fallbackNotice: String? = nil
    ) {
        self.version = version
        self.notes = notes
        self.url = url
        self.versionCode = versionCode
        self.sha256 = sha256
        self.ipaURL = ipaURL
        self.sourceName = sourceName
        self.fallbackNotice = fallbackNotice
    }
}

enum UpdateCheckError: LocalizedError, Equatable, Sendable {
    case feedNotConfigured
    case invalidFeedURL
    case httpError(Int)
    case invalidPayload
    case networkFailure(String)
    case allSourcesFailed(primaryReason: String, fallbackReason: String)

    var errorDescription: String? {
        switch self {
        case .feedNotConfigured:
            return "未配置更新源 URL。"
        case .invalidFeedURL:
            return "更新源 URL 格式无效，请使用 http 或 https 链接。"
        case .httpError(let code):
            return "检查更新失败，服务器返回 HTTP \(code)。"
        case .invalidPayload:
            return "无法解析更新数据（缺少有效版本号）。"
        case .networkFailure(let detail):
            return "检查更新失败（\(detail)）。"
        case .allSourcesFailed(let primaryReason, let fallbackReason):
            return "检查更新失败：Gitee 主源失败（\(primaryReason)）；三丰云备用源失败（\(fallbackReason)）。"
        }
    }

    var shortReason: String {
        switch self {
        case .feedNotConfigured:
            return "未配置更新源"
        case .invalidFeedURL:
            return "更新源地址无效"
        case .httpError(let code):
            return "HTTP \(code)"
        case .invalidPayload:
            return "响应格式无效"
        case .networkFailure(let detail):
            return detail
        case .allSourcesFailed(let primaryReason, let fallbackReason):
            return "Gitee: \(primaryReason)；三丰云: \(fallbackReason)"
        }
    }
}

private struct GiteeReleasePayload: Decodable {
    struct Asset: Decodable {
        let name: String?
        let browserDownloadURL: String?

        private enum CodingKeys: String, CodingKey {
            case name
            case browserDownloadURL = "browser_download_url"
        }
    }

    let tagName: String?
    let name: String?
    let body: String?
    let htmlURL: String?
    let assets: [Asset]?

    private enum CodingKeys: String, CodingKey {
        case tagName = "tag_name"
        case name
        case body
        case htmlURL = "html_url"
        case assets
    }
}

private struct LatestJSONPayload: Decodable {
    let version: String?
    let versionCodeSnake: Int?
    let versionCodeCamel: Int?
    let notes: String?
    let url: String?
    let ipaURL: String?
    let iosURL: String?
    let apkURL: String?
    let sha256: String?

    var resolvedVersionCode: Int? { versionCodeSnake ?? versionCodeCamel }

    private enum CodingKeys: String, CodingKey {
        case version
        case versionCodeSnake = "version_code"
        case versionCodeCamel = "versionCode"
        case notes
        case url
        case ipaURL = "ipa_url"
        case iosURL = "ios_url"
        case apkURL = "apk_url"
        case sha256
    }
}

struct UpdateCheckService: Sendable {
    typealias DataFetcher = @Sendable (URLRequest) async throws -> (Data, URLResponse)

    static let autoCheckKey = "echo.update.autoCheck"
    static let feedURLKey = "echo.update.feedURL"

    static let giteeRepository = "a269180/echo-public"
    static let giteeLatestReleaseURL = "https://gitee.com/api/v5/repos/\(giteeRepository)/releases/latest"
    static let giteeReleasesPageURL = "https://gitee.com/\(giteeRepository)/releases"
    static let giteeReleaseTagBaseURL = "https://gitee.com/\(giteeRepository)/releases/tag/"
    static let fallbackLatestJSONURL = "http://43.226.36.54:18080/latest.json"

    private let fetcher: DataFetcher

    init(fetcher: @escaping DataFetcher = { request in
        try await URLSession.shared.data(for: request)
    }) {
        self.fetcher = fetcher
    }

    static var currentAppVersion: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? AppVersionInfo.fallbackVersion
    }

    static func releasePageURL(forVersion version: String, rawTag: String? = nil) -> String {
        let trimmedTag = rawTag?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !trimmedTag.isEmpty {
            return giteeReleaseTagBaseURL + trimmedTag
        }
        let clean = SemanticVersion.normalized(version)
        guard !clean.isEmpty else { return giteeReleasesPageURL }
        return giteeReleaseTagBaseURL + "v" + clean
    }

    /// 默认检查更新：优先请求 Gitee Releases 主源，失败后才回退三丰云 latest.json。
    /// 若用户手动填写了自定义更新源 URL，则直接请求自定义源。
    func checkForUpdate(customFeedURL: String = "") async throws -> UpdateReleaseInfo {
        let trimmedCustom = customFeedURL.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedCustom.isEmpty {
            return try await fetchRelease(from: trimmedCustom)
        }

        let primaryError: UpdateCheckError
        do {
            return try await fetchGiteeRelease(from: Self.giteeLatestReleaseURL)
        } catch let err as UpdateCheckError {
            primaryError = err
        } catch {
            primaryError = Self.mapTransportError(error)
        }

        do {
            let fallback = try await fetchLatestJSON(
                from: Self.fallbackLatestJSONURL,
                sourceName: "三丰云备用源",
                fallbackNotice: "Gitee 主源不可用（\(primaryError.shortReason)），已切换三丰云备用源"
            )
            return fallback
        } catch let err as UpdateCheckError {
            throw UpdateCheckError.allSourcesFailed(
                primaryReason: primaryError.shortReason,
                fallbackReason: err.shortReason
            )
        } catch {
            let fallbackError = Self.mapTransportError(error)
            throw UpdateCheckError.allSourcesFailed(
                primaryReason: primaryError.shortReason,
                fallbackReason: fallbackError.shortReason
            )
        }
    }

    /// 兼容已有自定义更新源请求入口：支持 latest.json、Gitee Release JSON 与 {version, notes, url} 格式。
    func fetchRelease(from urlString: String) async throws -> UpdateReleaseInfo {
        let url = try Self.validatedURL(from: urlString)
        let data = try await performGET(url: url)
        if let gitee = Self.parseGiteeRelease(data, sourceName: "自定义更新源") {
            return gitee
        }
        if let latest = Self.parseLatestJSON(data, sourceName: "自定义更新源", fallbackNotice: nil) {
            return latest
        }
        throw UpdateCheckError.invalidPayload
    }

    static func parseGiteeRelease(
        _ data: Data,
        sourceName: String = "Gitee 主源"
    ) -> UpdateReleaseInfo? {
        guard let payload = try? JSONDecoder().decode(GiteeReleasePayload.self, from: data),
              let rawTag = payload.tagName?.trimmingCharacters(in: .whitespacesAndNewlines),
              !rawTag.isEmpty else {
            return nil
        }
        let normalizedVersion = SemanticVersion.normalized(rawTag)
        guard SemanticVersion(parsing: normalizedVersion) != nil else { return nil }
        let notes = (payload.body ?? payload.name ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let pageURL = payload.htmlURL?.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedPageURL = (pageURL?.isEmpty == false ? pageURL : nil)
            ?? releasePageURL(forVersion: normalizedVersion, rawTag: rawTag)
        let ipaAsset = payload.assets?.first { asset in
            guard let name = asset.name?.lowercased(),
                  let downloadURL = asset.browserDownloadURL?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !downloadURL.isEmpty else { return false }
            return name.hasSuffix(".ipa")
        }?.browserDownloadURL?.trimmingCharacters(in: .whitespacesAndNewlines)
        return UpdateReleaseInfo(
            version: normalizedVersion,
            notes: notes,
            url: resolvedPageURL,
            ipaURL: ipaAsset,
            sourceName: sourceName
        )
    }

    static func parseLatestJSON(
        _ data: Data,
        sourceName: String = "三丰云备用源",
        fallbackNotice: String? = nil
    ) -> UpdateReleaseInfo? {
        guard let payload = try? JSONDecoder().decode(LatestJSONPayload.self, from: data),
              let rawVersion = payload.version?.trimmingCharacters(in: .whitespacesAndNewlines),
              !rawVersion.isEmpty else {
            return nil
        }
        let normalizedVersion = SemanticVersion.normalized(rawVersion)
        guard SemanticVersion(parsing: normalizedVersion) != nil else { return nil }
        let notes = (payload.notes ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedIPA = [payload.ipaURL, payload.iosURL]
            .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .first { !$0.isEmpty }
        let explicitURL = payload.url?.trimmingCharacters(in: .whitespacesAndNewlines)
        let safeExplicitURL = (explicitURL?.isEmpty == false && explicitURL?.lowercased().hasSuffix(".apk") == false)
            ? explicitURL
            : nil
        // iOS 不指向 Android 的 apk_url；优先 iOS 链接或自定义页面链接，否则指向 Gitee Release 页面。
        let resolvedURL = safeExplicitURL ?? trimmedIPA ?? releasePageURL(forVersion: normalizedVersion)
        let cleanSHA = payload.sha256?.trimmingCharacters(in: .whitespacesAndNewlines)
        return UpdateReleaseInfo(
            version: normalizedVersion,
            notes: notes,
            url: resolvedURL,
            versionCode: payload.resolvedVersionCode,
            sha256: cleanSHA?.isEmpty == false ? cleanSHA : nil,
            ipaURL: trimmedIPA,
            sourceName: sourceName,
            fallbackNotice: fallbackNotice
        )
    }

    private func fetchGiteeRelease(from urlString: String) async throws -> UpdateReleaseInfo {
        let url = try Self.validatedURL(from: urlString)
        let data = try await performGET(url: url)
        guard let info = Self.parseGiteeRelease(data, sourceName: "Gitee 主源") else {
            throw UpdateCheckError.invalidPayload
        }
        return info
    }

    private func fetchLatestJSON(
        from urlString: String,
        sourceName: String,
        fallbackNotice: String?
    ) async throws -> UpdateReleaseInfo {
        let url = try Self.validatedURL(from: urlString)
        let data = try await performGET(url: url)
        guard let info = Self.parseLatestJSON(data, sourceName: sourceName, fallbackNotice: fallbackNotice) else {
            throw UpdateCheckError.invalidPayload
        }
        return info
    }

    private func performGET(url: URL) async throws -> Data {
        var req = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        req.setValue("Echo/\(Self.currentAppVersion) (iOS)", forHTTPHeaderField: "User-Agent")
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await fetcher(req)
        } catch {
            throw Self.mapTransportError(error)
        }
        guard let http = response as? HTTPURLResponse else {
            throw UpdateCheckError.invalidPayload
        }
        guard (200...299).contains(http.statusCode) else {
            throw UpdateCheckError.httpError(http.statusCode)
        }
        return data
    }

    private static func validatedURL(from urlString: String) throws -> URL {
        let trimmed = urlString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw UpdateCheckError.feedNotConfigured }
        guard let url = URL(string: trimmed),
              let scheme = url.scheme?.lowercased(),
              ["http", "https"].contains(scheme),
              !(url.host ?? "").isEmpty else {
            throw UpdateCheckError.invalidFeedURL
        }
        return url
    }

    private static func mapTransportError(_ error: Error) -> UpdateCheckError {
        if let updateError = error as? UpdateCheckError {
            return updateError
        }
        if let urlError = error as? URLError {
            switch urlError.code {
            case .notConnectedToInternet:
                return .networkFailure("当前无网络连接")
            case .timedOut:
                return .networkFailure("请求超时")
            case .cannotFindHost, .dnsLookupFailed:
                return .networkFailure("域名解析失败")
            case .cannotConnectToHost:
                return .networkFailure("无法连接服务器")
            case .secureConnectionFailed, .serverCertificateUntrusted:
                return .networkFailure("安全连接失败（TLS \(urlError.code.rawValue)）")
            default:
                return .networkFailure("网络错误 \(urlError.code.rawValue)")
            }
        }
        return .networkFailure(LogSanitizer.errorSummary(error))
    }
}
