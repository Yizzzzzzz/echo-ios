import Foundation

/// Serialized by the session owner. The host is an in-process member and has
/// to pass exactly the same READY and OUTPUT_READY barriers as every socket.
final class LanRoomEngine {
    let owner: String
    private(set) var room: LanRoom
    private(set) var queue = LanRoomQueue()
    private(set) var stream: LanStreamResource?
    private var presentation: LanFileResource?
    private var compensation = [String: Double]()
    private let clock: () -> Double
    private let send: (String, LanMessage) -> Void
    private var plan: LanPlayback {
        get { room.playback }
        set { room.playback = newValue }
    }
    private var now: Double { clock() }
    private var position: Double { LanSchedule.position(plan, now: now) }
    private var deadline = Double.infinity
    private var started = 0.0
    private var progress = [String: Double]()
    private var armed = false
    private var fallback = false
    private var failure: String?
    private var lastRenewal: (String, Double)?
    private var previous: (LanStreamResource, LanFileResource?, LanPlayback)?

    init(id: String, name: String, owner: String, permissions: LanPermissions,
         clock: @escaping () -> Double, send: @escaping (String, LanMessage) -> Void) {
        self.owner = owner
        self.clock = clock
        self.send = send
        room = LanRoom(id: id, name: name, members: [LanMember(clientId: owner, username: name, isAdmin: true)],
                       permissions: permissions)
    }

    func start(tracks: [LTWTrack], index: Int, repeatMode: Int, shuffle: Bool, at: Double, playing: Bool) throws {
        _ = try queue.edit(LanQueueEdit(type: "INITIAL", tracks: tracks, currentIndex: index,
                                       repeatMode: repeatMode, shuffleEnabled: shuffle), host: true, allowed: true)
        guard let current = queue.current else { throw LanRoomQueue.Rejection("SOURCE") }
        broadcastQueue()
        let duration = Double(current.track.durationMs) / 1000
        prepare(current.track, at: duration > 0 && at >= duration ? 0 : max(0, at), playing: playing, renew: true)
    }

    func join(_ id: String, name: String, volume: Float, port: Int, token: String) -> Bool {
        guard room.members.count < 16, LanSessionPolicy.validName(name), index(id) == nil else { return false }
        room.members.append(LanMember(clientId: id, username: name, volume: min(1, max(0, volume))))
        send(id, LanMessage(type: "WELCOME", protocolVersion: 9, clientId: id, room: room, mediaPort: port, mediaToken: token))
        sendQueue(id)
        if let track = plan.track, stream != nil && (plan.preparing || plan.playing) {
            prepare(track, at: position, playing: plan.playing || plan.playAfterPreparation)
        } else { state() }
        return true
    }

    func leave(_ id: String) {
        guard id != owner, let i = index(id) else { return }
        room.members.remove(at: i)
        compensation[id] = nil
        if plan.track != nil { hold(plan.track, at: position) }
        state()
    }

    private func index(_ id: String) -> Int? { room.members.firstIndex { $0.id == id } }

    private func emit(_ id: String, _ message: LanMessage) {
        var m = message
        if m.referencesQueue && queue.state.revision > 0 {
            m.queueRevision = queue.state.revision
            m.queueCurrentId = queue.state.currentId
        }
        send(id, m)
    }

    private func broadcast(_ message: LanMessage) { for member in room.members { emit(member.id, message) } }
    private func state() {
        broadcast(LanMessage(type: "ROOM_EVENT", event: LanRoomEvent(type: "CLIENT_CHANGE", clients: room.members, room: room)))
    }
    private func sendQueue(_ id: String) { send(id, LanMessage(type: "LAN_QUEUE_STATE", queueState: queue.state)) }
    private func broadcastQueue() { for member in room.members { sendQueue(member.id) } }
    private func reject(_ id: String, _ code: String) { send(id, LanMessage(type: "LAN_ERROR", code: code)) }

    func tick() {
        guard plan.preparing else { return }
        if now >= deadline || progress.values.contains(where: { now - $0 >= 30_000 }) {
            if armed { commit(fallback: true) } else { fail("LOAD_TIMEOUT") }
        }
    }

    func heartbeat() { state() }

    func request(_ id: String, _ m: LanMessage) {
        guard let i = index(id) else { return }
        tick()
        let host = id == owner
        let permissions = room.permissions
        switch m.type {
        case "NTP_REQUEST":
            if let rtt = m.clientRTT, (0...10_000).contains(rtt) {
                let old = room.members[i].rtt
                room.members[i].rtt = old == 0 ? rtt : old * 0.8 + rtt * 0.2
            }
            report(id, m.clientCompensationMs)
        case "SYNC": sync(id, m)
        case "AUDIO_SOURCE_READY", "LAN_OUTPUT_READY", "LAN_LOAD_FAILED", "LAN_TRANSFER_PROGRESS":
            receiveReadiness(id, i, m)
        case "PLAY": play(id, m)
        case "PAUSE":
            guard host || permissions.playPause else { reject(id, "DENIED"); return }
            if plan.track != nil { pause() }
        case "LAN_REQUEST_STEP":
            guard host || permissions.seek else { reject(id, "DENIED"); return }
            guard m.audioSource == plan.track?.stableKey else { reject(id, "STALE"); return }
            guard m.trackTimeSeconds == 1 || m.trackTimeSeconds == -1 else { reject(id, "INVALID"); return }
            edit(id, LanQueueEdit(type: "STEP", baseRevision: queue.state.revision,
                                  placement: m.trackTimeSeconds == 1 ? "next" : "previous"))
        case "LAN_QUEUE_EDIT":
            guard let e = m.queueEdit else { reject(id, "INVALID"); return }
            edit(id, e)
        case "LAN_PERMISSIONS":
            guard host else { reject(id, "DENIED"); return }
            guard let value = m.permissions else { reject(id, "INVALID"); return }
            room.permissions = value
            state()
        case "SET_GLOBAL_VOLUME", "LAN_MEMBER_VOLUME":
            guard let volume = m.volume, (0...1).contains(volume) else { reject(id, "INVALID"); return }
            if m.type == "SET_GLOBAL_VOLUME" {
                guard host || permissions.volume else { reject(id, "DENIED"); return }
                room.volume = volume
                for j in room.members.indices { room.members[j].volume = volume }
            } else {
                guard let target = m.clientId, let j = index(target) else { reject(id, "STALE"); return }
                guard LanSessionPolicy.mayAdjust(room.members[j], selfID: id, host: host, permissions: permissions)
                else { reject(id, "DENIED"); return }
                room.members[j].volume = volume
            }
            state()
        case "LIVENESS_PONG": break
        default:
            if host { publication(m) } else { reject(id, "DENIED") }
        }
    }

    private func edit(_ id: String, _ edit: LanQueueEdit) {
        func acknowledge(_ code: String?) {
            guard let key = edit.requestId else { return }
            let result = LanQueueEditResult(requestId: key, revision: queue.state.revision, code: code)
            send(id, LanMessage(type: "LAN_QUEUE_EDIT_RESULT", queueEditResult: result))
        }
        do {
            let effect = try queue.edit(edit, host: id == owner, allowed: room.permissions.seek)
            broadcastQueue()
            switch effect {
            case .clear:
                hold(nil, at: 0)
                stream = nil
                presentation = nil
                state()
            case .none: state()
            case .pause: pause()
            case .select, .play:
                if let row = queue.current {
                    prepare(row.track, at: 0, playing: effect == .play || plan.playing || plan.playAfterPreparation, renew: true)
                }
            }
            acknowledge(nil)
        } catch {
            let code = (error as? LanRoomQueue.Rejection)?.code ?? "INVALID"
            acknowledge(code)
            send(id, LanMessage(type: "LAN_ERROR", intent: "QUEUE_EDIT", code: code))
            sendQueue(id)
        }
    }

    private func play(_ id: String, _ m: LanMessage) {
        let host = id == owner
        let intent = m.intent ?? "PLAY_PAUSE"
        guard let track = m.track ?? plan.track, track.lanValid else { reject(id, "SOURCE"); return }
        switch intent {
        case "NEXT":
            guard host || room.permissions.seek else { reject(id, "DENIED"); return }
            guard let row = queue.state.entries.first(where: { $0.track.stableKey == track.stableKey })
            else { reject(id, "SOURCE"); return }
            edit(id, LanQueueEdit(type: "SELECT", baseRevision: queue.state.revision, targetId: row.id))
        case "SEEK":
            guard host || room.permissions.seek, let current = plan.track, track.stableKey == current.stableKey else { reject(id, "DENIED"); return }
            guard let pos = m.trackTimeSeconds, pos >= 0 else { reject(id, "INVALID"); return }
            let limit = current.durationMs > 0 ? min(86_400, Double(current.durationMs) / 1000) : 86_400
            prepare(current, at: min(pos, limit), playing: plan.playing || plan.playAfterPreparation)
        case "PLAY_PAUSE", "RETRY":
            guard host || room.permissions.playPause, track.stableKey == plan.track?.stableKey else { reject(id, "DENIED"); return }
            if plan.preparing { plan.playAfterPreparation = true; state(); return }
            if !plan.playing || intent == "RETRY" {
                let at = track.durationMs > 0 && position >= Double(track.durationMs) / 1000 ? 0 : position
                prepare(plan.track ?? track.lanClean, at: at, playing: true, renew: intent == "RETRY")
            }
        default: reject(id, "DENIED")
        }
    }

    private func pause() {
        if let previous, plan.preparing, previous.2.track?.stableKey == plan.track?.stableKey, let track = plan.track {
            stream = previous.0
            presentation = previous.1
            prepare(track, at: position, playing: false)
            return
        }
        hold(plan.track, at: position)
        state()
    }

    private func sync(_ id: String, _ m: LanMessage) {
        guard m.revision == nil || m.revision == plan.revision, m.mediaId == nil || m.mediaId == stream?.mediaId else { return }
        if let failure { reject(id, failure); return }
        guard let track = plan.track else { return }
        if plan.preparing {
            guard stream != nil, let i = index(id) else { return }
            if m.intent == "REPREPARE" { prepare(track, at: position, playing: plan.playAfterPreparation); return }
            room.members[i].ready = false
            room.members[i].outputReady = false
            emit(id, load)
            state()
        } else if plan.playing || stream == nil {
            prepare(track, at: position, playing: plan.playing)
        } else {
            emit(id, LanMessage(type: "LAN_PAUSED_STATE", streamResource: stream, revision: plan.revision,
                                track: track, trackTimeSeconds: position, presentationResource: presentation))
        }
    }

    private func hold(_ track: LTWTrack?, at: Double) {
        previous = nil
        armed = false
        fallback = false
        progress = [:]
        deadline = .infinity
        plan = LanPlayback(track: track, positionSeconds: at, executeAtMs: now, revision: plan.revision + 1)
        resetReadiness()
        broadcast(LanMessage(type: "LAN_HOLD", mediaId: stream?.mediaId, revision: plan.revision, track: track,
                             trackTimeSeconds: at, loadGeneration: plan.revision))
    }

    private func resetReadiness() {
        for i in room.members.indices {
            room.members[i].ready = false
            room.members[i].outputReady = false
            room.members[i].receivedBytes = 0
            room.members[i].totalBytes = 0
        }
    }

    private func prepare(_ track: LTWTrack, at: Double, playing: Bool, renew: Bool = false) {
        hold(track, at: at)
        started = now
        plan.preparing = true
        plan.playAfterPreparation = playing
        failure = nil
        if renew || stream == nil {
            stream = nil
            presentation = nil
            deadline = now + 45_000
            state()
            emit(owner, LanMessage(type: "LAN_HOST_PLAY", track: track, loadGeneration: plan.revision))
        } else { loadAll() }
    }

    private var load: LanMessage {
        let event = LanRoomEvent(type: "LOAD_AUDIO_SOURCE", track: plan.track, trackTimeSeconds: position,
                                 loadGeneration: plan.revision, revision: plan.revision, streamResource: stream)
        return LanMessage(type: "ROOM_EVENT", event: event, presentationResource: presentation)
    }

    private func loadAll() {
        deadline = now + 30_000
        if let stream, stream.sha256 != nil {
            deadline = now + 300_000
            for i in room.members.indices {
                room.members[i].totalBytes = stream.byteLength ?? 0
                progress[room.members[i].id] = now
            }
        }
        broadcast(load)
        state()
    }

    private func publication(_ m: LanMessage) {
        guard let track = plan.track else { return }
        let matches = stream != nil && stream?.mediaId == m.mediaId
        let awaiting = plan.preparing && stream == nil && m.loadGeneration == plan.revision
        switch m.type {
        case "LAN_SOURCE_PREPARING" where awaiting:
            if m.completeAudio != false { deadline = min(started + 90_000, max(deadline, now + 30_000)) }
        case "LAN_STREAM_PUBLISHED" where awaiting:
            guard let value = m.streamResource, value.valid else { fail("FULL_AUDIO_REQUIRED"); return }
            stream = value
            presentation = value.presentation
            stream?.presentation = nil
            loadAll()
        case "LAN_STREAM_PUBLISHED" where matches && m.intent == "SWITCH_SOURCE":
            guard !plan.preparing, m.revision == plan.revision, m.audioSource == track.stableKey,
                  let new = m.streamResource, new.valid, new.mediaId != m.mediaId, new.sha256 == nil, let old = stream else { return }
            let saved = (old, presentation, plan)
            stream = new
            presentation = nil
            prepare(track, at: position, playing: plan.playing)
            previous = saved
        case "LAN_STREAM_FAILED" where awaiting || matches: fail(m.code ?? "SOURCE")
        case "LAN_RENEW_STREAM" where matches:
            if let lastRenewal, lastRenewal.0 == track.stableKey, now - lastRenewal.1 < 60_000 { fail("SOURCE_CHANGED"); return }
            lastRenewal = (track.stableKey, now)
            prepare(track, at: position, playing: plan.playing || plan.playAfterPreparation, renew: true)
        case "LAN_PRESENTATION_PUBLISHED" where matches:
            guard let file = m.presentationResource, file.mimeType == "application/json", file.validPresentationFile else { return }
            presentation = file
            broadcast(LanMessage(type: "LAN_PRESENTATION", mediaId: m.mediaId, track: track, presentationResource: file))
        case "LAN_TRACK_FINISHED" where matches:
            guard plan.playing, m.revision == plan.revision, m.audioSource == track.stableKey else { return }
            let next = queue.next("next", natural: true)
            broadcast(LanMessage(type: "LAN_TRACK_BOUNDARY", mediaId: m.mediaId, revision: plan.revision,
                                 audioSource: track.stableKey, lastInPlaylist: m.lastInPlaylist ?? (next == nil)))
            if let next { edit(owner, LanQueueEdit(type: "SELECT", baseRevision: queue.state.revision, targetId: next.id)) }
            else {
                resetReadiness()
                plan = LanPlayback(track: track, revision: plan.revision + 1)
                commit()
            }
        default: break
        }
    }

    private func report(_ id: String, _ value: Double?) {
        if let value, value.isFinite { compensation[id] = min(LanSessionPolicy.maxEngineCompensationMs, max(0, value)) }
    }

    private func receiveReadiness(_ id: String, _ i: Int, _ m: LanMessage) {
        guard let stream, m.mediaId == stream.mediaId, m.loadGeneration == plan.revision else { return }
        if m.type == "LAN_LOAD_FAILED" {
            guard plan.preparing ? (m.revision == nil || m.revision == plan.revision) : (plan.playing && m.revision == plan.revision) else { return }
            if m.code == "SYNC_FAILED" && (armed || plan.playing) && !fallback { commit(fallback: true) }
            else { fail(m.code ?? "SOURCE") }
            return
        }
        guard plan.preparing else { return }
        switch m.type {
        case "LAN_TRANSFER_PROGRESS":
            guard !armed, progress[id] != nil, let bytes = m.receivedBytes, let total = m.totalBytes,
                  bytes > room.members[i].receivedBytes, total == 0 || total >= bytes else { return }
            progress[id] = now
            room.members[i].receivedBytes = bytes
            room.members[i].totalBytes = total
        case "AUDIO_SOURCE_READY":
            let changed = !room.members[i].ready
            room.members[i].ready = true
            progress[id] = nil
            if armed && changed { emit(id, arm) }
            if !armed && room.members.allSatisfy(\.ready) {
                if !plan.playAfterPreparation { commit(); return }
                armed = true
                deadline = now + 30_000
                broadcast(arm)
            }
        case "LAN_OUTPUT_READY":
            guard armed, room.members[i].ready, m.revision == plan.revision else { return }
            report(id, [m.clientCompensationMs, m.clientNudgeMs].compactMap { $0 }.max())
            room.members[i].outputReady = true
            if room.members.allSatisfy(\.outputReady) { commit(); return }
        default: return
        }
        state()
    }

    private var arm: LanMessage {
        LanMessage(type: "LAN_ARM_PLAYBACK", streamResource: stream, mediaId: stream?.mediaId,
                   scheduledAction: action(true), revision: plan.revision, loadGeneration: plan.revision, presentationResource: presentation)
    }

    private func action(_ play: Bool) -> LanAction {
        LanAction(type: play ? "PLAY" : "PAUSE", audioSource: plan.track?.stableKey ?? "",
                  trackTimeSeconds: plan.positionSeconds, track: plan.track)
    }

    private func commit(fallback: Bool = false) {
        let playing = fallback || plan.playAfterPreparation
        let committed = playing && !fallback
        let at = now + (fallback ? 0 : LanSchedule.executionDelay(rtt: room.members.map(\.rtt).max() ?? 0,
                            compensation: compensation.values.max() ?? 0, committed: committed))
        if fallback { resetReadiness() }
        plan = LanPlayback(track: plan.track, positionSeconds: position, playing: playing,
                           executeAtMs: at, revision: plan.revision + (fallback ? 1 : 0))
        self.fallback = fallback
        previous = nil
        armed = false
        broadcast(LanMessage(type: "SCHEDULED_ACTION", streamResource: stream, scheduledAction: action(playing),
                             serverTimeToExecute: at, revision: plan.revision, intent: fallback ? "FALLBACK" : nil,
                             loadGeneration: committed ? plan.revision : nil, presentationResource: presentation))
        state()
    }

    private func fail(_ reason: String) {
        let known = ["SYNC_FAILED","AUDIO_SUSPENDED","AUDIO_DURATION","AUDIO_CONTENT","AUDIO_FORMAT","MEMORY_LIMIT",
                     "FULL_AUDIO_REQUIRED","LOAD_TIMEOUT","SOURCE_CHANGED","LOCAL_READ","LOCAL_STORAGE","LOCAL_TRANSFER","AUDIO_NOT_SEEKABLE"]
        let code = known.contains(reason) ? reason : "SOURCE"
        if let previous, let track = previous.2.track {
            stream = previous.0
            presentation = previous.1
            broadcast(LanMessage(type: "LAN_ERROR", intent: "SWITCH_SOURCE", code: code))
            prepare(track, at: previous.2.positionSeconds, playing: previous.2.playing)
            return
        }
        hold(plan.track, at: code == "AUDIO_NOT_SEEKABLE" ? 0 : position)
        failure = code
        stream = nil
        presentation = nil
        broadcast(LanMessage(type: "LAN_ERROR", code: code))
        state()
    }
}
