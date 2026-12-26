import UIKit
import SwiftUI

enum EchoTheme: String, CaseIterable, Identifiable, Codable {
    case qqGreen
    case neteaseRed
    case kugouBlue
    case bilibiliPink
    case deepBlack
    case wisteria

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .qqGreen: return "QQ绿"
        case .neteaseRed: return "网易云红"
        case .kugouBlue: return "酷狗蓝"
        case .bilibiliPink: return "B站粉"
        case .deepBlack: return "深邃黑"
        case .wisteria: return "紫藤"
        }
    }

    var accentColor: Color { palette.primary }

    var palette: PlatformPalette {
        switch self {
        case .qqGreen: return Self.qqGreenColors
        case .neteaseRed: return Self.neteaseRedColors
        case .kugouBlue: return Self.kugouBlueColors
        case .bilibiliPink: return Self.bilibiliPinkColors
        case .deepBlack: return Self.deepBlackColors
        case .wisteria: return Self.wisteriaColors
        }
    }

    private static let qqGreenColors = PlatformPalette(
        primary: adaptive(0x146B41, 0x31C27C),
        onPrimary: adaptive(0xFFFFFF, 0x00381D),
        background: adaptive(0xF3FAF6, 0x0E1612),
        onSurface: adaptive(0x121F18, 0xE5F2EA),
        onSurfaceVariant: adaptive(0x3B4F44, 0xB6CCBF),
        surfaceContainerLow: adaptive(0xDFEFE6, 0x18241E),
        primaryContainer: adaptive(0xA8EBC8, 0x145C38),
        onPrimaryContainer: adaptive(0x05381F, 0xC8F3DC),
        surfaceContainerHigh: adaptive(0xCBE0D4, 0x26382E),
        secondaryContainer: adaptive(0xD2EEDF, 0x254D39),
        onSecondaryContainer: adaptive(0x103523, 0xD2EEDF),
        container: adaptive(0xC7F0DA, 0x143E29),
        containerEnd: adaptive(0xEAF7F0, 0x101D16),
        onContainer: adaptive(0x05381F, 0xC8F3DC),
        onContainerVariant: adaptive(0x2B533E, 0x9FC2AE)
    )

    private static let neteaseRedColors = PlatformPalette(
        primary: adaptive(0xAE1B18, 0xFF6B63),
        onPrimary: adaptive(0xFFFFFF, 0x4D0806),
        background: adaptive(0xFDF6F5, 0x171111),
        onSurface: adaptive(0x231918, 0xF4E6E4),
        onSurfaceVariant: adaptive(0x564240, 0xCDB3AF),
        surfaceContainerLow: adaptive(0xF3E2DF, 0x261C1B),
        primaryContainer: adaptive(0xFFDAD6, 0x7A1714),
        onPrimaryContainer: adaptive(0x410402, 0xFFDAD6),
        surfaceContainerHigh: adaptive(0xE5CCC8, 0x382A28),
        secondaryContainer: adaptive(0xFCDCD7, 0x5D3A35),
        onSecondaryContainer: adaptive(0x2E1411, 0xFCDCD7),
        container: adaptive(0xFCE0DC, 0x4D1816),
        containerEnd: adaptive(0xFBF0EE, 0x1F1515),
        onContainer: adaptive(0x410402, 0xFFDAD6),
        onContainerVariant: adaptive(0x633F3B, 0xD1B0AC)
    )

    private static let kugouBlueColors = PlatformPalette(
        primary: adaptive(0x0760B0, 0x5CB8FF),
        onPrimary: adaptive(0xFFFFFF, 0x003159),
        background: adaptive(0xF3F8FD, 0x0D141C),
        onSurface: adaptive(0x131D26, 0xE4EEF8),
        onSurfaceVariant: adaptive(0x3E4E5E, 0xA9BCD0),
        surfaceContainerLow: adaptive(0xE0ECF7, 0x17222E),
        primaryContainer: adaptive(0xCDE7FF, 0x0A4B85),
        onPrimaryContainer: adaptive(0x00284D, 0xCDE7FF),
        surfaceContainerHigh: adaptive(0xCCDFF0, 0x253647),
        secondaryContainer: adaptive(0xD3E7FA, 0x2B4863),
        onSecondaryContainer: adaptive(0x102A40, 0xD3E7FA),
        container: adaptive(0xD1E8FC, 0x103457),
        containerEnd: adaptive(0xEAF3FC, 0x111B26),
        onContainer: adaptive(0x00284D, 0xCDE7FF),
        onContainerVariant: adaptive(0x2F4B66, 0x9FBAD4)
    )

    private static let bilibiliPinkColors = PlatformPalette(
        primary: adaptive(0xA62452, 0xFF8AB0),
        onPrimary: adaptive(0xFFFFFF, 0x540C28),
        background: adaptive(0xFDF5F8, 0x171014),
        onSurface: adaptive(0x23181C, 0xF5E5EB),
        onSurfaceVariant: adaptive(0x564048, 0xCDB1BC),
        surfaceContainerLow: adaptive(0xF4E1E8, 0x261B20),
        primaryContainer: adaptive(0xFFD8E4, 0x7D1F43),
        onPrimaryContainer: adaptive(0x470820, 0xFFD8E4),
        surfaceContainerHigh: adaptive(0xE5CBD5, 0x382931),
        secondaryContainer: adaptive(0xFCD9E5, 0x5E3947),
        onSecondaryContainer: adaptive(0x30121E, 0xFCD9E5),
        container: adaptive(0xFCDCE7, 0x4F1A2F),
        containerEnd: adaptive(0xFBEFF3, 0x20151B),
        onContainer: adaptive(0x470820, 0xFFD8E4),
        onContainerVariant: adaptive(0x633B4A, 0xD4B0BE)
    )

    private static let deepBlackColors = PlatformPalette(
        primary: adaptive(0x1A1C1E, 0xE8EAED),
        onPrimary: adaptive(0xFFFFFF, 0x121316),
        background: adaptive(0xF6F6F8, 0x090A0C),
        onSurface: adaptive(0x161719, 0xECEDEF),
        onSurfaceVariant: adaptive(0x484B50, 0xB2B6BD),
        surfaceContainerLow: adaptive(0xE7E8EC, 0x181A1E),
        primaryContainer: adaptive(0xE0E2E6, 0x33363B),
        onPrimaryContainer: adaptive(0x111315, 0xF1F3F5),
        surfaceContainerHigh: adaptive(0xD6D9DF, 0x292C33),
        secondaryContainer: adaptive(0xE4E6EA, 0x2D3035),
        onSecondaryContainer: adaptive(0x1A1C1E, 0xE4E6EA),
        container: adaptive(0xE2E4E8, 0x22252A),
        containerEnd: adaptive(0xF1F2F5, 0x101215),
        onContainer: adaptive(0x111315, 0xF1F3F5),
        onContainerVariant: adaptive(0x45484E, 0xB4B8C0)
    )

    private static let wisteriaColors = PlatformPalette(
        primary: adaptive(0x6842B5, 0xC7B0FF),
        onPrimary: adaptive(0xFFFFFF, 0x2E1463),
        background: adaptive(0xF8F5FD, 0x120F18),
        onSurface: adaptive(0x1C1824, 0xECE6F6),
        onSurfaceVariant: adaptive(0x494257, 0xC0B6D2),
        surfaceContainerLow: adaptive(0xEAE3F6, 0x211B2D),
        primaryContainer: adaptive(0xE9DDFF, 0x4A2B8A),
        onPrimaryContainer: adaptive(0x24065A, 0xE9DDFF),
        surfaceContainerHigh: adaptive(0xD9CEEC, 0x332B44),
        secondaryContainer: adaptive(0xE8DEF8, 0x493E62),
        onSecondaryContainer: adaptive(0x1E1433, 0xE8DEF8),
        container: adaptive(0xE8DDFC, 0x342159),
        containerEnd: adaptive(0xF4EFFB, 0x191423),
        onContainer: adaptive(0x24065A, 0xE9DDFF),
        onContainerVariant: adaptive(0x4A3D63, 0xC3B6DB)
    )
}

// Light and dark pairs from Android PlatformTheme.kt, including header colors.
struct PlatformPalette {
    let primary: Color
    let onPrimary: Color
    let background: Color
    let onSurface: Color
    let onSurfaceVariant: Color
    let surfaceContainerLow: Color
    let primaryContainer: Color
    let onPrimaryContainer: Color
    let surfaceContainerHigh: Color
    let secondaryContainer: Color
    let onSecondaryContainer: Color
    let container: Color
    let containerEnd: Color
    let onContainer: Color
    let onContainerVariant: Color

    var header: LinearGradient {
        LinearGradient(colors: [container, containerEnd], startPoint: .leading, endPoint: .trailing)
    }
}

private func adaptive(_ light: Int, _ dark: Int) -> Color {
    Color(uiColor: UIColor { traits in
        let rgb = traits.userInterfaceStyle == .dark ? dark : light
        return UIColor(red: CGFloat(rgb >> 16) / 255,
                       green: CGFloat((rgb >> 8) & 255) / 255,
                       blue: CGFloat(rgb & 255) / 255, alpha: 1)
    })
}

enum EchoColorSchemePreference: String, CaseIterable, Identifiable, Codable {
    case system
    case light
    case dark

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .system: return "跟随系统"
        case .light: return "浅色"
        case .dark: return "深色"
        }
    }

    var uiUserInterfaceStyle: UIUserInterfaceStyle {
        switch self {
        case .system: return .unspecified
        case .light: return .light
        case .dark: return .dark
        }
    }
}

enum ThemeColorHelper {
    static func parseHexRGB(_ hex: String) -> (r: Double, g: Double, b: Double)? {
        let cleaned = hex.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "#", with: "")
        guard cleaned.count == 6, let value = UInt32(cleaned, radix: 16) else { return nil }
        let r = Double((value >> 16) & 0xFF) / 255.0
        let g = Double((value >> 8) & 0xFF) / 255.0
        let b = Double(value & 0xFF) / 255.0
        return (r, g, b)
    }

    static func color(fromHex hex: String) -> Color? {
        guard let rgb = parseHexRGB(hex) else { return nil }
        return Color(red: rgb.r, green: rgb.g, blue: rgb.b)
    }

    static func hexString(from color: Color) -> String {
        let ui = UIColor(color)
        var r: CGFloat = 0
        var g: CGFloat = 0
        var b: CGFloat = 0
        var a: CGFloat = 0
        guard ui.getRed(&r, green: &g, blue: &b, alpha: &a) else {
            return "#146B41"
        }
        return String(
            format: "#%02X%02X%02X",
            Int((max(0, min(1, r)) * 255).rounded()),
            Int((max(0, min(1, g)) * 255).rounded()),
            Int((max(0, min(1, b)) * 255).rounded())
        )
    }

    /// Opaque selected-capsule container for derived palettes: the seed blended
    /// at 22% over the card surface (white in light, #1C1C1E in dark). Unlike a
    /// translucent `seed.opacity(0.22)`, the result does not depend on whatever
    /// is behind the capsule, so the fallback `onPrimaryContainer` foreground
    /// keeps its contrast and Reduce Transparency is honored.
    static func opaquePrimaryContainer(seed: Color) -> Color {
        Color(uiColor: UIColor { traits in
            let base: UIColor = traits.userInterfaceStyle == .dark
                ? UIColor(red: 28.0 / 255.0, green: 28.0 / 255.0, blue: 30.0 / 255.0, alpha: 1)
                : .white
            let resolved = UIColor(seed).resolvedColor(with: traits)
            var sr: CGFloat = 0
            var sg: CGFloat = 0
            var sb: CGFloat = 0
            var br: CGFloat = 0
            var bg: CGFloat = 0
            var bb: CGFloat = 0
            guard resolved.getRed(&sr, green: &sg, blue: &sb, alpha: nil),
                  base.getRed(&br, green: &bg, blue: &bb, alpha: nil) else {
                return base
            }
            let t: CGFloat = 0.22
            return UIColor(
                red: sr * t + br * (1 - t),
                green: sg * t + bg * (1 - t),
                blue: sb * t + bb * (1 - t),
                alpha: 1
            )
        })
    }

    static func relativeLuminance(r: Double, g: Double, b: Double) -> Double {
        func linear(_ c: Double) -> Double {
            let clamped = max(0, min(1, c))
            return clamped <= 0.03928 ? clamped / 12.92 : pow((clamped + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * linear(r) + 0.7152 * linear(g) + 0.0722 * linear(b)
    }

    static func contrastRatio(l1: Double, l2: Double) -> Double {
        let hi = max(l1, l2)
        let lo = min(l1, l2)
        return (hi + 0.05) / (lo + 0.05)
    }

    /// 语义 onAccent 前景色：按解析后的背景亮度自动选深色墨字或纯白，避免白底白字/浅底白字。
    static func contrastingOnAccent(for background: Color) -> Color {
        Color(uiColor: UIColor { traits in
            let resolved = UIColor(background).resolvedColor(with: traits)
            var r: CGFloat = 0
            var g: CGFloat = 0
            var b: CGFloat = 0
            var a: CGFloat = 0
            guard resolved.getRed(&r, green: &g, blue: &b, alpha: &a) else {
                return .white
            }
            let lum = relativeLuminance(r: Double(r), g: Double(g), b: Double(b))
            let whiteContrast = contrastRatio(l1: 1.0, l2: lum)
            let darkInk = UIColor(red: 0.08, green: 0.09, blue: 0.11, alpha: 1)
            let darkLum = relativeLuminance(r: 0.08, g: 0.09, b: 0.11)
            let darkContrast = contrastRatio(l1: lum, l2: darkLum)
            return whiteContrast >= 4.5 || whiteContrast >= darkContrast ? .white : darkInk
        })
    }

    /// 浅色/深色弹窗通用安全强调色：若原色相对弹窗表面（浅色取 0.85 亮度，深色取 0.026 亮度）
    /// 对比度不足 4.5:1，则沿原色相自动压暗（浅色模式）或提亮降饱和（深色模式）至 >= 4.5:1。
    static func safeTintColor(for baseColor: Color, minimumContrast: Double = 4.5) -> Color {
        Color(uiColor: UIColor { traits in
            let resolved = UIColor(baseColor).resolvedColor(with: traits)
            return adjustedTintUIColor(
                from: resolved,
                isDark: traits.userInterfaceStyle == .dark,
                minimumContrast: minimumContrast
            )
        })
    }

    static func adjustedTintUIColor(
        from resolved: UIColor,
        isDark: Bool,
        minimumContrast: Double = 4.5
    ) -> UIColor {
        // 浅色玻璃弹窗底偏灰白（~0.85），深色浮层玻璃底偏深灰（~0.026）；满足此基准则白底/黑底亦达标。
        let referenceLuminance: Double = isDark ? 0.026 : 0.85

        func luminance(of color: UIColor) -> Double? {
            var r: CGFloat = 0
            var g: CGFloat = 0
            var b: CGFloat = 0
            var a: CGFloat = 0
            guard color.getRed(&r, green: &g, blue: &b, alpha: &a) else { return nil }
            return relativeLuminance(r: Double(r), g: Double(g), b: Double(b))
        }

        guard let initialLum = luminance(of: resolved) else {
            return isDark
                ? UIColor(red: 0.90, green: 0.92, blue: 0.96, alpha: 1)
                : UIColor(red: 0.10, green: 0.12, blue: 0.16, alpha: 1)
        }
        if contrastRatio(l1: referenceLuminance, l2: initialLum) >= minimumContrast {
            return resolved
        }

        var h: CGFloat = 0
        var s: CGFloat = 0
        var v: CGFloat = 0
        var a: CGFloat = 1
        guard resolved.getHue(&h, saturation: &s, brightness: &v, alpha: &a) else {
            return isDark ? .white : UIColor(red: 0.10, green: 0.12, blue: 0.16, alpha: 1)
        }

        if !isDark {
            // 浅色模式：保持色相、按需压暗亮度至 >= minimumContrast。
            let targetS: CGFloat = s < 0.10 ? s : min(0.90, max(s, 0.35))
            var lo: CGFloat = 0
            var hi: CGFloat = max(0, min(1, v))
            var best = UIColor(hue: h, saturation: targetS, brightness: 0, alpha: 1)
            for _ in 0..<18 {
                let mid = (lo + hi) * 0.5
                let candidate = UIColor(hue: h, saturation: targetS, brightness: mid, alpha: 1)
                if let lum = luminance(of: candidate),
                   contrastRatio(l1: referenceLuminance, l2: lum) >= minimumContrast {
                    best = candidate
                    lo = mid
                } else {
                    hi = mid
                }
            }
            return best
        } else {
            // 深色模式：优先提高亮度至 1.0；若高饱和蓝/紫仍不足 4.5:1，再适度降低饱和度向浅色相靠拢。
            let fullBright = UIColor(hue: h, saturation: s, brightness: 1.0, alpha: 1)
            if let fullLum = luminance(of: fullBright),
               contrastRatio(l1: fullLum, l2: referenceLuminance) >= minimumContrast {
                var lo: CGFloat = max(0, min(1, v))
                var hi: CGFloat = 1.0
                var best = fullBright
                for _ in 0..<18 {
                    let mid = (lo + hi) * 0.5
                    let candidate = UIColor(hue: h, saturation: s, brightness: mid, alpha: 1)
                    if let lum = luminance(of: candidate),
                       contrastRatio(l1: lum, l2: referenceLuminance) >= minimumContrast {
                        best = candidate
                        hi = mid
                    } else {
                        lo = mid
                    }
                }
                return best
            } else {
                var lo: CGFloat = 0
                var hi: CGFloat = max(0, min(1, s))
                var best = UIColor(hue: h, saturation: 0, brightness: 1.0, alpha: 1)
                for _ in 0..<18 {
                    let mid = (lo + hi) * 0.5
                    let candidate = UIColor(hue: h, saturation: mid, brightness: 1.0, alpha: 1)
                    if let lum = luminance(of: candidate),
                       contrastRatio(l1: lum, l2: referenceLuminance) >= minimumContrast {
                        best = candidate
                        lo = mid
                    } else {
                        hi = mid
                    }
                }
                return best
            }
        }
    }

    /// 播放全部按钮显式深底色：保持主题色相倾向但严格压低亮度，保证纯白图标与白字在浅色/深色/各主题/封面取色下均高对比可读。
    static func darkPlayAllBackground(accent: Color) -> Color {
        Color(uiColor: UIColor { traits in
            let isDark = traits.userInterfaceStyle == .dark
            let resolved = UIColor(accent).resolvedColor(with: traits)
            var h: CGFloat = 0
            var s: CGFloat = 0
            var v: CGFloat = 0
            var a: CGFloat = 0
            guard resolved.getHue(&h, saturation: &s, brightness: &v, alpha: &a) else {
                return isDark
                    ? UIColor(red: 0.18, green: 0.20, blue: 0.24, alpha: 1)
                    : UIColor(red: 0.12, green: 0.14, blue: 0.17, alpha: 1)
            }
            // 近无彩色主题（如深邃黑深色态 #E8EAED 或灰阶封面）使用显式深炭底，避免变成浅灰/近白。
            if s < 0.14 {
                return isDark
                    ? UIColor(red: 0.19, green: 0.21, blue: 0.25, alpha: 1)
                    : UIColor(red: 0.13, green: 0.15, blue: 0.18, alpha: 1)
            }
            let clampedS = min(0.82, max(0.42, s))
            var candidateV = min(0.46, max(isDark ? 0.34 : 0.28, v * 0.65))
            // 若亮度仍过高（如高明度黄/青绿），逐步压暗直至相对白字对比度 >= 5.5:1。
            for _ in 0..<8 {
                let color = UIColor(hue: h, saturation: clampedS, brightness: candidateV, alpha: 1)
                var r: CGFloat = 0
                var g: CGFloat = 0
                var b: CGFloat = 0
                if color.getRed(&r, green: &g, blue: &b, alpha: nil) {
                    let lum = relativeLuminance(r: Double(r), g: Double(g), b: Double(b))
                    if contrastRatio(l1: 1.0, l2: lum) >= 5.5 {
                        return color
                    }
                }
                candidateV = max(0.18, candidateV * 0.82)
            }
            return UIColor(hue: h, saturation: clampedS, brightness: candidateV, alpha: 1)
        })
    }

    static func derivedPalette(fromHex hex: String, fallback: PlatformPalette) -> PlatformPalette {
        guard let rgb = parseHexRGB(hex) else { return fallback }
        let seed = Color(red: rgb.r, green: rgb.g, blue: rgb.b)
        return PlatformPalette(
            primary: seed,
            onPrimary: contrastingOnAccent(for: seed),
            background: fallback.background,
            onSurface: fallback.onSurface,
            onSurfaceVariant: fallback.onSurfaceVariant,
            surfaceContainerLow: fallback.surfaceContainerLow,
            primaryContainer: opaquePrimaryContainer(seed: seed),
            onPrimaryContainer: fallback.onPrimaryContainer,
            surfaceContainerHigh: fallback.surfaceContainerHigh,
            secondaryContainer: seed.opacity(0.16),
            onSecondaryContainer: fallback.onSecondaryContainer,
            container: seed.opacity(0.28),
            containerEnd: fallback.background,
            onContainer: fallback.onContainer,
            onContainerVariant: fallback.onContainerVariant
        )
    }

    static func derivedPalette(from cover: CoverColorPalette, fallback: PlatformPalette) -> PlatformPalette {
        let primary = cover.primary
        let secondary = cover.secondary
        return PlatformPalette(
            primary: primary,
            onPrimary: contrastingOnAccent(for: primary),
            background: fallback.background,
            onSurface: fallback.onSurface,
            onSurfaceVariant: fallback.onSurfaceVariant,
            surfaceContainerLow: fallback.surfaceContainerLow,
            primaryContainer: opaquePrimaryContainer(seed: primary),
            onPrimaryContainer: fallback.onPrimaryContainer,
            surfaceContainerHigh: fallback.surfaceContainerHigh,
            secondaryContainer: secondary.opacity(0.18),
            onSecondaryContainer: fallback.onSecondaryContainer,
            container: primary.opacity(0.26),
            containerEnd: secondary.opacity(0.10),
            onContainer: fallback.onContainer,
            onContainerVariant: fallback.onContainerVariant
        )
    }
}

@MainActor
final class ThemeManager: ObservableObject {
    private static let storageKey = "echo.selectedTheme"
    private static let schemeKey = "echo.colorScheme"
    private static let useSeedKey = "echo.theme.useCustomSeed"
    private static let seedHexKey = "echo.theme.seedHex"

    static let seedPresets: [(name: String, hex: String)] = [
        ("翠绿", "#146B41"),
        ("绯红", "#C62828"),
        ("海蓝", "#0A66C2"),
        ("樱粉", "#D8437F"),
        ("紫罗兰", "#6E44C4"),
        ("琥珀", "#D97706"),
        ("青碧", "#0F766E"),
        ("石墨", "#374151")
    ]

    @Published var current: EchoTheme {
        didSet {
            UserDefaults.standard.set(current.rawValue, forKey: Self.storageKey)
        }
    }

    @Published var colorSchemePreference: EchoColorSchemePreference {
        didSet {
            UserDefaults.standard.set(colorSchemePreference.rawValue, forKey: Self.schemeKey)
            applyColorSchemePreference()
        }
    }

    @Published var useCustomSeedColor: Bool {
        didSet {
            UserDefaults.standard.set(useCustomSeedColor, forKey: Self.useSeedKey)
        }
    }

    @Published var seedColorHex: String {
        didSet {
            UserDefaults.standard.set(seedColorHex, forKey: Self.seedHexKey)
        }
    }

    @Published var coverPalette: CoverColorPalette?

    var accentColor: Color {
        if let cover = coverPalette {
            return cover.primary
        }
        if useCustomSeedColor, let custom = ThemeColorHelper.color(fromHex: seedColorHex) {
            return custom
        }
        return current.accentColor
    }

    /// 强调色主 CTA 上的安全前景色（深浅色/全主题/封面取色下均满足对比度）。
    var onAccentColor: Color {
        ThemeColorHelper.contrastingOnAccent(for: accentColor)
    }

    /// 弹窗与导航控件使用的安全强调色（浅色自动压暗、深色自动提亮至 >= 4.5:1 对比度）。
    var safeTintColor: Color {
        ThemeColorHelper.safeTintColor(for: accentColor)
    }

    var activePalette: PlatformPalette {
        if let cover = coverPalette {
            return ThemeColorHelper.derivedPalette(from: cover, fallback: current.palette)
        }
        if useCustomSeedColor {
            return ThemeColorHelper.derivedPalette(fromHex: seedColorHex, fallback: current.palette)
        }
        return current.palette
    }

    init() {
        let defaults = UserDefaults.standard
        if let raw = defaults.string(forKey: Self.storageKey),
           let saved = EchoTheme(rawValue: raw) {
            self.current = saved
        } else {
            self.current = .qqGreen
        }
        if let rawScheme = defaults.string(forKey: Self.schemeKey),
           let savedScheme = EchoColorSchemePreference(rawValue: rawScheme) {
            self.colorSchemePreference = savedScheme
        } else {
            self.colorSchemePreference = .system
        }
        self.useCustomSeedColor = defaults.bool(forKey: Self.useSeedKey)
        self.seedColorHex = defaults.string(forKey: Self.seedHexKey) ?? "#146B41"
        applyColorSchemePreference()
    }

    /// 遍历窗口及已呈现的控制器链统一覆盖深浅色，避免 SwiftUI preferredColorScheme 与 sheet 冲突。
    func applyColorSchemePreference() {
        let style = colorSchemePreference.uiUserInterfaceStyle
        for scene in UIApplication.shared.connectedScenes {
            guard let windowScene = scene as? UIWindowScene else { continue }
            for window in windowScene.windows {
                window.overrideUserInterfaceStyle = style
                var presented = window.rootViewController?.presentedViewController
                while let controller = presented {
                    controller.overrideUserInterfaceStyle = style
                    presented = controller.presentedViewController
                }
            }
        }
    }

    func resetToDefault() {
        current = .qqGreen
        colorSchemePreference = .system
        useCustomSeedColor = false
        seedColorHex = "#146B41"
    }
}

/// Centralized surface hierarchy tokens: separates surfaces by color difference instead of gray borders.
enum EchoSurfaceTokens {
    /// Page background: light #F2F3F5; dark keeps the system grouped background
    /// (including its elevated-sheet variant) so dark mode is unchanged.
    static let level0: Color = Color(uiColor: UIColor { traits in
        if traits.userInterfaceStyle == .dark {
            return UIColor.systemGroupedBackground.resolvedColor(with: traits)
        }
        return UIColor(red: 0xF2 / 255.0, green: 0xF3 / 255.0, blue: 0xF5 / 255.0, alpha: 1)
    })

    /// Elevated cards and unselected capsules: white in light mode, #1C1C1E in dark mode.
    static let level1: Color = Color(.secondarySystemGroupedBackground)

    /// Nested surfaces and segment tracks.
    static let level2: Color = Color(.tertiarySystemFill)

    static func selectedBackground(palette: PlatformPalette) -> Color {
        palette.primaryContainer
    }

    static func selectedForeground(palette: PlatformPalette) -> Color {
        palette.onPrimaryContainer
    }

    /// Card fill: always opaque level1. Cover color never tints page background
    /// or card translucency, so Reduce Transparency is automatically satisfied.
    static func card(coverActive: Bool, reduceTransparency: Bool) -> Color {
        level1
    }

    /// Unselected capsule / chip fill: always opaque level1, matching card surface hierarchy.
    static func unselectedCapsule(coverActive: Bool, reduceTransparency: Bool) -> Color {
        card(coverActive: coverActive, reduceTransparency: reduceTransparency)
    }
}

/// Accessibility-only border tokens. Normal mode uses 0pt stroke (surfaces separated by color difference).
enum EchoBorderTokens {
    static let strokeColor: Color = Color.primary.opacity(0.35)
    static let darkGlassHighlightColor: Color = Color.primary.opacity(0.08)

    static func strokeWidth(contrast: ColorSchemeContrast, reduceTransparency: Bool) -> CGFloat {
        if reduceTransparency {
            return 0
        }
        return contrast == .increased ? 1.0 : 0
    }
}
