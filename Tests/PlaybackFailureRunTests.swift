import XCTest
@testable import Echo

final class PlaybackFailureRunTests: XCTestCase {
    private var run = PlaybackFailureRun()
    private let queue = (0..<6).map {
        Song(platform: .netease, platformId: String($0), title: "Track", artist: "A",
             album: nil, coverURL: nil, duration: 120, raw: [:])
    }

    private func fail(_ index: Int, mode: PlayMode = .sequence, enabled: Bool = true,
                      playing: Bool = true, fm: Bool = false, casting: Bool = false,
                      excluded: Set<String> = []) -> PlaybackFailureRun.Decision {
        run.exhaustedSource(in: queue, current: index, mode: mode, excluding: excluded,
                            enabled: enabled, wantsPlayback: playing, privateFM: fm, casting: casting)
    }

    func testStopOnFifthFailureAndResetAfterSuccessOrManualSelection() {
        for i in 0..<4 { XCTAssertEqual(fail(i), .skip(to: i + 1)) }
        XCTAssertEqual(fail(4), .limitReached)
        run.reset()
        XCTAssertEqual(fail(5), .skip(to: 0))
        XCTAssertEqual(fail(0), .skip(to: 1))
    }

    func testExcludedModesDoNotAdvanceOrCount() {
        XCTAssertEqual(fail(0, mode: .repeatOne), .stop)
        XCTAssertEqual(fail(1, enabled: false), .stop)
        XCTAssertEqual(fail(2, playing: false), .stop)
        XCTAssertEqual(fail(3, fm: true), .stop)
        XCTAssertEqual(fail(4, casting: true), .stop)
        XCTAssertEqual(fail(5), .skip(to: 0))
    }

    func testShortQueueNeverRepeatsFailuresOrDislikes() {
        let excluded = Set(queue.dropLast().dropFirst().map(\.id))
        XCTAssertEqual(fail(0, excluded: excluded), .skip(to: 5))
        XCTAssertEqual(fail(5, mode: .shuffle, excluded: excluded), .stop)
        run.reset()
        XCTAssertEqual(fail(0, excluded: Set(queue.dropFirst().map(\.id))), .stop)
    }
}
