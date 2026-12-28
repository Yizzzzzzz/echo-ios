import Combine
import Foundation

// MARK: - Ximalaya Errors (用户可见全部人话化，不暴露 ret 码；技术摘要供日志使用)

enum XimalayaError: LocalizedError, Equatable, Sendable {
    case riskControl
    case rateLimited(ret: Int)
    case serverBusy(ret: Int)
    case notLoggedIn
    case sessionExpired
    case paidTrackRequiresLogin
    case paidTrackNoEntitlement
    case trackUnavailable
    case noPlayableURL(reason: String?)
    case downloadDisabled
    case networkError(String?)
    case apiError(ret: Int, message: String?)
    case invalidResponse
    case invalidTrackId
    case invalidAlbumId
    case invalidAnchorId
    case qrExpired
    case qrInvalidSession

    /// 兼容 1.0.1 语义别名（默认归类为需登录的付费内容提示）
    static let paidTrackRequiresAuth: XimalayaError = .paidTrackRequiresLogin

    var errorDescription: String? {
        switch self {
        case .riskControl:
            return "喜马拉雅触发安全验证，请稍后再试或登录后重试"
        case .rateLimited:
            return "请求过于频繁，请稍后再试"
        case .serverBusy:
            return "喜马拉雅服务繁忙，请稍后再试"
        case .notLoggedIn:
            return "尚未登录喜马拉雅账号，请先登录后重试"
        case .sessionExpired:
            return "喜马拉雅登录状态已失效，请重新扫码或更新 Cookie"
        case .paidTrackRequiresLogin:
            return "该声音为付费或 VIP 内容，请先登录喜马拉雅账号后重试"
        case .paidTrackNoEntitlement:
            return "该声音需要购买专辑或开通喜马拉雅 VIP 才能播放"
        case .trackUnavailable:
            return "该声音已下架或不存在"
        case .noPlayableURL(let reason):
            if let reason, !reason.isEmpty, !Self.containsTechnicalCode(reason) {
                return "暂时无法获取可播放音频：\(reason)"
            }
            return "暂时无法获取喜马拉雅可播放音频，请稍后再试"
        case .downloadDisabled:
            return "喜马拉雅有声内容仅支持在线播放，暂不提供下载或本地缓存"
        case .networkError:
            return "网络连接异常，请检查网络后稍后再试"
        case .apiError(_, let message):
            if let message, !message.isEmpty, !Self.containsTechnicalCode(message) {
                return "喜马拉雅服务暂时不可用：\(message)"
            }
            return "喜马拉雅服务暂时不可用，请稍后再试"
        case .invalidResponse:
            return "喜马拉雅返回的数据暂时无法解析，请稍后再试"
        case .invalidTrackId:
            return "无效的喜马拉雅声音编号"
        case .invalidAlbumId:
            return "无效的喜马拉雅专辑编号"
        case .invalidAnchorId:
            return "无效的喜马拉雅主播编号"
        case .qrExpired:
            return "二维码已过期，请刷新后重新扫码"
        case .qrInvalidSession:
            return "二维码会话已变更，请刷新后重新扫码"
        }
    }

    /// 仅供日志系统记录的技术摘要（绝不包含 Cookie 或敏感凭据）。
    var technicalSummary: String {
        switch self {
        case .riskControl: return "XimalayaError.riskControl"
        case .rateLimited(let ret): return "XimalayaError.rateLimited(ret=\(ret))"
        case .serverBusy(let ret): return "XimalayaError.serverBusy(ret=\(ret))"
        case .notLoggedIn: return "XimalayaError.notLoggedIn"
        case .sessionExpired: return "XimalayaError.sessionExpired"
        case .paidTrackRequiresLogin: return "XimalayaError.paidTrackRequiresLogin"
        case .paidTrackNoEntitlement: return "XimalayaError.paidTrackNoEntitlement"
        case .trackUnavailable: return "XimalayaError.trackUnavailable"
        case .noPlayableURL: return "XimalayaError.noPlayableURL"
        case .downloadDisabled: return "XimalayaError.downloadDisabled"
        case .networkError(let detail): return "XimalayaError.networkError(\(detail ?? "unknown"))"
        case .apiError(let ret, _): return "XimalayaError.apiError(ret=\(ret))"
        case .invalidResponse: return "XimalayaError.invalidResponse"
        case .invalidTrackId: return "XimalayaError.invalidTrackId"
        case .invalidAlbumId: return "XimalayaError.invalidAlbumId"
        case .invalidAnchorId: return "XimalayaError.invalidAnchorId"
        case .qrExpired: return "XimalayaError.qrExpired"
        case .qrInvalidSession: return "XimalayaError.qrInvalidSession"
        }
    }

    private static func containsTechnicalCode(_ text: String) -> Bool {
        let lower = text.lowercased()
        return lower.contains("ret=") || lower.contains("ret:") || lower.contains("errcode")
    }
}

// MARK: - Ximalaya Domain Models

struct XimalayaAlbumSummary: Identifiable, Hashable, Sendable {
    let id: String
    let title: String
    let intro: String
    let coverURL: URL?
    let trackCount: Int
    let anchorName: String
    let anchorUid: String?
    let categoryTitle: String?
    let isPaid: Bool
    let isFinished: Bool
    let playCount: Int64?
    let createdAt: String?
    let updatedAt: String?
    let tags: [String]
    let lastTrackTitle: String?
    let lastUptrackAt: String?

    init(
        id: String,
        title: String,
        intro: String = "",
        coverURL: URL? = nil,
        trackCount: Int = 0,
        anchorName: String = "",
        anchorUid: String? = nil,
        categoryTitle: String? = nil,
        isPaid: Bool = false,
        isFinished: Bool = false,
        playCount: Int64? = nil,
        createdAt: String? = nil,
        updatedAt: String? = nil,
        tags: [String] = [],
        lastTrackTitle: String? = nil,
        lastUptrackAt: String? = nil
    ) {
        self.id = id
        self.title = title
        self.intro = intro
        self.coverURL = coverURL
        self.trackCount = trackCount
        self.anchorName = anchorName
        self.anchorUid = anchorUid
        self.categoryTitle = categoryTitle
        self.isPaid = isPaid
        self.isFinished = isFinished
        self.playCount = playCount
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.tags = tags
        self.lastTrackTitle = lastTrackTitle
        self.lastUptrackAt = lastUptrackAt
    }
}

struct XimalayaAnchorSummary: Identifiable, Hashable, Sendable {
    let uid: String
    let nickname: String
    let avatarURL: URL?
    let description: String
    let albumCount: Int?
    let trackCount: Int?
    let followerCount: Int64?
    let followingCount: Int64?
    /// 若主播搜索接口返回空或失败，由专辑搜索结果去重派生兜底时标记为 true。
    let isDerivedFromAlbums: Bool

    var id: String { uid }

    init(
        uid: String,
        nickname: String,
        avatarURL: URL? = nil,
        description: String = "",
        albumCount: Int? = nil,
        trackCount: Int? = nil,
        followerCount: Int64? = nil,
        followingCount: Int64? = nil,
        isDerivedFromAlbums: Bool = false
    ) {
        self.uid = uid
        self.nickname = nickname
        self.avatarURL = avatarURL
        self.description = description
        self.albumCount = albumCount
        self.trackCount = trackCount
        self.followerCount = followerCount
        self.followingCount = followingCount
        self.isDerivedFromAlbums = isDerivedFromAlbums
    }
}

struct XimalayaSearchTracksPage: Sendable, Equatable {
    let tracks: [Song]
    let currentPage: Int
    let totalPage: Int
    let totalCount: Int
    let hasMore: Bool
}

struct XimalayaSearchAlbumsPage: Sendable, Equatable {
    let albums: [XimalayaAlbumSummary]
    let currentPage: Int
    let totalPage: Int
    let totalCount: Int
    let hasMore: Bool
}

struct XimalayaSearchAnchorsPage: Sendable, Equatable {
    let anchors: [XimalayaAnchorSummary]
    let currentPage: Int
    let totalPage: Int
    let totalCount: Int
    let hasMore: Bool
    let isDerivedFallback: Bool
}

struct XimalayaAlbumTracksPage: Sendable, Equatable {
    let tracks: [Song]
    let pageNum: Int
    let pageSize: Int
    let hasMore: Bool
    let totalCount: Int?
    let maxPageId: Int?

    init(
        tracks: [Song],
        pageNum: Int,
        pageSize: Int,
        hasMore: Bool,
        totalCount: Int? = nil,
        maxPageId: Int? = nil
    ) {
        self.tracks = tracks
        self.pageNum = pageNum
        self.pageSize = pageSize
        self.hasMore = hasMore
        self.totalCount = totalCount
        self.maxPageId = maxPageId
    }
}

struct XimalayaTrackInfo: Sendable, Equatable {
    let trackId: String
    let title: String
    let coverURL: URL?
    let isPaid: Bool
    let isVipFree: Bool
    let isAuthorized: Bool
    let userPermission: Bool
    let duration: TimeInterval?
    let richIntro: String?
    let draft: String?
    let anchorUid: String?
    let anchorName: String?
    let albumId: String?
    let albumTitle: String?
    let albumCoverURL: URL?
    let albumTrackCount: Int?
    let albumDescription: String?
    let albumIsPaid: Bool
    let albumHasBuy: Bool

    /// 付费声音且当前无播放权限、未购买、非 VIP 免费时，判定需要登录或购买。
    var requiresPurchaseOrLogin: Bool {
        guard isPaid || albumIsPaid else { return false }
        return !isAuthorized && !userPermission && !albumHasBuy
    }

    /// 喜马拉雅目前无公开字幕 API，仅复用 `draft` / `richIntro` 作为静态文稿。
    var transcriptText: String? {
        if let cleanedDraft = XimalayaClient.cleanHTMLText(draft) {
            return cleanedDraft
        }
        return XimalayaClient.cleanHTMLText(richIntro)
    }
}

struct XimalayaDirectAudio: Sendable, Equatable {
    let url: URL
    let backupURLs: [URL]
    let isPaid: Bool
    let isFree: Bool
    let isAuthorized: Bool?

    init(
        url: URL,
        backupURLs: [URL],
        isPaid: Bool,
        isFree: Bool,
        isAuthorized: Bool? = nil
    ) {
        self.url = url
        self.backupURLs = backupURLs
        self.isPaid = isPaid
        self.isFree = isFree
        self.isAuthorized = isAuthorized
    }
}

struct XimalayaUserProfile: Sendable, Equatable {
    let uid: String
    let nickname: String
    let avatarURL: URL?
    let isVip: Bool
    let vipExpireTime: Int64?
    let isLoginBan: Bool

    var asPlatformProfile: PlatformProfile {
        PlatformProfile(
            userId: uid,
            nickname: nickname,
            avatarURL: avatarURL?.absoluteString ?? ""
        )
    }
}

struct XimalayaSubscriptionsPage: Sendable, Equatable {
    let albums: [XimalayaAlbumSummary]
    let page: Int
    let totalCount: Int
    let hasMore: Bool
}

struct XimalayaLikedTracksPage: Sendable, Equatable {
    let tracks: [Song]
    let page: Int
    let totalCount: Int
    let hasMore: Bool
}

struct XimalayaFollowingAnchorsPage: Sendable, Equatable {
    let anchors: [XimalayaAnchorSummary]
    let page: Int
    let totalCount: Int
    let hasMore: Bool
}

struct XimalayaAnchorPage: Sendable, Equatable {
    let anchor: XimalayaAnchorSummary
    let albums: [XimalayaAlbumSummary]
    let totalCount: Int
    let page: Int
    let hasMore: Bool
}

// MARK: - QR Login Models & Session Guard

enum XimalayaQrLoginEndpoints {
    static let isEnabled = true
    static let generateURL = "https://passport.ximalaya.com/web/qrCode/gen?level=L&source=ximalaya-web"
    static let checkBaseURL = "https://passport.ximalaya.com/web/qrCode/check"
    static let defaultTTLSeconds: TimeInterval = 180
}

struct XimalayaQrSession: Sendable, Equatable {
    let sessionToken: UUID
    let qrId: String
    let imageBase64: String?
    let qrURL: String?
    let createdAt: Date
    let expiresAt: Date

    init(
        sessionToken: UUID = UUID(),
        qrId: String,
        imageBase64: String?,
        qrURL: String? = nil,
        createdAt: Date = Date(),
        ttl: TimeInterval = XimalayaQrLoginEndpoints.defaultTTLSeconds
    ) {
        self.sessionToken = sessionToken
        self.qrId = qrId
        self.imageBase64 = imageBase64
        self.qrURL = qrURL
        self.createdAt = createdAt
        self.expiresAt = createdAt.addingTimeInterval(ttl)
    }

    func isExpired(at now: Date = Date()) -> Bool {
        now >= expiresAt
    }
}

enum XimalayaQrPollStatus: Sendable, Equatable {
    case waiting
    case scanned
    case expired
    case failed(String)
    case success(cookieHeader: String, sessionToken: UUID)
}

/// 纯函数二维码防串话与过期守卫。
enum XimalayaQrSessionGuard {
    static func canCommit(
        pollSessionToken: UUID,
        activeSessionToken: UUID?,
        expiresAt: Date,
        now: Date = Date()
    ) -> Bool {
        guard let activeSessionToken, activeSessionToken == pollSessionToken else {
            return false
        }
        return now < expiresAt
    }

    static func canContinuePolling(
        session: XimalayaQrSession,
        activeSessionToken: UUID?,
        now: Date = Date()
    ) -> Bool {
        guard let activeSessionToken, activeSessionToken == session.sessionToken else {
            return false
        }
        return !session.isExpired(at: now)
    }
}

// MARK: - Cookie Health Check

enum XimalayaCredentialHealth: Equatable, Sendable {
    case unchecked
    case checking
    case valid(XimalayaUserProfile)
    case expired(String)
    case networkFailed(String)

    var statusBadgeText: String {
        switch self {
        case .unchecked: return "未检查"
        case .checking: return "检查中…"
        case .valid(let profile):
            return profile.isVip ? "有效 · VIP" : "有效"
        case .expired: return "已失效"
        case .networkFailed: return "检查失败"
        }
    }

    static func evaluate(result: Result<XimalayaUserProfile, Error>) -> XimalayaCredentialHealth {
        switch result {
        case .success(let profile):
            if profile.isLoginBan {
                return .expired("该喜马拉雅账号当前处于登录受限状态，请检查账号或重新登录")
            }
            if profile.uid.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return .expired("未获取到有效用户信息，请重新登录")
            }
            return .valid(profile)
        case .failure(let error):
            if let xmError = error as? XimalayaError {
                switch xmError {
                case .sessionExpired, .notLoggedIn:
                    return .expired(xmError.localizedDescription)
                case .networkError, .rateLimited, .serverBusy, .riskControl:
                    return .networkFailed(xmError.localizedDescription)
                case .paidTrackRequiresLogin, .paidTrackNoEntitlement, .trackUnavailable,
                     .noPlayableURL, .downloadDisabled, .apiError, .invalidResponse,
                     .invalidTrackId, .invalidAlbumId, .invalidAnchorId, .qrExpired, .qrInvalidSession:
                    return .expired(xmError.localizedDescription)
                }
            }
            if error is URLError {
                return .networkFailed("网络连接异常，请稍后重试")
            }
            return .networkFailed("检查登录状态失败，请稍后重试")
        }
    }
}

// MARK: - Entitlement Matrix (纯函数)

enum XimalayaEntitlementVerdict: Equatable, Sendable {
    case allowed
    case requiresLogin
    case requiresPurchaseOrVIP
    case noPlayableURL

    var error: XimalayaError? {
        switch self {
        case .allowed: return nil
        case .requiresLogin: return .paidTrackRequiresLogin
        case .requiresPurchaseOrVIP: return .paidTrackNoEntitlement
        case .noPlayableURL: return .noPlayableURL(reason: nil)
        }
    }
}

enum XimalayaEntitlementPolicy {
    /// 权益以服务端为准：
    /// - 免费声音或付费专辑中的免费集（`isFree == true` 或 `!isPaid` 且服务端未显式拒绝）未登录也可播；
    /// - `isAuthorized == true` / `userPermission` / `albumHasBuy` / `isVipFree`（在服务端未显式拒绝且返回可用链时）任一放行即可播；
    /// - `isAuthorized == false` 或无可用链且无免费/已购权限 → 区分未登录与已登录无权益，绝不绕付费墙。
    static func evaluate(
        isPaid: Bool,
        isFree: Bool,
        isAuthorized: Bool?,
        userPermission: Bool = false,
        albumHasBuy: Bool = false,
        isVipFree: Bool = false,
        hasPlayableURL: Bool,
        isLoggedIn: Bool
    ) -> XimalayaEntitlementVerdict {
        // 服务端显式拒绝授权时，除非有明确免费集/权限/已购标记并拿到可播链，否则拒绝播放。
        if isAuthorized == false {
            let explicitOverride = hasPlayableURL && (userPermission || albumHasBuy || isFree)
            if !explicitOverride {
                return isLoggedIn ? .requiresPurchaseOrVIP : .requiresLogin
            }
        }

        // 无可用直链时：付费无权益抛权益错误，免费声音抛无可用直链（允许级联备路）。
        guard hasPlayableURL else {
            if (isPaid && !isFree) || isAuthorized == false {
                return isLoggedIn ? .requiresPurchaseOrVIP : .requiresLogin
            }
            return .noPlayableURL
        }

        // 免费集或免费声音直接放行。
        if isFree || !isPaid {
            return .allowed
        }

        // 付费声音：服务端任一放行标记成立即可播。
        if isAuthorized == true || userPermission || albumHasBuy || isVipFree {
            return .allowed
        }

        return isLoggedIn ? .requiresPurchaseOrVIP : .requiresLogin
    }
}

// MARK: - Paid Badge Classification (纯函数，不污染 Song.title)

enum XimalayaPaidBadge: String, Equatable, Sendable {
    case paid = "付费"
    case vipFree = "VIP免费"
    case freeEpisode = "免费集"

    static func badge(for song: Song) -> XimalayaPaidBadge? {
        guard song.platform == .ximalaya else { return nil }
        if song.raw["paidStatus"]?.lowercased() == "unknown" {
            return nil
        }
        let isPaid = parseRawBool(song.raw["isPaid"]) ?? false
        let isFree = parseRawBool(song.raw["isFree"])
        let isVipFree = parseRawBool(song.raw["isVipFree"]) ?? false
        let albumIsPaid = parseRawBool(song.raw["albumIsPaid"]) ?? false
        return classify(isPaid: isPaid, isFree: isFree, isVipFree: isVipFree, albumIsPaid: albumIsPaid)
    }

    static func classify(
        isPaid: Bool,
        isFree: Bool?,
        isVipFree: Bool,
        albumIsPaid: Bool = false
    ) -> XimalayaPaidBadge? {
        if isVipFree {
            return .vipFree
        }
        if (albumIsPaid && (isFree == true || !isPaid)) || (isPaid && isFree == true) {
            return .freeEpisode
        }
        if isPaid {
            return .paid
        }
        return nil
    }

    private static func parseRawBool(_ value: String?) -> Bool? {
        guard let value = value?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() else {
            return nil
        }
        switch value {
        case "true", "1", "yes": return true
        case "false", "0", "no": return false
        default: return nil
        }
    }
}

// MARK: - Long Audio Direct Refresh Policy (纯函数，上限 5 次)

struct XimalayaDirectRefreshPolicy: Equatable, Sendable {
    static let maxRetries = 5

    private(set) var retryCount: Int = 0

    var remainingRetries: Int {
        max(0, Self.maxRetries - retryCount)
    }

    mutating func reset() {
        retryCount = 0
    }

    mutating func consumeRetryIfAllowed(
        platform: Platform,
        isFileURL: Bool,
        localOnly: Bool,
        isInListenTogetherRoom: Bool
    ) -> Bool {
        guard platform == .ximalaya,
              !isFileURL,
              !localOnly,
              !isInListenTogetherRoom,
              retryCount < Self.maxRetries else {
            return false
        }
        retryCount += 1
        return true
    }
}

// MARK: - Local Resume Position Store (按 trackId 持久化本机续播位置)

struct XimalayaResumeEntry: Codable, Equatable, Sendable {
    let position: TimeInterval
    let duration: TimeInterval?
    let updatedAt: Date
}

enum XimalayaResumePolicy {
    static let minSaveSeconds: TimeInterval = 5
    static let nearEndRemainingSeconds: TimeInterval = 5
    static let nearEndRatio: Double = 0.98

    static func shouldSave(position: TimeInterval, duration: TimeInterval?) -> Bool {
        guard position.isFinite, position >= minSaveSeconds else { return false }
        if let duration, duration.isFinite, duration > 0 {
            if duration - position <= nearEndRemainingSeconds { return false }
            if position / duration >= nearEndRatio { return false }
        }
        return true
    }

    static func usableResumePosition(saved: TimeInterval, duration: TimeInterval?) -> TimeInterval? {
        guard shouldSave(position: saved, duration: duration) else { return nil }
        return saved
    }

    static func formattedProgress(position: TimeInterval, duration: TimeInterval?) -> String {
        let posText = formatTime(position)
        if let duration, duration.isFinite, duration > 0 {
            return "续播 \(posText) / \(formatTime(duration))"
        }
        return "续播至 \(posText)"
    }

    static func formatTime(_ seconds: TimeInterval) -> String {
        guard seconds.isFinite, seconds >= 0 else { return "00:00" }
        let total = Int(seconds)
        let h = total / 3600
        let m = (total % 3600) / 60
        let s = total % 60
        if h > 0 {
            return String(format: "%d:%02d:%02d", h, m, s)
        }
        return String(format: "%02d:%02d", m, s)
    }
}

@MainActor
final class XimalayaResumePositionStore: ObservableObject {
    static let shared = XimalayaResumePositionStore()

    static let defaultStorageKey = "echo.ximalaya.resumePositions.v1"
    static let maxEntries = 500

    @Published private(set) var entries: [String: XimalayaResumeEntry] = [:]

    private let defaults: UserDefaults
    private let storageKey: String

    init(defaults: UserDefaults = .standard, storageKey: String = XimalayaResumePositionStore.defaultStorageKey) {
        self.defaults = defaults
        self.storageKey = storageKey
        load()
    }

    func record(trackId: String, position: TimeInterval, duration: TimeInterval?, now: Date = Date()) {
        let id = trackId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !id.isEmpty else { return }
        if XimalayaResumePolicy.shouldSave(position: position, duration: duration) {
            entries[id] = XimalayaResumeEntry(
                position: position,
                duration: duration.flatMap { $0.isFinite && $0 > 0 ? $0 : nil },
                updatedAt: now
            )
            trimIfNeeded()
        } else {
            // 接近结尾或不足 5 秒时清理旧续播位置，避免重复回到旧断点。
            if let duration, duration.isFinite, duration > 0,
               (duration - position <= XimalayaResumePolicy.nearEndRemainingSeconds || position / duration >= XimalayaResumePolicy.nearEndRatio) {
                entries.removeValue(forKey: id)
            }
        }
        persist()
    }

    func clear(trackId: String) {
        let id = trackId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !id.isEmpty else { return }
        if entries.removeValue(forKey: id) != nil {
            persist()
        }
    }

    func clearAll() {
        entries.removeAll()
        defaults.removeObject(forKey: storageKey)
    }

    func entry(for trackId: String) -> XimalayaResumeEntry? {
        entries[trackId.trimmingCharacters(in: .whitespacesAndNewlines)]
    }

    func resumePosition(for trackId: String, duration: TimeInterval? = nil) -> TimeInterval? {
        guard let saved = entry(for: trackId) else { return nil }
        let effectiveDuration = duration ?? saved.duration
        return XimalayaResumePolicy.usableResumePosition(saved: saved.position, duration: effectiveDuration)
    }

    private func trimIfNeeded() {
        guard entries.count > Self.maxEntries else { return }
        let sortedKeys = entries.sorted { $0.value.updatedAt < $1.value.updatedAt }.map(\.key)
        let excess = entries.count - Self.maxEntries
        for key in sortedKeys.prefix(excess) {
            entries.removeValue(forKey: key)
        }
    }

    private func load() {
        guard let data = defaults.data(forKey: storageKey),
              let decoded = try? JSONDecoder().decode([String: XimalayaResumeEntry].self, from: data) else {
            return
        }
        entries = decoded
    }

    private func persist() {
        if let data = try? JSONEncoder().encode(entries) {
            defaults.set(data, forKey: storageKey)
        }
    }
}

// MARK: - Episode Jump Planner & Deduplication Helpers (纯函数)

struct XimalayaEpisodeJumpTarget: Equatable, Sendable {
    let episodeNumber: Int
    let targetPage: Int
    let indexInPage: Int
}

enum XimalayaEpisodeJumpPlanner {
    static func plan(
        episodeNumber: Int,
        totalCount: Int?,
        pageSize: Int,
        ascending: Bool
    ) -> XimalayaEpisodeJumpTarget? {
        guard episodeNumber >= 1, pageSize >= 1 else { return nil }
        if let totalCount, totalCount > 0, episodeNumber > totalCount {
            return nil
        }
        let rankFromTop: Int
        if ascending {
            rankFromTop = episodeNumber
        } else if let totalCount, totalCount > 0 {
            rankFromTop = max(1, totalCount - episodeNumber + 1)
        } else {
            rankFromTop = episodeNumber
        }
        let page = ((rankFromTop - 1) / pageSize) + 1
        let indexInPage = (rankFromTop - 1) % pageSize
        return XimalayaEpisodeJumpTarget(
            episodeNumber: episodeNumber,
            targetPage: page,
            indexInPage: indexInPage
        )
    }
}

enum XimalayaDeduplicator {
    static func appendUniqueSongs(existing: [Song], incoming: [Song]) -> [Song] {
        var seen = Set(existing.map(\.id))
        var result = existing
        for song in incoming where seen.insert(song.id).inserted {
            result.append(song)
        }
        return result
    }

    static func appendUniqueAlbums(
        existing: [XimalayaAlbumSummary],
        incoming: [XimalayaAlbumSummary]
    ) -> [XimalayaAlbumSummary] {
        var seen = Set(existing.map(\.id))
        var result = existing
        for album in incoming where seen.insert(album.id).inserted {
            result.append(album)
        }
        return result
    }

    static func appendUniqueAnchors(
        existing: [XimalayaAnchorSummary],
        incoming: [XimalayaAnchorSummary]
    ) -> [XimalayaAnchorSummary] {
        var seen = Set(existing.map(\.uid))
        var result = existing
        for anchor in incoming where seen.insert(anchor.uid).inserted {
            result.append(anchor)
        }
        return result
    }
}
