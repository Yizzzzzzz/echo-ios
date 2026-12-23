import Foundation

/// 111 / 112 一起听协议模型与预设服务器（对齐安卓 ListenTogetherServiceAddress / protocol）
enum ListenTogetherServerPreset: String, CaseIterable, Identifiable {
    case userWorkers
    case authorLegacy
    case custom

    var id: String { rawValue }

    /// 用户自建默认服务器
    static let defaultUserWorkersURL = "https://neriplayer-ltw.b2691809956.workers.dev"
    /// 安卓代码 ListenTogetherServiceAddress.kt 中的原作者服务器
    static let authorLegacyURL = "https://neriplayer.hancat.work"

    var displayName: String {
        switch self {
        case .userWorkers: return "默认服务器（自建 Workers）"
        case .authorLegacy: return "原作者服务器（neriplayer.hancat.work）"
        case .custom: return "自定义服务器"
        }
    }

    var presetURL: String? {
        switch self {
        case .userWorkers: return Self.defaultUserWorkersURL
        case .authorLegacy: return Self.authorLegacyURL
        case .custom: return nil
        }
    }
}

struct LTWTrack: Codable, Equatable, Identifiable, Sendable {
    var id: String { stableKey }
    let stableKey: String
    let title: String
    let artist: String
    let album: String?
    let durationMs: Int64?
    let coverUrl: String?
    let channelId: String?

    init(
        stableKey: String,
        title: String,
        artist: String,
        album: String? = nil,
        durationMs: Int64? = nil,
        coverUrl: String? = nil,
        channelId: String? = nil
    ) {
        self.stableKey = stableKey
        self.title = title
        self.artist = artist
        self.album = album
        self.durationMs = durationMs
        self.coverUrl = coverUrl
        self.channelId = channelId
    }

    init(song: Song) {
        self.stableKey = song.id
        self.title = song.title
        self.artist = song.artist
        self.album = song.album
        self.durationMs = song.duration.map { Int64(($0 * 1000).rounded()) }
        self.coverUrl = song.coverURL?.absoluteString
        self.channelId = song.platform.rawValue
    }

    func toSong() -> Song {
        let parts = stableKey.split(separator: ":", maxSplits: 1).map(String.init)
        let platform = Platform(rawValue: channelId ?? parts.first ?? "") ?? .netease
        let platformId = parts.count > 1 ? parts[1] : stableKey
        return Song(
            platform: platform,
            platformId: platformId,
            title: title,
            artist: artist,
            album: album,
            coverURL: coverUrl.flatMap(URL.init(string:)),
            duration: durationMs.map { Double($0) / 1000.0 },
            raw: [:]
        )
    }
}

struct LTWMember: Codable, Equatable, Identifiable, Sendable {
    var id: String { userUuid }
    let userUuid: String
    let nickname: String
    let role: String?
    let online: Bool?
}

struct LTWPlaybackState: Codable, Equatable, Sendable {
    var state: String
    var positionMs: Int64
    var repeatMode: String?
    var shuffleEnabled: Bool?
    var updatedAtMs: Int64?
}

struct LTWRoomState: Codable, Equatable, Sendable {
    var version: Int64
    var roomId: String?
    var hostUserUuid: String?
    var allowMemberControl: Bool?
    var currentIndex: Int
    var track: LTWTrack?
    var queue: [LTWTrack]
    var members: [LTWMember]
    var playback: LTWPlaybackState

    init(
        version: Int64 = 0,
        roomId: String? = nil,
        hostUserUuid: String? = nil,
        allowMemberControl: Bool? = true,
        currentIndex: Int = -1,
        track: LTWTrack? = nil,
        queue: [LTWTrack] = [],
        members: [LTWMember] = [],
        playback: LTWPlaybackState = LTWPlaybackState(state: "paused", positionMs: 0, repeatMode: nil, shuffleEnabled: nil, updatedAtMs: nil)
    ) {
        self.version = version
        self.roomId = roomId
        self.hostUserUuid = hostUserUuid
        self.allowMemberControl = allowMemberControl
        self.currentIndex = currentIndex
        self.track = track
        self.queue = queue
        self.members = members
        self.playback = playback
    }
}

struct LTWInitialSnapshot: Codable, Equatable, Sendable {
    let queue: [LTWTrack]
    let currentIndex: Int
    let track: LTWTrack?
    let playback: LTWPlaybackState
    let allowMemberControl: Bool
}

struct LTWCreateRoomRequest: Codable, Sendable {
    let userUuid: String
    let nickname: String
    let initialSnapshot: LTWInitialSnapshot
}

struct LTWJoinRoomRequest: Codable, Sendable {
    let userUuid: String
    let nickname: String
    let memberSecret: String?
    let joinSecret: String?
}

struct LTWLeaveRoomRequest: Codable, Sendable {}

struct LTWRoomResponse: Codable, Equatable, Sendable {
    let roomId: String
    let token: String?
    let joinSecret: String?
    let memberSecret: String?
    let role: String?
    let state: LTWRoomState?
}

struct LTWStateResponse: Codable, Equatable, Sendable {
    let state: LTWRoomState?
}

struct LTWLeaveRoomResponse: Codable, Equatable, Sendable {
    let ok: Bool?
}

struct LTWControlResponse: Codable, Equatable, Sendable {
    let ok: Bool?
    let state: LTWRoomState?
    let committedEventId: String?
}

// MARK: - 112 队列变更与控制确认（简化移植 ListenTogetherQueueMutationApplier / ControlAcknowledgement）

struct LTWQueueReference: Codable, Equatable, Hashable, Sendable {
    let stableKey: String
    let occurrence: Int
}

struct LTWQueueOperation: Codable, Equatable, Sendable {
    let type: String // "insert" | "remove" | "move" | "reorder"
    let target: LTWQueueReference?
    let anchor: LTWQueueReference?
    let placement: String? // "prepend" | "before" | "append"
    let track: LTWTrack?
    let order: [LTWQueueReference]?
}

struct LTWQueueMutation: Codable, Equatable, Sendable {
    let baseRoomVersion: Int64
    let operations: [LTWQueueOperation]
    let targetCurrent: LTWQueueReference?
}

struct LTWControlEvent: Codable, Equatable, Sendable {
    let eventId: String
    let type: String // PLAY, PAUSE, SEEK, SET_TRACK, SET_QUEUE, REQUEST_PLAY, REQUEST_PAUSE, REQUEST_SEEK, REQUEST_SET_QUEUE
    let positionMs: Int64?
    let currentIndex: Int?
    let track: LTWTrack?
    let queue: [LTWTrack]?
    let queueMutation: LTWQueueMutation?
    let allowMemberControl: Bool?
}

struct LTWQueueMutationResult: Equatable, Sendable {
    let queue: [LTWTrack]
    let currentIndex: Int
    let currentRemoved: Bool
}

enum LTWQueueMutationApplier {
    static let maxOperations = 64
    static let maxQueueSize = 500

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
            guard !event.eventId.isEmpty,
                  event.eventId == committedEventId,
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
            return abs(state.playback.positionMs - target) <= seekDriftMs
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
