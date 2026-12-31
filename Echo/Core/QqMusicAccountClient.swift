import Foundation

// MARK: - QQ Music Auth Bundle

struct QqMusicAuthBundle: Codable, Sendable, Equatable {
    static let loginTypeQQ = 1
    static let loginTypeWeChat = 2

    let musicId: Int64
    let musicKey: String
    let loginType: Int
    let nickname: String
    let avatarUrl: String
    let cookies: [String: String]
    let savedAt: Int64

    var isLoggedIn: Bool {
        musicId > 0 && !musicKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    func toJSONString() -> String? {
        guard let data = try? JSONEncoder().encode(self) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    static func parseNumericUin(_ raw: String) -> Int64 {
        var cleaned = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if cleaned.hasPrefix("o") || cleaned.hasPrefix("O") {
            cleaned.removeFirst()
        }
        guard !cleaned.isEmpty,
              cleaned.allSatisfy({ $0.isASCII && $0.isNumber }),
              let value = Int64(cleaned),
              value > 0 else {
            return 0
        }
        return value
    }

    /// Parses either a stored JSON bundle or a manually pasted cookie header string.
    static func decode(from rawCredential: String) throws -> QqMusicAuthBundle {
        let trimmed = rawCredential.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw PlatformAccountError.invalidCredential("QQ音乐凭据为空，请先登录")
        }
        if trimmed.hasPrefix("{"), let data = trimmed.data(using: .utf8) {
            if let bundle = try? JSONDecoder().decode(QqMusicAuthBundle.self, from: data) {
                guard bundle.isLoggedIn else {
                    throw PlatformAccountError.invalidCredential("QQ音乐凭据缺少有效 musicId 或 musicKey，请重新登录")
                }
                return bundle
            }
            if let rawObj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                var jsonCookies: [String: String] = [:]
                for (k, v) in rawObj {
                    if let s = v as? String, !s.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        jsonCookies[k] = s.trimmingCharacters(in: .whitespacesAndNewlines)
                    } else if let n = v as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID() {
                        jsonCookies[k] = n.stringValue
                    }
                }
                let uinKeys = ["qqmusic_uin", "uin", "p_uin", "wxuin", "musicid"]
                var musicId: Int64 = 0
                for key in uinKeys {
                    if let raw = jsonCookies[key] {
                        let parsed = parseNumericUin(raw)
                        if parsed > 0 {
                            musicId = parsed
                            break
                        }
                    }
                }
                let musicKey = (jsonCookies["qqmusic_key"] ?? jsonCookies["qm_keyst"] ?? jsonCookies["musickey"] ?? "")
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                let loginType = Int(jsonCookies["tmeLoginType"] ?? "") ?? (jsonCookies["wxuin"] != nil ? loginTypeWeChat : loginTypeQQ)
                guard musicId > 0, !musicKey.isEmpty else {
                    throw PlatformAccountError.invalidCredential("无法解析 QQ音乐 JSON 凭据：缺少有效 uin/musicid 或 qqmusic_key/qm_keyst/musickey")
                }
                return QqMusicAuthBundle(
                    musicId: musicId,
                    musicKey: musicKey,
                    loginType: loginType,
                    nickname: "",
                    avatarUrl: "",
                    cookies: jsonCookies,
                    savedAt: Int64(Date().timeIntervalSince1970 * 1000)
                )
            }
        }

        // Fallback: manually pasted Cookie header
        let cookies = PlatformCookieUtils.parseCookieHeader(trimmed)
        let uinKeys = ["qqmusic_uin", "uin", "p_uin", "wxuin", "musicid"]
        var musicId: Int64 = 0
        for key in uinKeys {
            if let raw = cookies[key] {
                let parsed = parseNumericUin(raw)
                if parsed > 0 {
                    musicId = parsed
                    break
                }
            }
        }
        let musicKey = (cookies["qqmusic_key"] ?? cookies["qm_keyst"] ?? cookies["musickey"] ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let loginType = Int(cookies["tmeLoginType"] ?? "") ?? (cookies["wxuin"] != nil ? loginTypeWeChat : loginTypeQQ)

        guard musicId > 0, !musicKey.isEmpty else {
            throw PlatformAccountError.invalidCredential("无法解析 QQ音乐凭据：缺少 qqmusic_uin/uin/wxuin/musicid 或 qqmusic_key/qm_keyst/musickey")
        }
        return QqMusicAuthBundle(
            musicId: musicId,
            musicKey: musicKey,
            loginType: loginType,
            nickname: "",
            avatarUrl: "",
            cookies: cookies,
            savedAt: Int64(Date().timeIntervalSince1970 * 1000)
        )
    }
}

// MARK: - QQ Music QR Login Models

enum QqMusicLoginChannel: String, CaseIterable, Identifiable, Sendable {
    case qq
    case wechat

    var id: String { rawValue }
    var displayName: String {
        switch self {
        case .qq: return "QQ 扫码"
        case .wechat: return "微信扫码"
        }
    }
}

struct QqPtuiCallbackResult: Sendable, Equatable {
    let code: Int
    let redirectUrl: String
    let message: String
    let nickname: String
}

struct QqWxPollResult: Sendable, Equatable {
    let errCode: Int
    let wxCode: String
}

enum QqMusicQrSession: Sendable {
    case qq(imageData: Data)
    case wechat(uuid: String, qrContent: String)
}

enum QqMusicQrPollState: Sendable, Equatable {
    case waiting
    case scanned
    case expired
    case failed(String)
    case success(QqMusicAuthBundle)
}

// MARK: - QQ Music QR Login Client (mirrors QqMusicQrLoginClient.kt)

actor QqMusicQrLoginClient {
    private static let qqAppId = "716027609"
    private static let qqDaid = "383"
    private static let qq3rdAid = "100497308"
    private static let wxAppId = "wx48db31d50e334801"
    private static let referer = "https://y.qq.com/"
    private static let origin = "https://y.qq.com"
    private static let webUA =
        "Mozilla/5.0 (Windows NT 10.0; Win64; x64) " +
        "AppleWebKit/537.36 (KHTML, like Gecko) " +
        "Chrome/124.0.0.0 Safari/537.36"
    private static let qqRedirectURI = "https://y.qq.com/portal/wx_redirect.html?login_type=1&surl=https://y.qq.com/"
    private static let wxRedirectURI = "https://y.qq.com/portal/wx_redirect.html?login_type=2&surl=https://y.qq.com/"

    private var cookies: [String: String] = [:]
    private var currentQrsig: String?
    private var currentWxUuid: String?
    private var currentWxLastErrCode: Int?

    private let session: URLSession
    private let redirectDelegate: PlatformRedirectCookieDelegate
    private let noRedirectSession: URLSession
    private let noRedirectDelegate: PlatformNoRedirectDelegate

    init() {
        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false
        config.httpCookieAcceptPolicy = .never
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.waitsForConnectivity = false
        let redirectDelegate = PlatformRedirectCookieDelegate()
        let noRedirectDelegate = PlatformNoRedirectDelegate()
        self.redirectDelegate = redirectDelegate
        self.noRedirectDelegate = noRedirectDelegate
        self.session = URLSession(configuration: config, delegate: redirectDelegate, delegateQueue: nil)
        self.noRedirectSession = URLSession(configuration: config, delegate: noRedirectDelegate, delegateQueue: nil)
    }

    func reset() {
        cookies.removeAll()
        redirectDelegate.reset()
        currentQrsig = nil
        currentWxUuid = nil
        currentWxLastErrCode = nil
    }

    func createSession(channel: QqMusicLoginChannel) async throws -> QqMusicQrSession {
        reset()
        switch channel {
        case .qq:
            return try await createQqSession()
        case .wechat:
            return try await createWxSession()
        }
    }

    func poll(
        channel: QqMusicLoginChannel,
        timeoutInterval: TimeInterval? = nil,
        onConfirmed: (@MainActor @Sendable () -> Void)? = nil
    ) async throws -> QqMusicQrPollState {
        switch channel {
        case .qq:
            return try await pollQq(timeoutInterval: timeoutInterval, onConfirmed: onConfirmed)
        case .wechat:
            return try await pollWx(timeoutInterval: timeoutInterval, onConfirmed: onConfirmed)
        }
    }

    // MARK: - QQ ptqr Chain

    private func createQqSession() async throws -> QqMusicQrSession {
        let randomT = Double.random(in: 0..<1)
        let urlStr = "https://ssl.ptlogin2.qq.com/ptqrshow?appid=\(Self.qqAppId)&e=2&l=M&s=3&d=72&v=4&t=\(randomT)&daid=\(Self.qqDaid)&pt_3rd_aid=\(Self.qq3rdAid)"
        guard let url = URL(string: urlStr) else { throw PlatformAccountError.invalidURL }

        var req = URLRequest(url: url, timeoutInterval: 15)
        req.setValue(Self.webUA, forHTTPHeaderField: "User-Agent")
        req.setValue("https://xui.ptlogin2.qq.com/", forHTTPHeaderField: "Referer")

        let (data, resp) = try await session.data(for: req)
        guard let http = resp as? HTTPURLResponse else {
            throw PlatformAccountError.emptyResponse("QQ音乐")
        }
        guard (200...299).contains(http.statusCode) else {
            throw PlatformAccountError.httpStatus(http.statusCode, "获取 QQ 二维码失败")
        }
        let fresh = PlatformCookieUtils.captureSetCookies(from: http, url: url)
        guard let qrsig = fresh["qrsig"], !qrsig.isEmpty else {
            throw PlatformAccountError.apiError(platform: "QQ音乐", code: -1, message: "获取 QQ 二维码失败：缺少 qrsig")
        }
        guard !data.isEmpty else {
            throw PlatformAccountError.emptyResponse("QQ音乐")
        }
        cookies = PlatformCookieUtils.mergeCookies(cookies, with: fresh)
        currentQrsig = qrsig
        return .qq(imageData: data)
    }

    private func pollQq(
        timeoutInterval: TimeInterval? = nil,
        onConfirmed: (@MainActor @Sendable () -> Void)? = nil
    ) async throws -> QqMusicQrPollState {
        guard let qrsig = currentQrsig, !qrsig.isEmpty else {
            return .failed("QQ 扫码会话未初始化")
        }
        let token = Self.hash33(qrsig)
        let now = Int64(Date().timeIntervalSince1970 * 1000)
        var comps = URLComponents(string: "https://ssl.ptlogin2.qq.com/ptqrlogin")
        comps?.percentEncodedQueryItems = [
            URLQueryItem(name: "u1", value: encoded("https://graph.qq.com/oauth2.0/login_jump")),
            URLQueryItem(name: "ptqrtoken", value: String(token)),
            URLQueryItem(name: "ptredirect", value: "0"),
            URLQueryItem(name: "h", value: "1"),
            URLQueryItem(name: "t", value: "1"),
            URLQueryItem(name: "g", value: "1"),
            URLQueryItem(name: "from_ui", value: "1"),
            URLQueryItem(name: "ptlang", value: "2052"),
            URLQueryItem(name: "action", value: "0-0-\(now)"),
            URLQueryItem(name: "js_ver", value: "20102616"),
            URLQueryItem(name: "js_type", value: "1"),
            URLQueryItem(name: "login_sig", value: ""),
            URLQueryItem(name: "pt_uistyle", value: "40"),
            URLQueryItem(name: "aid", value: Self.qqAppId),
            URLQueryItem(name: "daid", value: Self.qqDaid),
            URLQueryItem(name: "pt_3rd_aid", value: Self.qq3rdAid)
        ]
        guard let url = comps?.url else { throw PlatformAccountError.invalidURL }

        let timeout = timeoutInterval.map { max(1, min(10, $0)) } ?? 10
        var req = URLRequest(url: url, timeoutInterval: timeout)
        req.setValue(Self.webUA, forHTTPHeaderField: "User-Agent")
        req.setValue("https://xui.ptlogin2.qq.com/", forHTTPHeaderField: "Referer")
        req.setValue("qrsig=\(qrsig)", forHTTPHeaderField: "Cookie")

        let (data, resp) = try await session.data(for: req)
        let redirectUpdates = redirectDelegate.drainCookieUpdates()
        for name in redirectUpdates.removed {
            cookies.removeValue(forKey: name)
        }
        if !redirectUpdates.set.isEmpty {
            cookies = PlatformCookieUtils.mergeCookies(cookies, with: redirectUpdates.set)
        }
        guard let http = resp as? HTTPURLResponse else {
            throw PlatformAccountError.emptyResponse("QQ音乐")
        }
        let fresh = PlatformCookieUtils.captureSetCookies(from: http, url: url)
        cookies = PlatformCookieUtils.mergeCookies(cookies, with: fresh)
        guard (200...299).contains(http.statusCode) else {
            throw PlatformAccountError.httpStatus(http.statusCode, "轮询 QQ 扫码状态失败")
        }

        let body = String(decoding: data, as: UTF8.self)
        guard let parsed = Self.parsePtuiCallback(body) else {
            throw PlatformAccountError.invalidJSON("QQ音乐")
        }

        switch parsed.code {
        case 66: return .waiting
        case 67: return .scanned
        case 65: return .expired
        case 68: return .failed(parsed.message.isEmpty ? "已取消 QQ 登录" : parsed.message)
        case 0:
            guard !parsed.redirectUrl.isEmpty else {
                return .failed("QQ音乐扫码：确认阶段缺少跳转地址")
            }
            await LogStore.shared.log(
                "[platform=qq][channel=qq][stage=poll] confirmed code=0",
                level: .info,
                category: "QrLogin"
            )
            await onConfirmed?()
            return await completeQqLogin(checkSigUrl: parsed.redirectUrl, nickname: parsed.nickname)
        default:
            await LogStore.shared.log(
                "[platform=qq][channel=qq][stage=poll] unknown code=\(parsed.code)",
                level: .warning,
                category: "QrLogin"
            )
            return .waiting
        }
    }

    private func completeQqLogin(checkSigUrl: String, nickname: String) async -> QqMusicQrPollState {
        guard let sigURL = URL(string: checkSigUrl) else {
            return .failed("QQ音乐扫码：check_sig 阶段跳转地址无效")
        }
        var sigReq = URLRequest(url: sigURL, timeoutInterval: 15)
        sigReq.setValue(Self.webUA, forHTTPHeaderField: "User-Agent")
        sigReq.setValue(PlatformCookieUtils.formatCookieHeader(cookies), forHTTPHeaderField: "Cookie")

        do {
            let (_, sigResp) = try await noRedirectSession.data(for: sigReq)
            if let http = sigResp as? HTTPURLResponse {
                await LogStore.shared.log(
                    "[platform=qq][channel=qq][stage=check_sig] status=\(http.statusCode)",
                    level: .info,
                    category: "QrLogin"
                )
                let fresh = PlatformCookieUtils.captureSetCookies(from: http, url: sigURL)
                cookies = PlatformCookieUtils.mergeCookies(cookies, with: fresh)
            }
        } catch {
            await LogStore.shared.log(
                "[platform=qq][channel=qq][stage=check_sig] \(PlatformQrDiagnostics.technicalSummary(for: error))",
                level: .warning,
                category: "QrLogin"
            )
            return .failed("QQ音乐扫码：check_sig 阶段网络失败，请刷新二维码重试")
        }

        let pSkey = (cookies["p_skey"] ?? "").isEmpty ? (cookies["skey"] ?? "") : (cookies["p_skey"] ?? "")
        guard !pSkey.isEmpty else {
            await LogStore.shared.log(
                "[platform=qq][channel=qq][stage=check_sig] missing p_skey/skey",
                level: .warning,
                category: "QrLogin"
            )
            return .failed("QQ音乐扫码：check_sig 阶段未返回 p_skey/skey，请刷新重试")
        }
        let gtk = Self.computeGtk(pSkey)

        guard let authURL = URL(string: "https://graph.qq.com/oauth2.0/authorize") else {
            return .failed("QQ音乐扫码：OAuth 授权地址无效")
        }
        let authForm: [String: String] = [
            "response_type": "code",
            "client_id": Self.qq3rdAid,
            "redirect_uri": Self.qqRedirectURI,
            "scope": "all",
            "state": "state",
            "switch": "",
            "from_ptlogin": "1",
            "src": "1",
            "update_auth": "1",
            "openapi": "1010_1030",
            "g_tk": String(gtk),
            "auth_time": String(Int64(Date().timeIntervalSince1970 * 1000)),
            "ui": UUID().uuidString
        ]
        var authReq = URLRequest(url: authURL, timeoutInterval: 15)
        authReq.httpMethod = "POST"
        authReq.httpBody = Data(query(authForm).utf8)
        authReq.setValue("application/x-www-form-urlencoded; charset=utf-8", forHTTPHeaderField: "Content-Type")
        authReq.setValue(Self.webUA, forHTTPHeaderField: "User-Agent")
        authReq.setValue(
            "https://graph.qq.com/oauth2.0/show?which=Login&display=pc&response_type=code&client_id=\(Self.qq3rdAid)&redirect_uri=\(encoded(Self.qqRedirectURI))",
            forHTTPHeaderField: "Referer"
        )
        authReq.setValue("https://graph.qq.com", forHTTPHeaderField: "Origin")
        authReq.setValue(PlatformCookieUtils.formatCookieHeader(cookies), forHTTPHeaderField: "Cookie")

        let oauthCode: String
        do {
            let (_, authResp) = try await noRedirectSession.data(for: authReq)
            guard let authHttp = authResp as? HTTPURLResponse else {
                return .failed("QQ音乐扫码：OAuth 授权阶段无响应，请刷新重试")
            }
            await LogStore.shared.log(
                "[platform=qq][channel=qq][stage=oauth] status=\(authHttp.statusCode)",
                level: .info,
                category: "QrLogin"
            )
            let freshAuth = PlatformCookieUtils.captureSetCookies(from: authHttp, url: authURL)
            cookies = PlatformCookieUtils.mergeCookies(cookies, with: freshAuth)

            let location = authHttp.value(forHTTPHeaderField: "Location")
            guard let extracted = Self.extractOAuthCode(location) else {
                await LogStore.shared.log(
                    "[platform=qq][channel=qq][stage=oauth] missing code status=\(authHttp.statusCode)",
                    level: .warning,
                    category: "QrLogin"
                )
                return .failed("QQ音乐扫码：OAuth 授权阶段未返回 code (HTTP \(authHttp.statusCode))，请刷新重试")
            }
            oauthCode = extracted
        } catch {
            await LogStore.shared.log(
                "[platform=qq][channel=qq][stage=oauth] \(PlatformQrDiagnostics.technicalSummary(for: error))",
                level: .warning,
                category: "QrLogin"
            )
            return .failed("QQ音乐扫码：OAuth 授权阶段网络失败，请刷新重试")
        }

        let payload = Self.buildQqLoginPayload(oauthCode: oauthCode)
        do {
            let bundle = try await exchangeMusicuLogin(
                payload: payload,
                loginType: QqMusicAuthBundle.loginTypeQQ,
                fallbackNickname: nickname
            )
            return .success(bundle)
        } catch {
            await LogStore.shared.log(
                "[platform=qq][channel=qq][stage=musicu] \(PlatformQrDiagnostics.technicalSummary(for: error))",
                level: .warning,
                category: "QrLogin"
            )
            return .failed("QQ音乐扫码：换取凭据阶段失败（\(error.localizedDescription)）")
        }
    }

    // MARK: - WeChat QR Chain

    private func createWxSession() async throws -> QqMusicQrSession {
        var comps = URLComponents(string: "https://open.weixin.qq.com/connect/qrconnect")
        comps?.percentEncodedQueryItems = [
            URLQueryItem(name: "appid", value: encoded(Self.wxAppId)),
            URLQueryItem(name: "scope", value: "snsapi_login"),
            URLQueryItem(name: "redirect_uri", value: encoded(Self.wxRedirectURI)),
            URLQueryItem(name: "state", value: "state")
        ]
        guard let url = comps?.url else { throw PlatformAccountError.invalidURL }

        var req = URLRequest(url: url, timeoutInterval: 15)
        req.setValue(Self.webUA, forHTTPHeaderField: "User-Agent")
        req.setValue(Self.referer, forHTTPHeaderField: "Referer")

        let (data, resp) = try await session.data(for: req)
        guard let http = resp as? HTTPURLResponse else {
            throw PlatformAccountError.emptyResponse("QQ音乐")
        }
        guard (200...299).contains(http.statusCode) else {
            throw PlatformAccountError.httpStatus(http.statusCode, "获取微信二维码失败")
        }
        let html = String(decoding: data, as: UTF8.self)
        guard let uuid = Self.extractWxUuid(html) else {
            throw PlatformAccountError.apiError(platform: "QQ音乐", code: -1, message: "获取微信二维码失败：未解析到 uuid")
        }
        currentWxUuid = uuid
        currentWxLastErrCode = nil
        return .wechat(uuid: uuid, qrContent: "https://open.weixin.qq.com/connect/confirm?uuid=\(uuid)")
    }

    private func pollWx(
        timeoutInterval: TimeInterval? = nil,
        onConfirmed: (@MainActor @Sendable () -> Void)? = nil
    ) async throws -> QqMusicQrPollState {
        guard let uuid = currentWxUuid, !uuid.isEmpty else {
            return .failed("微信扫码会话未初始化")
        }
        var comps = URLComponents(string: "https://lp.open.weixin.qq.com/connect/l/qrconnect")
        var queryItems: [URLQueryItem] = [URLQueryItem(name: "uuid", value: uuid)]
        if let lastCode = currentWxLastErrCode {
            queryItems.append(URLQueryItem(name: "last", value: String(lastCode)))
        }
        queryItems.append(URLQueryItem(name: "_", value: String(Int64(Date().timeIntervalSince1970 * 1000))))
        comps?.queryItems = queryItems
        guard let url = comps?.url else { throw PlatformAccountError.invalidURL }

        let timeout = timeoutInterval.map { max(1, min(35, $0)) } ?? 35
        var req = URLRequest(url: url, timeoutInterval: timeout)
        req.setValue(Self.webUA, forHTTPHeaderField: "User-Agent")
        req.setValue("https://open.weixin.qq.com/", forHTTPHeaderField: "Referer")

        let (data, resp) = try await session.data(for: req)
        let redirectUpdates = redirectDelegate.drainCookieUpdates()
        for name in redirectUpdates.removed {
            cookies.removeValue(forKey: name)
        }
        if !redirectUpdates.set.isEmpty {
            cookies = PlatformCookieUtils.mergeCookies(cookies, with: redirectUpdates.set)
        }
        guard let http = resp as? HTTPURLResponse else {
            throw PlatformAccountError.emptyResponse("QQ音乐")
        }
        let fresh = PlatformCookieUtils.captureSetCookies(from: http, url: url)
        if !fresh.isEmpty {
            cookies = PlatformCookieUtils.mergeCookies(cookies, with: fresh)
        }
        guard (200...299).contains(http.statusCode) else {
            throw PlatformAccountError.httpStatus(http.statusCode, "轮询微信扫码状态失败")
        }
        let body = String(decoding: data, as: UTF8.self)
        guard let parsed = Self.parseWxPoll(body) else {
            throw PlatformAccountError.invalidJSON("QQ音乐")
        }

        switch parsed.errCode {
        case 408: return .waiting
        case 404:
            currentWxLastErrCode = 404
            return .scanned
        case 403: return .failed("已取消微信登录")
        case 402: return .expired
        case 405:
            guard !parsed.wxCode.isEmpty else {
                return .failed("QQ音乐扫码：微信确认阶段缺少 code")
            }
            await LogStore.shared.log(
                "[platform=qq][channel=wechat][stage=poll] confirmed errCode=405",
                level: .info,
                category: "QrLogin"
            )
            await onConfirmed?()
            let payload = Self.buildWxLoginPayload(wxCode: parsed.wxCode)
            do {
                let bundle = try await exchangeMusicuLogin(
                    payload: payload,
                    loginType: QqMusicAuthBundle.loginTypeWeChat,
                    fallbackNickname: ""
                )
                return .success(bundle)
            } catch {
                await LogStore.shared.log(
                    "[platform=qq][channel=wechat][stage=musicu] \(PlatformQrDiagnostics.technicalSummary(for: error))",
                    level: .warning,
                    category: "QrLogin"
                )
                return .failed("QQ音乐扫码：微信换取凭据阶段失败（\(error.localizedDescription)）")
            }
        default:
            await LogStore.shared.log(
                "[platform=qq][channel=wechat][stage=poll] unknown errCode=\(parsed.errCode)",
                level: .warning,
                category: "QrLogin"
            )
            return .waiting
        }
    }

    private func exchangeMusicuLogin(
        payload: String,
        loginType: Int,
        fallbackNickname: String
    ) async throws -> QqMusicAuthBundle {
        guard let url = URL(string: "https://u.y.qq.com/cgi-bin/musicu.fcg") else {
            throw PlatformAccountError.invalidURL
        }
        var req = URLRequest(url: url, timeoutInterval: 15)
        req.httpMethod = "POST"
        req.httpBody = Data(payload.utf8)
        req.setValue("application/json; charset=utf-8", forHTTPHeaderField: "Content-Type")
        req.setValue(Self.webUA, forHTTPHeaderField: "User-Agent")
        req.setValue(Self.referer, forHTTPHeaderField: "Referer")
        req.setValue(Self.origin, forHTTPHeaderField: "Origin")
        let cookieHeader = PlatformCookieUtils.formatCookieHeader(cookies)
        if !cookieHeader.isEmpty {
            req.setValue(cookieHeader, forHTTPHeaderField: "Cookie")
        }

        let (data, resp) = try await session.data(for: req)
        let redirectUpdates = redirectDelegate.drainCookieUpdates()
        for name in redirectUpdates.removed {
            cookies.removeValue(forKey: name)
        }
        if !redirectUpdates.set.isEmpty {
            cookies = PlatformCookieUtils.mergeCookies(cookies, with: redirectUpdates.set)
        }
        guard let http = resp as? HTTPURLResponse else {
            throw PlatformAccountError.emptyResponse("QQ音乐")
        }
        let fresh = PlatformCookieUtils.captureSetCookies(from: http, url: url)
        cookies = PlatformCookieUtils.mergeCookies(cookies, with: fresh)
        guard (200...299).contains(http.statusCode) else {
            throw PlatformAccountError.httpStatus(http.statusCode, "QQ音乐换取凭据失败")
        }

        let body = String(decoding: data, as: UTF8.self)
        return try Self.parseMusicuLoginResponse(
            json: body,
            loginType: loginType,
            fallbackNickname: fallbackNickname,
            cookies: cookies
        )
    }

    // MARK: - Pure Functions (Unit Tested)

    static func hash33(_ qrsig: String) -> Int {
        var e: Int32 = 0
        for scalar in qrsig.unicodeScalars {
            e = e &+ (e << 5) &+ Int32(truncatingIfNeeded: scalar.value)
        }
        return Int(e & 0x7fffffff)
    }

    static func computeGtk(_ skey: String) -> Int {
        var hash: Int32 = 5381
        for scalar in skey.unicodeScalars {
            hash = hash &+ (hash << 5) &+ Int32(truncatingIfNeeded: scalar.value)
        }
        return Int(hash & 0x7fffffff)
    }

    static func buildQqLoginPayload(oauthCode: String) -> String {
        let comm: [String: Any] = ["g_tk": 5381, "platform": "yqq", "ct": 24, "cv": 0]
        let param: [String: Any] = ["code": oauthCode]
        let req: [String: Any] = [
            "module": "QQConnectLogin.LoginServer",
            "method": "QQLogin",
            "param": param
        ]
        let obj: [String: Any] = [
            "comm": comm,
            "req": req
        ]
        let data = (try? JSONSerialization.data(withJSONObject: obj, options: [.sortedKeys])) ?? Data()
        return String(decoding: data, as: UTF8.self)
    }

    static func buildWxLoginPayload(wxCode: String) -> String {
        let comm: [String: Any] = ["g_tk": 5381, "platform": "yqq", "ct": 24, "cv": 0, "tmeAppID": "qqmusic"]
        let param: [String: Any] = [
            "strAppid": wxAppId,
            "code": wxCode,
            "loginMode": 2
        ]
        let req: [String: Any] = [
            "module": "music.login.LoginServer",
            "method": "Login",
            "param": param
        ]
        let obj: [String: Any] = [
            "comm": comm,
            "req": req
        ]
        let data = (try? JSONSerialization.data(withJSONObject: obj, options: [.sortedKeys])) ?? Data()
        return String(decoding: data, as: UTF8.self)
    }

    static func parsePtuiCallback(_ body: String) -> QqPtuiCallbackResult? {
        guard let range = body.range(of: "ptuiCB(") else { return nil }
        let slice = String(body[range.lowerBound...])
        let nsRange = NSRange(slice.startIndex..., in: slice)
        let extractArgs: (String) -> [String] = { pattern in
            guard let regex = try? NSRegularExpression(pattern: pattern) else { return [] }
            return regex.matches(in: slice, range: nsRange).compactMap { match -> String? in
                guard let r = Range(match.range(at: 1), in: slice) else { return nil }
                return String(slice[r])
            }
        }
        var args = extractArgs(#"'((?:\\.|[^'\\])*)'"#)
        if args.count < 5 {
            args = extractArgs(#""((?:\\.|[^"\\])*)""#)
        }
        guard args.count >= 5, let code = Int(args[0]) else { return nil }
        return QqPtuiCallbackResult(
            code: code,
            redirectUrl: args[2].trimmingCharacters(in: .whitespacesAndNewlines),
            message: args[4].trimmingCharacters(in: .whitespacesAndNewlines),
            nickname: args.count > 5 ? args[5].trimmingCharacters(in: .whitespacesAndNewlines) : ""
        )
    }

    static func parseWxPoll(_ body: String) -> QqWxPollResult? {
        guard let codeRegex = try? NSRegularExpression(pattern: #"wx_errcode\s*=\s*(\d+)"#),
              let codeMatch = codeRegex.firstMatch(in: body, range: NSRange(body.startIndex..., in: body)),
              let codeRange = Range(codeMatch.range(at: 1), in: body),
              let errCode = Int(body[codeRange]) else {
            return nil
        }
        var wxCode = ""
        if let wxRegex = try? NSRegularExpression(pattern: #"wx_code\s*=\s*['"]([^'"]*)['"]"#),
           let wxMatch = wxRegex.firstMatch(in: body, range: NSRange(body.startIndex..., in: body)),
           let wxRange = Range(wxMatch.range(at: 1), in: body) {
            wxCode = String(body[wxRange]).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return QqWxPollResult(errCode: errCode, wxCode: wxCode)
    }

    static func extractWxUuid(_ html: String) -> String? {
        let patterns = [#"/connect/qrcode/([A-Za-z0-9_-]+)"#, #"uuid=([A-Za-z0-9_-]+)"#]
        for pattern in patterns {
            if let regex = try? NSRegularExpression(pattern: pattern),
               let match = regex.firstMatch(in: html, range: NSRange(html.startIndex..., in: html)),
               let r = Range(match.range(at: 1), in: html) {
                let value = String(html[r])
                if !value.isEmpty { return value }
            }
        }
        return nil
    }

    static func extractOAuthCode(_ locationHeader: String?) -> String? {
        guard let raw = locationHeader?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
            return nil
        }
        if let comps = URLComponents(string: raw),
           let code = comps.queryItems?.first(where: { $0.name == "code" })?.value,
           !code.isEmpty {
            return code
        }
        if let regex = try? NSRegularExpression(pattern: #"[?&]code=([^&#]+)"#),
           let match = regex.firstMatch(in: raw, range: NSRange(raw.startIndex..., in: raw)),
           let r = Range(match.range(at: 1), in: raw) {
            return String(raw[r])
        }
        return nil
    }

    static func parseMusicuLoginResponse(
        json: String,
        loginType: Int,
        fallbackNickname: String = "",
        cookies: [String: String] = [:],
        savedAt: Int64 = Int64(Date().timeIntervalSince1970 * 1000)
    ) throws -> QqMusicAuthBundle {
        guard let rawData = json.data(using: .utf8),
              let root = try? JSONSerialization.jsonObject(with: rawData) as? [String: Any] else {
            throw PlatformAccountError.invalidJSON("QQ音乐")
        }
        let rootCode = PlatformCookieUtils.readInt(root, keys: ["code"]) ?? -1
        guard rootCode == 0 else {
            throw PlatformAccountError.apiError(platform: "QQ音乐", code: rootCode, message: "QQ音乐登录接口返回错误")
        }
        guard let req = root["req"] as? [String: Any] else {
            throw PlatformAccountError.invalidJSON("QQ音乐")
        }
        let reqCode = PlatformCookieUtils.readInt(req, keys: ["code"]) ?? -1
        guard reqCode == 0 else {
            let msg = PlatformCookieUtils.readString(req, keys: ["msg", "message"])
            throw PlatformAccountError.apiError(platform: "QQ音乐", code: reqCode, message: msg.isEmpty ? "换取凭据失败" : msg)
        }
        guard let data = req["data"] as? [String: Any] else {
            throw PlatformAccountError.invalidJSON("QQ音乐")
        }

        var musicId: Int64 = 0
        for key in ["musicid", "uin", "qqmusic_uin", "str_musicid", "wxuin"] {
            let candidate = PlatformCookieUtils.readString(data, keys: [key])
            let parsed = QqMusicAuthBundle.parseNumericUin(candidate)
            if parsed > 0 {
                musicId = parsed
                break
            }
        }
        if musicId <= 0 {
            for key in ["qqmusic_uin", "musicid", "wxuin", "uin", "p_uin"] {
                if let candidate = cookies[key] {
                    let parsed = QqMusicAuthBundle.parseNumericUin(candidate)
                    if parsed > 0 {
                        musicId = parsed
                        break
                    }
                }
            }
        }
        var musicKey = PlatformCookieUtils.readString(data, keys: ["musickey", "key", "qqmusic_key", "qm_keyst"])
        if musicKey.isEmpty {
            musicKey = (cookies["qqmusic_key"] ?? cookies["qm_keyst"] ?? cookies["musickey"] ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
        }
        guard musicId > 0, !musicKey.isEmpty else {
            throw PlatformAccountError.invalidCredential("QQ音乐登录响应缺少有效 musicid 或 musickey")
        }

        let (nick, avatar) = QqMusicAccountAPI.extractProfileFields(from: data)
        return QqMusicAuthBundle(
            musicId: musicId,
            musicKey: musicKey,
            loginType: loginType,
            nickname: nick.isEmpty ? fallbackNickname : nick,
            avatarUrl: avatar,
            cookies: cookies,
            savedAt: savedAt
        )
    }
}

// MARK: - QQ Music Authenticated Account API (mirrors QqMusicUserApi.kt)

enum QqMusicAccountAPI {
    private static let endpoint = "https://u.y.qq.com/cgi-bin/musicu.fcg"
    private static let webUA =
        "Mozilla/5.0 (Windows NT 10.0; Win64; x64) " +
        "AppleWebKit/537.36 (KHTML, like Gecko) " +
        "Chrome/124.0.0.0 Safari/537.36"

    private static let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false
        config.httpCookieAcceptPolicy = .never
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        return URLSession(configuration: config)
    }()

    static func fetchProfile(credential: String) async throws -> PlatformProfile {
        let bundle = try QqMusicAuthBundle.decode(from: credential)
        let data = try await executeMusicu(
            bundle: bundle,
            module: "music.UserInfo.userInfoServer",
            method: "GetLoginUserInfo",
            param: [:],
            scene: "获取账号资料"
        )
        let (nick, avatar) = extractProfileFields(from: data)
        let resolvedNick = nick.isEmpty ? bundle.nickname : nick
        let resolvedAvatar = avatar.isEmpty ? bundle.avatarUrl : avatar
        guard !resolvedNick.isEmpty || !resolvedAvatar.isEmpty else {
            throw PlatformAccountError.apiError(platform: "QQ音乐", code: -1, message: "未能解析到 QQ音乐账号资料")
        }
        return PlatformProfile(
            userId: String(bundle.musicId),
            nickname: resolvedNick,
            avatarURL: resolvedAvatar
        )
    }

    struct QqPlaylistsResult: Sendable {
        let playlists: [RemotePlaylistSummary]
        let partialError: String?
    }

    static func fetchAllPlaylists(credential: String) async throws -> [RemotePlaylistSummary] {
        try await fetchAllPlaylistsWithWarning(credential: credential).playlists
    }

    static func fetchAllPlaylistsWithWarning(credential: String) async throws -> QqPlaylistsResult {
        let bundle = try QqMusicAuthBundle.decode(from: credential)
        var created: [RemotePlaylistSummary] = []
        var createdError: Error?
        do {
            let data = try await executeMusicu(
                bundle: bundle,
                module: "music.musicasset.PlaylistBaseRead",
                method: "GetPlaylistByUin",
                param: ["uin": String(bundle.musicId)],
                scene: "获取我的歌单"
            )
            created = try parsePlaylists(data: data, defaultKind: .created)
        } catch {
            createdError = error
        }

        var favorite: [RemotePlaylistSummary] = []
        var favoriteError: Error?
        do {
            var offset = 0
            let pageSize = 50
            var seen = Set<String>()
            for _ in 0..<100 {
                let data = try await executeMusicu(
                    bundle: bundle,
                    module: "music.musicasset.PlaylistFavRead",
                    method: "GetPlaylistFavInfo",
                    param: [
                        "uin": String(bundle.musicId),
                        "offset": offset,
                        "size": pageSize
                    ],
                    scene: "获取收藏歌单"
                )
                let (page, rawCount) = try parsePlaylistsPage(data: data, defaultKind: .collected)
                var added = 0
                for item in page where seen.insert(item.playlistId).inserted {
                    favorite.append(item)
                    added += 1
                }
                if rawCount == 0 || rawCount < pageSize { break }
                if added == 0 {
                    throw PlatformAccountError.incompletePagination(
                        loaded: favorite.count,
                        total: favorite.count + rawCount,
                        reason: "QQ音乐收藏歌单分页返回重复数据"
                    )
                }
                offset += rawCount
            }
        } catch {
            favoriteError = error
        }

        if created.isEmpty && favorite.isEmpty {
            if let err = createdError ?? favoriteError {
                throw err
            }
        }
        var warning: String?
        if let createdError {
            warning = "自建歌单加载失败：\(createdError.localizedDescription)"
        } else if let favoriteError {
            warning = "收藏歌单加载失败：\(favoriteError.localizedDescription)"
        }
        return QqPlaylistsResult(playlists: created + favorite, partialError: warning)
    }

    static func fetchPlaylistSongsPage(
        playlist: RemotePlaylistSummary,
        offset: Int,
        pageSize: Int = 200,
        credential: String
    ) async throws -> RemoteSongsPage {
        let bundle = try QqMusicAuthBundle.decode(from: credential)
        let disstid = Int64(playlist.playlistId) ?? 0
        let dirid = Int64(playlist.secondaryId ?? "0") ?? 0
        let data = try await executeMusicu(
            bundle: bundle,
            module: "music.srfDissInfo.DissInfo",
            method: "CgiGetDiss",
            param: [
                "disstid": disstid,
                "dirid": dirid,
                "tag": 1,
                "song_begin": offset,
                "song_num": pageSize,
                "userinfo": 1,
                "orderlist": 1,
                "onlysonglist": 0
            ],
            scene: "获取歌单歌曲"
        )
        return try parseSongsPage(data: data, fallbackTotal: playlist.songCount)
    }

    // MARK: - Parsers

    static func extractProfileFields(from data: [String: Any]) -> (nickname: String, avatar: String) {
        let nickKeys = ["nick", "nickname", "nickName", "nick_name", "userNick", "name", "userName"]
        let avatarKeys = [
            "headUrl", "headurl", "headPic", "headpic", "headPicUrl", "headimgurl",
            "avatar", "avatarUrl", "avatarurl", "figureurl_qq_2", "figureurl_qq_1", "logo", "pic"
        ]

        var nickname = ""
        var avatar = ""

        func inspect(_ node: [String: Any], depth: Int) {
            guard depth <= 4, (nickname.isEmpty || avatar.isEmpty) else { return }
            // Prioritize known profile container keys first (especially `info` for GetLoginUserInfo)
            let priorityKeys = ["info", "user_info", "userinfo", "userInfo", "baseInfo", "creator"]
            for key in priorityKeys {
                if let child = node[key] as? [String: Any] {
                    inspect(child, depth: depth + 1)
                }
            }
            if nickname.isEmpty {
                nickname = PlatformCookieUtils.readString(node, keys: nickKeys)
            }
            if avatar.isEmpty {
                var raw = PlatformCookieUtils.readString(node, keys: avatarKeys)
                if raw.isEmpty {
                    for objKey in ["avatar", "head", "headimg"] {
                        if let obj = node[objKey] as? [String: Any] {
                            raw = PlatformCookieUtils.readString(obj, keys: ["url", "pic", "picUrl", "headUrl"])
                            if !raw.isEmpty { break }
                        }
                    }
                }
                if !raw.isEmpty {
                    avatar = PlatformCookieUtils.normalizeImageURL(raw)?.absoluteString ?? raw
                }
            }
            guard nickname.isEmpty || avatar.isEmpty else { return }
            for (key, value) in node where !priorityKeys.contains(key) {
                if let child = value as? [String: Any] {
                    inspect(child, depth: depth + 1)
                }
            }
        }

        inspect(data, depth: 0)
        return (nickname, avatar)
    }

    static func parsePlaylists(data: [String: Any], defaultKind: RemotePlaylistKind) throws -> [RemotePlaylistSummary] {
        try parsePlaylistsPage(data: data, defaultKind: defaultKind).items
    }

    static func parsePlaylistsPage(
        data: [String: Any],
        defaultKind: RemotePlaylistKind
    ) throws -> (items: [RemotePlaylistSummary], rawCount: Int) {
        guard let array = findPlaylistArray(in: data) else {
            // If server explicitly reports 0 total playlists without an array (common for empty favorites), return empty.
            if let total = PlatformCookieUtils.readInt(data, keys: ["total", "total_num", "totalNum", "sum", "count"]),
               total == 0 {
                return ([], 0)
            }
            logResponseShape(scene: defaultKind == .collected ? "收藏歌单解析失败" : "歌单列表解析失败", payload: data)
            throw PlatformAccountError.invalidJSON("QQ音乐")
        }
        var out: [RemotePlaylistSummary] = []
        for item in array {
            var candidates: [[String: Any]] = [item]
            for key in playlistMetadataKeys {
                if let nested = item[key] as? [String: Any] {
                    candidates.append(nested)
                }
            }
            let id: Int64 = candidates.compactMap { PlatformCookieUtils.readInt64($0, keys: ["tid", "disstid", "id", "dissid"]) }.first(where: { $0 > 0 }) ?? 0
            let dirId: Int64 = candidates.compactMap { PlatformCookieUtils.readInt64($0, keys: ["dirid", "dir_id"]) }.first(where: { $0 >= 0 }) ?? 0
            let name = candidates.map { PlatformCookieUtils.readString($0, keys: ["name", "title", "diss_name", "dissname", "dirName", "dir_name"]) }.first(where: { !$0.isEmpty }) ?? ""
            guard (id > 0 || dirId > 0), !name.isEmpty else { continue }

            var coverRaw = ""
            for node in candidates {
                for key in playlistCoverKeys {
                    if let val = node[key] as? String {
                        let trimmed = val.trimmingCharacters(in: .whitespacesAndNewlines)
                        if !trimmed.isEmpty && trimmed.lowercased() != "null" {
                            coverRaw = trimmed
                            break
                        }
                    } else if let coverObj = node[key] as? [String: Any] {
                        let urlStr = PlatformCookieUtils.readString(coverObj, keys: ["url", "picurl", "picUrl", "default_url"])
                        if !urlStr.isEmpty {
                            coverRaw = urlStr
                            break
                        }
                    }
                }
                if !coverRaw.isEmpty { break }
            }

            // Key-first across metadata nodes (mirrors Android QqMusicUserApi):
            // prefer song-specific fields over generic totals, skip negative values, preserve explicit 0.
            var count = 0
            countSearch: for key in playlistCountKeys {
                for node in candidates {
                    if let parsed = PlatformCookieUtils.readInt(node, keys: [key]), parsed >= 0 {
                        count = parsed
                        break countSearch
                    }
                }
            }

            let kind: RemotePlaylistKind
            if defaultKind == .created && (dirId == 201 || name == "我喜欢" || name == "我喜欢的音乐") {
                kind = .liked
            } else {
                kind = defaultKind
            }

            out.append(RemotePlaylistSummary(
                platform: .qq,
                playlistId: String(id > 0 ? id : dirId),
                secondaryId: String(dirId),
                name: name,
                coverURL: PlatformCookieUtils.normalizeImageURL(coverRaw),
                songCount: count,
                kind: kind
            ))
        }
        if out.isEmpty && !array.isEmpty {
            logResponseShape(scene: defaultKind == .collected ? "收藏歌单条目全无效" : "歌单条目全无效", payload: data)
            throw PlatformAccountError.invalidJSON("QQ音乐")
        }
        return (out, array.count)
    }

    /// Mirrors Android qqSongTitle: only append standalone version labels, not promo subtitles.
    static func qqSongTitle(_ title: String, subtitle: String?) -> String {
        guard var label = subtitle?.trimmingCharacters(in: .whitespacesAndNewlines), !label.isEmpty else {
            return title
        }
        if label.hasPrefix("(") && label.hasSuffix(")") && label.count > 2 {
            label = String(label.dropFirst().dropLast()).trimmingCharacters(in: .whitespacesAndNewlines)
        } else if label.hasPrefix("（") && label.hasSuffix("）") && label.count > 2 {
            label = String(label.dropFirst().dropLast()).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        let labelPattern = "^(?:Live(?: ?版)?|现场版?|演唱会(?:现场)?版?)$"
        let endingPattern = "(?:^|[\\s–—-])Live(?: ?版)?$|现场版?$|演唱会(?:现场)?版?$|[)）】\\]]$"
        guard label.range(of: labelPattern, options: [.regularExpression, .caseInsensitive]) != nil,
              title.range(of: label, options: .caseInsensitive) == nil,
              title.range(of: endingPattern, options: [.regularExpression, .caseInsensitive]) == nil else {
            return title
        }
        return "\(title) (\(label))"
    }

    private static let playlistMetadataKeys = [
        "info", "base", "baseInfo", "base_info", "playlist", "playlistInfo",
        "playlist_info", "dissInfo", "diss_info", "extra", "songInfo", "song_info",
        "dirInfo", "dir_info", "songlist", "songList", "data"
    ]

    private static let playlistCoverKeys = [
        "picurl", "picUrl", "pic_url", "logo", "cover", "coverUrl", "cover_url",
        "pic", "imgurl", "imgUrl", "diss_cover", "dir_picurl", "dirPicUrl", "dir_pic_url"
    ]

    private static let playlistCountKeys = [
        "song_cnt", "songnum", "songNum", "song_num", "song_count", "songCount",
        "songCnt", "total_song_num", "trackCount", "track_count", "total", "count", "num"
    ]

    private static func cleanHtmlText(_ text: String) -> String {
        text.replacingOccurrences(of: "&nbsp;", with: " ")
            .replacingOccurrences(of: "&amp;", with: "&")
            .replacingOccurrences(of: "&#39;", with: "'")
            .replacingOccurrences(of: "&quot;", with: "\"")
            .replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func parseSongsPage(data: [String: Any], fallbackTotal: Int?) throws -> RemoteSongsPage {
        func extractDictArray(_ value: Any?) -> [[String: Any]]? {
            guard let list = value as? [Any] else { return nil }
            let dicts = list.compactMap { $0 as? [String: Any] }
            guard !dicts.isEmpty || list.isEmpty else { return nil }
            return dicts
        }

        let cdlistDict = data["cdlist"] as? [String: Any]
            ?? (data["cdlist"] as? [Any])?.first as? [String: Any]
        let array = extractDictArray(data["songlist"])
            ?? extractDictArray(cdlistDict?["songlist"])
            ?? extractDictArray(data["list"])
        guard let array else {
            logResponseShape(scene: "歌单歌曲解析失败", payload: data)
            throw PlatformAccountError.invalidJSON("QQ音乐")
        }
        let outerTotal = PlatformCookieUtils.readInt(data, keys: ["total_song_num", "songnum", "song_num", "total"])
        let dirinfoTotal = PlatformCookieUtils.readInt((data["dirinfo"] as? [String: Any]) ?? [:], keys: ["songnum", "song_num", "total_song_num"])
        let cdlistTotal = PlatformCookieUtils.readInt(cdlistDict ?? [:], keys: ["total_song_num", "songnum", "song_num"])
        let serverTotal = [outerTotal, dirinfoTotal, cdlistTotal].compactMap { $0 }.first(where: { $0 > 0 })
        let total = (serverTotal ?? 0) > 0 ? serverTotal : ((fallbackTotal ?? 0) > 0 ? fallbackTotal : nil)

        var songs: [Song] = []
        for item in array {
            let mid = PlatformCookieUtils.readString(item, keys: ["mid", "songmid"])
            let baseTitle = cleanHtmlText(PlatformCookieUtils.readString(item, keys: ["title", "name", "songname"]))
            guard !mid.isEmpty, !baseTitle.isEmpty else { continue }
            let subtitle = cleanHtmlText(PlatformCookieUtils.readString(item, keys: ["subtitle"]))
            let title = Self.qqSongTitle(baseTitle, subtitle: subtitle)

            let singerRows = (item["singer"] as? [Any])?.compactMap { $0 as? [String: Any] } ?? []
            let artist = singerRows
                .map { cleanHtmlText(PlatformCookieUtils.readString($0, keys: ["name", "title"])) }
                .filter { !$0.isEmpty }
                .joined(separator: "、")
            let firstSingerMid = singerRows
                .map { PlatformCookieUtils.readString($0, keys: ["mid", "singerMid"]) }
                .first(where: { !$0.isEmpty })

            let albumObj = item["album"] as? [String: Any] ?? [:]
            let albumObjMid = PlatformCookieUtils.readString(albumObj, keys: ["mid", "albummid"])
            let albumMid = albumObjMid.isEmpty ? PlatformCookieUtils.readString(item, keys: ["albummid"]) : albumObjMid
            let albumObjName = PlatformCookieUtils.readString(albumObj, keys: ["name", "title"])
            let albumName = cleanHtmlText(
                albumObjName.isEmpty ? PlatformCookieUtils.readString(item, keys: ["albumname"]) : albumObjName
            )
            let interval = PlatformCookieUtils.readInt(item, keys: ["interval"]) ?? 0
            let coverURL: URL? = albumMid.isEmpty ? nil : URL(string: "https://y.qq.com/music/photo_new/T002R800x800M000\(albumMid).jpg")

            // Preserve all scalar fields from the raw item dict (matching SearchClient.parse(.qq))
            // so LX scripts and cross-platform resolver have full metadata.
            var raw: [String: String] = [:]
            for (k, v) in item {
                if let s = v as? String {
                    let trimmed = s.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !trimmed.isEmpty { raw[k] = trimmed }
                } else if let n = v as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID() {
                    raw[k] = n.stringValue
                }
            }
            let numericSongId = PlatformCookieUtils.readString(item, keys: ["id", "songid"])
            if !numericSongId.isEmpty {
                raw["id"] = numericSongId
                raw["songid"] = numericSongId
            }
            raw["mid"] = mid
            raw["songmid"] = mid
            raw["albumId"] = albumMid
            if !albumMid.isEmpty {
                raw["albummid"] = albumMid
            }
            if let fileObj = item["file"] as? [String: Any] {
                let mediaMid = PlatformCookieUtils.readString(fileObj, keys: ["media_mid", "strMediaMid"])
                if !mediaMid.isEmpty {
                    raw["strMediaMid"] = mediaMid
                }
            } else {
                let topMediaMid = PlatformCookieUtils.readString(item, keys: ["strMediaMid", "media_mid"])
                if !topMediaMid.isEmpty {
                    raw["strMediaMid"] = topMediaMid
                }
            }

            songs.append(Song(
                platform: .qq,
                platformId: mid,
                title: title,
                artist: artist,
                album: albumName.isEmpty ? nil : albumName,
                coverURL: coverURL,
                duration: interval > 0 ? TimeInterval(interval) : nil,
                raw: raw,
                artistId: firstSingerMid
            ))
        }
        if songs.isEmpty && !array.isEmpty {
            logResponseShape(scene: "歌单歌曲条目全无效", payload: data)
            throw PlatformAccountError.invalidJSON("QQ音乐")
        }
        return RemoteSongsPage(songs: songs, rawCount: array.count, totalCount: total, hasMore: nil)
    }

    /// Describes the JSON structure (keys and value types only — NEVER values or credentials) for safe diagnostics.
    static func describeResponseShape(_ value: Any, depth: Int = 0) -> String {
        if depth >= 3 { return "..." }
        if let dict = value as? [String: Any] {
            let entries = dict.keys.sorted().prefix(12).map { key -> String in
                let child = dict[key] ?? NSNull()
                return "\(key):\(describeResponseShape(child, depth: depth + 1))"
            }
            let suffix = dict.count > 12 ? ",+\(dict.count - 12)" : ""
            return "{\(entries.joined(separator: ","))\(suffix)}"
        }
        if let arr = value as? [Any] {
            if let first = arr.first {
                return "Array(\(arr.count))[\(describeResponseShape(first, depth: depth + 1))]"
            }
            return "Array(0)"
        }
        if value is NSNull { return "Null" }
        if value is String { return "String" }
        if let num = value as? NSNumber {
            return CFGetTypeID(num) == CFBooleanGetTypeID() ? "Bool" : "Number"
        }
        return "Other"
    }

    private static func logResponseShape(scene: String, payload: Any) {
        let shape = describeResponseShape(payload)
        Task { @MainActor in
            LogStore.shared.log("[QQMusic] \(scene) shape=\(shape)", level: .warning, category: "QQMusic")
        }
    }

    private static func findPlaylistArray(in data: [String: Any], depth: Int = 0) -> [[String: Any]]? {
        if depth > 4 { return nil }
        let directKeys = [
            "v_playlist", "playlist", "list", "disslist", "v_fav_playlist",
            "fav_playlist", "diss_list", "cdlist", "v_diss", "playlists"
        ]
        for key in directKeys {
            if let arr = data[key] as? [Any] {
                let dicts = arr.compactMap { $0 as? [String: Any] }
                if !dicts.isEmpty || arr.isEmpty {
                    return dicts
                }
            }
        }
        // Check common nested container keys first (mirrors Android QqMusicUserApi)
        let nestedKeys = ["mymusic", "mydiss", "data", "info", "fav", "favorite"]
        for key in nestedKeys {
            if let nested = data[key] as? [String: Any],
               let found = findPlaylistArray(in: nested, depth: depth + 1) {
                return found
            }
        }
        // Fallback: inspect any array whose first element looks like a playlist object
        for (_, value) in data {
            if let arr = value as? [Any] {
                let dicts = arr.compactMap { $0 as? [String: Any] }
                if let first = dicts.first,
                   first["tid"] != nil || first["disstid"] != nil || first["dirid"] != nil || first["dissid"] != nil {
                    return dicts
                }
            }
        }
        for (key, value) in data where !nestedKeys.contains(key) {
            if let nested = value as? [String: Any],
               let found = findPlaylistArray(in: nested, depth: depth + 1) {
                return found
            }
        }
        return nil
    }

    // MARK: - Private Networking

    private static func executeMusicu(
        bundle: QqMusicAuthBundle,
        module: String,
        method: String,
        param: [String: Any],
        scene: String
    ) async throws -> [String: Any] {
        guard let url = URL(string: endpoint) else { throw PlatformAccountError.invalidURL }
        let comm: [String: Any] = [
            "g_tk": 5381,
            "platform": "yqq",
            "ct": 24,
            "cv": 4747474,
            "uin": String(bundle.musicId),
            "authst": bundle.musicKey,
            "tmeLoginType": String(bundle.loginType)
        ]
        let reqPayload: [String: Any] = [
            "module": module,
            "method": method,
            "param": param
        ]
        let payload: [String: Any] = [
            "comm": comm,
            "req": reqPayload
        ]
        let bodyData = try JSONSerialization.data(withJSONObject: payload)

        var mergedCookies = bundle.cookies
        mergedCookies["uin"] = "o\(bundle.musicId)"
        mergedCookies["qqmusic_uin"] = String(bundle.musicId)
        mergedCookies["qqmusic_key"] = bundle.musicKey
        mergedCookies["qm_keyst"] = bundle.musicKey
        mergedCookies["tmeLoginType"] = String(bundle.loginType)

        var req = URLRequest(url: url, timeoutInterval: 15)
        req.httpMethod = "POST"
        req.httpBody = bodyData
        req.setValue("application/json; charset=utf-8", forHTTPHeaderField: "Content-Type")
        req.setValue(webUA, forHTTPHeaderField: "User-Agent")
        req.setValue("https://y.qq.com/", forHTTPHeaderField: "Referer")
        req.setValue("https://y.qq.com", forHTTPHeaderField: "Origin")
        req.setValue(PlatformCookieUtils.formatCookieHeader(mergedCookies), forHTTPHeaderField: "Cookie")

        let (data, resp) = try await session.data(for: req)
        guard let http = resp as? HTTPURLResponse else {
            throw PlatformAccountError.emptyResponse("QQ音乐")
        }
        guard (200...299).contains(http.statusCode) else {
            throw PlatformAccountError.httpStatus(http.statusCode, "\(scene)失败")
        }
        guard !data.isEmpty else {
            throw PlatformAccountError.emptyResponse("QQ音乐")
        }
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw PlatformAccountError.invalidJSON("QQ音乐")
        }
        let rootCode = root["code"] == nil ? 0 : (PlatformCookieUtils.readInt(root, keys: ["code"]) ?? -1)
        guard rootCode == 0 else {
            throw PlatformAccountError.apiError(platform: "QQ音乐", code: rootCode, message: "\(scene)失败")
        }
        guard let reqObj = root["req"] as? [String: Any] else {
            logResponseShape(scene: "\(scene)缺少req", payload: root)
            throw PlatformAccountError.invalidJSON("QQ音乐")
        }
        let reqCode = PlatformCookieUtils.readInt(reqObj, keys: ["code"]) ?? -1
        if reqCode != 0 {
            if reqCode == 10006 || reqCode == 1000 || reqCode == 1001 {
                throw PlatformAccountError.notLoggedIn("QQ音乐")
            }
            let msg = PlatformCookieUtils.readString(reqObj, keys: ["msg", "message"])
            throw PlatformAccountError.apiError(platform: "QQ音乐", code: reqCode, message: msg.isEmpty ? "\(scene)失败" : msg)
        }
        guard let reqData = reqObj["data"] as? [String: Any] else {
            logResponseShape(scene: "\(scene)缺少data", payload: reqObj)
            throw PlatformAccountError.invalidJSON("QQ音乐")
        }
        if let dataCode = PlatformCookieUtils.readInt(reqData, keys: ["code"]), dataCode != 0 {
            if dataCode == 10006 || dataCode == 1000 || dataCode == 1001 {
                throw PlatformAccountError.notLoggedIn("QQ音乐")
            }
            let msg = PlatformCookieUtils.readString(reqData, keys: ["msg", "message"])
            throw PlatformAccountError.apiError(platform: "QQ音乐", code: dataCode, message: msg.isEmpty ? "\(scene)失败" : msg)
        }
        return reqData
    }
}
