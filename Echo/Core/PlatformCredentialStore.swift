import Combine
import Foundation
import WebKit

/// 024 第三方平台凭据管理（网易云 / B站 / QQ / 酷狗 / 喜马拉雅）
enum CredentialPlatform: String, CaseIterable, Identifiable, Codable {
    case netease
    case bilibili
    case qq
    case kugou
    case ximalaya

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .netease: return "网易云音乐"
        case .bilibili: return "哔哩哔哩"
        case .qq: return "QQ 音乐"
        case .kugou: return "酷狗音乐"
        case .ximalaya: return "喜马拉雅"
        }
    }

    var systemImage: String {
        switch self {
        case .netease: return "music.note"
        case .bilibili: return "play.tv"
        case .qq: return "music.quarternote.3"
        case .kugou: return "waveform.circle"
        case .ximalaya: return "headphones"
        }
    }

    var cookieDomains: [String] {
        switch self {
        case .netease: return ["163.com", "music.163.com"]
        case .bilibili: return ["bilibili.com", "bilivideo.com"]
        case .qq: return ["qq.com", "y.qq.com"]
        case .kugou: return ["kugou.com"]
        case .ximalaya: return ["ximalaya.com", "xmcdn.com"]
        }
    }

    var keychainAccount: String { rawValue }
}

struct PlatformCredentialMeta: Codable, Equatable {
    var enabled: Bool
    var savedAt: Date?
    var length: Int
}

@MainActor
final class PlatformCredentialStore: ObservableObject {
    static let shared = PlatformCredentialStore()

    @Published private(set) var metadata: [CredentialPlatform: PlatformCredentialMeta] = [:]

    private let metaKey = "echo.platform.credentials.meta.v1"

    private init() {
        loadMetadata()
    }

    func meta(for platform: CredentialPlatform) -> PlatformCredentialMeta {
        metadata[platform] ?? PlatformCredentialMeta(enabled: false, savedAt: nil, length: 0)
    }

    func hasSavedCredential(for platform: CredentialPlatform) -> Bool {
        meta(for: platform).length > 0
    }

    func saveCredential(_ raw: String, for platform: CredentialPlatform) -> Bool {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        let ok = KeychainStore.save(trimmed, account: platform.keychainAccount)
        guard ok else { return false }
        metadata[platform] = PlatformCredentialMeta(
            enabled: true,
            savedAt: Date(),
            length: trimmed.count
        )
        persistMetadata()
        if platform == .bilibili { BiliSubtitleLoader.shared.credentialsChanged() }
        return true
    }

    func setEnabled(_ enabled: Bool, for platform: CredentialPlatform) {
        var current = meta(for: platform)
        guard current.length > 0 else { return }
        current.enabled = enabled
        metadata[platform] = current
        persistMetadata()
        if platform == .bilibili { BiliSubtitleLoader.shared.credentialsChanged() }
    }

    func loadCredentialIfEnabled(for platform: CredentialPlatform) -> String? {
        let current = meta(for: platform)
        guard current.enabled, current.length > 0 else { return nil }
        let value = KeychainStore.load(account: platform.keychainAccount)
        return value.isEmpty ? nil : value
    }

    func logout(platform: CredentialPlatform) async {
        KeychainStore.delete(account: platform.keychainAccount)
        metadata[platform] = PlatformCredentialMeta(enabled: false, savedAt: nil, length: 0)
        persistMetadata()
        if platform == .bilibili { BiliSubtitleLoader.shared.credentialsChanged() }
        await clearWebData(for: platform.cookieDomains)
    }

    private func clearWebData(for domains: [String]) async {
        let store = WKWebsiteDataStore.default()
        let types = WKWebsiteDataStore.allWebsiteDataTypes()
        let records = await store.dataRecords(ofTypes: types)
        let matched = records.filter { record in
            let name = record.displayName.lowercased()
            return domains.contains { domain in
                name == domain || name.hasSuffix("." + domain) || domain.contains(name)
            }
        }
        if !matched.isEmpty {
            await store.removeData(ofTypes: types, for: matched)
        }
    }

    private func loadMetadata() {
        var loaded: [CredentialPlatform: PlatformCredentialMeta] = [:]
        if let data = UserDefaults.standard.data(forKey: metaKey),
           let decoded = try? JSONDecoder().decode([String: PlatformCredentialMeta].self, from: data) {
            for platform in CredentialPlatform.allCases {
                if let item = decoded[platform.rawValue] {
                    loaded[platform] = item
                }
            }
        }
        // Reconcile against Keychain without exposing plaintext.
        for platform in CredentialPlatform.allCases {
            let stored = KeychainStore.load(account: platform.keychainAccount)
            if stored.isEmpty {
                loaded[platform] = PlatformCredentialMeta(enabled: false, savedAt: nil, length: 0)
            } else if loaded[platform] == nil || loaded[platform]?.length == 0 {
                loaded[platform] = PlatformCredentialMeta(enabled: true, savedAt: nil, length: stored.count)
            } else {
                loaded[platform]?.length = stored.count
            }
        }
        metadata = loaded
    }

    private func persistMetadata() {
        var dict: [String: PlatformCredentialMeta] = [:]
        for (k, v) in metadata {
            dict[k.rawValue] = v
        }
        if let data = try? JSONEncoder().encode(dict) {
            UserDefaults.standard.set(data, forKey: metaKey)
        }
    }
}
