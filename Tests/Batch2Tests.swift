import XCTest
@testable import Echo

final class Batch2Tests: XCTestCase {
    private func makeSong(id: String, title: String, artist: String, duration: TimeInterval? = 210) -> Song {
        Song(platform: .netease, platformId: id, title: title, artist: artist, album: "Album", coverURL: nil, duration: duration, raw: [:])
    }

    // MARK: - 158 Semantic Version Comparison

    func testSemanticVersionParsingAndComparison() {
        XCTAssertEqual(SemanticVersion(parsing: "v1.2.3"), SemanticVersion(parsing: "1.2.3"))
        XCTAssertEqual(SemanticVersion(parsing: "1.2"), SemanticVersion(parsing: "1.2.0"))
        XCTAssertNil(SemanticVersion(parsing: ""))
        XCTAssertNil(SemanticVersion(parsing: "abc"))

        XCTAssertTrue(SemanticVersion.isUpdateAvailable(current: "0.4.18", latest: "0.4.19"))
        XCTAssertTrue(SemanticVersion.isUpdateAvailable(current: "0.4.18", latest: "0.5.0"))
        XCTAssertTrue(SemanticVersion.isUpdateAvailable(current: "1.0.0-beta.1", latest: "1.0.0"))
        XCTAssertFalse(SemanticVersion.isUpdateAvailable(current: "1.2.0", latest: "1.2.0"))
        XCTAssertFalse(SemanticVersion.isUpdateAvailable(current: "2.0.0", latest: "1.9.9"))
    }

    // MARK: - 133 / 162 Play Stats Aggregation & Reports

    func testPlayStatsAggregationAndStreak() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let ref = calendar.date(from: DateComponents(year: 2026, month: 12, day: 20, hour: 21, minute: 0))!
        let yesterday = calendar.date(byAdding: .day, value: -1, to: ref)!
        let twoDaysAgo = calendar.date(byAdding: .day, value: -2, to: ref)!

        let s1 = makeSong(id: "1", title: "Alpha", artist: "Singer A")
        let s2 = makeSong(id: "2", title: "Beta", artist: "Singer B")
        let known = [s1.id: s1, s2.id: s2]

        let events = [
            PlayEvent(songId: s1.id, title: s1.title, artist: s1.artist, playedAt: ref, estimatedDuration: 180),
            PlayEvent(songId: s1.id, title: s1.title, artist: s1.artist, playedAt: yesterday, estimatedDuration: 180),
            PlayEvent(songId: s2.id, title: s2.title, artist: s2.artist, playedAt: twoDaysAgo, estimatedDuration: 240)
        ]

        // Legacy playCounts has s2 = 5 (larger than event count 1), s1 = 1 (smaller than event count 2).
        let legacy = [s1.id: 1, s2.id: 5]
        XCTAssertEqual(PlayStatsAggregator.totalPlays(events: events, legacyPlayCounts: legacy), 7)
        XCTAssertEqual(PlayStatsAggregator.uniqueSongCount(events: events, legacyPlayCounts: legacy), 2)

        let topSongs = PlayStatsAggregator.topSongs(events: events, legacyPlayCounts: legacy, knownSongs: known)
        XCTAssertEqual(topSongs.first?.songId, s2.id)
        XCTAssertEqual(topSongs.first?.count, 5)

        let hourly = PlayStatsAggregator.hourlyDistribution(events: events, calendar: calendar)
        XCTAssertEqual(hourly.count, 24)
        XCTAssertEqual(hourly[21].count, 3)

        let heatmap = PlayStatsAggregator.dailyHeatmap(events: events, days: 7, referenceDate: ref, calendar: calendar)
        XCTAssertEqual(heatmap.count, 7)
        XCTAssertEqual(heatmap.last?.count, 1)

        let insights = PlayStatsAggregator.insights(events: events, legacyPlayCounts: legacy, knownSongs: known, referenceDate: ref, calendar: calendar)
        XCTAssertEqual(insights.streakDays, 3)
        XCTAssertEqual(insights.peakHour, 21)
        XCTAssertEqual(insights.favoriteArtist, "Singer B")

        let report = PlayStatsAggregator.periodReport(events: events, legacyPlayCounts: legacy, knownSongs: known, period: .monthly, referenceDate: ref, calendar: calendar)
        XCTAssertTrue(report.hasEnoughData)
        XCTAssertEqual(report.totalPlays, 3)
        XCTAssertEqual(report.activeDays, 3)

        let sparseReport = PlayStatsAggregator.periodReport(events: Array(events.prefix(1)), legacyPlayCounts: [:], knownSongs: known, period: .monthly, referenceDate: ref, calendar: calendar)
        XCTAssertFalse(sparseReport.hasEnoughData)
    }

    func testPlayStatsRhythmWeekdayAndHourly() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        // 2026-12-21 is Monday (weekday=2 -> index 0), 2026-12-27 is Sunday (weekday=1 -> index 6)
        let mondayMorning = calendar.date(from: DateComponents(year: 2026, month: 12, day: 21, hour: 9, minute: 15))!
        let mondayNight = calendar.date(from: DateComponents(year: 2026, month: 12, day: 21, hour: 23, minute: 30))!
        let sundayMidnight = calendar.date(from: DateComponents(year: 2026, month: 12, day: 27, hour: 0, minute: 5))!

        let events = [
            PlayEvent(songId: "s1", title: "A", artist: "Art", playedAt: mondayMorning, estimatedDuration: 180),
            PlayEvent(songId: "s2", title: "B", artist: "Art", playedAt: mondayNight, estimatedDuration: 240),
            PlayEvent(songId: "s3", title: "C", artist: "Art", playedAt: sundayMidnight, estimatedDuration: 300)
        ]

        let weekday = PlayStatsAggregator.weekdayRhythm(events: events, calendar: calendar)
        XCTAssertEqual(weekday.count, 7)
        XCTAssertEqual(weekday[0].index, 0)
        XCTAssertEqual(weekday[0].count, 2)
        XCTAssertEqual(weekday[0].estimatedSeconds, 420, accuracy: 0.001)
        XCTAssertEqual(weekday[6].index, 6)
        XCTAssertEqual(weekday[6].count, 1)
        XCTAssertEqual(weekday[6].estimatedSeconds, 300, accuracy: 0.001)
        for idx in 1...5 {
            XCTAssertEqual(weekday[idx].count, 0)
            XCTAssertEqual(weekday[idx].estimatedSeconds, 0, accuracy: 0.001)
        }

        let hourly = PlayStatsAggregator.hourlyRhythm(events: events, calendar: calendar)
        XCTAssertEqual(hourly.count, 24)
        XCTAssertEqual(hourly[0].estimatedSeconds, 300, accuracy: 0.001)
        XCTAssertEqual(hourly[0].count, 1)
        XCTAssertEqual(hourly[9].estimatedSeconds, 180, accuracy: 0.001)
        XCTAssertEqual(hourly[23].estimatedSeconds, 240, accuracy: 0.001)
        XCTAssertEqual(hourly.reduce(0.0) { $0 + $1.estimatedSeconds }, 720, accuracy: 0.001)

        // Empty events -> all zeros
        let emptyWeekday = PlayStatsAggregator.weekdayRhythm(events: [], calendar: calendar)
        XCTAssertEqual(emptyWeekday.count, 7)
        XCTAssertTrue(emptyWeekday.allSatisfy { $0.count == 0 && $0.estimatedSeconds == 0 })

        let emptyHourly = PlayStatsAggregator.hourlyRhythm(events: [], calendar: calendar)
        XCTAssertEqual(emptyHourly.count, 24)
        XCTAssertTrue(emptyHourly.allSatisfy { $0.count == 0 && $0.estimatedSeconds == 0 })
    }

    func testPlayStatsSortingModesAndLegacyFallback() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let t1 = calendar.date(from: DateComponents(year: 2026, month: 12, day: 10, hour: 10))!
        let t2 = calendar.date(from: DateComponents(year: 2026, month: 12, day: 15, hour: 10))!
        let t3 = calendar.date(from: DateComponents(year: 2026, month: 12, day: 20, hour: 10))!

        let s1 = makeSong(id: "1", title: "Song One", artist: "Artist A")
        let s2 = makeSong(id: "2", title: "Song Two", artist: "Artist B")
        let sLegacy = makeSong(id: "3", title: "Legacy Song", artist: "Artist C")
        let known = [s1.id: s1, s2.id: s2, sLegacy.id: sLegacy]

        // s1: 2 events (t2, t3), total 200s; s2: 1 event (t1), total 500s; sLegacy: 0 events, legacy count 10
        let events = [
            PlayEvent(songId: s2.id, title: s2.title, artist: s2.artist, playedAt: t1, estimatedDuration: 500),
            PlayEvent(songId: s1.id, title: s1.title, artist: s1.artist, playedAt: t2, estimatedDuration: 100),
            PlayEvent(songId: s1.id, title: s1.title, artist: s1.artist, playedAt: t3, estimatedDuration: 100)
        ]
        let legacy = [sLegacy.id: 10]

        let byCount = PlayStatsAggregator.topSongs(events: events, legacyPlayCounts: legacy, knownSongs: known, sort: .playCount)
        XCTAssertEqual(byCount.map(\.songId), [sLegacy.id, s1.id, s2.id])

        let byTime = PlayStatsAggregator.topSongs(events: events, legacyPlayCounts: legacy, knownSongs: known, sort: .listenTime)
        XCTAssertEqual(byTime.map(\.songId), [s2.id, s1.id, sLegacy.id])
        XCTAssertEqual(byTime.last?.estimatedSeconds, 0)

        let byRecent = PlayStatsAggregator.topSongs(events: events, legacyPlayCounts: legacy, knownSongs: known, sort: .recent)
        XCTAssertEqual(byRecent.map(\.songId), [s1.id, s2.id, sLegacy.id])
        XCTAssertNil(byRecent.last?.lastPlayedAt)

        let byFirst = PlayStatsAggregator.topSongs(events: events, legacyPlayCounts: legacy, knownSongs: known, sort: .firstPlayed)
        XCTAssertEqual(byFirst.map(\.songId), [s2.id, s1.id, sLegacy.id])
        XCTAssertNil(byFirst.last?.firstPlayedAt)

        // Artists follow the same 4 sort orders with legacy-only artist last on time/dates
        let artistsByTime = PlayStatsAggregator.topArtists(events: events, legacyPlayCounts: legacy, knownSongs: known, sort: .listenTime)
        XCTAssertEqual(artistsByTime.map(\.artist), ["Artist B", "Artist A", "Artist C"])

        let artistsByRecent = PlayStatsAggregator.topArtists(events: events, legacyPlayCounts: legacy, knownSongs: known, sort: .recent)
        XCTAssertEqual(artistsByRecent.map(\.artist), ["Artist A", "Artist B", "Artist C"])

        let artistsByFirst = PlayStatsAggregator.topArtists(events: events, legacyPlayCounts: legacy, knownSongs: known, sort: .firstPlayed)
        XCTAssertEqual(artistsByFirst.map(\.artist), ["Artist B", "Artist A", "Artist C"])
    }

    @MainActor
    func testPlayEventStoreClearAllResetsEventsAndActualSeconds() {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("EchoPlayStats-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = PlayEventStore(directory: dir)
        let song = makeSong(id: "42", title: "Clear Me", artist: "Tester", duration: 200)
        store.record(song: song)
        store.addListeningSeconds(125, for: song.id)
        XCTAssertEqual(store.events.count, 1)
        XCTAssertGreaterThanOrEqual(store.totalActualListeningSeconds, 125)

        store.clearAll()
        XCTAssertTrue(store.events.isEmpty)
        XCTAssertEqual(store.totalActualListeningSeconds, 0)

        let reloaded = PlayEventStore(directory: dir)
        XCTAssertTrue(reloaded.events.isEmpty)
        XCTAssertEqual(reloaded.totalActualListeningSeconds, 0)
    }

    func testMoodChorusStoreRemoveAllOnlyDeletesPrefixedKeys() throws {
        let suiteName = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        defaults.set(Data("a".utf8), forKey: "echo.moodChorus.a")
        defaults.set(Data("b".utf8), forKey: "echo.moodChorus.b")
        defaults.set("keep", forKey: "echo.other")

        MoodChorusStore.removeAll(defaults: defaults)

        XCTAssertNil(defaults.object(forKey: "echo.moodChorus.a"))
        XCTAssertNil(defaults.object(forKey: "echo.moodChorus.b"))
        XCTAssertEqual(defaults.string(forKey: "echo.other"), "keep")
    }

    @MainActor
    func testPlayEventStoreClearAllIncrementsEpochAndClearsMoodChorus() {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("EchoPlayStats-\(UUID().uuidString)", isDirectory: true)
        let moodKey = "echo.moodChorus.clear-test-\(UUID().uuidString)"
        defer {
            try? FileManager.default.removeItem(at: dir)
            UserDefaults.standard.removeObject(forKey: moodKey)
        }

        let store = PlayEventStore(directory: dir)
        let epochBefore = store.clearEpoch
        UserDefaults.standard.set(Data("mood".utf8), forKey: moodKey)
        XCTAssertNotNil(UserDefaults.standard.object(forKey: moodKey))

        store.clearAll()

        XCTAssertNil(UserDefaults.standard.object(forKey: moodKey))
        XCTAssertEqual(store.clearEpoch, epochBefore + 1)
    }

    // MARK: - 140 Config Encryption Round-Trip

    func testConfigEncryptionRoundTripAndErrorHandling() throws {
        let pkg = EchoConfigPackage(
            schemaVersion: EchoConfigPackage.currentVersion,
            exportedAt: Date(timeIntervalSince1970: 1_700_000_000),
            includesCredentials: false,
            settings: ["echo.selectedTheme": "s:qqGreen", "echo.bg.opacity": "d:0.5"],
            credentials: nil
        )

        let encrypted = try ConfigExportCrypto.encrypt(package: pkg, password: "correct-horse-battery")
        let decrypted = try ConfigExportCrypto.decrypt(data: encrypted, password: "correct-horse-battery")
        XCTAssertEqual(decrypted, pkg)

        XCTAssertThrowsError(try ConfigExportCrypto.decrypt(data: encrypted, password: "wrong-password")) { error in
            XCTAssertEqual(error as? ConfigCryptoError, .wrongPasswordOrCorrupted)
        }

        XCTAssertThrowsError(try ConfigExportCrypto.encrypt(package: pkg, password: "")) { error in
            XCTAssertEqual(error as? ConfigCryptoError, .emptyPassword)
        }

        XCTAssertThrowsError(try ConfigExportCrypto.decrypt(data: Data("not-json".utf8), password: "abc")) { error in
            XCTAssertEqual(error as? ConfigCryptoError, .invalidFormat)
        }
    }

    // MARK: - 155 Log Sanitization

    func testLogSanitizerRedactsCredentials() {
        let raw = "Authorization: Bearer ghp_secretToken12345; password=myPass123; token:abcDEF; MUSIC_U=neSecret; SESSDATA=biliSecret; bili_jct=jctVal; p_skey=qqSkey; qrsig=qrSigVal"
        let sanitized = LogSanitizer.sanitize(raw)
        XCTAssertFalse(sanitized.contains("ghp_secretToken12345"))
        XCTAssertFalse(sanitized.contains("myPass123"))
        XCTAssertFalse(sanitized.contains("abcDEF"))
        XCTAssertFalse(sanitized.contains("neSecret"))
        XCTAssertFalse(sanitized.contains("biliSecret"))
        XCTAssertFalse(sanitized.contains("jctVal"))
        XCTAssertFalse(sanitized.contains("qqSkey"))
        XCTAssertFalse(sanitized.contains("qrSigVal"))
        XCTAssertTrue(sanitized.contains("[REDACTED]"))
    }

    // MARK: - 147 Theme Hex Parsing

    func testThemeHexParsing() {
        let rgb = ThemeColorHelper.parseHexRGB("#146B41")
        XCTAssertNotNil(rgb)
        XCTAssertEqual(rgb?.r ?? 0, 20.0 / 255.0, accuracy: 0.001)
        XCTAssertEqual(rgb?.g ?? 0, 107.0 / 255.0, accuracy: 0.001)
        XCTAssertEqual(rgb?.b ?? 0, 65.0 / 255.0, accuracy: 0.001)
        XCTAssertNil(ThemeColorHelper.parseHexRGB("invalid"))
    }

    // MARK: - 163 Cover URL Mapping Store

    @MainActor
    func testCoverUrlMappingStorePersistenceAndMerge() {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("EchoCoverMap-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = CoverUrlMappingStore(directory: dir)
        let url = URL(string: "https://example.com/cover.jpg")!
        store.set(url: url, for: "netease:100")
        XCTAssertEqual(store.url(for: "netease:100"), url)

        let reloaded = CoverUrlMappingStore(directory: dir)
        XCTAssertEqual(reloaded.url(for: "netease:100"), url)

        reloaded.merge(["qq:200": "https://example.com/qq.jpg", "bad": ""])
        XCTAssertEqual(reloaded.count, 2)
        XCTAssertEqual(reloaded.url(for: "qq:200")?.absoluteString, "https://example.com/qq.jpg")
    }
}
