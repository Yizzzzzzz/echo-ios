import SwiftUI

private enum MineRoute: Hashable {
    case shortcut(MineShortcut)
    case stats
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
    case remotePlaylist(RemotePlaylistSummary)
    case ximalayaAlbum(XimalayaAlbumSummary)
    case ximalayaAnchor(XimalayaAnchorSummary)
}

@MainActor
struct MineView: View {
    @Environment(\.colorScheme) private var colorScheme
    @EnvironmentObject private var library: LibraryStore
    @EnvironmentObject private var localMusic: LocalMusicStore
    @Environment(\.playSelection) private var playSelection
    @EnvironmentObject private var player: AudioPlayerManager
    @EnvironmentObject private var theme: ThemeManager
    @ObservedObject private var credentials = PlatformCredentialStore.shared
    @ObservedObject private var remoteCountCache = RemotePlaylistCountCache.shared
    @ObservedObject private var eventStore = PlayEventStore.shared
    @ObservedObject private var ximalayaResumeStore = XimalayaResumePositionStore.shared

    @AppStorage(EchoAppStorageKeys.profileNickname) private var nickname = "我的音乐库"
    @AppStorage(EchoAppStorageKeys.profilePlatform) private var profilePlatform = "自动"
    @AppStorage(BiliProfileStorage.nicknameKey) private var biliNickname = ""
    @AppStorage(BiliProfileStorage.avatarKey) private var biliAvatar = ""
    @AppStorage(PlatformProfileStorage.neteaseNicknameKey) private var neteaseNickname = ""
    @AppStorage(PlatformProfileStorage.neteaseAvatarKey) private var neteaseAvatar = ""
    @AppStorage(PlatformProfileStorage.qqNicknameKey) private var qqNickname = ""
    @AppStorage(PlatformProfileStorage.qqAvatarKey) private var qqAvatar = ""
    @AppStorage(PlatformProfileStorage.kugouNicknameKey) private var kugouNickname = ""
    @AppStorage(PlatformProfileStorage.kugouAvatarKey) private var kugouAvatar = ""
    @AppStorage(PlatformProfileStorage.ximalayaNicknameKey) private var ximalayaNickname = ""
    @AppStorage(PlatformProfileStorage.ximalayaAvatarKey) private var ximalayaAvatar = ""
    @AppStorage(EchoAppStorageKeys.mineCategoryOrder) private var categoryOrderRaw = ""
    @AppStorage(EchoAppStorageKeys.pinnedShortcuts) private var pinnedShortcutsRaw = ""

    @State private var route: MineRoute?
    @State private var showSettings = false
    @State private var settingsSessionID = UUID()
    @State private var category = "本地"
    @State private var localSubTab = "歌单"
    @State private var localSearchQuery = ""
    @State private var favSubTab = "歌单"
    @State private var neteaseSubTab = "歌单"
    private struct PendingPlaylistDelete: Equatable {
        let id: UUID
        let name: String
        let songCount: Int
    }

    @State private var creating = false
    @State private var newPlaylistName = ""
    @State private var deletePlaylistConfirmation = DestructiveConfirmationState<PendingPlaylistDelete>()
    @State private var selectingPlatform = false
    @State private var biliFolders: [BiliFavFolder] = []
    @State private var biliLoading = false
    @State private var biliError: String?
    @State private var biliLoadedOnce = false
    @State private var biliLoadGeneration = 0

    @State private var neteasePlaylists: [RemotePlaylistSummary] = []
    @State private var neteaseLoading = false
    @State private var neteaseError: String?
    @State private var neteaseLoadedOnce = false
    @State private var neteaseLoadGeneration = 0

    @State private var qqPlaylists: [RemotePlaylistSummary] = []
    @State private var qqLoading = false
    @State private var qqError: String?
    @State private var qqLoadedOnce = false
    @State private var qqLoadGeneration = 0

    @State private var kugouPlaylists: [RemotePlaylistSummary] = []
    @State private var kugouLoading = false
    @State private var kugouError: String?
    @State private var kugouLoadedOnce = false
    @State private var kugouLoadGeneration = 0

    @State private var ximalayaSubTab = "订阅"
    @State private var ximalayaSubscriptions: [XimalayaAlbumSummary] = []
    @State private var ximalayaSubsPage = 0
    @State private var ximalayaSubsHasMore = false
    @State private var ximalayaSubsLoading = false
    @State private var ximalayaSubsLoadedOnce = false
    @State private var ximalayaSubsError: String?

    @State private var ximalayaLikedTracks: [Song] = []
    @State private var ximalayaLikedPage = 0
    @State private var ximalayaLikedHasMore = false
    @State private var ximalayaLikedLoading = false
    @State private var ximalayaLikedLoadedOnce = false
    @State private var ximalayaLikedError: String?

    @State private var ximalayaFollowingAnchors: [XimalayaAnchorSummary] = []
    @State private var ximalayaFollowingPage = 0
    @State private var ximalayaFollowingHasMore = false
    @State private var ximalayaFollowingLoading = false
    @State private var ximalayaFollowingLoadedOnce = false
    @State private var ximalayaFollowingError: String?

    @State private var ximalayaLoadGeneration = 0
    @State private var showXimalayaQrLogin = false
    @State private var ximalayaAlbumSeed: Song?
    @State private var ximalayaLoginNotice: String?

    private var categories: [String] { MineCategoryOrder.decode(from: categoryOrderRaw) }
    private let autoPlatformOrder: [CredentialPlatform] = [.qq, .netease, .bilibili, .kugou, .ximalaya]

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
        case .ximalaya: return "喜马拉雅"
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
            let platformNick: String
            let platformAvatarURL: URL?
            switch activePlatform {
            case .bilibili:
                platformNick = biliNickname.trimmingCharacters(in: .whitespacesAndNewlines)
                platformAvatarURL = PlatformCookieUtils.normalizeImageURL(biliAvatar)
            case .netease:
                platformNick = neteaseNickname.trimmingCharacters(in: .whitespacesAndNewlines)
                platformAvatarURL = PlatformCookieUtils.normalizeImageURL(neteaseAvatar)
            case .qq:
                platformNick = qqNickname.trimmingCharacters(in: .whitespacesAndNewlines)
                platformAvatarURL = PlatformCookieUtils.normalizeImageURL(qqAvatar)
            case .kugou:
                platformNick = kugouNickname.trimmingCharacters(in: .whitespacesAndNewlines)
                platformAvatarURL = PlatformCookieUtils.normalizeImageURL(kugouAvatar)
            case .ximalaya:
                platformNick = ximalayaNickname.trimmingCharacters(in: .whitespacesAndNewlines)
                platformAvatarURL = PlatformCookieUtils.normalizeImageURL(ximalayaAvatar)
            }
            let cleanPlatformNick = PlatformProfileStorage.isPlaceholderNickname(platformNick) ? "" : platformNick
            let fallbackTrimmed = nickname.trimmingCharacters(in: .whitespacesAndNewlines)
            let resolvedName = !cleanPlatformNick.isEmpty ? cleanPlatformNick : (fallbackTrimmed.isEmpty ? "我的音乐库" : fallbackTrimmed)
            return ResolvedProfile(
                platform: activePlatform,
                nickname: resolvedName,
                avatarURL: platformAvatarURL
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

    private var totalActualMinutes: Int {
        let measured = max(
            eventStore.totalActualListeningSeconds,
            eventStore.events.reduce(0.0) { $0 + $1.measuredSeconds }
        )
        return PlayStatsAggregator.roundedMinutes(measured)
    }

    private var totalLegacyEstimatedMinutes: Int {
        let legacy = eventStore.events.reduce(0.0) { $0 + $1.legacyEstimatedSeconds }
        return PlayStatsAggregator.roundedMinutes(legacy)
    }

    private func profileSubtitle(for profile: ResolvedProfile) -> String {
        if totalActualMinutes > 0 {
            return "听过 \(uniquePlayedSongs) 首 · \(totalActualMinutes) 分钟"
        }
        if totalLegacyEstimatedMinutes > 0 {
            return "听过 \(uniquePlayedSongs) 首 · 约 \(totalLegacyEstimatedMinutes) 分钟（旧估算）"
        }
        if uniquePlayedSongs > 0 || profile.platform != nil {
            return "听过 \(uniquePlayedSongs) 首 · 0 分钟"
        }
        return "登录平台账号以同步歌单"
    }

    private var allLibrarySongs: [Song] {
        var seen = Set<String>()
        var result: [Song] = []
        for song in library.favorites + library.playlists.flatMap(\.songs) + localMusic.songs {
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

    var body: some View {
        NavigationStack {
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 18) {
                        if let message = library.saveError {
                            saveErrorCard(message: message)
                        }

                        profileSection
                        shortcutsSection(scrollProxy: proxy)
                        if !library.recentlyPlayed.isEmpty {
                            recentSection
                        }
                        categorySection
                            .id("mine_category_anchor")
                        categoryContentSection
                    }
                    .padding(.top, 8)
                    .padding(.bottom, 16)
                }
                .overlay(alignment: .bottomTrailing) {
                    PlayingSongLocator(target: SongListRowID.target(in: visibleXimalayaSongs, currentID: player.currentSong?.id),
                                       proxy: proxy)
                }
            }
            .echoPageBackground()
            .echoTabNavigationBarBackground()
            .navigationTitle("")
            .navigationBarTitleDisplayMode(.inline)
            .navigationDestination(item: $route) { destination in
                destinationView(for: destination)
            }
            .toolbar {
                #if compiler(>=6.2)
                if #available(iOS 26, *) {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button {
                            route = .stats
                        } label: {
                            Image(systemName: "chart.bar")
                                .foregroundStyle(.primary)
                        }
                        .accessibilityLabel("播放统计")
                    }

                    ToolbarSpacer(.fixed, placement: .topBarTrailing)

                    ToolbarItem(placement: .topBarTrailing) {
                        Button {
                            settingsSessionID = UUID()
                            showSettings = true
                        } label: {
                            Image(systemName: "gearshape")
                                .foregroundStyle(.primary)
                        }
                        .accessibilityLabel("设置")
                    }
                } else {
                    legacyToolbarItems
                }
                #else
                legacyToolbarItems
                #endif
            }
            .alert("新建歌单", isPresented: $creating) {
                TextField("输入歌单名称", text: $newPlaylistName)
                Button("取消", role: .cancel) {}
                Button("创建") { library.createPlaylist(name: newPlaylistName) }
                    .disabled(newPlaylistName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            .echoDestructiveConfirmation($deletePlaylistConfirmation) { target in
                DestructiveConfirmationSpec(
                    title: "删除歌单「\(target.name)」？",
                    message: "将删除该歌单及其内的 \(target.songCount) 首歌曲编排，删除后可在「已删除歌单」中尝试恢复。",
                    confirmTitle: "删除歌单"
                )
            } onConfirm: { target in
                library.deletePlaylist(id: target.id)
            }
            .sheet(isPresented: $showSettings) {
                NavigationStack {
                    SettingsView()
                        .toolbar {
                            ToolbarItem(placement: .topBarTrailing) {
                                Button("完成") { showSettings = false }
                            }
                        }
                }
                .id(settingsSessionID)
                .presentationDetents([.large])
                .presentationDragIndicator(.visible)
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
                            .echoRowBackground()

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
                                .echoRowBackground()
                            }
                        } header: {
                            Text("选择头像与资料来源")
                        } footer: {
                            Text("自动模式按 QQ音乐 > 网易云 > 哔哩哔哩 > 酷狗 > 喜马拉雅 顺序使用已登录平台；所选平台退出登录后将自动回退为自动。")
                        }
                    }
                    .listStyle(.insetGrouped)
                    .echoListBackground()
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
                triggerLoadForCurrentCategory(force: false)
            }
            .onChange(of: credentials.metadata) { oldMeta, newMeta in
                reconcileProfilePlatform()
                if oldMeta[.bilibili] != newMeta[.bilibili] {
                    biliLoadGeneration += 1
                    biliLoading = false
                    biliFolders = []
                    biliError = nil
                    biliLoadedOnce = false
                    if isPlatformLoggedIn(.bilibili) && category == "哔哩哔哩" {
                        Task { await loadBiliFolders(force: true) }
                    }
                }
                if oldMeta[.netease] != newMeta[.netease] {
                    neteaseLoadGeneration += 1
                    neteaseLoading = false
                    neteasePlaylists = []
                    neteaseError = nil
                    neteaseLoadedOnce = false
                    RemotePlaylistCountCache.shared.clear(for: .netease)
                    if isPlatformLoggedIn(.netease) && category == "网易云" {
                        Task { await loadNeteasePlaylists(force: true) }
                    }
                }
                if oldMeta[.qq] != newMeta[.qq] {
                    qqLoadGeneration += 1
                    qqLoading = false
                    qqPlaylists = []
                    qqError = nil
                    qqLoadedOnce = false
                    RemotePlaylistCountCache.shared.clear(for: .qq)
                    if isPlatformLoggedIn(.qq) && category == "QQ音乐" {
                        Task { await loadQqPlaylists(force: true) }
                    }
                }
                if oldMeta[.kugou] != newMeta[.kugou] {
                    kugouLoadGeneration += 1
                    kugouLoading = false
                    kugouPlaylists = []
                    kugouError = nil
                    kugouLoadedOnce = false
                    RemotePlaylistCountCache.shared.clear(for: .kugou)
                    if isPlatformLoggedIn(.kugou) && category == "酷狗" {
                        Task { await loadKugouPlaylists(force: true) }
                    }
                }
                if oldMeta[.ximalaya] != newMeta[.ximalaya] {
                    resetXimalayaRemoteState()
                    if isPlatformLoggedIn(.ximalaya) && category == "喜马拉雅" {
                        Task { await loadXimalayaSubTabIfNeeded(force: true) }
                    }
                }
            }
            .onChange(of: category) { _, _ in
                triggerLoadForCurrentCategory(force: false)
            }
            .onChange(of: ximalayaSubTab) { _, _ in
                if category == "喜马拉雅" {
                    Task { await loadXimalayaSubTabIfNeeded(force: false) }
                }
            }
            .sheet(isPresented: $showXimalayaQrLogin) {
                PlatformQrLoginSheet(platform: .ximalaya) { message in
                    ximalayaLoginNotice = message
                }
            }
            .sheet(item: $ximalayaAlbumSeed) { seed in
                XimalayaAlbumView(seed: seed, isPresentedAsSheet: true)
            }
            .alert("提示", isPresented: Binding(
                get: { ximalayaLoginNotice != nil },
                set: { if !$0 { ximalayaLoginNotice = nil } }
            )) {
                Button("好", role: .cancel) { ximalayaLoginNotice = nil }
            } message: {
                Text(ximalayaLoginNotice ?? "")
            }
        }
    }

    // MARK: - Toolbar

    @ToolbarContentBuilder
    private var legacyToolbarItems: some ToolbarContent {
        ToolbarItem(placement: .topBarTrailing) {
            Button {
                route = .stats
            } label: {
                Image(systemName: "chart.bar")
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(.primary)
                    .frame(width: 34, height: 34)
                    .echoGlassCapsule()
            }
            .buttonStyle(.plain)
            .accessibilityLabel("播放统计")
        }

        ToolbarItem(placement: .topBarTrailing) {
            Button {
                settingsSessionID = UUID()
                showSettings = true
            } label: {
                Image(systemName: "gearshape")
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(.primary)
                    .frame(width: 34, height: 34)
                    .echoGlassCapsule()
            }
            .buttonStyle(.plain)
            .accessibilityLabel("设置")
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
        case .platformAccounts:
            PlatformAccountsView()
        case .recentAll:
            LibrarySongs(recent: true)
        case .artists:
            ArtistListView(title: "收藏歌手", songs: library.favorites)
        case .artistDetail(let group):
            ArtistDetailView(group: group)
        case .dislikes:
            LibrarySongs(recent: false)
        case .backup:
            BackupView()
        case .mirrors:
            RemotePlaylistMirrorsView()
        case .localMusic:
            LocalMusicView()
        case .playlist(let id):
            PlaylistDetailView(playlistId: id)
        case .deleted:
            List {
                if deleted.isEmpty {
                    ContentUnavailableView(
                        "暂无操作记录",
                        systemImage: "clock.arrow.circlepath",
                        description: Text("删除的歌单会显示在这里以便恢复")
                    )
                } else {
                    ForEach(deleted) { entry in
                        Button("恢复「\(entry.playlist.name)」") { library.rollback(entry) }
                            .echoRowBackground()
                    }
                }
            }
            .listStyle(.insetGrouped)
            .echoListBackground()
            .navigationTitle("已删除的歌单")
            .navigationBarTitleDisplayMode(.inline)
        case .biliFavFolder(let folder):
            BiliFavSongsView(title: folder.title, mediaId: folder.id, totalCount: folder.mediaCount)
        case .biliToView:
            BiliFavSongsView(title: "稍后再看", mediaId: nil, totalCount: nil)
        case .remotePlaylist(let summary):
            RemotePlatformPlaylistView(playlist: summary)
        case .ximalayaAlbum(let summary):
            XimalayaAlbumView(albumId: summary.id, initialAlbum: summary)
        case .ximalayaAnchor(let anchor):
            XimalayaAnchorView(anchor: anchor)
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
        .echoCardSurface(cornerRadius: 14, coverActive: theme.coverPalette != nil)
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
        .echoCardSurface(cornerRadius: 16, coverActive: theme.coverPalette != nil)
        .padding(.horizontal, 16)
    }

    @ViewBuilder
    private func profileAvatar(for profile: ResolvedProfile) -> some View {
        if let avatarURL = profile.avatarURL {
            CachedImage(url: avatarURL) { image in
                image.resizable().scaledToFill()
            } placeholder: {
                ArtistAvatarView(name: profile.nickname, size: 48)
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
                            colors: [theme.accentColor, theme.accentColor.opacity(0.65)],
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

    private struct PrimaryShortcutItem: Identifiable {
        let shortcut: MineShortcut
        let title: String
        let systemImage: String
        var id: MineShortcut { shortcut }
    }

    private var primaryShortcuts: [PrimaryShortcutItem] {
        [
            PrimaryShortcutItem(shortcut: .favorites, title: "我喜欢", systemImage: "heart.fill"),
            PrimaryShortcutItem(shortcut: .downloads, title: "下载", systemImage: "arrow.down.to.line"),
            PrimaryShortcutItem(shortcut: .local, title: "本地", systemImage: "folder.fill"),
            PrimaryShortcutItem(shortcut: .sources, title: "音源", systemImage: "waveform")
        ]
    }

    private func shortcutsSection(scrollProxy: ScrollViewProxy) -> some View {
        let columns = Array(repeating: GridItem(.flexible(), spacing: 10), count: 4)
        return LazyVGrid(columns: columns, spacing: 10) {
            ForEach(primaryShortcuts) { item in
                Button {
                    if item.shortcut == .local {
                        category = "本地"
                        withAnimation(.easeInOut(duration: 0.2)) {
                            scrollProxy.scrollTo("mine_category_anchor", anchor: .top)
                        }
                    } else {
                        route = .shortcut(item.shortcut)
                    }
                } label: {
                    VStack(spacing: 6) {
                        Image(systemName: item.systemImage)
                            .font(.title3)
                            .foregroundStyle(theme.accentColor)
                            .frame(height: 24)
                        Text(item.title)
                            .font(.caption.weight(.medium))
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 14)
                    .echoCardSurface(cornerRadius: 14, coverActive: theme.coverPalette != nil)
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
            PlaylistDetailView.favorites()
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
            LibrarySongs(recent: false)
        case .backup:
            BackupView()
        }
    }

    // MARK: - Recent & Categories

    private var recentSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("最近播放")
                    .font(.headline.weight(.bold))
                    .foregroundStyle(.primary)
                Spacer()
                Button("全部 >") {
                    route = .recentAll
                }
                .font(.subheadline)
                .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 16)

            SongStrip(songs: library.recentlyPlayed)
        }
    }

    private var categorySection: some View {
        EchoChips(items: categories, selection: $category, style: .glass)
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
        case "喜马拉雅":
            ximalayaCategoryContent
        default:
            EmptyView()
        }
    }

    private var trimmedLocalQuery: String {
        localSearchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func songsMatchLocalQuery(_ songs: [Song], query: String) -> Bool {
        songs.contains { song in
            let displayed = library.displaySong(song)
            return displayed.title.localizedCaseInsensitiveContains(query)
                || displayed.artist.localizedCaseInsensitiveContains(query)
        }
    }

    private var showFavoritesInLocal: Bool {
        let q = trimmedLocalQuery
        guard !q.isEmpty else { return true }
        return "我喜欢的音乐".localizedCaseInsensitiveContains(q)
            || "我喜欢".localizedCaseInsensitiveContains(q)
            || songsMatchLocalQuery(library.favorites, query: q)
    }

    private var filteredLocalPlaylists: [UserPlaylist] {
        let q = trimmedLocalQuery
        guard !q.isEmpty else { return library.playlists }
        return library.playlists.filter { list in
            list.name.localizedCaseInsensitiveContains(q)
                || songsMatchLocalQuery(list.songs, query: q)
        }
    }

    private var showLocalFilesInLocal: Bool {
        let q = trimmedLocalQuery
        guard !q.isEmpty else { return true }
        return "本地文件".localizedCaseInsensitiveContains(q)
            || "本地音乐".localizedCaseInsensitiveContains(q)
            || songsMatchLocalQuery(localMusic.songs, query: q)
    }

    private var filteredLibraryArtistGroups: [ArtistGroup] {
        let q = trimmedLocalQuery
        guard !q.isEmpty else { return libraryArtistGroups }
        return libraryArtistGroups.filter { group in
            group.name.localizedCaseInsensitiveContains(q)
                || songsMatchLocalQuery(group.songs, query: q)
        }
    }

    private var localSegmentedControl: some View {
        Picker("本地音乐分类", selection: $localSubTab) {
            ForEach(["歌单", "歌手"], id: \.self) { tab in
                Text(tab).tag(tab)
            }
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .padding(.horizontal, 16)
    }

    private var localSearchPill: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .font(.subheadline)
                .foregroundStyle(.secondary)
            TextField("搜索本地歌单 / 歌曲", text: $localSearchQuery)
                .font(.subheadline)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            if !localSearchQuery.isEmpty {
                Button {
                    localSearchQuery = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("清除搜索")
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        // Dark keeps the nested level2 fill (level1 would vanish into the
        // dark card); light uses level1 on the level0 page.
        .background(colorScheme == .dark ? EchoSurfaceTokens.level2 : EchoSurfaceTokens.level1,
                    in: Capsule())
        .echoAccessibilityStroke(in: Capsule())
        .padding(.horizontal, 16)
    }

    private var localCategoryContent: some View {
        VStack(alignment: .leading, spacing: 14) {
            localSegmentedControl
            localSearchPill

            if localSubTab == "歌单" {
                VStack(spacing: 10) {
                    if trimmedLocalQuery.isEmpty {
                        createPlaylistCardRow
                    }
                    if showFavoritesInLocal {
                        favoritesPlaylistCardRow
                    }
                    ForEach(filteredLocalPlaylists) { list in
                        playlistCardRow(list)
                    }
                    if showLocalFilesInLocal {
                        localFilesCardRow
                    }
                    if !trimmedLocalQuery.isEmpty && !showFavoritesInLocal && filteredLocalPlaylists.isEmpty && !showLocalFilesInLocal {
                        plainCard {
                            emptyInfoRow("未找到匹配的本地歌单或歌曲")
                        }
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
                artistListCard(
                    groups: filteredLibraryArtistGroups,
                    emptyMessage: trimmedLocalQuery.isEmpty ? "收藏或添加歌曲后将自动按歌手聚合" : "未找到匹配的歌手或歌曲"
                )
            }
        }
    }

    private var createPlaylistCardRow: some View {
        HStack(spacing: 12) {
            Button {
                newPlaylistName = ""
                creating = true
            } label: {
                HStack(spacing: 12) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .fill(theme.accentColor.opacity(0.20))
                        Image(systemName: "plus")
                            .font(.body.weight(.semibold))
                            .foregroundStyle(theme.accentColor)
                    }
                    .frame(width: 44, height: 44)

                    Text("新建歌单")
                        .font(.body.weight(.medium))
                        .foregroundStyle(theme.accentColor)
                        .lineLimit(1)

                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            Button {
                route = .deleted
            } label: {
                Image(systemName: "clock.arrow.circlepath")
                    .font(.body)
                    .foregroundStyle(.secondary)
                    .frame(width: 32, height: 32)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("歌单操作记录")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .echoCardSurface(cornerRadius: 14, coverActive: theme.coverPalette != nil)
        .padding(.horizontal, 16)
    }

    private var favoritesPlaylistCardRow: some View {
        HStack(spacing: 12) {
            Button {
                route = .shortcut(.favorites)
            } label: {
                HStack(spacing: 12) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .fill(Color.pink.opacity(0.16))
                        Image(systemName: "heart.fill")
                            .font(.body)
                            .foregroundStyle(Color.pink)
                    }
                    .frame(width: 44, height: 44)

                    VStack(alignment: .leading, spacing: 2) {
                        Text("我喜欢的音乐")
                            .font(.body.weight(.medium))
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                        Text("\(library.favorites.count) 首")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            Menu {
                Button {
                    route = .shortcut(.favorites)
                } label: {
                    Label("打开", systemImage: "music.note.list")
                }
            } label: {
                Image(systemName: "ellipsis")
                    .rotationEffect(.degrees(90))
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .frame(width: 32, height: 32)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel("更多操作")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .echoCardSurface(cornerRadius: 14, coverActive: theme.coverPalette != nil)
        .padding(.horizontal, 16)
    }

    private func playlistCardRow(_ list: UserPlaylist) -> some View {
        HStack(spacing: 12) {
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
                        Text("\(list.songs.count) 首")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            Menu {
                Button {
                    route = .playlist(list.id)
                } label: {
                    Label("打开歌单", systemImage: "music.note.list")
                }
                Button(role: .destructive) {
                    deletePlaylistConfirmation.request(
                        PendingPlaylistDelete(id: list.id, name: list.name, songCount: list.songs.count)
                    )
                } label: {
                    Label("删除歌单", systemImage: "trash")
                }
            } label: {
                Image(systemName: "ellipsis")
                    .rotationEffect(.degrees(90))
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .frame(width: 32, height: 32)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel("更多操作")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .echoCardSurface(cornerRadius: 14, coverActive: theme.coverPalette != nil)
        .padding(.horizontal, 16)
    }

    private var localFilesCardRow: some View {
        HStack(spacing: 12) {
            Button {
                route = .localMusic
            } label: {
                HStack(spacing: 12) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .fill(Color(.tertiarySystemFill))
                        Image(systemName: "folder.fill")
                            .font(.body)
                            .foregroundStyle(.secondary)
                    }
                    .frame(width: 44, height: 44)

                    VStack(alignment: .leading, spacing: 2) {
                        Text("本地文件")
                            .font(.body.weight(.medium))
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                        Text("\(localMusic.tracks.count) 首")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            Menu {
                Button {
                    route = .localMusic
                } label: {
                    Label("打开本地文件", systemImage: "folder")
                }
            } label: {
                Image(systemName: "ellipsis")
                    .rotationEffect(.degrees(90))
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .frame(width: 32, height: 32)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel("更多操作")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .echoCardSurface(cornerRadius: 14, coverActive: theme.coverPalette != nil)
        .padding(.horizontal, 16)
    }

    private var favoritesCategoryContent: some View {
        VStack(alignment: .leading, spacing: 14) {
            subTabBar(items: ["歌单", "歌手", "热点"], selection: $favSubTab, label: "收藏分类")

            if favSubTab == "歌单" {
                plainCard {
                    favoritesPlaylistRow
                    ForEach(library.playlists) { list in
                        Divider().padding(.leading, 68)
                        playlistRow(list)
                    }
                }
                if !library.favoriteXimalayaAlbums.isEmpty {
                    groupedSection(title: "喜马拉雅专辑") {
                        ForEach(Array(library.favoriteXimalayaAlbums.enumerated()), id: \.element.id) { index, album in
                            if index > 0 {
                                Divider().padding(.leading, 68)
                            }
                            favoriteXimalayaAlbumRow(album)
                        }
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
        remotePlatformCategoryContent(
            platform: .qq,
            loggedIn: isPlatformLoggedIn(.qq),
            playlists: qqPlaylists,
            isLoading: qqLoading,
            error: qqError,
            loginPrompt: "登录 QQ音乐 账号以同步歌单",
            emptyPrompt: "暂无 QQ音乐 歌单",
            onRefresh: { Task { await loadQqPlaylists(force: true) } }
        )
    }

    private var neteaseCategoryContent: some View {
        let loggedIn = isPlatformLoggedIn(.netease)
        return VStack(alignment: .leading, spacing: 14) {
            subTabBar(items: ["歌单", "专辑"], selection: $neteaseSubTab, label: "网易云音乐分类")

            if neteaseSubTab == "歌单" {
                remotePlatformCategoryContent(
                    platform: .netease,
                    loggedIn: loggedIn,
                    playlists: neteasePlaylists,
                    isLoading: neteaseLoading,
                    error: neteaseError,
                    loginPrompt: "登录网易云音乐账号以同步歌单",
                    emptyPrompt: "暂无网易云音乐歌单",
                    onRefresh: { Task { await loadNeteasePlaylists(force: true) } }
                )
            } else {
                plainCard {
                    if loggedIn {
                        emptyInfoRow("专辑同步将在后续版本支持")
                    } else {
                        actionRow(title: "登录网易云音乐账号以同步专辑", systemImage: "person.crop.circle") {
                            route = .platformAccounts
                        }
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
                                    .foregroundStyle(theme.accentColor)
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
        remotePlatformCategoryContent(
            platform: .kugou,
            loggedIn: isPlatformLoggedIn(.kugou),
            playlists: kugouPlaylists,
            isLoading: kugouLoading,
            error: kugouError,
            loginPrompt: "登录酷狗账号以同步歌单",
            emptyPrompt: "暂无酷狗歌单",
            onRefresh: { Task { await loadKugouPlaylists(force: true) } }
        )
    }

    // MARK: - Ximalaya Category Content (订阅 / 收藏 / 关注 只读同步 + 本机历史)

    private var visibleXimalayaSongs: [Song] {
        guard category == "喜马拉雅" else { return [] }
        if ximalayaSubTab == "历史" { return localXimalayaHistory }
        if ximalayaSubTab == "收藏", isPlatformLoggedIn(.ximalaya) { return ximalayaLikedTracks }
        return []
    }

    private var localXimalayaHistory: [Song] {
        library.recentlyPlayed.filter { $0.platform == .ximalaya }
    }

    private var ximalayaCategoryContent: some View {
        let loggedIn = isPlatformLoggedIn(.ximalaya)
        return VStack(alignment: .leading, spacing: 14) {
            subTabBar(items: ["订阅", "收藏", "关注", "历史"], selection: $ximalayaSubTab, label: "喜马拉雅分类")

            if ximalayaSubTab == "历史" {
                ximalayaLocalHistoryContent
            } else if !loggedIn {
                ximalayaLoginPromptCard
            } else {
                switch ximalayaSubTab {
                case "订阅":
                    ximalayaSubscriptionsContent
                case "收藏":
                    ximalayaLikedTracksContent
                case "关注":
                    ximalayaFollowingContent
                default:
                    EmptyView()
                }
            }
        }
    }

    private var ximalayaLoginPromptCard: some View {
        plainCard {
            VStack(alignment: .leading, spacing: 10) {
                Text("登录喜马拉雅账号以只读同步订阅、收藏声音与关注主播")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                HStack(spacing: 10) {
                    Button {
                        showXimalayaQrLogin = true
                    } label: {
                        Label("扫码登录", systemImage: "qrcode.viewfinder")
                            .font(.subheadline.weight(.semibold))
                    }
                    .buttonStyle(.borderedProminent)

                    Button {
                        route = .platformAccounts
                    } label: {
                        Text("账号管理")
                            .font(.subheadline.weight(.medium))
                    }
                    .buttonStyle(.bordered)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 16)
            .padding(.vertical, 14)
        }
    }

    @ViewBuilder
    private var ximalayaSubscriptionsContent: some View {
        if ximalayaSubsLoading && ximalayaSubscriptions.isEmpty {
            ximalayaLoadingCard("正在加载喜马拉雅订阅…")
        } else if let error = ximalayaSubsError, ximalayaSubscriptions.isEmpty {
            ximalayaErrorCard(error) {
                Task { await loadXimalayaSubscriptions(reset: true) }
            }
        } else if ximalayaSubscriptions.isEmpty {
            ximalayaEmptyCard("暂无订阅专辑（只读同步）") {
                Task { await loadXimalayaSubscriptions(reset: true) }
            }
        } else {
            VStack(alignment: .leading, spacing: 10) {
                plainCard {
                    ForEach(Array(ximalayaSubscriptions.enumerated()), id: \.element.id) { index, album in
                        if index > 0 { Divider().padding(.leading, 80) }
                        Button {
                            route = .ximalayaAlbum(album)
                        } label: {
                            HStack(spacing: 8) {
                                XimalayaAlbumListRow(album: album)
                                Image(systemName: "chevron.right")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.tertiary)
                            }
                            .padding(.horizontal, 16)
                            .padding(.vertical, 10)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .contextMenu {
                            Button {
                                route = .ximalayaAlbum(album)
                            } label: {
                                Label("打开专辑", systemImage: "headphones")
                            }
                            let favorited = library.isFavoriteXimalayaAlbum(album.id)
                            Button {
                                library.toggleFavoriteXimalayaAlbum(
                                    FavoriteXimalayaAlbum(
                                        albumId: album.id,
                                        title: album.title,
                                        coverURL: album.coverURL,
                                        anchorName: album.anchorName,
                                        trackCount: album.trackCount
                                    )
                                )
                            } label: {
                                Label(favorited ? "取消收藏专辑" : "收藏专辑", systemImage: favorited ? "bookmark.slash" : "bookmark")
                            }
                        }
                    }
                    if ximalayaSubsHasMore {
                        Divider().padding(.leading, 16)
                        HStack {
                            Spacer()
                            if ximalayaSubsLoading {
                                ProgressView()
                            } else {
                                Button("加载更多") {
                                    Task { await loadXimalayaSubscriptions(reset: false) }
                                }
                                .font(.subheadline.weight(.medium))
                            }
                            Spacer()
                        }
                        .padding(.vertical, 12)
                    }
                }
                ximalayaFooterRefresh(note: "仅只读展示订阅专辑", isLoading: ximalayaSubsLoading) {
                    Task { await loadXimalayaSubscriptions(reset: true) }
                }
            }
        }
    }

    @ViewBuilder
    private var ximalayaLikedTracksContent: some View {
        if ximalayaLikedLoading && ximalayaLikedTracks.isEmpty {
            ximalayaLoadingCard("正在加载收藏的声音…")
        } else if let error = ximalayaLikedError, ximalayaLikedTracks.isEmpty {
            ximalayaErrorCard(error) {
                Task { await loadXimalayaLikedTracks(reset: true) }
            }
        } else if ximalayaLikedTracks.isEmpty {
            ximalayaEmptyCard("暂无收藏声音（只读同步）") {
                Task { await loadXimalayaLikedTracks(reset: true) }
            }
        } else {
            VStack(alignment: .leading, spacing: 10) {
                plainCard {
                    ForEach(songRows(ximalayaLikedTracks)) { entry in
                        let index = entry.id.index
                        let song = entry.item
                        if index > 0 { Divider().padding(.leading, 74) }
                        SongRowView(
                            song: song,
                            isCurrent: player.currentSong?.id == song.id,
                            actions: ximalayaSongRowActions(for: song)
                        ) {
                            playSelection(player, song: song, in: ximalayaLikedTracks)
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 10)
                        .id(entry.id)
                    }
                    if ximalayaLikedHasMore {
                        Divider().padding(.leading, 16)
                        HStack {
                            Spacer()
                            if ximalayaLikedLoading {
                                ProgressView()
                            } else {
                                Button("加载更多") {
                                    Task { await loadXimalayaLikedTracks(reset: false) }
                                }
                                .font(.subheadline.weight(.medium))
                            }
                            Spacer()
                        }
                        .padding(.vertical, 12)
                    }
                }
                ximalayaFooterRefresh(note: "仅只读展示收藏声音", isLoading: ximalayaLikedLoading) {
                    Task { await loadXimalayaLikedTracks(reset: true) }
                }
            }
        }
    }

    @ViewBuilder
    private var ximalayaFollowingContent: some View {
        if ximalayaFollowingLoading && ximalayaFollowingAnchors.isEmpty {
            ximalayaLoadingCard("正在加载关注的主播…")
        } else if let error = ximalayaFollowingError, ximalayaFollowingAnchors.isEmpty {
            ximalayaErrorCard(error) {
                Task { await loadXimalayaFollowing(reset: true) }
            }
        } else if ximalayaFollowingAnchors.isEmpty {
            ximalayaEmptyCard("暂无关注的主播（只读同步）") {
                Task { await loadXimalayaFollowing(reset: true) }
            }
        } else {
            VStack(alignment: .leading, spacing: 10) {
                plainCard {
                    ForEach(Array(ximalayaFollowingAnchors.enumerated()), id: \.element.id) { index, anchor in
                        if index > 0 { Divider().padding(.leading, 72) }
                        Button {
                            route = .ximalayaAnchor(anchor)
                        } label: {
                            HStack(spacing: 12) {
                                ArtistAvatarView(name: anchor.nickname, size: 44, avatarURL: anchor.avatarURL)
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(anchor.nickname)
                                        .font(.body.weight(.medium))
                                        .foregroundStyle(.primary)
                                        .lineLimit(1)
                                    let parts: [String] = [
                                        anchor.albumCount.flatMap { $0 > 0 ? "\($0) 张专辑" : nil },
                                        anchor.followerCount.flatMap { $0 > 0 ? "\($0) 粉丝" : nil }
                                    ].compactMap { $0 }
                                    Text(parts.isEmpty ? (anchor.description.isEmpty ? "喜马拉雅主播" : anchor.description) : parts.joined(separator: " · "))
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                }
                                Spacer(minLength: 0)
                                Image(systemName: "chevron.right")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.tertiary)
                            }
                            .padding(.horizontal, 16)
                            .padding(.vertical, 10)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                    if ximalayaFollowingHasMore {
                        Divider().padding(.leading, 16)
                        HStack {
                            Spacer()
                            if ximalayaFollowingLoading {
                                ProgressView()
                            } else {
                                Button("加载更多") {
                                    Task { await loadXimalayaFollowing(reset: false) }
                                }
                                .font(.subheadline.weight(.medium))
                            }
                            Spacer()
                        }
                        .padding(.vertical, 12)
                    }
                }
                ximalayaFooterRefresh(note: "仅只读展示关注主播", isLoading: ximalayaFollowingLoading) {
                    Task { await loadXimalayaFollowing(reset: true) }
                }
            }
        }
    }

    private var ximalayaLocalHistoryContent: some View {
        let items = localXimalayaHistory
        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                Image(systemName: "iphone")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Text("本机记录 · 喜马拉雅网页端暂不提供云端收听历史同步")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 20)

            plainCard {
                if items.isEmpty {
                    emptyInfoRow("暂无本机喜马拉雅收听记录，播放声音后将自动记录续播位置")
                } else {
                    ForEach(songRows(items)) { entry in
                        let index = entry.id.index
                        let song = entry.item
                        if index > 0 { Divider().padding(.leading, 74) }
                        let resumeEntry = ximalayaResumeStore.entry(for: song.platformId)
                        let resumePos = resumeEntry.flatMap {
                            XimalayaResumePolicy.usableResumePosition(saved: $0.position, duration: song.duration ?? $0.duration)
                        }
                        VStack(alignment: .leading, spacing: 4) {
                            SongRowView(
                                song: song,
                                isCurrent: player.currentSong?.id == song.id,
                                actions: ximalayaSongRowActions(for: song)
                            ) {
                                playSelection(player, song: song, in: items)
                            }
                            if let resumePos {
                                HStack(spacing: 6) {
                                    Image(systemName: "clock.arrow.circlepath")
                                        .font(.caption2)
                                    Text(XimalayaResumePolicy.formattedProgress(position: resumePos, duration: song.duration ?? resumeEntry?.duration))
                                        .font(.caption2.weight(.medium))
                                }
                                .foregroundStyle(theme.accentColor)
                                .padding(.leading, 60)
                            }
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 10)
                        .id(entry.id)
                    }
                }
            }
        }
    }

    private func ximalayaSongRowActions(for song: Song) -> SongRowActions {
        var actions = SongRowActions.playback(song, player: player, selection: playSelection)
        actions.onViewAlbum = { ximalayaAlbumSeed = song }
        return actions
    }

    private func ximalayaLoadingCard(_ text: String) -> some View {
        plainCard {
            HStack(spacing: 10) {
                ProgressView()
                Text(text)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 14)
        }
    }

    private func ximalayaErrorCard(_ message: String, retry: @escaping () -> Void) -> some View {
        plainCard {
            VStack(alignment: .leading, spacing: 8) {
                Text(message)
                    .font(.subheadline)
                    .foregroundStyle(.red)
                HStack(spacing: 12) {
                    Button("重试", action: retry)
                        .font(.subheadline.weight(.medium))
                    Button("账号管理") {
                        route = .platformAccounts
                    }
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 16)
            .padding(.vertical, 14)
        }
    }

    private func ximalayaEmptyCard(_ text: String, refresh: @escaping () -> Void) -> some View {
        plainCard {
            HStack {
                Text(text)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                Spacer()
                Button("刷新", action: refresh)
                    .font(.caption.weight(.medium))
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 14)
        }
    }

    private func ximalayaFooterRefresh(note: String, isLoading: Bool, action: @escaping () -> Void) -> some View {
        HStack {
            Text(note)
                .font(.caption2)
                .foregroundStyle(.tertiary)
            Spacer()
            Button(action: action) {
                Label(isLoading ? "正在刷新…" : "刷新", systemImage: "arrow.clockwise")
                    .font(.caption.weight(.medium))
            }
            .disabled(isLoading)
        }
        .padding(.horizontal, 20)
    }

    @ViewBuilder
    private func remotePlatformCategoryContent(
        platform: CredentialPlatform,
        loggedIn: Bool,
        playlists: [RemotePlaylistSummary],
        isLoading: Bool,
        error: String?,
        loginPrompt: String,
        emptyPrompt: String,
        onRefresh: @escaping () -> Void
    ) -> some View {
        if !loggedIn {
            plainCard {
                actionRow(title: loginPrompt, systemImage: "person.crop.circle") {
                    route = .platformAccounts
                }
            }
        } else if isLoading && playlists.isEmpty {
            plainCard {
                HStack(spacing: 10) {
                    ProgressView()
                    Text("正在加载\(platform.displayName)歌单…")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 14)
            }
        } else if let error, playlists.isEmpty {
            plainCard {
                VStack(alignment: .leading, spacing: 8) {
                    Text(error)
                        .font(.subheadline)
                        .foregroundStyle(.red)
                    Button("重试", action: onRefresh)
                        .font(.subheadline.weight(.medium))
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 16)
                .padding(.vertical, 14)
            }
        } else if playlists.isEmpty {
            plainCard {
                HStack {
                    Text(emptyPrompt)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("刷新", action: onRefresh)
                        .font(.caption.weight(.medium))
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 14)
            }
        } else {
            let liked = playlists.filter { $0.kind == .liked }
            let created = playlists.filter { $0.kind == .created || $0.kind == .other }
            let collected = playlists.filter { $0.kind == .collected }
            let mineList = liked + created

            VStack(alignment: .leading, spacing: 16) {
                if let error {
                    plainCard {
                        VStack(alignment: .leading, spacing: 8) {
                            Text(error)
                                .font(.caption)
                                .foregroundStyle(.red)
                            HStack(spacing: 12) {
                                Button("重试", action: onRefresh)
                                    .font(.caption.weight(.semibold))
                                Button("账号管理") {
                                    route = .platformAccounts
                                }
                                .font(.caption.weight(.medium))
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 12)
                    }
                }
                if !mineList.isEmpty {
                    groupedSection(title: "创建的歌单") {
                        ForEach(Array(mineList.enumerated()), id: \.element.id) { index, item in
                            if index > 0 {
                                Divider().padding(.leading, 68)
                            }
                            remotePlaylistRow(item)
                        }
                    }
                }
                if !collected.isEmpty {
                    groupedSection(title: "收藏的歌单") {
                        ForEach(Array(collected.enumerated()), id: \.element.id) { index, item in
                            if index > 0 {
                                Divider().padding(.leading, 68)
                            }
                            remotePlaylistRow(item)
                        }
                    }
                }
                HStack {
                    Spacer()
                    Button {
                        onRefresh()
                    } label: {
                        Label(isLoading ? "正在刷新…" : "刷新歌单", systemImage: "arrow.clockwise")
                            .font(.caption.weight(.medium))
                    }
                    .disabled(isLoading)
                    Spacer()
                }
            }
        }
    }

    private func remotePlaylistRow(_ item: RemotePlaylistSummary) -> some View {
        Button {
            route = .remotePlaylist(item)
        } label: {
            HStack(spacing: 12) {
                if item.coverURL != nil {
                    SongArtworkView(url: item.coverURL, size: 44, cornerRadius: 8)
                } else {
                    ZStack {
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(theme.accentColor.opacity(0.14))
                            .frame(width: 44, height: 44)
                        Image(systemName: item.kind == .liked ? "heart.fill" : "music.note.list")
                            .foregroundStyle(item.kind == .liked ? Color.red : theme.accentColor)
                    }
                }
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(item.name)
                            .font(.body)
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                        if item.kind == .liked {
                            Text("我喜欢")
                                .font(.caption2.weight(.semibold))
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(Color.red.opacity(0.12), in: Capsule())
                                .foregroundStyle(.red)
                        }
                    }
                    let displayCount = remoteCountCache.effectiveCount(for: item)
                    Text("\(displayCount) 首歌曲")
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

    private func triggerLoadForCurrentCategory(force: Bool) {
        switch category {
        case "哔哩哔哩":
            if isPlatformLoggedIn(.bilibili) && (force || !biliLoadedOnce) {
                Task { await loadBiliFolders(force: force) }
            }
        case "网易云":
            if isPlatformLoggedIn(.netease) && (force || !neteaseLoadedOnce) {
                Task { await loadNeteasePlaylists(force: force) }
            }
        case "QQ音乐":
            if isPlatformLoggedIn(.qq) && (force || !qqLoadedOnce) {
                Task { await loadQqPlaylists(force: force) }
            }
        case "酷狗":
            if isPlatformLoggedIn(.kugou) && (force || !kugouLoadedOnce) {
                Task { await loadKugouPlaylists(force: force) }
            }
        case "喜马拉雅":
            if isPlatformLoggedIn(.ximalaya) {
                Task { await loadXimalayaSubTabIfNeeded(force: force) }
            }
        default:
            break
        }
    }

    private func resetXimalayaRemoteState() {
        ximalayaLoadGeneration += 1
        ximalayaSubscriptions = []
        ximalayaSubsPage = 0
        ximalayaSubsHasMore = false
        ximalayaSubsLoading = false
        ximalayaSubsLoadedOnce = false
        ximalayaSubsError = nil

        ximalayaLikedTracks = []
        ximalayaLikedPage = 0
        ximalayaLikedHasMore = false
        ximalayaLikedLoading = false
        ximalayaLikedLoadedOnce = false
        ximalayaLikedError = nil

        ximalayaFollowingAnchors = []
        ximalayaFollowingPage = 0
        ximalayaFollowingHasMore = false
        ximalayaFollowingLoading = false
        ximalayaFollowingLoadedOnce = false
        ximalayaFollowingError = nil
    }

    private func loadXimalayaSubTabIfNeeded(force: Bool) async {
        guard isPlatformLoggedIn(.ximalaya) else { return }
        switch ximalayaSubTab {
        case "订阅":
            if force || !ximalayaSubsLoadedOnce {
                await loadXimalayaSubscriptions(reset: true)
            }
        case "收藏":
            if force || !ximalayaLikedLoadedOnce {
                await loadXimalayaLikedTracks(reset: true)
            }
        case "关注":
            if force || !ximalayaFollowingLoadedOnce {
                await loadXimalayaFollowing(reset: true)
            }
        default:
            break
        }
    }

    private func loadXimalayaSubscriptions(reset: Bool) async {
        if reset && ximalayaSubsLoading { return }
        if !reset && (!ximalayaSubsHasMore || ximalayaSubsLoading) { return }
        guard let cookie = credentials.loadCredentialIfEnabled(for: .ximalaya) else {
            resetXimalayaRemoteState()
            return
        }
        let gen = ximalayaLoadGeneration
        ximalayaSubsLoading = true
        if reset { ximalayaSubsError = nil }
        defer { if gen == ximalayaLoadGeneration { ximalayaSubsLoading = false } }

        let targetPage = reset ? 1 : ximalayaSubsPage + 1
        do {
            let page = try await XimalayaClient().subscriptions(page: targetPage, pageSize: 20, cookie: cookie)
            guard gen == ximalayaLoadGeneration else { return }
            if reset {
                ximalayaSubscriptions = page.albums
            } else {
                ximalayaSubscriptions = XimalayaDeduplicator.appendUniqueAlbums(
                    existing: ximalayaSubscriptions,
                    incoming: page.albums
                )
            }
            ximalayaSubsPage = page.page
            ximalayaSubsHasMore = page.hasMore
            ximalayaSubsLoadedOnce = true
            ximalayaSubsError = nil
        } catch {
            guard gen == ximalayaLoadGeneration else { return }
            ximalayaSubsError = error.localizedDescription
        }
    }

    private func loadXimalayaLikedTracks(reset: Bool) async {
        if reset && ximalayaLikedLoading { return }
        if !reset && (!ximalayaLikedHasMore || ximalayaLikedLoading) { return }
        guard let cookie = credentials.loadCredentialIfEnabled(for: .ximalaya) else {
            resetXimalayaRemoteState()
            return
        }
        let gen = ximalayaLoadGeneration
        ximalayaLikedLoading = true
        if reset { ximalayaLikedError = nil }
        defer { if gen == ximalayaLoadGeneration { ximalayaLikedLoading = false } }

        let targetPage = reset ? 1 : ximalayaLikedPage + 1
        do {
            let page = try await XimalayaClient().likedTracks(page: targetPage, pageSize: 20, cookie: cookie)
            guard gen == ximalayaLoadGeneration else { return }
            if reset {
                ximalayaLikedTracks = page.tracks
            } else {
                ximalayaLikedTracks = XimalayaDeduplicator.appendUniqueSongs(
                    existing: ximalayaLikedTracks,
                    incoming: page.tracks
                )
            }
            ximalayaLikedPage = page.page
            ximalayaLikedHasMore = page.hasMore
            ximalayaLikedLoadedOnce = true
            ximalayaLikedError = nil
        } catch {
            guard gen == ximalayaLoadGeneration else { return }
            ximalayaLikedError = error.localizedDescription
        }
    }

    private func loadXimalayaFollowing(reset: Bool) async {
        if reset && ximalayaFollowingLoading { return }
        if !reset && (!ximalayaFollowingHasMore || ximalayaFollowingLoading) { return }
        guard let cookie = credentials.loadCredentialIfEnabled(for: .ximalaya) else {
            resetXimalayaRemoteState()
            return
        }
        let gen = ximalayaLoadGeneration
        ximalayaFollowingLoading = true
        if reset { ximalayaFollowingError = nil }
        defer { if gen == ximalayaLoadGeneration { ximalayaFollowingLoading = false } }

        let targetPage = reset ? 1 : ximalayaFollowingPage + 1
        do {
            let storedUid = PlatformProfileStorage.userId(for: .ximalaya)
            var uid = storedUid
            if uid.isEmpty || PlatformProfileStorage.nickname(for: .ximalaya) == nil {
                if let profile = try? await XimalayaClient().getCurrentUser(cookie: cookie) {
                    guard gen == ximalayaLoadGeneration else { return }
                    PlatformProfileStorage.save(profile.asPlatformProfile, for: .ximalaya)
                    uid = profile.uid
                }
            }
            let page = try await XimalayaClient().followingAnchors(
                uid: uid.isEmpty ? nil : uid,
                page: targetPage,
                pageSize: 20,
                cookie: cookie
            )
            guard gen == ximalayaLoadGeneration else { return }
            if reset {
                ximalayaFollowingAnchors = page.anchors
            } else {
                ximalayaFollowingAnchors = XimalayaDeduplicator.appendUniqueAnchors(
                    existing: ximalayaFollowingAnchors,
                    incoming: page.anchors
                )
            }
            ximalayaFollowingPage = page.page
            ximalayaFollowingHasMore = page.hasMore
            ximalayaFollowingLoadedOnce = true
            ximalayaFollowingError = nil
        } catch {
            guard gen == ximalayaLoadGeneration else { return }
            ximalayaFollowingError = error.localizedDescription
        }
    }

    private func loadNeteasePlaylists(force: Bool) async {
        if !force && (neteaseLoading || neteaseLoadedOnce) { return }
        guard let cookie = credentials.loadCredentialIfEnabled(for: .netease) else {
            neteaseLoadGeneration += 1
            neteaseLoading = false
            neteasePlaylists = []
            neteaseError = nil
            neteaseLoadedOnce = false
            return
        }
        neteaseLoadGeneration += 1
        let gen = neteaseLoadGeneration
        neteaseLoading = true
        neteaseError = nil
        defer { if gen == neteaseLoadGeneration { neteaseLoading = false } }

        do {
            var uid = Int64(PlatformProfileStorage.userId(for: .netease)) ?? 0
            if uid <= 0 || PlatformProfileStorage.nickname(for: .netease) == nil {
                if let profile = try? await NeteaseAccountAPI.fetchProfile(cookieHeader: cookie) {
                    guard gen == neteaseLoadGeneration else { return }
                    PlatformProfileStorage.save(profile, for: .netease)
                    if let parsedUid = Int64(profile.userId), parsedUid > 0 {
                        uid = parsedUid
                    }
                } else if uid <= 0 {
                    let profile = try await NeteaseAccountAPI.fetchProfile(cookieHeader: cookie)
                    guard gen == neteaseLoadGeneration else { return }
                    PlatformProfileStorage.save(profile, for: .netease)
                    uid = Int64(profile.userId) ?? 0
                }
            }
            guard uid > 0 else {
                throw PlatformAccountError.notLoggedIn("网易云音乐")
            }
            let lists = try await NeteaseAccountAPI.fetchAllUserPlaylists(userId: uid, cookieHeader: cookie)
            guard gen == neteaseLoadGeneration else { return }
            neteasePlaylists = lists
            neteaseLoadedOnce = true
        } catch {
            guard gen == neteaseLoadGeneration else { return }
            neteaseError = "加载网易云歌单失败：\(error.localizedDescription)"
        }
    }

    private func loadQqPlaylists(force: Bool) async {
        if !force && (qqLoading || qqLoadedOnce) { return }
        guard let credential = credentials.loadCredentialIfEnabled(for: .qq) else {
            qqLoadGeneration += 1
            qqLoading = false
            qqPlaylists = []
            qqError = nil
            qqLoadedOnce = false
            return
        }
        qqLoadGeneration += 1
        let gen = qqLoadGeneration
        qqLoading = true
        qqError = nil
        defer { if gen == qqLoadGeneration { qqLoading = false } }

        do {
            if PlatformProfileStorage.nickname(for: .qq) == nil {
                if let profile = try? await QqMusicAccountAPI.fetchProfile(credential: credential) {
                    guard gen == qqLoadGeneration else { return }
                    PlatformProfileStorage.save(profile, for: .qq)
                }
            }
            let result = try await QqMusicAccountAPI.fetchAllPlaylistsWithWarning(credential: credential)
            guard gen == qqLoadGeneration else { return }
            qqPlaylists = result.playlists
            qqError = result.partialError
            qqLoadedOnce = true
        } catch {
            guard gen == qqLoadGeneration else { return }
            qqError = "加载 QQ音乐歌单失败：\(error.localizedDescription)"
        }
    }

    private func loadKugouPlaylists(force: Bool) async {
        if !force && (kugouLoading || kugouLoadedOnce) { return }
        guard let credential = credentials.loadCredentialIfEnabled(for: .kugou) else {
            kugouLoadGeneration += 1
            kugouLoading = false
            kugouPlaylists = []
            kugouError = nil
            kugouLoadedOnce = false
            return
        }
        kugouLoadGeneration += 1
        let gen = kugouLoadGeneration
        kugouLoading = true
        kugouError = nil
        defer { if gen == kugouLoadGeneration { kugouLoading = false } }

        do {
            if PlatformProfileStorage.nickname(for: .kugou) == nil {
                if let profile = try? await KugouAccountAPI.fetchProfile(credential: credential) {
                    guard gen == kugouLoadGeneration else { return }
                    PlatformProfileStorage.save(profile, for: .kugou)
                }
            }
            let lists = try await KugouAccountAPI.fetchAllPlaylists(credential: credential)
            guard gen == kugouLoadGeneration else { return }
            kugouPlaylists = lists
            kugouLoadedOnce = true
        } catch {
            guard gen == kugouLoadGeneration else { return }
            kugouError = "加载酷狗歌单失败：\(error.localizedDescription)"
        }
    }

    // MARK: - Helpers (No Chevrons)

    private func subTabBar(items: [String], selection: Binding<String>, label: String) -> some View {
        Picker(label, selection: selection) {
            ForEach(items, id: \.self) { item in
                Text(item).tag(item)
            }
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .padding(.horizontal, 16)
    }

    private func plainCard<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        VStack(spacing: 0) {
            content()
        }
        .echoCardSurface(cornerRadius: 14, coverActive: theme.coverPalette != nil)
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
            .echoCardSurface(cornerRadius: 14, coverActive: theme.coverPalette != nil)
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
                        .fill(theme.accentColor.opacity(0.16))
                    Image(systemName: "heart.fill")
                        .font(.body)
                        .foregroundStyle(theme.accentColor)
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
                    .foregroundStyle(tint == .primary ? theme.accentColor : tint)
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

    private func favoriteXimalayaAlbumRow(_ album: FavoriteXimalayaAlbum) -> some View {
        HStack(spacing: 10) {
            Button {
                route = .ximalayaAlbum(album.asAlbumSummary)
            } label: {
                HStack(spacing: 12) {
                    SongArtworkView(url: album.coverURL, size: 44, cornerRadius: 8)
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 6) {
                            Text(album.title)
                                .font(.body.weight(.medium))
                                .foregroundStyle(.primary)
                                .lineLimit(1)
                            Text("喜马拉雅")
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(theme.accentColor)
                                .padding(.horizontal, 5)
                                .padding(.vertical, 1)
                                .background(theme.accentColor.opacity(0.12), in: Capsule())
                                .fixedSize()
                        }
                        let meta: [String] = [
                            album.anchorName.isEmpty ? nil : album.anchorName,
                            album.trackCount > 0 ? "共 \(album.trackCount) 集" : nil
                        ].compactMap { $0 }
                        Text(meta.isEmpty ? "喜马拉雅专辑" : meta.joined(separator: " · "))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            Menu {
                Button {
                    route = .ximalayaAlbum(album.asAlbumSummary)
                } label: {
                    Label("打开专辑", systemImage: "headphones")
                }
                Button(role: .destructive) {
                    library.removeFavoriteXimalayaAlbum(album.albumId)
                } label: {
                    Label("取消收藏", systemImage: "bookmark.slash")
                }
            } label: {
                Image(systemName: "ellipsis")
                    .rotationEffect(.degrees(90))
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .frame(width: 30, height: 32)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel("更多操作")
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .contextMenu {
            Button {
                route = .ximalayaAlbum(album.asAlbumSummary)
            } label: {
                Label("打开专辑", systemImage: "headphones")
            }
            Button(role: .destructive) {
                library.removeFavoriteXimalayaAlbum(album.albumId)
            } label: {
                Label("取消收藏", systemImage: "bookmark.slash")
            }
        }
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
struct SongStrip: View {
    let songs: [Song]
    @EnvironmentObject private var library: LibraryStore
    @Environment(\.playSelection) private var playSelection
    @EnvironmentObject private var player: AudioPlayerManager

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            LazyHStack(spacing: 12) {
                ForEach(songs) { song in
                    Button { playSelection(player, song: song, in: songs) } label: {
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
            .padding(.horizontal, HomeSongCardLayout.horizontalMargin)
        }
    }
}

@MainActor
private struct LibrarySongs: View {
    let recent: Bool
    @State private var clearing = false
    @EnvironmentObject private var library: LibraryStore
    @Environment(\.playSelection) private var playSelection
    @EnvironmentObject private var player: AudioPlayerManager

    var body: some View {
        let songs: [Song] = recent ? library.recentlyPlayed : library.dislikes
        let title: String = recent ? "最近播放" : "不喜欢"
        List {
            if songs.isEmpty {
                ContentUnavailableView(
                    "暂无歌曲",
                    systemImage: recent ? "clock" : "hand.thumbsdown",
                    description: Text(recent ? "播放歌曲后将显示在这里" : "暂无相关曲目")
                )
            } else {
                if recent {
                    Section {
                        PlaylistPlaybackActionBar(songs: songs)
                            .listRowBackground(Color.clear)
                            .listRowInsets(EdgeInsets(top: 4, leading: 0, bottom: 4, trailing: 0))
                    }
                }
                Section {
                    ForEach(songRows(songs)) { entry in
                        let song = entry.item
                        SongRowView(song: song, isCurrent: player.currentSong?.id == song.id, actions: SongRowActions.playback(song, player: player, selection: playSelection)) {
                            playSelection(player, song: song, in: songs)
                        }
                        .echoRowBackground()
                        .swipeActions {
                            if !recent {
                                Button("移除", role: .destructive) { library.toggleDislike(song) }
                            }
                        }
                    }
                }
            }
        }
        .playingSongLocator(in: songs, currentID: player.currentSong?.id)
        .listStyle(.insetGrouped)
        .echoListBackground()
        .navigationTitle(title)
        .playlistActions(title) { songs }
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if recent && !songs.isEmpty {
                Button("清空") { clearing = true }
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

    @Environment(\.playSelection) private var playSelection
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
                    .buttonStyle(.echoBorderlessCapsule)
                }
                .padding(.vertical, 8)
            } else if songs.isEmpty {
                ContentUnavailableView(
                    "暂无内容",
                    systemImage: "play.tv",
                    description: Text("该列表中没有可播放的视频")
                )
            } else {
                Section {
                    PlaylistPlaybackActionBar(
                        songs: songs,
                        totalCount: totalCount,
                        isComplete: !hasMore,
                        isLoading: isLoadingMore
                    )
                    .listRowBackground(Color.clear)
                    .listRowInsets(EdgeInsets(top: 4, leading: 0, bottom: 4, trailing: 0))
                }

                Section {
                    ForEach(songRows(songs)) { entry in
                        let song = entry.item
                        SongRowView(song: song, isCurrent: player.currentSong?.id == song.id, actions: SongRowActions.playback(song, player: player, selection: playSelection)) {
                            playSelection(player, song: song, in: songs)
                        }
                        .echoRowBackground()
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
                        .echoRowBackground()
                    }
                }
            }
        }
        .playingSongLocator(in: songs, currentID: player.currentSong?.id)
        .listStyle(.insetGrouped)
        .echoListBackground()
        .navigationTitle(title)
        .playlistActions(title, source: mediaId.map { "bilibili:folder:\($0)" }, load: completeSongs)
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

    private func completeSongs() async throws -> [Song] {
        guard let cookie = PlatformCredentialStore.shared.loadCredentialIfEnabled(for: .bilibili) else {
            throw PlatformAccountError.notLoggedIn("哔哩哔哩")
        }
        guard let mediaId else { return try await BiliAccountAPI.fetchToViewSongs(cookie: cookie) }
        var result: [Song] = []
        var seen = Set<String>()
        var page = 1
        var loadedRawCount = 0
        while true {
            try Task.checkCancellation()
            let batch = try await BiliAccountAPI.fetchFavFolderSongsPage(
                mediaId: mediaId, page: page, pageSize: 20, cookie: cookie
            )
            // 失效视频会被解析层过滤，完整性按原始已拉条数判定，不能要求解析数与总数相等。
            loadedRawCount += batch.rawCount
            let added = PlatformPagination.appendUnique(into: &result, seenIds: &seen, incoming: batch.songs)
            if !batch.hasMore || loadedRawCount >= (totalCount ?? Int.max) {
                guard loadedRawCount >= (totalCount ?? 0) else { throw IncompletePlaylist() }
                return result
            }
            // 整页都是已见歌曲说明服务端重复分页；整页失效则继续翻页。
            guard added > 0 || batch.songs.isEmpty else { throw IncompletePlaylist() }
            page += 1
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
