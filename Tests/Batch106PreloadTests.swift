import XCTest
@testable import Echo

final class Batch106PreloadTests: XCTestCase {
    private func makeSong(
        platform: Platform = .netease,
        id: String,
        title: String? = nil,
        artist: String = "周杰伦",
        duration: TimeInterval? = 240,
        raw: [String: String] = [:]
    ) -> Song {
        Song(
            platform: platform,
            platformId: id,
            title: title ?? "Song \(id)",
            artist: artist,
            album: nil,
            coverURL: nil,
            duration: duration,
            raw: raw
        )
    }

    private func makeResolvedAudio(
        url: String = "https://cdn.example.com/audio/track.mp3?token=SECRET_TOKEN&sig=abc123",
        sourceName: String = "野花音源 · 酷我",
        headers: [String: String] = ["Referer": "https://www.bilibili.com", "Cookie": "SESSDATA=supersecret"],
        backupURLs: [URL] = [],
        kind: PlaybackSourceKind = .cross,
        platformCode: String = "kw",
        candidateID: String? = "script1:netease:100"
    ) throws -> ResolvedAudio {
        let parsedURL = try XCTUnwrap(URL(string: url))
        var audio = ResolvedAudio(
            url: parsedURL,
            sourceName: sourceName,
            headers: headers,
            backupURLs: backupURLs,
            playbackSource: PlaybackSource(kind: kind, platform: platformCode)
        )
        audio.candidateID = candidateID
        return audio
    }

    private func makeGateInput(
        prefetchEnabled: Bool = true,
        wantsPlayback: Bool = true,
        wifiOnly: Bool = false,
        isOnWifi: Bool = true,
        isCellularOnly: Bool = false,
        isConnected: Bool = true,
        isListenTogether: Bool = false,
        isDlnaCasting: Bool = false,
        playMode: PlayMode = .sequence,
        currentSongId: String? = "netease:1",
        nextSong: Song? = nil,
        isNextSongDownloaded: Bool = false,
        isNextSongLocal: Bool = false
    ) -> PrefetchGateInput {
        PrefetchGateInput(
            prefetchEnabled: prefetchEnabled,
            wantsPlayback: wantsPlayback,
            wifiOnly: wifiOnly,
            isOnWifi: isOnWifi,
            isCellularOnly: isCellularOnly,
            isConnected: isConnected,
            isListenTogether: isListenTogether,
            isDlnaCasting: isDlnaCasting,
            playMode: playMode,
            currentSongId: currentSongId,
            nextSong: nextSong ?? makeSong(id: "2"),
            isNextSongDownloaded: isNextSongDownloaded,
            isNextSongLocal: isNextSongLocal
        )
    }

    // MARK: - 1. 队列变更重对准（换歌单、模式切换、增删、手动切歌、随机一致）

    func testQueueRealignmentForSequenceShuffleRepeatOneAndEdits() {
        let a = makeSong(id: "a")
        let b = makeSong(id: "b")
        let c = makeSong(id: "c")
        let d = makeSong(id: "d")

        var planner = NextTrackAlignmentPlanner()

        // 顺序播放：正常对准下一首，单曲队列不预取自己
        XCTAssertEqual(planner.nextIndexForPrefetch(in: [a, b, c], current: 0, mode: .sequence, excluding: []), 1)
        XCTAssertEqual(planner.nextIndexForPrefetch(in: [a, b, c], current: 0, mode: .sequence, excluding: [b.id]), 2)
        XCTAssertNil(planner.nextIndexForPrefetch(in: [a], current: 0, mode: .sequence, excluding: []))

        // 单曲循环：预取返回 nil（不预取自己），但手动切歌仍可切到下一首
        XCTAssertNil(planner.nextIndexForPrefetch(in: [a, b, c], current: 0, mode: .repeatOne, excluding: []))
        XCTAssertEqual(planner.consumeNextIndexForAdvance(in: [a, b, c], current: 0, mode: .repeatOne, excluding: []), 1)

        // 随机模式：预取锁定下一首，切歌推进命中同一首
        let pickedFirst = planner.nextIndexForPrefetch(
            in: [a, b, c, d],
            current: 0,
            mode: .shuffle,
            excluding: [],
            pickRandom: { $0.last }
        )
        XCTAssertEqual(pickedFirst, 3)
        XCTAssertEqual(planner.plannedShuffleNextSongID, d.id)

        // 队列末尾插入/删除无关曲目时保持锁定同一首
        let keptAfterEdit = planner.nextIndexForPrefetch(
            in: [a, c, d],
            current: 0,
            mode: .shuffle,
            excluding: [],
            pickRandom: { $0.first }
        )
        XCTAssertEqual(keptAfterEdit, 2)
        XCTAssertEqual(planner.plannedShuffleNextSongID, d.id)

        // 随机模式「下一首播放」插队后立即改对准插队曲目
        planner.pinShuffleNext(songId: b.id)
        let afterEnqueueNext = planner.nextIndexForPrefetch(
            in: [a, b, c, d],
            current: 0,
            mode: .shuffle,
            excluding: [],
            pickRandom: { $0.last }
        )
        XCTAssertEqual(afterEnqueueNext, 1)

        // 切歌消费锁定目标，避免随机模式预取与实际切歌错位
        let advanced = planner.consumeNextIndexForAdvance(
            in: [a, b, c, d],
            current: 0,
            mode: .shuffle,
            excluding: [],
            pickRandom: { $0.last }
        )
        XCTAssertEqual(advanced, 1)
        XCTAssertNil(planner.plannedShuffleNextSongID)

        // 删除已锁定的随机下一首后自动重对准剩余可播曲目
        _ = planner.nextIndexForPrefetch(
            in: [a, b, c],
            current: 0,
            mode: .shuffle,
            excluding: [],
            pickRandom: { $0.last }
        )
        XCTAssertEqual(planner.plannedShuffleNextSongID, c.id)
        let afterRemovingPlanned = planner.nextIndexForPrefetch(
            in: [a, b],
            current: 0,
            mode: .shuffle,
            excluding: [],
            pickRandom: { $0.first }
        )
        XCTAssertEqual(afterRemovingPlanned, 1)
        XCTAssertEqual(planner.plannedShuffleNextSongID, b.id)
    }

    func testPrefetchTargetTrackerCancelsOldTargetAndKeepsUnchangedTarget() {
        var tracker = PrefetchTargetTracker()
        let sigB = PrefetchTargetSignature(songId: "netease:b", songTitle: "B", quality: "320k", fixedSource: .auto)
        let sigC = PrefetchTargetSignature(songId: "netease:c", songTitle: "C", quality: "320k", fixedSource: .auto)

        // 首次启动预取 B
        let first = tracker.realign(to: sigB, reason: .currentPlaybackStarted)
        XCTAssertEqual(first, .start(generation: 1, cancellingPreviousSongId: nil, cancellingPreviousTitle: nil))

        // 无关队列改动未改变下一首 -> 保持在途任务不重复取消
        XCTAssertEqual(tracker.realign(to: sigB, reason: .queueChanged), .keepCurrent)

        // 队列改动/切模式导致下一首变为 C -> 取消旧目标 B 并启动新目标 C
        let switched = tracker.realign(to: sigC, reason: .queueChanged)
        XCTAssertEqual(switched, .start(generation: 2, cancellingPreviousSongId: "netease:b", cancellingPreviousTitle: "B"))

        // 切到单曲循环或清空队列（无下一首）-> 仅取消旧目标 C
        let cleared = tracker.realign(to: nil, reason: .playModeChanged)
        XCTAssertEqual(cleared, .cancelOnly(previousSongId: "netease:c", previousTitle: "C"))
        XCTAssertEqual(tracker.realign(to: nil, reason: .queueChanged), .noop)

        // 失败目标在无关队列变化时不无限重启，仅网络/开关变化或目标变更后重跑
        let retryStart = tracker.realign(to: sigB, reason: .manualTrackSwitch)
        guard case .start(let gen, _, _) = retryStart else {
            return XCTFail("Expected .start")
        }
        tracker.markFinished(generation: gen, succeeded: false)
        XCTAssertEqual(tracker.realign(to: sigB, reason: .queueChanged), .keepCurrent)
        let netRetry = tracker.realign(to: sigB, reason: .networkChanged)
        guard case .start(let netGen, _, _) = netRetry else {
            return XCTFail("Expected restart on networkChanged")
        }
        XCTAssertGreaterThan(netGen, gen)
    }

    // MARK: - 2. 预取失败后完整竞速重试一次（含上限，不无限重试）

    func testResolveModeFullPrefetchMatchesPlaybackCapabilities() {
        XCTAssertTrue(ResolveMode.prefetch.isCompactPrefetch)
        XCTAssertFalse(ResolveMode.prefetch.allowsGdFallback)

        XCTAssertFalse(ResolveMode.prefetchFull.isCompactPrefetch)
        XCTAssertTrue(ResolveMode.prefetchFull.isPrefetch)
        XCTAssertTrue(ResolveMode.prefetchFull.allowsGdFallback)

        XCTAssertFalse(ResolveMode.normal.isCompactPrefetch)
        XCTAssertTrue(ResolveMode.normal.allowsGdFallback)
    }

    func testPrefetchRetryRunnerCompactSuccessSkipsFullRace() async throws {
        let expectedAudio = try makeResolvedAudio(sourceName: "网易云", kind: .direct, platformCode: "wy")
        let counter = CallCounter()

        let outcome = await PrefetchRetryRunner.resolve(
            compactResolve: {
                await counter.incCompact()
                return expectedAudio
            },
            fullRaceResolve: {
                await counter.incFull()
                throw URLError(.resourceUnavailable)
            }
        )

        let compactCount = await counter.compact
        let fullCount = await counter.full
        XCTAssertEqual(compactCount, 1)
        XCTAssertEqual(fullCount, 0)
        guard case .success(let audio, let pass) = outcome else {
            return XCTFail("Expected compact success")
        }
        XCTAssertEqual(pass, .compact)
        XCTAssertEqual(audio.url, expectedAudio.url)
    }

    func testPrefetchRetryRunnerRetriesFullRaceOnceOnCompactFailure() async throws {
        let gdAudio = try makeResolvedAudio(
            url: "https://gd.example.com/audio/full.mp3",
            sourceName: "GD音乐台",
            kind: .gd,
            platformCode: "netease"
        )
        let counter = CallCounter()

        let outcome = await PrefetchRetryRunner.resolve(
            compactResolve: {
                await counter.incCompact()
                throw URLError(.resourceUnavailable)
            },
            fullRaceResolve: {
                await counter.incFull()
                return gdAudio
            },
            onCompactFailed: { _ in
                await counter.incCompactFailedCallback()
            }
        )

        let compactCount = await counter.compact
        let fullCount = await counter.full
        let callbackCount = await counter.compactFailedCallbacks
        XCTAssertEqual(compactCount, 1)
        XCTAssertEqual(fullCount, 1)
        XCTAssertEqual(callbackCount, 1)
        guard case .success(let audio, let pass) = outcome else {
            return XCTFail("Expected full race retry success")
        }
        XCTAssertEqual(pass, .fullRaceRetry)
        XCTAssertEqual(audio.sourceName, "GD音乐台")
    }

    func testPrefetchRetryRunnerStopsAfterOneFullRaceRetryWithoutLooping() async {
        let counter = CallCounter()

        let outcome = await PrefetchRetryRunner.resolve(
            compactResolve: {
                await counter.incCompact()
                throw ResolverError.previewOnly
            },
            fullRaceResolve: {
                await counter.incFull()
                throw URLError(.timedOut)
            }
        )

        let compactCount = await counter.compact
        let fullCount = await counter.full
        XCTAssertEqual(compactCount, 1)
        XCTAssertEqual(fullCount, PrefetchRetryRunner.maxFullRaceRetries)
        XCTAssertEqual(fullCount, 1)
        guard case .failed(let layer, _) = outcome else {
            return XCTFail("Expected bounded failure")
        }
        XCTAssertEqual(layer, "full_race")
    }

    func testPrefetchRetryRunnerDoesNotRetryWhenCancelled() async {
        let counter = CallCounter()

        let outcome = await PrefetchRetryRunner.resolve(
            compactResolve: {
                await counter.incCompact()
                throw CancellationError()
            },
            fullRaceResolve: {
                await counter.incFull()
                throw URLError(.resourceUnavailable)
            }
        )

        let compactCount = await counter.compact
        let fullCount = await counter.full
        XCTAssertEqual(compactCount, 1)
        XCTAssertEqual(fullCount, 0)
        guard case .cancelled = outcome else {
            return XCTFail("Expected cancelled")
        }
    }

    // MARK: - 3. 直链保留/过期、安全部分字节续用、过期回退不封禁原音源

    func testPrefetchedAudioStoreRetainsDirectURLHeadersSourceAndExpires() async throws {
        let store = PrefetchedAudioStore(ttl: 600)
        let song = makeSong(id: "55", title: "晴天", artist: "周杰伦")
        let audio = try makeResolvedAudio(
            url: "https://cdn.example.com/qingtian.flac?auth=xyz",
            sourceName: "野花音源 · QQ音乐",
            headers: ["Referer": "https://y.qq.com", "User-Agent": "EchoTest"],
            backupURLs: [try XCTUnwrap(URL(string: "https://backup.example.com/qingtian.mp3"))]
        )
        let t0 = Date(timeIntervalSince1970: 1_700_000_000)
        let record = PrefetchedAudioRecord(
            songId: song.id,
            cacheKey: AudioCacheKey.identityKey(for: song),
            quality: "flac",
            fixedSource: .auto,
            audio: audio,
            resolvedAt: t0,
            resolvedPass: .fullRaceRetry,
            resolvedLayer: "cross"
        )

        // 有效期内命中并保留直链、请求头、来源、解析时间
        await store.store(record)
        let hit = await store.consume(for: song, quality: "flac", fixedSource: .auto, now: t0.addingTimeInterval(120))
        guard case .hit(let consumed, let age) = hit else {
            return XCTFail("Expected direct URL hit before TTL")
        }
        XCTAssertEqual(consumed.audio.url, audio.url)
        XCTAssertEqual(consumed.audio.headers, audio.headers)
        XCTAssertEqual(consumed.audio.sourceName, "野花音源 · QQ音乐")
        XCTAssertEqual(consumed.audio.backupURLs, audio.backupURLs)
        XCTAssertEqual(consumed.resolvedAt, t0)
        XCTAssertEqual(age, 120, accuracy: 0.01)

        // 消费一次后立即移除，避免起播失败时重复命中同一过期直链
        let second = await store.consume(for: song, quality: "flac", fixedSource: .auto, now: t0.addingTimeInterval(121))
        guard case .miss = second else {
            return XCTFail("Expected miss after single consume")
        }

        // 超过 TTL 视为过期，绝不作为成功直链返回
        await store.store(record)
        let expired = await store.consume(for: song, quality: "flac", fixedSource: .auto, now: t0.addingTimeInterval(600))
        guard case .expired(_, let expiredAge) = expired else {
            return XCTFail("Expected expired at TTL boundary")
        }
        XCTAssertEqual(expiredAge, 600, accuracy: 0.01)

        // 时钟回拨（负 age）亦按过期处理
        await store.store(record)
        let negativeAge = await store.consume(for: song, quality: "flac", fixedSource: .auto, now: t0.addingTimeInterval(-5))
        guard case .expired = negativeAge else {
            return XCTFail("Expected expired on negative clock skew")
        }

        // 音质或手动固定音源变更时不复用旧直链
        await store.store(record)
        let qualityMismatch = await store.consume(for: song, quality: "128k", fixedSource: .auto, now: t0.addingTimeInterval(10))
        guard case .qualityChanged = qualityMismatch else {
            return XCTFail("Expected qualityChanged")
        }

        await store.store(record)
        let sourceMismatch = await store.consume(for: song, quality: "flac", fixedSource: .kugou, now: t0.addingTimeInterval(10))
        guard case .sourceChanged = sourceMismatch else {
            return XCTFail("Expected sourceChanged")
        }
    }

    func testPlaybackAttemptsRecordURLOnlyExcludesExpiredURLWithoutBanningSource() throws {
        var attempts = PlaybackAttempts(scriptCount: 1)
        let expiredAudio = try makeResolvedAudio(
            url: "https://cdn.example.com/song.mp3?sign=expired",
            candidateID: "script1:netease:1"
        )
        let refreshedAudio = try makeResolvedAudio(
            url: "https://cdn.example.com/song.mp3?sign=fresh",
            candidateID: "script1:netease:1"
        )

        attempts.recordURLOnly(expiredAudio.url)

        // 同一失效直链被拒绝，但同一音源重新签发的新直链可被接受
        XCTAssertNil(attempts.accept(expiredAudio, id: "script1:netease:1"))
        XCTAssertNotNil(attempts.accept(refreshedAudio, id: "script1:netease:1"))
    }

    func testPartialAudioResumePolicyRejectsCorruptOrUnsafeResponses() throws {
        let parsed = PartialAudioResumePolicy.parseContentRange("bytes 1024-4095/8192")
        XCTAssertEqual(parsed, ParsedContentRange(start: 1024, end: 4095, total: 8192))
        XCTAssertNil(PartialAudioResumePolicy.parseContentRange("bytes */8192"))
        XCTAssertNil(PartialAudioResumePolicy.parseContentRange("bytes 4096-1024/8192"))
        XCTAssertNil(PartialAudioResumePolicy.parseContentRange("bytes 0-8192/8192"))
        XCTAssertNil(PartialAudioResumePolicy.parseContentRange("invalid"))

        // 合法 206 且起始偏移、结束偏移、总长、Content-Length 与强 ETag 完全一致 -> 允许续传
        XCTAssertEqual(
            PartialAudioResumePolicy.validateResumeResponse(
                statusCode: 206,
                contentRangeHeader: "bytes 2048-8191/8192",
                mimeType: "audio/mpeg",
                expectedOffset: 2048,
                expectedTotalLength: 8192,
                contentLength: 6144,
                contentEncoding: nil,
                responseETag: "\"etag-1\"",
                responseLastModified: nil,
                expectedETag: "\"etag-1\"",
                expectedLastModified: nil
            ),
            .append(totalLength: 8192)
        )

        // 缺少可信资源验证器（ETag/Last-Modified 皆为空）-> 拒绝拼接
        XCTAssertEqual(
            PartialAudioResumePolicy.validateResumeResponse(
                statusCode: 206,
                contentRangeHeader: "bytes 2048-8191/8192",
                mimeType: "audio/mpeg",
                expectedOffset: 2048,
                expectedTotalLength: 8192
            ),
            .rejectAndDiscard
        )

        // ETag 变化（即使总长度相同，属于不同音频资源）-> 拒绝拼接
        XCTAssertEqual(
            PartialAudioResumePolicy.validateResumeResponse(
                statusCode: 206,
                contentRangeHeader: "bytes 2048-8191/8192",
                mimeType: "audio/mpeg",
                expectedOffset: 2048,
                expectedTotalLength: 8192,
                contentLength: 6144,
                responseETag: "\"etag-2\"",
                expectedETag: "\"etag-1\""
            ),
            .rejectAndDiscard
        )

        // 压缩编码（非 identity）或非结尾子区间或 Content-Length 不匹配 -> 拒绝拼接
        XCTAssertEqual(
            PartialAudioResumePolicy.validateResumeResponse(
                statusCode: 206,
                contentRangeHeader: "bytes 2048-8191/8192",
                mimeType: "audio/mpeg",
                expectedOffset: 2048,
                expectedTotalLength: 8192,
                contentLength: 6144,
                contentEncoding: "gzip",
                responseETag: "\"etag-1\"",
                expectedETag: "\"etag-1\""
            ),
            .rejectAndDiscard
        )
        XCTAssertEqual(
            PartialAudioResumePolicy.validateResumeResponse(
                statusCode: 206,
                contentRangeHeader: "bytes 2048-4095/8192",
                mimeType: "audio/mpeg",
                expectedOffset: 2048,
                expectedTotalLength: 8192,
                contentLength: 2048,
                responseETag: "\"etag-1\"",
                expectedETag: "\"etag-1\""
            ),
            .rejectAndDiscard
        )
        XCTAssertEqual(
            PartialAudioResumePolicy.validateResumeResponse(
                statusCode: 206,
                contentRangeHeader: "bytes 2048-8191/8192",
                mimeType: "audio/mpeg",
                expectedOffset: 2048,
                expectedTotalLength: 8192,
                contentLength: 1024,
                responseETag: "\"etag-1\"",
                expectedETag: "\"etag-1\""
            ),
            .rejectAndDiscard
        )

        // 起始偏移不匹配（否则会拼出损坏音频）-> 拒绝并丢弃
        XCTAssertEqual(
            PartialAudioResumePolicy.validateResumeResponse(
                statusCode: 206,
                contentRangeHeader: "bytes 0-8191/8192",
                mimeType: "audio/mpeg",
                expectedOffset: 2048,
                expectedTotalLength: 8192,
                responseETag: "\"etag-1\"",
                expectedETag: "\"etag-1\""
            ),
            .rejectAndDiscard
        )

        // 总长度不匹配 -> 拒绝并丢弃
        XCTAssertEqual(
            PartialAudioResumePolicy.validateResumeResponse(
                statusCode: 206,
                contentRangeHeader: "bytes 2048-9999/10000",
                mimeType: "audio/mpeg",
                expectedOffset: 2048,
                expectedTotalLength: 8192,
                responseETag: "\"etag-1\"",
                expectedETag: "\"etag-1\""
            ),
            .rejectAndDiscard
        )

        // 200 OK -> 从 0 重写
        XCTAssertEqual(
            PartialAudioResumePolicy.validateResumeResponse(
                statusCode: 200,
                contentRangeHeader: nil,
                mimeType: "audio/mpeg",
                expectedOffset: 2048,
                expectedTotalLength: 8192
            ),
            .restartFromZero
        )

        // HTML/JSON 错误页或 416 -> 拒绝并丢弃
        XCTAssertEqual(
            PartialAudioResumePolicy.validateResumeResponse(
                statusCode: 200,
                contentRangeHeader: nil,
                mimeType: "text/html",
                expectedOffset: 0,
                expectedTotalLength: nil
            ),
            .rejectAndDiscard
        )
        XCTAssertEqual(
            PartialAudioResumePolicy.validateResumeResponse(
                statusCode: 416,
                contentRangeHeader: nil,
                mimeType: "audio/mpeg",
                expectedOffset: 2048,
                expectedTotalLength: 8192
            ),
            .rejectAndDiscard
        )

        XCTAssertTrue(PartialAudioResumePolicy.looksLikeErrorPayload(Data("<!DOCTYPE html><html>403</html>".utf8), mimeType: nil))
        XCTAssertTrue(PartialAudioResumePolicy.looksLikeErrorPayload(Data("{\"code\":403,\"msg\":\"expired\"}".utf8), mimeType: nil))
        XCTAssertFalse(PartialAudioResumePolicy.looksLikeErrorPayload(Data([0x49, 0x44, 0x33, 0x03, 0x00, 0x00]), mimeType: "audio/mpeg"))
        XCTAssertFalse(PartialAudioResumePolicy.looksLikeErrorPayload(Data("fLaC\u{00}\u{00}\u{00}\u{22}".utf8), mimeType: "audio/flac"))
    }

    func testCacheStoreTakeVerifiedPartialAudioValidatesDiskSizeAndDiscardsCorruptFiles() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("EchoPreloadPartial-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = CacheStore(directory: dir)
        let remoteURL = try XCTUnwrap(URL(string: "https://cdn.example.com/safe.mp3"))
        let cacheKey = "song:test|artist"
        let partURL = await store.sharedPartFileURL(cacheKey: cacheKey, remoteURL: remoteURL)

        // 合法部分字节：磁盘大小与登记字节数一致
        try Data(repeating: 0xAA, count: 2048).write(to: partURL)
        let validPartial = VerifiedPartialAudio(
            partURL: partURL,
            remoteURL: remoteURL,
            cacheKey: cacheKey,
            writtenBytes: 2048,
            expectedLength: 8192,
            eTag: "\"etag-1\"",
            lastModified: nil,
            mimeType: "audio/mpeg",
            acceptsByteRanges: true
        )
        XCTAssertEqual(validPartial.ifRangeValue, "\"etag-1\"")
        await store.registerVerifiedPartial(validPartial)
        let taken = await store.takeVerifiedPartialAudio(for: cacheKey, remoteURL: remoteURL)
        XCTAssertEqual(taken, validPartial)

        // 磁盘被截断（字节数不符）-> 必须拒绝续用并删除损坏文件
        try Data(repeating: 0xBB, count: 1000).write(to: partURL)
        await store.registerVerifiedPartial(validPartial)
        let rejected = await store.takeVerifiedPartialAudio(for: cacheKey, remoteURL: remoteURL)
        XCTAssertNil(rejected)
        XCTAssertFalse(FileManager.default.fileExists(atPath: partURL.path))
    }

    // MARK: - 4. 开关 / Wi-Fi 门控与默认值

    func testPrefetchSettingsDefaultsAndWifiGating() throws {
        let suite = "echo.test.prefetch.settings.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        // 默认值不变：后台预取下一首默认开、仅 Wi-Fi 默认关
        XCTAssertTrue(CacheBehaviorSettings.prefetchNextEnabled(in: defaults))
        XCTAssertFalse(CacheBehaviorSettings.prefetchWifiOnly(in: defaults))

        // 关开关不预取
        XCTAssertEqual(
            PrefetchGate.evaluate(makeGateInput(prefetchEnabled: false)),
            .skip(.settingDisabled)
        )
        // 仅 Wi-Fi 开且移动网络不预取
        XCTAssertEqual(
            PrefetchGate.evaluate(makeGateInput(wifiOnly: true, isOnWifi: false, isCellularOnly: true)),
            .skip(.wifiOnlyBlocked)
        )
        // 仅 Wi-Fi 开且连接 Wi-Fi 允许预取
        let target = makeSong(id: "next")
        XCTAssertEqual(
            PrefetchGate.evaluate(makeGateInput(wifiOnly: true, isOnWifi: true, isCellularOnly: false, nextSong: target)),
            .allow(target)
        )
        // 仅 Wi-Fi 关且移动网络允许预取
        XCTAssertEqual(
            PrefetchGate.evaluate(makeGateInput(wifiOnly: false, isOnWifi: false, isCellularOnly: true, nextSong: target)),
            .allow(target)
        )
        // 离线不预取
        XCTAssertEqual(
            PrefetchGate.evaluate(makeGateInput(isConnected: false)),
            .skip(.offline)
        )
    }

    // MARK: - 5. 不预取范围

    func testPrefetchExclusions() {
        let xmSong = makeSong(platform: .ximalaya, id: "9001")
        XCTAssertEqual(
            PrefetchGate.evaluate(makeGateInput(nextSong: xmSong)),
            .skip(.ximalayaExcluded)
        )

        XCTAssertEqual(
            PrefetchGate.evaluate(makeGateInput(isNextSongDownloaded: true)),
            .skip(.alreadyDownloaded)
        )

        XCTAssertEqual(
            PrefetchGate.evaluate(makeGateInput(isNextSongLocal: true)),
            .skip(.localMusic)
        )

        let rawLocalSong = makeSong(id: "loc", raw: ["localFile": "/var/mobile/song.mp3"])
        XCTAssertEqual(
            PrefetchGate.evaluate(makeGateInput(nextSong: rawLocalSong)),
            .skip(.localMusic)
        )

        XCTAssertEqual(
            PrefetchGate.evaluate(makeGateInput(playMode: .repeatOne)),
            .skip(.repeatOneOrSameSong)
        )

        let sameSong = makeSong(id: "1")
        XCTAssertEqual(
            PrefetchGate.evaluate(makeGateInput(currentSongId: sameSong.id, nextSong: sameSong)),
            .skip(.repeatOneOrSameSong)
        )

        XCTAssertEqual(
            PrefetchGate.evaluate(makeGateInput(isListenTogether: true)),
            .skip(.listenTogetherActive)
        )

        XCTAssertEqual(
            PrefetchGate.evaluate(makeGateInput(isDlnaCasting: true)),
            .skip(.dlnaCastingActive)
        )
    }

    // MARK: - 6. 设置搜索命中「预取/预加载/下一首」并指向存储与缓存分区

    func testSettingsSearchMatchesPrefetchKeywordsAndRoutesToStorageAndCache() {
        for query in ["预取", "预加载", "下一首", "后台预取", "仅在 Wi-Fi 下预取下一首", " 预加载 "] {
            let matches = SettingsView.filteredSections(query: query, developerMode: false)
            XCTAssertEqual(matches.map { $0.section.id }, ["storage"], "Query should hit storage section: \(query)")
            XCTAssertEqual(matches.flatMap(\.items).map(\.title), ["存储与缓存"], "Query should hit 存储与缓存: \(query)")
            XCTAssertTrue(SettingsEntrySpec.matchesPrefetchQuery(query), "Query should focus prefetch section: \(query)")
        }

        XCTAssertFalse(SettingsEntrySpec.matchesPrefetchQuery(""))
        XCTAssertFalse(SettingsEntrySpec.matchesPrefetchQuery("清理"))
    }

    // MARK: - 7. 预取日志可定位且不泄露 Cookie/令牌/完整直链

    func testPrefetchLogFormatterIncludesFieldsAndRedactsSecretsAndFullURL() throws {
        let song = makeSong(id: "777", title: "稻香")
        let secretAudio = try makeResolvedAudio(
            url: "https://media.cdn.example.com/private/path/secret.flac?token=TOP_SECRET_999&cookie=SESSDATA_ABC",
            sourceName: "野花音源 · 酷我",
            headers: ["Cookie": "SESSDATA=supersecret", "Authorization": "Bearer MY_BEARER_TOKEN"],
            kind: .cross,
            platformCode: "kw"
        )

        let startLog = PrefetchLogFormatter.started(song: song, trigger: .queueChanged, quality: "320k")
        XCTAssertTrue(startLog.contains("稻香"))
        XCTAssertTrue(startLog.contains("queue_changed"))

        let resolvedLog = PrefetchLogFormatter.resolveSucceeded(
            song: song,
            trigger: .queueChanged,
            pass: .fullRaceRetry,
            audio: secretAudio
        )
        XCTAssertTrue(resolvedLog.contains("full_race"))
        XCTAssertTrue(resolvedLog.contains("cross"))
        XCTAssertTrue(resolvedLog.contains("野花音源 · 酷我"))
        XCTAssertTrue(resolvedLog.contains("host=media.cdn.example.com"))

        let hitFullLog = PrefetchLogFormatter.switchHit(song: song, hit: .fullCache)
        let hitDirectLog = PrefetchLogFormatter.switchHit(
            song: song,
            hit: .directURL(
                sourceName: secretAudio.sourceName,
                layer: "cross",
                ageSeconds: 18,
                host: PrefetchLogFormatter.safeHost(for: secretAudio.url)
            )
        )
        let hitMissLog = PrefetchLogFormatter.switchHit(song: song, hit: .miss(reason: "expired_610s"))

        XCTAssertTrue(hitFullLog.contains("hit=完整缓存"))
        XCTAssertTrue(hitDirectLog.contains("hit=直链"))
        XCTAssertTrue(hitMissLog.contains("hit=未命中"))

        let allLogs = [startLog, resolvedLog, hitFullLog, hitDirectLog, hitMissLog].joined(separator: "\n")
        for forbidden in ["TOP_SECRET_999", "SESSDATA", "MY_BEARER_TOKEN", "/private/path/secret.flac", "?token="] {
            XCTAssertFalse(allLogs.contains(forbidden), "Log must not leak sensitive data: \(forbidden)")
        }
    }

    // MARK: - 8. 审核修复回归：P1-1 快速解析成功但下载/试听失败触发完整竞速重试

    func testPrefetchRetryRunnerRetriesFullRaceOnDownloadHTTPFailureAndPreviewRejection() async throws {
        let badURL = try XCTUnwrap(URL(string: "https://cdn.example.com/403.mp3"))
        let goodURL = try XCTUnwrap(URL(string: "https://gd.example.com/full.mp3"))
        let badAudio = try makeResolvedAudio(url: badURL.absoluteString, candidateID: "script1:netease:10")
        let goodAudio = try makeResolvedAudio(
            url: goodURL.absoluteString,
            sourceName: "GD音乐台",
            kind: .gd,
            platformCode: "netease",
            candidateID: "gd:netease:10"
        )

        // 场景 A：快速解析成功，但下载返回 HTTP 403 -> 排除失败 URL 后执行一次完整竞速
        let recorderA = RetryRecorder()
        let outcomeA = await PrefetchRetryRunner.execute(
            compactResolve: {
                await recorderA.recordCompact()
                return badAudio
            },
            fullRaceResolve: { excluding in
                await recorderA.recordFull(excluding: excluding)
                return goodAudio
            },
            downloadAndValidate: { audio, _ in
                if audio.url == badURL {
                    return .failed(reason: "HTTP 403")
                }
                return .cached
            }
        )
        let compactCountA = await recorderA.compactCount
        let fullCountA = await recorderA.fullCount
        let excludedURLsA = await recorderA.lastExcludedURLs
        XCTAssertEqual(compactCountA, 1)
        XCTAssertEqual(fullCountA, 1)
        XCTAssertTrue(excludedURLsA.contains(badURL))
        guard case .completed(let finalAudioA, let finalPassA, let finalDownloadA) = outcomeA else {
            return XCTFail("Expected completed after full race retry on HTTP 403")
        }
        XCTAssertEqual(finalAudioA.url, goodURL)
        XCTAssertEqual(finalPassA, .fullRaceRetry)
        XCTAssertEqual(finalDownloadA, .cached)

        // 场景 B：快速解析成功，但下载后验证为试听片段 -> 排除候选 ID 与 URL 后触发完整竞速
        let recorderB = RetryRecorder()
        let outcomeB = await PrefetchRetryRunner.execute(
            compactResolve: {
                await recorderB.recordCompact()
                return badAudio
            },
            fullRaceResolve: { excluding in
                await recorderB.recordFull(excluding: excluding)
                return goodAudio
            },
            downloadAndValidate: { audio, _ in
                if audio.url == badURL {
                    return .rejectedPreview
                }
                return .cached
            }
        )
        let fullCountB = await recorderB.fullCount
        let excludedCandidatesB = await recorderB.lastExcludedCandidates
        let excludedURLsB = await recorderB.lastExcludedURLs
        XCTAssertEqual(fullCountB, 1)
        XCTAssertTrue(excludedCandidatesB.contains("script1:netease:10"))
        XCTAssertTrue(excludedURLsB.contains(badURL))
        guard case .completed(let finalAudioB, .fullRaceRetry, .cached) = outcomeB else {
            return XCTFail("Expected completed after full race retry on preview rejection")
        }
        XCTAssertEqual(finalAudioB.url, goodURL)

        // 场景 C：已有安全片段（.partialReusable）或网络门控阻塞时绝不重复触发完整竞速
        let recorderC = RetryRecorder()
        let outcomeC = await PrefetchRetryRunner.execute(
            compactResolve: {
                await recorderC.recordCompact()
                return badAudio
            },
            fullRaceResolve: { excluding in
                await recorderC.recordFull(excluding: excluding)
                return goodAudio
            },
            downloadAndValidate: { _, _ in
                .partialReusable(writtenBytes: 2048, expectedLength: 8192)
            }
        )
        let fullCountC = await recorderC.fullCount
        XCTAssertEqual(fullCountC, 0)
        guard case .completed(_, .compact, .partialReusable(2048, 8192)) = outcomeC else {
            return XCTFail("Expected partialReusable without full race retry")
        }
    }

    // MARK: - 9. 审核修复回归：P1-2 & P1-5 Range 一致性校验、ETag 变化丢弃重下与 416 无 Range 回退

    func testIsSafeToResumeRequiresTrustedValidatorAndIdentityEncoding() throws {
        let remoteURL = try XCTUnwrap(URL(string: "https://cdn.example.com/track.mp3"))
        let partURL = FileManager.default.temporaryDirectory.appendingPathComponent("validator-check.part")

        let noValidator = VerifiedPartialAudio(
            partURL: partURL,
            remoteURL: remoteURL,
            cacheKey: "k1",
            writtenBytes: 1024,
            expectedLength: 4096,
            eTag: nil,
            lastModified: nil,
            mimeType: "audio/mpeg",
            acceptsByteRanges: true
        )
        XCTAssertFalse(
            PartialAudioResumePolicy.isSafeToResume(
                partial: noValidator,
                actualFileSize: 1024,
                requestedURL: remoteURL,
                requestedCacheKey: "k1"
            )
        )

        let weakETagOnly = VerifiedPartialAudio(
            partURL: partURL,
            remoteURL: remoteURL,
            cacheKey: "k1",
            writtenBytes: 1024,
            expectedLength: 4096,
            eTag: "W/\"weak-1\"",
            lastModified: nil,
            mimeType: "audio/mpeg",
            acceptsByteRanges: true
        )
        XCTAssertNil(weakETagOnly.ifRangeValue)
        XCTAssertFalse(
            PartialAudioResumePolicy.isSafeToResume(
                partial: weakETagOnly,
                actualFileSize: 1024,
                requestedURL: remoteURL,
                requestedCacheKey: "k1"
            )
        )

        let gzipEncoded = VerifiedPartialAudio(
            partURL: partURL,
            remoteURL: remoteURL,
            cacheKey: "k1",
            writtenBytes: 1024,
            expectedLength: 4096,
            eTag: "\"strong-1\"",
            lastModified: nil,
            mimeType: "audio/mpeg",
            acceptsByteRanges: true,
            contentEncoding: "gzip"
        )
        XCTAssertFalse(
            PartialAudioResumePolicy.isSafeToResume(
                partial: gzipEncoded,
                actualFileSize: 1024,
                requestedURL: remoteURL,
                requestedCacheKey: "k1"
            )
        )
    }

    func testCacheStoreRangeResumeHandlesMatchingETagChangedETagAnd416ViaURLProtocol() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("EchoRangeProtocol-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = CacheStore(directory: dir)
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [PreloadMockURLProtocol.self]

        // 1) 资源版本变化（ETag 从 v1 变为 v2，总长相同）-> 必须丢弃 A 的旧片段并无 Range 从零重下完整 B
        let audioA = Data(repeating: 0x11, count: 4096)
        let audioB = Data(repeating: 0x22, count: 4096)
        let changedURL = try XCTUnwrap(URL(string: "https://mock.echo.test/etag-changed.mp3"))
        let partA = dir.appendingPathComponent("partial-a.part")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try audioA.prefix(1024).write(to: partA)
        await store.registerVerifiedPartial(
            VerifiedPartialAudio(
                partURL: partA,
                remoteURL: changedURL,
                cacheKey: "song:etag-change",
                writtenBytes: 1024,
                expectedLength: 4096,
                eTag: "\"v1\"",
                lastModified: nil,
                mimeType: "audio/mpeg",
                acceptsByteRanges: true
            )
        )

        PreloadMockURLProtocol.register(url: changedURL) { request in
            if request.value(forHTTPHeaderField: "Range") != nil {
                // 服务端错误返回了不同 ETag 的 206（等长资源 B）
                let resp = HTTPURLResponse(
                    url: changedURL,
                    statusCode: 206,
                    httpVersion: "HTTP/1.1",
                    headerFields: [
                        "Content-Type": "audio/mpeg",
                        "Content-Range": "bytes 1024-4095/4096",
                        "Content-Length": "3072",
                        "ETag": "\"v2\"",
                        "Accept-Ranges": "bytes"
                    ]
                )!
                return (resp, Data(audioB.dropFirst(1024)))
            }
            let resp = HTTPURLResponse(
                url: changedURL,
                statusCode: 200,
                httpVersion: "HTTP/1.1",
                headerFields: [
                    "Content-Type": "audio/mpeg",
                    "Content-Length": "4096",
                    "ETag": "\"v2\"",
                    "Accept-Ranges": "bytes"
                ]
            )!
            return (resp, audioB)
        }
        defer { PreloadMockURLProtocol.unregister(url: changedURL) }

        let etagOutcome = await store.cacheRemoteAudio(
            songId: "song:etag-change",
            remoteURL: changedURL,
            sessionConfiguration: config
        )
        XCTAssertEqual(etagOutcome, .cached)
        let cachedBOpt = await store.cachedFileURL(for: "song:etag-change")
        let cachedB = try XCTUnwrap(cachedBOpt)
        XCTAssertEqual(try Data(contentsOf: cachedB), audioB, "ETag 变化时绝不可将 A 的前段与 B 的后段拼接")

        // 2) Range 请求返回 416 -> 自动回退一次无 Range 完整下载并成功落盘
        let url416 = try XCTUnwrap(URL(string: "https://mock.echo.test/range-416.mp3"))
        let part416 = dir.appendingPathComponent("partial-416.part")
        try audioA.prefix(1024).write(to: part416)
        await store.registerVerifiedPartial(
            VerifiedPartialAudio(
                partURL: part416,
                remoteURL: url416,
                cacheKey: "song:range-416",
                writtenBytes: 1024,
                expectedLength: 4096,
                eTag: "\"v416\"",
                lastModified: nil,
                mimeType: "audio/mpeg",
                acceptsByteRanges: true
            )
        )
        PreloadMockURLProtocol.register(url: url416) { request in
            if request.value(forHTTPHeaderField: "Range") != nil {
                let resp = HTTPURLResponse(url: url416, statusCode: 416, httpVersion: "HTTP/1.1", headerFields: nil)!
                return (resp, Data())
            }
            let resp = HTTPURLResponse(
                url: url416,
                statusCode: 200,
                httpVersion: "HTTP/1.1",
                headerFields: [
                    "Content-Type": "audio/mpeg",
                    "Content-Length": "4096",
                    "ETag": "\"v416\"",
                    "Accept-Ranges": "bytes"
                ]
            )!
            return (resp, audioA)
        }
        defer { PreloadMockURLProtocol.unregister(url: url416) }

        let outcome416 = await store.cacheRemoteAudio(
            songId: "song:range-416",
            remoteURL: url416,
            sessionConfiguration: config
        )
        XCTAssertEqual(outcome416, .cached)
        let cached416Opt = await store.cachedFileURL(for: "song:range-416")
        let cached416 = try XCTUnwrap(cached416Opt)
        XCTAssertEqual(try Data(contentsOf: cached416), audioA)

        // 3) 强 ETag 匹配 + 合法 206 -> 真正续传拼接并得到完整字节
        let urlResume = try XCTUnwrap(URL(string: "https://mock.echo.test/resume-ok.mp3"))
        let fullBytes = Data((0..<4096).map { UInt8($0 % 251) })
        let partResume = dir.appendingPathComponent("partial-resume.part")
        try fullBytes.prefix(1024).write(to: partResume)
        await store.registerVerifiedPartial(
            VerifiedPartialAudio(
                partURL: partResume,
                remoteURL: urlResume,
                cacheKey: "song:resume-ok",
                writtenBytes: 1024,
                expectedLength: 4096,
                eTag: "\"same-etag\"",
                lastModified: nil,
                mimeType: "audio/mpeg",
                acceptsByteRanges: true
            )
        )
        PreloadMockURLProtocol.register(url: urlResume) { request in
            XCTAssertEqual(request.value(forHTTPHeaderField: "Range"), "bytes=1024-")
            XCTAssertEqual(request.value(forHTTPHeaderField: "If-Range"), "\"same-etag\"")
            let resp = HTTPURLResponse(
                url: urlResume,
                statusCode: 206,
                httpVersion: "HTTP/1.1",
                headerFields: [
                    "Content-Type": "audio/mpeg",
                    "Content-Range": "bytes 1024-4095/4096",
                    "Content-Length": "3072",
                    "ETag": "\"same-etag\"",
                    "Accept-Ranges": "bytes"
                ]
            )!
            return (resp, Data(fullBytes.dropFirst(1024)))
        }
        defer { PreloadMockURLProtocol.unregister(url: urlResume) }

        let resumeOutcome = await store.cacheRemoteAudio(
            songId: "song:resume-ok",
            remoteURL: urlResume,
            sessionConfiguration: config
        )
        XCTAssertEqual(resumeOutcome, .cached)
        let cachedResumeOpt = await store.cachedFileURL(for: "song:resume-ok")
        let cachedResume = try XCTUnwrap(cachedResumeOpt)
        XCTAssertEqual(try Data(contentsOf: cachedResume), fullBytes)
    }

    // MARK: - 10. 审核修复回归：P1-3 统一 `.part` 写入租约（播放与预取互斥、代次提交校验）

    func testCacheStorePlaybackPartLeasePreventsPrefetchClobberAndRejectsStaleCommit() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("EchoPartLease-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = CacheStore(directory: dir)
        let url = try XCTUnwrap(URL(string: "https://cdn.example.com/shared.mp3"))
        let cacheKey = "song:shared|artist"

        let acquiredOpt = await store.acquirePlaybackPartLease(for: cacheKey, remoteURL: url)
        let acquired = try XCTUnwrap(acquiredOpt)
        let writerCount = await store.activeWriterCount(for: cacheKey)
        XCTAssertEqual(writerCount, 1)

        // 播放持有写入租约期间，同缓存键预取不可抢写或删除播放的临时文件
        try Data(repeating: 0x55, count: 2048).write(to: acquired.lease.workingURL)
        let prefetchOutcome = await store.cacheRemoteAudio(songId: cacheKey, remoteURL: url)
        XCTAssertEqual(prefetchOutcome, .failed(reason: "part_writer_busy"))
        XCTAssertTrue(FileManager.default.fileExists(atPath: acquired.lease.workingURL.path))

        // 清理缓存后，旧代次的播放租约提交必须被拒绝，不会把旧音频写回已清空缓存
        await store.clearAll()
        let staleCommitted = try await store.commitPlaybackLease(acquired.lease, ext: "mp3")
        XCTAssertFalse(staleCommitted)
        let cachedAfterStale = await store.cachedFileURL(for: cacheKey)
        XCTAssertNil(cachedAfterStale)
        let writerCountAfterStale = await store.activeWriterCount(for: cacheKey)
        XCTAssertEqual(writerCountAfterStale, 0)

        // 正常新代次租约提交应原子落盘并释放租约
        let freshOpt = await store.acquirePlaybackPartLease(for: cacheKey, remoteURL: url)
        let fresh = try XCTUnwrap(freshOpt)
        try Data(repeating: 0x77, count: 2048).write(to: fresh.lease.workingURL)
        let committed = try await store.commitPlaybackLease(fresh.lease, ext: "mp3")
        XCTAssertTrue(committed)
        let cachedFresh = await store.cachedFileURL(for: cacheKey)
        XCTAssertNotNil(cachedFresh)
        let writerCountAfterFresh = await store.activeWriterCount(for: cacheKey)
        XCTAssertEqual(writerCountAfterFresh, 0)
    }

    // MARK: - 11. 审核修复回归：P1-4 旧目标代次与清空 epoch 保护

    func testPrefetchedAudioStoreGenerationAndEpochPreventStaleWriteAndStaleInvalidation() async throws {
        let store = PrefetchedAudioStore(ttl: 600)
        let songB = makeSong(id: "b", title: "B")
        let audioOld = try makeResolvedAudio(url: "https://cdn.example.com/old-b.mp3", sourceName: "旧B")
        let audioNew = try makeResolvedAudio(url: "https://cdn.example.com/new-b.mp3", sourceName: "新B")

        let epoch0 = await store.currentEpoch()
        let taskOld = UUID()
        let taskNew = UUID()

        // 模拟 B(gen 1) -> C(gen 2) -> B(gen 3) 快速切换
        await store.markGenerationActive(1)
        await store.markGenerationActive(2)
        await store.markGenerationActive(3)

        let recordNew = PrefetchedAudioRecord(
            songId: songB.id,
            cacheKey: AudioCacheKey.identityKey(for: songB),
            quality: "320k",
            fixedSource: .auto,
            audio: audioNew,
            resolvedAt: Date(),
            resolvedPass: .compact,
            resolvedLayer: "cross",
            taskID: taskNew,
            generation: 3,
            storeEpoch: epoch0
        )
        let storedNew = await store.store(recordNew, expectedEpoch: epoch0, requireLatestGeneration: true)
        XCTAssertTrue(storedNew)

        // 旧任务 B(gen 1) 延迟返回后试图写入 -> 必须被拒绝
        let recordOld = PrefetchedAudioRecord(
            songId: songB.id,
            cacheKey: AudioCacheKey.identityKey(for: songB),
            quality: "320k",
            fixedSource: .auto,
            audio: audioOld,
            resolvedAt: Date(),
            resolvedPass: .compact,
            resolvedLayer: "cross",
            taskID: taskOld,
            generation: 1,
            storeEpoch: epoch0
        )
        let storedOld = await store.store(recordOld, expectedEpoch: epoch0, requireLatestGeneration: true)
        XCTAssertFalse(storedOld)
        let peeked = await store.peek(for: songB.id)
        XCTAssertEqual(peeked?.audio.url, audioNew.url)

        // 旧任务触发条件失效（如旧任务拒绝试听）-> 绝不误删新任务 B(gen 3) 的直链
        let invalidatedOld = await store.invalidate(taskID: taskOld, songId: songB.id)
        XCTAssertFalse(invalidatedOld)
        let stillPresent = await store.peek(for: songB.id)
        XCTAssertEqual(stillPresent?.audio.url, audioNew.url)

        // 清空缓存后，旧 epoch 的在途预取无法再回写直链
        await store.clearAll()
        let storedAfterClear = await store.store(recordNew, expectedEpoch: epoch0, requireLatestGeneration: true)
        XCTAssertFalse(storedAfterClear)
        let countAfterClear = await store.count()
        XCTAssertEqual(countAfterClear, 0)
    }

    // MARK: - 12. 审核修复回归：P1-5 备用直链不跳过（主直链失败时自动晋升未失败备用地址）

    func testPlaybackAttemptsPromotesAvailableBackupURLWhenPrimaryAlreadyFailed() throws {
        let primary = try XCTUnwrap(URL(string: "https://upos-1.bilivideo.com/main.m4s"))
        let backup1 = try XCTUnwrap(URL(string: "https://upos-2.bilivideo.com/bak1.m4s"))
        let backup2 = try XCTUnwrap(URL(string: "https://upos-3.bilivideo.com/bak2.m4s"))
        let audio = try makeResolvedAudio(
            url: primary.absoluteString,
            sourceName: "哔哩哔哩",
            backupURLs: [backup1, backup2],
            kind: .direct,
            platformCode: "bili"
        )

        var attempts = PlaybackAttempts(scriptCount: 1)
        attempts.recordURLOnly(primary)

        let promoted = try XCTUnwrap(attempts.accept(audio, id: "direct:bilibili:1"))
        XCTAssertEqual(promoted.url, backup1)
        XCTAssertEqual(promoted.backupURLs, [backup2])

        attempts.recordURLOnly(backup1)
        let promotedSecond = try XCTUnwrap(attempts.accept(audio, id: "direct:bilibili:1"))
        XCTAssertEqual(promotedSecond.url, backup2)
        XCTAssertTrue(promotedSecond.backupURLs.isEmpty)

        attempts.recordURLOnly(backup2)
        XCTAssertNil(attempts.accept(audio, id: "direct:bilibili:1"))
    }

    // MARK: - 13. 审核修复回归：P1-6 仅 Wi-Fi 请求强制 allowsCellularAccess = false

    func testPrefetchWifiOnlySetsAllowsCellularAccessFalseOnDownloadAndSearchRequests() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("EchoWifiOnly-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = CacheStore(directory: dir)
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [PreloadMockURLProtocol.self]

        let audioURL = try XCTUnwrap(URL(string: "https://mock.echo.test/wifi-only.mp3"))
        let flagBox = CellularFlagBox()
        PreloadMockURLProtocol.register(url: audioURL) { request in
            flagBox.record(request.allowsCellularAccess)
            let resp = HTTPURLResponse(
                url: audioURL,
                statusCode: 200,
                httpVersion: "HTTP/1.1",
                headerFields: [
                    "Content-Type": "audio/mpeg",
                    "Content-Length": "1024"
                ]
            )!
            return (resp, Data(repeating: 0x33, count: 1024))
        }
        defer { PreloadMockURLProtocol.unregister(url: audioURL) }

        let outcome = await store.cacheRemoteAudio(
            songId: "song:wifi-check",
            remoteURL: audioURL,
            allowsCellularAccess: false,
            sessionConfiguration: config
        )
        XCTAssertEqual(outcome, .cached)
        XCTAssertEqual(flagBox.values, [false])

        // TaskLocal 网络策略同步传递到解析层的 SearchClient 请求
        let apiURL = try XCTUnwrap(URL(string: "https://mock.echo.test/search-wifi-only"))
        let apiFlagBox = CellularFlagBox()
        PreloadMockURLProtocol.register(url: apiURL) { request in
            apiFlagBox.record(request.allowsCellularAccess)
            let resp = HTTPURLResponse(url: apiURL, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil)!
            return (resp, Data("{\"ok\":true}".utf8))
        }
        defer { PreloadMockURLProtocol.unregister(url: apiURL) }

        let searchClient = SearchClient(session: URLSession(configuration: config))
        _ = try await PrefetchNetworkPolicy.$allowsCellularAccess.withValue(false) {
            try await searchClient.get(apiURL.absoluteString)
        }
        XCTAssertEqual(apiFlagBox.values, [false])
    }

    // MARK: - 14. 审核修复回归：P1-7 一起听/DLNA 会话切换取消预取 & P2-1 无播放不预取

    func testPrefetchGateSkipsWhenNotPlayingAndSessionModeChangeCancelsActiveTarget() {
        // P2-1: 恢复队列但未开始播放（wantsPlayback == false）时绝不自动预取
        XCTAssertEqual(
            PrefetchGate.evaluate(makeGateInput(wantsPlayback: false)),
            .skip(.notPlaying)
        )

        // P1-7: 进入一起听或 DLNA 投屏交接时立即取消已有预取目标，退出后再重新对准
        var tracker = PrefetchTargetTracker()
        let sig = PrefetchTargetSignature(songId: "netease:2", songTitle: "B", quality: "320k", fixedSource: .auto)
        guard case .start = tracker.realign(to: sig, reason: .currentPlaybackStarted) else {
            return XCTFail("Expected initial prefetch start")
        }
        let cancelled = tracker.realign(to: nil, reason: .sessionModeChanged)
        XCTAssertEqual(cancelled, .cancelOnly(previousSongId: "netease:2", previousTitle: "B"))
        guard case .start = tracker.realign(to: sig, reason: .sessionModeChanged) else {
            return XCTFail("Expected prefetch restart after leaving room/cast")
        }
    }

    // MARK: - 15. 审核修复回归：P2-4 `.part` 过期/数量/字节回收与安全 sweepOrphans

    func testCacheStorePrunesPartialsByTTLCountBytesAndSweepOrphansKeepsActiveFiles() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("EchoPartPrune-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = CacheStore(directory: dir)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let t0 = Date(timeIntervalSince1970: 1_700_000_000)

        let url1 = try XCTUnwrap(URL(string: "https://cdn.example.com/p1.mp3"))
        let url2 = try XCTUnwrap(URL(string: "https://cdn.example.com/p2.mp3"))
        let url3 = try XCTUnwrap(URL(string: "https://cdn.example.com/p3.mp3"))
        let file1 = dir.appendingPathComponent("partial-1.part")
        let file2 = dir.appendingPathComponent("partial-2.part")
        let file3 = dir.appendingPathComponent("partial-3.part")
        try Data(repeating: 0x01, count: 1024).write(to: file1)
        try Data(repeating: 0x02, count: 1024).write(to: file2)
        try Data(repeating: 0x03, count: 1024).write(to: file3)

        await store.registerVerifiedPartial(
            VerifiedPartialAudio(
                partURL: file1, remoteURL: url1, cacheKey: "k1",
                writtenBytes: 1024, expectedLength: 4096,
                eTag: "\"e1\"", lastModified: nil, mimeType: "audio/mpeg",
                acceptsByteRanges: true, createdAt: t0
            ),
            now: t0
        )
        await store.registerVerifiedPartial(
            VerifiedPartialAudio(
                partURL: file2, remoteURL: url2, cacheKey: "k2",
                writtenBytes: 1024, expectedLength: 4096,
                eTag: "\"e2\"", lastModified: nil, mimeType: "audio/mpeg",
                acceptsByteRanges: true, createdAt: t0.addingTimeInterval(60)
            ),
            now: t0.addingTimeInterval(60)
        )
        await store.registerVerifiedPartial(
            VerifiedPartialAudio(
                partURL: file3, remoteURL: url3, cacheKey: "k3",
                writtenBytes: 1024, expectedLength: 4096,
                eTag: "\"e3\"", lastModified: nil, mimeType: "audio/mpeg",
                acceptsByteRanges: true, createdAt: t0.addingTimeInterval(120)
            ),
            now: t0.addingTimeInterval(120)
        )

        // 数量上限裁剪：仅保留最新的 2 个片段，最老的 file1 被删除
        await store.pruneVerifiedPartials(now: t0.addingTimeInterval(120), maxCount: 2, maxBytes: 10_000, ttl: 900)
        let countAfterCap = await store.verifiedPartialCount()
        XCTAssertEqual(countAfterCap, 2)
        XCTAssertFalse(FileManager.default.fileExists(atPath: file1.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: file2.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: file3.path))

        // 活跃播放租约与未过期片段不被 sweepOrphans 误删，但真正孤儿文件被清理
        let activeLeaseOpt = await store.acquirePlaybackPartLease(for: "active-key", remoteURL: url1, now: t0.addingTimeInterval(120))
        let activeLease = try XCTUnwrap(activeLeaseOpt)
        try Data(repeating: 0x09, count: 512).write(to: activeLease.lease.workingURL)
        let orphanFile = dir.appendingPathComponent("orphan-leftover.part")
        try Data(repeating: 0xFF, count: 256).write(to: orphanFile)

        let freed = await store.sweepOrphans(now: t0.addingTimeInterval(120))
        XCTAssertEqual(freed, 256)
        XCTAssertFalse(FileManager.default.fileExists(atPath: orphanFile.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: activeLease.lease.workingURL.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: file2.path))

        // TTL 过期回收：超过 900s 后旧片段全部清理
        await store.pruneVerifiedPartials(now: t0.addingTimeInterval(1200), maxCount: 8, maxBytes: 64 * 1024 * 1024, ttl: 900)
        let countAfterTTL = await store.verifiedPartialCount()
        XCTAssertEqual(countAfterTTL, 0)
        XCTAssertFalse(FileManager.default.fileExists(atPath: file2.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: file3.path))
        await store.releasePlaybackLease(activeLease.lease, deleteFile: true)
    }

    // MARK: - 16. 审核修复回归：P2-6 失败日志、完整 URL、签名参数与脚本名脱敏

    func testLogSanitizerAndPrefetchFailureLogsRedactURLsSignatureParamsAndScriptNames() throws {
        let rawError = "HTTP failed at https://cdn.example.com/secret/path/song.flac?sign=SIGN_ABC&sig=SIG_999&auth=AUTH_XYZ&vkey=VKEY_777"
        let sanitized = LogSanitizer.sanitize(rawError)
        XCTAssertTrue(sanitized.contains("https://cdn.example.com/[REDACTED]"))
        for leaked in ["secret/path", "SIGN_ABC", "SIG_999", "AUTH_XYZ", "VKEY_777"] {
            XCTAssertFalse(sanitized.contains(leaked), "Must redact sensitive URL/param: \(leaked)")
        }

        let scriptException = "LX 脚本异常 [我的脚本 https://evil.example.com/js?sign=SECRET1]: auth=SECRET2 sig=SECRET3"
        let sanitizedScript = LogSanitizer.sanitize(scriptException)
        for leaked in ["SECRET1", "SECRET2", "SECRET3", "/js?"] {
            XCTAssertFalse(sanitizedScript.contains(leaked))
        }

        let song = makeSong(id: "888", title: "七里香")
        let leakyAudio = try makeResolvedAudio(
            url: "https://media.example.com/a/b/c.mp3?sign=TOPSECRET",
            sourceName: "外部脚本 https://src.example.com/api?auth=LEAK_KEY"
        )
        let failLog = PrefetchLogFormatter.cacheOutcome(
            song: song,
            trigger: .queueChanged,
            pass: .compact,
            audio: leakyAudio,
            outcome: .failed(reason: "URLError(-1001) https://media.example.com/a/b?sig=LEAK_SIG")
        )
        for leaked in ["TOPSECRET", "LEAK_KEY", "LEAK_SIG", "/a/b/c.mp3"] {
            XCTAssertFalse(failLog.contains(leaked), "Failure log must not leak: \(leaked)")
        }
        XCTAssertTrue(failLog.contains("host=media.example.com"))
        XCTAssertEqual(LogSanitizer.errorSummary(URLError(.timedOut)), "URLError(-1001)")
    }
}

private actor CallCounter {
    var compact = 0
    var full = 0
    var compactFailedCallbacks = 0

    func incCompact() { compact += 1 }
    func incFull() { full += 1 }
    func incCompactFailedCallback() { compactFailedCallbacks += 1 }
}

private actor RetryRecorder {
    var compactCount = 0
    var fullCount = 0
    var lastExcludedURLs = Set<URL>()
    var lastExcludedCandidates = Set<String>()

    func recordCompact() { compactCount += 1 }
    func recordFull(excluding: PlaybackAttempts) {
        fullCount += 1
        lastExcludedURLs = excluding.urls
        lastExcludedCandidates = excluding.candidates
    }
}

private final class CellularFlagBox: @unchecked Sendable {
    private let lock = NSLock()
    private var recorded: [Bool] = []

    var values: [Bool] {
        lock.withLock { recorded }
    }

    func record(_ value: Bool) {
        lock.withLock { recorded.append(value) }
    }
}

private final class PreloadMockURLProtocol: URLProtocol {
    typealias Handler = @Sendable (URLRequest) throws -> (HTTPURLResponse, Data)

    private static let lock = NSLock()
    private static var handlers: [URL: Handler] = [:]

    static func register(url: URL, handler: @escaping Handler) {
        lock.withLock { handlers[url] = handler }
    }

    static func unregister(url: URL) {
        lock.withLock { _ = handlers.removeValue(forKey: url) }
    }

    override class func canInit(with request: URLRequest) -> Bool {
        guard let url = request.url else { return false }
        return lock.withLock { handlers[url] != nil }
    }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest {
        request
    }

    override func startLoading() {
        guard let url = request.url,
              let handler = Self.lock.withLock({ Self.handlers[url] }) else {
            client?.urlProtocol(self, didFailWithError: URLError(.badURL))
            return
        }
        do {
            let (response, data) = try handler(request)
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            if !data.isEmpty {
                client?.urlProtocol(self, didLoad: data)
            }
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    override func stopLoading() {}
}
