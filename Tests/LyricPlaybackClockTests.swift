import XCTest
@testable import Echo

final class LyricPlaybackClockTests: XCTestCase {
    func testRatePauseSeekAndRendererAnchors() {
        let clock = LyricPlaybackClock()
        clock.anchor(9, rate: 1.5, now: 10)
        XCTAssertEqual(clock.time(now: 10.2), 9.3, accuracy: 0.0001)
        clock.anchor(9.3, rate: 0, now: 10.2)
        XCTAssertEqual(clock.time(now: 100), 9.3)
        clock.anchor(75, rate: 0, now: 101)
        clock.anchorRenderer(2, playing: true, now: 101.1)
        XCTAssertEqual(clock.time(now: 101.6), 2.5, accuracy: 0.0001)
        XCTAssertEqual(clock.time(now: 150), 4)
        clock.anchorRenderer(3, playing: false, now: 151)
        XCTAssertEqual(clock.time(now: 160), 3)
    }

    func testMissingRendererPositionDoesNotRestartInterpolation() {
        let clock = LyricPlaybackClock()
        clock.anchorRenderer(8, playing: true, now: 10)
        XCTAssertNil(clock.rendererPosition(nil, stateChanged: false, now: 11))
        XCTAssertNil(clock.rendererPosition(.nan, stateChanged: false, now: 12))
        XCTAssertEqual(clock.rendererPosition(nil, stateChanged: true, now: 13), 10)
        XCTAssertEqual(clock.rendererPosition(4, stateChanged: false, now: 14), 4)
    }

    func testResetAndReleaseRemoveObserversExactlyOnce() {
        var removed = 0
        var clock: LyricPlaybackClock? = LyricPlaybackClock()
        let old = clock?.generation
        clock?.onReset { removed += 1 }
        clock?.onReset { removed += 1 }
        clock?.reset()
        XCTAssertNotEqual(old, clock?.generation)
        XCTAssertEqual(removed, 2)
        clock?.onReset { removed += 1 }
        clock = nil
        XCTAssertEqual(removed, 3)
    }
}
