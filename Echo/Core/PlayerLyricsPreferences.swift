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

    static let skipFailed = "echo.player.skipFailed"

    static var isSkipFailedEnabled: Bool {
        UserDefaults.standard.object(forKey: skipFailed) as? Bool ?? true
    }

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
    // 080
    static let preferredLyricSource = "echo.lyrics.preferredSource"
    // 081
    static let biliSubtitleAsLyrics = "echo.lyrics.biliSubtitleAsLyrics"

    static let biliSubtitleLanguage = "bili_cc_subtitle_language"
    static let biliSubtitleAiOnly = "bili_cc_subtitle_ai_only_enabled"

    static var isFilterLyricCreditsEnabled: Bool {
        UserDefaults.standard.bool(forKey: filterLyricCredits)
    }

    static var isBiliSubtitleAsLyricsEnabled: Bool {
        if UserDefaults.standard.object(forKey: biliSubtitleAsLyrics) == nil { return true }
        return UserDefaults.standard.bool(forKey: biliSubtitleAsLyrics)
    }

    // 084
    static let coverLyricFontSize = "echo.lyrics.coverFontSize"
    static let pageLyricFontSize = "echo.lyrics.pageFontSize"
    static let translationFontSize = "echo.lyrics.translationFontSize"
    static let inactiveLyricBlurEnabled = "echo.lyrics.inactiveBlurEnabled.v2"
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

enum LyricDisplayMode: String, CaseIterable, Identifiable, Sendable {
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

// MARK: - 080 / 082 Lyric Source & Default Offset

enum LyricSourcePreference: String, CaseIterable, Codable, Identifiable, Sendable {
    case qq
    case auto
    case netease
    case kugou
    case amll
    case lrclib

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .qq: return "QQ音乐"
        case .auto: return "自动"
        case .netease: return "网易云"
        case .kugou: return "酷狗"
        case .lrclib: return "LRCLIB"
        case .amll: return "AMLL逐字"
        }
    }

    var isAvailable: Bool {
        true
    }

    private static let migrationLock = NSLock()
    static let qqDefaultMigrationKey = "echo.lyrics.migratedDefaultToQQ.v1"

    /// 一次性迁移：默认歌词来源改为 QQ 音乐；存量用户的 `.auto`（或未设置）一次性迁移到 `.qq`，
    /// 手动选择过其他具体来源（网易云/酷狗/AMLL/LRCLIB）的不覆盖。
    @discardableResult
    static func migrateDefaultToQQIfNeeded(in defaults: UserDefaults = .standard) -> LyricSourcePreference {
        migrationLock.lock()
        defer { migrationLock.unlock() }
        if !defaults.bool(forKey: qqDefaultMigrationKey) {
            let raw = defaults.string(forKey: EchoPlayerStorageKeys.preferredLyricSource)
            if raw == nil || raw == LyricSourcePreference.auto.rawValue {
                defaults.set(LyricSourcePreference.qq.rawValue, forKey: EchoPlayerStorageKeys.preferredLyricSource)
            }
            defaults.set(true, forKey: qqDefaultMigrationKey)
        }
        return LyricSourcePreference(rawValue: defaults.string(forKey: EchoPlayerStorageKeys.preferredLyricSource) ?? "") ?? .qq
    }

    static var current: LyricSourcePreference {
        get {
            migrateDefaultToQQIfNeeded()
        }
        set {
            migrationLock.lock()
            defer { migrationLock.unlock() }
            UserDefaults.standard.set(true, forKey: qqDefaultMigrationKey)
            UserDefaults.standard.set(newValue.rawValue, forKey: EchoPlayerStorageKeys.preferredLyricSource)
        }
    }
}

enum LyricOffsetSourceKey: String, CaseIterable, Codable, Identifiable, Sendable {
    case netease
    case kugou
    case qq
    case lrclib
    case amll
    case bilibili

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .netease: return "网易云"
        case .kugou: return "酷狗"
        case .qq: return "QQ音乐"
        case .lrclib: return "LRCLIB"
        case .amll: return "AMLL"
        case .bilibili: return "B站字幕"
        }
    }

    var preferenceSource: LyricSourcePreference? {
        switch self {
        case .netease: return .netease
        case .kugou: return .kugou
        case .qq: return .qq
        case .lrclib: return .lrclib
        case .amll: return .amll
        case .bilibili: return nil
        }
    }
}

/// 歌词来源反馈状态：记录用户偏好来源、实际命中来源（含逐字/逐行）及是否发生回退，
/// 供菜单父副标题、子菜单勾选与命中标记、偏移/编辑页单行说明和手动切换 Toast 共用。
struct LyricSourceStatus: Equatable, Sendable {
    enum TimingKind: String, Equatable, Sendable {
        case word
        case line
        case none

        var shortLabel: String {
            switch self {
            case .word: return "逐字"
            case .line: return "逐行"
            case .none: return ""
            }
        }
    }

    enum LoadState: Equatable, Sendable {
        case idle
        case loading
        case loaded
        case empty
    }

    let preferredSource: LyricSourcePreference
    let isManualOverride: Bool
    let actualSourceKey: LyricOffsetSourceKey?
    let actualSourceLabel: String
    let timingKind: TimingKind
    let loadState: LoadState

    static func idle(preferred: LyricSourcePreference = LyricSourcePreference.current) -> LyricSourceStatus {
        LyricSourceStatus(
            preferredSource: preferred,
            isManualOverride: false,
            actualSourceKey: nil,
            actualSourceLabel: "",
            timingKind: .none,
            loadState: .idle
        )
    }

    static func loading(
        preferred: LyricSourcePreference,
        isManualOverride: Bool = false
    ) -> LyricSourceStatus {
        LyricSourceStatus(
            preferredSource: preferred,
            isManualOverride: isManualOverride,
            actualSourceKey: nil,
            actualSourceLabel: "",
            timingKind: .none,
            loadState: .loading
        )
    }

    static func resolved(
        preferred: LyricSourcePreference,
        isManualOverride: Bool,
        actualSourceKey: LyricOffsetSourceKey?,
        actualSourceLabel: String,
        lines: [LyricLine]
    ) -> LyricSourceStatus {
        guard !lines.isEmpty else {
            return LyricSourceStatus(
                preferredSource: preferred,
                isManualOverride: isManualOverride,
                actualSourceKey: nil,
                actualSourceLabel: "无歌词",
                timingKind: .none,
                loadState: .empty
            )
        }
        let hasWords = lines.contains(where: { $0.hasWordTiming })
        return LyricSourceStatus(
            preferredSource: preferred,
            isManualOverride: isManualOverride,
            actualSourceKey: actualSourceKey,
            actualSourceLabel: actualSourceLabel,
            timingKind: hasWords ? .word : .line,
            loadState: .loaded
        )
    }

    var actualPreferenceSource: LyricSourcePreference? {
        actualSourceKey?.preferenceSource
    }

    var didFallbackSource: Bool {
        guard loadState == .loaded, preferredSource != .auto, let actual = actualPreferenceSource else {
            return false
        }
        return actual != preferredSource
    }

    var actualHitDisplay: String {
        switch loadState {
        case .idle:
            return "未加载"
        case .loading:
            return "加载中…"
        case .empty:
            return "无歌词"
        case .loaded:
            if actualSourceKey == nil {
                let base = actualSourceLabel.isEmpty ? "无歌词" : actualSourceLabel
                return timingKind == .word ? "\(base)（逐字）" : base
            }
            if actualSourceKey == .bilibili {
                return "B站字幕"
            }
            let base = Self.shortPlatformName(actualSourceKey, fallback: actualSourceLabel)
            let suffix = timingKind.shortLabel
            return suffix.isEmpty ? base : "\(base)\(suffix)"
        }
    }

    var menuSubtitle: String {
        let prefName = Self.shortPreferenceName(preferredSource)
        switch loadState {
        case .idle:
            return "偏好 \(prefName)"
        case .loading:
            return "加载中 · 偏好 \(prefName)"
        case .empty:
            return "无歌词 · 偏好 \(prefName)"
        case .loaded:
            if didFallbackSource {
                return "实际 \(actualHitDisplay) · 偏好 \(prefName)"
            }
            return "实际 \(actualHitDisplay)"
        }
    }

    var detailLineText: String {
        let prefName = Self.shortPreferenceName(preferredSource)
        switch loadState {
        case .idle:
            return "歌词来源：未加载 · 偏好 \(prefName)"
        case .loading:
            return "歌词来源：加载中 · 偏好 \(prefName)"
        case .empty:
            return "歌词来源：无可用歌词 · 偏好 \(prefName)"
        case .loaded:
            if didFallbackSource {
                if timingKind == .word {
                    return "歌词来源：实际 \(actualHitDisplay) · 偏好 \(prefName)（无逐字已回退）"
                }
                return "歌词来源：实际 \(actualHitDisplay) · 偏好 \(prefName)（未命中已回退）"
            }
            if actualSourceKey == nil {
                return "歌词来源：\(actualHitDisplay)"
            }
            if isManualOverride {
                return "歌词来源：实际 \(actualHitDisplay) · 本曲手动指定"
            }
            return "歌词来源：实际 \(actualHitDisplay) · 偏好 \(prefName)"
        }
    }

    func submenuItemSubtitle(for option: LyricSourcePreference) -> String? {
        guard loadState == .loaded, actualPreferenceSource == option else { return nil }
        let suffix = timingKind.shortLabel
        return suffix.isEmpty ? "当前命中" : "当前命中 · \(suffix)"
    }

    func manualSwitchToastMessage() -> String {
        let prefName = Self.shortPreferenceName(preferredSource)
        switch loadState {
        case .loaded:
            if didFallbackSource {
                if timingKind == .word {
                    return "\(prefName)暂无逐字歌词，已回退 \(actualHitDisplay)"
                }
                return "\(prefName)暂无可用歌词，已回退 \(actualHitDisplay)"
            }
            return "歌词已切换：\(actualHitDisplay)"
        case .empty:
            return "未能从\(prefName)获取到歌词"
        case .idle, .loading:
            return "正在切换歌词来源：\(prefName)"
        }
    }

    private static func shortPlatformName(_ key: LyricOffsetSourceKey?, fallback: String) -> String {
        switch key {
        case .qq: return "QQ"
        case .amll: return "AMLL"
        case .netease: return "网易云"
        case .kugou: return "酷狗"
        case .lrclib: return "LRCLIB"
        case .bilibili: return "B站字幕"
        case nil: return fallback.isEmpty ? "无歌词" : fallback
        }
    }

    private static func shortPreferenceName(_ pref: LyricSourcePreference) -> String {
        switch pref {
        case .qq: return "QQ"
        case .auto: return "自动"
        case .netease: return "网易云"
        case .kugou: return "酷狗"
        case .amll: return "AMLL"
        case .lrclib: return "LRCLIB"
        }
    }
}

enum LyricDefaultOffsetStore {
    private static let prefix = "echo.lyrics.defaultOffset."

    static func offset(for source: LyricOffsetSourceKey) -> Double {
        UserDefaults.standard.double(forKey: prefix + source.rawValue)
    }

    static func setOffset(_ seconds: Double, for source: LyricOffsetSourceKey) {
        let clamped = max(-10.0, min(10.0, (seconds * 2).rounded() / 2))
        UserDefaults.standard.set(clamped, forKey: prefix + source.rawValue)
    }
}

// MARK: - 083 Lyrics Override Store

enum LyricsOverrideStore {
    private static let keyPrefix = "echo.lyrics.override."

    static func overrideText(for songId: String, defaults: UserDefaults = .standard) -> String? {
        guard let text = defaults.string(forKey: keyPrefix + songId) else { return nil }
        if !songId.hasPrefix("bilibili:"), text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return nil }
        return text
    }

    static func hasOverride(for songId: String) -> Bool {
        overrideText(for: songId) != nil
    }

    static func saveOverride(_ lrcText: String, for songId: String, defaults: UserDefaults = .standard) {
        guard overrideText(for: songId, defaults: defaults) != lrcText else { return }
        defaults.set(lrcText, forKey: keyPrefix + songId)
        if songId.hasPrefix("bilibili:") {
            var choice = BiliSubtitleOverride.load(songId, defaults: defaults)
            choice.biliSubtitleEnabled = nil
            choice.save(songId, defaults: defaults)
        }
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
    // Optional for pre-timeline records and importers that only supply one layer.
    var duration: TimeInterval? = nil
    var estimatedSegments: Bool? = nil
    var estimatedChorus: Bool? = nil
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

    /// 清空全部情绪与副歌缓存（与播放统计清空联动）
    static func removeAll(defaults: UserDefaults = .standard) {
        for key in defaults.dictionaryRepresentation().keys where key.hasPrefix(keyPrefix) {
            defaults.removeObject(forKey: key)
        }
    }

    /// 本地启发式情绪键估算（仅根据歌词文本关键词粗分，非真实音频分析）。
    static func estimatedMoodKey(from lyrics: [LyricLine]) -> String? {
        guard !lyrics.isEmpty else { return nil }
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
            return nil
        }
        return top.0
    }

    /// 将本地歌词启发式分析得到的情绪标签写入 MoodChorusStore（仅在尚无记录时写入，注明本地分析来源）。
    static func recordLocalMoodIfNeeded(for songId: String, lyrics: [LyricLine]) {
        guard load(for: songId) == nil,
              let moodKey = estimatedMoodKey(from: lyrics) else { return }
        let record = MoodChorusData(
            songId: songId,
            segments: [MoodSegment(start: 0, end: 1, mood: moodKey)],
            chorusRanges: [],
            updatedAt: Date()
        )
        save(record)
    }

    /// 本地启发式情绪色估算（无后端/音频分析管线数据时的降级填充，仅根据歌词文本关键词粗分，并非真实音频分析）。
    static func estimatedMoodColor(from lyrics: [LyricLine], fallback: Color) -> Color {
        guard let moodKey = estimatedMoodKey(from: lyrics) else {
            return fallback.opacity(0.32)
        }
        return moodColor(for: moodKey, fallback: fallback)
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

    /// 137 情绪标签展示：优先使用已存储的真实分析结果，其次使用本地歌词启发式；无数据时返回 nil（不编造）。
    static func storedMoodTag(for songId: String) -> String? {
        guard let raw = load(for: songId)?.segments.first?.mood else { return nil }
        return localizedMoodLabel(raw)
    }

    static func moodTag(for songId: String, lyrics: [LyricLine]) -> String? {
        if let stored = storedMoodTag(for: songId) {
            return stored
        }
        guard !lyrics.isEmpty else { return nil }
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
        guard let top = scores.max(by: { $0.1 < $1.1 }), top.1 > 0 else { return nil }
        return localizedMoodLabel(top.0)
    }

    static func localizedMoodLabel(_ raw: String) -> String? {
        switch raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "energetic": return "燃向"
        case "warm": return "温暖"
        case "melancholy": return "忧郁"
        case "calm": return "平静"
        case "neutral": return "舒缓"
        default:
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : trimmed
        }
    }
}
