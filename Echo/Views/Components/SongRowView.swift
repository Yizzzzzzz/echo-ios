import SwiftUI
import UIKit

/// SongRow 菜单动作由父视图以闭包注入，行本身不观察 AudioPlayerManager，
/// 避免播放状态发布时所有歌单行失效。
struct SongRowActions {
    var onPlay: () -> Void
    var onPlayNext: () -> Void
    var onAddToQueue: () -> Void
    var onViewAlbum: (() -> Void)? = nil

    @MainActor
    static func playback(_ song: Song, player: AudioPlayerManager, selection: PlaySelection) -> Self {
        Self(
            onPlay: { selection(player, song: song) },
            onPlayNext: { player.enqueue(song, next: true) },
            onAddToQueue: { player.enqueue(song, next: false) }
        )
    }
}

/// storedMoodTag 每行 body 都读 UserDefaults + JSON 解码；60s TTL 内存缓存，
/// 情绪标签变化（歌词重抓后写入）最多延迟 60s 显示。
@MainActor
private enum MoodTagCache {
    private static var entries: [String: (tag: String?, at: Date)] = [:]

    static func tag(for songId: String) -> String? {
        if let entry = entries[songId], Date().timeIntervalSince(entry.at) < 60 {
            return entry.tag
        }
        let tag = MoodChorusStore.storedMoodTag(for: songId)
        if entries.count > 512 { entries.removeAll() }
        entries[songId] = (tag, Date())
        return tag
    }
}

@MainActor
struct XimalayaPaidBadgeView: View {
    let badge: XimalayaPaidBadge

    private var tintColor: Color {
        switch badge {
        case .paid: return .orange
        case .vipFree: return Color(red: 0.85, green: 0.58, blue: 0.12)
        case .freeEpisode: return .green
        }
    }

    var body: some View {
        Text(badge.rawValue)
            .font(.caption2.weight(.semibold))
            .foregroundStyle(tintColor)
            .padding(.horizontal, 5)
            .padding(.vertical, 1)
            .background(tintColor.opacity(0.14), in: Capsule())
            .fixedSize()
    }
}

@MainActor
struct SongRowView: View {
    let song: Song
    let isCurrent: Bool
    let actions: SongRowActions
    @EnvironmentObject private var library: LibraryStore
    @State private var editing: Song?
    @State private var addingToPlaylist: Song?
    @State private var viewingArtist = false
    @AppStorage(EchoAppStorageKeys.listDensity) private var listDensityRaw = EchoListDensity.comfortable.rawValue
    let onTap: () -> Void
    @EnvironmentObject private var theme: ThemeManager

    private var density: EchoListDensity {
        EchoListDensity(rawValue: listDensityRaw) ?? .comfortable
    }

    var body: some View {
        let display = library.displaySong(song)
        let storedMood = MoodTagCache.tag(for: song.id)
        HStack(spacing: 10) {
            Button(action: onTap) {
                HStack(spacing: density.rowSpacing) {
                    SongArtworkView(url: display.coverURL, size: density.artworkSize, cornerRadius: 8)
                    VStack(alignment: .leading, spacing: density == .compact ? 1 : 3) {
                        HStack(spacing: 6) {
                            Text(display.title)
                                .font(density == .compact ? .subheadline.weight(.medium) : .body.weight(.medium))
                                .foregroundStyle(isCurrent ? theme.accentColor : .primary)
                            if let paidBadge = XimalayaPaidBadge.badge(for: song) {
                                XimalayaPaidBadgeView(badge: paidBadge)
                            }
                        }
                        HStack(spacing: 6) {
                            Text([display.artist, display.album ?? ""].filter { !$0.isEmpty }.joined(separator: " · "))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            if let storedMood {
                                Text(storedMood)
                                    .font(.caption2.weight(.medium))
                                    .foregroundStyle(theme.accentColor)
                                    .padding(.horizontal, 5)
                                    .padding(.vertical, 1)
                                    .background(theme.accentColor.opacity(0.12), in: Capsule())
                            }
                        }
                    }
                    .lineLimit(1)
                    Spacer(minLength: 0)
                    if let duration = song.duration, duration > 0, let seconds = Int(exactly: duration.rounded(.down)) {
                        Text(String(format: "%02ld:%02ld", seconds / 60, seconds % 60))
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(.vertical, density.verticalPadding)
                .contentShape(Rectangle())
            }
            Menu {
                Button("播放（保留队列）") { actions.onPlay() }
                Button("下一首播放") { actions.onPlayNext() }
                Button("添加到当前播放列表") { actions.onAddToQueue() }
                if !display.artist.isEmpty {
                    Button(song.platform == .ximalaya ? "查看主播" : "查看歌手") { viewingArtist = true }
                }
                if let onViewAlbum = actions.onViewAlbum {
                    Button("查看专辑曲目") { onViewAlbum() }
                }
                SongActions(
                    onEdit: { editing = song },
                    onAddToPlaylist: { addingToPlaylist = song },
                    song: song
                )
            } label: {
                Image(systemName: "ellipsis")
                    .foregroundStyle(.secondary)
                    .frame(width: 32, height: density == .compact ? 34 : 40)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel("更多操作")
        }
        .contextMenu {
            Button("播放（保留队列）") { actions.onPlay() }
            Button("下一首播放") { actions.onPlayNext() }
            if !display.artist.isEmpty {
                Button(song.platform == .ximalaya ? "查看主播" : "查看歌手") { viewingArtist = true }
            }
            if let onViewAlbum = actions.onViewAlbum {
                Button("查看专辑曲目") { onViewAlbum() }
            }
            SongActions(
                onEdit: { editing = song },
                onAddToPlaylist: { addingToPlaylist = song },
                song: song
            )
        }
        .sheet(item: $editing) { TrackEditor(song: $0) }
        .sheet(item: $addingToPlaylist) { PlaylistInsertPreviewSheet(song: $0) }
        .sheet(isPresented: $viewingArtist) {
            NavigationStack {
                if song.platform == .ximalaya,
                   let uid = (song.artistId ?? song.raw["anchorId"])?.trimmingCharacters(in: .whitespacesAndNewlines),
                   !uid.isEmpty {
                    XimalayaAnchorView(
                        uid: uid,
                        initialAnchor: XimalayaAnchorSummary(uid: uid, nickname: display.artist)
                    )
                    .toolbar {
                        ToolbarItem(placement: .topBarTrailing) {
                            Button("完成") { viewingArtist = false }
                        }
                    }
                } else {
                    ArtistDetailView(
                        platform: song.platform,
                        artistId: song.artistId,
                        name: display.artist,
                        initialSongs: [song]
                    )
                    .dismissOnSelection { viewingArtist = false }
                    .toolbar {
                        ToolbarItem(placement: .topBarTrailing) {
                            Button("完成") { viewingArtist = false }
                        }
                    }
                }
            }
        }
        .buttonStyle(.plain)
    }
}

@MainActor
struct SongActions: View {
    var onEdit: (() -> Void)? = nil
    var onAddToPlaylist: (() -> Void)? = nil
    let song: Song
    @EnvironmentObject private var library: LibraryStore
    @EnvironmentObject private var downloads: DownloadStore

    var body: some View {
        Button(library.isFavorite(song) ? "取消收藏" : "收藏") { library.toggleFavorite(song) }
        Button(library.isDisliked(song) ? "取消不喜欢" : "不喜欢") { library.toggleDislike(song) }
        if let onEdit { Button("编辑信息", action: onEdit) }
        if let onAddToPlaylist {
            Button("加入到歌单…", action: onAddToPlaylist)
                .disabled(library.playlists.isEmpty)
        } else {
            Menu("加入到歌单") {
                ForEach(library.playlists) { list in
                    Button(list.name) { library.addSong(song, to: list.id) }
                }
            }.disabled(library.playlists.isEmpty)
        }
        if song.platform != .ximalaya, let localURL = downloads.localFileURL(for: song.id) {
            ShareLink(item: localURL) {
                Label("导出已下载音频文件", systemImage: "square.and.arrow.up")
            }
        }
        let display = library.displaySong(song)
        let sharePayload = SongShareHelper.shareText(for: song, displayTitle: display.title, displayArtist: display.artist)
        ShareLink(item: sharePayload) {
            Label(song.platform == .ximalaya ? "分享声音" : "分享歌曲", systemImage: "square.and.arrow.up")
        }
        if let publicURL = SongShareHelper.publicURL(for: song) {
            Button(song.platform == .ximalaya ? "复制声音链接" : "复制歌曲链接") {
                UIPasteboard.general.string = publicURL.absoluteString
            }
        }
        Button(song.platform == .ximalaya ? "复制声音信息" : "复制歌曲信息") {
            UIPasteboard.general.string = "\(display.title) - \(display.artist)"
        }
    }
}

@MainActor
struct PlaylistInsertPreviewSheet: View {
    let song: Song
    @EnvironmentObject private var library: LibraryStore
    @EnvironmentObject private var player: AudioPlayerManager
    @Environment(\.dismiss) private var dismiss

    @State private var selectedPlaylistId: UUID?
    @State private var position: PlaylistInsertPosition = .end

    private var selectedPlaylist: UserPlaylist? {
        if let id = selectedPlaylistId {
            return library.playlists.first { $0.id == id }
        }
        return library.playlists.first
    }

    private var currentPlayingInSelected: Song? {
        guard let list = selectedPlaylist, let current = player.currentSong else { return nil }
        return list.songs.first { $0.id == current.id }
    }

    private var alreadyExists: Bool {
        selectedPlaylist?.songs.contains(where: { $0.id == song.id }) ?? false
    }

    private var targetIndex: Int {
        guard let list = selectedPlaylist else { return 0 }
        return library.insertionIndex(
            for: list.id,
            position: position,
            currentPlayingSongId: player.currentSong?.id
        )
    }

    private var positionSummary: String {
        guard let list = selectedPlaylist else { return "" }
        if alreadyExists {
            return "该歌曲已存在于「\(list.name)」中"
        }
        let oneBased = targetIndex + 1
        if targetIndex == list.songs.count {
            if position == .afterCurrentPlaying && currentPlayingInSelected == nil {
                return "当前播放歌曲不在此歌单中，将加入到末尾（第 \(oneBased) 首）"
            }
            return "将加入到「\(list.name)」末尾（第 \(oneBased) 首）"
        }
        if position == .afterCurrentPlaying, let current = currentPlayingInSelected {
            return "将加入到第 \(oneBased) 首（《\(library.displaySong(current).title)》之后）"
        }
        return "将加入到「\(list.name)」第 \(oneBased) 首"
    }

    var body: some View {
        NavigationStack {
            Form {
                if library.playlists.isEmpty {
                    Text("暂无本地歌单，请先在「我的」中新建歌单。")
                        .foregroundStyle(.secondary)
                        .listRowBackground(PlayerSheetCard())
                } else {
                    Section("目标歌单") {
                        Picker("选择歌单", selection: Binding(
                            get: { selectedPlaylist?.id ?? library.playlists.first?.id ?? UUID() },
                            set: { selectedPlaylistId = $0 }
                        )) {
                            ForEach(library.playlists) { list in
                                Text("\(list.name)（\(list.songs.count) 首）").tag(list.id)
                            }
                        }
                    }
                    .listRowBackground(PlayerSheetCard())

                    Section("加入位置") {
                        Picker("位置", selection: $position) {
                            ForEach(PlaylistInsertPosition.allCases) { pos in
                                Text(pos.displayName).tag(pos)
                            }
                        }
                        .pickerStyle(.inline)
                        .labelsHidden()
                    }
                    .listRowBackground(PlayerSheetCard())

                    if let list = selectedPlaylist {
                        Section("加入预览") {
                            Text(positionSummary)
                                .font(.subheadline)
                                .foregroundStyle(alreadyExists ? .orange : .primary)

                            if !alreadyExists {
                                let prevSong = targetIndex > 0 && targetIndex - 1 < list.songs.count ? list.songs[targetIndex - 1] : nil
                                let nextSong = targetIndex < list.songs.count ? list.songs[targetIndex] : nil
                                VStack(alignment: .leading, spacing: 6) {
                                    if let prevSong {
                                        Text("\(targetIndex). \(library.displaySong(prevSong).title)")
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                    }
                                    HStack(spacing: 6) {
                                        Image(systemName: "arrow.right.circle.fill")
                                            .foregroundStyle(.tint)
                                        Text("\(targetIndex + 1). \(library.displaySong(song).title)")
                                            .font(.subheadline.weight(.semibold))
                                    }
                                    if let nextSong {
                                        Text("\(targetIndex + 2). \(library.displaySong(nextSong).title)")
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                    }
                                }
                                .padding(.vertical, 4)
                            }
                        }
                        .listRowBackground(PlayerSheetCard())
                    }
                }
            }
            .navigationTitle("加入到歌单")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("确认加入") {
                        if let list = selectedPlaylist {
                            library.addSong(song, to: list.id, at: position, currentPlayingSongId: player.currentSong?.id)
                        }
                        dismiss()
                    }
                    .disabled(selectedPlaylist == nil || alreadyExists)
                }
            }
            .onAppear {
                if selectedPlaylistId == nil {
                    selectedPlaylistId = library.playlists.first?.id
                }
            }
        }
        .playerSheet()
    }
}

@MainActor
struct TrackEditor: View {
    let song: Song
    @EnvironmentObject private var library: LibraryStore
    @EnvironmentObject private var player: AudioPlayerManager
    @Environment(\.dismiss) private var dismiss
    @State private var title = ""
    @State private var artist = ""
    @State private var album = ""
    @State private var rematchCandidates: [Song] = []
    @State private var isSearchingRematch = false
    @State private var isApplyingRematch = false
    @State private var rematchStatus: String?
    @State private var restoreConfirmation = DestructiveConfirmationState<String>()
    @State private var rematchGeneration = 0

    private let searchClient = SearchClient()
    private let lyricsClient = LyricsClient()

    /// 喜马拉雅有声内容禁用跨平台在线重配，避免音乐搜索结果污染标题、封面或生成孤儿歌词覆盖。
    nonisolated static func supportsOnlineRematch(for platform: Platform) -> Bool {
        platform != .ximalaya
    }

    private var hasAnyOverride: Bool {
        library.overrides[song.id] != nil
            || CoverUrlMappingStore.shared.url(for: song.id) != nil
            || LyricsOverrideStore.hasOverride(for: song.id)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("元数据（仅覆盖本地展示）") {
                    TextField(song.platform == .ximalaya ? "声音标题" : "歌曲名", text: $title)
                    TextField(song.platform == .ximalaya ? "主播" : "歌手", text: $artist)
                    TextField("专辑", text: $album)
                }

                if Self.supportsOnlineRematch(for: song.platform) {
                    Section {
                        Button {
                            Task { await searchRematchCandidates() }
                        } label: {
                            HStack {
                                Label("在线重配候选", systemImage: "sparkle.magnifyingglass")
                                Spacer()
                                if isSearchingRematch || isApplyingRematch {
                                    ProgressView()
                                }
                            }
                        }
                        .disabled(isSearchingRematch || isApplyingRematch || title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

                        if let rematchStatus {
                            Text(rematchStatus)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }

                        ForEach(rematchCandidates) { candidate in
                            Button {
                                Task { await applyRematchCandidate(candidate) }
                            } label: {
                                HStack(spacing: 10) {
                                    SongArtworkView(url: candidate.coverURL, size: 40, cornerRadius: 6)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(candidate.title)
                                            .font(.subheadline.weight(.medium))
                                            .foregroundStyle(.primary)
                                            .lineLimit(1)
                                        Text([candidate.artist, candidate.album ?? "", candidate.platform.displayName]
                                            .filter { !$0.isEmpty }
                                            .joined(separator: " · "))
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                            .lineLimit(1)
                                    }
                                    Spacer(minLength: 0)
                                }
                            }
                            .disabled(isApplyingRematch)
                        }
                    } header: {
                        Text("在线重配")
                    } footer: {
                        Text("使用当前歌曲名与歌手搜索在线候选，选中后应用其元数据、封面与歌词覆盖。")
                    }
                } else {
                    Section {
                        Label("喜马拉雅有声内容已禁用在线重配", systemImage: "nosign")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    } header: {
                        Text("在线重配")
                    } footer: {
                        Text("为避免跨平台音乐匹配覆写声音标题、封面或生成无效歌词覆盖，喜马拉雅条目仅支持手动编辑本地展示信息。")
                    }
                }

                if hasAnyOverride {
                    Section {
                        Button("恢复原值", role: .destructive) {
                            restoreConfirmation.request(song.id)
                        }
                        .disabled(isApplyingRematch)
                    }
                }
            }
            .navigationTitle("编辑信息")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") {
                        library.edit(song, title: title, artist: artist, album: album)
                        dismiss()
                    }.disabled(title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
            .onAppear {
                let item = library.displaySong(song)
                title = item.title
                artist = item.artist
                album = item.album ?? ""
            }
            .echoDestructiveConfirmation($restoreConfirmation) { _ in
                DestructiveConfirmationSpec(
                    title: "恢复歌曲原始信息？",
                    message: "将清除该歌曲自定义的标题、歌手、专辑、封面、在线重配覆盖及手工编辑的歌词，恢复为原始数据。",
                    confirmTitle: "恢复原值"
                )
            } onConfirm: { _ in
                // 作废在途重配，防止其异步歌词在恢复后重新写入覆盖。
                rematchGeneration += 1
                library.restore(song)
                if player.currentSong?.id == song.id {
                    player.reloadLyrics()
                }
                dismiss()
            }
        }
        .echoPresentedSemanticReset()
    }

    private func searchRematchCandidates() async {
        guard Self.supportsOnlineRematch(for: song.platform) else { return }
        let keyword = [title, artist]
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .joined(separator: " ")
        guard !keyword.isEmpty else { return }
        isSearchingRematch = true
        rematchStatus = nil
        rematchCandidates = []

        var collected: [Song] = []
        var seen = Set<String>()
        for platform in Platform.searchOrder.prefix(4) {
            if let results = try? await searchClient.search(platform: platform, keyword: keyword, page: 1, pageSize: 5) {
                for item in results where seen.insert(item.id).inserted {
                    collected.append(item)
                }
            }
            if collected.count >= 12 { break }
        }
        rematchCandidates = Array(collected.prefix(12))
        if rematchCandidates.isEmpty {
            rematchStatus = "未找到匹配的在线候选"
        } else {
            rematchStatus = "找到 \(rematchCandidates.count) 个候选，点击应用元数据、封面与歌词"
        }
        isSearchingRematch = false
    }

    private func applyRematchCandidate(_ candidate: Song) async {
        guard Self.supportsOnlineRematch(for: song.platform) else { return }
        rematchGeneration += 1
        let generation = rematchGeneration
        isApplyingRematch = true
        title = candidate.title
        artist = candidate.artist
        album = candidate.album ?? ""
        library.edit(song, title: candidate.title, artist: candidate.artist, album: candidate.album ?? "")
        if let coverURL = candidate.coverURL {
            CoverUrlMappingStore.shared.set(url: coverURL, for: song.id)
        }
        var appliedParts = ["元数据"]
        if candidate.coverURL != nil {
            appliedParts.append("封面")
        }
        if let lines = try? await lyricsClient.lyrics(candidate, preferWords: player.preferWordLyrics, forceRefresh: true), !lines.isEmpty,
           generation == rematchGeneration {
            let lrc = LyricsClient.formatLRC(lines, preserveWords: true)
            if !lrc.isEmpty {
                LyricsOverrideStore.saveOverride(lrc, for: song.id)
                appliedParts.append("歌词")
                if player.currentSong?.id == song.id {
                    player.reloadLyrics()
                }
            }
        }
        rematchStatus = "已应用：\(appliedParts.joined(separator: "、"))"
        isApplyingRematch = false
    }
}
