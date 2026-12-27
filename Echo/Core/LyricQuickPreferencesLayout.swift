import Foundation

struct LyricsTypography: Equatable {
    static let primaryRange = 20.0...34.0
    static let secondaryRange = 13.0...22.0
    let primary: CGFloat
    let secondary: CGFloat

    init(page: Double, translation: Double) {
        primary = CGFloat(Self.clamp(page, Self.primaryRange))
        secondary = CGFloat(Self.clamp(translation, Self.secondaryRange))
    }

    static func clamp(_ value: Double, _ range: ClosedRange<Double>) -> Double {
        min(range.upperBound, max(range.lowerBound, value))
    }
}

enum LyricQuickPreferencesLayout {
    enum Page: String, CaseIterable {
        case delay = "延迟", size = "字号", alignment = "对齐"
    }
    static let initialPage = Page.delay

    static func shouldClose(immersive: Bool, selecting: Bool, sheet: Bool,
                            leaving: Bool, modeMenu: Bool, changingPage: Bool) -> Bool {
        immersive || selecting || sheet || leaving || modeMenu || changingPage
    }

    static func width(available: CGFloat, leftColumn: CGFloat) -> CGFloat {
        max(0, min(available / 2, leftColumn, 480) - 16)
    }

    static func height(_ scaled: CGFloat) -> CGFloat { min(184, max(156, scaled)) }
}
