import Combine
import Foundation
import UIKit
import UserNotifications

/// 106 桌面长按快捷项类型
enum EchoShortcutType: String {
    case continuePlaying = "com.kangkang.echo.shortcut.continue"
    case search = "com.kangkang.echo.shortcut.search"
    case mine = "com.kangkang.echo.shortcut.mine"
    case shuffleFavorites = "com.kangkang.echo.shortcut.shuffleFavorites"
}

/// 107 一起听邀请链接解析结果（对齐安卓 ListenTogetherInviteParser）
struct ListenTogetherInvite: Equatable, Identifiable {
    var id: String { "\(roomId)|\(baseUrl ?? "")|\(joinSecret ?? "")" }
    let roomId: String
    let inviterNickname: String?
    let baseUrl: String?
    let joinSecret: String?
}

enum ListenTogetherInviteParser {
    /// 支持安卓标准格式：
    /// `echo://listen-together/join?roomId=...&inviter=...&baseUrl=...&secret=...`
    /// 同时兼容简化参数 `room` / `server`。
    static func parse(url: URL) -> ListenTogetherInvite? {
        guard let scheme = url.scheme?.lowercased(),
              scheme == "echo" || scheme == "echo-debug" else {
            return nil
        }
        guard url.host?.lowercased() == "listen-together" else {
            return nil
        }
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
            return nil
        }
        let pathSegments = components.path.split(separator: "/").map(String.init)
        if !pathSegments.isEmpty && pathSegments.first?.lowercased() != "join" {
            return nil
        }

        var queryMap: [String: String] = [:]
        for item in components.queryItems ?? [] {
            if let value = item.value {
                queryMap[item.name] = value
            }
        }

        let rawRoomId = (queryMap["roomId"] ?? queryMap["room"] ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .uppercased()
        guard !rawRoomId.isEmpty else { return nil }

        let rawBaseUrl = (queryMap["baseUrl"] ?? queryMap["server"] ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let normalizedBaseUrl = Self.normalizeBaseUrl(rawBaseUrl)

        let inviter = queryMap["inviter"]?.trimmingCharacters(in: .whitespacesAndNewlines)
        let secret = queryMap["secret"]?.trimmingCharacters(in: .whitespacesAndNewlines)

        return ListenTogetherInvite(
            roomId: rawRoomId,
            inviterNickname: (inviter?.isEmpty == false) ? inviter : nil,
            baseUrl: normalizedBaseUrl,
            joinSecret: (secret?.isEmpty == false) ? secret : nil
        )
    }

    static func parse(rawText: String) -> ListenTogetherInvite? {
        let trimmed = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if let direct = URL(string: trimmed), let invite = parse(url: direct) {
            return invite
        }
        // Extract echo://listen-together... from pasted text.
        if let range = trimmed.range(of: #"echo(?:-debug)?://listen-together[^\s]+"#, options: .regularExpression),
           let extracted = URL(string: String(trimmed[range])) {
            return parse(url: extracted)
        }
        return nil
    }

    static func buildInviteURL(
        roomId: String,
        inviterNickname: String?,
        baseUrl: String?,
        joinSecret: String?
    ) -> URL? {
        var components = URLComponents()
        components.scheme = "echo"
        components.host = "listen-together"
        components.path = "/join"
        var items: [URLQueryItem] = [
            URLQueryItem(name: "roomId", value: roomId.trimmingCharacters(in: .whitespacesAndNewlines).uppercased())
        ]
        if let inviter = inviterNickname?.trimmingCharacters(in: .whitespacesAndNewlines), !inviter.isEmpty {
            items.append(URLQueryItem(name: "inviter", value: inviter))
        }
        if let base = baseUrl.flatMap(normalizeBaseUrl) {
            items.append(URLQueryItem(name: "baseUrl", value: base))
        }
        if let secret = joinSecret?.trimmingCharacters(in: .whitespacesAndNewlines), !secret.isEmpty {
            items.append(URLQueryItem(name: "secret", value: secret))
        }
        components.queryItems = items
        return components.url
    }

    static func normalizeBaseUrl(_ raw: String) -> String? {
        let candidate = raw.trimmingCharacters(in: .whitespacesAndNewlines).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard !candidate.isEmpty,
              let url = URL(string: candidate),
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              !(url.host ?? "").isEmpty else {
            return nil
        }
        return candidate
    }
}

/// 统一管理冷启动/热启动 Shortcut 与 DeepLink 状态
@MainActor
final class AppDeepLinkRouter: ObservableObject {
    static let shared = AppDeepLinkRouter()

    @Published var pendingShortcut: EchoShortcutType?
    @Published var pendingInvite: ListenTogetherInvite?

    private init() {}

    func handleShortcutItem(_ item: UIApplicationShortcutItem) -> Bool {
        guard let type = EchoShortcutType(rawValue: item.type) else { return false }
        pendingShortcut = type
        return true
    }

    func handleOpenURL(_ url: URL) {
        if let invite = ListenTogetherInviteParser.parse(url: url) {
            pendingInvite = invite
        }
    }
}

/// 106 SwiftUI App 生命周期保守接入 UIApplicationDelegate
final class EchoAppDelegate: NSObject, UIApplicationDelegate, UNUserNotificationCenterDelegate {
    func application(
        _ application: UIApplication,
        didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil
    ) -> Bool {
        UNUserNotificationCenter.current().delegate = self
        return true
    }

    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        completionHandler([.banner, .sound])
    }
    func application(
        _ application: UIApplication,
        configurationForConnecting connectingSceneSession: UISceneSession,
        options: UIScene.ConnectionOptions
    ) -> UISceneConfiguration {
        if let shortcutItem = options.shortcutItem {
            Task { @MainActor in
                _ = AppDeepLinkRouter.shared.handleShortcutItem(shortcutItem)
            }
        }
        let config = UISceneConfiguration(name: nil, sessionRole: connectingSceneSession.role)
        config.delegateClass = EchoSceneDelegate.self
        return config
    }

    func application(
        _ application: UIApplication,
        performActionFor shortcutItem: UIApplicationShortcutItem,
        completionHandler: @escaping (Bool) -> Void
    ) {
        Task { @MainActor in
            let handled = AppDeepLinkRouter.shared.handleShortcutItem(shortcutItem)
            completionHandler(handled)
        }
    }
}

final class EchoSceneDelegate: NSObject, UIWindowSceneDelegate {
    func windowScene(
        _ windowScene: UIWindowScene,
        performActionFor shortcutItem: UIApplicationShortcutItem,
        completionHandler: @escaping (Bool) -> Void
    ) {
        Task { @MainActor in
            let handled = AppDeepLinkRouter.shared.handleShortcutItem(shortcutItem)
            completionHandler(handled)
        }
    }
}
