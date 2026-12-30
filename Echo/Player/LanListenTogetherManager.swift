import Foundation
import Combine
import SwiftUI
import UIKit
import AVFoundation

/// 局域网音量调节的排队与防抖顺序状态（防止房间音量与成员音量跨通道乱序覆盖）
struct LanVolumeOrderState: Equatable {
    private(set) var queuedRoomVolume: Float?
    private(set) var queuedMemberVolumes: [String: Float] = [:]
    private var sequence = 0
    private var roomIntentSequence = 0
    private var memberIntentSequences: [String: Int] = [:]

    mutating func noteRoomIntent() {
        sequence += 1
        roomIntentSequence = sequence
    }

    mutating func noteMemberIntent(_ id: String) {
        sequence += 1
        memberIntentSequences[id] = sequence
    }

    mutating func queueRoom(_ v: Float) {
        queuedRoomVolume = v
    }

    mutating func queueMember(_ id: String, _ v: Float) {
        queuedMemberVolumes[id] = v
    }

    mutating func takeQueuedRoom() -> Float? {
        defer { queuedRoomVolume = nil }
        return queuedRoomVolume
    }

    mutating func takeQueuedMember(_ id: String) -> Float? {
        queuedMemberVolumes.removeValue(forKey: id)
    }

    mutating func cancelQueuedMembersForRoomChange() -> [String] {
        let ids = Array(queuedMemberVolumes.keys)
        queuedMemberVolumes.removeAll()
        return ids
    }

    mutating func flushQueuedRoomForMemberChange() -> Float? {
        takeQueuedRoom()
    }

    func debouncedRoomApplies(value: Float, pending: Float?) -> Bool {
        roomIntentSequence > 0 && roomIntentSequence >= (memberIntentSequences.values.max() ?? 0) && pending == value
    }

    func debouncedMemberApplies(id: String, value: Float, pending: Float?) -> Bool {
        guard let s = memberIntentSequences[id] else { return false }
        return s > roomIntentSequence && pending == value
    }

    mutating func reset() {
        self = Self()
    }
}

/// 页面入口（@MainActor，详见 docs/lan-api.md）。观察 shared 的 phase / room / nearby / error，
/// 页签出现与消失配对 startScanning / stopScanning。createRoom、join、leave、destroyRoom 管理会话。
/// togglePlayPause、sync、setVolume、setPermissions、nudge 和 editQueue 均经房主仲裁。
@MainActor
final class LanListenTogetherManager: ObservableObject {
    static let shared = LanListenTogetherManager()
    enum Phase: String { case idle, connecting, syncing, connected, reconnecting }
    @Published private(set) var phase = Phase.idle
    @Published private(set) var scanning = false
    @Published private(set) var nearby: [LanDiscoveredRoom] = []
    @Published var deviceName = UserDefaults.standard.string(forKey: "echo.lan.name") ?? UIDevice.current.model {
        didSet { UserDefaults.standard.set(deviceName, forKey: "echo.lan.name") }
    }
    @Published private(set) var hosting = false
    @Published private(set) var address: LanAddress?
    @Published private(set) var room: LanRoom?
    @Published private(set) var selfID: String?
    @Published private(set) var presentation: LanSharedPresentation?
    @Published private(set) var coverURL: URL?
    @Published private(set) var rttMs = 0.0
    @Published private(set) var nudgeMs = LanSessionPolicy.clampedNudge(UserDefaults.standard.integer(forKey: "echo.lan.nudge"))
    @Published private(set) var receivedBytes: Int64 = 0
    @Published private(set) var totalBytes: Int64 = 0
    @Published private(set) var sentBytes: Int64 = 0
    @Published private(set) var error: LanError?
    @Published private(set) var lastQueueResult: LanQueueEditResult?
    @Published private(set) var lastInPlaylist: Bool?
    @Published private(set) var pendingPlayback: Bool?
    @Published private(set) var backgrounded = false
    /// 只读观测 iOS 系统输出音量（AVAudioSession.outputVolume），仅用于展示与低音量提示，不改变协议语义。
    @Published private(set) var systemVolume: Float = min(1, max(0, AVAudioSession.sharedInstance().outputVolume))
    /// 乐观待确认音量（防滑杆松手瞬间弹回，超时约 1.5s 自动回滚）。
    @Published private(set) var pendingRoomVolume: Float?
    @Published private(set) var pendingMemberVolumes: [String: Float] = [:]
    /// 本地 CoreMedia host clock (`LanClock.now` 毫秒域) 下的同步起播时刻，已由 `LanSchedule.play` 结合 `ntp.offset` 换算。
    @Published private(set) var scheduledStartAtHostMs: Double?
    var active: Bool { phase != .idle }
    var synced: Bool { phase == .connected }
    var preparing: Bool { room?.playback.preparing == true || [.loading, .arming].contains(barrier.stage) }
    var awaitingScheduledStart: Bool {
        guard active, !preparing, let startAt = scheduledStartAtHostMs else { return false }
        return startAt > now
    }
    var isSystemVolumeLow: Bool { systemVolume < 0.15 }
    var playing: Bool { pendingPlayback ?? (room?.playback.playing == true || room?.playback.playAfterPreparation == true) }
    var readyCount: Int { room?.members.filter(\.ready).count ?? 0 }
    var outputReadyCount: Int { room?.members.filter(\.outputReady).count ?? 0 }
    var canPlayPause: Bool { synced && (hosting || room?.permissions.playPause == true) }
    var canSeek: Bool { synced && (hosting || room?.permissions.seek == true) }
    var canSetVolume: Bool { synced && (hosting || room?.permissions.volume == true) }
    var backgroundWarning: String? {
        guard active && !playing else { return nil }
        return hosting ? "房主暂停后切到后台可能中断整个房间，请保持前台。" : "暂停后长时间切到后台可能断开，回到前台将重新同步。"
    }
    var errorMessage: String? { error?.errorDescription }
    func canSetVolume(for member: LanMember) -> Bool {
        synced && LanSessionPolicy.mayAdjust(member, selfID: selfID, host: hosting, permissions: room?.permissions ?? LanPermissions())
    }
    func effectiveRoomVolume() -> Float {
        min(1, max(0, pendingRoomVolume ?? room?.volume ?? 1))
    }
    func effectiveVolume(for member: LanMember) -> Float {
        min(1, max(0, pendingMemberVolumes[member.id] ?? pendingRoomVolume ?? member.volume))
    }

    private(set) var applying = false
    private weak var player: AudioPlayerManager?
    private let discovery = LanDiscovery()
    private var epoch = UUID()
    private var engine: LanRoomEngine?
    private var server: LanWebSocketServer?
    private var client: LanWebSocketClient?
    private var media: LanMediaServer?
    private var proxy: LanMediaServer?
    private var endpoint: LanMediaEndpoint?
    private var expectedRoom: String?
    private var sessionName = ""
    private var songs = [String: Song]()
    private var original: ([Song], Int?, Double, PlayMode)?
    private var barrier = LanPlaybackBarrier()
    private var ntp = LanNtpEstimator()
    private var probes = [Int: Double]()
    private var attempts = 0
    private var lastResponse = 0.0
    private var progressAt = 0.0
    private var currentResource: LanStreamResource?
    private var shownFile: String?
    private var artwork: LanFileResource?
    private var playbackTask: Task<Void, Never>?
    private var publication: Task<Void, Never>?
    private var metadata: Task<Void, Never>?
    private var heartbeat: Task<Void, Never>?
    private var reconnect: Task<Void, Never>?
    private var adjustment: Task<Void, Never>?
    private var channels = [String: LanQueueChannel]()
    private var waiting = [LanMessage]()
    private var startup: Task<Void, Never>?
    private var subscriptions = Set<AnyCancellable>()
    private var systemVolumeObservation: NSKeyValueObservation?
    private var roomVolumeThrottleTask: Task<Void, Never>?
    private var roomVolumeRollbackTask: Task<Void, Never>?
    private var lastRoomVolumeSentAt = 0.0
    private var memberVolumeThrottleTasks = [String: Task<Void, Never>]()
    private var memberVolumeRollbackTasks = [String: Task<Void, Never>]()
    private var lastMemberVolumeSentAt = [String: Double]()
    private var volumeOrder = LanVolumeOrderState()
    private static let volumeThrottleMs = 100.0
    private static let volumeRollbackNs: UInt64 = 1_500_000_000
    private var now: Double { LanClock.now }
    private var latency: Double { AVAudioSession.sharedInstance().outputLatency * 1000 }
    private let permissionsKey = "echo.lan.permissions"

    private init() {
        discovery.changed = { [weak self] in self?.nearby = $0 }
        discovery.failed = { [weak self] in self?.scanning = false; self?.error = .discovery }
    }

    deinit {
        systemVolumeObservation?.invalidate()
        roomVolumeThrottleTask?.cancel()
        roomVolumeRollbackTask?.cancel()
        memberVolumeThrottleTasks.values.forEach { $0.cancel() }
        memberVolumeRollbackTasks.values.forEach { $0.cancel() }
    }

    func attachPlayer(_ player: AudioPlayerManager) {
        self.player = player
        subscriptions.removeAll()
        player.$lyrics.map { _ in () }.merge(with: player.$lyricOffsetSteps.map { _ in () })
            .debounce(for: .milliseconds(250), scheduler: DispatchQueue.main)
            .sink { [weak self] in self?.publishPresentation() }.store(in: &subscriptions)
    }

    func startScanning() {
        if error == .discovery { error = nil }
        scanning = true
        discovery.start()
    }
    func stopScanning() { discovery.stop(); scanning = false }
    func clearError() { error = nil }

    private func begin(host: Bool) -> Bool {
        guard !active, let player else { error = .busy; return false }
        let admission = ListenTogetherCoordinator.shared.admission(.lan)
        guard admission == .allowed else { error = .conflict(admission); return false }
        sessionName = deviceName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard LanSessionPolicy.validName(sessionName) else { error = .name; return false }
        let wasPlaying = player.wantsLocalPlayback
        original = (player.queue, player.currentIndex, player.livePlaybackTime(), player.playMode)
        pendingPlayback = host ? wasPlaying : nil
        phase = .connecting
        hosting = host
        error = nil
        startObservingSystemVolume()
        player.beginLAN()
        let ticket = epoch
        startup = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 8_000_000_000)
            guard let self, ticket == self.epoch, !Task.isCancelled, self.phase == .connecting else { return }
            self.finish(.network)
        }
        let loop = LanMediaServer(loopback: true)
        proxy = loop
        loop.failed = { [weak self] in if self?.epoch == ticket { self?.finish(.network) } }
        loop.transferred = { [weak self] id, bytes in if self?.epoch == ticket { self?.progress(id, bytes) } }
        return true
    }

    func createRoom() {
        guard let player, let index = player.currentIndex, player.queue.indices.contains(index) else { error = .source; return }
        let tracks = player.queue.map(LTWTrack.lan)
        guard tracks.count <= 2000 else { error = .queueLimit; return }
        guard tracks.allSatisfy(\.lanValid) else { error = .source; return }
        guard begin(host: true), let original else { return }
        remember(original.0)
        let ticket = epoch
        let id = UUID().uuidString.lowercased()
        let owner = UUID().uuidString.lowercased()
        selfID = owner
        expectedRoom = id
        let permissions = UserDefaults.standard.data(forKey: permissionsKey).flatMap {
            try? JSONDecoder().decode(LanPermissions.self, from: $0)
        } ?? LanPermissions()
        engine = LanRoomEngine(id: id, name: sessionName, owner: owner, permissions: permissions, clock: { LanClock.now }) {
            [weak self] peer, message in
            guard let self, self.epoch == ticket else { return }
            if peer == owner { self.receive(message, at: self.now) }
            else if message.type == "LAN_QUEUE_STATE" { self.channels[peer]?.enqueue(message) }
            else { self.server?.send(peer, message) }
        }
        let files = LanMediaServer(loopback: false)
        media = files
        files.failed = { [weak self] in if self?.epoch == ticket { self?.finish(.network) } }
        files.transferred = { [weak self] _, bytes in if self?.epoch == ticket { self?.sentBytes += bytes } }
        files.invalidated = { [weak self] mediaID in
            if self?.epoch == ticket { self?.send(LanMessage(type: "LAN_RENEW_STREAM", mediaId: mediaID)) }
        }
        files.ready = { [weak self] port in
            guard let self, self.epoch == ticket, let local = LanAddress("127.0.0.1:\(port)"),
                  let token = self.media?.grant(owner) else { return }
            self.endpoint = LanMediaEndpoint(address: local, port: port, token: token)
            do { try self.startHost(id, tracks: tracks, index: index, mode: original.3, at: original.2) }
            catch { self.finish(.network) }
        }
        proxy?.ready = { [weak self] _ in
            guard let self, self.epoch == ticket else { return }
            do { try self.media?.start() } catch { self.finish(.network) }
        }
        do { try proxy?.start() } catch { finish(.network) }
    }

    private func startHost(_ id: String, tracks: [LTWTrack], index: Int, mode: PlayMode, at: Double) throws {
        let ticket = epoch
        let transport = try LanWebSocketServer(roomID: id, name: sessionName)
        server = transport
        transport.join = { [weak self] peer, name, volume in
            guard let self, self.epoch == ticket, self.synced, let files = self.media else { return false }
            self.channel(peer)
            let ok = self.engine?.join(peer, name: name, volume: volume, port: files.port, token: files.grant(peer)) == true
            if !ok { self.remove(peer) }
            return ok
        }
        transport.request = { [weak self] peer, message in
            guard let self, self.epoch == ticket else { return }
            self.route(peer, message, at: self.now)
        }
        transport.leave = { [weak self] peer in if self?.epoch == ticket { self?.remove(peer) } }
        transport.failed = { [weak self] in if self?.epoch == ticket { self?.finish(.network) } }
        transport.ready = { [weak self] port in
            Task { @MainActor in
                let interfaces = await DlnaNetwork.interfaces()
                guard let self, self.epoch == ticket, !self.synced else { return }
                guard let ip = interfaces.first?.address, let address = LanAddress("\(ip):\(port)") else { self.finish(.network); return }
                self.address = address
                self.phase = .connected
                self.room = self.engine?.room
                self.startup?.cancel()
                do {
                    try self.engine?.start(tracks: tracks, index: index, repeatMode: mode == .repeatOne ? 1 : 2,
                                           shuffle: mode == .shuffle, at: at, playing: self.pendingPlayback == true)
                    self.hostTimer()
                } catch { self.finish(.queueLimit) }
            }
        }
        transport.start()
    }

    private func hostTimer() {
        heartbeat = Task { [weak self] in
            var count = 0
            while !Task.isCancelled {
                do { try await Task.sleep(nanoseconds: 500_000_000) } catch { return }
                self?.engine?.tick()
                count += 1
                if count % 5 == 0 {
                    self?.server?.tick()
                    self?.engine?.heartbeat()
                    self?.channels.values.forEach { $0.expire() }
                }
            }
        }
    }

    private func remove(_ id: String) {
        media?.revoke(id)
        channels.removeValue(forKey: id)?.stop()
        engine?.leave(id)
    }

    func join(_ room: LanDiscoveredRoom) { join(address: room.address.authority, roomID: room.id) }

    func join(address raw: String, roomID: String? = nil) {
        guard let target = LanAddress(raw), target.socket != nil else { error = .address; return }
        guard begin(host: false) else { return }
        address = target
        expectedRoom = roomID
        let ticket = epoch
        proxy?.ready = { [weak self] _ in
            guard self?.epoch == ticket else { return }
            self?.startup?.cancel()
            self?.connect()
        }
        do { try proxy?.start() } catch { finish(.network) }
    }

    private func connect() {
        guard active, !hosting, let url = address?.socket else { return }
        let ws = LanWebSocketClient()
        client = ws
        channel("server")
        ws.received = { [weak self, weak ws] message, now in
            guard let self, let ws, ws === self.client else { return }
            self.lastResponse = now
            self.route("server", message, at: now)
        }
        ws.ended = { [weak self, weak ws] code in
            guard let self, let ws, ws === self.client else { return }
            self.lost(code)
        }
        ws.connect(url, hello: LanMessage(type: "HELLO", protocolVersion: 9, roomId: expectedRoom,
                                          name: sessionName, volume: room?.members.first { $0.id == selfID }?.volume ?? 1))
    }

    private func lost(_ code: Int) {
        guard active, !hosting else { return }
        guard let seconds = LanSessionPolicy.retryDelay(closeCode: code, attempt: attempts, jitter: .random(in: 0...1))
        else { finish(.destroyed); return }
        cancelConnection()
        phase = .reconnecting
        error = .network
        attempts = min(32, attempts + 1)
        reconnect = Task { [weak self] in
            do { try await Task.sleep(nanoseconds: UInt64(seconds * 1e9)) } catch { return }
            self?.connect()
        }
    }

    private func welcome(_ m: LanMessage) {
        guard m.protocolVersion == 9, let value = m.room, let id = m.clientId,
              expectedRoom == nil || expectedRoom == value.id else { finish(.version); return }
        guard let address, let port = m.mediaPort, (1...65535).contains(port), let token = m.mediaToken,
              !token.isEmpty, token.utf8.allSatisfy({ (33...126).contains($0) }) else { finish(.network); return }
        endpoint = LanMediaEndpoint(address: address, port: port, token: token)
        expectedRoom = value.id
        selfID = id
        attempts = 0
        phase = .syncing
        error = nil
        room = value
        update(value)
        heartbeat = Task { [weak self] in
            var group = 0
            var live = LanPeerLiveness(silence: 15_000)
            while !Task.isCancelled {
                guard let self else { return }
                if live.check(now: self.now, last: self.lastResponse) == .expired { self.lost(0); return }
                for index in 0...1 {
                    let sent = self.now
                    self.probes[group * 2 + index] = sent
                    self.probes[(group - 64) * 2 + index] = nil
                    self.send(LanMessage(type: "NTP_REQUEST", t0: sent, probeGroupId: group, probeGroupIndex: index,
                                         clientRTT: self.rttMs, clientCompensationMs: max(0, self.latency + Double(self.nudgeMs)),
                                         clientNudgeMs: Double(self.nudgeMs)))
                    do { try await Task.sleep(nanoseconds: index == 1 && self.synced ? 2_475_000_000 : 25_000_000) }
                    catch { return }
                }
                group += 1
                self.channels["server"]?.expire()
            }
        }
    }

    private func timeResponse(_ m: LanMessage, _ received: Double) {
        guard let group = m.probeGroupId, (0...Int(Int32.max)).contains(group), let index = m.probeGroupIndex,
              (0...1).contains(index), let sent = probes.removeValue(forKey: group * 2 + index), sent == m.t0,
              ntp.response(m, received: received) else { return }
        rttMs = ntp.rtt
        if ntp.synced && !synced {
            phase = .connected
            send(LanMessage(type: "SYNC"))
        }
    }

    func background() { backgrounded = true }
    func foreground() {
        let wasBackgrounded = backgrounded
        backgrounded = false
        guard active, wasBackgrounded else { return }
        systemVolume = min(1, max(0, AVAudioSession.sharedInstance().outputVolume))
        if hosting { server?.tick(); engine?.tick(); engine?.heartbeat() }
        else if phase == .reconnecting || (synced && now - lastResponse > 15_000) {
            cancelConnection()
            phase = .reconnecting
            connect()
        } else if synced { sync() }
    }

    func destroyRoom() { if hosting { leave() } }
    func leave() { finish(nil) }

    private func startObservingSystemVolume() {
        systemVolumeObservation?.invalidate()
        let session = AVAudioSession.sharedInstance()
        systemVolume = min(1, max(0, session.outputVolume))
        systemVolumeObservation = session.observe(\.outputVolume, options: [.initial, .new]) { [weak self] session, change in
            let clamped = min(1, max(0, change.newValue ?? session.outputVolume))
            Task { @MainActor [weak self] in
                self?.systemVolume = clamped
            }
        }
    }

    private func stopObservingSystemVolume() {
        systemVolumeObservation?.invalidate()
        systemVolumeObservation = nil
    }

    private func clearVolumePendingState() {
        roomVolumeThrottleTask?.cancel()
        roomVolumeThrottleTask = nil
        roomVolumeRollbackTask?.cancel()
        roomVolumeRollbackTask = nil
        lastRoomVolumeSentAt = 0
        pendingRoomVolume = nil
        memberVolumeThrottleTasks.values.forEach { $0.cancel() }
        memberVolumeThrottleTasks.removeAll()
        memberVolumeRollbackTasks.values.forEach { $0.cancel() }
        memberVolumeRollbackTasks.removeAll()
        lastMemberVolumeSentAt.removeAll()
        pendingMemberVolumes.removeAll()
        volumeOrder.reset()
    }

    private func applyCurrentSelfGain() {
        guard let selfID, let member = room?.members.first(where: { $0.id == selfID }) else { return }
        let gain = pendingMemberVolumes[selfID] ?? pendingRoomVolume ?? member.volume
        player?.setLANGain(gain)
    }

    private func cancelConnection() {
        client?.close()
        client = nil
        heartbeat?.cancel()
        reconnect?.cancel()
        publication?.cancel()
        metadata?.cancel()
        playbackTask?.cancel()
        adjustment?.cancel()
        clearVolumePendingState()
        scheduledStartAtHostMs = nil
        channels.values.forEach { $0.stop() }
        channels.removeAll()
        waiting.removeAll()
        probes.removeAll()
        ntp = LanNtpEstimator()
        barrier = LanPlaybackBarrier()
        pendingPlayback = nil
        endpoint = nil
        shownFile = nil
        currentResource = nil
        player?.holdLAN()
        proxy?.resetProxy()
    }

    private func finish(_ reason: LanError?) {
        guard active else { return }
        epoch = UUID()
        startup?.cancel()
        stopObservingSystemVolume()
        cancelConnection()
        server?.stop()
        server = nil
        media?.stop()
        media = nil
        proxy?.stop()
        proxy = nil
        engine = nil
        if let original {
            applying = true
            player?.endLAN(restore: hosting ? nil : original)
            applying = false
        }
        original = nil
        songs.removeAll()
        clearPresentation()
        phase = .idle
        hosting = false
        room = nil
        selfID = nil
        address = nil
        expectedRoom = nil
        lastQueueResult = nil
        lastInPlaylist = nil
        rttMs = 0
        attempts = 0
        receivedBytes = 0
        totalBytes = 0
        sentBytes = 0
        error = reason
    }

    // MARK: Ordered transport
    private func send(_ m: LanMessage) {
        if let engine { engine.request(engine.owner, m) }
        else if m.type == "LAN_QUEUE_EDIT" { channels["server"]?.enqueue(m) }
        else { client?.send(m) }
    }

    private func channel(_ id: String) {
        channels[id]?.stop()
        let pipe = LanQueueChannel()
        channels[id] = pipe
        pipe.write = { [weak self] m in
            if id == "server" { self?.client?.send(m) } else { self?.server?.send(id, m) }
        }
        pipe.failure = { [weak self] code in
            guard let self else { return }
            if code == "NETWORK" {
                if id == "server" { self.lost(0) } else { self.server?.disconnect(id) }
            } else if id == "server" { self.error = .remote(code) }
            else { self.server?.send(id, LanMessage(type: "LAN_ERROR", code: code)) }
        }
    }

    private func route(_ id: String, _ m: LanMessage, at time: Double) {
        guard let pipe = channels[id], let message = pipe.receive(m, at: time, hosting: hosting) else { return }
        if let engine { engine.request(id, message) }
        else { receive(message, at: time) }
    }

    private func receive(_ m: LanMessage, at time: Double) {
        if !hosting && phase != .syncing && !synced {
            if m.type == "WELCOME" { welcome(m) }
            else if m.code == "VERSION" { finish(.version) }
            return
        }
        switch m.admission(room?.queue) {
        case .wait:
            if waiting.count < 16 { waiting.append(m) } else { error = .network }
            return
        case .stale: return
        case .apply: break
        }
        switch m.type {
        case "LIVENESS_PING": send(LanMessage(type: "LIVENESS_PONG"))
        case "NTP_RESPONSE": timeResponse(m, time)
        case "ROOM_EVENT":
            guard let event = m.event else { return }
            if let room = event.room { update(room) }
            if event.type == "LOAD_AUDIO_SOURCE" {
                load(LanMessage(type: event.type, streamResource: event.streamResource, revision: event.revision,
                                track: event.track, trackTimeSeconds: event.trackTimeSeconds,
                                loadGeneration: event.loadGeneration, presentationResource: m.presentationResource))
            }
        case "LAN_HOLD":
            guard barrier.hold(m) else { return }
            publication?.cancel()
            playbackTask?.cancel()
            scheduledStartAtHostMs = nil
            player?.holdLAN(position: m.trackTimeSeconds)
            waiting.removeAll { ($0.revision ?? $0.event?.revision ?? .max) < barrier.revision }
        case "LAN_PAUSED_STATE": load(m)
        case "LAN_ARM_PLAYBACK": arm(m)
        case "SCHEDULED_ACTION": schedule(m)
        case "LAN_PRESENTATION":
            if m.mediaId == barrier.mediaId && m.track?.stableKey == barrier.key { resolvePresentation(m.presentationResource) }
        case "LAN_TRACK_BOUNDARY":
            if m.revision == barrier.revision && m.audioSource == barrier.key { lastInPlaylist = m.lastInPlaylist }
        case "LAN_HOST_PLAY": if hosting { publishSource(m) }
        case "LAN_QUEUE_STATE":
            guard var value = m.queueState, value.revision >= (room?.queue?.revision ?? -1),
                  value.entries.allSatisfy({ $0.track.lanValid }) else { error = .source; return }
            value.entries = value.entries.map { LanQueueEntry(id: $0.id, track: $0.track.lanClean) }
            room?.queue = value
            applyQueue(value)
            let pending = waiting
            waiting.removeAll()
            pending.forEach { receive($0, at: time) }
        case "LAN_QUEUE_EDIT_RESULT":
            lastQueueResult = m.queueEditResult
            if let code = lastQueueResult?.code { error = .remote(code) }
        case "LAN_ERROR":
            pendingPlayback = nil
            error = .remote(m.code ?? "NETWORK")
        default: break
        }
    }

    private func update(_ snapshot: LanRoom) {
        guard snapshot.id == expectedRoom else { return }
        guard snapshot.members.count <= 16, Set(snapshot.members.map(\.id)).count == snapshot.members.count else {
            error = .remote("INVALID")
            return
        }
        var next = snapshot
        next.queue = room?.queue
        next.playback.track = snapshot.playback.track?.lanClean
        room = next
        let plan = next.playback
        if let pendingPlayback, pendingPlayback == (plan.playing || plan.playAfterPreparation) {
            self.pendingPlayback = nil
        }
        if let pending = pendingRoomVolume, abs(next.volume - pending) <= 0.005 {
            pendingRoomVolume = nil
            roomVolumeRollbackTask?.cancel()
            roomVolumeRollbackTask = nil
        }
        for (id, pending) in pendingMemberVolumes {
            if let member = next.members.first(where: { $0.id == id }) {
                if abs(member.volume - pending) <= 0.005 {
                    pendingMemberVolumes.removeValue(forKey: id)
                    memberVolumeRollbackTasks.removeValue(forKey: id)?.cancel()
                }
            } else {
                pendingMemberVolumes.removeValue(forKey: id)
                memberVolumeRollbackTasks.removeValue(forKey: id)?.cancel()
            }
        }
        applyCurrentSelfGain()
    }

    private func remember(_ values: [Song]) {
        for song in values { songs[LTWTrack.lan(song).stableKey] = song }
    }

    private func song(_ track: LTWTrack) -> Song {
        if hosting, let value = songs[track.stableKey] { return value }
        let value = track.lanClean.toSong()
        var raw = value.raw
        if !hosting { raw["lanTemporary"] = "true" }
        return Song(platform: value.platform, platformId: value.platformId, title: value.title,
                    artist: value.artist, album: value.album, coverURL: nil, duration: value.duration, raw: raw)
    }

    private func applyQueue(_ queue: LanQueueState) {
        let index = queue.entries.firstIndex { $0.id == queue.currentId }
        let mode: PlayMode = queue.shuffleEnabled ? .shuffle : queue.repeatMode == 1 ? .repeatOne : .sequence
        applying = true
        defer { applying = false }
        let values = queue.entries.map { song($0.track) }
        player?.setLANQueue(values, index: index, mode: mode, persist: hosting)
        if values.isEmpty { clearPresentation() }
        else if !hosting, let presentation, barrier.key == queue.entries.first(where: { $0.id == queue.currentId })?.track.stableKey {
            player?.applyLANPresentation(presentation, cover: coverURL)
        }
    }

    // MARK: Room controls
    func togglePlayPause() { control(.toggle) }
    func play() { control(.play) }
    func pause() { control(.pause) }
    func seek(to seconds: Double) { control(.seek(seconds)) }
    func next() { control(.next) }
    func previous() { control(.previous) }
    func sync() {
        guard synced else { return }
        pendingPlayback = nil
        error = nil
        send(LanMessage(type: "SYNC"))
    }

    func setPermissions(_ permissions: LanPermissions) {
        guard hosting && synced else { deny(); return }
        UserDefaults.standard.set(try? JSONEncoder().encode(permissions), forKey: permissionsKey)
        send(LanMessage(type: "LAN_PERMISSIONS", permissions: permissions))
    }

    func previewLocalVolume(_ value: Float) {
        guard value.isFinite else { return }
        player?.setLANGain(min(1, max(0, value)))
    }

    func setVolume(_ value: Float, member: String? = nil) {
        adjustVolume(value, member: member, commit: true)
    }

    /// 拖动/步进调节音量：本机实时预览 `setLANGain` + 100ms 节流下发 + 乐观 pending（约 1.5s 超时回滚）。
    func adjustVolume(_ value: Float, member: String? = nil, commit: Bool = false, debounced: Bool = false) {
        guard value.isFinite else { return }
        let volume = min(1, max(0, value))
        if debounced {
            let applies: Bool
            if let member {
                applies = volumeOrder.debouncedMemberApplies(id: member, value: volume, pending: pendingMemberVolumes[member])
            } else {
                applies = volumeOrder.debouncedRoomApplies(value: volume, pending: pendingRoomVolume)
            }
            guard applies else { return }
        }
        if let member {
            guard let target = room?.members.first(where: { $0.id == member }), canSetVolume(for: target) else {
                if commit { deny() }
                return
            }
            if !debounced {
                volumeOrder.noteMemberIntent(member)
            }
            if member == selfID { previewLocalVolume(volume) }
            pendingMemberVolumes[member] = volume
            memberVolumeRollbackTasks[member]?.cancel()
            memberVolumeRollbackTasks[member] = Task { [weak self] in
                do { try await Task.sleep(nanoseconds: Self.volumeRollbackNs) } catch { return }
                guard let self, !Task.isCancelled, self.pendingMemberVolumes[member] == volume else { return }
                self.pendingMemberVolumes.removeValue(forKey: member)
                self.memberVolumeRollbackTasks.removeValue(forKey: member)
                if member == self.selfID { self.applyCurrentSelfGain() }
            }
            // 先冲刷排队中的房间音量，避免旧的房间音量节流任务晚于本次成员音量发送而覆盖成员设置
            if let queued = volumeOrder.flushQueuedRoomForMemberChange(), canSetVolume {
                roomVolumeThrottleTask?.cancel()
                roomVolumeThrottleTask = nil
                lastRoomVolumeSentAt = now
                send(LanMessage(type: "SET_GLOBAL_VOLUME", volume: queued))
            }
            dispatchMemberVolume(volume, member: member, commit: commit)
        } else {
            guard canSetVolume else {
                if commit { deny() }
                return
            }
            if !debounced {
                volumeOrder.noteRoomIntent()
            }
            for id in volumeOrder.cancelQueuedMembersForRoomChange() {
                memberVolumeThrottleTasks.removeValue(forKey: id)?.cancel()
            }
            previewLocalVolume(volume)
            pendingRoomVolume = volume
            memberVolumeRollbackTasks.values.forEach { $0.cancel() }
            memberVolumeRollbackTasks.removeAll()
            pendingMemberVolumes.removeAll()
            roomVolumeRollbackTask?.cancel()
            roomVolumeRollbackTask = Task { [weak self] in
                do { try await Task.sleep(nanoseconds: Self.volumeRollbackNs) } catch { return }
                guard let self, !Task.isCancelled, self.pendingRoomVolume == volume else { return }
                self.pendingRoomVolume = nil
                self.roomVolumeRollbackTask = nil
                self.applyCurrentSelfGain()
            }
            dispatchRoomVolume(volume, commit: commit)
        }
    }

    private func dispatchRoomVolume(_ volume: Float, commit: Bool) {
        if commit {
            roomVolumeThrottleTask?.cancel()
            roomVolumeThrottleTask = nil
            _ = volumeOrder.takeQueuedRoom()
            lastRoomVolumeSentAt = now
            send(LanMessage(type: "SET_GLOBAL_VOLUME", volume: volume))
            return
        }
        let elapsed = now - lastRoomVolumeSentAt
        if elapsed >= Self.volumeThrottleMs {
            roomVolumeThrottleTask?.cancel()
            roomVolumeThrottleTask = nil
            _ = volumeOrder.takeQueuedRoom()
            lastRoomVolumeSentAt = now
            send(LanMessage(type: "SET_GLOBAL_VOLUME", volume: volume))
        } else {
            volumeOrder.queueRoom(volume)
            guard roomVolumeThrottleTask == nil else { return }
            let waitMs = max(1, Self.volumeThrottleMs - elapsed)
            roomVolumeThrottleTask = Task { [weak self] in
                do { try await Task.sleep(nanoseconds: UInt64(waitMs * 1e6)) } catch { return }
                guard let self, !Task.isCancelled else { return }
                self.roomVolumeThrottleTask = nil
                guard let next = self.volumeOrder.takeQueuedRoom(), self.canSetVolume else {
                    return
                }
                self.lastRoomVolumeSentAt = self.now
                self.send(LanMessage(type: "SET_GLOBAL_VOLUME", volume: next))
            }
        }
    }

    private func dispatchMemberVolume(_ volume: Float, member: String, commit: Bool) {
        if commit {
            memberVolumeThrottleTasks.removeValue(forKey: member)?.cancel()
            _ = volumeOrder.takeQueuedMember(member)
            lastMemberVolumeSentAt[member] = now
            send(LanMessage(type: "LAN_MEMBER_VOLUME", clientId: member, volume: volume))
            return
        }
        let elapsed = now - (lastMemberVolumeSentAt[member] ?? 0)
        if elapsed >= Self.volumeThrottleMs {
            memberVolumeThrottleTasks.removeValue(forKey: member)?.cancel()
            _ = volumeOrder.takeQueuedMember(member)
            lastMemberVolumeSentAt[member] = now
            send(LanMessage(type: "LAN_MEMBER_VOLUME", clientId: member, volume: volume))
        } else {
            volumeOrder.queueMember(member, volume)
            guard memberVolumeThrottleTasks[member] == nil else { return }
            let waitMs = max(1, Self.volumeThrottleMs - elapsed)
            memberVolumeThrottleTasks[member] = Task { [weak self] in
                do { try await Task.sleep(nanoseconds: UInt64(waitMs * 1e6)) } catch { return }
                guard let self, !Task.isCancelled else { return }
                self.memberVolumeThrottleTasks.removeValue(forKey: member)
                guard let next = self.volumeOrder.takeQueuedMember(member),
                      let target = self.room?.members.first(where: { $0.id == member }),
                      self.canSetVolume(for: target) else { return }
                self.lastMemberVolumeSentAt[member] = self.now
                self.send(LanMessage(type: "LAN_MEMBER_VOLUME", clientId: member, volume: next))
            }
        }
    }

    func nudge(_ delta: Int) {
        applyNudgeValue(LanSessionPolicy.appliedNudge(current: nudgeMs, delta: delta))
    }

    func resetNudge() {
        applyNudgeValue(0)
    }

    private func applyNudgeValue(_ next: Int) {
        let clamped = LanSessionPolicy.clampedNudge(next)
        guard clamped != nudgeMs else { return }
        nudgeMs = clamped
        UserDefaults.standard.set(nudgeMs, forKey: "echo.lan.nudge")
        guard synced && (playing || preparing) else { return }
        adjustment?.cancel()
        adjustment = Task { [weak self] in
            do { try await Task.sleep(nanoseconds: 150_000_000) } catch { return }
            self?.send(LanMessage(type: "SYNC", intent: "REPREPARE"))
        }
    }

    @discardableResult
    func editQueue(_ edit: LanQueueEdit) -> String? {
        guard canSeek, edit.type != "INITIAL" else { deny(); return nil }
        var value = edit
        if value.requestId == nil { value.requestId = UUID().uuidString.lowercased() }
        value.tracks = value.tracks.map(\.lanClean)
        let m = LanMessage(type: "LAN_QUEUE_EDIT", queueEdit: value)
        guard (try? LanCodec.encode(m, payload: true)) != nil else { error = .queueLimit; return nil }
        send(m)
        return value.requestId
    }

    private func deny() { error = synced ? .remote("DENIED") : .network }

    func control(_ command: ListenTogetherCoordinator.Command) {
        guard synced, let room else { deny(); return }
        let track = room.playback.track
        switch command {
        case .play, .pause, .toggle:
            guard canPlayPause else { deny(); return }
            let wants: Bool
            switch command {
            case .toggle: wants = !playing
            case .play: wants = true
            default: wants = false
            }
            guard track != nil else { error = .source; return }
            let retry = error != nil && !playing
            pendingPlayback = wants
            error = nil
            send(LanMessage(type: wants ? "PLAY" : "PAUSE", track: wants ? track?.lanClean : nil,
                            audioSource: track?.stableKey, trackTimeSeconds: player?.livePlaybackTime(),
                            intent: wants ? (retry ? "RETRY" : "PLAY_PAUSE") : nil))
        case .seek(let seconds):
            guard canSeek, seconds.isFinite, seconds >= 0 else { deny(); return }
            send(LanMessage(type: "PLAY", track: track?.lanClean, audioSource: track?.stableKey,
                            trackTimeSeconds: seconds, intent: "SEEK"))
        case .next, .previous:
            guard canSeek else { deny(); return }
            let direction: Double
            if case .previous = command { direction = -1 } else { direction = 1 }
            send(LanMessage(type: "LAN_REQUEST_STEP", audioSource: track?.stableKey, trackTimeSeconds: direction))
        case .unsupported: error = .unsupported; player?.showPlayerToast("局域网一起听期间此操作不可用")
        default: queueCommand(command, room.queue ?? LanQueueState())
        }
    }

    private func queueCommand(_ command: ListenTogetherCoordinator.Command, _ state: LanQueueState) {
        guard canSeek else { deny(); return }
        var edit = LanQueueEdit(type: "", baseRevision: state.revision)
        var ids = state.entries.map(\.id)
        switch command {
        case let .select(song, replacement):
            if hosting, let replacement, !replacement.isEmpty {
                var values = replacement
                if !values.contains(where: { $0.id == song.id }) { values.insert(song, at: 0) }
                remember(values)
                edit.type = "REPLACE"
                edit.tracks = values.map(LTWTrack.lan)
                edit.currentIndex = values.firstIndex { $0.id == song.id }
            } else if let row = state.entries.first(where: { $0.track.stableKey == LTWTrack.lan(song).stableKey }) {
                edit.type = "SELECT"
                edit.targetId = row.id
            } else if hosting {
                remember([song])
                edit.type = "REPLACE"
                edit.tracks = state.entries.map(\.track) + [LTWTrack.lan(song)]
                edit.currentIndex = state.entries.count
            } else { deny(); return }
        case let .move(offsets, to):
            guard offsets.allSatisfy(ids.indices.contains), (0...ids.count).contains(to) else { return }
            ids.move(fromOffsets: offsets, toOffset: to)
            edit.type = "REORDER"
            edit.ids = ids
        case .clear:
            edit.type = "REMOVE"
            edit.ids = ids.filter { $0 != state.currentId }
        case .remove(let offsets):
            edit.type = "REMOVE"
            edit.ids = offsets.filter(ids.indices.contains).map { ids[$0] }
        case let .enqueue(value, next):
            if hosting { remember([value]) }
            edit.type = "INSERT"
            edit.tracks = [.lan(value)]
            edit.placement = next ? "next" : "end"
        case .mode(let mode):
            edit.type = "MODE"
            edit.repeatMode = mode == .repeatOne ? 1 : 2
            edit.shuffleEnabled = mode == .shuffle
        default: return
        }
        editQueue(edit)
    }

    // MARK: Media publication and playback
    private func publishSource(_ m: LanMessage) {
        guard let generation = m.loadGeneration, let track = m.track, let player else { return }
        publication?.cancel()
        let selected = song(track)
        let known = songs[track.stableKey] != nil
        publication = Task { [weak self] in
            guard let self, !Task.isCancelled else { return }
            let preparing = Task { [weak self] in
                while !Task.isCancelled {
                    do { try await Task.sleep(nanoseconds: 10_000_000_000) } catch { return }
                    guard self?.engine?.room.playback.revision == generation else { return }
                    self?.send(LanMessage(type: "LAN_SOURCE_PREPARING", loadGeneration: generation))
                }
            }
            defer { preparing.cancel() }
            do {
                guard known || !["local","subsonic","youtubeMusic"].contains(track.channelId) else { throw LanError.source }
                let (audio, complete) = try await player.resolveLAN(selected, allowLocal: known)
                try Task.checkCancellation()
                let (resource, source) = try await LanMediaSource.audio(audio, complete: complete)
                guard !Task.isCancelled, generation == self.engine?.room.playback.revision else { return }
                self.media?.register(resource.mediaId, source)
                self.send(LanMessage(type: "LAN_STREAM_PUBLISHED", streamResource: resource, loadGeneration: generation))
            } catch {
                guard !Task.isCancelled else { return }
                let code = (error as? LanError) == .format ? "AUDIO_FORMAT" : "SOURCE"
                self.send(LanMessage(type: "LAN_STREAM_FAILED", loadGeneration: generation, code: code))
            }
        }
    }

    private func load(_ m: LanMessage) {
        guard let resource = m.streamResource, let track = m.track, let rev = m.revision,
              rev >= barrier.revision, let endpoint, let proxy, let player else { return }
        guard barrier.load(m) else {
            error = .source
            send(LanMessage(type: "LAN_LOAD_FAILED", mediaId: resource.mediaId, revision: rev,
                            loadGeneration: m.loadGeneration, code: "SOURCE"))
            return
        }
        playbackTask?.cancel()
        scheduledStartAtHostMs = nil
        player.holdLAN()
        error = nil
        if currentResource?.mediaId != resource.mediaId {
            lastInPlaylist = nil
            clearPresentation()
            receivedBytes = 0
            totalBytes = resource.byteLength ?? 0
            currentResource = resource
        }
        if room?.queue?.entries.isEmpty != false {
            applying = true
            defer { applying = false }
            player.setLANQueue([song(track)], index: 0, mode: .sequence, persist: false)
        }
        let position = barrier.position
        let paused = barrier.stage == .paused
        playbackTask = Task { [weak self] in
            guard let self, !Task.isCancelled else { return }
            do {
                let mime = resource.mimeType.lowercased()
                guard !["webm", "ogg", "opus", "ape", "wma"].contains(where: { mime.contains($0) }) else { throw LanError.format }
                let url = try proxy.proxy(resource, endpoint: endpoint)
                try await player.prepareLAN(url, position: position, hosting: self.hosting,
                                            allowExtendedWait: !paused && resource.sha256 != nil)
                guard !Task.isCancelled, self.barrier.revision == rev else { return }
                if self.hosting { self.publishPresentation() }
                else { self.resolvePresentation(m.presentationResource ?? resource.presentation) }
                if !paused, let ready = self.barrier.ready(rev, synced: self.synced) { self.send(ready) }
            } catch {
                guard !Task.isCancelled, self.barrier.revision == rev else { return }
                switch error as? LanError {
                case .format: self.failed("AUDIO_FORMAT")
                case .remote("LOAD_TIMEOUT"): self.failed("LOAD_TIMEOUT")
                default: self.failed("LOCAL_TRANSFER")
                }
            }
        }
    }

    private func arm(_ m: LanMessage) {
        guard let rev = m.revision, rev >= barrier.revision, let player else { return }
        guard synced, barrier.arm(m) else { rejectBarrier(m, "ARM_PREPARE"); return }
        scheduledStartAtHostMs = nil
        resolvePresentation(m.presentationResource)
        playbackTask = Task { [weak self] in
            guard !Task.isCancelled else { return }
            let ready = await player.prerollLAN()
            guard let self, !Task.isCancelled, self.barrier.revision == rev else { return }
            guard ready, self.synced, let output = self.barrier.outputReady(rev, latency: self.latency, nudge: self.nudgeMs)
            else { self.failed("SYNC_FAILED", "ARM_OUTPUT"); return }
            self.send(output)
        }
    }

    private func schedule(_ m: LanMessage) {
        guard let action = m.scheduledAction, let at = m.serverTimeToExecute, let rev = m.revision,
              rev >= barrier.revision, let player else { return }
        guard barrier.schedule(m, synced: synced) else { rejectBarrier(m, "COMMIT_IDENTITY"); return }
        playbackTask?.cancel()
        resolvePresentation(m.presentationResource)
        let now = self.now
        let offset = ntp.offset
        let time = at - offset - Double(nudgeMs) - latency
        guard abs(at - offset - now) < 86_400_000 else { failed("SYNC_FAILED", "COMMIT_CLOCK"); return }
        if action.type == "PAUSE" {
            scheduledStartAtHostMs = nil
            playbackTask = Task {
                do { try await Task.sleep(nanoseconds: UInt64(min(86_400_000, max(0, time - now)) * 1e6)) } catch { return }
                player.holdLAN(position: action.trackTimeSeconds)
            }
            return
        }
        let target = LanSchedule.play(now: now, offset: offset, nudge: nudgeMs, lead: latency,
                                      target: at, position: action.trackTimeSeconds)
        let fallback = m.intent == "FALLBACK"
        let pos = fallback ? action.trackTimeSeconds + max(0, now + offset - at) / 1000 : target.position
        let hostTime = fallback ? now : target.hostTime
        guard player.scheduleLAN(at: hostTime, position: pos, fallback: fallback) else {
            scheduledStartAtHostMs = nil
            failed("SYNC_FAILED", "COMMIT_OUTPUT"); return
        }
        let waitMs = max(0, hostTime - now)
        scheduledStartAtHostMs = (!fallback && waitMs > 0) ? hostTime : nil
        playbackTask = Task { [weak self] in
            if !fallback && waitMs > 0 {
                do { try await Task.sleep(nanoseconds: UInt64(min(86_400_000, waitMs) * 1e6)) }
                catch { return }
                guard let self, self.barrier.revision == rev else { return }
                if self.scheduledStartAtHostMs == hostTime {
                    self.scheduledStartAtHostMs = nil
                }
            }
            do { try await Task.sleep(nanoseconds: 10_000_000_000) }
            catch { return }
            if self?.barrier.revision == rev && !player.isPlaying { self?.failed("SYNC_FAILED", "PLAY_TIMEOUT") }
        }
    }

    private func rejectBarrier(_ m: LanMessage, _ reason: String) {
        guard let rev = m.revision else { return }
        send(LanMessage(type: "LAN_LOAD_FAILED", mediaId: m.streamResource?.mediaId, revision: rev, intent: reason,
                        loadGeneration: rev, code: "SYNC_FAILED"))
    }

    func failed(_ code: String, _ reason: String? = nil) {
        guard let m = barrier.failed(code, reason: reason) else { return }
        scheduledStartAtHostMs = nil
        player?.holdLAN()
        error = .remote(code)
        send(m)
    }

    func interrupted() {
        guard active else { return }
        playbackTask?.cancel()
        scheduledStartAtHostMs = nil
        player?.holdLAN()
        if hosting { send(LanMessage(type: "PAUSE")) }
        else if preparing { failed("AUDIO_SUSPENDED") }
    }

    func trackEnded() {
        guard active, barrier.stage == .committed else { return }
        playbackTask?.cancel()
        scheduledStartAtHostMs = nil
        if let engine {
            send(LanMessage(type: "LAN_TRACK_FINISHED", mediaId: barrier.mediaId, revision: barrier.revision,
                            audioSource: barrier.key, lastInPlaylist: engine.queue.state.entries.last?.id == engine.queue.state.currentId))
        }
    }

    private func progress(_ id: String, _ bytes: Int64) {
        guard id == currentResource?.mediaId else { return }
        receivedBytes += bytes
        guard barrier.stage == .loading, currentResource?.sha256 != nil, now - progressAt >= 250 else { return }
        progressAt = now
        send(LanMessage(type: "LAN_TRANSFER_PROGRESS", mediaId: id, loadGeneration: barrier.revision,
                        receivedBytes: min(receivedBytes, totalBytes), totalBytes: totalBytes))
    }

    private func clearPresentation() {
        metadata?.cancel()
        presentation = nil
        shownFile = nil
        artwork = nil
        if let url = coverURL, url.isFileURL, !hosting { try? FileManager.default.removeItem(at: url) }
        coverURL = nil
    }

    private func publishPresentation() {
        guard hosting, let media, let id = barrier.mediaId, let player, let selected = player.currentSong,
              LTWTrack.lan(selected).stableKey == barrier.key else { return }
        let song = player.lanDisplaySong(selected)
        metadata?.cancel()
        metadata = Task { [weak self] in
            guard let self else { return }
            @MainActor func publish() {
                guard self.barrier.mediaId == id, !Task.isCancelled else { return }
                let value = LanSharedPresentation.make(song, lines: player.lyrics, offset: player.lyricOffset, cover: self.artwork)
                guard value != self.presentation, let bytes = try? value.encoded() else { return }
                let file = media.publish(bytes, mime: "application/json")
                self.presentation = value
                self.send(LanMessage(type: "LAN_PRESENTATION_PUBLISHED", mediaId: id, presentationResource: file))
            }
            publish()
            if self.artwork == nil, let url = song.coverURL, let image = await CoverImageCache.shared.image(for: url),
               !Task.isCancelled, self.barrier.mediaId == id, let data = image.pngData(), data.count <= 8_388_608 {
                self.artwork = media.publish(data, mime: "image/png")
                self.coverURL = url
                publish()
            }
        }
    }

    private func resolvePresentation(_ file: LanFileResource?) {
        guard !hosting, let endpoint, let id = barrier.mediaId, let file, file.mimeType == "application/json",
              file.mediaId != shownFile else { return }
        metadata?.cancel()
        metadata = Task { [weak self] in
            do {
                let bytes = try await endpoint.fetch(file)
                let value = try JSONDecoder().decode(LanSharedPresentation.self, from: bytes)
                guard let self, !Task.isCancelled, value.valid, self.barrier.mediaId == id else { return }
                self.shownFile = file.mediaId
                self.presentation = value
                self.player?.applyLANPresentation(value, cover: self.coverURL)
                if let cover = value.cover, cover.mimeType.hasPrefix("image/") {
                    let data = try await endpoint.fetch(cover)
                    guard !Task.isCancelled, self.barrier.mediaId == id, UIImage(data: data) != nil else { return }
                    let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".png")
                    try data.write(to: url, options: .atomic)
                    if let old = self.coverURL { try? FileManager.default.removeItem(at: old) }
                    self.coverURL = url
                    self.player?.applyLANPresentation(value, cover: url)
                }
            } catch {
                if !Task.isCancelled, self?.error == nil { self?.error = .metadata }
            }
        }
    }
}

enum LanError: LocalizedError, Equatable {
    case busy, name, address, discovery, network, destroyed, source, format, queueLimit, version, unsupported, metadata
    case conflict(ListeningAdmission)
    case remote(String)

    var errorDescription: String? {
        switch self {
        case .busy: return "请先退出当前房间"
        case .name: return "设备名不能为空，最长 24 个 UTF-16 单元"
        case .address: return "请输入 IP 地址和端口，例如 192.168.1.8:8080"
        case .discovery: return "无法发现房间，请检查本地网络权限或手动输入地址"
        case .network: return "局域网连接异常，请检查 Wi-Fi 和本地网络权限"
        case .destroyed: return "房主已解散房间"
        case .source: return "没有可共享的音源，请先选择可播放的歌曲"
        case .format: return "当前设备不支持此音频格式"
        case .queueLimit: return "队列过大，最多 2000 首、2 MB"
        case .version: return "房间协议不兼容，需要 v9"
        case .unsupported: return "局域网房间暂不支持此操作"
        case .metadata: return "歌词或封面同步失败"
        case .conflict(let result): return result.errorDescription
        case .remote(let code):
            switch code {
            case "DENIED": return "房主未开放此权限"
            case "STALE": return "房间内容已更新，请重试"
            case "AUDIO_FORMAT": return LanError.format.errorDescription
            case "SOURCE": return LanError.source.errorDescription
            case "LOAD_TIMEOUT": return "成员准备超时，请重新播放"
            case "SYNC_FAILED": return "音频同步失败，请重新同步"
            case "QUEUE_LIMIT": return LanError.queueLimit.errorDescription
            default: return "房间操作失败（\(code.prefix(64))）"
            }
        }
    }
}
