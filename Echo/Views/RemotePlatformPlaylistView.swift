import SwiftUI

/// 三平台远端歌单详情页（逐页加载、数量对齐、失败可续拉不丢已加载）
@MainActor
struct RemotePlatformPlaylistView: View {
    let playlist: RemotePlaylistSummary

    @Environment(\.playSelection) private var playSelection
    @EnvironmentObject private var player: AudioPlayerManager
    @ObservedObject private var credentials = PlatformCredentialStore.shared

    @State private var songs: [Song] = []
    @State private var seenIds = Set<String>()
    @State private var isLoading = false
    @State private var errorMessage: String?
    @State private var expectedTotal: Int?
    @State private var isComplete = false
    @State private var loadGeneration = 0
    @State private var loadTask: Task<Void, Never>?

    // Pagination cursors
    @State private var neteaseTrackIds: [Int64] = []
    @State private var nextOffset = 0
    @State private var nextPage = 1
    @State private var kugouUseCloud = true

    private var collectionID: String {
        let id = playlist.playlistId.isEmpty ? playlist.secondaryId ?? "" : playlist.playlistId
        return "\(playlist.platform.rawValue):\(id)"
    }

    private func completeSongs() async throws -> [Song] {
        // 复用详情页的分页任务和断点重试，刷新或离开页面后不提交旧结果。
        if !isLoading && (!isComplete || errorMessage != nil) {
            startLoad(reset: songs.isEmpty || isComplete)
        }
        let task = loadTask
        await task?.value
        try Task.checkCancellation()
        guard task == loadTask, isComplete, errorMessage == nil else { throw IncompletePlaylist() }
        return songs
    }

    private var credentialPlatform: CredentialPlatform {
        switch playlist.platform {
        case .netease: return .netease
        case .qq: return .qq
        case .kugou: return .kugou
        default: return .netease
        }
    }

    var body: some View {
        List {
            if !songs.isEmpty {
                Section {
                    Button {
                        if let first = songs.first {
                            playSelection(player, song: first, in: songs)
                        }
                    } label: {
                        HStack {
                            Label("播放全部", systemImage: "play.fill")
                                .font(.subheadline.weight(.semibold))
                            Spacer()
                            Text(progressText)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            }

            if isLoading && songs.isEmpty {
                Section {
                    HStack(spacing: 10) {
                        ProgressView()
                        Text("正在加载歌单歌曲…")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                }
            } else if let errorMessage, songs.isEmpty {
                Section {
                    VStack(alignment: .leading, spacing: 10) {
                        Text(errorMessage)
                            .font(.subheadline)
                            .foregroundStyle(.red)
                        Button("重试") {
                            startLoad(reset: true)
                        }
                        .buttonStyle(.borderedProminent)
                    }
                    .padding(.vertical, 4)
                }
            } else if songs.isEmpty && isComplete {
                Section {
                    Text("歌单暂无歌曲")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
            } else {
                Section {
                    ForEach(songs) { song in
                        SongRowView(song: song, isCurrent: player.currentSong?.id == song.id, actions: SongRowActions.playback(song, player: player, selection: playSelection)) {
                            playSelection(player, song: song, in: songs)
                        }
                    }
                } header: {
                    Text(progressText)
                }

                if isLoading {
                    Section {
                        HStack(spacing: 10) {
                            ProgressView()
                            Text("正在继续加载（\(progressText)）…")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                } else if let errorMessage {
                    Section {
                        VStack(alignment: .leading, spacing: 8) {
                            Text(errorMessage)
                                .font(.caption)
                                .foregroundStyle(.red)
                            Button("继续重试加载") {
                                startLoad(reset: false)
                            }
                            .font(.subheadline.weight(.medium))
                        }
                        .padding(.vertical, 4)
                    }
                }
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle(playlist.name)
        .playlistActions(playlist.name, source: collectionID, load: completeSongs)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    startLoad(reset: true)
                } label: {
                    Image(systemName: "arrow.clockwise")
                }
                .disabled(isLoading)
            }
        }
        .task {
            if !isComplete && !isLoading && errorMessage == nil {
                startLoad(reset: songs.isEmpty)
            }
        }
        .onDisappear {
            loadGeneration += 1
            loadTask?.cancel()
            loadTask = nil
            isLoading = false
        }
    }

    private func startLoad(reset: Bool) {
        loadTask?.cancel()
        loadTask = Task {
            await loadAll(reset: reset)
        }
    }

    private var progressText: String {
        let effectiveTotal = max(expectedTotal ?? 0, songs.count)
        if effectiveTotal > 0 {
            return isComplete ? "共 \(songs.count) 首歌曲" : "已加载 \(songs.count)/\(effectiveTotal) 首"
        }
        return "已加载 \(songs.count) 首"
    }

    private func recordObservedCount() {
        let effective: Int
        if isComplete {
            effective = songs.count
        } else {
            effective = max(expectedTotal ?? 0, songs.count)
        }
        if effective > 0 {
            RemotePlaylistCountCache.shared.record(playlistId: playlist.id, count: effective)
        } else if isComplete {
            // If completed with 0 songs, do not record stale positive counts
        }
    }

    private func loadAll(reset: Bool) async {
        guard let credential = credentials.loadCredentialIfEnabled(for: credentialPlatform) else {
            errorMessage = "\(credentialPlatform.displayName)未登录或凭据已停用，请重新登录"
            return
        }

        loadGeneration += 1
        let gen = loadGeneration
        isLoading = true
        errorMessage = nil

        if reset {
            songs = []
            seenIds = []
            neteaseTrackIds = []
            nextOffset = 0
            nextPage = 1
            kugouUseCloud = !playlist.playlistId.isEmpty
            expectedTotal = playlist.songCount > 0 ? playlist.songCount : nil
            isComplete = false
        }

        defer {
            if gen == loadGeneration {
                isLoading = false
                recordObservedCount()
            }
        }

        switch playlist.platform {
        case .netease:
            await loadNeteasePages(credential: credential, generation: gen)
        case .qq:
            await loadQqPages(credential: credential, generation: gen)
        case .kugou:
            await loadKugouPages(credential: credential, generation: gen)
        default:
            errorMessage = "暂不支持该平台歌单详情"
        }
    }

    private func loadNeteasePages(credential: String, generation: Int) async {
        do {
            if !neteaseTrackIds.isEmpty && nextOffset >= neteaseTrackIds.count
                && songs.count < (expectedTotal ?? 0) {
                // trackIds 已拉完但歌曲未对齐（截断/失效曲目）：重试时重新拉取完整列表
                neteaseTrackIds = []
                nextOffset = 0
                songs = []
                seenIds = []
            }
            if neteaseTrackIds.isEmpty {
                guard let pid = Int64(playlist.playlistId), pid > 0 else {
                    throw PlatformAccountError.invalidJSON("网易云音乐")
                }
                let (ids, total) = try await NeteaseAccountAPI.fetchPlaylistTrackIds(
                    playlistId: pid,
                    cookieHeader: credential
                )
                guard generation == loadGeneration else { return }
                neteaseTrackIds = ids
                expectedTotal = total > 0 ? total : ids.count
                if ids.isEmpty {
                    if let expected = expectedTotal, expected > 0 {
                        errorMessage = PlatformAccountError.incompletePagination(
                            loaded: 0,
                            total: expected,
                            reason: "服务端未返回歌单曲目列表"
                        ).localizedDescription
                    } else {
                        isComplete = true
                    }
                    return
                }
            }

            let pageSize = 200
            while generation == loadGeneration && !Task.isCancelled {
                let sliceCount = min(pageSize, max(0, neteaseTrackIds.count - nextOffset))
                let page = try await NeteaseAccountAPI.fetchSongsPage(
                    trackIds: neteaseTrackIds,
                    offset: nextOffset,
                    pageSize: pageSize,
                    cookieHeader: credential
                )
                guard generation == loadGeneration else { return }
                _ = PlatformPagination.appendUnique(into: &songs, seenIds: &seenIds, incoming: page.songs)
                if page.rawCount > 0 {
                    nextOffset += sliceCount
                }

                let decision = PlatformPagination.evaluateNeteaseBatch(
                    collectedCount: nextOffset,
                    rawSongsCount: page.rawCount,
                    expectedTotal: expectedTotal ?? 0,
                    hasMoreBatches: page.hasMore ?? false,
                    maxItems: Int.max
                )
                switch decision {
                case .continueNext:
                    continue
                case .complete:
                    isComplete = true
                    return
                case .incomplete(let loaded, let total):
                    errorMessage = PlatformAccountError.incompletePagination(
                        loaded: loaded,
                        total: total,
                        reason: page.rawCount == 0 ? "服务端返回空歌曲分页" : "服务端返回的曲目数少于歌单总数"
                    ).localizedDescription
                    return
                }
            }
        } catch {
            guard generation == loadGeneration else { return }
            errorMessage = error.localizedDescription
        }
    }

    private func loadQqPages(credential: String, generation: Int) async {
        let pageSize = 200
        do {
            while generation == loadGeneration && !Task.isCancelled {
                let page = try await QqMusicAccountAPI.fetchPlaylistSongsPage(
                    playlist: playlist,
                    offset: nextOffset,
                    pageSize: pageSize,
                    credential: credential
                )
                guard generation == loadGeneration else { return }
                if let total = page.totalCount, total > 0 {
                    expectedTotal = total
                }
                // 下架/无效条目会被解析层过滤，不应中断整单加载；完整性按原始条数判定。
                let added = PlatformPagination.appendUnique(into: &songs, seenIds: &seenIds, incoming: page.songs)
                if !page.songs.isEmpty && added == 0 {
                    if let total = expectedTotal, songs.count < total {
                        errorMessage = PlatformAccountError.incompletePagination(
                            loaded: songs.count,
                            total: total,
                            reason: "QQ音乐返回重复分页"
                        ).localizedDescription
                    } else {
                        errorMessage = "服务端返回重复分页，请重试"
                    }
                    return
                }
                nextOffset += page.rawCount

                let decision = PlatformPagination.evaluate(
                    collectedCount: nextOffset,
                    rawPageCount: page.rawCount,
                    totalCount: expectedTotal,
                    hasMore: page.hasMore,
                    pageSize: pageSize,
                    maxItems: Int.max
                )
                switch decision {
                case .continueNext:
                    continue
                case .complete:
                    isComplete = true
                    return
                case .incomplete(let loaded, let total):
                    errorMessage = PlatformAccountError.incompletePagination(
                        loaded: loaded,
                        total: total,
                        reason: "QQ音乐分页提前结束"
                    ).localizedDescription
                    return
                }
            }
        } catch {
            guard generation == loadGeneration else { return }
            errorMessage = error.localizedDescription
        }
    }

    private func loadKugouPages(credential: String, generation: Int) async {
        let pageSize = 100
        do {
            while generation == loadGeneration && !Task.isCancelled {
                let page: RemoteSongsPage
                do {
                    page = try await KugouAccountAPI.fetchPlaylistSongsPage(
                        playlist: playlist,
                        page: nextPage,
                        offset: nextOffset,
                        pageSize: pageSize,
                        useCloudEndpoint: kugouUseCloud,
                        credential: credential
                    )
                } catch {
                    guard generation == loadGeneration && !Task.isCancelled else { return }
                    if error is CancellationError { return }
                    // Fallback from cloudlist v4 to pubsongs v2 from page 1 if secondaryId exists
                    if kugouUseCloud && !(playlist.secondaryId ?? "").isEmpty {
                        songs = []
                        seenIds = []
                        nextOffset = 0
                        nextPage = 1
                        kugouUseCloud = false
                        continue
                    }
                    throw error
                }
                guard generation == loadGeneration else { return }
                if kugouUseCloud && page.rawCount == 0 && songs.isEmpty && !(playlist.secondaryId ?? "").isEmpty {
                    nextOffset = 0
                    nextPage = 1
                    kugouUseCloud = false
                    continue
                }
                if let total = page.totalCount, total > 0 {
                    expectedTotal = total
                }
                // 下架/无效条目会被解析层过滤，不应中断整单加载；完整性按原始条数判定。
                let added = PlatformPagination.appendUnique(into: &songs, seenIds: &seenIds, incoming: page.songs)
                if !page.songs.isEmpty && added == 0 {
                    if let total = expectedTotal, songs.count < total {
                        errorMessage = PlatformAccountError.incompletePagination(
                            loaded: songs.count,
                            total: total,
                            reason: "酷狗返回重复分页"
                        ).localizedDescription
                    } else {
                        errorMessage = "服务端返回重复分页，请重试"
                    }
                    return
                }
                nextOffset += page.rawCount
                nextPage += 1

                let decision = PlatformPagination.evaluate(
                    collectedCount: nextOffset,
                    rawPageCount: page.rawCount,
                    totalCount: expectedTotal,
                    hasMore: page.hasMore,
                    pageSize: pageSize,
                    maxItems: Int.max
                )
                switch decision {
                case .continueNext:
                    continue
                case .complete:
                    isComplete = true
                    return
                case .incomplete(let loaded, let total):
                    errorMessage = PlatformAccountError.incompletePagination(
                        loaded: loaded,
                        total: total,
                        reason: "酷狗分页提前返回空页"
                    ).localizedDescription
                    return
                }
            }
        } catch {
            guard generation == loadGeneration else { return }
            errorMessage = error.localizedDescription
        }
    }
}
