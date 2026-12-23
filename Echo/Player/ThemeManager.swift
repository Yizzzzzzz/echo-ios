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

    var accentColor: Color {
        switch self {
        case .qqGreen: return Color(red: 0.19, green: 0.76, blue: 0.49)      // #31C27C
        case .neteaseRed: return Color(red: 0.87, green: 0.18, blue: 0.18)   // #DD2E2E
        case .kugouBlue: return Color(red: 0.05, green: 0.56, blue: 0.99)    // #0C8FFC
        case .bilibiliPink: return Color(red: 0.98, green: 0.45, blue: 0.60) // #FB7299
        case .deepBlack: return Color(red: 0.18, green: 0.19, blue: 0.22)    // #2E3038
        case .wisteria: return Color(red: 0.58, green: 0.44, blue: 0.86)     // #9370DB
        }
    }

    var secondaryTint: Color {
        accentColor.opacity(0.16)
    }

    var preferredColorScheme: ColorScheme? {
        switch self {
        case .deepBlack: return .dark
        default: return nil
        }
    }
}

@MainActor
final class ThemeManager: ObservableObject {
    private static let storageKey = "echo.selectedTheme"

    @Published var current: EchoTheme {
        didSet {
            UserDefaults.standard.set(current.rawValue, forKey: Self.storageKey)
        }
    }

    init() {
        if let raw = UserDefaults.standard.string(forKey: Self.storageKey),
           let saved = EchoTheme(rawValue: raw) {
            self.current = saved
        } else {
            self.current = .qqGreen
        }
    }
}
