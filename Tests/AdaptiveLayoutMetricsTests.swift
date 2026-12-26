import SwiftUI
import UIKit
import XCTest
@testable import Echo

final class AdaptiveLayoutMetricsTests: XCTestCase {
    func testPhoneLandscapeLabelsCompactChromeAndMinimumTargets() {
        for size in [CGSize(width: 568, height: 320), CGSize(width: 667, height: 375),
                     CGSize(width: 730, height: 369), CGSize(width: 932, height: 430)] {
            let standard = AdaptiveLayoutMetrics(contentSize: size, insets: EdgeInsets(), idiom: .phone,
                                                 accessibilitySize: false)
            XCTAssertTrue(standard.usesLandscapePlayer)
            XCTAssertTrue(standard.sidebarShowsLabels)
            XCTAssertTrue(standard.compactChrome)
            XCTAssertFalse(standard.iconsOnly)
            XCTAssertTrue((112...132).contains(standard.sidebarWidth))
            XCTAssertGreaterThanOrEqual(standard.sidebarWidth - 16, 44)
            XCTAssertGreaterThanOrEqual(AdaptiveLayoutMetrics.minimumTarget, 44)

            let large = AdaptiveLayoutMetrics(contentSize: size, insets: EdgeInsets(), idiom: .phone,
                                              accessibilitySize: true)
            XCTAssertTrue(large.usesLandscapePlayer)
            XCTAssertTrue(large.sidebarShowsLabels)
            XCTAssertTrue(large.compactChrome)
            XCTAssertEqual(large.sidebarWidth, 148)
        }
    }

    func testIndependentInsetsDoNotShrinkContentTwice() {
        let safe = CGSize(width: 780, height: 369)
        for leading: CGFloat in [5, 59] {
            let insets = EdgeInsets(top: 0, leading: leading, bottom: 21, trailing: 64 - leading)
            let layout = AdaptiveLayoutMetrics(contentSize: safe, insets: insets, idiom: .phone)
            XCTAssertEqual(layout.surface, CGRect(x: -leading, y: 0, width: 844, height: 390))
            XCTAssertEqual(layout.surface.maxX, safe.width + insets.trailing)
            XCTAssertEqual(layout.contentSize, safe)
            XCTAssertEqual(layout.sidebarWidth, 125)
            XCTAssertTrue(layout.sidebarShowsLabels)
            XCTAssertTrue(layout.compactChrome)
            XCTAssertEqual(FullPlayerView.surfaceFrame(contentSize: safe, insets: insets), layout.surface)
        }
    }

    func testPortraitAndKeyboardKeepBottomNavigation() {
        for height: CGFloat in [760, 300] {
            let layout = AdaptiveLayoutMetrics(contentSize: CGSize(width: 393, height: height),
                                               insets: EdgeInsets(), idiom: .phone)
            XCTAssertEqual(layout.sidebarWidth, 0)
            XCTAssertFalse(layout.usesLandscapePlayer)
            XCTAssertFalse(layout.sidebarShowsLabels)
            XCTAssertFalse(layout.compactChrome)
        }
    }

    func testPadAndSplitWindow() {
        func pad(_ width: CGFloat, _ height: CGFloat, large: Bool = false) -> AdaptiveLayoutMetrics {
            AdaptiveLayoutMetrics(contentSize: CGSize(width: width, height: height),
                                  insets: EdgeInsets(), idiom: .pad, accessibilitySize: large)
        }
        let widePad = pad(1194, 790)
        XCTAssertEqual(widePad.sidebarWidth, 220)
        XCTAssertTrue(widePad.usesLandscapePlayer)
        XCTAssertTrue(widePad.sidebarShowsLabels)
        XCTAssertFalse(widePad.compactChrome)
        XCTAssertFalse(widePad.iconsOnly)

        XCTAssertFalse(pad(810, 1080).usesLandscapePlayer)
        XCTAssertFalse(pad(810, 1080).iconsOnly)
        XCTAssertTrue(pad(810, 1080).sidebarShowsLabels)
        XCTAssertTrue(pad(810, 1080, large: true).iconsOnly)
        XCTAssertTrue(pad(810, 1080, large: true).compactChrome)
        XCTAssertTrue(pad(640, 790).iconsOnly)
        XCTAssertFalse(pad(640, 790).sidebarShowsLabels)
        XCTAssertTrue(pad(640, 790).compactChrome)

        XCTAssertEqual(pad(375, 790).sidebarWidth, 0)
        XCTAssertFalse(pad(375, 790).usesLandscapePlayer)
        XCTAssertFalse(pad(375, 790).compactChrome)
    }

    func testHidingHomePreservesVisibleSelection() {
        for tab in 0...2 {
            XCTAssertEqual(AdaptiveLayoutMetrics.visibleSelection(tab, hideHome: false), tab)
            XCTAssertEqual(AdaptiveLayoutMetrics.visibleSelection(tab, hideHome: true), max(1, tab))
        }
    }

    func testSidebarSettingsTabFallsBackWhenReturningToPortrait() {
        let settings = AdaptiveLayoutMetrics.settingsTabIndex
        // 横屏侧栏存在时允许停留在设置页
        XCTAssertEqual(
            AdaptiveLayoutMetrics.resolvedSelection(selectedTab: settings, lastNonSettingsTab: 2, hasSidebar: true, hideHome: false),
            settings
        )
        // 旋转回竖屏（无侧栏）时自动退回上一个普通标签，防止白屏
        XCTAssertEqual(
            AdaptiveLayoutMetrics.resolvedSelection(selectedTab: settings, lastNonSettingsTab: 2, hasSidebar: false, hideHome: false),
            2
        )
        XCTAssertEqual(
            AdaptiveLayoutMetrics.resolvedSelection(selectedTab: settings, lastNonSettingsTab: 0, hasSidebar: false, hideHome: false),
            0
        )
        // 隐藏首页标签时，若上一个普通标签为首页则落到搜索页
        XCTAssertEqual(
            AdaptiveLayoutMetrics.resolvedSelection(selectedTab: settings, lastNonSettingsTab: 0, hasSidebar: false, hideHome: true),
            1
        )
    }

    func testOrientationLockPolicyAndSettingsSearchKeywords() {
        // #9：仅限 iPhone 受开关控制，iPad 始终自由旋转
        XCTAssertEqual(
            EchoOrientationController.supportedOrientations(allowLandscape: true, idiom: .phone),
            .allButUpsideDown
        )
        XCTAssertEqual(
            EchoOrientationController.supportedOrientations(allowLandscape: false, idiom: .phone),
            .portrait
        )
        XCTAssertEqual(
            EchoOrientationController.supportedOrientations(allowLandscape: false, idiom: .pad),
            .all
        )
        XCTAssertEqual(
            EchoOrientationController.supportedOrientations(allowLandscape: true, idiom: .pad),
            .all
        )

        for keyword in ["旋转", "横屏", "竖屏", "屏幕方向"] {
            let matches = SettingsView.filteredSections(query: keyword, developerMode: false)
            XCTAssertTrue(
                matches.contains(where: { $0.items.contains(where: { $0.title == "通用" }) }),
                "关键词 \(keyword) 应匹配设置→通用"
            )
        }
    }

    @MainActor
    func testOrientationGeometryFailureLoggingAndScenePriority() {
        XCTAssertLessThan(
            EchoOrientationController.scenePriority(.foregroundActive),
            EchoOrientationController.scenePriority(.foregroundInactive)
        )
        XCTAssertLessThan(
            EchoOrientationController.scenePriority(.foregroundInactive),
            EchoOrientationController.scenePriority(.background)
        )
        XCTAssertLessThan(
            EchoOrientationController.scenePriority(.background),
            EchoOrientationController.scenePriority(.unattached)
        )

        let error = NSError(
            domain: "UIWindowSceneErrorDomain",
            code: 42,
            userInfo: [NSLocalizedDescriptionKey: "Geometry update rejected"]
        )
        let formatted = EchoOrientationController.formatGeometryUpdateFailure(
            error,
            sceneState: .foregroundActive
        )
        XCTAssertTrue(formatted.contains("UIWindowSceneErrorDomain"))
        XCTAssertTrue(formatted.contains("42"))
        XCTAssertTrue(formatted.contains("Geometry update rejected"))

        var loggedMessages: [String] = []
        EchoOrientationController.handleGeometryUpdateFailure(
            error,
            sceneState: .foregroundActive,
            scheduleRetry: false,
            logger: { loggedMessages.append($0) }
        )
        XCTAssertEqual(loggedMessages, [formatted])
    }
}
