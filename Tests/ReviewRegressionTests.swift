import XCTest
@testable import Echo

final class ReviewRegressionTests: XCTestCase {
    private func song(_ platform: Platform, duration: Double = 200) -> Song {
        Song(platform: platform, platformId: "\(duration)", title: "Example", artist: "Singer",
             album: nil, coverURL: nil, duration: duration, raw: [:])
    }

    func testSearchFindsBothAutoSkipControls() {
        for query in [" 自动跳过 ", "播放失败时自动跳过", "播放时自动跳过不喜欢"] {
            XCTAssertTrue(SettingsEntrySpec.playerPage.matches(query))
        }
        XCTAssertFalse(SettingsEntrySpec.playerPage.matches("封面取色"))
    }

    func testStalledPlayerRetriesEvenIfTapSamplesKeepComing() {
        var monitor = AudioTapWatchdog(position: 42, now: 100)
        XCTAssertEqual(monitor.check(position: 42, samples: 1, failed: false, now: 101), .keep)
        XCTAssertEqual(monitor.check(position: 42, samples: 2, failed: false, now: 102), .retryWithoutTap)
    }

    func testHealthyPlaybackOnlyDropsBrokenMeter() {
        var monitor = AudioTapWatchdog(position: 1, now: 0)
        XCTAssertEqual(monitor.check(position: 2, samples: 0, failed: false, now: 1), .keep)
        XCTAssertEqual(monitor.check(position: 4, samples: 0, failed: false, now: 3), .detach)
        XCTAssertEqual(monitor.check(position: 5, samples: 1, failed: true, now: 4), .detach)
    }

    func testNegativeCacheIsScopedToQualityAndSources() {
        let cache = CrossPlatformNegativeCache()
        let track = song(.qq)
        cache.record(for: track, reason: .noCandidates, scope: "320k|A")
        XCTAssertFalse(cache.isNegativeCached(for: track, scope: "128k|A"))
        XCTAssertFalse(cache.isNegativeCached(for: track, scope: "320k|A,B"))
        XCTAssertTrue(cache.isNegativeCached(for: track, scope: "320k|A"))
    }

    func testAutomaticPinSurvivesCandidateDecorationAndBackup() throws {
        let pin = PlaybackSource(kind: .direct, platform: "kg")
        let url = try XCTUnwrap(URL(string: "https://example.org/audio.mp3"))
        let backup = try XCTUnwrap(URL(string: "https://example.org/backup.mp3"))
        var audio = ResolvedAudio(url: url, sourceName: "test", backupURLs: [backup])
        audio.candidateID = "direct:kg"
        audio.attemptedPin = pin
        let next = audio.withSource(pin).withProbedDuration(200).replacingURL(backup, backups: [])
        XCTAssertEqual(next.attemptedPin, pin)
        XCTAssertEqual(next.candidateID, audio.candidateID)
        XCTAssertEqual(next.playbackSource, pin)
        XCTAssertNil(next.probedDuration)
    }

    func testManualSourceProtectsAliasesAndOtherCutsDoNotRetimeIt() throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = PlaybackSourceStore(fileURL: nil, userDefaults: defaults)
        let auto = PlaybackSource(kind: .direct, platform: "kg")
        store.recordAuto(auto, for: song(.kugou))
        store.setManualFixed(.kuwo, for: song(.qq))
        XCTAssertEqual(store.manualFixedSource(for: song(.kugou)), .kuwo)
        XCTAssertFalse(store.recordAuto(auto, for: song(.netease)))
        store.recordAuto(auto, for: song(.kugou, duration: 90))
        XCTAssertEqual(store.manualFixedSource(for: song(.netease)), .kuwo)
        XCTAssertEqual(store.manualFixedSource(for: song(.netease, duration: 90)), .auto)
    }

    func testPlaybackSkipsExtraRequestsForSignedURLsAndPlaylists() async throws {
        for path in ["audio.mp3?token=one", "index.M3U8", "index.m3u"] {
            let url = try XCTUnwrap(URL(string: "https://example.org/" + path))
            let outcome = await AudioDurationProbe.probeForPlayback(url: url, headers: [:])
            XCTAssertEqual(outcome, .indefinite)
        }
    }

    @MainActor
    func testStartupSkipsDisabledScripts() async throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = LxScriptStore(userDefaults: defaults)
        let disabled = try store.importScript(text: "// disabled")
        let enabled = try store.importScript(text: "// enabled")
        store.setEnabled(id: disabled.id, enabled: false)
        let coordinator = LxProbeCoordinator(store: store, isOnline: { true }, runner: { scripts, _, _, result in
            for script in scripts { await result(script.id, .available(1, ["KG"])) }
        })
        let results = await coordinator.probeOnStartupIfNeeded()
        XCTAssertEqual(Array(results.keys), [enabled.id])
        XCTAssertFalse(store.scripts.first(where: { $0.id == disabled.id })?.enabled ?? true)
    }

    #if canImport(JavaScriptCore)
    func testScriptCanFinishAndIssueLateRequestsWithoutRevivingRuntime() async {
        let script = LxScript(id: UUID(), name: "late requests", text: """
        __done('https://example.org/done.mp3');
        for (let i = 0; i < 20; ++i) lx.request('http://127.0.0.1:1/');
        """, enabled: true)
        for _ in 0..<5 {
            let audio = await LxScriptEngine.run(script, song(.qq), "320k")
            XCTAssertEqual(audio?.url.lastPathComponent, "done.mp3")
        }
    }
    #endif
}
