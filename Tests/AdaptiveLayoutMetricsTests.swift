import SwiftUI
import UIKit
import XCTest
@testable import Echo

final class AdaptiveLayoutMetricsTests: XCTestCase {
    func testPhoneLandscapeIconsAndMinimumTargets() {
        for size in [CGSize(width: 568, height: 320), CGSize(width: 667, height: 375),
                     CGSize(width: 730, height: 369), CGSize(width: 932, height: 430)] {
            let layout = AdaptiveLayoutMetrics(contentSize: size, insets: EdgeInsets(), idiom: .phone,
                                               accessibilitySize: true)
            XCTAssertTrue(layout.usesLandscapePlayer)
            XCTAssertTrue(layout.iconsOnly)
            XCTAssertTrue((60...72).contains(layout.sidebarWidth))
            XCTAssertGreaterThanOrEqual(layout.sidebarWidth - 16, 44)
            XCTAssertGreaterThanOrEqual(AdaptiveLayoutMetrics.minimumTarget, 44)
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
            XCTAssertEqual(layout.sidebarWidth, 66)
            XCTAssertEqual(FullPlayerView.surfaceFrame(contentSize: safe, insets: insets), layout.surface)
        }
    }

    func testPortraitAndKeyboardKeepBottomNavigation() {
        for height: CGFloat in [760, 300] {
            let layout = AdaptiveLayoutMetrics(contentSize: CGSize(width: 393, height: height),
                                               insets: EdgeInsets(), idiom: .phone)
            XCTAssertEqual(layout.sidebarWidth, 0)
            XCTAssertFalse(layout.usesLandscapePlayer)
        }
    }

    func testPadAndSplitWindow() {
        func pad(_ width: CGFloat, _ height: CGFloat, large: Bool = false) -> AdaptiveLayoutMetrics {
            AdaptiveLayoutMetrics(contentSize: CGSize(width: width, height: height),
                                  insets: EdgeInsets(), idiom: .pad, accessibilitySize: large)
        }
        XCTAssertEqual(pad(1194, 790).sidebarWidth, 220)
        XCTAssertTrue(pad(1194, 790).usesLandscapePlayer)
        XCTAssertFalse(pad(810, 1080).usesLandscapePlayer)
        XCTAssertFalse(pad(810, 1080).iconsOnly)
        XCTAssertTrue(pad(810, 1080, large: true).iconsOnly)
        XCTAssertTrue(pad(640, 790).iconsOnly)
        XCTAssertEqual(pad(375, 790).sidebarWidth, 0)
        XCTAssertFalse(pad(375, 790).usesLandscapePlayer)
    }

    func testHidingHomePreservesVisibleSelection() {
        for tab in 0...2 {
            XCTAssertEqual(AdaptiveLayoutMetrics.visibleSelection(tab, hideHome: false), tab)
            XCTAssertEqual(AdaptiveLayoutMetrics.visibleSelection(tab, hideHome: true), max(1, tab))
        }
    }
}
