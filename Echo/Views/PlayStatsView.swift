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
            limit: 20
        )
    }

    private func rankedSongs() async throws -> [Song] {
        let known = knownSongsById
        let ranked = PlayStatsAggregator.topSongs(
            events: filteredEvents, legacyPlayCounts: effectiveLegacyCounts,
            knownSongs: known, limit: Int.max
        )
        return ranked.compactMap { known[$0.songId] }
    }

    private var topArtists: [RankedArtistStat] {
        PlayStatsAggregator.topArtists(
            events: filteredEvents,
            legacyPlayCounts: effectiveLegacyCounts,
            knownSongs: knownSongsById,
            limit: 20
        )
    }

    private var insights: PlayInsights {
        PlayStatsAggregator.insights(
            events: filteredEvents,
            legacyPlayCounts: effectiveLegacyCounts,
            knownSongs: knownSongsById
        )
    }

    private var hourly: [HourlyPlayCount] {
        PlayStatsAggregator.hourlyDistribution(events: filteredEvents)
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
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            moodSpectrum = Self.loadMoodSpectrum()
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
        Section("24 小时节律") {
            if filteredEvents.isEmpty {
                Text("暂无时段记录")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            } else {
                Chart(hourly) { item in
                    BarMark(
                        x: .value("时段", item.hour),
                        y: .value("次数", item.count)
                    )
                    .foregroundStyle(theme.accentColor.gradient)
                    .cornerRadius(3)
                }
                .chartXAxis {
                    AxisMarks(values: [0, 6, 12, 18, 23]) { value in
                        AxisValueLabel {
                            if let hour = value.as(Int.self) {
                                Text("\(hour)时")
                            }
                        }
                    }
                }
                .frame(height: 160)
                .padding(.vertical, 6)
            }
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
                                Text("\(item.count) 次")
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
                                Text("\(item.count) 次")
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
