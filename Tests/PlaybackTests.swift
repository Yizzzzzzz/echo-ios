import XCTest
@testable import Echo

final class PlaybackTests: XCTestCase {
    private func song(_ id: String) -> Song {
        Song(platform: .netease, platformId: id, title: id, artist: "A",
             album: nil, coverURL: nil, duration: 120, raw: [:])
    }

    func testModesAndEndOfQueue() {
        var mode = PlayMode.sequence
        for expected in [PlayMode.shuffle, .repeatOne, .sequence] {
            mode.cycle()
            XCTAssertEqual(mode, expected)
        }
        XCTAssertEqual(PlayMode.migrated(rawValue: "repeatAll"), .sequence)
        XCTAssertEqual(PlayMode.migrated(rawValue: "sequence"), .sequence)
        XCTAssertEqual(PlayMode.migrated(rawValue: "shuffle"), .shuffle)
        XCTAssertEqual(PlayMode.migrated(rawValue: "repeatOne"), .repeatOne)
        XCTAssertEqual(PlayMode.migrated(rawValue: nil), .sequence)

        let queue = [song("a"), song("b"), song("c")]
        let excluded: Set<String> = [queue[1].id]
        XCTAssertEqual(playbackSuccessor(in: queue, current: 0, mode: .sequence, excluding: excluded), 2)
        XCTAssertEqual(playbackSuccessor(in: queue, current: 2, mode: .sequence, excluding: excluded), 0)
        XCTAssertTrue(hasPlayableAfter(in: queue, current: 0, excluding: excluded))
        XCTAssertFalse(hasPlayableAfter(in: queue, current: 2, excluding: excluded))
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
        XCTAssertEqual(SleepTimer.endOfQueue.afterNaturalEnd, .endOfQueue)
        XCTAssertEqual(SleepTimer.endOfQueue.volume(at: now), 1)
        XCTAssertEqual(SleepTimer.tracks(100).afterNaturalEnd, .tracks(99))
    }

    func testYRCAbsoluteTimestampsWhitespaceAndProgress() throws {
        let lines = LyricsClient.parseYRC("""
        {"t":0}
        [3200,500](3200,500,0)后
        [1000,900](1000,500,0)🎧 (1500,400,0)词
        [2000,500]bad
        """)
        XCTAssertEqual(lines.map(\.id), [0, 1, 2])
        XCTAssertEqual(lines.map(\.text), ["🎧 词", "bad", "后"])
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

extension PlaybackTests {
    func testYRCTimingStableOrderAndLegacyLine() throws {
        let lines = LyricsClient.parseYRC("""
        [3000,100]last
        [1000, 900](1000, 100, -1)A(1100,100,0) (1200,100,0)(1300,200,0)B(c)
        [1000,200]same
        [1500,100]
        [1700,100](1700,100,0)
        [1800,100](1800,100,0)  (1900,1,0)
        """)
        XCTAssertEqual(lines.map(\.text), ["A B(c)", "same", "last"])
        XCTAssertEqual(lines.map(\.id), [0, 1, 2])
        let first = try XCTUnwrap(lines.first)
        XCTAssertEqual(first.words.map(\.text), ["A", " ", "B(c)"])
        XCTAssertEqual(first.endTime, 1.9)
        XCTAssertEqual(first.words.last?.endTime, 1.5)
        let merged = LyricsClient.mergeTracks(base: lines, translationLRC: "[00:01]translated", romanizationLRC: "")
        XCTAssertEqual(merged.first?.endTime, first.endTime)
        let legacy = Data(#"{"id":0,"time":1,"text":"old","words":[]}"#.utf8)
        XCTAssertNil(try JSONDecoder().decode(LyricLine.self, from: legacy).endTime)
    }

    func testKRCEncryptedFixture() throws {
        let encrypted = "a3JjMTjbRPmffPcHSbLeEYXdkTspnWc6Mn+FYABlmq3r7xoI5Qx2G+xylVrp4IIzcidv5QmYx9FgtD/+nFJXk0JNn4hT1Lg1rfdGyqNT9atiYA3DW3cWep7KWTXqpLaarOnxCE8oz1LQX717KsUz2sufcWwN4J320ZovnkTj+CfL2zEOmw8Q9ycRpXe/ovaJ+lAqrRM68fDIofMklK1VOV1Hzj8ZZzbqah724w2VMaTdG220KfnNpnQFQD63qHIrUNX5g29G4Xm3MVgLuWoZIJkVre6Z77eKIC+4OYK3B9Gw7YMDjaj/ACSJn9ry5U9C+Hgbrt+9jsSIzHWXsGlk"
        let data = try XCTUnwrap(Data(base64Encoded: encrypted))
        let text = try XCTUnwrap(LyricsClient.decryptKRC(data))
        let lines = LyricsClient.parseKRC(text)
        XCTAssertEqual(lines.map(\.text), ["你好世界", "第二行"])
        let first = try XCTUnwrap(lines.first)
        XCTAssertEqual(first.words.map(\.time), [1, 1.4, 1.8])
        XCTAssertEqual(first.words.map(\.duration), [0.4, 0.4, 1])
        XCTAssertEqual(first.endTime, 2.8)
        XCTAssertEqual(lines.compactMap(\.translation), ["hello world", "second line"])
        XCTAssertNil(LyricsClient.decryptKRC(Data("garbage data".utf8)))
        XCTAssertNil(LyricsClient.decryptKRC(Data("krc1garbage data".utf8)))
    }

    func testKRCTranslationUsesFileOrder() {
        let json = #"{"content":[{"type":1,"lyricContent":["late","ignored",["early"]]},{"type":0,"lyricContent":[["wan"],["ignored"],["zao"]]}]}"#
        let tag = Data(json.utf8).base64EncodedString()
        let lines = LyricsClient.parseKRC("[language:\(tag)]\n[3000,20]plain\n[2500,50]\n[1000,500]<100, 300, -1>word")
        XCTAssertEqual(lines.compactMap(\.translation), ["early", "late"])
        XCTAssertEqual(lines.compactMap(\.romanization), ["zao", "wan"])
        XCTAssertEqual(lines.first?.words.first?.time, 1.1)
    }

    func testKRCWordTextKeepsLiteralAngleBracket() {
        let lines = LyricsClient.parseKRC("[1000,500]<0,200,0>a<b<200,300,0>c<3")
        XCTAssertEqual(lines.first?.words.map(\.text), ["a<b", "c<3"])
        XCTAssertEqual(lines.first?.text, "a<bc<3")
    }

    func testTTMLSpansAndTracks() throws {
        let lines = LyricsClient.parseTTML("""
        <tt xmlns="http://www.w3.org/ns/ttml" xmlns:ttm="http://www.w3.org/ns/ttml#metadata">
          <body><div>
            <p begin="00:00:04.000" dur="1500ms">Plain text</p>
            <p begin="00:01.000" end="3.000s">
              <span begin="1.000s">Hello </span><span ttm:role="x-bg" begin="1.5s">
                <span begin="1500ms" end="2.500s">world</span>
              </span>
              <span ttm:role="x-translation">你
                好</span>
              <span role="x-roman">ni hao</span>
            </p>
          </div></body>
        </tt>
        """)
        XCTAssertEqual(lines.map(\.text), ["Hello world", "Plain text"])
        XCTAssertEqual(lines.map(\.id), [0, 1])
        let first = try XCTUnwrap(lines.first)
        XCTAssertEqual(first.time, 1)
        XCTAssertEqual(first.endTime, 3)
        XCTAssertEqual(first.words.map(\.time), [1, 1.5])
        XCTAssertEqual(first.words.map(\.duration), [0.5, 1])
        XCTAssertEqual(first.translation, "你好")
        XCTAssertEqual(first.romanization, "ni hao")
        XCTAssertEqual(lines.last?.endTime, 5.5)
        XCTAssertEqual(lines.last?.hasWordTiming, false)
    }

    func testTTMLBackgroundTracksDoNotPolluteAndPlainSegmentsKept() throws {
        let lines = LyricsClient.parseTTML("""
        <tt xmlns="http://www.w3.org/ns/ttml" xmlns:ttm="http://www.w3.org/ns/ttml#metadata"><body><div>
          <p begin="1.000s" end="5.000s"><span begin="1.000s" end="2.000s">Hello </span><span ttm:role="x-bg"><span begin="2.000s" end="2.500s">back</span> <span begin="3.000s" end="3.500s">ground</span><span ttm:role="x-translation">背景译</span><span ttm:role="x-roman">bei jing</span></span><span ttm:role="x-translation">你好</span></p>
          <p begin="6.000s" end="9.000s">Intro <span begin="7.000s" end="8.000s">word</span> outro</p>
        </div></body></tt>
        """)
        XCTAssertEqual(lines.map(\.text), ["Hello back ground", "Intro word outro"])
        let first = try XCTUnwrap(lines.first)
        XCTAssertEqual(first.words.map(\.text), ["Hello ", "back ", "ground"])
        XCTAssertEqual(first.translation, "你好")
        XCTAssertNil(first.romanization)
        let second = try XCTUnwrap(lines.last)
        XCTAssertEqual(second.words.map(\.text), ["Intro ", "word", " outro"])
        XCTAssertEqual(second.words.map(\.time), [6, 7, 8])
        XCTAssertEqual(second.words.map(\.duration), [1, 1, 1])
    }

    func testAMLLMatchingAndDuration() throws {
        let requested = song("Song")
        func score(_ title: String, _ artist: String, ids: [String] = []) throws -> Int {
            let candidate = try XCTUnwrap(AmllCandidate(["file": "demo.ttml", "title": title,
                                                        "artist": artist, "ncmIds": ids]))
            return candidate.matchScore(for: requested)
        }
        XCTAssertEqual(try score("Ｓｏｎｇ", "A"), 145)
        XCTAssertEqual(try score("Song", "B"), 0)
        XCTAssertLessThan(try score("Unrelated", "A"), 70)
        XCTAssertGreaterThan(try score("Other", "B", ids: ["Song"]), 145)
        XCTAssertNil(AmllCandidate(["file": "../bad.ttml"]))
        // 子串误命中：短串 <2 字或长度比 <0.5 不给子串/前缀分。
        func score(requestedTitle: String, candidateTitle: String) throws -> Int {
            let candidate = try XCTUnwrap(AmllCandidate(["file": "demo.ttml", "title": candidateTitle,
                                                        "artist": "A"]))
            return candidate.matchScore(for: song(requestedTitle))
        }
        XCTAssertLessThan(try score(requestedTitle: "Love", candidateTitle: "Love Story"), 70)
        XCTAssertLessThan(try score(requestedTitle: "爱", candidateTitle: "爱你"), 70)
        XCTAssertGreaterThanOrEqual(try score(requestedTitle: "Love Story", candidateTitle: "Love Storyy"), 70)
        // 版本词只在候选出现时否决；请求本身带版本词则可匹配。
        XCTAssertLessThan(try score("Song Live", "A"), 70)
        XCTAssertLessThan(try score("Song Remix", "A"), 70)
        XCTAssertLessThan(try score("Song Instrumental", "A"), 70)
        XCTAssertLessThan(try score(requestedTitle: "歌", candidateTitle: "歌伴奏"), 70)
        XCTAssertEqual(try score(requestedTitle: "Song Live", candidateTitle: "Song Live"), 145)
        // 负差（长尾奏）按比例放宽，正差保持严格。
        XCTAssertTrue(LyricsClient.amllDurationCompatible(expected: 120, candidate: 90))
        XCTAssertTrue(LyricsClient.amllDurationCompatible(expected: 120, candidate: 89))
        XCTAssertTrue(LyricsClient.amllDurationCompatible(expected: 120, candidate: 60))
        XCTAssertFalse(LyricsClient.amllDurationCompatible(expected: 120, candidate: 59))
        XCTAssertTrue(LyricsClient.amllDurationCompatible(expected: 300, candidate: 160))
        XCTAssertFalse(LyricsClient.amllDurationCompatible(expected: 300, candidate: 140))
        XCTAssertTrue(LyricsClient.amllDurationCompatible(expected: 120, candidate: 132))
        XCTAssertFalse(LyricsClient.amllDurationCompatible(expected: 120, candidate: 133))
        XCTAssertFalse(LyricsClient.amllDurationCompatible(expected: 120, candidate: 200))
        XCTAssertTrue(LyricsClient.amllDurationCompatible(expected: nil, candidate: 200))
    }

    func testWordFirstSelectionAndTrackMerge() throws {
        let native = LyricFetchResult(lines: LyricsClient.parseDualLRC("[00:01.40]Hi\n[00:01.40]你好\n[00:01.40]ni hao"),
                                      sourceKey: .qq, sourceLabel: "QQ音乐")
        let timed = LyricsClient.parseYRC("[1000,500](1000,500,0)Hello")
        let amll = LyricFetchResult(lines: timed, sourceKey: .amll, sourceLabel: "AMLL")
        let result = try XCTUnwrap(LyricsClient.chooseWordFirst(native: native, amll: amll))
        XCTAssertEqual(result.sourceKey, .amll)
        XCTAssertEqual(result.lines.first?.translation, "你好")
        XCTAssertEqual(result.lines.first?.romanization, "ni hao")
        XCTAssertEqual(result.lines.first?.endTime, 1.5)
        XCTAssertEqual(result.lines.first?.words, timed.first?.words)
        let yrc = LyricFetchResult(lines: timed, sourceKey: .netease, sourceLabel: "网易云")
        let plain = LyricFetchResult(lines: native.lines, sourceKey: .amll, sourceLabel: "AMLL")
        XCTAssertEqual(LyricsClient.chooseWordFirst(native: yrc, amll: plain)?.sourceKey, .netease)
        XCTAssertEqual(LyricsClient.chooseWordFirst(native: yrc, amll: nil)?.sourceKey, .netease)
        // 原生已有逐字且未指定 AMLL 时用原生；指定 AMLL 时才用 AMLL。
        XCTAssertEqual(LyricsClient.chooseWordFirst(native: yrc, amll: amll)?.sourceKey, .netease)
        XCTAssertEqual(LyricsClient.chooseWordFirst(native: yrc, amll: amll, forceAMLL: true)?.sourceKey, .amll)
        // 原生逐字缺译文时借 AMLL 补，来源仍是原生。
        let amllWithTranslation = LyricFetchResult(
            lines: LyricsClient.mergeTracks(base: timed, translationLRC: "[00:01]你好", romanizationLRC: "[00:01]ni hao"),
            sourceKey: .amll, sourceLabel: "AMLL")
        let filled = try XCTUnwrap(LyricsClient.chooseWordFirst(native: yrc, amll: amllWithTranslation))
        XCTAssertEqual(filled.sourceKey, .netease)
        XCTAssertEqual(filled.lines.first?.translation, "你好")
        XCTAssertEqual(filled.lines.first?.romanization, "ni hao")
        XCTAssertNil(LyricsClient.chooseWordFirst(native: nil, amll: nil))
        // needsTracks：任一行有译文就不等；只有音译仍要等译文。
        XCTAssertFalse(LyricsClient.needsTracks(filled.lines))
        XCTAssertTrue(LyricsClient.needsTracks(timed))
        let romanOnly = LyricsClient.mergeTracks(base: timed, translationLRC: "", romanizationLRC: "[00:01]ni hao")
        XCTAssertTrue(LyricsClient.needsTracks(romanOnly))
    }

    func testEnhancedLRCTimesAndText() throws {
        let text = "[00:01.00]<00:01.00>Hello <00:01.50>world\n[00:03.00]next"
        for lines in [LyricsClient.lineLyrics(text), LyricsClient.parseDualLRC(text)] {
            XCTAssertEqual(lines.map(\.text), ["Hello world", "next"])
            let first = try XCTUnwrap(lines.first)
            XCTAssertEqual(first.words.map(\.text), ["Hello ", "world"])
            XCTAssertEqual(first.words.map(\.time), [1, 1.5])
            XCTAssertEqual(first.words.map(\.duration), [0.5, 1.5])
        }
        // 行内 [mm:ss] 不是逐字时间，只认 <mm:ss>。
        let mixed = LyricsClient.lineLyrics("[00:01]A<00:02>B[00:03]C")
        XCTAssertEqual(mixed.first?.text, "AB[00:03]C")
        XCTAssertEqual(mixed.first?.words.map(\.text), ["A", "B[00:03]C"])
        XCTAssertEqual(mixed.first?.words.map(\.duration), [1, 0])
    }

    func testLyricsCacheSeparatesModesAndExpiresMisses() {
        let cache = LyricsCache()
        let key = LyricsCache.Key(song: song("a"), source: .kugou, preferWords: true)
        let now = Date()
        cache.store(nil, for: key, now: now)
        XCTAssertNotNil(cache.lookup(key, now: now.addingTimeInterval(119)))
        XCTAssertNil(cache.lookup(key, now: now.addingTimeInterval(120)))
        XCTAssertNil(cache.lookup(.init(song: song("a"), source: .kugou, preferWords: false)))
        XCTAssertNil(cache.lookup(.init(song: song("a"), source: .amll, preferWords: true)))
        // 逐字模式只拿到行歌词：5 分钟后过期重试，不再永久命中。
        let result = LyricFetchResult(lines: LyricsClient.lineLyrics("[00:01]a"), sourceKey: .kugou, sourceLabel: "酷狗")
        cache.store(result, for: key, now: now)
        XCTAssertEqual(cache.lookup(key, now: now.addingTimeInterval(299))?.result?.lines, result.lines)
        XCTAssertNil(cache.lookup(key, now: now.addingTimeInterval(999)))
    }

    func testLyricsCacheWordResultLongTTLAndStoreOverwrites() {
        let cache = LyricsCache()
        let key = LyricsCache.Key(song: song("a"), source: .netease, preferWords: true)
        let now = Date()
        let lineResult = LyricFetchResult(lines: LyricsClient.lineLyrics("[00:01]a"),
                                          sourceKey: .netease, sourceLabel: "网易云")
        let wordResult = LyricFetchResult(lines: LyricsClient.parseYRC("[1000,500](1000,500,0)a"),
                                          sourceKey: .netease, sourceLabel: "网易云")
        cache.store(lineResult, for: key, now: now)
        // store 覆盖并刷新：新条目从覆盖时刻起算 6 小时。
        cache.store(wordResult, for: key, now: now.addingTimeInterval(200))
        XCTAssertEqual(cache.lookup(key, now: now.addingTimeInterval(999))?.result?.lines, wordResult.lines)
        XCTAssertNotNil(cache.lookup(key, now: now.addingTimeInterval(200 + 6 * 60 * 60 - 1)))
        XCTAssertNil(cache.lookup(key, now: now.addingTimeInterval(200 + 6 * 60 * 60)))
        // 酷狗 hash 不同视为不同条目。
        func kugou(_ hash: String) -> Song {
            Song(platform: .kugou, platformId: "a", title: "a", artist: "A",
                 album: nil, coverURL: nil, duration: 120, raw: ["hash": hash])
        }
        let hashKey = LyricsCache.Key(song: kugou("h1"), source: .kugou, preferWords: true)
        cache.store(wordResult, for: hashKey, now: now)
        XCTAssertNotNil(cache.lookup(hashKey, now: now))
        XCTAssertNil(cache.lookup(.init(song: kugou("h2"), source: .kugou, preferWords: true), now: now))
    }

    func testFilterCreditLinesRenumbersIDs() {
        let lines = LyricsClient.lineLyrics("[00:01]作词：某人\n[00:02]hello\n[00:03]作曲：某人\n[00:04]world")
        let filtered = LyricsClient.filterCreditLines(lines, enabled: true)
        XCTAssertEqual(filtered.map(\.text), ["hello", "world"])
        XCTAssertEqual(filtered.map(\.id), [0, 1])
        XCTAssertEqual(LyricsClient.filterCreditLines(lines, enabled: false).map(\.id), [0, 1, 2, 3])
    }
}
