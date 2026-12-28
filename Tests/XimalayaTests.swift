import XCTest
@testable import Echo

final class XimalayaTests: XCTestCase {

    // MARK: - xm-sign (v2 AES-128-CBC + CRC32 + Base62)

    func testXmSignDeterministicFormat() {
        let nowMs: Int64 = 1_735_344_000_000
        let sign = XimalayaClient.xmSign(nowMs: nowMs, randomHex8: "1a2b3c4d", randomHex4: "5e6f")
        XCTAssertEqual(sign, "&&qgoQPGkPg3U_eOov7C_qumoXAEzk6i9HpfT0FzLlsdmFr2vY-YdvJnbLAoZsUGYB_2")
        XCTAssertTrue(sign.hasPrefix("&&"))
        XCTAssertTrue(sign.hasSuffix("_2"))
    }

    func testXmSignMatchesV2FormatAndBase62Padding() {
        XCTAssertEqual(XimalayaClient.base62Encode(1_735_344_000_000, minLength: 8), "0uycKzEQ")
        XCTAssertEqual(XimalayaClient.base62Encode(0, minLength: 8), "00000000")

        let generated = XimalayaClient.xmSign()
        XCTAssertNotNil(
            generated.range(of: #"^&&[A-Za-z0-9_-]{64}_2$"#, options: .regularExpression),
            "Unexpected xm-sign v2 format: \(generated)"
        )
    }

    // MARK: - Search Parsing & Risk Control

    func testParseSearchTracksResponseDocsShape() throws {
        let fixture: JSONObject = [
            "ret": 200,
            "data": [
                "result": [
                    "response": [
                        "docs": [
                            [
                                "id": 1002003,
                                "title": "<font color=\"red\">三体</font> 第一集",
                                "nickname": "喜马主播",
                                "albumTitle": "三体广播剧",
                                "albumId": 889900,
                                "uid": 556677,
                                "coverPath": "//imagev2.xmcdn.com/storages/a/cover.jpg",
                                "duration": 1825,
                                "isPaid": true
                            ]
                        ]
                    ]
                ]
            ]
        ]

        let songs = try XimalayaClient.parseSearchTracks(fixture)
        XCTAssertEqual(songs.count, 1)
        let song = try XCTUnwrap(songs.first)
        XCTAssertEqual(song.platform, .ximalaya)
        XCTAssertEqual(song.platformId, "1002003")
        XCTAssertEqual(song.id, "ximalaya:1002003")
        XCTAssertEqual(song.title, "三体 第一集")
        XCTAssertEqual(song.artist, "喜马主播")
        XCTAssertEqual(song.album, "三体广播剧")
        XCTAssertEqual(song.coverURL?.absoluteString, "https://imagev2.xmcdn.com/storages/a/cover.jpg")
        XCTAssertEqual(song.duration, 1825)
        XCTAssertEqual(song.artistId, "556677")
        XCTAssertEqual(song.raw["albumId"], "889900")
        XCTAssertEqual(song.raw["anchorId"], "556677")
        XCTAssertEqual(song.raw["isPaid"], "true")
    }

    func testParseSearchTracksAlternateTracksShape() throws {
        let fixture: JSONObject = [
            "ret": 200,
            "data": [
                "tracks": [
                    [
                        "trackId": "778899",
                        "trackName": "晚安故事",
                        "anchorName": "夜读FM",
                        "albumName": "睡前有声书",
                        "album_id": "3344",
                        "anchorId": "1122",
                        "cover": "storages/b/thumb.png",
                        "duration": 640,
                        "isPaid": false
                    ]
                ]
            ]
        ]

        let songs = try XimalayaClient.parseSearchTracks(fixture)
        XCTAssertEqual(songs.count, 1)
        let song = try XCTUnwrap(songs.first)
        XCTAssertEqual(song.platformId, "778899")
        XCTAssertEqual(song.title, "晚安故事")
        XCTAssertEqual(song.artist, "夜读FM")
        XCTAssertEqual(song.album, "睡前有声书")
        XCTAssertEqual(song.coverURL?.absoluteString, "https://imagev2.xmcdn.com/storages/b/thumb.png")
        XCTAssertEqual(song.raw["albumId"], "3344")
        XCTAssertEqual(song.raw["anchorId"], "1122")
        XCTAssertEqual(song.raw["isPaid"], "false")
    }

    func testParseSearchTracksRiskControlThrowsClearChineseError() {
        let riskFixture: JSONObject = [
            "ret": 200,
            "data": [
                "reason": "risk invalid",
                "riskLevel": 5
            ]
        ]

        XCTAssertThrowsError(try XimalayaClient.parseSearchTracks(riskFixture)) { error in
            XCTAssertEqual(error as? XimalayaError, .riskControl)
            XCTAssertEqual(error.localizedDescription, "喜马拉雅触发安全验证，请稍后再试或登录后重试")
        }
    }

    // MARK: - Album Tracks (revision/play/v1/show)

    func testParseAlbumTracksFromShowFixture() throws {
        let fixture: JSONObject = [
            "ret": 200,
            "data": [
                "pageNum": 1,
                "pageSize": 30,
                "hasMore": true,
                "tracksAudioPlay": [
                    [
                        "index": 1,
                        "trackId": 90001,
                        "trackName": "第一章 开端",
                        "trackCoverPath": "storages/2026/01/cover1.jpg",
                        "albumId": 50001,
                        "albumName": "长篇评书",
                        "anchorId": 70001,
                        "anchorName": "说书人",
                        "duration": 1200,
                        "isPaid": false
                    ],
                    [
                        "index": 2,
                        "trackId": 90002,
                        "trackName": "第二章 发展",
                        "trackCoverPath": "/storages/2026/01/cover2.jpg",
                        "albumId": 50001,
                        "albumName": "长篇评书",
                        "anchorId": 70001,
                        "duration": 1350,
                        "isPaid": true
                    ]
                ]
            ]
        ]

        let page = try XimalayaClient.parseAlbumTracks(fixture)
        XCTAssertEqual(page.pageNum, 1)
        XCTAssertEqual(page.pageSize, 30)
        XCTAssertTrue(page.hasMore)
        XCTAssertEqual(page.tracks.count, 2)

        XCTAssertEqual(page.tracks[0].platform, .ximalaya)
        XCTAssertEqual(page.tracks[0].platformId, "90001")
        XCTAssertEqual(page.tracks[0].coverURL?.absoluteString, "https://imagev2.xmcdn.com/storages/2026/01/cover1.jpg")
        XCTAssertEqual(page.tracks[0].raw["albumId"], "50001")
        XCTAssertEqual(page.tracks[0].raw["anchorId"], "70001")
        XCTAssertEqual(page.tracks[0].raw["isPaid"], "false")

        XCTAssertEqual(page.tracks[1].platformId, "90002")
        XCTAssertEqual(page.tracks[1].coverURL?.absoluteString, "https://imagev2.xmcdn.com/storages/2026/01/cover2.jpg")
        XCTAssertEqual(page.tracks[1].raw["isPaid"], "true")
    }

    // MARK: - Track Info (revision/track/simple) Paid & Transcript

    func testParseTrackInfoPaidEntitlementAndTranscript() throws {
        let unpaidFixture: JSONObject = [
            "ret": 200,
            "data": [
                "trackInfo": [
                    "trackId": 123456,
                    "title": "付费课程第1讲",
                    "coverPath": "//imagev2.xmcdn.com/storages/paid.jpg",
                    "isPaid": true,
                    "isVipFree": true,
                    "userPermission": false,
                    "duration": 900,
                    "richIntro": "<p>课程简介&amp;要点</p><p>第二行</p>",
                    "draft": "",
                    "anchorUid": 42001
                ],
                "albumInfo": [
                    "albumId": 88001,
                    "title": "精品专栏",
                    "coverPath": "//imagev2.xmcdn.com/storages/album.jpg",
                    "trackCount": 50,
                    "description": "专栏介绍",
                    "isPaid": true,
                    "hasBuy": false
                ]
            ]
        ]

        let unpaid = try XimalayaClient.parseTrackInfo(unpaidFixture)
        XCTAssertEqual(unpaid.trackId, "123456")
        XCTAssertEqual(unpaid.coverURL?.absoluteString, "https://imagev2.xmcdn.com/storages/paid.jpg")
        XCTAssertTrue(unpaid.isPaid)
        XCTAssertTrue(unpaid.isVipFree)
        XCTAssertFalse(unpaid.userPermission)
        XCTAssertFalse(unpaid.albumHasBuy)
        XCTAssertTrue(unpaid.requiresPurchaseOrLogin)
        XCTAssertEqual(unpaid.transcriptText, "课程简介&要点\n第二行")

        let entitledFixture: JSONObject = [
            "ret": 200,
            "data": [
                "trackInfo": [
                    "trackId": 123456,
                    "title": "付费课程第1讲",
                    "isPaid": true,
                    "isVipFree": false,
                    "userPermission": true,
                    "draft": "<p>完整文稿内容</p>",
                    "richIntro": "<p>简介</p>"
                ],
                "albumInfo": [
                    "albumId": 88001,
                    "title": "精品专栏",
                    "isPaid": true,
                    "hasBuy": true
                ]
            ]
        ]
        let entitled = try XimalayaClient.parseTrackInfo(entitledFixture)
        XCTAssertFalse(entitled.requiresPurchaseOrLogin)
        XCTAssertEqual(entitled.transcriptText, "完整文稿内容")

        let noTranscriptFixture: JSONObject = [
            "ret": 200,
            "data": [
                "trackInfo": [
                    "trackId": 123457,
                    "title": "免费音频",
                    "isPaid": false,
                    "userPermission": false,
                    "richIntro": "   ",
                    "draft": ""
                ]
            ]
        ]
        let freeTrack = try XimalayaClient.parseTrackInfo(noTranscriptFixture)
        XCTAssertFalse(freeTrack.requiresPurchaseOrLogin)
        XCTAssertNil(freeTrack.transcriptText)
    }

    // MARK: - Direct URL (mobile/v1/track/baseInfo)

    func testParseDirectURLPriority224Over164Over64Over32() throws {
        let allQualities: JSONObject = [
            "ret": 0,
            "data": [
                "playUrl32": "https://aod.cos.tx.xmcdn.com/32.m4a",
                "playUrl64": "https://aod.cos.tx.xmcdn.com/64.m4a",
                "playPathAacv164": "https://aod.cos.tx.xmcdn.com/164.m4a",
                "playPathAacv224": "https://aod.cos.tx.xmcdn.com/224.m4a",
                "isPaid": false,
                "isFree": true
            ]
        ]
        let best = try XimalayaClient.parseDirectURL(allQualities)
        XCTAssertEqual(best.url.absoluteString, "https://aod.cos.tx.xmcdn.com/224.m4a")
        XCTAssertEqual(best.backupURLs.map(\.absoluteString), [
            "https://aod.cos.tx.xmcdn.com/164.m4a",
            "https://aod.cos.tx.xmcdn.com/64.m4a",
            "https://aod.cos.tx.xmcdn.com/32.m4a"
        ])

        let without224: JSONObject = [
            "ret": 0,
            "playUrl32": "https://aod.cos.tx.xmcdn.com/32.m4a",
            "playUrl64": "https://aod.cos.tx.xmcdn.com/64.m4a",
            "playPathAacv164": "https://aod.cos.tx.xmcdn.com/164.m4a",
            "isPaid": false,
            "isFree": true
        ]
        let second = try XimalayaClient.parseDirectURL(without224)
        XCTAssertEqual(second.url.absoluteString, "https://aod.cos.tx.xmcdn.com/164.m4a")

        let only64And32: JSONObject = [
            "ret": 0,
            "data": [
                "playUrl32": "https://aod.cos.tx.xmcdn.com/32.m4a",
                "playUrl64": "https://aod.cos.tx.xmcdn.com/64.m4a"
            ]
        ]
        let third = try XimalayaClient.parseDirectURL(only64And32)
        XCTAssertEqual(third.url.absoluteString, "https://aod.cos.tx.xmcdn.com/64.m4a")

        let only32: JSONObject = [
            "ret": 0,
            "data": [
                "playUrl32": "https://aod.cos.tx.xmcdn.com/32.m4a"
            ]
        ]
        let fourth = try XimalayaClient.parseDirectURL(only32)
        XCTAssertEqual(fourth.url.absoluteString, "https://aod.cos.tx.xmcdn.com/32.m4a")
    }

    func testParseDirectURLPaidWithoutURLThrowsAuthError() {
        let paidFixture: JSONObject = [
            "ret": 0,
            "data": [
                "playPathAacv224": "",
                "playPathAacv164": "",
                "playUrl64": "",
                "playUrl32": "",
                "isPaid": true,
                "isFree": false
            ]
        ]

        XCTAssertThrowsError(try XimalayaClient.parseDirectURL(paidFixture, isLoggedIn: false)) { error in
            XCTAssertEqual(error as? XimalayaError, .paidTrackRequiresLogin)
            XCTAssertTrue(error.localizedDescription.contains("登录"))
        }

        XCTAssertThrowsError(try XimalayaClient.parseDirectURL(paidFixture, isLoggedIn: true)) { error in
            XCTAssertEqual(error as? XimalayaError, .paidTrackNoEntitlement)
            XCTAssertTrue(error.localizedDescription.contains("购买"))
            XCTAssertTrue(error.localizedDescription.contains("VIP"))
        }
    }

    func testParseDirectURLRateLimitedAndNonZeroRetErrors() {
        let rateLimited: JSONObject = ["ret": 999, "msg": "too many requests"]
        XCTAssertThrowsError(try XimalayaClient.parseDirectURL(rateLimited)) { error in
            XCTAssertEqual(error as? XimalayaError, .rateLimited(ret: 999))
            XCTAssertTrue(error.localizedDescription.contains("频繁"))
            XCTAssertFalse(error.localizedDescription.contains("ret="))
        }

        let apiFailure: JSONObject = ["ret": 500, "msg": "server error"]
        XCTAssertThrowsError(try XimalayaClient.parseDirectURL(apiFailure)) { error in
            XCTAssertEqual(error as? XimalayaError, .apiError(ret: 500, message: "server error"))
            XCTAssertFalse(error.localizedDescription.contains("ret="))
        }
    }

    // MARK: - Platform, Credentials & Resolver Integration

    func testPlatformSourceCodeRoundTrip() {
        XCTAssertEqual(Platform.ximalaya.displayName, "喜马拉雅")
        XCTAssertEqual(Platform.ximalaya.sourceCode, "xm")
        XCTAssertEqual(Platform.from(sourceCode: "xm"), .ximalaya)
        XCTAssertEqual(Platform.from(sourceCode: "ximalaya"), .ximalaya)
        XCTAssertEqual(Platform.from(sourceCode: " XM "), .ximalaya)
        XCTAssertEqual(Platform.searchOrder.last, .ximalaya)
    }

    func testCredentialPlatformAndProfileStorageForXimalaya() {
        XCTAssertEqual(CredentialPlatform.ximalaya.displayName, "喜马拉雅")
        XCTAssertEqual(CredentialPlatform.ximalaya.systemImage, "headphones")
        XCTAssertEqual(CredentialPlatform.ximalaya.cookieDomains, ["ximalaya.com", "xmcdn.com"])

        let keys = PlatformProfileStorage.keys(for: .ximalaya)
        XCTAssertEqual(keys.uid, PlatformProfileStorage.ximalayaUidKey)
        XCTAssertEqual(keys.nickname, PlatformProfileStorage.ximalayaNicknameKey)
        XCTAssertEqual(keys.avatar, PlatformProfileStorage.ximalayaAvatarKey)
    }

    func testResolverAndSourceSwitchSupportForXimalaya() throws {
        XCTAssertTrue(Resolver.supportsDirectPlayback(for: .ximalaya))
        XCTAssertTrue(XimalayaQrLoginEndpoints.isEnabled)

        let directAudio = ResolvedAudio(
            url: try XCTUnwrap(URL(string: "https://aod.cos.tx.xmcdn.com/224.m4a")),
            sourceName: "喜马拉雅",
            playbackSource: PlaybackSource(kind: .direct, platform: Platform.ximalaya.sourceCode)
        )
        XCTAssertEqual(
            SourceSwitchOutcome.evaluate(requested: .direct, resolved: directAudio),
            .switched(sourceName: "喜马拉雅")
        )

        let paidOutcome = SourceSwitchOutcome.failure(
            requested: .direct,
            error: XimalayaError.paidTrackRequiresAuth,
            songPlatform: .ximalaya
        )
        XCTAssertEqual(
            paidOutcome,
            .failed(requested: .direct, reason: XimalayaError.paidTrackRequiresAuth.localizedDescription)
        )

        let genericDirectFailure = SourceSwitchOutcome.failure(
            requested: .direct,
            error: nil,
            songPlatform: .ximalaya
        )
        XCTAssertEqual(genericDirectFailure, .failed(requested: .direct, reason: "暂无可用音源"))
    }
}
