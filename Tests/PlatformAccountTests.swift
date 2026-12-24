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

    // MARK: - QQ Music Known Vectors (from QqMusicQrLoginClientTest.kt)

    func testQqHash33AndGtk() {
        XCTAssertEqual(QqMusicQrLoginClient.hash33("abc"), 108966)
        XCTAssertEqual(QqMusicQrLoginClient.hash33(""), 0)
        XCTAssertEqual(QqMusicQrLoginClient.computeGtk(""), 5381)
        XCTAssertEqual(QqMusicQrLoginClient.computeGtk("a"), 177670)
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
                ["mid": "m1", "title": "Song A", "subtitle": "Live", "interval": 200] as [String: Any],
                ["mid": "", "title": "Invalid"] as [String: Any]
            ]
        ]
        let page = try QqMusicAccountAPI.parseSongsPage(data: songsData, fallbackTotal: 10)
        XCTAssertEqual(page.rawCount, 2)
        XCTAssertEqual(page.songs.count, 1)
        XCTAssertEqual(page.totalCount, 499)
        XCTAssertEqual(page.songs.first?.title, "Song A (Live)")
    }

    func testQqPtuiCallbackParsing() {
        let waiting = QqMusicQrLoginClient.parsePtuiCallback("ptuiCB('66','0','','0','二维码未失效。','')")
        XCTAssertEqual(waiting?.code, 66)

        let scanned = QqMusicQrLoginClient.parsePtuiCallback("ptuiCB('67','0','','0','二维码认证中。','')")
        XCTAssertEqual(scanned?.code, 67)

        let expired = QqMusicQrLoginClient.parsePtuiCallback("ptuiCB('65','0','','0','二维码已失效。','')")
        XCTAssertEqual(expired?.code, 65)

        let success = QqMusicQrLoginClient.parsePtuiCallback(
            "ptuiCB('0','0','https://ptlogin2.graph.qq.com/check_sig?foo=bar','0','登录成功！','EchoUser')"
        )
        XCTAssertEqual(success?.code, 0)
        XCTAssertEqual(success?.redirectUrl, "https://ptlogin2.graph.qq.com/check_sig?foo=bar")
        XCTAssertEqual(success?.nickname, "EchoUser")
    }

    func testQqWxPollAndUuidExtraction() {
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
}
