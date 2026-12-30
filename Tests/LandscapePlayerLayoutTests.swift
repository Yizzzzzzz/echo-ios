import SwiftUI
import UIKit
import XCTest
@testable import Echo

final class LandscapePlayerLayoutTests: XCTestCase {
    func testSafeFramesAndButtonSizesAcrossDevices() {
        let cases: [(CGFloat, CGFloat, CGFloat, CGFloat, CGFloat)] = [
            (500, 250, 0, 0, 0), (568, 320, 0, 0, 0), (667, 375, 0, 0, 0),
            (812, 375, 44, 44, 21), (844, 390, 59, 0, 21), (844, 390, 0, 59, 21),
            (932, 430, 59, 59, 21), (1024, 768, 0, 0, 20), (1366, 1024, 0, 0, 20)
        ]
        for (w, h, leading, trailing, bottom) in cases {
            let safe = CGRect(x: leading, y: 0, width: w - leading - trailing, height: h - bottom)
            for control in PlayerControlSize.allCases {
                let layout = LandscapePlayerLayout(size: safe.size, controlSize: control)
                // Q4=B：普通横屏左右严格 50/50，沉浸横屏保持 44/56。
                XCTAssertEqual(layout.leftWidth, (safe.width * 0.5).rounded(.down))
                XCTAssertLessThanOrEqual(abs(layout.leftWidth - (safe.width - layout.leftWidth)), 1)
                XCTAssertEqual(layout.immersiveLeftWidth, (safe.width * 0.44).rounded(.down))
                XCTAssertEqual(layout.leftColumnWidth(immersive: false), layout.leftWidth)
                XCTAssertEqual(layout.leftColumnWidth(immersive: true), layout.immersiveLeftWidth)
                XCTAssertEqual(layout.lyricsRect(immersive: false), layout.lyrics)
                XCTAssertEqual(layout.lyricsRect(immersive: true), layout.immersiveLyrics)
                XCTAssertGreaterThan(layout.lyrics.minX, layout.leftWidth)
                XCTAssertGreaterThan(layout.immersiveLyrics.minX, layout.immersiveLeftWidth)
                XCTAssertGreaterThan(layout.immersiveLyrics.width, layout.lyrics.width)
                let left = [layout.navigation, layout.cover.rect, layout.identity, layout.progress,
                            layout.controls, layout.toolbar]
                for (index, rect) in left.enumerated() {
                    XCTAssertLessThanOrEqual(rect.maxX, layout.leftWidth)
                    for other in left.dropFirst(index + 1) {
                        XCTAssertFalse(rect.intersects(other), "\(safe) \(rect) \(other)")
                    }
                }
                for rect in left + [layout.focusedCover.rect, layout.lyrics, layout.immersiveLyrics] {
                    XCTAssertTrue(safe.contains(rect.offsetBy(dx: leading, dy: 0)))
                    XCTAssertFalse(rect.isEmpty)
                }
                XCTAssertGreaterThan(layout.focusedCover.rect.width, layout.cover.rect.width)
                XCTAssertLessThanOrEqual(layout.focusedCover.rect.maxX, layout.immersiveLeftWidth)
                XCTAssertLessThanOrEqual(layout.focusedCover.rect.maxX, layout.leftWidth)
                XCTAssertTrue(layout.cover.rect.contains(layout.expandButton))
                XCTAssertGreaterThanOrEqual(layout.expandButton.width, 44)
                XCTAssertGreaterThanOrEqual(layout.expandButton.height, 44)
                XCTAssertGreaterThanOrEqual(layout.controls.width, 4 * 44 + layout.controls.height)
                XCTAssertGreaterThanOrEqual(layout.controls.height, 44)
                XCTAssertGreaterThanOrEqual(layout.toolbar.height, 44)
                XCTAssertGreaterThanOrEqual(layout.toolbar.width - 20, 4 * 44)
            }
        }
    }

    func testShortPhoneAndTallTablet() {
        let phone = LandscapePlayerLayout(size: CGSize(width: 724, height: 354), controlSize: .large)
        let pad = LandscapePlayerLayout(size: CGSize(width: 1194, height: 790), controlSize: .large)
        XCTAssertTrue(phone.sideBySide)
        XCTAssertGreaterThan(phone.identity.minX, phone.cover.rect.maxX)
        XCTAssertFalse(pad.sideBySide)
        XCTAssertGreaterThan(pad.identity.minY, pad.cover.rect.maxY)
    }

    func testVeryShortWindowScrollsOnlyTheControlColumn() {
        let layout = LandscapePlayerLayout(size: CGSize(width: 600, height: 220), controlSize: .large)
        XCTAssertEqual(layout.columnHeight(immersive: false), 250)
        XCTAssertEqual(layout.columnHeight(immersive: true), 220)
        XCTAssertLessThan(layout.toolbar.maxY, layout.leftHeight)
        XCTAssertLessThan(layout.cover.rect.maxY, layout.progress.minY)
        XCTAssertLessThan(layout.focusedCover.rect.maxY, 220)
        XCTAssertLessThan(layout.lyrics.maxY, 220)
    }

    func testRightColumnBackgroundExcludesLyricsIncludingLineGaps() {
        for height: CGFloat in [354, 790] {
            let layout = LandscapePlayerLayout(size: CGSize(width: 1024, height: height), controlSize: .medium)
            for immersive in [false, true] {
                let left = layout.leftColumnWidth(immersive: immersive)
                let rect = layout.lyricsRect(immersive: immersive).offsetBy(dx: -left, dy: 0)
                for y in stride(from: rect.minY + 1, to: rect.maxY, by: 1) {
                    XCTAssertEqual(layout.lyricsColumnTarget(at: CGPoint(x: rect.midX, y: y), immersive: immersive), .lyrics)
                }
                for x in [rect.minX - 1, rect.maxX + 1] {
                    XCTAssertEqual(layout.lyricsColumnTarget(at: CGPoint(x: x, y: rect.midY), immersive: immersive), .blank)
                }
                XCTAssertEqual(layout.lyricsColumnTarget(at: CGPoint(x: rect.midX, y: 0), immersive: immersive), .blank)
            }
        }
    }

    func testOnlyCoverAndNavigationCanStartDismissal() {
        let layout = LandscapePlayerLayout(size: CGSize(width: 724, height: 354), controlSize: .medium)
        func dismiss(_ rect: CGRect, dx: CGFloat = 2, dy: CGFloat = 108) -> Bool {
            layout.canDismiss(from: CGPoint(x: rect.midX, y: rect.midY), translation: CGSize(width: dx, height: dy))
        }
        XCTAssertTrue(dismiss(layout.navigation))
        XCTAssertTrue(dismiss(layout.cover.rect))
        XCTAssertFalse(dismiss(layout.navigation, dy: 45))
        XCTAssertFalse(dismiss(layout.cover.rect, dx: 100))
        for rect in [layout.expandButton, layout.lyrics, layout.progress, layout.controls, layout.identity, layout.toolbar] {
            XCTAssertFalse(dismiss(rect))
        }
    }

    func testLandscapeLyricsIndependentOfPortraitPage() {
        for page in [true, false] {
            for settled in [true, false] {
                let wide = PlayerLyricsVisibility(landscape: true, portraitShowing: page,
                                                  portraitInteractive: page, overlaySettled: settled)
                XCTAssertEqual(wide.active, settled)
                XCTAssertEqual(wide.interactive, settled)
                let restored = PlayerLyricsVisibility(landscape: false, portraitShowing: page,
                                                      portraitInteractive: page, overlaySettled: settled)
                XCTAssertEqual(restored.active, settled && page)
                XCTAssertEqual(restored.interactive, page)
            }
        }
    }

    func testPageTypographyPreservesLargeAndDefaultSizes() {
        for (primary, secondary) in [(24.0, 15.0), (34.0, 22.0)] {
            let type = LyricsTypography(page: primary, translation: secondary)
            XCTAssertEqual(type.primary, CGFloat(primary))
            XCTAssertEqual(type.secondary, CGFloat(secondary))
        }
        XCTAssertEqual(LyricsTypography(page: 16, translation: 10), LyricsTypography(page: 20, translation: 13))
        XCTAssertEqual(LyricsTypography(page: 36, translation: 24), LyricsTypography(page: 34, translation: 22))
    }

    @MainActor
    func testLandscapeMenuEnablesLyricActionsAndImmersionTogether() throws {
        for wide in [false, true] {
            let state = PlayerMoreOptionsState(
                songID: "test", isFavorite: false, isDisliked: false, hasPlaylists: false,
                downloadedURL: nil, displayTitle: "", displayArtist: "", publicURL: nil,
                isShowingLyrics: true, landscapePlayer: wide, lyricDisplayMode: .bilingual,
                buttonSize: 44, accessibilityLabel: "更多选项"
            )
            let actions = PlayerMoreOptionsActions(
                onShowLyricPreferences: {}, onStartSelectingLines: {}, onImmersive: {}
            )
            let menu = PlayerMoreMenuBuilder.buildMenu(state: state, actions: actions)
            let items = menu.children.compactMap { $0 as? UIMenu }.flatMap { $0.children }
            let preferences = try XCTUnwrap(items.first { $0.title == "调整歌词行为" } as? UIAction)
            let share = try XCTUnwrap(items.first { $0.title == "选行复制 / 分享卡" } as? UIAction)
            let focus = try XCTUnwrap(items.first { $0.title == "沉浸模式" } as? UIAction)
            XCTAssertFalse(preferences.attributes.contains(.disabled))
            XCTAssertFalse(share.attributes.contains(.disabled))
            XCTAssertEqual(focus.attributes.contains(.disabled), !wide)
        }
    }
}
