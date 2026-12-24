import XCTest
@testable import Echo

final class PlatformAccountTests: XCTestCase {

    // MARK: - Pagination Decision (QQ 499 Lesson)

    func testPaginationContinuesWhenShortPageStillBelowTotal() {
        // QQ "我喜欢" 499 scenario: pageSize=200, server returns 199, total=499 -> must continue
        let decision = PlatformPagination.evaluate(
            collectedCount: 199,
            rawPageCount: 199,
            totalCount: 499,
            hasMore: nil,
            pageSize: 200
        )
        XCTAssertEqual(decision, .continueNext)
    }

    func testPaginationCompletesWhenAlignedWithTotal() {
        let decision = PlatformPagination.evaluate(
            collectedCount: 499,
            rawPageCount: 100,
            totalCount: 499,
            hasMore: nil,
            pageSize: 200
        )
        XCTAssertEqual(decision, .complete)
    }

    func testPaginationReportsIncompleteOnEmptyPageBeforeTotal() {
        let decision = PlatformPagination.evaluate(
            collectedCount: 199,
            rawPageCount: 0,
            totalCount: 499,
            hasMore: nil,
            pageSize: 200
        )
        XCTAssertEqual(decision, .incomplete(loaded: 199, total: 499))
    }

    func testPaginationStopsOnHasMoreFalseWhenTotalUnknown() {
        XCTAssertEqual(
            PlatformPagination.evaluate(collectedCount: 50, rawPageCount: 50, totalCount: nil, hasMore: false, pageSize: 50),
            .complete
        )
        XCTAssertEqual(
            PlatformPagination.evaluate(collectedCount: 50, rawPageCount: 50, totalCount: nil, hasMore: true, pageSize: 50),
            .continueNext
        )
        XCTAssertEqual(
            PlatformPagination.evaluate(collectedCount: 50, rawPageCount: 0, totalCount: nil, hasMore: true, pageSize: 50),
            .complete
        )
    }

    func testNeteaseBatchPaginationDetectsTrackIdsLessThanTrackCountAndEmptyPage() {
        // trackIds.count == 10, trackCount == 500: after last batch, hasMoreBatches == false -> incomplete
        XCTAssertEqual(
            PlatformPagination.evaluateNeteaseBatch(
                collectedCount: 10,
                rawSongsCount: 10,
                expectedTotal: 500,
                hasMoreBatches: false
            ),
            .incomplete(loaded: 10, total: 500)
        )
        // Empty songs response before expectedTotal -> incomplete
        XCTAssertEqual(
            PlatformPagination.evaluateNeteaseBatch(
                collectedCount: 200,
                rawSongsCount: 0,
                expectedTotal: 500,
                hasMoreBatches: true
            ),
            .incomplete(loaded: 200, total: 500)
        )
        // Aligned with expectedTotal -> complete
        XCTAssertEqual(
            PlatformPagination.evaluateNeteaseBatch(
                collectedCount: 500,
                rawSongsCount: 100,
                expectedTotal: 500,
                hasMoreBatches: false
            ),
            .complete
        )
    }

    func testQqSongTitleOnlyAppendsVersionLabel() {
        XCTAssertEqual(QqMusicAccountAPI.qqSongTitle("Song A", subtitle: "Live"), "Song A (Live)")
        XCTAssertEqual(QqMusicAccountAPI.qqSongTitle("Song A", subtitle: "（现场版）"), "Song A (现场版)")
        XCTAssertEqual(QqMusicAccountAPI.qqSongTitle("Song A", subtitle: "新歌首发"), "Song A")
        XCTAssertEqual(QqMusicAccountAPI.qqSongTitle("Song A (Live)", subtitle: "Live"), "Song A (Live)")
    }

    func testAppendUniqueDetectsDuplicatePage() {
        let s1 = Song(platform: .qq, platformId: "m1", title: "A", artist: "X", album: nil, coverURL: nil, duration: nil, raw: [:])
        let s2 = Song(platform: .qq, platformId: "m2", title: "B", artist: "Y", album: nil, coverURL: nil, duration: nil, raw: [:])
        var existing: [Song] = []
        var seen = Set<String>()

        XCTAssertEqual(PlatformPagination.appendUnique(into: &existing, seenIds: &seen, incoming: [s1, s2]), 2)
        // Repeating the same page must yield added == 0
        XCTAssertEqual(PlatformPagination.appendUnique(into: &existing, seenIds: &seen, incoming: [s1, s2]), 0)
        XCTAssertEqual(existing.count, 2)
    }

    // MARK: - Cookie Utilities

    func testCookieParseAndMerge() {
        let parsed = PlatformCookieUtils.parseCookieHeader("Cookie: MUSIC_U=abc123; __csrf=xyz; empty=")
        XCTAssertEqual(parsed["MUSIC_U"], "abc123")
        XCTAssertEqual(parsed["__csrf"], "xyz")
        XCTAssertNil(parsed["empty"])

        let merged = PlatformCookieUtils.mergeCookies(parsed, with: ["__csrf": "new_csrf", "os": "pc"])
        XCTAssertEqual(merged["MUSIC_U"], "abc123")
        XCTAssertEqual(merged["__csrf"], "new_csrf")
        XCTAssertEqual(merged["os"], "pc")
    }

    func testSetCookieCombinedHeaderParsingHandlesExpiresCommasAndMaxAgeZero() {
        let combined =
            "SESSDATA=abc%2Cdef; Domain=.bilibili.com; Expires=Sun, 20 Jun 2027 02:00:00 GMT; Path=/; HttpOnly; Secure, " +
            "bili_jct=csrf_token_123; Domain=.bilibili.com; Expires=Sun, 20 Jun 2027 02:00:00 GMT; Path=/, " +
            "old_cookie=deleted; Path=/; Max-Age=0, " +
            "expired_cookie=stale; Expires=Thu, 01 Jan 1970 00:00:00 GMT; Path=/, " +
            "past_cookie=oldval; Expires=Mon, 01 Jan 2024 00:00:00 GMT; Path=/"
        let result = PlatformCookieUtils.parseSetCookieHeaderString(combined)
        XCTAssertEqual(result.set["SESSDATA"], "abc%2Cdef")
        XCTAssertEqual(result.set["bili_jct"], "csrf_token_123")
        XCTAssertNil(result.set["old_cookie"])
        XCTAssertNil(result.set["expired_cookie"])
        XCTAssertNil(result.set["past_cookie"])
        XCTAssertTrue(result.removed.contains("old_cookie"))
        XCTAssertTrue(result.removed.contains("expired_cookie"))
        XCTAssertTrue(result.removed.contains("past_cookie"))

        // Duplicate cookie name with both expired (clearing old domain) and valid entries must keep valid value
        let dupExpiredFirst =
            "p_skey=; Domain=.qq.com; Expires=Thu, 01 Jan 1970 00:00:00 GMT; Path=/, " +
            "p_skey=VALID_PSKEY_123; Domain=graph.qq.com; Path=/"
        let r1 = PlatformCookieUtils.parseSetCookieHeaderString(dupExpiredFirst)
        XCTAssertEqual(r1.set["p_skey"], "VALID_PSKEY_123")
        XCTAssertFalse(r1.removed.contains("p_skey"))

        let dupValidFirst =
            "MUSIC_U=VALID_MUSIC_U_456; Domain=.music.163.com; Path=/, " +
            "MUSIC_U=; Domain=music.163.com; Max-Age=0; Path=/"
        let r2 = PlatformCookieUtils.parseSetCookieHeaderString(dupValidFirst)
        XCTAssertEqual(r2.set["MUSIC_U"], "VALID_MUSIC_U_456")
        XCTAssertFalse(r2.removed.contains("MUSIC_U"))
    }

    // MARK: - Netease Crypto & Parsers

    func testNeteaseWeApiEncryptKnownAnswerVector() throws {
        // Independently verified against Python + OpenSSL AES-128-CBC + RSA-1024 modPow
        let payload: [String: Any] = ["id": 12345, "type": 1]
        let fixedKey = "0123456789abcdef"
        let enc = try NeteaseCrypto.weApiEncrypt(payload: payload, secretKey: fixedKey)

        XCTAssertEqual(
            enc["params"],
            "Y0HGDdsJLeIumLqZt94JVcilFotSNWMdK/XYDmbX4LieHriHJk8Yn5ot9MQ4h/0J"
        )
        XCTAssertEqual(
            enc["encSecKey"],
            "35701388baf89fed412e11269b9c76625d095ecaf17f03fa018abe19ea2d38b9" +
            "49debf242ee39a71ca1f6cda71b1b86a45aa909ee27f7e78e267d34e732f0de9" +
            "48206c3340a788d0003372183e2f753c1f78b66ac23d134ac1fc9b993156520e" +
            "a826b8aa89a962d4491b4b8d7e08738e1da9b07aa39bf4a7ef0b1c210728cd52"
        )
    }

    func testNeteaseHasLoginAndPlaylistClassification() {
        XCTAssertTrue(NeteaseAccountAPI.hasLogin(cookieHeader: "MUSIC_U=valid_token; os=pc"))
        XCTAssertFalse(NeteaseAccountAPI.hasLogin(cookieHeader: "__csrf=only_csrf"))

        let liked = NeteaseAccountAPI.parsePlaylist([
            "id": 1001,
            "name": "我喜欢的音乐",
            "specialType": 5,
            "subscribed": false,
            "trackCount": 42
        ], isFirstOverall: true)
        XCTAssertEqual(liked?.kind, .liked)
        XCTAssertEqual(liked?.songCount, 42)

        let collected = NeteaseAccountAPI.parsePlaylist([
            "id": 1002,
            "name": "收藏歌单",
            "subscribed": true,
            "trackCount": 15
        ])
        XCTAssertEqual(collected?.kind, .collected)

        let created = NeteaseAccountAPI.parsePlaylist([
            "id": 1003,
            "name": "自建歌单",
            "subscribed": false,
            "trackCount": 8
        ])
        XCTAssertEqual(created?.kind, .created)
    }

    func testNeteaseQrPollParsingAndCredentialCookieMerge() {
        let waiting = NeteaseQrLoginClient.parseQrPollResponse(["code": 801, "message": "等待扫码"])
        XCTAssertEqual(waiting.code, 801)

        let scanned = NeteaseQrLoginClient.parseQrPollResponse(["code": 802, "message": "待确认"])
        XCTAssertEqual(scanned.code, 802)

        let expired = NeteaseQrLoginClient.parseQrPollResponse(["code": 800, "message": "二维码不存在或已过期"])
        XCTAssertEqual(expired.code, 800)

        let confirmed = NeteaseQrLoginClient.parseQrPollResponse([
            "code": 803,
            "message": "授权登录成功",
            "cookie": "MUSIC_U=body_token; __csrf=body_csrf"
        ])
        XCTAssertEqual(confirmed.code, 803)
        XCTAssertEqual(confirmed.bodyCookie, "MUSIC_U=body_token; __csrf=body_csrf")

        // Mirrors NeteaseQrLoginClientTest.kt: refresh token fallback & preserving existing MUSIC_U
        let fromRefresh = NeteaseQrLoginClient.mergeQrCredentialCookies(
            cookies: ["__csrf": "csrf-token"],
            refreshToken: "refresh-token"
        )
        XCTAssertEqual(fromRefresh["MUSIC_U"], "refresh-token")
        XCTAssertEqual(fromRefresh["__csrf"], "csrf-token")

        let preserved = NeteaseQrLoginClient.mergeQrCredentialCookies(
            cookies: ["MUSIC_U": "cookie-token"],
            refreshToken: "refresh-token"
        )
        XCTAssertEqual(preserved["MUSIC_U"], "cookie-token")

        let fromBody = NeteaseQrLoginClient.mergeQrCredentialCookies(
            cookies: [:],
            refreshToken: "",
            bodyCookie: "MUSIC_U=body-token; __csrf=c1"
        )
        XCTAssertEqual(fromBody["MUSIC_U"], "body-token")
        XCTAssertEqual(fromBody["__csrf"], "c1")

        let fromSetCookieBody = NeteaseQrLoginClient.mergeQrCredentialCookies(
            cookies: [:],
            refreshToken: "",
            bodyCookie: "MUSIC_U=real-music-u; Max-Age=1296000; Expires=Sat, 09 Jan 2027 00:00:00 GMT; Path=/; Domain=.music.163.com; HttpOnly;; __csrf=real-csrf; Max-Age=1296010; Path=/;; MUSIC_U=deleted; Max-Age=0; Path=/api"
        )
        XCTAssertEqual(fromSetCookieBody["MUSIC_U"], "real-music-u")
        XCTAssertEqual(fromSetCookieBody["__csrf"], "real-csrf")
        XCTAssertNil(fromSetCookieBody["Max-Age"])
        XCTAssertNil(fromSetCookieBody["Expires"])
        XCTAssertNil(fromSetCookieBody["Path"])
        XCTAssertNil(fromSetCookieBody["Domain"])
    }

    // MARK: - QQ Music Known Vectors (from QqMusicQrLoginClientTest.kt)

    func testQqHash33AndGtk() {
        XCTAssertEqual(QqMusicQrLoginClient.hash33("abc"), 108966)
        XCTAssertEqual(QqMusicQrLoginClient.hash33(""), 0)
        XCTAssertEqual(QqMusicQrLoginClient.hash33("qrsig_overflow_test_123456"), 82766412)
        XCTAssertEqual(QqMusicQrLoginClient.computeGtk(""), 5381)
        XCTAssertEqual(QqMusicQrLoginClient.computeGtk("a"), 177670)
        XCTAssertEqual(QqMusicQrLoginClient.computeGtk("p_skey_overflow_test_123456"), 915067030)
        XCTAssertEqual(QqMusicAuthBundle.parseNumericUin("-1"), 0)
        XCTAssertEqual(QqMusicAuthBundle.parseNumericUin("wx_openid_123"), 0)
        XCTAssertEqual(QqMusicAuthBundle.parseNumericUin("o987654321"), 987654321)
    }

    func testQqLoginPayloadsContainExpectedFields() throws {
        let qqPayload = QqMusicQrLoginClient.buildQqLoginPayload(oauthCode: "OAUTH_123")
        let qqObj = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(qqPayload.utf8)) as? [String: Any])
        let qqReq = try XCTUnwrap(qqObj["req"] as? [String: Any])
        XCTAssertEqual(qqReq["module"] as? String, "QQConnectLogin.LoginServer")
        XCTAssertEqual(qqReq["method"] as? String, "QQLogin")
        XCTAssertEqual((qqReq["param"] as? [String: Any])?["code"] as? String, "OAUTH_123")

        let wxPayload = QqMusicQrLoginClient.buildWxLoginPayload(wxCode: "WX_456")
        let wxObj = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(wxPayload.utf8)) as? [String: Any])
        let wxComm = try XCTUnwrap(wxObj["comm"] as? [String: Any])
        let wxReq = try XCTUnwrap(wxObj["req"] as? [String: Any])
        XCTAssertEqual(wxComm["tmeAppID"] as? String, "qqmusic")
        XCTAssertEqual(wxReq["module"] as? String, "music.login.LoginServer")
        XCTAssertEqual(wxReq["method"] as? String, "Login")
        XCTAssertEqual((wxReq["param"] as? [String: Any])?["code"] as? String, "WX_456")
        XCTAssertEqual((wxReq["param"] as? [String: Any])?["loginMode"] as? Int, 2)
    }

    func testQqProfileDataInfoExtractionAndSongsPageParsing() throws {
        let profileData: [String: Any] = [
            "info": [
                "nick": "EchoQQ",
                "headUrl": "http://q.qlogo.cn/head.jpg"
            ] as [String: Any]
        ]
        let extracted = QqMusicAccountAPI.extractProfileFields(from: profileData)
        XCTAssertEqual(extracted.nickname, "EchoQQ")
        XCTAssertEqual(extracted.avatar, "https://q.qlogo.cn/head.jpg")

        let songsData: [String: Any] = [
            "total_song_num": 0,
            "dirinfo": ["songnum": 499] as [String: Any],
            "songlist": [
                [
                    "id": 998877,
                    "mid": "001AbCdEf",
                    "title": "Song A &amp; B",
                    "subtitle": "Live",
                    "interval": 200,
                    "singer": [["name": "周杰伦", "mid": "0025NhlN2yWrP4"] as [String: Any]],
                    "album": ["mid": "000AlbumMid", "name": "叶惠美"] as [String: Any],
                    "file": ["media_mid": "001MediaMid"] as [String: Any]
                ] as [String: Any],
                ["mid": "", "title": "Invalid"] as [String: Any]
            ]
        ]
        let page = try QqMusicAccountAPI.parseSongsPage(data: songsData, fallbackTotal: 10)
        XCTAssertEqual(page.rawCount, 2)
        XCTAssertEqual(page.songs.count, 1)
        XCTAssertEqual(page.totalCount, 499)
        let song = try XCTUnwrap(page.songs.first)
        XCTAssertEqual(song.platform, .qq)
        XCTAssertEqual(song.platformId, "001AbCdEf")
        XCTAssertEqual(song.title, "Song A & B (Live)")
        XCTAssertEqual(song.artist, "周杰伦")
        XCTAssertEqual(song.artistId, "0025NhlN2yWrP4")
        XCTAssertEqual(song.album, "叶惠美")
        XCTAssertEqual(song.raw["mid"], "001AbCdEf")
        XCTAssertEqual(song.raw["songmid"], "001AbCdEf")
        XCTAssertEqual(song.raw["id"], "998877")
        XCTAssertEqual(song.raw["songid"], "998877")
        XCTAssertEqual(song.raw["albumId"], "000AlbumMid")
        XCTAssertEqual(song.raw["strMediaMid"], "001MediaMid")
        let musicInfo = song.musicInfo
        XCTAssertEqual(musicInfo["source"] as? String, "tx")
        XCTAssertEqual(musicInfo["songmid"] as? String, "001AbCdEf")
        XCTAssertEqual(musicInfo["songId"] as? String, "998877")
        XCTAssertEqual(musicInfo["strMediaMid"] as? String, "001MediaMid")
    }

    func testQqPlaylistParsingTolerantAliasesNestedMetadataAndEmptyFavorites() throws {
        // Mirrors Android QqMusicUserApiTest fixtures
        let createdData: [String: Any] = [
            "v_playlist": [
                [
                    "dirid": 201,
                    "name": "我喜欢",
                    "picurl": NSNull(),
                    "logo": " ",
                    "song_cnt": -1,
                    "count": 1,
                    "info": [
                        "cover": ["url": "http://example.org/b"] as [String: Any],
                        "songNum": 23
                    ] as [String: Any]
                ] as [String: Any],
                [
                    "tid": "3",
                    "name": "空",
                    "songnum": 0,
                    "total": 9
                ] as [String: Any],
                [
                    "tid": 4,
                    "name": "A",
                    "song_info": ["total": 8] as [String: Any]
                ] as [String: Any]
            ]
        ]
        let created = try QqMusicAccountAPI.parsePlaylists(data: createdData, defaultKind: .created)
        XCTAssertEqual(created.count, 3)
        XCTAssertEqual(created[0].kind, .liked)
        XCTAssertEqual(created[0].coverURL?.absoluteString, "https://example.org/b")
        XCTAssertEqual(created[0].songCount, 23)
        XCTAssertEqual(created[1].songCount, 0)
        XCTAssertEqual(created[2].songCount, 8)

        // Favorite playlists under non-standard array key and nested dir_info
        let favData: [String: Any] = [
            "total": 99,
            "v_custom_fav": [
                ["disstid": "1", "title": "A", "picurl": "null", "cover": [:] as [String: Any], "num": "bad"] as [String: Any],
                ["disstid": 2, "title": "B", "dir_info": ["dir_picurl": "//example.org/c", "song_num": "7"] as [String: Any]] as [String: Any]
            ]
        ]
        let fav = try QqMusicAccountAPI.parsePlaylists(data: favData, defaultKind: .collected)
        XCTAssertEqual(fav.count, 2)
        XCTAssertNil(fav[0].coverURL)
        XCTAssertEqual(fav[0].songCount, 0)
        XCTAssertEqual(fav[1].coverURL?.absoluteString, "https://example.org/c")
        XCTAssertEqual(fav[1].songCount, 7)

        // Empty favorites with total == 0 and no array key should return empty rather than throwing
        let emptyFav = try QqMusicAccountAPI.parsePlaylistsPage(data: ["total": 0], defaultKind: .collected)
        XCTAssertTrue(emptyFav.items.isEmpty)
        XCTAssertEqual(emptyFav.rawCount, 0)

        // Non-zero total without playlist array or non-empty malformed array must NOT be masked as empty
        XCTAssertThrowsError(try QqMusicAccountAPI.parsePlaylistsPage(data: ["total": 5], defaultKind: .collected))
        XCTAssertThrowsError(try QqMusicAccountAPI.parsePlaylistsPage(data: ["v_playlist": [["invalid": 1]]], defaultKind: .created))
        XCTAssertThrowsError(try QqMusicAccountAPI.parseSongsPage(data: ["songlist": [["mid": "", "title": ""]]], fallbackTotal: 1))

        // Response shape logger outputs keys/types only, never values
        let shape = QqMusicAccountAPI.describeResponseShape(["secret": "COOKIE_VALUE_123", "nested": ["count": 5]])
        XCTAssertTrue(shape.contains("secret:String"))
        XCTAssertFalse(shape.contains("COOKIE_VALUE_123"))
    }

    @MainActor
    func testRemotePlaylistCountCacheFallbackWhenSummaryCountIsZero() {
        let summary = RemotePlaylistSummary(
            platform: .qq,
            playlistId: "999999",
            secondaryId: "201",
            name: "我喜欢",
            coverURL: nil,
            songCount: 0,
            kind: .liked
        )
        let cache = RemotePlaylistCountCache()
        XCTAssertEqual(cache.effectiveCount(for: summary), 0)
        cache.record(playlistId: summary.id, count: 499)
        XCTAssertEqual(cache.effectiveCount(for: summary), 499)

        // Explicit positive summary songCount takes precedence over stale cached count
        let refreshedSummary = RemotePlaylistSummary(
            platform: .qq,
            playlistId: "999999",
            secondaryId: "201",
            name: "我喜欢",
            coverURL: nil,
            songCount: 450,
            kind: .liked
        )
        XCTAssertEqual(cache.effectiveCount(for: refreshedSummary), 450)

        cache.clear(for: .qq)
        XCTAssertEqual(cache.effectiveCount(for: summary), 0)
    }

    func testQqPtuiCallbackParsing() {
        let waiting = QqMusicQrLoginClient.parsePtuiCallback("ptuiCB('66','0','','0','二维码未失效。','')")
        XCTAssertEqual(waiting?.code, 66)

        let scanned = QqMusicQrLoginClient.parsePtuiCallback("ptuiCB('67','0','','0','二维码认证中。','')")
        XCTAssertEqual(scanned?.code, 67)

        let expired = QqMusicQrLoginClient.parsePtuiCallback("ptuiCB('65','0','','0','二维码已失效。','')")
        XCTAssertEqual(expired?.code, 65)

        let canceled = QqMusicQrLoginClient.parsePtuiCallback("ptuiCB('68','0','','0','本次登录已被拒绝','')")
        XCTAssertEqual(canceled?.code, 68)

        let success = QqMusicQrLoginClient.parsePtuiCallback(
            "ptuiCB('0','0','https://ptlogin2.graph.qq.com/check_sig?foo=bar','0','登录成功！','EchoUser')"
        )
        XCTAssertEqual(success?.code, 0)
        XCTAssertEqual(success?.redirectUrl, "https://ptlogin2.graph.qq.com/check_sig?foo=bar")
        XCTAssertEqual(success?.nickname, "EchoUser")

        let doubleQuoted = QqMusicQrLoginClient.parsePtuiCallback(
            #"ptuiCB("0","0","https://ptlogin2.graph.qq.com/check_sig?a=1","0","登录成功！","EchoUser")"#
        )
        XCTAssertEqual(doubleQuoted?.code, 0)
        XCTAssertEqual(doubleQuoted?.redirectUrl, "https://ptlogin2.graph.qq.com/check_sig?a=1")
    }

    func testQqWxPollAndUuidExtraction() {
        XCTAssertEqual(QqMusicQrLoginClient.parseWxPoll("window.wx_errcode=408;window.wx_code='';")?.errCode, 408)
        XCTAssertEqual(QqMusicQrLoginClient.parseWxPoll("window.wx_errcode=404;window.wx_code='';")?.errCode, 404)
        XCTAssertEqual(QqMusicQrLoginClient.parseWxPoll("window.wx_errcode=403;window.wx_code='';")?.errCode, 403)
        XCTAssertEqual(QqMusicQrLoginClient.parseWxPoll("window.wx_errcode=402;window.wx_code='';")?.errCode, 402)

        let ok = QqMusicQrLoginClient.parseWxPoll("window.wx_errcode=405;window.wx_code='wx_auth_code_123';")
        XCTAssertEqual(ok?.errCode, 405)
        XCTAssertEqual(ok?.wxCode, "wx_auth_code_123")

        XCTAssertEqual(
            QqMusicQrLoginClient.extractWxUuid(#"<img src="/connect/qrcode/041aBcDeFg123" />"#),
            "041aBcDeFg123"
        )
        XCTAssertEqual(
            QqMusicQrLoginClient.extractOAuthCode("https://y.qq.com/portal/wx_redirect.html?login_type=1&code=CODE_ABC_123&state=state"),
            "CODE_ABC_123"
        )
    }

    func testQqMusicuLoginResponseAndCredentialDecode() throws {
        let json = """
        {"code":0,"req":{"code":0,"data":{"musicid":123456789,"musickey":"Q_H_L_test_key","nick":"Tester","headimgurl":"https://example.com/a.jpg"}}}
        """
        let bundle = try QqMusicQrLoginClient.parseMusicuLoginResponse(
            json: json,
            loginType: QqMusicAuthBundle.loginTypeQQ
        )
        XCTAssertTrue(bundle.isLoggedIn)
        XCTAssertEqual(bundle.musicId, 123456789)
        XCTAssertEqual(bundle.musicKey, "Q_H_L_test_key")
        XCTAssertEqual(bundle.nickname, "Tester")

        let encoded = try XCTUnwrap(bundle.toJSONString())
        let decoded = try QqMusicAuthBundle.decode(from: encoded)
        XCTAssertEqual(decoded.musicId, 123456789)

        let manual = try QqMusicAuthBundle.decode(from: "uin=o987654321; qm_keyst=MANUAL_KEY")
        XCTAssertEqual(manual.musicId, 987654321)
        XCTAssertEqual(manual.musicKey, "MANUAL_KEY")

        let jsonMap = try QqMusicAuthBundle.decode(from: #"{"uin":"o555666","qm_keyst":"JSON_KEY"}"#)
        XCTAssertEqual(jsonMap.musicId, 555666)
        XCTAssertEqual(jsonMap.musicKey, "JSON_KEY")
    }

    // MARK: - Kugou Known Vectors (from KugouApiTest.kt)

    func testKugouSignaturesMatchAndroidVectors() {
        let params = ["b": "1", "a": "z"]
        XCTAssertEqual(KugouSignature.android.sign(params: params, body: "{}"), "9bc8db81fcfed66703ad49d341a15008")
        XCTAssertEqual(KugouSignature.web.sign(params: params, body: "{}"), "fb35b6d47732098d8523d63272000f50")
        XCTAssertEqual(KugouSignature.register.sign(params: params, body: "{}"), "c555865e4ab99f777ce0c78ef1254920")
    }

    func testKugouPlaylistAndSongParsing() {
        let liked = KugouAccountAPI.parsePlaylist([
            "global_collection_id": "abc",
            "is_default": true,
            "pic": "//x/{size}/a",
            "song_count": " 12 "
        ])
        XCTAssertEqual(liked?.kind, .liked)
        XCTAssertEqual(liked?.playlistId, "")
        XCTAssertEqual(liked?.secondaryId, "abc")
        XCTAssertEqual(liked?.coverURL?.absoluteString, "https://x/400/a")
        XCTAssertEqual(liked?.songCount, 12)

        let collected = KugouAccountAPI.parsePlaylist(["listid": 3, "collect": "1"])
        XCTAssertEqual(collected?.kind, .collected)

        let otherBool = KugouAccountAPI.parsePlaylist(["listid": 5, "collect": false])
        XCTAssertEqual(otherBool?.kind, .other)

        let kgJson = try? KugouAuthBundle.decode(from: #"{"userid":123,"token":"abc"}"#)
        XCTAssertEqual(kgJson?.userId, 123)
        XCTAssertEqual(kgJson?.token, "abc")

        let song = KugouAccountAPI.parseSong([
            "audio_id": 42,
            "hash": "abc",
            "320hash": "hq",
            "filename": "甲 - 乙",
            "duration": "123000",
            "imgurl": "http://example.org/c"
        ])
        XCTAssertEqual(song?.platformId, "42")
        XCTAssertEqual(song?.artist, "甲")
        XCTAssertEqual(song?.title, "乙")
        XCTAssertEqual(song?.duration, 123)
        XCTAssertEqual(song?.coverURL?.absoluteString, "https://example.org/c")
    }

    // MARK: - Profile Storage & HomeSectionConfig Backward Compatibility

    func testProfileStorageKeysAndRoundTrip() {
        let suiteName = "echo.test.profile.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let profile = PlatformProfile(userId: "100", nickname: "测试用户", avatarURL: "http://example.com/a.jpg")
        PlatformProfileStorage.save(profile, for: .netease, defaults: defaults)
        XCTAssertEqual(PlatformProfileStorage.userId(for: .netease, defaults: defaults), "100")
        XCTAssertEqual(PlatformProfileStorage.nickname(for: .netease, defaults: defaults), "测试用户")
        XCTAssertEqual(PlatformProfileStorage.avatarURL(for: .netease, defaults: defaults)?.absoluteString, "https://example.com/a.jpg")

        PlatformProfileStorage.clear(for: .netease, defaults: defaults)
        XCTAssertNil(PlatformProfileStorage.nickname(for: .netease, defaults: defaults))

        // Placeholder nicknames must be treated as missing profile
        let placeholder = PlatformProfile(userId: "101", nickname: "QQ音乐用户", avatarURL: "")
        PlatformProfileStorage.save(placeholder, for: .qq, defaults: defaults)
        XCTAssertNil(PlatformProfileStorage.nickname(for: .qq, defaults: defaults))
    }

    func testHomeSectionConfigDecodesLegacyJSONWithoutNewIds() {
        let legacyJSON = #"[{"id":"continuePlaying","title":"继续播放","isVisible":true}]"#
        let decoded = HomeSectionConfig.decode(from: legacyJSON)
        XCTAssertTrue(decoded.contains { $0.id == "dailyRecommend" && $0.isVisible })
        XCTAssertTrue(decoded.contains { $0.id == "personalFm" && $0.isVisible })
    }

    // MARK: - Netease YD Device Token & QR Session

    func testNeteaseQrChainIdAndSessionConstruction() throws {
        XCTAssertEqual(
            NeteaseQrLoginClient.makeChainId(sDeviceId: "dev_abc123", timestampMs: 1_700_000_000_000, randomPart: 424242),
            "v1_dev_abc123_web_login_1700000000000"
        )
        XCTAssertEqual(
            NeteaseQrLoginClient.makeChainId(sDeviceId: "  ", timestampMs: 1_700_000_000_000, randomPart: 424242),
            "v1_unknown-424242_web_login_1700000000000"
        )
        XCTAssertEqual(
            NeteaseQrLoginClient.makeChainId(sDeviceId: "", timestampMs: 1_700_000_000_000, randomPart: 123456),
            "v1_unknown-123456_web_login_1700000000000"
        )

        let snapshot = NeteaseYdDeviceSnapshot(
            token: "yd_tok_999",
            sDeviceId: "sdev_42",
            cookies: ["sDeviceId": "sdev_42", "NMTID": "nmt_1"]
        )
        let session = try XCTUnwrap(
            NeteaseQrLoginClient.makeSession(
                key: "unikey_xyz",
                snapshot: snapshot,
                timestampMs: 1_700_000_000_123,
                randomPart: 555555
            )
        )
        XCTAssertEqual(session.key, "unikey_xyz")
        XCTAssertEqual(session.chainId, "v1_sdev_42_web_login_1700000000123")
        XCTAssertEqual(session.ydDeviceToken, "yd_tok_999")
        XCTAssertEqual(session.seedCookieKeys, Set(["sDeviceId", "NMTID"]))
        XCTAssertTrue(session.qrContent.contains("codekey=unikey_xyz"))
        XCTAssertTrue(session.qrContent.contains("chainId=v1_sdev_42_web_login_1700000000123"))
        XCTAssertTrue(session.qrContent.contains("hdw_device=web"))
        XCTAssertTrue(session.qrContent.contains("hitExp=1"))

        let emptySession = try XCTUnwrap(
            NeteaseQrLoginClient.makeSession(
                key: "unikey_empty",
                snapshot: NeteaseYdDeviceSnapshot(),
                timestampMs: 1_700_000_000_999,
                randomPart: 654321
            )
        )
        XCTAssertEqual(emptySession.ydDeviceToken, "")
        XCTAssertTrue(emptySession.seedCookieKeys.isEmpty)
        XCTAssertEqual(emptySession.chainId, "v1_unknown-654321_web_login_1700000000999")
    }

    func testNeteaseYdTokenMessageParsingAndCookieFiltering() throws {
        XCTAssertEqual(
            NeteaseYdDeviceTokenProvider.parseTokenMessage(#"{"token":"tok_abc","keys":["token"]}"#),
            "tok_abc"
        )
        XCTAssertNil(NeteaseYdDeviceTokenProvider.parseTokenMessage(#"{"error":"createNEFingerprint missing"}"#))
        XCTAssertNil(NeteaseYdDeviceTokenProvider.parseTokenMessage("not json at all"))
        XCTAssertNil(NeteaseYdDeviceTokenProvider.parseTokenMessage(#"{"token":""}"#))

        let cookies: [HTTPCookie] = [
            HTTPCookie(properties: [
                .domain: ".music.163.com",
                .path: "/",
                .name: "sDeviceId",
                .value: "dev_id_1"
            ]),
            HTTPCookie(properties: [
                .domain: "music.163.com",
                .path: "/",
                .name: "NMTID",
                .value: "nmt_val"
            ]),
            HTTPCookie(properties: [
                .domain: ".163.com",
                .path: "/",
                .name: "root_cookie",
                .value: "root_val"
            ]),
            HTTPCookie(properties: [
                .domain: ".example.com",
                .path: "/",
                .name: "foreign",
                .value: "nope"
            ])
        ].compactMap { $0 }

        let filtered = NeteaseYdDeviceTokenProvider.filterCookies(cookies)
        XCTAssertEqual(filtered["sDeviceId"], "dev_id_1")
        XCTAssertEqual(filtered["NMTID"], "nmt_val")
        XCTAssertEqual(filtered["root_cookie"], "root_val")
        XCTAssertNil(filtered["foreign"])
        XCTAssertEqual(filtered.count, 3)
    }
}
