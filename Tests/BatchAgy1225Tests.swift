import SwiftUI
import XCTest
@testable import Echo

final class BatchAgy1225Tests: XCTestCase {
    private let durationMs: Int64 = 200_000
    private let baseActive = MoodRGBA.white.withAlpha(0.92)
    private let baseInactive = MoodRGBA.white.withAlpha(0.24)
    private let baseThumb = MoodRGBA(r: 0, g: 1, b: 1, a: 1)
    private let accent = MoodRGBA(r: 0, g: 0, b: 1, a: 1)
    private let darkContent = MoodRGBA.white
    private let trackWidth: Double = 1000
    private let shoulderWidth: Double = 18

    private func makeSong(_ id: String) -> Song {
        Song(
            platform: .netease,
            platformId: id,
            title: "Song \(id)",
            artist: "Artist",
            album: nil,
            coverURL: nil,
            duration: 200,
            raw: [:]
        )
    }

    private func makeMarkers(_ starts: Int64...) -> ChorusMarkers {
        ChorusMarkers(songKey: "song", audioMs: durationMs, starts: starts)
    }

    private func makeSwell(_ starts: Int64..., mood: MusicMood? = nil) -> ChorusSwell {
        ChorusSwell(
            markers: ChorusMarkers(songKey: "song", audioMs: durationMs, starts: starts),
            durationMs: durationMs,
            mood: mood
        )
    }

    private func assertMonotonic(_ stops: [ProgressInkStop], file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertGreaterThanOrEqual(stops.count, 2, file: file, line: line)
        var prev = 0.0
        for stop in stops {
            XCTAssertGreaterThanOrEqual(stop.location, prev, file: file, line: line)
            XCTAssertLessThanOrEqual(stop.location, 1.0, file: file, line: line)
            prev = stop.location
        }
    }

    private func assertColorEquals(
        _ expected: MoodRGBA,
        _ actual: MoodRGBA,
        tolerance: Double = 0.005,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        XCTAssertEqual(expected.r, actual.r, accuracy: tolerance, "red", file: file, line: line)
        XCTAssertEqual(expected.g, actual.g, accuracy: tolerance, "green", file: file, line: line)
        XCTAssertEqual(expected.b, actual.b, accuracy: tolerance, "blue", file: file, line: line)
        XCTAssertEqual(expected.a, actual.a, accuracy: tolerance, "alpha", file: file, line: line)
    }

    private func colorDistance(_ a: MoodRGBA, _ b: MoodRGBA) -> Double {
        abs(a.r - b.r) + abs(a.g - b.g) + abs(a.b - b.b) + abs(a.a - b.a)
    }

    // MARK: - Item 1: TopBar Source Chip Clearance

    func testTopBarSourceChipClearanceAndSmallScreenMaxWidth() {
        XCTAssertEqual(FullPlayerView.topBarChipSideClearance, 100)
        // iPhone SE (375pt - 40pt horizontal padding = 335pt) -> 135pt max width, clear of 90pt trailing buttons.
        XCTAssertEqual(FullPlayerView.topBarSourceChipMaxWidth(barWidth: 335), 135)
        XCTAssertEqual(FullPlayerView.topBarSourceChipMaxWidth(barWidth: 345), 145)
        XCTAssertEqual(FullPlayerView.topBarSourceChipMaxWidth(barWidth: 150), 0)
    }

    // MARK: - Item 3: Theme & Seed Presets vs Cover Color

    func testThemePresetSelectionHidesCheckmarksWhenCoverColorEnabled() {
        XCTAssertFalse(
            ThemePresetSelection.isPlatformThemeSelected(
                .qqGreen,
                current: .qqGreen,
                useCustomSeedColor: false,
                coverColorEnabled: true
            )
        )
        XCTAssertFalse(
            ThemePresetSelection.isSeedPresetSelected(
                "#146B41",
                seedColorHex: "#146b41",
                useCustomSeedColor: true,
                coverColorEnabled: true
            )
        )

        XCTAssertTrue(
            ThemePresetSelection.isPlatformThemeSelected(
                .qqGreen,
                current: .qqGreen,
                useCustomSeedColor: false,
                coverColorEnabled: false
            )
        )
        XCTAssertFalse(
            ThemePresetSelection.isPlatformThemeSelected(
                .qqGreen,
                current: .qqGreen,
                useCustomSeedColor: true,
                coverColorEnabled: false
            )
        )
        XCTAssertTrue(
            ThemePresetSelection.isSeedPresetSelected(
                "#146B41",
                seedColorHex: "#146b41",
                useCustomSeedColor: true,
                coverColorEnabled: false
            )
        )
        XCTAssertFalse(
            ThemePresetSelection.isSeedPresetSelected(
                "#146B41",
                seedColorHex: "#146b41",
                useCustomSeedColor: false,
                coverColorEnabled: false
            )
        )
    }

    @MainActor
    func testSelectingThemeOrSeedPresetAutomaticallyDisablesCoverColor() {
        let defaults = UserDefaults.standard
        let savedKeys = [
            "echo.selectedTheme",
            "echo.colorScheme",
            "echo.theme.useCustomSeed",
            "echo.theme.seedHex",
            CoverColorStore.enabledStorageKey
        ]
        let backup = Dictionary(uniqueKeysWithValues: savedKeys.map { ($0, defaults.object(forKey: $0)) })
        defer {
            for (key, value) in backup {
                if let value {
                    defaults.set(value, forKey: key)
                } else {
                    defaults.removeObject(forKey: key)
                }
            }
        }

        let theme = ThemeManager()
        let coverColor = CoverColorStore()
        coverColor.isEnabled = true

        ThemePresetSelection.selectPlatformTheme(.neteaseRed, theme: theme, coverColor: coverColor)
        XCTAssertFalse(coverColor.isEnabled)
        XCTAssertEqual(theme.current, .neteaseRed)
        XCTAssertFalse(theme.useCustomSeedColor)
        XCTAssertNil(theme.coverPalette)

        coverColor.isEnabled = true
        ThemePresetSelection.selectSeedColor(hex: "#C62828", theme: theme, coverColor: coverColor)
        XCTAssertFalse(coverColor.isEnabled)
        XCTAssertTrue(theme.useCustomSeedColor)
        XCTAssertEqual(theme.seedColorHex, "#C62828")
        XCTAssertNil(theme.coverPalette)
    }

    // MARK: - Item 4: Wi-Fi-Only Prefetch Default Off (.v2)

    func testPrefetchWifiOnlyV2DefaultsFalseAndIgnoresLegacyTrue() throws {
        XCTAssertEqual(CacheBehaviorSettings.prefetchWifiOnlyKey, "echo.cache.prefetchWifiOnly.v2")

        let suite = "echo.test.cache.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        // 存量设备旧 key 为 true 时，新 v2 key 必须强制默认关闭
        defaults.set(true, forKey: "echo.cache.prefetchWifiOnly")
        XCTAssertFalse(CacheBehaviorSettings.prefetchWifiOnly(in: defaults))

        CacheBehaviorSettings.setPrefetchWifiOnly(true, in: defaults)
        XCTAssertTrue(CacheBehaviorSettings.prefetchWifiOnly(in: defaults))

        CacheBehaviorSettings.setPrefetchWifiOnly(false, in: defaults)
        XCTAssertFalse(CacheBehaviorSettings.prefetchWifiOnly(in: defaults))
    }

    // MARK: - Item 5: HomeSongCard Layout & Equal-Height Padding

    func testHomeSongCardLayoutPaginationAndLastGroupEqualHeightPadding() {
        XCTAssertTrue(HomeSongCardLayout.pages(from: []).isEmpty)

        let one = HomeSongCardLayout.pages(from: [makeSong("1")])
        XCTAssertEqual(one.count, 1)
        XCTAssertEqual(one[0].songs.count, 1)
        XCTAssertEqual(one[0].placeholderCount, 0)

        let two = HomeSongCardLayout.pages(from: (1...2).map { makeSong("\($0)") })
        XCTAssertEqual(two.count, 1)
        XCTAssertEqual(two[0].songs.count, 2)
        XCTAssertEqual(two[0].placeholderCount, 0)

        let four = HomeSongCardLayout.pages(from: (1...4).map { makeSong("\($0)") })
        XCTAssertEqual(four.count, 2)
        XCTAssertEqual(four[0].songs.count, 3)
        XCTAssertEqual(four[0].placeholderCount, 0)
        XCTAssertEqual(four[1].songs.count, 1)
        XCTAssertEqual(four[1].placeholderCount, 2)

        let five = HomeSongCardLayout.pages(from: (1...5).map { makeSong("\($0)") })
        XCTAssertEqual(five.count, 2)
        XCTAssertEqual(five[0].songs.count, 3)
        XCTAssertEqual(five[0].placeholderCount, 0)
        XCTAssertEqual(five[1].songs.count, 2)
        XCTAssertEqual(five[1].placeholderCount, 1)

        let seven = HomeSongCardLayout.pages(from: (1...7).map { makeSong("\($0)") })
        XCTAssertEqual(seven.map { $0.songs.count + $0.placeholderCount }, [3, 3, 3])
    }

    // MARK: - Item 6: Navigation Bar Background Style

    func testNavigationBarStyleResolvesForLightDarkAndCustomBackground() {
        let lightDefault = EchoNavigationBarStyle.resolve(hasCustomBackground: false, colorScheme: .light)
        XCTAssertEqual(lightDefault, .lightTranslucentGlass)
        XCTAssertTrue(lightDefault.preservesTranslucency)
        XCTAssertEqual(lightDefault.toolbarVisibility, .automatic)
        XCTAssertTrue(lightDefault.usesSoftScrollEdge)

        let lightReduced = EchoNavigationBarStyle.resolve(
            hasCustomBackground: false,
            colorScheme: .light,
            reduceTransparency: true
        )
        XCTAssertEqual(lightReduced, .lightOpaqueFallback)
        XCTAssertFalse(lightReduced.preservesTranslucency)
        XCTAssertEqual(lightReduced.toolbarVisibility, .automatic)
        XCTAssertFalse(lightReduced.usesSoftScrollEdge)

        let darkDefault = EchoNavigationBarStyle.resolve(hasCustomBackground: false, colorScheme: .dark)
        XCTAssertEqual(darkDefault, .systemDefault)
        XCTAssertTrue(darkDefault.preservesTranslucency)
        XCTAssertEqual(darkDefault.toolbarVisibility, .automatic)
        XCTAssertFalse(darkDefault.usesSoftScrollEdge)

        let customLight = EchoNavigationBarStyle.resolve(hasCustomBackground: true, colorScheme: .light)
        XCTAssertEqual(customLight, .translucentMaterial)
        XCTAssertTrue(customLight.preservesTranslucency)
        XCTAssertEqual(customLight.toolbarVisibility, .automatic)
        XCTAssertTrue(customLight.usesSoftScrollEdge)

        let customDark = EchoNavigationBarStyle.resolve(hasCustomBackground: true, colorScheme: .dark)
        XCTAssertEqual(customDark, .translucentMaterial)
        XCTAssertTrue(customDark.preservesTranslucency)
        XCTAssertEqual(customDark.toolbarVisibility, .automatic)
        XCTAssertTrue(customDark.usesSoftScrollEdge)
    }

    // MARK: - Item 8: ChorusSwell, SwellTrack, MoodPalette & ProgressInk

    func testChorusSwellPrimaryAndSecondaryPeaksReturnToBaseline() {
        let swell = makeSwell(100_000, 50_000)
        XCTAssertEqual(swell.liftAt(0.5), 1.0, accuracy: 0.001)
        XCTAssertEqual(swell.liftAt(0.25), 0.5, accuracy: 0.001)
        XCTAssertEqual(swell.liftAt(0.45), 0.0, accuracy: 0.001)
        XCTAssertEqual(swell.liftAt(0.55), 0.0, accuracy: 0.001)
        XCTAssertGreaterThan(swell.liftAt(0.48), swell.liftAt(0.46))
        XCTAssertGreaterThan(swell.liftAt(0.52), swell.liftAt(0.54))
    }

    func testChorusSwellMeasuredSpanAlignsBulgeWithColoredRegion() {
        let markers = ChorusMarkers(
            songKey: "song",
            audioMs: durationMs,
            starts: [100_000],
            spans: [ChorusSpan(startMs: 100_000, endMs: 140_000, peakMs: 130_000, confidence: 0.9)]
        )
        let swell = ChorusSwell(markers: markers, durationMs: durationMs, mood: nil)
        XCTAssertEqual(swell.liftAt(0.65), 1.0, accuracy: 0.001)
        XCTAssertGreaterThan(swell.liftAt(0.52), 0.0)
        XCTAssertGreaterThan(swell.liftAt(0.68), 0.0)
        XCTAssertEqual(swell.liftAt(0.44), 0.0, accuracy: 0.001)
    }

    func testChorusSwellHasLiftBeforeEdgeBoundsAndArousalCrest() {
        let single = makeSwell(100_000)
        XCTAssertFalse(single.hasLiftBefore(0.0))
        XCTAssertFalse(single.hasLiftBefore(0.2))
        XCTAssertTrue(single.hasLiftBefore(0.5))
        XCTAssertTrue(single.hasLiftBefore(0.8))

        let edge = makeSwell(100_000, 101_000, 0, 199_999)
        XCTAssertEqual(edge.liftAt(0.0), 0.0, accuracy: 0.0001)
        XCTAssertEqual(edge.liftAt(1.0), 0.0, accuracy: 0.0001)
        for i in 0...1000 {
            let v = edge.liftAt(Double(i) / 1000.0)
            XCTAssertGreaterThanOrEqual(v, 0.0)
            XCTAssertLessThanOrEqual(v, 1.0)
        }

        let high = makeSwell(100_000, mood: .energetic)
        let low = makeSwell(100_000, mood: .calm)
        XCTAssertGreaterThan(high.liftAt(0.475), low.liftAt(0.475))
    }

    func testChorusSwellTapTargetAndRippleState() {
        let tapSwell = makeSwell(100_000, 112_000)
        XCTAssertEqual(tapSwell.tapTarget(x: 455, width: 1000, markerRadius: 10), 100_000)
        XCTAssertEqual(tapSwell.tapTarget(x: 540, width: 1000, markerRadius: 10), 112_000)
        XCTAssertEqual(tapSwell.tapTarget(x: 41, width: 100, markerRadius: 10), 100_000)
        XCTAssertNil(tapSwell.tapTarget(x: 400, width: 1000, markerRadius: 10))
        XCTAssertNil(tapSwell.tapTarget(x: 0, width: 0, markerRadius: 10))

        let energetic = makeSwell(100_000, mood: .energetic)
        XCTAssertTrue(energetic.isStillAt(0.1))
        XCTAssertFalse(energetic.isStillAt(0.5))

        let base = energetic.liftAt(0.5)
        let rippled = energetic.liftAt(0.5, progress: 0.5, phase: 0.8)
        XCTAssertGreaterThan(base, 0.0)
        XCTAssertGreaterThanOrEqual(rippled, 0.0)
        XCTAssertNotEqual(rippled, base)
    }

    func testMoodPalettePolarityAndLegacyKeyCompatibility() throws {
        XCTAssertEqual(MusicMood.fromStorageKey("warm"), .sweet)
        XCTAssertEqual(MusicMood.fromStorageKey("neutral"), .calm)
        XCTAssertEqual(MusicMood.fromStorageKey("Passionate"), .passionate)
        XCTAssertNil(MusicMood.fromStorageKey("unknown_mood"))

        let markers = makeMarkers(100_000)
        for mood in MusicMood.allCases {
            let onDark = try XCTUnwrap(
                ProgressInk.make(
                    mood: mood,
                    accent: accent,
                    content: .white,
                    baseActive: .white,
                    markers: markers,
                    durationMs: durationMs
                )
            )
            let onLight = try XCTUnwrap(
                ProgressInk.make(
                    mood: mood,
                    accent: accent,
                    content: .black,
                    baseActive: .black,
                    markers: markers,
                    durationMs: durationMs
                )
            )
            XCTAssertGreaterThan(onDark.apexColor.luminance, onLight.apexColor.luminance)
        }
    }

    func testProgressInkMissingMoodOrMarkersReturnsNil() {
        XCTAssertNil(
            ProgressInk.make(
                mood: nil,
                accent: accent,
                content: darkContent,
                baseActive: baseActive,
                moodSegments: [],
                markers: makeMarkers(100_000),
                durationMs: durationMs
            )
        )
        XCTAssertNil(
            ProgressInk.make(
                mood: .happy,
                accent: accent,
                content: darkContent,
                baseActive: baseActive,
                markers: nil,
                durationMs: durationMs
            )
        )
        XCTAssertNil(
            ProgressInk.make(
                mood: .happy,
                accent: accent,
                content: darkContent,
                baseActive: baseActive,
                markers: ChorusMarkers(songKey: "song", audioMs: durationMs, starts: []),
                durationMs: durationMs
            )
        )
        XCTAssertNil(
            ProgressInk.make(
                mood: .happy,
                accent: accent,
                content: darkContent,
                baseActive: baseActive,
                markers: makeMarkers(100_000),
                durationMs: 0
            )
        )
    }

    func testProgressInkPlayedAndUnplayedDualStopsColorChorusBulgeOnly() throws {
        let segments = [
            MoodProgressSegment(startFraction: 0.0, endFraction: 0.5, mood: .calm, weight: 0.4),
            MoodProgressSegment(startFraction: 0.5, endFraction: 1.0, mood: .sad, weight: 0.3)
        ]
        let ink = try XCTUnwrap(
            ProgressInk.make(
                mood: .energetic,
                accent: accent,
                content: darkContent,
                baseActive: baseActive,
                baseInactive: baseInactive,
                baseThumb: baseThumb,
                moodSegments: segments,
                markers: makeMarkers(100_000, 40_000),
                durationMs: durationMs
            )
        )

        let playedStops = ink.playedStops(width: trackWidth, shoulderWidth: shoulderWidth)
        let unplayedStops = ink.unplayedStops(width: trackWidth, shoulderWidth: shoulderWidth)
        assertMonotonic(playedStops)
        assertMonotonic(unplayedStops)

        XCTAssertEqual(playedStops.first?.location ?? -1, 0.0, accuracy: 0.0001)
        XCTAssertEqual(playedStops.last?.location ?? -1, 1.0, accuracy: 0.0001)
        XCTAssertEqual(unplayedStops.first?.location ?? -1, 0.0, accuracy: 0.0001)
        XCTAssertEqual(unplayedStops.last?.location ?? -1, 1.0, accuracy: 0.0001)

        // 远离高潮段：已播保持 baseActive，未播严格保持 baseInactive
        assertColorEquals(baseActive, ink.playedColorAt(fraction: 0.1, width: trackWidth, shoulderWidth: shoulderWidth))
        assertColorEquals(baseActive, ink.playedColorAt(fraction: 0.85, width: trackWidth, shoulderWidth: shoulderWidth))
        assertColorEquals(baseInactive, ink.unplayedColorAt(fraction: 0.1, width: trackWidth, shoulderWidth: shoulderWidth))
        assertColorEquals(baseInactive, ink.unplayedColorAt(fraction: 0.35, width: trackWidth, shoulderWidth: shoulderWidth))
        assertColorEquals(baseInactive, ink.unplayedColorAt(fraction: 0.85, width: trackWidth, shoulderWidth: shoulderWidth))

        // 主高潮段（已播与未播均呈现 entry -> apex -> exit 分段情绪渐变）
        let expectedEntry = MoodPalette.color(for: .calm, onDark: true, harmonizeWith: accent)
        let expectedApex = MoodPalette.color(for: .energetic, onDark: true, harmonizeWith: accent)
        let expectedExit = MoodPalette.color(for: .sad, onDark: true, harmonizeWith: accent)
        assertColorEquals(expectedEntry, ink.entryColor)
        assertColorEquals(expectedApex, ink.apexColor)
        assertColorEquals(expectedExit, ink.exitColor)

        assertColorEquals(ink.entryColor, ink.playedColorAt(fraction: 0.464, width: trackWidth, shoulderWidth: shoulderWidth))
        assertColorEquals(ink.apexColor, ink.playedColorAt(fraction: 0.5, width: trackWidth, shoulderWidth: shoulderWidth))
        assertColorEquals(ink.exitColor, ink.playedColorAt(fraction: 0.536, width: trackWidth, shoulderWidth: shoulderWidth))

        assertColorEquals(ink.entryColor, ink.unplayedColorAt(fraction: 0.464, width: trackWidth, shoulderWidth: shoulderWidth))
        assertColorEquals(ink.apexColor, ink.unplayedColorAt(fraction: 0.5, width: trackWidth, shoulderWidth: shoulderWidth))
        assertColorEquals(ink.exitColor, ink.unplayedColorAt(fraction: 0.536, width: trackWidth, shoulderWidth: shoulderWidth))

        // 次高潮采用 0.55 echo 着色
        let expectedPlayedEcho = MoodRGBA.lerp(baseActive, ink.apexColor, t: ProgressInk.echoStrength)
        let expectedUnplayedEcho = MoodRGBA.lerp(baseInactive, ink.apexColor, t: ProgressInk.echoStrength)
        assertColorEquals(expectedPlayedEcho, ink.playedColorAt(fraction: 0.2, width: trackWidth, shoulderWidth: shoulderWidth))
        assertColorEquals(expectedUnplayedEcho, ink.unplayedColorAt(fraction: 0.2, width: trackWidth, shoulderWidth: shoulderWidth))

        // 肩部平滑过渡回底色
        let shoulderColor = ink.unplayedColorAt(fraction: 0.441, width: trackWidth, shoulderWidth: shoulderWidth)
        XCTAssertGreaterThan(colorDistance(shoulderColor, baseInactive), 0.01)
        XCTAssertLessThan(colorDistance(shoulderColor, baseInactive), colorDistance(ink.entryColor, baseInactive))
        assertColorEquals(baseInactive, ink.unplayedColorAt(fraction: 0.42, width: trackWidth, shoulderWidth: shoulderWidth))

        // 滑块在高潮处变为主情绪色，远离高潮恢复底色
        assertColorEquals(baseThumb, ink.thumbColorAt(fraction: 0.05, width: trackWidth, shoulderWidth: shoulderWidth))
        assertColorEquals(ink.apexColor, ink.thumbColorAt(fraction: 0.5, width: trackWidth, shoulderWidth: shoulderWidth))
        assertColorEquals(
            MoodRGBA.lerp(baseThumb, ink.apexColor, t: 0.5),
            ink.thumbColorAt(fraction: 0.441, width: trackWidth, shoulderWidth: shoulderWidth),
            tolerance: 0.02
        )
    }

    func testProgressInkSharesPriorityMeasuredSpansAndInvalidSanitization() throws {
        let shares = [
            MoodProgressShare(mood: .passionate, weight: 0.5),
            MoodProgressShare(mood: .romantic, weight: 0.3),
            MoodProgressShare(mood: .calm, weight: 0.2)
        ]
        let measured = ChorusMarkers(
            songKey: "song",
            audioMs: durationMs,
            starts: [100_000, 20_000],
            spans: [
                ChorusSpan(startMs: 100_000, endMs: 140_000, peakMs: 130_000, confidence: 0.9),
                ChorusSpan(startMs: 20_000, endMs: 36_000, peakMs: 28_000, confidence: 0.6)
            ]
        )
        let ink = try XCTUnwrap(
            ProgressInk.make(
                mood: nil,
                accent: accent,
                content: darkContent,
                baseActive: baseActive,
                moodShares: shares,
                markers: measured,
                durationMs: durationMs
            )
        )
        XCTAssertEqual(ink.main.start, 0.5, accuracy: 0.0001)
        XCTAssertEqual(ink.main.end, 0.7, accuracy: 0.0001)
        XCTAssertEqual(ink.main.center, 0.65, accuracy: 0.0001)
        XCTAssertEqual(ink.others.count, 1)
        assertColorEquals(MoodPalette.color(for: .passionate, onDark: true, harmonizeWith: accent), ink.apexColor)
        assertColorEquals(MoodPalette.color(for: .romantic, onDark: true, harmonizeWith: accent), ink.entryColor)
        assertColorEquals(MoodPalette.color(for: .calm, onDark: true, harmonizeWith: accent), ink.exitColor)

        // 非法分段不影响有效分段推导
        let mixedSegments = [
            MoodProgressSegment(startFraction: 0.8, endFraction: 0.2, mood: .passionate, weight: 1.0),
            MoodProgressSegment(startFraction: 0.0, endFraction: 1.0, mood: .calm, weight: 0.3)
        ]
        let sanitized = try XCTUnwrap(
            ProgressInk.make(
                mood: nil,
                accent: accent,
                content: darkContent,
                baseActive: baseActive,
                moodSegments: mixedSegments,
                markers: makeMarkers(100_000),
                durationMs: durationMs
            )
        )
        assertColorEquals(MoodPalette.color(for: .calm, onDark: true, harmonizeWith: accent), sanitized.apexColor)
    }

    func testLegacyAdapterRenderCacheSwitchAndContourPath() throws {
        let legacy = MoodChorusData(
            songId: "netease:42",
            segments: [
                MoodSegment(start: 0.0, end: 0.4, mood: "calm"),
                MoodSegment(start: 0.4, end: 1.0, mood: "energetic")
            ],
            chorusRanges: [
                ChorusRange(start: 0.15, end: 0.25, intensity: 0.6),
                ChorusRange(start: 0.50, end: 0.70, intensity: 0.95)
            ],
            updatedAt: Date()
        )
        let adapted = MoodProgressData.fromLegacy(legacy, durationMs: durationMs)
        let markers = try XCTUnwrap(adapted.chorusMarkers)
        // 更高 intensity (0.95) 的副歌段自动成为主高潮首项
        XCTAssertEqual(markers.spans.first?.startMs, 100_000)
        XCTAssertEqual(markers.spans.first?.endMs, 140_000)
        XCTAssertEqual(markers.spans.count, 2)

        let cache = MoodProgressBarRenderCache()
        // 情绪波浪进度开关关闭时返回 nil，退化为普通细条
        let disabled = cache.resolveModel(
            songId: legacy.songId,
            data: legacy,
            duration: 200,
            harmonize: accent,
            isDragging: false,
            enabled: false
        )
        XCTAssertNil(disabled.track)
        XCTAssertNil(disabled.ink)

        // 开关开启时构造 SwellTrack 与 ProgressInk
        let enabled = cache.resolveModel(
            songId: legacy.songId,
            data: legacy,
            duration: 200,
            harmonize: accent,
            isDragging: false,
            enabled: true
        )
        let track = try XCTUnwrap(enabled.track)
        let ink = try XCTUnwrap(enabled.ink)
        XCTAssertEqual(ink.main.start, 0.5, accuracy: 0.001)
        XCTAssertEqual(ink.main.end, 0.7, accuracy: 0.001)

        // 轮廓路径高度覆盖基础半高 + 副歌鼓起增量 (FlatSwellHalfHeight = 3.2)
        let path = cache.contourPath(
            track: track,
            width: 300,
            y: 12,
            half: 2,
            lift: SwellTrack.flatSwellHalfHeight,
            progress: 0.5,
            phase: 0,
            rippleActive: false
        )
        XCTAssertFalse(path.isEmpty)
        let bounds = path.boundingRect
        XCTAssertEqual(bounds.minX, 0, accuracy: 0.5)
        XCTAssertEqual(bounds.maxX, 300, accuracy: 0.5)
        XCTAssertGreaterThan(bounds.height, 9.5)
    }

    func testChorusMarkersMatches() {
        let valid = ChorusMarkers(
            songKey: "netease:99",
            audioMs: 200_000,
            starts: [100_000, 30_000],
            spans: [
                ChorusSpan(startMs: 100_000, endMs: 130_000, peakMs: 118_000, confidence: 0.9),
                ChorusSpan(startMs: 30_000, endMs: 50_000, peakMs: 40_000, confidence: 0.6)
            ]
        )
        XCTAssertTrue(valid.matches(key: "netease:99", durationMs: 200_000))
        XCTAssertTrue(valid.matches(key: "netease:99", durationMs: 204_000))
        XCTAssertFalse(valid.matches(key: "netease:other", durationMs: 200_000))
        XCTAssertFalse(valid.matches(key: "netease:99", durationMs: 40_000))
        XCTAssertFalse(valid.matches(key: "netease:99", durationMs: 160_000))
    }
}
