import Combine
import Foundation
import OSLog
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

/// 控制应用内横屏旋转开关（仅限 iPhone；iPad 自由旋转），不改变系统控制中心旋转锁。
@MainActor
enum EchoOrientationController {
    private static let log = Logger(subsystem: "com.kangkang.echo", category: "Orientation")
    private static var needsReapplyOnBecomeActive = false

    static var allowLandscape: Bool {
        get {
            UserDefaults.standard.object(forKey: EchoAppStorageKeys.allowLandscapeRotation) as? Bool ?? true
        }
        set {
            UserDefaults.standard.set(newValue, forKey: EchoAppStorageKeys.allowLandscapeRotation)
            applyCurrentPreference()
        }
    }

    nonisolated static func supportedOrientations(
        allowLandscape: Bool,
        idiom: UIUserInterfaceIdiom
    ) -> UIInterfaceOrientationMask {
        guard idiom == .phone else { return .all }
        return allowLandscape ? .allButUpsideDown : .portrait
    }

    static func supportedOrientations() -> UIInterfaceOrientationMask {
        supportedOrientations(
            allowLandscape: allowLandscape,
            idiom: UIDevice.current.userInterfaceIdiom
        )
    }

    nonisolated static func scenePriority(_ state: UIScene.ActivationState) -> Int {
        switch state {
        case .foregroundActive: return 0
        case .foregroundInactive: return 1
        case .background: return 2
        case .unattached: return 3
        @unknown default: return 4
        }
    }

    nonisolated static func formatGeometryUpdateFailure(
        _ error: Error,
        sceneState: UIScene.ActivationState
    ) -> String {
        let nsError = error as NSError
        return "屏幕方向切换请求失败（sceneState=\(sceneState.rawValue), domain=\(nsError.domain), code=\(nsError.code)）：\(nsError.localizedDescription)"
    }

    static func handleGeometryUpdateFailure(
        _ error: Error,
        sceneState: UIScene.ActivationState,
        scheduleRetry: Bool = true,
        logger: ((String) -> Void)? = nil
    ) {
        let message = formatGeometryUpdateFailure(error, sceneState: sceneState)
        log.warning("\(message, privacy: .public)")
        if let logger {
            logger(message)
        } else {
            LogStore.shared.log(message, level: .warning, category: "Orientation")
        }
        if scheduleRetry && !allowLandscape && UIDevice.current.userInterfaceIdiom == .phone {
            needsReapplyOnBecomeActive = true
        }
    }

    static func reapplyIfNeededOnSceneActive() {
        guard needsReapplyOnBecomeActive else { return }
        needsReapplyOnBecomeActive = false
        guard !allowLandscape, UIDevice.current.userInterfaceIdiom == .phone else { return }
        applyCurrentPreference(scheduleRetryOnFailure: false)
    }

    static func applyCurrentPreference(scheduleRetryOnFailure: Bool = true) {
        let allow = allowLandscape
        let idiom = UIDevice.current.userInterfaceIdiom
        let mask = supportedOrientations(allowLandscape: allow, idiom: idiom)
        if allow {
            needsReapplyOnBecomeActive = false
        }
        let scenes = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .sorted { scenePriority($0.activationState) < scenePriority($1.activationState) }
        for windowScene in scenes {
            for window in windowScene.windows {
                var visited = Set<ObjectIdentifier>()
                notifyOrientationUpdate(from: window.rootViewController, visited: &visited)
            }
            if idiom == .phone && !allow {
                let state = windowScene.activationState
                let preferences = UIWindowScene.GeometryPreferences.iOS(interfaceOrientations: mask)
                windowScene.requestGeometryUpdate(preferences) { error in
                    Task { @MainActor in
                        EchoOrientationController.handleGeometryUpdateFailure(
                            error,
                            sceneState: state,
                            scheduleRetry: scheduleRetryOnFailure
                        )
                    }
                }
            }
        }
    }

    private static func notifyOrientationUpdate(
        from controller: UIViewController?,
        visited: inout Set<ObjectIdentifier>
    ) {
        guard let controller else { return }
        let id = ObjectIdentifier(controller)
        guard visited.insert(id).inserted else { return }
        controller.setNeedsUpdateOfSupportedInterfaceOrientations()
        for child in controller.children {
            notifyOrientationUpdate(from: child, visited: &visited)
        }
        if let presented = controller.presentedViewController {
            notifyOrientationUpdate(from: presented, visited: &visited)
        }
    }
}

/// 106 SwiftUI App 生命周期保守接入 UIApplicationDelegate
final class EchoAppDelegate: NSObject, UIApplicationDelegate, UNUserNotificationCenterDelegate {
    func application(
        _ application: UIApplication,
        supportedInterfaceOrientationsFor window: UIWindow?
    ) -> UIInterfaceOrientationMask {
        EchoOrientationController.supportedOrientations()
    }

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
    func sceneDidBecomeActive(_ scene: UIScene) {
        Task { @MainActor in
            EchoOrientationController.reapplyIfNeededOnSceneActive()
        }
    }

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
