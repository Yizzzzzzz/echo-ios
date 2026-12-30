import Foundation

// Android LanModels.kt uses encodeDefaults=false. The legacy "next" flag
// and "seek" must both allow a track/position change.
struct LanPermissions: Codable, Equatable, Sendable {
    var playPause = true
    var seek = true
    var volume = false

    private struct Wire: Codable {
        var next: Bool?
        var playPause: Bool?
        var seek: Bool?
        var volume: Bool?
    }

    func encode(to encoder: Encoder) throws {
        try Wire(next: seek, playPause: playPause, seek: seek, volume: volume).encode(to: encoder)
    }
}

extension LanPermissions {
    init(from decoder: Decoder) throws {
        let flags = try Wire(from: decoder)
        playPause = flags.playPause ?? true
        seek = flags.next != false && flags.seek != false
        volume = flags.volume ?? false
    }
}

private func lanVolume(_ value: Float?) -> Float {
    guard let value, value.isFinite else { return 1 }
    return min(1, max(0, value))
}

struct LanMember: Codable, Equatable, Sendable, Identifiable {
    var id: String { clientId }
    var clientId: String
    var username: String
    var isAdmin: Bool = false
    var rtt: Double = 0
    var volume: Float = 1
    var ready: Bool = false
    var outputReady: Bool = false
    var receivedBytes: Int64 = 0
    var totalBytes: Int64 = 0
}

extension LanMember {
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        clientId = try c.decode(String.self, forKey: .clientId)
        username = try c.decode(String.self, forKey: .username)
        isAdmin = try c.decodeIfPresent(Bool.self, forKey: .isAdmin) ?? false
        rtt = try c.decodeIfPresent(Double.self, forKey: .rtt) ?? 0
        volume = lanVolume(try c.decodeIfPresent(Float.self, forKey: .volume))
        ready = try c.decodeIfPresent(Bool.self, forKey: .ready) ?? false
        outputReady = try c.decodeIfPresent(Bool.self, forKey: .outputReady) ?? false
        receivedBytes = try c.decodeIfPresent(Int64.self, forKey: .receivedBytes) ?? 0
        totalBytes = try c.decodeIfPresent(Int64.self, forKey: .totalBytes) ?? 0
    }
}

struct LanPlayback: Codable, Equatable, Sendable {
    var track: LTWTrack?
    var positionSeconds: Double = 0
    var playing: Bool = false
    var executeAtMs: Double = 0
    var revision: Int64 = 0
    var preparing: Bool = false
    var playAfterPreparation: Bool = false
}

extension LanPlayback {
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        track = try c.decodeIfPresent(LTWTrack.self, forKey: .track)
        positionSeconds = try c.decodeIfPresent(Double.self, forKey: .positionSeconds) ?? 0
        playing = try c.decodeIfPresent(Bool.self, forKey: .playing) ?? false
        executeAtMs = try c.decodeIfPresent(Double.self, forKey: .executeAtMs) ?? 0
        revision = try c.decodeIfPresent(Int64.self, forKey: .revision) ?? 0
        preparing = try c.decodeIfPresent(Bool.self, forKey: .preparing) ?? false
        playAfterPreparation = try c.decodeIfPresent(Bool.self, forKey: .playAfterPreparation) ?? false
    }
}

struct LanRoom: Codable, Equatable, Sendable, Identifiable {
    var id: String
    var name: String
    var members: [LanMember] = []
    var permissions: LanPermissions = LanPermissions()
    var volume: Float = 1
    var playback: LanPlayback = LanPlayback()
    var queue: LanQueueState?
}

extension LanRoom {
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        name = try c.decode(String.self, forKey: .name)
        members = try c.decodeIfPresent([LanMember].self, forKey: .members) ?? []
        permissions = try c.decodeIfPresent(LanPermissions.self, forKey: .permissions) ?? LanPermissions()
        volume = lanVolume(try c.decodeIfPresent(Float.self, forKey: .volume))
        playback = try c.decodeIfPresent(LanPlayback.self, forKey: .playback) ?? LanPlayback()
        queue = try c.decodeIfPresent(LanQueueState.self, forKey: .queue)
    }
}

struct LanAction: Codable, Equatable, Sendable {
    var type: String
    var audioSource: String
    var trackTimeSeconds: Double
    var track: LTWTrack?
}

struct LanRoomEvent: Codable, Equatable, Sendable {
    var type: String
    var clients: [LanMember] = []
    var room: LanRoom?
    var track: LTWTrack?
    var trackTimeSeconds: Double?
    var loadGeneration: Int64?
    var revision: Int64?
    var streamResource: LanStreamResource?
}

extension LanRoomEvent {
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        type = try c.decode(String.self, forKey: .type)
        clients = try c.decodeIfPresent([LanMember].self, forKey: .clients) ?? []
        room = try c.decodeIfPresent(LanRoom.self, forKey: .room)
        track = try c.decodeIfPresent(LTWTrack.self, forKey: .track)
        trackTimeSeconds = try c.decodeIfPresent(Double.self, forKey: .trackTimeSeconds)
        loadGeneration = try c.decodeIfPresent(Int64.self, forKey: .loadGeneration)
        revision = try c.decodeIfPresent(Int64.self, forKey: .revision)
        streamResource = try c.decodeIfPresent(LanStreamResource.self, forKey: .streamResource)
    }
}

struct LanFileResource: Codable, Equatable, Sendable {
    var mediaId: String
    var sha256: String
    var byteLength: Int64
    var mimeType: String
}

struct LanStreamResource: Codable, Equatable, Sendable {
    var mediaId: String
    var mimeType: String
    var byteLength: Int64?
    var presentation: LanFileResource?
    var qualityKey: String?
    var sha256: String?
}

struct LanQueueEntry: Codable, Equatable, Sendable, Identifiable {
    var id: String
    var track: LTWTrack
}

struct LanQueueState: Codable, Equatable, Sendable {
    var revision: Int64 = 0
    var entries: [LanQueueEntry] = []
    var currentId: String?
    var repeatMode: Int = 0
    var shuffleEnabled: Bool = false
}

extension LanQueueState {
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        revision = try c.decodeIfPresent(Int64.self, forKey: .revision) ?? 0
        entries = try c.decodeIfPresent([LanQueueEntry].self, forKey: .entries) ?? []
        currentId = try c.decodeIfPresent(String.self, forKey: .currentId)
        repeatMode = try c.decodeIfPresent(Int.self, forKey: .repeatMode) ?? 0
        shuffleEnabled = try c.decodeIfPresent(Bool.self, forKey: .shuffleEnabled) ?? false
    }
}

struct LanQueueEdit: Codable, Equatable, Sendable {
    var type: String
    var baseRevision: Int64 = 0
    var targetId: String?
    var anchorId: String?
    var ids: [String] = []
    var tracks: [LTWTrack] = []
    var currentIndex: Int?
    var placement: String?
    var repeatMode: Int?
    var shuffleEnabled: Bool?
    var requestId: String?
}

extension LanQueueEdit {
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        type = try c.decode(String.self, forKey: .type)
        baseRevision = try c.decodeIfPresent(Int64.self, forKey: .baseRevision) ?? 0
        targetId = try c.decodeIfPresent(String.self, forKey: .targetId)
        anchorId = try c.decodeIfPresent(String.self, forKey: .anchorId)
        ids = try c.decodeIfPresent([String].self, forKey: .ids) ?? []
        tracks = try c.decodeIfPresent([LTWTrack].self, forKey: .tracks) ?? []
        currentIndex = try c.decodeIfPresent(Int.self, forKey: .currentIndex)
        placement = try c.decodeIfPresent(String.self, forKey: .placement)
        repeatMode = try c.decodeIfPresent(Int.self, forKey: .repeatMode)
        shuffleEnabled = try c.decodeIfPresent(Bool.self, forKey: .shuffleEnabled)
        requestId = try c.decodeIfPresent(String.self, forKey: .requestId)
    }
}

struct LanQueueEditResult: Codable, Equatable, Sendable {
    var requestId: String
    var revision: Int64
    var code: String?
}

struct LanQueueChunk: Codable, Equatable, Sendable {
    var transferId: String
    var kind: String
    var index: Int
    var count: Int
    var byteLength: Int
    var data: String
}

struct LanQueueAck: Codable, Equatable, Sendable {
    var transferId: String
    var index: Int
}

struct LanSharedWordTiming: Codable, Equatable, Sendable {
    var startTimeMs: Int64
    var endTimeMs: Int64
    var charCount: Int
}

struct LanSharedLyricLine: Codable, Equatable, Sendable {
    var text: String
    var startTimeMs: Int64
    var endTimeMs: Int64
    var words: [LanSharedWordTiming]?
    var translation: String?
}

struct LanSharedPresentation: Codable, Equatable, Sendable {
    var name: String
    var artist: String
    var album: String
    var lyricOffsetMs: Int64 = 0
    var lyrics: [LanSharedLyricLine] = []
    var translations: [LanSharedLyricLine] = []
    var romanized: [LanSharedLyricLine] = []
    var cover: LanFileResource?
}

extension LanSharedPresentation {
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        name = try c.decode(String.self, forKey: .name)
        artist = try c.decode(String.self, forKey: .artist)
        album = try c.decode(String.self, forKey: .album)
        lyricOffsetMs = try c.decodeIfPresent(Int64.self, forKey: .lyricOffsetMs) ?? 0
        lyrics = try c.decodeIfPresent([LanSharedLyricLine].self, forKey: .lyrics) ?? []
        translations = try c.decodeIfPresent([LanSharedLyricLine].self, forKey: .translations) ?? []
        romanized = try c.decodeIfPresent([LanSharedLyricLine].self, forKey: .romanized) ?? []
        cover = try c.decodeIfPresent(LanFileResource.self, forKey: .cover)
    }
}

struct LanMessage: Codable, Equatable, Sendable {
    var type: String
    var protocolVersion: Int?
    var roomId: String?
    var name: String?
    var hostToken: String?
    var clientId: String?
    var room: LanRoom?
    var event: LanRoomEvent?
    var streamResource: LanStreamResource?
    var mediaId: String?
    var mediaPort: Int?
    var mediaToken: String?
    var scheduledAction: LanAction?
    var serverTimeToExecute: Double?
    var revision: Int64?
    var track: LTWTrack?
    var audioSource: String?
    var trackTimeSeconds: Double?
    var intent: String?
    var loadGeneration: Int64?
    var lastInPlaylist: Bool?
    var permissions: LanPermissions?
    var volume: Float?
    var code: String?
    var presentationResource: LanFileResource?
    var t0: Double?
    var t1: Double?
    var t2: Double?
    var probeGroupId: Int?
    var probeGroupIndex: Int?
    var clientRTT: Double?
    var clientCompensationMs: Double?
    var clientNudgeMs: Double?
    var bufferedUntilSeconds: Double?
    var queueState: LanQueueState?
    var queueEdit: LanQueueEdit?
    var queueChunk: LanQueueChunk?
    var queueAck: LanQueueAck?
    var queueRevision: Int64?
    var queueCurrentId: String?
    var completeAudio: Bool?
    var receivedBytes: Int64?
    var totalBytes: Int64?
    var queueEditResult: LanQueueEditResult?
}

extension LanStreamResource {
    var valid: Bool {
        guard UUID(uuidString: mediaId)?.uuidString.lowercased() == mediaId,
              mimeType.hasPrefix("audio/") || mimeType == "application/octet-stream",
              mimeType.utf8.count <= 128, mimeType.utf8.allSatisfy({ (32...126).contains($0) }),
              (byteLength ?? 1) > 0, (1...64).contains(qualityKey?.utf16.count ?? 1) else { return false }
        guard let sha256 else { return true }
        return LanCodec.digest(sha256) && (byteLength ?? .max) <= 1_073_741_824
    }
}

extension LanFileResource {
    var validPresentationFile: Bool {
        UUID(uuidString: mediaId)?.uuidString.lowercased() == mediaId && LanCodec.digest(sha256) &&
        (1...8_388_608).contains(byteLength) && (1...128).contains(mimeType.utf16.count)
    }
}

extension LTWTrack {
    private static let lanChannels: Set<String> = [
        "netease", "bilibili", "youtubeMusic", "local", "subsonic", "lx-tx", "lx-kg", "lx-wy", "lx-kw", "lx-mg"
    ]

    var lanKey: String {
        let suffix = channelId == "bilibili" ? subAudioId : channelId == "youtubeMusic" ? playlistContextId : nil
        return [channelId, audioId, suffix].compactMap { $0 }
            .filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }.joined(separator: ":")
    }

    var lanValid: Bool {
        Self.lanChannels.contains(channelId)
            && (channelId != "subsonic" || LanCodec.digest(audioId)) && stableKey == lanKey
            && (1...512).contains(stableKey.utf16.count) && (1...256).contains(audioId.utf16.count)
            && name.utf16.count <= 512 && artist.utf16.count <= 512 && (album?.utf16.count ?? 0) <= 512 && durationMs >= 0
    }

    // No peer-supplied URI, authorization or provider link enters the resolver.
    var lanClean: Self {
        var value = self
        value.mediaUri = nil
        value.streamUrl = nil
        value.streamUrls = []
        value.coverUrl = nil
        return value
    }

    static func lan(_ song: Song) -> Self {
        var track = Self(song: song).lanClean
        if !Self.lanChannels.contains(track.channelId) {
            track.channelId = song.platform == .bilibili ? "bilibili" : "lx-" + song.platform.sourceCode
        }
        if track.channelId == "local", let hash = song.raw["localHash"], LanCodec.digest(hash) {
            track.audioId = hash
        }
        track.stableKey = track.lanKey
        return track
    }
}
