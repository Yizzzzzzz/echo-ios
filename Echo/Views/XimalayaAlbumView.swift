import SwiftUI
import UIKit

/// 喜马拉雅专辑详情页：支持按 albumId 或种子声音进入，提供专辑头、正/倒序切换、分页加载、跳集定位与续播标记。
@MainActor
struct XimalayaAlbumView: View {
    private let initialAlbumId: String?
    private let initialAlbum: XimalayaAlbumSummary?
    private let seedSong: Song?
    private let isPresentedAsSheet: Bool

    @EnvironmentObject private var player: AudioPlayerManager
    @EnvironmentObject private var theme: ThemeManager
    @Environment(\.playSelection) private var playSelection
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var resumeStore = XimalayaResumePositionStore.shared

    @State private var resolvedAlbumId: String = ""
    @State private var albumInfo: XimalayaAlbumSummary?
    @State private var tracks: [Song] = []
    @State private var currentPage = 0
    @State private var totalCount: Int?
    @State private var hasMore = false
    @State private var isAscending = true
    @State private var isLoading = true
    @State private var isLoadingMore = false
    @State private var isJumping = false
    @State private var introExpanded = false
    @State private var errorMessage: String?
    @State private var showJumpPrompt = false
    @State private var jumpEpisodeInput = ""
    @State private var jumpNotice: String?
    @State private var highlightedTrackId: String?
    @State private var pendingScrollTrackId: String?
    @State private var copiedLinkNotice = false

    private let pageSize = 30

    init(albumId: String, initialAlbum: XimalayaAlbumSummary? = nil, isPresentedAsSheet: Bool = false) {
        self.initialAlbumId = albumId
        self.initialAlbum = initialAlbum
        self.seedSong = nil
        self.isPresentedAsSheet = isPresentedAsSheet
    }

    init(seed: Song, isPresentedAsSheet: Bool = true) {
        let rawAlbumId = seed.raw["albumId"]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        self.initialAlbumId = rawAlbumId.isEmpty ? nil : rawAlbumId
        self.initialAlbum = nil
        self.seedSong = seed
        self.isPresentedAsSheet = isPresentedAsSheet
    }

    private var effectiveAlbumId: String {
        if !resolvedAlbumId.isEmpty { return resolvedAlbumId }
        if let initialAlbumId, !initialAlbumId.isEmpty { return initialAlbumId }
        return initialAlbum?.id ?? ""
    }

    private var effectiveAlbumTitle: String {
        if let title = albumInfo?.title, !title.isEmpty { return title }
        if let title = initialAlbum?.title, !title.isEmpty { return title }
        if let album = seedSong?.album, !album.isEmpty { return album }
        return "喜马拉雅专辑"
    }

    private var effectiveAnchorName: String {
        if let name = albumInfo?.anchorName, !name.isEmpty { return name }
        if let name = initialAlbum?.anchorName, !name.isEmpty { return name }
        if let artist = seedSong?.artist, !artist.isEmpty { return artist }
        return ""
    }

    private var effectiveAnchorUid: String? {
        if let uid = albumInfo?.anchorUid, !uid.isEmpty { return uid }
        if let uid = initialAlbum?.anchorUid, !uid.isEmpty { return uid }
        if let uid = seedSong?.artistId, !uid.isEmpty { return uid }
        if let uid = seedSong?.raw["anchorId"], !uid.isEmpty { return uid }
        return nil
    }

    private var effectiveCoverURL: URL? {
        albumInfo?.coverURL ?? initialAlbum?.coverURL ?? seedSong?.coverURL
    }

    private var effectiveIntro: String {
        if let intro = albumInfo?.intro, !intro.isEmpty { return intro }
        if let intro = initialAlbum?.intro, !intro.isEmpty { return intro }
        return ""
    }

    private var effectiveTotalCount: Int {
        if let totalCount, totalCount > 0 { return totalCount }
        if let count = albumInfo?.trackCount, count > 0 { return count }
        if let count = initialAlbum?.trackCount, count > 0 { return count }
        return tracks.count
    }

    private var effectiveIsPaid: Bool {
        albumInfo?.isPaid ?? initialAlbum?.isPaid ?? false
    }

    private var effectiveIsFinished: Bool {
        albumInfo?.isFinished ?? initialAlbum?.isFinished ?? false
    }

    private var shareURL: URL? {
        SongShareHelper.ximalayaAlbumURL(albumId: effectiveAlbumId)
    }

    private var sharePayload: String {
        SongShareHelper.shareText(
            title: effectiveAlbumTitle,
            subtitle: effectiveAnchorName.isEmpty ? "喜马拉雅专辑" : effectiveAnchorName,
            url: shareURL
        )
    }

    /// 查找本专辑中最近一次有续播进度的声音，供「续播」按钮使用。
    private var lastResumedTrack: Song? {
        var best: (song: Song, updatedAt: Date)?
        for track in tracks {
            if let entry = resumeStore.entry(for: track.platformId),
               XimalayaResumePolicy.usableResumePosition(saved: entry.position, duration: track.duration ?? entry.duration) != nil {
                if best == nil || entry.updatedAt > best!.updatedAt {
                    best = (track, entry.updatedAt)
                }
            }
        }
        return best?.song
    }

    var body: some View {
        Group {
            if isPresentedAsSheet {
                NavigationStack {
                    albumContent
                        .toolbar {
                            ToolbarItem(placement: .cancellationAction) {
                                Button("关闭") { dismiss() }
                            }
                        }
                }
            } else {
                albumContent
            }
        }
    }

    private var albumContent: some View {
        ScrollViewReader { scrollProxy in
            List {
                Section {
                    albumHeaderCard
                        .listRowInsets(EdgeInsets(top: 12, leading: 16, bottom: 12, trailing: 16))
                        .echoRowBackground()
                }

                Section {
                    if isLoading && tracks.isEmpty {
                        HStack(spacing: 10) {
                            ProgressView()
                            Text("正在加载专辑曲目…")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                        }
                        .padding(.vertical, 8)
                        .echoRowBackground()
                    } else if let errorMessage, tracks.isEmpty {
                        VStack(alignment: .leading, spacing: 8) {
                            Text(errorMessage)
                                .font(.subheadline)
                                .foregroundStyle(.red)
                            Button("重试") {
                                Task { await initialLoad() }
                            }
                            .buttonStyle(.echoBorderlessCapsule)
                        }
                        .padding(.vertical, 8)
                        .echoRowBackground()
                    } else if tracks.isEmpty {
                        Text("暂无专辑曲目")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .echoRowBackground()
                    } else {
                        ForEach(Array(tracks.enumerated()), id: \.element.id) { index, song in
                            trackRow(song: song, fallbackIndex: index + 1)
                                .id(song.id)
                                .echoRowBackground()
                        }

                        if hasMore {
                            HStack {
                                Spacer()
                                if isLoadingMore || isJumping {
                                    ProgressView()
                                } else {
                                    Button("加载更多曲目") {
                                        Task { await loadMore() }
                                    }
                                    .font(.subheadline.weight(.medium))
                                }
                                Spacer()
                            }
                            .padding(.vertical, 6)
                            .echoRowBackground()
                        }
                    }
                } header: {
                    HStack {
                        Text(effectiveTotalCount > 0 ? "节目列表（共 \(effectiveTotalCount) 集）" : "节目列表")
                        Spacer()
                        Text(isAscending ? "正序" : "倒序")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .listStyle(.insetGrouped)
            .echoListBackground()
            .navigationTitle(effectiveAlbumTitle)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        ShareLink(item: sharePayload) {
                            Label("分享专辑", systemImage: "square.and.arrow.up")
                        }
                        if let shareURL {
                            Button {
                                UIPasteboard.general.string = shareURL.absoluteString
                                copiedLinkNotice = true
                            } label: {
                                Label("复制专辑链接", systemImage: "link")
                            }
                        }
                    } label: {
                        Image(systemName: "square.and.arrow.up")
                    }
                    .accessibilityLabel("分享专辑")
                }
            }
            .onChange(of: pendingScrollTrackId) { _, targetId in
                guard let targetId else { return }
                withAnimation(.easeInOut(duration: 0.25)) {
                    scrollProxy.scrollTo(targetId, anchor: .center)
                }
                pendingScrollTrackId = nil
            }
            .alert("跳集定位", isPresented: $showJumpPrompt) {
                TextField(
                    effectiveTotalCount > 0 ? "输入集号（1 - \(effectiveTotalCount)）" : "输入集号（从 1 开始）",
                    text: $jumpEpisodeInput
                )
                .keyboardType(.numberPad)
                Button("取消", role: .cancel) {}
                Button("跳转") {
                    if let episode = Int(jumpEpisodeInput.trimmingCharacters(in: .whitespacesAndNewlines)) {
                        Task { await jumpToEpisode(episode) }
                    } else {
                        jumpNotice = "请输入有效的正整数集号。"
                    }
                }
            } message: {
                Text("将自动加载该集所在页面并定位到对应声音。")
            }
            .alert("提示", isPresented: Binding(
                get: { jumpNotice != nil },
                set: { if !$0 { jumpNotice = nil } }
            )) {
                Button("好", role: .cancel) { jumpNotice = nil }
            } message: {
                Text(jumpNotice ?? "")
            }
            .alert("已复制链接", isPresented: $copiedLinkNotice) {
                Button("好", role: .cancel) {}
            }
            .refreshable {
                await initialLoad()
            }
            .task {
                if tracks.isEmpty {
                    await initialLoad()
                }
            }
        }
    }

    // MARK: - Album Header Card

    private var albumHeaderCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top, spacing: 14) {
                SongArtworkView(url: effectiveCoverURL, size: 84, cornerRadius: 12)

                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 6) {
                        Text(effectiveAlbumTitle)
                            .font(.headline)
                            .foregroundStyle(.primary)
                            .lineLimit(2)
                        if effectiveIsPaid {
                            XimalayaPaidBadgeView(badge: .paid)
                        }
                    }

                    if !effectiveAnchorName.isEmpty {
                        if let uid = effectiveAnchorUid, SongShareHelper.isValidXimalayaId(uid) {
                            NavigationLink {
                                XimalayaAnchorView(
                                    uid: uid,
                                    initialAnchor: XimalayaAnchorSummary(uid: uid, nickname: effectiveAnchorName)
                                )
                            } label: {
                                HStack(spacing: 4) {
                                    Image(systemName: "person.wave.2")
                                        .font(.caption)
                                    Text(effectiveAnchorName)
                                        .font(.subheadline)
                                        .lineLimit(1)
                                    Image(systemName: "chevron.right")
                                        .font(.caption2)
                                }
                                .foregroundStyle(theme.accentColor)
                            }
                            .buttonStyle(.plain)
                        } else {
                            Text(effectiveAnchorName)
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                    }

                    let metaItems: [String] = [
                        effectiveTotalCount > 0 ? "共 \(effectiveTotalCount) 集" : nil,
                        effectiveIsFinished ? "已完结" : "连载中",
                        albumInfo?.categoryTitle ?? initialAlbum?.categoryTitle
                    ].compactMap { $0 }
                    Text(metaItems.joined(separator: " · "))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
            }

            if !effectiveIntro.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    Text(effectiveIntro)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .lineLimit(introExpanded ? nil : 3)
                    if effectiveIntro.count > 70 {
                        Button(introExpanded ? "收起简介" : "展开简介") {
                            introExpanded.toggle()
                        }
                        .font(.caption.weight(.medium))
                        .foregroundStyle(theme.accentColor)
                        .buttonStyle(.plain)
                    }
                }
            }

            HStack(spacing: 10) {
                Button {
                    if let resumeTrack = lastResumedTrack {
                        playSelection(player, song: resumeTrack, in: tracks)
                    } else if let first = tracks.first {
                        playSelection(player, song: first, in: tracks)
                    }
                } label: {
                    Label(lastResumedTrack != nil ? "继续收听" : "播放全部", systemImage: "play.fill")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(theme.onAccentColor)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 8)
                        .background(theme.accentColor, in: Capsule())
                }
                .buttonStyle(.plain)
                .disabled(tracks.isEmpty)

                Button {
                    Task { await toggleSortOrder() }
                } label: {
                    Label(isAscending ? "正序" : "倒序", systemImage: "arrow.up.arrow.down")
                        .font(.subheadline.weight(.medium))
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                        .background(Color(.tertiarySystemFill), in: Capsule())
                }
                .buttonStyle(.plain)
                .disabled(isLoading || isJumping)

                Button {
                    jumpEpisodeInput = ""
                    showJumpPrompt = true
                } label: {
                    Label("跳集", systemImage: "arrow.right.to.line")
                        .font(.subheadline.weight(.medium))
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                        .background(Color(.tertiarySystemFill), in: Capsule())
                }
                .buttonStyle(.plain)
                .disabled(isLoading || isJumping || effectiveAlbumId.isEmpty)

                Spacer(minLength: 0)
            }
        }
    }

    // MARK: - Track Row

    private func trackRow(song: Song, fallbackIndex: Int) -> some View {
        let isCurrent = player.currentSong?.id == song.id
        let isHighlighted = highlightedTrackId == song.id
        let badge = XimalayaPaidBadge.badge(for: song)
        let orderLabel = song.raw["orderNo"] ?? song.raw["index"] ?? "\(fallbackIndex)"
        let resumeEntry = resumeStore.entry(for: song.platformId)
        let resumePos = resumeEntry.flatMap {
            XimalayaResumePolicy.usableResumePosition(saved: $0.position, duration: song.duration ?? $0.duration)
        }

        return HStack(spacing: 10) {
            Button {
                playSelection(player, song: song, in: tracks)
            } label: {
                HStack(spacing: 10) {
                    Text(orderLabel)
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(isCurrent ? theme.accentColor : .secondary)
                        .frame(minWidth: 28, alignment: .trailing)

                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 6) {
                            Text(song.title)
                                .font(.body.weight(isCurrent ? .semibold : .medium))
                                .foregroundStyle(isCurrent ? theme.accentColor : .primary)
                                .lineLimit(2)
                            if let badge {
                                XimalayaPaidBadgeView(badge: badge)
                            }
                        }

                        HStack(spacing: 8) {
                            if let duration = song.duration, duration.isFinite, duration > 0 {
                                Text(XimalayaResumePolicy.formatTime(duration))
                                    .font(.caption.monospacedDigit())
                                    .foregroundStyle(.secondary)
                            }
                            if let resumePos {
                                Text(XimalayaResumePolicy.formattedProgress(position: resumePos, duration: song.duration))
                                    .font(.caption2.weight(.medium))
                                    .foregroundStyle(theme.accentColor)
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 1)
                                    .background(theme.accentColor.opacity(0.12), in: Capsule())
                            }
                        }
                    }

                    Spacer(minLength: 0)

                    if isCurrent {
                        Image(systemName: "waveform")
                            .font(.caption)
                            .foregroundStyle(theme.accentColor)
                    }
                }
                .padding(.vertical, 4)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            Menu {
                let actions = SongRowActions.playback(song, player: player, selection: playSelection)
                Button("播放（保留队列）") { actions.onPlay() }
                Button("下一首播放") { actions.onPlayNext() }
                Button("添加到当前播放列表") { actions.onAddToQueue() }
                SongActions(song: song)
            } label: {
                Image(systemName: "ellipsis")
                    .foregroundStyle(.secondary)
                    .frame(width: 30, height: 34)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel("更多操作")
        }
        .background(
            isHighlighted ? theme.accentColor.opacity(0.14) : Color.clear,
            in: RoundedRectangle(cornerRadius: 10, style: .continuous)
        )
    }

    // MARK: - Loading & Sorting & Jump

    private func initialLoad() async {
        isLoading = true
        errorMessage = nil
        let cookie = PlatformCredentialStore.shared.loadCredentialIfEnabled(for: .ximalaya)
        let client = XimalayaClient()

        var targetAlbumId = effectiveAlbumId
        if targetAlbumId.isEmpty, let seed = seedSong {
            if let info = try? await client.trackInfo(trackId: seed.platformId, cookie: cookie) {
                if let aid = info.albumId, !aid.isEmpty {
                    targetAlbumId = aid
                }
                if albumInfo == nil, let aid = info.albumId, !aid.isEmpty {
                    albumInfo = XimalayaAlbumSummary(
                        id: aid,
                        title: info.albumTitle ?? seed.album ?? "",
                        intro: info.albumDescription ?? info.transcriptText ?? "",
                        coverURL: info.albumCoverURL ?? seed.coverURL,
                        trackCount: info.albumTrackCount ?? 0,
                        anchorName: info.anchorName ?? seed.artist,
                        anchorUid: info.anchorUid ?? seed.artistId,
                        isPaid: info.albumIsPaid
                    )
                }
            }
        }
        resolvedAlbumId = targetAlbumId

        if targetAlbumId.isEmpty, let seed = seedSong {
            // 仍无 albumId 时退回种子接口
            do {
                let page = try await client.albumTracks(seedTrackId: seed.platformId, cookie: cookie)
                tracks = enrichingAlbumPaidFlag(page.tracks)
                currentPage = page.pageNum
                hasMore = page.hasMore
                totalCount = page.totalCount
            } catch {
                errorMessage = error.localizedDescription
            }
            isLoading = false
            return
        }

        async let infoTask = client.albumInfo(albumId: targetAlbumId, cookie: cookie)
        async let tracksTask = client.albumTracks(
            albumId: targetAlbumId,
            page: 1,
            pageSize: pageSize,
            ascending: isAscending,
            cookie: cookie
        )

        if let fetchedInfo = try? await infoTask {
            albumInfo = fetchedInfo
        }
        do {
            let page = try await tracksTask
            tracks = enrichingAlbumPaidFlag(page.tracks)
            currentPage = page.pageNum
            totalCount = page.totalCount ?? albumInfo?.trackCount
            hasMore = page.hasMore
        } catch {
            errorMessage = error.localizedDescription
        }
        isLoading = false
    }

    private func loadMore() async {
        guard hasMore, !isLoading, !isLoadingMore, !effectiveAlbumId.isEmpty else { return }
        isLoadingMore = true
        defer { isLoadingMore = false }
        let cookie = PlatformCredentialStore.shared.loadCredentialIfEnabled(for: .ximalaya)
        let nextPage = currentPage + 1
        do {
            let page = try await XimalayaClient().albumTracks(
                albumId: effectiveAlbumId,
                page: nextPage,
                pageSize: pageSize,
                ascending: isAscending,
                cookie: cookie
            )
            let enriched = enrichingAlbumPaidFlag(page.tracks)
            let beforeCount = tracks.count
            tracks = XimalayaDeduplicator.appendUniqueSongs(existing: tracks, incoming: enriched)
            currentPage = nextPage
            if let total = page.totalCount { totalCount = total }
            hasMore = page.hasMore && tracks.count > beforeCount
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func toggleSortOrder() async {
        let nextAscending = !isAscending
        let previousTracks = tracks
        isAscending = nextAscending
        guard !effectiveAlbumId.isEmpty else {
            tracks.reverse()
            return
        }
        isLoading = true
        errorMessage = nil
        let cookie = PlatformCredentialStore.shared.loadCredentialIfEnabled(for: .ximalaya)
        do {
            let page = try await XimalayaClient().albumTracks(
                albumId: effectiveAlbumId,
                page: 1,
                pageSize: pageSize,
                ascending: nextAscending,
                cookie: cookie
            )
            let fetched = enrichingAlbumPaidFlag(page.tracks)
            // 若接口忽略排序参数导致首尾顺序未变化，则在本地反转当前已加载列表以保持语义准确。
            if !previousTracks.isEmpty,
               fetched.count > 1,
               fetched.first?.id == previousTracks.first?.id,
               fetched.last?.id == previousTracks.last?.id {
                tracks = previousTracks.reversed()
            } else {
                tracks = fetched
                currentPage = page.pageNum
                if let total = page.totalCount { totalCount = total }
                hasMore = page.hasMore
            }
        } catch {
            tracks = previousTracks.reversed()
        }
        isLoading = false
    }

    private func jumpToEpisode(_ episode: Int) async {
        guard let plan = XimalayaEpisodeJumpPlanner.plan(
            episodeNumber: episode,
            totalCount: effectiveTotalCount > 0 ? effectiveTotalCount : nil,
            pageSize: pageSize,
            ascending: isAscending
        ) else {
            jumpNotice = effectiveTotalCount > 0
                ? "集号超出范围，请输入 1 到 \(effectiveTotalCount) 之间的数字。"
                : "请输入有效的正整数集号。"
            return
        }

        // 先检查已在当前列表中的曲目
        if let existing = matchEpisode(episode, in: tracks) {
            highlightAndScroll(to: existing.id)
            return
        }

        guard !effectiveAlbumId.isEmpty else { return }
        isJumping = true
        defer { isJumping = false }

        let cookie = PlatformCredentialStore.shared.loadCredentialIfEnabled(for: .ximalaya)
        do {
            // 若目标页仅领先当前页不多（<= 4 页），顺序补齐页码以保持列表连续；否则直接定位加载目标页。
            if plan.targetPage > currentPage && plan.targetPage - currentPage <= 4 {
                for p in (currentPage + 1)...plan.targetPage {
                    let page = try await XimalayaClient().albumTracks(
                        albumId: effectiveAlbumId,
                        page: p,
                        pageSize: pageSize,
                        ascending: isAscending,
                        cookie: cookie
                    )
                    tracks = XimalayaDeduplicator.appendUniqueSongs(
                        existing: tracks,
                        incoming: enrichingAlbumPaidFlag(page.tracks)
                    )
                    currentPage = p
                    hasMore = page.hasMore
                }
            } else {
                let page = try await XimalayaClient().albumTracks(
                    albumId: effectiveAlbumId,
                    page: plan.targetPage,
                    pageSize: pageSize,
                    ascending: isAscending,
                    cookie: cookie
                )
                tracks = enrichingAlbumPaidFlag(page.tracks)
                currentPage = plan.targetPage
                if let total = page.totalCount { totalCount = total }
                hasMore = page.hasMore
            }

            if let matched = matchEpisode(episode, in: tracks) {
                highlightAndScroll(to: matched.id)
            } else if tracks.indices.contains(plan.indexInPage) {
                highlightAndScroll(to: tracks[plan.indexInPage].id)
            } else if let first = tracks.first {
                highlightAndScroll(to: first.id)
            } else {
                jumpNotice = "未找到第 \(episode) 集。"
            }
        } catch {
            jumpNotice = "跳集失败：\(error.localizedDescription)"
        }
    }

    private func matchEpisode(_ episode: Int, in list: [Song]) -> Song? {
        let targetStr = "\(episode)"
        if let exact = list.first(where: { $0.raw["orderNo"] == targetStr || $0.raw["index"] == targetStr }) {
            return exact
        }
        return nil
    }

    private func highlightAndScroll(to trackId: String) {
        highlightedTrackId = trackId
        pendingScrollTrackId = trackId
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(2))
            if highlightedTrackId == trackId {
                highlightedTrackId = nil
            }
        }
    }

    /// 付费专辑中的曲目补充 `albumIsPaid` 以便「免费集」徽标准确显示。
    private func enrichingAlbumPaidFlag(_ list: [Song]) -> [Song] {
        guard effectiveIsPaid else { return list }
        return list.map { song in
            var raw = song.raw
            raw["albumIsPaid"] = "true"
            return Song(
                platform: song.platform,
                platformId: song.platformId,
                title: song.title,
                artist: song.artist,
                album: song.album ?? albumInfo?.title,
                coverURL: song.coverURL ?? effectiveCoverURL,
                duration: song.duration,
                raw: raw,
                artistId: song.artistId ?? effectiveAnchorUid
            )
        }
    }
}
