import CoreImage
import CoreImage.CIFilterBuiltins
import Foundation
import UIKit

// MARK: - Models

struct BiliQrLoginSession: Sendable, Equatable {
    let key: String
    let qrContent: String
}

struct BiliQrLoginCheckResult: Sendable, Equatable {
    let code: Int
    let message: String
    let cookies: [String: String]

    var cookieHeader: String {
        cookies.keys.sorted().compactMap { key in
            guard let value = cookies[key], !value.isEmpty else { return nil }
            return "\(key)=\(value)"
        }.joined(separator: "; ")
    }
}

struct BiliNavProfile: Sendable, Equatable {
    let mid: Int64
    let uname: String
    let face: String
}

struct BiliFavFolder: Identifiable, Hashable, Sendable {
    let id: Int64
    let title: String
    let mediaCount: Int
}

enum BiliQrLoginError: LocalizedError {
    case invalidURL
    case httpStatus(Int, String)
    case emptyResponse
    case invalidJSON
    case apiError(Int, String)
    case notLoggedIn

    var errorDescription: String? {
        switch self {
        case .invalidURL:
            return "无效的请求地址"
        case .httpStatus(let code, let detail):
            return detail.isEmpty ? "网络请求失败 (HTTP \(code))" : "网络请求失败 (HTTP \(code)): \(detail)"
        case .emptyResponse:
            return "哔哩哔哩返回了空响应"
        case .invalidJSON:
            return "无法解析哔哩哔哩返回的数据"
        case .apiError(let code, let message):
            return message.isEmpty ? "哔哩哔哩接口错误 (code=\(code))" : "\(message) (code=\(code))"
        case .notLoggedIn:
            return "哔哩哔哩登录状态无效或已过期，请重新登录"
        }
    }
}

// MARK: - Profile UserDefaults Storage

enum BiliProfileStorage {
    static let midKey = "echo.profile.bilibili.mid"
    static let nicknameKey = "echo.profile.bilibili.nickname"
    static let avatarKey = "echo.profile.bilibili.avatar"

    static var mid: Int64 {
        Int64(UserDefaults.standard.string(forKey: midKey) ?? "") ?? 0
    }

    static var nickname: String? {
        let value = UserDefaults.standard.string(forKey: nicknameKey)?.trimmingCharacters(in: .whitespacesAndNewlines)
        return (value?.isEmpty == false) ? value : nil
    }

    static var avatarURL: URL? {
        guard let raw = UserDefaults.standard.string(forKey: avatarKey)?.trimmingCharacters(in: .whitespacesAndNewlines),
              !raw.isEmpty else { return nil }
        let normalized = raw.hasPrefix("http://") ? "https://" + raw.dropFirst(7) : raw
        return URL(string: normalized)
    }

    static func save(_ profile: BiliNavProfile) {
        UserDefaults.standard.set(String(profile.mid), forKey: midKey)
        UserDefaults.standard.set(profile.uname, forKey: nicknameKey)
        UserDefaults.standard.set(profile.face, forKey: avatarKey)
    }

    static func clear() {
        UserDefaults.standard.removeObject(forKey: midKey)
        UserDefaults.standard.removeObject(forKey: nicknameKey)
        UserDefaults.standard.removeObject(forKey: avatarKey)
    }
}

// MARK: - QR Code Image Generator

enum BiliQrCodeGenerator {
    static func image(from content: String, scale: CGFloat = 8) -> UIImage? {
        guard let data = content.data(using: .utf8) else { return nil }
        let filter = CIFilter.qrCodeGenerator()
        filter.message = data
        filter.correctionLevel = "M"
        guard let outputImage = filter.outputImage else { return nil }
        let scaled = outputImage.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        let context = CIContext()
        guard let cgImage = context.createCGImage(scaled, from: scaled.extent) else { return nil }
        return UIImage(cgImage: cgImage)
    }
}

// MARK: - BiliQrLoginClient

actor BiliQrLoginClient {
    private static let generateURL = "https://passport.bilibili.com/x/passport-login/web/qrcode/generate"
    private static let pollURL = "https://passport.bilibili.com/x/passport-login/web/qrcode/poll"
    private static let passportReferer = "https://passport.bilibili.com/login"
    private static let webReferer = "https://www.bilibili.com"
    static let webUserAgent =
        "Mozilla/5.0 (Windows NT 10.0; Win64; x64) " +
        "AppleWebKit/537.36 (KHTML, like Gecko) " +
        "Chrome/124.0.0.0 Safari/537.36"

    private static let retryCount = 3
    private static let retryDelayNs: UInt64 = 100_000_000

    private var cookieStore: [String: String] = [:]
    private let session: URLSession
    private let redirectDelegate: PlatformRedirectCookieDelegate?

    init(session: URLSession? = nil) {
        if let session {
            self.session = session
            self.redirectDelegate = nil
        } else {
            let config = URLSessionConfiguration.ephemeral
            config.httpShouldSetCookies = false
            config.httpCookieAcceptPolicy = .never
            config.requestCachePolicy = .reloadIgnoringLocalCacheData
            config.waitsForConnectivity = false
            let delegate = PlatformRedirectCookieDelegate()
            self.redirectDelegate = delegate
            self.session = URLSession(configuration: config, delegate: delegate, delegateQueue: nil)
        }
    }

    func reset() {
        cookieStore.removeAll()
        redirectDelegate?.reset()
    }

    func currentCookies() -> [String: String] {
        cookieStore
    }

    func createSession() async throws -> BiliQrLoginSession {
        guard let url = URL(string: Self.generateURL) else {
            throw BiliQrLoginError.invalidURL
        }
        let json = try await executeJSON(url: url)
        let code = (json["code"] as? NSNumber)?.intValue ?? -1
        let data = json["data"] as? [String: Any] ?? [:]
        let key = (data["qrcode_key"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let qrURL = (data["url"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if code != 0 || key.isEmpty || qrURL.isEmpty {
            let msg = Self.readMessage(json)
            throw BiliQrLoginError.apiError(code, msg.isEmpty ? "获取二维码失败" : msg)
        }
        return BiliQrLoginSession(key: key, qrContent: qrURL)
    }

    func checkLogin(session qrSession: BiliQrLoginSession) async throws -> BiliQrLoginCheckResult {
        var components = URLComponents(string: Self.pollURL)
        components?.queryItems = [URLQueryItem(name: "qrcode_key", value: qrSession.key)]
        guard let url = components?.url else {
            throw BiliQrLoginError.invalidURL
        }
        let json = try await executeJSONOnce(url: url, timeoutInterval: 10)
        let rootCode = (json["code"] as? NSNumber)?.intValue ?? -1
        if rootCode != 0 {
            let msg = Self.readMessage(json)
            throw BiliQrLoginError.apiError(rootCode, msg.isEmpty ? "轮询登录状态失败" : msg)
        }
        let data = json["data"] as? [String: Any] ?? [:]
        let code = (data["code"] as? NSNumber)?.intValue ?? rootCode
        let dataMsg = (data["message"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let message = dataMsg.isEmpty ? Self.readMessage(json) : dataMsg
        let cookies = (code == 0) ? cookieStore : [:]
        return BiliQrLoginCheckResult(code: code, message: message, cookies: cookies)
    }

    // MARK: - Private HTTP

    private func executeJSON(url: URL) async throws -> [String: Any] {
        var lastError: Error?
        for attempt in 0..<Self.retryCount {
            do {
                return try await executeJSONOnce(url: url)
            } catch {
                lastError = error
                if !Self.isRetryable(error) || attempt == Self.retryCount - 1 {
                    throw error
                }
                try? await Task.sleep(nanoseconds: Self.retryDelayNs)
            }
        }
        throw lastError ?? BiliQrLoginError.emptyResponse
    }

    private func executeJSONOnce(url: URL, timeoutInterval: TimeInterval = 15) async throws -> [String: Any] {
        var request = URLRequest(url: url, timeoutInterval: timeoutInterval)
        request.httpMethod = "GET"
        request.setValue("application/json, text/plain, */*", forHTTPHeaderField: "Accept")
        request.setValue("zh-CN,zh-Hans;q=0.9", forHTTPHeaderField: "Accept-Language")
        request.setValue("no-cache", forHTTPHeaderField: "Cache-Control")
        request.setValue("no-cache", forHTTPHeaderField: "Pragma")
        request.setValue(Self.passportReferer, forHTTPHeaderField: "Referer")
        request.setValue(Self.webUserAgent, forHTTPHeaderField: "User-Agent")

        let cookieHeader = currentCookieHeader()
        if !cookieHeader.isEmpty {
            request.setValue(cookieHeader, forHTTPHeaderField: "Cookie")
        }

        let (data, response) = try await session.data(for: request)
        if let redirectUpdates = redirectDelegate?.drainCookieUpdates() {
            for name in redirectUpdates.removed {
                cookieStore.removeValue(forKey: name)
            }
            for (k, v) in redirectUpdates.set {
                cookieStore[k] = v
            }
        }
        guard let http = response as? HTTPURLResponse else {
            throw BiliQrLoginError.emptyResponse
        }

        captureSetCookies(from: http, url: http.url ?? url)

        guard (200...299).contains(http.statusCode) else {
            let preview = String(decoding: data.prefix(200), as: UTF8.self)
            throw BiliQrLoginError.httpStatus(http.statusCode, preview)
        }
        guard !data.isEmpty else {
            throw BiliQrLoginError.emptyResponse
        }
        guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw BiliQrLoginError.invalidJSON
        }
        return json
    }

    private func currentCookieHeader() -> String {
        cookieStore.keys.sorted().compactMap { key in
            guard let value = cookieStore[key], !value.isEmpty else { return nil }
            return "\(key)=\(value)"
        }.joined(separator: "; ")
    }

    private func captureSetCookies(from response: HTTPURLResponse, url: URL) {
        let updates = PlatformCookieUtils.captureSetCookieUpdates(from: response, url: url)
        for name in updates.removed {
            cookieStore.removeValue(forKey: name)
        }
        for (name, value) in updates.set {
            cookieStore[name] = value
        }
    }

    private static func isRetryable(_ error: Error) -> Bool {
        guard let urlError = error as? URLError else { return false }
        switch urlError.code {
        case .cannotFindHost, .cannotConnectToHost, .timedOut, .dnsLookupFailed, .networkConnectionLost:
            return true
        default:
            return false
        }
    }

    private static func readMessage(_ json: [String: Any]) -> String {
        let m1 = (json["message"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if !m1.isEmpty { return m1 }
        return (json["msg"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

// MARK: - Bilibili Authenticated API Client (Profile & Favorites)

enum BiliAccountAPI {
    private static let webReferer = "https://www.bilibili.com"
    private static let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false
        config.httpCookieAcceptPolicy = .never
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        return URLSession(configuration: config)
    }()

    static func fetchNavProfile(cookie: String) async throws -> BiliNavProfile {
        let json = try await getJSON(
            "https://api.bilibili.com/x/web-interface/nav",
            cookie: cookie
        )
        let code = (json["code"] as? NSNumber)?.intValue ?? -1
        if code != 0 {
            let msg = (json["message"] as? String) ?? ""
            throw BiliQrLoginError.apiError(code, msg)
        }
        let data = json["data"] as? [String: Any] ?? [:]
        let isLogin = (data["isLogin"] as? Bool) ?? false
        let mid = (data["mid"] as? NSNumber)?.int64Value ?? 0
        guard isLogin, mid > 0 else {
            throw BiliQrLoginError.notLoggedIn
        }
        let uname = (data["uname"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let face = (data["face"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        return BiliNavProfile(mid: mid, uname: uname.isEmpty ? "B站用户" : uname, face: face)
    }

    static func fetchCreatedFavFolders(mid: Int64, cookie: String) async throws -> [BiliFavFolder] {
        let json = try await getJSON(
            "https://api.bilibili.com/x/v3/fav/folder/created/list-all?up_mid=\(mid)",
            cookie: cookie
        )
        let code = (json["code"] as? NSNumber)?.intValue ?? -1
        if code != 0 {
            let msg = (json["message"] as? String) ?? ""
            throw BiliQrLoginError.apiError(code, msg)
        }
        let data = json["data"] as? [String: Any] ?? [:]
        let list = data["list"] as? [[String: Any]] ?? []
        return list.compactMap { item in
            let id = (item["id"] as? NSNumber)?.int64Value ?? 0
            let title = (item["title"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let count = (item["media_count"] as? NSNumber)?.intValue ?? 0
            guard id > 0, !title.isEmpty else { return nil }
            return BiliFavFolder(id: id, title: title, mediaCount: count)
        }
    }

    struct FavFolderPage: Sendable {
        let songs: [Song]
        let rawCount: Int
        let hasMore: Bool
    }

    static func fetchFavFolderSongs(
        mediaId: Int64,
        page: Int = 1,
        pageSize: Int = 20,
        cookie: String
    ) async throws -> [Song] {
        try await fetchFavFolderSongsPage(mediaId: mediaId, page: page, pageSize: pageSize, cookie: cookie).songs
    }

    static func fetchFavFolderSongsPage(
        mediaId: Int64,
        page: Int = 1,
        pageSize: Int = 20,
        cookie: String
    ) async throws -> FavFolderPage {
        let urlString =
            "https://api.bilibili.com/x/v3/fav/resource/list?media_id=\(mediaId)&pn=\(max(1, page))&ps=\(max(1, pageSize))&platform=web"
        let json = try await getJSON(urlString, cookie: cookie)
        let code = (json["code"] as? NSNumber)?.intValue ?? -1
        if code != 0 {
            let msg = (json["message"] as? String) ?? ""
            throw BiliQrLoginError.apiError(code, msg)
        }
        let data = json["data"] as? [String: Any] ?? [:]
        let medias = data["medias"] as? [[String: Any]] ?? []
        let hasMore = (data["has_more"] as? Bool) ?? false
        return FavFolderPage(
            songs: medias.compactMap(mapFavMediaToSong),
            rawCount: medias.count,
            hasMore: hasMore
        )
    }

    static func fetchToViewSongs(cookie: String) async throws -> [Song] {
        let json = try await getJSON(
            "https://api.bilibili.com/x/v2/history/toview/web",
            cookie: cookie
        )
        let code = (json["code"] as? NSNumber)?.intValue ?? -1
        if code != 0 {
            let msg = (json["message"] as? String) ?? ""
            throw BiliQrLoginError.apiError(code, msg)
        }
        let data = json["data"] as? [String: Any] ?? [:]
        let list = data["list"] as? [[String: Any]] ?? []
        return list.compactMap(mapToViewItemToSong)
    }

    // MARK: - Helpers

    private static func getJSON(_ urlString: String, cookie: String) async throws -> [String: Any] {
        guard let url = URL(string: urlString) else {
            throw BiliQrLoginError.invalidURL
        }
        var request = URLRequest(url: url, timeoutInterval: 15)
        request.httpMethod = "GET"
        request.setValue(BiliQrLoginClient.webUserAgent, forHTTPHeaderField: "User-Agent")
        request.setValue(webReferer, forHTTPHeaderField: "Referer")
        request.setValue("application/json, text/plain, */*", forHTTPHeaderField: "Accept")
        request.setValue(cookie, forHTTPHeaderField: "Cookie")

        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw BiliQrLoginError.emptyResponse
        }
        guard (200...299).contains(http.statusCode) else {
            let preview = String(decoding: data.prefix(200), as: UTF8.self)
            throw BiliQrLoginError.httpStatus(http.statusCode, preview)
        }
        guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw BiliQrLoginError.invalidJSON
        }
        return json
    }

    private static func normalizeCoverURL(_ raw: String) -> URL? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if trimmed.hasPrefix("//") {
            return URL(string: "https:" + trimmed)
        }
        if trimmed.hasPrefix("http://") {
            return URL(string: "https://" + trimmed.dropFirst(7))
        }
        return URL(string: trimmed)
    }

    private static func mapFavMediaToSong(_ item: [String: Any]) -> Song? {
        let bvid = (item["bvid"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !bvid.isEmpty else { return nil }
        let title = (item["title"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty, title != "已失效视频" else { return nil }
        let upper = item["upper"] as? [String: Any] ?? [:]
        let artist = (upper["name"] as? String ?? "哔哩哔哩").trimmingCharacters(in: .whitespacesAndNewlines)
        let coverRaw = item["cover"] as? String ?? ""
        let coverURL = normalizeCoverURL(coverRaw)
        let durationSec = (item["duration"] as? NSNumber)?.doubleValue
        return Song(
            platform: .bilibili,
            platformId: bvid,
            title: title,
            artist: artist.isEmpty ? "哔哩哔哩" : artist,
            album: nil,
            coverURL: coverURL,
            duration: (durationSec ?? 0) > 0 ? durationSec : nil,
            raw: [
                "bvid": bvid,
                "id": bvid,
                "name": title,
                "singer": artist,
                "pic": coverURL?.absoluteString ?? ""
            ]
        )
    }

    private static func mapToViewItemToSong(_ item: [String: Any]) -> Song? {
        let bvid = (item["bvid"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !bvid.isEmpty else { return nil }
        let title = (item["title"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { return nil }
        let owner = item["owner"] as? [String: Any] ?? [:]
        let artist = (owner["name"] as? String ?? "哔哩哔哩").trimmingCharacters(in: .whitespacesAndNewlines)
        let picRaw = item["pic"] as? String ?? ""
        let coverURL = normalizeCoverURL(picRaw)
        let durationSec = (item["duration"] as? NSNumber)?.doubleValue
        return Song(
            platform: .bilibili,
            platformId: bvid,
            title: title,
            artist: artist.isEmpty ? "哔哩哔哩" : artist,
            album: nil,
            coverURL: coverURL,
            duration: (durationSec ?? 0) > 0 ? durationSec : nil,
            raw: [
                "bvid": bvid,
                "id": bvid,
                "name": title,
                "singer": artist,
                "pic": coverURL?.absoluteString ?? ""
            ]
        )
    }
}
