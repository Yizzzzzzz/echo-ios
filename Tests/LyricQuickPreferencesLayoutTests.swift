import XCTest
@testable import Echo

final class LyricQuickPreferencesLayoutTests: XCTestCase {
    func testFittedHeightBounds() {
        let heights = LyricPreferencesSheetMetrics.fittedHeight(measured:bottomInset:compactHeight:)
        // 总高含底部安全区，上限明显低于其它半窗的 .medium。
        XCTAssertEqual(heights(180, 34, false), 252)
        XCTAssertEqual(heights(273, 34, false), 307)
        XCTAssertEqual(heights(420, 34, false), 312)
        XCTAssertEqual(heights(180, 21, true), 228)
        XCTAssertEqual(heights(232, 21, true), 253)
        XCTAssertEqual(heights(300, 21, true), 260)
        XCTAssertEqual(heights(273, 0, false), 273)
    }

    func testInitialHeightForInvalidMeasurements() {
        for value: CGFloat in [0, -1, .nan, .infinity, -.infinity] {
            XCTAssertEqual(LyricPreferencesSheetMetrics.fittedHeight(measured: value, bottomInset: 34, compactHeight: false), 304)
            XCTAssertEqual(LyricPreferencesSheetMetrics.fittedHeight(measured: value, bottomInset: 21, compactHeight: true), 252)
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
