import Foundation
import Darwin

/// 111 / 112 一起听协议模型与预设服务器（对齐安卓 ListenTogetherServiceAddress / protocol）
enum ListenTogetherServerPreset: String, CaseIterable, Identifiable {
    case defaultServer
    case custom

    var id: String { rawValue }

    /// 默认服务器地址（原「原作者服务器」改名）
    static let defaultServerURL = "https://neriplayer.hancat.work"
    /// 旧版「自建 Workers」预设地址，仅用于历史配置迁移回填
    static let legacyUserWorkersURL = "https://neriplayer-ltw.b2691809956.workers.dev"

    var displayName: String {
        switch self {
        case .defaultServer: return "默认服务器"
        case .custom: return "自定义服务器"
        }
    }

    var presetURL: String? {
        switch self {
        case .defaultServer: return Self.defaultServerURL
        case .custom: return nil
        }
    }

    struct MigrationResult: Equatable, Sendable {
        let preset: ListenTogetherServerPreset
        let customServerURL: String
        var preservedCustomServerURL: String? = nil
    }

    /// 迁移旧版服务器预设（authorLegacy / userWorkers / custom / nil / 未知值）与自定义地址
    static func migrate(storedPresetRaw: String?, storedCustomURL: String?) -> MigrationResult {
        let existingCustom = (storedCustomURL ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        switch storedPresetRaw {
        case Self.defaultServer.rawValue, "authorLegacy", nil:
            return MigrationResult(preset: .defaultServer, customServerURL: existingCustom)
        case "userWorkers":
            // 旧版 userWorkers 实际连接的是 legacyUserWorkersURL，绝不能静默激活休眠的 storedCustomURL；
            // 若存在不同的旧自定义地址，则单独保留供后续恢复。
            let preserved = (!existingCustom.isEmpty && existingCustom != legacyUserWorkersURL) ? existingCustom : nil
            return MigrationResult(
                preset: .custom,
                customServerURL: legacyUserWorkersURL,
                preservedCustomServerURL: preserved
            )
        case Self.custom.rawValue:
            // 区分键缺失（回退旧 workers 端点）与用户显式置空（保持空串）
            let migratedURL = storedCustomURL == nil ? legacyUserWorkersURL : existingCustom
            return MigrationResult(preset: .custom, customServerURL: migratedURL)
        default:
            return MigrationResult(preset: .defaultServer, customServerURL: existingCustom)
        }
    }
}

enum LTWIdentity {
    static func nickname(_ raw: String, host: Bool = false) -> String {
        let clean = raw.replacingOccurrences(of: #"[^\p{script=Han}A-Za-z0-9]"#, with: "", options: .regularExpression)
        // Worker checks JavaScript String.length before applying its Unicode regex.
        var result = ""
        for scalar in clean.unicodeScalars {
            guard result.utf16.count + (scalar.value > 0xffff ? 2 : 1) <= 24 else { break }
            result.unicodeScalars.append(scalar)
        }
        return result.isEmpty ? (host ? "Echo房主" : "Echo听众") : result
    }
}

struct LTWMemberSecrets {
    let defaults: UserDefaults
    let userUuid: String
    private var key: String { "echo.ltw.members." + userUuid }

    subscript(server: String, room: String) -> String? {
        get { defaults.dictionary(forKey: key)?[scope(server, room)] as? String }
        nonmutating set {
            var entries = defaults.dictionary(forKey: key) ?? [:]
            entries[scope(server, room)] = newValue
            defaults.set(entries, forKey: key)
        }
    }

    private func scope(_ server: String, _ room: String) -> String {
        let base = ListenTogetherInviteParser.normalizeBaseUrl(server) ?? server
        return room.uppercased() + "|" + base
    }

    func clear() { defaults.removeObject(forKey: key) }
}

enum LTWMedia {
    static func webURL(_ url: URL) -> Bool {
        guard let scheme = url.scheme?.lowercased(), ["http", "https"].contains(scheme),
              let host = url.host, !host.isEmpty, url.user == nil, url.password == nil else { return false }
        let name = host.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "[]."))
        guard !name.isEmpty, !name.contains("%"), name != "localhost",
              !name.hasSuffix(".localhost"), !name.hasSuffix(".local") else { return false }
        if name.contains(":") {
            // Accept global unicast only. This also excludes IPv4-mapped local addresses.
            var address = in6_addr()
            guard inet_pton(AF_INET6, name, &address) == 1 else { return false }
            return withUnsafeBytes(of: address) { ($0[0] & 0xe0) == 0x20 }
        }
        // inet_aton also recognizes shortened, hexadecimal and integer IPv4 literals.
        var address = in_addr()
        if inet_aton(name, &address) == 1 {
            let ip = UInt32(bigEndian: address.s_addr)
            let a = ip >> 24
            let b = (ip >> 16) & 255
            return ![0, 10, 127].contains(a) && a < 224 &&
                !(a == 100 && (64...127).contains(b)) && !(a == 169 && b == 254) &&
                !(a == 172 && (16...31).contains(b)) && !(a == 192 && b == 168)
        }
        return name.contains(".")
    }

    static func candidates(_ urls: [URL]) -> [URL] {
        var result: [URL] = []
        for url in urls where webURL(url) && !result.contains(url) {
            result.append(url)
            if result.count == 3 { break }
        }
        return result
    }
}

struct LTWTrack: Codable, Equatable, Sendable, Identifiable {
    var stableKey: String
    var channelId: String
    var audioId: String
    var subAudioId: String?
    var playlistContextId: String?
    var mediaUri: String?
    var streamUrl: String?
    var streamUrls: [String]
    var name: String
    var artist: String
    var album: String?
    var durationMs: Int64
    var coverUrl: String?

    var id: String { stableKey }
    var title: String { name }
    var links: [URL] {
        LTWMedia.candidates(([streamUrl].compactMap { $0 } + streamUrls).compactMap { URL(string: $0) })
    }

    func sanitized(shareLinks: Bool) -> Self {
        var copy = self
        copy.mediaUri = nil
        copy.streamUrls = shareLinks ? links.map(\.absoluteString) : []
        copy.streamUrl = copy.streamUrls.first
        copy.coverUrl = toSong().coverURL?.absoluteString
        return copy
    }

    init(song: Song, streamURLs: [URL] = []) {
        let local = song.raw["localFile"] != nil || song.platformId.hasPrefix("local-")
        channelId = local ? "local" : song.raw["ltwChannel"] ?? song.platform.rawValue
        audioId = song.platform == .bilibili ? (song.biliBV ?? song.platformId) : song.platformId
        subAudioId = song.platform == .bilibili ? song.biliCID.map { String($0) } : song.raw["subAudioId"]
        playlistContextId = song.raw["playlistContextId"]
        let suffix = channelId == "bilibili" ? subAudioId : (channelId == "youtubeMusic" ? playlistContextId : nil)
        stableKey = [channelId, audioId, suffix].compactMap { $0 }.joined(separator: ":")
        mediaUri = nil
        streamUrls = LTWMedia.candidates(streamURLs).map(\.absoluteString)
        streamUrl = streamUrls.first
        name = song.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "未知歌曲" : song.title
        artist = song.artist.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "未知歌手" : song.artist
        album = song.album
        durationMs = Int64(min(86_400, max(0, song.duration ?? 0)) * 1000)
        coverUrl = song.coverURL.flatMap { LTWMedia.webURL($0) ? $0.absoluteString : nil }
    }

    func toSong() -> Song {
        var raw = ["ltwChannel": channelId, "audioId": audioId]
        raw["subAudioId"] = subAudioId
        raw["playlistContextId"] = playlistContextId
        let cover = coverUrl.flatMap { URL(string: $0) }.flatMap { LTWMedia.webURL($0) ? $0 : nil }
        let code = channelId.hasPrefix("lx-") ? String(channelId.dropFirst(3)) : channelId
        return Song(platform: Platform.from(sourceCode: code) ?? .netease, platformId: audioId,
                    title: name, artist: artist, album: album, coverURL: cover,
                    duration: durationMs > 0 ? Double(durationMs) / 1000 : nil, raw: raw)
    }
}

extension LTWTrack {
    // Worker rejects an entire control event if even one queued song is local.
    static func cloudQueue(_ songs: [Song], index: Int, urls: [URL]) -> (tracks: [Self], index: Int)? {
        guard songs.indices.contains(index) else { return nil }
        var tracks: [Self] = []
        var current: Int?
        for (offset, song) in songs.enumerated() {
            let track = Self(song: song, streamURLs: offset == index ? urls : [])
            guard track.channelId != "local", !track.audioId.isEmpty else { continue }
            if offset == index { current = tracks.count }
            tracks.append(track)
        }
        guard let current else { return nil }
        let limit = LTWQueueMutationApplier.maxQueueSize
        let start = max(0, current - limit + 1)
        return (Array(tracks.dropFirst(start).prefix(limit)), current - start)
    }

    // Older workers sometimes provide only the singular streamUrl.
    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        stableKey = try values.decode(String.self, forKey: .stableKey)
        channelId = try values.decode(String.self, forKey: .channelId)
        audioId = try values.decode(String.self, forKey: .audioId)
        subAudioId = try values.decodeIfPresent(String.self, forKey: .subAudioId)
        playlistContextId = try values.decodeIfPresent(String.self, forKey: .playlistContextId)
        mediaUri = try values.decodeIfPresent(String.self, forKey: .mediaUri)
        streamUrl = try values.decodeIfPresent(String.self, forKey: .streamUrl)
        streamUrls = try values.decodeIfPresent([String].self, forKey: .streamUrls) ?? []
        name = try values.decode(String.self, forKey: .name)
        artist = try values.decode(String.self, forKey: .artist)
        album = try values.decodeIfPresent(String.self, forKey: .album)
        durationMs = try values.decodeIfPresent(Int64.self, forKey: .durationMs) ?? 0
        coverUrl = try values.decodeIfPresent(String.self, forKey: .coverUrl)
    }
}

struct LTWRoomSettings: Codable, Equatable, Sendable {
    var allowMemberControl: Bool = true
    var autoPauseOnMemberChange: Bool = true
    var shareAudioLinks: Bool = true
}

struct LTWMember: Codable, Equatable, Sendable, Identifiable {
    var userUuid: String
    var nickname: String
    var userId: String?
    var role: String
    var joinedAt: Int64

    var id: String { userUuid }
}

struct LTWPlaybackState: Codable, Equatable, Sendable {
    var state: String
    var basePositionMs: Int64
    var baseTimestampMs: Int64
    var playbackRate: Double
    var repeatMode: Int?
    var shuffleEnabled: Bool?

    func expectedPositionMs(nowMs: Int64) -> Int64 {
        let elapsed = state == "playing" ? max(0, Double(nowMs) - Double(baseTimestampMs)) : 0
        return Int64(min(86_400_000, max(0, Double(basePositionMs) + elapsed * playbackRate)))
    }
}

struct LTWRoomState: Codable, Equatable, Sendable {
    var roomId: String
    var version: Int64
    var schemaVersion: Int
    var controllerUserUuid: String?
    var controllerUserId: String?
    var controllerHeartbeatAt: Int64?
    var settings: LTWRoomSettings
    var members: [LTWMember]
    var queue: [LTWTrack]
    var currentIndex: Int
    var track: LTWTrack?
    var playback: LTWPlaybackState
    var controllerOfflineSince: Int64?
    var roomStatus: String
    var closedReason: String?
    var updatedAt: Int64
}

struct LTWCause: Codable, Equatable, Sendable {
    var userUuid: String?
    var userId: String?
    var nickname: String?
    var eventId: String?
    var type: String?
}

struct LTWAppliedEvent: Codable, Equatable, Sendable {
    var type: String
    var roomId: String?
    var version: Int64?
    var state: LTWRoomState?
    var expectedPositionMs: Int64?
    var nowMs: Int64?
    var causedBy: LTWCause?
}

struct LTWControlEvent: Codable, Equatable, Sendable {
    var type: String
    var eventId: String?
    var clientTimeMs: Int64?
    var clientInstanceId: String?
    var clientSequence: Int64?
    var positionMs: Int64?
    var currentIndex: Int?
    var nextIndex: Int?
    var track: LTWTrack?
    var queue: [LTWTrack]?
    var roomSettings: LTWRoomSettings?
    var shouldPlay: Bool?
    var state: String?
    var repeatMode: Int?
    var shuffleEnabled: Bool?
    var queueMutation: LTWQueueMutation?
    var requestTrackStableKey: String?
    var forceRefresh: Bool?
    var finishedTrackStableKey: String?
}

struct LTWInitialSnapshot: Codable, Equatable, Sendable {
    var queue: [LTWTrack]
    var currentIndex: Int
    var track: LTWTrack?
    var settings: LTWRoomSettings
    var isPlaying: Bool
    var positionMs: Int64
    var repeatMode: Int
    var shuffleEnabled: Bool
    var shuffleRestoreQueue: [LTWTrack]?
}

struct LTWCreateRoomRequest: Codable, Equatable, Sendable {
    var userUuid: String
    var nickname: String
    var initialSnapshot: LTWInitialSnapshot
}

struct LTWJoinRoomRequest: Codable, Equatable, Sendable {
    var userUuid: String
    var nickname: String
    var memberSecret: String?
    var joinSecret: String?
}

struct LTWRoomResponse: Codable, Equatable, Sendable {
    var ok: Bool
    var roomId: String?
    var userUuid: String?
    var userId: String?
    var nickname: String?
    var role: String?
    var memberSecret: String?
    var joinSecret: String?
    var autoPauseOnJoin: Bool?
    var token: String?
    var state: LTWRoomState?
    var wsUrl: String?
    var error: String?
}

struct LTWStateResponse: Codable, Equatable, Sendable {
    var ok: Bool
    var state: LTWRoomState?
    var expectedPositionMs: Int64?
    var serverNowMs: Int64?
    var autoPauseOnJoin: Bool?
    var error: String?
}

struct LTWControlResponse: Codable, Equatable, Sendable {
    var ok: Bool
    var applied: LTWAppliedEvent?
    var error: String?
}

struct LTWLeaveRoomResponse: Codable, Equatable, Sendable {
    var ok: Bool
    var applied: LTWAppliedEvent?
    var error: String?
}

struct LTWSocketEnvelope: Codable, Equatable, Sendable {
    var type: String
    var sessionId: String?
    var userUuid: String?
    var userId: String?
    var nickname: String?
    var role: String?
    var autoPauseOnJoin: Bool?
    var state: LTWRoomState?
    var expectedPositionMs: Int64?
    var nowMs: Int64?
    var t: Int64?
    var ok: Bool?
    var result: LTWControlResponse?
    var message: String?
    var roomId: String?
    var version: Int64?
    var causedBy: LTWCause?
    var track: LTWTrack?
    var queue: [LTWTrack]?
    var positionMs: Int64?
    var currentIndex: Int?
    var requestTrackStableKey: String?
    var shouldPlay: Bool?
    var stateName: String?
    var repeatMode: Int?
    var shuffleEnabled: Bool?
    var queueMutation: LTWQueueMutation?
    var clientTimeMs: Int64?
    var clientInstanceId: String?
    var clientSequence: Int64?
    var requestSequence: Int64?
}

struct LTWLeaveRoomRequest: Codable, Sendable {}

struct LTWQueueReference: Codable, Equatable, Hashable, Sendable {
    let stableKey: String
    let occurrence: Int
}

struct LTWQueueOperation: Codable, Equatable, Sendable {
    let type: String // "insert" | "remove" | "move" | "reorder"
    let target: LTWQueueReference?
    let anchor: LTWQueueReference?
    let placement: String? // "prepend" | "before" | "append"
    var track: LTWTrack?
    let order: [LTWQueueReference]?
}

struct LTWQueueMutation: Codable, Equatable, Sendable {
    let baseRoomVersion: Int64
    var operations: [LTWQueueOperation]
    let targetCurrent: LTWQueueReference?
}

struct LTWQueueMutationResult: Equatable, Sendable {
    let queue: [LTWTrack]
    let currentIndex: Int
    let currentRemoved: Bool
}

enum LTWQueueMutationApplier {
    static let maxOperations = 64
    static let maxQueueSize = 2000

    static func apply(
        roomQueue: [LTWTrack],
        roomCurrentIndex: Int,
        mutation: LTWQueueMutation
    ) -> LTWQueueMutationResult {
        guard mutation.operations.count <= maxOperations else {
            return LTWQueueMutationResult(
                queue: roomQueue,
                currentIndex: roomQueue.isEmpty ? -1 : min(max(roomCurrentIndex, 0), roomQueue.count - 1),
                currentRemoved: false
            )
        }

        var nextQueue = roomQueue
        let previousCurrent = roomQueue.indices.contains(roomCurrentIndex) ? roomQueue[roomCurrentIndex] : nil

        for op in mutation.operations {
            switch op.type {
            case "remove":
                if let target = op.target, let idx = index(of: target, in: nextQueue) {
                    nextQueue.remove(at: idx)
                }
            case "move":
                if let target = op.target, let idx = index(of: target, in: nextQueue) {
                    let moved = nextQueue.remove(at: idx)
                    let insertIdx = insertionIndex(placement: op.placement, anchor: op.anchor, in: nextQueue)
                    nextQueue.insert(moved, at: insertIdx)
                }
            case "insert":
                if let track = op.track, !track.stableKey.isEmpty, nextQueue.count < maxQueueSize {
                    let insertIdx = insertionIndex(placement: op.placement, anchor: op.anchor, in: nextQueue)
                    nextQueue.insert(track, at: insertIdx)
                }
            default:
                break
            }
        }

        if nextQueue.isEmpty {
            return LTWQueueMutationResult(queue: [], currentIndex: -1, currentRemoved: previousCurrent != nil)
        }

        let newIndex: Int
        if let prev = previousCurrent, let kept = nextQueue.firstIndex(where: { $0.stableKey == prev.stableKey }) {
            newIndex = kept
        } else if let target = mutation.targetCurrent, let idx = index(of: target, in: nextQueue) {
            newIndex = idx
        } else {
            newIndex = min(max(roomCurrentIndex, 0), nextQueue.count - 1)
        }

        let removed = previousCurrent.map { prev in !nextQueue.contains(where: { $0.stableKey == prev.stableKey }) } ?? false
        return LTWQueueMutationResult(queue: nextQueue, currentIndex: newIndex, currentRemoved: removed)
    }

    private static func index(of ref: LTWQueueReference, in queue: [LTWTrack]) -> Int? {
        guard !ref.stableKey.isEmpty, ref.occurrence >= 0 else { return nil }
        var seen = 0
        for (i, item) in queue.enumerated() where item.stableKey == ref.stableKey {
            if seen == ref.occurrence { return i }
            seen += 1
        }
        return nil
    }

    private static func insertionIndex(placement: String?, anchor: LTWQueueReference?, in queue: [LTWTrack]) -> Int {
        if placement == "prepend" { return 0 }
        if placement == "before", let anchor, let idx = index(of: anchor, in: queue) {
            return idx
        }
        return queue.count
    }
}

enum LTWControlAcknowledgement {
    /// 对齐安卓 ListenTogetherControlAcknowledgement.kt 的核心确认语义
    static func isSatisfied(
        event: LTWControlEvent,
        state: LTWRoomState?,
        committedEventId: String? = nil,
        seekDriftMs: Int64 = 1_500
    ) -> Bool {
        guard let state else { return false }
        if let mutation = event.queueMutation {
            guard let id = event.eventId, !id.isEmpty,
                  id == committedEventId,
                  state.version > mutation.baseRoomVersion else {
                return false
            }
        }
        let requested = event.type.hasPrefix("REQUEST_")
            ? String(event.type.dropFirst("REQUEST_".count))
            : event.type
        switch requested {
        case "PLAY":
            return state.playback.state == "playing"
        case "PAUSE":
            return state.playback.state == "paused"
        case "SEEK":
            guard let target = event.positionMs else { return false }
            return abs(state.playback.basePositionMs - target) <= seekDriftMs
        case "SET_TRACK":
            guard let key = event.track?.stableKey else { return false }
            return state.track?.stableKey == key
        case "SET_QUEUE":
            if event.queueMutation != nil { return true }
            guard let q = event.queue else { return false }
            return state.queue.map(\.stableKey) == q.map(\.stableKey)
        default:
            return false
        }
    }
}


enum LTWSync {
    static func shouldFollow(listener: Bool, cause: LTWCause?, userUuid: String, committed: Bool) -> Bool {
        listener || committed || cause?.type == "MEMBER_LEFT" ||
            (cause != nil && cause?.userUuid != userUuid)
    }

    static func needsReload(changed: Bool, newLinks: Bool, resolved: Bool) -> Bool {
        changed || (newLinks && !resolved)
    }

    static func pendingAfterSeek(_ pending: Double?, completed: Double?) -> Double? {
        pending == completed ? nil : pending
    }

    static func shouldSeek(_ local: Double, _ target: Double) -> Bool {
        abs(local - target) > 1.5
    }

    static func outgoing(_ type: String, host: Bool, allowed: Bool, applying: Bool) -> String? {
        guard !applying, host || allowed else { return nil }
        return host ? type : "REQUEST_" + type
    }
}
