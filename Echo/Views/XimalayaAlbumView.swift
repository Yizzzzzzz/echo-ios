import SwiftUI
import UIKit

/// 专辑头操作按钮文案与可用性（纯逻辑，供单测覆盖）：按钮必须图文并显，不得只剩图标。
enum XimalayaAlbumHeaderActions {
    static func playTitle(hasResumeCandidate: Bool) -> String {
        hasResumeCandidate ? "继续收听" : "播放全部"
    }

    static let jumpTitle = "跳集"
    static let addToLikedTitle = "添加到我喜欢"

    static func canAddToLiked(
        isLoading: Bool,
        isCollectingImport: Bool,
        albumIdEmpty: Bool,
        loadedCount: Int
    ) -> Bool {
        !isLoading && !isCollectingImport && !(albumIdEmpty && loadedCount == 0)
    }
}

/// 喜马拉雅专辑详情页：支持按 albumId 或种子声音进入，提供专辑头、正/倒序切换、分页加载、跳集定位与续播标记。
@MainActor
struct XimalayaAlbumView: View {
    private let initialAlbumId: String?
    private let initialAlbum: XimalayaAlbumSummary?
    private let seedSong: Song?
    private let isPresentedAsSheet: Bool

    @EnvironmentObject private var library: LibraryStore
    @EnvironmentObject private var player: AudioPlayerManager
    @EnvironmentObject private var theme: ThemeManager
    @Environment(\.playSelection) private var playSelection
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var resumeStore = XimalayaResumePositionStore.shared

    private enum ImportDestination {
        case localPlaylist
        case liked
    }

    @State private var resolvedAlbumId: String = ""
    @State private var albumInfo: XimalayaAlbumSummary?
    @State private var tracks: [Song] = []
    @State private var firstLoadedPage = 1
    @State private var currentPage = 0
    @State private var totalCount: Int?
    @State private var hasMore = false
    @State private var isAscending = true
    @State private var isLoading = true
    @State private var isLoadingMore = false
    @State private var isJumping = false
    @State private var isResumingCrossPage = false
    @State private var introExpanded = false
    @State private var errorMessage: String?
    @State private var showJumpPrompt = false
    @State private var jumpEpisodeInput = ""
    @State private var jumpNotice: String?
    @State private var highlightedTrackId: String?
    @State private var pendingScrollTrackId: String?
    @State private var copiedLinkNotice = false
    @State private var showLargeAlbumChoice = false
    @State private var pendingImportDestination: ImportDestination = .localPlaylist
    @State private var importTask: Task<Void, Never>?
    @State private var isCollectingImport = false
    @State private var importProgressLoaded = 0
    @State private var importProgressTotal: Int?
    @State private var collectedTracksForPicker: [Song] = []
    @State private var showPlaylistPicker = false
    @State private var newPlaylistName = ""
    @State private var toastMessage = ""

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

    private var isAlbumFavorited: Bool {
        library.isFavoriteXimalayaAlbum(effectiveAlbumId)
    }

    private var favoriteAlbumSnapshot: FavoriteXimalayaAlbum {
        FavoriteXimalayaAlbum(
            albumId: effectiveAlbumId,
            title: effectiveAlbumTitle,
            coverURL: effectiveCoverURL,
            anchorName: effectiveAnchorName,
            trackCount: effectiveTotalCount
        )
    }

    private var albumMetadataEnrichment: XimalayaAlbumMetadataEnrichment {
        XimalayaAlbumMetadataEnrichment(
            albumId: effectiveAlbumId,
            albumTitle: effectiveAlbumTitle,
            anchorName: effectiveAnchorName,
            anchorUid: effectiveAnchorUid,
            coverURL: effectiveCoverURL,
            albumIsPaid: effectiveIsPaid
        )
    }

    /// 查找本专辑中最近一次有续播进度的声音（支持跨页未加载分集），供「继续收听」按钮使用。
    private var lastResumedCandidate: XimalayaAlbumResumeCandidate? {
        resumeStore.latestResumableTrack(forAlbumId: effectiveAlbumId, loadedTracks: tracks)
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
                        ForEach(songRows(tracks)) { entry in
                            let index = entry.id.index
                            let song = entry.item
                            trackRow(song: song, listIndex: index)
                                .id(entry.id)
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
                        Button {
                            Task { await toggleSortOrder() }
                        } label: {
                            Label(isAscending ? "正序" : "倒序", systemImage: "arrow.up.arrow.down")
                                .font(.caption.weight(.medium))
                                .lineLimit(1)
                                .fixedSize()
                        }
                        .buttonStyle(.plain)
                        .foregroundStyle(theme.accentColor)
                        .disabled(isLoading || isJumping)
                    }
                    .textCase(nil)
                }
            }
            .overlay(alignment: .bottomTrailing) {
                PlayingSongLocator(target: SongListRowID.target(in: tracks, currentID: player.currentSong?.id),
                                   proxy: scrollProxy)
                    .padding(.bottom, isCollectingImport || !toastMessage.isEmpty ? 60 : 0)
            }
            .listStyle(.insetGrouped)
            .echoListBackground()
            .navigationTitle(effectiveAlbumTitle)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItemGroup(placement: .topBarTrailing) {
                    if !effectiveAlbumId.isEmpty {
                        Button {
                            toggleFavoriteAlbum()
                        } label: {
                            Image(systemName: isAlbumFavorited ? "bookmark.fill" : "bookmark")
                                .foregroundStyle(isAlbumFavorited ? theme.accentColor : .primary)
                        }
                        .accessibilityLabel(isAlbumFavorited ? "取消收藏专辑" : "收藏专辑")
                    }

                    Menu {
                        if !effectiveAlbumId.isEmpty {
                            Button {
                                toggleFavoriteAlbum()
                            } label: {
                                Label(
                                    isAlbumFavorited ? "取消收藏专辑" : "收藏专辑",
                                    systemImage: isAlbumFavorited ? "bookmark.slash" : "bookmark"
                                )
                            }
                        }
                        Button {
                            beginImportFlow(destination: .localPlaylist)
                        } label: {
                            Label("添加到本地歌单", systemImage: "text.badge.plus")
                        }
                        .disabled(isLoading || (effectiveAlbumId.isEmpty && tracks.isEmpty) || isCollectingImport)

                        Button {
                            beginImportFlow(destination: .liked)
                        } label: {
                            Label(XimalayaAlbumHeaderActions.addToLikedTitle, systemImage: "heart")
                        }
                        .disabled(!XimalayaAlbumHeaderActions.canAddToLiked(
                            isLoading: isLoading,
                            isCollectingImport: isCollectingImport,
                            albumIdEmpty: effectiveAlbumId.isEmpty,
                            loadedCount: tracks.count
                        ))

                        Divider()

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
                        Image(systemName: "ellipsis.circle")
                    }
                    .accessibilityLabel("专辑更多操作")
                }
            }
            .overlay(alignment: .bottom) {
                VStack(spacing: 8) {
                    if isCollectingImport {
                        HStack(spacing: 10) {
                            ProgressView()
                            Text(importProgressText)
                                .font(.subheadline)
                                .lineLimit(2)
                            Spacer(minLength: 4)
                            Button("取消") {
                                importTask?.cancel()
                            }
                            .font(.subheadline.weight(.semibold))
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 12)
                        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                        .padding(.horizontal, 16)
                    } else if !toastMessage.isEmpty {
                        Text(toastMessage)
                            .font(.subheadline)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 10)
                            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                            .padding(.horizontal, 16)
                            .allowsHitTesting(false)
                            .task(id: toastMessage) {
                                try? await Task.sleep(for: .seconds(3))
                                if !Task.isCancelled { toastMessage = "" }
                            }
                    }
                }
                .padding(.bottom, 12)
            }
            .confirmationDialog(
                "专辑共 \(effectiveTotalCount) 集，请选择导入范围",
                isPresented: $showLargeAlbumChoice,
                titleVisibility: .visible
            ) {
                if !tracks.isEmpty {
                    Button("仅导入当前已加载的 \(tracks.count) 集") {
                        finishImportWithLoadedTracks(destination: pendingImportDestination)
                    }
                }
                Button("分批拉取最多 \(XimalayaImportStrategy.maxBatchImportCap) 集") {
                    startPaginatedImport(
                        destination: pendingImportDestination,
                        maxCount: XimalayaImportStrategy.maxBatchImportCap
                    )
                }
                Button("取消", role: .cancel) {}
            } message: {
                Text("为避免连续分页请求触发喜马拉雅频控，超长专辑建议仅导入已加载分集或限额分批拉取。")
            }
            .sheet(isPresented: $showPlaylistPicker, onDismiss: { collectedTracksForPicker = [] }) {
                importPlaylistPickerSheet
            }
            .onDisappear {
                importTask?.cancel()
                importTask = nil
            }
            .onChange(of: pendingScrollTrackId) { _, targetId in
                guard let targetId else { return }
                pendingScrollTrackId = nil
                guard let row = SongListRowID.target(in: tracks, currentID: targetId) else { return }
                withAnimation(.easeInOut(duration: 0.25)) {
                    scrollProxy.scrollTo(row, anchor: .center)
                }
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

            // 专辑头操作：播放全部/继续收听、跳集、添加到我喜欢均图文并显（显式 Image+Text，
            // 避免 Label 在宽度受压或继承样式下只剩图标）；窄屏时「添加到我喜欢」换行，不挤掉文字。
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 10) {
                    playAllButton
                    jumpButton
                    addToLikedButton
                }
                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 10) {
                        playAllButton
                        jumpButton
                    }
                    addToLikedButton
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    /// 胶囊按钮图文标签：图标与文字并排且文字不压缩，保证按钮始终显示文字而非纯图标。
    private func headerCapsuleLabel(title: String, systemImage: String, weight: Font.Weight) -> some View {
        HStack(spacing: 5) {
            Image(systemName: systemImage)
            Text(title)
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
        }
        .font(.subheadline.weight(weight))
    }

    private var playAllButton: some View {
        let title = XimalayaAlbumHeaderActions.playTitle(hasResumeCandidate: lastResumedCandidate != nil)
        return Button {
            if let candidate = lastResumedCandidate {
                if let loadedSong = candidate.loadedSong {
                    playSelection(player, song: loadedSong, in: tracks)
                } else {
                    Task { await resumeCrossPageTrack(candidate) }
                }
            } else if let first = tracks.first {
                playSelection(player, song: first, in: tracks)
            }
        } label: {
            headerCapsuleLabel(title: title, systemImage: "play.fill", weight: .semibold)
                .foregroundStyle(theme.onAccentColor)
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .background(theme.accentColor, in: Capsule())
        }
        .buttonStyle(.plain)
        .disabled((tracks.isEmpty && lastResumedCandidate == nil) || isResumingCrossPage)
        .accessibilityLabel(title)
    }

    private var jumpButton: some View {
        Button {
            jumpEpisodeInput = ""
            showJumpPrompt = true
        } label: {
            headerCapsuleLabel(
                title: XimalayaAlbumHeaderActions.jumpTitle,
                systemImage: "arrow.right.to.line",
                weight: .medium
            )
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(Color(.tertiarySystemFill), in: Capsule())
        }
        .buttonStyle(.plain)
        .disabled(isLoading || isJumping || effectiveAlbumId.isEmpty)
        .accessibilityLabel(XimalayaAlbumHeaderActions.jumpTitle)
    }

    private var addToLikedButton: some View {
        Button {
            beginImportFlow(destination: .liked)
        } label: {
            headerCapsuleLabel(
                title: XimalayaAlbumHeaderActions.addToLikedTitle,
                systemImage: "heart",
                weight: .medium
            )
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(Color(.tertiarySystemFill), in: Capsule())
        }
        .buttonStyle(.plain)
        .disabled(!XimalayaAlbumHeaderActions.canAddToLiked(
            isLoading: isLoading,
            isCollectingImport: isCollectingImport,
            albumIdEmpty: effectiveAlbumId.isEmpty,
            loadedCount: tracks.count
        ))
        .accessibilityLabel(XimalayaAlbumHeaderActions.addToLikedTitle)
    }

    // MARK: - Track Row

    private func trackRow(song: Song, listIndex: Int) -> some View {
        let isCurrent = player.currentSong?.id == song.id
        let isHighlighted = highlightedTrackId == song.id
        let badge = XimalayaPaidBadge.badge(for: song)
        let orderLabel = XimalayaEpisodeJumpPlanner.displayEpisodeLabel(
            for: song,
            indexInList: listIndex,
            firstLoadedPage: firstLoadedPage,
            pageSize: pageSize,
            totalCount: effectiveTotalCount > 0 ? effectiveTotalCount : nil,
            ascending: isAscending
        )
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
                firstLoadedPage = max(1, page.pageNum)
                currentPage = max(1, page.pageNum)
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
            firstLoadedPage = max(1, page.pageNum)
            currentPage = max(1, page.pageNum)
            totalCount = page.totalCount ?? albumInfo?.trackCount
            hasMore = page.hasMore
        } catch {
            errorMessage = error.localizedDescription
        }
        isLoading = false
    }

    private func resumeCrossPageTrack(_ candidate: XimalayaAlbumResumeCandidate) async {
        guard !isResumingCrossPage else { return }
        isResumingCrossPage = true
        defer { isResumingCrossPage = false }

        let cookie = PlatformCredentialStore.shared.loadCredentialIfEnabled(for: .ximalaya)
        let entry = candidate.entry
        var resumedSong: Song?

        if let info = try? await XimalayaClient().trackInfo(trackId: candidate.trackId, cookie: cookie) {
            var raw: [String: String] = [
                "trackId": candidate.trackId,
                "albumId": info.albumId ?? entry.albumId ?? effectiveAlbumId,
                "anchorId": info.anchorUid ?? entry.artistId ?? effectiveAnchorUid ?? "",
                "isPaid": info.isPaid ? "true" : "false",
                "isVipFree": info.isVipFree ? "true" : "false",
                "paidStatus": "known"
            ]
            if effectiveIsPaid || info.albumIsPaid {
                raw["albumIsPaid"] = "true"
            }
            let title = info.title.isEmpty ? (entry.trackTitle ?? "声音 \(candidate.trackId)") : info.title
            let artist = info.anchorName ?? entry.artistName ?? effectiveAnchorName
            let albumTitle = info.albumTitle ?? entry.albumTitle ?? effectiveAlbumTitle
            if !albumTitle.isEmpty { raw["albumName"] = albumTitle }
            resumedSong = Song(
                platform: .ximalaya,
                platformId: candidate.trackId,
                title: title,
                artist: artist,
                album: albumTitle.isEmpty ? nil : albumTitle,
                coverURL: info.coverURL ?? entry.coverURL ?? effectiveCoverURL,
                duration: info.duration ?? entry.duration,
                raw: raw,
                artistId: info.anchorUid ?? entry.artistId ?? effectiveAnchorUid
            )
        } else {
            // 离线或详情接口暂时不可用时，使用本机保存的最小曲目元数据直接续播。
            let resolvedAlbumId = entry.albumId ?? effectiveAlbumId
            var raw: [String: String] = [
                "trackId": candidate.trackId,
                "albumId": resolvedAlbumId,
                "anchorId": entry.artistId ?? effectiveAnchorUid ?? ""
            ]
            let albumTitle = entry.albumTitle ?? effectiveAlbumTitle
            if !albumTitle.isEmpty { raw["albumName"] = albumTitle }
            resumedSong = Song(
                platform: .ximalaya,
                platformId: candidate.trackId,
                title: entry.trackTitle ?? "声音 \(candidate.trackId)",
                artist: entry.artistName ?? effectiveAnchorName,
                album: albumTitle.isEmpty ? nil : albumTitle,
                coverURL: entry.coverURL ?? effectiveCoverURL,
                duration: entry.duration,
                raw: raw,
                artistId: entry.artistId ?? effectiveAnchorUid
            )
        }

        if let song = resumedSong {
            playSelection(player, song: song, in: [song])
        }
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
            tracks = previousTracks.reversed()
            firstLoadedPage = 1
            currentPage = 1
            hasMore = false
            return
        }
        isLoading = true
        errorMessage = nil
        let cookie = PlatformCredentialStore.shared.loadCredentialIfEnabled(for: .ximalaya)
        let fetchResult: Result<XimalayaAlbumTracksPage, Error>
        do {
            let page = try await XimalayaClient().albumTracks(
                albumId: effectiveAlbumId,
                page: 1,
                pageSize: pageSize,
                ascending: nextAscending,
                cookie: cookie
            )
            let enrichedPage = XimalayaAlbumTracksPage(
                tracks: enrichingAlbumPaidFlag(page.tracks),
                pageNum: page.pageNum,
                pageSize: page.pageSize,
                hasMore: page.hasMore,
                totalCount: page.totalCount,
                maxPageId: page.maxPageId
            )
            fetchResult = .success(enrichedPage)
        } catch {
            fetchResult = .failure(error)
        }

        let resolved = XimalayaAlbumSortResolver.resolve(
            previousTracks: previousTracks,
            previousTotalCount: totalCount,
            fetchedPage: fetchResult
        )
        tracks = resolved.tracks
        firstLoadedPage = resolved.firstLoadedPage
        currentPage = resolved.currentPage
        hasMore = resolved.hasMore
        totalCount = resolved.totalCount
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
            // 若目标页仅领先当前页不多（<= 4 页）且起点连续，顺序补齐页码以保持列表连续；否则直接定位加载目标页。
            if plan.targetPage >= firstLoadedPage && plan.targetPage > currentPage && plan.targetPage - currentPage <= 4 {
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
                firstLoadedPage = plan.targetPage
                currentPage = plan.targetPage
                if let total = page.totalCount { totalCount = total }
                hasMore = page.hasMore
            }

            if let matched = matchEpisode(episode, in: tracks) {
                highlightAndScroll(to: matched.id)
            } else if let targetIndex = XimalayaEpisodeJumpPlanner.targetIndexInLoadedTracks(
                plan: plan,
                firstLoadedPage: firstLoadedPage,
                pageSize: pageSize,
                loadedCount: tracks.count
            ) {
                highlightAndScroll(to: tracks[targetIndex].id)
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

    // MARK: - Favorite Album & Local Playlist Import

    private var importProgressText: String {
        if let total = importProgressTotal, total > 0 {
            return "正在拉取分集（\(importProgressLoaded) / \(total)）…"
        }
        return "正在拉取分集（已加载 \(importProgressLoaded) 集）…"
    }

    private func toggleFavoriteAlbum() {
        guard !effectiveAlbumId.isEmpty else { return }
        let nowFavorited = library.toggleFavoriteXimalayaAlbum(favoriteAlbumSnapshot)
        toastMessage = nowFavorited ? "已收藏专辑（可在「我的 → 收藏 → 歌单」直达）" : "已取消收藏专辑"
    }

    private func beginImportFlow(destination: ImportDestination) {
        guard !isLoading, !isCollectingImport else { return }
        toastMessage = ""
        if effectiveAlbumId.isEmpty {
            finishImportWithLoadedTracks(destination: destination)
            return
        }
        switch XimalayaImportStrategy.decide(totalCount: effectiveTotalCount, loadedCount: tracks.count) {
        case .fetchAll(let limit):
            startPaginatedImport(destination: destination, maxCount: limit)
        case .promptChoice:
            pendingImportDestination = destination
            showLargeAlbumChoice = true
        }
    }

    private func finishImportWithLoadedTracks(destination: ImportDestination) {
        let enrichment = albumMetadataEnrichment
        let prepared = XimalayaDeduplicator.appendUniqueSongs(
            existing: [],
            incoming: tracks.map { enrichment.enrich($0) }
        )
        guard !prepared.isEmpty else {
            toastMessage = "当前暂无可导入的声音"
            return
        }
        deliverCollectedTracks(prepared, destination: destination, truncatedByCap: false)
    }

    private func startPaginatedImport(destination: ImportDestination, maxCount: Int) {
        let albumId = effectiveAlbumId
        guard !albumId.isEmpty else {
            finishImportWithLoadedTracks(destination: destination)
            return
        }
        let enrichment = albumMetadataEnrichment
        let expected = effectiveTotalCount > 0 ? effectiveTotalCount : nil
        let cookie = PlatformCredentialStore.shared.loadCredentialIfEnabled(for: .ximalaya)

        importTask?.cancel()
        isCollectingImport = true
        importProgressLoaded = 0
        importProgressTotal = expected.map { min($0, maxCount) }

        importTask = Task {
            defer {
                isCollectingImport = false
                importTask = nil
            }
            do {
                let result = try await XimalayaAlbumTrackCollector.collect(
                    maxCount: maxCount,
                    pageSize: XimalayaImportStrategy.pageSize,
                    throttleNanoseconds: XimalayaImportStrategy.throttleNanoseconds,
                    metadata: enrichment,
                    expectedTotal: expected,
                    onProgress: { loaded, total in
                        await MainActor.run {
                            importProgressLoaded = loaded
                            if let total { importProgressTotal = total }
                        }
                    },
                    fetchPage: { page, size in
                        try await XimalayaClient().albumTracks(
                            albumId: albumId,
                            page: page,
                            pageSize: size,
                            ascending: true,
                            cookie: cookie
                        )
                    }
                )
                guard !Task.isCancelled else { return }
                guard !result.tracks.isEmpty else {
                    toastMessage = "专辑内暂无可添加的声音"
                    return
                }
                deliverCollectedTracks(result.tracks, destination: destination, truncatedByCap: result.truncatedByCap)
            } catch is CancellationError {
                toastMessage = "已取消拉取专辑分集"
            } catch {
                toastMessage = error.localizedDescription
            }
        }
    }

    private func deliverCollectedTracks(
        _ tracksToAdd: [Song],
        destination: ImportDestination,
        truncatedByCap: Bool
    ) {
        switch destination {
        case .liked:
            do {
                let count = try library.addSongs(tracksToAdd, to: .liked)
                let capNote = truncatedByCap ? "（已按上限截断至 \(tracksToAdd.count) 集）" : ""
                toastMessage = count == 0 ? "所选声音已全部在「我喜欢」中" : "已添加 \(count) 集到「我喜欢」\(capNote)"
            } catch {
                toastMessage = error.localizedDescription
            }
        case .localPlaylist:
            collectedTracksForPicker = tracksToAdd
            newPlaylistName = effectiveAlbumTitle
            showPlaylistPicker = true
        }
    }

    private var importPlaylistPickerSheet: some View {
        NavigationStack {
            List {
                Section("新建本地歌单") {
                    TextField("歌单名称", text: $newPlaylistName)
                    Button("创建并添加 \(collectedTracksForPicker.count) 集") {
                        let trimmed = newPlaylistName.trimmingCharacters(in: .whitespacesAndNewlines)
                        commitImportToLocalPlaylist(
                            target: .create(name: trimmed, source: nil),
                            targetName: trimmed,
                            coverURL: effectiveCoverURL
                        )
                    }
                    .disabled(newPlaylistName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }

                Section("添加到已有歌单") {
                    Button("我喜欢") {
                        commitImportToLocalPlaylist(target: .liked, targetName: "我喜欢", coverURL: nil)
                    }
                    ForEach(library.playlists) { list in
                        Button("\(list.name)（\(list.songs.count) 首）") {
                            commitImportToLocalPlaylist(target: .playlist(list.id), targetName: list.name, coverURL: nil)
                        }
                    }
                }
            }
            .navigationTitle("导入 \(collectedTracksForPicker.count) 集声音")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { showPlaylistPicker = false }
                }
            }
        }
    }

    private func commitImportToLocalPlaylist(
        target: LibraryStore.BatchTarget,
        targetName: String,
        coverURL: URL?
    ) {
        let items = collectedTracksForPicker
        showPlaylistPicker = false
        do {
            let count = try library.addSongs(items, to: target, coverURL: coverURL)
            if case .create = target {
                toastMessage = "已创建「\(targetName)」，导入 \(count) 集声音"
            } else {
                toastMessage = count == 0 ? "所选声音已全部存在于「\(targetName)」" : "已导入 \(count) 集声音到「\(targetName)」"
            }
        } catch {
            toastMessage = error.localizedDescription
        }
    }

    /// 补齐专辑元数据（albumId/albumTitle/anchor/cover/albumIsPaid）并剥离长文本 intro。
    private func enrichingAlbumPaidFlag(_ list: [Song]) -> [Song] {
        let enrichment = albumMetadataEnrichment
        return list.map { enrichment.enrich($0) }
    }
}
