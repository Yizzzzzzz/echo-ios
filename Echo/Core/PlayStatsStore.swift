import Combine
import Foundation

struct PlayEvent: Codable, Equatable, Identifiable, Sendable {
    var id: UUID = UUID()
    let songId: String
    let title: String
    let artist: String
    let playedAt: Date
    let estimatedDuration: TimeInterval
}

enum PlayStatsSortMode: String, CaseIterable, Identifiable, Sendable {
    case playCount
    case listenTime
    case recent
    case firstPlayed

    var id: String { rawValue }
    var displayName: String {
        switch self {
        case .playCount: return "按播放次数"
        case .listenTime: return "按累计时长"
        case .recent: return "按最近播放"
        case .firstPlayed: return "按首次播放"
        }
    }
}

struct RankedSongStat: Identifiable, Equatable, Sendable {
    var id: String { songId }
    let songId: String
    let title: String
    let artist: String
    let count: Int
    let estimatedSeconds: TimeInterval
    let lastPlayedAt: Date?
    let firstPlayedAt: Date?

    init(
        songId: String,
        title: String,
        artist: String,
        count: Int,
        estimatedSeconds: TimeInterval = 0,
        lastPlayedAt: Date? = nil,
        firstPlayedAt: Date? = nil
    ) {
        self.songId = songId
        self.title = title
        self.artist = artist
        self.count = count
        self.estimatedSeconds = estimatedSeconds
        self.lastPlayedAt = lastPlayedAt
        self.firstPlayedAt = firstPlayedAt
    }
}

struct RankedArtistStat: Identifiable, Equatable, Sendable {
    var id: String { artist }
    let artist: String
    let count: Int
    let estimatedSeconds: TimeInterval
    let lastPlayedAt: Date?
    let firstPlayedAt: Date?

    init(
        artist: String,
        count: Int,
        estimatedSeconds: TimeInterval = 0,
        lastPlayedAt: Date? = nil,
        firstPlayedAt: Date? = nil
    ) {
        self.artist = artist
        self.count = count
        self.estimatedSeconds = estimatedSeconds
        self.lastPlayedAt = lastPlayedAt
        self.firstPlayedAt = firstPlayedAt
    }
}

struct RhythmBucket: Identifiable, Equatable, Sendable {
    var id: Int { index }
    let index: Int
    let estimatedSeconds: TimeInterval
    let count: Int
}

struct DailyPlayCount: Identifiable, Equatable, Sendable {
    var id: Date { date }
    let date: Date
    let count: Int
}

struct HourlyPlayCount: Identifiable, Equatable, Sendable {
    var id: Int { hour }
    let hour: Int
    let count: Int
}

struct PlayInsights: Equatable, Sendable {
    let favoriteArtist: String?
    let favoriteArtistCount: Int
    let peakHour: Int?
    let streakDays: Int
    let totalEstimatedMinutes: Int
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
    let estimatedMinutes: Int
    let topSongs: [RankedSongStat]
    let topArtists: [RankedArtistStat]
    let hasEnoughData: Bool
}

enum PlayStatsAggregator {
    /// 合并 PlayEvent 与历史 playCounts，避免重复计数：对每首歌取 max(事件数, 历史计数)。
    static func mergedSongCounts(events: [PlayEvent], legacyPlayCounts: [String: Int]) -> [String: Int] {
        var eventCounts: [String: Int] = [:]
        for event in events {
            eventCounts[event.songId, default: 0] += 1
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
        limit: Int = 20,
        sort: PlayStatsSortMode = .playCount
    ) -> [RankedSongStat] {
        let merged = mergedSongCounts(events: events, legacyPlayCounts: legacyPlayCounts)
        var latestMeta: [String: (title: String, artist: String)] = [:]
        var songSeconds: [String: TimeInterval] = [:]
        var songLastPlayed: [String: Date] = [:]
        var songFirstPlayed: [String: Date] = [:]
        for event in events {
            latestMeta[event.songId] = (event.title, event.artist)
            songSeconds[event.songId, default: 0] += max(0, event.estimatedDuration)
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
            let estimatedSeconds = songSeconds[songId] ?? 0
            let lastPlayedAt = songLastPlayed[songId]
            let firstPlayedAt = songFirstPlayed[songId]
            if let song = knownSongs[songId] {
                return RankedSongStat(
                    songId: songId,
                    title: song.title,
                    artist: song.artist,
                    count: count,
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
                estimatedSeconds: estimatedSeconds,
                lastPlayedAt: lastPlayedAt,
                firstPlayedAt: firstPlayedAt
            )
        }
        return Array(items.sorted { lhs, rhs in
            compareRanked(
                sort: sort,
                lhsCount: lhs.count, rhsCount: rhs.count,
                lhsSeconds: lhs.estimatedSeconds, rhsSeconds: rhs.estimatedSeconds,
                lhsLast: lhs.lastPlayedAt, rhsLast: rhs.lastPlayedAt,
                lhsFirst: lhs.firstPlayedAt, rhsFirst: rhs.firstPlayedAt,
                lhsName: lhs.title, rhsName: rhs.title
            )
        }.prefix(limit))
    }

    static func topArtists(
        events: [PlayEvent],
        legacyPlayCounts: [String: Int],
        knownSongs: [String: Song],
        limit: Int = 20,
        sort: PlayStatsSortMode = .playCount
    ) -> [RankedArtistStat] {
        let songs = topSongs(
            events: events,
            legacyPlayCounts: legacyPlayCounts,
            knownSongs: knownSongs,
            limit: Int.max,
            sort: .playCount
        )
        struct ArtistAccumulator {
            var count: Int = 0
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
                estimatedSeconds: acc.estimatedSeconds,
                lastPlayedAt: acc.lastPlayedAt,
                firstPlayedAt: acc.firstPlayedAt
            )
        }
        return Array(ranked.sorted { lhs, rhs in
            compareRanked(
                sort: sort,
                lhsCount: lhs.count, rhsCount: rhs.count,
                lhsSeconds: lhs.estimatedSeconds, rhsSeconds: rhs.estimatedSeconds,
                lhsLast: lhs.lastPlayedAt, rhsLast: rhs.lastPlayedAt,
                lhsFirst: lhs.firstPlayedAt, rhsFirst: rhs.firstPlayedAt,
                lhsName: lhs.artist, rhsName: rhs.artist
            )
        }.prefix(limit))
    }

    private static func compareRanked(
        sort: PlayStatsSortMode,
        lhsCount: Int, rhsCount: Int,
        lhsSeconds: TimeInterval, rhsSeconds: TimeInterval,
        lhsLast: Date?, rhsLast: Date?,
        lhsFirst: Date?, rhsFirst: Date?,
        lhsName: String, rhsName: String
    ) -> Bool {
        switch sort {
        case .playCount:
            if lhsCount != rhsCount { return lhsCount > rhsCount }
            return lhsName.localizedStandardCompare(rhsName) == .orderedAscending
        case .listenTime:
            if lhsSeconds != rhsSeconds { return lhsSeconds > rhsSeconds }
            if lhsCount != rhsCount { return lhsCount > rhsCount }
            return lhsName.localizedStandardCompare(rhsName) == .orderedAscending
        case .recent:
            switch (lhsLast, rhsLast) {
            case let (l?, r?):
                if l != r { return l > r }
            case (_?, nil):
                return true
            case (nil, _?):
                return false
            case (nil, nil):
                break
            }
            if lhsCount != rhsCount { return lhsCount > rhsCount }
            return lhsName.localizedStandardCompare(rhsName) == .orderedAscending
        case .firstPlayed:
            switch (lhsFirst, rhsFirst) {
            case let (l?, r?):
                if l != r { return l < r }
            case (_?, nil):
                return true
            case (nil, _?):
                return false
            case (nil, nil):
                break
            }
            if lhsCount != rhsCount { return lhsCount > rhsCount }
            return lhsName.localizedStandardCompare(rhsName) == .orderedAscending
        }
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
        for event in events {
            let day = calendar.startOfDay(for: event.playedAt)
            countsByDay[day, default: 0] += 1
        }
        return (0..<days).reversed().compactMap { offset in
            guard let day = calendar.date(byAdding: .day, value: -offset, to: today) else { return nil }
            return DailyPlayCount(date: day, count: countsByDay[day] ?? 0)
        }
    }

    static func hourlyDistribution(
        events: [PlayEvent],
        calendar: Calendar = .current
    ) -> [HourlyPlayCount] {
        var buckets = Array(repeating: 0, count: 24)
        for event in events {
            let hour = calendar.component(.hour, from: event.playedAt)
            if (0..<24).contains(hour) {
                buckets[hour] += 1
            }
        }
        return (0..<24).map { HourlyPlayCount(hour: $0, count: buckets[$0]) }
    }

    /// 按星期统计估算收听节律（周一=0 ... 周日=6；Calendar.weekday 1=周日，换算 (weekday+5)%7）。
    static func weekdayRhythm(
        events: [PlayEvent],
        calendar: Calendar = .current
    ) -> [RhythmBucket] {
        var seconds = Array(repeating: 0.0, count: 7)
        var counts = Array(repeating: 0, count: 7)
        for event in events {
            let weekday = calendar.component(.weekday, from: event.playedAt)
            let index = (weekday + 5) % 7
            if (0..<7).contains(index) {
                seconds[index] += max(0, event.estimatedDuration)
                counts[index] += 1
            }
        }
        return (0..<7).map { RhythmBucket(index: $0, estimatedSeconds: seconds[$0], count: counts[$0]) }
    }

    /// 按小时统计估算收听节律（0...23 时）。
    static func hourlyRhythm(
        events: [PlayEvent],
        calendar: Calendar = .current
    ) -> [RhythmBucket] {
        var seconds = Array(repeating: 0.0, count: 24)
        var counts = Array(repeating: 0, count: 24)
        for event in events {
            let hour = calendar.component(.hour, from: event.playedAt)
            if (0..<24).contains(hour) {
                seconds[hour] += max(0, event.estimatedDuration)
                counts[hour] += 1
            }
        }
        return (0..<24).map { RhythmBucket(index: $0, estimatedSeconds: seconds[$0], count: counts[$0]) }
    }

    static func streakDays(
        events: [PlayEvent],
        referenceDate: Date = Date(),
        calendar: Calendar = .current
    ) -> Int {
        let activeDays = Set(events.map { calendar.startOfDay(for: $0.playedAt) })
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

    static func insights(
        events: [PlayEvent],
        legacyPlayCounts: [String: Int],
        knownSongs: [String: Song],
        referenceDate: Date = Date(),
        calendar: Calendar = .current
    ) -> PlayInsights {
        let artists = topArtists(events: events, legacyPlayCounts: legacyPlayCounts, knownSongs: knownSongs, limit: 1)
        let hours = hourlyDistribution(events: events, calendar: calendar)
        let peak = hours.max(by: { $0.count < $1.count })
        let peakHour = (peak?.count ?? 0) > 0 ? peak?.hour : nil
        let streak = streakDays(events: events, referenceDate: referenceDate, calendar: calendar)
        let totalSeconds = events.reduce(0.0) { $0 + max(0, $1.estimatedDuration) }
        let trackingSince = events.map(\.playedAt).min()
        return PlayInsights(
            favoriteArtist: artists.first?.artist,
            favoriteArtistCount: artists.first?.count ?? 0,
            peakHour: peakHour,
            streakDays: streak,
            totalEstimatedMinutes: Int((totalSeconds / 60.0).rounded()),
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

        let activeDays = Set(filtered.map { calendar.startOfDay(for: $0.playedAt) }).count
        let hours = hourlyDistribution(events: filtered, calendar: calendar)
        let peak = hours.max(by: { $0.count < $1.count })
        let peakHour = (peak?.count ?? 0) > 0 ? peak?.hour : nil
        let estimatedMinutes = Int((filtered.reduce(0.0) { $0 + max(0, $1.estimatedDuration) } / 60.0).rounded())

        let topSongsList = topSongs(events: filtered, legacyPlayCounts: [:], knownSongs: knownSongs, limit: 5)
        let topArtistsList = topArtists(events: filtered, legacyPlayCounts: [:], knownSongs: knownSongs, limit: 5)
        let total = filtered.count

        return ListeningReport(
            period: period,
            title: title,
            totalPlays: total,
            activeDays: activeDays,
            peakHour: peakHour,
            estimatedMinutes: estimatedMinutes,
            topSongs: topSongsList,
            topArtists: topArtistsList,
            hasEnoughData: total >= 3
        )
    }
}

@MainActor
final class PlayEventStore: ObservableObject {
    static let shared = PlayEventStore()
    static let maxEvents = 5000
    private static let actualSecondsKey = "echo.stats.actualListeningSeconds"

    @Published private(set) var events: [PlayEvent] = []
    @Published private(set) var totalActualListeningSeconds: TimeInterval = 0
    /// 统计清空版本号：递增后用于阻止播放会话将清空前的累计时长回写
    @Published private(set) var clearEpoch = 0
    private let fileURL: URL

    init(directory: URL? = nil) {
        let manager = FileManager.default
        let support = manager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? manager.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let dir = directory ?? support.appendingPathComponent("Echo", isDirectory: true)
        fileURL = dir.appendingPathComponent("play_events.json")
        try? manager.createDirectory(at: dir, withIntermediateDirectories: true)
        totalActualListeningSeconds = UserDefaults.standard.double(forKey: Self.actualSecondsKey)
        load()
    }

    func record(song: Song, at date: Date = Date()) {
        let duration = song.duration.flatMap { $0 > 0 ? $0 : nil } ?? 180
        let event = PlayEvent(
            songId: song.id,
            title: song.title,
            artist: song.artist,
            playedAt: date,
            estimatedDuration: duration
        )
        events.append(event)
        if events.count > Self.maxEvents {
            events.removeFirst(events.count - Self.maxEvents)
        }
        save()
    }

    /// 134 后台与前台真实播放时长落盘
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
