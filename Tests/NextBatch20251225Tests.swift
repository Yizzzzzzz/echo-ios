import XCTest
@testable import Echo

final class NextBatch20251225Tests: XCTestCase {
    private func makeSong(
        platform: Platform = .netease,
        id: String = "1001",
        title: String = "晴天",
        artist: String = "周杰伦",
        duration: TimeInterval? = 269,
        raw: [String: String] = [:]
    ) -> Song {
        Song(
            platform: platform,
            platformId: id,
            title: title,
            artist: artist,
            album: "叶惠美",
            coverURL: nil,
            duration: duration,
            raw: raw
        )
    }

    private func makeTempDir(_ prefix: String) -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("\(prefix)-\(UUID().uuidString)", isDirectory: true)
    }

    // MARK: - 1. Preview / Trial Detection

    func testPreviewDurationAndReadyVerdictRules() {
        // Expected < 60s or nil never misclassified as preview
        XCTAssertFalse(isPreviewDuration(expected: nil, actual: 20))
        XCTAssertFalse(isPreviewDuration(expected: 59, actual: 20))
        XCTAssertFalse(isPreviewDuration(expected: 200, actual: nil))
        XCTAssertFalse(isPreviewDuration(expected: 200, actual: 0))
        XCTAssertFalse(isPreviewDuration(expected: 200, actual: .nan))

        // Boundary at 60% of expected (expected=200 -> threshold=120)
        XCTAssertTrue(isPreviewDuration(expected: 200, actual: 30))
        XCTAssertTrue(isPreviewDuration(expected: 200, actual: 119.9))
        XCTAssertFalse(isPreviewDuration(expected: 200, actual: 120.0))
        XCTAssertFalse(isPreviewDuration(expected: 200, actual: 198.0))

        // Ready-to-play verdict preserves <=15s short prompt separately from 16s..59% preview clip
        XCTAssertEqual(evaluateReadyDuration(expected: 200, actual: 12), .shortPrompt)
        XCTAssertEqual(evaluateReadyDuration(expected: 200, actual: 15), .shortPrompt)
        XCTAssertEqual(evaluateReadyDuration(expected: 200, actual: 30), .previewClip)
        XCTAssertEqual(evaluateReadyDuration(expected: 200, actual: 60), .previewClip)
        XCTAssertEqual(evaluateReadyDuration(expected: 200, actual: 150), .acceptable)
        XCTAssertEqual(evaluateReadyDuration(expected: 45, actual: 10), .acceptable)

        // Probe outcomes: timeout / indefinite / failed must allow; definite short duration eliminates
        XCTAssertTrue(AudioDurationProbe.shouldEliminate(expected: 240, outcome: .duration(45)))
        XCTAssertFalse(AudioDurationProbe.shouldEliminate(expected: 240, outcome: .duration(230)))
        XCTAssertFalse(AudioDurationProbe.shouldEliminate(expected: 240, outcome: .timedOut))
        XCTAssertFalse(AudioDurationProbe.shouldEliminate(expected: 240, outcome: .indefinite))
        XCTAssertFalse(AudioDurationProbe.shouldEliminate(expected: 240, outcome: .failed))
    }

    @MainActor
    func testPreviewOnlyFailurePrompt() {
        let decision = AudioPlayerManager.playbackFailureMessage(
            error: ResolverError.previewOnly,
            isResolutionFailure: true,
            hasCustomSources: true
        )
        XCTAssertEqual(decision.errorMessage, AudioPlayerManager.previewOnlyFailureMessage)
        XCTAssertTrue(decision.errorMessage.contains("试听"))
        XCTAssertFalse(decision.shouldPromptImportSource)
    }

    // MARK: - 2. Race Arbitration, Grace Short-Circuit, Negative Cache & Epoch

    func testRaceArbitrationDirectBeatsAlternateWithinGrace() async throws {
        let altURL = try XCTUnwrap(URL(string: "https://cdn.example.com/alt.mp3"))
        let directURL = try XCTUnwrap(URL(string: "https://cdn.example.com/direct.mp3"))

        let lanes = [
            PlaybackRaceLane(name: "direct", maxPriority: .direct) {
                try? await Task.sleep(for: .milliseconds(35))
                return (.direct, ResolvedAudio(url: directURL, sourceName: "直链"))
            },
            PlaybackRaceLane(name: "import", maxPriority: .alternate) {
                return (.alternate, ResolvedAudio(url: altURL, sourceName: "导入"))
            }
        ]

        let winner = await PlaybackRaceEngine.run(
            lanes: lanes,
            config: PlaybackRaceConfig(exactGraceMS: 120, directGraceMS: 250, gdDelayMS: 1_000)
        )
        XCTAssertEqual(winner?.url, directURL)
    }

    func testRaceArbitrationGraceShortCircuitsWhenHigherLinesDefinitivelyFail() async throws {
        let altURL = try XCTUnwrap(URL(string: "https://cdn.example.com/alt.mp3"))
        let start = ContinuousClock.now

        let lanes = [
            PlaybackRaceLane(name: "direct", maxPriority: .direct) {
                try? await Task.sleep(for: .milliseconds(25))
                return nil
            },
            PlaybackRaceLane(name: "cross", maxPriority: .exact) {
                try? await Task.sleep(for: .milliseconds(40))
                return nil
            },
            PlaybackRaceLane(name: "import", maxPriority: .alternate) {
                return (.alternate, ResolvedAudio(url: altURL, sourceName: "导入"))
            }
        ]

        // Huge grace windows (5000ms) prove short-circuit happened immediately upon failure rather than sleeping.
        let winner = await PlaybackRaceEngine.run(
            lanes: lanes,
            config: PlaybackRaceConfig(exactGraceMS: 4_000, directGraceMS: 5_000, gdDelayMS: 10_000)
        )
        let elapsed = ContinuousClock.now - start

        XCTAssertEqual(winner?.url, altURL)
        XCTAssertLessThan(elapsed, .seconds(1))
    }

    func testRaceArbitrationStartsGDImmediatelyWhenAllPrimaryLanesFail() async throws {
        let gdURL = try XCTUnwrap(URL(string: "https://cdn.example.com/gd.mp3"))
        let start = ContinuousClock.now

        let lanes = [
            PlaybackRaceLane(name: "direct", maxPriority: .direct) { nil },
            PlaybackRaceLane(name: "cross", maxPriority: .exact) { nil }
        ]

        let winner = await PlaybackRaceEngine.run(
            lanes: lanes,
            config: PlaybackRaceConfig(exactGraceMS: 400, directGraceMS: 650, gdDelayMS: 5_000),
            gdFallback: {
                ResolvedAudio(
                    url: gdURL,
                    sourceName: "GD音乐台",
                    playbackSource: PlaybackSource(kind: .gd, platform: "netease", trackId: "1")
                )
            }
        )
        let elapsed = ContinuousClock.now - start

        XCTAssertEqual(winner?.url, gdURL)
        XCTAssertLessThan(elapsed, .seconds(1))
    }

    func testRaceArbitrationStopsWhenRequestEpochAdvances() async throws {
        let epochTracker = PlaybackRequestEpoch()
        let captured = epochTracker.current
        let url = try XCTUnwrap(URL(string: "https://cdn.example.com/late.mp3"))

        let lanes = [
            PlaybackRaceLane(name: "direct", maxPriority: .direct) {
                try? await Task.sleep(for: .milliseconds(40))
                epochTracker.advance()
                return (.direct, ResolvedAudio(url: url, sourceName: "直链"))
            }
        ]

        let winner = await PlaybackRaceEngine.run(
            lanes: lanes,
            config: PlaybackRaceConfig(exactGraceMS: 100, directGraceMS: 200, gdDelayMS: 1_000),
            isEpochCurrent: { epochTracker.isCurrent(captured) }
        )
        XCTAssertNil(winner)
    }

    func testCrossPlatformNegativeCacheTTLRules() {
        let cache = CrossPlatformNegativeCache(capacity: 10)
        let s1 = makeSong(id: "1", title: "Alpha")
        let s2 = makeSong(id: "2", title: "Beta")
        let s3 = makeSong(id: "3", title: "Gamma")
        let now = Date(timeIntervalSince1970: 1_000)

        // noCandidates -> 5 min (300s)
        cache.record(for: s1, reason: .noCandidates, now: now)
        XCTAssertTrue(cache.isNegativeCached(for: s1, now: now.addingTimeInterval(299)))
        XCTAssertFalse(cache.isNegativeCached(for: s1, now: now.addingTimeInterval(300)))

        // allFailed -> 60s
        cache.record(for: s2, reason: .allFailed, now: now)
        XCTAssertTrue(cache.isNegativeCached(for: s2, now: now.addingTimeInterval(59)))
        XCTAssertFalse(cache.isNegativeCached(for: s2, now: now.addingTimeInterval(60)))

        // overallTimeout -> NOT cached (0s)
        cache.record(for: s3, reason: .overallTimeout, now: now)
        XCTAssertFalse(cache.isNegativeCached(for: s3, now: now))

        // Invalidate clears immediately
        cache.record(for: s1, reason: .noCandidates, now: now)
        cache.invalidate(for: s1)
        XCTAssertFalse(cache.isNegativeCached(for: s1, now: now))
    }

    // MARK: - 3A. PlaybackSourceStore (Record / Invalidate / Duration Compat / Migration / LRU)

    func testPlaybackSourceEncodingAndCanonicalIdentity() {
        let cross = PlaybackSource(kind: .cross, platform: "kg", trackId: "abc_123")
        XCTAssertEqual(PlaybackSource.decodeString(cross.encodeString()), cross)
        XCTAssertEqual(PlaybackSource.decodeString("1:direct:wy:"), PlaybackSource(kind: .direct, platform: "wy"))
        XCTAssertEqual(PlaybackSource.decodeString("1:import:tx:"), PlaybackSource(kind: .imported, platform: "tx"))
        XCTAssertNil(PlaybackSource.decodeString("1:gd:wy:123"))
        XCTAssertNil(PlaybackSource.decodeString("2:direct:wy:"))
        XCTAssertNil(PlaybackSource.decodeString("1:direct:unknown:"))

        // Canonical identity matches across platforms, separates versions, enforces duration compat (±3s / ±2%)
        let netease = makeSong(platform: .netease, id: "1", title: "晴天", artist: "周杰伦", duration: 269)
        let qq = makeSong(platform: .qq, id: "Q1", title: " 晴天 ", artist: "周杰伦", duration: 271)
        let live = makeSong(platform: .qq, id: "Q2", title: "晴天 (Live)", artist: "周杰伦", duration: 269)
        XCTAssertEqual(netease.canonicalBaseKey(), qq.canonicalBaseKey())
        XCTAssertNotEqual(netease.canonicalBaseKey(), live.canonicalBaseKey())

        XCTAssertTrue(CanonicalSongIdentity.isDurationCompatible(269, 271))
        XCTAssertTrue(CanonicalSongIdentity.isDurationCompatible(200, 204)) // 2% of 204 = 4.08s
        XCTAssertFalse(CanonicalSongIdentity.isDurationCompatible(200, 220))
        XCTAssertTrue(CanonicalSongIdentity.isDurationCompatible(nil, 200))
    }

    func testPlaybackSourceStoreAutoRecordManualProtectionAndInvalidation() throws {
        let dir = makeTempDir("EchoPinTest")
        let suite = "echo.test.pins.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer {
            try? FileManager.default.removeItem(at: dir)
            defaults.removePersistentDomain(forName: suite)
        }

        let fileURL = dir.appendingPathComponent("playback-sources.json")
        let store = PlaybackSourceStore(
            fileURL: fileURL,
            userDefaults: defaults,
            capacity: 1000,
            failureThreshold: 2,
            synchronousPersistence: true
        )

        let neteaseSong = makeSong(platform: .netease, id: "186016", title: "晴天", artist: "周杰伦", duration: 269)
        let qqSameSong = makeSong(platform: .qq, id: "0039MnYb", title: "晴天", artist: "周杰伦", duration: 270)
        let qqWrongDuration = makeSong(platform: .qq, id: "0099Diff", title: "晴天", artist: "周杰伦", duration: 150)
        let crossSource = PlaybackSource(kind: .cross, platform: "kg", trackId: "kg999")
        let gdSource = PlaybackSource(kind: .gd, platform: "netease", trackId: "186016")

        // Guardrails: listen-together, stale epoch, GD never recorded
        XCTAssertFalse(store.recordAuto(crossSource, for: neteaseSong, isListenTogetherActive: true, isEpochCurrent: true))
        XCTAssertFalse(store.recordAuto(crossSource, for: neteaseSong, isListenTogetherActive: false, isEpochCurrent: false))
        XCTAssertFalse(store.recordAuto(gdSource, for: neteaseSong))
        XCTAssertNil(store.read(for: neteaseSong))

        // Valid auto record is readable via primary key & cross-platform canonical key (duration-compatible only)
        XCTAssertTrue(store.recordAuto(crossSource, for: neteaseSong))
        XCTAssertEqual(store.read(for: neteaseSong), crossSource)
        XCTAssertEqual(store.read(for: qqSameSong), crossSource)
        XCTAssertNil(store.read(for: qqWrongDuration))

        // Repeated failure auto-invalidates auto pin at threshold = 2 (stale epoch ignored, success resets count)
        XCTAssertFalse(store.recordPinFailure(for: neteaseSong, failedSource: crossSource, isEpochCurrent: false))
        XCTAssertFalse(store.recordPinFailure(for: neteaseSong, failedSource: crossSource, isEpochCurrent: true))
        XCTAssertEqual(store.read(for: neteaseSong), crossSource) // 1 failure -> kept
        store.recordPinSuccess(for: neteaseSong, source: crossSource)
        XCTAssertFalse(store.recordPinFailure(for: neteaseSong, failedSource: crossSource, isEpochCurrent: true))
        XCTAssertEqual(store.read(for: neteaseSong), crossSource) // reset by success -> still 1 failure
        XCTAssertTrue(store.recordPinFailure(for: neteaseSong, failedSource: crossSource, isEpochCurrent: true))
        XCTAssertNil(store.read(for: neteaseSong)) // 2 consecutive failures -> invalidated!

        // Manual pin is NEVER overwritten by auto record and NEVER auto-invalidated by failure
        let manualSource = PlaybackSource(kind: .cross, platform: "kw", trackId: "")
        let autoOther = PlaybackSource(kind: .direct, platform: "wy")
        store.setManual(manualSource, for: neteaseSong)
        XCTAssertEqual(store.manualFixedSource(for: neteaseSong), .kuwo)
        _ = store.recordAuto(autoOther, for: neteaseSong)
        XCTAssertEqual(store.read(for: neteaseSong), manualSource)
        XCTAssertFalse(store.recordPinFailure(for: neteaseSong, failedSource: manualSource))
        XCTAssertFalse(store.recordPinFailure(for: neteaseSong, failedSource: manualSource))
        XCTAssertEqual(store.read(for: neteaseSong), manualSource)

        // Disk persistence round-trip
        let reloaded = PlaybackSourceStore(
            fileURL: fileURL,
            userDefaults: defaults,
            capacity: 1000,
            failureThreshold: 2,
            synchronousPersistence: true
        )
        XCTAssertEqual(reloaded.read(for: neteaseSong), manualSource)
        XCTAssertEqual(reloaded.manualFixedSource(for: neteaseSong), .kuwo)
    }

    func testPlaybackSourceStoreMigratesLegacyTitleArtistAndEnforcesLRU() throws {
        let dir = makeTempDir("EchoPinMigrate")
        let suite = "echo.test.pins.mig.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer {
            try? FileManager.default.removeItem(at: dir)
            defaults.removePersistentDomain(forName: suite)
        }

        // Write legacy fixed source directly into UserDefaults
        defaults.set("kugou", forKey: PlaybackSourceStore.legacyFixedSourcePrefix + "晴天|周杰伦")

        let fileURL = dir.appendingPathComponent("playback-sources.json")
        let store = PlaybackSourceStore(
            fileURL: fileURL,
            userDefaults: defaults,
            capacity: 4,
            synchronousPersistence: true
        )

        // Legacy key cleaned from UserDefaults on init and promoted to manual pin on read
        XCTAssertNil(defaults.string(forKey: PlaybackSourceStore.legacyFixedSourcePrefix + "晴天|周杰伦"))
        let song = makeSong(platform: .netease, id: "186016", title: "晴天", artist: "周杰伦", duration: 269)
        let entry = try XCTUnwrap(store.readEntry(for: song))
        XCTAssertTrue(entry.manual)
        XCTAssertEqual(entry.source, PlaybackSource(kind: .cross, platform: "kg", trackId: ""))

        // LRU cap enforcement (capacity = 4)
        let base = Date(timeIntervalSince1970: 10_000)
        for i in 0..<6 {
            let s = makeSong(platform: .netease, id: "id-\(i)", title: "Title\(i)", artist: "Artist\(i)", duration: 200)
            store.recordAuto(
                PlaybackSource(kind: .direct, platform: "wy"),
                for: s,
                now: base.addingTimeInterval(TimeInterval(i * 10))
            )
        }
        XCTAssertLessThanOrEqual(store.entryCount(), 4)
    }

    // MARK: - 3B. Lyrics Disk Cache (TTL / LRU / Schema Version / Preferred Source)

    func testLyricsDiskCachePersistenceTTLLRUAndPreferredSource() throws {
        let dir = makeTempDir("EchoLyricsDisk")
        defer { try? FileManager.default.removeItem(at: dir) }

        let s1 = makeSong(id: "1", title: "One", artist: "Artist", duration: 200)
        let s2 = makeSong(id: "2", title: "Two", artist: "Artist", duration: 200)
        let s3 = makeSong(id: "3", title: "Three", artist: "Artist", duration: 200)
        let now = Date(timeIntervalSince1970: 50_000)

        let wordResult = LyricFetchResult(
            lines: LyricsClient.parseYRC("[1000,500](1000,500,0)Hello"),
            sourceKey: .netease,
            sourceLabel: "网易云"
        )
        let lineResult = LyricFetchResult(
            lines: LyricsClient.lineLyrics("[00:01]World"),
            sourceKey: .kugou,
            sourceLabel: "酷狗"
        )

        let cache = LyricsCache(directory: dir, maxEntries: 2, satisfiedTTL: 3600)
        let k1 = LyricsCache.Key(song: s1, source: .netease, preferWords: true)
        let k2 = LyricsCache.Key(song: s2, source: .kugou, preferWords: true)
        let k3 = LyricsCache.Key(song: s3, source: .lrclib, preferWords: false)

        // Store s1 (word, 3600s TTL) and s2 (line in word mode, 300s TTL)
        cache.store(wordResult, for: k1, now: now)
        cache.store(lineResult, for: k2, now: now.addingTimeInterval(1))
        cache.recordPreferredSource(.kugou, for: s1, now: now)

        // Touch k1 so k2 becomes least-recently-used
        XCTAssertEqual(cache.lookup(k1, now: now.addingTimeInterval(10))?.result, wordResult)

        // Adding k3 evicts k2 (LRU cap = 2), keeping k1 and k3
        cache.store(lineResult, for: k3, now: now.addingTimeInterval(20))
        XCTAssertEqual(cache.entryCount(), 2)
        XCTAssertNil(cache.lookup(k2, now: now.addingTimeInterval(25)))
        XCTAssertNotNil(cache.lookup(k1, now: now.addingTimeInterval(25)))
        XCTAssertNotNil(cache.lookup(k3, now: now.addingTimeInterval(25)))

        // Reload fresh instance from disk — verifies atomic persistence + preferred source
        let reloaded = LyricsCache(directory: dir, maxEntries: 2, satisfiedTTL: 3600)
        XCTAssertEqual(reloaded.lookup(k1, now: now.addingTimeInterval(100))?.result, wordResult)
        XCTAssertNil(reloaded.lookup(k1, now: now.addingTimeInterval(3601)))
        XCTAssertEqual(reloaded.preferredSource(for: s1, now: now.addingTimeInterval(100)), .kugou)

        // Short negative cache TTL = 120s
        let missKey = LyricsCache.Key(song: s2, source: .amll, preferWords: true)
        reloaded.store(nil, for: missKey, now: now)
        XCTAssertNotNil(reloaded.lookup(missKey, now: now.addingTimeInterval(119)))
        XCTAssertNil(reloaded.lookup(missKey, now: now.addingTimeInterval(120)))

        // Schema version mismatch wipes stale disk cache safely
        let badIndex = Data(#"{"schemaVersion":999,"entries":{},"preferredSources":{}}"#.utf8)
        try badIndex.write(to: dir.appendingPathComponent("index.json"), options: .atomic)
        let afterUpgrade = LyricsCache(directory: dir, maxEntries: 2, satisfiedTTL: 3600)
        XCTAssertEqual(afterUpgrade.entryCount(), 0)
        XCTAssertNil(afterUpgrade.preferredSource(for: s1, now: now))
    }

    // MARK: - 4. Probe Sort Anti-Miskill & Startup Coordinator

    func testProbeSortAntiMiskillPreservesPinnedAndNeverAutoDisables() throws {
        let sPinned = LxScript(id: UUID(), name: "Pinned", text: "//", enabled: true, pinned: true)
        let sSlow = LxScript(id: UUID(), name: "Slow", text: "//", enabled: true, pinned: false)
        let sFailed = LxScript(id: UUID(), name: "Failed", text: "//", enabled: true, pinned: false)
        let sFast = LxScript(id: UUID(), name: "Fast", text: "//", enabled: true, pinned: false)
        let initial = [sPinned, sSlow, sFailed, sFast]

        // All-fail -> returns nil (anti-miskill: no reorder, no persist)
        let allFail: [UUID: LxProbeResult] = [
            sPinned.id: .timeout(5000),
            sSlow.id: .unavailable(100, "err"),
            sFailed.id: .timeout(5000),
            sFast.id: .unavailable(100, "err")
        ]
        XCTAssertNil(LxProbeSort.sortedScripts(initial, results: allFail))

        // Partial success -> pinned stays first, unpinned sorted by latency, failed sinks to bottom & stays enabled
        let mixed: [UUID: LxProbeResult] = [
            sPinned.id: .unavailable(300, "err"),
            sSlow.id: .available(220, ["KG"]),
            sFailed.id: .timeout(5000),
            sFast.id: .available(45, ["WY"])
        ]
        let sorted = try XCTUnwrap(LxProbeSort.sortedScripts(initial, results: mixed))
        XCTAssertEqual(sorted.map(\.id), [sPinned.id, sFast.id, sSlow.id, sFailed.id])
        XCTAssertTrue(sorted.allSatisfy(\.enabled))

        // Legacy JSON without `pinned` decodes with pinned == false
        let legacyJSON = #"{"id":"00000000-0000-0000-0000-000000000001","name":"Old","text":"//","enabled":true}"#
        let decoded = try JSONDecoder().decode(LxScript.self, from: Data(legacyJSON.utf8))
        XCTAssertFalse(decoded.pinned)
    }

    @MainActor
    func testProbeCoordinatorOfflineSkipMutexYieldAndAllFailNoPersist() async throws {
        let suite = "echo.test.lx.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let store = LxScriptStore(userDefaults: defaults)
        let s1 = try store.importScript(text: "lx.send('inited', {});", name: "S1")
        let s2 = try store.importScript(text: "lx.send('inited', {});", name: "S2")
        let baselinePersists = store.persistCount

        // 1. Offline skips startup probe completely
        let offlineCounter = RunCounter()
        let offlineCoordinator = LxProbeCoordinator(
            store: store,
            isOnline: { false },
            yieldToPlayback: {},
            runner: { _, _, _, _ in await offlineCounter.increment() }
        )
        _ = await offlineCoordinator.probeOnStartupIfNeeded()
        let offlineRuns = await offlineCounter.count
        XCTAssertEqual(offlineRuns, 0)

        // 2. All-fail probe does NOT change order or persist
        let allFailCoordinator = LxProbeCoordinator(
            store: store,
            isOnline: { true },
            yieldToPlayback: {},
            runner: { scripts, _, _, onResult in
                for script in scripts {
                    await onResult(script.id, .timeout(5000))
                }
            }
        )
        _ = await allFailCoordinator.probeOnStartupIfNeeded()
        XCTAssertEqual(store.scripts.map(\.id), [s1.id, s2.id])
        XCTAssertEqual(store.persistCount, baselinePersists)

        // 3. Manual probing waits for startup and uses its sorted snapshot. Only startup yields to playback.
        let runCounter = RunCounter()
        let yieldCounter = RunCounter()
        let gate = AsyncBarrier()
        let mutexCoordinator = LxProbeCoordinator(
            store: store,
            isOnline: { true },
            yieldToPlayback: { await yieldCounter.increment() },
            runner: { scripts, _, beforeEach, onResult in
                await runCounter.increment()
                await gate.markEntered()
                await gate.waitRelease()
                for (idx, script) in scripts.enumerated() {
                    if let beforeEach { await beforeEach() }
                    let latency = idx == 0 ? 300 : 40
                    await onResult(script.id, .available(latency, ["WY"]))
                }
            }
        )
        let startupTask = Task { await mutexCoordinator.probeOnStartupIfNeeded() }
        await gate.waitEntered()
        let releaseStartup = Task { @MainActor in await gate.release() }
        let manualResults = await mutexCoordinator.probeManually()
        await releaseStartup.value
        let startupResults = await startupTask.value

        let totalRuns = await runCounter.count
        let totalYields = await yieldCounter.count
        XCTAssertEqual(totalRuns, 2)
        XCTAssertEqual(totalYields, 2)
        // The second row is faster in each round. Startup moves S2 first, then manual moves S1 first.
        XCTAssertEqual(startupResults[s2.id]?.latency, 40)
        XCTAssertEqual(manualResults[s1.id]?.latency, 40)
        XCTAssertEqual(store.scripts.map(\.id), [s1.id, s2.id])

        // 4. Cold-start guard: second call to probeOnStartupIfNeeded is a no-op
        _ = await mutexCoordinator.probeOnStartupIfNeeded()
        let afterSecondStartup = await runCounter.count
        XCTAssertEqual(afterSecondStartup, 2)

        // 5. PlaybackActivityGate blocks background waiter while playback resolve is active
        let activityGate = PlaybackActivityGate()
        await activityGate.beginPlaybackResolve()
        let isResolving = await activityGate.isPlaybackResolving
        XCTAssertTrue(isResolving)
        let waiterFinished = RunCounter()
        let waitTask = Task {
            await activityGate.waitUntilIdle()
            await waiterFinished.increment()
        }
        await Task.yield()
        let beforeEnd = await waiterFinished.count
        XCTAssertEqual(beforeEnd, 0)
        await activityGate.endPlaybackResolve()
        await waitTask.value
        let afterEnd = await waiterFinished.count
        XCTAssertEqual(afterEnd, 1)
    }

    // MARK: - 6 & 7. Play Mode Popup Tracker & Play-All Tap Guard

    func testPlayModePopupTrackerCyclesWithoutClosingAndGuardsGenerations() {
        var tracker = PlayModePopupTracker()
        XCTAssertFalse(tracker.isPresented)

        // First tap opens without cycling
        let first = tracker.tapButton()
        XCTAssertTrue(tracker.isPresented)
        XCTAssertFalse(first.shouldCycle)

        // Second tap cycles while staying open and invalidates first timer generation
        let second = tracker.tapButton()
        XCTAssertTrue(tracker.isPresented)
        XCTAssertTrue(second.shouldCycle)
        XCTAssertNotEqual(first.generation, second.generation)

        // Stale timer from first tap MUST NOT close popup
        XCTAssertFalse(tracker.autoClose(for: first.generation))
        XCTAssertTrue(tracker.isPresented)

        // Item tap keeps popup open and bumps generation again
        let itemGen = tracker.tapItem()
        XCTAssertFalse(tracker.autoClose(for: second.generation))
        XCTAssertTrue(tracker.isPresented)

        // Matching generation closes popup cleanly after 2s idle
        XCTAssertTrue(tracker.autoClose(for: itemGen))
        XCTAssertFalse(tracker.isPresented)
    }

    func testPlayAllTapGuardDisabledWhenEmptyOrLoadingAndBlocksDoubleTap() {
        var guardState = PlayAllTapGuard()
        XCTAssertFalse(guardState.shouldTrigger(now: 1.0, isEmpty: true, isLoading: false))
        XCTAssertFalse(guardState.shouldTrigger(now: 1.0, isEmpty: false, isLoading: true))

        XCTAssertTrue(guardState.shouldTrigger(now: 1.0, isEmpty: false, isLoading: false))
        // Rapid second tap within 0.45s cooldown is blocked
        XCTAssertFalse(guardState.shouldTrigger(now: 1.2, isEmpty: false, isLoading: false))
        XCTAssertFalse(guardState.shouldTrigger(now: 1.44, isEmpty: false, isLoading: false))
        // After cooldown elapses, tap succeeds again
        XCTAssertTrue(guardState.shouldTrigger(now: 1.46, isEmpty: false, isLoading: false))
    }
}

private actor RunCounter {
    var count = 0
    func increment() { count += 1 }
}

private actor AsyncBarrier {
    private var entered = false
    private var released = false
    private var enteredWaiters: [CheckedContinuation<Void, Never>] = []
    private var releaseWaiters: [CheckedContinuation<Void, Never>] = []

    func markEntered() {
        entered = true
        let waiters = enteredWaiters
        enteredWaiters.removeAll()
        for w in waiters { w.resume() }
    }

    func waitEntered() async {
        guard !entered else { return }
        await withCheckedContinuation { enteredWaiters.append($0) }
    }

    func release() {
        released = true
        let waiters = releaseWaiters
        releaseWaiters.removeAll()
        for w in waiters { w.resume() }
    }

    func waitRelease() async {
        guard !released else { return }
        await withCheckedContinuation { releaseWaiters.append($0) }
    }
}
