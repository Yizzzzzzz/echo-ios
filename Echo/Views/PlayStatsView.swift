import Charts
import SwiftUI
import UIKit

@MainActor
struct PlayStatsView: View {
    @EnvironmentObject private var library: LibraryStore
    @Environment(\.playSelection) private var playSelection
    @EnvironmentObject private var player: AudioPlayerManager
    @EnvironmentObject private var theme: ThemeManager
    @ObservedObject private var eventStore = PlayEventStore.shared

    @State private var rankingTab: RankingTab = .songs
    @State private var dateRange: StatsDateRange = .all
    @State private var sortMode: PlayStatsSortMode = .playCount
    @State private var rhythmMode: RhythmMode = .weekday
    @State private var selectedRhythmBucket: Int?
    @State private var chartTouchSelection: Int?
    @State private var showClearStep1 = false
    @State private var showClearStep2 = false
    @State private var showClearStep3 = false
    @State private var clearTransitionTask: Task<Void, Never>?
    @State private var moodSpectrum: [(mood: String, label: String, count: Int)] = []

    private enum StatsDateRange: String, CaseIterable, Identifiable {
        case last7Days = "近 7 天"
        case last30Days = "近 30 天"
        case all = "全部"
        var id: String { rawValue }
    }

    private enum RankingTab: String, CaseIterable, Identifiable {
        case songs = "歌曲排行"
        case artists = "歌手排行"
        var id: String { rawValue }
    }

    private enum RhythmMode: String, CaseIterable, Identifiable {
        case weekday = "星期"
        case hourly = "小时"
        var id: String { rawValue }
    }

    private enum ClearConfirmStep {
        case first, second, third
    }

    private var filteredEvents: [PlayEvent] {
        switch dateRange {
        case .all:
            return eventStore.events
        case .last7Days:
            let cutoff = Calendar.current.date(byAdding: .day, value: -7, to: Date()) ?? .distantPast
            return eventStore.events.filter { $0.playedAt >= cutoff }
        case .last30Days:
            let cutoff = Calendar.current.date(byAdding: .day, value: -30, to: Date()) ?? .distantPast
            return eventStore.events.filter { $0.playedAt >= cutoff }
        }
    }

    private var effectiveLegacyCounts: [String: Int] {
        dateRange == .all ? library.playCounts : [:]
    }

    private var knownSongsById: [String: Song] {
        var map: [String: Song] = [:]
        for song in library.favorites + library.recentlyPlayed + library.playlists.flatMap(\.songs) {
            if map[song.id] == nil {
                map[song.id] = library.displaySong(song)
            }
        }
        return map
    }

    private var totalPlays: Int {
        PlayStatsAggregator.totalPlays(events: filteredEvents, legacyPlayCounts: effectiveLegacyCounts)
    }

    private var uniqueSongs: Int {
        PlayStatsAggregator.uniqueSongCount(events: filteredEvents, legacyPlayCounts: effectiveLegacyCounts)
    }

    private var topSongs: [RankedSongStat] {
        PlayStatsAggregator.topSongs(
            events: filteredEvents,
            legacyPlayCounts: effectiveLegacyCounts,
            knownSongs: knownSongsById,
            limit: 20,
            sort: sortMode
        )
    }

    private func rankedSongs() async throws -> [Song] {
        let known = knownSongsById
        let ranked = PlayStatsAggregator.topSongs(
            events: filteredEvents, legacyPlayCounts: effectiveLegacyCounts,
            knownSongs: known, limit: Int.max, sort: sortMode
        )
        return ranked.compactMap { known[$0.songId] }
    }

    private var topArtists: [RankedArtistStat] {
        PlayStatsAggregator.topArtists(
            events: filteredEvents,
            legacyPlayCounts: effectiveLegacyCounts,
            knownSongs: knownSongsById,
            limit: 20,
            sort: sortMode
        )
    }

    private var insights: PlayInsights {
        PlayStatsAggregator.insights(
            events: filteredEvents,
            legacyPlayCounts: effectiveLegacyCounts,
            knownSongs: knownSongsById
        )
    }

    private var isSingleDay: Bool {
        guard let first = filteredEvents.first else { return false }
        let cal = Calendar.current
        return filteredEvents.allSatisfy { cal.isDate($0.playedAt, inSameDayAs: first.playedAt) }
    }

    private var effectiveRhythmMode: RhythmMode {
        isSingleDay ? .hourly : rhythmMode
    }

    private var rhythmBuckets: [RhythmBucket] {
        switch effectiveRhythmMode {
        case .weekday:
            return PlayStatsAggregator.weekdayRhythm(events: filteredEvents)
        case .hourly:
            return PlayStatsAggregator.hourlyRhythm(events: filteredEvents)
        }
    }

    private static let weekdayShortLabels = ["一", "二", "三", "四", "五", "六", "日"]
    private static let weekdayFullLabels = ["周一", "周二", "周三", "周四", "周五", "周六", "周日"]

    private func peakBucketIndex(in buckets: [RhythmBucket]) -> Int? {
        guard let peak = buckets.max(by: {
            if $0.estimatedSeconds != $1.estimatedSeconds {
                return $0.estimatedSeconds < $1.estimatedSeconds
            }
            if $0.count != $1.count {
                return $0.count < $1.count
            }
            return $0.index > $1.index
        }), peak.estimatedSeconds > 0 || peak.count > 0 else {
            return buckets.first?.index
        }
        return peak.index
    }

    private var activeRhythmBucket: RhythmBucket? {
        let buckets = rhythmBuckets
        guard !buckets.isEmpty else { return nil }
        if let selected = selectedRhythmBucket, buckets.indices.contains(selected) {
            return buckets[selected]
        }
        if let peak = peakBucketIndex(in: buckets), buckets.indices.contains(peak) {
            return buckets[peak]
        }
        return buckets.first
    }

    private func resetSelectedRhythmBucket() {
        chartTouchSelection = nil
        selectedRhythmBucket = peakBucketIndex(in: rhythmBuckets)
    }

    private var clearSummaryMessage: String {
        let allEvents = eventStore.events
        let allTotalPlays = PlayStatsAggregator.totalPlays(events: allEvents, legacyPlayCounts: library.playCounts)
        let eventCount = allEvents.count
        let estimatedMinutes = Int((allEvents.reduce(0.0) { $0 + max(0, $1.estimatedDuration) } / 60.0).rounded())
        let actualMinutes = Int((eventStore.totalActualListeningSeconds / 60.0).rounded())
        if eventStore.totalActualListeningSeconds > 0 && actualMinutes > 0 {
            return "将删除 \(allTotalPlays) 次播放记录（\(eventCount) 条详细记录，估算收听 \(estimatedMinutes) 分钟，实测收听 \(actualMinutes) 分钟）。"
        }
        return "将删除 \(allTotalPlays) 次播放记录（\(eventCount) 条详细记录，估算收听 \(estimatedMinutes) 分钟）。"
    }

    private func advanceClearStep(to next: ClearConfirmStep) {
        clearTransitionTask?.cancel()
        clearTransitionTask = Task { @MainActor in
            do { try await Task.sleep(for: .milliseconds(300)) } catch { return }
            switch next {
            case .first: showClearStep1 = true
            case .second: showClearStep2 = true
            case .third: showClearStep3 = true
            }
        }
    }

    private func performClearAllStats() {
        clearTransitionTask?.cancel()
        clearTransitionTask = nil
        eventStore.clearAll()
        player.resetPlaySessionAfterStatsClear()
        library.clearPlayCounts()
        moodSpectrum = []
        rankingTab = .songs
        dateRange = .all
        sortMode = .playCount
        rhythmMode = .weekday
        selectedRhythmBucket = nil
        chartTouchSelection = nil
    }

    private var heatmap: [DailyPlayCount] {
        let days: Int
        switch dateRange {
        case .last7Days: days = 7
        case .last30Days: days = 30
        case .all: days = 84
        }
        return PlayStatsAggregator.dailyHeatmap(events: filteredEvents, days: days)
    }

    /// 135 真实已存储的情绪色谱分布（无数据时为空，视图自动隐藏）
    private static func loadMoodSpectrum() -> [(mood: String, label: String, count: Int)] {
        let defaults = UserDefaults.standard.dictionaryRepresentation()
        var counts: [String: Int] = [:]
        for (key, value) in defaults where key.hasPrefix("echo.moodChorus.") {
            guard let data = value as? Data,
                  let record = try? JSONDecoder().decode(MoodChorusData.self, from: data),
                  let mood = record.segments.first?.mood.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
                  !mood.isEmpty else { continue }
            counts[mood, default: 0] += 1
        }
        return counts.compactMap { mood, count in
            guard let label = MoodChorusStore.localizedMoodLabel(mood) else { return nil }
            return (mood: mood, label: label, count: count)
        }.sorted { $0.count > $1.count }
    }

    var body: some View {
        List {
            Section {
                Picker("统计区间", selection: $dateRange) {
                    ForEach(StatsDateRange.allCases) { range in
                        Text(range.rawValue).tag(range)
                    }
                }
                .pickerStyle(.segmented)
            }
            summarySection
            reportEntrySection
            insightsSection
            if !moodSpectrum.isEmpty {
                moodSpectrumSection
            }
            hourlyChartSection
            heatmapSection
            rankingSection
        }
        .listStyle(.insetGrouped)
        .navigationTitle("播放统计")
        .playlistActions("歌曲排行", visible: rankingTab == .songs, load: rankedSongs)
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                Menu {
                    Picker("排序方式", selection: $sortMode) {
                        ForEach(PlayStatsSortMode.allCases) { mode in
                            Text(mode.displayName).tag(mode)
                        }
                    }
                } label: {
                    Image(systemName: "arrow.up.arrow.down")
                }
                .accessibilityLabel("排序方式")

                Button {
                    clearTransitionTask?.cancel()
                    showClearStep1 = true
                } label: {
                    Image(systemName: "trash")
                }
                .accessibilityLabel("清空统计数据")
            }
        }
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            moodSpectrum = Self.loadMoodSpectrum()
            resetSelectedRhythmBucket()
        }
        .onDisappear {
            clearTransitionTask?.cancel()
            clearTransitionTask = nil
        }
        .onChange(of: dateRange) { _, _ in
            resetSelectedRhythmBucket()
        }
        .onChange(of: effectiveRhythmMode) { _, _ in
            resetSelectedRhythmBucket()
        }
        .onChange(of: filteredEvents.count) { _, _ in
            resetSelectedRhythmBucket()
        }
        .alert("清空统计数据", isPresented: $showClearStep1) {
            Button("取消", role: .cancel) {
                clearTransitionTask?.cancel()
            }
            Button("继续") {
                advanceClearStep(to: .second)
            }
        } message: {
            Text("将删除全部播放统计数据，此操作不可恢复。确定要继续吗？")
        }
        .alert("再次确认", isPresented: $showClearStep2) {
            Button("取消", role: .cancel) {
                clearTransitionTask?.cancel()
            }
            Button("我确定") {
                advanceClearStep(to: .third)
            }
        } message: {
            Text(clearSummaryMessage)
        }
        .alert("最后确认", isPresented: $showClearStep3) {
            Button("取消", role: .cancel) {
                clearTransitionTask?.cancel()
            }
            Button("清空", role: .destructive) {
                performClearAllStats()
            }
        } message: {
            Text("删除后无法找回，确定立即清空吗？")
        }
    }

    private var moodSpectrumSection: some View {
        let total = max(1, moodSpectrum.reduce(0) { $0 + $1.count })
        return Section("情绪色谱") {
            GeometryReader { geo in
                HStack(spacing: 2) {
                    ForEach(moodSpectrum, id: \.mood) { item in
                        let width = max(8, geo.size.width * CGFloat(item.count) / CGFloat(total))
                        RoundedRectangle(cornerRadius: 4, style: .continuous)
                            .fill(MoodChorusStore.moodColor(for: item.mood, fallback: theme.accentColor))
                            .frame(width: width)
                    }
                }
            }
            .frame(height: 14)
            .padding(.vertical, 4)

            ForEach(moodSpectrum, id: \.mood) { item in
                HStack {
                    Circle()
                        .fill(MoodChorusStore.moodColor(for: item.mood, fallback: theme.accentColor))
                        .frame(width: 10, height: 10)
                    Text(item.label)
                    Spacer()
                    Text("\(item.count) 首 (\(Int((Double(item.count) / Double(total) * 100).rounded()))%)")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    private var summarySection: some View {
        Section {
            HStack(spacing: 12) {
                statTile(title: "总播放", value: "\(totalPlays)")
                statTile(title: "歌曲数", value: "\(uniqueSongs)")
                statTile(title: "歌手数", value: "\(topArtists.count)")
            }
            .padding(.vertical, 4)
        } footer: {
            if let since = insights.trackingSince {
                Text("详细时段与日历统计自 \(since.formatted(date: .abbreviated, time: .omitted)) 起记录，总次数已合并历史播放计数。")
            } else {
                Text("开始播放歌曲后，将自动记录时段节律与每日热力图。")
            }
        }
    }

    private func statTile(title: String, value: String) -> some View {
        VStack(spacing: 4) {
            Text(value)
                .font(.title2.weight(.bold).monospacedDigit())
                .foregroundStyle(theme.accentColor)
            Text(title)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 8)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    private var reportEntrySection: some View {
        Section {
            NavigationLink {
                ListeningReportView()
            } label: {
                HStack(spacing: 12) {
                    Image(systemName: "doc.richtext")
                        .font(.title3)
                        .foregroundStyle(theme.accentColor)
                        .frame(width: 32)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("月度与年度报告")
                            .font(.headline)
                        Text("回顾你的听歌数据并生成分享卡片")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(.vertical, 2)
            }
        }
    }

    private var insightsSection: some View {
        Section("听歌洞察") {
            LabeledContent("最爱歌手") {
                if let artist = insights.favoriteArtist {
                    Text("\(artist)（\(insights.favoriteArtistCount) 次）")
                } else {
                    Text("暂无数据").foregroundStyle(.secondary)
                }
            }
            LabeledContent("常听时段") {
                if let hour = insights.peakHour {
                    Text(String(format: "%02d:00 - %02d:59", hour, hour))
                } else {
                    Text("暂无数据").foregroundStyle(.secondary)
                }
            }
            LabeledContent("连续听歌") {
                Text("\(insights.streakDays) 天")
            }
            if dateRange == .all && eventStore.totalActualListeningSeconds >= 60 {
                LabeledContent("实测累计播放时长") {
                    Text("\(Int((eventStore.totalActualListeningSeconds / 60).rounded())) 分钟")
                }
            } else {
                LabeledContent("估算累计时长") {
                    Text("\(insights.totalEstimatedMinutes) 分钟")
                }
            }
        }
    }

    private var hourlyChartSection: some View {
        let mode = effectiveRhythmMode
        let buckets = rhythmBuckets
        let activeBucket = activeRhythmBucket
        return Section {
            if filteredEvents.isEmpty {
                Text("暂无节律记录")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            } else {
                if !isSingleDay {
                    Picker("节律维度", selection: $rhythmMode) {
                        ForEach(RhythmMode.allCases) { item in
                            Text(item.rawValue).tag(item)
                        }
                    }
                    .pickerStyle(.segmented)
                }

                if let activeBucket {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text(rhythmBucketLabel(for: activeBucket, mode: mode))
                            .font(.subheadline.weight(.semibold))
                        Spacer()
                        Text(Self.formatEstimatedDuration(activeBucket.estimatedSeconds))
                            .font(.subheadline.weight(.medium).monospacedDigit())
                            .foregroundStyle(theme.accentColor)
                    }
                    .padding(.top, 2)
                }

                Chart(buckets) { item in
                    BarMark(
                        x: .value(mode == .weekday ? "星期" : "时段", item.index),
                        y: .value("估算分钟", item.estimatedSeconds / 60.0)
                    )
                    .foregroundStyle(
                        activeBucket?.index == item.index
                            ? theme.accentColor
                            : theme.accentColor.opacity(0.28)
                    )
                    .cornerRadius(3)
                }
                .chartXSelection(value: $chartTouchSelection)
                .onChange(of: chartTouchSelection) { _, newValue in
                    guard let newValue else { return }
                    if rhythmBuckets.indices.contains(newValue) {
                        selectedRhythmBucket = newValue
                    }
                }
                .chartXAxis {
                    if mode == .weekday {
                        AxisMarks(values: [0, 1, 2, 3, 4, 5, 6]) { value in
                            AxisValueLabel {
                                if let idx = value.as(Int.self), Self.weekdayShortLabels.indices.contains(idx) {
                                    Text(Self.weekdayShortLabels[idx])
                                }
                            }
                        }
                    } else {
                        AxisMarks(values: [0, 6, 12, 18, 23]) { value in
                            AxisValueLabel {
                                if let hour = value.as(Int.self) {
                                    Text("\(hour)时")
                                }
                            }
                        }
                    }
                }
                .frame(height: 160)
                .padding(.vertical, 6)
            }
        } header: {
            Text("收听节律")
        } footer: {
            Text("柱高为按歌曲时长估算的收听时长")
        }
    }

    private func rhythmBucketLabel(for bucket: RhythmBucket, mode: RhythmMode) -> String {
        switch mode {
        case .weekday:
            if Self.weekdayFullLabels.indices.contains(bucket.index) {
                return Self.weekdayFullLabels[bucket.index]
            }
            return "星期"
        case .hourly:
            return String(format: "%02d:00 - %02d:59", bucket.index, bucket.index)
        }
    }

    private static func formatEstimatedDuration(_ seconds: TimeInterval) -> String {
        let clamped = max(0, seconds)
        let totalSeconds = Int(clamped.rounded())
        if totalSeconds == 0 { return "0 分钟" }
        if totalSeconds < 60 { return "\(totalSeconds) 秒" }
        let minutes = Int((clamped / 60.0).rounded())
        if minutes >= 60 {
            let hours = minutes / 60
            let remMinutes = minutes % 60
            return remMinutes == 0 ? "\(hours) 小时" : "\(hours) 小时 \(remMinutes) 分钟"
        }
        return "\(minutes) 分钟"
    }

    private func rankingMetricText(
        count: Int,
        estimatedSeconds: TimeInterval,
        lastPlayedAt: Date?,
        firstPlayedAt: Date?
    ) -> String {
        switch sortMode {
        case .playCount:
            return "\(count) 次"
        case .listenTime:
            if estimatedSeconds <= 0 { return "0 分钟" }
            if estimatedSeconds < 60 { return "<1 分钟" }
            return "\(Int((estimatedSeconds / 60.0).rounded())) 分钟"
        case .recent:
            guard let date = lastPlayedAt else { return "无记录" }
            return date.formatted(date: .numeric, time: .omitted)
        case .firstPlayed:
            guard let date = firstPlayedAt else { return "无记录" }
            return date.formatted(date: .numeric, time: .omitted)
        }
    }

    private var heatmapSection: some View {
        Section {
            let maxCount = max(heatmap.map(\.count).max() ?? 0, 1)
            let columns = Array(repeating: GridItem(.flexible(), spacing: 4), count: 12)
            LazyVGrid(columns: columns, spacing: 4) {
                ForEach(heatmap) { day in
                    RoundedRectangle(cornerRadius: 3, style: .continuous)
                        .fill(heatmapColor(count: day.count, maxCount: maxCount))
                        .frame(height: 16)
                        .accessibilityLabel("\(day.date.formatted(date: .abbreviated, time: .omitted)) 播放 \(day.count) 次")
                }
            }
            .padding(.vertical, 6)
        } header: {
            Text(heatmapTitle)
        } footer: {
            Text("颜色越深表示当日播放次数越多。")
        }
    }

    private var heatmapTitle: String {
        switch dateRange {
        case .last7Days: return "近 7 天日历热力"
        case .last30Days: return "近 30 天日历热力"
        case .all: return "近 12 周日历热力"
        }
    }

    private func heatmapColor(count: Int, maxCount: Int) -> Color {
        guard count > 0 else { return Color.secondary.opacity(0.14) }
        let ratio = Double(count) / Double(maxCount)
        let opacity = 0.25 + 0.75 * min(1, ratio)
        return theme.accentColor.opacity(opacity)
    }

    private var rankingSection: some View {
        Section {
            Picker("排行类型", selection: $rankingTab) {
                ForEach(RankingTab.allCases) { tab in
                    Text(tab.rawValue).tag(tab)
                }
            }
            .pickerStyle(.segmented)

            if rankingTab == .songs {
                if topSongs.isEmpty {
                    Text("暂无歌曲排行").foregroundStyle(.secondary)
                } else {
                    ForEach(Array(topSongs.enumerated()), id: \.element.id) { index, item in
                        Button {
                            if let song = knownSongsById[item.songId] {
                                playSelection(player, song: song, in: [song])
                            }
                        } label: {
                            HStack(spacing: 12) {
                                Text("\(index + 1)")
                                    .font(.subheadline.weight(.bold).monospacedDigit())
                                    .foregroundStyle(index < 3 ? theme.accentColor : .secondary)
                                    .frame(width: 24, alignment: .trailing)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(item.title)
                                        .font(.body)
                                        .foregroundStyle(.primary)
                                        .lineLimit(1)
                                    Text(item.artist)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                }
                                Spacer()
                                Text(rankingMetricText(
                                    count: item.count,
                                    estimatedSeconds: item.estimatedSeconds,
                                    lastPlayedAt: item.lastPlayedAt,
                                    firstPlayedAt: item.firstPlayedAt
                                ))
                                    .font(.caption.monospacedDigit())
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .buttonStyle(.plain)
                    }
                }
            } else {
                if topArtists.isEmpty {
                    Text("暂无歌手排行").foregroundStyle(.secondary)
                } else {
                    ForEach(Array(topArtists.enumerated()), id: \.element.id) { index, item in
                        Button {
                            let artistSongs = knownSongsById.values.filter {
                                $0.artist.localizedCaseInsensitiveContains(item.artist)
                            }
                            if let first = artistSongs.first {
                                playSelection(player, song: first, in: artistSongs)
                            }
                        } label: {
                            HStack(spacing: 12) {
                                Text("\(index + 1)")
                                    .font(.subheadline.weight(.bold).monospacedDigit())
                                    .foregroundStyle(index < 3 ? theme.accentColor : .secondary)
                                    .frame(width: 24, alignment: .trailing)
                                Text(item.artist)
                                    .font(.body)
                                    .foregroundStyle(.primary)
                                    .lineLimit(1)
                                Spacer()
                                Text(rankingMetricText(
                                    count: item.count,
                                    estimatedSeconds: item.estimatedSeconds,
                                    lastPlayedAt: item.lastPlayedAt,
                                    firstPlayedAt: item.firstPlayedAt
                                ))
                                    .font(.caption.monospacedDigit())
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        } header: {
            Text("听歌排行")
        }
    }
}

@MainActor
struct ListeningReportView: View {
    @EnvironmentObject private var library: LibraryStore
    @EnvironmentObject private var theme: ThemeManager
    @ObservedObject private var eventStore = PlayEventStore.shared

    @State private var period: ReportPeriod = .monthly
    @State private var renderedImage: UIImage?

    private var knownSongsById: [String: Song] {
        var map: [String: Song] = [:]
        for song in library.favorites + library.recentlyPlayed + library.playlists.flatMap(\.songs) {
            if map[song.id] == nil {
                map[song.id] = library.displaySong(song)
            }
        }
        return map
    }

    private var report: ListeningReport {
        PlayStatsAggregator.periodReport(
            events: eventStore.events,
            legacyPlayCounts: library.playCounts,
            knownSongs: knownSongsById,
            period: period
        )
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 16) {
                Picker("报告周期", selection: $period) {
                    ForEach(ReportPeriod.allCases) { item in
                        Text(item.displayName).tag(item)
                    }
                }
                .pickerStyle(.segmented)
                .padding(.horizontal)

                if !report.hasEnoughData {
                    VStack(spacing: 10) {
                        Image(systemName: "chart.bar.doc.horizontal")
                            .font(.largeTitle)
                            .foregroundStyle(.secondary)
                        Text("数据尚不足以生成完整报告")
                            .font(.headline)
                        Text("当前周期记录到 \(report.totalPlays) 次播放，至少需要 3 次播放记录以生成完整统计洞察。")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                    }
                    .padding(24)
                    .frame(maxWidth: .infinity)
                    .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                    .padding(.horizontal)
                }

                ReportShareCardView(report: report, accent: theme.accentColor)
                    .padding(.horizontal)

                if let image = renderedImage {
                    ShareLink(
                        item: Image(uiImage: image),
                        preview: SharePreview(report.title, image: Image(uiImage: image))
                    ) {
                        Label("分享报告卡片", systemImage: "square.and.arrow.up")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .padding(.horizontal)
                }
            }
            .padding(.vertical)
        }
        .background(EchoSurfaceTokens.level0.ignoresSafeArea())
        .navigationTitle("听歌报告")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { renderCard() }
        .onChange(of: period) { _, _ in renderCard() }
        .onChange(of: eventStore.events.count) { _, _ in renderCard() }
    }

    private func renderCard() {
        let card = ReportShareCardView(report: report, accent: theme.accentColor)
            .frame(width: 360)
            .padding(16)
            .background(Color(.systemBackground))
        let renderer = ImageRenderer(content: card)
        renderer.scale = UIScreen.main.scale
        renderedImage = renderer.uiImage
    }
}

private struct ReportShareCardView: View {
    let report: ListeningReport
    let accent: Color

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Echo")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(accent)
                    Text(report.title)
                        .font(.title3.weight(.bold))
                }
                Spacer()
                Image(systemName: "waveform.circle.fill")
                    .font(.title2)
                    .foregroundStyle(accent)
            }

            HStack(spacing: 12) {
                metric("播放次数", "\(report.totalPlays)")
                metric("活跃天数", "\(report.activeDays)")
                metric("估算分钟", "\(report.estimatedMinutes)")
            }

            if let hour = report.peakHour {
                Text(String(format: "最常听歌时段：%02d:00 - %02d:59", hour, hour))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            if !report.topSongs.isEmpty {
                Divider()
                Text("最常播放歌曲")
                    .font(.subheadline.weight(.semibold))
                ForEach(Array(report.topSongs.prefix(3).enumerated()), id: \.element.id) { idx, item in
                    HStack {
                        Text("\(idx + 1). \(item.title)")
                            .font(.subheadline)
                            .lineLimit(1)
                        Spacer()
                        Text("\(item.count) 次")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                }
            }

            if !report.topArtists.isEmpty {
                Divider()
                Text("最常听的歌手")
                    .font(.subheadline.weight(.semibold))
                ForEach(Array(report.topArtists.prefix(3).enumerated()), id: \.element.id) { idx, item in
                    HStack {
                        Text("\(idx + 1). \(item.artist)")
                            .font(.subheadline)
                            .lineLimit(1)
                        Spacer()
                        Text("\(item.count) 次")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
        .padding(18)
        .background(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .fill(Color(.secondarySystemGroupedBackground))
        )
    }

    private func metric(_ label: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(value)
                .font(.headline.monospacedDigit())
                .foregroundStyle(accent)
            Text(label)
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
