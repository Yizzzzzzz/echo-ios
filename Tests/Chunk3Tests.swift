import XCTest
@testable import Echo

final class Chunk3Tests: XCTestCase {
    private func makeSong(id: String = "1", title: String = "Track", artist: String = "Artist", duration: TimeInterval? = 200) -> Song {
        Song(platform: .netease, platformId: id, title: title, artist: artist, album: "Album", coverURL: nil, duration: duration, raw: [:])
    }

    // MARK: - 059 Quality Strategy

    func testQualityMappings() {
        XCTAssertEqual(AudioQuality.standard.neteaseBitrate, 128000)
        XCTAssertEqual(AudioQuality.high.neteaseBitrate, 320000)
        XCTAssertEqual(AudioQuality.lossless.neteaseBitrate, 999000)

        XCTAssertEqual(AudioQuality.lossless.kugouCandidates.map(\.field), ["sqhash", "320hash", "hash"])
        XCTAssertEqual(AudioQuality.high.kugouCandidates.map(\.field), ["320hash", "hash"])
        XCTAssertEqual(AudioQuality.standard.kugouCandidates.map(\.field), ["hash"])

        XCTAssertEqual(AudioQuality.from(raw: "FLAC"), .lossless)
        XCTAssertEqual(AudioQuality.from(raw: "unknown"), .high)
    }

    // MARK: - 057 Playback Cache LRU & Orphan Sweep

    func testCacheLRUEviction() {
        let now = Date()
        let e1 = CacheEntry(songId: "a", filename: "a.mp3", size: 400, lastAccessedAt: now.addingTimeInterval(-300))
        let e2 = CacheEntry(songId: "b", filename: "b.mp3", size: 400, lastAccessedAt: now.addingTimeInterval(-100))
        let e3 = CacheEntry(songId: "c", filename: "c.mp3", size: 400, lastAccessedAt: now.addingTimeInterval(-200))

        // Total 1200, cap 800 -> must evict oldest (a) only.
        let victims = CacheEviction.entriesToEvict(entries: [e1, e2, e3], capBytes: 800)
        XCTAssertEqual(victims.map(\.songId), ["a"])

        // Cap 500 -> must evict oldest two (a, c).
        let victims2 = CacheEviction.entriesToEvict(entries: [e1, e2, e3], capBytes: 500)
        XCTAssertEqual(victims2.map(\.songId), ["a", "c"])

        // Unlimited (0) -> evict nothing.
        XCTAssertTrue(CacheEviction.entriesToEvict(entries: [e1, e2, e3], capBytes: 0).isEmpty)
    }

    func testCacheStoreAndOrphanSweep() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("EchoCacheTest-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = CacheStore(directory: dir)
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("sample-\(UUID().uuidString).mp3")
        try Data(repeating: 0xAA, count: 1024).write(to: tmp)

        try await store.storeFile(from: tmp, songId: "netease:1", capBytes: 10_000)
        let cached = await store.cachedFileURL(for: "netease:1")
        XCTAssertNotNil(cached)
        let size = await store.totalSize()
        XCTAssertEqual(size, 1024)

        // Create an orphan file not in index.json.
        let orphan = dir.appendingPathComponent("orphan.tmp")
        try Data(repeating: 0xBB, count: 512).write(to: orphan)
        let freed = await store.sweepOrphans()
        XCTAssertEqual(freed, 512)
        XCTAssertFalse(FileManager.default.fileExists(atPath: orphan.path))
    }

    // MARK: - 119/120 Download Queue Planner

    func testDownloadQueuePlannerMaxConcurrent() {
        let now = Date()
        let items = [
            DownloadItem(song: makeSong(id: "1"), status: .downloading, progress: 0.5, fileSize: 0, filename: nil, quality: "320k", errorMessage: nil, addedAt: now, completedAt: nil),
            DownloadItem(song: makeSong(id: "2"), status: .resolving, progress: 0, fileSize: 0, filename: nil, quality: "320k", errorMessage: nil, addedAt: now.addingTimeInterval(1), completedAt: nil),
            DownloadItem(song: makeSong(id: "3"), status: .queued, progress: 0, fileSize: 0, filename: nil, quality: "320k", errorMessage: nil, addedAt: now.addingTimeInterval(2), completedAt: nil),
            DownloadItem(song: makeSong(id: "4"), status: .queued, progress: 0, fileSize: 0, filename: nil, quality: "320k", errorMessage: nil, addedAt: now.addingTimeInterval(3), completedAt: nil)
        ]

        // 2 active, max 3 -> only 1 queued item ("netease:3") should start.
        let next = DownloadQueuePlanner.nextToStart(items: items, maxConcurrent: 3)
        XCTAssertEqual(next, ["netease:3"])

        // Max 2 -> 0 slots available.
        XCTAssertTrue(DownloadQueuePlanner.nextToStart(items: items, maxConcurrent: 2).isEmpty)
    }

    // MARK: - 129/130 Local Music Dedupe & Embedded Lyrics

    func testLocalMusicDedupe() {
        let existing = [
            LocalTrack(
                sha256: "abc123",
                filename: "abc123.mp3",
                artworkFilename: nil,
                fileSize: 1000,
                embeddedLyrics: nil,
                importedAt: Date(),
                song: makeSong(id: "local-1", title: "Hello World", artist: "Jane Doe", duration: 180.0)
            )
        ]

        // Same hash -> duplicate.
        XCTAssertTrue(LocalMusicDedupe.isDuplicate(sha256: "abc123", title: "Other", artist: "Other", duration: 99, existing: existing))
        // Different hash, same normalized title/artist and duration within 2s -> duplicate.
        XCTAssertTrue(LocalMusicDedupe.isDuplicate(sha256: "def456", title: "hello world!", artist: "Jane  Doe", duration: 181.5, existing: existing))
        // Different duration (> 2s) -> not duplicate.
        XCTAssertFalse(LocalMusicDedupe.isDuplicate(sha256: "def456", title: "Hello World", artist: "Jane Doe", duration: 240.0, existing: existing))
    }

    func testEmbeddedLyricsParsing() {
        let lrc = "[00:01.00]Line 1\n[00:05.50]Line 2"
        let parsedLRC = LocalMusicStore.parseEmbeddedLyrics(lrc)
        XCTAssertEqual(parsedLRC.count, 2)
        XCTAssertEqual(parsedLRC[0].text, "Line 1")
        XCTAssertEqual(parsedLRC[1].time, 5.5, accuracy: 0.01)

        let plain = "First line\n\nSecond line"
        let parsedPlain = LocalMusicStore.parseEmbeddedLyrics(plain)
        XCTAssertEqual(parsedPlain.map(\.text), ["First line", "Second line"])
    }

    // MARK: - 142/143 Cloud Sync Helpers

    func testGitHubSyncHelpers() throws {
        let cfg = GitHubSyncConfig(owner: "octocat", repo: "echo-backup", path: "/dir/lib.json", token: "ghp_test")
        XCTAssertTrue(cfg.isValid)
        XCTAssertEqual(cfg.endpointURL?.absoluteString, "https://api.github.com/repos/octocat/echo-backup/contents/dir/lib.json")

        let payload = Data("{\"ok\":true}".utf8)
        let body = try CloudSyncService.makeGitHubPutBody(content: payload, sha: "deadbeef")
        let json = try JSONSerialization.jsonObject(with: body) as? [String: Any]
        XCTAssertEqual(json?["sha"] as? String, "deadbeef")
        XCTAssertEqual(json?["content"] as? String, payload.base64EncodedString())

        let apiResponse = try JSONEncoder().encode(GitHubContentPayload(sha: "abc", content: payload.base64EncodedString() + "\n"))
        let parsed = try CloudSyncService.parseGitHubContent(apiResponse)
        XCTAssertEqual(parsed.sha, "abc")
        XCTAssertEqual(parsed.data, payload)
    }

    func testWebDAVSyncConfig() {
        let cfg = WebDAVSyncConfig(urlString: "https://dav.example.com/echo.json", username: "u", password: "p")
        XCTAssertTrue(cfg.isValid)
        XCTAssertEqual(cfg.basicAuthHeader, "Basic " + Data("u:p".utf8).base64EncodedString())

        let bad = WebDAVSyncConfig(urlString: "ftp://dav.example.com/echo.json", username: "", password: "")
        XCTAssertFalse(bad.isValid)
    }
}
