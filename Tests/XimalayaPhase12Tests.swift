import XCTest
@testable import Echo

final class XimalayaPhase12Tests: XCTestCase {

    // MARK: - Helpers

    private func makeSong(
        platform: Platform = .ximalaya,
        id: String = "1001",
        title: String = "测试声音",
        artist: String = "测试主播",
        album: String? = "测试专辑",
        duration: TimeInterval? = 600,
        raw: [String: String] = [:]
    ) -> Song {
        Song(
            platform: platform,
            platformId: id,
            title: title,
            artist: artist,
            album: album,
            coverURL: nil,
            duration: duration,
            raw: raw,
            artistId: "888"
        )
    }

    /// 反向加密辅助函数（仅用于测试 decryptUrl 往返验证）。
    private func encryptForDecryptUrl(_ plaintext: String, iv: [UInt8]) -> String {
        var invSBox = [UInt8](repeating: 0, count: 256)
        for (idx, val) in XimalayaClient.decryptSBox.enumerated() {
            invSBox[Int(val)] = UInt8(idx)
        }
        let plainBytes = Array(plaintext.utf8)
        var cipher = [UInt8](repeating: 0, count: plainBytes.count)
        for i in 0..<plainBytes.count {
            let xored = plainBytes[i] ^ XimalayaClient.decryptKeyTable[i % 32] ^ iv[i % 16]
            cipher[i] = invSBox[Int(xored)]
        }
        let combined = Data(cipher + iv)
        return combined
            .base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    // MARK: - 1. CRC32 & xm-sign v2

    func testIEEECRC32StandardCheckVector() {
        let crc = XimalayaClient.crc32(Data("123456789".utf8))
        XCTAssertEqual(crc, 0xCBF43926)
        XCTAssertEqual(String(format: "%08x", crc), "cbf43926")
    }

    func testXmSignV2ExactVectorAndHeaders() {
        let nowMs: Int64 = 1_735_344_000_000
        let sign = XimalayaClient.xmSign(nowMs: nowMs, randomHex8: "1a2b3c4d", randomHex4: "5e6f")
        XCTAssertEqual(sign, "&&qgoQPGkPg3U_eOov7C_qumoXAEzk6i9HpfT0FzLlsdmFr2vY-YdvJnbLAoZsUGYB_2")

        let headers = XimalayaClient.webHeaders(nowMs: nowMs, cookie: "1&_token=demo", randomHex8: "1a2b3c4d", randomHex4: "5e6f")
        XCTAssertEqual(headers["xm-sign"], sign)
        XCTAssertEqual(headers["Cookie"], "1&_token=demo")

        let playHeaders = XimalayaClient.playpageHeaders(trackId: "12345", nowMs: nowMs)
        XCTAssertEqual(playHeaders["User-Agent"], "ting_6.7.9(GM1900,Android29)")
        XCTAssertEqual(playHeaders["Referer"], "https://www.ximalaya.com/sound/12345")
        XCTAssertTrue(playHeaders["xm-sign"]?.hasPrefix("&&") == true)
        XCTAssertTrue(playHeaders["xm-sign"]?.hasSuffix("_2") == true)
    }

    // MARK: - 2. decryptUrl & Constant Tables

    func testDecryptConstantTablesIntegrity() {
        XCTAssertEqual(XimalayaClient.decryptSBox.count, 256)
        XCTAssertEqual(Set(XimalayaClient.decryptSBox), Set(0...255), "SBOX_O 必须是 0...255 的完整置换")
        XCTAssertEqual(XimalayaClient.decryptKeyTable.count, 32, "KEY_A 必须为 32 字节")
    }

    func testDecryptUrlVectorsAndPassthroughs() {
        // 1. 明文 http(s) 直接返回
        let plain = "https://aod.cos.tx.xmcdn.com/direct/sample.m4a"
        XCTAssertEqual(XimalayaClient.decryptUrl(plain), plain)
        XCTAssertEqual(XimalayaClient.decryptUrl("http://audio.xmcdn.com/a.mp3"), "http://audio.xmcdn.com/a.mp3")

        // 2. 解码后 <16 字节原样返回
        let shortB64 = Data([1, 2, 3, 4, 5]).base64EncodedString()
        XCTAssertEqual(XimalayaClient.decryptUrl(shortB64), shortB64)

        // 3. 固定向量验证
        let expected = "https://aod.cos.tx.xmcdn.com/storages/test-audio-128.m4a?sign=abc_123"
        let vector = "erUmHHfIZDbHCavIdUK4N68Qx0K8W1DmGI1d4ApOfSwBIknVd4oayezZ_lv9BIk5-KQZPOe2BMjB5Ta4sK4bg6cql-SjEBESExQVFhcYGRobHB0eHw"
        XCTAssertEqual(XimalayaClient.decryptUrl(vector), expected)

        // 4. 自造加密向量往返
        let target = "https://audiopay.cos.tx.xmcdn.com/download/1.0.0/storages/roundtrip.m4a?token=xyz"
        let iv: [UInt8] = [0xA1, 0xB2, 0xC3, 0xD4, 0xE5, 0xF6, 0x07, 0x18, 0x29, 0x3A, 0x4B, 0x5C, 0x6D, 0x7E, 0x8F, 0x90]
        let encrypted = encryptForDecryptUrl(target, iv: iv)
        XCTAssertFalse(encrypted.hasPrefix("http"))
        XCTAssertEqual(XimalayaClient.decryptUrl(encrypted), target)
    }

    // MARK: - 3. Search Parsing (Tracks / Albums / Anchors + Derived Fallback) & Dedupe

    func testParseSearchAlbumsAndPagination() throws {
        let fixture: JSONObject = [
            "ret": 200,
            "data": [
                "result": [
                    "response": [
                        "numFound": 45,
                        "currentPage": 1,
                        "totalPage": 3,
                        "docs": [
                            [
                                "id": 500100,
                                "title": "<b>明朝那些事儿</b>",
                                "intro": "<p>历史有声书</p>",
                                "cover_path": "//imagev2.xmcdn.com/storages/album1.jpg",
                                "tracks": 120,
                                "nickname": "王更新",
                                "anchorUrl": "/zhubo/667788/",
                                "category_title": "历史",
                                "is_paid": true,
                                "serialState": 2,
                                "play": 9800000,
                                "tags": "历史,明朝"
                            ]
                        ]
                    ]
                ]
            ]
        ]

        let page = try XimalayaClient.parseSearchAlbumsPage(fixture, requestedPage: 1, pageSize: 20)
        XCTAssertEqual(page.currentPage, 1)
        XCTAssertEqual(page.totalPage, 3)
        XCTAssertEqual(page.totalCount, 45)
        XCTAssertTrue(page.hasMore)
        XCTAssertEqual(page.albums.count, 1)

        let album = try XCTUnwrap(page.albums.first)
        XCTAssertEqual(album.id, "500100")
        XCTAssertEqual(album.title, "明朝那些事儿")
        XCTAssertEqual(album.anchorName, "王更新")
        XCTAssertEqual(album.anchorUid, "667788")
        XCTAssertEqual(album.trackCount, 120)
        XCTAssertTrue(album.isPaid)
        XCTAssertTrue(album.isFinished)
        XCTAssertEqual(album.tags, ["历史", "明朝"])
    }

    func testParseSearchAnchorsAndDerivedFallbackAndDeduplication() throws {
        let anchorFixture: JSONObject = [
            "ret": 200,
            "data": [
                "result": [
                    "response": [
                        "numFound": 2,
                        "currentPage": 1,
                        "totalPage": 1,
                        "docs": [
                            [
                                "uid": 30001,
                                "nickname": "有声的紫襟",
                                "avatar": "storages/anchor1.jpg",
                                "description": "悬疑演播",
                                "albumCount": 38,
                                "trackCount": 4200,
                                "fansCount": 1200000
                            ],
                            [
                                "uid": 30001,
                                "nickname": "有声的紫襟（重复）"
                            ]
                        ]
                    ]
                ]
            ]
        ]

        let parsed = try XimalayaClient.parseSearchAnchorsPage(anchorFixture)
        XCTAssertFalse(parsed.isDerivedFallback)
        XCTAssertEqual(parsed.anchors.count, 1)
        XCTAssertEqual(parsed.anchors[0].uid, "30001")
        XCTAssertEqual(parsed.anchors[0].followerCount, 1_200_000)

        let albums = [
            XimalayaAlbumSummary(id: "1", title: "专辑A", anchorName: "主播甲", anchorUid: "7001", categoryTitle: "有声书"),
            XimalayaAlbumSummary(id: "2", title: "专辑B", anchorName: "主播甲", anchorUid: "7001", categoryTitle: "历史"),
            XimalayaAlbumSummary(id: "3", title: "专辑C", anchorName: "无UID主播", anchorUid: nil, categoryTitle: "相声")
        ]
        let derived = XimalayaClient.deriveAnchors(from: albums)
        XCTAssertEqual(derived.count, 2)
        XCTAssertTrue(derived.allSatisfy(\.isDerivedFromAlbums))
        XCTAssertEqual(derived[0].uid, "7001")
        XCTAssertEqual(derived[1].nickname, "无UID主播")

        let mergedAlbums = XimalayaDeduplicator.appendUniqueAlbums(existing: [albums[0]], incoming: [albums[0], albums[1]])
        XCTAssertEqual(mergedAlbums.map(\.id), ["1", "2"])
    }

    // MARK: - 4. Album Info, Two-Way Tracks Parsing & Episode Jump Planner

    func testParseAlbumInfoAndTwoWayTracks() throws {
        let infoFixture: JSONObject = [
            "ret": 200,
            "data": [
                "albumPageMainInfo": [
                    "albumTitle": "三体全集",
                    "anchorName": "729声工场",
                    "anchorUrl": "/zhubo/990011/",
                    "cover": "//imagev2.xmcdn.com/storages/santi.jpg",
                    "categoryTitle": "广播剧",
                    "isPaid": true,
                    "isFinished": false,
                    "richIntro": "<p>科幻巨制</p>",
                    "lastTrackTitle": "第80集",
                    "lastUptrackAt": "2026-12-01"
                ],
                "tracksInfo": [
                    "trackTotalCount": 80
                ]
            ]
        ]
        let info = try XimalayaClient.parseAlbumInfo(infoFixture, fallbackAlbumId: "777001")
        XCTAssertEqual(info.id, "777001")
        XCTAssertEqual(info.title, "三体全集")
        XCTAssertEqual(info.anchorUid, "990011")
        XCTAssertEqual(info.trackCount, 80)
        XCTAssertEqual(info.intro, "科幻巨制")

        // 主路 mobile/v1/album/track/
        let mobileFixture: JSONObject = [
            "ret": 0,
            "data": [
                "pageId": 1,
                "maxPageId": 3,
                "totalCount": 80,
                "pageSize": 30,
                "list": [
                    [
                        "trackId": 4001,
                        "title": "第1集 试听",
                        "duration": 900,
                        "isPaid": true,
                        "isFree": true,
                        "isAuthorized": true,
                        "orderNo": 1,
                        "coverMiddle": "storages/c1.jpg",
                        "nickname": "729声工场",
                        "albumTitle": "三体全集"
                    ]
                ]
            ]
        ]
        let mobilePage = try XimalayaClient.parseMobileAlbumTracks(mobileFixture, fallbackAlbumId: "777001")
        XCTAssertTrue(mobilePage.hasMore)
        XCTAssertEqual(mobilePage.totalCount, 80)
        XCTAssertEqual(mobilePage.maxPageId, 3)
        XCTAssertEqual(mobilePage.tracks.first?.raw["isFree"], "true")
        XCTAssertEqual(mobilePage.tracks.first?.raw["paidStatus"], "known")

        // 备路 revision/play/v1/show 无付费标记时标注 unknown
        let showFixture: JSONObject = [
            "ret": 200,
            "data": [
                "pageNum": 1,
                "pageSize": 30,
                "hasMore": false,
                "tracksAudioPlay": [
                    [
                        "index": 1,
                        "trackId": 4002,
                        "trackName": "第2集",
                        "duration": 1000
                    ]
                ]
            ]
        ]
        let showPage = try XimalayaClient.parseAlbumTracks(showFixture)
        let showTrack = try XCTUnwrap(showPage.tracks.first)
        XCTAssertEqual(showTrack.raw["isPaid"], "false")
        XCTAssertEqual(showTrack.raw["paidStatus"], "unknown")
        XCTAssertNil(XimalayaPaidBadge.badge(for: showTrack))
    }

    func testEpisodeJumpPlannerAscendingAndDescending() {
        let asc = XimalayaEpisodeJumpPlanner.plan(episodeNumber: 65, totalCount: 100, pageSize: 30, ascending: true)
        XCTAssertEqual(asc, XimalayaEpisodeJumpTarget(episodeNumber: 65, targetPage: 3, indexInPage: 4))

        // 倒序共100集，第65集从顶部排第36（100 - 65 + 1 = 36）→ 第2页下标5
        let desc = XimalayaEpisodeJumpPlanner.plan(episodeNumber: 65, totalCount: 100, pageSize: 30, ascending: false)
        XCTAssertEqual(desc, XimalayaEpisodeJumpTarget(episodeNumber: 65, targetPage: 2, indexInPage: 5))

        XCTAssertNil(XimalayaEpisodeJumpPlanner.plan(episodeNumber: 0, totalCount: 100, pageSize: 30, ascending: true))
        XCTAssertNil(XimalayaEpisodeJumpPlanner.plan(episodeNumber: 101, totalCount: 100, pageSize: 30, ascending: true))
    }

    // MARK: - 5. Direct URL Selection & Entitlement Matrix

    func testV3DirectURLPriorityDecryptionAndFallback() throws {
        let iv = [UInt8](repeating: 0x33, count: 16)
        let enc32 = encryptForDecryptUrl("https://audio.xmcdn.com/32.mp3", iv: iv)
        let enc64 = encryptForDecryptUrl("https://audio.xmcdn.com/64.mp3", iv: iv)
        let enc128 = encryptForDecryptUrl("https://audio.xmcdn.com/128.m4a", iv: iv)

        let v3Fixture: JSONObject = [
            "ret": 0,
            "trackInfo": [
                "title": "加密音轨",
                "isAuthorized": true,
                "duration": 600,
                "playUrlList": [
                    ["type": "MP3_32", "url": enc32],
                    ["type": "M4A_128", "url": enc128],
                    ["type": "MP3_64", "url": enc64],
                    ["type": "MP3_64", "url": enc64] // 重复项应去重
                ]
            ]
        ]

        let audio = try XimalayaClient.parseV3DirectURL(v3Fixture, isLoggedIn: true)
        XCTAssertEqual(audio.url.absoluteString, "https://audio.xmcdn.com/128.m4a")
        XCTAssertEqual(audio.backupURLs.map(\.absoluteString), [
            "https://audio.xmcdn.com/64.mp3",
            "https://audio.xmcdn.com/32.mp3"
        ])

        // 备路 m 站明文
        let mFixture: JSONObject = [
            "is_paid": false,
            "is_free": true,
            "play_path_32": "https://m.xmcdn.com/32.mp3",
            "play_path_64": "https://m.xmcdn.com/64.mp3"
        ]
        let mAudio = try XimalayaClient.parseMobileWebDirectURL(mFixture)
        XCTAssertEqual(mAudio.url.absoluteString, "https://m.xmcdn.com/64.mp3")
        XCTAssertEqual(mAudio.backupURLs.map(\.absoluteString), ["https://m.xmcdn.com/32.mp3"])
    }

    func testEntitlementMatrixAllSixScenarios() {
        // 1. 免费声音（未登录）
        XCTAssertEqual(
            XimalayaEntitlementPolicy.evaluate(isPaid: false, isFree: true, isAuthorized: nil, hasPlayableURL: true, isLoggedIn: false),
            .allowed
        )
        // 2. 付费专辑免费集（未登录也可播）
        XCTAssertEqual(
            XimalayaEntitlementPolicy.evaluate(isPaid: true, isFree: true, isAuthorized: true, hasPlayableURL: true, isLoggedIn: false),
            .allowed
        )
        // 3. VIP 放行
        XCTAssertEqual(
            XimalayaEntitlementPolicy.evaluate(isPaid: true, isFree: false, isAuthorized: true, isVipFree: true, hasPlayableURL: true, isLoggedIn: true),
            .allowed
        )
        // 4. 已购放行
        XCTAssertEqual(
            XimalayaEntitlementPolicy.evaluate(isPaid: true, isFree: false, isAuthorized: true, albumHasBuy: true, hasPlayableURL: true, isLoggedIn: true),
            .allowed
        )
        // 5. 无权益（已登录但未购买/非VIP）
        XCTAssertEqual(
            XimalayaEntitlementPolicy.evaluate(isPaid: true, isFree: false, isAuthorized: false, hasPlayableURL: false, isLoggedIn: true),
            .requiresPurchaseOrVIP
        )
        // 6. 无权益（未登录）
        XCTAssertEqual(
            XimalayaEntitlementPolicy.evaluate(isPaid: true, isFree: false, isAuthorized: false, hasPlayableURL: false, isLoggedIn: false),
            .requiresLogin
        )
    }

    func testFreeEpisodeAndPaidURLGatesOnFallbackRoutes() throws {
        // 付费专辑免费集：服务端标 isFree 时，即使 isAuthorized=false 也放行（未登录可播）。
        XCTAssertEqual(
            XimalayaEntitlementPolicy.evaluate(isPaid: true, isFree: true, isAuthorized: false, hasPlayableURL: true, isLoggedIn: false),
            .allowed
        )
        let freeEpisode: JSONObject = [
            "is_paid": true, "is_free": true, "is_authorized": false,
            "play_path_64": "https://m.xmcdn.com/free-episode.mp3"
        ]
        XCTAssertEqual(try XimalayaClient.parseMobileWebDirectURL(freeEpisode).url.absoluteString,
                       "https://m.xmcdn.com/free-episode.mp3")

        // 备路/旧路返回付费链但无权益时必须拒绝，不能绕过付费墙。
        let paidMobile: JSONObject = [
            "is_paid": true, "is_free": false,
            "play_path_64": "https://m.xmcdn.com/paid.mp3"
        ]
        XCTAssertThrowsError(try XimalayaClient.parseMobileWebDirectURL(paidMobile, isLoggedIn: false)) {
            XCTAssertEqual($0 as? XimalayaError, .paidTrackRequiresLogin)
        }
        XCTAssertThrowsError(try XimalayaClient.parseMobileWebDirectURL(paidMobile, isLoggedIn: true)) {
            XCTAssertEqual($0 as? XimalayaError, .paidTrackNoEntitlement)
        }
        let paidLegacy: JSONObject = [
            "ret": 0,
            "data": ["isPaid": true, "isFree": false, "playUrl64": "https://aod.cos.tx.xmcdn.com/paid.m4a"]
        ]
        XCTAssertThrowsError(try XimalayaClient.parseDirectURL(paidLegacy, isLoggedIn: true)) {
            XCTAssertEqual($0 as? XimalayaError, .paidTrackNoEntitlement)
        }
        // 已购标记放行旧路付费链。
        let boughtLegacy: JSONObject = [
            "ret": 0,
            "data": ["isPaid": true, "isFree": false, "hasBuy": true, "playUrl64": "https://aod.cos.tx.xmcdn.com/bought.m4a"]
        ]
        XCTAssertEqual(try XimalayaClient.parseDirectURL(boughtLegacy, isLoggedIn: true).url.absoluteString,
                       "https://aod.cos.tx.xmcdn.com/bought.m4a")
    }

    func testAnchorPageLocalPaginationSlice() throws {
        let fixture: JSONObject = [
            "ret": 200,
            "data": [
                "pubPageInfo": [
                    "totalCount": 99,
                    "pubInfoList": [
                        ["id": 1, "title": "专辑一"],
                        ["id": 2, "title": "专辑二"],
                        ["id": 3, "title": "专辑三"]
                    ]
                ]
            ]
        ]
        let first = try XimalayaClient.parseAnchorPage(fixture, uid: "777", requestedPage: 1, pageSize: 2)
        XCTAssertEqual(first.albums.map(\.id), ["1", "2"])
        XCTAssertTrue(first.hasMore)
        let second = try XimalayaClient.parseAnchorPage(fixture, uid: "777", requestedPage: 2, pageSize: 2)
        XCTAssertEqual(second.albums.map(\.id), ["3"])
        // 接口只返回 3 张（totalCount=99 为截断前总数），本地无更多时不假装可续页。
        XCTAssertFalse(second.hasMore)
    }

    // MARK: - 6. QR Session Guard, Set-Cookie Parsing & Cookie Health

    func testQrSessionExpiryAndAntiCrosstalkGuard() throws {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let session = XimalayaQrSession(qrId: "qr-001", imageBase64: "AAAA", createdAt: now, ttl: 180)
        XCTAssertFalse(session.isExpired(at: now.addingTimeInterval(179)))
        XCTAssertTrue(session.isExpired(at: now.addingTimeInterval(180)))

        let otherToken = UUID()
        XCTAssertTrue(XimalayaQrSessionGuard.canCommit(
            pollSessionToken: session.sessionToken,
            activeSessionToken: session.sessionToken,
            expiresAt: session.expiresAt,
            now: now.addingTimeInterval(10)
        ))
        // 刷新二维码后旧轮询 token 不一致 → 禁止提交
        XCTAssertFalse(XimalayaQrSessionGuard.canCommit(
            pollSessionToken: otherToken,
            activeSessionToken: session.sessionToken,
            expiresAt: session.expiresAt,
            now: now.addingTimeInterval(10)
        ))
        // 已过期 → 禁止提交
        XCTAssertFalse(XimalayaQrSessionGuard.canCommit(
            pollSessionToken: session.sessionToken,
            activeSessionToken: session.sessionToken,
            expiresAt: session.expiresAt,
            now: now.addingTimeInterval(181)
        ))
    }

    func testSetCookieParsingAndQrPollStatus() {
        let combinedHeader = "1&_token=abc123&xyz; Path=/; Domain=.ximalaya.com; HttpOnly, x_xmly_traffic=utm_source=web; Expires=Wed, 28 Dec 2030 00:00:00 GMT; Path=/, expired_cookie=gone; Expires=Thu, 01 Jan 1970 00:00:00 GMT; Path=/"
        let cookies = XimalayaClient.parseSetCookieHeaders(
            ["Set-Cookie": combinedHeader],
            now: Date(timeIntervalSince1970: 1_700_000_000)
        )
        XCTAssertEqual(cookies["1&_token"], "abc123&xyz")
        XCTAssertEqual(cookies["x_xmly_traffic"], "utm_source=web")
        XCTAssertNil(cookies["expired_cookie"])

        let token = UUID()
        let ok = XimalayaClient.parseQrPollResponse(["ret": 0], setCookies: cookies, sessionToken: token)
        if case .success(let cookieHeader, let returnedToken) = ok {
            XCTAssertEqual(returnedToken, token)
            XCTAssertTrue(cookieHeader.contains("1&_token=abc123&xyz"))
        } else {
            XCTFail("Expected .success when ret=0 and 1&_token present")
        }

        // ret=0 但无 1&_token 不算成功
        let missingToken = XimalayaClient.parseQrPollResponse(["ret": 0], setCookies: ["other": "1"], sessionToken: token)
        XCTAssertEqual(missingToken, .waiting)
    }

    func testCookieHealthEvaluation() {
        let vipUser = XimalayaUserProfile(uid: "10086", nickname: "书虫", avatarURL: nil, isVip: true, vipExpireTime: nil, isLoginBan: false)
        XCTAssertEqual(XimalayaCredentialHealth.evaluate(result: .success(vipUser)), .valid(vipUser))
        XCTAssertEqual(XimalayaCredentialHealth.valid(vipUser).statusBadgeText, "有效 · VIP")

        if case .expired = XimalayaCredentialHealth.evaluate(result: .failure(XimalayaError.sessionExpired)) {
            // expected
        } else {
            XCTFail("Expected .expired for sessionExpired")
        }

        if case .networkFailed = XimalayaCredentialHealth.evaluate(result: .failure(URLError(.notConnectedToInternet))) {
            // expected
        } else {
            XCTFail("Expected .networkFailed for URLError")
        }
    }

    // MARK: - 7. Subscriptions / Liked / Following / Anchor Page Parsing

    func testParseUserSubscriptionsLikedFollowingAndAnchorPage() throws {
        let subFixture: JSONObject = [
            "ret": 200,
            "data": [
                "totalCount": 1,
                "page": 1,
                "albumsInfo": [
                    [
                        "id": 9001,
                        "title": "订阅专辑",
                        "subTitle": "每日更新",
                        "coverPath": "//imagev2.xmcdn.com/s.jpg",
                        "trackCount": 25,
                        "isPaid": false,
                        "isFinished": false,
                        "anchor": ["anchorNickName": "主播A", "anchorUid": 555]
                    ]
                ]
            ]
        ]
        let subs = try XimalayaClient.parseSubscriptions(subFixture)
        XCTAssertEqual(subs.albums.count, 1)
        XCTAssertEqual(subs.albums[0].anchorUid, "555")

        let likedFixture: JSONObject = [
            "ret": 200,
            "data": [
                "totalCount": 1,
                "hasMore": false,
                "tracksList": [
                    [
                        "trackId": 7001,
                        "trackTitle": "收藏声音",
                        "trackCoverPath": "storages/l.jpg",
                        "trackDuration": "12:30",
                        "albumUrl": "/album/8800/",
                        "albumName": "某专辑",
                        "anchorName": "主播B",
                        "anchorId": 666,
                        "isPaid": true
                    ]
                ]
            ]
        ]
        let liked = try XimalayaClient.parseLikedTracks(likedFixture)
        XCTAssertEqual(liked.tracks.count, 1)
        XCTAssertEqual(liked.tracks[0].duration, 750)
        XCTAssertEqual(liked.tracks[0].raw["albumId"], "8800")

        let followingFixture: JSONObject = [
            "ret": 200,
            "data": [
                "totalCount": 1,
                "followingsPageInfo": [
                    [
                        "uid": 777,
                        "anchorNickName": "关注主播",
                        "coverPath": "storages/a.jpg",
                        "description": "简介",
                        "albumCount": 10,
                        "trackCount": 200,
                        "followerCount": 50000
                    ]
                ]
            ]
        ]
        let following = try XimalayaClient.parseFollowingAnchors(followingFixture)
        XCTAssertEqual(following.anchors.count, 1)
        XCTAssertEqual(following.anchors[0].uid, "777")

        let anchorPageFixture: JSONObject = [
            "ret": 200,
            "data": [
                "pubPageInfo": [
                    "totalCount": 1,
                    "pubInfoList": [
                        ["id": 9100, "title": "公开专辑1", "trackCount": 18, "isPaid": false]
                    ]
                ]
            ]
        ]
        let fallback = XimalayaAnchorSummary(uid: "777", nickname: "传入主播名", description: "传入简介")
        let anchorPage = try XimalayaClient.parseAnchorPage(anchorPageFixture, uid: "777", fallbackAnchor: fallback)
        XCTAssertEqual(anchorPage.anchor.nickname, "传入主播名")
        XCTAssertEqual(anchorPage.albums.count, 1)
    }

    // MARK: - 8. Paid Badges

    func testPaidBadgeClassificationDoesNotPolluteTitle() {
        let paid = makeSong(title: "第1集", raw: ["isPaid": "true"])
        XCTAssertEqual(XimalayaPaidBadge.badge(for: paid), .paid)
        XCTAssertEqual(paid.title, "第1集")

        let vip = makeSong(title: "第2集", raw: ["isPaid": "true", "isVipFree": "true"])
        XCTAssertEqual(XimalayaPaidBadge.badge(for: vip), .vipFree)

        let freeInPaid = makeSong(title: "第3集", raw: ["isPaid": "false", "isFree": "true", "albumIsPaid": "true"])
        XCTAssertEqual(XimalayaPaidBadge.badge(for: freeInPaid), .freeEpisode)

        let unknown = makeSong(title: "第4集", raw: ["isPaid": "false", "paidStatus": "unknown"])
        XCTAssertNil(XimalayaPaidBadge.badge(for: unknown))

        let netease = makeSong(platform: .netease, raw: ["isPaid": "true"])
        XCTAssertNil(XimalayaPaidBadge.badge(for: netease))
    }

    // MARK: - 9. Download & Cache Completely Disabled

    func testDownloadAndCacheDisabledForXimalaya() async throws {
        let xmSong = makeSong(platform: .ximalaya, id: "998877")
        let wySong = makeSong(platform: .netease, id: "112233")

        // Resolver mode=.download 直接抛人话错误
        XCTAssertFalse(Resolver.isDownloadAllowed(for: .ximalaya))
        do {
            _ = try await Resolver().resolve(xmSong, mode: .download)
            XCTFail("Expected XimalayaError.downloadDisabled")
        } catch let error as XimalayaError {
            XCTAssertEqual(error, .downloadDisabled)
            XCTAssertFalse(error.localizedDescription.contains("ret="))
        }

        // CacheStore 拒绝读写 ximalaya: 前缀
        XCTAssertFalse(CacheStore.isAudioCachingAllowed(for: xmSong))
        XCTAssertFalse(CacheStore.isAudioCachingAllowed(for: "ximalaya:998877"))
        XCTAssertTrue(CacheStore.isAudioCachingAllowed(for: wySong))

        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("xm-cache-test-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: tempDir) }
        let cache = CacheStore(directory: tempDir)
        let dummyFile = tempDir.appendingPathComponent("dummy.m4a")
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        try Data("audio".utf8).write(to: dummyFile)
        do {
            try await cache.storeFile(from: dummyFile, songId: xmSong.id)
            XCTFail("CacheStore.storeFile should reject ximalaya")
        } catch let error as XimalayaError {
            XCTAssertEqual(error, .downloadDisabled)
        }
        let cachedURL = await cache.cachedFileURL(for: xmSong)
        XCTAssertNil(cachedURL)

        // DownloadQueuePlanner 剔除与调度拒绝 .ximalaya
        let now = Date()
        let xmItem = DownloadItem(song: xmSong, status: .queued, progress: 0, fileSize: 0, filename: nil, quality: "320k", errorMessage: nil, addedAt: now, completedAt: nil)
        let wyItem = DownloadItem(song: wySong, status: .queued, progress: 0, fileSize: 0, filename: nil, quality: "320k", errorMessage: nil, addedAt: now.addingTimeInterval(1), completedAt: nil)
        let filtered = DownloadQueuePlanner.filteringDisallowedItems([xmItem, wyItem])
        XCTAssertEqual(filtered.allowed.map(\.id), [wyItem.id])
        XCTAssertEqual(filtered.removed.map(\.id), [xmItem.id])
        XCTAssertEqual(DownloadQueuePlanner.nextToStart(items: [xmItem, wyItem], maxConcurrent: 3), [wyItem.id])
    }

    // MARK: - 10. Lyrics Never Cross-Platform

    func testLyricsClientDoesNotCrossMatchXimalaya() async throws {
        XCTAssertFalse(LyricsClient.supportsCrossPlatformLyrics(for: .ximalaya))
        XCTAssertTrue(LyricsClient.supportsCrossPlatformLyrics(for: .netease))

        let song = makeSong(platform: .ximalaya, id: "554433", title: "青花瓷", artist: "周杰伦")
        var client = LyricsClient()
        client.finalCache = nil
        client.ximalayaTranscriptFetcher = { _, _ in "第一段文稿\n\n第二段文稿" }

        let result = try await client.fetchLyrics(song, preferWords: true)
        XCTAssertNil(result.sourceKey)
        XCTAssertEqual(result.sourceLabel, "喜马拉雅文稿")
        XCTAssertEqual(result.lines.map(\.text), ["第一段文稿", "第二段文稿"])
        XCTAssertTrue(result.lines.allSatisfy { !$0.hasWordTiming })

        client.ximalayaTranscriptFetcher = { _, _ in nil }
        let empty = try await client.fetchLyrics(song, preferWords: true)
        XCTAssertTrue(empty.lines.isEmpty)
        XCTAssertEqual(empty.sourceLabel, "暂无文稿")
    }

    // MARK: - 11. Share Links

    func testXimalayaShareLinksAndNonNumericRejection() {
        let validSong = makeSong(platform: .ximalaya, id: "12345678")
        XCTAssertEqual(SongShareHelper.publicURL(for: validSong)?.absoluteString, "https://www.ximalaya.com/sound/12345678")
        XCTAssertTrue(SongShareHelper.shareText(for: validSong, displayTitle: "标题", displayArtist: "主播").contains("https://www.ximalaya.com/sound/12345678"))

        let badSong = makeSong(platform: .ximalaya, id: "abc_invalid")
        XCTAssertNil(SongShareHelper.publicURL(for: badSong))

        XCTAssertEqual(SongShareHelper.ximalayaAlbumURL(albumId: "889900")?.absoluteString, "https://www.ximalaya.com/album/889900")
        XCTAssertNil(SongShareHelper.ximalayaAlbumURL(albumId: "not-a-number"))

        XCTAssertEqual(SongShareHelper.ximalayaAnchorURL(uid: "556677")?.absoluteString, "https://www.ximalaya.com/zhubo/556677")
        XCTAssertNil(SongShareHelper.ximalayaAnchorURL(uid: "derived:name"))
    }

    // MARK: - 12. Resume Position & Direct Refresh Retry Policy

    @MainActor
    func testResumePositionPolicyAndStore() {
        XCTAssertFalse(XimalayaResumePolicy.shouldSave(position: 4.9, duration: 600))
        XCTAssertTrue(XimalayaResumePolicy.shouldSave(position: 5.0, duration: 600))
        XCTAssertFalse(XimalayaResumePolicy.shouldSave(position: 596, duration: 600)) // 剩余 <= 5s
        XCTAssertFalse(XimalayaResumePolicy.shouldSave(position: 990, duration: 1000)) // >= 98%

        let suiteName = "xm-resume-test-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let store = XimalayaResumePositionStore(defaults: defaults, storageKey: "test.resume")
        store.record(trackId: "1001", position: 120, duration: 1800)
        XCTAssertEqual(store.resumePosition(for: "1001", duration: 1800), 120)

        // 接近结尾自动清除
        store.record(trackId: "1001", position: 1796, duration: 1800)
        XCTAssertNil(store.resumePosition(for: "1001", duration: 1800))

        // 显式 clear
        store.record(trackId: "1002", position: 240, duration: 1200)
        XCTAssertEqual(store.resumePosition(for: "1002", duration: 1200), 240)
        store.clear(trackId: "1002")
        XCTAssertNil(store.resumePosition(for: "1002", duration: 1200))
    }

    func testDirectRefreshRetryPolicy() {
        var policy = XimalayaDirectRefreshPolicy()
        for _ in 0..<5 {
            XCTAssertTrue(policy.consumeRetryIfAllowed(platform: .ximalaya, isFileURL: false, localOnly: false, isInListenTogetherRoom: false))
        }
        // 超过 5 次拒绝
        XCTAssertFalse(policy.consumeRetryIfAllowed(platform: .ximalaya, isFileURL: false, localOnly: false, isInListenTogetherRoom: false))

        // 播放确认后重置
        policy.reset()
        XCTAssertEqual(policy.retryCount, 0)
        XCTAssertTrue(policy.consumeRetryIfAllowed(platform: .ximalaya, isFileURL: false, localOnly: false, isInListenTogetherRoom: false))

        // 非喜马拉雅 / 本地文件 / 一起听房间不触发
        XCTAssertFalse(policy.consumeRetryIfAllowed(platform: .netease, isFileURL: false, localOnly: false, isInListenTogetherRoom: false))
        XCTAssertFalse(policy.consumeRetryIfAllowed(platform: .ximalaya, isFileURL: true, localOnly: false, isInListenTogetherRoom: false))
        XCTAssertFalse(policy.consumeRetryIfAllowed(platform: .ximalaya, isFileURL: false, localOnly: true, isInListenTogetherRoom: false))
        XCTAssertFalse(policy.consumeRetryIfAllowed(platform: .ximalaya, isFileURL: false, localOnly: false, isInListenTogetherRoom: true))
    }

    // MARK: - 13. Exhaustive Switches, Categories & Human-Readable Errors

    func testSearchCategoriesAndMineCategoryOrderIncludeXimalaya() {
        XCTAssertEqual(SearchCategory.supported(for: .ximalaya), [.song, .album, .creator])
        XCTAssertEqual(SearchCategory.song.label(for: .ximalaya), "声音")
        XCTAssertEqual(SearchCategory.album.label(for: .ximalaya), "专辑")
        XCTAssertEqual(SearchCategory.creator.label(for: .ximalaya), "主播")

        XCTAssertTrue(MineCategoryOrder.defaultOrder.contains("喜马拉雅"))
        let legacyDecoded = MineCategoryOrder.decode(from: "本地,收藏,网易云")
        XCTAssertTrue(legacyDecoded.contains("喜马拉雅"))
    }

    func testAllXimalayaErrorsAreHumanReadableWithoutRetCodes() {
        let errors: [XimalayaError] = [
            .riskControl,
            .rateLimited(ret: 999),
            .serverBusy(ret: 1001),
            .notLoggedIn,
            .sessionExpired,
            .paidTrackRequiresLogin,
            .paidTrackNoEntitlement,
            .trackUnavailable,
            .noPlayableURL(reason: nil),
            .noPlayableURL(reason: "ret=500"),
            .downloadDisabled,
            .networkError("timeout"),
            .apiError(ret: 500, message: nil),
            .apiError(ret: 500, message: "ret=500"),
            .invalidResponse,
            .invalidTrackId,
            .invalidAlbumId,
            .invalidAnchorId,
            .qrExpired,
            .qrInvalidSession
        ]
        for error in errors {
            let desc = error.localizedDescription
            XCTAssertFalse(desc.isEmpty)
            XCTAssertFalse(desc.lowercased().contains("ret="), "用户错误文案不得暴露 ret 码: \(desc)")
        }
    }
}
