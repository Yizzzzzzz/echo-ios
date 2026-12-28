import SwiftUI
import XCTest
@testable import Echo

final class Batch101BTests: XCTestCase {

    // MARK: - Item 2: Destructive Confirmation State & Policy

    func testDestructiveConfirmationStateRequiresExplicitConfirmAndCancelClearsPending() {
        var state = DestructiveConfirmationState<String>()
        XCTAssertFalse(state.isPresented)
        XCTAssertNil(state.pendingPayload)
        XCTAssertNil(state.confirm())

        state.request("track-1")
        XCTAssertTrue(state.isPresented)
        XCTAssertEqual(state.pendingPayload, "track-1")

        // 取消后清空待删态，不可误执行。
        state.cancel()
        XCTAssertFalse(state.isPresented)
        XCTAssertNil(state.pendingPayload)
        XCTAssertNil(state.confirm())

        // 确认仅消费一次，防止重复触发。
        state.request("track-2")
        XCTAssertEqual(state.confirm(), "track-2")
        XCTAssertFalse(state.isPresented)
        XCTAssertNil(state.confirm())
    }

    func testDestructiveActionPolicyDistinguishesHighRiskAndLowRiskActions() {
        let highRisk: [DestructiveActionPolicy.ActionKind] = [
            .deleteLocalMusicFile,
            .deleteDownloadedSong,
            .deletePlaylist,
            .removePlaylistOrFavoriteSongs,
            .deleteRemotePlaylistMirror,
            .overwriteGitHubRemote,
            .clearCoverUrlMappings,
            .safeModeReset,
            .leaveCloudListenTogetherRoom,
            .restoreOriginalLyrics,
            .restoreSongMetadata,
            .overwriteExistingCookie,
            .importConfigOverwrite,
            .clearBackgroundImageOrDefaults,
            .clearLogsOrCrashes,
            .clearQueueKeepingCurrent,
            .removeSavedDlnaDevice
        ]
        for action in highRisk {
            XCTAssertTrue(DestructiveActionPolicy.requiresConfirmation(action), "Expected confirmation for \(action)")
        }

        let lowRisk: [DestructiveActionPolicy.ActionKind] = [
            .saveNewCookie,
            .removeSingleQueueItem,
            .removeSingleSearchHistory,
            .togglePreference,
            .toggleSingleFavoriteHeart
        ]
        for action in lowRisk {
            XCTAssertFalse(DestructiveActionPolicy.requiresConfirmation(action), "Expected no confirmation for \(action)")
        }

        XCTAssertFalse(DestructiveActionPolicy.requiresCookieOverwriteConfirmation(existingCredentialLength: 0))
        XCTAssertTrue(DestructiveActionPolicy.requiresCookieOverwriteConfirmation(existingCredentialLength: 32))

        let spec = DestructiveConfirmationSpec(
            title: "删除文件？",
            message: "将永久删除本地文件。",
            confirmTitle: "删除"
        )
        XCTAssertEqual(spec.cancelTitle, "取消")
    }

    // MARK: - Item 3: Onboarding Steps, Cover Color Selection & QR Album Scan Hints

    func testOnboardingStepCountNavigationAndSkipRules() {
        XCTAssertEqual(OnboardingStep.pageCount, 5)
        XCTAssertEqual(OnboardingStep.lastIndex, 4)
        XCTAssertEqual(
            OnboardingStep.allCases,
            [.welcome, .disclaimer, .theme, .platformLogin, .ready]
        )

        XCTAssertEqual(OnboardingStep.welcome.next(), .disclaimer)
        XCTAssertEqual(OnboardingStep.disclaimer.next(), .theme)
        XCTAssertEqual(OnboardingStep.theme.next(), .platformLogin)
        XCTAssertEqual(OnboardingStep.platformLogin.next(), .ready)
        XCTAssertNil(OnboardingStep.ready.next())

        for step in OnboardingStep.allCases {
            if step == .ready {
                XCTAssertTrue(step.isLast)
                XCTAssertFalse(step.showsTopSkipAllButton)
                XCTAssertEqual(step.primaryButtonTitle, "开始使用")
            } else {
                XCTAssertFalse(step.isLast)
                XCTAssertTrue(step.showsTopSkipAllButton)
                XCTAssertEqual(step.primaryButtonTitle, "继续")
            }
            XCTAssertEqual(step.supportsStepSkip, step == .platformLogin)
        }

        XCTAssertEqual(OnboardingStep.clamped(rawIndex: -2), .welcome)
        XCTAssertEqual(OnboardingStep.clamped(rawIndex: 99), .ready)
    }

    func testOnboardingThemePreviewReflectsCoverColorAndPlatformPreset() {
        let coverPreview = OnboardingThemePreview.make(theme: .qqGreen, coverColorEnabled: true)
        XCTAssertTrue(coverPreview.isCoverColor)
        XCTAssertEqual(coverPreview.title, "封面取色")
        XCTAssertTrue(coverPreview.subtitle.contains("封面"))

        let presetPreview = OnboardingThemePreview.make(theme: .neteaseRed, coverColorEnabled: false)
        XCTAssertFalse(presetPreview.isCoverColor)
        XCTAssertEqual(presetPreview.title, EchoTheme.neteaseRed.displayName)
    }

    @MainActor
    func testThemePresetSelectionSupportsCoverColorToggleSemantics() {
        let theme = ThemeManager()
        let coverColor = CoverColorStore.shared
        let originalTheme = theme.current
        let originalUseSeed = theme.useCustomSeedColor
        let originalSeedHex = theme.seedColorHex
        let originalCoverEnabled = coverColor.isEnabled
        let originalCoverPalette = theme.coverPalette
        defer {
            theme.current = originalTheme
            theme.useCustomSeedColor = originalUseSeed
            theme.seedColorHex = originalSeedHex
            coverColor.isEnabled = originalCoverEnabled
            theme.coverPalette = originalCoverPalette
        }

        // 选中平台预设时关闭封面取色。
        ThemePresetSelection.selectPlatformTheme(.kugouBlue, theme: theme, coverColor: coverColor)
        XCTAssertFalse(coverColor.isEnabled)
        XCTAssertFalse(ThemePresetSelection.isCoverColorSelected(coverColorEnabled: coverColor.isEnabled))
        XCTAssertTrue(
            ThemePresetSelection.isPlatformThemeSelected(
                .kugouBlue,
                current: theme.current,
                useCustomSeedColor: theme.useCustomSeedColor,
                coverColorEnabled: coverColor.isEnabled
            )
        )

        // 选中封面取色时开启封面取色、关闭自定义种子色，平台预设取消选中。
        ThemePresetSelection.selectCoverColor(theme: theme, coverColor: coverColor)
        XCTAssertTrue(coverColor.isEnabled)
        XCTAssertFalse(theme.useCustomSeedColor)
        XCTAssertTrue(ThemePresetSelection.isCoverColorSelected(coverColorEnabled: coverColor.isEnabled))
        for item in EchoTheme.allCases {
            XCTAssertFalse(
                ThemePresetSelection.isPlatformThemeSelected(
                    item,
                    current: theme.current,
                    useCustomSeedColor: theme.useCustomSeedColor,
                    coverColorEnabled: coverColor.isEnabled
                )
            )
        }
    }

    func testQrAlbumScanHelperHintsCoverAllFourPlatformsAndQqChannels() {
        XCTAssertTrue(QrAlbumScanHelper.sameDeviceHint(for: .netease).contains("网易云音乐"))
        XCTAssertTrue(QrAlbumScanHelper.sameDeviceHint(for: .qq, qqChannel: .qq).contains("手机 QQ"))
        XCTAssertTrue(QrAlbumScanHelper.sameDeviceHint(for: .qq, qqChannel: .wechat).contains("微信"))
        XCTAssertTrue(QrAlbumScanHelper.sameDeviceHint(for: .kugou).contains("酷狗音乐"))
        XCTAssertTrue(QrAlbumScanHelper.sameDeviceHint(for: .bilibili).contains("哔哩哔哩"))

        for platform in CredentialPlatform.allCases {
            XCTAssertTrue(QrAlbumScanHelper.savedNotice(for: platform).contains("扫一扫 → 相册"))
        }
    }

    // MARK: - Item 4: PlayMode Animation Policy & Toast Tracker

    func testPlayModeAnimationPolicyRespectsReduceMotionAndMapsModes() {
        let standard = PlayModeAnimationPolicy(reduceMotion: false)
        XCTAssertTrue(standard.usesSpring)
        XCTAssertTrue(standard.usesSymbolReplace)
        XCTAssertTrue(standard.usesToastMotionOffset)
        XCTAssertTrue(standard.usesMatchedGeometrySelection)
        XCTAssertNotNil(standard.iconAnimation)
        XCTAssertNotNil(standard.selectionCapsuleAnimation)
        XCTAssertNotNil(standard.toastAppearAnimation)
        XCTAssertNotNil(standard.toastDismissAnimation)
        XCTAssertNotNil(standard.popupOpenAnimation)
        XCTAssertNotNil(standard.popupCloseAnimation)

        let reduced = PlayModeAnimationPolicy(reduceMotion: true)
        XCTAssertFalse(reduced.usesSpring)
        XCTAssertFalse(reduced.usesSymbolReplace)
        XCTAssertFalse(reduced.usesToastMotionOffset)
        XCTAssertFalse(reduced.usesMatchedGeometrySelection)
        XCTAssertNil(reduced.iconAnimation)
        XCTAssertNil(reduced.selectionCapsuleAnimation)
        XCTAssertNil(reduced.toastAppearAnimation)
        XCTAssertNil(reduced.toastDismissAnimation)
        XCTAssertNil(reduced.popupOpenAnimation)
        XCTAssertNil(reduced.popupCloseAnimation)

        XCTAssertEqual(PlayModeAnimationPolicy.modeTitle(for: .sequence), "顺序播放")
        XCTAssertEqual(PlayModeAnimationPolicy.modeTitle(for: .shuffle), "随机播放")
        XCTAssertEqual(PlayModeAnimationPolicy.modeTitle(for: .repeatOne), "单曲循环")
        XCTAssertEqual(PlayModeAnimationPolicy.modeSymbol(for: .sequence), "repeat")
        XCTAssertEqual(PlayModeAnimationPolicy.modeSymbol(for: .shuffle), "shuffle")
        XCTAssertEqual(PlayModeAnimationPolicy.modeSymbol(for: .repeatOne), "repeat.1")
    }

    func testPlayModeToastTrackerIgnoresUnchangedModeAndGuardsStaleDismiss() {
        var tracker = PlayModeToastTracker()
        XCTAssertNil(tracker.activeMode)
        XCTAssertEqual(tracker.triggerCount, 0)

        // 一起听权限拦截回滚（实际生效值未变）时不触发提示。
        XCTAssertNil(tracker.didCommitModeChange(from: .sequence, to: .sequence))
        XCTAssertNil(tracker.activeMode)
        XCTAssertEqual(tracker.triggerCount, 0)

        // 实际切换生效时触发提示并返回 generation。
        let g1 = tracker.didCommitModeChange(from: .sequence, to: .shuffle)
        XCTAssertNotNil(g1)
        XCTAssertEqual(tracker.activeMode, .shuffle)
        XCTAssertEqual(tracker.triggerCount, 1)

        // 连续快速切换时更新为新模式，旧定时器不可误关新提示。
        let g2 = tracker.didCommitModeChange(from: .shuffle, to: .repeatOne)
        XCTAssertNotNil(g2)
        XCTAssertNotEqual(g1, g2)
        XCTAssertEqual(tracker.activeMode, .repeatOne)
        XCTAssertEqual(tracker.triggerCount, 2)

        XCTAssertFalse(tracker.autoDismiss(for: g1!))
        XCTAssertEqual(tracker.activeMode, .repeatOne)

        XCTAssertTrue(tracker.autoDismiss(for: g2!))
        XCTAssertNil(tracker.activeMode)

        // 重复 dismiss 安全返回 false。
        XCTAssertFalse(tracker.autoDismiss(for: g2!))

        // clear 清空当前提示并使旧 generation 失效。
        let g3 = tracker.didCommitModeChange(from: .repeatOne, to: .sequence)
        XCTAssertNotNil(g3)
        tracker.clear()
        XCTAssertNil(tracker.activeMode)
        XCTAssertFalse(tracker.autoDismiss(for: g3!))
    }
}
