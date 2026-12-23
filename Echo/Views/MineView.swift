import SwiftUI

private enum MineRoute: Hashable {
    case shortcut(MineShortcut)
    case stats
    case settings
    case platformAccounts
    case recentAll
    case artists
    case dislikes
    case backup
    case mirrors
    case playlist(UUID)
    case deleted
}

@MainActor
struct MineView: View {
    @EnvironmentObject private var library: LibraryStore
    @EnvironmentObject private var player: AudioPlayerManager
    @EnvironmentObject private var theme: ThemeManager
    @ObservedObject private var credentials = PlatformCredentialStore.shared

    @AppStorage(EchoAppStorageKeys.profileNickname) private var nickname = "我的音乐库"
    @AppStorage(EchoAppStorageKeys.profilePlatform) private var profilePlatform = "自动"
    @AppStorage(EchoAppStorageKeys.pinnedShortcuts) private var pinnedRaw = MineShortcut.encode(MineShortcut.defaultPinned)

    @State private var route: MineRoute?
    @State private var category = "本地"
    @State private var creating = false
    @State private var newPlaylistName = ""
    @State private var editingNickname = false
    @State private var draftNickname = ""
    @State private var editingShortcuts = false
    @State private var selectingPlatform = false
    @State private var searchQuery = ""

    private let categories = ["本地", "收藏", "QQ音乐", "网易云", "哔哩哔哩", "酷狗"]
    private let autoPlatformOrder: [CredentialPlatform] = [.qq, .netease, .bilibili, .kugou]

    private struct ResolvedProfile {
        let platform: CredentialPlatform?
        let nickname: String
        let avatarURL: URL?
    }

    private func platformStorageKey(_ platform: CredentialPlatform) -> String {
        switch platform {
        case .qq: return "QQ音乐"
        case .netease: return "网易云"
        case .bilibili: return "哔哩哔哩"
        case .kugou: return "酷狗"
        }
    }

    private func isPlatformLoggedIn(_ platform: CredentialPlatform) -> Bool {
        credentials.meta(for: platform).enabled && credentials.hasSavedCredential(for: platform)
    }

    private var selectedCredentialPlatform: CredentialPlatform? {
        autoPlatformOrder.first { platformStorageKey($0) == profilePlatform }
    }

    private var resolvedProfile: ResolvedProfile {
        let activePlatform: CredentialPlatform?
        if let selected = selectedCredentialPlatform, isPlatformLoggedIn(selected) {
            activePlatform = selected
        } else {
            activePlatform = autoPlatformOrder.first(where: isPlatformLoggedIn)
        }

        if let activePlatform {
            let trimmed = nickname.trimmingCharacters(in: .whitespacesAndNewlines)
            return ResolvedProfile(
                platform: activePlatform,
                nickname: trimmed.isEmpty ? "我的音乐库" : trimmed,
                avatarURL: nil
            )
        } else {
            return ResolvedProfile(
                platform: nil,
                nickname: "我的音乐库",
                avatarURL: nil
            )
        }
    }

    private func reconcileProfilePlatform() {
        if let selected = selectedCredentialPlatform, !isPlatformLoggedIn(selected) {
            profilePlatform = "自动"
        }
    }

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
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    if let message = library.saveError {
                        saveErrorCard(message: message)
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
                .padding(.vertical, 12)
            }
            .background(Color(.systemGroupedBackground))
            .searchable(text: $searchQuery, prompt: "搜索歌单、收藏歌曲或歌手")
            .navigationTitle("我的")
            .navigationBarTitleDisplayMode(.large)
            .navigationDestination(item: $route) { destination in
                destinationView(for: destination)
            }
            .toolbar {
                ToolbarItemGroup(placement: .topBarTrailing) {
                    Button {
                        route = .stats
                    } label: {
                        Image(systemName: "chart.bar.fill")
                    }
                    .accessibilityLabel("播放统计")

                    Button {
                        route = .settings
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
            .sheet(isPresented: $selectingPlatform) {
                NavigationStack {
                    List {
                        Section {
                            Button {
                                profilePlatform = "自动"
                                selectingPlatform = false
                            } label: {
                                HStack {
                                    Text("自动")
                                        .foregroundStyle(.primary)
                                    Spacer()
                                    if profilePlatform == "自动" {
                                        Image(systemName: "checkmark")
                                            .foregroundStyle(.tint)
                                    }
                                }
                            }

                            ForEach(autoPlatformOrder) { platform in
                                let key = platformStorageKey(platform)
                                let loggedIn = isPlatformLoggedIn(platform)
                                Button {
                                    profilePlatform = key
                                    selectingPlatform = false
                                } label: {
                                    HStack {
                                        Text(key)
                                            .foregroundStyle(loggedIn ? .primary : .secondary)
                                        Spacer()
                                        Text(loggedIn ? "已登录" : "未登录")
                                            .font(.caption)
                                            .foregroundStyle(loggedIn ? .secondary : .tertiary)
                                        if profilePlatform == key && loggedIn {
                                            Image(systemName: "checkmark")
                                                .foregroundStyle(.tint)
                                        }
                                    }
                                }
                                .disabled(!loggedIn)
                            }
                        } header: {
                            Text("选择头像与资料来源")
                        } footer: {
                            Text("自动模式按 QQ音乐 > 网易云 > 哔哩哔哩 > 酷狗 顺序使用已登录平台；所选平台退出登录后将自动回退为自动。当前 iOS 端暂未同步平台头像与昵称，登录状态下将显示本地昵称与占位头像。")
                        }
                    }
                    .listStyle(.insetGrouped)
                    .navigationTitle("资料来源")
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button("关闭") { selectingPlatform = false }
                        }
                    }
                }
                .presentationDetents([.medium])
            }
            .onAppear {
                reconcileProfilePlatform()
            }
            .onChange(of: credentials.metadata) { _, _ in
                reconcileProfilePlatform()
            }
        }
    }

    // MARK: - Destination Routing

    @ViewBuilder
    private func destinationView(for destination: MineRoute) -> some View {
        switch destination {
        case .shortcut(let item):
            shortcutDestination(for: item)
        case .stats:
            PlayStatsView()
        case .settings:
            SettingsView()
        case .platformAccounts:
            PlatformAccountsView()
        case .recentAll:
            LibrarySongs(recent: true)
        case .artists:
            ArtistListView(title: "收藏歌手", songs: library.favorites)
        case .dislikes:
            LibrarySongs(recent: false, disliked: true)
        case .backup:
            BackupView()
        case .mirrors:
            RemotePlaylistMirrorsView()
        case .playlist(let id):
            PlaylistDetailView(playlistId: id)
        case .deleted:
            List(deleted) { entry in
                Button("恢复「\(entry.playlist.name)」") { library.rollback(entry) }
            }
            .listStyle(.insetGrouped)
            .navigationTitle("已删除的歌单")
            .navigationBarTitleDisplayMode(.inline)
        }
    }

    // MARK: - Error Banner

    private func saveErrorCard(message: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("音乐库读写失败")
                .font(.headline)
            Text(message)
                .font(.caption)
                .foregroundStyle(.secondary)
            Button("关闭") { library.saveError = nil }
                .font(.subheadline.weight(.medium))
                .padding(.top, 2)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .padding(.horizontal, 16)
    }

    // MARK: - Profile & Shortcuts

    private var profileSection: some View {
        let profile = resolvedProfile
        return HStack(spacing: 14) {
            Button {
                if profile.platform != nil {
                    selectingPlatform = true
                } else {
                    route = .platformAccounts
                }
            } label: {
                profileAvatar(for: profile)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(profile.platform != nil ? "选择资料来源平台，当前为\(profilePlatform)" : "登录平台账号")

            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 6) {
                    Text(profile.nickname)
                        .font(.title3.weight(.semibold))
                        .lineLimit(1)
                    if profile.platform != nil {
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
                }
                if profile.platform == nil {
                    Button {
                        route = .platformAccounts
                    } label: {
                        Text("登录平台账号同步歌单")
                            .font(.caption)
                            .foregroundStyle(theme.current.accentColor)
                    }
                    .buttonStyle(.plain)
                }
                Text("收藏\(library.favorites.count)·歌单\(library.playlists.count)·最近\(library.recentlyPlayed.count)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Spacer(minLength: 8)

            Button {
                route = .platformAccounts
            } label: {
                Text("同步")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(Color(.tertiarySystemGroupedBackground), in: Capsule())
            }
            .buttonStyle(.plain)
        }
        .padding(16)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .padding(.horizontal, 16)
    }

    @ViewBuilder
    private func profileAvatar(for profile: ResolvedProfile) -> some View {
        if let avatarURL = profile.avatarURL {
            AsyncImage(url: avatarURL) { phase in
                switch phase {
                case .success(let image):
                    image.resizable().scaledToFill()
                default:
                    ArtistAvatarView(name: profile.nickname, size: 60)
                }
            }
            .frame(width: 60, height: 60)
            .clipShape(Circle())
        } else if profile.platform != nil {
            ArtistAvatarView(name: profile.nickname, size: 60)
        } else {
            ZStack {
                Circle()
                    .fill(
                        LinearGradient(
                            colors: [theme.current.accentColor, theme.current.accentColor.opacity(0.65)],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    )
                Image(systemName: "waveform")
                    .font(.title2.weight(.semibold))
                    .foregroundStyle(.white)
            }
            .frame(width: 60, height: 60)
        }
    }

    private var shortcutsSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("快捷入口")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                Button("编辑") { editingShortcuts = true }
                    .font(.caption.weight(.medium))
            }
            .padding(.horizontal, 20)

            let columns = Array(repeating: GridItem(.flexible(), spacing: 10), count: min(max(pinnedShortcuts.count, 2), 4))
            LazyVGrid(columns: columns, spacing: 10) {
                ForEach(pinnedShortcuts) { item in
                    Button {
                        route = .shortcut(item)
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
                        .padding(.vertical, 14)
                        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 16)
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
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("最近播放")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                Button("全部") {
                    route = .recentAll
                }
                .font(.caption.weight(.medium))
            }
            .padding(.horizontal, 20)

            SongStrip(songs: library.recentlyPlayed)
        }
    }

    private var categorySection: some View {
        EchoChips(items: categories, selection: $category)
    }

    // MARK: - Playlists & Library

    private var deleted: [PlaylistSnapshot] {
        let active = Set(library.playlists.map(\.id))
        return library.history.values.compactMap { $0.first }
            .filter { !active.contains($0.playlist.id) }.sorted { $0.date > $1.date }
    }

    @ViewBuilder
    private var playlistsSection: some View {
        if category == "本地" {
            VStack(alignment: .leading, spacing: 20) {
                groupedSection(title: "自建歌单 (\(library.playlists.count))") {
                    actionRow(title: "新建歌单", systemImage: "plus", tint: theme.current.accentColor) {
                        newPlaylistName = ""
                        creating = true
                    }
                    ForEach(library.playlists) { list in
                        Divider().padding(.leading, 68)
                        playlistRow(list)
                    }
                }

                groupedSection(title: "音乐库") {
                    actionRow(title: "收藏歌手", systemImage: "music.mic") {
                        route = .artists
                    }
                    Divider().padding(.leading, 52)
                    actionRow(title: "不喜欢", systemImage: "hand.thumbsdown") {
                        route = .dislikes
                    }
                    Divider().padding(.leading, 52)
                    actionRow(title: "音乐库备份", systemImage: "externaldrive") {
                        route = .backup
                    }
                    Divider().padding(.leading, 52)
                    actionRow(title: "远程歌单镜像", systemImage: "square.stack.3d.down.right") {
                        route = .mirrors
                    }
                    if !deleted.isEmpty {
                        Divider().padding(.leading, 52)
                        actionRow(title: "已删除的歌单", systemImage: "trash") {
                            route = .deleted
                        }
                    }
                }
            }
        } else if category == "收藏" {
            groupedSection(title: "收藏") {
                actionRow(title: "我喜欢 (\(library.favorites.count))", systemImage: "heart.fill", tint: theme.current.accentColor) {
                    route = .shortcut(.favorites)
                }
                Divider().padding(.leading, 52)
                actionRow(title: "收藏歌手", systemImage: "music.mic") {
                    route = .artists
                }
            }
        } else {
            groupedSection(title: category) {
                actionRow(title: "登录平台账号以管理凭据", systemImage: "person.crop.circle") {
                    route = .platformAccounts
                }
                Divider().padding(.leading, 52)
                actionRow(title: "查看远程歌单本地镜像", systemImage: "square.stack.3d.down.right") {
                    route = .mirrors
                }
            }
        }
    }

    @ViewBuilder
    private var searchResultsSections: some View {
        if filteredPlaylists.isEmpty && filteredFavorites.isEmpty {
            ContentUnavailableView.search(text: trimmedSearch)
                .frame(maxWidth: .infinity)
                .padding(.top, 40)
        } else {
            if !filteredPlaylists.isEmpty {
                groupedSection(title: "匹配的歌单") {
                    ForEach(Array(filteredPlaylists.enumerated()), id: \.element.id) { index, list in
                        if index > 0 {
                            Divider().padding(.leading, 68)
                        }
                        playlistRow(list)
                    }
                }
            }
            if !filteredFavorites.isEmpty {
                groupedSection(title: "匹配的收藏歌曲") {
                    ForEach(Array(filteredFavorites.enumerated()), id: \.element.id) { index, song in
                        if index > 0 {
                            Divider().padding(.leading, 68)
                        }
                        SongRowView(song: song, isCurrent: player.currentSong?.id == song.id) {
                            player.play(song: song, in: filteredFavorites)
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 8)
                    }
                }
            }
        }
    }

    // MARK: - Grouped Card Helpers (No Chevrons)

    private func groupedSection<Content: View>(title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 20)

            VStack(spacing: 0) {
                content()
            }
            .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .padding(.horizontal, 16)
        }
    }

    private func actionRow(title: String, systemImage: String, tint: Color = .primary, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 12) {
                Image(systemName: systemImage)
                    .font(.body)
                    .foregroundStyle(tint == .primary ? theme.current.accentColor : tint)
                    .frame(width: 24, alignment: .center)
                Text(title)
                    .font(.body)
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 13)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func playlistRow(_ list: UserPlaylist) -> some View {
        Button {
            route = .playlist(list.id)
        } label: {
            HStack(spacing: 12) {
                PlaylistArtwork(list: list)
                VStack(alignment: .leading, spacing: 2) {
                    Text(list.name)
                        .font(.body.weight(.medium))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    Text("\(list.songs.count) 首歌曲")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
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
