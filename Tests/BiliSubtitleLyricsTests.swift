import XCTest
@testable import Echo

private func video(_ raw: [String: String] = [:], platform: Platform = .bilibili) -> Song {
    Song(platform: platform, platformId: "BV1234567890", title: "Song", artist: "Artist",
         album: nil, coverURL: nil, duration: 45, raw: raw)
}

private func track(_ language: String, id: String? = nil, type: Int = 0) -> BiliSubtitleTrack {
    BiliSubtitleTrack(["id_str": id ?? language, "type": type, "lan": language,
                       "subtitle_url": "//i0.hdslb.com/sub.json"])!
}

@MainActor
private final class SubtitleFixture: BiliSubtitleAPI {
    var available = [track("zh"), track("en")]
    var failures: Set<String> = []
    var empty: Set<String> = []
    var resolutions = 0
    var lists = 0
    var downloads: [String] = []
    var onList: (() async -> Void)?
    var onDownload: (() async -> Void)?

    func resolve(_ song: Song) async throws -> BiliVideoPart {
        resolutions += 1
        return BiliVideoPart(aid: 12, cid: song.biliCID ?? 34, bvid: song.platformId,
                             page: 1, title: song.title, duration: nil)
    }

    func tracks(_ part: BiliVideoPart, cookie: String) async throws -> [BiliSubtitleTrack] {
        lists += 1
        await onList?()
        return available
    }

    func cues(_ track: BiliSubtitleTrack, part: BiliVideoPart, cookie: String) async throws -> [BiliSubtitleCue] {
        downloads.append(track.id)
        await onDownload?()
        if failures.contains(track.id) { throw URLError(.badServerResponse) }
        if empty.contains(track.id) { return [] }
        return [BiliSubtitleCue(start: 100, end: 300, text: track.id)]
    }
}

final class BiliSubtitleLyricsTests: XCTestCase {
    func testSearchAndResolvedLinkShareFirstPageIdentityButKeepPlaybackCID() async throws {
        let row: JSONObject = ["bvid": "BV1234567890", "title": "Song", "author": "Artist", "duration": "0:45"]
        let search = try XCTUnwrap(SearchClient.parse(.bilibili, [row]).first)
        var withCID = row
        withCID["cid"] = 100
        let searchWithCID = try XCTUnwrap(SearchClient.parse(.bilibili, [withCID]).first)
        let data: JSONObject = ["aid": 12, "title": "Song", "owner": ["name": "Artist"],
                                "pages": [["page": 1, "cid": 100, "duration": 45],
                                          ["page": 2, "cid": 200, "duration": 45]]]
        func linked(_ suffix: String) throws -> Song {
            let link = LinkRecognizer.recognize("https://www.bilibili.com/video/BV1234567890" + suffix)
            guard case .bilibiliVideo(let bvid, let page)? = link else { throw URLError(.badURL) }
            return try XCTUnwrap(SearchClient.parseBiliVideo(data, bvid: bvid, page: page))
        }
        let first = try linked("")
        let second = try linked("?p=2")
        XCTAssertEqual(try linked("?p=1").id, first.id)
        XCTAssertEqual(first.id, "bilibili:BV1234567890")
        XCTAssertEqual(search.id, first.id)
        XCTAssertEqual(searchWithCID.id, first.id)
        XCTAssertEqual(searchWithCID.biliCID, 100)
        XCTAssertEqual(AudioCacheKey.identityKey(for: search), AudioCacheKey.identityKey(for: first))
        XCTAssertEqual(LyricsCache.Key(song: search, source: .qq, preferWords: true),
                       LyricsCache.Key(song: first, source: .qq, preferWords: true))
        XCTAssertEqual(second.id, "bilibili:BV1234567890:cid:200")
        XCTAssertEqual(video(["cid": "200"]).id, second.id)
        XCTAssertNotEqual(video(["p": "2"]).id, first.id)
        let playback = try await SearchClient().biliVideoPart(first)
        let subtitles = try await BiliSubtitleNetwork().resolve(first)
        XCTAssertEqual(playback.cid, 100)
        XCTAssertEqual(subtitles.cid, 100)
        let next = try await BiliSubtitleNetwork().resolve(second)
        XCTAssertEqual(next.cid, 200)
    }

    func testPartIdentityLinkAndStrictCID() throws {
        XCTAssertEqual(LinkRecognizer.recognize("https://www.bilibili.com/video/BV1234567890/?share=1&p=2"),
                       .bilibiliVideo(bvid: "BV1234567890", page: 2))
        let data: JSONObject = ["aid": 12, "bvid": "BV1234567890", "cid": 100,
                                "pages": [["page": 1, "cid": 100, "part": "Intro"],
                                          ["page": 2, "cid": 200, "part": "Song"]]]
        XCTAssertEqual(try BiliVideoPart.select(data, cid: nil, page: 2, title: "").cid, 200)
        XCTAssertEqual(try BiliVideoPart.select(data, cid: 100, page: 2, title: "Song").cid, 100)
        XCTAssertEqual(try BiliVideoPart.select(data, cid: nil, page: nil, title: "Song").cid, 200)
        XCTAssertEqual(try BiliVideoPart.select(data, cid: nil, page: nil, title: "").cid, 100)
        XCTAssertEqual(try BiliVideoPart.select(data, cid: nil, page: nil, title: "", legacyID: 120002).cid, 200)
        XCTAssertThrowsError(try BiliVideoPart.select(data, cid: 999, page: 1, title: "Song"))
        XCTAssertThrowsError(try BiliVideoPart.select(data, cid: nil, page: 9, title: "Song"))
        let first = video(["cid": "100"])
        let second = video(["subAudioId": "200", "p": "2"])
        XCTAssertEqual(video().id, "bilibili:BV1234567890")
        XCTAssertNotEqual(first.id, second.id)
        XCTAssertNotEqual(AudioCacheKey.identityKey(for: first), AudioCacheKey.identityKey(for: second))
        XCTAssertNotEqual(LyricsCache.Key(song: first, source: .qq, preferWords: true),
                          LyricsCache.Key(song: second, source: .qq, preferWords: true))
        XCTAssertEqual(SongShareHelper.publicURL(for: second)?.query, "p=2")
    }

    func testCredentialsAndTrustedURLs() {
        XCTAssertNil(BiliSubtitleNetwork.sessionCookie("DedeUserID=42; SESSDATA=  ; other=x"))
        XCTAssertNil(BiliSubtitleNetwork.sessionCookie("XSESSDATA=secret"))
        XCTAssertNil(BiliSubtitleNetwork.sessionCookie("SESSDATA=a\r\nX: b"))
        XCTAssertEqual(BiliSubtitleNetwork.sessionCookie("a=1; SESSDATA=x==; b=2"), "SESSDATA=x==")
        for bad in ["", "http://hdslb.com.example.org", "//fakebilibili.com", "https://evil.org@i0.hdslb.com",
                    "ftp://hdslb.com", "https://i0.hdslb.com:444", "//bilibili.com@evil.org"] {
            XCTAssertNil(BiliSubtitleTrack.trustedURL(bad), bad)
        }
        for good in ["//aisubtitle.hdslb.com/a", "HTTP://i0.hdslb.com/a", "bilibili.com/a"] {
            XCTAssertEqual(BiliSubtitleTrack.trustedURL(good)?.scheme, "https")
        }
    }

    func testOrderAIAndScripts() {
        let tracks = [track("ai-en"), track("en-US"), track("ai-zh"), track("zh-TW"), track("zh-CN")]
        func order(_ language: String = "", ai: Bool = true) -> [String] {
            BiliSubtitleTrack.candidates(tracks, .init(language: language, allowAI: ai)).map(\.language)
        }
        XCTAssertEqual(order(), ["zh-CN", "zh-TW", "ai-zh", "en-US", "ai-en"])
        XCTAssertEqual(order(" en_gb "), ["en-US", "zh-CN", "zh-TW", "ai-zh", "ai-en"])
        XCTAssertEqual(order("zh-Hant").first, "zh-TW")
        XCTAssertEqual(order(ai: false), ["zh-CN", "zh-TW", "en-US"])
        XCTAssertEqual(order("AI-ZH", ai: false), ["ai-zh", "zh-CN", "zh-TW", "en-US"])
        XCTAssertTrue(track("zh_SG").matches(.init(language: "zh-Hans")))
        XCTAssertTrue(track("zh-HK").matches(.init(language: "zh-MO")))
        XCTAssertFalse(track("zh-Hant").matches(.init(language: "zh-CN")))
        XCTAssertFalse(track("ai-zh-CN").matches(.init(language: "ai-zh")))
        XCTAssertFalse(track("zh-CN").matches(.init(language: "ai-zh")))
        let typed = track("zh-CN", id: "ai", type: 1)
        XCTAssertEqual(typed.badge, "AI 字幕")
        XCTAssertEqual(tracks[2].badge, "AI 字幕")
        XCTAssertEqual(tracks[1].badge, "en-US")
        XCTAssertEqual(typed.title, "zh-CN")
        XCTAssertFalse(typed.matches(.init(language: "zh-CN")))
        let pref = BiliSubtitlePreference(language: "zh-CN", allowAI: false, trackID: "ai", trackIsAI: true)
        XCTAssertEqual(BiliSubtitleTrack.candidates(tracks + [typed], pref).first, typed)
        XCTAssertEqual(typed.translation(in: tracks, allowAI: true)?.language, "en-US")
        XCTAssertNil(typed.translation(in: [track("ai-en"), track("zh-HK")], allowAI: false))
    }

    func testCleaningTimingAndGaps() {
        let cues = BiliSubtitleCue.parse([
            ["from": 4, "to": 2, "content": "tail"],
            ["from": -1, "content": "bad"], ["from": "nan", "content": "bad"],
            ["from": true, "content": "bad"], ["from": "inf", "content": "bad"], ["content": "bad"],
            ["from": 1.0006, "to": 8, "content": " 🎵️ ❤️Hi♪there ♬\n♪\n  second 🎶"],
            ["from": 1.001, "content": "♩♫"],
            ["from": 1.001, "content": "❤️Hi♪there\nsecond"],
            ["from": 1.001, "to": 2, "content": "other"],
            ["from": 3, "to": "bad", "content": "short"]
        ])
        XCTAssertEqual(cues.map(\.text), ["❤️Hi♪there\nsecond", "other", "short", "tail"])
        XCTAssertEqual(cues.map(\.start), [1001, 1001, 3000, 4000])
        XCTAssertEqual(cues.map(\.end), [3000, 2000, 3001, 4001])
        let lines = BiliSubtitleCue.lines(cues, translations: [])
        XCTAssertEqual(lines.map(\.id), [0, 1, 2, 3])
        XCTAssertEqual(LyricLine.activeIndex(in: lines, at: 2.5, offset: 0), 0)
        XCTAssertNil(LyricLine.activeIndex(in: lines, at: 3.5, offset: 0))
        XCTAssertEqual(lines.last?.endTime, 4.001)
    }

    func testTranslationThresholdCreditsAndMultipleMatches() {
        let originals = [BiliSubtitleCue(start: 500, end: 2000, text: "original")]
        func translations(_ end: Int64) -> [BiliSubtitleCue] {
            [.init(start: 0, end: end, text: "first"), .init(start: 1000, end: 1200, text: "／ /"),
             .init(start: 1200, end: 1400, text: "作词：name"), .init(start: 1400, end: 2200, text: "last")]
        }
        XCTAssertEqual(BiliSubtitleCue.lines(originals, translations: translations(999)).first?.translation, "last")
        let line = BiliSubtitleCue.lines(originals, translations: translations(1000)).first
        XCTAssertEqual(line?.translation, "first\nlast")
        XCTAssertEqual(line?.endTime, 2)
        XCTAssertEqual(line?.time, 0.5)
    }

    func testAutoWithManualLyricsIsDistinctFromExplicitCCOff() throws {
        let name = UUID().uuidString
        let defaults = UserDefaults(suiteName: name)!
        defer { defaults.removePersistentDomain(forName: name) }
        let song = video()
        LyricsOverrideStore.saveOverride("[00:01]manual", for: song.id, defaults: defaults)
        var choice = BiliSubtitleOverride()
        let selection = LyricSelection(song: song, source: .auto, choice: choice, defaults: defaults)
        XCTAssertTrue(choice.defersToManualLyrics(selection.manual))
        XCTAssertNil(selection.subtitles)
        let manual = try XCTUnwrap(selection.manualResult)
        let status = LyricSourceStatus.resolved(preferred: .auto, isManualOverride: true,
                                                actualSourceKey: manual.sourceKey,
                                                actualSourceLabel: manual.sourceLabel, lines: manual.lines)
        XCTAssertEqual(status.manualSwitchToastMessage(), "歌词已切换：自定义歌词")
        choice.biliSubtitleEnabled = false
        XCTAssertFalse(choice.defersToManualLyrics(selection.manual))
        XCTAssertNil(LyricSelection(song: song, source: nil, choice: choice, defaults: defaults).subtitles)
        choice.select(nil)
        XCTAssertFalse(choice.defersToManualLyrics(selection.manual))
        XCTAssertNotNil(LyricSelection(song: song, source: nil, choice: choice, defaults: defaults).subtitles)
    }

    func testOverridesInheritIndependentlyAndRespectManualEdits() {
        let name = UUID().uuidString
        let defaults = UserDefaults(suiteName: name)!
        defer { defaults.removePersistentDomain(forName: name) }
        let song = video(["p": "2"])
        func choice() -> LyricSelection { LyricSelection(song: song, source: nil, defaults: defaults) }
        XCTAssertEqual(choice().subtitles, .init())
        for other in [video(platform: .qq), video(["localFile": "x"]), video(["lanTemporary": "true"])] {
            XCTAssertNil(LyricSelection(song: other, source: nil, defaults: defaults).subtitles)
        }
        defaults.set("ja", forKey: EchoPlayerStorageKeys.biliSubtitleLanguage)
        var override = BiliSubtitleOverride(biliSubtitleAiOnly: false)
        override.save(song.id, defaults: defaults)
        XCTAssertEqual(choice().subtitles, .init(language: "ja", allowAI: false))
        LyricsOverrideStore.saveOverride("[00:01]manual", for: song.id, defaults: defaults)
        XCTAssertNil(choice().subtitles)
        defaults.set(false, forKey: EchoPlayerStorageKeys.biliSubtitleAsLyrics)
        override.select(nil)
        override.save(song.id, defaults: defaults)
        LyricsOverrideStore.saveOverride("[00:01]manual", for: song.id, defaults: defaults)
        XCTAssertEqual(choice().subtitles, .init(language: "", allowAI: false))
        XCTAssertNil(LyricSelection(song: video(), source: nil, defaults: defaults).subtitles)
        XCTAssertNil(LyricSelection(song: song, source: .qq, defaults: defaults).subtitles)
        LyricsOverrideStore.saveOverride("", for: song.id, defaults: defaults)
        XCTAssertNil(choice().subtitles)
        XCTAssertEqual(choice().manualResult?.lines, [])
        XCTAssertNil(BiliSubtitleOverride.load(song.id, defaults: defaults).biliSubtitleEnabled)
        defaults.set(true, forKey: EchoPlayerStorageKeys.biliSubtitleAsLyrics)
        override.biliSubtitleEnabled = false
        override.save(video().id, defaults: defaults)
        XCTAssertNil(LyricSelection(song: video(), source: nil, defaults: defaults).subtitles)
    }

    @MainActor
    func testCCBeforeCachedWordsThenRestoreManualOnMiss() async throws {
        let api = SubtitleFixture()
        let loader = BiliSubtitleLoader(api: api, credential: { "SESSDATA=x" })
        var client = LyricsClient(cache: LyricsCache(), finalCache: nil)
        client.subtitleLoader = { loader }
        let song = video()
        let name = UUID().uuidString
        let defaults = UserDefaults(suiteName: name)!
        defer { defaults.removePersistentDomain(forName: name) }
        let cached = LyricFetchResult(lines: [LyricLine(id: 0, time: 0, text: "QQ", words: [
            LyricWord(time: 0, duration: 1, text: "QQ")], translation: "foreign")], sourceKey: .qq, sourceLabel: "QQ")
        client.cache.store(cached, for: .init(song: song, source: .qq, preferWords: true))
        LyricsOverrideStore.saveOverride("[00:01]manual", for: song.id, defaults: defaults)
        BiliSubtitleOverride(biliSubtitleEnabled: true).save(song.id, defaults: defaults)
        let selection = LyricSelection(song: song, source: nil, defaults: defaults)
        let result = try await client.fetchLyrics(song, preferWords: true, selection: selection)
        XCTAssertEqual(result.sourceKey, .bilibili)
        XCTAssertEqual(result.lines.first?.translation, "en")
        XCTAssertEqual(result.lines.first?.hasWordTiming, false)
        loader.clear()
        api.available = []
        let restored = try await client.fetchLyrics(song, preferWords: true, selection: selection)
        XCTAssertEqual(restored.lines.first?.text, "manual")
        XCTAssertNil(restored.sourceKey)
    }

    @MainActor
    func testDownloadedLyricsFollowPreferredSourceAndOrdinaryWordsStillWin() async throws {
        let api = SubtitleFixture()
        let loader = BiliSubtitleLoader(api: api, credential: { nil })
        var client = LyricsClient(cache: LyricsCache(), finalCache: nil)
        client.subtitleLoader = { loader }
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".m4a")
        let sidecar = file.deletingPathExtension().appendingPathExtension("lrc")
        defer { try? FileManager.default.removeItem(at: sidecar) }
        try "[00:01]saved".write(to: sidecar, atomically: true, encoding: .utf8)
        let song = video()
        let key = LyricsCache.Key(song: song, source: .qq, preferWords: true)
        client.cache.store(nil, for: key)
        let saved = try await client.fetchLyrics(song, preferWords: true, sourceOverride: .qq, downloadedAudio: file)
        XCTAssertEqual(saved.lines.first?.text, "saved")
        let qq = LyricFetchResult(lines: [LyricLine(id: 0, time: 0, text: "word", words: [
            LyricWord(time: 0, duration: 1, text: "word")])], sourceKey: .qq, sourceLabel: "QQ")
        client.cache.store(qq, for: key)
        let preferred = try await client.fetchLyrics(song, preferWords: true, sourceOverride: .qq, downloadedAudio: file)
        XCTAssertEqual(preferred, qq)
        let other = video(platform: .qq)
        client.cache.store(qq, for: .init(song: other, source: .qq, preferWords: true))
        client.cache.store(nil, for: .init(song: other, source: .amll, preferWords: true))
        let ordinary = try await client.fetchLyrics(other, preferWords: true, sourceOverride: .qq, downloadedAudio: file)
        XCTAssertEqual(ordinary, qq)
        XCTAssertEqual(api.resolutions, 0)
    }

    @MainActor
    func testFallbackAndIncompleteTranslationAreRetried() async throws {
        let api = SubtitleFixture()
        api.available = [track("zh"), track("zh-HK"), track("ai-zh"), track("en")]
        api.failures = ["zh", "en"]
        api.empty = ["zh-HK"]
        let loader = BiliSubtitleLoader(api: api, credential: { "SESSDATA=x" })
        let fallback = try await loader.lyrics(for: video(), preference: .init())
        XCTAssertEqual(api.downloads, ["zh", "zh-HK", "ai-zh", "en"])
        XCTAssertEqual(fallback.first?.text, "ai-zh")
        api.failures = ["en"]
        let incomplete = try await loader.lyrics(for: video(), preference: .init())
        XCTAssertEqual(incomplete.first?.text, "zh")
        XCTAssertNil(incomplete.first?.translation)
        api.failures = []
        let complete = try await loader.lyrics(for: video(), preference: .init())
        XCTAssertEqual(complete.first?.translation, "en")
        let count = api.downloads.count
        _ = try await loader.lyrics(for: video(), preference: .init())
        XCTAssertEqual(api.downloads.count, count)
        _ = try await loader.lyrics(for: video(), preference: .init(allowAI: false))
        _ = try await loader.lyrics(for: video(), preference: .init(language: "en"))
        XCTAssertEqual(api.downloads.count, count + 4)
        XCTAssertEqual(api.lists, 1)
    }

    @MainActor
    func testExplicitMissRetriesPreferredEvenWhenFallbackIsComplete() async throws {
        let api = SubtitleFixture()
        api.available = [track("zh-Hans"), track("zh-Hant")]
        api.failures = ["zh-Hant"]
        let loader = BiliSubtitleLoader(api: api, credential: { "SESSDATA=x" })
        let preference = BiliSubtitlePreference(language: "zh-TW")
        let fallback = try await loader.lyrics(for: video(), preference: preference)
        XCTAssertEqual(fallback.first?.text, "zh-Hans")
        api.failures = []
        let preferred = try await loader.lyrics(for: video(), preference: preference)
        XCTAssertEqual(preferred.first?.text, "zh-Hant")
        _ = try await loader.lyrics(for: video(), preference: preference)
        XCTAssertEqual(api.downloads, ["zh-Hant", "zh-Hans", "zh-Hant"])
    }

    @MainActor
    func testLoginExpiryEvictionAndPartIsolation() async throws {
        let api = SubtitleFixture()
        var now = Date()
        var cookie = "x=1"
        let loader = BiliSubtitleLoader(api: api, now: { now }, credential: { cookie })
        _ = try await loader.lyrics(for: video(), preference: .init())
        XCTAssertEqual(api.resolutions, 0)
        cookie = "SESSDATA=x"
        _ = try await loader.tracks(for: video())
        now.addTimeInterval(599)
        _ = try await loader.tracks(for: video())
        XCTAssertEqual(api.lists, 1)
        now.addTimeInterval(1)
        _ = try await loader.tracks(for: video())
        XCTAssertEqual(api.lists, 2)
        api.failures = ["zh", "en"]
        _ = try await loader.lyrics(for: video(), preference: .init())
        api.failures = []
        _ = try await loader.lyrics(for: video(), preference: .init())
        _ = try await loader.lyrics(for: video(["cid": "2"]), preference: .init())
        XCTAssertEqual(api.lists, 4)
        loader.clear()
        _ = try await loader.lyrics(for: video(), preference: .init())
        XCTAssertEqual(api.lists, 5)
        var lru = BiliLRU<Int, Int>(limit: 2)
        lru.set(1, for: 1)
        lru.set(2, for: 2)
        _ = lru.get(1)
        lru.set(3, for: 3)
        XCTAssertNil(lru.get(2))
        XCTAssertEqual(lru.get(1), 1)
    }

    @MainActor
    func testClearingCCDuringFetchRetriesOnceThenFallsBackToSavedLyrics() async throws {
        let api = SubtitleFixture()
        let loader = BiliSubtitleLoader(api: api, credential: { "SESSDATA=x" })
        let client = LyricsClient(cache: LyricsCache(), finalCache: nil, subtitleLoader: { loader })
        let name = UUID().uuidString
        let defaults = UserDefaults(suiteName: name)!
        defer { defaults.removePersistentDomain(forName: name); api.onList = nil }
        LyricsOverrideStore.saveOverride("[00:01]manual", for: video().id, defaults: defaults)
        let selection = LyricSelection(song: video(), source: .auto,
                                       choice: .init(biliSubtitleEnabled: true), defaults: defaults)
        api.onList = { if api.lists == 1 { loader.clear() } }
        let recovered = try await client.fetchLyrics(video(), preferWords: true, selection: selection)
        XCTAssertEqual(api.lists, 2)
        XCTAssertEqual(recovered.sourceKey, .bilibili)

        loader.clear()
        api.onList = { loader.clear() }
        let fallback = try await client.fetchLyrics(video(), preferWords: true, selection: selection)
        XCTAssertEqual(api.lists, 4)
        XCTAssertEqual(fallback.lines.first?.text, "manual")

        let song = video(["p": "2", "cid": "200"])
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".m4a")
        let sidecar = file.deletingPathExtension().appendingPathExtension("lrc")
        defer { try? FileManager.default.removeItem(at: sidecar) }
        try "[00:01]download".write(to: sidecar, atomically: true, encoding: .utf8)
        let downloaded = try await client.fetchLyrics(song, preferWords: true, sourceOverride: .auto,
            selection: LyricSelection(song: song, source: .auto, defaults: defaults), downloadedAudio: file)
        XCTAssertEqual(api.lists, 6)
        XCTAssertEqual(downloaded.lines.first?.text, "download")
    }

    @MainActor
    func testStaleOrCancelledPlayerRequestDoesNotRetryCC() async throws {
        let api = SubtitleFixture()
        let loader = BiliSubtitleLoader(api: api, credential: { "SESSDATA=x" })
        let client = LyricsClient(cache: LyricsCache(), finalCache: nil, subtitleLoader: { loader })
        let selection = LyricSelection(song: video(), source: nil, choice: .init(biliSubtitleEnabled: true))
        let tracker = PlaybackRequestEpoch()
        let epoch = tracker.current
        api.onList = { tracker.advance(); loader.clear() }
        do {
            _ = try await client.fetchLyrics(video(), preferWords: false, selection: selection,
                                             isCurrent: { tracker.isCurrent(epoch) })
            XCTFail("Stale request returned lyrics")
        } catch is CancellationError {}
        XCTAssertEqual(api.lists, 1)

        api.onList = { withUnsafeCurrentTask { $0?.cancel() } }
        let task = Task { try await client.fetchLyrics(video(), preferWords: false, selection: selection) }
        do {
            _ = try await task.value
            XCTFail("Cancelled request returned lyrics")
        } catch is CancellationError {}
        XCTAssertEqual(api.lists, 2)
    }

    @MainActor
    func testGenerationAndCancellationRejectLateWrites() async throws {
        let api = SubtitleFixture()
        let loader = BiliSubtitleLoader(api: api, credential: { "SESSDATA=x" })
        api.onList = { loader.clear() }
        do {
            _ = try await loader.tracks(for: video())
            XCTFail("Stale list returned")
        } catch is CancellationError {}
        api.onList = nil
        api.onDownload = { loader.clear() }
        do {
            _ = try await loader.lyrics(for: video(), preference: .init())
            XCTFail("Stale result returned")
        } catch is CancellationError {}
        XCTAssertEqual(api.lists, 2)
        XCTAssertEqual(api.downloads, ["zh"])
        api.onDownload = { withUnsafeCurrentTask { $0?.cancel() } }
        let task = Task { try await loader.lyrics(for: video(), preference: .init()) }
        do {
            _ = try await task.value
            XCTFail("Cancelled download returned")
        } catch is CancellationError {}
        XCTAssertEqual(api.downloads, ["zh", "zh"])
        api.onDownload = nil
        _ = try await loader.lyrics(for: video(), preference: .init())
        XCTAssertEqual(api.downloads.suffix(2), ["zh", "en"])
    }
}
