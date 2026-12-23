import SwiftUI

private enum MineRoute: Hashable {
    case shortcut(MineShortcut)
    case stats
    case settings
    case platformAccounts
    case recentAll
    case artists
    case artistDetail(ArtistGroup)
    case dislikes
    case backup
    case mirrors
    case localMusic
    case playlist(UUID)
    case deleted
    case biliFavFolder(BiliFavFolder)
    case biliToView
}

@MainActor
struct MineView: View {
    @EnvironmentObject private var library: LibraryStore
    @EnvironmentObject private var player: AudioPlayerManager
    @EnvironmentObject private var theme: ThemeManager
    @ObservedObject private var credentials = PlatformCredentialStore.shared
    @ObservedObject private var eventStore = PlayEventStore.shared

    @AppStorage(EchoAppStorageKeys.profileNickname) private var nickname = "我的音乐库"
    @AppStorage(EchoAppStorageKeys.profilePlatform) private var profilePlatform = "自动"
    @AppStorage(BiliProfileStorage.nicknameKey) private var biliNickname = ""
    @AppStorage(BiliProfileStorage.avatarKey) private var biliAvatar = ""
    @AppStorage(EchoAppStorageKeys.mineCategoryOrder) private var categoryOrderRaw = ""

    @State private var route: MineRoute?
    @State private var category = "本地"
    @State private var localSubTab = "歌单"
    @State private var favSubTab = "歌单"
    @State private var neteaseSubTab = "歌单"
    @State private var creating = false
    @State private var newPlaylistName = ""
    @State private var selectingPlatform = false
    @State private var searchQuery = ""
    @State private var biliFolders: [BiliFavFolder] = []
    @State private var biliLoading = false
    @State private var biliError: String?
    @State private var biliLoadedOnce = false
    @State private var biliLoadGeneration = 0

    private var categories: [String] { MineCategoryOrder.decode(from: categoryOrderRaw) }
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
            if activePlatform == .bilibili {
                let biliTrimmed = biliNickname.trimmingCharacters(in: .whitespacesAndNewlines)
                let fallbackTrimmed = nickname.trimmingCharacters(in: .whitespacesAndNewlines)
                let resolvedName = !biliTrimmed.isEmpty ? biliTrimmed : (fallbackTrimmed.isEmpty ? "我的音乐库" : fallbackTrimmed)
                return ResolvedProfile(
                    platform: activePlatform,
                    nickname: resolvedName,
                    avatarURL: BiliProfileStorage.avatarURL
                )
            }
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

    private var totalPlays: Int {
        PlayStatsAggregator.totalPlays(events: eventStore.events, legacyPlayCounts: library.playCounts)
    }

    private var uniquePlayedSongs: Int {
        PlayStatsAggregator.uniqueSongCount(events: eventStore.events, legacyPlayCounts: library.playCounts)
    }

    private func profileSubtitle(for profile: ResolvedProfile) -> String {
        if totalPlays > 0 {
            return "累计播放 \(totalPlays) 次 · \(uniquePlayedSongs) 首歌曲"
        }
        if let platform = profile.platform {
            return "已登录 \(platformStorageKey(platform))"
        }
        return "登录平台账号以同步歌单"
    }

    private var allLibrarySongs: [Song] {
        var seen = Set<String>()
        var result: [Song] = []
        for song in library.favorites + library.playlists.flatMap(\.songs) {
            if seen.insert(song.id).inserted {
                result.append(song)
            }
        }
        return result
    }

    private var libraryArtistGroups: [ArtistGroup] {
        ArtistGroup.group(allLibrarySongs, display: library.displaySong)
    }

    private var favoriteArtistGroups: [ArtistGroup] {
        ArtistGroup.group(library.favorites, display: library.displaySong)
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
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 18) {
                        if let message = library.saveError {
                            saveErrorCard(message: message)
                        }

                        if !trimmedSearch.isEmpty {
                            searchResultsSections
                        } else {
                            profileSection
                            shortcutsSection(scrollProxy: proxy)
                            if !library.recentlyPlayed.isEmpty {
                                recentSection
                            }
                            categorySection
                                .id("mine_category_anchor")
                            categoryContentSection
                        }
                    }
                    .padding(.top, 8)
                    .padding(.bottom, 120)
                }
            }
            .background(Color(.systemGroupedBackground))
            .searchable(text: $searchQuery, prompt: "搜索歌单、收藏歌曲或歌手")
            .navigationTitle("")
            .navigationBarTitleDisplayMode(.inline)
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
                if category == "哔哩哔哩" && isPlatformLoggedIn(.bilibili) && !biliLoadedOnce {
                    Task { await loadBiliFolders(force: false) }
                }
            }
            .onChange(of: credentials.metadata) { _, _ in
                reconcileProfilePlatform()
                if isPlatformLoggedIn(.bilibili) {
                    if category == "哔哩哔哩" {
                        Task { await loadBiliFolders(force: true) }
                    }
                } else {
                    biliLoadGeneration += 1
                    biliLoading = false
                    biliFolders = []
                    biliError = nil
                    biliLoadedOnce = false
                }
            }
            .onChange(of: category) { _, newValue in
                if newValue == "哔哩哔哩" && isPlatformLoggedIn(.bilibili) && !biliLoadedOnce {
                    Task { await loadBiliFolders(force: false) }
                }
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
        case .artistDetail(let group):
            ArtistDetailView(group: group)
        case .dislikes:
            LibrarySongs(recent: false, disliked: true)
        case .backup:
            BackupView()
        case .mirrors:
            RemotePlaylistMirrorsView()
        case .localMusic:
            LocalMusicView()
        case .playlist(let id):
            PlaylistDetailView(playlistId: id)
        case .deleted:
            List(deleted) { entry in
                Button("恢复「\(entry.playlist.name)」") { library.rollback(entry) }
            }
            .listStyle(.insetGrouped)
            .navigationTitle("已删除的歌单")
            .navigationBarTitleDisplayMode(.inline)
        case .biliFavFolder(let folder):
            BiliFavSongsView(title: folder.title, mediaId: folder.id, totalCount: folder.mediaCount)
        case .biliToView:
            BiliFavSongsView(title: "稍后再看", mediaId: nil, totalCount: nil)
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

    // MARK: - Profile & Quick Entries

    private var profileSection: some View {
        let profile = resolvedProfile
        return HStack(spacing: 12) {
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

            Button {
                if profile.platform != nil {
                    route = .stats
                } else {
                    route = .platformAccounts
                }
            } label: {
                VStack(alignment: .leading, spacing: 3) {
                    Text(profile.nickname)
                        .font(.headline)
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    Text(profileSubtitle(for: profile))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
        .padding(14)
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
                    ArtistAvatarView(name: profile.nickname, size: 48)
                }
            }
            .frame(width: 48, height: 48)
            .clipShape(Circle())
        } else if profile.platform != nil {
            ArtistAvatarView(name: profile.nickname, size: 48)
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
                    .font(.headline.weight(.semibold))
                    .foregroundStyle(.white)
            }
            .frame(width: 48, height: 48)
        }
    }

    private func shortcutsSection(scrollProxy: ScrollViewProxy) -> some View {
        let items: [(title: String, systemImage: String, action: () -> Void)] = [
            ("我喜欢", "heart.fill", { route = .shortcut(.favorites) }),
            ("下载", "arrow.down.circle", { route = .shortcut(.downloads) }),
            ("本地", "folder", {
                category = "本地"
                withAnimation(.easeInOut(duration: 0.2)) {
                    scrollProxy.scrollTo("mine_category_anchor", anchor: .top)
                }
            }),
            ("音源", "waveform.badge.magnifyingglass", { route = .shortcut(.sources) })
        ]

        let columns = Array(repeating: GridItem(.flexible(), spacing: 10), count: 4)
        return LazyVGrid(columns: columns, spacing: 10) {
            ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                Button(action: item.action) {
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

    // MARK: - Category Contents

    private var deleted: [PlaylistSnapshot] {
        let active = Set(library.playlists.map(\.id))
        return library.history.values.compactMap { $0.first }
            .filter { !active.contains($0.playlist.id) }.sorted { $0.date > $1.date }
    }

    @ViewBuilder
    private var categoryContentSection: some View {
        switch category {
        case "本地":
            localCategoryContent
        case "收藏":
            favoritesCategoryContent
        case "QQ音乐":
            qqMusicCategoryContent
        case "网易云":
            neteaseCategoryContent
        case "哔哩哔哩":
            bilibiliCategoryContent
        case "酷狗":
            kugouCategoryContent
        default:
            EmptyView()
        }
    }

    private var localCategoryContent: some View {
        VStack(alignment: .leading, spacing: 14) {
            subTabBar(items: ["歌单", "歌手"], selection: $localSubTab)

            if localSubTab == "歌单" {
                plainCard {
                    HStack(spacing: 0) {
                        Button {
                            newPlaylistName = ""
                            creating = true
                        } label: {
                            HStack(spacing: 12) {
                                Image(systemName: "plus")
                                    .font(.body)
                                    .foregroundStyle(theme.current.accentColor)
                                    .frame(width: 24, alignment: .center)
                                Text("新建歌单")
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

                        if !deleted.isEmpty {
                            Button("歌单操作记录") {
                                route = .deleted
                            }
                            .font(.caption.weight(.medium))
                            .foregroundStyle(.secondary)
                            .padding(.trailing, 16)
                        }
                    }

                    Divider().padding(.leading, 68)
                    favoritesPlaylistRow

                    ForEach(library.playlists) { list in
                        Divider().padding(.leading, 68)
                        playlistRow(list)
                    }

                    Divider().padding(.leading, 52)
                    actionRow(title: "本地音乐", systemImage: "folder") {
                        route = .localMusic
                    }
                }

                plainCard {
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
            } else {
                artistListCard(groups: libraryArtistGroups, emptyMessage: "收藏或添加歌曲后将自动按歌手聚合")
            }
        }
    }

    private var favoritesCategoryContent: some View {
        VStack(alignment: .leading, spacing: 14) {
            subTabBar(items: ["歌单", "歌手", "热点"], selection: $favSubTab)

            if favSubTab == "歌单" {
                plainCard {
                    favoritesPlaylistRow
                    ForEach(library.playlists) { list in
                        Divider().padding(.leading, 68)
                        playlistRow(list)
                    }
                }
            } else if favSubTab == "歌手" {
                artistListCard(groups: favoriteArtistGroups, emptyMessage: "暂无收藏歌手")
            } else {
                plainCard {
                    actionRow(title: "本周热点", systemImage: "flame") {
                        route = .stats
                    }
                    Divider().padding(.leading, 52)
                    actionRow(title: "月度热点", systemImage: "calendar") {
                        route = .stats
                    }
                }
            }
        }
    }

    private var qqMusicCategoryContent: some View {
        let loggedIn = isPlatformLoggedIn(.qq)
        return VStack(alignment: .leading, spacing: 16) {
            groupedSection(title: "我的歌单") {
                if loggedIn {
                    emptyInfoRow("已登录 QQ音乐，暂未同步云端歌单")
                } else {
                    actionRow(title: "登录 QQ音乐 账号以同步歌单", systemImage: "person.crop.circle") {
                        route = .platformAccounts
                    }
                }
            }
            groupedSection(title: "收藏的歌单") {
                if loggedIn {
                    emptyInfoRow("暂无收藏的 QQ音乐 歌单")
                } else {
                    actionRow(title: "登录 QQ音乐 账号查看收藏歌单", systemImage: "person.crop.circle") {
                        route = .platformAccounts
                    }
                }
            }
        }
    }

    private var neteaseCategoryContent: some View {
        let loggedIn = isPlatformLoggedIn(.netease)
        return VStack(alignment: .leading, spacing: 14) {
            subTabBar(items: ["歌单", "专辑"], selection: $neteaseSubTab)

            plainCard {
                actionRow(title: "网易云云盘", systemImage: "icloud") {
                    route = .platformAccounts
                }
                Divider().padding(.leading, 52)
                if loggedIn {
                    emptyInfoRow(neteaseSubTab == "歌单" ? "已登录网易云音乐，暂未同步歌单" : "已登录网易云音乐，暂未同步专辑")
                } else {
                    actionRow(
                        title: neteaseSubTab == "歌单" ? "登录网易云音乐账号以同步歌单" : "登录网易云音乐账号以同步专辑",
                        systemImage: "person.crop.circle"
                    ) {
                        route = .platformAccounts
                    }
                }
            }
        }
    }

    private var bilibiliCategoryContent: some View {
        let loggedIn = isPlatformLoggedIn(.bilibili)
        return plainCard {
            actionRow(title: "稍后再看", systemImage: "clock") {
                if loggedIn {
                    route = .biliToView
                } else {
                    route = .platformAccounts
                }
            }
            Divider().padding(.leading, 52)
            if loggedIn {
                if biliLoading {
                    HStack(spacing: 10) {
                        ProgressView()
                        Text("正在加载哔哩哔哩收藏夹…")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 14)
                } else if let biliError {
                    VStack(alignment: .leading, spacing: 8) {
                        Text(biliError)
                            .font(.subheadline)
                            .foregroundStyle(.red)
                        Button("重试") {
                            Task { await loadBiliFolders(force: true) }
                        }
                        .font(.subheadline.weight(.medium))
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 14)
                } else if biliFolders.isEmpty {
                    HStack {
                        Text("暂无创建的收藏夹")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                        Spacer()
                        Button("刷新") {
                            Task { await loadBiliFolders(force: true) }
                        }
                        .font(.caption.weight(.medium))
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 14)
                } else {
                    ForEach(Array(biliFolders.enumerated()), id: \.element.id) { index, folder in
                        if index > 0 {
                            Divider().padding(.leading, 52)
                        }
                        Button {
                            route = .biliFavFolder(folder)
                        } label: {
                            HStack(spacing: 12) {
                                Image(systemName: "folder.fill")
                                    .font(.body)
                                    .foregroundStyle(theme.current.accentColor)
                                    .frame(width: 24, alignment: .center)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(folder.title)
                                        .font(.body)
                                        .foregroundStyle(.primary)
                                        .lineLimit(1)
                                    Text("\(folder.mediaCount) 个内容")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                                Spacer(minLength: 0)
                            }
                            .padding(.horizontal, 16)
                            .padding(.vertical, 11)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
            } else {
                actionRow(title: "登录哔哩哔哩账号以同步收藏夹", systemImage: "person.crop.circle") {
                    route = .platformAccounts
                }
            }
        }
    }

    private func loadBiliFolders(force: Bool) async {
        if !force && (biliLoading || biliLoadedOnce) { return }
        guard let cookie = credentials.loadCredentialIfEnabled(for: .bilibili) else {
            biliLoadGeneration += 1
            biliLoading = false
            biliFolders = []
            biliError = nil
            biliLoadedOnce = false
            return
        }
        biliLoadGeneration += 1
        let generation = biliLoadGeneration
        biliLoading = true
        biliError = nil
        defer {
            if generation == biliLoadGeneration {
                biliLoading = false
            }
        }

        do {
            var mid = BiliProfileStorage.mid
            if mid <= 0 {
                let profile = try await BiliAccountAPI.fetchNavProfile(cookie: cookie)
                guard generation == biliLoadGeneration else { return }
                BiliProfileStorage.save(profile)
                mid = profile.mid
            }
            let folders = try await BiliAccountAPI.fetchCreatedFavFolders(mid: mid, cookie: cookie)
            guard generation == biliLoadGeneration else { return }
            biliFolders = folders
            biliLoadedOnce = true
        } catch {
            guard generation == biliLoadGeneration else { return }
            biliError = "加载收藏夹失败：\(error.localizedDescription)"
        }
    }

    private var kugouCategoryContent: some View {
        let loggedIn = isPlatformLoggedIn(.kugou)
        return plainCard {
            if loggedIn {
                emptyInfoRow("暂无酷狗歌单")
            } else {
                actionRow(title: "登录酷狗账号以同步歌单", systemImage: "person.crop.circle") {
                    route = .platformAccounts
                }
            }
        }
    }

    // MARK: - Search Results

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

    // MARK: - Helpers (No Chevrons)

    private func subTabBar(items: [String], selection: Binding<String>) -> some View {
        HStack(spacing: 8) {
            ForEach(items, id: \.self) { item in
                let isSelected = selection.wrappedValue == item
                Button {
                    selection.wrappedValue = item
                } label: {
                    Text(item)
                        .font(.subheadline.weight(isSelected ? .semibold : .regular))
                        .foregroundStyle(isSelected ? theme.current.accentColor : .secondary)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .background(
                            isSelected ? theme.current.accentColor.opacity(0.14) : Color(.secondarySystemGroupedBackground),
                            in: Capsule()
                        )
                }
                .buttonStyle(.plain)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 16)
    }

    private func plainCard<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        VStack(spacing: 0) {
            content()
        }
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .padding(.horizontal, 16)
    }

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

    private var favoritesPlaylistRow: some View {
        Button {
            route = .shortcut(.favorites)
        } label: {
            HStack(spacing: 12) {
                ZStack {
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(theme.current.accentColor.opacity(0.16))
                    Image(systemName: "heart.fill")
                        .font(.body)
                        .foregroundStyle(theme.current.accentColor)
                }
                .frame(width: 44, height: 44)

                VStack(alignment: .leading, spacing: 2) {
                    Text("我喜欢")
                        .font(.body.weight(.medium))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    Text("\(library.favorites.count) 首歌曲")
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

    @ViewBuilder
    private func artistListCard(groups: [ArtistGroup], emptyMessage: String) -> some View {
        plainCard {
            if groups.isEmpty {
                emptyInfoRow(emptyMessage)
            } else {
                ForEach(Array(groups.enumerated()), id: \.element.id) { index, group in
                    if index > 0 {
                        Divider().padding(.leading, 68)
                    }
                    Button {
                        route = .artistDetail(group)
                    } label: {
                        HStack(spacing: 12) {
                            ArtistAvatarView(name: group.name, size: 40)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(group.name)
                                    .font(.body.weight(.medium))
                                    .foregroundStyle(.primary)
                                    .lineLimit(1)
                                Text("\(group.songs.count) 首歌曲")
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
        }
    }

    private func emptyInfoRow(_ text: String) -> some View {
        Text(text)
            .font(.subheadline)
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 16)
            .padding(.vertical, 14)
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

@MainActor
private struct BiliFavSongsView: View {
    let title: String
    let mediaId: Int64?
    let totalCount: Int?

    @EnvironmentObject private var player: AudioPlayerManager
    @State private var songs: [Song] = []
    @State private var isLoading = false
    @State private var isLoadingMore = false
    @State private var currentPage = 0
    @State private var loadedRawCount = 0
    @State private var hasMore = false
    @State private var errorMessage: String?

    var body: some View {
        List {
            if isLoading && songs.isEmpty {
                HStack(spacing: 10) {
                    ProgressView()
                    Text("正在加载…")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                .padding(.vertical, 8)
            } else if let errorMessage, songs.isEmpty {
                VStack(alignment: .leading, spacing: 10) {
                    Text(errorMessage)
                        .font(.subheadline)
                        .foregroundStyle(.red)
                    Button("重试") {
                        Task { await load() }
                    }
                    .buttonStyle(.bordered)
                }
                .padding(.vertical, 8)
            } else if songs.isEmpty {
                ContentUnavailableView(
                    "暂无内容",
                    systemImage: "play.tv",
                    description: Text("该列表中没有可播放的视频")
                )
            } else {
                ForEach(songs) { song in
                    SongRowView(song: song, isCurrent: player.currentSong?.id == song.id) {
                        player.play(song: song, in: songs)
                    }
                }

                if mediaId != nil && hasMore {
                    HStack {
                        Spacer()
                        if isLoadingMore {
                            ProgressView()
                        } else {
                            Button("加载更多") {
                                Task { await loadMore() }
                            }
                            .font(.subheadline.weight(.medium))
                        }
                        Spacer()
                    }
                    .padding(.vertical, 8)
                }
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
        .refreshable {
            await load()
        }
        .task {
            if songs.isEmpty {
                await load()
            }
        }
    }

    private func load() async {
        guard let cookie = PlatformCredentialStore.shared.loadCredentialIfEnabled(for: .bilibili) else {
            errorMessage = "未找到已启用的哔哩哔哩凭据，请先登录。"
            return
        }
        isLoading = true
        errorMessage = nil
        defer { isLoading = false }

        do {
            if let mediaId {
                let pageResult = try await BiliAccountAPI.fetchFavFolderSongsPage(
                    mediaId: mediaId,
                    page: 1,
                    pageSize: 20,
                    cookie: cookie
                )
                songs = pageResult.songs
                currentPage = 1
                loadedRawCount = pageResult.rawCount
                hasMore = pageResult.hasMore && pageResult.rawCount > 0 && (totalCount.map { loadedRawCount < $0 } ?? true)
            } else {
                songs = try await BiliAccountAPI.fetchToViewSongs(cookie: cookie)
                currentPage = 1
                loadedRawCount = songs.count
                hasMore = false
            }
        } catch {
            errorMessage = "加载失败：\(error.localizedDescription)"
        }
    }

    private func loadMore() async {
        guard let mediaId, hasMore, !isLoading, !isLoadingMore else { return }
        guard let cookie = PlatformCredentialStore.shared.loadCredentialIfEnabled(for: .bilibili) else { return }
        isLoadingMore = true
        defer { isLoadingMore = false }

        do {
            let nextPage = currentPage + 1
            let pageResult = try await BiliAccountAPI.fetchFavFolderSongsPage(
                mediaId: mediaId,
                page: nextPage,
                pageSize: 20,
                cookie: cookie
            )
            var existingIds = Set(songs.map(\.id))
            let newSongs = pageResult.songs.filter { existingIds.insert($0.id).inserted }
            songs.append(contentsOf: newSongs)
            currentPage = nextPage
            loadedRawCount += pageResult.rawCount
            hasMore = pageResult.hasMore && pageResult.rawCount > 0 && (totalCount.map { loadedRawCount < $0 } ?? true)
        } catch {
            errorMessage = "加载更多失败：\(error.localizedDescription)"
        }
    }
}
