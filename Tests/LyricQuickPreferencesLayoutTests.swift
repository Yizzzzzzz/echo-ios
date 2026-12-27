import XCTest
@testable import Echo

final class LyricQuickPreferencesLayoutTests: XCTestCase {
    typealias Dock = LyricQuickPreferencesLayout

    func testOpeningAndAdaptiveHeight() {
        XCTAssertEqual(Dock.initialPage, .delay)
        XCTAssertEqual(Dock.height(100), 156)
        XCTAssertEqual(Dock.height(168), 168)
        XCTAssertEqual(Dock.height(220), 184)
    }

    func testDismissalMatrix() {
        for bits in 0..<64 {
            func flag(_ bit: Int) -> Bool { bits & (1 << bit) != 0 }
            XCTAssertEqual(Dock.shouldClose(immersive: flag(0), selecting: flag(1), sheet: flag(2),
                                            leaving: flag(3), modeMenu: flag(4), changingPage: flag(5)), bits != 0)
        }
    }

    func testLandscapeStaysLeftOfLyrics() {
        for width: CGFloat in [500, 667, 725, 1024, 1366] {
            for left in [width * 0.44, floor(width / 2), width * 0.6] {
                let dock = Dock.width(available: width, leftColumn: left)
                XCTAssertLessThanOrEqual(dock, left)
                XCTAssertLessThanOrEqual(dock, width / 2)
                XCTAssertGreaterThan(dock, 200)
            }
        }
    }

    func testEverySliderStepChangesTypography() {
        for step in 0...9 {
            let type = LyricsTypography(page: Double(20 + step), translation: Double(13 + step))
            XCTAssertEqual(type.primary, CGFloat(20 + step))
            XCTAssertEqual(type.secondary, CGFloat(13 + step))
        }
        XCTAssertEqual(LyricsTypography(page: 14, translation: 11), LyricsTypography(page: 20, translation: 13))
    }
}
