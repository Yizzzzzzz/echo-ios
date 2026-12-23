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

    func testFirstSuccessWinsEvenAfterFallbackStarts() {
        for started in [false,true] {
            XCTAssertEqual(RaceDecision.next(success: true, remaining: 3, elapsed: true, gdStarted: started), .winner)
        }
        XCTAssertEqual(RaceDecision.next(success: false, remaining: 2, elapsed: false, gdStarted: false), .waitForResult)
        XCTAssertEqual(RaceDecision.next(success: false, remaining: 2, elapsed: true, gdStarted: false), .startGD)
        XCTAssertEqual(RaceDecision.next(success: false, remaining: 0, elapsed: false, gdStarted: false), .startGD)
        XCTAssertEqual(RaceDecision.next(success: false, remaining: 1, elapsed: true, gdStarted: true), .waitForResult)
        XCTAssertEqual(RaceDecision.next(success: false, remaining: 0, elapsed: true, gdStarted: true), .exhausted)
    }

    func testScriptSlotReservationAndFairness() {
        XCTAssertNil(ScriptLane.next(occupied: 3, searching: true, cross: false, regular: true, burst: 0))
        XCTAssertEqual(ScriptLane.next(occupied: 3, searching: true, cross: true, regular: true, burst: 0), .cross)
        XCTAssertEqual(ScriptLane.next(occupied: 3, searching: false, cross: true, regular: true, burst: 3), .regular)
        XCTAssertNil(ScriptLane.next(occupied: 4, searching: false, cross: true, regular: true, burst: 0))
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
}
