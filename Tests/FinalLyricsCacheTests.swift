import XCTest
@testable import Echo

final class FinalLyricsCacheTests: XCTestCase {
    private let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    private let song = Song(platform: .qq, platformId: "42", title: "Song", artist: "Artist",
                            album: nil, coverURL: nil, duration: 180, raw: [:])
    private let plain = LyricFetchResult(
        lines: [LyricLine(id: 0, time: 1.25, text: "行", words: [], translation: "line")],
        sourceKey: .qq, sourceLabel: "QQ"
    )
    private let timed = LyricFetchResult(
        lines: [LyricLine(id: 0, time: 1.25, text: "词",
                          words: [LyricWord(time: 1.3, duration: 0.4, text: "词")])],
        sourceKey: .netease, sourceLabel: "网易云"
    )

    override func tearDown() {
        try? FileManager.default.removeItem(at: directory)
        super.tearDown()
    }

    private func key(_ id: String? = nil, words: Bool = true,
                     preferred: LyricSourcePreference = .qq) -> FinalLyricsCache.Key {
        .init(songID: id ?? song.id, preferWords: words, preferred: preferred)
    }

    func testKeySeparatesSongModeSourceAndSchemaOnDisk() {
        let cache = FinalLyricsCache(directory: directory)
        let variants = [key("qq:43"), key(words: false), key(preferred: .auto),
                        .init(songID: song.id, preferWords: true, preferred: .qq,
                              version: FinalLyricsCache.schemaVersion + 1)]
        cache.store(timed, for: key())
        for other in variants {
            XCTAssertNotEqual(key(), other)
            XCTAssertNil(cache.lookup(other))
            cache.store(plain, for: other)
        }
        let reloaded = FinalLyricsCache(directory: directory)
        XCTAssertEqual(reloaded.lookup(key()), timed)
        for other in variants { XCTAssertEqual(reloaded.lookup(other), plain) }
    }

    func testLRUEvictsWholeSongAfter500DistinctSongs() throws {
        let cache = FinalLyricsCache(directory: directory)
        cache.store(timed, for: key("qq:0", preferred: .netease))
        cache.store(timed, for: key("qq:1", preferred: .netease))
        for index in 0..<500 { cache.store(plain, for: key("qq:\(index)")) }
        XCTAssertEqual(cache.lookup(key("qq:0")), plain)
        cache.store(plain, for: key("qq:500"))
        let reloaded = FinalLyricsCache(directory: directory)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: directory.path).count, 500)
        XCTAssertNil(reloaded.lookup(key("qq:1")))
        XCTAssertNil(reloaded.lookup(key("qq:1", preferred: .netease)))
        XCTAssertEqual(reloaded.lookup(key("qq:0", preferred: .netease)), timed)
        XCTAssertEqual(reloaded.lookup(key("qq:500")), plain)
        reloaded.clearAll()
        XCTAssertNil(reloaded.lookup(key("qq:500")))
    }

    func testRoundTripKeepsRawLineAndWordTimesAcrossPlaybackOffsets() throws {
        let cache = FinalLyricsCache(directory: directory)
        XCTAssertEqual(timed.lines[0].seekTime(offset: 0.6), 1.85)
        cache.store(timed, for: key())
        let reloaded = FinalLyricsCache(directory: directory)
        let hit = try XCTUnwrap(reloaded.lookup(key()))
        XCTAssertEqual(hit, timed)
        XCTAssertEqual(hit.lines[0].time, 1.25)
        XCTAssertEqual(hit.lines[0].words[0].time, 1.3)
        XCTAssertEqual(hit.lines[0].seekTime(offset: -0.25), 1)
    }

    func testRefreshBypassesWithoutErasingHitAndEmptyDoesNotReplaceIt() {
        let cache = FinalLyricsCache(directory: directory)
        let empty = LyricFetchResult(lines: [], sourceKey: nil, sourceLabel: "无歌词")
        cache.store(empty, for: key())
        XCTAssertNil(cache.lookup(key()))
        cache.store(plain, for: key())
        XCTAssertNil(cache.lookup(key(), forceRefresh: true))
        cache.store(empty, for: key())
        XCTAssertEqual(cache.lookup(key()), plain)
        cache.store(timed, for: key())
        XCTAssertEqual(cache.lookup(key()), timed)
        XCTAssertTrue(key().needsWordUpgrade(plain))
        XCTAssertFalse(key(words: false).needsWordUpgrade(plain))
        XCTAssertFalse(key().needsWordUpgrade(timed))
        XCTAssertFalse(key().needsWordUpgrade(empty))
    }

    private func seededClient() -> LyricsClient {
        let cache = LyricsCache()
        for source in LyricSourcePreference.allCases where source != .auto {
            cache.store(source == .qq ? plain : nil, for: .init(song: song, source: source, preferWords: true))
        }
        return LyricsClient(cache: cache, finalCache: FinalLyricsCache(directory: directory))
    }

    @MainActor
    func testFreshAndCachedLinesPreviewBeforeUpgradeAndSatisfiedHitSkipsSources() async throws {
        let client = seededClient()
        var previews: [LyricFetchResult] = []
        let first = try await client.fetchLyrics(song, preferWords: true, sourceOverride: .qq,
                                                 onLineLyrics: { previews.append($0) })
        XCTAssertEqual(first, plain)
        XCTAssertEqual(previews, [plain])
        XCTAssertEqual(client.finalCache?.lookup(key()), plain)

        let wordKey = LyricsCache.Key(song: song, source: .netease, preferWords: true)
        client.cache.store(timed, for: wordKey)
        let upgraded = try await client.fetchLyrics(song, preferWords: true, sourceOverride: .qq,
                                                    onLineLyrics: { previews.append($0) })
        XCTAssertEqual(previews, [plain, plain])
        XCTAssertEqual(upgraded.lines.first?.words, timed.lines.first?.words)
        XCTAssertEqual(upgraded.lines.first?.translation, "line")
        XCTAssertEqual(client.finalCache?.lookup(key()), upgraded)

        client.cache.store(nil, for: wordKey)
        let hit = try await client.fetchLyrics(song, preferWords: true, sourceOverride: .qq,
                                               onLineLyrics: { previews.append($0) })
        XCTAssertEqual(hit, upgraded)
        XCTAssertEqual(previews.count, 2)
    }

    @MainActor
    func testChangingTrackDuringPreviewPreventsUpgradeWrite() async throws {
        let client = seededClient()
        client.finalCache?.store(plain, for: key())
        client.cache.store(timed, for: .init(song: song, source: .netease, preferWords: true))
        let tracker = PlaybackRequestEpoch()
        let epoch = tracker.current
        do {
            _ = try await client.fetchLyrics(
                song, preferWords: true, sourceOverride: .qq,
                isCurrent: { tracker.isCurrent(epoch) },
                onLineLyrics: { _ in tracker.advance() }
            )
            XCTFail("A superseded request must not publish the word result")
        } catch is CancellationError {}
        XCTAssertEqual(client.finalCache?.lookup(key()), plain)
    }

    @MainActor
    func testFreshLinesDisplayBeforeLaterWordSourceWins() async throws {
        let client = seededClient()
        client.cache.store(timed, for: .init(song: song, source: .netease, preferWords: true))
        var preview: LyricFetchResult?
        let upgraded = try await client.fetchLyrics(song, preferWords: true, sourceOverride: .qq,
                                                    onLineLyrics: { preview = $0 })
        XCTAssertEqual(preview, plain)
        XCTAssertEqual(upgraded.sourceKey, .netease)
        XCTAssertEqual(client.finalCache?.lookup(key()), upgraded)
    }

    @MainActor
    func testFailedUpgradePreservesCachedLines() async throws {
        let client = seededClient()
        client.finalCache?.store(plain, for: key())
        client.cache.store(nil, for: .init(song: song, source: .qq, preferWords: true))
        let hit = try await client.fetchLyrics(song, preferWords: true, sourceOverride: .qq)
        XCTAssertEqual(hit, plain)
        XCTAssertEqual(client.finalCache?.lookup(key()), plain)
    }
}
