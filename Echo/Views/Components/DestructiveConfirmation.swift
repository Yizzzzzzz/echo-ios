import SwiftUI

/// 描述一次不可逆/高危操作的二次确认元数据（纯值类型，便于单元测试）
struct DestructiveConfirmationSpec: Equatable, Sendable {
    let title: String
    let message: String
    let confirmTitle: String
    let cancelTitle: String

    init(
        title: String,
        message: String,
        confirmTitle: String,
        cancelTitle: String = "取消"
    ) {
        self.title = title
        self.message = message
        self.confirmTitle = confirmTitle
        self.cancelTitle = cancelTitle
    }
}

/// 统一待确认状态机：左滑或点按高危按钮仅写入待确认态，用户明确点击 destructive 按钮后才消费 payload 执行；取消或关闭清空。
struct DestructiveConfirmationState<Payload: Equatable>: Equatable {
    private(set) var pendingPayload: Payload?

    var isPresented: Bool { pendingPayload != nil }

    mutating func request(_ payload: Payload) {
        // 待确认期间不覆盖目标，避免用户确认 A 却执行 B。
        guard pendingPayload == nil else { return }
        pendingPayload = payload
    }

    mutating func cancel() {
        pendingPayload = nil
    }

    @discardableResult
    mutating func confirm() -> Payload? {
        defer { pendingPayload = nil }
        return pendingPayload
    }
}

extension DestructiveConfirmationState: Sendable where Payload: Sendable {}

/// 统一高危/不可逆操作确认策略：区分需要二次确认的高危入口与避免确认疲劳的低风险可逆入口。
enum DestructiveActionPolicy {
    enum ActionKind: Equatable, Sendable {
        // 高危 / 不可逆（需二次确认）
        case deleteLocalMusicFile
        case deleteDownloadedSong
        case deletePlaylist
        case removePlaylistOrFavoriteSongs
        case deleteRemotePlaylistMirror
        case overwriteGitHubRemote
        case clearCoverUrlMappings
        case safeModeReset
        case leaveCloudListenTogetherRoom
        case restoreOriginalLyrics
        case restoreSongMetadata
        case overwriteExistingCookie
        case importConfigOverwrite
        case clearBackgroundImageOrDefaults
        case clearLogsOrCrashes
        case clearQueueKeepingCurrent
        case removeSavedDlnaDevice

        // 低风险可逆（不加二次确认，避免确认疲劳）
        case saveNewCookie
        case removeSingleQueueItem
        case removeSingleSearchHistory
        case togglePreference
        case toggleSingleFavoriteHeart
    }

    static func requiresConfirmation(_ kind: ActionKind) -> Bool {
        switch kind {
        case .deleteLocalMusicFile,
             .deleteDownloadedSong,
             .deletePlaylist,
             .removePlaylistOrFavoriteSongs,
             .deleteRemotePlaylistMirror,
             .overwriteGitHubRemote,
             .clearCoverUrlMappings,
             .safeModeReset,
             .leaveCloudListenTogetherRoom,
             .restoreOriginalLyrics,
             .restoreSongMetadata,
             .overwriteExistingCookie,
             .importConfigOverwrite,
             .clearBackgroundImageOrDefaults,
             .clearLogsOrCrashes,
             .clearQueueKeepingCurrent,
             .removeSavedDlnaDevice:
            return true
        case .saveNewCookie,
             .removeSingleQueueItem,
             .removeSingleSearchHistory,
             .togglePreference,
             .toggleSingleFavoriteHeart:
            return false
        }
    }

    /// 决定保存 Cookie 时是否需要二次确认：已有凭据将被覆盖时需确认，首次保存直接生效。
    static func requiresCookieOverwriteConfirmation(existingCredentialLength: Int) -> Bool {
        existingCredentialLength > 0
            ? requiresConfirmation(.overwriteExistingCookie)
            : requiresConfirmation(.saveNewCookie)
    }
}

extension View {
    /// 统一高危操作 confirmationDialog 修饰器：取消按钮默认安全（role: .cancel），主操作为 destructive 并说明后果。
    @MainActor
    func echoDestructiveConfirmation<Payload: Equatable>(
        _ state: Binding<DestructiveConfirmationState<Payload>>,
        spec: @escaping (Payload) -> DestructiveConfirmationSpec,
        onConfirm: @escaping (Payload) -> Void
    ) -> some View {
        let activeSpec = state.wrappedValue.pendingPayload.map(spec)
        return confirmationDialog(
            activeSpec?.title ?? "",
            isPresented: Binding(
                get: { state.wrappedValue.isPresented },
                set: { presented in
                    if !presented { state.wrappedValue.cancel() }
                }
            ),
            titleVisibility: .visible,
            presenting: state.wrappedValue.pendingPayload
        ) { payload in
            let current = spec(payload)
            Button(current.confirmTitle, role: .destructive) {
                guard let confirmed = state.wrappedValue.confirm() else { return }
                onConfirm(confirmed)
            }
            Button(current.cancelTitle, role: .cancel) {
                state.wrappedValue.cancel()
            }
        } message: { payload in
            Text(spec(payload).message)
        }
    }
}
