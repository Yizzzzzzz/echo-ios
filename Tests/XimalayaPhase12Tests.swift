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
        // 服务端成功 Cookie 必收：只校验 sessionToken，不因本地 expiresAt 拦截
        XCTAssertTrue(XimalayaQrSessionGuard.canCommit(
            pollSessionToken: session.sessionToken,
            activeSessionToken: session.sessionToken
        ))
        XCTAssertTrue(XimalayaQrSessionGuard.canContinuePolling(
            session: session,
            activeSessionToken: session.sessionToken
        ))
        // 刷新二维码后旧轮询 token 不一致 → 禁止提交与继续轮询
        XCTAssertFalse(XimalayaQrSessionGuard.canCommit(
            pollSessionToken: otherToken,
            activeSessionToken: session.sessionToken
        ))
        XCTAssertFalse(XimalayaQrSessionGuard.canContinuePolling(
            session: session,
            activeSessionToken: otherToken
        ))
        XCTAssertFalse(XimalayaQrSessionGuard.canCommit(
            pollSessionToken: session.sessionToken,
            activeSessionToken: nil
        ))
    }

    func testQrLifecycleInactiveDoesNotInterruptAndBackgroundResumesImmediately() {
        var state = XimalayaQrLifecycleState()
        let t0 = Date(timeIntervalSince1970: 1_700_000_000)

        // .inactive（相册权限框/控制中心/Face ID）不中断在途 poll、不记 wasBackgrounded
        XCTAssertEqual(state.handleSceneChange(.inactive, at: t0), .none)
        XCTAssertFalse(state.isInBackground)
        XCTAssertFalse(state.wasBackgrounded)
        XCTAssertEqual(state.foregroundPollSeq, 0)

        // 前台累计 2 次网络抖动后切入 .background
        XCTAssertTrue(state.recordPollError(at: t0.addingTimeInterval(2)))
        XCTAssertTrue(state.recordPollError(at: t0.addingTimeInterval(4)))
        XCTAssertEqual(state.consecutiveErrors, 2)

        XCTAssertEqual(state.handleSceneChange(.background, at: t0.addingTimeInterval(10)), .pausePolling)
        XCTAssertTrue(state.isInBackground)
        XCTAssertTrue(state.wasBackgrounded)
        // 后台期间发生网络错误绝不累计
        XCTAssertFalse(state.recordPollError(at: t0.addingTimeInterval(20)))
        XCTAssertEqual(state.consecutiveErrors, 2)

        // 切回 .active：清零错误计数、记录后台耗时并立即触发 poll
        XCTAssertEqual(state.handleSceneChange(.active, at: t0.addingTimeInterval(35)), .resumeImmediatePoll)
        XCTAssertFalse(state.isInBackground)
        XCTAssertTrue(state.wasBackgrounded)
        XCTAssertEqual(state.lastBackgroundDuration, 25, accuracy: 0.01)
        XCTAssertEqual(state.totalBackgroundDuration, 25, accuracy: 0.01)
        XCTAssertEqual(state.consecutiveErrors, 0)
        XCTAssertNil(state.firstErrorAt)
        XCTAssertEqual(state.nextForegroundPollSeq(), 1)
        XCTAssertEqual(state.nextForegroundPollSeq(), 2)

        // 终态（如服务端返回 32001 过期）切后台再回前台绝不静默重入轮询
        state.markTerminal()
        XCTAssertEqual(state.handleSceneChange(.background, at: t0.addingTimeInterval(40)), .none)
        XCTAssertEqual(state.handleSceneChange(.active, at: t0.addingTimeInterval(50)), .none)
    }

    func testQrPollResponseWaitingExpiredRiskCodesAndEncodedToken() {
        let token = UUID()
        XCTAssertEqual(
            XimalayaQrLoginEndpoints.generateURL,
            "https://passport.ximalaya.com/web/qrCode/gen?level=L"
        )
        // 已验证的等待态：ret=32000 且 msg 为空，不能误判为过期。
        XCTAssertEqual(
            XimalayaClient.parseQrPollResponse(["ret": 32000, "msg": ""], setCookies: [:], sessionToken: token),
            .waiting
        )
        XCTAssertEqual(
            XimalayaClient.parseQrPollResponse(["ret": 32001, "msg": ""], setCookies: [:], sessionToken: token),
            .expired
        )
        XCTAssertEqual(
            XimalayaClient.parseQrPollResponse(["ret": 32001, "msg": "二维码已失效"], setCookies: [:], sessionToken: token),
            .expired
        )

        // token 成功判定保持最高优先级：ret=0 且含 1&_token 时，即使 msg 带过期字样也先判成功。
        let tokenSuccess = XimalayaClient.parseQrPollResponse(
            ["ret": 0, "msg": "expired"],
            setCookies: ["1&_token": "success_tok_val"],
            sessionToken: token
        )
        if case .success(let cookieHeader, let returnedToken) = tokenSuccess {
            XCTAssertEqual(returnedToken, token)
            XCTAssertTrue(cookieHeader.contains("1&_token=success_tok_val"))
        } else {
            XCTFail("Expected token success to take precedence, got \(tokenSuccess)")
        }

        for riskRet in [3001, 3005, 3008, 403, 429, 999, 1001] {
            let status = XimalayaClient.parseQrPollResponse(["ret": riskRet], setCookies: [:], sessionToken: token)
            if case .failed(let reason) = status {
                XCTAssertFalse(reason.isEmpty)
                XCTAssertFalse(reason.lowercased().contains("ret="))
            } else {
                XCTFail("Expected .failed for ret=\(riskRet), got \(status)")
            }
        }

        // 兼容 URL 编码键 1%26_token
        let encodedResult = XimalayaClient.parseQrPollResponse(
            ["ret": 0],
            setCookies: ["1%26_token": "encoded_tok_val", "x_xmly_traffic": "web"],
            sessionToken: token
        )
        if case .success(let cookieHeader, let returnedToken) = encodedResult {
            XCTAssertEqual(returnedToken, token)
            XCTAssertTrue(cookieHeader.contains("1%26_token=encoded_tok_val"))
        } else {
            XCTFail("Expected .success for 1%26_token")
        }
    }

    func testQrSessionClientCookieRemovalHostIsolationAndInvalidate() async throws {
        let client = XimalayaQrSessionClient()
        let passportURL = try XCTUnwrap(URL(string: "https://passport.ximalaya.com/web/qrCode/check/abc/1"))
        let otherURL = try XCTUnwrap(URL(string: "https://www.ximalaya.com/revision/main/getCurrentUser"))

        let firstUpdates = XimalayaClient.parseSetCookieUpdates(
            ["Set-Cookie": "sid=seed123; Path=/, temp=keep; Path=/"],
            now: Date(timeIntervalSince1970: 1_700_000_000)
        )
        await client.applySetCookieUpdates(firstUpdates)
        let header1 = await client.currentCookieHeader(for: passportURL)
        XCTAssertEqual(header1, "sid=seed123; temp=keep")
        // 非 passport 域不透传会话临时 Cookie
        let nonPassportHeader = await client.currentCookieHeader(for: otherURL)
        XCTAssertNil(nonPassportHeader)

        // parsed.removed（Max-Age=0 / Expires=1970）正确删键
        let removalUpdates = XimalayaClient.parseSetCookieUpdates(
            ["Set-Cookie": "temp=; Max-Age=0; Path=/, sid=seed456; Path=/"],
            now: Date(timeIntervalSince1970: 1_700_000_000)
        )
        XCTAssertTrue(removalUpdates.removed.contains("temp"))
        await client.applySetCookieUpdates(removalUpdates)
        let cookiesAfterRemoval = await client.currentCookies()
        XCTAssertEqual(cookiesAfterRemoval, ["sid": "seed456"])

        // invalidate 清理 Cookie 容器并置失效态
        await client.invalidate()
        let invalidated = await client.isInvalidated
        XCTAssertTrue(invalidated)
        let cookiesAfterInvalidate = await client.currentCookies()
        XCTAssertTrue(cookiesAfterInvalidate.isEmpty)
        let headerAfterInvalidate = await client.currentCookieHeader(for: passportURL)
        XCTAssertNil(headerAfterInvalidate)
    }

    func testQrDiagnosticLogRedactsTokensAndFullQrId() {
        let fullQrId = "ABCDEF9876543210SECRET"
        let createdAt = Date(timeIntervalSince1970: 1_700_000_000)
        let now = createdAt.addingTimeInterval(42.5)
        let line = XimalayaQrDiagnosticLog.format(
            stage: "poll",
            qrId: fullQrId,
            createdAt: createdAt,
            now: now,
            wasBackgrounded: true,
            backgroundDuration: 18.2,
            httpStatus: 200,
            ret: 32001,
            msg: "qrId=\(fullQrId) 1&_token=SUPER_SECRET_TOKEN 1%26_token=ENC_SECRET",
            setCookieKeys: ["1&_token=SHOULD_NOT_LEAK", "x_xmly_traffic"],
            transportError: XimalayaQrDiagnosticLog.transportErrorSummary(for: URLError(.networkConnectionLost)),
            foregroundPollSeq: 1
        )

        XCTAssertTrue(line.contains("qrId=ABCDEF "))
        XCTAssertFalse(line.contains(fullQrId), "绝不能打印完整 qrId")
        XCTAssertFalse(line.contains("SUPER_SECRET_TOKEN"), "绝不能打印 1&_token 值")
        XCTAssertFalse(line.contains("ENC_SECRET"), "绝不能打印 1%26_token 值")
        XCTAssertFalse(line.contains("SHOULD_NOT_LEAK"), "setCookieKeys 只能包含键名")
        XCTAssertTrue(line.contains("elapsed=42.5s"))
        XCTAssertTrue(line.contains("wasBackgrounded=true"))
        XCTAssertTrue(line.contains("backgroundDuration=18.2s"))
        XCTAssertTrue(line.contains("httpStatus=200"))
        XCTAssertTrue(line.contains("ret=32001"))
        XCTAssertTrue(line.contains("setCookieKeys=1&_token,x_xmly_traffic"))
        XCTAssertTrue(line.contains("transportError=URLError.networkConnectionLost(-1005)"))
        XCTAssertTrue(line.contains("foregroundPollSeq=1"))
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

    // MARK: - 14. Item 2: Cross-Page Resume & 3 Album Pagination/Sort/Jump Bug Fixes

    @MainActor
    func testCrossPageResumeEntryBackwardCompatAndAlbumLookup() throws {
        // 向后兼容旧版 JSON（无 albumId 与曲目元数据字段）
        let legacyJSON = #"{"position":125.0,"duration":600.0,"updatedAt":1000}"#
        let decodedLegacy = try JSONDecoder().decode(XimalayaResumeEntry.self, from: Data(legacyJSON.utf8))
        XCTAssertEqual(decodedLegacy.position, 125.0)
        XCTAssertNil(decodedLegacy.albumId)
        XCTAssertNil(decodedLegacy.trackTitle)

        let suiteName = "xm-cross-resume-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let store = XimalayaResumePositionStore(defaults: defaults, storageKey: "test.cross.resume")
        let ep1 = makeSong(id: "ep1", title: "第1集", raw: ["albumId": "88001"])
        let ep80 = makeSong(id: "ep80", title: "第80集", raw: ["albumId": "88001"])
        let otherAlbumEp = makeSong(id: "other1", title: "他专辑第1集", raw: ["albumId": "99999"])

        let t1 = Date(timeIntervalSince1970: 1_700_000_100)
        let t2 = Date(timeIntervalSince1970: 1_700_000_200)
        let t3 = Date(timeIntervalSince1970: 1_700_000_300)
        store.record(song: ep1, position: 60, duration: 600, now: t1)
        store.record(song: ep80, position: 240, duration: 900, now: t2)
        store.record(song: otherAlbumEp, position: 100, duration: 500, now: t3)

        // 仅加载了第 1 页（包含 ep1，不含 ep80），跨页续播仍命中更近播放的 ep80
        let candidate = try XCTUnwrap(store.latestResumableTrack(forAlbumId: "88001", loadedTracks: [ep1]))
        XCTAssertEqual(candidate.trackId, "ep80")
        XCTAssertNil(candidate.loadedSong)
        XCTAssertEqual(candidate.entry.albumId, "88001")
        XCTAssertEqual(candidate.entry.trackTitle, "第80集")
        XCTAssertEqual(candidate.entry.position, 240)
    }

    func testAlbumDisplayEpisodeLabelSortFallbackAndJumpIndexFixes() {
        // Bug 1：倒序与跳页后 fallbackIndex 集号准确
        let noOrderSong = makeSong(id: "s1", raw: [:])
        XCTAssertEqual(
            XimalayaEpisodeJumpPlanner.displayEpisodeLabel(
                for: noOrderSong, indexInList: 0, firstLoadedPage: 1, pageSize: 30, totalCount: 100, ascending: true
            ),
            "1"
        )
        XCTAssertEqual(
            XimalayaEpisodeJumpPlanner.displayEpisodeLabel(
                for: noOrderSong, indexInList: 0, firstLoadedPage: 5, pageSize: 30, totalCount: 200, ascending: true
            ),
            "121"
        )
        XCTAssertEqual(
            XimalayaEpisodeJumpPlanner.displayEpisodeLabel(
                for: noOrderSong, indexInList: 0, firstLoadedPage: 1, pageSize: 30, totalCount: 100, ascending: false
            ),
            "100"
        )
        XCTAssertEqual(
            XimalayaEpisodeJumpPlanner.displayEpisodeLabel(
                for: noOrderSong, indexInList: 2, firstLoadedPage: 3, pageSize: 30, totalCount: 100, ascending: false
            ),
            "38"
        )
        let explicitOrderSong = makeSong(id: "s2", raw: ["orderNo": "42"])
        XCTAssertEqual(
            XimalayaEpisodeJumpPlanner.displayEpisodeLabel(
                for: explicitOrderSong, indexInList: 0, firstLoadedPage: 5, pageSize: 30, totalCount: 100, ascending: false
            ),
            "42"
        )

        // Bug 2：toggleSortOrder 失败或接口忽略排序降级本地反转后，重置 currentPage=1、hasMore=false
        let prev = [makeSong(id: "1"), makeSong(id: "2"), makeSong(id: "3")]
        let ignoredSortPage = XimalayaAlbumTracksPage(tracks: prev, pageNum: 1, pageSize: 30, hasMore: true, totalCount: 90)
        let resolvedIgnored = XimalayaAlbumSortResolver.resolve(
            previousTracks: prev,
            previousTotalCount: 90,
            fetchedPage: .success(ignoredSortPage)
        )
        XCTAssertEqual(resolvedIgnored.tracks.map(\.platformId), ["3", "2", "1"])
        XCTAssertEqual(resolvedIgnored.currentPage, 1)
        XCTAssertEqual(resolvedIgnored.firstLoadedPage, 1)
        XCTAssertFalse(resolvedIgnored.hasMore)

        let resolvedFailure = XimalayaAlbumSortResolver.resolve(
            previousTracks: prev,
            previousTotalCount: 90,
            fetchedPage: .failure(XimalayaError.networkError("offline"))
        )
        XCTAssertEqual(resolvedFailure.tracks.map(\.platformId), ["3", "2", "1"])
        XCTAssertEqual(resolvedFailure.currentPage, 1)
        XCTAssertEqual(resolvedFailure.firstLoadedPage, 1)
        XCTAssertFalse(resolvedFailure.hasMore)

        // Bug 3：jumpToEpisode ≤4 页顺序追加分支使用绝对偏移而非页内偏移误滚第 1 页
        let planPage3 = XimalayaEpisodeJumpTarget(episodeNumber: 65, targetPage: 3, indexInPage: 4)
        XCTAssertEqual(
            XimalayaEpisodeJumpPlanner.targetIndexInLoadedTracks(
                plan: planPage3, firstLoadedPage: 1, pageSize: 30, loadedCount: 90
            ),
            64
        )
        // 直接跳页替换（firstLoadedPage == targetPage）时使用页内偏移
        let planPage8 = XimalayaEpisodeJumpTarget(episodeNumber: 215, targetPage: 8, indexInPage: 4)
        XCTAssertEqual(
            XimalayaEpisodeJumpPlanner.targetIndexInLoadedTracks(
                plan: planPage8, firstLoadedPage: 8, pageSize: 30, loadedCount: 30
            ),
            4
        )
    }

    // MARK: - 15. Item 3: Lightweight Favorite Albums, Paginated Collector, 1MB Guardrail & Rematch Disable

    @MainActor
    func testFavoriteXimalayaAlbumLifecycleArchiveMergeAndNoArtistLeak() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("xm-fav-album-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = LibraryStore(directory: dir)
        let album = FavoriteXimalayaAlbum(
            albumId: "777001",
            title: "三体全集",
            coverURL: URL(string: "https://imagev2.xmcdn.com/santi.jpg"),
            anchorName: "729声工场",
            trackCount: 80
        )

        // 收藏：零曲目数组、不创建静态 UserPlaylist
        XCTAssertTrue(store.toggleFavoriteXimalayaAlbum(album))
        XCTAssertTrue(store.isFavoriteXimalayaAlbum("777001"))
        XCTAssertTrue(store.playlists.isEmpty, "收藏喜马拉雅专辑绝不复制静态 UserPlaylist")
        XCTAssertEqual(album.asAlbumSummary.id, "777001")

        // 持久化重启可读 & LibraryArchive 增量合并
        let reloaded = LibraryStore(directory: dir)
        XCTAssertEqual(reloaded.favoriteXimalayaAlbums.map(\.albumId), ["777001"])

        let exported = try reloaded.exportData()
        let otherDir = dir.appendingPathComponent("other")
        let targetStore = LibraryStore(directory: otherDir)
        _ = try targetStore.importData(exported)
        XCTAssertEqual(targetStore.favoriteXimalayaAlbums.map(\.albumId), ["777001"])

        // 取消收藏
        XCTAssertFalse(reloaded.toggleFavoriteXimalayaAlbum(album))
        XCTAssertFalse(reloaded.isFavoriteXimalayaAlbum("777001"))
        XCTAssertTrue(LibraryStore(directory: dir).favoriteXimalayaAlbums.isEmpty)

        // 喜马拉雅主播绝不泄漏进「本地/收藏歌手」
        let xmTrack = makeSong(platform: .ximalaya, id: "5001", artist: "喜马主播甲")
        let wyTrack = makeSong(platform: .netease, id: "6001", artist: "音乐歌手乙")
        let groups = ArtistGroup.group([xmTrack, wyTrack], display: { $0 })
        XCTAssertEqual(groups.map(\.name), ["音乐歌手乙"])
    }

    func testXimalayaImportStrategyAndPaginatedCollectorGuardrails() async throws {
        // ≤150 自动全量；>150 二选一（仅已加载或最多 300 集）
        XCTAssertEqual(
            XimalayaImportStrategy.decide(totalCount: 150, loadedCount: 30),
            .fetchAll(limit: 150)
        )
        XCTAssertEqual(
            XimalayaImportStrategy.decide(totalCount: 151, loadedCount: 30),
            .promptChoice(loadedCount: 30, totalCount: 151, maxCap: 300)
        )

        let enrichment = XimalayaAlbumMetadataEnrichment(
            albumId: "88001",
            albumTitle: "长篇评书",
            anchorName: "说书人",
            anchorUid: "9901",
            coverURL: URL(string: "https://imagev2.xmcdn.com/album.jpg"),
            albumIsPaid: true
        )

        // 验证 30/页、200ms 节流、补齐元数据、剥离 intro、unknown paidStatus 不伪造免费、上限 300 截断
        actor Recorder {
            var sleeps: [UInt64] = []
            var progressEvents: [(Int, Int?)] = []
            func addSleep(_ ns: UInt64) { sleeps.append(ns) }
            func addProgress(_ loaded: Int, _ total: Int?) { progressEvents.append((loaded, total)) }
        }
        let recorder = Recorder()

        let result = try await XimalayaAlbumTrackCollector.collect(
            maxCount: 300,
            pageSize: 30,
            throttleNanoseconds: 200_000_000,
            metadata: enrichment,
            expectedTotal: 500,
            onProgress: { loaded, total in
                await recorder.addProgress(loaded, total)
            },
            sleep: { ns in
                await recorder.addSleep(ns)
            },
            fetchPage: { page, size in
                let start = (page - 1) * size + 1
                let items = (start..<(start + size)).map { idx in
                    Song(
                        platform: .ximalaya,
                        platformId: "\(idx)",
                        title: "第\(idx)集",
                        artist: "",
                        album: nil,
                        coverURL: nil,
                        duration: 600,
                        raw: [
                            "intro": String(repeating: "长简介文本", count: 80),
                            "isPaid": "false",
                            "paidStatus": idx == 1 ? "unknown" : "known"
                        ]
                    )
                }
                return XimalayaAlbumTracksPage(tracks: items, pageNum: page, pageSize: size, hasMore: true, totalCount: 500)
            }
        )

        XCTAssertEqual(result.tracks.count, 300)
        XCTAssertEqual(result.fetchedPages, 10)
        XCTAssertTrue(result.truncatedByCap)
        let sleeps = await recorder.sleeps
        XCTAssertEqual(sleeps.count, 9, "10 页之间应有 9 次 200ms 节流")
        XCTAssertTrue(sleeps.allSatisfy { $0 == 200_000_000 })

        let first = try XCTUnwrap(result.tracks.first)
        XCTAssertNil(first.raw["intro"], "导入前必须剥离 Song.raw[\"intro\"]")
        XCTAssertEqual(first.raw["albumId"], "88001")
        XCTAssertEqual(first.album, "长篇评书")
        XCTAssertEqual(first.artist, "说书人")
        XCTAssertEqual(first.artistId, "9901")
        XCTAssertEqual(first.coverURL?.absoluteString, "https://imagev2.xmcdn.com/album.jpg")
        // paidStatus=unknown 不伪造免费徽标
        XCTAssertNil(first.raw["albumIsPaid"])
        XCTAssertNil(XimalayaPaidBadge.badge(for: first))

        // paidStatus=known 的付费专辑免费集可正常获得 albumIsPaid
        let second = result.tracks[1]
        XCTAssertEqual(second.raw["albumIsPaid"], "true")

        // 遇 429/999 立即中止并抛 XimalayaError.rateLimited
        do {
            _ = try await XimalayaAlbumTrackCollector.collect(
                maxCount: 150,
                metadata: enrichment,
                sleep: { _ in },
                fetchPage: { page, _ in
                    if page == 2 {
                        throw XimalayaError.rateLimited(ret: 999)
                    }
                    let sample = Song(platform: .ximalaya, platformId: "p1", title: "第1集", artist: "主播", album: nil, coverURL: nil, duration: 600, raw: [:])
                    return XimalayaAlbumTracksPage(tracks: [sample], pageNum: 1, pageSize: 30, hasMore: true, totalCount: 90)
                }
            )
            XCTFail("Expected rateLimited error on page 2")
        } catch let error as XimalayaError {
            XCTAssertEqual(error, .rateLimited(ret: 999))
        }

        // 支持取消
        let cancelTask = Task {
            try await XimalayaAlbumTrackCollector.collect(
                maxCount: 150,
                metadata: enrichment,
                sleep: { _ in throw CancellationError() },
                fetchPage: { _, _ in
                    let sample = Song(platform: .ximalaya, platformId: "c1", title: "第1集", artist: "主播", album: nil, coverURL: nil, duration: 600, raw: [:])
                    return XimalayaAlbumTracksPage(tracks: [sample], pageNum: 1, pageSize: 30, hasMore: true, totalCount: 90)
                }
            )
        }
        do {
            _ = try await cancelTask.value
            XCTFail("Expected CancellationError")
        } catch is CancellationError {
            // expected
        }
    }

    @MainActor
    func testLargePlaylistSnapshotDepthCapAndLibraryJsonUnder1MB() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("xm-size-guard-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = LibraryStore(directory: dir)
        let bulkyIntro = String(repeating: "喜马拉雅长文本简介内容", count: 120)
        let songs300: [Song] = (1...300).map { idx in
            Song(
                platform: .ximalaya,
                platformId: "\(100_000 + idx)",
                title: "评书第 \(idx) 集",
                artist: "评书主播",
                album: "三百集长篇专辑",
                coverURL: URL(string: "https://imagev2.xmcdn.com/storages/cover.jpg"),
                duration: 1200,
                raw: [
                    "trackId": "\(100_000 + idx)",
                    "albumId": "778899",
                    "anchorId": "5566",
                    "isPaid": "false",
                    "intro": bulkyIntro
                ],
                artistId: "5566"
            )
        }

        let added = try store.addSongs(
            songs300,
            to: .create(name: "三百集长篇专辑", source: nil),
            coverURL: URL(string: "https://imagev2.xmcdn.com/storages/cover.jpg")
        )
        XCTAssertEqual(added, 300)
        let playlist = try XCTUnwrap(store.playlists.first)
        XCTAssertTrue(playlist.songs.allSatisfy { $0.raw["intro"] == nil }, "写入 LibraryStore 前必须剥离 intro")

        // 对 >200 首超大歌单连续编辑 10 次，快照深度必须限制为最近 3 份
        for i in 1...10 {
            store.rename(playlist.id, to: "三百集长篇专辑 v\(i)")
        }
        XCTAssertEqual(store.history[playlist.id]?.count, LibraryStore.largePlaylistSnapshotLimit)
        XCTAssertEqual(LibraryStore.snapshotLimit(forSongCount: 200), 20)
        XCTAssertEqual(LibraryStore.snapshotLimit(forSongCount: 201), 3)

        // 监控落盘 library.json 与归档导出体积远低于 GitHub Contents API 1MB 悬崖
        let libraryData = try Data(contentsOf: dir.appendingPathComponent("library.json"))
        let exportData = try store.exportData()
        XCTAssertLessThan(libraryData.count, 1_000_000, "library.json 体积不得突破 1MB: \(libraryData.count) bytes")
        XCTAssertLessThan(exportData.count, 1_000_000, "导出备份体积不得突破 1MB: \(exportData.count) bytes")

        // 本地歌单内的喜马拉雅声音依然严格禁用下载与音频缓存
        let firstImported = try XCTUnwrap(store.playlists.first?.songs.first)
        XCTAssertFalse(Resolver.isDownloadAllowed(for: firstImported.platform))
        XCTAssertFalse(CacheStore.isAudioCachingAllowed(for: firstImported))
    }

    @MainActor
    func testTrackEditorRematchDisabledAndGitHubBlobFallbackURL() {
        XCTAssertFalse(TrackEditor.supportsOnlineRematch(for: .ximalaya))
        XCTAssertTrue(TrackEditor.supportsOnlineRematch(for: .netease))
        XCTAssertTrue(TrackEditor.supportsOnlineRematch(for: .qq))

        let config = GitHubSyncConfig(owner: "acme", repo: "echo-sync", path: "library.json", token: "ghp_demo")
        XCTAssertEqual(
            config.gitBlobURL(sha: "abc123def")?.absoluteString,
            "https://api.github.com/repos/acme/echo-sync/git/blobs/abc123def"
        )
    }

    /// 1.0.4：专辑头「播放全部/继续收听」「跳集」「添加到我喜欢」按钮必须带文字（非纯图标），
    /// 且「添加到我喜欢」为专辑头可见入口（不只藏在更多菜单），可用性与菜单项一致。
    func testAlbumHeaderActionTitlesAndAddToLikedAvailability() {
        XCTAssertEqual(XimalayaAlbumHeaderActions.playTitle(hasResumeCandidate: false), "播放全部")
        XCTAssertEqual(XimalayaAlbumHeaderActions.playTitle(hasResumeCandidate: true), "继续收听")
        XCTAssertEqual(XimalayaAlbumHeaderActions.jumpTitle, "跳集")
        XCTAssertEqual(XimalayaAlbumHeaderActions.addToLikedTitle, "添加到我喜欢")
        for title in [
            XimalayaAlbumHeaderActions.playTitle(hasResumeCandidate: false),
            XimalayaAlbumHeaderActions.playTitle(hasResumeCandidate: true),
            XimalayaAlbumHeaderActions.jumpTitle,
            XimalayaAlbumHeaderActions.addToLikedTitle
        ] {
            XCTAssertFalse(title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, "按钮文字不得为空")
        }

        // 已加载专辑：可添加（即使当前页未加载出分集，也可按 albumId 分页拉取导入）
        XCTAssertTrue(XimalayaAlbumHeaderActions.canAddToLiked(
            isLoading: false, isCollectingImport: false, albumIdEmpty: false, loadedCount: 30))
        XCTAssertTrue(XimalayaAlbumHeaderActions.canAddToLiked(
            isLoading: false, isCollectingImport: false, albumIdEmpty: false, loadedCount: 0))
        // 无 albumId 时仅当已有加载分集可导入
        XCTAssertTrue(XimalayaAlbumHeaderActions.canAddToLiked(
            isLoading: false, isCollectingImport: false, albumIdEmpty: true, loadedCount: 5))
        XCTAssertFalse(XimalayaAlbumHeaderActions.canAddToLiked(
            isLoading: false, isCollectingImport: false, albumIdEmpty: true, loadedCount: 0))
        // 加载中 / 正在拉取导入时禁用，防止重复触发
        XCTAssertFalse(XimalayaAlbumHeaderActions.canAddToLiked(
            isLoading: true, isCollectingImport: false, albumIdEmpty: false, loadedCount: 30))
        XCTAssertFalse(XimalayaAlbumHeaderActions.canAddToLiked(
            isLoading: false, isCollectingImport: true, albumIdEmpty: false, loadedCount: 30))
    }
}
