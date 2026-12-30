import SwiftUI

@MainActor
struct DiscoverView: View {
    @Environment(\.compactSidebar) private var compactSidebar
    @EnvironmentObject private var library: LibraryStore
    @Environment(\.playSelection) private var playSelection
    @EnvironmentObject private var player: AudioPlayerManager
    @EnvironmentObject private var theme: ThemeManager
    @ObservedObject private var credentials = PlatformCredentialStore.shared
    @AppStorage(EchoAppStorageKeys.homeSections) private var sectionsJSON = ""
    @State private var rank = "热门榜"
    @State private var refresh = 0
    @State private var tone = ["", "～", "！"].randomElement() ?? ""
    @State private var showLoginAlert = false
    @State private var navigateToAccounts = false
    @State private var navigateToDaily = false
    @State private var navigateToRadar = false
    @State private var navigateToNewSongs = false
    @State private var navigateToToplist = false
    @State private var isLoadingFM = false
    @State private var fmError: String?

    private var visibleSections: [HomeSectionConfig] {
        HomeSectionConfig.decode(from: sectionsJSON).filter(\.isVisible)
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 20) {
                    greetingHeader
                    quickEntriesRow
                    if visibleSections.isEmpty {
                        ContentUnavailableView(
                            "首页模块已全部隐藏",
                            systemImage: "square.grid.2x2",
                            description: Text("可在「设置 → 首页与启动 → 首页分组」中重新开启。")
                        )
                        .padding(.top, 24)
                    } else {
                        ForEach(visibleSections) { section in
                            sectionView(for: section.id)
                        }
                    }
                }
                .padding(.vertical, 12)
                .id(refresh)
            }
            .echoPageBackground()
            .echoTabNavigationBarBackground()
            .refreshable {
                refresh += 1
            }
            .navigationTitle("首页")
            .navigationBarTitleDisplayMode(compactSidebar ? .inline : .large)
            .navigationDestination(isPresented: $navigateToAccounts) {
                PlatformAccountsView()
            }
            .navigationDestination(isPresented: $navigateToDaily) {
                NeteaseDailyRecommendView()
            }
            .navigationDestination(isPresented: $navigateToRadar) {
                RemotePlaylistSongsView(title: "私人雷达", playlistId: "3136952023")
            }
            .navigationDestination(isPresented: $navigateToNewSongs) {
                RemotePlaylistSongsView(title: "推荐新歌", playlistId: "new")
            }
            .navigationDestination(isPresented: $navigateToToplist) {
                NeteaseToplistView()
            }
            .alert("登录网易云后可用", isPresented: $showLoginAlert) {
                Button("前往登录") { navigateToAccounts = true }
                Button("取消", role: .cancel) {}
            } message: {
                Text("每日推荐与私人 FM 需要登录网易云音乐账号。")
            }
            .alert("私人 FM 启动失败", isPresented: Binding(
                get: { fmError != nil },
                set: { if !$0 { fmError = nil } }
            )) {
                Button("好", role: .cancel) {}
            } message: {
                Text(fmError ?? "")
            }
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        refresh += 1
                    } label: {
                        Image(systemName: "arrow.clockwise")
                    }
                    .accessibilityLabel("刷新")
                }
            }
        }
    }

    private var greetingHeader: some View {
        TimelineView(.everyMinute) { context in
            VStack(alignment: .leading, spacing: 4) {
                Text(greetingTitle(context.date))
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(.primary)
                Text(dateSubtitle(context.date))
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, HomeSongCardLayout.horizontalMargin)
        }
    }

    private var quickEntriesRow: some View {
        let neteaseMeta = credentials.meta(for: .netease)
        let hasNeteaseLogin = neteaseMeta.enabled && neteaseMeta.length > 0
        return ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 10) {
                quickCard(title: "每日推荐", subtitle: hasNeteaseLogin ? "今日专属" : "需登录", icon: "calendar", color: .orange) {
                    if hasNeteaseLogin {
                        navigateToDaily = true
                    } else {
                        showLoginAlert = true
                    }
                }
                quickCard(
                    title: "私人FM",
                    subtitle: isLoadingFM ? "加载中…" : (player.isPrivateFMActive ? "播放中" : (hasNeteaseLogin ? "连续播放" : "需登录")),
                    icon: "radio",
                    color: .pink
                ) {
                    if hasNeteaseLogin {
                        Task { await startPrivateFM() }
                    } else {
                        showLoginAlert = true
                    }
                }
                quickCard(title: "雷达歌单", subtitle: "私人雷达", icon: "dot.radiowaves.left.and.right", color: .blue) {
                    navigateToRadar = true
                }
                quickCard(title: "新歌", subtitle: "推荐新歌", icon: "sparkles", color: .green) {
                    navigateToNewSongs = true
                }
                quickCard(title: "榜单", subtitle: "热门排行", icon: "chart.bar.fill", color: .purple) {
                    navigateToToplist = true
                }
            }
            .padding(.horizontal, HomeSongCardLayout.horizontalMargin)
        }
    }

    private func quickCard(title: String, subtitle: String, icon: String, color: Color, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 6) {
                Image(systemName: icon)
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(color)
                Text(title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.primary)
                Text(subtitle)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            .frame(width: 92, alignment: .leading)
            .padding(12)
            .echoCardSurface(cornerRadius: 14, coverActive: theme.coverPalette != nil)
        }
        .buttonStyle(.plain)
    }

    private func startPrivateFM() async {
        guard !isLoadingFM else { return }
        guard let cookie = credentials.loadCredentialIfEnabled(for: .netease) else {
            showLoginAlert = true
            return
        }
        isLoadingFM = true
        defer { isLoadingFM = false }
        do {
            let songs = try await SearchClient().fetchNeteasePrivateFM(cookie: cookie)
            guard !songs.isEmpty else {
                fmError = "未获取到私人 FM 歌曲，请确认网易云登录状态有效。"
                return
            }
            player.startPrivateFM(initialSongs: songs) {
                (try? await SearchClient().fetchNeteasePrivateFM(cookie: cookie)) ?? []
            }
            playSelection.expand()
        } catch {
            fmError = "拉取私人 FM 失败：\(error.localizedDescription)"
        }
    }

    @ViewBuilder
    private func sectionView(for id: String) -> some View {
        switch id {
        case "continuePlaying":
            if !library.recentlyPlayed.isEmpty {
                VStack(alignment: .leading, spacing: 10) {
                    Label("继续播放", systemImage: "play.circle.fill")
                        .font(.headline)
                        .padding(.horizontal, HomeSongCardLayout.horizontalMargin)
                    SongStrip(songs: library.recentlyPlayed)
                }
            }
        case "dailyRecommend":
            if credentials.loadCredentialIfEnabled(for: .netease) != nil {
                NeteaseAuthHomeSection(title: "每日推荐", systemImage: "sparkles", isPersonalFm: false)
            }
        case "personalFm":
            if credentials.loadCredentialIfEnabled(for: .netease) != nil {
                NeteaseAuthHomeSection(title: "私人 FM", systemImage: "radio", isPersonalFm: true)
            }
        case "privateRadar":
            HomeSongs(title: "私人雷达", id: "3136952023")
        case "radarPlaylists":
            HomePlaylists(title: "雷达歌单", path: nil)
        case "soaring":
            HomeSongs(title: "热力飙升", id: "19723756")
        case "newSongs":
            HomeSongs(title: "推荐新歌", id: "new")
        case "hotChart":
            HomeSongs(title: "热歌榜", id: "3778678")
        case "newChart":
            HomeSongs(title: "新歌榜", id: "3779629")
        case "recommendedPlaylists":
            HomePlaylists(title: "为你推荐", path: "personalized/playlist?limit=12")
        case "highQualityPlaylists":
            HomePlaylists(title: "精品歌单", path: "playlist/highquality/list?limit=12")
        case "hotPlaylists":
            HomePlaylists(title: "热门歌单", path: "playlist/list?order=hot&limit=12")
        case "acgPlaylists":
            HomePlaylists(title: "ACG 歌单", path: "playlist/list?cat=ACG&limit=12")
        case "biliRank":
            VStack(alignment: .leading, spacing: 10) {
                EchoChips(items: ["热门榜", "原创榜"], selection: $rank)
                HomeSongs(title: "Bilibili 音乐榜", id: rank).id(rank)
            }
        case "biliHot":
            HomeSongs(title: "Bilibili 音乐热门", id: "bili")
        default:
            EmptyView()
        }
    }

    private func greetingTitle(_ date: Date) -> String {
        switch Calendar.current.component(.hour, from: date) {
        case 5...10: return "早上好" + tone
        case 11...12: return "午安" + tone
        case 13...17: return "下午好" + tone
        case 18...22: return "晚上好" + tone
        case 23: return "夜深了"
        default: return "夜深了，记得早点休息"
        }
    }

    private func dateSubtitle(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.dateFormat = "M 月 d 日 EEEE"
        return formatter.string(from: date)
    }
}

@MainActor
private struct HomePlaylists: View {
    let title: String
    let path: String?
    @State private var lists: [HomePlaylist]?
    @State private var retry = 0

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label(title, systemImage: "music.note.list")
                .font(.headline)
                .padding(.horizontal, HomeSongCardLayout.horizontalMargin)
            if let lists {
                if lists.isEmpty {
                    Button("重试") { retry += 1 }
                        .buttonStyle(.echoBorderlessCapsule)
                        .padding(.horizontal, HomeSongCardLayout.horizontalMargin)
                }
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(alignment: .top, spacing: 12) {
                        ForEach(lists) { list in
                            NavigationLink {
                                HomeSongs(title: list.name, id: list.id, expanded: true)
                            } label: {
                                VStack(alignment: .leading, spacing: 6) {
                                    SongArtworkView(url: list.cover, size: 128, cornerRadius: 12)
                                    Text(list.name)
                                        .font(.subheadline)
                                        .foregroundStyle(.primary)
                                        .lineLimit(2)
                                }
                                .frame(width: 128, alignment: .leading)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.horizontal, HomeSongCardLayout.horizontalMargin)
                }
            } else {
                ProgressView()
                    .padding(.horizontal, HomeSongCardLayout.horizontalMargin)
            }
        }
        .task(id: retry) {
            if let lists, !lists.isEmpty { return }
            lists = nil
            let value = try? await HomeFeed.playlists(path)
            if !Task.isCancelled { lists = value ?? [] }
        }
    }
}

@MainActor
private struct HomeSongs: View {
    let title: String
    let id: String
    var expanded = false
    @Environment(\.playSelection) private var playSelection
    @EnvironmentObject private var player: AudioPlayerManager
    @EnvironmentObject private var theme: ThemeManager
    @State private var songs: [Song]?
    @State private var retry = 0
    @State private var savingMirror = false
    @State private var mirrorMessage = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if !expanded {
                NavigationLink {
                    allSongs
                } label: {
                    HStack {
                        Label(title, systemImage: "music.note")
                            .font(.headline)
                            .foregroundStyle(.primary)
                        Spacer()
                        Image(systemName: "chevron.right")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.tertiary)
                    }
                }
                .buttonStyle(.plain)
                .disabled(songs?.isEmpty != false)
                .padding(.horizontal, HomeSongCardLayout.horizontalMargin)
            }
            if let songs {
                if songs.isEmpty {
                    Button("重试") { retry += 1 }
                        .buttonStyle(.echoBorderlessCapsule)
                        .padding(.horizontal, HomeSongCardLayout.horizontalMargin)
                } else if expanded {
                    allSongs
                } else {
                    HomeSongCardStrip(
                        songs: songs,
                        currentSongId: player.currentSong?.id,
                        coverActive: theme.coverPalette != nil,
                        actionsForSong: { song in
                            SongRowActions.playback(song, player: player, selection: playSelection)
                        },
                        onSelectSong: { song in
                            playSelection(player, song: song, in: songs)
                        }
                    )
                }
            } else {
                ProgressView("正在加载…")
                    .font(.caption)
                    .padding(.horizontal, HomeSongCardLayout.horizontalMargin)
            }
        }
        .navigationTitle(expanded ? title : "")
        .navigationBarTitleDisplayMode(.inline)
        .task(id: retry) {
            if let songs, !songs.isEmpty { return }
            songs = nil
            let value = try? await HomeFeed.songs(id)
            if !Task.isCancelled { songs = value ?? [] }
        }
    }

    private var allSongs: some View {
        let items = songs ?? []
        return List {
            if !items.isEmpty {
                Section {
                    PlaylistPlaybackActionBar(songs: items)
                        .listRowBackground(Color.clear)
                        .listRowInsets(EdgeInsets(top: 4, leading: 0, bottom: 4, trailing: 0))
                }
            }
            Section {
                ForEach(songRows(items)) { entry in
                    let song = entry.item
                    row(song)
                }
            }
        }
        .playingSongLocator(in: items, currentID: player.currentSong?.id)
        .listStyle(.insetGrouped)
        .echoListBackground()
        .navigationTitle(title)
        .playlistActions(title, source: collectionID, load: completeSongs)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button { savingMirror = true } label: {
                    Label("保存为本地镜像", systemImage: "square.stack.3d.down.right")
                }
                .disabled(savingMirror || songs?.isEmpty != false)
            }
        }
        .task(id: savingMirror) {
            if savingMirror { await saveMirror() }
        }
        .alert(mirrorMessage, isPresented: Binding(
            get: { !mirrorMessage.isEmpty }, set: { if !$0 { mirrorMessage = "" } }
        )) {
            Button("好", role: .cancel) {}
        }
    }

    private var collectionID: String {
        let platform = songs?.first?.platform ?? .netease
        return "\(platform.rawValue):\(id)"
    }

    private func completeSongs() async throws -> [Song] {
        try await HomeFeed.completeSongs(id, preview: songs ?? [])
    }

    private func saveMirror() async {
        defer { savingMirror = false }
        do {
            let tracks = try await completeSongs()
            try Task.checkCancellation()
            guard let first = tracks.first else { throw IncompletePlaylist() }
            RemotePlaylistMirrorStore.shared.saveMirror(
                sourceId: id, name: title, platform: first.platform, coverURL: first.coverURL, songs: tracks
            )
            mirrorMessage = "「\(title)」已保存为本地镜像，可在「我的 → 远程歌单镜像」中查看。"
        } catch {
            if !Task.isCancelled { mirrorMessage = error.localizedDescription }
        }
    }

    private func row(_ song: Song) -> some View {
        SongRowView(song: song, isCurrent: player.currentSong?.id == song.id, actions: SongRowActions.playback(song, player: player, selection: playSelection)) {
            playSelection(player, song: song, in: songs)
        }
        .echoRowBackground()
    }
}

/// 007 每日推荐详情页（需网易云登录 Cookie）
@MainActor
private struct NeteaseDailyRecommendView: View {
    @Environment(\.playSelection) private var playSelection
    @EnvironmentObject private var player: AudioPlayerManager
    @ObservedObject private var credentials = PlatformCredentialStore.shared
    @State private var songs: [Song]?
    @State private var errorMessage: String?
    @State private var retry = 0

    var body: some View {
        List {
            if let songs {
                if songs.isEmpty {
                    ContentUnavailableView("暂无每日推荐", systemImage: "calendar", description: Text("请确认网易云登录状态有效"))
                } else {
                    Section {
                        PlaylistPlaybackActionBar(songs: songs)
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
                    }
                }
            } else if let errorMessage {
                VStack(alignment: .leading, spacing: 8) {
                    Text(errorMessage)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    Button("重试") { retry += 1 }
                        .buttonStyle(.echoBorderlessCapsule)
                }
            } else {
                HStack(spacing: 10) {
                    ProgressView()
                    Text("正在加载每日推荐…")
                        .foregroundStyle(.secondary)
                }
            }
        }
        .playingSongLocator(in: songs ?? [], currentID: player.currentSong?.id)
        .listStyle(.insetGrouped)
        .echoListBackground()
        .navigationTitle("每日推荐")
        .playlistActions("每日推荐", visible: songs != nil) { songs ?? [] }
        .navigationBarTitleDisplayMode(.inline)
        .task(id: retry) {
            songs = nil
            errorMessage = nil
            guard let cookie = credentials.loadCredentialIfEnabled(for: .netease) else {
                errorMessage = "未检测到网易云登录凭据，请先登录网易云音乐。"
                return
            }
            do {
                let fetched = try await SearchClient().fetchNeteaseDailyRecommend(cookie: cookie)
                if !Task.isCancelled { songs = fetched }
            } catch {
                if !Task.isCancelled { errorMessage = "加载每日推荐失败：\(error.localizedDescription)" }
            }
        }
    }
}

/// 007 网易云榜单页（匿名可访问 /api/toplist）
@MainActor
private struct NeteaseToplistView: View {
    @State private var lists: [HomePlaylist]?
    @State private var errorMessage: String?
    @State private var retry = 0

    var body: some View {
        List {
            if let lists {
                if lists.isEmpty {
                    ContentUnavailableView("暂无榜单", systemImage: "chart.bar", description: Text("未能获取到榜单列表"))
                } else {
                    ForEach(lists) { item in
                        NavigationLink {
                            RemotePlaylistSongsView(title: item.name, playlistId: item.id)
                        } label: {
                            HStack(spacing: 12) {
                                SongArtworkView(url: item.cover, size: 48, cornerRadius: 8)
                                Text(item.name)
                                    .font(.body.weight(.medium))
                                    .lineLimit(1)
                            }
                            .padding(.vertical, 2)
                        }
                        .echoRowBackground()
                    }
                }
            } else if let errorMessage {
                VStack(alignment: .leading, spacing: 8) {
                    Text(errorMessage)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    Button("重试") { retry += 1 }
                        .buttonStyle(.echoBorderlessCapsule)
                }
            } else {
                HStack(spacing: 10) {
                    ProgressView()
                    Text("正在加载榜单…")
                        .foregroundStyle(.secondary)
                }
            }
        }
        .listStyle(.insetGrouped)
        .echoListBackground()
        .navigationTitle("排行榜")
        .navigationBarTitleDisplayMode(.inline)
        .task(id: retry) {
            lists = nil
            errorMessage = nil
            do {
                let fetched = try await SearchClient().fetchNeteaseToplists()
                if !Task.isCancelled { lists = fetched }
            } catch {
                if !Task.isCancelled { errorMessage = "加载榜单失败：\(error.localizedDescription)" }
            }
        }
    }
}

@MainActor
private struct NeteaseAuthHomeSection: View {
    let title: String
    let systemImage: String
    let isPersonalFm: Bool

    @Environment(\.playSelection) private var playSelection
    @EnvironmentObject private var player: AudioPlayerManager
    @EnvironmentObject private var theme: ThemeManager
    @ObservedObject private var credentials = PlatformCredentialStore.shared
    @State private var songs: [Song] = []
    @State private var isLoading = true
    @State private var errorMessage: String?
    @State private var retryToken = 0
    @State private var loadedCredentialStamp: TimeInterval?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label(title, systemImage: systemImage)
                    .font(.headline)
                Spacer()
                if isPersonalFm && !songs.isEmpty {
                    Button(isLoading ? "加载中…" : "换一批") {
                        retryToken += 1
                    }
                    .font(.caption.weight(.medium))
                    .disabled(isLoading)
                }
            }
            .padding(.horizontal, HomeSongCardLayout.horizontalMargin)

            if isLoading && songs.isEmpty {
                ProgressView("正在加载…")
                    .font(.caption)
                    .padding(.horizontal, HomeSongCardLayout.horizontalMargin)
            } else if let errorMessage, songs.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Text(errorMessage)
                        .font(.caption)
                        .foregroundStyle(.red)
                    Button("重试") {
                        retryToken += 1
                    }
                    .buttonStyle(.echoBorderlessCapsule)
                }
                .padding(.horizontal, HomeSongCardLayout.horizontalMargin)
            } else if songs.isEmpty {
                HStack(spacing: 10) {
                    Text("暂无推荐歌曲")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Button("重试") {
                        retryToken += 1
                    }
                    .font(.caption.weight(.medium))
                }
                .padding(.horizontal, HomeSongCardLayout.horizontalMargin)
            } else {
                if let errorMessage {
                    HStack(spacing: 8) {
                        Text(errorMessage)
                            .font(.caption)
                            .foregroundStyle(.red)
                            .lineLimit(2)
                        Spacer(minLength: 0)
                        Button("重试") {
                            retryToken += 1
                        }
                        .font(.caption.weight(.semibold))
                    }
                    .padding(.horizontal, HomeSongCardLayout.horizontalMargin)
                }
                HomeSongCardStrip(
                    songs: songs,
                    currentSongId: player.currentSong?.id,
                    coverActive: theme.coverPalette != nil,
                    actionsForSong: { song in
                        SongRowActions.playback(song, player: player, selection: playSelection)
                    },
                    onSelectSong: { song in
                        playSelection(player, song: song, in: songs)
                    }
                )
            }
        }
        .task(id: "\(retryToken)-\(credentials.meta(for: .netease).savedAt?.timeIntervalSince1970 ?? 0)") {
            await load()
        }
    }

    private func load() async {
        isLoading = true
        defer { isLoading = false }
        guard let cookie = credentials.loadCredentialIfEnabled(for: .netease) else {
            songs = []
            return
        }
        let stamp = credentials.meta(for: .netease).savedAt?.timeIntervalSince1970
        if loadedCredentialStamp != stamp {
            loadedCredentialStamp = stamp
            songs = []
        }
        errorMessage = nil
        do {
            let fetched = isPersonalFm
                ? try await NeteaseAccountAPI.fetchPersonalFmSongs(cookieHeader: cookie)
                : try await NeteaseAccountAPI.fetchDailyRecommendedSongs(cookieHeader: cookie)
            if !Task.isCancelled {
                songs = fetched
            }
        } catch {
            if !Task.isCancelled {
                errorMessage = error.localizedDescription
            }
        }
    }
}
