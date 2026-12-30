import Foundation

// MARK: - Netease Crypto (mirrors NeteaseCrypto.kt)

enum NeteaseCrypto {
    static let base62 = Array("abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789")
    static let presetKey = "0CoJUm6Qyw8W8jud"
    static let iv = "0102030405060708"
    static let rsaExponent: UInt64 = 65537
    static let rsaModulusHex =
        "e0b509f6259df8642dbc35662901477df22677ec152b5ff68ace615bb7b72515" +
        "2b3ab17a876aea8a5aa76d2e417629ec4ee341f56135fccf695280104e0312ec" +
        "bda92557c93870114af6c9d05c4f7f0c3685b7a46bee255932575cce10b424d8" +
        "13cfe4875d3e82047b97ddef52741d546b8e289dc6935b3ece0462db0a22b8e7"

    static func randomKey() -> String {
        var chars: [Character] = []
        chars.reserveCapacity(16)
        for _ in 0..<16 {
            let idx = Int.random(in: 0..<base62.count)
            chars.append(base62[idx])
        }
        return String(chars)
    }

    static func weApiEncrypt(payload: [String: Any], secretKey: String? = nil) throws -> [String: String] {
        let jsonData = try JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys])
        let key = secretKey ?? randomKey()
        guard let presetKeyData = presetKey.data(using: .utf8),
              let ivData = iv.data(using: .utf8),
              let secKeyData = key.data(using: .utf8) else {
            throw PlatformAccountError.cryptoError("无效的网易云密钥")
        }

        let enc1Data = try PlatformCryptoUtils.aesEncrypt(data: jsonData, key: presetKeyData, iv: ivData, isECB: false)
        let enc1Base64 = enc1Data.base64EncodedString()
        guard let enc1Base64Data = enc1Base64.data(using: .utf8) else {
            throw PlatformAccountError.cryptoError("Base64 编码失败")
        }

        let enc2Data = try PlatformCryptoUtils.aesEncrypt(data: enc1Base64Data, key: secKeyData, iv: ivData, isECB: false)
        let params = enc2Data.base64EncodedString()

        let reversedKey = String(key.reversed())
        let encSecKey = PlatformCryptoUtils.rsaNoPaddingModPowHex(
            message: Data(reversedKey.utf8),
            modulusHex: rsaModulusHex,
            exponent: rsaExponent,
            keyByteLength: 128
        )
        return ["params": params, "encSecKey": encSecKey]
    }
}

// MARK: - Netease QR Login Models

struct NeteaseQrLoginSession: Sendable, Equatable {
    let key: String
    let chainId: String
    let ydDeviceToken: String
    let seedCookieKeys: Set<String>
    let qrContent: String
}

enum NeteaseQrPollState: Sendable, Equatable {
    case waiting
    case scanned
    case expired
    case failed(String)
    case success(cookieHeader: String)
}

// MARK: - Netease QR Login Client

actor NeteaseQrLoginClient {
    private static let origin = "https://music.163.com/"
    private static let desktopUA =
        "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) " +
        "AppleWebKit/537.36 (KHTML, like Gecko) " +
        "Chrome/149.0.0.0 Safari/537.36 Edg/149.0.0.0"

    private var cookies: [String: String] = [:]
    private var lastPollCode: Int?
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
        cookies.removeAll()
        lastPollCode = nil
        redirectDelegate?.reset()
    }

    static func makeChainId(sDeviceId: String, timestampMs: Int64, randomPart: Int) -> String {
        let trimmed = sDeviceId.trimmingCharacters(in: .whitespacesAndNewlines)
        let deviceId = trimmed.isEmpty ? "unknown-\(randomPart)" : trimmed
        return "v1_\(deviceId)_web_login_\(timestampMs)"
    }

    static func makeSession(
        key: String,
        snapshot: NeteaseYdDeviceSnapshot,
        timestampMs: Int64,
        randomPart: Int
    ) -> NeteaseQrLoginSession? {
        let chainId = makeChainId(sDeviceId: snapshot.sDeviceId, timestampMs: timestampMs, randomPart: randomPart)
        var comps = URLComponents(string: "https://music.163.com/st/platform/scanlogin")
        comps?.queryItems = [
            URLQueryItem(name: "codekey", value: key),
            URLQueryItem(name: "chainId", value: chainId),
            URLQueryItem(name: "hdw_device", value: "web"),
            URLQueryItem(name: "hdw_appid", value: "web"),
            URLQueryItem(name: "hitExp", value: "1")
        ]
        guard let qrURL = comps?.url?.absoluteString else {
            return nil
        }
        return NeteaseQrLoginSession(
            key: key,
            chainId: chainId,
            ydDeviceToken: snapshot.token,
            seedCookieKeys: Set(snapshot.cookies.keys),
            qrContent: qrURL
        )
    }

    func createSession() async throws -> NeteaseQrLoginSession {
        reset()
        let (json, _) = try await executeWeApiPost(
            path: "/weapi/login/qrcode/unikey",
            params: ["type": 1, "noCheckToken": true]
        )
        let code = PlatformCookieUtils.readInt(json, keys: ["code"]) ?? -1
        let key = PlatformCookieUtils.readString(json, keys: ["unikey"])
        guard code == 200, !key.isEmpty else {
            let msg = PlatformCookieUtils.readString(json, keys: ["message", "msg"])
            throw PlatformAccountError.apiError(platform: "网易云音乐", code: code, message: msg.isEmpty ? "获取二维码失败" : msg)
        }

        let snapshot = await NeteaseYdDeviceTokenProvider.getSnapshot()
        cookies = PlatformCookieUtils.mergeCookies(cookies, with: snapshot.cookies)

        let timestampMs = Int64(Date().timeIntervalSince1970 * 1000)
        let randomPart = Int.random(in: 100_000...999_999)
        guard let qrSession = Self.makeSession(
            key: key,
            snapshot: snapshot,
            timestampMs: timestampMs,
            randomPart: randomPart
        ) else {
            throw PlatformAccountError.invalidURL
        }
        await LogStore.shared.log(
            "[platform=netease][stage=create] ydDeviceTokenLength=\(snapshot.token.count) " +
                "sDeviceIdLength=\(snapshot.sDeviceId.count) seedCookieKeys=\(snapshot.cookies.keys.sorted())",
            level: .info,
            category: "QrLogin"
        )
        return qrSession
    }

    static func parseQrPollResponse(_ json: [String: Any]) -> (code: Int, message: String, bodyCookie: String) {
        let code = PlatformCookieUtils.readInt(json, keys: ["code"]) ?? -1
        let message = PlatformCookieUtils.readString(json, keys: ["message", "msg"])
        var bodyCookie = PlatformCookieUtils.readString(json, keys: ["cookie"])
        if bodyCookie.isEmpty, let data = json["data"] as? [String: Any] {
            bodyCookie = PlatformCookieUtils.readString(data, keys: ["cookie"])
        }
        return (code: code, message: message, bodyCookie: bodyCookie)
    }

    private static let setCookieAttributeNames: Set<String> = [
        "max-age", "expires", "path", "domain", "samesite", "priority", "version", "comment"
    ]

    /// Parses Netease QR JSON `cookie` field, which may be either a plain `Cookie` header
    /// (`MUSIC_U=...; __csrf=...`) or `;;`/`;`-concatenated `Set-Cookie` entries with attributes
    /// (`Max-Age=...; Expires=...; Path=/; Domain=.music.163.com; HttpOnly`).
    static func parseQrBodyCookies(_ raw: String) -> [String: String] {
        var cleaned = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if cleaned.lowercased().hasPrefix("cookie:") {
            cleaned = String(cleaned.dropFirst(7)).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        guard !cleaned.isEmpty else { return [:] }

        var committed: [String: String] = [:]
        var pendingKey: String?
        var pendingValue: String?

        func flushPending() {
            if let key = pendingKey, let val = pendingValue, !val.isEmpty {
                committed[key] = val
            }
            pendingKey = nil
            pendingValue = nil
        }

        for part in cleaned.split(separator: ";") {
            let trimmed = part.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let eqIdx = trimmed.firstIndex(of: "=") else { continue }
            let key = String(trimmed[..<eqIdx]).trimmingCharacters(in: .whitespacesAndNewlines)
            var value = String(trimmed[trimmed.index(after: eqIdx)...]).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !key.isEmpty else { continue }

            let lowerKey = key.lowercased()
            if setCookieAttributeNames.contains(lowerKey) {
                if lowerKey == "max-age" && (value == "0" || value.hasPrefix("-")) {
                    pendingKey = nil
                    pendingValue = nil
                } else if lowerKey == "expires" && value.contains("1970") {
                    pendingKey = nil
                    pendingValue = nil
                }
                continue
            }

            flushPending()
            if value == "\"\"" || value == "''" {
                value = ""
            }
            if !value.isEmpty {
                pendingKey = key
                pendingValue = value
            }
        }
        flushPending()
        return committed
    }

    static func mergeQrCredentialCookies(
        cookies: [String: String],
        refreshToken: String,
        bodyCookie: String = ""
    ) -> [String: String] {
        var merged = PlatformCookieUtils.mergeCookies([:], with: cookies)
        if !bodyCookie.isEmpty {
            let fromBody = parseQrBodyCookies(bodyCookie)
            for (k, v) in fromBody where merged[k]?.isEmpty != false {
                merged[k] = v
            }
        }
        let trimmedRefresh = refreshToken.trimmingCharacters(in: .whitespacesAndNewlines)
        if merged["MUSIC_U"]?.isEmpty != false && !trimmedRefresh.isEmpty {
            merged["MUSIC_U"] = trimmedRefresh
        }
        return merged
    }

    func poll(
        session qrSession: NeteaseQrLoginSession,
        onConfirmed: (@MainActor @Sendable () -> Void)? = nil
    ) async throws -> NeteaseQrPollState {
        let (json, refreshToken) = try await executeWeApiPost(
            path: "/weapi/login/qrcode/client/login",
            params: [
                "type": 1,
                "noCheckToken": true,
                "key": qrSession.key,
                "ydDeviceToken": qrSession.ydDeviceToken
            ],
            extraHeaders: [
                "x-loginmethod": "QrCode",
                "x-login-chain-id": qrSession.chainId
            ],
            timeoutInterval: 10
        )
        let parsed = Self.parseQrPollResponse(json)

        if parsed.code != lastPollCode {
            lastPollCode = parsed.code
            await LogStore.shared.log(
                "[platform=netease][stage=poll] code=\(parsed.code) ydDeviceTokenLength=\(qrSession.ydDeviceToken.count)",
                level: .info,
                category: "QrLogin"
            )
        }

        switch parsed.code {
        case 801:
            return .waiting
        case 802:
            return .scanned
        case 800:
            return .expired
        case 803:
            // Snapshot confirmed credentials immediately before any suspension point
            // so reentrancy or verification responses can never wipe MUSIC_U
            let preVerifyCookies = Self.mergeQrCredentialCookies(
                cookies: cookies,
                refreshToken: refreshToken,
                bodyCookie: parsed.bodyCookie
            )
            cookies = PlatformCookieUtils.mergeCookies(cookies, with: preVerifyCookies)

            await LogStore.shared.log(
                "[platform=netease][stage=poll] confirmed code=803",
                level: .info,
                category: "QrLogin"
            )
            await onConfirmed?()

            let csrf = cookies["__csrf"] ?? ""
            var verifyParams: [String: Any] = ["noCheckToken": true]
            if !csrf.isEmpty {
                verifyParams["csrf_token"] = csrf
            }
            do {
                _ = try await executeWeApiPost(
                    path: "/weapi/w/nuser/account/get",
                    params: verifyParams,
                    queryCsrf: csrf,
                    timeoutInterval: 10
                )
            } catch {
                await LogStore.shared.log(
                    "[platform=netease][stage=verify] \(PlatformQrDiagnostics.technicalSummary(for: error))",
                    level: .warning,
                    category: "QrLogin"
                )
            }

            let preserved = PlatformCookieUtils.mergeCookies(preVerifyCookies, with: cookies)
            let merged = NeteaseAccountAPI.mergeRequestCookies(persisted: preserved, runtime: [:])
            guard let musicU = merged["MUSIC_U"], !musicU.isEmpty else {
                await LogStore.shared.log(
                    "[platform=netease][stage=verify] missing MUSIC_U",
                    level: .warning,
                    category: "QrLogin"
                )
                return .failed("网易云扫码：凭据获取阶段未返回 MUSIC_U，请刷新重试")
            }
            return .success(cookieHeader: PlatformCookieUtils.formatCookieHeader(merged))
        default:
            await LogStore.shared.log(
                "[platform=netease][stage=poll] unknown code=\(parsed.code)",
                level: .warning,
                category: "QrLogin"
            )
            return .waiting
        }
    }

    private func executeWeApiPost(
        path: String,
        params: [String: Any],
        extraHeaders: [String: String] = [:],
        queryCsrf: String = "",
        timeoutInterval: TimeInterval = 15
    ) async throws -> ([String: Any], String) {
        var comps = URLComponents(string: "https://music.163.com" + path)
        if !queryCsrf.isEmpty {
            comps?.queryItems = [URLQueryItem(name: "csrf_token", value: queryCsrf)]
        }
        guard let url = comps?.url else {
            throw PlatformAccountError.invalidURL
        }

        let encrypted = try NeteaseCrypto.weApiEncrypt(payload: params)
        let formString = query(encrypted)

        var request = URLRequest(url: url, timeoutInterval: timeoutInterval)
        request.httpMethod = "POST"
        request.httpBody = Data(formString.utf8)
        request.setValue("application/x-www-form-urlencoded; charset=utf-8", forHTTPHeaderField: "Content-Type")
        request.setValue("*/*", forHTTPHeaderField: "Accept")
        request.setValue("zh-CN,zh-Hans;q=0.9", forHTTPHeaderField: "Accept-Language")
        request.setValue("no-cache", forHTTPHeaderField: "Cache-Control")
        request.setValue("no-cache", forHTTPHeaderField: "Pragma")
        request.setValue(Self.origin, forHTTPHeaderField: "Referer")
        request.setValue("https://music.163.com", forHTTPHeaderField: "Origin")
        request.setValue(Self.desktopUA, forHTTPHeaderField: "User-Agent")
        request.setValue("web", forHTTPHeaderField: "x-os")
        request.setValue("undefined", forHTTPHeaderField: "x-channelsource")
        request.setValue("1", forHTTPHeaderField: "nm-gcore-status")
        for (k, v) in extraHeaders {
            request.setValue(v, forHTTPHeaderField: k)
        }
        let cookieHeader = PlatformCookieUtils.formatCookieHeader(cookies)
        if !cookieHeader.isEmpty {
            request.setValue(cookieHeader, forHTTPHeaderField: "Cookie")
        }

        let (data, response) = try await session.data(for: request)
        if let redirectUpdates = redirectDelegate?.drainCookieUpdates() {
            for name in redirectUpdates.removed {
                cookies.removeValue(forKey: name)
            }
            if !redirectUpdates.set.isEmpty {
                cookies = PlatformCookieUtils.mergeCookies(cookies, with: redirectUpdates.set)
            }
        }
        guard let http = response as? HTTPURLResponse else {
            throw PlatformAccountError.emptyResponse("网易云音乐")
        }
        let updates = PlatformCookieUtils.captureSetCookieUpdates(from: http, url: url)
        for name in updates.removed {
            cookies.removeValue(forKey: name)
        }
        cookies = PlatformCookieUtils.mergeCookies(cookies, with: updates.set)
        let refreshToken = http.value(forHTTPHeaderField: "x-refresh-token") ?? ""

        guard (200...299).contains(http.statusCode) else {
            throw PlatformAccountError.httpStatus(http.statusCode, "")
        }
        guard !data.isEmpty else {
            throw PlatformAccountError.emptyResponse("网易云音乐")
        }
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw PlatformAccountError.invalidJSON("网易云音乐")
        }
        return (json, refreshToken)
    }
}

// MARK: - Netease Authenticated Account API

enum NeteaseAccountAPI {
    private static let desktopUA =
        "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) " +
        "AppleWebKit/537.36 (KHTML, like Gecko) " +
        "Chrome/149.0.0.0 Safari/537.36 Edg/149.0.0.0"

    private static let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false
        config.httpCookieAcceptPolicy = .never
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        return URLSession(configuration: config)
    }()

    static func hasLogin(cookieHeader: String) -> Bool {
        let parsed = PlatformCookieUtils.parseCookieHeader(cookieHeader)
        return !(parsed["MUSIC_U"] ?? "").isEmpty
    }

    static func mergeRequestCookies(persisted: [String: String], runtime: [String: String]) -> [String: String] {
        var merged = PlatformCookieUtils.mergeCookies(persisted, with: runtime)
        if merged["os"] == nil { merged["os"] = "pc" }
        if merged["appver"] == nil { merged["appver"] = "8.10.35" }
        return merged
    }

    static func fetchProfile(cookieHeader: String) async throws -> PlatformProfile {
        let cookies = try await ensureSessionCookies(from: cookieHeader)
        let json = try await postWeApi(path: "/weapi/w/nuser/account/get", params: [:], cookies: cookies)
        try checkCode(json, scene: "获取账号资料")
        guard let profile = json["profile"] as? [String: Any] else {
            throw PlatformAccountError.notLoggedIn("网易云音乐")
        }
        let userId = PlatformCookieUtils.readInt64(profile, keys: ["userId"]) ?? 0
        guard userId > 0 else {
            throw PlatformAccountError.notLoggedIn("网易云音乐")
        }
        let nickname = PlatformCookieUtils.readString(profile, keys: ["nickname"])
        let avatar = PlatformCookieUtils.readString(profile, keys: ["avatarUrl"])
        guard !nickname.isEmpty || !avatar.isEmpty else {
            throw PlatformAccountError.apiError(platform: "网易云音乐", code: -1, message: "未能解析到网易云账号资料")
        }
        return PlatformProfile(
            userId: String(userId),
            nickname: nickname,
            avatarURL: avatar
        )
    }

    static func fetchAllUserPlaylists(userId: Int64, cookieHeader: String) async throws -> [RemotePlaylistSummary] {
        let cookies = try await ensureSessionCookies(from: cookieHeader)
        var all: [RemotePlaylistSummary] = []
        var seen = Set<String>()
        var offset = 0
        let limit = 30

        for _ in 0..<200 {
            let json = try await postWeApi(
                path: "/weapi/user/playlist",
                params: [
                    "uid": String(userId),
                    "offset": String(offset),
                    "limit": String(limit),
                    "includeVideo": "true"
                ],
                cookies: cookies
            )
            try checkCode(json, scene: "获取歌单列表")
            let rows = json["playlist"] as? [[String: Any]] ?? []
            let more = (json["more"] as? Bool) ?? false

            for (idx, row) in rows.enumerated() {
                if let summary = parsePlaylist(row, isFirstOverall: offset == 0 && idx == 0) {
                    if seen.insert(summary.playlistId).inserted {
                        all.append(summary)
                    }
                }
            }
            if rows.isEmpty || !more {
                break
            }
            offset += rows.count
        }
        return all
    }

    static func fetchPlaylistTrackIds(playlistId: Int64, cookieHeader: String) async throws -> (trackIds: [Int64], totalCount: Int) {
        let cookies = try await ensureSessionCookies(from: cookieHeader)
        let json = try await postPlainApi(
            path: "/api/v6/playlist/detail",
            params: [
                "id": String(playlistId),
                "n": "100000",
                "s": "8"
            ],
            cookies: cookies
        )
        try checkCode(json, scene: "获取歌单详情")
        guard let playlist = json["playlist"] as? [String: Any] else {
            throw PlatformAccountError.invalidJSON("网易云音乐")
        }
        let trackCount = PlatformCookieUtils.readInt(playlist, keys: ["trackCount"]) ?? 0
        var ids: [Int64] = []
        if let trackIdRows = playlist["trackIds"] as? [[String: Any]], !trackIdRows.isEmpty {
            ids = trackIdRows.compactMap { PlatformCookieUtils.readInt64($0, keys: ["id"]) }.filter { $0 > 0 }
        } else if let trackRows = playlist["tracks"] as? [[String: Any]] {
            ids = trackRows.compactMap { PlatformCookieUtils.readInt64($0, keys: ["id"]) }.filter { $0 > 0 }
        }
        return (ids, max(trackCount, ids.count))
    }

    static func fetchSongsPage(
        trackIds: [Int64],
        offset: Int,
        pageSize: Int = 200,
        cookieHeader: String
    ) async throws -> RemoteSongsPage {
        guard offset < trackIds.count else {
            return RemoteSongsPage(songs: [], rawCount: 0, totalCount: trackIds.count, hasMore: false)
        }
        let end = min(offset + pageSize, trackIds.count)
        let slice = Array(trackIds[offset..<end])
        let cookies = try await ensureSessionCookies(from: cookieHeader)
        let detailParam = "[" + slice.map { "{\"id\":\($0)}" }.joined(separator: ",") + "]"
        let idsParam = "[" + slice.map(String.init).joined(separator: ",") + "]"

        let json = try await postWeApi(
            path: "/weapi/v3/song/detail",
            params: ["c": detailParam, "ids": idsParam],
            cookies: cookies
        )
        try checkCode(json, scene: "获取歌曲详情")
        let rows = json["songs"] as? [[String: Any]] ?? []
        let songs = rows.compactMap(parseSong)
        return RemoteSongsPage(
            songs: songs,
            rawCount: rows.count,
            totalCount: nil,
            hasMore: end < trackIds.count
        )
    }

    static func fetchDailyRecommendedSongs(cookieHeader: String) async throws -> [Song] {
        let cookies = try await ensureSessionCookies(from: cookieHeader)
        let json = try await postWeApi(
            path: "/weapi/v3/discovery/recommend/songs",
            params: ["afresh": "false"],
            cookies: cookies
        )
        try checkCode(json, scene: "获取每日推荐歌曲")
        let data = json["data"] as? [String: Any] ?? [:]
        let rows = data["dailySongs"] as? [[String: Any]] ?? (json["recommend"] as? [[String: Any]] ?? [])
        return rows.compactMap(parseSong)
    }

    static func fetchDailyRecommendedPlaylists(cookieHeader: String) async throws -> [RemotePlaylistSummary] {
        let cookies = try await ensureSessionCookies(from: cookieHeader)
        let json = try await postWeApi(
            path: "/weapi/v1/discovery/recommend/resource",
            params: [:],
            cookies: cookies
        )
        try checkCode(json, scene: "获取每日推荐歌单")
        let rows = json["recommend"] as? [[String: Any]] ?? []
        return rows.compactMap { parsePlaylist($0, isFirstOverall: false) }
    }

    static func fetchPersonalFmSongs(cookieHeader: String) async throws -> [Song] {
        let cookies = try await ensureSessionCookies(from: cookieHeader)
        let json = try await postWeApi(
            path: "/weapi/v1/radio/get",
            params: [:],
            cookies: cookies
        )
        try checkCode(json, scene: "获取私人 FM")
        let rows = json["data"] as? [[String: Any]] ?? []
        return rows.compactMap(parseSong)
    }

    // MARK: - Parsers (internal for unit tests)

    static func parsePlaylist(_ row: [String: Any], isFirstOverall: Bool = false) -> RemotePlaylistSummary? {
        guard let id = PlatformCookieUtils.readInt64(row, keys: ["id"]), id > 0 else { return nil }
        let name = PlatformCookieUtils.readString(row, keys: ["name"])
        guard !name.isEmpty else { return nil }
        let coverRaw = PlatformCookieUtils.readString(row, keys: ["coverImgUrl", "picUrl"])
        let trackCount = PlatformCookieUtils.readInt(row, keys: ["trackCount"]) ?? 0
        let subscribed = (row["subscribed"] as? Bool) ?? false
        let specialType = PlatformCookieUtils.readInt(row, keys: ["specialType"]) ?? 0

        let kind: RemotePlaylistKind
        if !subscribed && (specialType == 5 || (isFirstOverall && name.contains("喜欢的音乐"))) {
            kind = .liked
        } else if subscribed {
            kind = .collected
        } else {
            kind = .created
        }

        return RemotePlaylistSummary(
            platform: .netease,
            playlistId: String(id),
            secondaryId: nil,
            name: name,
            coverURL: PlatformCookieUtils.normalizeImageURL(coverRaw),
            songCount: trackCount,
            kind: kind
        )
    }

    static func parseSong(_ row: [String: Any]) -> Song? {
        guard let id = PlatformCookieUtils.readInt64(row, keys: ["id"]), id > 0 else { return nil }
        let title = PlatformCookieUtils.readString(row, keys: ["name"])
        guard !title.isEmpty else { return nil }

        let arRows = (row["ar"] as? [[String: Any]]) ?? (row["artists"] as? [[String: Any]]) ?? []
        let artist = arRows
            .map { PlatformCookieUtils.readString($0, keys: ["name"]) }
            .filter { !$0.isEmpty }
            .joined(separator: "、")

        let al = (row["al"] as? [String: Any]) ?? (row["album"] as? [String: Any]) ?? [:]
        let album = PlatformCookieUtils.readString(al, keys: ["name"])
        let albumId = PlatformCookieUtils.readString(al, keys: ["id"])
        var picUrl = PlatformCookieUtils.readString(al, keys: ["picUrl"])
        if !picUrl.isEmpty && !picUrl.contains("?") {
            picUrl += "?param=300y300"
        }

        let dtMs = PlatformCookieUtils.readInt64(row, keys: ["dt", "duration"]) ?? 0
        let duration: TimeInterval? = dtMs > 0 ? TimeInterval(dtMs) / 1000.0 : nil

        return Song(
            platform: .netease,
            platformId: String(id),
            title: title,
            artist: artist.isEmpty ? "未知歌手" : artist,
            album: album.isEmpty ? nil : album,
            coverURL: PlatformCookieUtils.normalizeImageURL(picUrl),
            duration: duration,
            raw: [
                "id": String(id),
                "name": title,
                "albumId": albumId
            ]
        )
    }

    // MARK: - Private Networking

    private static func ensureSessionCookies(from cookieHeader: String) async throws -> [String: String] {
        var cookies = mergeRequestCookies(
            persisted: PlatformCookieUtils.parseCookieHeader(cookieHeader),
            runtime: [:]
        )
        guard let musicU = cookies["MUSIC_U"], !musicU.isEmpty else {
            throw PlatformAccountError.invalidCredential("网易云凭据缺少 MUSIC_U，请扫码登录或粘贴完整 Cookie")
        }
        // Preheat __csrf if missing (mirrors NeteaseClient.ensureWeapiSessionIfNeeded)
        if (cookies["__csrf"] ?? "").isEmpty, let url = URL(string: "https://music.163.com/") {
            var req = URLRequest(url: url, timeoutInterval: 10)
            req.httpMethod = "GET"
            req.setValue(desktopUA, forHTTPHeaderField: "User-Agent")
            req.setValue(PlatformCookieUtils.formatCookieHeader(cookies), forHTTPHeaderField: "Cookie")
            if let (_, resp) = try? await session.data(for: req),
               let http = resp as? HTTPURLResponse {
                let fresh = PlatformCookieUtils.captureSetCookies(from: http, url: url)
                cookies = PlatformCookieUtils.mergeCookies(cookies, with: fresh)
            }
        }
        return cookies
    }

    private static func postWeApi(
        path: String,
        params: [String: Any],
        cookies: [String: String]
    ) async throws -> [String: Any] {
        var payload = params
        let csrf = cookies["__csrf"] ?? ""
        if !csrf.isEmpty {
            payload["csrf_token"] = csrf
        }
        var comps = URLComponents(string: "https://music.163.com" + path)
        if !csrf.isEmpty {
            comps?.queryItems = [URLQueryItem(name: "csrf_token", value: csrf)]
        }
        guard let url = comps?.url else { throw PlatformAccountError.invalidURL }
        let encrypted = try NeteaseCrypto.weApiEncrypt(payload: payload)
        return try await executeFormPost(url: url, form: encrypted, cookies: cookies)
    }

    private static func postPlainApi(
        path: String,
        params: [String: String],
        cookies: [String: String]
    ) async throws -> [String: Any] {
        guard let url = URL(string: "https://music.163.com" + path) else {
            throw PlatformAccountError.invalidURL
        }
        return try await executeFormPost(url: url, form: params, cookies: cookies)
    }

    private static func executeFormPost(
        url: URL,
        form: [String: String],
        cookies: [String: String]
    ) async throws -> [String: Any] {
        var request = URLRequest(url: url, timeoutInterval: 15)
        request.httpMethod = "POST"
        request.httpBody = Data(query(form).utf8)
        request.setValue("application/x-www-form-urlencoded; charset=utf-8", forHTTPHeaderField: "Content-Type")
        request.setValue("https://music.163.com/", forHTTPHeaderField: "Referer")
        request.setValue("https://music.163.com", forHTTPHeaderField: "Origin")
        request.setValue(desktopUA, forHTTPHeaderField: "User-Agent")
        request.setValue(PlatformCookieUtils.formatCookieHeader(cookies), forHTTPHeaderField: "Cookie")

        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw PlatformAccountError.emptyResponse("网易云音乐")
        }
        guard (200...299).contains(http.statusCode) else {
            throw PlatformAccountError.httpStatus(http.statusCode, "")
        }
        guard !data.isEmpty else {
            throw PlatformAccountError.emptyResponse("网易云音乐")
        }
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw PlatformAccountError.invalidJSON("网易云音乐")
        }
        return json
    }

    private static func checkCode(_ json: [String: Any], scene: String) throws {
        let code = PlatformCookieUtils.readInt(json, keys: ["code"]) ?? -1
        if code == 200 { return }
        if code == 301 || code == 302 {
            throw PlatformAccountError.notLoggedIn("网易云音乐")
        }
        let msg = PlatformCookieUtils.readString(json, keys: ["message", "msg"])
        throw PlatformAccountError.apiError(
            platform: "网易云音乐",
            code: code,
            message: msg.isEmpty ? "\(scene)失败" : msg
        )
    }
}
