import Foundation
import SwiftUI

// MARK: - Storage Keys

enum EchoPlayerStorageKeys {
    // 042 / 165
    static let controlSize = "echo.player.controlSize"
    static let toolbarPosition = "echo.player.toolbarPosition"
    static let keepScreenOn = "echo.player.keepScreenOn"
    static let lyricsHapticsEnabled = "echo.lyrics.hapticsEnabled"
    // 071
    static let mixWithOthers = "echo.player.mixWithOthers"
    // 047
    static let skipDisliked = "echo.player.skipDisliked"

    static var isSkipDislikedEnabled: Bool {
        if UserDefaults.standard.object(forKey: skipDisliked) == nil { return true }
        return UserDefaults.standard.bool(forKey: skipDisliked)
    }

    // 135
    static let moodWaveEnabled = "echo.player.moodWaveEnabled"

    // 079
    static let lyricDisplayMode = "echo.lyrics.displayMode"
    // 078
    static let filterLyricCredits = "echo.lyrics.filterCredits"

    static var isFilterLyricCreditsEnabled: Bool {
        UserDefaults.standard.bool(forKey: filterLyricCredits)
    }

    // 084
    static let coverLyricFontSize = "echo.lyrics.coverFontSize"
    static let pageLyricFontSize = "echo.lyrics.pageFontSize"
    static let translationFontSize = "echo.lyrics.translationFontSize"
    static let inactiveLyricBlurEnabled = "echo.lyrics.inactiveBlurEnabled"
    static let inactiveLyricBlurRadius = "echo.lyrics.inactiveBlurRadius"

    // 089
    static let floatingLyricsEnabled = "echo.floatingLyrics.enabled"
    static let floatingLyricsFontSize = "echo.floatingLyrics.fontSize"
    static let floatingLyricsColor = "echo.floatingLyrics.color"
    static let floatingLyricsBgOpacity = "echo.floatingLyrics.bgOpacity"
    static let floatingLyricsPosition = "echo.floatingLyrics.position"
}

// MARK: - 042 / 165 Control Size & Toolbar Position

enum PlayerControlSize: String, CaseIterable, Identifiable {
    case small
    case medium
    case large

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .small: return "小"
        case .medium: return "中"
        case .large: return "大"
        }
    }

    var playButtonDiameter: CGFloat {
        switch self {
        case .small: return 54
        case .medium: return 64
        case .large: return 74
        }
    }

    var skipButtonSize: CGFloat {
        switch self {
        case .small: return 42
        case .medium: return 48
        case .large: return 56
        }
    }

    var toolbarButtonSize: CGFloat {
        switch self {
        case .small: return 36
        case .medium: return 42
        case .large: return 48
        }
    }
}

enum PlayerToolbarPosition: String, CaseIterable, Identifiable {
    case bottom
    case belowCover

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .bottom: return "底部"
        case .belowCover: return "封面下"
        }
    }
}

// MARK: - 079 Lyric Display Mode

enum LyricDisplayMode: String, CaseIterable, Identifiable {
    case original
    case translation
    case romanization
    case bilingual

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .original: return "原文"
        case .translation: return "翻译"
        case .romanization: return "音译"
        case .bilingual: return "双语"
        }
    }

    var shortName: String {
        switch self {
        case .original: return "原"
        case .translation: return "译"
        case .romanization: return "音"
        case .bilingual: return "双"
        }
    }

    func next() -> LyricDisplayMode {
        switch self {
        case .original: return .bilingual
        case .bilingual: return .translation
        case .translation: return .romanization
        case .romanization: return .original
        }
    }
}

// MARK: - 089 Floating Lyrics Style

enum FloatingLyricsPosition: String, CaseIterable, Identifiable {
    case top
    case middle
    case bottom

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .top: return "顶部"
        case .middle: return "居中"
        case .bottom: return "底部"
        }
    }
}

enum FloatingLyricsColorPreset: String, CaseIterable, Identifiable {
    case accent
    case primary
    case white
    case amber
    case cyan

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .accent: return "跟随主题"
        case .primary: return "系统文字"
        case .white: return "纯白"
        case .amber: return "琥珀金"
        case .cyan: return "晴空青"
        }
    }

    func resolvedColor(accent: Color) -> Color {
        switch self {
        case .accent: return accent
        case .primary: return .primary
        case .white: return .white
        case .amber: return Color(red: 1.0, green: 0.78, blue: 0.28)
        case .cyan: return Color(red: 0.35, green: 0.85, blue: 0.96)
        }
    }
}

// MARK: - 083 Lyrics Override Store

enum LyricsOverrideStore {
    private static let keyPrefix = "echo.lyrics.override."

    static func overrideText(for songId: String) -> String? {
        let value = UserDefaults.standard.string(forKey: keyPrefix + songId)
        guard let value, !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return nil
        }
        return value
    }

    static func hasOverride(for songId: String) -> Bool {
        overrideText(for: songId) != nil
    }

    static func saveOverride(_ lrcText: String, for songId: String) {
        UserDefaults.standard.set(lrcText, forKey: keyPrefix + songId)
    }

    static func removeOverride(for songId: String) {
        UserDefaults.standard.removeObject(forKey: keyPrefix + songId)
    }
}

// MARK: - 135 Mood & Chorus Model + Store + Local Heuristic

struct MoodSegment: Codable, Equatable, Sendable {
    /// Normalized start/end in [0, 1].
    let start: Double
    let end: Double
    /// Mood category key (e.g. "warm", "energetic", "calm", "melancholy", "neutral").
    let mood: String
}

struct ChorusRange: Codable, Equatable, Sendable {
    /// Normalized start/end in [0, 1].
    let start: Double
    let end: Double
    /// Peak intensity in [0, 1].
    let intensity: Double
}

struct MoodChorusData: Codable, Equatable, Sendable {
    let songId: String
    let segments: [MoodSegment]
    let chorusRanges: [ChorusRange]
    let updatedAt: Date
}

enum MoodChorusStore {
    private static let keyPrefix = "echo.moodChorus."

    static func load(for songId: String) -> MoodChorusData? {
        guard let data = UserDefaults.standard.data(forKey: keyPrefix + songId) else { return nil }
        return try? JSONDecoder().decode(MoodChorusData.self, from: data)
    }

    static func save(_ record: MoodChorusData) {
        if let data = try? JSONEncoder().encode(record) {
            UserDefaults.standard.set(data, forKey: keyPrefix + record.songId)
        }
    }

    static func remove(for songId: String) {
        UserDefaults.standard.removeObject(forKey: keyPrefix + songId)
    }

    /// 本地启发式情绪色估算（无后端/音频分析管线数据时的降级填充，仅根据歌词文本关键词粗分，并非真实音频分析）。
    static func estimatedMoodColor(from lyrics: [LyricLine], fallback: Color) -> Color {
        guard !lyrics.isEmpty else { return fallback.opacity(0.32) }
        let joined = lyrics.map(\.text).joined(separator: " ").lowercased()

        let energeticKeywords = ["燃", "狂", "飞", "火", "光", "跳", "摇滚", "rock", "fire", "fly", "run", "jump", "party"]
        let warmKeywords = ["爱", "甜", "暖", "笑", "幸福", "阳光", "喜欢", "love", "sweet", "warm", "smile", "sun"]
        let melancholyKeywords = ["泪", "痛", "伤", "哭", "孤独", "离开", "雨", "夜", "遗憾", "sad", "cry", "rain", "alone", "lost"]
        let calmKeywords = ["风", "海", "梦", "静", "星", "晚安", "月", "云", "wind", "sea", "dream", "moon", "quiet"]

        func score(_ keywords: [String]) -> Int {
            keywords.reduce(0) { $0 + (joined.contains($1) ? 1 : 0) }
        }

        let scores: [(String, Int)] = [
            ("energetic", score(energeticKeywords)),
            ("warm", score(warmKeywords)),
            ("melancholy", score(melancholyKeywords)),
            ("calm", score(calmKeywords))
        ]
        guard let top = scores.max(by: { $0.1 < $1.1 }), top.1 > 0 else {
            return fallback.opacity(0.32)
        }
        return moodColor(for: top.0, fallback: fallback)
    }

    static func moodColor(for mood: String, fallback: Color) -> Color {
        switch mood.lowercased() {
        case "energetic": return Color(red: 0.92, green: 0.45, blue: 0.36).opacity(0.45)
        case "warm": return Color(red: 0.92, green: 0.68, blue: 0.36).opacity(0.45)
        case "melancholy": return Color(red: 0.44, green: 0.54, blue: 0.82).opacity(0.45)
        case "calm": return Color(red: 0.38, green: 0.72, blue: 0.68).opacity(0.45)
        default: return fallback.opacity(0.32)
        }
    }
}
