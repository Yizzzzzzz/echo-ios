import XCTest
@testable import Echo

final class CoreTests: XCTestCase {
    func testGDNormalizesWidthPunctuationAndArtistOrder() {
        XCTAssertTrue(gdMatches(title: "Ａ–Ｂ", artist: "陈、Alice", name: "a b", singers: ["ALICE / 陈"]))
        XCTAssertFalse(gdMatches(title: "A", artist: "陈、Alice", name: "A", singers: ["陈"]))
        XCTAssertFalse(gdMatches(title: "A", artist: "", name: "A", singers: []))
        XCTAssertFalse(gdMatches(title: "A", artist: "陈", name: "AB", singers: ["陈"]))
    }

    func testGDRejectsOtherRecordings() {
        for suffix in ["(Cover)", "（Ｌｉｖｅ）", "伴奏", "翻唱", "DJ", "Remix"] {
            XCTAssertFalse(gdMatches(title: "Song", artist: "A", name: "Song" + suffix, singers: ["A"]))
        }
        XCTAssertFalse(gdMatches(title: "Alive", artist: "A", name: "A (Live)", singers: ["A"]))
        XCTAssertFalse(gdMatches(title: "Song", artist: "Recover", name: "Song", singers: ["Re-Cover"]))
    }

    func testGDFallbackWaitsForDelayOrExhaustion() {
        XCTAssertEqual(RaceDecision.next(remaining: 2, elapsed: false, gdStarted: false), .waitForResult)
        XCTAssertEqual(RaceDecision.next(remaining: 2, elapsed: true, gdStarted: false), .startGD)
        XCTAssertEqual(RaceDecision.next(remaining: 0, elapsed: false, gdStarted: false), .startGD)
        XCTAssertEqual(RaceDecision.next(remaining: 1, elapsed: true, gdStarted: true), .waitForResult)
        XCTAssertEqual(RaceDecision.next(remaining: 0, elapsed: true, gdStarted: true), .exhausted)
    }

    func testScriptSlotReservationAndFairness() {
        XCTAssertEqual(ScriptLane.next(occupied: 3, cross: false, regular: true, burst: 0), .regular)
        XCTAssertEqual(ScriptLane.next(occupied: 3, cross: true, regular: true, burst: 0), .cross)
        XCTAssertEqual(ScriptLane.next(occupied: 3, cross: true, regular: true, burst: 3), .regular)
        XCTAssertNil(ScriptLane.next(occupied: 4, cross: true, regular: true, burst: 0))
    }

    func testKugouMusicInfo() throws {
        let row: JSONObject = ["audio_id": 123, "songname": "<em>Song</em>", "singername": "Artist",
                               "hash": "low", "320hash": "high", "duration": 181]
        let song = try XCTUnwrap(SearchClient.parse(.kugou, [row]).first)
        XCTAssertEqual(song.musicInfo.string("songmid"), "123")
        XCTAssertEqual(song.musicInfo.string("name"), "Song")
        XCTAssertEqual(song.musicInfo.string("interval"), "3:01")
        XCTAssertEqual(song.musicInfo.object("_types").object("320k").string("hash"), "high")
    }

    func testPreviewCannotWin() {
        for url in ["file:///song", "https://example.com/vip_tip.mp3", "https://example.com/a?preview=1"] {
            XCTAssertNil(playableURL(url))
        }
        XCTAssertNotNil(playableURL("https://vip.example.com/song?signature=preview"))
    }

    func testLineLyrics() {
        let lines = LyricsClient.parse("[offset:100]\n[01:01.23][00:02.001]词\n[00:05]Second")
        XCTAssertEqual(lines.map { $0.text }, ["词","Second","词"])
        XCTAssertEqual(lines.first?.time ?? 0, 2.101, accuracy: 0.0001)
        XCTAssertEqual(lines.last?.time ?? 0, 61.33, accuracy: 0.0001)
    }
}

#if canImport(JavaScriptCore)
extension CoreTests {
    func testScriptBridgeSelectsDeclaredQualityAndResolvesTimer() async throws {
        let text = """
        lx.send(lx.EVENT_NAMES.inited, {sources:{kg:{qualitys:['128k','flac']}}});
        lx.on(lx.EVENT_NAMES.request, ({source, action, info}) => new Promise(resolve => {
            if (source !== 'kg' || action !== 'musicUrl' || info.musicInfo.songmid !== '123') throw Error();
            const hash = lx.utils.crypto.md5('abc');
            setTimeout(() => resolve({url:'https://example.org/' + info.type + '/' + hash}), 1);
        }));
        """
        let script = LxScript(id: UUID(), name: "Fixture", text: text, enabled: true)
        let song = try XCTUnwrap(SearchClient.parse(.kugou, [["audio_id":123, "songname":"Song"]] as [JSONObject]).first)
        let result = await LxScriptEngine.run(script, song, "320k")
        XCTAssertEqual(result?.url.absoluteString, "https://example.org/flac/900150983cd24fb0d6963f7d28e17f72")
    }

    func testScriptBridgeAesEcbAndHexBuffer() async throws {
        let text = """
        lx.on(lx.EVENT_NAMES.request, () => {
            const hex = lx.utils.buffer.bufToString(lx.utils.buffer.from('ab'), 'hex');
            const enc = lx.utils.crypto.aesEncrypt('hi', 'aes-128-ecb', '1234567890123456', '');
            const b64 = lx.utils.buffer.bufToString(enc, 'base64');
            return Promise.resolve('https://example.org/' + hex + '/' + b64.length);
        });
        """
        let script = LxScript(id: UUID(), name: "Crypto", text: text, enabled: true)
        let song = try XCTUnwrap(SearchClient.parse(.kugou, [["audio_id":1, "songname":"Song"]] as [JSONObject]).first)
        let result = await LxScriptEngine.run(script, song, "128k")
        XCTAssertEqual(result?.url.absoluteString, "https://example.org/6162/24")
    }

    func testLxRejectsPreviewMetadataEvenWithValidURL() async throws {
        let song = try XCTUnwrap(SearchClient.parse(.kugou, [["audio_id": 7, "songname": "Song"]] as [JSONObject]).first)
        for flag in ["isTrial: true", "restricted: 1", "freeTrialInfo: {}"] {
            let text = "lx.on(lx.EVENT_NAMES.request, () => ({url:'https://example.org/a.mp3', \(flag)}));"
            let script = LxScript(id: UUID(), name: "Preview", text: text, enabled: true)
            let result = await LxScriptEngine.run(script, song, "320k")
            XCTAssertNil(result)
        }
    }

    func testLxAsyncHandlerRegistrationAndExceptionIsolation() async throws {
        let asyncText = """
        setTimeout(() => {
            lx.on(lx.EVENT_NAMES.request, () => Promise.resolve('https://example.org/async-ok.mp3'));
        }, 15);
        """
        let asyncScript = LxScript(id: UUID(), name: "AsyncInit", text: asyncText, enabled: true)
        let throwingScript = LxScript(id: UUID(), name: "Broken", text: "throw new Error('boom');", enabled: true)
        let song = try XCTUnwrap(SearchClient.parse(.kugou, [["audio_id": 7, "songname": "Song"]] as [JSONObject]).first)

        let brokenResult = await LxScriptEngine.run(throwingScript, song, "320k")
        XCTAssertNil(brokenResult)

        let asyncResult = await LxScriptEngine.run(asyncScript, song, "320k")
        XCTAssertEqual(asyncResult?.url.absoluteString, "https://example.org/async-ok.mp3")
    }
}
#endif

extension CoreTests {
    func testHomeTracksUseSearchSongFormat() throws {
        let album: JSONObject = ["id": 45, "name": "Album", "picUrl": "http://example.org/art"]
        let artists = [["name": "Artist"]]
        let rows: [JSONObject] = [
            ["id": 1, "name": "One", "album": album, "artists": artists, "duration": 32100],
            ["id": 2, "name": "Two", "al": album, "ar": artists, "dt": 32100]
        ]
        let songs = try HomeFeed.parseTracks(rows)
        XCTAssertEqual(songs.map(\.id), ["netease:1", "netease:2"])
        for song in songs {
            XCTAssertEqual(song.duration, 32.1)
            XCTAssertEqual(song.artist, "Artist")
            XCTAssertEqual(song.album, "Album")
            XCTAssertEqual(song.raw["albumId"], "45")
            XCTAssertEqual(song.coverURL?.scheme, "https")
        }
    }

    func testMusicRankVideoID() {
        XCTAssertEqual(HomeFeed.videoID(170001), "BV17x411w7KC")
    }

    func testPlatformOrder() {
        XCTAssertEqual(Platform.searchOrder, [.kugou, .kuwo, .netease, .bilibili, .migu, .qq])
    }
}

extension CoreTests {
    func testMusicRankPrefersOfficialVideoAndSkipsMissingIDs() throws {
        let rows: [JSONObject] = [
            ["music_title": "A", "mv_aid": 1, "mv_bvid": "MV", "creation_aid": 2, "creation_bvid": "Other"],
            ["music_title": "B", "mv_aid": 0, "creation_aid": 3, "creation_bvid": "Upload"],
            ["music_title": "C", "mv_bvid": "Missing"]
        ]
        XCTAssertEqual(try HomeFeed.rankSongs(rows).map(\.platformId), ["MV", "Upload"])
    }

    func testStrippingAudioExtension() throws {
        XCTAssertEqual(Song.strippingAudioExtension("稻香.mp3"), "稻香")
        XCTAssertEqual(Song.strippingAudioExtension("稻香.MP3"), "稻香")
        XCTAssertEqual(Song.strippingAudioExtension("Track.flac"), "Track")
        XCTAssertEqual(Song.strippingAudioExtension("Track.m4a"), "Track")
        XCTAssertEqual(Song.strippingAudioExtension("Track.WAV"), "Track")
        XCTAssertEqual(Song.strippingAudioExtension("Track.ogg"), "Track")
        XCTAssertEqual(Song.strippingAudioExtension("Track.aac"), "Track")
        XCTAssertEqual(Song.strippingAudioExtension("Song.mp3 (Live)"), "Song.mp3 (Live)")
        XCTAssertEqual(Song.strippingAudioExtension("Mr. Mp3"), "Mr. Mp3")
        XCTAssertEqual(Song.strippingAudioExtension(".mp3"), ".mp3")
        XCTAssertEqual(Song.strippingAudioExtension("Normal Title"), "Normal Title")

        let row: JSONObject = ["audio_id": 42, "hash": "H42", "songname": "周杰伦 - 晴天.mp3", "singername": "周杰伦"]
        let parsed = try XCTUnwrap(SearchClient.parse(.kugou, [row]).first)
        XCTAssertEqual(parsed.title, "周杰伦 - 晴天")
        XCTAssertEqual(parsed.platformId, "42")
        XCTAssertEqual(parsed.raw["hash"], "H42")

        // Existing persisted Song JSON with .mp3 suffix is stripped on decode
        let json = """
        {"platform":"kugou","platformId":"99","title":"Legacy.MP3","artist":"Artist","raw":{"hash":"H99"}}
        """
        let decoded = try JSONDecoder().decode(Song.self, from: Data(json.utf8))
        XCTAssertEqual(decoded.title, "Legacy")
        XCTAssertEqual(decoded.raw["hash"], "H99")
        XCTAssertNil(decoded.album)
        XCTAssertNil(decoded.coverURL)
        XCTAssertNil(decoded.duration)
        XCTAssertNil(decoded.artistId)

        // Full round-trip encode/decode preserves all stored properties
        let fullSong = Song(
            platform: .kugou,
            platformId: "100",
            title: "晴天.flac",
            artist: "周杰伦",
            album: "叶惠美",
            coverURL: URL(string: "https://example.com/cover.jpg"),
            duration: 269.5,
            raw: ["hash": "H100", "albumId": "A1"],
            artistId: "AR1"
        )
        let encodedData = try JSONEncoder().encode(fullSong)
        let roundTripped = try JSONDecoder().decode(Song.self, from: encodedData)
        XCTAssertEqual(roundTripped, fullSong)
        XCTAssertEqual(roundTripped.title, "晴天")
        XCTAssertEqual(roundTripped.album, "叶惠美")
        XCTAssertEqual(roundTripped.coverURL?.absoluteString, "https://example.com/cover.jpg")
        XCTAssertEqual(roundTripped.duration, 269.5)
        XCTAssertEqual(roundTripped.artistId, "AR1")
    }

    func testBatchImporterBoundedConcurrencyAndOrder() async {
        let tracker = BatchImportTracker()
        let items = Array(0..<12)
        let results: [Int?] = await LxScriptBatchImporter.runBoundedConcurrent(
            items: items,
            maxConcurrency: 4,
            operation: { (value: Int) -> Int? in
                await tracker.enter()
                // Staggered delays so later items finish earlier, verifying order preservation
                let delayMs = UInt64((12 - value) * 5)
                try? await Task.sleep(nanoseconds: delayMs * 1_000_000)
                await tracker.exit()
                return value % 5 == 0 ? nil : value * 10
            },
            onProgress: { (completed: Int, total: Int) in
                await tracker.recordProgress(completed, total)
            }
        )
        let peak = await tracker.peak
        let progress = await tracker.progress
        XCTAssertLessThanOrEqual(peak, 4)
        XCTAssertGreaterThan(peak, 1)
        XCTAssertEqual(results.count, items.count)
        for (idx, val) in results.enumerated() {
            if idx % 5 == 0 {
                XCTAssertNil(val)
            } else {
                XCTAssertEqual(val, idx * 10)
            }
        }
        XCTAssertEqual(progress.count, items.count)
        XCTAssertEqual(progress.last?.0, items.count)
        XCTAssertEqual(progress.last?.1, items.count)
    }

    func testDefaultSourcesCatalogAndPendingPlanning() {
        XCTAssertEqual(LxDefaultSources.all.count, 17)
        XCTAssertEqual(LxDefaultSources.all.first?.slug, "changqing")
        XCTAssertEqual(LxDefaultSources.all.last?.slug, "yuningxi")
        XCTAssertEqual(
            LxDefaultSources.all.first?.url,
            "https://gh-proxy.org/raw.githubusercontent.com/pdone/lx-music-source/main/changqing/latest.js"
        )
        XCTAssertTrue(LxDefaultSources.isDefaultURL(LxDefaultSources.all[0].url))
        XCTAssertFalse(LxDefaultSources.isDefaultURL("https://example.com/custom.js"))

        let existing = LxScript(
            id: UUID(),
            name: "ManualFish",
            text: "// body",
            enabled: false,
            sourceURL: LxDefaultSources.all[2].url
        )
        let handled: Set<String> = [LxDefaultSources.all[0].url]

        let alreadyPresent = LxDefaultSources.alreadyPresentDefaultURLs(
            handledURLs: handled,
            existingScripts: [existing]
        )
        XCTAssertEqual(alreadyPresent, [LxDefaultSources.all[2].url])

        let pending = LxDefaultSources.pendingDefaultSources(
            handledURLs: handled,
            existingScripts: [existing]
        )
        XCTAssertEqual(pending.count, 15)
        XCTAssertFalse(pending.contains { $0.url == LxDefaultSources.all[0].url })
        XCTAssertFalse(pending.contains { $0.url == LxDefaultSources.all[2].url })
        XCTAssertEqual(pending.first?.slug, "feichangdao")
    }
}

private actor BatchImportTracker {
    var active = 0
    var peak = 0
    var progress: [(Int, Int)] = []

    func enter() {
        active += 1
        if active > peak { peak = active }
    }

    func exit() {
        active -= 1
    }

    func recordProgress(_ completed: Int, _ total: Int) {
        progress.append((completed, total))
    }
}

#if canImport(JavaScriptCore)
extension CoreTests {
    func testProbeWaitsForHandshakeWithoutResolving() async {
        let script = LxScript(id: UUID(), name: "Probe", text: """
        lx.on(lx.EVENT_NAMES.request, () => { throw Error('unexpected request') });
        setTimeout(() => lx.send(lx.EVENT_NAMES.inited, {sources:{wy:{},kg:{}}}), 1);
        """, enabled: false)
        let result = await LxScriptEngine.probe(script)
        guard case .available(let ms, let platforms) = result else {
            return XCTFail("Unexpected probe result: \(result)")
        }
        XCTAssertGreaterThanOrEqual(ms, 0)
        XCTAssertEqual(platforms, ["KG", "WY"])
    }

    func testProbeRejectsExceptionAfterHandshake() async {
        let script = LxScript(id: UUID(), name: "Broken", text: """
        lx.send('inited', {sources:{kg:{}}});
        throw new Error('broken');
        """, enabled: true)
        let result = await LxScriptEngine.probe(script)
        guard case .unavailable = result else { return XCTFail("Expected failure") }
    }
}
#endif
