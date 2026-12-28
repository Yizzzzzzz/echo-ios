import Foundation

// MARK: - Ximalaya Client

struct XimalayaClient: Sendable {
    var session: URLSession = .shared

    static let imageCDNPrefix = "https://imagev2.xmcdn.com/"
    static let webReferer = "https://www.ximalaya.com/"
    static let mobileUserAgent = "Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Mobile/15E148 Safari/604.1"
    static let playpageUserAgent = "ting_6.7.9(GM1900,Android29)"
    static let userAgent = mobileUserAgent

    /// 统一 xm-sign v2（AES-128-CBC, key = iv = 前 16 字节）密钥与 Base62 字符表。
    static let xmSignAESKey = "y3hbnr8d4s2ztjbc"
    static let base62Alphabet: [Character] = Array("0123456789abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ")

    /// 公开直链解密常数表（SBOX_O 为 0...255 的置换，KEY_A 为 32 字节密钥表）。
    static let decryptSBox: [UInt8] = [
        183, 174, 108, 16, 131, 159, 250, 5, 239, 110, 193, 202, 153, 137, 251, 176,
        119, 150, 47, 204, 97, 237, 1, 71, 177, 42, 88, 218, 166, 82, 87, 94,
        14, 195, 69, 127, 215, 240, 225, 197, 238, 142, 123, 44, 219, 50, 190, 29,
        181, 186, 169, 98, 139, 185, 152, 13, 141, 76, 6, 157, 200, 132, 182, 49,
        20, 116, 136, 43, 155, 194, 101, 231, 162, 242, 151, 213, 53, 60, 26, 134,
        211, 56, 28, 223, 107, 161, 199, 15, 229, 61, 96, 41, 66, 158, 254, 21,
        165, 253, 103, 89, 3, 168, 40, 246, 81, 95, 58, 31, 172, 78, 99, 45,
        148, 187, 222, 124, 55, 203, 235, 64, 68, 149, 180, 35, 113, 207, 118, 111,
        91, 38, 247, 214, 7, 212, 209, 189, 241, 18, 115, 173, 25, 236, 121, 249,
        75, 57, 216, 10, 175, 112, 234, 164, 70, 206, 198, 255, 140, 230, 12, 32,
        83, 46, 245, 0, 62, 227, 72, 191, 156, 138, 248, 114, 220, 90, 84, 170,
        128, 19, 24, 122, 146, 80, 39, 37, 8, 34, 22, 11, 93, 130, 63, 154,
        244, 160, 144, 79, 23, 133, 92, 54, 102, 210, 65, 67, 27, 196, 201, 106,
        143, 52, 74, 100, 217, 179, 48, 233, 126, 117, 184, 226, 85, 171, 167, 86,
        2, 147, 17, 135, 228, 252, 105, 30, 192, 129, 178, 120, 36, 145, 51, 163,
        77, 205, 73, 4, 188, 125, 232, 33, 243, 109, 224, 104, 208, 221, 59, 9
    ]

    static let decryptKeyTable: [UInt8] = [
        204, 53, 135, 197, 39, 73, 58, 160, 79, 24, 12, 83, 180, 250, 101, 60,
        206, 30, 10, 227, 36, 95, 161, 16, 135, 150, 235, 116, 242, 116, 165, 171
    ]

    // MARK: - Crypto Pure Functions (CRC32 / Base62 / xm-sign v2 / decryptUrl)

    private static let crc32Table: [UInt32] = {
        (0..<256).map { i -> UInt32 in
            var c = UInt32(i)
            for _ in 0..<8 {
                if (c & 1) != 0 {
                    c = 0xEDB88320 ^ (c >> 1)
                } else {
                    c >>= 1
                }
            }
            return c
        }
    }()

    /// 标准 IEEE 802.3 CRC32 纯函数（多项式 0xEDB88320）。
    static func crc32(_ data: Data) -> UInt32 {
        var crc: UInt32 = 0xFFFFFFFF
        for byte in data {
            let idx = Int((crc ^ UInt32(byte)) & 0xFF)
            crc = crc32Table[idx] ^ (crc >> 8)
        }
        return crc ^ 0xFFFFFFFF
    }

    /// 无符号整数转 Base62 并左补 '0' 到指定长度。
    static func base62Encode(_ value: Int64, minLength: Int = 8) -> String {
        guard value > 0 else {
            return String(repeating: "0", count: max(1, minLength))
        }
        var remaining = UInt64(value)
        var chars: [Character] = []
        while remaining > 0 {
            let (q, r) = remaining.quotientAndRemainder(dividingBy: 62)
            chars.append(base62Alphabet[Int(r)])
            remaining = q
        }
        let raw = String(chars.reversed())
        if raw.count < minLength {
            return String(repeating: "0", count: minLength - raw.count) + raw
        }
        return raw
    }

    static func randomLowerHex(length: Int) -> String {
        let hexChars = Array("0123456789abcdef")
        var out = ""
        out.reserveCapacity(length)
        for _ in 0..<max(0, length) {
            out.append(hexChars[Int.random(in: 0..<16)])
        }
        return out
    }

    private static func normalizeHex(_ raw: String?, length: Int) -> String {
        guard let raw else { return randomLowerHex(length: length) }
        let filtered = raw.lowercased().filter { ("0"..."9").contains($0) || ("a"..."f").contains($0) }
        if filtered.count == length { return filtered }
        if filtered.count > length { return String(filtered.prefix(length)) }
        return String(repeating: "0", count: length - filtered.count) + filtered
    }

    /// 全站统一 `xm-sign` 生成器：
    /// `head = 8位随机hex + 4位随机hex + base62(nowMs, 左补0到8位) + "0202"`
    /// `plaintext = head + crc32(head) 的 8 位小写 hex`
    /// `AES-128-CBC(key=iv="y3hbnr8d4s2ztjbc", PKCS7)` 加密 → `"&&" + base64url(ciphertext, 去填充) + "_2"`。
    static func xmSign(
        nowMs: Int64 = Int64(Date().timeIntervalSince1970 * 1000),
        randomHex8: String? = nil,
        randomHex4: String? = nil
    ) -> String {
        let hex8 = normalizeHex(randomHex8, length: 8)
        let hex4 = normalizeHex(randomHex4, length: 4)
        let ts = base62Encode(nowMs, minLength: 8)
        let head = hex8 + hex4 + ts + "0202"
        let checksum = String(format: "%08x", crc32(Data(head.utf8)))
        let plaintext = head + checksum
        let keyData = Data(xmSignAESKey.utf8.prefix(16))
        guard let encrypted = try? PlatformCryptoUtils.aesEncrypt(
            data: Data(plaintext.utf8),
            key: keyData,
            iv: keyData,
            isECB: false
        ) else {
            return ""
        }
        let b64url = encrypted
            .base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
        return "&&\(b64url)_2"
    }

    /// 直链解密纯函数：
    /// - 已是 `http://` 或 `https://` 开头的明文直接返回；
    /// - URL-safe Base64 归一化补填充 → 解码；<16 字节原样返回；
    /// - 末 16 字节为 IV，其余数据先逐字节 S 盒替换，再每 16 字节与 IV 异或，再每 32 字节与密钥表异或，UTF-8 解码。
    static func decryptUrl(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        let lower = trimmed.lowercased()
        if lower.hasPrefix("http://") || lower.hasPrefix("https://") {
            return trimmed
        }
        var normalized = trimmed
            .replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        let rem = normalized.count % 4
        if rem == 1 { return trimmed }
        if rem > 0 {
            normalized += String(repeating: "=", count: 4 - rem)
        }
        guard let decoded = Data(base64Encoded: normalized, options: .ignoreUnknownCharacters) else {
            return trimmed
        }
        let bytes = [UInt8](decoded)
        guard bytes.count >= 16 else { return trimmed }
        let payloadCount = bytes.count - 16
        guard payloadCount > 0 else { return "" }
        let iv = Array(bytes[payloadCount..<bytes.count])
        var out = [UInt8](repeating: 0, count: payloadCount)
        for i in 0..<payloadCount {
            var b = decryptSBox[Int(bytes[i])]
            b ^= iv[i % 16]
            b ^= decryptKeyTable[i % 32]
            out[i] = b
        }
        return String(data: Data(out), encoding: .utf8) ?? trimmed
    }

    // MARK: - HTTP Headers

    static func webHeaders(
        nowMs: Int64 = Int64(Date().timeIntervalSince1970 * 1000),
        referer: String = webReferer,
        cookie: String? = nil,
        randomHex8: String? = nil,
        randomHex4: String? = nil
    ) -> [String: String] {
        var headers: [String: String] = [
            "User-Agent": mobileUserAgent,
            "Referer": referer,
            "Accept": "application/json, text/plain, */*",
            "Accept-Language": "zh-CN,zh;q=0.9",
            "xm-sign": xmSign(nowMs: nowMs, randomHex8: randomHex8, randomHex4: randomHex4)
        ]
        if let trimmed = cookie?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty {
            headers["Cookie"] = trimmed
        }
        return headers
    }

    static func playpageHeaders(
        trackId: String,
        nowMs: Int64 = Int64(Date().timeIntervalSince1970 * 1000),
        cookie: String? = nil
    ) -> [String: String] {
        var headers: [String: String] = [
            "User-Agent": playpageUserAgent,
            "Referer": "https://www.ximalaya.com/sound/\(trackId)",
            "Accept": "application/json, text/plain, */*",
            "Accept-Language": "zh-CN,zh;q=0.9",
            "xm-sign": xmSign(nowMs: nowMs)
        ]
        if let trimmed = cookie?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty {
            headers["Cookie"] = trimmed
        }
        return headers
    }

    static func mobileHeaders(
        referer: String = webReferer,
        cookie: String? = nil
    ) -> [String: String] {
        var headers: [String: String] = [
            "User-Agent": mobileUserAgent,
            "Referer": referer,
            "Accept": "application/json, text/plain, */*"
        ]
        if let trimmed = cookie?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty {
            headers["Cookie"] = trimmed
        }
        return headers
    }

    /// 播放头：Cookie 仅当主备直链全部为喜马拉雅自有域名（ximalaya.com / xmcdn.com）
    /// 且走 HTTPS 时才附带，避免凭据被转发到第三方或明文地址。
    static func playbackHeaders(for urls: [URL], cookie: String? = nil) -> [String: String] {
        var headers: [String: String] = [
            "User-Agent": mobileUserAgent,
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

    // MARK: - Search Requests (声音 / 专辑 / 主播)

    func searchTracksPage(
        keyword: String,
        page: Int = 1,
        pageSize: Int = 20,
        cookie: String? = nil
    ) async throws -> XimalayaSearchTracksPage {
        let trimmed = keyword.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return XimalayaSearchTracksPage(tracks: [], currentPage: 1, totalPage: 0, totalCount: 0, hasMore: false)
        }
        let p = max(1, page)
        let n = max(1, pageSize)
        let urlString = "https://www.ximalaya.com/revision/search?core=track&kw=\(encoded(trimmed))&page=\(p)&rows=\(n)&spellchecker=true&condition=relation&device=web"
        let root = try await fetchJSON(urlString, headers: Self.webHeaders(cookie: cookie))
        return try Self.parseSearchTracksPage(root, requestedPage: p, pageSize: n)
    }

    func searchTracks(
        keyword: String,
        page: Int = 1,
        pageSize: Int = 20,
        cookie: String? = nil
    ) async throws -> [Song] {
        try await searchTracksPage(keyword: keyword, page: page, pageSize: pageSize, cookie: cookie).tracks
    }

    func searchAlbumsPage(
        keyword: String,
        page: Int = 1,
        pageSize: Int = 20,
        cookie: String? = nil
    ) async throws -> XimalayaSearchAlbumsPage {
        let trimmed = keyword.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return XimalayaSearchAlbumsPage(albums: [], currentPage: 1, totalPage: 0, totalCount: 0, hasMore: false)
        }
        let p = max(1, page)
        let n = max(1, pageSize)
        let urlString = "https://www.ximalaya.com/revision/search?core=album&kw=\(encoded(trimmed))&page=\(p)&rows=\(n)&spellchecker=true&condition=relation&device=web"
        let root = try await fetchJSON(urlString, headers: Self.webHeaders(cookie: cookie))
        return try Self.parseSearchAlbumsPage(root, requestedPage: p, pageSize: n)
    }

    /// 主播搜索：先试 `core=anchor`，失败或结果为空再试 `core=user`；
    /// 两者均无结果时，从专辑搜索结果按主播 uid/昵称派生去重兜底（标注 `isDerivedFallback = true`，绝不假装主播接口成功）。
    func searchAnchorsPage(
        keyword: String,
        page: Int = 1,
        pageSize: Int = 20,
        cookie: String? = nil
    ) async throws -> XimalayaSearchAnchorsPage {
        let trimmed = keyword.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return XimalayaSearchAnchorsPage(anchors: [], currentPage: 1, totalPage: 0, totalCount: 0, hasMore: false, isDerivedFallback: false)
        }
        let p = max(1, page)
        let n = max(1, pageSize)

        var lastError: Error?
        for core in ["anchor", "user"] {
            try Task.checkCancellation()
            let urlString = "https://www.ximalaya.com/revision/search?core=\(core)&kw=\(encoded(trimmed))&page=\(p)&rows=\(n)&spellchecker=true&condition=relation&device=web"
            do {
                let root = try await fetchJSON(urlString, headers: Self.webHeaders(cookie: cookie))
                let parsed = try Self.parseSearchAnchorsPage(root, requestedPage: p, pageSize: n)
                if !parsed.anchors.isEmpty {
                    return parsed
                }
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                lastError = error
            }
        }

        // core=anchor 与 core=user 均未返回结果时，回退从专辑搜索派生去重主播列表（不伪装接口成功）。
        do {
            let albumPage = try await searchAlbumsPage(keyword: trimmed, page: p, pageSize: n, cookie: cookie)
            let derived = Self.deriveAnchors(from: albumPage.albums)
            return XimalayaSearchAnchorsPage(
                anchors: derived,
                currentPage: albumPage.currentPage,
                totalPage: albumPage.totalPage,
                totalCount: derived.count,
                hasMore: albumPage.hasMore && !derived.isEmpty,
                isDerivedFallback: true
            )
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw lastError ?? error
        }
    }

    // MARK: - Album Info & Tracks

    func albumInfo(
        albumId: String,
        cookie: String? = nil
    ) async throws -> XimalayaAlbumSummary {
        let id = albumId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !id.isEmpty else { throw XimalayaError.invalidAlbumId }
        let urlString = "https://www.ximalaya.com/revision/album/v1/simple?albumId=\(encoded(id))"
        let headers = Self.webHeaders(referer: "https://www.ximalaya.com/album/\(id)/", cookie: cookie)
        let root = try await fetchJSON(urlString, headers: headers)
        return try Self.parseAlbumInfo(root, fallbackAlbumId: id)
    }

    /// 专辑曲目主路 `mobile/v1/album/track/`，空或失败时级联网页播放器 `revision/play/v1/show?ptype=0`。
    func albumTracks(
        albumId: String,
        page: Int = 1,
        pageSize: Int = 30,
        ascending: Bool = true,
        cookie: String? = nil
    ) async throws -> XimalayaAlbumTracksPage {
        let id = albumId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !id.isEmpty else { throw XimalayaError.invalidAlbumId }
        let p = max(1, page)
        let n = max(1, pageSize)
        let albumReferer = "https://www.ximalaya.com/album/\(id)/"

        // mobile 路未证实支持倒序参数：倒序先走网页播放器 sort=1，正序先走 mobile（付费标记更全）。
        let mobileURL = "https://mobile.ximalaya.com/mobile/v1/album/track/?albumId=\(encoded(id))&pageSize=\(n)&pageId=\(p)"
        let sort = ascending ? 0 : 1
        let showURL = "https://www.ximalaya.com/revision/play/v1/show?id=\(encoded(id))&num=\(p)&sort=\(sort)&size=\(n)&ptype=0"
        var primaryError: Error?

        func fetchMobile() async throws -> XimalayaAlbumTracksPage {
            let root = try await fetchJSON(mobileURL, headers: Self.mobileHeaders(referer: albumReferer, cookie: cookie))
            return try Self.parseMobileAlbumTracks(root, fallbackAlbumId: id, requestedPage: p, pageSize: n)
        }
        func fetchShow() async throws -> XimalayaAlbumTracksPage {
            let root = try await fetchJSON(showURL, headers: Self.webHeaders(referer: albumReferer, cookie: cookie))
            return try Self.parseAlbumTracks(root)
        }

        if ascending {
            do {
                let parsed = try await fetchMobile()
                if !parsed.tracks.isEmpty || p > 1 { return parsed }
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                primaryError = error
            }
            do {
                return try await fetchShow()
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                throw primaryError ?? error
            }
        } else {
            do {
                let parsed = try await fetchShow()
                if !parsed.tracks.isEmpty || p > 1 { return parsed }
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                primaryError = error
            }
            do {
                return try await fetchMobile()
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                throw primaryError ?? error
            }
        }
    }

    /// 兼容旧接口：按种子声音 ID 拉取专辑曲目。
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

    // MARK: - Track Info & Transcript

    func trackInfo(
        trackId: String,
        cookie: String? = nil
    ) async throws -> XimalayaTrackInfo {
        let id = trackId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !id.isEmpty else { throw XimalayaError.invalidTrackId }
        let urlString = "https://www.ximalaya.com/revision/track/simple?trackId=\(encoded(id))"
        let root = try await fetchJSON(
            urlString,
            headers: Self.webHeaders(referer: "https://www.ximalaya.com/sound/\(id)", cookie: cookie)
        )
        return try Self.parseTrackInfo(root, fallbackTrackId: id)
    }

    /// 获取声音静态文稿：优先 `draft`，其次 `richIntro`（清洗 HTML）；无内容返回 `nil`。
    func transcript(
        trackId: String,
        cookie: String? = nil
    ) async throws -> String? {
        let info = try await trackInfo(trackId: trackId, cookie: cookie)
        return info.transcriptText
    }

    // MARK: - Direct URL (主路 v3 baseInfo 解密 → 备路 m 站明文 → 旧路 mobile/v1 容错)

    func directURL(
        trackId: String,
        cookie: String? = nil
    ) async throws -> XimalayaDirectAudio {
        let id = trackId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !id.isEmpty else { throw XimalayaError.invalidTrackId }
        let isLoggedIn = !(cookie?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)

        // 1. 主路：mobile-playpage/track/v3/baseInfo/<nowMs>
        let nowMs = Int64(Date().timeIntervalSince1970 * 1000)
        let primaryURL = "https://www.ximalaya.com/mobile-playpage/track/v3/baseInfo/\(nowMs)?device=www2&trackQualityLevel=2&trackId=\(encoded(id))"
        var primaryError: Error?
        do {
            let root = try await fetchJSON(
                primaryURL,
                headers: Self.playpageHeaders(trackId: id, nowMs: nowMs, cookie: cookie),
                timeout: 12
            )
            return try Self.parseV3DirectURL(root, isLoggedIn: isLoggedIn)
        } catch is CancellationError {
            throw CancellationError()
        } catch let error as XimalayaError {
            // 已下架直接抛错；付费无权益先记录再级联备路——付费专辑的免费集可能只在备路放行，
            // 备路解析同样过权益门（付费无权益的链不会被接受），不会绕过付费墙。
            if error == .trackUnavailable {
                throw error
            }
            primaryError = error
        } catch {
            primaryError = error
        }

        // 2. 备路（免费声音明文）：m.ximalaya.com/tracks/<id>.json
        let mSiteURL = "https://m.ximalaya.com/tracks/\(encoded(id)).json"
        do {
            let root = try await fetchJSON(
                mSiteURL,
                headers: Self.mobileHeaders(referer: "https://m.ximalaya.com/sound/\(id)", cookie: cookie),
                timeout: 10
            )
            return try Self.parseMobileWebDirectURL(root, isLoggedIn: isLoggedIn)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            // 备路失败（含付费无权益）继续尝试第三路；最终优先抛主路错误。
            if primaryError == nil { primaryError = error }
        }

        // 3. 第三路容错：旧版 mobile/v1/track/baseInfo
        let legacyURL = "https://mobile.ximalaya.com/mobile/v1/track/baseInfo?trackId=\(encoded(id))"
        do {
            let root = try await fetchJSON(
                legacyURL,
                headers: Self.mobileHeaders(referer: "https://www.ximalaya.com/sound/\(id)", cookie: cookie),
                timeout: 10
            )
            return try Self.parseDirectURL(root, isLoggedIn: isLoggedIn)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw primaryError ?? error
        }
    }

    // MARK: - QR Login (ephemeral session, no automatic HTTPCookieStorage swallowing)

    static func makeQrURLSession() -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        config.httpCookieAcceptPolicy = .never
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.waitsForConnectivity = false
        return URLSession(configuration: config)
    }

    func createQrSession(qrSession: URLSession? = nil) async throws -> XimalayaQrSession {
        let client = XimalayaQrSessionClient(session: qrSession)
        defer {
            if qrSession == nil {
                Task { await client.invalidate() }
            }
        }
        return try await client.createQrSession().session
    }

    func pollQrSession(
        _ session: XimalayaQrSession,
        qrSession: URLSession? = nil,
        nowMs: Int64 = Int64(Date().timeIntervalSince1970 * 1000)
    ) async throws -> XimalayaQrPollStatus {
        let client = XimalayaQrSessionClient(session: qrSession)
        defer {
            if qrSession == nil {
                Task { await client.invalidate() }
            }
        }
        return try await client.pollQrSession(session, nowMs: nowMs).status
    }

    // MARK: - Current User / Read-Only User Data / Anchor Page

    func getCurrentUser(cookie: String) async throws -> XimalayaUserProfile {
        let trimmed = cookie.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw XimalayaError.notLoggedIn }
        let urlString = "https://www.ximalaya.com/revision/main/getCurrentUser"
        let root = try await fetchJSON(urlString, headers: Self.webHeaders(cookie: trimmed), timeout: 12)
        return try Self.parseCurrentUser(root)
    }

    func subscriptions(
        page: Int = 1,
        pageSize: Int = 20,
        cookie: String
    ) async throws -> XimalayaSubscriptionsPage {
        let trimmed = cookie.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw XimalayaError.notLoggedIn }
        let p = max(1, page)
        let n = max(1, pageSize)
        let urlString = "https://www.ximalaya.com/revision/my/getSubscriptionSynthesize?pageNum=\(p)&pageSize=\(n)"
        let root = try await fetchJSON(urlString, headers: Self.webHeaders(cookie: trimmed))
        return try Self.parseSubscriptions(root, requestedPage: p, pageSize: n)
    }

    func likedTracks(
        page: Int = 1,
        pageSize: Int = 20,
        cookie: String
    ) async throws -> XimalayaLikedTracksPage {
        let trimmed = cookie.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw XimalayaError.notLoggedIn }
        let p = max(1, page)
        let n = max(1, pageSize)
        let urlString = "https://www.ximalaya.com/revision/my/getLikeTracks?pageNum=\(p)&pageSize=\(n)"
        let root = try await fetchJSON(urlString, headers: Self.webHeaders(cookie: trimmed))
        return try Self.parseLikedTracks(root, requestedPage: p, pageSize: n)
    }

    func followingAnchors(
        uid: String? = nil,
        page: Int = 1,
        pageSize: Int = 20,
        cookie: String
    ) async throws -> XimalayaFollowingAnchorsPage {
        let trimmed = cookie.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw XimalayaError.notLoggedIn }
        var resolvedUid = uid?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if resolvedUid.isEmpty {
            let profile = try await getCurrentUser(cookie: trimmed)
            resolvedUid = profile.uid
        }
        guard !resolvedUid.isEmpty else { throw XimalayaError.sessionExpired }
        let p = max(1, page)
        let n = max(1, pageSize)
        let urlString = "https://www.ximalaya.com/revision/user/following?uid=\(encoded(resolvedUid))&page=\(p)&pageSize=\(n)"
        let root = try await fetchJSON(urlString, headers: Self.webHeaders(cookie: trimmed))
        return try Self.parseFollowingAnchors(root, requestedPage: p, pageSize: n)
    }

    func anchorPage(
        uid: String,
        page: Int = 1,
        pageSize: Int = 20,
        fallbackAnchor: XimalayaAnchorSummary? = nil,
        cookie: String? = nil
    ) async throws -> XimalayaAnchorPage {
        let cleanUid = uid.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanUid.isEmpty else { throw XimalayaError.invalidAnchorId }
        let p = max(1, page)
        let n = max(1, pageSize)
        let referer = "https://www.ximalaya.com/zhubo/\(cleanUid)/"
        // 公开专辑列表只有 revision/user 一条已证实接口（一次返回首批），不臆造分页端点；
        // page>1 时本地切片，hasMore 只在本地还有未展示项时为 true。
        let urlString = "https://www.ximalaya.com/revision/user?uid=\(encoded(cleanUid))"
        let root = try await fetchJSON(urlString, headers: Self.webHeaders(referer: referer, cookie: cookie))
        return try Self.parseAnchorPage(root, uid: cleanUid, fallbackAnchor: fallbackAnchor, requestedPage: p, pageSize: n)
    }

    // MARK: - HTTP Transport

    private func fetchJSON(
        _ urlString: String,
        headers: [String: String],
        timeout: TimeInterval = 15
    ) async throws -> JSONObject {
        try Task.checkCancellation()
        guard let url = URL(string: urlString) else { throw XimalayaError.invalidResponse }
        var request = URLRequest(url: url, timeoutInterval: timeout)
        request.allHTTPHeaderFields = headers
        let (data, response): (Data, URLResponse)
        do {
            (data, response) = try await session.data(for: request)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw XimalayaError.networkError(error.localizedDescription)
        }
        guard let http = response as? HTTPURLResponse else {
            throw XimalayaError.networkError("无效响应")
        }
        if http.statusCode == 401 {
            throw XimalayaError.sessionExpired
        }
        if http.statusCode == 429 {
            throw XimalayaError.rateLimited(ret: 429)
        }
        guard (200...299).contains(http.statusCode) else {
            throw XimalayaError.networkError("HTTP \(http.statusCode)")
        }
        guard let json = try? JSONSerialization.jsonObject(with: data) as? JSONObject else {
            throw XimalayaError.invalidResponse
        }
        return json
    }

    // MARK: - Pure JSON Parsers: Search

    static func parseSearchTracks(_ root: JSONObject) throws -> [Song] {
        try parseSearchTracksPage(root, requestedPage: 1, pageSize: 20).tracks
    }

    static func parseSearchTracksPage(
        _ root: JSONObject,
        requestedPage: Int = 1,
        pageSize: Int = 20
    ) throws -> XimalayaSearchTracksPage {
        let data = try validateSearchRoot(root)
        let response = searchResponseObject(in: root, data: data)
        let rows = firstTrackArray(in: root, data: data)
        if let riskLevel = readInt(data, keys: ["riskLevel"]), riskLevel > 0, (rows ?? []).isEmpty {
            throw XimalayaError.riskControl
        }
        guard let rows else {
            throw XimalayaError.invalidResponse
        }
        let tracks = XimalayaDeduplicator.appendUniqueSongs(existing: [], incoming: rows.compactMap(parseSearchTrackRow))
        let currentPage = readInt(response, keys: ["currentPage", "page"]) ?? requestedPage
        let totalCount = readInt(response, keys: ["numFound", "totalCount", "total"]) ?? tracks.count
        let totalPage = readInt(response, keys: ["totalPage"]) ?? (pageSize > 0 ? Int(ceil(Double(totalCount) / Double(pageSize))) : 1)
        let hasMore = totalPage > 0 ? currentPage < totalPage : tracks.count >= pageSize
        return XimalayaSearchTracksPage(
            tracks: tracks,
            currentPage: currentPage,
            totalPage: totalPage,
            totalCount: totalCount,
            hasMore: hasMore
        )
    }

    static func parseSearchAlbumsPage(
        _ root: JSONObject,
        requestedPage: Int = 1,
        pageSize: Int = 20
    ) throws -> XimalayaSearchAlbumsPage {
        let data = try validateSearchRoot(root)
        let response = searchResponseObject(in: root, data: data)
        let rows = firstAlbumArray(in: root, data: data)
        if let riskLevel = readInt(data, keys: ["riskLevel"]), riskLevel > 0, (rows ?? []).isEmpty {
            throw XimalayaError.riskControl
        }
        guard let rows else {
            throw XimalayaError.invalidResponse
        }
        let albums = XimalayaDeduplicator.appendUniqueAlbums(existing: [], incoming: rows.compactMap(parseSearchAlbumRow))
        let currentPage = readInt(response, keys: ["currentPage", "page"]) ?? requestedPage
        let totalCount = readInt(response, keys: ["numFound", "totalCount", "total"]) ?? albums.count
        let totalPage = readInt(response, keys: ["totalPage"]) ?? (pageSize > 0 ? Int(ceil(Double(totalCount) / Double(pageSize))) : 1)
        let hasMore = totalPage > 0 ? currentPage < totalPage : albums.count >= pageSize
        return XimalayaSearchAlbumsPage(
            albums: albums,
            currentPage: currentPage,
            totalPage: totalPage,
            totalCount: totalCount,
            hasMore: hasMore
        )
    }

    static func parseSearchAnchorsPage(
        _ root: JSONObject,
        requestedPage: Int = 1,
        pageSize: Int = 20
    ) throws -> XimalayaSearchAnchorsPage {
        let data = try validateSearchRoot(root)
        let response = searchResponseObject(in: root, data: data)
        let rows = firstAnchorArray(in: root, data: data)
        if let riskLevel = readInt(data, keys: ["riskLevel"]), riskLevel > 0, (rows ?? []).isEmpty {
            throw XimalayaError.riskControl
        }
        guard let rows else {
            throw XimalayaError.invalidResponse
        }
        let anchors = XimalayaDeduplicator.appendUniqueAnchors(existing: [], incoming: rows.compactMap(parseSearchAnchorRow))
        let currentPage = readInt(response, keys: ["currentPage", "page"]) ?? requestedPage
        let totalCount = readInt(response, keys: ["numFound", "totalCount", "total"]) ?? anchors.count
        let totalPage = readInt(response, keys: ["totalPage"]) ?? (pageSize > 0 ? Int(ceil(Double(totalCount) / Double(pageSize))) : 1)
        let hasMore = totalPage > 0 ? currentPage < totalPage : anchors.count >= pageSize
        return XimalayaSearchAnchorsPage(
            anchors: anchors,
            currentPage: currentPage,
            totalPage: totalPage,
            totalCount: totalCount,
            hasMore: hasMore,
            isDerivedFallback: false
        )
    }

    /// 当主播搜索接口 `core=anchor` 与 `core=user` 均为空或失败时，从专辑搜索结果按主播 uid / 昵称派生去重列表。
    static func deriveAnchors(from albums: [XimalayaAlbumSummary]) -> [XimalayaAnchorSummary] {
        var seenUids = Set<String>()
        var seenNames = Set<String>()
        var results: [XimalayaAnchorSummary] = []
        for album in albums {
            let name = album.anchorName.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty else { continue }
            let uid = album.anchorUid?.trimmingCharacters(in: .whitespacesAndNewlines)
            if let uid, !uid.isEmpty {
                guard seenUids.insert(uid).inserted else { continue }
                seenNames.insert(name.lowercased())
                results.append(XimalayaAnchorSummary(
                    uid: uid,
                    nickname: name,
                    avatarURL: nil,
                    description: album.categoryTitle.map { "代表分类：\($0)" } ?? "",
                    albumCount: nil,
                    trackCount: nil,
                    followerCount: nil,
                    followingCount: nil,
                    isDerivedFromAlbums: true
                ))
            } else {
                let norm = name.lowercased()
                guard seenNames.insert(norm).inserted else { continue }
                results.append(XimalayaAnchorSummary(
                    uid: "derived:\(norm)",
                    nickname: name,
                    avatarURL: nil,
                    description: album.categoryTitle.map { "代表分类：\($0)" } ?? "",
                    albumCount: nil,
                    trackCount: nil,
                    followerCount: nil,
                    followingCount: nil,
                    isDerivedFromAlbums: true
                ))
            }
        }
        return results
    }

    // MARK: - Pure JSON Parsers: Album Info & Tracks

    static func parseAlbumInfo(_ root: JSONObject, fallbackAlbumId: String = "") throws -> XimalayaAlbumSummary {
        try validateWebRet(root)
        let data = root.object("data")
        let mainInfo = data.object("albumPageMainInfo")
        let source: JSONObject = mainInfo.isEmpty ? data : mainInfo
        guard !source.isEmpty else { throw XimalayaError.invalidResponse }

        let albumId = nonEmpty(
            firstString(source, keys: ["albumId", "id"]),
            firstString(data, keys: ["albumId", "id"]),
            fallbackAlbumId
        ) ?? ""
        let title = cleanInlineText(firstString(source, keys: ["albumTitle", "title", "albumName"]))
        guard !albumId.isEmpty, !title.isEmpty else { throw XimalayaError.invalidResponse }

        let anchorObj = data.object("anchorInfo")
        let anchorName = cleanInlineText(nonEmpty(
            firstString(source, keys: ["anchorName", "nickname", "anchorNickName"]),
            firstString(anchorObj, keys: ["anchorName", "nickname", "anchorNickName"])
        ) ?? "")
        let anchorUrl = firstString(source, keys: ["anchorUrl", "anchor_url"])
        let anchorUid = nonEmpty(
            firstString(source, keys: ["anchorUid", "anchorId", "uid"]),
            firstString(anchorObj, keys: ["anchorUid", "uid", "id"]),
            extractNumericUid(fromAnchorURL: anchorUrl)
        )
        let rawIntro = nonEmpty(source.string("richIntro"), source.string("intro"), source.string("detailRichIntro"))
        let intro = cleanHTMLText(rawIntro) ?? ""
        let tracksInfo = data.object("tracksInfo")
        let trackCount = readInt(tracksInfo, keys: ["trackTotalCount", "totalCount"])
            ?? readInt(source, keys: ["trackCount", "tracks", "includeTrackCount"])
            ?? 0
        let isPaid = readBool(source, keys: ["isPaid", "is_paid"]) ?? false
        let isFinished = readBool(source, keys: ["isFinished", "is_finished"])
            ?? (readInt(source, keys: ["serialState"]) == 2)
        let cover = normalizeCoverURL(firstString(source, keys: ["cover", "coverPath", "albumCoverPath"]))
        let categoryTitle = nonEmpty(cleanInlineText(firstString(source, keys: ["categoryTitle", "category_title"])))
        let playCount = readInt64(source, keys: ["playCount", "play"])
        let lastTrackTitle = nonEmpty(cleanInlineText(firstString(source, keys: ["lastTrackTitle", "lastUptrackTitle"])))
        let lastUptrackAt = nonEmpty(firstString(source, keys: ["lastUptrackAt", "lastUptrackAtStr", "updateDate"]))

        return XimalayaAlbumSummary(
            id: albumId,
            title: title,
            intro: intro,
            coverURL: cover,
            trackCount: trackCount,
            anchorName: anchorName,
            anchorUid: anchorUid,
            categoryTitle: categoryTitle,
            isPaid: isPaid,
            isFinished: isFinished,
            playCount: playCount,
            createdAt: nil,
            updatedAt: lastUptrackAt,
            tags: parseTags(source["tags"]),
            lastTrackTitle: lastTrackTitle,
            lastUptrackAt: lastUptrackAt
        )
    }

    /// 专辑曲目主路解析：`mobile/v1/album/track/`。
    static func parseMobileAlbumTracks(
        _ root: JSONObject,
        fallbackAlbumId: String = "",
        requestedPage: Int = 1,
        pageSize: Int = 30
    ) throws -> XimalayaAlbumTracksPage {
        if let ret = readInt(root, keys: ["ret"]), ret != 0 && ret != 200 {
            throw mapRetError(ret: ret, message: nonEmpty(root.string("msg"), root.object("data").string("msg")))
        }
        let data = root.object("data")
        guard let rows = data["list"] as? [JSONObject] else {
            throw XimalayaError.invalidResponse
        }
        let tracks: [Song] = rows.compactMap { row in
            let id = firstString(row, keys: ["trackId", "id"])
            let title = cleanInlineText(firstString(row, keys: ["title", "trackName"]))
            guard !id.isEmpty, !title.isEmpty else { return nil }

            let albumId = nonEmpty(firstString(row, keys: ["albumId", "album_id"]), fallbackAlbumId) ?? ""
            let albumTitle = cleanInlineText(firstString(row, keys: ["albumTitle", "albumName"]))
            let anchorId = firstString(row, keys: ["uid", "anchorId", "anchorUid"])
            let artist = cleanInlineText(firstString(row, keys: ["nickname", "anchorName", "author"]))
            let cover = normalizeCoverURL(firstString(row, keys: ["coverMiddle", "coverLarge", "coverSmall", "coverPath"]))
            let duration = readPositiveDouble(row, keys: ["duration"])
            let isPaid = readBool(row, keys: ["isPaid", "is_paid"]) ?? false
            let isFree = readBool(row, keys: ["isFree", "is_free"])
            let isAuthorized = readBool(row, keys: ["isAuthorized", "is_authorized"])
            let isVipFree = readBool(row, keys: ["isVipFree", "is_vip_free"])

            var raw: [String: String] = [
                "trackId": id,
                "albumId": albumId,
                "anchorId": anchorId,
                "isPaid": isPaid ? "true" : "false",
                "paidStatus": "known"
            ]
            if let isFree { raw["isFree"] = isFree ? "true" : "false" }
            if let isAuthorized { raw["isAuthorized"] = isAuthorized ? "true" : "false" }
            if let isVipFree { raw["isVipFree"] = isVipFree ? "true" : "false" }
            if !albumTitle.isEmpty { raw["albumName"] = albumTitle }
            let orderNo = firstString(row, keys: ["orderNo", "index"])
            if !orderNo.isEmpty {
                raw["orderNo"] = orderNo
                raw["index"] = orderNo
            }
            let intro = cleanInlineText(firstString(row, keys: ["intro"]))
            if !intro.isEmpty { raw["intro"] = intro }

            return Song(
                platform: .ximalaya,
                platformId: id,
                title: title,
                artist: artist,
                album: albumTitle.isEmpty ? nil : albumTitle,
                coverURL: cover,
                duration: duration,
                raw: raw,
                artistId: anchorId.isEmpty ? nil : anchorId
            )
        }

        let unique = XimalayaDeduplicator.appendUniqueSongs(existing: [], incoming: tracks)
        let pageId = readInt(data, keys: ["pageId"]) ?? requestedPage
        let maxPageId = readInt(data, keys: ["maxPageId"])
        let totalCount = readInt(data, keys: ["totalCount"])
        let effectivePageSize = readInt(data, keys: ["pageSize"]) ?? pageSize
        let hasMore: Bool
        if let maxPageId {
            hasMore = pageId < maxPageId
        } else if let totalCount {
            hasMore = pageId * effectivePageSize < totalCount
        } else {
            hasMore = unique.count >= effectivePageSize
        }

        return XimalayaAlbumTracksPage(
            tracks: unique,
            pageNum: pageId,
            pageSize: effectivePageSize,
            hasMore: hasMore,
            totalCount: totalCount,
            maxPageId: maxPageId
        )
    }

    /// 专辑曲目备路解析：`revision/play/v1/show`（未返回付费字段时 `isPaid=false` 且 `raw["paidStatus"]="unknown"`，不断言免费）。
    static func parseAlbumTracks(_ root: JSONObject) throws -> XimalayaAlbumTracksPage {
        try validateWebRet(root)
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
            let parsedIsPaid = readBool(row, keys: ["isPaid", "is_paid"])
            let isPaid = parsedIsPaid ?? false
            let isFree = readBool(row, keys: ["isFree", "is_free"])
            let isVipFree = readBool(row, keys: ["isVipFree", "is_vip_free"])

            var raw: [String: String] = [
                "trackId": id,
                "albumId": albumId,
                "anchorId": anchorId,
                "isPaid": isPaid ? "true" : "false",
                "paidStatus": parsedIsPaid == nil ? "unknown" : "known"
            ]
            if let isFree { raw["isFree"] = isFree ? "true" : "false" }
            if let isVipFree { raw["isVipFree"] = isVipFree ? "true" : "false" }
            if !albumName.isEmpty { raw["albumName"] = albumName }
            let indexStr = firstString(row, keys: ["index", "orderNo"])
            if !indexStr.isEmpty {
                raw["index"] = indexStr
                raw["orderNo"] = indexStr
            }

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

        let tracks = XimalayaDeduplicator.appendUniqueSongs(existing: [], incoming: parsedTracks)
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

    // MARK: - Pure JSON Parsers: Track Info

    static func parseTrackInfo(_ root: JSONObject, fallbackTrackId: String = "") throws -> XimalayaTrackInfo {
        try validateWebRet(root)
        let data = root.object("data")
        let trackInfo = data.object("trackInfo")
        let albumInfo = data.object("albumInfo")
        let anchorInfo = data.object("anchorInfo")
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
        let anchorUid = nonEmpty(
            firstString(trackInfo, keys: ["anchorUid", "anchorId", "uid"]),
            firstString(anchorInfo, keys: ["anchorUid", "uid", "id"])
        )
        let anchorName = nonEmpty(
            cleanInlineText(firstString(trackInfo, keys: ["anchorName", "nickname", "anchorNickName"])),
            cleanInlineText(firstString(anchorInfo, keys: ["anchorName", "nickname", "anchorNickName"]))
        )
        let albumId = nonEmpty(firstString(albumInfo, keys: ["albumId", "id"]))
        let albumTitle = nonEmpty(cleanInlineText(firstString(albumInfo, keys: ["title", "albumTitle", "albumName"])))
        let albumDescription = nonEmpty(albumInfo.string("description"))
        let userPermission = readBool(trackInfo, keys: ["userPermission", "hasPermission"]) ?? false
        let isAuthorized = readBool(trackInfo, keys: ["isAuthorized", "is_authorized"]) ?? userPermission

        return XimalayaTrackInfo(
            trackId: trackId,
            title: title,
            coverURL: normalizeCoverURL(firstString(trackInfo, keys: ["coverPath", "trackCoverPath", "cover"])),
            isPaid: readBool(trackInfo, keys: ["isPaid", "is_paid"]) ?? false,
            isVipFree: readBool(trackInfo, keys: ["isVipFree", "is_vip_free"]) ?? false,
            isAuthorized: isAuthorized,
            userPermission: userPermission,
            duration: readPositiveDouble(trackInfo, keys: ["duration"]),
            richIntro: richIntro,
            draft: draft,
            anchorUid: anchorUid,
            anchorName: anchorName,
            albumId: albumId,
            albumTitle: albumTitle,
            albumCoverURL: normalizeCoverURL(firstString(albumInfo, keys: ["coverPath", "cover"])),
            albumTrackCount: readInt(albumInfo, keys: ["trackCount"]),
            albumDescription: albumDescription,
            albumIsPaid: readBool(albumInfo, keys: ["isPaid", "is_paid"]) ?? false,
            albumHasBuy: readBool(albumInfo, keys: ["hasBuy", "has_buy"]) ?? false
        )
    }

    // MARK: - Pure JSON Parsers: Direct URL (v3 / m站 / legacy)

    /// 主路直链解析：`mobile-playpage/track/v3/baseInfo`。
    static func parseV3DirectURL(_ root: JSONObject, isLoggedIn: Bool = false) throws -> XimalayaDirectAudio {
        if let ret = readInt(root, keys: ["ret"]), ret != 0 {
            if ret == 50 {
                throw XimalayaError.notLoggedIn
            }
            if ret == 1001 {
                throw XimalayaError.serverBusy(ret: ret)
            }
            if ret == -3 {
                throw XimalayaError.trackUnavailable
            }
            throw mapRetError(ret: ret, message: nonEmpty(root.string("msg")))
        }

        let trackInfo = root.object("trackInfo")
        guard !trackInfo.isEmpty else {
            throw XimalayaError.invalidResponse
        }

        let isAuthorized = readBool(trackInfo, keys: ["isAuthorized", "is_authorized"])
        let userPermission = readBool(trackInfo, keys: ["userPermission", "hasPermission"]) ?? false
        let albumHasBuy = readBool(trackInfo, keys: ["albumHasBuy", "hasBuy"]) ?? false
        let isVipFree = readBool(trackInfo, keys: ["isVipFree", "is_vip_free"]) ?? false
        let isPaid = readBool(trackInfo, keys: ["isPaid", "is_paid"])
            ?? (isAuthorized == false ? true : false)
        let isFree = readBool(trackInfo, keys: ["isFree", "is_free"]) ?? !isPaid

        let list = trackInfo["playUrlList"] as? [JSONObject] ?? []
        let rankedURLs = Self.selectAndDecryptV3PlayURLs(list)

        let verdict = XimalayaEntitlementPolicy.evaluate(
            isPaid: isPaid,
            isFree: isFree,
            isAuthorized: isAuthorized,
            userPermission: userPermission,
            albumHasBuy: albumHasBuy,
            isVipFree: isVipFree,
            hasPlayableURL: !rankedURLs.isEmpty,
            isLoggedIn: isLoggedIn
        )
        if let error = verdict.error {
            throw error
        }

        guard let primary = rankedURLs.first else {
            let reason = nonEmpty(root.string("msg"), trackInfo.string("msg"))
            throw XimalayaError.noPlayableURL(reason: reason)
        }

        return XimalayaDirectAudio(
            url: primary,
            backupURLs: Array(rankedURLs.dropFirst()),
            isPaid: isPaid,
            isFree: isFree,
            isAuthorized: isAuthorized
        )
    }

    static func selectAndDecryptV3PlayURLs(_ playUrlList: [JSONObject]) -> [URL] {
        func priorityRank(for type: String) -> Int {
            switch type.trimmingCharacters(in: .whitespacesAndNewlines).uppercased() {
            case "M4A_128": return 0
            case "MP3_64": return 1
            case "MP3_32": return 2
            default: return 3
            }
        }

        var indexed: [(rank: Int, order: Int, url: URL)] = []
        for (idx, item) in playUrlList.enumerated() {
            let raw = firstString(item, keys: ["url", "playUrl"])
            guard !raw.isEmpty else { continue }
            let decrypted = decryptUrl(raw)
            guard let validURL = playableURL(decrypted) else { continue }
            let typeStr = firstString(item, keys: ["type", "quality"])
            indexed.append((priorityRank(for: typeStr), idx, validURL))
        }

        let sorted = indexed.sorted { lhs, rhs in
            if lhs.rank != rhs.rank { return lhs.rank < rhs.rank }
            return lhs.order < rhs.order
        }

        var seen = Set<String>()
        var result: [URL] = []
        for entry in sorted {
            if seen.insert(entry.url.absoluteString).inserted {
                result.append(entry.url)
            }
        }
        return result
    }

    /// 备路直链解析：`m.ximalaya.com/tracks/<id>.json`。
    static func parseMobileWebDirectURL(_ root: JSONObject, isLoggedIn: Bool = false) throws -> XimalayaDirectAudio {
        let isPaid = readBool(root, keys: ["is_paid", "isPaid"]) ?? false
        let isFree = readBool(root, keys: ["is_free", "isFree"]) ?? !isPaid
        let isAuthorized = readBool(root, keys: ["is_authorized", "isAuthorized"])
        let urlKeys = ["play_path_64", "play_path_32", "play_path"]
        var urls: [URL] = []
        var seen = Set<String>()
        for key in urlKeys {
            let raw = root.string(key)
            guard !raw.isEmpty else { continue }
            let candidate = decryptUrl(raw)
            guard seen.insert(candidate).inserted, let url = playableURL(candidate) else { continue }
            urls.append(url)
        }
        let verdict = XimalayaEntitlementPolicy.evaluate(
            isPaid: isPaid,
            isFree: isFree,
            isAuthorized: isAuthorized,
            userPermission: readBool(root, keys: ["user_permission", "userPermission"]) ?? false,
            albumHasBuy: readBool(root, keys: ["has_buy", "albumHasBuy", "hasBuy"]) ?? false,
            isVipFree: readBool(root, keys: ["is_vip_free", "isVipFree"]) ?? false,
            hasPlayableURL: !urls.isEmpty,
            isLoggedIn: isLoggedIn
        )
        if let error = verdict.error {
            throw error
        }
        guard let primary = urls.first else {
            throw XimalayaError.noPlayableURL(reason: nil)
        }
        return XimalayaDirectAudio(
            url: primary,
            backupURLs: Array(urls.dropFirst()),
            isPaid: isPaid,
            isFree: isFree,
            isAuthorized: isAuthorized
        )
    }

    /// 第三路容错直链解析：`mobile/v1/track/baseInfo`（保留兼容现有调用与测试）。
    static func parseDirectURL(_ root: JSONObject, isLoggedIn: Bool = false) throws -> XimalayaDirectAudio {
        if let ret = readInt(root, keys: ["ret"]), ret != 0 {
            throw mapRetError(ret: ret, message: nonEmpty(root.string("msg"), root.object("data").string("msg")))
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

        let isAuthorized = readBool(payload, keys: ["isAuthorized", "is_authorized"])
            ?? readBool(root, keys: ["isAuthorized", "is_authorized"])
        let verdict = XimalayaEntitlementPolicy.evaluate(
            isPaid: isPaid,
            isFree: isFree,
            isAuthorized: isAuthorized,
            userPermission: readBool(payload, keys: ["userPermission", "hasPermission"]) ?? false,
            albumHasBuy: readBool(payload, keys: ["albumHasBuy", "hasBuy"]) ?? false,
            isVipFree: readBool(payload, keys: ["isVipFree", "is_vip_free"]) ?? false,
            hasPlayableURL: !urls.isEmpty,
            isLoggedIn: isLoggedIn
        )
        if let error = verdict.error {
            throw error
        }
        guard let primary = urls.first else {
            let reason = nonEmpty(root.string("msg"), payload.string("msg"))
            throw XimalayaError.noPlayableURL(reason: reason)
        }

        return XimalayaDirectAudio(
            url: primary,
            backupURLs: Array(urls.dropFirst()),
            isPaid: isPaid,
            isFree: isFree,
            isAuthorized: isAuthorized
        )
    }

    // MARK: - Pure Parsers: QR Login & Set-Cookie

    static func parseQrCreateResponse(_ root: JSONObject, now: Date = Date()) throws -> XimalayaQrSession {
        if let ret = readInt(root, keys: ["ret"]), ret != 0 {
            throw mapRetError(ret: ret, message: nonEmpty(root.string("msg")))
        }
        let qrId = firstString(root, keys: ["qrId", "qrid"])
        let img = nonEmpty(root.string("img"))
        guard !qrId.isEmpty, img != nil else {
            throw XimalayaError.invalidResponse
        }
        return XimalayaQrSession(
            sessionToken: UUID(),
            qrId: qrId,
            imageBase64: img,
            qrURL: nil,
            createdAt: now,
            ttl: XimalayaQrLoginEndpoints.defaultTTLSeconds
        )
    }

    /// 从 `HTTPURLResponse.allHeaderFields` 原始头提取 Set-Cookie 增删集合（保留 `removed` 以便会话容器删除失效 Cookie）。
    static func parseSetCookieUpdates(
        _ allHeaderFields: [AnyHashable: Any],
        now: Date = Date()
    ) -> (set: [String: String], removed: Set<String>) {
        var setCookies: [String: String] = [:]
        var removedCookies: Set<String> = []

        func apply(_ parsed: (set: [String: String], removed: Set<String>)) {
            for key in parsed.removed {
                setCookies.removeValue(forKey: key)
                removedCookies.insert(key)
            }
            for (key, value) in parsed.set {
                let k = key.trimmingCharacters(in: .whitespacesAndNewlines)
                let v = value.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !k.isEmpty, !v.isEmpty else { continue }
                removedCookies.remove(k)
                setCookies[k] = v
            }
        }

        for (rawKey, rawValue) in allHeaderFields {
            guard let key = rawKey as? String,
                  key.caseInsensitiveCompare("Set-Cookie") == .orderedSame else { continue }
            if let str = rawValue as? String {
                apply(PlatformCookieUtils.parseSetCookieHeaderString(str, now: now))
            } else if let list = rawValue as? [String] {
                for item in list {
                    apply(PlatformCookieUtils.parseSetCookieHeaderString(item, now: now))
                }
            }
        }
        return (set: setCookies, removed: removedCookies)
    }

    /// 从 `HTTPURLResponse.allHeaderFields` 原始头提取全部有效 Set-Cookie 键值对（支持合并多 Cookie 串）。
    static func parseSetCookieHeaders(_ allHeaderFields: [AnyHashable: Any], now: Date = Date()) -> [String: String] {
        parseSetCookieUpdates(allHeaderFields, now: now).set
    }

    static func extractAuthToken(from cookies: [String: String]) -> String? {
        for key in ["1&_token", "1%26_token"] {
            if let value = cookies[key]?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty {
                return value
            }
        }
        return nil
    }

    static func parseQrPollResponse(
        _ root: JSONObject,
        setCookies: [String: String],
        sessionToken: UUID
    ) -> XimalayaQrPollStatus {
        let ret = readInt(root, keys: ["ret"]) ?? -1
        let msg = nonEmpty(root.string("msg"), root.string("message")) ?? ""
        let lowerMsg = msg.lowercased()

        if ret == 0 {
            guard extractAuthToken(from: setCookies) != nil else {
                return .waiting
            }
            let cookieHeader = PlatformCookieUtils.formatCookieHeader(setCookies)
            return .success(cookieHeader: cookieHeader, sessionToken: sessionToken)
        }

        // 已验证：32000（msg 为空）表示仍在等待扫码，32001 才表示二维码过期。
        if ret == 32000 {
            return .waiting
        }
        if ret == 32001 || msg.contains("过期") || msg.contains("失效") || lowerMsg.contains("expired") {
            return .expired
        }
        if (3001...3008).contains(ret) || ret == 403 {
            return .failed("喜马拉雅触发安全验证，请稍后刷新二维码或使用 Cookie 登录")
        }
        if ret == 429 || ret == 999 {
            return .failed("请求过于频繁，请稍后刷新二维码重试")
        }
        if ret == 1001 {
            return .failed("喜马拉雅服务繁忙，请稍后刷新二维码重试")
        }
        if msg.contains("已扫") || msg.contains("确认") || lowerMsg.contains("scanned") {
            return .scanned
        }
        return .waiting
    }

    static func extractQrPollMetadata(_ root: JSONObject) -> (ret: Int?, msg: String?) {
        (readInt(root, keys: ["ret"]), nonEmpty(root.string("msg"), root.string("message")))
    }

    /// 剥离 `data:image/png;base64,` 前缀并解码二维码图片数据。
    static func decodeQrImageData(from base64: String?) -> Data? {
        guard var raw = base64?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
            return nil
        }
        if let comma = raw.firstIndex(of: ","), raw[..<comma].lowercased().contains("base64") {
            raw = String(raw[raw.index(after: comma)...])
        }
        return Data(base64Encoded: raw, options: .ignoreUnknownCharacters)
    }

    // MARK: - Pure Parsers: Current User / Subscriptions / Liked / Following / Anchor Page

    static func parseCurrentUser(_ root: JSONObject) throws -> XimalayaUserProfile {
        if let ret = readInt(root, keys: ["ret"]) {
            if ret == 401 {
                throw XimalayaError.sessionExpired
            }
            if ret != 200 && ret != 0 {
                throw mapRetError(ret: ret, message: nonEmpty(root.string("msg")))
            }
        }
        let data = root.object("data")
        guard !data.isEmpty else { throw XimalayaError.sessionExpired }
        let uid = firstString(data, keys: ["uid", "id"])
        let isLoginBan = readBool(data, keys: ["isLoginBan"]) ?? false
        guard !uid.isEmpty, uid != "0" else {
            throw XimalayaError.sessionExpired
        }
        let nickname = cleanInlineText(firstString(data, keys: ["nickname", "nickName", "userName"]))
        let avatar = normalizeCoverURL(firstString(data, keys: ["avatar", "coverPath", "headImg", "logoPic", "smallPic", "avatarUrl"]))
        let isVip = readBool(data, keys: ["isVip", "is_vip"]) ?? false
        let vipExpireTime = readInt64(data, keys: ["vipExpireTime"])
        return XimalayaUserProfile(
            uid: uid,
            nickname: nickname,
            avatarURL: avatar,
            isVip: isVip,
            vipExpireTime: vipExpireTime,
            isLoginBan: isLoginBan
        )
    }

    static func parseSubscriptions(
        _ root: JSONObject,
        requestedPage: Int = 1,
        pageSize: Int = 20
    ) throws -> XimalayaSubscriptionsPage {
        try validateAuthRet(root)
        let data = root.object("data")
        guard let rows = data["albumsInfo"] as? [JSONObject] else {
            throw XimalayaError.invalidResponse
        }
        let albums: [XimalayaAlbumSummary] = rows.compactMap { row in
            let id = firstString(row, keys: ["id", "albumId"])
            let title = cleanInlineText(firstString(row, keys: ["title", "albumTitle"]))
            guard !id.isEmpty, !title.isEmpty else { return nil }
            let anchorObj = row.object("anchor")
            let anchorName = cleanInlineText(nonEmpty(
                firstString(anchorObj, keys: ["anchorNickName", "nickname", "anchorName"]),
                firstString(row, keys: ["anchorNickName", "anchorName", "nickname"])
            ) ?? "")
            let anchorUid = nonEmpty(
                firstString(anchorObj, keys: ["anchorUid", "uid", "id"]),
                firstString(row, keys: ["anchorUid", "uid"]),
                extractNumericUid(fromAnchorURL: firstString(row, keys: ["anchorUrl"]))
            )
            let intro = cleanHTMLText(nonEmpty(row.string("description"), row.string("subTitle"))) ?? ""
            let cover = normalizeCoverURL(firstString(row, keys: ["coverPath", "cover"]))
            let trackCount = readInt(row, keys: ["trackCount", "tracks"]) ?? 0
            let playCount = readInt64(row, keys: ["playCount", "play"])
            let isPaid = readBool(row, keys: ["isPaid", "is_paid"]) ?? false
            let isFinished = readBool(row, keys: ["isFinished", "is_finished"]) ?? false
            let categoryTitle = nonEmpty(cleanInlineText(firstString(row, keys: ["categoryTitle"])))
            let lastTitle = nonEmpty(cleanInlineText(firstString(row, keys: ["lastUptrackTitle", "lastTrackTitle"])))
            let lastAt = nonEmpty(firstString(row, keys: ["lastUptrackAtStr", "lastUptrackAt"]))
            return XimalayaAlbumSummary(
                id: id,
                title: title,
                intro: intro,
                coverURL: cover,
                trackCount: trackCount,
                anchorName: anchorName,
                anchorUid: anchorUid,
                categoryTitle: categoryTitle,
                isPaid: isPaid,
                isFinished: isFinished,
                playCount: playCount,
                createdAt: nil,
                updatedAt: lastAt,
                tags: [],
                lastTrackTitle: lastTitle,
                lastUptrackAt: lastAt
            )
        }
        let unique = XimalayaDeduplicator.appendUniqueAlbums(existing: [], incoming: albums)
        let page = readInt(data, keys: ["page", "pageNum"]) ?? requestedPage
        let totalCount = readInt(data, keys: ["totalCount"]) ?? unique.count
        let hasMore = readBool(data, keys: ["hasMore"]) ?? (page * pageSize < totalCount)
        return XimalayaSubscriptionsPage(albums: unique, page: page, totalCount: totalCount, hasMore: hasMore)
    }

    static func parseLikedTracks(
        _ root: JSONObject,
        requestedPage: Int = 1,
        pageSize: Int = 20
    ) throws -> XimalayaLikedTracksPage {
        try validateAuthRet(root)
        let data = root.object("data")
        guard let rows = data["tracksList"] as? [JSONObject] else {
            throw XimalayaError.invalidResponse
        }
        let tracks: [Song] = rows.compactMap { row in
            let id = firstString(row, keys: ["trackId", "id"])
            let title = cleanInlineText(firstString(row, keys: ["trackTitle", "title", "trackName"]))
            guard !id.isEmpty, !title.isEmpty else { return nil }
            let cover = normalizeCoverURL(firstString(row, keys: ["trackCoverPath", "coverPath", "cover"]))
            let duration = readPositiveDouble(row, keys: ["length", "trackLength", "duration"])
                ?? parseDurationString(firstString(row, keys: ["trackDuration"]))
            let albumUrl = firstString(row, keys: ["albumUrl"])
            let albumId = nonEmpty(
                firstString(row, keys: ["albumId", "album_id"]),
                extractNumericAlbumId(fromAlbumURL: albumUrl)
            ) ?? ""
            let albumName = cleanInlineText(firstString(row, keys: ["albumName", "albumTitle"]))
            let anchorName = cleanInlineText(firstString(row, keys: ["anchorName", "nickname"]))
            let anchorId = firstString(row, keys: ["anchorId", "anchorUid", "uid"])
            let isPaid = readBool(row, keys: ["isPaid", "is_paid"]) ?? false
            let isFree = readBool(row, keys: ["isFree", "is_free"])
            let isVipFree = readBool(row, keys: ["isVipFree", "is_vip_free"])

            var raw: [String: String] = [
                "trackId": id,
                "albumId": albumId,
                "anchorId": anchorId,
                "isPaid": isPaid ? "true" : "false"
            ]
            if let isFree { raw["isFree"] = isFree ? "true" : "false" }
            if let isVipFree { raw["isVipFree"] = isVipFree ? "true" : "false" }
            if !albumName.isEmpty { raw["albumName"] = albumName }

            return Song(
                platform: .ximalaya,
                platformId: id,
                title: title,
                artist: anchorName,
                album: albumName.isEmpty ? nil : albumName,
                coverURL: cover,
                duration: duration,
                raw: raw,
                artistId: anchorId.isEmpty ? nil : anchorId
            )
        }
        let unique = XimalayaDeduplicator.appendUniqueSongs(existing: [], incoming: tracks)
        let page = readInt(data, keys: ["pageNum", "page"]) ?? requestedPage
        let totalCount = readInt(data, keys: ["totalCount"]) ?? unique.count
        let hasMore = readBool(data, keys: ["hasMore"]) ?? (page * pageSize < totalCount)
        return XimalayaLikedTracksPage(tracks: unique, page: page, totalCount: totalCount, hasMore: hasMore)
    }

    static func parseFollowingAnchors(
        _ root: JSONObject,
        requestedPage: Int = 1,
        pageSize: Int = 20
    ) throws -> XimalayaFollowingAnchorsPage {
        try validateAuthRet(root)
        let data = root.object("data")
        guard let rows = data["followingsPageInfo"] as? [JSONObject] else {
            throw XimalayaError.invalidResponse
        }
        let anchors: [XimalayaAnchorSummary] = rows.compactMap { row in
            let uid = firstString(row, keys: ["uid", "anchorUid", "id"])
            let nickname = cleanInlineText(firstString(row, keys: ["anchorNickName", "nickname", "name"]))
            guard !uid.isEmpty, !nickname.isEmpty else { return nil }
            let avatar = normalizeCoverURL(firstString(row, keys: ["coverPath", "avatar", "headImg", "logoPic"]))
            let desc = cleanHTMLText(nonEmpty(row.string("description"), row.string("personalSignature"))) ?? ""
            return XimalayaAnchorSummary(
                uid: uid,
                nickname: nickname,
                avatarURL: avatar,
                description: desc,
                albumCount: readInt(row, keys: ["albumCount"]),
                trackCount: readInt(row, keys: ["trackCount"]),
                followerCount: readInt64(row, keys: ["followerCount", "fansCount"]),
                followingCount: readInt64(row, keys: ["followingCount"]),
                isDerivedFromAlbums: false
            )
        }
        let unique = XimalayaDeduplicator.appendUniqueAnchors(existing: [], incoming: anchors)
        let totalCount = readInt(data, keys: ["totalCount"]) ?? unique.count
        let hasMore = requestedPage * pageSize < totalCount
        return XimalayaFollowingAnchorsPage(anchors: unique, page: requestedPage, totalCount: totalCount, hasMore: hasMore)
    }

    static func parseAnchorPage(
        _ root: JSONObject,
        uid: String,
        fallbackAnchor: XimalayaAnchorSummary? = nil,
        requestedPage: Int = 1,
        pageSize: Int = 20
    ) throws -> XimalayaAnchorPage {
        try validateWebRet(root)
        let data = root.object("data")
        let pubPageInfo = data.object("pubPageInfo")
        let rows: [JSONObject] = (pubPageInfo["pubInfoList"] as? [JSONObject])
            ?? (data["pubInfoList"] as? [JSONObject])
            ?? (data["albumList"] as? [JSONObject])
            ?? []
        let totalCount = readInt(pubPageInfo, keys: ["totalCount"])
            ?? readInt(data, keys: ["totalCount"])
            ?? rows.count

        // 主播资料容错：从 data / userInfo / anchorInfo 提取，取不到则使用传入锚点信息，绝不编造。
        let userInfo = !data.object("userInfo").isEmpty ? data.object("userInfo")
            : (!data.object("anchorInfo").isEmpty ? data.object("anchorInfo") : data)

        let parsedName = cleanInlineText(nonEmpty(
            firstString(userInfo, keys: ["anchorNickName", "nickname", "nickName", "name"]),
            firstString(data, keys: ["anchorNickName", "nickname"]),
            rows.first.map { firstString($0, keys: ["anchorNickName", "anchorName"]) }
        ) ?? "")
        let nickname = !parsedName.isEmpty ? parsedName : (fallbackAnchor?.nickname ?? "喜马拉雅主播")
        let avatar = normalizeCoverURL(nonEmpty(
            firstString(userInfo, keys: ["coverPath", "avatar", "headImg", "logoPic", "smallPic"]),
            firstString(data, keys: ["coverPath", "avatar"])
        )) ?? fallbackAnchor?.avatarURL
        let description = cleanHTMLText(nonEmpty(
            userInfo.string("personalSignature"),
            userInfo.string("description"),
            userInfo.string("intro"),
            data.string("description")
        )) ?? fallbackAnchor?.description ?? ""
        let followerCount = readInt64(userInfo, keys: ["followerCount", "fansCount", "followers"])
            ?? readInt64(data, keys: ["followerCount", "fansCount"])
            ?? fallbackAnchor?.followerCount
        let followingCount = readInt64(userInfo, keys: ["followingCount", "followings"])
            ?? fallbackAnchor?.followingCount
        let albumCount = readInt(userInfo, keys: ["albumCount"])
            ?? (totalCount > 0 ? totalCount : fallbackAnchor?.albumCount)
        let trackCount = readInt(userInfo, keys: ["trackCount"]) ?? fallbackAnchor?.trackCount

        let anchor = XimalayaAnchorSummary(
            uid: uid,
            nickname: nickname,
            avatarURL: avatar,
            description: description,
            albumCount: albumCount,
            trackCount: trackCount,
            followerCount: followerCount,
            followingCount: followingCount,
            isDerivedFromAlbums: false
        )

        let albums: [XimalayaAlbumSummary] = rows.compactMap { row in
            let id = firstString(row, keys: ["id", "albumId"])
            let title = cleanInlineText(firstString(row, keys: ["title", "albumTitle"]))
            guard !id.isEmpty, !title.isEmpty else { return nil }
            let intro = cleanHTMLText(nonEmpty(row.string("description"), row.string("subTitle"))) ?? ""
            let cover = normalizeCoverURL(firstString(row, keys: ["coverPath", "cover"]))
            let trackCount = readInt(row, keys: ["trackCount", "tracks"]) ?? 0
            let playCount = readInt64(row, keys: ["playCount", "play"])
            let isPaid = readBool(row, keys: ["isPaid", "is_paid"]) ?? false
            let isFinished = readBool(row, keys: ["isFinished", "is_finished"]) ?? false
            let rowAnchor = cleanInlineText(nonEmpty(firstString(row, keys: ["anchorNickName", "anchorName"]), nickname) ?? nickname)
            return XimalayaAlbumSummary(
                id: id,
                title: title,
                intro: intro,
                coverURL: cover,
                trackCount: trackCount,
                anchorName: rowAnchor,
                anchorUid: uid,
                categoryTitle: nonEmpty(cleanInlineText(firstString(row, keys: ["categoryTitle"]))),
                isPaid: isPaid,
                isFinished: isFinished,
                playCount: playCount,
                createdAt: nil,
                updatedAt: nil,
                tags: [],
                lastTrackTitle: nil,
                lastUptrackAt: nil
            )
        }
        let uniqueAlbums = XimalayaDeduplicator.appendUniqueAlbums(existing: [], incoming: albums)
        // 接口一次返回首批专辑：按 page/pageSize 本地切片，hasMore 仅当本地仍有未展示项。
        // totalCount 可能大于实际返回数（接口截断），此时不假装还能续页。
        let safePageSize = max(1, pageSize)
        let start = max(0, (requestedPage - 1) * safePageSize)
        let slice: [XimalayaAlbumSummary] = start < uniqueAlbums.count
            ? Array(uniqueAlbums[start..<min(uniqueAlbums.count, start + safePageSize)])
            : []
        let hasMore = start + slice.count < uniqueAlbums.count
        return XimalayaAnchorPage(
            anchor: anchor,
            albums: slice,
            totalCount: totalCount,
            page: requestedPage,
            hasMore: hasMore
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
            .replacingOccurrences(of: "&#39;", with: "'")
            .replacingOccurrences(of: #"\n{3,}"#, with: "\n\n", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return stripped.isEmpty ? nil : stripped
    }

    static func extractNumericUid(fromAnchorURL raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        guard let regex = try? NSRegularExpression(pattern: #"zhubo/(\d+)"#, options: [.caseInsensitive]),
              let match = regex.firstMatch(in: trimmed, range: NSRange(trimmed.startIndex..., in: trimmed)),
              match.numberOfRanges >= 2,
              let range = Range(match.range(at: 1), in: trimmed) else {
            return nil
        }
        return String(trimmed[range])
    }

    static func extractNumericAlbumId(fromAlbumURL raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        guard let regex = try? NSRegularExpression(pattern: #"album/(\d+)"#, options: [.caseInsensitive]),
              let match = regex.firstMatch(in: trimmed, range: NSRange(trimmed.startIndex..., in: trimmed)),
              match.numberOfRanges >= 2,
              let range = Range(match.range(at: 1), in: trimmed) else {
            return nil
        }
        return String(trimmed[range])
    }

    // MARK: - Private Validation & Row Parsing

    private static func mapRetError(ret: Int, message: String?) -> XimalayaError {
        switch ret {
        case 401: return .sessionExpired
        case 50: return .notLoggedIn
        case 999, 429: return .rateLimited(ret: ret)
        case 1001: return .serverBusy(ret: ret)
        case -3: return .trackUnavailable
        default: return .apiError(ret: ret, message: message)
        }
    }

    private static func validateWebRet(_ root: JSONObject) throws {
        if let ret = readInt(root, keys: ["ret"]), ret != 200 && ret != 0 {
            let message = nonEmpty(root.string("msg"), root.object("data").string("msg"))
            throw mapRetError(ret: ret, message: message)
        }
    }

    private static func validateAuthRet(_ root: JSONObject) throws {
        if let ret = readInt(root, keys: ["ret"]), ret != 200 && ret != 0 {
            let message = nonEmpty(root.string("msg"), root.object("data").string("msg"))
            throw mapRetError(ret: ret, message: message)
        }
    }

    private static func validateSearchRoot(_ root: JSONObject) throws -> JSONObject {
        let data = root.object("data")
        let reason = data.string("reason")
        if reason.lowercased().contains("risk") {
            throw XimalayaError.riskControl
        }
        try validateWebRet(root)
        return data
    }

    private static func searchResponseObject(in root: JSONObject, data: JSONObject) -> JSONObject {
        let resultResp = data.object("result").object("response")
        if !resultResp.isEmpty { return resultResp }
        let resp = data.object("response")
        if !resp.isEmpty { return resp }
        let track = data.object("track")
        if !track.isEmpty { return track }
        let album = data.object("album")
        if !album.isEmpty { return album }
        let user = data.object("user")
        if !user.isEmpty { return user }
        return data.isEmpty ? root : data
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

    private static func firstAlbumArray(in root: JSONObject, data: JSONObject) -> [JSONObject]? {
        if let docs = data.object("album")["docs"] as? [JSONObject] { return docs }
        if let docs = data.object("result").object("response")["docs"] as? [JSONObject] { return docs }
        if let docs = data.object("response")["docs"] as? [JSONObject] { return docs }
        if let docs = data["docs"] as? [JSONObject] { return docs }
        if let albums = data["albums"] as? [JSONObject] { return albums }
        if let docs = root["docs"] as? [JSONObject] { return docs }
        return nil
    }

    private static func firstAnchorArray(in root: JSONObject, data: JSONObject) -> [JSONObject]? {
        if let docs = data.object("user")["docs"] as? [JSONObject] { return docs }
        if let docs = data.object("anchor")["docs"] as? [JSONObject] { return docs }
        if let docs = data.object("result").object("response")["docs"] as? [JSONObject] { return docs }
        if let docs = data.object("response")["docs"] as? [JSONObject] { return docs }
        if let docs = data["docs"] as? [JSONObject] { return docs }
        if let users = data["users"] as? [JSONObject] { return users }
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
        let anchorId = firstString(row, keys: ["uid", "anchor_id", "anchorId", "anchorUid"])
        let cover = normalizeCoverURL(firstString(row, keys: ["coverPath", "cover_path", "cover", "trackCoverPath", "pic"]))
        let duration = readPositiveDouble(row, keys: ["duration"])
        let isPaid = readBool(row, keys: ["isPaid", "is_paid"]) ?? false
        let isFree = readBool(row, keys: ["isFree", "is_free"])
        let isVipFree = readBool(row, keys: ["isVipFree", "is_vip_free"])

        var raw: [String: String] = [
            "trackId": id,
            "albumId": albumId,
            "anchorId": anchorId,
            "isPaid": isPaid ? "true" : "false"
        ]
        if let isFree { raw["isFree"] = isFree ? "true" : "false" }
        if let isVipFree { raw["isVipFree"] = isVipFree ? "true" : "false" }
        if !album.isEmpty { raw["albumName"] = album }
        let intro = cleanInlineText(firstString(row, keys: ["intro"]))
        if !intro.isEmpty { raw["intro"] = intro }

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

    private static func parseSearchAlbumRow(_ row: JSONObject) -> XimalayaAlbumSummary? {
        let id = firstString(row, keys: ["id", "albumId", "album_id"])
        let title = cleanInlineText(firstString(row, keys: ["title", "albumTitle", "album_title"]))
        guard !id.isEmpty, !title.isEmpty else { return nil }

        let intro = cleanHTMLText(nonEmpty(row.string("intro"), row.string("description"))) ?? ""
        let cover = normalizeCoverURL(firstString(row, keys: ["cover_path", "coverPath", "cover"]))
        let trackCount = readInt(row, keys: ["tracks", "trackCount", "track_count"]) ?? 0
        let anchorName = cleanInlineText(firstString(row, keys: ["nickname", "anchorName", "anchorNickName"]))
        let anchorUrl = firstString(row, keys: ["anchorUrl", "anchor_url"])
        let anchorUid = nonEmpty(
            firstString(row, keys: ["uid", "anchor_id", "anchorUid", "anchorId"]),
            extractNumericUid(fromAnchorURL: anchorUrl)
        )
        let categoryTitle = nonEmpty(cleanInlineText(firstString(row, keys: ["category_title", "categoryTitle"])))
        let isPaid = readBool(row, keys: ["is_paid", "isPaid"]) ?? false
        let isFinished = readBool(row, keys: ["is_finished", "isFinished"])
            ?? (readInt(row, keys: ["serialState", "serial_state"]) == 2)
        let playCount = readInt64(row, keys: ["play", "playCount", "play_count"])
        let createdAt = nonEmpty(firstString(row, keys: ["created_at", "createdAt"]))
        let updatedAt = nonEmpty(firstString(row, keys: ["updated_at", "updatedAt"]))

        return XimalayaAlbumSummary(
            id: id,
            title: title,
            intro: intro,
            coverURL: cover,
            trackCount: trackCount,
            anchorName: anchorName,
            anchorUid: anchorUid,
            categoryTitle: categoryTitle,
            isPaid: isPaid,
            isFinished: isFinished,
            playCount: playCount,
            createdAt: createdAt,
            updatedAt: updatedAt,
            tags: parseTags(row["tags"]),
            lastTrackTitle: nil,
            lastUptrackAt: updatedAt
        )
    }

    private static func parseSearchAnchorRow(_ row: JSONObject) -> XimalayaAnchorSummary? {
        let uid = firstString(row, keys: ["uid", "id", "anchorUid", "anchor_id"])
        let nickname = cleanInlineText(firstString(row, keys: ["nickname", "anchorNickName", "anchor_name", "name"]))
        guard !uid.isEmpty, !nickname.isEmpty else { return nil }
        let avatar = normalizeCoverURL(firstString(row, keys: ["coverPath", "cover_path", "avatar", "logoPic", "smallPic", "headImg"]))
        let desc = cleanHTMLText(nonEmpty(row.string("description"), row.string("personalSignature"), row.string("intro"))) ?? ""
        return XimalayaAnchorSummary(
            uid: uid,
            nickname: nickname,
            avatarURL: avatar,
            description: desc,
            albumCount: readInt(row, keys: ["albumCount", "albums_counts", "album_count"]),
            trackCount: readInt(row, keys: ["trackCount", "tracks_counts", "track_count"]),
            followerCount: readInt64(row, keys: ["followerCount", "followers_counts", "fansCount", "fans_count"]),
            followingCount: readInt64(row, keys: ["followingCount", "followings_counts"]),
            isDerivedFromAlbums: false
        )
    }

    private static func parseTags(_ raw: Any?) -> [String] {
        if let arr = raw as? [String] {
            return arr.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        }
        if let str = raw as? String {
            return str.split(whereSeparator: { $0 == "," || $0 == "，" || $0 == " " })
                .map { String($0).trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
        }
        return []
    }

    private static func parseDurationString(_ raw: String) -> TimeInterval? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let parts = trimmed.split(separator: ":").compactMap { Double($0) }
        guard !parts.isEmpty else { return nil }
        let total = parts.reduce(0.0) { $0 * 60 + $1 }
        return total > 0 ? total : nil
    }

    private static func cleanInlineText(_ text: String) -> String {
        text.replacingOccurrences(of: "&nbsp;", with: " ")
            .replacingOccurrences(of: "&amp;", with: "&")
            .replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">")
            .replacingOccurrences(of: "&quot;", with: "\"")
            .replacingOccurrences(of: "&#39;", with: "'")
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

    private static func readInt64(_ dict: JSONObject, keys: [String]) -> Int64? {
        for key in keys {
            guard let raw = dict[key], !(raw is NSNull) else { continue }
            if let num = raw as? NSNumber, CFGetTypeID(num) != CFBooleanGetTypeID() {
                return num.int64Value
            }
            if let str = raw as? String, let val = Int64(str.trimmingCharacters(in: .whitespacesAndNewlines)) {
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

// MARK: - Session-Scoped QR Login Client (Isolated Ephemeral Cookie Container, No Delegate Leak)

/// 喜马拉雅扫码会话级客户端：
/// - 在单次 `gen -> check` 周期内复用隔离内存 Cookie 容器（仅向 `passport.ximalaya.com` 回传）；
/// - 使用无自定义 delegate 的 ephemeral `URLSession`，无 delegate 循环引用，且在 `invalidate()` 时强制 `invalidateAndCancel()`；
/// - 同步处理 `Set-Cookie` 的增删（`parsed.set` 与 `parsed.removed`）；
/// - 绝不在发请求前按本地 TTL 短路判过期，所有状态均以服务端返回为权威。
actor XimalayaQrSessionClient {
    private static let passportHost = "passport.ximalaya.com"

    private let session: URLSession
    private var cookieStore: [String: String] = [:]
    private(set) var isInvalidated = false

    init(session: URLSession? = nil) {
        self.session = session ?? XimalayaClient.makeQrURLSession()
    }

    func invalidate() {
        isInvalidated = true
        cookieStore.removeAll()
        session.invalidateAndCancel()
    }

    func currentCookies() -> [String: String] {
        cookieStore
    }

    func currentCookieKeys() -> [String] {
        cookieStore.keys.sorted()
    }

    func currentCookieHeader(for url: URL) -> String? {
        guard !isInvalidated,
              url.host?.lowercased() == Self.passportHost,
              !cookieStore.isEmpty else {
            return nil
        }
        let header = PlatformCookieUtils.formatCookieHeader(cookieStore)
        return header.isEmpty ? nil : header
    }

    func applySetCookieUpdates(_ updates: (set: [String: String], removed: Set<String>)) {
        guard !isInvalidated else { return }
        for key in updates.removed {
            cookieStore.removeValue(forKey: key)
        }
        cookieStore = PlatformCookieUtils.mergeCookies(cookieStore, with: updates.set)
    }

    func createQrSession() async throws -> (session: XimalayaQrSession, httpStatus: Int, setCookieKeys: [String]) {
        try Task.checkCancellation()
        guard !isInvalidated else { throw XimalayaError.qrInvalidSession }
        guard let url = URL(string: XimalayaQrLoginEndpoints.generateURL) else {
            throw XimalayaError.invalidResponse
        }

        var request = URLRequest(url: url, timeoutInterval: 15)
        var headers: [String: String] = [
            "User-Agent": XimalayaClient.mobileUserAgent,
            "Referer": "https://passport.ximalaya.com/",
            "Accept": "application/json, text/plain, */*"
        ]
        if let cookieHeader = currentCookieHeader(for: url) {
            headers["Cookie"] = cookieHeader
        }
        request.allHTTPHeaderFields = headers

        let (data, response): (Data, URLResponse)
        do {
            (data, response) = try await session.data(for: request)
        } catch is CancellationError {
            throw CancellationError()
        } catch let urlError as URLError {
            throw urlError
        } catch {
            throw XimalayaError.networkError(error.localizedDescription)
        }

        guard let http = response as? HTTPURLResponse else {
            throw XimalayaError.networkError("HTTP 异常")
        }
        let updates = XimalayaClient.parseSetCookieUpdates(http.allHeaderFields)
        applySetCookieUpdates(updates)
        let setKeys = Array(updates.set.keys).sorted()

        guard (200...299).contains(http.statusCode) else {
            if http.statusCode == 429 {
                throw XimalayaError.rateLimited(ret: 429)
            }
            if http.statusCode == 403 {
                throw XimalayaError.riskControl
            }
            throw XimalayaError.networkError("HTTP \(http.statusCode)")
        }
        guard let root = try? JSONSerialization.jsonObject(with: data) as? JSONObject else {
            throw XimalayaError.invalidResponse
        }
        let qrSession = try XimalayaClient.parseQrCreateResponse(root)
        return (session: qrSession, httpStatus: http.statusCode, setCookieKeys: setKeys)
    }

    func pollQrSession(
        _ qrSession: XimalayaQrSession,
        nowMs: Int64 = Int64(Date().timeIntervalSince1970 * 1000)
    ) async throws -> XimalayaQrPollResult {
        try Task.checkCancellation()
        guard !isInvalidated else { throw XimalayaError.qrInvalidSession }
        let checkURLStr = "\(XimalayaQrLoginEndpoints.checkBaseURL)/\(encoded(qrSession.qrId))/\(nowMs)"
        guard let url = URL(string: checkURLStr) else {
            throw XimalayaError.invalidResponse
        }

        var request = URLRequest(url: url, timeoutInterval: 15)
        var headers: [String: String] = [
            "User-Agent": XimalayaClient.mobileUserAgent,
            "Referer": "https://passport.ximalaya.com/",
            "Accept": "application/json, text/plain, */*"
        ]
        if let cookieHeader = currentCookieHeader(for: url) {
            headers["Cookie"] = cookieHeader
        }
        request.allHTTPHeaderFields = headers

        let (data, response): (Data, URLResponse)
        do {
            (data, response) = try await session.data(for: request)
        } catch is CancellationError {
            throw CancellationError()
        } catch let urlError as URLError {
            throw urlError
        } catch {
            throw XimalayaError.networkError(error.localizedDescription)
        }

        guard let http = response as? HTTPURLResponse else {
            throw XimalayaError.networkError("HTTP 异常")
        }
        let updates = XimalayaClient.parseSetCookieUpdates(http.allHeaderFields)
        applySetCookieUpdates(updates)
        let setKeys = Array(updates.set.keys).sorted()

        if http.statusCode == 403 || http.statusCode == 429 {
            let status = XimalayaClient.parseQrPollResponse(
                ["ret": http.statusCode, "msg": "HTTP \(http.statusCode)"],
                setCookies: cookieStore,
                sessionToken: qrSession.sessionToken
            )
            return XimalayaQrPollResult(
                status: status,
                httpStatus: http.statusCode,
                ret: http.statusCode,
                msg: "HTTP \(http.statusCode)",
                setCookieKeys: setKeys,
                transportError: nil
            )
        }

        guard (200...299).contains(http.statusCode) else {
            throw XimalayaError.networkError("HTTP \(http.statusCode)")
        }
        guard let root = try? JSONSerialization.jsonObject(with: data) as? JSONObject else {
            throw XimalayaError.invalidResponse
        }
        let meta = XimalayaClient.extractQrPollMetadata(root)
        let status = XimalayaClient.parseQrPollResponse(
            root,
            setCookies: cookieStore,
            sessionToken: qrSession.sessionToken
        )
        return XimalayaQrPollResult(
            status: status,
            httpStatus: http.statusCode,
            ret: meta.ret,
            msg: meta.msg,
            setCookieKeys: setKeys,
            transportError: nil
        )
    }
}
