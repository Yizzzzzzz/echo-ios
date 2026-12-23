import SwiftUI

@MainActor
struct MineView: View {
    @EnvironmentObject private var library: LibraryStore
    @EnvironmentObject private var player: AudioPlayerManager
    @EnvironmentObject private var theme: ThemeManager

    @AppStorage(EchoAppStorageKeys.profileNickname) private var nickname = "我的音乐库"
    @AppStorage(EchoAppStorageKeys.pinnedShortcuts) private var pinnedRaw = MineShortcut.encode(MineShortcut.defaultPinned)

    @State private var category = "本地"
    @State private var creating = false
    @State private var newPlaylistName = ""
    @State private var editingNickname = false
    @State private var draftNickname = ""
    @State private var editingShortcuts = false
    @State private var searchQuery = ""

    private let categories = ["本地", "收藏", "QQ音乐", "网易云", "哔哩哔哩", "酷狗", "音乐服务器"]

    private var pinnedShortcuts: [MineShortcut] {
        MineShortcut.decode(from: pinnedRaw)
    }

    private var trimmedSearch: String {
        searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var filteredPlaylists: [UserPlaylist] {
        guard !trimmedSearch.isEmpty else { return library.playlists }
        return library.playlists.filter { list in
            list.name.localizedCaseInsensitiveContains(trimmedSearch)
                || list.songs.contains { song in
                    let d = library.displaySong(song)
                    return d.title.localizedCaseInsensitiveContains(trimmedSearch)
                        || d.artist.localizedCaseInsensitiveContains(trimmedSearch)
                }
        }
    }

    private var filteredFavorites: [Song] {
        guard !trimmedSearch.isEmpty else { return [] }
        return library.favorites.filter { song in
            let d = library.displaySong(song)
            return d.title.localizedCaseInsensitiveContains(trimmedSearch)
                || d.artist.localizedCaseInsensitiveContains(trimmedSearch)
                || (d.album?.localizedCaseInsensitiveContains(trimmedSearch) ?? false)
        }
    }

    var body: some View {
        NavigationStack {
            List {
                if let message = library.saveError {
                    Section {
                        VStack(alignment: .leading, spacing: 6) {
                            Text("音乐库读写失败").font(.headline)
                            Text(message).font(.caption).foregroundStyle(.secondary)
                            Button("关闭") { library.saveError = nil }
                        }
                    }
                }

                if !trimmedSearch.isEmpty {
                    searchResultsSections
                } else {
                    profileSection
                    shortcutsSection
                    if !library.recentlyPlayed.isEmpty {
                        recentSection
                    }
                    categorySection
                    playlistsSection
                }
            }
            .listStyle(.insetGrouped)
            .searchable(text: $searchQuery, prompt: "搜索歌单、收藏歌曲或歌手")
            .navigationTitle("我的")
            .navigationBarTitleDisplayMode(.large)
            .toolbar {
                ToolbarItemGroup(placement: .topBarTrailing) {
                    NavigationLink {
                        PlayStatsView()
                    } label: {
                        Image(systemName: "chart.bar.fill")
                    }
                    .accessibilityLabel("播放统计")

                    NavigationLink {
                        SettingsView()
                    } label: {
                        Image(systemName: "gearshape")
                    }
                    .accessibilityLabel("设置")
                }
            }
            .alert("新建歌单", isPresented: $creating) {
                TextField("输入歌单名称", text: $newPlaylistName)
                Button("取消", role: .cancel) {}
                Button("创建") { library.createPlaylist(name: newPlaylistName) }
                    .disabled(newPlaylistName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            .alert("编辑昵称", isPresented: $editingNickname) {
                TextField("输入昵称", text: $draftNickname)
                Button("取消", role: .cancel) {}
                Button("保存") {
                    let trimmed = draftNickname.trimmingCharacters(in: .whitespacesAndNewlines)
                    nickname = trimmed.isEmpty ? "我的音乐库" : trimmed
                }
            }
            .sheet(isPresented: $editingShortcuts) {
                NavigationStack {
                    PinnedShortcutsSettingsView()
                        .toolbar {
                            ToolbarItem(placement: .confirmationAction) {
                                Button("完成") { editingShortcuts = false }
                            }
                        }
                }
            }
        }
    }

    // MARK: - Profile & Shortcuts (013)

    private var profileSection: some View {
        Section {
            HStack(spacing: 14) {
                ArtistAvatarView(name: nickname, size: 52)
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 6) {
                        Text(nickname)
                            .font(.headline)
                            .lineLimit(1)
                        Button {
                            draftNickname = nickname
                            editingNickname = true
                        } label: {
                            Image(systemName: "pencil")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("编辑昵称")
                    }
                    Text("收藏 \(library.favorites.count) · 歌单 \(library.playlists.count) · 最近 \(library.recentlyPlayed.count)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                NavigationLink {
                    PlatformAccountsView()
                } label: {
                    Text("同步")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .fixedSize()
            }
            .padding(.vertical, 4)
        }
    }

    private var shortcutsSection: some View {
        Section {
            let columns = Array(repeating: GridItem(.flexible(), spacing: 10), count: min(max(pinnedShortcuts.count, 2), 4))
            LazyVGrid(columns: columns, spacing: 10) {
                ForEach(pinnedShortcuts) { item in
                    NavigationLink {
                        shortcutDestination(for: item)
                    } label: {
                        VStack(spacing: 6) {
                            Image(systemName: item.systemImage)
                                .font(.title3)
                                .foregroundStyle(theme.current.accentColor)
                                .frame(height: 24)
                            Text(item.title)
                                .font(.caption.weight(.medium))
                                .foregroundStyle(.primary)
                                .lineLimit(1)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 12)
                        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    }
                    .buttonStyle(.plain)
                }
            }
            .listRowInsets(EdgeInsets(top: 4, leading: 0, bottom: 4, trailing: 0))
            .listRowBackground(Color.clear)
        } header: {
            HStack {
                Text("快捷入口")
                Spacer()
                Button("编辑") { editingShortcuts = true }
                    .font(.caption)
                    .textCase(nil)
            }
        }
    }

    @ViewBuilder
    private func shortcutDestination(for shortcut: MineShortcut) -> some View {
        switch shortcut {
        case .favorites:
            LibrarySongs(recent: false)
        case .downloads:
            DownloadsView()
        case .local:
            LocalMusicView()
        case .sources:
            AudioSourcesView()
        case .recent:
            LibrarySongs(recent: true)
        case .artists:
            ArtistListView(title: "收藏歌手", songs: library.favorites)
        case .dislikes:
            LibrarySongs(recent: false, disliked: true)
        case .backup:
            BackupView()
        }
    }

    // MARK: - Recent & Categories

    private var recentSection: some View {
        Section {
            SongStrip(songs: library.recentlyPlayed)
                .listRowInsets(EdgeInsets(top: 8, leading: 0, bottom: 8, trailing: 0))
                .listRowBackground(Color.clear)
        } header: {
            HStack {
                Text("最近播放")
                Spacer()
                NavigationLink("全部") {
                    LibrarySongs(recent: true)
                }
                .font(.caption)
                .textCase(nil)
            }
        }
    }

    private var categorySection: some View {
        Section {
            EchoChips(items: categories, selection: $category)
                .listRowInsets(EdgeInsets(top: 4, leading: 0, bottom: 4, trailing: 0))
                .listRowBackground(Color.clear)
        }
    }

    // MARK: - Playlists & Library (015)

    private var deleted: [PlaylistSnapshot] {
        let active = Set(library.playlists.map(\.id))
        return library.history.values.compactMap { $0.first }
            .filter { !active.contains($0.playlist.id) }.sorted { $0.date > $1.date }
    }

    @ViewBuilder
    private var playlistsSection: some View {
        if category == "本地" {
            Section("音乐库") {
                NavigationLink {
                    ArtistListView(title: "收藏歌手", songs: library.favorites)
                } label: {
                    Label("收藏歌手", systemImage: "music.mic")
                }
                NavigationLink {
                    LibrarySongs(recent: false, disliked: true)
                } label: {
                    Label("不喜欢", systemImage: "hand.thumbsdown")
                }
                NavigationLink {
                    BackupView()
                } label: {
                    Label("音乐库备份", systemImage: "externaldrive")
                }
                NavigationLink {
                    RemotePlaylistMirrorsView()
                } label: {
                    Label("远程歌单镜像", systemImage: "square.stack.3d.down.right")
                }
                if !deleted.isEmpty {
                    NavigationLink {
                        List(deleted) { entry in
                            Button("恢复「\(entry.playlist.name)」") { library.rollback(entry) }
                        }
                        .listStyle(.insetGrouped)
                        .navigationTitle("已删除的歌单")
                    } label: {
                        Label("已删除的歌单", systemImage: "trash")
                    }
                }
            }

            Section {
                Button {
                    newPlaylistName = ""
                    creating = true
                } label: {
                    Label("新建歌单", systemImage: "plus")
                }
                ForEach(library.playlists) { list in
                    NavigationLink {
                        PlaylistDetailView(playlistId: list.id)
                    } label: {
                        HStack(spacing: 12) {
                            PlaylistArtwork(list: list)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(list.name).font(.body.weight(.medium)).lineLimit(1)
                                Text("\(list.songs.count) 首歌曲").font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                }
            } header: {
                Text("自建歌单 (\(library.playlists.count))")
            }
        } else if category == "收藏" {
            Section("收藏") {
                NavigationLink {
                    LibrarySongs(recent: false)
                } label: {
                    Label("我喜欢 (\(library.favorites.count))", systemImage: "heart.fill")
                }
                NavigationLink {
                    ArtistListView(title: "收藏歌手", songs: library.favorites)
                } label: {
                    Label("收藏歌手", systemImage: "music.mic")
                }
            }
        } else if category == "音乐服务器" {
            Section {
                NavigationLink {
                    MusicServerView()
                } label: {
                    Label("Navidrome / Subsonic 服务器", systemImage: "server.rack")
                }
            }
        } else {
            Section {
                NavigationLink("登录平台账号以管理凭据") {
                    PlatformAccountsView()
                }
                NavigationLink("查看远程歌单本地镜像") {
                    RemotePlaylistMirrorsView()
                }
            }
        }
    }

    @ViewBuilder
    private var searchResultsSections: some View {
        if filteredPlaylists.isEmpty && filteredFavorites.isEmpty {
            ContentUnavailableView.search(text: trimmedSearch)
        } else {
            if !filteredPlaylists.isEmpty {
                Section("匹配的歌单") {
                    ForEach(filteredPlaylists) { list in
                        NavigationLink {
                            PlaylistDetailView(playlistId: list.id)
                        } label: {
                            HStack(spacing: 12) {
                                PlaylistArtwork(list: list)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(list.name).font(.body.weight(.medium)).lineLimit(1)
                                    Text("\(list.songs.count) 首歌曲").font(.caption).foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                }
            }
            if !filteredFavorites.isEmpty {
                Section("匹配的收藏歌曲") {
                    ForEach(filteredFavorites) { song in
                        SongRowView(song: song, isCurrent: player.currentSong?.id == song.id) {
                            player.play(song: song, in: filteredFavorites)
                        }
                    }
                }
            }
        }
    }

    private var statsView: some View {
        List {
            Section("概览") {
                LabeledContent("听过曲目", value: "\(library.playCounts.count) 首")
                LabeledContent("累计播放", value: "\(library.playCounts.values.reduce(0, +)) 次")
            }
            Section("最近播放曲目的播放次数") {
                ForEach(library.recentlyPlayed.filter { library.playCounts[$0.id] != nil }) { song in
                    LabeledContent(library.displaySong(song).title, value: "\(library.playCounts[song.id] ?? 0) 次")
                }
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("播放统计")
        .navigationBarTitleDisplayMode(.inline)
    }
}

@MainActor
struct PinnedShortcutsSettingsView: View {
    @AppStorage(EchoAppStorageKeys.pinnedShortcuts) private var pinnedRaw = MineShortcut.encode(MineShortcut.defaultPinned)

    private var selected: [MineShortcut] {
        MineShortcut.decode(from: pinnedRaw)
    }

    var body: some View {
        List {
            Section {
                ForEach(MineShortcut.allCases) { item in
                    let isSelected = selected.contains(item)
                    Button {
                        toggle(item)
                    } label: {
                        HStack {
                            Label(item.title, systemImage: item.systemImage)
                                .foregroundStyle(.primary)
                            Spacer()
                            if isSelected {
                                Image(systemName: "checkmark")
                                    .foregroundStyle(.tint)
                            }
                        }
                    }
                }
            } header: {
                Text("选择 2 至 4 个置顶快捷入口")
            } footer: {
                Text("已选择 \(selected.count) / 4 个入口。")
            }

            Section {
                Button("恢复默认") {
                    pinnedRaw = MineShortcut.encode(MineShortcut.defaultPinned)
                }
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("置顶快捷入口")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func toggle(_ item: MineShortcut) {
        var current = selected
        if let idx = current.firstIndex(of: item) {
            guard current.count > 2 else { return }
            current.remove(at: idx)
        } else {
            guard current.count < 4 else { return }
            current.append(item)
        }
        pinnedRaw = MineShortcut.encode(current)
    }
}

@MainActor
struct SongStrip: View {
    let songs: [Song]
    @EnvironmentObject private var library: LibraryStore
    @EnvironmentObject private var player: AudioPlayerManager

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            LazyHStack(spacing: 12) {
                ForEach(songs) { song in
                    Button { player.play(song: song, in: songs) } label: {
                        VStack(alignment: .leading, spacing: 6) {
                            SongArtworkView(url: song.coverURL, size: 104, cornerRadius: 12)
                            Text(library.displaySong(song).title)
                                .font(.subheadline.weight(.medium))
                                .foregroundStyle(.primary)
                            Text(library.displaySong(song).artist)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        .lineLimit(1)
                        .frame(width: 104, alignment: .leading)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal)
        }
    }
}

@MainActor
private struct LibrarySongs: View {
    let recent: Bool
    var disliked = false
    @State private var clearing = false
    @EnvironmentObject private var library: LibraryStore
    @EnvironmentObject private var player: AudioPlayerManager
    @EnvironmentObject private var downloads: DownloadStore

    var body: some View {
        let songs = recent ? library.recentlyPlayed : (disliked ? library.dislikes : library.favorites)
        List {
            if songs.isEmpty {
                ContentUnavailableView(
                    "暂无歌曲",
                    systemImage: recent ? "clock" : (disliked ? "hand.thumbsdown" : "heart"),
                    description: Text(recent ? "播放歌曲后将显示在这里" : "暂无相关曲目")
                )
            } else {
                ForEach(songs) { song in
                    SongRowView(song: song, isCurrent: player.currentSong?.id == song.id) {
                        player.play(song: song, in: songs)
                    }
                    .swipeActions {
                        if disliked {
                            Button("移除", role: .destructive) { library.toggleDislike(song) }
                        }
                    }
                }
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle(recent ? "最近播放" : (disliked ? "不喜欢" : "我喜欢"))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if recent && !songs.isEmpty {
                Button("清空") { clearing = true }
            } else if !recent && !disliked && !songs.isEmpty {
                Button("批量下载") { downloads.enqueueBatch(songs) }
            }
        }
        .confirmationDialog("清空最近播放？", isPresented: $clearing) {
            Button("清空最近播放", role: .destructive) { library.clearRecents() }
        }
    }
}
