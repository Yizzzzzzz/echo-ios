import Combine
import CommonCrypto
import Foundation
import Security

// MARK: - QR Login Diagnostics (Never logs cookie or credential values)

enum PlatformQrDiagnostics {
    /// Returns a safe, structured technical summary for LogStore without any cookie/credential values.
    static func technicalSummary(for error: Error) -> String {
        if let urlError = error as? URLError {
            return "URLError(\(urlError.code.rawValue))"
        }
        if let accountError = error as? PlatformAccountError {
            switch accountError {
            case .invalidURL:
                return "PlatformAccountError.invalidURL"
            case .network:
                return "PlatformAccountError.network"
            case .httpStatus(let code, _):
                return "HTTP(\(code))"
            case .emptyResponse:
                return "PlatformAccountError.emptyResponse"
            case .invalidJSON:
                return "PlatformAccountError.invalidJSON"
            case .apiError(_, let code, _):
                return "API(code=\(code))"
            case .notLoggedIn:
                return "PlatformAccountError.notLoggedIn"
            case .invalidCredential:
                return "PlatformAccountError.invalidCredential"
            case .incompletePagination(let loaded, let total, _):
                return "IncompletePagination(\(loaded)/\(total))"
            case .cryptoError:
                return "PlatformAccountError.cryptoError"
            }
        }
        if let biliError = error as? BiliQrLoginError {
            switch biliError {
            case .invalidURL:
                return "BiliQrLoginError.invalidURL"
            case .httpStatus(let code, _):
                return "HTTP(\(code))"
            case .emptyResponse:
                return "BiliQrLoginError.emptyResponse"
            case .invalidJSON:
                return "BiliQrLoginError.invalidJSON"
            case .apiError(let code, _):
                return "API(code=\(code))"
            case .notLoggedIn:
                return "BiliQrLoginError.notLoggedIn"
            }
        }
        if let xmError = error as? XimalayaError {
            return xmError.technicalSummary
        }
        let nsError = error as NSError
        return "\(nsError.domain)(\(nsError.code))"
    }
}

// MARK: - Unified Account Error

enum PlatformAccountError: LocalizedError, Equatable {
    case invalidURL
    case network(String)
    case httpStatus(Int, String)
    case emptyResponse(String)
    case invalidJSON(String)
    case apiError(platform: String, code: Int, message: String)
    case notLoggedIn(String)
    case invalidCredential(String)
    case incompletePagination(loaded: Int, total: Int, reason: String)
    case cryptoError(String)

    var errorDescription: String? {
        switch self {
        case .invalidURL:
            return "无效的请求地址"
        case .network(let detail):
            return detail.isEmpty ? "网络请求失败，请检查网络连接" : "网络请求失败：\(detail)"
        case .httpStatus(let code, let detail):
            return detail.isEmpty ? "网络请求失败 (HTTP \(code))" : "网络请求失败 (HTTP \(code))：\(detail)"
        case .emptyResponse(let platform):
            return "\(platform)返回了空响应"
        case .invalidJSON(let platform):
            return "无法解析\(platform)返回的数据"
        case .apiError(let platform, let code, let message):
            if message.isEmpty {
                return "\(platform)接口错误 (code=\(code))"
            }
            return "\(message) (code=\(code))"
        case .notLoggedIn(let platform):
            return "\(platform)登录状态无效或已过期，请重新登录"
        case .invalidCredential(let reason):
            return reason
        case .incompletePagination(let loaded, let total, let reason):
            return "仅加载 \(loaded)/共 \(total) 首：\(reason)"
        case .cryptoError(let reason):
            return "加密处理失败：\(reason)"
        }
    }
}

// MARK: - Profile Models & Storage

struct PlatformProfile: Sendable, Equatable {
    let userId: String
    let nickname: String
    let avatarURL: String
}

enum PlatformProfileStorage {
    static let neteaseUidKey = "echo.profile.netease.uid"
    static let neteaseNicknameKey = "echo.profile.netease.nickname"
    static let neteaseAvatarKey = "echo.profile.netease.avatar"

    static let qqUidKey = "echo.profile.qq.uid"
    static let qqNicknameKey = "echo.profile.qq.nickname"
    static let qqAvatarKey = "echo.profile.qq.avatar"

    static let kugouUidKey = "echo.profile.kugou.uid"
    static let kugouNicknameKey = "echo.profile.kugou.nickname"
    static let kugouAvatarKey = "echo.profile.kugou.avatar"

    static let ximalayaUidKey = "echo.profile.ximalaya.uid"
    static let ximalayaNicknameKey = "echo.profile.ximalaya.nickname"
    static let ximalayaAvatarKey = "echo.profile.ximalaya.avatar"

    static func keys(for platform: CredentialPlatform) -> (uid: String, nickname: String, avatar: String) {
        switch platform {
        case .netease:
            return (neteaseUidKey, neteaseNicknameKey, neteaseAvatarKey)
        case .bilibili:
            return (BiliProfileStorage.midKey, BiliProfileStorage.nicknameKey, BiliProfileStorage.avatarKey)
        case .qq:
            return (qqUidKey, qqNicknameKey, qqAvatarKey)
        case .kugou:
            return (kugouUidKey, kugouNicknameKey, kugouAvatarKey)
        case .ximalaya:
            return (ximalayaUidKey, ximalayaNicknameKey, ximalayaAvatarKey)
        }
    }

    static func save(_ profile: PlatformProfile, for platform: CredentialPlatform, defaults: UserDefaults = .standard) {
        let k = keys(for: platform)
        defaults.set(profile.userId, forKey: k.uid)
        defaults.set(profile.nickname, forKey: k.nickname)
        defaults.set(profile.avatarURL, forKey: k.avatar)
    }

    static func clear(for platform: CredentialPlatform, defaults: UserDefaults = .standard) {
        if platform == .bilibili {
            BiliProfileStorage.clear()
            return
        }
        let k = keys(for: platform)
        defaults.removeObject(forKey: k.uid)
        defaults.removeObject(forKey: k.nickname)
        defaults.removeObject(forKey: k.avatar)
    }

    static func userId(for platform: CredentialPlatform, defaults: UserDefaults = .standard) -> String {
        let k = keys(for: platform)
        return (defaults.string(forKey: k.uid) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static let placeholderNicknames: Set<String> = ["QQ音乐用户", "酷狗用户", "网易云用户", "喜马拉雅用户"]

    static func isPlaceholderNickname(_ nickname: String?) -> Bool {
        guard let trimmed = nickname?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
            return true
        }
        return placeholderNicknames.contains(trimmed)
    }

    static func nickname(for platform: CredentialPlatform, defaults: UserDefaults = .standard) -> String? {
        let k = keys(for: platform)
        let value = defaults.string(forKey: k.nickname)?.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let value, !value.isEmpty, !placeholderNicknames.contains(value) else { return nil }
        return value
    }

    static func avatarURL(for platform: CredentialPlatform, defaults: UserDefaults = .standard) -> URL? {
        let k = keys(for: platform)
        guard let raw = defaults.string(forKey: k.avatar)?.trimmingCharacters(in: .whitespacesAndNewlines),
              !raw.isEmpty else { return nil }
        return PlatformCookieUtils.normalizeImageURL(raw)
    }
}

// MARK: - Remote Playlist & Pagination Models

enum RemotePlaylistKind: String, Sendable, Hashable, Codable {
    case liked
    case created
    case collected
    case other
}

struct RemotePlaylistSummary: Identifiable, Hashable, Sendable {
    let platform: Platform
    let playlistId: String
    let secondaryId: String?
    let name: String
    let coverURL: URL?
    let songCount: Int
    let kind: RemotePlaylistKind

    var id: String {
        "\(platform.rawValue):\(playlistId):\(secondaryId ?? "")"
    }
}

/// In-memory cache of observed remote playlist song counts so list views
/// fall back to the loaded count whenever the summary API omits or returns 0.
@MainActor
final class RemotePlaylistCountCache: ObservableObject {
    static let shared = RemotePlaylistCountCache()
    @Published private(set) var counts: [String: Int] = [:]

    func record(playlistId: String, count: Int) {
        guard count > 0 else { return }
        if counts[playlistId] != count {
            counts[playlistId] = count
        }
    }

    func clear(for platform: Platform) {
        let prefix = "\(platform.rawValue):"
        let keysToRemove = counts.keys.filter { $0.hasPrefix(prefix) }
        guard !keysToRemove.isEmpty else { return }
        for key in keysToRemove {
            counts.removeValue(forKey: key)
        }
    }

    func effectiveCount(for playlist: RemotePlaylistSummary) -> Int {
        playlist.songCount > 0 ? playlist.songCount : (counts[playlist.id] ?? 0)
    }
}

struct RemoteSongsPage: Sendable {
    let songs: [Song]
    let rawCount: Int
    let totalCount: Int?
    let hasMore: Bool?
}

enum PaginationDecision: Equatable, Sendable {
    case continueNext
    case complete
    case incomplete(loaded: Int, total: Int)
}

enum PlatformPagination {
    /// Unified pagination decision enforcing total-count alignment (mirrors Android QQ 499 lesson).
    static func evaluate(
        collectedCount: Int,
        rawPageCount: Int,
        totalCount: Int?,
        hasMore: Bool?,
        pageSize: Int,
        maxItems: Int = 5000
    ) -> PaginationDecision {
        if let total = totalCount, total > 0 {
            if collectedCount >= total {
                return .complete
            }
            if rawPageCount <= 0 {
                return .incomplete(loaded: collectedCount, total: total)
            }
            if collectedCount >= maxItems {
                return .incomplete(loaded: collectedCount, total: total)
            }
            return .continueNext
        }

        if rawPageCount <= 0 {
            return .complete
        }
        if let hasMore {
            if !hasMore {
                return .complete
            }
            return collectedCount < maxItems ? .continueNext : .complete
        }
        if rawPageCount >= pageSize && collectedCount < maxItems {
            return .continueNext
        }
        return .complete
    }

    /// Netease playlist pagination decision: expectedTotal comes from trackCount (never overridden by trackIds.count).
    static func evaluateNeteaseBatch(
        collectedCount: Int,
        rawSongsCount: Int,
        expectedTotal: Int,
        hasMoreBatches: Bool,
        maxItems: Int = 5000
    ) -> PaginationDecision {
        if expectedTotal > 0 {
            if collectedCount >= expectedTotal {
                return .complete
            }
            if rawSongsCount <= 0 {
                return .incomplete(loaded: collectedCount, total: expectedTotal)
            }
            if !hasMoreBatches {
                return .incomplete(loaded: collectedCount, total: expectedTotal)
            }
            if collectedCount >= maxItems {
                return .incomplete(loaded: collectedCount, total: expectedTotal)
            }
            return .continueNext
        }
        if !hasMoreBatches || rawSongsCount <= 0 {
            return .complete
        }
        return collectedCount < maxItems ? .continueNext : .complete
    }

    /// Deduplicates songs by platformId while preserving order.
    static func appendUnique(into existing: inout [Song], seenIds: inout Set<String>, incoming: [Song]) -> Int {
        var added = 0
        for song in incoming {
            if seenIds.insert(song.platformId).inserted {
                existing.append(song)
                added += 1
            }
        }
        return added
    }
}

// MARK: - Cookie & URL Helpers

enum PlatformCookieUtils {
    static func parseCookieHeader(_ raw: String) -> [String: String] {
        var cleaned = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if cleaned.lowercased().hasPrefix("cookie:") {
            cleaned = String(cleaned.dropFirst(7)).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        var result: [String: String] = [:]
        let parts = cleaned.split(separator: ";")
        for part in parts {
            let trimmed = part.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let eqIdx = trimmed.firstIndex(of: "=") else { continue }
            let key = String(trimmed[..<eqIdx]).trimmingCharacters(in: .whitespacesAndNewlines)
            let value = String(trimmed[trimmed.index(after: eqIdx)...]).trimmingCharacters(in: .whitespacesAndNewlines)
            if !key.isEmpty && !value.isEmpty {
                result[key] = value
            }
        }
        return result
    }

    static func mergeCookies(_ base: [String: String], with updates: [String: String]) -> [String: String] {
        var merged = base
        for (key, value) in updates {
            let k = key.trimmingCharacters(in: .whitespacesAndNewlines)
            let v = value.trimmingCharacters(in: .whitespacesAndNewlines)
            if !k.isEmpty && !v.isEmpty {
                merged[k] = v
            }
        }
        return merged
    }

    static func formatCookieHeader(_ cookies: [String: String]) -> String {
        cookies.keys.sorted().compactMap { key in
            guard let value = cookies[key], !value.isEmpty else { return nil }
            return "\(key)=\(value)"
        }.joined(separator: "; ")
    }

    static func captureSetCookies(from response: HTTPURLResponse, url: URL) -> [String: String] {
        captureSetCookieUpdates(from: response, url: url).set
    }

    static func captureSetCookieUpdates(
        from response: HTTPURLResponse,
        url: URL
    ) -> (set: [String: String], removed: Set<String>) {
        var stringHeaders: [String: String] = [:]
        var rawSetCookieValues: [String] = []
        for (k, v) in response.allHeaderFields {
            guard let key = k as? String, let val = v as? String else { continue }
            if key.caseInsensitiveCompare("Set-Cookie") == .orderedSame {
                rawSetCookieValues.append(val)
                stringHeaders["Set-Cookie"] = val
            } else {
                stringHeaders[key] = val
            }
        }

        var setCookies: [String: String] = [:]
        var removedCookies: Set<String> = []
        let now = Date()

        // 1. Primary parse via Foundation HTTPCookie (with normalized "Set-Cookie" key)
        let parsed = HTTPCookie.cookies(withResponseHeaderFields: stringHeaders, for: response.url ?? url)
        for cookie in parsed {
            let isExpired = cookie.expiresDate.map { $0 <= now } ?? false
            if cookie.value.isEmpty || isExpired {
                if setCookies[cookie.name] == nil {
                    removedCookies.insert(cookie.name)
                }
            } else {
                removedCookies.remove(cookie.name)
                setCookies[cookie.name] = cookie.value
            }
        }

        // 2. Fallback direct parser so cookies dropped by HTTPCookie domain/format strictness are preserved
        for rawHeader in rawSetCookieValues {
            let direct = parseSetCookieHeaderString(rawHeader, now: now)
            for (name, value) in direct.set where setCookies[name] == nil {
                removedCookies.remove(name)
                setCookies[name] = value
            }
            for name in direct.removed where setCookies[name] == nil {
                removedCookies.insert(name)
            }
        }

        return (set: setCookies, removed: removedCookies)
    }

    /// Splits a combined HTTP Set-Cookie header value (comma-joined by URLSession/HTTPURLResponse)
    /// without breaking on commas inside `Expires=Thu, 01 Jan 1970 00:00:00 GMT`.
    static func parseSetCookieHeaderString(
        _ rawHeader: String,
        now: Date = Date()
    ) -> (set: [String: String], removed: Set<String>) {
        let entries = splitCombinedSetCookieHeader(rawHeader)
        var setCookies: [String: String] = [:]
        var removedCookies: Set<String> = []

        for entry in entries {
            let parts = entry.split(separator: ";").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            guard let first = parts.first, let eqIdx = first.firstIndex(of: "=") else { continue }
            let name = String(first[..<eqIdx]).trimmingCharacters(in: .whitespacesAndNewlines)
            let value = String(first[first.index(after: eqIdx)...]).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty else { continue }

            let isExpired = value.isEmpty || parts.dropFirst().contains { attr in
                let lower = attr.lowercased()
                if lower == "max-age=0" || lower.hasPrefix("max-age=-") {
                    return true
                }
                if lower.hasPrefix("expires=") {
                    let dateStr = String(attr.dropFirst("expires=".count)).trimmingCharacters(in: .whitespacesAndNewlines)
                    if let expiresDate = parseHttpCookieDate(dateStr) {
                        return expiresDate <= now
                    }
                    if lower.contains("1970") {
                        return true
                    }
                }
                return false
            }

            if isExpired {
                if setCookies[name] == nil {
                    removedCookies.insert(name)
                }
            } else {
                removedCookies.remove(name)
                setCookies[name] = value
            }
        }
        return (set: setCookies, removed: removedCookies)
    }

    private static func parseHttpCookieDate(_ raw: String) -> Date? {
        guard !raw.isEmpty else { return nil }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        let formats = [
            "EEE, dd MMM yyyy HH:mm:ss zzz",
            "EEE, dd-MMM-yyyy HH:mm:ss zzz",
            "EEE, dd-MMM-yy HH:mm:ss zzz",
            "EEEE, dd-MMM-yy HH:mm:ss zzz",
            "EEE MMM d HH:mm:ss yyyy"
        ]
        for format in formats {
            formatter.dateFormat = format
            if let date = formatter.date(from: raw) {
                return date
            }
        }
        return nil
    }

    private static func splitCombinedSetCookieHeader(_ raw: String) -> [String] {
        // Split on commas that are NOT part of an Expires= weekday (e.g. "Mon,", "Thu,")
        // and ARE followed by a cookie `name=value` token.
        let weekdays: Set<String> = ["mon", "tue", "wed", "thu", "fri", "sat", "sun"]
        var results: [String] = []
        var currentStart = raw.startIndex
        var idx = raw.startIndex

        while idx < raw.endIndex {
            if raw[idx] == "," {
                // Check if the 3 chars immediately before ',' are a weekday name (e.g. "Expires=Thu,")
                let beforeSlice = raw[currentStart..<idx].trimmingCharacters(in: .whitespaces)
                let lastWord = beforeSlice.split(whereSeparator: { !$0.isLetter }).last.map { $0.lowercased() } ?? ""
                if !weekdays.contains(lastWord) {
                    let nextStart = raw.index(after: idx)
                    let remainder = raw[nextStart...].trimmingCharacters(in: .whitespaces)
                    // Next segment must start with a plausible cookie name=value before any ';'
                    let firstPart = remainder.split(separator: ";", maxSplits: 1).first ?? ""
                    if let eq = firstPart.firstIndex(of: "="), eq > firstPart.startIndex {
                        let candidateName = firstPart[..<eq].trimmingCharacters(in: .whitespaces)
                        if !candidateName.isEmpty && !candidateName.contains(" ") {
                            let piece = raw[currentStart..<idx].trimmingCharacters(in: .whitespacesAndNewlines)
                            if !piece.isEmpty { results.append(piece) }
                            currentStart = nextStart
                        }
                    }
                }
            }
            idx = raw.index(after: idx)
        }
        let tail = raw[currentStart..<raw.endIndex].trimmingCharacters(in: .whitespacesAndNewlines)
        if !tail.isEmpty { results.append(tail) }
        return results
    }

    static func normalizeImageURL(_ raw: String) -> URL? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.lowercased() != "null" else { return nil }
        if trimmed.hasPrefix("//") {
            return URL(string: "https:" + trimmed)
        }
        if trimmed.hasPrefix("http://") {
            return URL(string: "https://" + trimmed.dropFirst(7))
        }
        return URL(string: trimmed)
    }

    static func readInt64(_ dict: [String: Any], keys: [String]) -> Int64? {
        for key in keys {
            guard let raw = dict[key], !(raw is NSNull) else { continue }
            if let num = raw as? NSNumber {
                return num.int64Value
            }
            if let str = raw as? String {
                let cleaned = str.trimmingCharacters(in: .whitespacesAndNewlines)
                if let val = Int64(cleaned) {
                    return val
                }
            }
        }
        return nil
    }

    static func readInt(_ dict: [String: Any], keys: [String]) -> Int? {
        readInt64(dict, keys: keys).map { Int($0) }
    }

    static func readString(_ dict: [String: Any], keys: [String]) -> String {
        for key in keys {
            guard let raw = dict[key], !(raw is NSNull) else { continue }
            if let boolVal = raw as? Bool {
                return boolVal ? "true" : "false"
            }
            if let str = raw as? String {
                let trimmed = str.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty && trimmed.lowercased() != "null" {
                    return trimmed
                }
            } else if let num = raw as? NSNumber {
                if CFGetTypeID(num) == CFBooleanGetTypeID() {
                    return num.boolValue ? "true" : "false"
                }
                let str = num.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
                if !str.isEmpty {
                    return str
                }
            }
        }
        return ""
    }
}

// MARK: - No-Redirect URLSession Delegate

final class PlatformNoRedirectDelegate: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        completionHandler(nil)
    }
}

/// Follows HTTP redirects while capturing any intermediate Set-Cookie headers
/// that URLSession would otherwise drop when httpShouldSetCookies is false.
final class PlatformRedirectCookieDelegate: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    private let lock = NSLock()
    private var captured: [String: String] = [:]
    private var removed: Set<String> = []

    func drainCookieUpdates() -> (set: [String: String], removed: Set<String>) {
        lock.lock()
        defer { lock.unlock() }
        let out = (set: captured, removed: removed)
        captured.removeAll()
        removed.removeAll()
        return out
    }

    func drainCookies() -> [String: String] {
        drainCookieUpdates().set
    }

    func reset() {
        lock.lock()
        captured.removeAll()
        removed.removeAll()
        lock.unlock()
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        if let url = response.url ?? request.url {
            let updates = PlatformCookieUtils.captureSetCookieUpdates(from: response, url: url)
            if !updates.set.isEmpty || !updates.removed.isEmpty {
                lock.lock()
                for name in updates.removed {
                    captured.removeValue(forKey: name)
                    removed.insert(name)
                }
                for (name, value) in updates.set {
                    removed.remove(name)
                    captured[name] = value
                }
                lock.unlock()
            }
        }
        completionHandler(request)
    }
}

// MARK: - Crypto Helpers

enum PlatformCryptoUtils {
    static func md5Hex(_ string: String) -> String {
        let data = Data(string.utf8)
        var digest = [UInt8](repeating: 0, count: Int(CC_MD5_DIGEST_LENGTH))
        data.withUnsafeBytes { bytes in
            _ = CC_MD5(bytes.baseAddress, CC_LONG(data.count), &digest)
        }
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    static func aesEncrypt(data: Data, key: Data, iv: Data?, isECB: Bool) throws -> Data {
        try aesCrypt(operation: CCOperation(kCCEncrypt), data: data, key: key, iv: iv, isECB: isECB)
    }

    static func aesDecrypt(data: Data, key: Data, iv: Data?, isECB: Bool) throws -> Data {
        try aesCrypt(operation: CCOperation(kCCDecrypt), data: data, key: key, iv: iv, isECB: isECB)
    }

    private static func aesCrypt(
        operation: CCOperation,
        data: Data,
        key: Data,
        iv: Data?,
        isECB: Bool
    ) throws -> Data {
        let bufferSize = data.count + kCCBlockSizeAES128
        var outBytes = [UInt8](repeating: 0, count: bufferSize)
        var outLength: size_t = 0
        let options: CCOptions = isECB
            ? CCOptions(kCCOptionPKCS7Padding | kCCOptionECBMode)
            : CCOptions(kCCOptionPKCS7Padding)

        let status: CCCryptorStatus = key.withUnsafeBytes { keyBytes in
            data.withUnsafeBytes { dataBytes in
                if let iv, !isECB {
                    return iv.withUnsafeBytes { ivBytes in
                        CCCrypt(
                            operation,
                            CCAlgorithm(kCCAlgorithmAES128),
                            options,
                            keyBytes.baseAddress,
                            key.count,
                            ivBytes.baseAddress,
                            dataBytes.baseAddress,
                            data.count,
                            &outBytes,
                            bufferSize,
                            &outLength
                        )
                    }
                } else {
                    return CCCrypt(
                        operation,
                        CCAlgorithm(kCCAlgorithmAES128),
                        options,
                        keyBytes.baseAddress,
                        key.count,
                        nil,
                        dataBytes.baseAddress,
                        data.count,
                        &outBytes,
                        bufferSize,
                        &outLength
                    )
                }
            }
        }

        guard status == kCCSuccess else {
            throw PlatformAccountError.cryptoError("AES 运算失败 (status=\(status))")
        }
        return Data(outBytes.prefix(outLength))
    }

    /// RSA PKCS#1 v1.5 encryption using a Base64-encoded X.509 SPKI public key (used by Kugou gateway).
    static func rsaPKCS1Encrypt(data: Data, spkiBase64: String) throws -> Data {
        let cleaned = spkiBase64
            .replacingOccurrences(of: "-----BEGIN PUBLIC KEY-----", with: "")
            .replacingOccurrences(of: "-----END PUBLIC KEY-----", with: "")
            .components(separatedBy: .whitespacesAndNewlines)
            .joined()
        guard let spkiData = Data(base64Encoded: cleaned) else {
            throw PlatformAccountError.cryptoError("无效的 RSA 公钥")
        }
        let keyData = stripSPKIHeaderIfPresent(spkiData)
        let attributes: [String: Any] = [
            kSecAttrKeyType as String: kSecAttrKeyTypeRSA,
            kSecAttrKeyClass as String: kSecAttrKeyClassPublic,
            kSecAttrKeySizeInBits as String: 1024
        ]
        var error: Unmanaged<CFError>?
        guard let secKey = SecKeyCreateWithData(keyData as CFData, attributes as CFDictionary, &error) else {
            let reason = error?.takeRetainedValue().localizedDescription ?? "无法创建 SecKey"
            throw PlatformAccountError.cryptoError(reason)
        }
        guard let encrypted = SecKeyCreateEncryptedData(secKey, .rsaEncryptionPKCS1, data as CFData, &error) as Data? else {
            let reason = error?.takeRetainedValue().localizedDescription ?? "RSA 加密失败"
            throw PlatformAccountError.cryptoError(reason)
        }
        return encrypted
    }

    /// Strips the 24-byte ASN.1 SPKI header for 1024-bit RSA if present.
    private static func stripSPKIHeaderIfPresent(_ data: Data) -> Data {
        let bytes = [UInt8](data)
        // Standard RSA OID: 06 09 2a 86 48 86 f7 0d 01 01 01
        let rsaOID: [UInt8] = [0x06, 0x09, 0x2a, 0x86, 0x48, 0x86, 0xf7, 0x0d, 0x01, 0x01, 0x01]
        if bytes.count > 24 {
            for i in 0..<(bytes.count - rsaOID.count) {
                if Array(bytes[i..<(i + rsaOID.count)]) == rsaOID {
                    // Find BIT STRING (0x03) after OID
                    var idx = i + rsaOID.count
                    while idx < bytes.count && bytes[idx] != 0x03 {
                        idx += 1
                    }
                    if idx + 2 < bytes.count {
                        idx += 1 // skip 0x03
                        let lenByte = bytes[idx]
                        if (lenByte & 0x80) != 0 {
                            let lenOctets = Int(lenByte & 0x7f)
                            idx += 1 + lenOctets
                        } else {
                            idx += 1
                        }
                        if idx < bytes.count && bytes[idx] == 0x00 {
                            idx += 1 // skip unused bits byte
                        }
                        if idx < bytes.count {
                            return Data(bytes[idx...])
                        }
                    }
                }
            }
        }
        return data
    }

    /// Raw textbook RSA (m^e mod n) with zero-padded hex output of keySize bytes (mirrors NeteaseCrypto.kt).
    static func rsaNoPaddingModPowHex(message: Data, modulusHex: String, exponent: UInt64, keyByteLength: Int = 128) -> String {
        let m = BigUIntMini(bigEndianBytes: [UInt8](message))
        let n = BigUIntMini(hex: modulusHex)
        let result = BigUIntMini.modPow(base: m, exponent: exponent, modulus: n)
        var bytes = result.toBigEndianBytes()
        if bytes.count > keyByteLength {
            bytes = Array(bytes.suffix(keyByteLength))
        } else if bytes.count < keyByteLength {
            bytes = Array(repeating: 0, count: keyByteLength - bytes.count) + bytes
        }
        return bytes.map { String(format: "%02x", $0) }.joined()
    }
}

// MARK: - Minimal BigUInt for Netease Raw RSA (1024-bit)

private struct BigUIntMini {
    /// Little-endian base 2^32 limbs
    var limbs: [UInt32]

    init(_ value: UInt32 = 0) {
        self.limbs = value == 0 ? [] : [value]
    }

    init(bigEndianBytes bytes: [UInt8]) {
        var result: [UInt32] = []
        var i = bytes.count
        while i > 0 {
            let start = max(0, i - 4)
            var limb: UInt32 = 0
            for j in start..<i {
                limb = (limb << 8) | UInt32(bytes[j])
            }
            result.append(limb)
            i = start
        }
        self.limbs = result
        normalize()
    }

    init(hex: String) {
        var bytes: [UInt8] = []
        let chars = Array(hex)
        var i = 0
        if chars.count % 2 == 1 {
            bytes.append(UInt8(String(chars[0]), radix: 16) ?? 0)
            i = 1
        }
        while i + 1 < chars.count {
            let pair = String(chars[i...i + 1])
            bytes.append(UInt8(pair, radix: 16) ?? 0)
            i += 2
        }
        self.init(bigEndianBytes: bytes)
    }

    mutating func normalize() {
        while let last = limbs.last, last == 0 {
            limbs.removeLast()
        }
    }

    var isZero: Bool { limbs.isEmpty }

    func toBigEndianBytes() -> [UInt8] {
        if limbs.isEmpty { return [0] }
        var bytes: [UInt8] = []
        for limb in limbs.reversed() {
            bytes.append(UInt8((limb >> 24) & 0xff))
            bytes.append(UInt8((limb >> 16) & 0xff))
            bytes.append(UInt8((limb >> 8) & 0xff))
            bytes.append(UInt8(limb & 0xff))
        }
        while bytes.count > 1 && bytes.first == 0 {
            bytes.removeFirst()
        }
        return bytes
    }

    static func compare(_ a: BigUIntMini, _ b: BigUIntMini) -> Int {
        if a.limbs.count != b.limbs.count {
            return a.limbs.count < b.limbs.count ? -1 : 1
        }
        for i in stride(from: a.limbs.count - 1, through: 0, by: -1) {
            if a.limbs[i] != b.limbs[i] {
                return a.limbs[i] < b.limbs[i] ? -1 : 1
            }
        }
        return 0
    }

    static func multiply(_ a: BigUIntMini, _ b: BigUIntMini) -> BigUIntMini {
        if a.isZero || b.isZero { return BigUIntMini(0) }
        var res = [UInt32](repeating: 0, count: a.limbs.count + b.limbs.count)
        for i in 0..<a.limbs.count {
            var carry: UInt64 = 0
            let ai = UInt64(a.limbs[i])
            for j in 0..<b.limbs.count {
                let prod = ai * UInt64(b.limbs[j]) + UInt64(res[i + j]) + carry
                res[i + j] = UInt32(truncatingIfNeeded: prod)
                carry = prod >> 32
            }
            res[i + b.limbs.count] = UInt32(truncatingIfNeeded: UInt64(res[i + b.limbs.count]) + carry)
        }
        var out = BigUIntMini()
        out.limbs = res
        out.normalize()
        return out
    }

    static func subtract(_ a: BigUIntMini, _ b: BigUIntMini) -> BigUIntMini {
        var res = a.limbs
        var borrow: Int64 = 0
        for i in 0..<res.count {
            let bi: Int64 = i < b.limbs.count ? Int64(b.limbs[i]) : 0
            var diff = Int64(res[i]) - bi - borrow
            if diff < 0 {
                diff += (1 << 32)
                borrow = 1
            } else {
                borrow = 0
            }
            res[i] = UInt32(diff)
        }
        var out = BigUIntMini()
        out.limbs = res
        out.normalize()
        return out
    }

    static func bitLength(_ a: BigUIntMini) -> Int {
        guard let last = a.limbs.last else { return 0 }
        return (a.limbs.count - 1) * 32 + (32 - last.leadingZeroBitCount)
    }

    static func getBit(_ a: BigUIntMini, _ bitIndex: Int) -> Bool {
        let limbIndex = bitIndex / 32
        guard limbIndex < a.limbs.count else { return false }
        let bitOffset = bitIndex % 32
        return ((a.limbs[limbIndex] >> bitOffset) & 1) != 0
    }

    static func shiftLeftOneAndAddBit(_ a: BigUIntMini, _ bit: Bool) -> BigUIntMini {
        var res = [UInt32](repeating: 0, count: a.limbs.count + 1)
        var carry: UInt32 = bit ? 1 : 0
        for i in 0..<a.limbs.count {
            let nextCarry = a.limbs[i] >> 31
            res[i] = (a.limbs[i] << 1) | carry
            carry = nextCarry
        }
        res[a.limbs.count] = carry
        var out = BigUIntMini()
        out.limbs = res
        out.normalize()
        return out
    }

    static func modulo(_ a: BigUIntMini, _ m: BigUIntMini) -> BigUIntMini {
        if compare(a, m) < 0 { return a }
        var rem = BigUIntMini(0)
        let bits = bitLength(a)
        for i in stride(from: bits - 1, through: 0, by: -1) {
            rem = shiftLeftOneAndAddBit(rem, getBit(a, i))
            if compare(rem, m) >= 0 {
                rem = subtract(rem, m)
            }
        }
        return rem
    }

    static func modPow(base: BigUIntMini, exponent: UInt64, modulus: BigUIntMini) -> BigUIntMini {
        var result = BigUIntMini(1)
        var b = modulo(base, modulus)
        var e = exponent
        while e > 0 {
            if (e & 1) == 1 {
                result = modulo(multiply(result, b), modulus)
            }
            e >>= 1
            if e > 0 {
                b = modulo(multiply(b, b), modulus)
            }
        }
        return result
    }
}
