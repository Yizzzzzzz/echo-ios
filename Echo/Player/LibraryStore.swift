import Combine
import Foundation
import SwiftUI
import UIKit

private struct PersistedLibrary: Codable {
    var favorites: [Song] = []
    var recentlyPlayed: [Song] = []
    var playlists: [UserPlaylist] = []
    var playCounts: [String: Int]?
    var searchHistory: [String] = []
    var dislikes: [Song]?
    var overrides: [String: TrackOverride]?
    var playedAt: [String: Date]?
    var history: [UUID: [PlaylistSnapshot]]?
    var favoriteXimalayaAlbums: [FavoriteXimalayaAlbum]?
}

@MainActor
final class LibraryStore: ObservableObject {
    static let defaultSnapshotLimit = 20
    static let largePlaylistSongThreshold = 200
    static let largePlaylistSnapshotLimit = 3

    static func snapshotLimit(forSongCount count: Int) -> Int {
        count > largePlaylistSongThreshold ? largePlaylistSnapshotLimit : defaultSnapshotLimit
    }

    @Published private(set) var favorites: [Song] = []
    @Published private(set) var recentlyPlayed: [Song] = []
    @Published private(set) var playlists: [UserPlaylist] = []
    @Published private(set) var favoriteXimalayaAlbums: [FavoriteXimalayaAlbum] = []
    @Published private(set) var searchHistory: [String] = []
    @Published private(set) var playCounts: [String: Int] = [:]
    @Published private(set) var dislikes: [Song] = []
    @Published private(set) var overrides: [String: TrackOverride] = [:]
    @Published private(set) var history: [UUID: [PlaylistSnapshot]] = [:]
    @Published var saveError: String?
    private var loadFailure: Error?
    private var playedAt: [String: Date] = [:]
    private let maxSearchHistoryCount = 20
    private static let writes = DispatchQueue(label: "echo.library.writes", qos: .utility)
    private let fileURL: URL
    private let covers: URL

    init(directory: URL? = nil) {
        Self.writes.sync {}
        let manager = FileManager.default
        let documents = manager.urls(for: .documentDirectory, in: .userDomainMask).first ?? manager.temporaryDirectory
        let support = manager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first ?? documents
        let dir = directory ?? support.appendingPathComponent("Echo", isDirectory: true)
        covers = (directory ?? documents).appendingPathComponent("PlaylistCovers", isDirectory: true)
        fileURL = dir.appendingPathComponent("library.json")
        do {
            try manager.createDirectory(at: dir, withIntermediateDirectories: true)
            if manager.fileExists(atPath: fileURL.path) {
                apply(try JSONDecoder().decode(PersistedLibrary.self, from: Data(contentsOf: fileURL)))
            }
        } catch {
            loadFailure = error
            saveError = error.localizedDescription
        }
    }

    func displaySong(_ song: Song) -> Song {
        let base = overrides[song.id]?.applying(to: song) ?? song
        if let mappedCover = CoverUrlMappingStore.shared.url(for: song.id), mappedCover != base.coverURL {
            return Song(
                platform: base.platform,
                platformId: base.platformId,
                title: base.title,
                artist: base.artist,
                album: base.album,
                coverURL: mappedCover,
                duration: base.duration,
                raw: base.raw,
                artistId: base.artistId
            )
        }
        return base
    }

    func edit(_ song: Song, title: String, artist: String, album: String) {
        let name = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return }
        let record = album.trimmingCharacters(in: .whitespacesAndNewlines)
        overrides[song.id] = TrackOverride(title: name, artist: artist, album: record.isEmpty ? nil : record,
                                            updatedAt: Date())
        save()
    }

    func restore(_ song: Song) {
        overrides[song.id] = nil
        CoverUrlMappingStore.shared.remove(for: song.id)
        LyricsOverrideStore.removeOverride(for: song.id)
        save()
    }

    func isFavorite(_ song: Song) -> Bool { favorites.contains { $0.id == song.id } }

    func toggleFavorite(_ song: Song) {
        let sanitized = song.strippingXimalayaIntro()
        var updated = favorites
        if isFavorite(sanitized) { updated.removeAll { $0.id == sanitized.id } }
        else { updated.insert(sanitized, at: 0) }
        if commitFavorites(updated) { EchoHaptics.impact(.medium) }
    }

    // MARK: - Favorite Ximalaya Albums (轻量元数据指针，零曲目数组)

    func isFavoriteXimalayaAlbum(_ albumId: String) -> Bool {
        let cleanId = albumId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanId.isEmpty else { return false }
        return favoriteXimalayaAlbums.contains { $0.albumId == cleanId }
    }

    func favoriteXimalayaAlbum(for albumId: String) -> FavoriteXimalayaAlbum? {
        let cleanId = albumId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanId.isEmpty else { return nil }
        return favoriteXimalayaAlbums.first { $0.albumId == cleanId }
    }

    @discardableResult
    func toggleFavoriteXimalayaAlbum(_ album: FavoriteXimalayaAlbum) -> Bool {
        let cleanId = album.albumId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanId.isEmpty else { return false }
        var updated = favoriteXimalayaAlbums
        let nowFavorited: Bool
        if let idx = updated.firstIndex(where: { $0.albumId == cleanId }) {
            updated.remove(at: idx)
            nowFavorited = false
        } else {
            let normalized = FavoriteXimalayaAlbum(
                albumId: cleanId,
                title: album.title.isEmpty ? "喜马拉雅专辑" : album.title,
                coverURL: album.coverURL,
                anchorName: album.anchorName,
                trackCount: album.trackCount,
                addedAt: album.addedAt
            )
            updated.insert(normalized, at: 0)
            nowFavorited = true
        }
        var next = payload
        next.favoriteXimalayaAlbums = updated
        do {
            try write(next)
            favoriteXimalayaAlbums = updated
            EchoHaptics.impact(.medium)
            return nowFavorited
        } catch {
            saveError = error.localizedDescription
            return isFavoriteXimalayaAlbum(cleanId)
        }
    }

    func removeFavoriteXimalayaAlbum(_ albumId: String) {
        let cleanId = albumId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanId.isEmpty else { return }
        let updated = favoriteXimalayaAlbums.filter { $0.albumId != cleanId }
        guard updated != favoriteXimalayaAlbums else { return }
        var next = payload
        next.favoriteXimalayaAlbums = updated
        do {
            try write(next)
            favoriteXimalayaAlbums = updated
        } catch {
            saveError = error.localizedDescription
        }
    }

    // 与批量添加走同一归档和串行写入路径。保存成功后才通知界面和同步订阅者。
    @discardableResult
    private func commitFavorites(_ updated: [Song]) -> Bool {
        guard updated != favorites else { return false }
        var next = payload
        next.favorites = updated
        do {
            try write(next)
            favorites = updated
            return true
        } catch {
            saveError = error.localizedDescription
            return false
        }
    }

    func removeFavorites(_ ids: Set<String>) {
        guard !ids.isEmpty else { return }
        commitFavorites(favorites.filter { !ids.contains($0.id) })
    }

    func reorderFavorites(from offsets: IndexSet, to destination: Int) {
        guard validSongListEdit(count: favorites.count, offsets: offsets, destination: destination) else { return }
        var updated = favorites
        updated.move(fromOffsets: offsets, toOffset: destination)
        commitFavorites(updated)
    }

    /// 将「我喜欢」中的多首歌曲加入目标自建歌单（原子落盘）。
    func copyFavorites(_ ids: Set<String>, to targetPlaylistId: UUID) {
        guard !ids.isEmpty else { return }
        let items = favorites.filter { ids.contains($0.id) }
        guard !items.isEmpty else { return }
        do {
            _ = try addSongs(items, to: .playlist(targetPlaylistId))
        } catch {
            saveError = error.localizedDescription
        }
    }

    func isDisliked(_ song: Song) -> Bool { dislikes.contains { $0.id == song.id } }

    func toggleDislike(_ song: Song) {
        let sanitized = song.strippingXimalayaIntro()
        if isDisliked(sanitized) { dislikes.removeAll { $0.id == sanitized.id } }
        else { dislikes.insert(sanitized, at: 0) }
        save()
    }

    func clearDislikes() {
        guard !dislikes.isEmpty else { return }
        dislikes.removeAll()
        save()
    }

    private var recents: [RecentPlay] {
        recentlyPlayed.map { RecentPlay(song: $0, playedAt: playedAt[$0.id] ?? .distantPast) }
    }

    private func setRecents(_ items: [RecentPlay]) {
        recentlyPlayed = items.map(\.song)
        playedAt = Dictionary(uniqueKeysWithValues: items.map { ($0.song.id, $0.playedAt) })
    }

    /// 仅更新最近播放列表（起播时调用，不再提前虚增播放次数或写入估算时长）。
    func recordRecentlyPlayed(_ song: Song) {
        let sanitized = song.strippingXimalayaIntro()
        // A clock change or future-dated import must not hide a new local play.
        let now = Date()
        let previous = recents.filter { $0.song.id != sanitized.id }.map {
            RecentPlay(song: $0.song, playedAt: min(now, $0.playedAt))
        }
        setRecents(RecentPlay.merged([RecentPlay(song: sanitized, playedAt: now)] + previous))
        persistAsync()
    }

    /// 单次听满 30 秒或自然播完后由 PlaybackStatsTracker 回调记次。
    func incrementPlayCount(for song: Song, by delta: Int = 1) {
        guard delta > 0 else { return }
        let sanitized = song.strippingXimalayaIntro()
        playCounts[sanitized.id, default: 0] += delta
        persistAsync()
    }

    func recordPlayed(_ song: Song) {
        let sanitized = song.strippingXimalayaIntro()
        playCounts[sanitized.id, default: 0] += 1
        // A clock change or future-dated import must not hide a new local play.
        let now = Date()
        let previous = recents.filter { $0.song.id != sanitized.id }.map {
            RecentPlay(song: $0.song, playedAt: min(now, $0.playedAt))
        }
        setRecents(RecentPlay.merged([RecentPlay(song: sanitized, playedAt: now)] + previous))
        persistAsync()
    }

    private func persistAsync() {
        guard loadFailure == nil else { return }
        Self.writes.async { [weak self, payload, fileURL] in
            do { try JSONEncoder().encode(payload).write(to: fileURL, options: .atomic) }
            catch {
                let message = error.localizedDescription
                Task { @MainActor [weak self] in self?.saveError = message }
            }
        }
    }

    func clearRecents() {
        setRecents([])
        save()
    }

    // MARK: - Playlists

    enum BatchTarget {
        case liked
        case playlist(UUID)
        case create(name: String, source: String?)
    }

    // 先在副本中完成去重、喜马拉雅 intro 剥离和历史快照，原子写入成功后才发布变更。
    func addSongs(_ tracks: [Song], to target: BatchTarget, coverURL: URL? = nil) throws -> Int {
        guard !tracks.isEmpty else { return 0 }
        let sanitizedTracks = tracks.map { $0.strippingXimalayaIntro() }
        var next = payload
        let count: Int
        switch target {
        case .liked:
            var seen = Set(favorites.map(\.id))
            let additions = sanitizedTracks.filter { seen.insert($0.id).inserted }
            count = additions.count
            next.favorites.insert(contentsOf: additions, at: 0)
        case .playlist(let id):
            guard let index = playlists.firstIndex(where: { $0.id == id }) else {
                throw CocoaError(.fileNoSuchFile)
            }
            let original = playlists[index]
            next.playlists[index].prepend(sanitizedTracks, at: Date())
            count = next.playlists[index].songs.count - original.songs.count
            guard count > 0 else { return 0 }
            var snapshots = history
            Self.snapshot(original, "添加 \(count) 首歌曲", in: &snapshots)
            next.history = snapshots
        case .create(let name, let source):
            if let source, playlists.contains(where: { $0.favoriteSource == source }) { return 0 }
            var list = UserPlaylist(name: name)
            list.favoriteSource = source
            list.coverURL = coverURL
            list.prepend(sanitizedTracks, at: Date())
            count = list.songs.count
            next.playlists.insert(list, at: 0)
        }
        guard count > 0 else { return 0 }
        try write(next)
        switch target {
        case .liked:
            favorites = next.favorites
        case .playlist, .create:
            history = next.history ?? [:]
            playlists = next.playlists
        }
        return count
    }

    func createPlaylist(name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        playlists.insert(UserPlaylist(name: trimmed), at: 0)
        save()
    }

    private static func snapshot(_ list: UserPlaylist, _ summary: String,
                                 in history: inout [UUID: [PlaylistSnapshot]]) {
        var entries = history[list.id] ?? []
        entries.insert(PlaylistSnapshot(summary: summary, playlist: list), at: 0)
        let peakSongCount = max(list.songs.count, entries.map(\.playlist.songs.count).max() ?? 0)
        let limit = snapshotLimit(forSongCount: peakSongCount)
        history[list.id] = Array(entries.prefix(limit))
    }

    @discardableResult
    private func change(_ id: UUID, _ summary: String, _ edit: (inout UserPlaylist) -> Void) -> Bool {
        guard let index = playlists.firstIndex(where: { $0.id == id }) else { return false }
        var copy = playlists[index]
        edit(&copy)
        guard copy != playlists[index] else { return false }
        Self.snapshot(playlists[index], summary, in: &history)
        playlists[index] = copy
        return true
    }

    func rollback(_ entry: PlaylistSnapshot) {
        let list = entry.playlist
        if !playlists.contains(where: { $0.id == list.id }) {
            playlists.insert(list, at: 0)
        } else {
            change(list.id, "还原歌单") { $0 = list }
        }
        save()
    }

    func deletePlaylist(id: UUID) {
        guard let i = playlists.firstIndex(where: { $0.id == id }) else { return }
        Self.snapshot(playlists[i], "删除歌单", in: &history)
        playlists.remove(at: i)
        save()
    }

    func rename(_ id: UUID, to name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        change(id, "改名为「\(trimmed)」") { $0.name = trimmed }
        save()
    }

    func photoURL(_ id: UUID) -> URL {
        covers.appendingPathComponent(id.uuidString + ".jpg")
    }

    private func writePhoto(_ data: Data, id: UUID) throws {
        try FileManager.default.createDirectory(at: covers, withIntermediateDirectories: true)
        let url = photoURL(id)
        if FileManager.default.fileExists(atPath: url.path) {
            guard try Data(contentsOf: url) == data else { throw LibraryArchive.ImportError.invalid }
            return
        }
        try data.write(to: url, options: .atomic)
    }

    func setCover(_ id: UUID, url: URL? = nil, photo: Data? = nil) throws {
        var photoID: UUID?
        if let photo {
            let key = UUID()
            try writePhoto(photo, id: key)
            photoID = key
        }
        change(id, "更换封面") {
            $0.coverURL = url
            $0.photoID = photoID
        }
        try write(payload)
    }

    func insertionIndex(for playlistId: UUID, position: PlaylistInsertPosition, currentPlayingSongId: String? = nil) -> Int {
        guard let list = playlists.first(where: { $0.id == playlistId }) else { return 0 }
        switch position {
        case .beginning:
            return 0
        case .end:
            return list.songs.count
        case .afterCurrentPlaying:
            if let currentId = currentPlayingSongId,
               let idx = list.songs.firstIndex(where: { $0.id == currentId }) {
                return idx + 1
            }
            return list.songs.count
        }
    }

    func addSong(_ song: Song, to playlistId: UUID) {
        let sanitized = song.strippingXimalayaIntro()
        if change(playlistId, "添加歌曲", { $0.prepend([sanitized], at: Date()) }) {
            save()
        }
    }

    func addSong(_ song: Song, to playlistId: UUID, at position: PlaylistInsertPosition, currentPlayingSongId: String? = nil) {
        let sanitized = song.strippingXimalayaIntro()
        let targetIndex = insertionIndex(for: playlistId, position: position, currentPlayingSongId: currentPlayingSongId)
        if change(playlistId, "添加歌曲", { $0.insert(sanitized, at: targetIndex, time: Date()) }) {
            save()
        }
    }

    func removeSong(_ song: Song, from playlistId: UUID) {
        removeSongs([song.id], from: playlistId)
    }

    func removeSongs(_ ids: Set<String>, from id: UUID) {
        change(id, "移除 \(ids.count) 首歌曲") { $0.remove(ids: ids) }
        save()
    }

    func moveSongs(_ ids: Set<String>, from source: UUID, to target: UUID) {
        guard source != target, let list = playlists.first(where: { $0.id == source }),
              playlists.contains(where: { $0.id == target }) else { return }
        let items = list.songs.filter { ids.contains($0.id) }
        guard !items.isEmpty else { return }
        change(target, "从「\(list.name)」移入歌曲") { $0.prepend(items, at: Date()) }
        change(source, "移出 \(items.count) 首歌曲") { $0.remove(ids: ids) }
        save()
    }

    func reorder(_ id: UUID, from offsets: IndexSet, to destination: Int) {
        guard let list = playlists.first(where: { $0.id == id }),
              validSongListEdit(count: list.songs.count, offsets: offsets, destination: destination) else { return }
        change(id, "调整顺序") { $0.songs.move(fromOffsets: offsets, toOffset: destination) }
        save()
    }

    // MARK: - Search History

    func addSearchQuery(_ query: String) {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        searchHistory.removeAll(where: { $0.caseInsensitiveCompare(trimmed) == .orderedSame })
        searchHistory.insert(trimmed, at: 0)
        if searchHistory.count > maxSearchHistoryCount {
            searchHistory = Array(searchHistory.prefix(maxSearchHistoryCount))
        }
        save()
    }

    func removeSearchQuery(_ query: String) {
        searchHistory.removeAll(where: { $0 == query })
        save()
    }

    func clearSearchHistory() {
        searchHistory.removeAll()
        save()
    }

    func clearPlayCounts() {
        playCounts.removeAll()
        save()
    }

    // MARK: - Persistence

    private var payload: PersistedLibrary {
        PersistedLibrary(favorites: favorites, recentlyPlayed: recentlyPlayed, playlists: playlists,
                         playCounts: playCounts, searchHistory: searchHistory, dislikes: dislikes,
                         overrides: overrides, playedAt: playedAt, history: history,
                         favoriteXimalayaAlbums: favoriteXimalayaAlbums.isEmpty ? nil : favoriteXimalayaAlbums)
    }

    private func apply(_ value: PersistedLibrary) {
        favorites = value.favorites
        playlists = value.playlists
        favoriteXimalayaAlbums = value.favoriteXimalayaAlbums ?? []
        playCounts = value.playCounts ?? [:]
        searchHistory = value.searchHistory
        dislikes = value.dislikes ?? []
        overrides = value.overrides ?? [:]
        history = value.history ?? [:]
        setRecents(RecentPlay.merged(value.recentlyPlayed.map {
            RecentPlay(song: $0, playedAt: value.playedAt?[$0.id] ?? .distantPast)
        }))
    }

    private func write(_ value: PersistedLibrary) throws {
        if let loadFailure { throw loadFailure }
        try Self.writes.sync {
            try JSONEncoder().encode(value).write(to: fileURL, options: .atomic)
        }
    }

    private func save() {
        do { try write(payload) }
        catch { saveError = error.localizedDescription }
    }

    private var archive: LibraryArchive {
        LibraryArchive(
            favorites: favorites,
            playlists: playlists,
            dislikes: dislikes,
            overrides: overrides,
            recents: recents,
            favoriteXimalayaAlbums: favoriteXimalayaAlbums.isEmpty ? nil : favoriteXimalayaAlbums
        )
    }

    func exportData() throws -> Data {
        if let loadFailure { throw loadFailure }
        var value = archive
        for id in playlists.compactMap(\.photoID) {
            value.photos[id.uuidString] = try Data(contentsOf: photoURL(id))
        }
        let mappings = CoverUrlMappingStore.shared.exportMappings()
        if !mappings.isEmpty {
            value.coverUrlMappings = mappings
        }
        return try JSONEncoder().encode(value)
    }

    func importData(_ data: Data) throws -> String {
        if let loadFailure { throw loadFailure }
        let incoming = try JSONDecoder().decode(LibraryArchive.self, from: data)
        let merged = try archive.merging(incoming)
        var next = payload
        var snapshots = history
        var changed = 0
        for (old, new) in zip(playlists, merged.playlists) where old != new {
            Self.snapshot(old, "合并备份", in: &snapshots)
            changed += 1
        }
        for id in merged.playlists.compactMap(\.photoID) {
            if let bytes = merged.photos[id.uuidString] {
                guard UIImage(data: bytes) != nil else { throw LibraryArchive.ImportError.invalid }
                try writePhoto(bytes, id: id)
            } else if !FileManager.default.fileExists(atPath: photoURL(id).path) {
                throw LibraryArchive.ImportError.invalid
            }
        }
        next.history = snapshots
        next.favorites = merged.favorites.map { $0.strippingXimalayaIntro() }
        next.playlists = merged.playlists.map { list in
            var copy = list
            copy.songs = list.songs.map { $0.strippingXimalayaIntro() }
            return copy
        }
        next.dislikes = merged.dislikes.map { $0.strippingXimalayaIntro() }
        next.overrides = merged.overrides
        next.recentlyPlayed = merged.recents.map { $0.song.strippingXimalayaIntro() }
        next.playedAt = Dictionary(uniqueKeysWithValues: merged.recents.map { ($0.song.id, $0.playedAt) })
        let mergedXmAlbums = merged.favoriteXimalayaAlbums ?? []
        next.favoriteXimalayaAlbums = mergedXmAlbums.isEmpty ? nil : mergedXmAlbums
        try write(next)
        if let mergedMappings = merged.coverUrlMappings, !mergedMappings.isEmpty {
            CoverUrlMappingStore.shared.merge(mergedMappings)
        }
        let addedSongs = merged.playlists.reduce(0) { $0 + $1.songs.count }
            - playlists.reduce(0) { $0 + $1.songs.count }
        let addedXmAlbums = mergedXmAlbums.count - favoriteXimalayaAlbums.count
        let edits = merged.overrides.filter { overrides[$0.key] != $0.value }.count
        let xmAlbumNote = addedXmAlbums > 0 ? "，喜马拉雅收藏专辑 \(addedXmAlbums)" : ""
        let report = "新增收藏 \(merged.favorites.count - favorites.count)，不喜欢 \(merged.dislikes.count - dislikes.count)，歌单 \(merged.playlists.count - playlists.count)\(xmAlbumNote)。更新歌单 \(changed)，歌单新增歌曲 \(addedSongs)。更新歌曲信息 \(edits) 条。合并后共 \(merged.recents.count) 条最近播放。"
        apply(next)
        return report
    }
}
