import Foundation

// MARK: - Kugou Auth Bundle

struct KugouAuthBundle: Codable, Sendable, Equatable {
    let userId: Int64
    let token: String
    let nickname: String
    let avatarUrl: String

    var isLoggedIn: Bool {
        userId > 0 && !token.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    func toJSONString() -> String? {
        guard let data = try? JSONEncoder().encode(self) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    static func decode(from rawCredential: String) throws -> KugouAuthBundle {
        let trimmed = rawCredential.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw PlatformAccountError.invalidCredential("酷狗凭据为空，请先登录")
        }
        if trimmed.hasPrefix("{"), let data = trimmed.data(using: .utf8) {
            if let bundle = try? JSONDecoder().decode(KugouAuthBundle.self, from: data) {
                guard bundle.isLoggedIn else {
                    throw PlatformAccountError.invalidCredential("酷狗凭据缺少有效 userid 或 token，请重新登录")
                }
                return bundle
            }
            if let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                let userId = PlatformCookieUtils.readInt64(obj, keys: ["userId", "userid", "KuGooID", "KugooID"]) ?? 0
                let token = PlatformCookieUtils.readString(obj, keys: ["token", "t"])
                let nickname = PlatformCookieUtils.readString(obj, keys: ["nickname", "nick_name"])
                let avatarUrl = PlatformCookieUtils.readString(obj, keys: ["avatarUrl", "avatar", "pic"])
                guard userId > 0, !token.isEmpty else {
                    throw PlatformAccountError.invalidCredential("无法解析酷狗 JSON 凭据：缺少 userid 或 token")
                }
                return KugouAuthBundle(userId: userId, token: token, nickname: nickname, avatarUrl: avatarUrl)
            }
        }

        let pairs = PlatformCookieUtils.parseCookieHeader(trimmed)
        let uidStr = pairs["userid"] ?? pairs["KuGooID"] ?? pairs["KugooID"] ?? ""
        let userId = Int64(uidStr.filter(\.isNumber)) ?? 0
        let token = (pairs["token"] ?? pairs["t"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard userId > 0, !token.isEmpty else {
            throw PlatformAccountError.invalidCredential("无法解析酷狗凭据：缺少 userid 或 token")
        }
        return KugouAuthBundle(userId: userId, token: token, nickname: "", avatarUrl: "")
    }
}

// MARK: - Kugou Signature (mirrors KugouGateway.kt)

enum KugouSignature: String, Sendable {
    case android = "OIlwieks28dk2k092lksi2UIkp"
    case web = "NVPh5oo715z5DIWAeQlhMDsWXXQV4hwt"
    case register = "1014"

    func sign(params: [String: String], body: String = "") -> String {
        let content: String
        switch self {
        case .register:
            content = params.values.sorted().joined()
        case .web:
            content = params.map { "\($0.key)=\($0.value)" }.sorted().joined() + body
        case .android:
            content = params.keys.sorted().map { "\($0)=\(params[$0] ?? "")" }.joined() + body
        }
        return PlatformCryptoUtils.md5Hex(rawValue + content + rawValue)
    }
}

// MARK: - Kugou Device Identity Storage (non-secret)

struct KugouDevice: Sendable, Equatable {
    let guid: String
    let mac: String
    let mid: String
    var dfid: String
}

enum KugouDeviceStorage {
    private static let guidKey = "echo.kugou.device.guid"
    private static let macKey = "echo.kugou.device.mac"
    private static let midKey = "echo.kugou.device.mid"
    private static let dfidKey = "echo.kugou.device.dfid"

    static func loadOrCreate(defaults: UserDefaults = .standard) -> KugouDevice {
        var guid = defaults.string(forKey: guidKey) ?? ""
        var mac = defaults.string(forKey: macKey) ?? ""
        var mid = defaults.string(forKey: midKey) ?? ""
        let dfid = defaults.string(forKey: dfidKey) ?? ""

        if guid.isEmpty {
            guid = UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
            let prefix = String(guid.prefix(10))
            var parts: [String] = []
            var idx = prefix.startIndex
            while idx < prefix.endIndex {
                let next = prefix.index(idx, offsetBy: 2, limitedBy: prefix.endIndex) ?? prefix.endIndex
                parts.append(String(prefix[idx..<next]))
                idx = next
            }
            mac = "02:" + parts.joined(separator: ":")
            mid = hexToDecimalString(PlatformCryptoUtils.md5Hex(guid + mac))
            defaults.set(guid, forKey: guidKey)
            defaults.set(mac, forKey: macKey)
            defaults.set(mid, forKey: midKey)
        }
        return KugouDevice(guid: guid, mac: mac, mid: mid, dfid: dfid)
    }

    static func setDfid(_ dfid: String, defaults: UserDefaults = .standard) {
        defaults.set(dfid, forKey: dfidKey)
    }

    /// Converts a hex string (e.g. 32-char MD5) to its unsigned base-10 decimal string.
    static func hexToDecimalString(_ hex: String) -> String {
        var digits: [Int] = [0]
        for char in hex {
            guard let nibble = Int(String(char), radix: 16) else { continue }
            var carry = nibble
            for i in 0..<digits.count {
                let val = digits[i] * 16 + carry
                digits[i] = val % 10
                carry = val / 10
            }
            while carry > 0 {
                digits.append(carry % 10)
                carry /= 10
            }
        }
        return digits.reversed().map(String.init).joined()
    }
}

// MARK: - Kugou Gateway Actor

actor KugouGateway {
    static let shared = KugouGateway()

    static let appId = "1005"
    static let srcId = "2919"
    private static let version = "20489"
    private static let publicKeySPKI =
        "MIGfMA0GCSqGSIb3DQEBAQUAA4GNADCBiQKBgQDIAG7QOELSYoIJvTFJhMpe1s/gbjDJX51HBNnEl5HXqTW6lQ7LC8jr9fWZTwusknp+sVGzwd40MwP6U5yDE27M/X1+UR4tvOGOqp94TJtQ1EPnWGWXngpeIW5GxoQGao1rmYWAu6oi1z9XkChrsUdC6DJE5E221wf/4WLFxwAtRQIDAQAB"

    private let session: URLSession
    private let noRedirectDelegate: PlatformNoRedirectDelegate

    init() {
        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false
        config.httpCookieAcceptPolicy = .never
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.waitsForConnectivity = false
        let delegate = PlatformNoRedirectDelegate()
        self.noRedirectDelegate = delegate
        self.session = URLSession(configuration: config, delegate: delegate, delegateQueue: nil)
    }

    func request(
        router: String?,
        path: String,
        params: [String: String],
        account: KugouAuthBundle? = nil,
        body: String = "",
        signature: KugouSignature = .android,
        timeoutInterval: TimeInterval = 20
    ) async throws -> [String: Any] {
        var invalidDfid: String?
        for attempt in 0..<2 {
            var device = KugouDeviceStorage.loadOrCreate()
            if let invalidDfid, invalidDfid == device.dfid {
                KugouDeviceStorage.setDfid("")
                device.dfid = ""
            }
            if device.dfid.isEmpty {
                let registered = try await registerDevice(device)
                KugouDeviceStorage.setDfid(registered)
                device.dfid = registered
            }

            let root = try await execute(
                device: device,
                router: router,
                path: path,
                extra: params,
                account: account,
                body: body,
                signature: signature,
                decrypt: nil,
                timeoutInterval: timeoutInterval
            )
            let code = errorCode(of: root)
            if attempt == 0 && code == 20028 {
                invalidDfid = device.dfid
                continue
            }
            return try Self.checkedData(root)
        }
        throw PlatformAccountError.apiError(platform: "酷狗音乐", code: 20028, message: "酷狗设备注册失败，请重试")
    }

    func fetchUserDetail(account: KugouAuthBundle) async throws -> [String: Any] {
        let now = Int64(Date().timeIntervalSince1970)
        let envelope: [String: Any] = ["token": account.token, "clienttime": now]
        let p = try encryptEnvelopeHex(envelope).uppercased()
        let bodyObj: [String: Any] = [
            "visit_time": now,
            "usertype": 1,
            "p": p,
            "userid": account.userId
        ]
        let bodyData = try JSONSerialization.data(withJSONObject: bodyObj)
        let bodyStr = String(decoding: bodyData, as: UTF8.self)
        return try await request(
            router: "usercenter.kugou.com",
            path: "/v3/get_my_info",
            params: ["plat": "1"],
            account: account,
            body: bodyStr,
            signature: .android
        )
    }

    private func encryptEnvelopeHex(_ envelope: [String: Any]) throws -> String {
        let data = try JSONSerialization.data(withJSONObject: envelope)
        let encrypted = try PlatformCryptoUtils.rsaPKCS1Encrypt(data: data, spkiBase64: Self.publicKeySPKI)
        return encrypted.map { String(format: "%02x", $0) }.joined()
    }

    private func registerDevice(_ device: KugouDevice) async throws -> String {
        let seed = String(UUID().uuidString.prefix(6))
        let digest = PlatformCryptoUtils.md5Hex(seed)
        let aesKey = Data(digest.prefix(16).utf8)
        let aesIv = Data(digest.suffix(16).utf8)

        let envelope: [String: Any] = ["aes": seed, "uid": 0, "token": ""]
        let p = try encryptEnvelopeHex(envelope)

        var profile: [String: Any] = [
            "imei": device.guid,
            "uuid": device.guid,
            "mac": device.mac,
            "brand": "Redmi",
            "device": "marble",
            "manufacturer": "Xiaomi",
            "buildSerial": "unknown",
            "basebandVer": "",
            "imsi": "",
            "batteryLevel": 100,
            "batteryStatus": 3,
            "availableRamSize": 4983533568 as Int64,
            "availableRomSize": 48114719,
            "availableSDSize": 48114717
        ]
        for sensor in ["accelerometer", "gravity", "gyroscope", "light", "magnetic",
                       "orientation", "pressure", "step_counter", "temperature"] {
            profile[sensor] = false
            profile[sensor + "Value"] = ""
        }
        let profileData = try JSONSerialization.data(withJSONObject: profile)
        let encryptedBody = try PlatformCryptoUtils.aesEncrypt(data: profileData, key: aesKey, iv: aesIv, isECB: false)
        let bodyBase64 = encryptedBody.base64EncodedString()

        let root = try await execute(
            device: device,
            router: "userservice.kugou.com",
            path: "/risk/v3/r_register_dev",
            extra: ["part": "1", "platid": "1", "p": p],
            account: nil,
            body: bodyBase64,
            signature: .android,
            decrypt: { raw in
                (try? PlatformCryptoUtils.aesDecrypt(data: raw, key: aesKey, iv: aesIv, isECB: false)) ?? raw
            }
        )
        let data = try Self.checkedData(root)
        let dfid = PlatformCookieUtils.readString(data, keys: ["dfid"])
        guard !dfid.isEmpty, dfid != "-" else {
            throw PlatformAccountError.apiError(platform: "酷狗音乐", code: -1, message: "酷狗注册未返回 dfid")
        }
        return dfid
    }

    private func execute(
        device: KugouDevice,
        router: String?,
        path: String,
        extra: [String: String],
        account: KugouAuthBundle?,
        body: String,
        signature: KugouSignature,
        decrypt: ((Data) -> Data)?,
        timeoutInterval: TimeInterval = 20
    ) async throws -> [String: Any] {
        var params: [String: String] = [
            "dfid": device.dfid.isEmpty ? "-" : device.dfid,
            "uuid": "-",
            "mid": device.mid,
            "appid": Self.appId,
            "clientver": Self.version,
            "clienttime": String(Int64(Date().timeIntervalSince1970))
        ]
        if let account {
            params["userid"] = String(account.userId)
            params["token"] = account.token
        }
        for (k, v) in extra {
            params[k] = v
        }

        let sig = signature.sign(params: params, body: body)
        var comps = URLComponents(string: "https://gateway.kugou.com" + path)
        var queryItems = params.keys.sorted().map {
            URLQueryItem(name: encoded($0), value: encoded(params[$0] ?? ""))
        }
        queryItems.append(URLQueryItem(name: "signature", value: encoded(sig)))
        comps?.percentEncodedQueryItems = queryItems
        guard let url = comps?.url else { throw PlatformAccountError.invalidURL }

        var req = URLRequest(url: url, timeoutInterval: timeoutInterval)
        if let router, !router.isEmpty {
            req.setValue(router, forHTTPHeaderField: "x-router")
        }
        req.setValue("Android15-1070-11083-46-0-DiscoveryDRADProtocol-wifi", forHTTPHeaderField: "User-Agent")
        req.setValue("1", forHTTPHeaderField: "kg-rc")
        req.setValue("1", forHTTPHeaderField: "kg-rec")
        req.setValue("5d816a0", forHTTPHeaderField: "kg-thash")
        req.setValue("B9EDA08A64250DEFFBCADDEE00F8F25F", forHTTPHeaderField: "kg-rf")
        for key in ["dfid", "clienttime", "mid"] {
            if let v = params[key] { req.setValue(v, forHTTPHeaderField: key) }
        }
        if !body.isEmpty {
            req.httpMethod = "POST"
            req.httpBody = Data(body.utf8)
            req.setValue(decrypt == nil ? "application/json" : "application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        } else {
            req.httpMethod = "GET"
        }

        let (data, resp) = try await session.data(for: req)
        guard let http = resp as? HTTPURLResponse else {
            throw PlatformAccountError.emptyResponse("酷狗音乐")
        }
        if http.statusCode == 401 || http.statusCode == 403 {
            throw PlatformAccountError.notLoggedIn("酷狗音乐")
        }
        guard (200...299).contains(http.statusCode) else {
            throw PlatformAccountError.httpStatus(http.statusCode, "酷狗请求失败")
        }
        let plain = decrypt?(data) ?? data
        guard let root = try? JSONSerialization.jsonObject(with: plain) as? [String: Any] else {
            throw PlatformAccountError.invalidJSON("酷狗音乐")
        }
        return root
    }

    private func errorCode(of root: [String: Any]) -> Int {
        PlatformCookieUtils.readInt(root, keys: ["error_code", "errcode", "code"]) ?? 0
    }

    static func checkedData(_ root: [String: Any]) throws -> [String: Any] {
        let code = PlatformCookieUtils.readInt(root, keys: ["error_code", "errcode", "code"]) ?? 0
        let status = PlatformCookieUtils.readInt(root, keys: ["status"]) ?? 1
        if (code != 0 && code != 200) || status != 1 {
            let msg = PlatformCookieUtils.readString(root, keys: ["error_msg", "errmsg", "msg", "message"]).lowercased()
            if code == 20028 {
                throw PlatformAccountError.apiError(platform: "酷狗音乐", code: code, message: "酷狗设备注册失效，请重试")
            }
            if msg.contains("签名") || msg.contains("sign") {
                throw PlatformAccountError.apiError(platform: "酷狗音乐", code: code, message: "酷狗请求签名失败")
            }
            if msg.contains("token") || msg.contains("登录") || msg.contains("过期") {
                throw PlatformAccountError.notLoggedIn("酷狗音乐")
            }
            throw PlatformAccountError.apiError(platform: "酷狗音乐", code: code, message: "酷狗接口或鉴权失败，若登录已过期请重新登录")
        }
        guard let data = root["data"] as? [String: Any] else {
            throw PlatformAccountError.invalidJSON("酷狗音乐")
        }
        return data
    }
}

// MARK: - Kugou QR Login Models & Client

struct KugouQrSession: Sendable, Equatable {
    let key: String
    let qrContent: String
}

enum KugouQrPollState: Sendable, Equatable {
    case waiting
    case scanned
    case expired
    case failed(String)
    case success(KugouAuthBundle)
}

actor KugouQrLoginClient {
    private static let loginRouter = "login-user.kugou.com"
    private static let h5URL = "https://h5.kugou.com/apps/loginQRCode/html/index.html"

    func createSession() async throws -> KugouQrSession {
        let data = try await KugouGateway.shared.request(
            router: Self.loginRouter,
            path: "/v2/qrcode",
            params: [
                "appid": "1001",
                "type": "1",
                "plat": "4",
                "srcappid": KugouGateway.srcId,
                "qrcode_txt": "\(Self.h5URL)?appid=\(KugouGateway.appId)&"
            ],
            signature: .web
        )
        let key = PlatformCookieUtils.readString(data, keys: ["qrcode", "key"])
        guard !key.isEmpty else {
            throw PlatformAccountError.apiError(platform: "酷狗音乐", code: -1, message: "酷狗未返回二维码")
        }
        var comps = URLComponents(string: Self.h5URL)
        comps?.queryItems = [URLQueryItem(name: "qrcode", value: key)]
        guard let content = comps?.url?.absoluteString else {
            throw PlatformAccountError.invalidURL
        }
        return KugouQrSession(key: key, qrContent: content)
    }

    func poll(session: KugouQrSession) async throws -> KugouQrPollState {
        let data = try await KugouGateway.shared.request(
            router: Self.loginRouter,
            path: "/v2/get_userinfo_qrcode",
            params: [
                "plat": "4",
                "srcappid": KugouGateway.srcId,
                "qrcode": session.key,
                "dev": "Android"
            ],
            signature: .web,
            timeoutInterval: 10
        )
        let status = PlatformCookieUtils.readInt(data, keys: ["status"]) ?? -1
        switch status {
        case 0: return .expired
        case 1: return .waiting
        case 2: return .scanned
        case 4:
            let uid = PlatformCookieUtils.readInt64(data, keys: ["userid"]) ?? 0
            let token = PlatformCookieUtils.readString(data, keys: ["token"])
            guard uid > 0, !token.isEmpty else {
                return .failed("酷狗未返回完整登录凭据 (userid/token)")
            }
            let nickname = PlatformCookieUtils.readString(data, keys: ["nickname", "nick_name"])
            let avatarRaw = PlatformCookieUtils.readString(data, keys: ["pic", "avatar", "headimgurl"])
            let avatar = PlatformCookieUtils.normalizeImageURL(avatarRaw.replacingOccurrences(of: "{size}", with: "400"))?.absoluteString ?? ""
            return .success(KugouAuthBundle(userId: uid, token: token, nickname: nickname, avatarUrl: avatar))
        default:
            await LogStore.shared.log(
                "酷狗扫码轮询返回未知状态码 status=\(status)",
                level: .warning,
                category: "QrLogin"
            )
            return .waiting
        }
    }
}

// MARK: - Kugou Authenticated Account API (mirrors KugouUserApi.kt)

enum KugouAccountAPI {
    private static let pageSize = 100

    static func fetchProfile(credential: String) async throws -> PlatformProfile {
        let bundle = try KugouAuthBundle.decode(from: credential)
        var nickname = bundle.nickname
        var avatar = bundle.avatarUrl
        if nickname.isEmpty || avatar.isEmpty {
            let detail = try await KugouGateway.shared.fetchUserDetail(account: bundle)
            if nickname.isEmpty {
                nickname = PlatformCookieUtils.readString(detail, keys: ["nickname", "nick_name", "username"])
            }
            if avatar.isEmpty {
                let raw = PlatformCookieUtils.readString(detail, keys: ["pic", "avatar", "headimgurl", "user_pic"])
                avatar = PlatformCookieUtils.normalizeImageURL(raw.replacingOccurrences(of: "{size}", with: "400"))?.absoluteString ?? ""
            }
        }
        guard !nickname.isEmpty || !avatar.isEmpty else {
            throw PlatformAccountError.apiError(platform: "酷狗音乐", code: -1, message: "未能解析到酷狗账号资料")
        }
        return PlatformProfile(
            userId: String(bundle.userId),
            nickname: nickname,
            avatarURL: avatar
        )
    }

    static func fetchAllPlaylists(credential: String) async throws -> [RemotePlaylistSummary] {
        let bundle = try KugouAuthBundle.decode(from: credential)
        var all: [RemotePlaylistSummary] = []
        var seen = Set<String>()
        var total: Int?

        for page in 1...100 {
            let bodyObj: [String: Any] = [
                "userid": bundle.userId,
                "token": bundle.token,
                "total_ver": 979,
                "type": 2,
                "page": page,
                "pagesize": pageSize
            ]
            let bodyData = try JSONSerialization.data(withJSONObject: bodyObj)
            let data = try await KugouGateway.shared.request(
                router: "cloudlist.service.kugou.com",
                path: "/v7/get_all_list",
                params: ["plat": "1"],
                account: bundle,
                body: String(decoding: bodyData, as: UTF8.self),
                signature: .android
            )
            let reported = PlatformCookieUtils.readInt(data, keys: ["total", "total_count", "totalcount"])
            if let reported, reported > 0 { total = reported }

            let rows: [[String: Any]]
            if let extracted = extractListRows(from: data) {
                rows = extracted
            } else if page == 1 && reported == 0 {
                rows = []
            } else {
                throw PlatformAccountError.invalidJSON("酷狗音乐")
            }
            if rows.isEmpty {
                if let total, all.count < total {
                    throw PlatformAccountError.incompletePagination(loaded: all.count, total: total, reason: "酷狗歌单分页提前返回空页")
                }
                break
            }
            var added = 0
            for row in rows {
                if let item = parsePlaylist(row), seen.insert(item.id).inserted {
                    all.append(item)
                    added += 1
                }
            }
            if added == 0 {
                if let total, all.count < total {
                    throw PlatformAccountError.incompletePagination(loaded: all.count, total: total, reason: "酷狗歌单分页无新增数据")
                }
                break
            }
            if let total, all.count >= total { break }
            if total == nil && rows.count < pageSize { break }
        }
        return all
    }

    static func fetchPlaylistSongsPage(
        playlist: RemotePlaylistSummary,
        page: Int,
        offset: Int,
        pageSize: Int = 100,
        useCloudEndpoint: Bool,
        credential: String
    ) async throws -> RemoteSongsPage {
        let bundle = try KugouAuthBundle.decode(from: credential)
        let data: [String: Any]
        if useCloudEndpoint {
            let listIdValue: Any = Int64(playlist.playlistId).map { $0 as Any } ?? playlist.playlistId
            let bodyObj: [String: Any] = [
                "listid": listIdValue,
                "userid": bundle.userId,
                "token": bundle.token,
                "type": 0,
                "page": page,
                "pagesize": pageSize,
                "area_code": 1,
                "allplatform": 1,
                "show_cover": 1
            ]
            let bodyData = try JSONSerialization.data(withJSONObject: bodyObj)
            data = try await KugouGateway.shared.request(
                router: "cloudlist.service.kugou.com",
                path: "/v4/get_list_all_file_v3",
                params: [:],
                account: bundle,
                body: String(decoding: bodyData, as: UTF8.self),
                signature: .android
            )
        } else {
            let globalId = playlist.secondaryId ?? playlist.playlistId
            data = try await KugouGateway.shared.request(
                router: nil,
                path: "/pubsongs/v2/get_other_list_file_nofilt",
                params: [
                    "global_collection_id": globalId,
                    "area_code": "1",
                    "plat": "1",
                    "type": "1",
                    "mode": "1",
                    "personal_switch": "1",
                    "extend_fields": "abtags,hot_cmt,popularization",
                    "begin_idx": String(offset),
                    "pagesize": String(pageSize)
                ],
                account: bundle,
                body: "",
                signature: .android
            )
        }

        let reported = PlatformCookieUtils.readInt(data, keys: ["total", "total_count", "totalcount"])
        let total = (reported ?? 0) > 0 ? reported : (playlist.songCount > 0 ? playlist.songCount : nil)
        let rows: [[String: Any]]
        if let extracted = extractListRows(from: data) {
            rows = extracted
        } else if page == 1 && offset == 0 && reported == 0 {
            rows = []
        } else {
            throw PlatformAccountError.invalidJSON("酷狗音乐")
        }
        let songs = rows.compactMap(parseSong)
        return RemoteSongsPage(songs: songs, rawCount: rows.count, totalCount: total, hasMore: nil)
    }

    // MARK: - Parsers (internal for unit tests)

    static func parsePlaylist(_ row: [String: Any]) -> RemotePlaylistSummary? {
        let listIdRaw = PlatformCookieUtils.readString(row, keys: ["listid", "list_id"])
        let listId = (listIdRaw.isEmpty || listIdRaw == "0") ? nil : listIdRaw
        let globalRaw = PlatformCookieUtils.readString(row, keys: ["global_collection_id", "globalCollectionId"])
        let globalId = (globalRaw.isEmpty || globalRaw == "0") ? nil : globalRaw
        guard listId != nil || globalId != nil else { return nil }

        let name = PlatformCookieUtils.readString(row, keys: ["name", "listname", "list_name", "title", "specialname"])
        let type = PlatformCookieUtils.readString(row, keys: ["type"]).lowercased()
        let yesSet: Set<String> = ["1", "true"]
        let collectVal = PlatformCookieUtils.readString(row, keys: ["collect", "is_collect", "is_collected"]).lowercased()
        let isDefaultVal = PlatformCookieUtils.readString(row, keys: ["is_default", "is_like"]).lowercased()

        let kind: RemotePlaylistKind
        if yesSet.contains(collectVal) {
            kind = .collected
        } else if yesSet.contains(isDefaultVal) || name == "我喜欢" || name == "我喜欢的音乐" || type == "like" {
            kind = .liked
        } else if ["2", "collect", "favorite"].contains(type) {
            kind = .collected
        } else if ["0", "1", "created"].contains(type) || collectVal == "0" {
            kind = .created
        } else {
            kind = .other
        }

        let coverRaw = PlatformCookieUtils.readString(row, keys: ["pic", "picurl", "pic_url", "img", "image", "imgurl", "img_url", "cover", "cover_url", "coverUrl", "album_img", "album_cover"])
            .replacingOccurrences(of: "{size}", with: "400")
        let count = PlatformCookieUtils.readInt(row, keys: ["count", "song_count", "songcount", "songCount", "songnum", "songNum", "song_num", "file_count", "total"]) ?? 0

        return RemotePlaylistSummary(
            platform: .kugou,
            playlistId: listId ?? "",
            secondaryId: globalId,
            name: name.isEmpty ? "未命名歌单" : name,
            coverURL: PlatformCookieUtils.normalizeImageURL(coverRaw),
            songCount: count,
            kind: kind
        )
    }

    static func parseSong(_ row: [String: Any]) -> Song? {
        let hash = PlatformCookieUtils.readString(row, keys: ["hash", "filehash", "file_hash", "FileHash"])
        let audioIdRaw = PlatformCookieUtils.readString(row, keys: ["audio_id", "audioid", "Audioid"])
        let mid = (audioIdRaw.isEmpty || audioIdRaw == "0") ? hash : audioIdRaw
        let filename = PlatformCookieUtils.readString(row, keys: ["filename", "file_name", "FileName", "name"])
        var title = PlatformCookieUtils.readString(row, keys: ["songname", "song_name", "SongName", "title"])
        if title.isEmpty, let range = filename.range(of: " - ") {
            title = String(filename[range.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
        } else if title.isEmpty {
            title = filename
        }
        guard !mid.isEmpty, !title.isEmpty else { return nil }

        var singer = PlatformCookieUtils.readString(row, keys: ["singername", "singer_name", "singer", "author_name", "SingerName"])
        if singer.isEmpty {
            let authors = (row["authors"] as? [[String: Any]]) ?? (row["singers"] as? [[String: Any]]) ?? []
            singer = authors
                .map { PlatformCookieUtils.readString($0, keys: ["author_name", "name"]) }
                .filter { !$0.isEmpty }
                .joined(separator: "、")
        }
        if singer.isEmpty, let range = filename.range(of: " - ") {
            singer = String(filename[..<range.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
        }

        let album = PlatformCookieUtils.readString(row, keys: ["album_name", "albumname", "AlbumName"])
        let albumId = PlatformCookieUtils.readString(row, keys: ["album_id", "albumid", "AlbumID"])
        let coverRaw = PlatformCookieUtils.readString(row, keys: ["pic", "imgurl", "album_cover", "album_img", "cover"])
            .replacingOccurrences(of: "{size}", with: "400")

        let durationSec: TimeInterval?
        if let ms = PlatformCookieUtils.readInt(row, keys: ["duration_ms", "timelength"]), ms > 0 {
            durationSec = TimeInterval(ms) / 1000.0
        } else if let rawDur = PlatformCookieUtils.readInt(row, keys: ["duration", "Duration", "time"]), rawDur > 0 {
            durationSec = rawDur >= 10000 ? TimeInterval(rawDur) / 1000.0 : TimeInterval(rawDur)
        } else {
            durationSec = nil
        }

        var raw: [String: String] = [
            "audio_id": mid,
            "hash": hash,
            "albumId": albumId
        ]
        let h320 = PlatformCookieUtils.readString(row, keys: ["320hash", "hash_320", "HASH320"])
        if !h320.isEmpty { raw["320hash"] = h320 }
        let sq = PlatformCookieUtils.readString(row, keys: ["sqhash", "sq_hash", "SQHash"])
        if !sq.isEmpty { raw["sqhash"] = sq }

        return Song(
            platform: .kugou,
            platformId: mid,
            title: title,
            artist: singer.isEmpty ? "未知歌手" : singer,
            album: album.isEmpty ? nil : album,
            coverURL: PlatformCookieUtils.normalizeImageURL(coverRaw),
            duration: durationSec,
            raw: raw
        )
    }

    private static func extractListRows(from data: [String: Any]) -> [[String: Any]]? {
        let keys = ["info", "list", "lists", "songs", "songlist", "song_list", "files", "file_list", "playlist"]
        for key in keys {
            if let rows = data[key] as? [[String: Any]] {
                return rows
            }
        }
        return nil
    }
}
