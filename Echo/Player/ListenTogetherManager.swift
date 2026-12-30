import Foundation
import Combine

/// 111 / 112 一起听会话管理器、成员控制状态机与播放器联动
@MainActor
final class ListenTogetherManager: ObservableObject {
    static let shared = ListenTogetherManager()

    private enum Keys {
        static let serverPreset = "echo.ltw.serverPreset"
        static let customServerURL = "echo.ltw.customServerURL"
        static let preservedCustomServerURL = "echo.ltw.preservedCustomServerURL"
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

    @Published var shareAudioLinks = UserDefaults.standard.object(forKey: "echo.ltw.shareAudioLinks") as? Bool ?? true {
        didSet { UserDefaults.standard.set(shareAudioLinks, forKey: "echo.ltw.shareAudioLinks") }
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

    @Published private(set) var enteringRoom = false
    private var wsUrl: String?
    private var reconnect: Task<Void, Never>?
    private var delay = 1
    private var sender: Task<Void, Never>?
    private var outbox: [LTWControlEvent] = []
    private var forwarded = Set<String>()
    private var requestSequences: [String: Int64] = [:]
    private var sequence: Int64 = 0
    private let instance = UUID().uuidString
    private var linkLookup: Task<Void, Never>?
    private var lastLinks: [URL] = []
    private var lastLinkRequest: String?
    private(set) var isApplyingRemoteState = false
    private var nowMs: Int64 { Int64(Date().timeIntervalSince1970 * 1000) }
    var isListener: Bool { isInRoom && !isHost }
    var canControlPlayback: Bool { !isListener || roomState?.settings.allowMemberControl == true }

    private let client: ListenTogetherClient
    private weak var player: AudioPlayerManager?

    var effectiveBaseURL: String {
        switch serverPreset {
        case .defaultServer: return ListenTogetherServerPreset.defaultServerURL
        case .custom: return customServerURL.trimmingCharacters(in: .whitespacesAndNewlines)
        }
    }

    private var secrets: LTWMemberSecrets { LTWMemberSecrets(defaults: .standard, userUuid: userUuid) }

    var isInRoom: Bool { activeRoomId != nil }

    var inviteURL: URL? {
        guard let roomId = activeRoomId else { return nil }
        return ListenTogetherInviteParser.buildInviteURL(
            roomId: roomId,
            inviterNickname: LTWIdentity.nickname(nickname, host: isHost),
            baseUrl: effectiveBaseURL,
            joinSecret: activeJoinSecret
        )
    }

    init(session: URLSession = .shared) {
        client = ListenTogetherClient(session: session)
        let defaults = UserDefaults.standard
        let storedPresetRaw = defaults.string(forKey: Keys.serverPreset)
        let storedCustomURL = defaults.string(forKey: Keys.customServerURL)
        let migrated = ListenTogetherServerPreset.migrate(
            storedPresetRaw: storedPresetRaw,
            storedCustomURL: storedCustomURL
        )
        self.serverPreset = migrated.preset
        self.customServerURL = migrated.customServerURL
        if storedPresetRaw != migrated.preset.rawValue {
            defaults.set(migrated.preset.rawValue, forKey: Keys.serverPreset)
        }
        if storedCustomURL != migrated.customServerURL {
            defaults.set(migrated.customServerURL, forKey: Keys.customServerURL)
        }
        // userWorkers 迁移若覆盖了原有的休眠自定义地址，单独备份保存；为 nil 时不清理已有备份
        if let preservedCustomURL = migrated.preservedCustomServerURL {
            defaults.set(preservedCustomURL, forKey: Keys.preservedCustomServerURL)
        }
        self.nickname = LTWIdentity.nickname(UserDefaults.standard.string(forKey: Keys.nickname) ?? "")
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
        guard !isBusy, !isInRoom else { return }
        secrets.clear()
        let fresh = UUID().uuidString.lowercased()
        userUuid = fresh
        UserDefaults.standard.set(fresh, forKey: Keys.userUuid)
        statusMessage = "已重置唯一身份标识符"
    }

    func testServer() async {
        guard !isBusy, !isInRoom else { return }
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

    private var settings: LTWRoomSettings {
        LTWRoomSettings(allowMemberControl: allowMemberControl, autoPauseOnMemberChange: autoPauseOnJoinOrLeave,
                        shareAudioLinks: shareAudioLinks)
    }

    private func snapshot() -> LTWInitialSnapshot? {
        guard let player, let index = player.currentIndex, player.queue.indices.contains(index) else { return nil }
        let audio = player.currentResolvedAudio
        let urls = audio.map { [$0.url] + $0.backupURLs } ?? []
        let share = shareAudioLinks && !isListener
        guard let cloud = LTWTrack.cloudQueue(player.queue, index: index, urls: share ? urls : []) else { return nil }
        return LTWInitialSnapshot(queue: cloud.tracks, currentIndex: cloud.index, track: cloud.tracks[cloud.index],
                                  settings: settings,
                                  isPlaying: player.wantsLocalPlayback, positionMs: milliseconds(player.currentTime),
                                  repeatMode: player.playMode == .repeatOne ? 1 : 2,
                                  shuffleEnabled: player.playMode == .shuffle)
    }

    private func milliseconds(_ seconds: Double) -> Int64 {
        Int64(min(86_400, max(0, seconds)) * 1000)
    }

    func createRoom() async {
        guard !isBusy, !isInRoom else { return }
        guard let snapshot = snapshot() else {
            errorMessage = "请先播放可分享的在线歌曲"
            return
        }
        let admission = ListenTogetherCoordinator.shared.admission(.cloud)
        guard admission == .allowed else { errorMessage = admission.errorDescription; return }
        enteringRoom = true
        defer { enteringRoom = false }
        isBusy = true
        errorMessage = nil
        statusMessage = nil
        defer { isBusy = false }

        do {
            let response = try await client.createRoom(
                baseUrl: effectiveBaseURL,
                userUuid: userUuid,
                nickname: LTWIdentity.nickname(nickname, host: true),
                initialSnapshot: snapshot
            )
            try enter(response)
            statusMessage = "已创建房间 \(response.roomId ?? "")"
        } catch {
            errorMessage = "创建房间失败：\(error.localizedDescription)"
        }
    }

    func joinRoom(roomId: String, joinSecret: String? = nil, overrideBaseUrl: String? = nil) async {
        guard !isBusy else { return }
        guard !isInRoom else { errorMessage = "请先退出当前房间"; return }
        let cleanRoomId = roomId.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        guard !cleanRoomId.isEmpty, cleanRoomId.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber) }) else {
            errorMessage = "请输入房间号"
            return
        }
        guard let target = ListenTogetherInviteParser.normalizeBaseUrl(overrideBaseUrl ?? effectiveBaseURL) else {
            errorMessage = ListenTogetherAPIError.invalidBaseURL.localizedDescription
            return
        }

        let admission = ListenTogetherCoordinator.shared.admission(.cloud)
        guard admission == .allowed else { errorMessage = admission.errorDescription; return }
        enteringRoom = true
        defer { enteringRoom = false }
        isBusy = true
        errorMessage = nil
        statusMessage = nil
        defer { isBusy = false }

        do {
            let response = try await client.joinRoom(
                baseUrl: target,
                roomId: cleanRoomId,
                userUuid: userUuid,
                nickname: LTWIdentity.nickname(nickname),
                memberSecret: secrets[target, cleanRoomId],
                joinSecret: joinSecret
            )
            guard response.roomId == cleanRoomId else { throw ListenTogetherAPIError.invalidResponse }
            try enter(response, server: overrideBaseUrl == nil ? nil : target)
            statusMessage = "已加入房间 \(response.roomId ?? "")"
        } catch {
            errorMessage = "加入房间失败：\(error.localizedDescription)"
        }
    }

    private func enter(_ response: LTWRoomResponse, server: String? = nil) throws {
        guard response.ok, let state = response.state, let id = response.roomId, id == state.roomId,
              let token = response.token, !token.isEmpty else { throw ListenTogetherAPIError.invalidResponse }
        if let server {
            let normalized = ListenTogetherInviteParser.normalizeBaseUrl(server) ?? server
            let normalizedDefault = ListenTogetherInviteParser.normalizeBaseUrl(ListenTogetherServerPreset.defaultServerURL)
                ?? ListenTogetherServerPreset.defaultServerURL
            if normalized == normalizedDefault {
                serverPreset = .defaultServer
            } else {
                customServerURL = normalized
                serverPreset = .custom
            }
        }
        if let name = response.nickname, !name.isEmpty { nickname = name }
        else { nickname = LTWIdentity.nickname(nickname, host: state.controllerUserUuid == userUuid) }
        if let secret = response.memberSecret, !secret.isEmpty { secrets[effectiveBaseURL, id] = secret }
        activeRoomId = id
        activeToken = token
        activeJoinSecret = response.joinSecret
        wsUrl = response.wsUrl
        isHost = response.role?.lowercased() == "controller" || state.controllerUserUuid == userUuid
        accept(state, follow: !isHost)
        connect()
        if isHost {
            if player?.currentSong?.id != state.track?.toSong().id { publish("SET_TRACK") }
            else { onResolvedAudio() }
        }
    }

    func refreshRoomState(forceFollow: Bool = false) async {
        guard let room = activeRoomId, let token = activeToken else { return }
        do {
            let reply = try await client.getRoomState(baseUrl: effectiveBaseURL, roomId: room, bearerToken: token)
            guard token == activeToken, let state = reply.state else { return }
            let follow = isListener || forceFollow
            accept(state, expected: reply.expectedPositionMs, follow: follow, force: follow)
            if isHost && !forceFollow { publish("HEARTBEAT") }
        } catch {
            if token == activeToken { handleFailure(error) }
        }
    }

    func foreground() {
        guard isInRoom else { return }
        if !wsConnected { connect() }
        Task { await refreshRoomState() }
    }

    private func reset(clearSecret: Bool = true) {
        if clearSecret, let room = activeRoomId { secrets[effectiveBaseURL, room] = nil }
        reconnect?.cancel()
        linkLookup?.cancel()
        linkLookup = nil
        sender?.cancel()
        sender = nil
        outbox.removeAll()
        forwarded.removeAll()
        requestSequences.removeAll()
        lastLinks = []
        lastLinkRequest = nil
        client.disconnectWebSocket()
        delay = 1
        wsConnected = false
        activeRoomId = nil
        activeJoinSecret = nil
        activeToken = nil
        wsUrl = nil
        roomState = nil
        isHost = false
        statusMessage = nil
    }

    func leaveRoom() async {
        guard let room = activeRoomId, let token = activeToken else { return }
        let server = effectiveBaseURL
        let pause = roomState?.settings.autoPauseOnMemberChange == true
        reset()
        errorMessage = nil
        if pause { player?.pauseLocal() }
        _ = try? await client.leaveRoom(baseUrl: server, roomId: room, token: token)
    }

    private func handleFailure(_ error: Error) {
        if let api = error as? ListenTogetherAPIError, case .httpError(let code, _) = api,
           [401, 404, 410].contains(code) { reset(clearSecret: code != 401) }
        errorMessage = error.localizedDescription
    }

    private func connect() {
        guard let room = activeRoomId, let token = activeToken else { return }
        reconnect?.cancel()
        wsConnected = false
        client.connectWebSocket(baseUrl: effectiveBaseURL, roomId: room, token: token, wsUrl: wsUrl,
            onMessage: { [weak self] envelope in self?.receive(envelope) },
            onHeartbeat: { [weak self] in
                guard let self, self.isHost else { return }
                self.publish("HEARTBEAT")
            },
            onDisconnect: { [weak self] reason in self?.retry(reason) })
    }

    private func retry(_ reason: String) {
        guard isInRoom else { return }
        wsConnected = false
        errorMessage = "连接中断，正在重连（\(reason)）"
        let seconds = delay
        delay = min(8, delay * 2)
        reconnect?.cancel()
        reconnect = Task {
            do { try await Task.sleep(for: .seconds(seconds)) } catch { return }
            reconnect = nil
            connect()
            await refreshRoomState()
        }
    }

    private func receive(_ envelope: LTWSocketEnvelope) {
        guard isInRoom, envelope.roomId == nil || envelope.roomId == activeRoomId else { return }
        if !wsConnected {
            wsConnected = true
            delay = 1
            errorMessage = nil
        }
        switch envelope.type.lowercased() {
        case "room_closed":
            reset()
            errorMessage = "房间已关闭"
        case "error":
            errorMessage = ListenTogetherAPIError.friendly(envelope.message ?? "")
        case "pong", "np_pong": break
        case "member_control_requested": forward(envelope)
        case "link_requested":
            if isHost, shareAudioLinks, envelope.requestTrackStableKey == roomState?.track?.stableKey {
                provideLink()
            }
        case "room_suspended":
            if let state = envelope.state { accept(state, follow: true) }
            player?.pauseLocal()
            statusMessage = "房主暂时离线"
        default:
            // hello / welcome, state / room_state_updated, event, control_ack / control_result / ack
            let applied = envelope.result?.applied
            if let error = envelope.result?.error { errorMessage = ListenTogetherAPIError.friendly(error) }
            guard let state = envelope.state ?? applied?.state else { return }
            if envelope.type == "room_resumed" { statusMessage = "房主已恢复连接" }
            let cause = envelope.causedBy ?? applied?.causedBy
            let committed = (cause?.eventId).map { forwarded.contains($0) } ?? false
            let follow = LTWSync.shouldFollow(listener: isListener, cause: cause, userUuid: userUuid, committed: committed)
            let greeting = ["hello", "welcome", "room_resumed"].contains(envelope.type)
            accept(state, expected: envelope.expectedPositionMs ?? applied?.expectedPositionMs,
                   follow: follow, force: greeting && isListener)
        }
    }

    private func forward(_ message: LTWSocketEnvelope) {
        guard isHost, roomState?.settings.allowMemberControl == true,
              let request = message.causedBy?.type, request.hasPrefix("REQUEST_") else { return }
        let type = String(request.dropFirst(8))
        guard ["PLAY", "PAUSE", "SEEK", "SET_TRACK", "SET_QUEUE", "PLAYBACK_MODE"].contains(type) else { return }
        if ["PLAY", "PAUSE", "SEEK"].contains(type), let key = message.requestTrackStableKey,
           key != roomState?.track?.stableKey { return }
        if let user = message.causedBy?.userUuid, let number = message.requestSequence {
            if let previous = requestSequences[user], number <= previous { return }
            requestSequences[user] = number
        }
        if let id = message.causedBy?.eventId, !forwarded.insert(id).inserted { return }
        var event = LTWControlEvent(type: type, eventId: UUID().uuidString)
        event.positionMs = message.positionMs ?? message.expectedPositionMs
        event.currentIndex = message.currentIndex
        event.track = message.track?.sanitized(shareLinks: shareAudioLinks)
        event.queue = message.queue?.map { $0.sanitized(shareLinks: shareAudioLinks) }
        if var mutation = message.queueMutation {
            for index in mutation.operations.indices {
                let track = mutation.operations[index].track
                mutation.operations[index].track = track?.sanitized(shareLinks: shareAudioLinks)
            }
            event.queueMutation = mutation
        }
        event.shouldPlay = message.shouldPlay
        event.state = message.stateName
        event.repeatMode = message.repeatMode
        event.shuffleEnabled = message.shuffleEnabled
        event.requestTrackStableKey = message.requestTrackStableKey
        if let id = event.eventId { forwarded.insert(id) }
        enqueue(event)
    }

    func updateSettings() {
        guard isHost else { return }
        var event = LTWControlEvent(type: "UPDATE_SETTINGS", eventId: UUID().uuidString)
        event.roomSettings = settings
        enqueue(event)
        if shareAudioLinks { provideLink() }
        else { linkLookup?.cancel(); linkLookup = nil }
    }

    func permitLocalAction() -> Bool {
        if isApplyingRemoteState || canControlPlayback { return true }
        player?.showPlayerToast("房主未开启成员控制")
        return false
    }

    func onResolvedAudio() {
        guard isHost, shareAudioLinks, let player, let audio = player.currentResolvedAudio else { return }
        if audio.url.isFileURL {
            provideLink()
        } else if LTWMedia.candidates([audio.url] + audio.backupURLs) != roomState?.track?.links {
            publish("LINK_READY")
        }
    }

    // A downloaded/cached online song still needs a fresh HTTP URL for listeners.
    private func provideLink() {
        guard isHost, shareAudioLinks, let player, let song = player.currentSong,
              LTWTrack(song: song).channelId != "local" else { return }
        guard player.currentResolvedAudio?.url.isFileURL == true else {
            if player.currentResolvedAudio != nil { publish("LINK_READY") }
            return
        }
        guard linkLookup == nil else { return }
        let generation = player.loadGeneration
        linkLookup = Task {
            let urls = await player.roomStreamURLs(for: song)
            guard !Task.isCancelled else { return }
            linkLookup = nil
            guard generation == player.loadGeneration, isHost, shareAudioLinks else { return }
            publish("LINK_READY", linkOverride: urls)
        }
    }

    func publish(_ type: String, position: Double? = nil, linkOverride: [URL]? = nil) {
        guard isInRoom, let outgoing = LTWSync.outgoing(type, host: isHost, allowed: canControlPlayback,
                                                        applying: isApplyingRemoteState) else { return }
        var event = LTWControlEvent(type: outgoing, eventId: UUID().uuidString)
        if type == "SET_TRACK" {
            lastLinks = []
            linkLookup?.cancel()
            linkLookup = nil
        }
        guard var snapshot = snapshot() else {
            if type == "HEARTBEAT" {
                enqueue(event)
            } else if type == "SET_QUEUE", player?.queue.isEmpty == true {
                event.currentIndex = -1
                event.queue = []
                event.shouldPlay = false
                enqueue(event)
            } else if type == "SET_TRACK" {
                player?.showPlayerToast("本地歌曲无法共享")
                if isHost { enqueue(LTWControlEvent(type: "PAUSE", eventId: UUID().uuidString)) }
            }
            return
        }
        if let linkOverride, let song = player?.currentSong {
            let track = LTWTrack(song: song, streamURLs: linkOverride)
            snapshot.track = track
            snapshot.queue[snapshot.currentIndex] = track
        }
        event.positionMs = position.map(milliseconds) ?? snapshot.positionMs
        event.currentIndex = snapshot.currentIndex
        event.track = snapshot.track
        event.requestTrackStableKey = snapshot.track?.stableKey
        event.state = snapshot.isPlaying ? "playing" : "paused"
        event.shouldPlay = snapshot.isPlaying
        if ["SET_QUEUE", "SET_TRACK", "LINK_READY"].contains(type) {
            event.queue = snapshot.queue
        }
        if type == "LINK_READY", snapshot.track?.links.isEmpty != false { event.type = "LINK_UNAVAILABLE" }
        if ["PLAYBACK_MODE", "SET_TRACK", "SET_QUEUE"].contains(type) {
            event.repeatMode = snapshot.repeatMode
            event.shuffleEnabled = snapshot.shuffleEnabled
        }
        enqueue(event)
    }

    // Serialize HTTP commits. A fast seek must never overtake the track it belongs to.
    private func enqueue(_ command: LTWControlEvent) {
        guard let room = activeRoomId, let token = activeToken else { return }
        sequence += 1
        var event = command
        event.clientInstanceId = instance
        event.clientTimeMs = nowMs
        event.clientSequence = sequence
        if ["SET_QUEUE", "REQUEST_SET_QUEUE", "SEEK", "REQUEST_SEEK"].contains(event.type),
           outbox.count > 1, outbox.last?.type == event.type { outbox.removeLast() }
        outbox.append(event)
        guard sender == nil else { return }
        sender = Task {
            while let next = outbox.first, token == activeToken, !Task.isCancelled {
                do {
                    let reply = try await client.sendControlEvent(baseUrl: effectiveBaseURL, roomId: room,
                                                                  token: token, event: next)
                    guard token == activeToken, !Task.isCancelled else { return }
                    if let applied = reply.applied, let state = applied.state {
                        let forwardedControl = next.eventId.map { forwarded.contains($0) } ?? false
                        accept(state, expected: applied.expectedPositionMs, follow: forwardedControl || !isHost,
                               force: forwardedControl)
                    }
                } catch {
                    guard token == activeToken, !Task.isCancelled else { return }
                    handleFailure(error)
                    if isListener { await refreshRoomState() }
                }
                guard token == activeToken, !Task.isCancelled else { return }
                outbox.removeFirst()
            }
            if token == activeToken { sender = nil }
        }
    }

    private func accept(_ state: LTWRoomState, expected: Int64? = nil, follow: Bool, force: Bool = false) {
        guard state.roomId == activeRoomId, state.version >= (roomState?.version ?? -1) else { return }
        if state.roomStatus == "closed" { reset(); errorMessage = "房间已关闭"; return }
        guard force || state.version != roomState?.version else { return }
        roomState = state
        guard follow, let player else { return }
        isApplyingRemoteState = true
        defer { isApplyingRemoteState = false }
        let queue = state.queue
        guard queue.indices.contains(state.currentIndex) else {
            if queue.isEmpty {
                lastLinks = []
                lastLinkRequest = nil
                player.clearRoomQueue()
            }
            return
        }
        let queued = queue[state.currentIndex]
        let track = state.track ?? queued
        let candidates = track.links.isEmpty && track.stableKey == queued.stableKey ? queued.links : track.links
        let links = isListener && state.settings.shareAudioLinks ? candidates : []
        let song = track.toSong()
        let changed = player.currentSong?.id != song.id
        if changed { lastLinkRequest = nil }
        let restart = LTWSync.needsReload(changed: changed, newLinks: !links.isEmpty && links != lastLinks,
                                          resolved: player.currentResolvedAudio != nil)
        lastLinks = links
        let playback = state.playback
        let target = Double(expected ?? playback.expectedPositionMs(nowMs: nowMs)) / 1000
        let mode: PlayMode = playback.shuffleEnabled == true ? .shuffle : (playback.repeatMode == 1 ? .repeatOne : .sequence)
        var songs = queue.map { $0.toSong() }
        songs[state.currentIndex] = song
        player.applyRoom(queue: songs, index: state.currentIndex, mode: mode, links: links,
                         restart: restart, target: target, playing: playback.state == "playing" && state.roomStatus == "active")
        if isListener, state.settings.shareAudioLinks, links.isEmpty, lastLinkRequest != track.stableKey {
            lastLinkRequest = track.stableKey
            var event = LTWControlEvent(type: "REQUEST_LINK", eventId: UUID().uuidString)
            event.requestTrackStableKey = track.stableKey
            event.currentIndex = state.currentIndex
            enqueue(event)
        }
        if !links.isEmpty { lastLinkRequest = nil }
    }
}
