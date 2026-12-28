import Foundation

// MARK: - Ximalaya Errors

enum XimalayaError: LocalizedError, Equatable, Sendable {
    case riskControl
    case rateLimited(ret: Int)
    case paidTrackRequiresAuth
    case noPlayableURL(reason: String?)
    case apiError(ret: Int, message: String?)
    case invalidResponse
    case invalidTrackId
    case qrLoginNotVerified

    var errorDescription: String? {
        switch self {
        case .riskControl:
            return "喜马拉雅搜索被风控，请稍后再试或登录后重试"
        case .rateLimited(let ret):
            return "喜马拉雅接口限流 (ret=\(ret))，请稍后再试"
        case .paidTrackRequiresAuth:
            return "该声音为付费或 VIP 内容，请先登录喜马拉雅账号或购买后重试"
        case .noPlayableURL(let reason):
            if let reason, !reason.isEmpty {
                return "喜马拉雅暂无可用直链：\(reason)"
            }
            return "喜马拉雅暂无可用直链，请稍后再试或登录后重试"
        case .apiError(let ret, let message):
            if let message, !message.isEmpty {
                return "喜马拉雅接口错误：\(message) (ret=\(ret))"
            }
            return "喜马拉雅接口请求失败 (ret=\(ret))"
        case .invalidResponse:
            return "无法解析喜马拉雅返回的数据"
        case .invalidTrackId:
            return "无效的喜马拉雅声音 ID"
        case .qrLoginNotVerified:
            return "喜马拉雅扫码登录接口尚未验证，暂未启用，请使用 Cookie 登录"
        }
    }
}

// MARK: - Ximalaya Models

struct XimalayaAlbumTracksPage: Sendable, Equatable {
    let tracks: [Song]
    let pageNum: Int
    let pageSize: Int
    let hasMore: Bool
}

struct XimalayaTrackInfo: Sendable, Equatable {
    let trackId: String
    let title: String
    let coverURL: URL?
    let isPaid: Bool
    let isVipFree: Bool
    let userPermission: Bool
    let duration: TimeInterval?
    let richIntro: String?
    let draft: String?
    let anchorUid: String?
    let albumId: String?
    let albumTitle: String?
    let albumCoverURL: URL?
    let albumTrackCount: Int?
    let albumDescription: String?
    let albumIsPaid: Bool
    let albumHasBuy: Bool

    /// 付费声音且当前无播放权限、未购买时，判定需要登录或购买。
    var requiresPurchaseOrLogin: Bool {
        guard isPaid || albumIsPaid else { return false }
        return !userPermission && !albumHasBuy
    }

    /// 喜马拉雅目前无公开字幕 API，仅复用 `draft` / `richIntro` 作为静态文稿。
    var transcriptText: String? {
        if let cleanedDraft = XimalayaClient.cleanHTMLText(draft) {
            return cleanedDraft
        }
        return XimalayaClient.cleanHTMLText(richIntro)
    }
}

struct XimalayaDirectAudio: Sendable, Equatable {
    let url: URL
    let backupURLs: [URL]
    let isPaid: Bool
    let isFree: Bool
}

// MARK: - Unverified QR Login Placeholders (Disabled by Default)

/// 喜马拉雅扫码登录端点常量。
/// 注意：以下路径尚未在真机/住宅 IP 完整验证，默认禁用，不提供假扫码成功路径。
enum XimalayaQrLoginEndpoints {
    static let isEnabled = false
    static let generateURL = "https://passport.ximalaya.com/web/qrCode/gen"
    static let checkURL = "https://passport.ximalaya.com/web/qrCode/check"
}

struct XimalayaQrSession: Sendable, Equatable {
    let qrId: String
    let imageBase64: String?
    let qrURL: String?
}

enum XimalayaQrPollStatus: Sendable, Equatable {
    case waiting
    case scanned
    case expired
    case unverifiedUnsupported
}

// MARK: - Ximalaya Client

struct XimalayaClient: Sendable {
    var session: URLSession = .shared

    static let imageCDNPrefix = "https://imagev2.xmcdn.com/"
    static let webReferer = "https://www.ximalaya.com/"
    static let userAgent = "Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Mobile/15E148 Safari/604.1"

    /// 生成喜马拉雅 Web API 所需的 `xm-sign` 头。
    /// 格式：`md5("himalaya-" + 毫秒时间戳) + "(" + 毫秒时间戳 + ")" + 0..100 随机数`
    static func xmSign(
        nowMs: Int64 = Int64(Date().timeIntervalSince1970 * 1000),
        random: Int = Int.random(in: 0...100)
    ) -> String {
        let clampedRandom = min(100, max(0, random))
        let digest = lxMD5("himalaya-\(nowMs)")
        return "\(digest)(\(nowMs))\(clampedRandom)"
    }

    static func webHeaders(
        nowMs: Int64 = Int64(Date().timeIntervalSince1970 * 1000),
        random: Int = Int.random(in: 0...100),
        cookie: String? = nil
    ) -> [String: String] {
        var headers: [String: String] = [
            "User-Agent": userAgent,
            "Referer": webReferer,
            "Accept": "application/json, text/plain, */*",
            "Accept-Language": "zh-CN,zh;q=0.9",
            "xm-sign": xmSign(nowMs: nowMs, random: random)
        ]
        if let trimmed = cookie?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty {
            headers["Cookie"] = trimmed
        }
        return headers
    }

    static func mobileHeaders(cookie: String? = nil) -> [String: String] {
        var headers: [String: String] = [
            "User-Agent": userAgent,
            "Referer": webReferer,
            "Accept": "application/json, text/plain, */*"
        ]
        if let trimmed = cookie?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty {
            headers["Cookie"] = trimmed
        }
        return headers
    }

    /// 播放头：Cookie 仅当主备直链全部为喜马拉雅自有域名（ximalaya.com / xmcdn.com）
    /// 且走 HTTPS 时才附带，避免凭据被转发到第三方或明文地址
    ///（流缓存、预取、DLNA 都会复用这组请求头）。
    static func playbackHeaders(for urls: [URL], cookie: String? = nil) -> [String: String] {
        var headers: [String: String] = [
            "User-Agent": userAgent,
            "Referer": webReferer
        ]
        let cookieAllowed = !urls.isEmpty && urls.allSatisfy { url in
            guard url.scheme?.lowercased() == "https", let host = url.host?.lowercased() else { return false }
            return host == "ximalaya.com" || host.hasSuffix(".ximalaya.com")
                || host == "xmcdn.com" || host.hasSuffix(".xmcdn.com")
        }
        if cookieAllowed,
           let trimmed = cookie?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty {
            headers["Cookie"] = trimmed
        }
        return headers
    }

    // MARK: - Network Requests

    /// 搜索喜马拉雅声音。
    func searchTracks(
        keyword: String,
        page: Int = 1,
        pageSize: Int = 20,
        cookie: String? = nil
    ) async throws -> [Song] {
        let trimmed = keyword.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }
        let p = max(1, page)
        let n = max(1, pageSize)
        let urlString = "https://www.ximalaya.com/revision/search/main?core=track&kw=\(encoded(trimmed))&page=\(p)&rows=\(n)&condition=relation&device=iPhone"
        let root = try await fetchJSON(urlString, headers: Self.webHeaders(cookie: cookie))
        return try Self.parseSearchTracks(root)
    }

    /// 获取专辑曲目列表（使用已验证免登录的 `revision/play/v1/show?id=<trackId>&ptype=1`；
    /// `revision/play/album?albumId=` 免登录返回空列表，不能使用）。
    func albumTracks(
        seedTrackId: String,
        cookie: String? = nil
    ) async throws -> XimalayaAlbumTracksPage {
        let id = seedTrackId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !id.isEmpty else { throw XimalayaError.invalidTrackId }
        let urlString = "https://www.ximalaya.com/revision/play/v1/show?id=\(encoded(id))&ptype=1"
        let root = try await fetchJSON(urlString, headers: Self.webHeaders(cookie: cookie))
        return try Self.parseAlbumTracks(root)
    }

    /// 获取声音详情（已验证免登录：`revision/track/simple?trackId=`）。
    func trackInfo(
        trackId: String,
        cookie: String? = nil
    ) async throws -> XimalayaTrackInfo {
        let id = trackId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !id.isEmpty else { throw XimalayaError.invalidTrackId }
        let urlString = "https://www.ximalaya.com/revision/track/simple?trackId=\(encoded(id))"
        let root = try await fetchJSON(urlString, headers: Self.webHeaders(cookie: cookie))
        return try Self.parseTrackInfo(root, fallbackTrackId: id)
    }

    /// 获取声音音频直链（经典接口 `mobile/v1/track/baseInfo?trackId=`，登录态 Cookie 一并发送）。
    func directURL(
        trackId: String,
        cookie: String? = nil
    ) async throws -> XimalayaDirectAudio {
        let id = trackId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !id.isEmpty else { throw XimalayaError.invalidTrackId }
        let urlString = "https://mobile.ximalaya.com/mobile/v1/track/baseInfo?trackId=\(encoded(id))"
        let root = try await fetchJSON(urlString, headers: Self.mobileHeaders(cookie: cookie), timeout: 10)
        return try Self.parseDirectURL(root)
    }

    /// 获取声音可用文稿。
    /// 喜马拉雅无公开字幕/逐字稿 API，仅复用 `revision/track/simple` 的 `draft` / `richIntro`；无内容返回 `nil`。
    func transcript(
        trackId: String,
        cookie: String? = nil
    ) async throws -> String? {
        let info = try await trackInfo(trackId: trackId, cookie: cookie)
        return info.transcriptText
    }

    /// 扫码登录占位方法：接口尚未验证，默认不启用，禁止伪造成功。
    func createQrSession() async throws -> XimalayaQrSession {
        throw XimalayaError.qrLoginNotVerified
    }

    func pollQrSession(_ qrId: String) async throws -> XimalayaQrPollStatus {
        throw XimalayaError.qrLoginNotVerified
    }

    private func fetchJSON(
        _ urlString: String,
        headers: [String: String],
        timeout: TimeInterval = 15
    ) async throws -> JSONObject {
        try Task.checkCancellation()
        guard let url = URL(string: urlString) else { throw URLError(.badURL) }
        var request = URLRequest(url: url, timeoutInterval: timeout)
        request.allHTTPHeaderFields = headers
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
            throw URLError(.badServerResponse)
        }
        guard let json = try JSONSerialization.jsonObject(with: data) as? JSONObject else {
            throw XimalayaError.invalidResponse
        }
        return json
    }

    // MARK: - Pure JSON Parsers

    static func parseSearchTracks(_ root: JSONObject) throws -> [Song] {
        let data = root.object("data")
        let reason = data.string("reason")
        if reason.lowercased().contains("risk") {
            throw XimalayaError.riskControl
        }
        if let ret = readInt(root, keys: ["ret"]), ret != 200 && ret != 0 {
            if ret == 999 {
                throw XimalayaError.rateLimited(ret: ret)
            }
            let message = nonEmpty(root.string("msg"), data.string("msg"))
            throw XimalayaError.apiError(ret: ret, message: message)
        }

        let rows: [JSONObject]? = firstTrackArray(in: root, data: data)
        if let riskLevel = readInt(data, keys: ["riskLevel"]), riskLevel > 0, (rows ?? []).isEmpty {
            throw XimalayaError.riskControl
        }
        guard let rows else {
            throw XimalayaError.invalidResponse
        }

        return rows.compactMap(parseSearchTrackRow)
    }

    static func parseAlbumTracks(_ root: JSONObject) throws -> XimalayaAlbumTracksPage {
        if let ret = readInt(root, keys: ["ret"]), ret != 200 && ret != 0 {
            if ret == 999 {
                throw XimalayaError.rateLimited(ret: ret)
            }
            let message = nonEmpty(root.string("msg"), root.object("data").string("msg"))
            throw XimalayaError.apiError(ret: ret, message: message)
        }
        let data = root.object("data")
        guard let rows = data["tracksAudioPlay"] as? [JSONObject] else {
            throw XimalayaError.invalidResponse
        }

        let parsedTracks: [Song] = rows.compactMap { row in
            let id = firstString(row, keys: ["trackId", "id"])
            let title = cleanInlineText(firstString(row, keys: ["trackName", "title"]))
            guard !id.isEmpty, !title.isEmpty else { return nil }

            let albumId = firstString(row, keys: ["albumId", "album_id"])
            let albumName = cleanInlineText(firstString(row, keys: ["albumName", "albumTitle"]))
            let anchorId = firstString(row, keys: ["anchorId", "anchorUid", "uid"])
            let artist = cleanInlineText(firstString(row, keys: ["anchorName", "nickname", "author"]))
            let cover = normalizeCoverURL(firstString(row, keys: ["trackCoverPath", "coverPath", "cover"]))
            let duration = readPositiveDouble(row, keys: ["duration"])
            let isPaid = readBool(row, keys: ["isPaid", "is_paid"]) ?? false

            var raw: [String: String] = [
                "trackId": id,
                "albumId": albumId,
                "anchorId": anchorId,
                "isPaid": isPaid ? "true" : "false"
            ]
            if !albumName.isEmpty { raw["albumName"] = albumName }
            let indexStr = firstString(row, keys: ["index"])
            if !indexStr.isEmpty { raw["index"] = indexStr }

            return Song(
                platform: .ximalaya,
                platformId: id,
                title: title,
                artist: artist,
                album: albumName.isEmpty ? nil : albumName,
                coverURL: cover,
                duration: duration,
                raw: raw,
                artistId: anchorId.isEmpty ? nil : anchorId
            )
        }

        var seenTrackIds = Set<String>()
        let tracks = parsedTracks.filter { seenTrackIds.insert($0.platformId).inserted }
        let pageNum = readInt(data, keys: ["pageNum"]) ?? 1
        let pageSize = readInt(data, keys: ["pageSize"]) ?? tracks.count
        let hasMore = readBool(data, keys: ["hasMore"]) ?? false
        return XimalayaAlbumTracksPage(
            tracks: tracks,
            pageNum: pageNum,
            pageSize: pageSize,
            hasMore: hasMore
        )
    }

    static func parseTrackInfo(_ root: JSONObject, fallbackTrackId: String = "") throws -> XimalayaTrackInfo {
        if let ret = readInt(root, keys: ["ret"]), ret != 200 && ret != 0 {
            if ret == 999 {
                throw XimalayaError.rateLimited(ret: ret)
            }
            let message = nonEmpty(root.string("msg"), root.object("data").string("msg"))
            throw XimalayaError.apiError(ret: ret, message: message)
        }

        let data = root.object("data")
        let trackInfo = data.object("trackInfo")
        let albumInfo = data.object("albumInfo")
        guard !trackInfo.isEmpty else {
            throw XimalayaError.invalidResponse
        }

        let trackId = nonEmpty(firstString(trackInfo, keys: ["trackId", "id"]), fallbackTrackId) ?? ""
        let title = cleanInlineText(firstString(trackInfo, keys: ["title", "trackName"]))
        guard !title.isEmpty || !trackId.isEmpty else {
            throw XimalayaError.invalidResponse
        }

        let richIntro = nonEmpty(trackInfo.string("richIntro"))
        let draft = nonEmpty(trackInfo.string("draft"))
        let anchorUid = nonEmpty(firstString(trackInfo, keys: ["anchorUid", "anchorId", "uid"]))
        let albumId = nonEmpty(firstString(albumInfo, keys: ["albumId", "id"]))
        let albumTitle = nonEmpty(cleanInlineText(firstString(albumInfo, keys: ["title", "albumTitle", "albumName"])))
        let albumDescription = nonEmpty(albumInfo.string("description"))

        return XimalayaTrackInfo(
            trackId: trackId,
            title: title,
            coverURL: normalizeCoverURL(firstString(trackInfo, keys: ["coverPath", "trackCoverPath", "cover"])),
            isPaid: readBool(trackInfo, keys: ["isPaid", "is_paid"]) ?? false,
            isVipFree: readBool(trackInfo, keys: ["isVipFree", "is_vip_free"]) ?? false,
            userPermission: readBool(trackInfo, keys: ["userPermission", "hasPermission"]) ?? false,
            duration: readPositiveDouble(trackInfo, keys: ["duration"]),
            richIntro: richIntro,
            draft: draft,
            anchorUid: anchorUid,
            albumId: albumId,
            albumTitle: albumTitle,
            albumCoverURL: normalizeCoverURL(firstString(albumInfo, keys: ["coverPath", "cover"])),
            albumTrackCount: readInt(albumInfo, keys: ["trackCount"]),
            albumDescription: albumDescription,
            albumIsPaid: readBool(albumInfo, keys: ["isPaid", "is_paid"]) ?? false,
            albumHasBuy: readBool(albumInfo, keys: ["hasBuy", "has_buy"]) ?? false
        )
    }

    static func parseDirectURL(_ root: JSONObject) throws -> XimalayaDirectAudio {
        if let ret = readInt(root, keys: ["ret"]), ret != 0 {
            if ret == 999 {
                throw XimalayaError.rateLimited(ret: ret)
            }
            let message = nonEmpty(root.string("msg"), root.object("data").string("msg"))
            throw XimalayaError.apiError(ret: ret, message: message)
        }

        let dataObj = root["data"] as? JSONObject
        let payload: JSONObject = (dataObj != nil && !(dataObj?.isEmpty ?? true)) ? dataObj! : root

        let isPaid = readBool(payload, keys: ["isPaid", "is_paid"])
            ?? readBool(root, keys: ["isPaid", "is_paid"])
            ?? false
        let isFree = readBool(payload, keys: ["isFree", "is_free"])
            ?? readBool(root, keys: ["isFree", "is_free"])
            ?? !isPaid

        let urlKeys = ["playPathAacv224", "playPathAacv164", "playUrl64", "playUrl32"]
        var urls: [URL] = []
        var seen = Set<String>()
        for key in urlKeys {
            let raw = nonEmpty(payload.string(key), root.string(key)) ?? ""
            guard !raw.isEmpty, seen.insert(raw).inserted, let url = playableURL(raw) else { continue }
            urls.append(url)
        }

        guard let primary = urls.first else {
            if isPaid && !isFree {
                throw XimalayaError.paidTrackRequiresAuth
            }
            let reason = nonEmpty(root.string("msg"), payload.string("msg"))
            throw XimalayaError.noPlayableURL(reason: reason)
        }

        return XimalayaDirectAudio(
            url: primary,
            backupURLs: Array(urls.dropFirst()),
            isPaid: isPaid,
            isFree: isFree
        )
    }

    // MARK: - Helpers

    static func normalizeCoverURL(_ raw: String?) -> URL? {
        guard let raw else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.lowercased() != "null" else { return nil }
        if trimmed.hasPrefix("//") {
            return URL(string: "https:" + trimmed)
        }
        if trimmed.hasPrefix("http://") {
            return URL(string: "https://" + trimmed.dropFirst(7))
        }
        if trimmed.hasPrefix("https://") {
            return URL(string: trimmed)
        }
        let cleanedPath = trimmed.hasPrefix("/") ? String(trimmed.dropFirst()) : trimmed
        return URL(string: imageCDNPrefix + cleanedPath)
    }

    static func cleanHTMLText(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let withBreaks = raw
            .replacingOccurrences(of: #"(?i)<br\s*/?>"#, with: "\n", options: .regularExpression)
            .replacingOccurrences(of: #"(?i)</p>"#, with: "\n", options: .regularExpression)
        let stripped = withBreaks
            .replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
            .replacingOccurrences(of: "&nbsp;", with: " ")
            .replacingOccurrences(of: "&amp;", with: "&")
            .replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">")
            .replacingOccurrences(of: "&quot;", with: "\"")
            .replacingOccurrences(of: #"\n{3,}"#, with: "\n\n", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return stripped.isEmpty ? nil : stripped
    }

    private static func firstTrackArray(in root: JSONObject, data: JSONObject) -> [JSONObject]? {
        if let docs = data.object("track")["docs"] as? [JSONObject] { return docs }
        if let docs = data.object("result").object("response")["docs"] as? [JSONObject] { return docs }
        if let docs = data.object("response")["docs"] as? [JSONObject] { return docs }
        if let docs = data["docs"] as? [JSONObject] { return docs }
        if let tracks = data["tracks"] as? [JSONObject] { return tracks }
        if let tracks = root["tracks"] as? [JSONObject] { return tracks }
        if let docs = root["docs"] as? [JSONObject] { return docs }
        return nil
    }

    private static func parseSearchTrackRow(_ row: JSONObject) -> Song? {
        let id = firstString(row, keys: ["id", "trackId", "track_id"])
        let title = cleanInlineText(firstString(row, keys: ["title", "trackName", "track_title"]))
        guard !id.isEmpty, !title.isEmpty else { return nil }

        let artist = cleanInlineText(firstString(row, keys: ["nickname", "anchorName", "anchor_name", "author"]))
        let album = cleanInlineText(firstString(row, keys: ["albumTitle", "albumName", "album_title"]))
        let albumId = firstString(row, keys: ["albumId", "album_id"])
        let anchorId = firstString(row, keys: ["uid", "anchorId", "anchorUid", "anchor_id"])
        let cover = normalizeCoverURL(firstString(row, keys: ["coverPath", "cover_path", "cover", "trackCoverPath", "pic"]))
        let duration = readPositiveDouble(row, keys: ["duration"])
        let isPaid = readBool(row, keys: ["isPaid", "is_paid"]) ?? false

        var raw: [String: String] = [
            "trackId": id,
            "albumId": albumId,
            "anchorId": anchorId,
            "isPaid": isPaid ? "true" : "false"
        ]
        if !album.isEmpty { raw["albumName"] = album }

        return Song(
            platform: .ximalaya,
            platformId: id,
            title: title,
            artist: artist,
            album: album.isEmpty ? nil : album,
            coverURL: cover,
            duration: duration,
            raw: raw,
            artistId: anchorId.isEmpty ? nil : anchorId
        )
    }

    private static func cleanInlineText(_ text: String) -> String {
        text.replacingOccurrences(of: "&nbsp;", with: " ")
            .replacingOccurrences(of: "&amp;", with: "&")
            .replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">")
            .replacingOccurrences(of: "&quot;", with: "\"")
            .replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func firstString(_ dict: JSONObject, keys: [String]) -> String {
        for key in keys {
            let value = dict.string(key)
            if !value.isEmpty && value.lowercased() != "null" {
                return value
            }
        }
        return ""
    }

    private static func nonEmpty(_ values: String?...) -> String? {
        for value in values {
            if let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines),
               !trimmed.isEmpty, trimmed.lowercased() != "null" {
                return trimmed
            }
        }
        return nil
    }

    private static func readInt(_ dict: JSONObject, keys: [String]) -> Int? {
        for key in keys {
            guard let raw = dict[key], !(raw is NSNull) else { continue }
            if let num = raw as? NSNumber, CFGetTypeID(num) != CFBooleanGetTypeID() {
                return num.intValue
            }
            if let str = raw as? String, let val = Int(str.trimmingCharacters(in: .whitespacesAndNewlines)) {
                return val
            }
        }
        return nil
    }

    private static func readPositiveDouble(_ dict: JSONObject, keys: [String]) -> Double? {
        for key in keys {
            guard let raw = dict[key], !(raw is NSNull) else { continue }
            if let num = raw as? NSNumber, CFGetTypeID(num) != CFBooleanGetTypeID() {
                let value = num.doubleValue
                if value.isFinite && value > 0 { return value }
            }
            if let str = raw as? String,
               let value = Double(str.trimmingCharacters(in: .whitespacesAndNewlines)),
               value.isFinite && value > 0 {
                return value
            }
        }
        return nil
    }

    private static func readBool(_ dict: JSONObject, keys: [String]) -> Bool? {
        for key in keys {
            guard let raw = dict[key], !(raw is NSNull) else { continue }
            if let num = raw as? NSNumber {
                if CFGetTypeID(num) == CFBooleanGetTypeID() {
                    return num.boolValue
                }
                return num.intValue != 0
            }
            if let str = raw as? String {
                switch str.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
                case "true", "1", "yes": return true
                case "false", "0", "no": return false
                default: continue
                }
            }
        }
        return nil
    }
}
