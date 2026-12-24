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
