import Foundation
import Combine

/// 111 / 112 一起听会话管理器、成员控制状态机与播放器联动
@MainActor
final class ListenTogetherManager: ObservableObject {
    static let shared = ListenTogetherManager()

    private enum Keys {
        static let serverPreset = "echo.ltw.serverPreset"
        static let customServerURL = "echo.ltw.customServerURL"
        static let nickname = "echo.ltw.nickname"
        static let userUuid = "echo.ltw.userUuid"
        static let allowMemberControl = "echo.ltw.allowMemberControl"
        static let autoPauseOnJoinOrLeave = "echo.ltw.autoPauseOnJoinOrLeave"
    }

    @Published var serverPreset: ListenTogetherServerPreset {
        didSet { UserDefaults.standard.set(serverPreset.rawValue, forKey: Keys.serverPreset) }
    }
    @Published var customServerURL: String {
        didSet { UserDefaults.standard.set(customServerURL, forKey: Keys.customServerURL) }
    }
    @Published var nickname: String {
        didSet { UserDefaults.standard.set(nickname, forKey: Keys.nickname) }
    }
    @Published private(set) var userUuid: String
    @Published var allowMemberControl: Bool {
        didSet { UserDefaults.standard.set(allowMemberControl, forKey: Keys.allowMemberControl) }
    }
    @Published var autoPauseOnJoinOrLeave: Bool {
        didSet { UserDefaults.standard.set(autoPauseOnJoinOrLeave, forKey: Keys.autoPauseOnJoinOrLeave) }
    }

    // Active room session
    @Published private(set) var activeRoomId: String?
    @Published private(set) var activeJoinSecret: String?
    @Published private(set) var activeToken: String?
    @Published private(set) var isHost: Bool = false
    @Published private(set) var roomState: LTWRoomState?
    @Published private(set) var wsConnected: Bool = false
    @Published private(set) var isBusy: Bool = false
    @Published var statusMessage: String?
    @Published var errorMessage: String?

    // 112 事件去重与待确认控制队列
    @Published private(set) var pendingControlEvents: [LTWControlEvent] = []
    private var processedEventIds = Set<String>()
    private var lastCommittedVersion: Int64 = -1

    private let client = ListenTogetherClient()
    private weak var player: AudioPlayerManager?

    var effectiveBaseURL: String {
        switch serverPreset {
        case .userWorkers: return ListenTogetherServerPreset.defaultUserWorkersURL
        case .authorLegacy: return ListenTogetherServerPreset.authorLegacyURL
        case .custom: return customServerURL.trimmingCharacters(in: .whitespacesAndNewlines)
        }
    }

    var isInRoom: Bool { activeRoomId != nil }

    var inviteURL: URL? {
        guard let roomId = activeRoomId else { return nil }
        return ListenTogetherInviteParser.buildInviteURL(
            roomId: roomId,
            inviterNickname: nickname,
            baseUrl: effectiveBaseURL,
            joinSecret: activeJoinSecret
        )
    }

    private init() {
        let presetRaw = UserDefaults.standard.string(forKey: Keys.serverPreset) ?? ListenTogetherServerPreset.userWorkers.rawValue
        self.serverPreset = ListenTogetherServerPreset(rawValue: presetRaw) ?? .userWorkers
        self.customServerURL = UserDefaults.standard.string(forKey: Keys.customServerURL) ?? ListenTogetherServerPreset.defaultUserWorkersURL
        self.nickname = UserDefaults.standard.string(forKey: Keys.nickname) ?? "Echo 听众"
        if let existing = UserDefaults.standard.string(forKey: Keys.userUuid), !existing.isEmpty {
            self.userUuid = existing
        } else {
            let fresh = UUID().uuidString.lowercased()
            UserDefaults.standard.set(fresh, forKey: Keys.userUuid)
            self.userUuid = fresh
        }
        self.allowMemberControl = UserDefaults.standard.object(forKey: Keys.allowMemberControl) as? Bool ?? true
        self.autoPauseOnJoinOrLeave = UserDefaults.standard.object(forKey: Keys.autoPauseOnJoinOrLeave) as? Bool ?? true
    }

    func attachPlayer(_ player: AudioPlayerManager) {
        self.player = player
    }

    func resetIdentityUUID() {
        let fresh = UUID().uuidString.lowercased()
        userUuid = fresh
        UserDefaults.standard.set(fresh, forKey: Keys.userUuid)
        statusMessage = "已重置唯一身份标识符"
    }

    func testServer() async {
        isBusy = true
        errorMessage = nil
        statusMessage = nil
        defer { isBusy = false }
        do {
            statusMessage = try await client.testServerAvailability(baseUrl: effectiveBaseURL)
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func createRoom() async {
        isBusy = true
        errorMessage = nil
        statusMessage = nil
        defer { isBusy = false }

        let tracks = (player?.queue ?? []).map(LTWTrack.init(song:))
        let currentIdx = player?.currentIndex ?? -1
        let currentTrack = player?.currentSong.map(LTWTrack.init(song:))
        let snapshot = LTWInitialSnapshot(
            queue: tracks,
            currentIndex: currentIdx,
            track: currentTrack,
            playback: LTWPlaybackState(
                state: (player?.isPlaying == true) ? "playing" : "paused",
                positionMs: Int64(((player?.currentTime ?? 0) * 1000).rounded()),
                repeatMode: player?.playMode.rawValue,
                shuffleEnabled: player?.playMode == .shuffle,
                updatedAtMs: Int64(Date().timeIntervalSince1970 * 1000)
            ),
            allowMemberControl: allowMemberControl
        )

        do {
            let response = try await client.createRoom(
                baseUrl: effectiveBaseURL,
                userUuid: userUuid,
                nickname: nickname.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "Echo 房主" : nickname,
                initialSnapshot: snapshot
            )
            applyRoomResponse(response, asHost: true)
            statusMessage = "已创建房间 \(response.roomId)"
        } catch {
            errorMessage = "创建房间失败：\(error.localizedDescription)"
        }
    }

    func joinRoom(roomId: String, joinSecret: String? = nil, overrideBaseUrl: String? = nil) async {
        let cleanRoomId = roomId.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        guard !cleanRoomId.isEmpty else {
            errorMessage = "请输入房间号"
            return
        }
        if let overrideBaseUrl, let normalized = ListenTogetherInviteParser.normalizeBaseUrl(overrideBaseUrl) {
            if normalized == ListenTogetherServerPreset.defaultUserWorkersURL {
                serverPreset = .userWorkers
            } else if normalized == ListenTogetherServerPreset.authorLegacyURL {
                serverPreset = .authorLegacy
            } else {
                serverPreset = .custom
                customServerURL = normalized
            }
        }

        isBusy = true
        errorMessage = nil
        statusMessage = nil
        defer { isBusy = false }

        if autoPauseOnJoinOrLeave {
            player?.pause()
        }

        do {
            let response = try await client.joinRoom(
                baseUrl: effectiveBaseURL,
                roomId: cleanRoomId,
                userUuid: userUuid,
                nickname: nickname.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "Echo 听众" : nickname,
                joinSecret: joinSecret
            )
            applyRoomResponse(response, asHost: response.role?.lowercased() == "host")
            statusMessage = "已加入房间 \(response.roomId)"
        } catch {
            errorMessage = "加入房间失败：\(error.localizedDescription)"
        }
    }

    func refreshRoomState() async {
        guard let roomId = activeRoomId else { return }
        do {
            let response = try await client.getRoomState(baseUrl: effectiveBaseURL, roomId: roomId, bearerToken: activeToken)
            if let state = response.state {
                applyIncomingRoomState(state, committedEventId: nil)
            }
        } catch {
            errorMessage = "刷新房间状态失败：\(error.localizedDescription)"
        }
    }

    func leaveRoom() async {
        guard let roomId = activeRoomId else { return }
        let token = activeToken
        client.disconnectWebSocket()
        wsConnected = false
        activeRoomId = nil
        activeJoinSecret = nil
        activeToken = nil
        roomState = nil
        isHost = false
        pendingControlEvents.removeAll()
        processedEventIds.removeAll()
        lastCommittedVersion = -1

        if autoPauseOnJoinOrLeave {
            player?.pause()
        }

        if let token, !token.isEmpty {
            _ = try? await client.leaveRoom(baseUrl: effectiveBaseURL, roomId: roomId, token: token)
        }
        statusMessage = "已退出房间"
    }

    // MARK: - 112 成员控制与队列变更请求-确认

    var canControlPlayback: Bool {
        isHost || (roomState?.allowMemberControl ?? allowMemberControl)
    }

    func sendPlaybackControl(type: String, positionMs: Int64? = nil, track: LTWTrack? = nil) async {
        guard let roomId = activeRoomId, let token = activeToken else { return }
        guard canControlPlayback else {
            errorMessage = "房主未开启成员控制权限"
            return
        }
        let eventType = isHost ? type : "REQUEST_\(type)"
        let event = LTWControlEvent(
            eventId: UUID().uuidString.lowercased(),
            type: eventType,
            positionMs: positionMs,
            currentIndex: player?.currentIndex,
            track: track,
            queue: nil,
            queueMutation: nil,
            allowMemberControl: nil
        )
        await dispatchControlEvent(event, roomId: roomId, token: token)
    }

    func requestAppendTrackToRoomQueue(_ song: Song) async {
        guard let roomId = activeRoomId, let token = activeToken else { return }
        guard canControlPlayback else {
            errorMessage = "房主未开启成员控制权限"
            return
        }
        let baseVersion = roomState?.version ?? 0
        let mutation = LTWQueueMutation(
            baseRoomVersion: baseVersion,
            operations: [
                LTWQueueOperation(
                    type: "insert",
                    target: nil,
                    anchor: nil,
                    placement: "append",
                    track: LTWTrack(song: song),
                    order: nil
                )
            ],
            targetCurrent: nil
        )

        // 本地先通过 LTWQueueMutationApplier 预演应用，再发给服务端等待确认
        if var current = roomState {
            let applied = LTWQueueMutationApplier.apply(
                roomQueue: current.queue,
                roomCurrentIndex: current.currentIndex,
                mutation: mutation
            )
            current.queue = applied.queue
            current.currentIndex = applied.currentIndex
            roomState = current
        }

        let event = LTWControlEvent(
            eventId: UUID().uuidString.lowercased(),
            type: isHost ? "SET_QUEUE" : "REQUEST_SET_QUEUE",
            positionMs: nil,
            currentIndex: roomState?.currentIndex,
            track: nil,
            queue: nil,
            queueMutation: mutation,
            allowMemberControl: nil
        )
        await dispatchControlEvent(event, roomId: roomId, token: token)
    }

    private func dispatchControlEvent(_ event: LTWControlEvent, roomId: String, token: String) async {
        if !processedEventIds.insert(event.eventId).inserted { return }
        pendingControlEvents.append(event)
        do {
            let resp = try await client.sendControlEvent(baseUrl: effectiveBaseURL, roomId: roomId, token: token, event: event)
            if let state = resp.state {
                applyIncomingRoomState(state, committedEventId: resp.committedEventId ?? event.eventId)
            }
        } catch {
            pendingControlEvents.removeAll { $0.eventId == event.eventId }
            errorMessage = "控制同步失败：\(error.localizedDescription)"
        }
    }

    private func applyRoomResponse(_ response: LTWRoomResponse, asHost: Bool) {
        activeRoomId = response.roomId
        activeJoinSecret = response.joinSecret
        activeToken = response.token
        isHost = asHost
        lastCommittedVersion = -1
        if let state = response.state {
            applyIncomingRoomState(state, committedEventId: nil)
        }
        if let token = response.token, !token.isEmpty {
            connectSocket(roomId: response.roomId, token: token)
        }
    }

    private func connectSocket(roomId: String, token: String) {
        wsConnected = true
        client.connectWebSocket(
            baseUrl: effectiveBaseURL,
            roomId: roomId,
            token: token,
            onMessage: { [weak self] text in
                Task { @MainActor [weak self] in
                    self?.handleSocketText(text)
                }
            },
            onDisconnect: { [weak self] reason in
                Task { @MainActor [weak self] in
                    self?.wsConnected = false
                    if self?.activeRoomId != nil {
                        self?.errorMessage = "WebSocket 连接断开：\(reason)"
                    }
                }
            }
        )
    }

    private func handleSocketText(_ text: String) {
        guard let data = text.data(using: .utf8) else { return }
        // 兼容直接返回 LTWRoomState 或包裹 { "state": ..., "committedEventId": ... }
        if let envelope = try? JSONDecoder().decode(LTWControlResponse.self, from: data),
           let state = envelope.state {
            applyIncomingRoomState(state, committedEventId: envelope.committedEventId)
        } else if let directState = try? JSONDecoder().decode(LTWRoomState.self, from: data) {
            applyIncomingRoomState(directState, committedEventId: nil)
        }
    }

    private func applyIncomingRoomState(_ state: LTWRoomState, committedEventId: String?) {
        // 版本校验：忽略旧版本状态
        guard state.version >= lastCommittedVersion else { return }
        lastCommittedVersion = state.version
        roomState = state

        // 清理已确认的 pendingControlEvents
        pendingControlEvents.removeAll { event in
            LTWControlAcknowledgement.isSatisfied(event: event, state: state, committedEventId: committedEventId)
        }

        // 与本地播放器联动（成员跟随房主切歌/暂停）
        guard !isHost, let player else { return }
        if let remoteTrack = state.track, player.currentSong?.id != remoteTrack.stableKey {
            let songs = state.queue.map { $0.toSong() }
            let target = remoteTrack.toSong()
            player.play(song: target, in: songs.isEmpty ? [target] : songs)
        }
        if state.playback.state == "paused", player.isPlaying {
            player.pause()
        } else if state.playback.state == "playing", !player.isPlaying {
            player.resume()
        }
    }
}
