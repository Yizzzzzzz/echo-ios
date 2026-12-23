import XCTest
@testable import Echo

final class LibraryTests: XCTestCase {
    private func song(_ number: Int, platform: Platform = .qq) -> Song {
        Song(platform: platform, platformId: String(number), title: "Song \(number)",
             artist: "Artist \(number)", album: nil, coverURL: nil, duration: 60, raw: ["key": "value"])
    }

    func testMergeUsesIDBeforeNameAndPreservesManualOrder() throws {
        let a = song(1), b = song(2), c = song(1, platform: .kuwo)
        let first = UserPlaylist(name: "Mix", songs: [a])
        let second = UserPlaylist(name: "Other", songs: [b])
        let local = LibraryArchive(favorites: [a], playlists: [first, second], dislikes: [b])
        let remote = LibraryArchive(favorites: [a, c, b], playlists: [
            UserPlaylist(id: second.id, name: "Mix", songs: [a, b, c, c]),
            UserPlaylist(name: " mix ", songs: [b, a]),
            UserPlaylist(name: "New", songs: [a, a])
        ], dislikes: [a, b])
        let result = try local.merging(remote)
        XCTAssertEqual(result.favorites, [a, c, b])
        XCTAssertEqual(result.dislikes, [b, a])
        XCTAssertEqual(result.playlists.map(\.name), ["Mix", "Other", "New"])
        XCTAssertEqual(result.playlists.map(\.songs), [[a, b], [b, a, c], [a]])
        XCTAssertEqual(try result.merging(remote), result)
        XCTAssertEqual(try local.merging(remote), result)
        var future = remote
        future.schemaVersion += 1
        XCTAssertThrowsError(try local.merging(future))
    }

    func testOverridesAndDisplaySortingLeaveOriginalsIntact() throws {
        let a = song(1), b = song(2)
        let old = TrackOverride(title: "Before", artist: "B", album: nil, updatedAt: .distantPast)
        let new = TrackOverride(title: "Z", artist: "Z", album: "Edited", updatedAt: Date())
        let lhs = LibraryArchive(overrides: [a.id: old, b.id: new])
        let rhs = LibraryArchive(overrides: [a.id: new, b.id: old])
        let merged = try lhs.merging(rhs)
        XCTAssertEqual(merged.overrides, [a.id: new, b.id: new])
        XCTAssertEqual(new.applying(to: a).raw, a.raw)
        XCTAssertEqual(new.applying(to: a).id, a.id)
        var list = UserPlaylist(name: "List")
        list.prepend([b], at: Date())
        list.prepend([a, b], at: .distantPast)
        for sort in [PlaylistSort.title, .artist, .added] {
            XCTAssertEqual(list.visibleSongs(sort: sort, query: "", overrides: [a.id: new]), [b, a])
        }
        XCTAssertEqual(list.visibleSongs(sort: .manual, query: "edited", overrides: [a.id: new]), [a])
        XCTAssertEqual(list.songs, [a, b])
    }

    func testRecentMergeKeepsLatestUniqueTenAndStableTies() throws {
        let entries = (0..<12).map {
            RecentPlay(song: song($0), playedAt: Date(timeIntervalSince1970: Double($0)))
        }
        let replay = RecentPlay(song: song(0), playedAt: entries[11].playedAt)
        let result = try LibraryArchive(recents: entries).merging(LibraryArchive(recents: [replay]))
        XCTAssertEqual(result.recents.map { $0.song.platformId }, ["11","0","10","9","8","7","6","5","4","3"])
        XCTAssertEqual(RecentPlay.merged([entries[0], replay]), [replay])
    }

    func testNextSkipsAndWrapsWithoutLoopingForever() {
        let a = song(1), b = song(2), c = song(3)
        XCTAssertEqual(nextPlayableIndex(queue: [a,b,c], after: 0, excluding: [b.id]), 2)
        XCTAssertEqual(nextPlayableIndex(queue: [a,b,c], after: 1, excluding: [c.id]), 0)
        XCTAssertEqual(nextPlayableIndex(queue: [a,b], after: 0, excluding: [b.id]), 0)
        XCTAssertNil(nextPlayableIndex(queue: [a,b], after: 0, excluding: [a.id,b.id]))
        XCTAssertNil(nextPlayableIndex(queue: [], after: nil, excluding: []))
    }

    @MainActor
    func testLegacyLoadHistoryMovesAndRestore() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let id = UUID()
        let json = """
        {"favorites":[],"recentlyPlayed":[],"searchHistory":["query"],
         "playlists":[{"id":"\(id.uuidString)","name":"Legacy","songs":[],"createdAt":0}]}
        """
        try Data(json.utf8).write(to: dir.appendingPathComponent("library.json"))
        let store = LibraryStore(directory: dir)
        XCTAssertEqual(store.playlists.first?.name, "Legacy")
        let a = song(1), b = song(2)
        store.addSong(a, to: id)
        store.addSong(a, to: id)
        XCTAssertEqual(store.history[id]?.count, 1)
        store.addSong(b, to: id)
        store.reorder(id, from: IndexSet(integer: 0), to: 2)
        store.createPlaylist(name: "Target")
        let target = try XCTUnwrap(store.playlists.first?.id)
        store.moveSongs([a.id, b.id], from: id, to: target)
        let loaded = LibraryStore(directory: dir)
        XCTAssertEqual(loaded.playlists.first?.songs, [a, b])
        XCTAssertEqual(loaded.playlists.last?.songs, [])
        loaded.rollback(try XCTUnwrap(loaded.history[id]?.first))
        XCTAssertEqual(loaded.playlists.last?.songs, [a, b])
        for i in 0..<22 { loaded.rename(id, to: String(i)) }
        XCTAssertEqual(loaded.history[id]?.count, 20)
        loaded.deletePlaylist(id: id)
        loaded.rollback(try XCTUnwrap(loaded.history[id]?.first))
        XCTAssertEqual(loaded.playlists.first?.name, "21")
        XCTAssertEqual(loaded.searchHistory, ["query"])
    }

    @MainActor
    func testRecordClearBackupPersistenceAndImportSnapshot() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = LibraryStore(directory: dir)
        let a = song(1)
        for i in 0..<11 { store.recordPlayed(song(i)) }
        store.recordPlayed(a)
        XCTAssertEqual(store.recentlyPlayed.count, 10)
        XCTAssertEqual(store.recentlyPlayed.first, a)
        XCTAssertEqual(store.playCounts[a.id], 2)
        store.edit(a, title: "New", artist: "Artist", album: "")
        store.toggleDislike(a)
        store.toggleFavorite(a)
        store.createPlaylist(name: "Mix")
        store.addSong(a, to: try XCTUnwrap(store.playlists.first?.id))
        let other = dir.appendingPathComponent("other")
        let target = LibraryStore(directory: other)
        target.createPlaylist(name: "Mix")
        let id = try XCTUnwrap(target.playlists.first?.id)
        _ = try target.importData(store.exportData())
        let loaded = LibraryStore(directory: other)
        XCTAssertEqual(loaded.history[id]?.first?.playlist.songs, [])
        XCTAssertEqual(loaded.playlists.first?.songs, [a])
        XCTAssertTrue(loaded.isFavorite(a))
        XCTAssertTrue(loaded.isDisliked(a))
        XCTAssertEqual(loaded.displaySong(a).title, "New")
        XCTAssertEqual(loaded.recentlyPlayed, store.recentlyPlayed)
        loaded.restore(a)
        XCTAssertEqual(loaded.displaySong(a), a)
        store.clearRecents()
        XCTAssertTrue(LibraryStore(directory: dir).recentlyPlayed.isEmpty)
        XCTAssertEqual(store.playCounts[a.id], 2)
    }

    @MainActor
    func testRejectedImportLeavesLibraryIntactAndNewPlayWinsClockSkew() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = LibraryStore(directory: dir)
        let a = song(1), b = song(2)
        store.toggleFavorite(a)
        var list = UserPlaylist(name: "Missing photo")
        list.photoID = UUID()
        let invalid = LibraryArchive(favorites: [b], playlists: [list])
        XCTAssertThrowsError(try store.importData(JSONEncoder().encode(invalid)))
        XCTAssertEqual(store.favorites, [a])
        XCTAssertTrue(store.playlists.isEmpty)
        let future = LibraryArchive(recents: [RecentPlay(song: b, playedAt: .distantFuture)])
        _ = try store.importData(JSONEncoder().encode(future))
        store.recordPlayed(a)
        let loaded = LibraryStore(directory: dir)
        XCTAssertEqual(loaded.favorites, [a])
        XCTAssertEqual(loaded.recentlyPlayed, [a, b])
    }
}
