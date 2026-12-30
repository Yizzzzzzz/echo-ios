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
        XCTAssertEqual(Platform.searchOrder, [.kugou, .kuwo, .netease, .bilibili, .migu, .qq, .ximalaya])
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
        let catalog = LxDefaultSources.fallback
        XCTAssertEqual(catalog.map(\.slug), [
            "changqing", "feichangdao", "fish", "flower", "grass", "helloworld", "huanyin",
            "huibq", "hyw", "jiexiang", "juhe", "qdy", "qingliang", "suyin", "xinghai", "xinglan", "yuningxi"
        ])
        for source in catalog {
            let path = "\(source.slug)/latest.js"
            XCTAssertEqual(source.candidateURLs.map(\.absoluteString), [
                "https://gitee.com/a269180/echo-public/raw/master/sources/\(path)",
                "https://gh-proxy.org/raw.githubusercontent.com/pdone/lx-music-source/main/\(path)",
                "https://fastly.jsdelivr.net/gh/pdone/lx-music-source@main/\(path)",
                "https://raw.githubusercontent.com/pdone/lx-music-source/main/\(path)"
            ])
            for url in source.candidateURLs {
                XCTAssertEqual(LxDefaultSources.slug(forURL: " \(url.absoluteString)\n"), source.slug)
                XCTAssertTrue(LxDefaultSources.isDefaultURL(url.absoluteString))
            }
        }
        XCTAssertNil(LxDefaultSources.slug(forURL: "https://example.com/fish/latest.js"))
        let fish = LxScript(id: UUID(), name: "ManualFish", text: "// body", enabled: false,
                            sourceURL: catalog[2].candidateURLs[1].absoluteString)
        let deleted = LxDefaultSources.migrateLegacyHandledURLs(
            Set(catalog.prefix(3).map(\.canonicalURL)), existingScripts: [fish], storeDecodeFailed: false
        )
        XCTAssertEqual(deleted, ["changqing", "feichangdao"])
        let pending = LxDefaultSources.pendingDefaultSources(
            deletedSlugs: deleted, skippedSlugs: ["flower"], existingScripts: [fish]
        )
        XCTAssertEqual(pending, Array(catalog.dropFirst(4)))
        XCTAssertEqual(LxDefaultSources.missingDefaultSourcesForRestore(existingScripts: [fish]).count, 16)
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

private actor DefaultSourceRequests {
    private(set) var urls: [URL] = []
    private(set) var catalogCount = 0

    func recordCatalog() { catalogCount += 1 }

    @discardableResult
    func record(_ url: URL) -> Int {
        urls.append(url)
        return urls.count
    }
}

final class LxDefaultSourcesTests: XCTestCase {
    private static let valid = Data("lx.send('inited', {});".utf8)
    private let scriptsKey = "echo.lx.scripts.v1"
    private let deletedKey = "echo.lx.defaults.deleted.v1"
    private let handledKey = "echo.lx.defaults.handled.v1"

    private func makeDefaults() throws -> UserDefaults {
        let suite = "echo.test.defaultSources.\(UUID().uuidString)"
        addTeardownBlock { UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite) }
        return try XCTUnwrap(UserDefaults(suiteName: suite))
    }

    @MainActor
    func testFallbackOrderAndSessionDemotion() async throws {
        let calls = DefaultSourceRequests()
        let health = LxDefaultDomainHealth()
        for source in LxDefaultSources.fallback {
            let result = await LxScriptBatchImporter.fetchDefaultScriptWithFallback(
                source: source, domainHealth: health
            ) { url in
                await calls.record(url)
                switch url.host {
                case "gitee.com": return (Data(), 503, nil)
                case "gh-proxy.org" where source.slug == "changqing": throw URLError(.timedOut)
                case "fastly.jsdelivr.net" where source.slug == "changqing":
                    return (Data("<html>lx inited".utf8), 200, nil)
                default: return (Self.valid, 200, "text/javascript")
                }
            }
            let host = try result.get().usedHost
            XCTAssertEqual(host, source.slug == "changqing" ? "raw.githubusercontent.com" : "gh-proxy.org")
        }
        let urls = await calls.urls
        XCTAssertEqual(Array(urls.prefix(4)), LxDefaultSources.fallback[0].candidateURLs)
        XCTAssertEqual(urls.filter { $0.host == "gitee.com" }.count, 3)
        let ordered = await health.candidates(for: LxDefaultSources.fallback[0])
        XCTAssertEqual(ordered.last?.host, "gitee.com")

        let fresh = LxDefaultDomainHealth()
        let result = await LxScriptBatchImporter.fetchDefaultScriptWithFallback(
            source: LxDefaultSources.fallback[2], domainHealth: fresh
        ) { url in
            if url.host == "gitee.com" { throw URLError(.timedOut) }
            if url.host == "gh-proxy.org" { return (Data(), 503, nil) }
            return (Self.valid, 200, nil)
        }
        XCTAssertEqual(try result.get().usedHost, "fastly.jsdelivr.net")
    }

    @MainActor
    func testInvalidDownloadsNeverPersistOrSuppressRetry() async throws {
        let invalid = [
            "", " \n\u{feff}", " \u{feff}<HTML>lx inited", "<!DOCTYPE html>lx inited",
            #"{"error":"lx inited"}"#, #"["lx EVENT_NAMES"]"#, "inited", "lx", "alert(1)",
            "lx inited" + String(repeating: "x", count: 2 * 1024 * 1024)
        ]
        for body in invalid {
            XCTAssertThrowsError(try LxScriptBatchImporter.validateScriptText(body, contentType: nil))
        }
        XCTAssertThrowsError(try LxScriptBatchImporter.validateScriptText("lx inited", contentType: "Text/HTML; charset=UTF-8"))
        XCTAssertNoThrow(try LxScriptBatchImporter.validateScriptText("lx.EVENT_NAMES", contentType: "text/plain"))
        let defaults = try makeDefaults()
        let calls = DefaultSourceRequests()
        let store = LxScriptStore(userDefaults: defaults, catalogFetcher: { Data() }, fetcher: { url in
            await calls.record(url)
            return (Data("<html>lx inited</html>".utf8), 200, "text/plain")
        })
        await store.ensureDefaultSources()
        let requests = await calls.urls
        XCTAssertEqual(requests.count, 17 * 4)
        XCTAssertEqual(store.persistCount, 0)
        XCTAssertNil(defaults.data(forKey: scriptsKey))
        XCTAssertNil(defaults.object(forKey: handledKey))
        XCTAssertEqual(defaults.stringArray(forKey: deletedKey), [])
        XCTAssertTrue(store.hasPendingDefaultSources)
        guard case .failed(17, _) = store.defaultSeedState else { return XCTFail("Missing failure state") }
    }

    @MainActor
    func testPartialBatchSurvivesRestartAndResumes() async throws {
        let defaults = try makeDefaults()
        let calls = DefaultSourceRequests()
        // Snapshot the persisted store while the second batch is in flight, after six responses.
        var snapshot: Data?
        let snapshotAfterSix: @MainActor @Sendable () -> Void = {
            snapshot = defaults.data(forKey: "echo.lx.scripts.v1")
        }
        let store = LxScriptStore(userDefaults: defaults, catalogFetcher: { Data() }, fetcher: { url in
            let index = await calls.record(url)
            if index == 7 { await snapshotAfterSix() }
            if index > 6 { throw URLError(.timedOut) }
            return (Self.valid, 200, nil)
        })
        await store.ensureDefaultSources()
        guard case .partialFailure(6, 11, _) = store.defaultSeedState else { return XCTFail("Expected 6 successes") }
        let restored = try makeDefaults()
        restored.set(try XCTUnwrap(snapshot), forKey: scriptsKey)
        let nextCalls = DefaultSourceRequests()
        let resumed = LxScriptStore(userDefaults: restored, catalogFetcher: { Data() }, fetcher: { url in
            await nextCalls.record(url)
            return (Self.valid, 200, nil)
        })
        XCTAssertEqual(resumed.scripts.count, 4)
        await resumed.ensureDefaultSources()
        let urls = await nextCalls.urls
        XCTAssertEqual(urls.count, 13)
        XCTAssertEqual(resumed.scripts.compactMap(\.sourceURL), LxDefaultSources.fallback.map(\.canonicalURL))
        XCTAssertEqual(resumed.persistCount, 4)
    }

    @MainActor
    func testMigrationDistinguishesEmptyDeletedAndCorruptStores() async throws {
        let catalog = LxDefaultSources.fallback
        let legacy = catalog.map { $0.candidateURLs[1].absoluteString }
        for bytes in [Data(), Data("[]".utf8), Data("broken".utf8)] {
            let defaults = try makeDefaults()
            defaults.set(bytes, forKey: scriptsKey)
            defaults.set(legacy, forKey: handledKey)
            let store = LxScriptStore(userDefaults: defaults, catalogFetcher: { Data() }, fetcher: { _ in (Self.valid, 200, nil) })
            await store.ensureDefaultSources()
            let corrupt = bytes.count > 2
            XCTAssertEqual(store.scripts.count, corrupt ? 17 : 0)
            XCTAssertEqual(defaults.stringArray(forKey: deletedKey)?.count, corrupt ? 0 : 17)
            XCTAssertTrue(defaults.bool(forKey: "echo.lx.defaults.migrated.v2"))
        }

        let defaults = try makeDefaults()
        let existing = LxScript(id: UUID(), name: "A", text: "original", enabled: false,
                                sourceURL: catalog[0].candidateURLs[2].absoluteString)
        defaults.set(try JSONEncoder().encode([existing]), forKey: scriptsKey)
        defaults.set(Array(legacy.prefix(3)), forKey: handledKey)
        let store = LxScriptStore(userDefaults: defaults, catalogFetcher: { Data() }, fetcher: { _ in (Self.valid, 200, nil) })
        XCTAssertEqual(defaults.stringArray(forKey: deletedKey), ["feichangdao", "fish"])
        await store.ensureDefaultSources()
        XCTAssertEqual(store.scripts.count, 15)
        store.delete(id: existing.id)
        let restarted = LxScriptStore(userDefaults: defaults, catalogFetcher: { Data() }, fetcher: { _ in
            XCTFail("Deleted defaults must stay deleted")
            return (Self.valid, 200, nil)
        })
        await restarted.ensureDefaultSources()
        XCTAssertEqual(restarted.scripts.count, 14)
        XCTAssertEqual(defaults.stringArray(forKey: deletedKey), ["changqing", "feichangdao", "fish"])
    }

    @MainActor
    func testRestoreOnlyFillsMissingSourcesAndSkipsNames() async throws {
        let defaults = try makeDefaults()
        let catalog = LxDefaultSources.fallback
        var kept = catalog.prefix(10).enumerated().map { index, source in
            LxScript(id: UUID(), name: source.slug, text: "original", enabled: index >= 2,
                     sourceURL: source.candidateURLs[index % 4].absoluteString, pinned: index == 0)
        }
        kept.append(LxScript(id: UUID(), name: "Custom", text: "local", enabled: true))
        defaults.set(try JSONEncoder().encode(kept), forKey: scriptsKey)
        defaults.set(catalog.map(\.canonicalURL), forKey: handledKey)
        let calls = DefaultSourceRequests()
        let store = LxScriptStore(userDefaults: defaults, catalogFetcher: { Data() }, fetcher: { url in
            await calls.record(url)
            return (Self.valid, 200, nil)
        })
        await store.ensureDefaultSources()
        XCTAssertEqual(store.persistCount, 0)
        await store.restoreDefaultSources()
        await store.restoreDefaultSources()
        await store.ensureDefaultSources(trigger: .foreground)
        XCTAssertEqual(store.scripts.count, 18)
        XCTAssertEqual(store.scripts.prefix(11).map(\.id), kept.map(\.id))
        XCTAssertEqual(store.scripts.prefix(11).map(\.enabled), kept.map(\.enabled))
        XCTAssertEqual(store.scripts.prefix(11).map(\.pinned), kept.map(\.pinned))
        XCTAssertEqual(store.scripts.prefix(11).map(\.text), kept.map(\.text))
        XCTAssertEqual(defaults.stringArray(forKey: deletedKey), [])
        let requests = await calls.urls
        XCTAssertEqual(requests.count, 7)

        let last = try XCTUnwrap(store.scripts.last)
        store.delete(id: last.id)
        let custom = try store.importScript(text: "user", name: last.name.uppercased())
        await store.restoreDefaultSources()
        XCTAssertEqual(store.scripts.last?.id, custom.id)
        XCTAssertTrue(store.restoreNotice?.contains("同名") == true)
        XCTAssertFalse(store.hasPendingDefaultSources)
        XCTAssertEqual(defaults.stringArray(forKey: deletedKey), [])
        store.delete(id: custom.id)
        await store.restoreDefaultSources()
        XCTAssertNil(store.restoreNotice)
        XCTAssertEqual(store.scripts.last?.name, last.name)
        XCTAssertEqual(store.scripts.count, 18)
    }

    @MainActor
    func testRestoreQueuedDuringStartupRetriesNewNameSkipsAndJoinsConcurrentRestore() async throws {
        let calls = DefaultSourceRequests()
        let data = Data(#"[{"type":"dir","name":"first"},{"type":"dir","name":"second"}]"#.utf8)
        let (started, signal) = AsyncStream<Void>.makeStream()
        let (resume, release) = AsyncStream<Void>.makeStream()
        let store = LxScriptStore(userDefaults: try makeDefaults(), catalogFetcher: { data }, fetcher: { url in
            if await calls.record(url) == 1 {
                signal.finish()
                for await _ in resume {}
            }
            return (Self.valid, 200, nil)
        })
        let custom = try store.importScript(text: "//", name: "FIRST")
        let second = try store.importScript(text: "//", sourceURL: LxDefaultSource(slug: "second").canonicalURL)
        let startup = Task { await store.ensureDefaultSources() }
        for await _ in started {}
        let join = Task { @MainActor in
            store.delete(id: second.id)
            release.finish()
            await store.restoreDefaultSources()
            XCTAssertTrue(store.restoreNotice?.contains("同名") == true)
        }
        await store.restoreDefaultSources()
        XCTAssertTrue(store.restoreNotice?.contains("同名") == true)
        await startup.value
        await join.value
        let requests = await calls.urls
        XCTAssertEqual(requests.map { $0.deletingLastPathComponent().lastPathComponent }, ["first", "first"])
        XCTAssertEqual(store.scripts.map(\.id), [custom.id])
    }

    @MainActor
    func testConcurrentRestoresShareCatalogRequest() async throws {
        let calls = DefaultSourceRequests()
        let (started, signal) = AsyncStream<Void>.makeStream()
        let (resume, release) = AsyncStream<Void>.makeStream()
        let store = LxScriptStore(userDefaults: try makeDefaults(), catalogFetcher: {
            await calls.recordCatalog()
            signal.finish()
            for await _ in resume {}
            return Data(#"[{"type":"dir","name":"first"}]"#.utf8)
        }, fetcher: { _ in (Self.valid, 200, nil) })
        let first = Task { await store.restoreDefaultSources() }
        for await _ in started {}
        let unblock = Task { @MainActor in release.finish() }
        await store.restoreDefaultSources()
        await first.value
        await unblock.value
        let count = await calls.catalogCount
        XCTAssertEqual(count, 1)
        XCTAssertEqual(store.scripts.map(\.name), ["first"])
        XCTAssertNil(store.restoreNotice)
    }

    @MainActor
    func testEditsDuringRestoreTakePrecedenceOverDownloadedBatch() async throws {
        let defaults = try makeDefaults()
        let catalog = LxDefaultSources.fallback
        defaults.set(catalog.map(\.slug), forKey: deletedKey)
        let (started, signal) = AsyncStream<Void>.makeStream()
        let (resume, release) = AsyncStream<Void>.makeStream()
        let store = LxScriptStore(userDefaults: defaults, catalogFetcher: { Data() }, fetcher: { url in
            if url.absoluteString == catalog[0].canonicalURL {
                signal.finish()
                for await _ in resume {}
            }
            return (Self.valid, 200, nil)
        })
        let loading = Task { await store.restoreDefaultSources() }
        for await _ in started {}
        defer { release.finish() }
        let removed = try store.importScript(text: "lx inited", sourceURL: catalog[0].candidateURLs[1].absoluteString)
        store.delete(id: removed.id)
        let kept = try store.importScript(text: "lx inited", name: "Local",
                                          sourceURL: catalog[1].candidateURLs[2].absoluteString)
        store.setEnabled(id: kept.id, enabled: false)
        release.finish()
        await loading.value
        XCTAssertEqual(store.scripts.count, 16)
        XCTAssertEqual(store.scripts.first?.id, kept.id)
        XCTAssertEqual(store.scripts.first?.enabled, false)
        XCTAssertEqual(defaults.stringArray(forKey: deletedKey), [catalog[0].slug])
        XCTAssertFalse(store.hasPendingDefaultSources)
    }

    @MainActor
    func testConcurrentRequestsJoinOneRoundAndEmptyPendingDoesNothing() async throws {
        let calls = DefaultSourceRequests()
        let store = LxScriptStore(userDefaults: try makeDefaults(), catalogFetcher: { Data() }, fetcher: { url in
            await calls.record(url)
            try await Task.sleep(for: .milliseconds(2))
            return (Self.valid, 200, nil)
        })
        let tasks = (0..<3).map { _ in
            Task { @MainActor in
                await store.ensureDefaultSources(trigger: .manualRetry)
                XCTAssertEqual(store.scripts.count, 17)
            }
        }
        for task in tasks { await task.value }
        await store.ensureDefaultSources(trigger: .networkRecovered)
        await store.ensureDefaultSources(trigger: .foreground)
        await store.restoreDefaultSources()
        let urls = await calls.urls
        XCTAssertEqual(urls.count, 17)
        XCTAssertEqual(store.persistCount, 5)
        XCTAssertEqual(store.defaultSeedState, .idle)
    }

    @MainActor
    func testRecoveryDuringSlowRoundRetriesOnlyEarlyFailures() async throws {
        let defaults = try makeDefaults()
        let calls = DefaultSourceRequests()
        var uptime: TimeInterval = 0
        let store = LxScriptStore(userDefaults: defaults, catalogFetcher: { Data() }, fetcher: { url in
            let index = await calls.record(url)
            if url.path.contains("/changqing/"), index <= 20 { throw URLError(.timedOut) }
            try await Task.sleep(for: .milliseconds(3))
            return (Self.valid, 200, nil)
        }, now: { uptime })
        let startup = Task { await store.ensureDefaultSources() }
        while !store.defaultSeedState.isSeeding && store.scripts.isEmpty { await Task.yield() }
        uptime = 20
        let ready = await store.waitForAutomaticRetry()
        XCTAssertTrue(ready)
        XCTAssertEqual(store.scripts.count, 16)
        await startup.value
        await store.ensureDefaultSources(trigger: .networkRecovered)
        let urls = await calls.urls
        XCTAssertEqual(urls.count, 21)
        XCTAssertEqual(store.scripts.count, 17)
        XCTAssertEqual(store.defaultSeedState, .idle)
    }

    @MainActor
    func testCooldownCapAndManualBypass() async throws {
        let calls = DefaultSourceRequests()
        var uptime: TimeInterval = 0
        let store = LxScriptStore(userDefaults: try makeDefaults(), catalogFetcher: { Data() }, fetcher: { url in
            await calls.record(url)
            throw URLError(.notConnectedToInternet)
        }, now: { uptime })
        for (time, rounds) in [(0, 1), (14, 1), (15, 2), (59, 2), (60, 3), (120, 3)] {
            uptime = TimeInterval(time)
            await store.ensureDefaultSources(trigger: .foreground)
            let count = await calls.urls.count
            XCTAssertEqual(count, rounds * 17 * 4)
        }
        XCTAssertNil(store.automaticRetryDelay)
        await store.ensureDefaultSources(trigger: .manualRetry)
        await store.restoreDefaultSources()
        let count = await calls.urls.count
        XCTAssertEqual(count, 5 * 17 * 4)
    }

    @MainActor
    func testEmptyStartupProbeCanRunOnceAfterSeeding() async throws {
        let store = LxScriptStore(userDefaults: try makeDefaults(), catalogFetcher: { Data() }, fetcher: { _ in (Self.valid, 200, nil) })
        let calls = DefaultSourceRequests()
        let probe = LxProbeCoordinator(store: store, isOnline: { true }, yieldToPlayback: {}) {
            scripts, _, _, onResult in
            for script in scripts {
                if let url = script.sourceURL.flatMap(URL.init(string:)) { await calls.record(url) }
                await onResult(script.id, .timeout(1))
            }
        }
        await probe.probeOnStartupIfNeeded()
        XCTAssertTrue(probe.results.isEmpty)
        await store.ensureDefaultSources(trigger: .networkRecovered)
        await probe.probeOnStartupIfNeeded()
        await probe.probeOnStartupIfNeeded()
        let count = await calls.urls.count
        XCTAssertEqual(count, 17)
        XCTAssertEqual(probe.results.count, 17)
    }
}

final class LxProbeDecisionTests: XCTestCase {
    private func script(_ enabled: Bool) -> LxScript {
        LxScript(id: UUID(), name: "Test", text: "//", enabled: enabled)
    }

    func testOnlyManualProbeChangesEnabledStateAndRespectsManualOff() {
        let slow = script(true), broken = script(true), recovered = script(false), off = script(false)
        let checking = script(true), unprobed = script(true)
        let scripts = [slow, broken, recovered, off, checking, unprobed]
        let results: [UUID: LxProbeResult] = [
            slow.id: .timeout(5000), broken.id: .unavailable(10, "err"),
            recovered.id: .available(20, ["KW"]), off.id: .available(5, ["KG"]),
            checking.id: .checking
        ]
        let manual = LxProbeDecision.evaluate(results: results, scripts: scripts, manualOff: [off.id], trigger: .manual)
        XCTAssertEqual(manual.changes, [slow.id: false, broken.id: false, recovered.id: true])
        XCTAssertFalse(manual.allFailed)
        let startup = LxProbeDecision.evaluate(results: results, scripts: scripts, manualOff: [off.id], trigger: .startup)
        XCTAssertTrue(startup.changes.isEmpty)
    }

    func testAllTimeoutOrUnavailablePreservesEverySwitch() {
        let a = script(true), b = script(true), c = script(false)
        let decision = LxProbeDecision.evaluate(
            results: [a.id: .timeout(5000), b.id: .unavailable(5, "err"), c.id: .timeout(5000)],
            scripts: [a, b, c], manualOff: [], trigger: .manual
        )
        XCTAssertTrue(decision.allFailed)
        XCTAssertTrue(decision.changes.isEmpty)
    }

    @MainActor
    func testManualProbeRecoversAutoDisabledOnlyAcrossRestarts() async throws {
        let suite = "echo.test.probe.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let legacy = script(false), off = script(true), healthy = script(true)
        defaults.set(true, forKey: "echo.lx.defaults.migrated.v2")
        defaults.set(try JSONEncoder().encode([legacy, off, healthy]), forKey: "echo.lx.scripts.v1")
        let store = LxScriptStore(userDefaults: defaults)
        store.setEnabled(id: off.id, enabled: false)
        let allAvailable: LxProbeCoordinator.ProbeRunner = { scripts, _, _, report in
            for script in scripts { await report(script.id, .available(10, ["KG"])) }
        }
        let first = LxProbeCoordinator(store: store, runner: allAvailable)
        await first.probeManually()
        XCTAssertEqual(Set(first.results.keys), [legacy.id, off.id, healthy.id])
        XCTAssertEqual(store.scripts.map(\.enabled), [false, false, true])

        store.setEnabled(id: legacy.id, enabled: true)
        let mixed = LxProbeCoordinator(store: store, runner: { scripts, _, _, report in
            for script in scripts {
                await report(script.id, script.id == legacy.id ? .timeout(5000) : .available(10, ["KG"]))
            }
        })
        let writes = store.persistCount
        await mixed.probeManually()
        XCTAssertEqual(store.persistCount, writes + 1)
        XCTAssertEqual(store.scripts.map(\.id), [off.id, healthy.id, legacy.id])
        XCTAssertEqual(store.scripts.map(\.enabled), [false, true, false])

        let restarted = LxScriptStore(userDefaults: defaults)
        XCTAssertEqual(restarted.scripts.map(\.enabled), [false, true, false])
        await LxProbeCoordinator(store: restarted, runner: allAvailable).probeManually()
        XCTAssertEqual(restarted.scripts.map(\.enabled), [false, true, true])
        XCTAssertEqual(restarted.persistCount, 1)
    }

    @MainActor
    func testManualAllFailedWarnsAndDoesNotPersist() async throws {
        let suite = "echo.test.probe.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = LxScriptStore(userDefaults: defaults)
        let a = try store.importScript(text: "// A")
        let b = try store.importScript(text: "// B")
        let writes = store.persistCount
        let probe = LxProbeCoordinator(store: store, runner: { scripts, _, _, report in
            for script in scripts { await report(script.id, .timeout(5000)) }
        })
        await probe.probeManually()
        XCTAssertTrue(probe.summary.contains("检查网络"))
        XCTAssertEqual(store.scripts.map(\.id), [a.id, b.id])
        XCTAssertTrue(store.scripts.allSatisfy(\.enabled))
        XCTAssertEqual(store.persistCount, writes)
    }
}
