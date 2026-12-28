import XCTest
@testable import Echo

/// 1.0.1 互审（agy 审 A / Codex 审 B+XM）P1/P2 修复回归测试。
final class ReviewFix101Tests: XCTestCase {

    // MARK: - A: 探活 manualOff 不得绕过「不全关」

    func testProbeManualOffOnlyAvailablePreservesEnabledSwitches() {
        let off = LxScript(id: UUID(), name: "off", text: "//", enabled: false)
        let a = LxScript(id: UUID(), name: "a", text: "//", enabled: true)
        let b = LxScript(id: UUID(), name: "b", text: "//", enabled: true)
        let decision = LxProbeDecision.evaluate(
            results: [off.id: .available(5, ["KG"]), a.id: .timeout(5000), b.id: .unavailable(9, "err")],
            scripts: [off, a, b], manualOff: [off.id], trigger: .manual
        )
        XCTAssertTrue(decision.changes.isEmpty, "唯一可用源被手动关闭时不得关空已启用源")
    }

    func testProbeAllFailedIgnoresDeletedScriptResults() {
        let a = LxScript(id: UUID(), name: "a", text: "//", enabled: true)
        let deletedId = UUID()
        let decision = LxProbeDecision.evaluate(
            results: [a.id: .timeout(5000), deletedId: .available(5, ["KG"])],
            scripts: [a], manualOff: [], trigger: .manual
        )
        XCTAssertTrue(decision.allFailed)
        XCTAssertTrue(decision.changes.isEmpty)
    }

    // MARK: - B: 确认目标不可被覆盖

    func testDestructiveConfirmationRequestDoesNotOverwritePending() {
        var state = DestructiveConfirmationState<String>()
        state.request("A")
        state.request("B")
        XCTAssertEqual(state.confirm(), "A")
    }

    // MARK: - B: 通用重置白名单保留用户内容与策略

    @MainActor
    func testGeneralSettingsResetWhitelist() {
        XCTAssertTrue(CrashAndSafeModeManager.isGeneralSettingsKey("echo.startTab"))
        XCTAssertTrue(CrashAndSafeModeManager.isGeneralSettingsKey("echo.player.keepScreenOn"))
        XCTAssertTrue(CrashAndSafeModeManager.isGeneralSettingsKey("echo.lyrics.displayMode"))
        // 用户内容 / 凭据策略 / 墓碑 / 同步配置必须保留
        XCTAssertFalse(CrashAndSafeModeManager.isGeneralSettingsKey("echo.lyrics.override.netease:1"))
        XCTAssertFalse(CrashAndSafeModeManager.isGeneralSettingsKey("echo.lyrics.defaultOffset.netease:1"))
        XCTAssertFalse(CrashAndSafeModeManager.isGeneralSettingsKey("echo.platform.credentials.meta.v1"))
        XCTAssertFalse(CrashAndSafeModeManager.isGeneralSettingsKey("echo.lx.defaults.deleted.v1"))
        XCTAssertFalse(CrashAndSafeModeManager.isGeneralSettingsKey("echo.lx.scripts.manualOff.v1"))
        XCTAssertFalse(CrashAndSafeModeManager.isGeneralSettingsKey("echo.sync.dav.url"))
        XCTAssertFalse(CrashAndSafeModeManager.isGeneralSettingsKey("echo.onboarding.completed"))
        XCTAssertFalse(CrashAndSafeModeManager.isGeneralSettingsKey("echo.developerMode.enabled"))
    }

    // MARK: - B: 配置导入白名单

    func testConfigImportWhitelists() {
        XCTAssertTrue(EchoConfigTransferService.isImportableSettingKey("echo.startTab"))
        XCTAssertFalse(EchoConfigTransferService.isImportableSettingKey("echo.platform.credentials.meta.v1"))
        XCTAssertFalse(EchoConfigTransferService.isImportableSettingKey("echo.developerMode.enabled"))
        XCTAssertFalse(EchoConfigTransferService.isImportableSettingKey("com.apple.something"))
        XCTAssertEqual(
            EchoConfigTransferService.importableCredentialAccounts,
            ["github.pat", "webdav.password"]
        )
    }

    // MARK: - XM: Cookie 仅发往喜马拉雅 HTTPS 域名

    func testXimalayaPlaybackHeadersCookieGating() throws {
        let cdn = try XCTUnwrap(URL(string: "https://audio.xmcdn.com/group1/track.m4a"))
        let allowed = XimalayaClient.playbackHeaders(for: [cdn], cookie: "1&_token=abc")
        XCTAssertEqual(allowed["Cookie"], "1&_token=abc")

        let thirdParty = try XCTUnwrap(URL(string: "https://evil.example.com/track.m4a"))
        XCTAssertNil(XimalayaClient.playbackHeaders(for: [cdn, thirdParty], cookie: "1&_token=abc")["Cookie"])

        let plainHTTP = try XCTUnwrap(URL(string: "http://audio.xmcdn.com/track.m4a"))
        XCTAssertNil(XimalayaClient.playbackHeaders(for: [plainHTTP], cookie: "1&_token=abc")["Cookie"])
        XCTAssertNil(XimalayaClient.playbackHeaders(for: [], cookie: "1&_token=abc")["Cookie"])
    }

    // MARK: - XM: 缓存键按平台 trackId 隔离

    func testXimalayaCacheKeyIsolatedByTrackId() {
        let first = Song(platform: .ximalaya, platformId: "111", title: "第一章", artist: "主播",
                         album: "专辑甲", coverURL: nil, duration: 600, raw: [:])
        let second = Song(platform: .ximalaya, platformId: "222", title: "第一章", artist: "主播",
                          album: "专辑乙", coverURL: nil, duration: 600, raw: [:])
        XCTAssertEqual(AudioCacheKey.identityKey(for: first), first.id)
        XCTAssertNotEqual(AudioCacheKey.identityKey(for: first), AudioCacheKey.identityKey(for: second))
    }

    // MARK: - XM: 专辑曲目去重 + 扫码辅助穷举

    func testParseAlbumTracksDedupesByTrackId() throws {
        let row: JSONObject = ["trackId": 90001, "trackName": "第一集", "albumId": 50001]
        let fixture: JSONObject = [
            "ret": 200,
            "data": ["tracksAudioPlay": [row, row], "pageNum": 1, "pageSize": 30, "hasMore": false]
        ]
        let page = try XimalayaClient.parseAlbumTracks(fixture)
        XCTAssertEqual(page.tracks.count, 1)
        XCTAssertEqual(QrAlbumScanHelper.appDisplayName(for: .ximalaya), "喜马拉雅 App")
    }
}
