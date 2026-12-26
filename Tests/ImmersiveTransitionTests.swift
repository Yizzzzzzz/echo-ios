import CoreGraphics
import XCTest
@testable import Echo

final class ImmersiveTransitionTests: XCTestCase {
    private let layout = LandscapePlayerLayout(size: CGSize(width: 730, height: 369), controlSize: .medium)

    private func presentation(_ p: Double, reduced: Bool = false) -> ImmersiveTransition.Presentation {
        ImmersiveTransition.Presentation(layout: layout, progress: p, reduceMotion: reduced)
    }

    func testSingleCoverAtBothEndpointsAndMidpoint() {
        let start = layout.cover
        let end = layout.focusedCover
        XCTAssertEqual(presentation(0).frame, start)
        XCTAssertEqual(presentation(1).frame.rect.midX, end.rect.midX, accuracy: 0.0001)
        XCTAssertEqual(presentation(1).frame.rect.width, end.rect.width, accuracy: 0.0001)
        XCTAssertEqual(presentation(1).frame.rect.midY, end.rect.midY, accuracy: 0.0001)
        let mid = presentation(0.5).frame
        XCTAssertEqual(mid.rect.midX, (start.rect.midX + end.rect.midX) / 2, accuracy: 0.0001)
        XCTAssertEqual(mid.rect.midY, (start.rect.midY + end.rect.midY) / 2, accuracy: 0.0001)
        XCTAssertEqual(mid.rect.width, (start.rect.width + end.rect.width) / 2, accuracy: 0.0001)
        XCTAssertEqual(mid.cornerRadius, (start.cornerRadius + end.cornerRadius) / 2, accuracy: 0.0001)
        XCTAssertEqual(mid.shadowOpacity, (start.shadowOpacity + end.shadowOpacity) / 2, accuracy: 0.0001)
        XCTAssertEqual(mid.shadowRadius, (start.shadowRadius + end.shadowRadius) / 2, accuracy: 0.0001)
        XCTAssertEqual(mid.shadowY, (start.shadowY + end.shadowY) / 2, accuracy: 0.0001)
        XCTAssertEqual(presentation(0).controlsOpacity, 1)
        XCTAssertEqual(presentation(1).controlsOpacity, 0)
        XCTAssertEqual(presentation(1).hintOpacity, 1)
        XCTAssertEqual(presentation(.nan).frame, start)
    }

    func testReverseUsesSamePathAndReducedMotionFadesInPlace() {
        for p in [0.0, 0.25, 0.5, 0.75, 1.0] {
            let reverse = layout.focusedCover.lerp(to: layout.cover, progress: 1 - p)
            XCTAssertEqual(presentation(p).frame.rect.midX, reverse.rect.midX, accuracy: 0.0001)
            XCTAssertEqual(presentation(p).frame.rect.width, reverse.rect.width, accuracy: 0.0001)
            XCTAssertEqual(presentation(p).opacity, 1)
            let reduced = presentation(p, reduced: true)
            XCTAssertEqual(reduced.frame, p < 0.5 ? layout.cover : layout.focusedCover)
            XCTAssertEqual(reduced.opacity, abs(1 - 2 * p))
        }
    }

    func testExitTargetsAndTapLock() throws {
        var state = ImmersiveTransition()
        XCTAssertFalse(state.shouldExit(on: .blank))
        let enter = try XCTUnwrap(state.begin(true))
        XCTAssertNil(state.begin(true))
        XCTAssertNil(state.begin(false))
        XCTAssertFalse(state.shouldExit(on: .artwork))
        state.finish(enter)
        XCTAssertTrue(state.shouldExit(on: .artwork))
        XCTAssertTrue(state.shouldExit(on: .blank))
        XCTAssertFalse(state.shouldExit(on: .lyrics))
        let exit = try XCTUnwrap(state.begin(false))
        XCTAssertFalse(state.shouldExit(on: .blank))
        XCTAssertNil(state.begin(true))
        state.finish(exit)
        XCTAssertEqual(state.progress, 0)
        XCTAssertFalse(state.running)
    }

    func testInterruptionSettlesTargetAndInvalidatesOldCompletion() throws {
        var state = ImmersiveTransition()
        let enter = try XCTUnwrap(state.begin(true))
        state.interrupt()
        XCTAssertTrue(state.immersive)
        XCTAssertFalse(state.running)
        let exit = try XCTUnwrap(state.begin(false))
        state.finish(enter)
        XCTAssertTrue(state.running)
        state.interrupt()
        XCTAssertFalse(state.immersive)
        XCTAssertFalse(state.running)
        state.setPortrait(true)
        state.finish(exit)
        XCTAssertTrue(state.immersive)
        XCTAssertEqual(state.progress, 1)
        state.setPortrait(false)
        XCTAssertEqual(state.progress, 0)
    }
}
