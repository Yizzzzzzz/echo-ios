import XCTest
@testable import Echo

final class PlaybackTests: XCTestCase {
    private func song(_ id: String) -> Song {
        Song(platform: .netease, platformId: id, title: id, artist: "A",
             album: nil, coverURL: nil, duration: 120, raw: [:])
    }

    func testModesAndEndOfQueue() {
        var mode = PlayMode.sequence
        for expected in [PlayMode.repeatAll, .shuffle, .repeatOne, .sequence] {
            mode.cycle()
            XCTAssertEqual(mode, expected)
        }
        let queue = [song("a"), song("b"), song("c")]
        let excluded: Set<String> = [queue[1].id]
        XCTAssertEqual(playbackSuccessor(in: queue, current: 0, mode: .sequence, excluding: excluded), 2)
        XCTAssertNil(playbackSuccessor(in: queue, current: 2, mode: .sequence, excluding: excluded))
        XCTAssertEqual(playbackSuccessor(in: queue, current: 2, mode: .repeatAll, excluding: excluded), 0)
    }

    func testShuffleAvoidsCurrentAndDislikes() {
        let a = song("a"), b = song("b"), c = song("c")
        XCTAssertEqual(playbackSuccessor(in: [a, b, c], current: 0, mode: .shuffle, excluding: [b.id]), 2)
        XCTAssertNil(playbackSuccessor(in: [a, b], current: 0, mode: .shuffle, excluding: [b.id]))
        XCTAssertNil(playbackSuccessor(in: [a], current: 0, mode: .shuffle, excluding: []))
    }

    func testHistoryUsesIDsAndSkipsRemovedAndDislikedSongs() {
        let a = song("a"), b = song("b"), c = song("c"), d = song("d")
        var history = ShuffleHistory()
        for track in [a, b, c, d] { history.remember(track.id) }
        let queue = [b, a, c]
        XCTAssertEqual(history.previous(in: queue, current: a.id, excluding: [c.id]), 0)
        XCTAssertEqual(history.previous(in: queue, current: b.id, excluding: [c.id]), 1)
        XCTAssertNil(history.previous(in: queue, current: a.id, excluding: []))
    }

    func testCursorSurvivesReorderAndRejectsMissingTrack() throws {
        let a = song("a"), b = song("b")
        let cursor = PlaybackCursor(songID: a.id, seconds: 24.75)
        let data = try JSONEncoder().encode(cursor)
        let decoded = try JSONDecoder().decode(PlaybackCursor.self, from: data)
        let result = try XCTUnwrap(decoded.restored(in: [b, a]))
        XCTAssertEqual(result.index, 1)
        XCTAssertEqual(result.time, 24.75)
        XCTAssertNil(decoded.restored(in: [b]))
        XCTAssertEqual(PlaybackCursor(songID: b.id, seconds: -9).restored(in: [b])?.time, 0)
    }

    func testDeadlineFadeAndTrackCountdown() {
        let now = Date(timeIntervalSince1970: 100)
        let timer = SleepTimer.deadline(now.addingTimeInterval(10))
        XCTAssertEqual(timer.volume(at: now), 1)
        XCTAssertEqual(timer.volume(at: now.addingTimeInterval(7.5)), 0.5)
        XCTAssertEqual(timer.volume(at: now.addingTimeInterval(10)), 0)
        XCTAssertEqual(timer.volume(at: now.addingTimeInterval(40)), 0)
        XCTAssertEqual(timer.afterNaturalEnd, timer)
        XCTAssertEqual(SleepTimer.tracks(2).afterNaturalEnd, .tracks(1))
        XCTAssertNil(SleepTimer.tracks(1).afterNaturalEnd)
    }

    func testYRCAbsoluteTimestampsWhitespaceAndProgress() throws {
        let lines = LyricsClient.parseYRC("""
        {"t":0}
        [3200,500](3200,500,0)后
        [1000,900](1000,500,0)🎧 (1500,400,0)词
        [2000,500]bad
        """)
        XCTAssertEqual(lines.map(\.id), [0, 1])
        XCTAssertEqual(lines.map(\.text), ["🎧 词", "后"])
        let word = try XCTUnwrap(lines.first?.words.first)
        XCTAssertEqual(word.time, 1)
        XCTAssertEqual(word.progress(at: 0), 0)
        XCTAssertEqual(word.progress(at: 1.25), 0.5)
        XCTAssertEqual(word.progress(at: 2), 1)
        XCTAssertTrue(LyricsClient.parseYRC("[00:01]line").isEmpty)
    }

    func testOffsetUsesSameBoundaryForSeekAndHighlight() throws {
        let lines = LyricsClient.parseYRC("[1000,900](1000,900,0)一\n[2000,100](2000,100,0)二")
        let last = try XCTUnwrap(lines.last)
        for offset in [-0.2, 0.0, 0.3] {
            let target = last.seekTime(offset: offset)
            XCTAssertEqual(target, 2 + offset, accuracy: 0.0001)
            XCTAssertEqual(LyricLine.activeIndex(in: lines, at: target - 0.01, offset: offset), 0)
            XCTAssertEqual(LyricLine.activeIndex(in: lines, at: target, offset: offset), 1)
        }
        XCTAssertNil(LyricLine.activeIndex(in: lines, at: 1, offset: 0.1))
        XCTAssertEqual(last.seekTime(offset: -3), 0)
    }

    @MainActor
    func testNoCustomSourcePlaybackPrompt() {
        let resErr = URLError(.resourceUnavailable)
        let noSource = AudioPlayerManager.playbackFailureMessage(
            error: resErr,
            isResolutionFailure: true,
            hasCustomSources: false
        )
        XCTAssertTrue(noSource.shouldPromptImportSource)
        XCTAssertEqual(noSource.errorMessage, AudioPlayerManager.noCustomSourcePrompt)
        XCTAssertTrue(noSource.errorMessage.contains("自定义音源"))
        XCTAssertFalse(noSource.errorMessage.contains("LX"))

        let withSource = AudioPlayerManager.playbackFailureMessage(
            error: resErr,
            isResolutionFailure: true,
            hasCustomSources: true
        )
        XCTAssertFalse(withSource.shouldPromptImportSource)
        XCTAssertEqual(withSource.errorMessage, AudioPlayerManager.genericPlaybackFailureMessage)

        let rawEnglishErr = NSError(
            domain: NSURLErrorDomain,
            code: NSURLErrorNoPermissionsToReadFile,
            userInfo: [NSLocalizedDescriptionKey: "You do not have permission to access the requested resource"]
        )
        let nonResolution = AudioPlayerManager.playbackFailureMessage(
            error: rawEnglishErr,
            isResolutionFailure: false,
            hasCustomSources: false
        )
        XCTAssertFalse(nonResolution.shouldPromptImportSource)
        XCTAssertEqual(nonResolution.errorMessage, AudioPlayerManager.genericPlaybackFailureMessage)
        XCTAssertFalse(nonResolution.errorMessage.contains("permission"))
    }

    func testBiliStreamPolicyHeadersAndHostMatching() throws {
        let biliURL = try XCTUnwrap(URL(string: "https://upos-sz-mirrorcos.bilivideo.com/upgcxcode/01/audio.m4s"))
        let headers = BiliStreamPolicy.playbackHeaders(for: biliURL, cookie: "SESSDATA=abc; bili_jct=xyz")
        XCTAssertEqual(headers["Referer"], "https://www.bilibili.com")
        XCTAssertEqual(headers["Origin"], "https://www.bilibili.com")
        XCTAssertEqual(headers["User-Agent"], BiliStreamPolicy.userAgent)
        XCTAssertEqual(headers["Cookie"], "SESSDATA=abc; bili_jct=xyz")

        let httpBiliURL = try XCTUnwrap(URL(string: "http://upos-sz-mirrorcos.bilivideo.com/audio.m4s"))
        let httpHeaders = BiliStreamPolicy.playbackHeaders(for: httpBiliURL, cookie: "SESSDATA=abc")
        XCTAssertEqual(httpHeaders["Referer"], "https://www.bilibili.com")
        XCTAssertNil(httpHeaders["Cookie"])

        let akamaiURL = try XCTUnwrap(URL(string: "https://upos-hz-mirrorakam.akamaized.net/audio.m4s"))
        let akamaiHeaders = BiliStreamPolicy.playbackHeaders(for: akamaiURL, cookie: "SESSDATA=abc")
        XCTAssertEqual(akamaiHeaders["Referer"], "https://www.bilibili.com")
        XCTAssertNil(akamaiHeaders["Cookie"])

        let nonBiliURL = try XCTUnwrap(URL(string: "https://m701.music.126.net/song.mp3"))
        XCTAssertTrue(BiliStreamPolicy.playbackHeaders(for: nonBiliURL, cookie: "SESSDATA=abc").isEmpty)
    }

    func testBiliStreamPolicyPrioritizeURLs() {
        let prioritized = BiliStreamPolicy.prioritizeStreamURLs(
            primary: "https://edge.mountaintoys.cn/a.m4s",
            backups: [
                "https://cdn.bilivideo.cn/b.m4s",
                "https://upos-sz-mirror.bilivideo.com/c.m4s",
                "https://edge.mountaintoys.cn/a.m4s"
            ]
        )
        XCTAssertEqual(prioritized.map(\.absoluteString), [
            "https://upos-sz-mirror.bilivideo.com/c.m4s",
            "https://cdn.bilivideo.cn/b.m4s",
            "https://edge.mountaintoys.cn/a.m4s"
        ])
    }

    @MainActor
    func testAssetOptionsInjectsBiliHeaders() throws {
        let biliURL = try XCTUnwrap(URL(string: "https://upos-sz-mirror.bilivideo.com/a.m4s"))
        let options = AudioPlayerManager.assetOptions(for: biliURL, headers: [:], biliCookie: "SESSDATA=1")
        let headerFields = options?["AVURLAssetHTTPHeaderFieldsKey"] as? [String: String]
        XCTAssertEqual(headerFields?["Referer"], "https://www.bilibili.com")
        XCTAssertEqual(headerFields?["Cookie"], "SESSDATA=1")

        let plainURL = try XCTUnwrap(URL(string: "https://example.com/a.mp3"))
        XCTAssertNil(AudioPlayerManager.assetOptions(for: plainURL, headers: [:], biliCookie: "SESSDATA=1"))

        let leakedCookieOptions = AudioPlayerManager.assetOptions(
            for: plainURL,
            headers: ["Referer": "https://www.bilibili.com", "Cookie": "SESSDATA=1", "cookie": "SESSDATA=2"],
            biliCookie: "SESSDATA=3"
        )
        let leakedHeaders = leakedCookieOptions?["AVURLAssetHTTPHeaderFieldsKey"] as? [String: String]
        XCTAssertEqual(leakedHeaders?["Referer"], "https://www.bilibili.com")
        XCTAssertNil(leakedHeaders?["Cookie"])
        XCTAssertNil(leakedHeaders?["cookie"])

        let akamaiURL = try XCTUnwrap(URL(string: "https://upos-hz-mirrorakam.akamaized.net/a.m4s"))
        let akamaiOptions = AudioPlayerManager.assetOptions(
            for: akamaiURL,
            headers: ["Cookie": "SESSDATA=1"],
            biliCookie: "SESSDATA=1"
        )
        let akamaiHeaders = akamaiOptions?["AVURLAssetHTTPHeaderFieldsKey"] as? [String: String]
        XCTAssertEqual(akamaiHeaders?["Referer"], "https://www.bilibili.com")
        XCTAssertNil(akamaiHeaders?["Cookie"])
    }

    func testPlaybackExcludesFailedCandidatesAndDuplicateURLs() throws {
        var attempts = PlaybackAttempts()
        let url = try XCTUnwrap(URL(string: "https://cdn.example.com/a"))
        let first = ResolvedAudio(url: url, sourceName: "同名音源")
        let refreshed = ResolvedAudio(url: url.appendingPathComponent("new"), sourceName: "同名音源")
        attempts.record(try XCTUnwrap(attempts.accept(first, id: "direct:1")))
        XCTAssertNil(attempts.accept(refreshed, id: "direct:1"))
        XCTAssertNil(attempts.accept(first, id: "script:1"))
        let second = try XCTUnwrap(attempts.accept(refreshed, id: "script:1"))
        attempts.record(second)
        XCTAssertNil(attempts.accept(refreshed, id: "script:2"))
        XCTAssertEqual(attempts.candidates.count, 2)
        XCTAssertNotNil(PlaybackAttempts().accept(first, id: "direct:1"))
    }

    func testPlaybackStopsEvenIfSearchKeepsChangingIDs() throws {
        var attempts = PlaybackAttempts(scriptCount: 1)
        for n in 0..<100 {
            let url = try XCTUnwrap(URL(string: "https://cdn.example.com/\(n)"))
            let audio = ResolvedAudio(url: url, sourceName: "源")
            guard let next = attempts.accept(audio, id: "script:\(n)") else { break }
            attempts.record(next)
        }
        XCTAssertTrue(attempts.exhausted)
        XCTAssertLessThan(attempts.urls.count, 100)
    }

    func testShortPlaybackPrompts() {
        XCTAssertTrue(isShortPlaybackPrompt(expected: 60, actual: 15))
        XCTAssertFalse(isShortPlaybackPrompt(expected: 60, actual: 0))
        XCTAssertFalse(isShortPlaybackPrompt(expected: 59, actual: 12))
        XCTAssertFalse(isShortPlaybackPrompt(expected: 200, actual: 16))
    }

    func testPlaybackGraceWindows() {
        XCTAssertFalse(PlaybackPriority.direct.shouldWait(directPending: false, exactPending: true, elapsedMS: 0))
        XCTAssertTrue(PlaybackPriority.alternate.shouldWait(directPending: false, exactPending: true, elapsedMS: 399))
        XCTAssertFalse(PlaybackPriority.alternate.shouldWait(directPending: false, exactPending: true, elapsedMS: 400))
        XCTAssertTrue(PlaybackPriority.exact.shouldWait(directPending: true, exactPending: false, elapsedMS: 649))
        XCTAssertFalse(PlaybackPriority.exact.shouldWait(directPending: true, exactPending: false, elapsedMS: 650))
        XCTAssertFalse(PlaybackPriority.exact.shouldWait(directPending: false, exactPending: true, elapsedMS: 0))
    }

    func testAudioCacheKeyUnifiedIdentity() {
        let netease = Song(
            platform: .netease, platformId: "186016", title: "晴天", artist: "周杰伦",
            album: nil, coverURL: nil, duration: 269, raw: [:]
        )
        let qq = Song(
            platform: .qq, platformId: "0039MnYb0qxYhV", title: " 晴天 ", artist: "周杰伦",
            album: nil, coverURL: nil, duration: 269, raw: [:]
        )
        let other = Song(
            platform: .kugou, platformId: "999", title: "稻香", artist: "周杰伦",
            album: nil, coverURL: nil, duration: 223, raw: [:]
        )
        let untitled = Song(
            platform: .netease, platformId: "404", title: "   ", artist: "周杰伦",
            album: nil, coverURL: nil, duration: nil, raw: [:]
        )

        XCTAssertEqual(AudioCacheKey.identityKey(for: netease), AudioCacheKey.identityKey(for: qq))
        XCTAssertNotEqual(AudioCacheKey.identityKey(for: netease), AudioCacheKey.identityKey(for: other))
        XCTAssertEqual(AudioCacheKey.identityKey(for: untitled), untitled.id)
    }

    func testCacheEffectiveDownloadHeadersAndCustomScheme() throws {
        let cdnURL = try XCTUnwrap(URL(string: "https://cdn.example.com/track.mp3"))
        let headers = CacheStore.effectiveDownloadHeaders(
            for: cdnURL,
            baseHeaders: [
                "Referer": "https://music.example.com",
                "User-Agent": "Echo/1.0",
                "Origin": "https://music.example.com",
                "Cookie": "sid=123"
            ]
        )
        XCTAssertEqual(headers["Referer"], "https://music.example.com")
        XCTAssertEqual(headers["User-Agent"], "Echo/1.0")
        XCTAssertEqual(headers["Origin"], "https://music.example.com")
        XCTAssertEqual(headers["Cookie"], "sid=123")

        let custom = try XCTUnwrap(CachingResourceLoaderDelegate.customURL(from: cdnURL))
        XCTAssertEqual(custom.scheme, "echo-cache-https")
        XCTAssertEqual(CachingResourceLoaderDelegate.originalURL(from: custom), cdnURL)
        XCTAssertNil(CachingResourceLoaderDelegate.customURL(from: URL(fileURLWithPath: "/tmp/a.mp3")))
    }

    func testCoverImageCacheStoreReadSizeAndClear() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("EchoCoverCacheTest-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let cache = CoverImageCache(directory: tempDir)
        let url = try XCTUnwrap(URL(string: "https://example.com/cover.png"))
        // Minimal valid 1x1 PNG
        let pngBase64 = "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8/5+hHgAHggJ/PchI7wAAAABJRU5ErkJggg=="
        let pngData = try XCTUnwrap(Data(base64Encoded: pngBase64))

        XCTAssertNil(cache.cachedImage(for: url))
        XCTAssertNotNil(cache.store(pngData, for: url))
        XCTAssertNotNil(cache.cachedImage(for: url))
        XCTAssertGreaterThan(cache.totalSize(), 0)

        cache.clearAll()
        XCTAssertEqual(cache.totalSize(), 0)
        XCTAssertNil(cache.cachedImage(for: url))
    }
}
