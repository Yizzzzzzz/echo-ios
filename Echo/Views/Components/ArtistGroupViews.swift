import Combine
import SwiftUI

// MARK: - Followed Artists Local Store (016)

struct FollowedArtist: Identifiable, Codable, Hashable, Sendable {
    var id: String { "\(platform.rawValue):\(artistId ?? name)" }
    let platform: Platform
    let artistId: String?
    let name: String
    let avatarURL: URL?
    let followedAt: Date
}

@MainActor
final class FollowedArtistStore: ObservableObject {
    static let shared = FollowedArtistStore()

    @Published private(set) var artists: [FollowedArtist] = []
    private let storageKey = "echo.followed.artists.v1"

    private init() {
        if let data = UserDefaults.standard.data(forKey: storageKey),
           let decoded = try? JSONDecoder().decode([FollowedArtist].self, from: data) {
            artists = decoded
        }
    }

    func isFollowed(platform: Platform, artistId: String?, name: String) -> Bool {
        let key = "\(platform.rawValue):\(artistId ?? name)"
        return artists.contains { $0.id == key }
    }

    func toggle(platform: Platform, artistId: String?, name: String, avatarURL: URL?) {
        let key = "\(platform.rawValue):\(artistId ?? name)"
        if let idx = artists.firstIndex(where: { $0.id == key }) {
            artists.remove(at: idx)
        } else {
            artists.insert(
                FollowedArtist(platform: platform, artistId: artistId, name: name, avatarURL: avatarURL, followedAt: Date()),
                at: 0
            )
        }
        persist()
    }

    private func persist() {
        if let data = try? JSONEncoder().encode(artists) {
            UserDefaults.standard.set(data, forKey: storageKey)
        }
    }
}

// MARK: - Local Artist Grouping

struct ArtistGroup: Identifiable, Hashable {
    var id: String { name }
    let name: String
    let songs: [Song]
    let coverURL: URL?

    static func group(_ songs: [Song], display: (Song) -> Song) -> [ArtistGroup] {
        var buckets: [String: [Song]] = [:]
        // 喜马拉雅声音属于主播而非音乐歌手，绝不泄漏进「本地/收藏歌手」。
        for song in songs where song.platform != .ximalaya {
            let raw = display(song).artist.trimmingCharacters(in: .whitespacesAndNewlines)
            let key = raw.isEmpty ? "未知歌手" : raw
            buckets[key, default: []].append(song)
        }
        return buckets.map { name, list in
            ArtistGroup(name: name, songs: list, coverURL: list.compactMap(\.coverURL).first)
        }
        .sorted { lhs, rhs in
            if lhs.songs.count != rhs.songs.count {
                return lhs.songs.count > rhs.songs.count
            }
            return lhs.name.localizedCompare(rhs.name) == .orderedAscending
        }
    }
}

@MainActor
struct ArtistAvatarView: View {
    let name: String
    let size: CGFloat
    var avatarURL: URL? = nil
    @EnvironmentObject private var theme: ThemeManager

    private var initial: String {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let first = trimmed.first else { return "?" }
        return String(first).uppercased()
    }

    var body: some View {
        if let avatarURL {
            CachedImage(url: avatarURL) { image in
                image.resizable().scaledToFill()
            } placeholder: {
                fallbackCircle
            }
            .frame(width: size, height: size)
            .clipShape(Circle())
        } else {
            fallbackCircle
        }
    }

    private var fallbackCircle: some View {
        ZStack {
            Circle()
                .fill(theme.accentColor.opacity(0.16))
            Text(initial)
                .font(.system(size: size * 0.42, weight: .semibold, design: .rounded))
                .foregroundStyle(theme.accentColor)
        }
        .frame(width: size, height: size)
    }
}

@MainActor
struct ArtistListView: View {
    let title: String
    let songs: [Song]
    @EnvironmentObject private var library: LibraryStore
    @ObservedObject private var followedStore = FollowedArtistStore.shared
    @State private var query = ""

    private var groups: [ArtistGroup] {
        let all = ArtistGroup.group(songs, display: library.displaySong)
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return all }
        return all.filter { $0.name.localizedCaseInsensitiveContains(q) }
    }

    private var filteredFollowed: [FollowedArtist] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return followedStore.artists }
        return followedStore.artists.filter { $0.name.localizedCaseInsensitiveContains(q) }
    }

    var body: some View {
        List {
            if !filteredFollowed.isEmpty {
                Section("已关注歌手 / UP主") {
                    ForEach(filteredFollowed) { artist in
                        NavigationLink {
                            ArtistDetailView(
                                platform: artist.platform,
                                artistId: artist.artistId,
                                name: artist.name,
                                avatarURL: artist.avatarURL
                            )
                        } label: {
                            HStack(spacing: 12) {
                                ArtistAvatarView(name: artist.name, size: 42, avatarURL: artist.avatarURL)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(artist.name)
                                        .font(.body.weight(.medium))
                                        .lineLimit(1)
                                    Text(artist.platform.displayName)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                            }
                            .padding(.vertical, 2)
                        }
                    }
                }
            }

            if groups.isEmpty && filteredFollowed.isEmpty {
                ContentUnavailableView(
                    query.isEmpty ? "暂无歌手" : "未找到匹配歌手",
                    systemImage: "music.mic",
                    description: Text(query.isEmpty ? "添加歌曲或关注歌手后将在此显示" : "尝试其他关键词")
                )
            } else if !groups.isEmpty {
                Section(filteredFollowed.isEmpty ? "" : "曲库聚合歌手") {
                    ForEach(groups) { group in
                        NavigationLink {
                            ArtistDetailView(group: group)
                        } label: {
                            HStack(spacing: 12) {
                                ArtistAvatarView(name: group.name, size: 42)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(group.name)
                                        .font(.body.weight(.medium))
                                        .lineLimit(1)
                                    Text("\(group.songs.count) 首歌曲")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                            }
                            .padding(.vertical, 2)
                        }
                    }
                }
            }
        }
        .listStyle(.insetGrouped)
        .searchable(text: $query, prompt: "搜索歌手")
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
    }
}

// MARK: - 016 Artist / UP Detail View

@MainActor
struct ArtistDetailView: View {
    let platform: Platform
    let artistId: String?
    let name: String
    let avatarURL: URL?
    let localSongs: [Song]

    @Environment(\.playSelection) private var playSelection
    @EnvironmentObject private var player: AudioPlayerManager
    @EnvironmentObject private var theme: ThemeManager
    @ObservedObject private var followedStore = FollowedArtistStore.shared

    @State private var detail: ArtistProfileDetail?
    @State private var isLoading = false
    @State private var errorMessage: String?
    @State private var reloadToken = 0

    init(group: ArtistGroup) {
        self.platform = group.songs.first?.platform ?? .netease
        self.artistId = group.songs.first?.artistId
        self.name = group.name
        self.avatarURL = group.coverURL
        self.localSongs = group.songs
    }

    init(platform: Platform, artistId: String?, name: String, avatarURL: URL? = nil, initialSongs: [Song] = []) {
        self.platform = platform
        self.artistId = artistId
        self.name = name
        self.avatarURL = avatarURL
        self.localSongs = initialSongs
    }

    private var effectiveName: String {
        if let fetched = detail?.name, !fetched.isEmpty { return fetched }
        return name.isEmpty ? "未知歌手" : name
    }

    private var effectiveAvatar: URL? {
        detail?.avatarURL ?? avatarURL
    }

    private var effectiveArtistId: String? {
        detail?.id ?? artistId
    }

    private var artistSource: String? {
        guard let detail, !detail.hotSongs.isEmpty else { return nil }
        return "artist:\(platform.rawValue):\(detail.id)"
    }

    private func artistSongs() async throws -> [Song] {
        guard errorMessage == nil else { throw IncompletePlaylist() }
        if let detail, !detail.hotSongs.isEmpty, platform == .bilibili {
            return try await SearchClient().allUploaderSongs(mid: detail.id, name: effectiveName)
        }
        return displaySongs
    }

    private var displaySongs: [Song] {
        if let hot = detail?.hotSongs, !hot.isEmpty {
            return hot
        }
        return localSongs
    }

    private var isFollowed: Bool {
        followedStore.isFollowed(platform: platform, artistId: effectiveArtistId, name: effectiveName)
    }

    var body: some View {
        List {
            Section {
                VStack(alignment: .leading, spacing: 12) {
                    HStack(spacing: 14) {
                        ArtistAvatarView(name: effectiveName, size: 60, avatarURL: effectiveAvatar)
                        VStack(alignment: .leading, spacing: 4) {
                            Text(effectiveName)
                                .font(.headline)
                            Text(platform == .bilibili ? "哔哩哔哩 UP主" : "\(platform.displayName) 歌手")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button {
                            followedStore.toggle(
                                platform: platform,
                                artistId: effectiveArtistId,
                                name: effectiveName,
                                avatarURL: effectiveAvatar
                            )
                        } label: {
                            Text(isFollowed ? "已关注" : "关注")
                                .font(.subheadline.weight(.semibold))
                                .lineLimit(1)
                                .foregroundStyle(isFollowed ? Color.primary : theme.onAccentColor)
                                .padding(.horizontal, 14)
                                .padding(.vertical, 7)
                                .background(
                                    isFollowed ? EchoSurfaceTokens.level2 : theme.accentColor,
                                    in: Capsule(style: .continuous)
                                )
                                .contentShape(Capsule(style: .continuous))
                        }
                        .buttonStyle(.plain)
                    }

                    if let desc = detail?.briefDesc, !desc.isEmpty {
                        Text(desc)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(4)
                    }

                    if !displaySongs.isEmpty {
                        PlaylistPlaybackActionBar(songs: displaySongs)
                    }
                }
                .padding(.vertical, 4)
            }

            if isLoading {
                Section {
                    HStack(spacing: 10) {
                        ProgressView()
                        Text("正在加载\(platform == .bilibili ? "投稿列表" : "热门歌曲")…")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                }
            } else if let errorMessage {
                Section {
                    VStack(alignment: .leading, spacing: 8) {
                        Text(errorMessage)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                        if platform == .netease || platform == .bilibili {
                            Button("重试") { reloadToken += 1 }
                                .buttonStyle(.echoBorderlessCapsule)
                        }
                    }
                }
            }

            if !displaySongs.isEmpty {
                Section(platform == .bilibili ? "投稿列表" : (detail != nil ? "热门歌曲" : "曲库歌曲")) {
                    ForEach(songRows(displaySongs)) { entry in
                        let song = entry.item
                        SongRowView(song: song, isCurrent: player.currentSong?.id == song.id, actions: SongRowActions.playback(song, player: player, selection: playSelection)) {
                            playSelection(player, song: song, in: displaySongs)
                        }
                    }
                }
            } else if !isLoading && errorMessage == nil {
                Section {
                    Text(platform == .bilibili ? "暂未获取到该 UP 主的投稿" : "暂未获取到该歌手的歌曲")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
            }

            if let albums = detail?.albums, !albums.isEmpty {
                Section("专辑") {
                    ForEach(albums) { album in
                        HStack(spacing: 12) {
                            SongArtworkView(url: album.coverURL, size: 46, cornerRadius: 8)
                            VStack(alignment: .leading, spacing: 3) {
                                Text(album.name)
                                    .font(.body.weight(.medium))
                                    .lineLimit(1)
                                Text([album.publishYear, album.trackCount > 0 ? "\(album.trackCount) 首" : nil].compactMap { $0 }.joined(separator: " · "))
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .padding(.vertical, 2)
                    }
                }
            } else if let note = detail?.albumsNote {
                Section("专辑") {
                    Text(note)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .playingSongLocator(in: displaySongs, currentID: player.currentSong?.id)
        .listStyle(.insetGrouped)
        .navigationTitle(effectiveName)
        .playlistActions(effectiveName, source: artistSource, visible: !isLoading, load: artistSongs)
        .navigationBarTitleDisplayMode(.inline)
        .task(id: reloadToken) {
            await loadRemoteDetail()
        }
    }

    private func loadRemoteDetail() async {
        guard platform == .netease || platform == .bilibili else {
            if localSongs.isEmpty {
                errorMessage = "\(platform.displayName)暂不支持在线歌手详情"
            }
            return
        }

        isLoading = true
        errorMessage = nil
        let client = SearchClient()

        do {
            if platform == .netease {
                var targetId = artistId
                if targetId == nil || targetId?.isEmpty == true {
                    let matches = try? await client.searchNeteaseArtists(keyword: name, page: 1, pageSize: 1)
                    targetId = matches?.first?.id
                }
                guard let resolvedId = targetId, !resolvedId.isEmpty else {
                    isLoading = false
                    if localSongs.isEmpty {
                        errorMessage = "未找到该网易云歌手 ID，无法拉取在线数据"
                    }
                    return
                }
                let fetched = try await client.fetchNeteaseArtistDetail(id: resolvedId)
                if !Task.isCancelled {
                    detail = fetched
                }
            } else if platform == .bilibili {
                var targetMid = artistId
                if targetMid == nil || targetMid?.isEmpty == true {
                    let matches = try? await client.searchBiliUsers(keyword: name, page: 1)
                    targetMid = matches?.first?.id
                }
                guard let resolvedMid = targetMid, !resolvedMid.isEmpty else {
                    isLoading = false
                    if localSongs.isEmpty {
                        errorMessage = "未找到该 B站 UP主 UID，无法拉取投稿列表"
                    }
                    return
                }
                let fetched = try await client.fetchBiliUploaderDetail(mid: resolvedMid)
                if !Task.isCancelled {
                    detail = fetched
                }
            }
        } catch {
            if !Task.isCancelled {
                errorMessage = "加载在线详情失败：\(error.localizedDescription)"
            }
        }
        isLoading = false
    }
}

// MARK: - Reusable Remote Playlist Detail View

@MainActor
struct RemotePlaylistSongsView: View {
    let title: String
    let playlistId: String
    @Environment(\.playSelection) private var playSelection
    @EnvironmentObject private var player: AudioPlayerManager
    @State private var songs: [Song]?
    @State private var errorMessage: String?
    @State private var retry = 0

    var body: some View {
        List {
            if let songs {
                if songs.isEmpty {
                    ContentUnavailableView("暂无歌曲", systemImage: "music.note.list", description: Text("未能从该歌单获取到歌曲"))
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
                    Text("正在加载歌单…")
                        .foregroundStyle(.secondary)
                }
            }
        }
        .playingSongLocator(in: songs ?? [], currentID: player.currentSong?.id)
        .listStyle(.insetGrouped)
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
        .playlistActions(title, source: "netease:\(playlistId)", visible: songs != nil) {
            try await HomeFeed.completeSongs(playlistId, preview: songs ?? [])
        }
        .task(id: retry) {
            songs = nil
            errorMessage = nil
            do {
                let fetched = try await HomeFeed.songs(playlistId)
                if !Task.isCancelled { songs = fetched }
            } catch {
                if !Task.isCancelled { errorMessage = "加载失败：\(error.localizedDescription)" }
            }
        }
    }
}
