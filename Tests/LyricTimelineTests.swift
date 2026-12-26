import XCTest
@testable import Echo

final class LyricTimelineTests: XCTestCase {
    func testBoundariesOffsetDuplicatesAndJumps() {
        let lines = [0.0, 1, 1, 1.08, 72].enumerated().map {
            LyricLine(id: $0.offset, time: $0.element, text: "a", words: [])
        }
        XCTAssertEqual(LyricTimeline.boundaries(lines, offset: 0), [1, 1.08, 72])
        XCTAssertNil(LyricLine.activeIndex(in: lines, at: 0.19, offset: 0.2))
        for (time, expected) in [(0.2, 0), (1.199, 0), (1.2, 2), (180, 4), (1.29, 3), (2, 3)] {
            XCTAssertEqual(LyricLine.activeIndex(in: lines, at: time, offset: 0.2), expected)
        }
        XCTAssertEqual(lines[0].seekTime(offset: -2), 0)
        XCTAssertEqual(LyricTimeline.boundary(0.1, offset: 0.2), 0.3)
        let invalid = LyricLine(id: 0, time: 1e20, text: "bad", words: [])
        XCTAssertTrue(LyricTimeline.boundaries([invalid], offset: 0).isEmpty)
    }

    func testRepeatedCueStartsAndEndGap() {
        let cues = [3.0, 2].enumerated().map {
            LyricLine(id: $0.offset, time: 1, text: "a", words: [], endTime: $0.element, isSubtitle: true)
        }
        XCTAssertEqual(LyricTimeline.boundaries(cues, offset: -0.1), [0.9, 1.9, 2.9])
        XCTAssertEqual(LyricTimeline.index(in: cues, at: 1.5, offset: 0), 1)
        XCTAssertEqual(LyricTimeline.index(in: cues, at: 2, offset: 0), 0)
        XCTAssertNil(LyricTimeline.index(in: cues, at: 3, offset: 0))
    }

    func testManualHoldRecoveryFastLinesAndHapticGuard() {
        XCTAssertFalse(LyricScrollPolicy.shouldFollow(index: 4, scrolling: true, hold: 3))
        XCTAssertFalse(LyricScrollPolicy.shouldFollow(index: 3, scrolling: false, hold: 3))
        XCTAssertTrue(LyricScrollPolicy.shouldFollow(index: 4, scrolling: false, hold: 3))
        XCTAssertFalse(LyricScrollPolicy.shouldFollow(index: nil, scrolling: false, hold: -1))
        XCTAssertTrue(LyricScrollPolicy.shouldFollow(index: 0, scrolling: false, hold: -1))
        XCTAssertTrue(LyricScrollPolicy.shouldVibrate(after: nil, now: 1))
        XCTAssertFalse(LyricScrollPolicy.shouldVibrate(after: 1, now: 1.05))
        var policy = LyricScrollPolicy()
        let ordinary = policy.transition(from: 1, to: 2, now: 5)
        XCTAssertEqual(ordinary.duration, 0.2)
        XCTAssertTrue(ordinary.haptic)
        XCTAssertFalse(policy.transition(from: 2, to: 2, now: 5.01).haptic)
        let fast = policy.transition(from: 2, to: 3, now: 5.05)
        XCTAssertLessThan(fast.duration, ordinary.duration)
        XCTAssertFalse(fast.haptic)
        XCTAssertEqual(policy.transition(from: 3, to: 30, now: 6).duration, 0)
    }
}
