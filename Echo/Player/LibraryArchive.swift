import Foundation

struct TrackOverride: Codable, Equatable {
    let title: String
    let artist: String
    let album: String?
    let updatedAt: Date

    func applying(to song: Song) -> Song {
        Song(platform: song.platform, platformId: song.platformId, title: title,
             artist: artist, album: album, coverURL: song.coverURL, duration: song.duration, raw: song.raw, artistId: song.artistId)
    }
}

enum PlaylistSort: String, CaseIterable {
    case manual = "手动排序", title = "歌曲名", artist = "歌手", added = "最近添加"
}

enum PlaylistInsertPosition: String, CaseIterable, Identifiable {
    case beginning
    case end
    case afterCurrentPlaying

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .beginning: return "开头（第 1 首）"
        case .end: return "末尾"
        case .afterCurrentPlaying: return "当前播放之后"
        }
    }
}

struct UserPlaylist: Identifiable, Codable, Equatable {
    var id = UUID()
    var name: String
    var songs: [Song] = []
    var createdAt = Date()
    var addedAt: [String: Date]?
    var coverURL: URL?
    var photoID: UUID?
    var favoriteSource: String?

    func visibleSongs(sort: PlaylistSort, query: String, overrides: [String: TrackOverride]) -> [Song] {
        Self.visibleSongs(
            from: songs,
            sort: sort,
            query: query,
            overrides: overrides,
            addedAt: addedAt,
            createdAt: createdAt
        )
    }

    static func visibleSongs(
        from songs: [Song],
        sort: PlaylistSort,
        query: String,
        overrides: [String: TrackOverride],
        addedAt: [String: Date]? = nil,
        createdAt: Date = .distantPast
    ) -> [Song] {
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        func display(_ song: Song) -> Song { overrides[song.id]?.applying(to: song) ?? song }
        // Return originals so playback, persistence and restore never consume edited metadata.
        let matches = songs.filter { song in
            let item = display(song)
            return text.isEmpty || [item.title, item.artist, item.album ?? ""].contains {
                $0.localizedCaseInsensitiveContains(text)
            }
        }
        switch sort {
        case .manual: return matches
        case .added:
            guard addedAt != nil else { return matches }
            return matches.sorted { (addedAt?[$0.id] ?? createdAt) > (addedAt?[$1.id] ?? createdAt) }
        case .title, .artist:
            return matches.sorted {
                let a = display($0), b = display($1)
                let lhs = sort == .title ? a.title : a.artist
                let rhs = sort == .title ? b.title : b.artist
                return lhs.localizedStandardCompare(rhs) == .orderedAscending
            }
        }
    }

    mutating func remove(ids: Set<String>) {
        songs.removeAll { ids.contains($0.id) }
        for id in ids { addedAt?[id] = nil }
    }

    mutating func prepend(_ items: [Song], at time: Date) {
        var seen = Set(songs.map(\.id))
        let additions = items.filter { seen.insert($0.id).inserted }
        guard !additions.isEmpty else { return }
        if addedAt == nil { addedAt = [:] }
        for song in additions { addedAt?[song.id] = time }
        songs.insert(contentsOf: additions, at: 0)
    }

    mutating func insert(_ song: Song, at index: Int, time: Date) {
        guard !songs.contains(where: { $0.id == song.id }) else { return }
        let clamped = max(0, min(index, songs.count))
        if addedAt == nil { addedAt = [:] }
        addedAt?[song.id] = time
        songs.insert(song, at: clamped)
    }
}

struct PlaylistSnapshot: Identifiable, Codable, Equatable {
    var id = UUID()
    var date = Date()
    let summary: String
    let playlist: UserPlaylist
}

struct RecentPlay: Codable, Equatable {
    let song: Song
    let playedAt: Date

    static let limit = 10

    static func merged(_ plays: [RecentPlay]) -> [RecentPlay] {
        var seen = Set<String>()
        let sorted = plays.sorted { $0.playedAt > $1.playedAt }
        return Array(sorted.filter { seen.insert($0.song.id).inserted }.prefix(limit))
    }
}

struct FavoriteXimalayaAlbum: Identifiable, Codable, Equatable, Hashable, Sendable {
    let albumId: String
    var title: String
    var coverURL: URL?
    var anchorName: String
    var trackCount: Int
    var addedAt: Date

    var id: String { albumId }

    init(
        albumId: String,
        title: String,
        coverURL: URL? = nil,
        anchorName: String = "",
        trackCount: Int = 0,
        addedAt: Date = Date()
    ) {
        self.albumId = albumId.trimmingCharacters(in: .whitespacesAndNewlines)
        self.title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        self.coverURL = coverURL
        self.anchorName = anchorName.trimmingCharacters(in: .whitespacesAndNewlines)
        self.trackCount = max(0, trackCount)
        self.addedAt = addedAt
    }

    var asAlbumSummary: XimalayaAlbumSummary {
        XimalayaAlbumSummary(
            id: albumId,
            title: title,
            coverURL: coverURL,
            trackCount: trackCount,
            anchorName: anchorName
        )
    }
}

struct LibraryArchive: Codable, Equatable {
    static let version = 1
    var schemaVersion = LibraryArchive.version
    var favorites: [Song] = []
    var playlists: [UserPlaylist] = []
    var dislikes: [Song] = []
    var overrides: [String: TrackOverride] = [:]
    var recents: [RecentPlay] = []
    var photos: [String: Data] = [:]
    var coverUrlMappings: [String: String]? = nil
    var favoriteXimalayaAlbums: [FavoriteXimalayaAlbum]? = nil

    enum ImportError: LocalizedError {
        case version, invalid
        var errorDescription: String? {
            switch self {
            case .version: return "不支持此备份版本"
            case .invalid: return "备份数据或封面无效"
            }
        }
    }

    // Local order and metadata win ties. Favorites and dislikes are independent:
    // a favorite can remain saved while excluded from automatic playback.
    func merging(_ incoming: LibraryArchive) throws -> LibraryArchive {
        guard schemaVersion == Self.version, incoming.schemaVersion == Self.version else {
            throw ImportError.version
        }
        func union(_ lhs: [Song], _ rhs: [Song]) -> [Song] {
            var seen = Set<String>()
            return (lhs + rhs).filter { seen.insert($0.id).inserted }
        }
        func validate(_ song: Song) throws {
            guard !song.platformId.isEmpty,
                  song.duration.map({ Int(exactly: $0.rounded(.towardZero)) != nil }) ?? true else {
                throw ImportError.invalid
            }
        }
        try incoming.favorites.forEach(validate)
        try incoming.dislikes.forEach(validate)
        for play in incoming.recents { try validate(play.song) }
        var result = self
        result.favorites = union(favorites, incoming.favorites)
        result.dislikes = union(dislikes, incoming.dislikes)
        result.recents = RecentPlay.merged(recents + incoming.recents)
        result.overrides.merge(incoming.overrides) { $1.updatedAt > $0.updatedAt ? $1 : $0 }
        for var list in incoming.playlists {
            try list.songs.forEach(validate)
            list.name = list.name.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !list.name.isEmpty else { throw ImportError.invalid }
            let index = result.playlists.firstIndex { $0.id == list.id }
                ?? result.playlists.firstIndex { $0.name.caseInsensitiveCompare(list.name) == .orderedSame }
            guard let i = index else {
                list.songs = union([], list.songs)
                result.playlists.append(list)
                continue
            }
            var local = result.playlists[i]
            let count = local.songs.count
            local.songs = union(local.songs, list.songs)
            for song in local.songs.dropFirst(count) {
                if local.addedAt == nil { local.addedAt = [:] }
                local.addedAt?[song.id] = list.addedAt?[song.id] ?? list.createdAt
            }
            if local.photoID == nil && local.coverURL == nil {
                local.photoID = list.photoID
                local.coverURL = list.coverURL
            }
            result.playlists[i] = local
        }
        for id in result.playlists.compactMap(\.photoID) where result.photos[id.uuidString] == nil {
            result.photos[id.uuidString] = incoming.photos[id.uuidString]
        }
        if let incomingMappings = incoming.coverUrlMappings, !incomingMappings.isEmpty {
            var mergedMappings = result.coverUrlMappings ?? [:]
            for (k, v) in incomingMappings {
                mergedMappings[k] = v
            }
            result.coverUrlMappings = mergedMappings
        }
        if let incomingAlbums = incoming.favoriteXimalayaAlbums {
            var mergedAlbums = result.favoriteXimalayaAlbums ?? []
            var indexById = Dictionary(mergedAlbums.enumerated().map { ($0.element.albumId.trimmingCharacters(in: .whitespacesAndNewlines), $0.offset) }, uniquingKeysWith: { first, _ in first })
            for rawAlbum in incomingAlbums {
                let cleanId = rawAlbum.albumId.trimmingCharacters(in: .whitespacesAndNewlines)
                let cleanTitle = rawAlbum.title.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !cleanId.isEmpty, !cleanTitle.isEmpty else { throw ImportError.invalid }
                let normalized = FavoriteXimalayaAlbum(
                    albumId: cleanId,
                    title: cleanTitle,
                    coverURL: rawAlbum.coverURL,
                    anchorName: rawAlbum.anchorName,
                    trackCount: rawAlbum.trackCount,
                    addedAt: rawAlbum.addedAt
                )
                if let existingIdx = indexById[cleanId] {
                    if normalized.addedAt > mergedAlbums[existingIdx].addedAt {
                        mergedAlbums[existingIdx] = normalized
                    }
                } else {
                    indexById[cleanId] = mergedAlbums.count
                    mergedAlbums.append(normalized)
                }
            }
            result.favoriteXimalayaAlbums = mergedAlbums
        }
        return result
    }
}

func nextPlayableIndex(queue: [Song], after current: Int?, excluding ids: Set<String>) -> Int? {
    for offset in queue.indices {
        let i = ((current ?? -1) + 1 + offset) % queue.count
        if !ids.contains(queue[i].id) { return i }
    }
    return nil
}
