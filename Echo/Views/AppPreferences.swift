import Foundation
import SwiftUI
import UIKit

enum EchoStartTab: String, CaseIterable, Identifiable {
    case discover
    case search
    case mine
    case lastVisited

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .discover: return "首页"
        case .search: return "搜索"
        case .mine: return "我的"
        case .lastVisited: return "上次离开页"
        }
    }

    static let storageKey = "echo.startTab"
    static let lastTabKey = "echo.lastTab"

    static func resolveInitialTab() -> Int {
        let hideHome = UserDefaults.standard.bool(forKey: EchoAppStorageKeys.hideHomeTab)
        let raw = UserDefaults.standard.string(forKey: storageKey) ?? EchoStartTab.discover.rawValue
        let pref = EchoStartTab(rawValue: raw) ?? .discover
        let resolved: Int
        switch pref {
        case .discover: resolved = 0
        case .search: resolved = 1
        case .mine: resolved = 2
        case .lastVisited:
            let saved = UserDefaults.standard.integer(forKey: lastTabKey)
            resolved = (0...2).contains(saved) ? saved : 0
        }
        if hideHome && resolved == 0 {
            return 1
        }
        return resolved
    }
}

enum EchoAppStorageKeys {
    static let onboardingCompleted = "echo.onboarding.completed"
    static let homeSections = "echo.home.sections"
    static let recordSearchHistory = "echo.search.recordHistory"
    static let searchAutoFocus = "echo.search.autoFocus"
    static let profileNickname = "echo.profile.nickname"
    static let profilePlatform = "echo.profile.platform"
    static let pinnedShortcuts = "echo.mine.pinnedShortcuts"
    static let hideHomeTab = "echo.nav.hideHomeTab"
    static let mineCategoryOrder = "echo.mine.categoryOrder"
    static let listDensity = "echo.ui.listDensity"
    static let hapticsEnabled = "echo.ui.hapticsEnabled"
    static let allowLandscapeRotation = "echo.ui.allowLandscapeRotation"
}

enum EchoListDensity: String, CaseIterable, Identifiable {
    case comfortable
    case compact

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .comfortable: return "舒适"
        case .compact: return "紧凑"
        }
    }

    var artworkSize: CGFloat {
        switch self {
        case .comfortable: return 48
        case .compact: return 38
        }
    }

    var rowSpacing: CGFloat {
        switch self {
        case .comfortable: return 12
        case .compact: return 9
        }
    }

    var verticalPadding: CGFloat {
        switch self {
        case .comfortable: return 4
        case .compact: return 0
        }
    }
}

enum EchoHaptics {
    static var isEnabled: Bool {
        UserDefaults.standard.object(forKey: EchoAppStorageKeys.hapticsEnabled) as? Bool ?? true
    }

    @MainActor
    static func impact(_ style: UIImpactFeedbackGenerator.FeedbackStyle = .light) {
        guard isEnabled else { return }
        let generator = UIImpactFeedbackGenerator(style: style)
        generator.impactOccurred()
    }
}

enum MineCategoryOrder {
    static let defaultOrder = ["本地", "收藏", "QQ音乐", "网易云", "哔哩哔哩", "酷狗", "喜马拉雅"]

    static func decode(from raw: String) -> [String] {
        guard !raw.isEmpty else { return defaultOrder }
        let known = Set(defaultOrder)
        var seen = Set<String>()
        var result = raw.split(separator: ",")
            .map(String.init)
            .filter { known.contains($0) && seen.insert($0).inserted }
        for item in defaultOrder where seen.insert(item).inserted {
            result.append(item)
        }
        return result
    }

    static func encode(_ items: [String]) -> String {
        items.joined(separator: ",")
    }
}

struct HomeSectionConfig: Identifiable, Codable, Equatable {
    let id: String
    let title: String
    var isVisible: Bool

    static let defaultSections: [HomeSectionConfig] = [
        HomeSectionConfig(id: "continuePlaying", title: "继续播放", isVisible: true),
        HomeSectionConfig(id: "dailyRecommend", title: "每日推荐", isVisible: true),
        HomeSectionConfig(id: "personalFm", title: "私人 FM", isVisible: true),
        HomeSectionConfig(id: "privateRadar", title: "私人雷达", isVisible: true),
        HomeSectionConfig(id: "radarPlaylists", title: "雷达歌单", isVisible: true),
        HomeSectionConfig(id: "soaring", title: "热力飙升", isVisible: true),
        HomeSectionConfig(id: "newSongs", title: "推荐新歌", isVisible: true),
        HomeSectionConfig(id: "hotChart", title: "热歌榜", isVisible: true),
        HomeSectionConfig(id: "newChart", title: "新歌榜", isVisible: true),
        HomeSectionConfig(id: "recommendedPlaylists", title: "为你推荐", isVisible: true),
        HomeSectionConfig(id: "highQualityPlaylists", title: "精品歌单", isVisible: true),
        HomeSectionConfig(id: "hotPlaylists", title: "热门歌单", isVisible: true),
        HomeSectionConfig(id: "acgPlaylists", title: "ACG 歌单", isVisible: true),
        HomeSectionConfig(id: "biliRank", title: "Bilibili 音乐榜", isVisible: true),
        HomeSectionConfig(id: "biliHot", title: "Bilibili 音乐热门", isVisible: true)
    ]

    static func decode(from json: String) -> [HomeSectionConfig] {
        guard !json.isEmpty,
              let data = json.data(using: .utf8),
              let saved = try? JSONDecoder().decode([HomeSectionConfig].self, from: data),
              !saved.isEmpty else {
            return defaultSections
        }
        let knownIds = Set(defaultSections.map(\.id))
        var result = saved.filter { knownIds.contains($0.id) }
        let existingIds = Set(result.map(\.id))
        for item in defaultSections where !existingIds.contains(item.id) {
            result.append(item)
        }
        return result
    }

    static func encode(_ sections: [HomeSectionConfig]) -> String {
        guard let data = try? JSONEncoder().encode(sections),
              let string = String(data: data, encoding: .utf8) else {
            return ""
        }
        return string
    }
}

enum MineShortcut: String, CaseIterable, Identifiable {
    case favorites
    case downloads
    case local
    case sources
    case recent
    case artists
    case dislikes
    case backup

    var id: String { rawValue }

    var title: String {
        switch self {
        case .favorites: return "我喜欢"
        case .downloads: return "下载"
        case .local: return "本地"
        case .sources: return "音源"
        case .recent: return "最近播放"
        case .artists: return "收藏歌手"
        case .dislikes: return "不喜欢"
        case .backup: return "备份"
        }
    }

    var systemImage: String {
        switch self {
        case .favorites: return "heart.fill"
        case .downloads: return "arrow.down.circle.fill"
        case .local: return "folder.fill"
        case .sources: return "waveform"
        case .recent: return "clock.fill"
        case .artists: return "music.mic"
        case .dislikes: return "hand.thumbsdown.fill"
        case .backup: return "externaldrive.fill"
        }
    }

    static let defaultPinned: [MineShortcut] = [.favorites, .downloads, .local, .sources]

    static let emptyMarker = "__none__"

    static func decode(from raw: String) -> [MineShortcut] {
        if raw == emptyMarker { return [] }
        guard !raw.isEmpty else { return defaultPinned }
        let items = raw.split(separator: ",").compactMap { MineShortcut(rawValue: String($0)) }
        var seen = Set<MineShortcut>()
        let unique = items.filter { seen.insert($0).inserted }
        return unique.isEmpty ? defaultPinned : unique
    }

    static func encode(_ items: [MineShortcut]) -> String {
        items.isEmpty ? emptyMarker : items.map(\.rawValue).joined(separator: ",")
    }
}
