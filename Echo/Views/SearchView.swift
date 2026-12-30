import SwiftUI

enum SearchCategory: String, CaseIterable, Identifiable {
    case song
    case playlist
    case album
    case video
    case creator

    var id: String { rawValue }

    func label(for platform: Platform) -> String {
        switch self {
        case .song: return platform == .ximalaya ? "声音" : "歌曲"
        case .playlist: return "歌单"
        case .album: return "专辑"
        case .video: return "视频"
        case .creator:
            switch platform {
            case .bilibili: return "UP主"
            case .ximalaya: return "主播"
            case .kugou, .kuwo, .netease, .migu, .qq: return "歌手"
            }
        }
    }

    var systemImage: String {
        switch self {
        case .song: return "music.note"
        case .playlist: return "music.note.list"
        case .album: return "square.stack"
        case .video: return "video"
        case .creator: return "person"
        }
    }

    static func supported(for platform: Platform) -> [SearchCategory] {
        switch platform {
        case .netease: return [.song, .playlist, .creator]
        case .bilibili: return [.video, .creator]
        case .ximalaya: return [.song, .album, .creator]
        case .kugou, .kuwo, .migu, .qq: return [.song]
        }
    }
}

private enum SearchLinkDestination: Hashable {
    case neteasePlaylist(id: String)
    case neteaseArtist(id: String)
    case biliUploader(mid: String)
}

@MainActor
struct SearchView: View {
    var isActive: Bool = true
    @Environment(\.compactSidebar) private var compactSidebar
    @EnvironmentObject private var library: LibraryStore
    @Environment(\.playSelection) private var playSelection
    @EnvironmentObject private var player: AudioPlayerManager
    @EnvironmentObject private var theme: ThemeManager
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    @AppStorage(EchoAppStorageKeys.recordSearchHistory) private var recordHistory = true

    @State private var keyword: String = ""
    @State private var selectedPlatform: Platform = Platform.searchOrder.first ?? .kugou
    @State private var selectedCategory: SearchCategory = .song
    @State private var results: [Song] = []
    @State private var playlistResults: [SearchPlaylistResult] = []
    @State private var albumResults: [XimalayaAlbumSummary] = []
    @State private var creatorResults: [SearchCreatorResult] = []
    @State private var ximalayaAnchorResults: [XimalayaAnchorSummary] = []
    @State private var ximalayaAnchorDerivedFallback = false
    @State private var submittedQuery = ""
    @State private var currentPage = 0
    @State private var isSearching: Bool = false
    @State private var hasMore: Bool = false
    @State private var errorMessage: String?
    @State private var searchTask: Task<Void, Never>?
    @State private var confirmingClearHistory = false
    @State private var linkDestination: SearchLinkDestination?
    @State private var linkNotice: String?
    @State private var ximalayaAlbumSeed: Song?

    private let searchClient = SearchClient()

    @FocusState private var focused: Bool

    private var supportedCategories: [SearchCategory] {
        SearchCategory.supported(for: selectedPlatform)
    }

    private var currentResultCount: Int {
        switch selectedCategory {
        case .song, .video: return results.count
        case .playlist: return playlistResults.count
        case .album: return albumResults.count
        case .creator: return selectedPlatform == .ximalaya ? ximalayaAnchorResults.count : creatorResults.count
        }
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                HStack(spacing: 10) {
                    Image(systemName: "magnifyingglass")
                        .foregroundStyle(.secondary)
                    TextField("搜索歌曲、歌手、歌单或粘贴链接", text: $keyword)
                        .focused($focused)
                        .submitLabel(.search)
                        .onSubmit { handleSubmit() }
                    if !keyword.isEmpty {
                        Button {
                            keyword = ""
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("清空")
                    }
                }
                .padding(.horizontal, 14)
                .frame(height: 44)
                .echoGlassCapsule()
                .padding(.horizontal)
                .padding(.top, 4)
                .padding(.bottom, 10)

                if let recognized = LinkRecognizer.recognize(keyword) {
                    Button {
                        handleRecognizedLink(recognized)
                    } label: {
                        HStack(spacing: 8) {
                            Image(systemName: "link")
                            Text(linkBannerTitle(for: recognized))
                                .lineLimit(1)
                            Spacer()
                            Text("打开")
                                .font(.caption.weight(.semibold))
                        }
                        .font(.subheadline)
                        .foregroundStyle(theme.accentColor)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 10)
                        .background(theme.accentColor.opacity(0.12), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                        .padding(.horizontal)
                        .padding(.bottom, 8)
                    }
                    .buttonStyle(.plain)
                }

                searchContent
            }
            .background {
                blankTapTarget
                SearchNavigationTap(dismissKeyboard: dismissKeyboard)
                    .allowsHitTesting(false)
            }
            .echoPageBackground()
            .echoTabNavigationBarBackground()
            .navigationTitle("搜索")
            .navigationBarTitleDisplayMode(compactSidebar ? .inline : .large)
            .navigationDestination(item: $linkDestination) { dest in
                switch dest {
                case .neteasePlaylist(let id):
                    RemotePlaylistSongsView(title: "网易云歌单", playlistId: id)
                case .neteaseArtist(let id):
                    ArtistDetailView(platform: .netease, artistId: id, name: "网易云歌手")
                case .biliUploader(let mid):
                    ArtistDetailView(platform: .bilibili, artistId: mid, name: "UP主 \(mid)")
                }
            }
            .alert("链接识别", isPresented: Binding(
                get: { linkNotice != nil },
                set: { if !$0 { linkNotice = nil } }
            )) {
                Button("好", role: .cancel) {}
            } message: {
                Text(linkNotice ?? "")
            }
            // 进入搜索页不自动弹出输入法，仅点击搜索框时聚焦（用户 2026-12-23 要求）
            .onChange(of: isActive) { _, active in
                if !active {
                    focused = false
                }
            }
            .onDisappear { focused = false }
            .onChange(of: selectedPlatform) { _, newPlatform in
                let supported = SearchCategory.supported(for: newPlatform)
                if !supported.contains(selectedCategory) {
                    selectedCategory = supported.first ?? .song
                }
                if !submittedQuery.isEmpty {
                    triggerSearch(reset: true)
                }
            }
            .onChange(of: keyword) { _, value in
                if value.trimmingCharacters(in: .whitespacesAndNewlines) != submittedQuery {
                    submittedQuery = ""
                    isSearching = false
                    searchTask?.cancel()
                    clearResults()
                    errorMessage = nil
                    hasMore = false
                }
            }
            .confirmationDialog("清空全部搜索历史？", isPresented: $confirmingClearHistory, titleVisibility: .visible) {
                Button("清空", role: .destructive) { library.clearSearchHistory() }
                Button("取消", role: .cancel) {}
            }
        }
    }

    private var dismissKeyboard: (() -> Void)? {
        guard isActive && focused else { return nil }
        return { focused = false }
    }

    // Only empty space receives the tap. Buttons, text input and row gestures
    // stay in front, with no simultaneous tap gesture on the scroll view.
    @ViewBuilder
    private var blankTapTarget: some View {
        if let dismissKeyboard {
            Color.clear
                .contentShape(Rectangle())
                .onTapGesture(perform: dismissKeyboard)
                .accessibilityHidden(true)
        }
    }

    private var searchContent: some View {
        GeometryReader { geometry in
            ScrollView {
                LazyVStack(spacing: 14) {
                    EchoChips(items: Platform.searchOrder.map(\.displayName), selection: Binding(
                        get: { selectedPlatform.displayName },
                        set: { label in
                            if let platform = Platform.searchOrder.first(where: { $0.displayName == label }) {
                                selectedPlatform = platform
                            }
                        }
                    ), platforms: true)

                    if recordHistory && !library.searchHistory.isEmpty && (focused || submittedQuery.isEmpty) {
                        historySection
                    }

                    if submittedQuery.isEmpty {
                        ContentUnavailableView(
                            "搜索音乐",
                            systemImage: "magnifyingglass",
                            description: Text(selectedPlatform == .bilibili
                                              ? "在哔哩哔哩搜索视频或 UP 主，或粘贴 BV 号/链接"
                                              : "在 \(selectedPlatform.displayName) 搜索，或粘贴网易云/B站/QQ 链接")
                        )
                        .padding(.top, 24)
                        .allowsHitTesting(false)
                    } else {
                        resultsView
                    }
                }
                .padding(.vertical, 4)
                .frame(maxWidth: .infinity, minHeight: geometry.size.height, alignment: .top)
                .background { blankTapTarget }
            }
            .playingSongLocator(
                in: !submittedQuery.isEmpty && (selectedCategory == .song || selectedCategory == .video) ? results : [],
                currentID: player.currentSong?.id
            )
            .scrollDismissesKeyboard(.immediately)
            .sheet(item: $ximalayaAlbumSeed) { seed in
                XimalayaAlbumView(seed: seed, isPresentedAsSheet: true)
            }
        }
    }

    private func searchRowActions(for song: Song) -> SongRowActions {
        var actions = SongRowActions.playback(song, player: player, selection: playSelection)
        if song.platform == .ximalaya {
            actions.onViewAlbum = { ximalayaAlbumSeed = song }
        }
        return actions
    }

    private func clearResults() {
        results = []
        playlistResults = []
        albumResults = []
        creatorResults = []
        ximalayaAnchorResults = []
        ximalayaAnchorDerivedFallback = false
    }

    private var resultsView: some View {
        LazyVStack(spacing: 0) {
            HStack(spacing: 8) {
                ForEach(supportedCategories) { cat in
                    let isSelected = cat == selectedCategory
                    Button {
                        if selectedCategory != cat {
                            selectedCategory = cat
                            triggerSearch(reset: true)
                        }
                    } label: {
                        let palette = theme.activePalette
                        Label(cat.label(for: selectedPlatform), systemImage: cat.systemImage)
                            .padding(.horizontal, 12)
                            .frame(height: 30)
                            .foregroundStyle(isSelected ? EchoSurfaceTokens.selectedForeground(palette: palette) : .secondary)
                            .background(
                                isSelected
                                    ? EchoSurfaceTokens.selectedBackground(palette: palette)
                                    : EchoSurfaceTokens.unselectedCapsule(coverActive: theme.coverPalette != nil, reduceTransparency: reduceTransparency),
                                in: Capsule()
                            )
                            .echoAccessibilityStroke(in: Capsule())
                    }
                    .buttonStyle(.plain)
                }
                Spacer()
            }
            .font(.subheadline)
            .padding(.vertical, 6)

            switch selectedCategory {
            case .song, .video:
                if !results.isEmpty {
                    VStack(spacing: 0) {
                        ForEach(songRows(results)) { entry in
                            let index = entry.id.index
                            let song = entry.item
                            SongRowView(song: song, isCurrent: player.currentSong?.id == song.id, actions: searchRowActions(for: song)) {
                                playSelection(player, song: song, in: results)
                            }
                            .padding(.horizontal, 14)
                            .padding(.vertical, 10)
                            .id(entry.id)
                            if index + 1 < results.count {
                                Divider().padding(.leading, 74)
                            }
                        }
                    }
                    .echoCardSurface(cornerRadius: 14, coverActive: theme.coverPalette != nil)
                }

            case .playlist:
                if !playlistResults.isEmpty {
                    VStack(spacing: 0) {
                        ForEach(Array(playlistResults.enumerated()), id: \.element.id) { index, list in
                            NavigationLink {
                                RemotePlaylistSongsView(title: list.name, playlistId: list.id)
                            } label: {
                                HStack(spacing: 12) {
                                    SongArtworkView(url: list.coverURL, size: 48, cornerRadius: 8)
                                    VStack(alignment: .leading, spacing: 3) {
                                        Text(list.name)
                                            .font(.body.weight(.medium))
                                            .foregroundStyle(.primary)
                                            .lineLimit(1)
                                        Text([list.creatorName.isEmpty ? nil : list.creatorName, list.trackCount > 0 ? "\(list.trackCount) 首" : nil].compactMap { $0 }.joined(separator: " · "))
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                            .lineLimit(1)
                                    }
                                    Spacer()
                                    Image(systemName: "chevron.right")
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(.tertiary)
                                }
                                .padding(.horizontal, 14)
                                .padding(.vertical, 10)
                            }
                            .buttonStyle(.plain)
                            if index + 1 < playlistResults.count {
                                Divider().padding(.leading, 74)
                            }
                        }
                    }
                    .echoCardSurface(cornerRadius: 14, coverActive: theme.coverPalette != nil)
                }

            case .album:
                if !albumResults.isEmpty {
                    VStack(spacing: 0) {
                        ForEach(Array(albumResults.enumerated()), id: \.element.id) { index, album in
                            NavigationLink {
                                XimalayaAlbumView(albumId: album.id, initialAlbum: album)
                            } label: {
                                HStack(spacing: 12) {
                                    XimalayaAlbumListRow(album: album)
                                    Image(systemName: "chevron.right")
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(.tertiary)
                                }
                                .padding(.horizontal, 14)
                                .padding(.vertical, 10)
                            }
                            .buttonStyle(.plain)
                            if index + 1 < albumResults.count {
                                Divider().padding(.leading, 80)
                            }
                        }
                    }
                    .echoCardSurface(cornerRadius: 14, coverActive: theme.coverPalette != nil)
                }

            case .creator:
                if selectedPlatform == .ximalaya {
                    if !ximalayaAnchorResults.isEmpty {
                        VStack(alignment: .leading, spacing: 8) {
                            if ximalayaAnchorDerivedFallback {
                                Text("当前主播列表由匹配专辑整理，点击可查看主播公开专辑")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .padding(.horizontal, 4)
                            }
                            VStack(spacing: 0) {
                                ForEach(Array(ximalayaAnchorResults.enumerated()), id: \.element.id) { index, anchor in
                                    NavigationLink {
                                        XimalayaAnchorView(anchor: anchor)
                                    } label: {
                                        HStack(spacing: 12) {
                                            ArtistAvatarView(name: anchor.nickname, size: 46, avatarURL: anchor.avatarURL)
                                            VStack(alignment: .leading, spacing: 3) {
                                                Text(anchor.nickname)
                                                    .font(.body.weight(.medium))
                                                    .foregroundStyle(.primary)
                                                    .lineLimit(1)
                                                Text(ximalayaAnchorSubtitle(anchor))
                                                    .font(.caption)
                                                    .foregroundStyle(.secondary)
                                                    .lineLimit(1)
                                            }
                                            Spacer()
                                            Image(systemName: "chevron.right")
                                                .font(.caption.weight(.semibold))
                                                .foregroundStyle(.tertiary)
                                        }
                                        .padding(.horizontal, 14)
                                        .padding(.vertical, 10)
                                    }
                                    .buttonStyle(.plain)
                                    if index + 1 < ximalayaAnchorResults.count {
                                        Divider().padding(.leading, 72)
                                    }
                                }
                            }
                            .echoCardSurface(cornerRadius: 14, coverActive: theme.coverPalette != nil)
                        }
                    }
                } else if !creatorResults.isEmpty {
                    VStack(spacing: 0) {
                        ForEach(Array(creatorResults.enumerated()), id: \.element.id) { index, creator in
                            NavigationLink {
                                ArtistDetailView(
                                    platform: creator.platform,
                                    artistId: creator.id,
                                    name: creator.name,
                                    avatarURL: creator.avatarURL
                                )
                            } label: {
                                HStack(spacing: 12) {
                                    ArtistAvatarView(name: creator.name, size: 46, avatarURL: creator.avatarURL)
                                    VStack(alignment: .leading, spacing: 3) {
                                        Text(creator.name)
                                            .font(.body.weight(.medium))
                                            .foregroundStyle(.primary)
                                            .lineLimit(1)
                                        Text(creator.subtitle)
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                            .lineLimit(1)
                                    }
                                    Spacer()
                                    Image(systemName: "chevron.right")
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(.tertiary)
                                }
                                .padding(.horizontal, 14)
                                .padding(.vertical, 10)
                            }
                            .buttonStyle(.plain)
                            if index + 1 < creatorResults.count {
                                Divider().padding(.leading, 72)
                            }
                        }
                    }
                    .echoCardSurface(cornerRadius: 14, coverActive: theme.coverPalette != nil)
                }
            }

            if isSearching {
                ProgressView().padding()
            } else if let errorMessage {
                VStack(spacing: 8) {
                    Text(errorMessage.isEmpty ? "处理搜索结果时出错" : errorMessage)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                    Button("重试") { triggerSearch(reset: currentResultCount == 0) }
                        .buttonStyle(.echoBorderlessCapsule)
                }
                .padding()
            } else if currentResultCount == 0 {
                ContentUnavailableView.search(text: submittedQuery)
                    .padding(.top, 20)
                    .allowsHitTesting(false)
            } else if hasMore {
                Button("加载更多") { triggerSearch(reset: false) }
                    .buttonStyle(.echoBorderlessCapsule)
                    .padding()
            }
        }
        .padding(.horizontal)
    }

    private var historySection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("搜索历史")
                    .font(.headline)
                    .allowsHitTesting(false)
                Spacer()
                Button("清空") {
                    confirmingClearHistory = true
                }
                .font(.subheadline)
                .foregroundStyle(.secondary)
            }
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(library.searchHistory, id: \.self) { item in
                        HStack(spacing: 6) {
                            Button(item) {
                                keyword = item
                                handleSubmit()
                            }
                            .lineLimit(1)
                            Button {
                                library.removeSearchQuery(item)
                            } label: {
                                Image(systemName: "xmark")
                                    .font(.caption2.weight(.semibold))
                                    .foregroundStyle(.secondary)
                            }
                            .accessibilityLabel("删除「\(item)」")
                        }
                        .font(.subheadline)
                        .padding(.horizontal, 12)
                        .frame(height: 32)
                        .background(
                            EchoSurfaceTokens.unselectedCapsule(coverActive: theme.coverPalette != nil, reduceTransparency: reduceTransparency),
                            in: Capsule()
                        )
                        .echoAccessibilityStroke(in: Capsule())
                    }
                }
                .buttonStyle(.plain)
                .background(alignment: .leading) {
                    blankTapTarget.containerRelativeFrame(.horizontal)
                }
            }
        }
        .padding(.horizontal)
    }

    // MARK: - Link Recognition (012)

    private func linkBannerTitle(for link: RecognizedLink) -> String {
        switch link {
        case .neteaseSong(let id): return "识别到网易云歌曲 (ID: \(id))"
        case .neteasePlaylist(let id): return "识别到网易云歌单 (ID: \(id))"
        case .neteaseArtist(let id): return "识别到网易云歌手 (ID: \(id))"
        case .bilibiliVideo(let bvid, _): return "识别到 B站视频 (\(bvid))"
        case .bilibiliUploader(let mid): return "识别到 B站 UP主 (UID: \(mid))"
        case .qqSong(let mid): return "识别到 QQ 音乐歌曲 (\(mid))"
        case .kugouShare: return "识别到酷狗分享链接（将按关键词搜索）"
        }
    }

    private func handleSubmit() {
        let trimmed = keyword.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        if let recognized = LinkRecognizer.recognize(trimmed) {
            handleRecognizedLink(recognized)
        } else {
            triggerSearch(reset: true)
        }
    }

    private func handleRecognizedLink(_ link: RecognizedLink) {
        focused = false
        switch link {
        case .neteasePlaylist(let id):
            linkDestination = .neteasePlaylist(id: id)
        case .neteaseArtist(let id):
            linkDestination = .neteaseArtist(id: id)
        case .bilibiliUploader(let mid):
            linkDestination = .biliUploader(mid: mid)
        case .neteaseSong(let id):
            Task { @MainActor in
                isSearching = true
                defer { isSearching = false }
                if let song = try? await searchClient.fetchNeteaseSongById(id) {
                    playSelection(player, song: song)
                } else {
                    linkNotice = "未能解析该网易云歌曲 (ID: \(id))，请检查链接是否有效。"
                }
            }
        case .bilibiliVideo(let bvid, let page):
            Task { @MainActor in
                isSearching = true
                defer { isSearching = false }
                if let song = try? await searchClient.fetchBiliVideoByBvid(bvid, page: page) {
                    playSelection(player, song: song)
                } else {
                    linkNotice = "未能解析该 B站视频 (\(bvid))，请检查 BV 号是否有效。"
                }
            }
        case .qqSong(let mid):
            Task { @MainActor in
                isSearching = true
                defer { isSearching = false }
                if let songs = try? await searchClient.search(platform: .qq, keyword: mid, page: 1, pageSize: 5),
                   let first = songs.first {
                    playSelection(player, song: first, in: songs)
                } else {
                    triggerSearch(reset: true)
                }
            }
        case .kugouShare:
            triggerSearch(reset: true)
        }
    }

    // MARK: - Search Execution

    private func triggerSearch(reset: Bool) {
        let trimmed = keyword.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        focused = false

        let supported = SearchCategory.supported(for: selectedPlatform)
        if !supported.contains(selectedCategory) {
            selectedCategory = supported.first ?? .song
        }

        searchTask?.cancel()
        if reset {
            submittedQuery = trimmed
            currentPage = 0
            clearResults()
            errorMessage = nil
            if recordHistory {
                library.addSearchQuery(trimmed)
            }
        }

        let pageToLoad = currentPage + 1
        let platform = selectedPlatform
        let category = selectedCategory
        isSearching = true

        searchTask = Task { @MainActor in
            do {
                switch category {
                case .song, .video:
                    if platform == .ximalaya {
                        let cookie = PlatformCredentialStore.shared.loadCredentialIfEnabled(for: .ximalaya)
                        let page = try await XimalayaClient().searchTracksPage(
                            keyword: trimmed,
                            page: pageToLoad,
                            pageSize: 20,
                            cookie: cookie
                        )
                        if Task.isCancelled { return }
                        let beforeCount = results.count
                        results = XimalayaDeduplicator.appendUniqueSongs(existing: results, incoming: page.tracks)
                        currentPage = pageToLoad
                        hasMore = page.hasMore && results.count > beforeCount
                    } else {
                        let fetched = try await searchClient.search(platform: platform, keyword: trimmed, page: pageToLoad)
                        if Task.isCancelled { return }
                        var ids = Set(results.map(\.id))
                        let additions = fetched.filter { ids.insert($0.id).inserted }
                        results.append(contentsOf: additions)
                        currentPage = pageToLoad
                        hasMore = !additions.isEmpty
                    }

                case .playlist:
                    let fetched = try await searchClient.searchNeteasePlaylists(keyword: trimmed, page: pageToLoad)
                    if Task.isCancelled { return }
                    var ids = Set(playlistResults.map(\.id))
                    let additions = fetched.filter { ids.insert($0.id).inserted }
                    playlistResults.append(contentsOf: additions)
                    currentPage = pageToLoad
                    hasMore = !additions.isEmpty

                case .album:
                    let cookie = PlatformCredentialStore.shared.loadCredentialIfEnabled(for: .ximalaya)
                    let page = try await XimalayaClient().searchAlbumsPage(
                        keyword: trimmed,
                        page: pageToLoad,
                        pageSize: 20,
                        cookie: cookie
                    )
                    if Task.isCancelled { return }
                    let beforeCount = albumResults.count
                    albumResults = XimalayaDeduplicator.appendUniqueAlbums(existing: albumResults, incoming: page.albums)
                    currentPage = pageToLoad
                    hasMore = page.hasMore && albumResults.count > beforeCount

                case .creator:
                    if platform == .ximalaya {
                        let cookie = PlatformCredentialStore.shared.loadCredentialIfEnabled(for: .ximalaya)
                        let page = try await XimalayaClient().searchAnchorsPage(
                            keyword: trimmed,
                            page: pageToLoad,
                            pageSize: 20,
                            cookie: cookie
                        )
                        if Task.isCancelled { return }
                        let beforeCount = ximalayaAnchorResults.count
                        ximalayaAnchorResults = XimalayaDeduplicator.appendUniqueAnchors(
                            existing: ximalayaAnchorResults,
                            incoming: page.anchors
                        )
                        ximalayaAnchorDerivedFallback = page.isDerivedFallback
                        currentPage = pageToLoad
                        hasMore = page.hasMore && ximalayaAnchorResults.count > beforeCount
                    } else {
                        let fetched: [SearchCreatorResult]
                        if platform == .bilibili {
                            fetched = try await searchClient.searchBiliUsers(keyword: trimmed, page: pageToLoad)
                        } else {
                            fetched = try await searchClient.searchNeteaseArtists(keyword: trimmed, page: pageToLoad)
                        }
                        if Task.isCancelled { return }
                        var ids = Set(creatorResults.map(\.id))
                        let additions = fetched.filter { ids.insert($0.id).inserted }
                        creatorResults.append(contentsOf: additions)
                        currentPage = pageToLoad
                        hasMore = !additions.isEmpty
                    }
                }
                errorMessage = nil
            } catch {
                if Task.isCancelled { return }
                errorMessage = formattedSearchError(error)
            }
            isSearching = false
        }
    }

    private func ximalayaAnchorSubtitle(_ anchor: XimalayaAnchorSummary) -> String {
        var parts: [String] = []
        if let followers = anchor.followerCount, followers > 0 {
            parts.append("\(followers) 粉丝")
        }
        if let albums = anchor.albumCount, albums > 0 {
            parts.append("\(albums) 张专辑")
        }
        if !parts.isEmpty {
            return parts.joined(separator: " · ")
        }
        if !anchor.description.isEmpty {
            return anchor.description
        }
        return "喜马拉雅主播"
    }

    private func formattedSearchError(_ error: Error) -> String {
        if let xmError = error as? XimalayaError {
            return xmError.localizedDescription
        }
        if error is URLError {
            return "网络连接失败，请检查网络后重试"
        }
        return "搜索失败：\(error.localizedDescription)"
    }
}
