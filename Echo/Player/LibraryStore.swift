import Combine
import Foundation

struct UserPlaylist: Identifiable, Codable, Equatable {
    let id: UUID
    var name: String
    var songs: [Song]
    var createdAt: Date

    init(id: UUID = UUID(), name: String, songs: [Song] = [], createdAt: Date = Date()) {
        self.id = id
        self.name = name
        self.songs = songs
        self.createdAt = createdAt
    }
}

private struct PersistedLibrary: Codable {
    var favorites: [Song] = []
    var recentlyPlayed: [Song] = []
    var playlists: [UserPlaylist] = []
    var playCounts: [String: Int]?
    var searchHistory: [String] = []
}

@MainActor
final class LibraryStore: ObservableObject {
    @Published private(set) var favorites: [Song] = []
    @Published private(set) var recentlyPlayed: [Song] = []
    @Published private(set) var playlists: [UserPlaylist] = []
    @Published private(set) var searchHistory: [String] = []

    @Published private(set) var playCounts: [String: Int] = [:]

    private let maxRecentCount = 10
    private let maxSearchHistoryCount = 20
    private let fileURL: URL

    init() {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first!
        let dir = appSupport.appendingPathComponent("Echo", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        self.fileURL = dir.appendingPathComponent("library.json")
        load()
    }

    // MARK: - Favorites

    func isFavorite(_ song: Song) -> Bool {
        favorites.contains(where: { $0.id == song.id })
    }

    func toggleFavorite(_ song: Song) {
        if let idx = favorites.firstIndex(where: { $0.id == song.id }) {
            favorites.remove(at: idx)
        } else {
            favorites.insert(song, at: 0)
        }
        save()
    }

    // MARK: - Recently Played

    func recordPlayed(_ song: Song) {
        playCounts[song.id, default: 0] += 1
        recentlyPlayed.removeAll(where: { $0.id == song.id })
        recentlyPlayed.insert(song, at: 0)
        if recentlyPlayed.count > maxRecentCount {
            recentlyPlayed = Array(recentlyPlayed.prefix(maxRecentCount))
        }
        save()
    }

    // MARK: - Playlists

    func createPlaylist(name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        playlists.insert(UserPlaylist(name: trimmed), at: 0)
        save()
    }

    func deletePlaylist(id: UUID) {
        playlists.removeAll(where: { $0.id == id })
        save()
    }

    func addSong(_ song: Song, to playlistId: UUID) {
        guard let idx = playlists.firstIndex(where: { $0.id == playlistId }) else { return }
        if !playlists[idx].songs.contains(where: { $0.id == song.id }) {
            playlists[idx].songs.insert(song, at: 0)
            save()
        }
    }

    func removeSong(_ song: Song, from playlistId: UUID) {
        guard let idx = playlists.firstIndex(where: { $0.id == playlistId }) else { return }
        playlists[idx].songs.removeAll(where: { $0.id == song.id })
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

    // MARK: - Persistence

    private func load() {
        guard let data = try? Data(contentsOf: fileURL),
              let decoded = try? JSONDecoder().decode(PersistedLibrary.self, from: data) else {
            return
        }
        playCounts = decoded.playCounts ?? [:]
        favorites = decoded.favorites
        recentlyPlayed = Array(decoded.recentlyPlayed.prefix(maxRecentCount))
        playlists = decoded.playlists
        searchHistory = decoded.searchHistory
    }

    private func save() {
        let payload = PersistedLibrary(
            favorites: favorites,
            recentlyPlayed: recentlyPlayed,
            playlists: playlists,
            playCounts: playCounts,
            searchHistory: searchHistory
        )
        if let data = try? JSONEncoder().encode(payload) {
            try? data.write(to: fileURL, options: .atomic)
        }
    }
}
