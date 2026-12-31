import SwiftUI
import UIKit
import XCTest
@testable import Echo

final class BatchFix20251226Tests: XCTestCase {
    private func makeSong(
        platform: Platform = .netease,
        id: String = "1001",
        title: String = "晴天",
        artist: String = "周杰伦",
        duration: TimeInterval? = 269
    ) -> Song {
        Song(
            platform: platform,
            platformId: id,
            title: title,
            artist: artist,
            album: "叶惠美",
            coverURL: nil,
            duration: duration,
            raw: [:]
        )
    }

    private func makeMenuState(
        songID: String? = "netease:1001",
        isFavorite: Bool = false,
        isShowingLyrics: Bool = false,
        lyricSourceStatus: LyricSourceStatus = .idle(preferred: .qq)
    ) -> PlayerMoreOptionsState {
        PlayerMoreOptionsState(
            songID: songID,
            isFavorite: isFavorite,
            isDisliked: false,
            hasPlaylists: true,
            downloadedURL: nil,
            displayTitle: "晴天",
            displayArtist: "周杰伦",
            publicURL: URL(string: "https://music.163.com/#/song?id=1001"),
            isShowingLyrics: isShowingLyrics,
            lyricDisplayMode: .bilingual,
            lyricSourceStatus: lyricSourceStatus,
            buttonSize: 40,
            accessibilityLabel: "更多选项"
        )
    }

    func testAppVersionFallbackMatchesMarketingVersion() {
        XCTAssertEqual(AppVersionInfo.fallbackVersion, "1.0.7")
    }

    // MARK: - Item 6: UIKit Menu Open Freeze, Pending Cache & Open-Time Song Binding

    func testPlayerMoreMenuGateFreezesWhileOpenAndAppliesPendingAfterClose() {
        var gate = PlayerMoreMenuGate()
        let songA = makeMenuState(songID: "netease:A", isFavorite: false)
        let songAFav = makeMenuState(songID: "netease:A", isFavorite: true)
        let songB = makeMenuState(songID: "qq:B", isFavorite: false)

        // Closed: first receive applies immediately; identical state is no-op
        XCTAssertEqual(gate.receive(songA), songA)
        XCTAssertNil(gate.receive(songA))
        XCTAssertEqual(gate.appliedState, songA)
        XCTAssertNil(gate.pendingState)

        // Open menu: locks openSongID to songA and never replaces menu while open
        gate.menuWillDisplay()
        XCTAssertTrue(gate.isMenuOpen)
        XCTAssertEqual(gate.openSongID, "netease:A")

        // Favorite update + track change while menu is open -> cached, not applied
        XCTAssertNil(gate.receive(songAFav))
        XCTAssertEqual(gate.appliedState, songA)
        XCTAssertEqual(gate.pendingState, songAFav)

        XCTAssertNil(gate.receive(songB))
        XCTAssertEqual(gate.appliedState, songA)
        XCTAssertEqual(gate.pendingState, songB)
        XCTAssertEqual(gate.openSongID, "netease:A")

        // Close animation ends -> flushes latest pending state (songB)
        let flushed = gate.menuDidEnd()
        XCTAssertEqual(flushed, songB)
        XCTAssertFalse(gate.isMenuOpen)
        XCTAssertNil(gate.openSongID)
        XCTAssertNil(gate.pendingState)
        XCTAssertEqual(gate.appliedState, songB)

        // If state reverts back to appliedState before close, menuDidEnd does not rebuild
        gate.menuWillDisplay()
        XCTAssertNil(gate.receive(songA))
        XCTAssertNil(gate.receive(songB))
        XCTAssertNil(gate.menuDidEnd())

        // Detach recovery unlocks gate safely
        gate.menuWillDisplay()
        XCTAssertNil(gate.receive(songA))
        XCTAssertEqual(gate.resetIfDetached(), songA)
        XCTAssertFalse(gate.isMenuOpen)
    }

    @MainActor
    func testPlayerMoreMenuBuilderSubtitlesCheckmarksAndDisables() throws {
        let wordLines = LyricsClient.parseYRC("[1000,1000](1000,500,0)晴(1500,500,0)天")
        let fallbackStatus = LyricSourceStatus.resolved(
            preferred: .qq,
            isManualOverride: false,
            actualSourceKey: .amll,
            actualSourceLabel: "AMLL",
            lines: wordLines
        )
        let state = makeMenuState(isShowingLyrics: false, lyricSourceStatus: fallbackStatus)
        let actions = PlayerMoreOptionsActions(
            onToggleFavorite: {},
            onSelectDisplayMode: { _ in },
            onSelectLyricSource: { _ in },
            onStartSelectingLines: {},
            onImmersive: {}
        )

        let root = PlayerMoreMenuBuilder.buildMenu(state: state, actions: actions)
        let sections = root.children.compactMap { $0 as? UIMenu }
        XCTAssertEqual(sections.map(\.title), ["歌曲", "歌词", "播放与页面"])

        let lyricsSection = try XCTUnwrap(sections.first { $0.title == "歌词" })
        let sourceSubmenu = try XCTUnwrap(
            lyricsSection.children.compactMap { $0 as? UIMenu }.first { $0.title == "切换歌词来源" }
        )
        XCTAssertEqual(sourceSubmenu.subtitle, "实际 AMLL逐字 · 偏好 QQ")

        let sourceActions = sourceSubmenu.children.compactMap { $0 as? UIAction }
        let qqAction = try XCTUnwrap(sourceActions.first { $0.title == LyricSourcePreference.qq.displayName })
        let amllAction = try XCTUnwrap(sourceActions.first { $0.title == LyricSourcePreference.amll.displayName })
        XCTAssertEqual(qqAction.state, .on)
        XCTAssertNil(qqAction.subtitle)
        XCTAssertEqual(amllAction.state, .off)
        XCTAssertEqual(amllAction.subtitle, "当前命中 · 逐字")

        // Cover mode disables selecting lines; enables immersive
        let selectAction = try XCTUnwrap(
            lyricsSection.children.compactMap { $0 as? UIAction }.first { $0.title == "选行复制 / 分享卡" }
        )
        XCTAssertTrue(selectAction.attributes.contains(.disabled))

        let playbackSection = try XCTUnwrap(sections.first { $0.title == "播放与页面" })
        let immersiveAction = try XCTUnwrap(
            playbackSection.children.compactMap { $0 as? UIAction }.first { $0.title == "沉浸模式" }
        )
        XCTAssertFalse(immersiveAction.attributes.contains(.disabled))
    }

    func testShowsLyricsInMenuForAllOrientationAndPortraitPageCombinations() {
        XCTAssertFalse(PlayerMoreOptionsState.showsLyricsInMenu(landscape: false, portraitShowingLyrics: false))
        XCTAssertTrue(PlayerMoreOptionsState.showsLyricsInMenu(landscape: false, portraitShowingLyrics: true))
        XCTAssertTrue(PlayerMoreOptionsState.showsLyricsInMenu(landscape: true, portraitShowingLyrics: false))
        XCTAssertTrue(PlayerMoreOptionsState.showsLyricsInMenu(landscape: true, portraitShowingLyrics: true))
    }

    @MainActor
    func testLyricPreferencesMenuItemUsesSharedIconAndRequiresVisibleLyrics() throws {
        XCTAssertEqual(LyricPreferencesAppearance.iconSystemName, "slider.horizontal.3")
        let expectedIcon = try XCTUnwrap(UIImage(systemName: LyricPreferencesAppearance.iconSystemName))
        let actions = PlayerMoreOptionsActions(onShowLyricPreferences: {})

        for isShowingLyrics in [false, true] {
            let state = makeMenuState(isShowingLyrics: isShowingLyrics)
            let root = PlayerMoreMenuBuilder.buildMenu(state: state, actions: actions)
            let sections = root.children.compactMap { $0 as? UIMenu }
            let lyricsSection = try XCTUnwrap(sections.first { $0.title == "歌词" })
            let preferences = try XCTUnwrap(
                lyricsSection.children.compactMap { $0 as? UIAction }.first { $0.title == "调整歌词行为" }
            )
            XCTAssertEqual(preferences.attributes.contains(.disabled), !isShowingLyrics)
            XCTAssertEqual(preferences.image, expectedIcon)
        }
    }

    // MARK: - Item 8: Lyric Source Selection Feedback (Preference vs Actual Hit)

    func testLyricSourceStatusExactHitFallbackLineOnlyAndCustomStates() {
        let wordLines = LyricsClient.parseQRC("[1000,1000]晴(1000,500)天(1500,500)")
        let plainLines = LyricsClient.lineLyrics("[00:01.00]晴天")

        // 1. QQ exact word hit
        let qqHit = LyricSourceStatus.resolved(
            preferred: .qq,
            isManualOverride: false,
            actualSourceKey: .qq,
            actualSourceLabel: "QQ音乐",
            lines: wordLines
        )
        XCTAssertFalse(qqHit.didFallbackSource)
        XCTAssertEqual(qqHit.timingKind, .word)
        XCTAssertEqual(qqHit.actualHitDisplay, "QQ逐字")
        XCTAssertEqual(qqHit.menuSubtitle, "实际 QQ逐字")
        XCTAssertEqual(qqHit.submenuItemSubtitle(for: .qq), "当前命中 · 逐字")
        XCTAssertNil(qqHit.submenuItemSubtitle(for: .amll))
        XCTAssertEqual(qqHit.manualSwitchToastMessage(), "歌词已切换：QQ逐字")

        // 2. Preference QQ, fallback to AMLL word
        let amllFallback = LyricSourceStatus.resolved(
            preferred: .qq,
            isManualOverride: false,
            actualSourceKey: .amll,
            actualSourceLabel: "AMLL",
            lines: wordLines
        )
        XCTAssertTrue(amllFallback.didFallbackSource)
        XCTAssertEqual(amllFallback.menuSubtitle, "实际 AMLL逐字 · 偏好 QQ")
        XCTAssertTrue(amllFallback.detailLineText.contains("AMLL逐字"))
        XCTAssertTrue(amllFallback.detailLineText.contains("偏好 QQ"))
        XCTAssertEqual(amllFallback.submenuItemSubtitle(for: .amll), "当前命中 · 逐字")
        XCTAssertNil(amllFallback.submenuItemSubtitle(for: .qq))
        XCTAssertEqual(amllFallback.manualSwitchToastMessage(), "QQ暂无逐字歌词，已回退 AMLL逐字")

        // 3. Manual LRCLIB line-only hit
        let lrclibLine = LyricSourceStatus.resolved(
            preferred: .lrclib,
            isManualOverride: true,
            actualSourceKey: .lrclib,
            actualSourceLabel: "LRCLIB",
            lines: plainLines
        )
        XCTAssertFalse(lrclibLine.didFallbackSource)
        XCTAssertEqual(lrclibLine.timingKind, .line)
        XCTAssertEqual(lrclibLine.actualHitDisplay, "LRCLIB逐行")
        XCTAssertEqual(lrclibLine.submenuItemSubtitle(for: .lrclib), "当前命中 · 逐行")
        XCTAssertTrue(lrclibLine.detailLineText.contains("本曲手动指定"))
        XCTAssertEqual(lrclibLine.manualSwitchToastMessage(), "歌词已切换：LRCLIB逐行")

        // 4. Empty lyrics & loading states
        let empty = LyricSourceStatus.resolved(
            preferred: .netease,
            isManualOverride: true,
            actualSourceKey: nil,
            actualSourceLabel: "无歌词",
            lines: []
        )
        XCTAssertEqual(empty.loadState, .empty)
        XCTAssertEqual(empty.menuSubtitle, "无歌词 · 偏好 网易云")
        XCTAssertEqual(empty.manualSwitchToastMessage(), "未能从网易云获取到歌词")

        let loading = LyricSourceStatus.loading(preferred: .qq)
        XCTAssertEqual(loading.menuSubtitle, "加载中 · 偏好 QQ")
    }

    // MARK: - Item 10: Cover Bottom Bar Order (Listen-Together Third, Absent on Lyrics)

    func testCoverBottomBarPlacesListenTogetherThirdAndExcludesItOnLyrics() {
        XCTAssertEqual(
            CoverBottomBarAction.order(forLyrics: false),
            [.sleepTimer, .dlnaCast, .listenTogether, .addToPlaylist]
        )
        XCTAssertEqual(CoverBottomBarAction.order(forLyrics: false)[2], .listenTogether)
        XCTAssertEqual(CoverBottomBarAction.order(forLyrics: true), [.sleepTimer, .dlnaCast])
        XCTAssertFalse(CoverBottomBarAction.order(forLyrics: true).contains(.listenTogether))
    }

    func testLyricsBottomBarNarrowWidthOnlyTightensSpacing() {
        let regular = LyricsBottomBarSpec(isCompact: false, widthCompact: false)
        XCTAssertEqual(regular.iconFontSize, 20)
        XCTAssertEqual(regular.iconFrame, 42)
        XCTAssertEqual(regular.modeBadgeSize, 24)
        XCTAssertEqual(regular.playDiameter, 56)
        XCTAssertEqual(regular.spacing, 10)

        let narrow = LyricsBottomBarSpec(isCompact: false, widthCompact: true)
        XCTAssertEqual(narrow.iconFontSize, regular.iconFontSize)
        XCTAssertEqual(narrow.iconFrame, regular.iconFrame)
        XCTAssertEqual(narrow.modeBadgeSize, regular.modeBadgeSize)
        XCTAssertEqual(narrow.playDiameter, regular.playDiameter)
        XCTAssertEqual(narrow.spacing, 6)

        let compact = LyricsBottomBarSpec(isCompact: true, widthCompact: false)
        XCTAssertEqual(compact.iconFontSize, 18)
        XCTAssertEqual(compact.iconFrame, 38)
        XCTAssertEqual(compact.modeBadgeSize, 22)
        XCTAssertEqual(compact.playDiameter, 48)
        XCTAssertEqual(compact.spacing, 6)

        let bothCompact = LyricsBottomBarSpec(isCompact: true, widthCompact: true)
        XCTAssertEqual(bothCompact, compact)
    }

    // MARK: - Item 13: Safe Popup Tint Injection Contrast (>= 4.5:1)

    func testSafeTintMeetsMinimumContrastInLightAndDarkModes() {
        let extremeColors: [UIColor] = [
            .white,
            .black,
            UIColor(red: 1.0, green: 0.96, blue: 0.25, alpha: 1), // bright yellow
            UIColor(red: 0.78, green: 0.95, blue: 0.98, alpha: 1), // pale cyan
            UIColor(red: 0.0, green: 0.0, blue: 1.0, alpha: 1),    // saturated pure blue
            UIColor(red: 0.08, green: 0.10, blue: 0.22, alpha: 1), // dark navy
            UIColor(red: 0.95, green: 0.72, blue: 0.82, alpha: 1)  // pastel pink
        ]
        let themeColors: [UIColor] = EchoTheme.allCases.flatMap { theme in
            [
                UIColor(theme.accentColor).resolvedColor(with: UITraitCollection(userInterfaceStyle: .light)),
                UIColor(theme.accentColor).resolvedColor(with: UITraitCollection(userInterfaceStyle: .dark))
            ]
        }

        for color in extremeColors + themeColors {
            for isDark in [false, true] {
                let adjusted = ThemeColorHelper.adjustedTintUIColor(from: color, isDark: isDark)
                var r: CGFloat = 0
                var g: CGFloat = 0
                var b: CGFloat = 0
                var a: CGFloat = 0
                XCTAssertTrue(adjusted.getRed(&r, green: &g, blue: &b, alpha: &a))
                let lum = ThemeColorHelper.relativeLuminance(r: Double(r), g: Double(g), b: Double(b))
                let refLum = isDark ? 0.026 : 0.85
                let ratio = ThemeColorHelper.contrastRatio(l1: refLum, l2: lum)
                XCTAssertGreaterThanOrEqual(
                    ratio,
                    4.5 - 1e-3,
                    "Adjusted tint contrast must be >= 4.5:1 (isDark=\(isDark), ratio=\(ratio))"
                )
            }
        }
    }

    // MARK: - Item 17: Isolated Player Overlay Coordinator & Downward Shrink Semantics

    @MainActor
    func testPlayerOverlayCoordinatorIsolatesInteractiveDragProgress() {
        let coordinator = PlayerOverlayCoordinator()
        let mini = HeroCoverFrame(
            rect: CGRect(x: 20, y: 740, width: 44, height: 44),
            cornerRadius: 10, shadowOpacity: 0, shadowRadius: 0, shadowY: 0
        )
        let large = HeroCoverFrame(
            rect: CGRect(x: 36, y: 140, width: 320, height: 320),
            cornerRadius: 26, shadowOpacity: 0.38, shadowRadius: 28, shadowY: 14
        )
        coordinator.updateMiniAnchor(mini)
        coordinator.expand(coverURL: nil, hasSong: true, reduceMotion: true)
        XCTAssertEqual(coordinator.phase, .expanding)
        XCTAssertFalse(coordinator.effectsSettled)
        coordinator.handlePlayerAnchors([.large: large], reduceMotion: true)
        coordinator.startExpansion(destination: large, reduceMotion: true)

        // Simulate settled expanded state then interactive right-swipe dismiss
        coordinator.resetToCollapsed()
        coordinator.updateMiniAnchor(mini)
        coordinator.updateCollapseAnchor(.large)
        coordinator.expand(coverURL: nil, hasSong: true, reduceMotion: false)
        coordinator.handlePlayerAnchors([.large: large], reduceMotion: false)

        // Driver progress maps interactive dismiss downward without changing phase repeatedly
        let driver = PlayerTransitionDriver(initialPhase: .draggingCollapse, initialProgress: 0.65)
        driver.useHeroCover = true
        let pres = driver.presentation(at: 0.65, reduceMotion: false)
        XCTAssertTrue(pres.isInteractiveDismiss)
        XCTAssertFalse(pres.isTransitioning)
        XCTAssertLessThan(pres.surfaceScale, 1.0)
        XCTAssertGreaterThan(pres.surfaceOffsetY, 0)
        XCTAssertGreaterThan(pres.surfaceCornerRadius, 0)
    }

    // MARK: - Item 18: Settings Auto-Skip Entry Order

    func testAutoSkipSettingsOrderPlacesSkipFailedBeforeSkipDisliked() {
        XCTAssertEqual(PlayerPageAutoSkipEntry.allCases, [.skipFailed, .skipDisliked])
        XCTAssertEqual(
            PlayerPageAutoSkipEntry.allCases.map(\.rawValue),
            ["播放失败时自动跳过", "播放时自动跳过不喜欢"]
        )
    }

    // MARK: - Item 19: Source Switch Evaluation, Script Formatting & Cache Invalidation

    func testSourceSwitchOutcomeEvaluationAndScriptDisplayFormatting() throws {
        let url = try XCTUnwrap(URL(string: "https://cdn.example.com/track.mp3"))

        let kuwoResolved = ResolvedAudio(
            url: url,
            sourceName: "野花音源 · 酷我",
            playbackSource: PlaybackSource(kind: .cross, platform: "kw", trackId: "123")
        )
        XCTAssertEqual(
            SourceSwitchOutcome.evaluate(requested: .kuwo, resolved: kuwoResolved),
            .switched(sourceName: "野花音源 · 酷我")
        )
        XCTAssertEqual(
            SourceSwitchOutcome.evaluate(requested: .kuwo, resolved: kuwoResolved).toastMessage,
            "已切换音源：野花音源 · 酷我"
        )

        // Requested QQ, fell back to Kuwo
        let fallback = SourceSwitchOutcome.evaluate(requested: .qq, resolved: kuwoResolved)
        XCTAssertEqual(fallback, .fellBack(requested: .qq, actualSourceName: "野花音源 · 酷我"))
        XCTAssertEqual(fallback.toastMessage, "QQ音乐暂无可用音源，已回退：野花音源 · 酷我")

        // Requested Netease, rescued by GD fallback -> reports fallback honestly
        let gdFallback = ResolvedAudio(
            url: url,
            sourceName: "GD音乐台",
            playbackSource: PlaybackSource(kind: .gd, platform: "netease", trackId: "1")
        )
        XCTAssertEqual(
            SourceSwitchOutcome.evaluate(requested: .netease, resolved: gdFallback),
            .fellBack(requested: .netease, actualSourceName: "GD音乐台")
        )

        // Restoring auto race
        XCTAssertEqual(
            SourceSwitchOutcome.evaluate(requested: .auto, resolved: kuwoResolved),
            .restoredAuto(sourceName: "野花音源 · 酷我")
        )

        // Direct failure on unsupported platform vs preview-only failure
        let unsupportedDirect = SourceSwitchOutcome.failure(requested: .direct, error: nil, songPlatform: .qq)
        XCTAssertEqual(unsupportedDirect.toastMessage, "切换至本平台直链失败：QQ音乐暂不支持原平台直链")
        let previewFail = SourceSwitchOutcome.failure(
            requested: .kugou,
            error: ResolverError.previewOnly,
            songPlatform: .netease
        )
        XCTAssertEqual(previewFail.toastMessage, "切换至酷狗失败：仅获取到试听片段")

        // Script source name formatting
        XCTAssertEqual(
            Resolver.formatScriptSourceName(scriptName: "野花音源", platform: .kuwo),
            "野花音源 · 酷我"
        )
        XCTAssertEqual(
            Resolver.formatScriptSourceName(scriptName: "酷我专属脚本", platform: .kuwo),
            "酷我专属脚本"
        )
        XCTAssertEqual(
            Resolver.formatScriptSourceName(scriptName: "   ", platform: .qq),
            "QQ音乐"
        )

        // Direct playback support map
        XCTAssertTrue(Resolver.supportsDirectPlayback(for: .netease))
        XCTAssertTrue(Resolver.supportsDirectPlayback(for: .kugou))
        XCTAssertTrue(Resolver.supportsDirectPlayback(for: .bilibili))
        XCTAssertTrue(Resolver.supportsDirectPlayback(for: .ximalaya))
        XCTAssertFalse(Resolver.supportsDirectPlayback(for: .qq))
        XCTAssertFalse(Resolver.supportsDirectPlayback(for: .kuwo))
        XCTAssertFalse(Resolver.supportsDirectPlayback(for: .migu))
    }

    func testCacheStoreRemoveInvalidatesStaleAudioForSourceSwitch() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("EchoCacheRemove-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = CacheStore(directory: dir)
        let song = makeSong(platform: .netease, id: "42", title: "稻香", artist: "周杰伦")
        let temp = dir.appendingPathComponent("source.mp3")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try Data(repeating: 0xAB, count: 1024).write(to: temp)

        try await store.storeFile(from: temp, songId: AudioCacheKey.identityKey(for: song))
        let before = await store.cachedFileURL(for: song)
        XCTAssertNotNil(before)

        await store.remove(for: song)
        let after = await store.cachedFileURL(for: song)
        XCTAssertNil(after)
        let sizeAfter = await store.totalSize()
        XCTAssertEqual(sizeAfter, 0)

        // 固定音源时绕过不区分音源的播放缓存，避免回退竞速落盘的旧音频持续命中
        XCTAssertTrue(AudioPlayerManager.shouldUsePlaybackCache(bypassCache: false, hasManualPin: false))
        XCTAssertFalse(AudioPlayerManager.shouldUsePlaybackCache(bypassCache: false, hasManualPin: true))
        XCTAssertFalse(AudioPlayerManager.shouldUsePlaybackCache(bypassCache: true, hasManualPin: false))
    }

    // MARK: - Item 20: Settings Categories & Search Coverage

    func testSettingsSectionsHaveHeadersUniqueEntriesAndWorkingSearch() {
        let standard = SettingsView.sections(developerMode: false)
        XCTAssertEqual(
            standard.map(\.title),
            ["账号与音源", "常规", "播放", "外观", "存储与数据", "互动", "关于"]
        )
        XCTAssertTrue(standard.allSatisfy { !$0.title.isEmpty && !$0.items.isEmpty })

        let allTitles = standard.flatMap { $0.items.map(\.title) }
        XCTAssertEqual(Set(allTitles).count, allTitles.count)
        for required in [
            "第三方平台登录", "自定义音源", "通用",
            "音质设置", "倍速设置", "播放页", "歌词",
            "主题设置", "背景", "首页与启动",
            "下载管理", "存储与缓存", "备份与恢复",
            "一起听", "软件更新"
        ] {
            XCTAssertTrue(allTitles.contains(required), "Missing settings entry: \(required)")
        }

        // Developer mode appends developer section
        let dev = SettingsView.sections(developerMode: true)
        XCTAssertEqual(dev.last?.title, "开发与诊断")
        XCTAssertEqual(dev.last?.items.map(\.title), ["应用日志", "崩溃记录", "安全模式"])

        // Search matches entry title, keyword, and section header
        let autoSkipResults = SettingsView.filteredSections(query: "播放失败时自动跳过", developerMode: false)
        XCTAssertEqual(autoSkipResults.flatMap(\.items).map(\.title), ["播放页"])

        for query in ["模糊封面", "模糊强度", "压暗程度", "动态背景", "音频律动", " 律动 "] {
            let matches = SettingsView.filteredSections(query: query, developerMode: false)
            XCTAssertEqual(matches.map { $0.section.id }, ["playback"], query)
            XCTAssertEqual(matches.flatMap(\.items).map(\.title), ["播放页"], query)
        }
        for query in ["壁纸", "背景图", "封面背景"] {
            let matches = SettingsView.filteredSections(query: query, developerMode: false)
            XCTAssertEqual(matches.flatMap(\.items).map(\.title), ["背景"], query)
        }
        let blur = SettingsView.filteredSections(query: "模糊", developerMode: false)
        XCTAssertEqual(blur.flatMap(\.items).map(\.title), ["播放页", "背景"])

        let categoryResults = SettingsView.filteredSections(query: "存储与数据", developerMode: false)
        XCTAssertEqual(categoryResults.count, 1)
        XCTAssertEqual(categoryResults.first?.items.map(\.title), ["下载管理", "存储与缓存", "备份与恢复"])
    }

    func testTopToastSurfaceHonorsReduceTransparencyOnBothSystemPaths() {
        XCTAssertEqual(EchoGlassSurface.resolve(reduceTransparency: false, supportsLiquidGlass: true), .liquidGlass)
        XCTAssertEqual(EchoGlassSurface.resolve(reduceTransparency: false, supportsLiquidGlass: false), .material)
        for supported in [true, false] {
            XCTAssertEqual(EchoGlassSurface.resolve(reduceTransparency: true, supportsLiquidGlass: supported), .solid)
        }
    }

    @MainActor
    func testTopToastReplacementAndSkipNoticeFallback() {
        let messages: [String?] = [nil, "音源已切换", "歌词已切换", nil]
        let displayed = messages.map { PlayerTopToast.visibleMessage(playerToast: $0, skipNotice: "已跳过") }
        XCTAssertEqual(displayed, ["已跳过", "音源已切换", "歌词已切换", "已跳过"])
        XCTAssertNil(PlayerTopToast.visibleMessage(playerToast: nil, skipNotice: nil))
    }

    @MainActor
    func testPlayerSheetDetentsAdaptToSpaceAndManualEntry() {
        _ = PlayerSheetCard().playerSheet()
        _ = PlayerSheetCard().playerSheet(expand: true)
        XCTAssertEqual(PlayerSheetStyle.detents(compact: false, expand: false), [.medium, .large])
        XCTAssertEqual(PlayerSheetStyle.detents(compact: true, expand: false), [.custom(CompactPlayerDetent.self), .large])
        XCTAssertNil(CompactPlayerDetent.height(available: 320))
        XCTAssertEqual(CompactPlayerDetent.height(available: 380), 300)
        XCTAssertEqual(CompactPlayerDetent.height(available: 600), 360)
        for compact in [false, true] {
            XCTAssertEqual(PlayerSheetStyle.detents(compact: compact, expand: true), [.large])
        }
    }

    @MainActor
    func testSearchNavigationTapFollowsFocusAndPageLifetime() {
        let controller = SearchNavigationTap.Controller()
        let navigation = UINavigationController(rootViewController: controller)
        navigation.loadViewIfNeeded()
        let bar = navigation.navigationBar
        func installed() -> [UIGestureRecognizer] {
            (bar.gestureRecognizers ?? []).filter { $0.delegate === controller }
        }

        controller.beginAppearanceTransition(true, animated: false)
        controller.endAppearanceTransition()
        XCTAssertTrue(installed().isEmpty)
        controller.dismissKeyboard = {}
        controller.dismissKeyboard = {}
        XCTAssertEqual(installed().count, 1)
        XCTAssertEqual(installed().first?.cancelsTouchesInView, false)
        controller.dismissKeyboard = nil
        XCTAssertTrue(installed().isEmpty)
        controller.dismissKeyboard = {}
        controller.beginAppearanceTransition(false, animated: false)
        controller.endAppearanceTransition()
        XCTAssertTrue(installed().isEmpty)
    }

    @MainActor
    func testSearchNavigationTapExcludesControlsInputAndOtherViews() {
        let bar = UINavigationBar()
        let title = UILabel()
        bar.addSubview(title)
        let accepts = SearchNavigationTap.Controller.isTitleOrBackground
        XCTAssertTrue(accepts(bar, bar))
        XCTAssertTrue(accepts(title, bar))
        XCTAssertFalse(accepts(UIView(), bar))
        XCTAssertFalse(accepts(nil, bar))

        let customButton = UIView()
        customButton.accessibilityTraits = .button
        let controls: [UIView] = [UIButton(), UITextField(), UITextView(), customButton]
        for control in controls {
            let label = UILabel()
            bar.addSubview(control)
            control.addSubview(label)
            XCTAssertFalse(accepts(label, bar))
        }
    }

    // MARK: - Item 21: Clear Cache Secondary Confirmation State

    func testStorageClearConfirmationRequiresConfirmAndCancelDoesNothing() {
        var confirmation = StorageClearConfirmationState()
        XCTAssertFalse(confirmation.isPresented)
        XCTAssertNil(confirmation.pendingTarget)

        // Single-category request shows target & formatted size
        let playbackTarget = StorageClearTarget.playbackCache(bytes: 12_500_000)
        confirmation.request(playbackTarget)
        XCTAssertTrue(confirmation.isPresented)
        XCTAssertEqual(confirmation.pendingTarget, playbackTarget)
        XCTAssertTrue(playbackTarget.confirmationMessage.contains("播放缓存"))
        XCTAssertTrue(playbackTarget.confirmationMessage.contains(StorageClearTarget.formatBytes(12_500_000)))

        // Cancel clears state without producing a confirmed target
        confirmation.cancel()
        XCTAssertFalse(confirmation.isPresented)
        XCTAssertNil(confirmation.confirm())

        // Clear-all caches summarizes all three categories & combined total
        let allTarget = StorageClearTarget.allCaches(
            playbackBytes: 10_000_000,
            coverBytes: 5_000_000,
            lyricsBytes: 500_000
        )
        XCTAssertEqual(allTarget.totalBytes, 15_500_000)
        XCTAssertTrue(allTarget.confirmationMessage.contains("播放缓存"))
        XCTAssertTrue(allTarget.confirmationMessage.contains("封面缓存"))
        XCTAssertTrue(allTarget.confirmationMessage.contains("歌词缓存"))
        XCTAssertTrue(allTarget.confirmationMessage.contains(StorageClearTarget.formatBytes(15_500_000)))

        confirmation.request(allTarget)
        XCTAssertEqual(confirmation.confirm(), allTarget)
        XCTAssertFalse(confirmation.isPresented)
        XCTAssertNil(confirmation.confirm())
    }
}
