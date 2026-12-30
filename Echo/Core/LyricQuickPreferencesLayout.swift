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

enum LyricPreferencesAppearance {
    static let iconSystemName = "slider.horizontal.3"
}

struct LyricsBottomBarSpec: Equatable {
    let iconFontSize: CGFloat
    let iconFrame: CGFloat
    let modeBadgeSize: CGFloat
    let playDiameter: CGFloat
    let spacing: CGFloat

    init(isCompact: Bool, widthCompact: Bool) {
        // 图标和播放键尺寸只随高度紧凑度变化，窄屏只收紧间距。
        iconFontSize = isCompact ? 18 : 20
        iconFrame = isCompact ? 38 : 42
        modeBadgeSize = isCompact ? 22 : 24
        playDiameter = isCompact ? 48 : 56
        spacing = (isCompact || widthCompact) ? 6 : 10
    }
}

enum LyricPreferencesSheetMetrics {
    /// detent 是含底部安全区的总高，内容自然高需加上安全区才不会被迫滚动；
    /// 上限仍明显低于其它半窗的 .medium（约半屏），背后歌词保持可见。
    static func fittedHeight(measured: CGFloat, bottomInset: CGFloat, compactHeight: Bool) -> CGFloat {
        guard measured.isFinite, measured > 0 else { return compactHeight ? 252 : 304 }
        let total = measured + max(0, bottomInset.isFinite ? bottomInset : 0)
        return compactHeight ? min(max(total, 228), 260) : min(max(total, 252), 312)
    }
}
