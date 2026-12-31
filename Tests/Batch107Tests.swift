import Foundation
import XCTest
@testable import Echo

final class Batch107Tests: XCTestCase {
    private func makeSong(
        id: String = "1",
        title: String = "Song",
        artist: String = "Artist",
        duration: TimeInterval? = 200
    ) -> Song {
        Song(
            platform: .netease,
            platformId: id,
            title: title,
            artist: artist,
            album: "Album",
            coverURL: nil,
            duration: duration,
            raw: [:]
        )
    }

    // MARK: - Task 1: Load-Failure Crash Defense & Non-Silent Failure Messages

    func testLxScriptRequestBodySafeEncodingNeverCrashesOnInvalidTypes() {
        XCTAssertEqual(LxScriptEngine.encodeRequestBody("plain"), Data("plain".utf8))
        XCTAssertEqual(LxScriptEngine.encodeRequestBody(Data([1, 2, 3])), Data([1, 2, 3]))
        XCTAssertEqual(LxScriptEngine.encodeRequestBody(NSNull()), Data("null".utf8))
        XCTAssertEqual(LxScriptEngine.encodeRequestBody(true), Data("true".utf8))
        XCTAssertEqual(LxScriptEngine.encodeRequestBody(false), Data("false".utf8))
        XCTAssertEqual(LxScriptEngine.encodeRequestBody(42), Data("42".utf8))
        XCTAssertNotNil(LxScriptEngine.encodeRequestBody(["k": "v"]))
        XCTAssertNotNil(LxScriptEngine.encodeRequestBody([1, 2, 3]))
        // NaN / Infinity / 非 JSON 宿主对象不得触发 NSInvalidArgumentException
        XCTAssertNil(LxScriptEngine.encodeRequestBody(Double.nan))
        XCTAssertNil(LxScriptEngine.encodeRequestBody(Double.infinity))
        XCTAssertNil(LxScriptEngine.encodeRequestBody(Date()))
    }

    func testCachingResourceLoaderSafeReadSliceGuardsBoundsAndOverflow() {
        let normal = CachingResourceLoaderDelegate.safeReadSlice(
            requestedOffset: 100,
            currentOffset: 100,
            requestedLength: 50,
            requestsAllDataToEndOfResource: false,
            downloadedBytes: 130,
            expectedLength: 200
        )
        XCTAssertEqual(normal?.startOffset, 100)
        XCTAssertEqual(normal?.bytesToRead, 30)
        XCTAssertEqual(normal?.requestedEnd, 150)

        let overflow = CachingResourceLoaderDelegate.safeReadSlice(
            requestedOffset: Int64.max - 10,
            currentOffset: Int64.max - 10,
            requestedLength: 100,
            requestsAllDataToEndOfResource: false,
            downloadedBytes: Int64.max,
            expectedLength: Int64.max
        )
        XCTAssertEqual(overflow?.startOffset, Int64.max - 10)
        XCTAssertEqual(overflow?.bytesToRead, 10)

        let negative = CachingResourceLoaderDelegate.safeReadSlice(
            requestedOffset: -1,
            currentOffset: 0,
            requestedLength: 10,
            requestsAllDataToEndOfResource: false,
            downloadedBytes: 100,
            expectedLength: 100
        )
        XCTAssertNil(negative)

        let beyondExpected = CachingResourceLoaderDelegate.safeReadSlice(
            requestedOffset: 250,
            currentOffset: 250,
            requestedLength: 50,
            requestsAllDataToEndOfResource: false,
            downloadedBytes: 260,
            expectedLength: 200
        )
        XCTAssertEqual(beyondExpected?.bytesToRead, 0)
    }

    @MainActor
    func testPlaybackFailureMessagesAreSpecificAndSafeSecondsNeverTraps() {
        XCTAssertEqual(AudioPlayerManager.safeNonNegativeRoundedSeconds(.nan), 0)
        XCTAssertEqual(AudioPlayerManager.safeNonNegativeRoundedSeconds(.infinity), 0)
        XCTAssertEqual(AudioPlayerManager.safeNonNegativeRoundedSeconds(-.infinity), 0)
        XCTAssertEqual(AudioPlayerManager.safeNonNegativeRoundedSeconds(-12.3), 0)
        XCTAssertEqual(AudioPlayerManager.safeNonNegativeRoundedSeconds(12.6), 13)

        let offline = AudioPlayerManager.playbackFailureMessage(
            error: URLError(.notConnectedToInternet),
            isResolutionFailure: true,
            hasCustomSources: true
        )
        XCTAssertTrue(offline.errorMessage.contains("网络"))
        XCTAssertFalse(offline.shouldPromptImportSource)

        let timeout = AudioPlayerManager.playbackFailureMessage(
            error: URLError(.timedOut),
            isResolutionFailure: true,
            hasCustomSources: true
        )
        XCTAssertTrue(timeout.errorMessage.contains("超时"))

        let noSources = AudioPlayerManager.playbackFailureMessage(
            error: URLError(.resourceUnavailable),
            isResolutionFailure: true,
            hasCustomSources: false
        )
        XCTAssertTrue(noSources.shouldPromptImportSource)

        let allFailed = AudioPlayerManager.playbackFailureMessage(
            error: URLError(.resourceUnavailable),
            isResolutionFailure: true,
            hasCustomSources: true
        )
        XCTAssertTrue(allFailed.errorMessage.contains("加载失败"))
        XCTAssertFalse(allFailed.shouldPromptImportSource)

        let preview = AudioPlayerManager.playbackFailureMessage(
            error: ResolverError.previewOnly,
            isResolutionFailure: true,
            hasCustomSources: true
        )
        XCTAssertEqual(preview.errorMessage, AudioPlayerManager.previewOnlyFailureMessage)
    }

    func testLyricTimelineBoundariesFilterNonFiniteAndOutOfRangeTimes() {
        let lines = [
            LyricLine(id: 0, time: .nan, text: "nan", words: []),
            LyricLine(id: 1, time: .infinity, text: "inf", words: []),
            LyricLine(id: 2, time: -5, text: "neg", words: []),
            LyricLine(id: 3, time: 12.5, text: "ok", words: []),
            LyricLine(id: 4, time: 1e15, text: "huge", words: [])
        ]
        let boundaries = LyricTimeline.boundaries(lines, offset: 0)
        XCTAssertEqual(boundaries, [12.5])
    }

    // MARK: - Task 2: Update Check (Gitee Primary, Sanfeng Fallback, HTTP Status Codes)

    private static func makeHTTPResponse(url: URL, statusCode: Int) throws -> HTTPURLResponse {
        try XCTUnwrap(HTTPURLResponse(
            url: url,
            statusCode: statusCode,
            httpVersion: "HTTP/1.1",
            headerFields: ["Content-Type": "application/json"]
        ))
    }

    func testUpdateCheckUsesGiteePrimaryFirstWithoutCallingFallback() async throws {
        let requestedURLs = LockedList<String>()
        let giteeJSON = """
        {
          "tag_name": "v1.0.7",
          "name": "Echo 1.0.7",
          "body": "修复闪退与统计口径",
          "assets": [
            {
              "name": "Echo-iOS-1.0.7-unsigned.ipa",
              "browser_download_url": "https://gitee.com/a269180/echo-public/releases/download/v1.0.7/Echo-iOS-1.0.7-unsigned.ipa"
            }
          ]
        }
        """
        let service = UpdateCheckService { request in
            let url = try XCTUnwrap(request.url)
            requestedURLs.append(url.absoluteString)
            return (Data(giteeJSON.utf8), try Self.makeHTTPResponse(url: url, statusCode: 200))
        }

        let info = try await service.checkForUpdate()
        XCTAssertEqual(requestedURLs.snapshot(), [UpdateCheckService.giteeLatestReleaseURL])
        XCTAssertEqual(info.version, "1.0.7")
        XCTAssertEqual(info.notes, "修复闪退与统计口径")
        XCTAssertEqual(info.sourceName, "Gitee 主源")
        XCTAssertNil(info.fallbackNotice)
        XCTAssertEqual(info.url, "https://gitee.com/a269180/echo-public/releases/tag/v1.0.7")
        XCTAssertEqual(
            info.ipaURL,
            "https://gitee.com/a269180/echo-public/releases/download/v1.0.7/Echo-iOS-1.0.7-unsigned.ipa"
        )
    }

    func testUpdateCheckFallsBackToSanfengWhenGiteeReturns403() async throws {
        let requestedURLs = LockedList<String>()
        let sanfengJSON = """
        {
          "version": "1.0.7",
          "version_code": 26123101,
          "apk_url": "http://43.226.36.54:18080/apk/Echo-1.0.7.apk",
          "sha256": "abcdef0123456789",
          "size": 19955408,
          "notes": "三丰云备用源更新说明"
        }
        """
        let service = UpdateCheckService { request in
            let url = try XCTUnwrap(request.url)
            requestedURLs.append(url.absoluteString)
            if url.absoluteString == UpdateCheckService.giteeLatestReleaseURL {
                return (Data("Forbidden".utf8), try Self.makeHTTPResponse(url: url, statusCode: 403))
            }
            return (Data(sanfengJSON.utf8), try Self.makeHTTPResponse(url: url, statusCode: 200))
        }

        let info = try await service.checkForUpdate()
        XCTAssertEqual(
            requestedURLs.snapshot(),
            [UpdateCheckService.giteeLatestReleaseURL, UpdateCheckService.fallbackLatestJSONURL]
        )
        XCTAssertEqual(info.version, "1.0.7")
        XCTAssertEqual(info.versionCode, 26123101)
        XCTAssertEqual(info.sha256, "abcdef0123456789")
        XCTAssertEqual(info.notes, "三丰云备用源更新说明")
        XCTAssertEqual(info.sourceName, "三丰云备用源")
        XCTAssertTrue(info.fallbackNotice?.contains("HTTP 403") == true)
        // iOS 下载链接不得指向 Android APK
        XCTAssertEqual(info.url, "https://gitee.com/a269180/echo-public/releases/tag/v1.0.7")
    }

    func testUpdateCheckReportsConcreteHTTPCodesWhenBothSourcesFailWithoutGitHubCopy() async {
        let service = UpdateCheckService { request in
            let url = try XCTUnwrap(request.url)
            let code = url.absoluteString == UpdateCheckService.giteeLatestReleaseURL ? 403 : 502
            return (Data(), try Self.makeHTTPResponse(url: url, statusCode: code))
        }

        do {
            _ = try await service.checkForUpdate()
            XCTFail("应抛出双源均失败错误")
        } catch let error as UpdateCheckError {
            XCTAssertEqual(error, .allSourcesFailed(primaryReason: "HTTP 403", fallbackReason: "HTTP 502"))
            let message = error.localizedDescription
            XCTAssertTrue(message.contains("403"))
            XCTAssertTrue(message.contains("502"))
            XCTAssertFalse(message.contains("GitHub"))
        } catch {
            XCTFail("意外错误类型: \(error)")
        }
    }

    // MARK: - Task 4: Playback Stats Alignment (Segmented Timing & 30s Play Count)

    func testSegmentedTimingIgnoresLoadingPauseBufferingAndSeekSkip() {
        var elapsed: TimeInterval = 0
        var clearEpoch = 0
        let tracker = PlaybackStatsTracker(
            nowElapsed: { elapsed },
            nowDate: { Date(timeIntervalSince1970: 1_700_000_000 + elapsed) },
            readClearEpoch: { clearEpoch }
        )
        let song = makeSong(id: "s1", title: "Track 1", artist: "Singer", duration: 240)

        XCTAssertNil(tracker.onSongChanged(song))
        // 起播加载/缓冲期间（进度未确认推进）不计时
        XCTAssertNil(tracker.onEnginePlayingChanged(isPlaying: true, progressConfirmed: false))
        elapsed = 8
        XCTAssertNil(tracker.flushPeriodic())

        // 真正出声并确认推进后开始计时
        XCTAssertNil(tracker.onEnginePlayingChanged(isPlaying: true, progressConfirmed: true))
        elapsed = 20 // 实际收听 12 秒
        let pausedSnap = tracker.onEnginePlayingChanged(isPlaying: false, progressConfirmed: false)
        XCTAssertEqual(pausedSnap?.listenedSeconds ?? 0, 12, accuracy: 0.001)
        XCTAssertEqual(pausedSnap?.playCountIncrement, 0)

        // 暂停 50 秒 + 拖动跳过 100 秒，均不计入时长
        elapsed = 70
        tracker.onManualSeek(to: 120)
        XCTAssertNil(tracker.flushPeriodic())

        // 恢复播放（中途暂停后已确认过进度，直接续计），再听 18 秒 -> 累计满 30 秒，记 1 次播放
        XCTAssertNil(tracker.onEnginePlayingChanged(isPlaying: true, progressConfirmed: false))
        elapsed = 88
        let countedSnap = tracker.flushPeriodic()
        XCTAssertEqual(countedSnap?.listenedSeconds ?? 0, 18, accuracy: 0.001)
        XCTAssertEqual(countedSnap?.playCountIncrement, 1)

        // 同一周期继续听 15 秒（即使向后拖动重听）计入时长但不重复记次
        tracker.onManualSeek(to: 10)
        elapsed = 103
        let followUpSnap = tracker.flushPeriodic()
        XCTAssertEqual(followUpSnap?.listenedSeconds ?? 0, 15, accuracy: 0.001)
        XCTAssertEqual(followUpSnap?.playCountIncrement, 0)

        // 统计清空后跨边界混合片段被丢弃且重新起算 30 秒
        elapsed = 110
        clearEpoch = 1
        XCTAssertFalse(tracker.shouldFlushPeriodically())
        XCTAssertNil(tracker.flushPeriodic())
        elapsed = 140
        let postClearSnap = tracker.flushPeriodic()
        XCTAssertEqual(postClearSnap?.listenedSeconds ?? 0, 30, accuracy: 0.001)
        XCTAssertEqual(postClearSnap?.playCountIncrement, 1)
        XCTAssertEqual(postClearSnap?.observedClearEpoch, 1)
    }

    func testShortTrackNaturalEndCountsOnceAndRepeatOneCountsEachCycle() {
        var elapsed: TimeInterval = 0
        let tracker = PlaybackStatsTracker(
            nowElapsed: { elapsed },
            nowDate: { Date(timeIntervalSince1970: 1_700_000_000 + elapsed) }
        )
        let shortSong = makeSong(id: "short", title: "Interlude", artist: "Band", duration: 20)

        tracker.onSongChanged(shortSong)
        tracker.onEnginePlayingChanged(isPlaying: true, progressConfirmed: true)
        elapsed = 18
        let firstEnd = tracker.onTrackEnded()
        XCTAssertEqual(firstEnd?.listenedSeconds ?? 0, 18, accuracy: 0.001)
        XCTAssertEqual(firstEnd?.playCountIncrement, 1)

        // 单曲循环第二遍自然播完再次记 1 次
        elapsed = 38
        let secondEnd = tracker.onTrackEnded()
        XCTAssertEqual(secondEnd?.listenedSeconds ?? 0, 20, accuracy: 0.001)
        XCTAssertEqual(secondEnd?.playCountIncrement, 1)
    }

    func testPositionWrapCountsRepeatWithoutFalseTriggerOnManualSeek() {
        var elapsed: TimeInterval = 0
        let tracker = PlaybackStatsTracker(
            nowElapsed: { elapsed },
            nowDate: { Date(timeIntervalSince1970: 1_700_000_000 + elapsed) }
        )
        let song = makeSong(id: "wrap", title: "Wrap", artist: "Artist", duration: 60)

        tracker.onSongChanged(song)
        tracker.onEnginePlayingChanged(isPlaying: true, progressConfirmed: true)
        XCTAssertNil(tracker.onPlaybackProgress(position: 58.5, duration: 60))

        // 手动拖回开头不应误判自然播完
        tracker.onManualSeek(to: 0.5)
        elapsed = 10
        XCTAssertNil(tracker.onPlaybackProgress(position: 0.5, duration: 60))

        // 真实回绕（59s -> 0.5s）触发自然播完记 1 次
        XCTAssertNil(tracker.onPlaybackProgress(position: 59.0, duration: 60))
        elapsed = 22
        let wrapped = tracker.onPlaybackProgress(position: 0.5, duration: 60)
        XCTAssertEqual(wrapped?.listenedSeconds ?? 0, 22, accuracy: 0.001)
        XCTAssertEqual(wrapped?.playCountIncrement, 1)
    }

    @MainActor
    func testPlayEventStoreCoalescesRealSegmentsAndSeparatesLegacyEstimates() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("EchoStats107-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(secondsFromGMT: 0))
        let hour10a = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 12, day: 21, hour: 10, minute: 5)))
        let hour10b = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 12, day: 21, hour: 10, minute: 6)))
        let hour11 = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 12, day: 21, hour: 11, minute: 2)))

        let song = makeSong(id: "s1", title: "Real Song", artist: "Real Artist", duration: 240)
        let store = PlayEventStore(directory: dir)
        store.clearAll()
        let epoch = store.clearEpoch

        // 同小时分段：15s (0次) + 20s (1次) 合并为 1 条事件 (35s, 1次)
        store.recordSegment(
            PlaybackStatsSnapshot(song: song, listenedSeconds: 15, playCountIncrement: 0, playedAt: hour10a, observedClearEpoch: epoch),
            calendar: calendar
        )
        store.recordSegment(
            PlaybackStatsSnapshot(song: song, listenedSeconds: 20, playCountIncrement: 1, playedAt: hour10b, observedClearEpoch: epoch),
            calendar: calendar
        )
        // 跨小时分段不合并
        store.recordSegment(
            PlaybackStatsSnapshot(song: song, listenedSeconds: 45, playCountIncrement: 1, playedAt: hour11, observedClearEpoch: epoch),
            calendar: calendar
        )
        // 过期的清空代次快照被拒绝
        store.recordSegment(
            PlaybackStatsSnapshot(song: song, listenedSeconds: 999, playCountIncrement: 1, playedAt: hour11, observedClearEpoch: epoch - 1),
            calendar: calendar
        )

        XCTAssertEqual(store.events.count, 2)
        XCTAssertEqual(store.events[0].measuredSeconds, 35, accuracy: 0.001)
        XCTAssertEqual(store.events[0].effectivePlayCount, 1)
        XCTAssertEqual(store.events[0].estimatedDuration, 0)
        XCTAssertEqual(store.events[1].measuredSeconds, 45, accuracy: 0.001)
        XCTAssertEqual(store.events[1].effectivePlayCount, 1)

        // 与旧版估算事件共存：旧数据保留但绝不混入实测时长
        let legacyEvent = PlayEvent(
            songId: "legacy:1",
            title: "Old Song",
            artist: "Old Artist",
            playedAt: hour10a,
            estimatedDuration: 300
        )
        let mixed = [legacyEvent] + store.events
        let insights = PlayStatsAggregator.insights(
            events: mixed,
            legacyPlayCounts: [:],
            knownSongs: [:],
            referenceDate: hour11,
            calendar: calendar
        )
        XCTAssertTrue(insights.hasLegacyEstimatedData)
        XCTAssertEqual(insights.totalActualSeconds, 80, accuracy: 0.001)
        XCTAssertEqual(insights.totalActualMinutes, 1)
        XCTAssertEqual(insights.totalEstimatedMinutes, 5)

        let weekday = PlayStatsAggregator.weekdayRhythm(events: mixed, calendar: calendar)
        XCTAssertEqual(weekday[0].actualSeconds, 80, accuracy: 0.001)
        XCTAssertEqual(weekday[0].estimatedSeconds, 300, accuracy: 0.001)
        XCTAssertEqual(weekday[0].count, 3)

        let daily = PlayStatsAggregator.dailyHeatmap(events: mixed, days: 1, referenceDate: hour11, calendar: calendar)
        XCTAssertEqual(daily.count, 1)
        XCTAssertEqual(daily[0].actualSeconds, 80, accuracy: 0.001)
        XCTAssertEqual(daily[0].legacyEstimatedSeconds, 300, accuracy: 0.001)
        XCTAssertEqual(daily[0].count, 3)
    }
}

private final class LockedList<Element: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [Element] = []

    func append(_ value: Element) {
        lock.withLock { storage.append(value) }
    }

    func snapshot() -> [Element] {
        lock.withLock { storage }
    }
}
