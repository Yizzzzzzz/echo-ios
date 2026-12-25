import XCTest
@testable import Echo

final class PlaybackMoodTests: XCTestCase {
    private let id = "netease:test"
    private var lines: [LyricLine] {
        let text = ["风与海", "静静的月", "爱与笑", "跳起来", "孤独的雨", "伤心", "爱与笑！", "跳起来", "再见"]
        let times: [Double] = [0, 6, 14, 20, 32, 36, 67, 72, 78]
        return text.indices.map { LyricLine(id: $0, time: times[$0], text: text[$0], words: []) }
    }

    func testTimedLyricsProduceSegmentsAndBothRepeats() throws {
        let data = try XCTUnwrap(PlaybackMood.analyze(songID: id, seconds: 100, lyrics: lines, cached: nil))
        XCTAssertEqual(data.segments.first, MoodSegment(start: 0, end: 0.125, mood: "calm"))
        XCTAssertTrue(data.segments.contains { $0.mood == "melancholy" })
        XCTAssertEqual(data.chorusRanges.map(\.start), [0.14, 0.67])
        XCTAssertEqual(data.chorusRanges.map(\.end), [0.29, 0.78])
        XCTAssertTrue(data.chorusRanges.allSatisfy { (0...1).contains($0.intensity) })
        XCTAssertTrue(data.matches(songID: id, seconds: 106))
        XCTAssertFalse(data.matches(songID: id, seconds: 107))
        XCTAssertFalse(data.matches(songID: "other", seconds: 100))
    }

    func testProgressTracksPublishedAnalysisAndClearsWithoutRereadingStore() throws {
        let song = UUID().uuidString
        let cache = MoodProgressBarRenderCache()
        func render(_ data: MoodChorusData?, enabled: Bool = true) -> (track: SwellTrack?, ink: ProgressInk?) {
            cache.resolveModel(songId: song, data: data, duration: 100, harmonize: .white,
                               isDragging: false, enabled: enabled)
        }

        XCTAssertNil(render(nil).track)
        let first = try XCTUnwrap(PlaybackMood.analyze(songID: song, seconds: 100, lyrics: lines, cached: nil))
        let model = render(first)
        XCTAssertEqual(model.track?.swell.markers.starts, [14_000, 67_000])
        XCTAssertNotNil(model.ink)

        // 换歌词源，行数相同但副歌位置变化。复用同一渲染缓存，不能沿用旧轮廓。
        let shifted = lines.map { LyricLine(id: $0.id, time: $0.time + 2, text: $0.text, words: []) }
        let next = try XCTUnwrap(PlaybackMood.analyze(songID: song, seconds: 100, lyrics: shifted, cached: first))
        XCTAssertEqual(render(next).track?.swell.markers.starts, [16_000, 69_000])
        XCTAssertEqual(try XCTUnwrap(render(next).ink).main.start, 0.16, accuracy: 0.0001)
        XCTAssertNil(render(next, enabled: false).track)
        XCTAssertNotNil(render(next).ink)

        defer { MoodChorusStore.remove(for: song) }
        MoodChorusStore.save(first)
        XCTAssertNil(render(nil).track)
        XCTAssertNil(render(nil).ink)
        XCTAssertEqual(render(PlaybackMood.cached(songID: song, seconds: 100)).track?.swell.markers.starts,
                       [14_000, 67_000])
    }

    func testProgressRejectsWrongSongPreviewAndUnsafeDuration() throws {
        let data = try XCTUnwrap(PlaybackMood.analyze(songID: id, seconds: 100, lyrics: lines, cached: nil))
        let cache = MoodProgressBarRenderCache()
        func track(_ song: String?, _ seconds: Double) -> SwellTrack? {
            cache.resolveModel(songId: song, data: data, duration: seconds, harmonize: .white,
                               isDragging: false, enabled: true).track
        }

        XCTAssertNotNil(track(id, 100))
        XCTAssertNil(track("other", 100))
        XCTAssertNil(track(nil, 100))
        XCTAssertNil(track(id, 30))
        XCTAssertEqual(track(id, 101)?.swell.markers.starts.first, 14_140)
        let legacy = MoodChorusData(songId: id, segments: data.segments,
                                    chorusRanges: data.chorusRanges, updatedAt: Date())
        for seconds in [0, 30, 601, Double.nan, .infinity, .greatestFiniteMagnitude, 8e15] {
            XCTAssertNil(cache.resolveModel(songId: id, data: legacy, duration: seconds, harmonize: .white,
                                            isDragging: false, enabled: true).track)
        }
    }

    func testStoredLayersAreIndependentAndLegacyJSONStillDecodes() throws {
        let json = #"{"songId":"netease:test","segments":[],"chorusRanges":[{"start":0.2,"end":0.4,"intensity":1}],"updatedAt":0}"#
        let old = try JSONDecoder().decode(MoodChorusData.self, from: Data(json.utf8))
        let result = try XCTUnwrap(PlaybackMood.analyze(songID: id, seconds: 100, lyrics: lines, cached: old))
        XCTAssertFalse(result.segments.isEmpty)
        XCTAssertEqual(result.chorusRanges, old.chorusRanges)
        XCTAssertEqual(PlaybackMood.analyze(songID: id, seconds: 100, lyrics: [], cached: old), old)
        let supplied = MoodChorusData(songId: id, segments: result.segments, chorusRanges: [], updatedAt: Date())
        let merged = try XCTUnwrap(PlaybackMood.analyze(songID: id, seconds: 100, lyrics: lines, cached: supplied))
        XCTAssertEqual(merged.segments, supplied.segments)
        XCTAssertEqual(merged.chorusRanges.count, 2)
    }

    func testLegacySingleLabelUpgradeAndUntimedLyrics() throws {
        let old = MoodChorusData(songId: id, segments: [MoodSegment(start: 0, end: 1, mood: "warm")],
                                 chorusRanges: [], updatedAt: Date())
        let upgraded = try XCTUnwrap(PlaybackMood.analyze(songID: id, seconds: 100, lyrics: lines, cached: old))
        XCTAssertGreaterThan(upgraded.segments.count, 1)
        let flat = lines.map { LyricLine(id: $0.id, time: 0, text: $0.text, words: []) }
        let data = try XCTUnwrap(PlaybackMood.analyze(songID: id, seconds: 100, lyrics: flat, cached: nil))
        XCTAssertTrue(data.chorusRanges.isEmpty)
        XCTAssertEqual(data.segments.count, 1)
        XCTAssertNil(PlaybackMood.analyze(songID: id, seconds: 0, lyrics: lines, cached: old))
        XCTAssertNil(PlaybackMood.analyze(songID: id, seconds: .nan, lyrics: lines, cached: nil))
    }

    func testCacheValidatesDurationAndEachLayer() throws {
        let key = UUID().uuidString
        let range = ChorusRange(start: 0.5, end: 0.8, intensity: 0.9)
        let invalid = MoodSegment(start: 0.7, end: 0.4, mood: "warm")
        let data = MoodChorusData(songId: key, segments: [invalid], chorusRanges: [range],
                                  updatedAt: Date(), duration: 100)
        defer { MoodChorusStore.remove(for: key) }
        MoodChorusStore.save(data)
        XCTAssertNil(PlaybackMood.cached(songID: key, seconds: 125))
        let cached = try XCTUnwrap(PlaybackMood.cached(songID: key, seconds: 101))
        XCTAssertEqual(cached.chorusRanges, [range])
        XCTAssertTrue(cached.segments.isEmpty)
    }

    func testSourceChangeRecomputesInferredLayersOnly() throws {
        let original = try XCTUnwrap(PlaybackMood.analyze(songID: id, seconds: 100, lyrics: lines, cached: nil))
        let changed = lines.map { LyricLine(id: $0.id, time: $0.time, text: String($0.id), words: []) }
        XCTAssertNil(PlaybackMood.analyze(songID: id, seconds: 100, lyrics: changed, cached: original))
        var supplied = original
        supplied.estimatedChorus = false
        let result = try XCTUnwrap(PlaybackMood.analyze(songID: id, seconds: 100, lyrics: changed, cached: supplied))
        XCTAssertEqual(result.chorusRanges, original.chorusRanges)
        XCTAssertTrue(result.segments.isEmpty)
    }
}
