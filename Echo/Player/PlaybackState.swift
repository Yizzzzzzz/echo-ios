import Foundation

enum SleepTimer: Equatable {
    case deadline(Date)
    case tracks(Int)
    case endOfQueue

    func volume(at now: Date) -> Float {
        guard case .deadline(let end) = self else { return 1 }
        return Float(min(1, max(0, end.timeIntervalSince(now) / 5)))
    }

    // Only called for AVPlayerItemDidPlayToEndTime, including repeat-one loops.
    var afterNaturalEnd: SleepTimer? {
        guard case .tracks(let count) = self else { return self }
        return count > 1 ? .tracks(count - 1) : nil
    }
}

struct ShuffleHistory {
    private var ids: [String] = []

    mutating func remember(_ id: String) {
        if ids.count == 100 { ids.removeFirst() }
        ids.append(id)
    }

    mutating func previous(in queue: [Song], current: String, excluding excluded: Set<String>) -> Int? {
        while let id = ids.popLast() {
            if id != current, !excluded.contains(id), let index = queue.firstIndex(where: { $0.id == id }) {
                return index
            }
        }
        return nil
    }
}

func playbackSuccessor(in queue: [Song], current: Int, mode: PlayMode, excluding excluded: Set<String>) -> Int? {
    guard queue.indices.contains(current) else { return nil }
    switch mode {
    case .shuffle:
        return queue.indices.filter {
            queue[$0].id != queue[current].id && !excluded.contains(queue[$0].id)
        }.randomElement()
    case .sequence, .repeatOne:
        return nextPlayableIndex(queue: queue, after: current, excluding: excluded)
    }
}

/// 判断队列中当前索引之后是否仍有未排除的可播歌曲（不回绕，供定时关闭队尾判断与私人 FM 续拉使用）。
func hasPlayableAfter(in queue: [Song], current: Int, excluding excluded: Set<String>) -> Bool {
    guard queue.indices.contains(current) else { return false }
    return queue.indices.dropFirst(current + 1).contains { !excluded.contains(queue[$0].id) }
}

// Store the large queue separately so periodic checkpoints only write the cursor.
struct PlaybackCursor: Codable, Equatable {
    let songID: String
    let seconds: Double

    func restored(in queue: [Song]) -> (index: Int, time: Double)? {
        guard let index = queue.firstIndex(where: { $0.id == songID }) else { return nil }
        return (index, seconds.isFinite ? max(0, seconds) : 0)
    }
}

struct PlaybackStore {
    private let defaults = UserDefaults.standard
    private let queueURL = URL.applicationSupportDirectory.appending(path: "playback-queue.json")
    private let cursorKey = "playback.cursor"

    private static let writes = DispatchQueue(label: "echo.playback.queue", qos: .utility)

    func saveQueue(_ queue: [Song]) {
        Self.writes.async { [queueURL] in
            do {
                try FileManager.default.createDirectory(at: queueURL.deletingLastPathComponent(), withIntermediateDirectories: true)
                try JSONEncoder().encode(queue).write(to: queueURL, options: .atomic)
            } catch {
                try? FileManager.default.removeItem(at: queueURL)
            }
        }
    }

    func saveCursor(_ cursor: PlaybackCursor?) {
        if let cursor {
            defaults.set(try? JSONEncoder().encode(cursor), forKey: cursorKey)
        } else {
            defaults.removeObject(forKey: cursorKey)
        }
    }

    func restore() -> (queue: [Song], index: Int, time: Double)? {
        guard let data = defaults.data(forKey: cursorKey),
              let cursor = try? JSONDecoder().decode(PlaybackCursor.self, from: data),
              let queue = try? JSONDecoder().decode([Song].self, from: Data(contentsOf: queueURL)),
              let restored = cursor.restored(in: queue) else { return nil }
        return (queue, restored.index, restored.time)
    }
}

/// One event per failed song, after all of its candidates and backup URLs.
struct PlaybackFailureRun {
    enum Decision: Equatable {
        case stop
        case limitReached
        case skip(to: Int)
    }

    static let limit = 5
    private var failedIDs: Set<String> = []

    mutating func reset() {
        failedIDs.removeAll()
    }

    mutating func exhaustedSource(in queue: [Song], current: Int, mode: PlayMode, excluding disliked: Set<String>,
                                  enabled: Bool, wantsPlayback: Bool, privateFM: Bool, casting: Bool) -> Decision {
        guard enabled, wantsPlayback, !privateFM, !casting, mode != .repeatOne,
              queue.indices.contains(current) else { return .stop }
        failedIDs.insert(queue[current].id)
        guard failedIDs.count < Self.limit else { return .limitReached }
        // A short queue can run out sooner. Never wrap or shuffle back to a failed song.
        guard let next = playbackSuccessor(in: queue, current: current, mode: mode,
                                           excluding: disliked.union(failedIDs)) else { return .stop }
        return .skip(to: next)
    }
}

/// 只在候选耗尽后消费一次。与连续跳歌计数分开，同一首的重试不另起回合。
struct PlaybackProbeRetry {
    private var attemptedSongID: String?

    mutating func reset() {
        attemptedSongID = nil
    }

    mutating func consume(songID: String, platform: Platform, hasScripts: Bool, online: Bool,
                          wantsPlayback: Bool, listener: Bool, casting: Bool,
                          restricted: Bool, canUseLX: Bool) -> Bool {
        guard attemptedSongID != songID, hasScripts, online, wantsPlayback, !listener, !casting,
              !restricted, canUseLX, platform != .ximalaya, platform != .bilibili else { return false }
        attemptedSongID = songID
        return true
    }
}

/// 列表手势提交前，房间同步或清空操作可能已经缩短了队列。
func validSongListEdit(count: Int, offsets: IndexSet, destination: Int? = nil) -> Bool {
    guard count > 0, !offsets.isEmpty, offsets.allSatisfy((0..<count).contains) else { return false }
    return destination.map { (0...count).contains($0) } ?? true
}
