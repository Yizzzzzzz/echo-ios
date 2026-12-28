import SwiftUI
import UIKit
import XCTest
@testable import Echo

final class Batch16Tests: XCTestCase {
    private func makeSong(
        platform: Platform = .netease,
        id: String = "1",
        title: String = "Song",
        artist: String = "Artist",
        duration: TimeInterval? = 200
    ) -> Song {
        Song(
            platform: platform,
            platformId: id,
            title: title,
            artist: artist,
            album: nil,
            coverURL: nil,
            duration: duration,
            raw: [:]
        )
    }

    // MARK: - Item 2: Play All Count Formatting & Button Contrast

    func testPlayAllTitleFormatterShowsCountAndRemotePartialProgress() {
        XCTAssertEqual(PlayAllTitleFormatter.title(loadedCount: 0), "播放全部（0 首）")
        XCTAssertEqual(PlayAllTitleFormatter.title(loadedCount: 42), "播放全部（42 首）")
        XCTAssertEqual(PlayAllTitleFormatter.title(loadedCount: -3), "播放全部（0 首）")
        XCTAssertEqual(
            PlayAllTitleFormatter.title(loadedCount: 40, totalCount: 120, isComplete: false),
            "播放全部（40/120 首）"
        )
        XCTAssertEqual(
            PlayAllTitleFormatter.title(loadedCount: 118, totalCount: 120, isComplete: true),
            "播放全部（118 首）"
        )
        XCTAssertEqual(
            PlayAllTitleFormatter.title(loadedCount: 30, totalCount: nil, isComplete: false),
            "播放全部（30 首）"
        )
        XCTAssertEqual(
            PlayAllTitleFormatter.title(loadedCount: 30, totalCount: 30, isComplete: false),
            "播放全部（30 首）"
        )
    }

    func testPlayAllDarkFillMaintainsReadableContrastWithWhiteAcrossAllThemes() {
        let schemes: [UIUserInterfaceStyle] = [.light, .dark]
        let accents: [Color] = EchoTheme.allCases.map(\.accentColor) + [
            Color.white,
            Color(red: 0.96, green: 0.92, blue: 0.25),
            Color(red: 0.90, green: 0.91, blue: 0.93),
            Color.black
        ]
        for scheme in schemes {
            let traits = UITraitCollection(userInterfaceStyle: scheme)
            for accent in accents {
                let bg = UIColor(ThemeColorHelper.darkPlayAllBackground(accent: accent)).resolvedColor(with: traits)
                var r: CGFloat = 0
                var g: CGFloat = 0
                var b: CGFloat = 0
                var a: CGFloat = 0
                XCTAssertTrue(bg.getRed(&r, green: &g, blue: &b, alpha: &a))
                let lum = ThemeColorHelper.relativeLuminance(r: Double(r), g: Double(g), b: Double(b))
                let ratio = ThemeColorHelper.contrastRatio(l1: 1.0, l2: lum)
                XCTAssertGreaterThanOrEqual(ratio, 4.5, "PlayAll background must stay dark enough for white text")
            }
        }
    }

    func testContrastingOnAccentAvoidsWhiteOnNearWhite() {
        let darkTraits = UITraitCollection(userInterfaceStyle: .dark)
        let deepBlackDarkAccent = EchoTheme.deepBlack.accentColor // #E8EAED in dark mode
        let onDeepBlackDark = UIColor(ThemeColorHelper.contrastingOnAccent(for: deepBlackDarkAccent))
            .resolvedColor(with: darkTraits)
        var r: CGFloat = 0
        var g: CGFloat = 0
        var b: CGFloat = 0
        var a: CGFloat = 0
        XCTAssertTrue(onDeepBlackDark.getRed(&r, green: &g, blue: &b, alpha: &a))
        XCTAssertLessThan(ThemeColorHelper.relativeLuminance(r: Double(r), g: Double(g), b: Double(b)), 0.1)

        let darkBlueAccent = Color(red: 0.05, green: 0.20, blue: 0.55)
        let onDarkBlue = UIColor(ThemeColorHelper.contrastingOnAccent(for: darkBlueAccent))
            .resolvedColor(with: darkTraits)
        XCTAssertTrue(onDarkBlue.getRed(&r, green: &g, blue: &b, alpha: &a))
        XCTAssertGreaterThan(ThemeColorHelper.relativeLuminance(r: Double(r), g: Double(g), b: Double(b)), 0.9)
    }

    @MainActor
    func testFavoritesAtomicRemoveReorderAndBackupCompatibility() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("EchoFav-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = LibraryStore(directory: dir)
        let a = makeSong(id: "a", title: "Alpha")
        let b = makeSong(id: "b", title: "Beta")
        let c = makeSong(id: "c", title: "Gamma")
        store.toggleFavorite(a)
        store.toggleFavorite(b)
        store.toggleFavorite(c)
        XCTAssertEqual(store.favorites, [c, b, a])

        store.reorderFavorites(from: IndexSet(integer: 0), to: 3)
        XCTAssertEqual(store.favorites, [b, a, c])

        store.removeFavorites([a.id])
        XCTAssertEqual(store.favorites, [b, c])

        let reloaded = LibraryStore(directory: dir)
        XCTAssertEqual(reloaded.favorites, [b, c])

        // 备份导出/导入格式保持兼容
        let exported = try reloaded.exportData()
        let otherDir = dir.appendingPathComponent("other")
        let importedStore = LibraryStore(directory: otherDir)
        _ = try importedStore.importData(exported)
        XCTAssertEqual(importedStore.favorites, [b, c])

        // 写入失败时不发布内存变更
        try FileManager.default.removeItem(at: dir)
        reloaded.removeFavorites([b.id])
        reloaded.toggleFavorite(a)
        reloaded.toggleFavorite(c)
        reloaded.reorderFavorites(from: IndexSet(integer: 1), to: 0)
        XCTAssertNotNil(reloaded.saveError)
        XCTAssertEqual(reloaded.favorites, [b, c])
    }

    @MainActor
    func testFavoritesCopyDeduplicatesAndStaleMoveCannotCorruptOrder() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let library = LibraryStore(directory: dir)
        let a = makeSong(id: "a")
        let b = makeSong(id: "b")
        _ = try library.addSongs([a, b], to: .liked)
        library.reorderFavorites(from: IndexSet(integer: 2), to: 0)
        library.reorderFavorites(from: IndexSet(integer: 0), to: 3)
        library.createPlaylist(name: "收藏副本")
        let id = try XCTUnwrap(library.playlists.first?.id)
        library.copyFavorites([a.id, b.id], to: id)
        library.copyFavorites([b.id], to: id)
        let restored = LibraryStore(directory: dir)
        XCTAssertEqual(restored.favorites, [a, b])
        XCTAssertEqual(restored.playlists.first?.songs, [a, b])
        XCTAssertEqual(restored.history[id]?.count, 1)
    }

    @MainActor
    func testExistingDownloadIndexStillResolvesPlaybackAndExportFile() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let song = makeSong()
        let url = dir.appendingPathComponent("existing.m4a")
        try Data([1, 2, 3]).write(to: url)
        let item = DownloadItem(song: song, status: .completed, progress: 1, fileSize: 3,
                                filename: url.lastPathComponent, quality: "high", errorMessage: nil,
                                addedAt: Date(), completedAt: Date())
        try JSONEncoder().encode([item]).write(to: dir.appendingPathComponent("downloads.json"))
        let store = DownloadStore(directory: dir)
        XCTAssertEqual(store.downloadedItems.map(\.song), [song])
        XCTAssertEqual(store.localFileURL(for: song.id), url)
        XCTAssertTrue(store.activeItems.isEmpty)
        XCTAssertEqual(store.sweepOrphans(), 0)
        XCTAssertEqual(store.localFileURL(for: song.id), url)
        store.deleteDownloaded(songId: song.id)
        XCTAssertNil(store.localFileURL(for: song.id))
    }

    // MARK: - Item 7: Lyric Offset ±2s Line Switch & Word Sweep

    func testLyricOffsetPlusMinusTwoSecondsUpdatesActiveLineAndSweepConsistently() throws {
        let lines = LyricsClient.parseQRC("""
        [1000,3000]第(1000,1000)一(2000,1000)句(3000,1000)
        [5000,3000]第(5000,1000)二(6000,1000)句(7000,1000)
        [9000,3000]第(9000,1000)三(10000,1000)句(11000,1000)
        """)
        XCTAssertEqual(lines.count, 3)

        // 正偏移 (+2.0s) = 歌词延迟 2 秒；负偏移 (-2.0s) = 歌词提前 2 秒
        // 在播放时刻 t = 5.5s：
        // - 0.0s 偏移：处于第 2 句（5.0s...8.0s）
        // - +2.0s 偏移：歌词延后 2s，第 2 句需到 7.0s 才开始，此时仍停在第 1 句（1.0+2.0=3.0 <= 5.5 < 7.0）
        // - -2.0s 偏移：在 t = 7.5s 时，第 3 句（9.0-2.0=7.0 <= 7.5）提前切入
        XCTAssertEqual(LyricLine.activeIndex(in: lines, at: 5.5, offset: 0.0), 1)
        XCTAssertEqual(LyricLine.activeIndex(in: lines, at: 5.5, offset: 2.0), 0)
        XCTAssertEqual(LyricLine.activeIndex(in: lines, at: 7.5, offset: 0.0), 1)
        XCTAssertEqual(LyricLine.activeIndex(in: lines, at: 7.5, offset: -2.0), 2)

        // 逐字扫光与行切换语义一致（lyricTime = playbackTime - offset）
        let secondLine = try XCTUnwrap(lines[safe: 1])
        let sweepZero = LyricSweepCalculator.revealedUTF16Units(
            line: secondLine,
            nextLineTime: lines[2].time,
            displayText: secondLine.text,
            useWordTimings: true,
            playbackTime: 6.5,
            duration: 200,
            lyricOffset: 0.0
        )
        // lyricTime = 6.5 -> "第" (1.0) + "二" (0.5) = 1.5
        XCTAssertEqual(sweepZero, 1.5, accuracy: 0.001)

        // 偏移 +2.0s（歌词延迟）：t=6.5 -> lyricTime=4.5 < 5.0 -> 尚未扫到任何字 (0.0)
        let sweepDelayed = LyricSweepCalculator.revealedUTF16Units(
            line: secondLine,
            nextLineTime: lines[2].time,
            displayText: secondLine.text,
            useWordTimings: true,
            playbackTime: 6.5,
            duration: 200,
            lyricOffset: 2.0
        )
        XCTAssertEqual(sweepDelayed, 0.0, accuracy: 0.001)

        // 偏移 -2.0s（歌词提前）：t=6.5 -> lyricTime=8.5 >= 8.0 -> 整行已扫完 (3.0)
        let sweepAdvanced = LyricSweepCalculator.revealedUTF16Units(
            line: secondLine,
            nextLineTime: lines[2].time,
            displayText: secondLine.text,
            useWordTimings: true,
            playbackTime: 6.5,
            duration: 200,
            lyricOffset: -2.0
        )
        XCTAssertEqual(sweepAdvanced, 3.0, accuracy: 0.001)

        // 纯行歌词扫光同样遵循正数=延迟、负数=提前语义
        let plainLine = LyricLine(id: 0, time: 5.0, text: "ABCD", words: [], endTime: 9.0)
        let plainZero = LyricSweepCalculator.revealedUTF16Units(
            line: plainLine,
            nextLineTime: 9.0,
            displayText: plainLine.text,
            useWordTimings: false,
            playbackTime: 7.0,
            duration: 200,
            lyricOffset: 0.0
        )
        XCTAssertEqual(plainZero, 2.0, accuracy: 0.001)
        let plainDelayed = LyricSweepCalculator.revealedUTF16Units(
            line: plainLine,
            nextLineTime: 9.0,
            displayText: plainLine.text,
            useWordTimings: false,
            playbackTime: 7.0,
            duration: 200,
            lyricOffset: 2.0
        )
        XCTAssertEqual(plainDelayed, 0.0, accuracy: 0.001)
        let plainAdvanced = LyricSweepCalculator.revealedUTF16Units(
            line: plainLine,
            nextLineTime: 9.0,
            displayText: plainLine.text,
            useWordTimings: false,
            playbackTime: 7.0,
            duration: 200,
            lyricOffset: -2.0
        )
        XCTAssertEqual(plainAdvanced, 4.0, accuracy: 0.001)

        // 来源默认偏移按实际 sourceKey 隔离并量化到 0.5s 步进
        let prevQQ = LyricDefaultOffsetStore.offset(for: .qq)
        let prevNetease = LyricDefaultOffsetStore.offset(for: .netease)
        defer {
            LyricDefaultOffsetStore.setOffset(prevQQ, for: .qq)
            LyricDefaultOffsetStore.setOffset(prevNetease, for: .netease)
        }
        LyricDefaultOffsetStore.setOffset(1.3, for: .qq)
        LyricDefaultOffsetStore.setOffset(-1.6, for: .netease)
        XCTAssertEqual(LyricDefaultOffsetStore.offset(for: .qq), 1.5, accuracy: 0.001)
        XCTAssertEqual(LyricDefaultOffsetStore.offset(for: .netease), -1.5, accuracy: 0.001)
    }

    // MARK: - Item 8: QQ QRC Parsing, Word-First Ranking & Auto->QQ One-Time Migration

    func testParseQRCXmlEntitiesOffsetAndLiteralParens() throws {
        let xml = """
        <?xml version="1.0" encoding="utf-8"?>
        <QrcInfos>
          <LyricInfo LyricCount="1">
            <Lyric_1 LyricType="1" LyricContent="[offset:500]&#10;[1000,2000]Hello (yo)(1000,500) &amp; world&quot;(1500,1500,0)&#10;[4000,1000]Plain line"/>
          </LyricInfo>
        </QrcInfos>
        """
        let lines = LyricsClient.parseQRC(xml)
        XCTAssertEqual(lines.count, 2)
        let first = try XCTUnwrap(lines.first)
        XCTAssertEqual(first.time, 1.5, accuracy: 0.001)
        XCTAssertEqual(first.endTime ?? 0, 3.5, accuracy: 0.001)
        XCTAssertEqual(first.text, "Hello (yo) & world\"")
        XCTAssertEqual(first.words.count, 2)
        XCTAssertEqual(first.words[0].text, "Hello (yo)")
        XCTAssertEqual(first.words[0].time, 1.5, accuracy: 0.001)
        XCTAssertEqual(first.words[0].duration, 0.5, accuracy: 0.001)
        XCTAssertEqual(first.words[1].text, " & world\"")
        XCTAssertEqual(first.words[1].time, 2.0, accuracy: 0.001)
        XCTAssertEqual(first.words[1].duration, 1.5, accuracy: 0.001)

        let second = try XCTUnwrap(lines.last)
        XCTAssertEqual(second.time, 4.5, accuracy: 0.001)
        XCTAssertEqual(second.text, "Plain line")
        XCTAssertFalse(second.hasWordTiming)

        // 普通 LRC 不被 parseQRC 误解析
        XCTAssertTrue(LyricsClient.parseQRC("[00:01.00]Standard LRC").isEmpty)
    }

    func testWordFirstRankingPrioritizesQQQRCAndFallsBackToOtherWordSourcesBeforeLineLyrics() throws {
        let qqWord = LyricFetchResult(
            lines: LyricsClient.parseQRC("[1000,1000]晴(1000,500)天(1500,500)"),
            sourceKey: .qq,
            sourceLabel: "QQ音乐"
        )
        let amllWord = LyricFetchResult(
            lines: LyricsClient.parseYRC("[1000,1000](1000,500,0)晴(1500,500,0)天"),
            sourceKey: .amll,
            sourceLabel: "AMLL"
        )
        let neteaseWord = LyricFetchResult(
            lines: LyricsClient.parseYRC("[1000,1000](1000,500,0)晴(1500,500,0)天"),
            sourceKey: .netease,
            sourceLabel: "网易云"
        )
        let qqLineWithTrans = LyricFetchResult(
            lines: LyricsClient.parseDualLRC("[00:01.00]Sunny\n[00:01.00]晴天"),
            sourceKey: .qq,
            sourceLabel: "QQ音乐"
        )
        let neteaseLine = LyricFetchResult(
            lines: LyricsClient.lineLyrics("[00:01.00]Sunny"),
            sourceKey: .netease,
            sourceLabel: "网易云"
        )

        // 1. QQ 逐字排第一，压过 AMLL / 网易逐字
        let topWord = try XCTUnwrap(LyricsClient.chooseBestWordFirstCandidate([neteaseWord, amllWord, qqWord]))
        XCTAssertEqual(topWord.sourceKey, .qq)

        // 2. 无 QQ 逐字时，即使 QQ 有行歌词，也优先选用其他逐字源（AMLL/网易），并借 QQ 补译文
        let fallbackWord = try XCTUnwrap(LyricsClient.chooseBestWordFirstCandidate([qqLineWithTrans, neteaseWord]))
        XCTAssertEqual(fallbackWord.sourceKey, .netease)
        XCTAssertEqual(fallbackWord.lines.first?.translation, "晴天")

        // 3. 所有源都无逐字时，才回退行歌词，且 QQ 行歌词排第一
        let fallbackLine = try XCTUnwrap(LyricsClient.chooseBestWordFirstCandidate([neteaseLine, qqLineWithTrans]))
        XCTAssertEqual(fallbackLine.sourceKey, .qq)

        // 4. 来源请求顺序：默认 QQ 放首位，随后 AMLL、网易、酷狗、LRCLIB
        let defaultOrder = LyricsClient.wordFirstSourceOrder(preferred: .qq, nativeSource: .netease)
        XCTAssertEqual(defaultOrder.first, .qq)
        XCTAssertEqual(LyricsClient.wordFirstSourceOrder(preferred: .auto, nativeSource: .netease,
                                                        remembered: .kugou).first, .qq)
        XCTAssertEqual(LyricsClient.wordFirstSourceOrder(preferred: .auto, nativeSource: .netease,
                                                        remembered: .kugou, preferWords: false).first, .kugou)
        XCTAssertEqual(LyricsClient.wordFirstSourceOrder(preferred: .netease, nativeSource: .qq,
                                                        remembered: .qq).first, .netease)
        XCTAssertEqual(defaultOrder, [.qq, .amll, .netease, .kugou, .lrclib])
    }

    func testQQPayloadDecodingAndCrossPlatformMismatch() {
        let payload = "[offset:nan]\n[1000,500]词(1000,500)"
        let lines = LyricsClient.qqBaseLines(Data(payload.utf8).base64EncodedString())
        XCTAssertEqual(lines.first?.time, 1)
        XCTAssertTrue(lines.first?.hasWordTiming == true)
        XCTAssertTrue(LyricsClient.qqBaseLines(#"<Lyric LyricContent=""/>"#).isEmpty)
        XCTAssertEqual(LyricsClient.qqBaseLines("[00:01.00]普通歌词").first?.text, "普通歌词")

        let original = makeSong()
        let unrelated = makeSong(platform: .qq, title: "Different")
        let live = makeSong(platform: .qq, title: "Song (Live)")
        let otherVersion = makeSong(platform: .qq, duration: 80)
        let match = makeSong(platform: .qq, id: "match", duration: 201)
        XCTAssertNil(LyricsClient.matchingLyricSong(for: original, candidates: [unrelated, live, otherVersion]))
        XCTAssertEqual(LyricsClient.matchingLyricSong(for: original, candidates: [unrelated, match]), match)
    }

    func testRematchPreservesQRCWordTimingAcrossMinuteBoundary() throws {
        let original = LyricsClient.parseQRC("[59999,1200]首(59999,400)句(60600,599)")
        let lrc = LyricsClient.formatLRC(original, preserveWords: true)
        let parsed = try XCTUnwrap(LyricsClient.parseDualLRC(lrc).first)
        XCTAssertEqual(parsed.text, "首句")
        XCTAssertEqual(parsed.words.count, 2)
        XCTAssertEqual(parsed.words.first?.time ?? 0, 59.999, accuracy: 0.001)
        XCTAssertEqual(parsed.words.first?.duration ?? 0, 0.4, accuracy: 0.001)
        XCTAssertEqual(parsed.words.last?.time ?? 0, 60.6, accuracy: 0.001)
        XCTAssertEqual(parsed.words.last?.duration ?? 0, 0.599, accuracy: 0.001)
        XCTAssertFalse(LyricsClient.parseQRC("[1000,500]行(1000,0)").first?.hasWordTiming ?? true)
    }

    func testCachedLyricsUseProductionRankingAndHonorManualWordSource() async throws {
        let song = makeSong()
        let cache = LyricsCache()
        let client = LyricsClient(cache: cache, finalCache: nil)
        let word = LyricsClient.parseQRC("[1000,500]词(1000,500)")
        let plain = LyricsClient.lineLyrics("[00:01.00]原文")
        func store(_ key: LyricOffsetSourceKey, _ lines: [LyricLine]) {
            guard let source = key.preferenceSource else { return }
            cache.store(LyricFetchResult(lines: lines, sourceKey: key, sourceLabel: key.displayName),
                        for: LyricsCache.Key(song: song, source: source, preferWords: true))
        }
        store(.qq, word)
        store(.amll, word)
        store(.netease, word)
        store(.kugou, plain)
        store(.lrclib, plain)
        let auto = try await client.fetchLyrics(song, preferWords: true, sourceOverride: .auto)
        XCTAssertEqual(auto.sourceKey, .qq)
        let manual = try await client.fetchLyrics(song, preferWords: true, sourceOverride: .netease)
        XCTAssertEqual(manual.sourceKey, .netease)
        store(.qq, plain)
        let upgraded = try await client.fetchLyrics(song, preferWords: true, sourceOverride: .qq)
        XCTAssertEqual(upgraded.sourceKey, .amll)
        store(.amll, plain)
        let next = try await client.fetchLyrics(song, preferWords: true, sourceOverride: .qq)
        XCTAssertEqual(next.sourceKey, .netease)
        store(.netease, plain)
        let fallback = try await client.fetchLyrics(song, preferWords: true, sourceOverride: .qq)
        XCTAssertEqual(fallback.sourceKey, .qq)
    }

    func testLyricSourceOneTimeMigrationMovesAutoToQQWithoutOverwritingManualSelections() throws {
        let suite = "echo.test.lyric.mig.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        // 1. 全新用户 -> QQ
        XCTAssertEqual(LyricSourcePreference.migrateDefaultToQQIfNeeded(in: defaults), .qq)

        // 2. 老用户 auto -> 一次性迁移至 QQ
        defaults.removePersistentDomain(forName: suite)
        defaults.set(LyricSourcePreference.auto.rawValue, forKey: EchoPlayerStorageKeys.preferredLyricSource)
        XCTAssertEqual(LyricSourcePreference.migrateDefaultToQQIfNeeded(in: defaults), .qq)
        XCTAssertEqual(defaults.string(forKey: EchoPlayerStorageKeys.preferredLyricSource), LyricSourcePreference.qq.rawValue)

        // 迁移后用户主动切回 auto 不再被反复覆盖
        defaults.set(LyricSourcePreference.auto.rawValue, forKey: EchoPlayerStorageKeys.preferredLyricSource)
        XCTAssertEqual(LyricSourcePreference.migrateDefaultToQQIfNeeded(in: defaults), .auto)

        // 3. 老用户手动选择过网易云 -> 绝不覆盖
        defaults.removePersistentDomain(forName: suite)
        defaults.set(LyricSourcePreference.netease.rawValue, forKey: EchoPlayerStorageKeys.preferredLyricSource)
        XCTAssertEqual(LyricSourcePreference.migrateDefaultToQQIfNeeded(in: defaults), .netease)
    }

    // MARK: - Items 5 & 6: Player Menu State Equality & Snapshot Freeze

    @MainActor
    func testPlayerMenuIgnoresCallbackRebuildsAndRefreshesForNewSong() {
        let initial = PlayerMoreOptionsState(
            songID: "qq:001",
            isFavorite: false,
            isDisliked: false,
            hasPlaylists: true,
            downloadedURL: nil,
            displayTitle: "晴天",
            displayArtist: "周杰伦",
            publicURL: nil,
            isShowingLyrics: false,
            lyricDisplayMode: .bilingual,
            buttonSize: 40,
            accessibilityLabel: "更多选项"
        )
        let sameCopy = PlayerMoreOptionsState(
            songID: "qq:001",
            isFavorite: false,
            isDisliked: false,
            hasPlaylists: true,
            downloadedURL: nil,
            displayTitle: "晴天",
            displayArtist: "周杰伦",
            publicURL: nil,
            isShowingLyrics: false,
            lyricDisplayMode: .bilingual,
            buttonSize: 40,
            accessibilityLabel: "更多选项"
        )
        XCTAssertEqual(initial, sameCopy)

        let leaf = PlayerMoreOptionsMenuLeaf(state: initial, actions: .init(onShowArtist: {}))
        let rebuilt = PlayerMoreOptionsMenuLeaf(state: sameCopy, actions: .init(onShowArtist: {}))
        XCTAssertEqual(leaf, rebuilt)
        let updated = PlayerMoreOptionsState(
            songID: "qq:002",
            isFavorite: true,
            isDisliked: false,
            hasPlaylists: true,
            downloadedURL: nil,
            displayTitle: "稻香",
            displayArtist: "周杰伦",
            publicURL: nil,
            isShowingLyrics: false,
            lyricDisplayMode: .bilingual,
            buttonSize: 40,
            accessibilityLabel: "更多选项"
        )
        XCTAssertNotEqual(leaf, PlayerMoreOptionsMenuLeaf(state: updated, actions: .init()))
    }

    // MARK: - Item 15: Reactive Tap Sampling Gate, Watchdog Silent Mode & Circuit Breaker

    func testAudioTapLifecyclePolicyAndSingleSongCircuitBreaker() {
        XCTAssertTrue(AudioTapLifecyclePolicy.shouldPreattachTap(
            reactiveSettingEnabled: true,
            isDisabledForSong: false,
            isCasting: false,
            isPlaylistURL: false
        ))
        XCTAssertFalse(AudioTapLifecyclePolicy.shouldPreattachTap(
            reactiveSettingEnabled: false,
            isDisabledForSong: false,
            isCasting: false,
            isPlaylistURL: false
        ))
        XCTAssertFalse(AudioTapLifecyclePolicy.shouldPreattachTap(
            reactiveSettingEnabled: true,
            isDisabledForSong: true,
            isCasting: false,
            isPlaylistURL: false
        ))
        XCTAssertFalse(AudioTapLifecyclePolicy.shouldPreattachTap(
            reactiveSettingEnabled: true,
            isDisabledForSong: false,
            isCasting: false,
            isPlaylistURL: true
        ))

        // 页面关闭时只关闭采样门控，不卸载 tap
        XCTAssertFalse(AudioTapLifecyclePolicy.shouldEnableSampling(
            reactiveSettingEnabled: true,
            uiSamplingWanted: false,
            isPlaying: true,
            isDisabledForSong: false,
            isCasting: false
        ))
        XCTAssertTrue(AudioTapLifecyclePolicy.shouldEnableSampling(
            reactiveSettingEnabled: true,
            uiSamplingWanted: true,
            isPlaying: true,
            isDisabledForSong: false,
            isCasting: false
        ))

        // 单曲最多熔断一次，切歌后重置
        var circuit = AudioTapCircuitState()
        circuit.reset(for: "song-A")
        XCTAssertFalse(circuit.isDisabledForSong)
        XCTAssertTrue(circuit.tripOnce())
        XCTAssertTrue(circuit.isDisabledForSong)
        XCTAssertEqual(circuit.downgradeCount, 1)
        XCTAssertFalse(circuit.tripOnce())
        XCTAssertEqual(circuit.downgradeCount, 1)

        circuit.reset(for: "song-A")
        XCTAssertTrue(circuit.isDisabledForSong)
        XCTAssertFalse(circuit.tripOnce())
        circuit.reset(for: "song-B")
        XCTAssertFalse(circuit.isDisabledForSong)
        XCTAssertEqual(circuit.downgradeCount, 0)
        XCTAssertTrue(circuit.tripOnce())
    }

    func testAudioTapWatchdogDoesNotFalseTripInSilentGatedMode() {
        var monitor = AudioTapWatchdog(position: 10, now: 0)
        // 静默门控态持续 10 秒且 0 采样，只要播放进度正常就不误判 detach
        for step in 1...10 {
            let action = monitor.check(
                position: 10 + Double(step),
                samples: 0,
                failed: false,
                samplingActive: false,
                now: Double(step)
            )
            XCTAssertEqual(action, .keep)
        }
        // 重新打开播放页恢复采样后，给予完整 3 秒采样窗口
        XCTAssertEqual(monitor.check(position: 21, samples: 0, failed: false, samplingActive: true, now: 11), .keep)
        XCTAssertEqual(monitor.check(position: 22, samples: 0, failed: false, samplingActive: true, now: 12), .keep)
        XCTAssertEqual(monitor.check(position: 23, samples: 0, failed: false, samplingActive: true, now: 13), .keep)
        XCTAssertEqual(monitor.check(position: 24, samples: 0, failed: false, samplingActive: true, now: 14), .detach)

        // 静默门控态下若真正播放卡死或 tap 报错，依然正常触发熔断
        var stalled = AudioTapWatchdog(position: 5, now: 0)
        XCTAssertEqual(stalled.check(position: 5, samples: 0, failed: false, samplingActive: false, now: 2), .retryWithoutTap)
        var broken = AudioTapWatchdog(position: 5, now: 0)
        XCTAssertEqual(broken.check(position: 6, samples: 0, failed: true, samplingActive: false, now: 1), .detach)
    }

    func testTapWatchdogHandlesBufferingAndDelayedSamplingWake() {
        var monitor = AudioTapWatchdog(position: .nan, now: 0)
        XCTAssertEqual(monitor.check(position: 2, samples: 0, failed: false, samplingActive: false, now: 5), .keep)
        XCTAssertEqual(monitor.check(position: 10, samples: 0, failed: false, now: 13), .keep)
        XCTAssertEqual(monitor.check(position: 10, samples: 0, failed: false, playing: false, now: 20), .keep)
        XCTAssertEqual(monitor.check(position: 10, samples: 0, failed: true, playing: false, now: 21), .retryWithoutTap)
    }

    func testExpansionCoversAsymmetricInsetsWithoutShiftingContent() {
        let size = CGSize(width: 360, height: 720)
        let insets = EdgeInsets(top: 59, leading: 8, bottom: 34, trailing: 12)
        let frame = FullPlayerView.surfaceFrame(contentSize: size, insets: insets)
        XCTAssertEqual(frame, CGRect(x: -8, y: -59, width: 380, height: 813))
        XCTAssertEqual(frame.minY + insets.top, 0)
        XCTAssertEqual(frame.minX + insets.leading, 0)
        for p in [0.0, 0.3, 0.8, 1.0] {
            let state = PlayerPresentation(progress: p, reduceMotion: false, suppressSurfaceTransform: true)
            XCTAssertEqual(state.surfaceScale, 1)
            XCTAssertEqual(state.surfaceOffsetY, 0)
            XCTAssertEqual(state.surfaceCornerRadius, 0)
        }
    }

    // MARK: - Item 16: Upper-Area Swipe Classifier

    func testUpperSwipeClassifierDirectionLockEdgeExclusionAndLandscapeDisable() {
        let width: CGFloat = 390
        XCTAssertEqual(
            PlayerUpperSwipeClassifier.classify(startX: 120, dx: -8, dy: 1, containerWidth: width, horizontalEnabled: true),
            .undecided
        )
        // 左右 20pt 边缘排除
        XCTAssertEqual(
            PlayerUpperSwipeClassifier.classify(startX: 12, dx: 40, dy: 0, containerWidth: width, horizontalEnabled: true),
            .ignored
        )
        XCTAssertEqual(
            PlayerUpperSwipeClassifier.classify(startX: width - 12, dx: -40, dy: 0, containerWidth: width, horizontalEnabled: true),
            .ignored
        )
        // 进度条以上任意中部/标题/歌词预览区域：左滑进歌词，右滑收起，竖滑锁纵向
        XCTAssertEqual(
            PlayerUpperSwipeClassifier.classify(startX: 200, dx: -35, dy: 5, containerWidth: width, horizontalEnabled: true),
            .entering
        )
        XCTAssertEqual(
            PlayerUpperSwipeClassifier.classify(startX: 200, dx: 35, dy: -5, containerWidth: width, horizontalEnabled: true),
            .exiting
        )
        XCTAssertEqual(
            PlayerUpperSwipeClassifier.classify(startX: 200, dx: 5, dy: 45, containerWidth: width, horizontalEnabled: true),
            .vertical
        )
        // 横屏禁用横向滑动
        XCTAssertEqual(
            PlayerUpperSwipeClassifier.classify(startX: 200, dx: -40, dy: 2, containerWidth: width, horizontalEnabled: false),
            .undecided
        )
        XCTAssertEqual(
            PlayerUpperSwipeClassifier.classify(startX: 200, dx: 2, dy: 40, containerWidth: width, horizontalEnabled: false),
            .vertical
        )
    }
}

private extension Array {
    subscript(safe index: Int) -> Element? {
        indices.contains(index) ? self[index] : nil
    }
}
