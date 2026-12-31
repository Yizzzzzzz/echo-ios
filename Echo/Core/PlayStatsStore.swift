import Combine
import Foundation

// MARK: - Playback Position Wrap Policy (aligns Android PlaybackPositionWrapPolicy.kt)

enum PlaybackPositionWrapPolicy {
    static let wrapToleranceSeconds: TimeInterval = 3.0

    static func hasWrapped(
        previous: TimeInterval?,
        current: TimeInterval,
        duration: TimeInterval
    ) -> Bool {
        guard duration.isFinite, duration > 0,
              let previous, previous.isFinite, current.isFinite,
              previous > current else {
            return false
        }
        let nearEnd = previous >= max(0, duration - wrapToleranceSeconds)
        let nearStart = current <= wrapToleranceSeconds
        return nearEnd && nearStart
    }
}

// MARK: - Segmented Audible Playback Stats Tracker (aligns Android PlaybackStatsTracker / PlaybackStatsOwner)

struct PlaybackStatsSnapshot: Equatable, Sendable {
    let song: Song
    let listenedSeconds: TimeInterval
    let playCountIncrement: Int
    let playedAt: Date
    let observedClearEpoch: Int
}

/// 真实出声分段计时器（对齐安卓 PlaybackStatsTracker / PlaybackStatsOwner）：
/// - 仅在真正出声播放且进度已推进时按单调墙钟流逝计时（暂停、缓冲、加载均不计）；
/// - 拖动跳过不计入时长、向后重听继续按实际流逝累计；倍速播放按实际流逝时间计；
/// - 单次播放周期内累计真实收听满 30 秒，或自然播完（且有效收听 > 0）记 1 次播放，同一周期不重复记次；
/// - 单曲循环或自然回绕开启新周期，可再次记次；
/// - 统计清空代次（clearEpoch）变化时自动丢弃跨清空边界的混合片段，防止旧数据回流。
final class PlaybackStatsTracker {
    static let periodicFlushSeconds: TimeInterval = 15.0
    static let minListenSecondsForPlayCount: TimeInterval = 30.0

    private let periodicFlushInterval: TimeInterval
    private let minListenForPlayCount: TimeInterval
    private let nowElapsed: () -> TimeInterval
    private let nowDate: () -> Date
    private let readClearEpoch: () -> Int

    private var trackingSong: Song?
    private var trackingSongKey: String?
    private var segmentStartElapsed: TimeInterval?
    private var accumulatedSeconds: TimeInterval = 0
    private var currentPlayListenedSeconds: TimeInterval = 0
    private var isPlaying = false
    private var hasCountedCurrentPlay = false
    private var progressConfirmedForCurrentSong = false
    private var lastPlaybackPosition: TimeInterval?
    private var suppressNextPositionWrap = false
    private var observedClearEpoch: Int

    init(
        periodicFlushInterval: TimeInterval = PlaybackStatsTracker.periodicFlushSeconds,
        minListenForPlayCount: TimeInterval = PlaybackStatsTracker.minListenSecondsForPlayCount,
        nowElapsed: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime },
        nowDate: @escaping () -> Date = { Date() },
        readClearEpoch: @escaping () -> Int = { 0 }
    ) {
        self.periodicFlushInterval = periodicFlushInterval
        self.minListenForPlayCount = minListenForPlayCount
        self.nowElapsed = nowElapsed
        self.nowDate = nowDate
        self.readClearEpoch = readClearEpoch
        self.observedClearEpoch = max(0, readClearEpoch())
    }

    @discardableResult
    func onSongChanged(_ song: Song?) -> PlaybackStatsSnapshot? {
        let newKey = song?.id
        if newKey == trackingSongKey {
            if let song {
                trackingSong = song
            }
            return nil
        }

        collectActiveSegment()
        let snapshot = flush(countPlay: shouldCountCurrentPlay())
        trackingSong = song
        trackingSongKey = newKey
        accumulatedSeconds = 0
        currentPlayListenedSeconds = 0
        hasCountedCurrentPlay = false
        progressConfirmedForCurrentSong = false
        lastPlaybackPosition = nil
        suppressNextPositionWrap = false
        segmentStartElapsed = nil
        return snapshot
    }

    /// 引擎出声状态变化（对齐安卓 PlaybackStatsOwner.onEnginePlayingChanged）：
    /// 停止（暂停/缓冲/加载）总是立即结束计时并结算；恢复仅在本次播放已确认推进过进度后才计时，
    /// 启动卡顿不计入时长，但中途缓冲、拖动或短暂中断恢复后继续累计。
    @discardableResult
    func onEnginePlayingChanged(isPlaying playing: Bool, progressConfirmed: Bool) -> PlaybackStatsSnapshot? {
        if playing {
            if progressConfirmed {
                progressConfirmedForCurrentSong = true
            }
            guard progressConfirmedForCurrentSong else { return nil }
            return onPlayingChanged(true)
        }
        return onPlayingChanged(false)
    }

    @discardableResult
    func onPlayingChanged(_ playing: Bool) -> PlaybackStatsSnapshot? {
        if playing == isPlaying {
            if playing {
                startActiveSegmentIfNeeded()
            }
            return nil
        }

        if playing {
            isPlaying = true
            startActiveSegmentIfNeeded()
            return nil
        }

        collectActiveSegment()
        isPlaying = false
        segmentStartElapsed = nil
        return flush(countPlay: shouldCountCurrentPlay())
    }

    @discardableResult
    func onPlaybackProgress(position: TimeInterval, duration: TimeInterval? = nil) -> PlaybackStatsSnapshot? {
        guard let song = trackingSong, position.isFinite else { return nil }
        let resolvedPosition = max(0, position)
        let previous = lastPlaybackPosition
        lastPlaybackPosition = resolvedPosition
        if suppressNextPositionWrap {
            suppressNextPositionWrap = false
            return nil
        }
        let effectiveDuration = (duration.flatMap { $0.isFinite && $0 > 0 ? $0 : nil })
            ?? (song.duration.flatMap { $0.isFinite && $0 > 0 ? $0 : nil })
            ?? 0
        if PlaybackPositionWrapPolicy.hasWrapped(previous: previous, current: resolvedPosition, duration: effectiveDuration) {
            return onTrackEnded()
        }
        return nil
    }

    @discardableResult
    func onTrackEnded() -> PlaybackStatsSnapshot? {
        collectActiveSegment()
        let snapshot = flush(countPlay: true)
        hasCountedCurrentPlay = false
        currentPlayListenedSeconds = 0
        lastPlaybackPosition = nil
        if trackingSong != nil && isPlaying {
            segmentStartElapsed = nowElapsed()
        }
        return snapshot
    }

    func onManualSeek(to position: TimeInterval) {
        lastPlaybackPosition = position.isFinite ? max(0, position) : 0
        suppressNextPositionWrap = true
    }

    func shouldFlushPeriodically() -> Bool {
        observeClearEpoch()
        guard isPlaying, trackingSong != nil, periodicFlushInterval > 0 else { return false }
        let active = activeSegmentElapsed()
        return accumulatedSeconds + active >= periodicFlushInterval
    }

    @discardableResult
    func flushPeriodic() -> PlaybackStatsSnapshot? {
        collectActiveSegment()
        return flush(countPlay: shouldCountCurrentPlay())
    }

    @discardableResult
    func flushFinal() -> PlaybackStatsSnapshot? {
        collectActiveSegment()
        return flush(countPlay: shouldCountCurrentPlay())
    }

    func observeClearEpoch() {
        let epoch = max(observedClearEpoch, max(0, readClearEpoch()))
        guard epoch != observedClearEpoch else { return }
        // 无法确定跨清空边界的分段有多少发生在清空前，重置并重新计时避免旧数据回流。
        observedClearEpoch = epoch
        accumulatedSeconds = 0
        currentPlayListenedSeconds = 0
        hasCountedCurrentPlay = false
        lastPlaybackPosition = nil
        segmentStartElapsed = (isPlaying && trackingSong != nil) ? nowElapsed() : nil
    }

    private func collectActiveSegment() {
        observeClearEpoch()
        guard isPlaying, let start = segmentStartElapsed else { return }
        let now = nowElapsed()
        if now.isFinite, start.isFinite, now > start {
            let delta = now - start
            // 防护极端异常时钟跳变
            if delta < 86_400 {
                accumulatedSeconds += delta
                currentPlayListenedSeconds += delta
            }
        }
        segmentStartElapsed = trackingSong != nil ? now : nil
    }

    private func startActiveSegmentIfNeeded() {
        observeClearEpoch()
        if trackingSong != nil && segmentStartElapsed == nil {
            segmentStartElapsed = nowElapsed()
        }
    }

    private func flush(countPlay: Bool) -> PlaybackStatsSnapshot? {
        observeClearEpoch()
        guard let song = trackingSong else { return nil }
        let listened = max(0, accumulatedSeconds)
        let increment = (countPlay && !hasCountedCurrentPlay && currentPlayListenedSeconds > 0) ? 1 : 0
        guard listened > 0 || increment > 0 else { return nil }

        accumulatedSeconds = 0
        if increment > 0 {
            hasCountedCurrentPlay = true
        }
        return PlaybackStatsSnapshot(
            song: song,
            listenedSeconds: listened,
            playCountIncrement: increment,
            playedAt: nowDate(),
            observedClearEpoch: observedClearEpoch
        )
    }

    private func activeSegmentElapsed() -> TimeInterval {
        guard let start = segmentStartElapsed else { return 0 }
        let now = nowElapsed()
        guard now.isFinite, start.isFinite, now > start else { return 0 }
        return now - start
    }

    private func shouldCountCurrentPlay() -> Bool {
        !hasCountedCurrentPlay && currentPlayListenedSeconds >= minListenForPlayCount
    }
}

// MARK: - Models & Aggregation

struct PlayEvent: Codable, Equatable, Identifiable, Sendable {
    var id: UUID = UUID()
    let songId: String
    let title: String
    let artist: String
    let playedAt: Date
    /// 旧版（1.0.6 及以前）按整首歌曲估算的时长；1.0.7 起新记录恒为 0，仅用于保留旧历史数据。
    let estimatedDuration: TimeInterval
    /// 1.0.7 起真实出声分段计时时长（秒）；旧历史记录为 nil。
    let actualDuration: TimeInterval?
    /// 1.0.7 起本条记录贡献的播放次数（0 = 仅时长分段，>=1 = 满30秒或播完记次）；旧历史记录为 nil（按 1 次计）。
    let playCountIncrement: Int?

    init(
        id: UUID = UUID(),
        songId: String,
        title: String,
        artist: String,
        playedAt: Date,
        estimatedDuration: TimeInterval,
        actualDuration: TimeInterval? = nil,
        playCountIncrement: Int? = nil
    ) {
        self.id = id
        self.songId = songId
        self.title = title
        self.artist = artist
        self.playedAt = playedAt
        self.estimatedDuration = estimatedDuration
        self.actualDuration = actualDuration
        self.playCountIncrement = playCountIncrement
    }

    /// 是否为 1.0.7 起真实出声分段统计记录（false 表示旧版本按整首估算的历史记录）。
    var isMeasured: Bool {
        actualDuration != nil || playCountIncrement != nil
    }

    /// 本条记录贡献的有效播放次数。
    var effectivePlayCount: Int {
        if let increment = playCountIncrement {
            return max(0, increment)
        }
        return 1
    }

    /// 真实出声收听时长（旧估算记录返回 0，绝不把估算值混入实测时长）。
    var measuredSeconds: TimeInterval {
        guard let actual = actualDuration, actual.isFinite, actual > 0 else { return 0 }
        return actual
    }

    /// 旧版本估算时长（1.0.7+ 实测记录返回 0）。
    var legacyEstimatedSeconds: TimeInterval {
        guard !isMeasured, estimatedDuration.isFinite, estimatedDuration > 0 else { return 0 }
        return estimatedDuration
    }
}

struct RankedSongStat: Identifiable, Equatable, Sendable {
    var id: String { songId }
    let songId: String
    let title: String
    let artist: String
    let count: Int
    /// 真实出声累计收听时长（秒）
    let actualSeconds: TimeInterval
    /// 旧版本历史估算时长（秒，仅来自 1.0.6 及以前的未实测记录）
    let estimatedSeconds: TimeInterval
    let lastPlayedAt: Date?
    let firstPlayedAt: Date?

    init(
        songId: String,
        title: String,
        artist: String,
        count: Int,
        actualSeconds: TimeInterval = 0,
        estimatedSeconds: TimeInterval = 0,
        lastPlayedAt: Date? = nil,
        firstPlayedAt: Date? = nil
    ) {
        self.songId = songId
        self.title = title
        self.artist = artist
        self.count = count
        self.actualSeconds = actualSeconds
        self.estimatedSeconds = estimatedSeconds
        self.lastPlayedAt = lastPlayedAt
        self.firstPlayedAt = firstPlayedAt
    }
}

struct RankedArtistStat: Identifiable, Equatable, Sendable {
    var id: String { artist }
    let artist: String
    let count: Int
    /// 真实出声累计收听时长（秒）
    let actualSeconds: TimeInterval
    /// 旧版本历史估算时长（秒）
    let estimatedSeconds: TimeInterval
    let lastPlayedAt: Date?
    let firstPlayedAt: Date?

    init(
        artist: String,
        count: Int,
        actualSeconds: TimeInterval = 0,
        estimatedSeconds: TimeInterval = 0,
        lastPlayedAt: Date? = nil,
        firstPlayedAt: Date? = nil
    ) {
        self.artist = artist
        self.count = count
        self.actualSeconds = actualSeconds
        self.estimatedSeconds = estimatedSeconds
        self.lastPlayedAt = lastPlayedAt
        self.firstPlayedAt = firstPlayedAt
    }
}

struct RhythmBucket: Identifiable, Equatable, Sendable {
    var id: Int { index }
    let index: Int
    /// 真实出声收听时长（秒）
    let actualSeconds: TimeInterval
    /// 旧版本估算收听时长（秒）
    let estimatedSeconds: TimeInterval
    let count: Int

    init(
        index: Int,
        actualSeconds: TimeInterval = 0,
        estimatedSeconds: TimeInterval = 0,
        count: Int
    ) {
        self.index = index
        self.actualSeconds = actualSeconds
        self.estimatedSeconds = estimatedSeconds
        self.count = count
    }
}

struct DailyPlayCount: Identifiable, Equatable, Sendable {
    var id: Date { date }
    let date: Date
    let count: Int
    let actualSeconds: TimeInterval
    let legacyEstimatedSeconds: TimeInterval

    init(
        date: Date,
        count: Int,
        actualSeconds: TimeInterval = 0,
        legacyEstimatedSeconds: TimeInterval = 0
    ) {
        self.date = date
        self.count = count
        self.actualSeconds = actualSeconds
        self.legacyEstimatedSeconds = legacyEstimatedSeconds
    }
}

struct HourlyPlayCount: Identifiable, Equatable, Sendable {
    var id: Int { hour }
    let hour: Int
    let count: Int
    let actualSeconds: TimeInterval

    init(hour: Int, count: Int, actualSeconds: TimeInterval = 0) {
        self.hour = hour
        self.count = count
        self.actualSeconds = actualSeconds
    }
}

struct PlayInsights: Equatable, Sendable {
    let favoriteArtist: String?
    let favoriteArtistCount: Int
    let peakHour: Int?
    let streakDays: Int
    let totalActualSeconds: TimeInterval
    let totalActualMinutes: Int
    let totalEstimatedMinutes: Int
    let hasLegacyEstimatedData: Bool
    let trackingSince: Date?
}

enum ReportPeriod: String, CaseIterable, Identifiable, Sendable {
    case monthly
    case yearly

    var id: String { rawValue }
    var displayName: String {
        switch self {
        case .monthly: return "本月报告"
        case .yearly: return "年度报告"
        }
    }
}

struct ListeningReport: Equatable, Sendable {
    let period: ReportPeriod
    let title: String
    let totalPlays: Int
    let activeDays: Int
    let peakHour: Int?
    let actualSeconds: TimeInterval
    let actualMinutes: Int
    let estimatedMinutes: Int
    let hasLegacyEstimatedData: Bool
    let topSongs: [RankedSongStat]
    let topArtists: [RankedArtistStat]
    let hasEnoughData: Bool
}

enum PlayStatsAggregator {
    static func roundedMinutes(_ seconds: TimeInterval) -> Int {
        Int(exactly: (max(0, seconds) / 60).rounded()) ?? 0
    }

    /// 合并 PlayEvent 与历史 playCounts，避免重复计数：对每首歌取 max(事件有效播放次数, 历史计数)。
    static func mergedSongCounts(events: [PlayEvent], legacyPlayCounts: [String: Int]) -> [String: Int] {
        var eventCounts: [String: Int] = [:]
        for event in events {
            let inc = event.effectivePlayCount
            if inc > 0 {
                eventCounts[event.songId, default: 0] += inc
            }
        }
        var merged = legacyPlayCounts
        for (songId, count) in eventCounts {
            merged[songId] = max(merged[songId] ?? 0, count)
        }
        return merged
    }

    static func totalPlays(events: [PlayEvent], legacyPlayCounts: [String: Int]) -> Int {
        mergedSongCounts(events: events, legacyPlayCounts: legacyPlayCounts).values.reduce(0, +)
    }

    static func uniqueSongCount(events: [PlayEvent], legacyPlayCounts: [String: Int]) -> Int {
        mergedSongCounts(events: events, legacyPlayCounts: legacyPlayCounts).filter { $0.value > 0 }.count
    }

    static func topSongs(
        events: [PlayEvent],
        legacyPlayCounts: [String: Int],
        knownSongs: [String: Song],
        limit: Int = 20
    ) -> [RankedSongStat] {
        let merged = mergedSongCounts(events: events, legacyPlayCounts: legacyPlayCounts)
        var latestMeta: [String: (title: String, artist: String)] = [:]
        var songActualSeconds: [String: TimeInterval] = [:]
        var songLegacySeconds: [String: TimeInterval] = [:]
        var songLastPlayed: [String: Date] = [:]
        var songFirstPlayed: [String: Date] = [:]
        for event in events {
            latestMeta[event.songId] = (event.title, event.artist)
            songActualSeconds[event.songId, default: 0] += event.measuredSeconds
            songLegacySeconds[event.songId, default: 0] += event.legacyEstimatedSeconds
            if let existing = songLastPlayed[event.songId] {
                if event.playedAt > existing { songLastPlayed[event.songId] = event.playedAt }
            } else {
                songLastPlayed[event.songId] = event.playedAt
            }
            if let existing = songFirstPlayed[event.songId] {
                if event.playedAt < existing { songFirstPlayed[event.songId] = event.playedAt }
            } else {
                songFirstPlayed[event.songId] = event.playedAt
            }
        }
        let items: [RankedSongStat] = merged.compactMap { songId, count in
            guard count > 0 else { return nil }
            let actualSeconds = songActualSeconds[songId] ?? 0
            let estimatedSeconds = songLegacySeconds[songId] ?? 0
            let lastPlayedAt = songLastPlayed[songId]
            let firstPlayedAt = songFirstPlayed[songId]
            if let song = knownSongs[songId] {
                return RankedSongStat(
                    songId: songId,
                    title: song.title,
                    artist: song.artist,
                    count: count,
                    actualSeconds: actualSeconds,
                    estimatedSeconds: estimatedSeconds,
                    lastPlayedAt: lastPlayedAt,
                    firstPlayedAt: firstPlayedAt
                )
            }
            if let meta = latestMeta[songId] {
                return RankedSongStat(
                    songId: songId,
                    title: meta.title,
                    artist: meta.artist,
                    count: count,
                    actualSeconds: actualSeconds,
                    estimatedSeconds: estimatedSeconds,
                    lastPlayedAt: lastPlayedAt,
                    firstPlayedAt: firstPlayedAt
                )
            }
            return RankedSongStat(
                songId: songId,
                title: songId,
                artist: "未知歌手",
                count: count,
                actualSeconds: actualSeconds,
                estimatedSeconds: estimatedSeconds,
                lastPlayedAt: lastPlayedAt,
                firstPlayedAt: firstPlayedAt
            )
        }
        return Array(items.sorted { lhs, rhs in
            if lhs.count != rhs.count { return lhs.count > rhs.count }
            if lhs.actualSeconds != rhs.actualSeconds { return lhs.actualSeconds > rhs.actualSeconds }
            return lhs.title.localizedStandardCompare(rhs.title) == .orderedAscending
        }.prefix(limit))
    }

    static func topArtists(
        events: [PlayEvent],
        legacyPlayCounts: [String: Int],
        knownSongs: [String: Song],
        limit: Int = 20
    ) -> [RankedArtistStat] {
        let songs = topSongs(
            events: events,
            legacyPlayCounts: legacyPlayCounts,
            knownSongs: knownSongs,
            limit: Int.max
        )
        struct ArtistAccumulator {
            var count: Int = 0
            var actualSeconds: TimeInterval = 0
            var estimatedSeconds: TimeInterval = 0
            var lastPlayedAt: Date?
            var firstPlayedAt: Date?
        }
        var artistStats: [String: ArtistAccumulator] = [:]
        for item in songs {
            let artist = item.artist.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !artist.isEmpty, artist != "未知歌手" else { continue }
            var acc = artistStats[artist] ?? ArtistAccumulator()
            acc.count += item.count
            acc.actualSeconds += item.actualSeconds
            acc.estimatedSeconds += item.estimatedSeconds
            if let itemLast = item.lastPlayedAt {
                if let existing = acc.lastPlayedAt {
                    if itemLast > existing { acc.lastPlayedAt = itemLast }
                } else {
                    acc.lastPlayedAt = itemLast
                }
            }
            if let itemFirst = item.firstPlayedAt {
                if let existing = acc.firstPlayedAt {
                    if itemFirst < existing { acc.firstPlayedAt = itemFirst }
                } else {
                    acc.firstPlayedAt = itemFirst
                }
            }
            artistStats[artist] = acc
        }
        let ranked = artistStats.map { artist, acc in
            RankedArtistStat(
                artist: artist,
                count: acc.count,
                actualSeconds: acc.actualSeconds,
                estimatedSeconds: acc.estimatedSeconds,
                lastPlayedAt: acc.lastPlayedAt,
                firstPlayedAt: acc.firstPlayedAt
            )
        }
        return Array(ranked.sorted { lhs, rhs in
            if lhs.count != rhs.count { return lhs.count > rhs.count }
            if lhs.actualSeconds != rhs.actualSeconds { return lhs.actualSeconds > rhs.actualSeconds }
            return lhs.artist.localizedStandardCompare(rhs.artist) == .orderedAscending
        }.prefix(limit))
    }

    static func dailyHeatmap(
        events: [PlayEvent],
        days: Int = 84,
        referenceDate: Date = Date(),
        calendar: Calendar = .current
    ) -> [DailyPlayCount] {
        guard days > 0 else { return [] }
        let today = calendar.startOfDay(for: referenceDate)
        var countsByDay: [Date: Int] = [:]
        var actualByDay: [Date: TimeInterval] = [:]
        var legacyByDay: [Date: TimeInterval] = [:]
        for event in events {
            let day = calendar.startOfDay(for: event.playedAt)
            countsByDay[day, default: 0] += event.effectivePlayCount
            actualByDay[day, default: 0] += event.measuredSeconds
            legacyByDay[day, default: 0] += event.legacyEstimatedSeconds
        }
        return (0..<days).reversed().compactMap { offset in
            guard let day = calendar.date(byAdding: .day, value: -offset, to: today) else { return nil }
            return DailyPlayCount(
                date: day,
                count: countsByDay[day] ?? 0,
                actualSeconds: actualByDay[day] ?? 0,
                legacyEstimatedSeconds: legacyByDay[day] ?? 0
            )
        }
    }

    static func hourlyDistribution(
        events: [PlayEvent],
        calendar: Calendar = .current
    ) -> [HourlyPlayCount] {
        var counts = Array(repeating: 0, count: 24)
        var actuals = Array(repeating: 0.0, count: 24)
        for event in events {
            let hour = calendar.component(.hour, from: event.playedAt)
            if (0..<24).contains(hour) {
                counts[hour] += event.effectivePlayCount
                actuals[hour] += event.measuredSeconds
            }
        }
        return (0..<24).map { HourlyPlayCount(hour: $0, count: counts[$0], actualSeconds: actuals[$0]) }
    }

    /// 按星期统计收听节律（周一=0 ... 周日=6；Calendar.weekday 1=周日，换算 (weekday+5)%7）。
    /// 真实时长（actualSeconds）与旧版估算时长（estimatedSeconds）严格分列。
    static func weekdayRhythm(
        events: [PlayEvent],
        calendar: Calendar = .current
    ) -> [RhythmBucket] {
        var actual = Array(repeating: 0.0, count: 7)
        var legacy = Array(repeating: 0.0, count: 7)
        var counts = Array(repeating: 0, count: 7)
        for event in events {
            let weekday = calendar.component(.weekday, from: event.playedAt)
            let index = (weekday + 5) % 7
            if (0..<7).contains(index) {
                actual[index] += event.measuredSeconds
                legacy[index] += event.legacyEstimatedSeconds
                counts[index] += event.effectivePlayCount
            }
        }
        return (0..<7).map {
            RhythmBucket(index: $0, actualSeconds: actual[$0], estimatedSeconds: legacy[$0], count: counts[$0])
        }
    }

    /// 按小时统计收听节律（0...23 时）。真实时长与旧版估算时长严格分列。
    static func hourlyRhythm(
        events: [PlayEvent],
        calendar: Calendar = .current
    ) -> [RhythmBucket] {
        var actual = Array(repeating: 0.0, count: 24)
        var legacy = Array(repeating: 0.0, count: 24)
        var counts = Array(repeating: 0, count: 24)
        for event in events {
            let hour = calendar.component(.hour, from: event.playedAt)
            if (0..<24).contains(hour) {
                actual[hour] += event.measuredSeconds
                legacy[hour] += event.legacyEstimatedSeconds
                counts[hour] += event.effectivePlayCount
            }
        }
        return (0..<24).map {
            RhythmBucket(index: $0, actualSeconds: actual[$0], estimatedSeconds: legacy[$0], count: counts[$0])
        }
    }

    static func streakDays(
        events: [PlayEvent],
        referenceDate: Date = Date(),
        calendar: Calendar = .current
    ) -> Int {
        let activeDays = Set(events.compactMap { event -> Date? in
            guard event.measuredSeconds > 0 || event.effectivePlayCount > 0 else { return nil }
            return calendar.startOfDay(for: event.playedAt)
        })
        guard !activeDays.isEmpty else { return 0 }
        let today = calendar.startOfDay(for: referenceDate)
        var cursor = today
        if !activeDays.contains(cursor) {
            guard let yesterday = calendar.date(byAdding: .day, value: -1, to: today),
                  activeDays.contains(yesterday) else {
                return 0
            }
            cursor = yesterday
        }
        var streak = 0
        while activeDays.contains(cursor) {
            streak += 1
            guard let prev = calendar.date(byAdding: .day, value: -1, to: cursor) else { break }
            cursor = prev
        }
        return streak
    }

    private static func resolvePeakHour(events: [PlayEvent], calendar: Calendar) -> Int? {
        let hours = hourlyDistribution(events: events, calendar: calendar)
        let hasActual = hours.contains { $0.actualSeconds > 0 }
        if hasActual {
            let peak = hours.max { lhs, rhs in
                if lhs.actualSeconds != rhs.actualSeconds { return lhs.actualSeconds < rhs.actualSeconds }
                if lhs.count != rhs.count { return lhs.count < rhs.count }
                return lhs.hour > rhs.hour
            }
            return (peak?.actualSeconds ?? 0) > 0 ? peak?.hour : nil
        }
        let peak = hours.max { lhs, rhs in
            if lhs.count != rhs.count { return lhs.count < rhs.count }
            return lhs.hour > rhs.hour
        }
        return (peak?.count ?? 0) > 0 ? peak?.hour : nil
    }

    static func insights(
        events: [PlayEvent],
        legacyPlayCounts: [String: Int],
        knownSongs: [String: Song],
        referenceDate: Date = Date(),
        calendar: Calendar = .current
    ) -> PlayInsights {
        let artists = topArtists(events: events, legacyPlayCounts: legacyPlayCounts, knownSongs: knownSongs, limit: 1)
        let peakHour = resolvePeakHour(events: events, calendar: calendar)
        let streak = streakDays(events: events, referenceDate: referenceDate, calendar: calendar)
        let totalActualSeconds = events.reduce(0.0) { $0 + $1.measuredSeconds }
        let totalLegacySeconds = events.reduce(0.0) { $0 + $1.legacyEstimatedSeconds }
        let hasLegacy = events.contains { !$0.isMeasured }
        let trackingSince = events.map(\.playedAt).min()
        return PlayInsights(
            favoriteArtist: artists.first?.artist,
            favoriteArtistCount: artists.first?.count ?? 0,
            peakHour: peakHour,
            streakDays: streak,
            totalActualSeconds: totalActualSeconds,
            totalActualMinutes: roundedMinutes(totalActualSeconds),
            totalEstimatedMinutes: roundedMinutes(totalLegacySeconds),
            hasLegacyEstimatedData: hasLegacy,
            trackingSince: trackingSince
        )
    }

    static func periodReport(
        events: [PlayEvent],
        legacyPlayCounts: [String: Int],
        knownSongs: [String: Song],
        period: ReportPeriod,
        referenceDate: Date = Date(),
        calendar: Calendar = .current
    ) -> ListeningReport {
        let comps = calendar.dateComponents([.year, .month], from: referenceDate)
        let year = comps.year ?? 2026
        let month = comps.month ?? 1
        let filtered = events.filter { event in
            let ec = calendar.dateComponents([.year, .month], from: event.playedAt)
            switch period {
            case .monthly:
                return ec.year == year && ec.month == month
            case .yearly:
                return ec.year == year
            }
        }

        let title: String
        switch period {
        case .monthly: title = "\(year) 年 \(month) 月听歌报告"
        case .yearly: title = "\(year) 年度听歌报告"
        }

        let activeDays = Set(filtered.compactMap { event -> Date? in
            guard event.measuredSeconds > 0 || event.effectivePlayCount > 0 else { return nil }
            return calendar.startOfDay(for: event.playedAt)
        }).count
        let peakHour = resolvePeakHour(events: filtered, calendar: calendar)
        let actualSeconds = filtered.reduce(0.0) { $0 + $1.measuredSeconds }
        let legacySeconds = filtered.reduce(0.0) { $0 + $1.legacyEstimatedSeconds }
        let hasLegacy = filtered.contains { !$0.isMeasured }

        let topSongsList = topSongs(events: filtered, legacyPlayCounts: [:], knownSongs: knownSongs, limit: 5)
        let topArtistsList = topArtists(events: filtered, legacyPlayCounts: [:], knownSongs: knownSongs, limit: 5)
        let total = filtered.reduce(0) { $0 + $1.effectivePlayCount }

        return ListeningReport(
            period: period,
            title: title,
            totalPlays: total,
            activeDays: activeDays,
            peakHour: peakHour,
            actualSeconds: actualSeconds,
            actualMinutes: roundedMinutes(actualSeconds),
            estimatedMinutes: roundedMinutes(legacySeconds),
            hasLegacyEstimatedData: hasLegacy,
            topSongs: topSongsList,
            topArtists: topArtistsList,
            hasEnoughData: total >= 3
        )
    }
}

@MainActor
final class PlayEventStore: ObservableObject {
    static let shared = PlayEventStore()
    static let maxEvents = 10_000
    private static let actualSecondsKey = "echo.stats.actualListeningSeconds"

    @Published private(set) var events: [PlayEvent] = []
    @Published private(set) var totalActualListeningSeconds: TimeInterval = 0
    /// 统计清空版本号：递增后用于阻止播放会话将清空前的累计时长与次数回写
    @Published private(set) var clearEpoch = 0
    private let fileURL: URL

    init(directory: URL? = nil) {
        let manager = FileManager.default
        let support = manager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? manager.urls(for: .documentDirectory, in: .userDomainMask).first
            ?? manager.temporaryDirectory
        let dir = directory ?? support.appendingPathComponent("Echo", isDirectory: true)
        fileURL = dir.appendingPathComponent("play_events.json")
        try? manager.createDirectory(at: dir, withIntermediateDirectories: true)
        totalActualListeningSeconds = UserDefaults.standard.double(forKey: Self.actualSecondsKey)
        load()
    }

    /// 兼容旧调用与单测的接口；1.0.7 起生产播放一律走 `recordSegment(_:)`，不再按整首歌曲写入估算时长。
    func record(song: Song, at date: Date = Date()) {
        let event = PlayEvent(
            songId: song.id,
            title: song.title,
            artist: song.artist,
            playedAt: date,
            estimatedDuration: 0,
            actualDuration: 0,
            playCountIncrement: 1
        )
        events.append(event)
        if events.count > Self.maxEvents {
            events.removeFirst(events.count - Self.maxEvents)
        }
        save()
    }

    /// 1.0.7 真实出声分段统计写入（与安卓 PlaybackStatsTracker 对齐）。
    func recordSegment(_ snapshot: PlaybackStatsSnapshot, calendar: Calendar = .current) {
        guard snapshot.observedClearEpoch == clearEpoch else { return }
        let seconds = (snapshot.listenedSeconds.isFinite && snapshot.listenedSeconds > 0) ? snapshot.listenedSeconds : 0
        let countInc = max(0, snapshot.playCountIncrement)
        guard seconds > 0 || countInc > 0 else { return }

        if seconds > 0 {
            totalActualListeningSeconds += seconds
            UserDefaults.standard.set(totalActualListeningSeconds, forKey: Self.actualSecondsKey)
        }

        // 同一首歌在同一小时内连续分段合并，保持按首/按天/按小时/按星期精确且避免存储膨胀。
        if let last = events.last,
           last.isMeasured,
           last.songId == snapshot.song.id,
           calendar.isDate(last.playedAt, equalTo: snapshot.playedAt, toGranularity: .hour) {
            let merged = PlayEvent(
                id: last.id,
                songId: last.songId,
                title: snapshot.song.title,
                artist: snapshot.song.artist,
                playedAt: max(last.playedAt, snapshot.playedAt),
                estimatedDuration: 0,
                actualDuration: last.measuredSeconds + seconds,
                playCountIncrement: last.effectivePlayCount + countInc
            )
            events[events.count - 1] = merged
        } else {
            let event = PlayEvent(
                songId: snapshot.song.id,
                title: snapshot.song.title,
                artist: snapshot.song.artist,
                playedAt: snapshot.playedAt,
                estimatedDuration: 0,
                actualDuration: seconds,
                playCountIncrement: countInc
            )
            events.append(event)
            if events.count > Self.maxEvents {
                events.removeFirst(events.count - Self.maxEvents)
            }
        }
        save()
    }

    /// 134 后台与前台真实播放时长落盘（保留供单测与兼容调用）
    func addListeningSeconds(_ seconds: TimeInterval, for songId: String) {
        guard seconds > 0, seconds.isFinite else { return }
        totalActualListeningSeconds += seconds
        UserDefaults.standard.set(totalActualListeningSeconds, forKey: Self.actualSecondsKey)
    }

    func clearAll() {
        pendingSave?.cancel()
        pendingSave = nil
        clearEpoch += 1
        events.removeAll()
        totalActualListeningSeconds = 0
        UserDefaults.standard.removeObject(forKey: Self.actualSecondsKey)
        MoodChorusStore.removeAll()
        writes.sync { [url = self.fileURL] in
            try? JSONEncoder().encode([PlayEvent]()).write(to: url, options: .atomic)
        }
    }

    func clear() {
        clearAll()
    }

    private func load() {
        guard let data = try? Data(contentsOf: fileURL),
              let decoded = try? JSONDecoder().decode([PlayEvent].self, from: data) else {
            return
        }
        events = Array(decoded.suffix(Self.maxEvents))
        let measuredSum = events.reduce(0.0) { $0 + $1.measuredSeconds }
        if measuredSum > totalActualListeningSeconds {
            totalActualListeningSeconds = measuredSum
        }
    }

    private let writes = DispatchQueue(label: "echo.events", qos: .utility)
    private var pendingSave: Task<Void, Never>?

    private func save() {
        pendingSave?.cancel()
        pendingSave = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(250)) } catch { return }
            guard let self else { return }
            self.writes.async { [snapshot = self.events, url = self.fileURL] in
                try? JSONEncoder().encode(snapshot).write(to: url, options: .atomic)
            }
        }
    }
}
