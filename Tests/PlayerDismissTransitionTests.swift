import CoreGraphics
import XCTest
@testable import Echo

final class PlayerDismissTransitionTests: XCTestCase {
    func testSettledPresentationIsIdentity() {
        let settled = PlayerPresentation.settled
        XCTAssertEqual(settled.progress, 1, accuracy: 1e-6)
        XCTAssertEqual(settled.backgroundOpacity, 1, accuracy: 1e-6)
        XCTAssertEqual(settled.chromeOpacity, 1, accuracy: 1e-6)
        XCTAssertEqual(settled.chromeOffsetY, 0, accuracy: 1e-6)
        XCTAssertEqual(settled.coverOpacity, 1, accuracy: 1e-6)
        XCTAssertEqual(settled.surfaceScale, 1, accuracy: 1e-6)
        XCTAssertEqual(settled.surfaceOffsetY, 0, accuracy: 1e-6)
        XCTAssertEqual(settled.surfaceCornerRadius, 0, accuracy: 1e-6)
        XCTAssertFalse(settled.isTransitioning)
        XCTAssertFalse(settled.isInteractiveDismiss)
    }

    func testInteractiveShrinkDownwardProgressionAndHeroCoverOwnership() {
        let start = PlayerPresentation(progress: 1.0, reduceMotion: false, useHeroCover: true,
                                       isTransitioning: false, isInteractiveDismiss: true)
        let mid = PlayerPresentation(progress: 0.72, reduceMotion: false, useHeroCover: true,
                                     isTransitioning: false, isInteractiveDismiss: true)
        let deep = PlayerPresentation(progress: 0.35, reduceMotion: false, useHeroCover: true,
                                      isTransitioning: false, isInteractiveDismiss: true)
        let end = PlayerPresentation(progress: 0.0, reduceMotion: false, useHeroCover: true,
                                     isTransitioning: true, isInteractiveDismiss: false)

        // 手势期间不阻断 DragGesture，且由 HeroCoverOverlay 接管封面绘制。
        XCTAssertFalse(mid.isTransitioning)
        XCTAssertTrue(mid.isInteractiveDismiss)
        XCTAssertEqual(start.coverOpacity, 0, accuracy: 1e-6)
        XCTAssertEqual(mid.coverOpacity, 0, accuracy: 1e-6)

        // 随着 progress 递减，整体单调缩小、下移、圆角增大。
        XCTAssertGreaterThan(start.surfaceScale, mid.surfaceScale)
        XCTAssertGreaterThan(mid.surfaceScale, deep.surfaceScale)
        XCTAssertGreaterThan(deep.surfaceScale, end.surfaceScale)
        XCTAssertLessThan(start.surfaceOffsetY, mid.surfaceOffsetY)
        XCTAssertLessThan(mid.surfaceOffsetY, deep.surfaceOffsetY)
        XCTAssertLessThan(deep.surfaceOffsetY, end.surfaceOffsetY)
        XCTAssertEqual(start.surfaceCornerRadius, 0, accuracy: 1e-6)
        XCTAssertGreaterThan(mid.surfaceCornerRadius, 0)
        XCTAssertGreaterThanOrEqual(end.surfaceCornerRadius, mid.surfaceCornerRadius)

        // 缺少 Hero 锚点时回退展示页内封面随卡片一起缩小淡出。
        let noHero = PlayerPresentation(progress: 0.72, reduceMotion: false, useHeroCover: false,
                                        isTransitioning: false, isInteractiveDismiss: true)
        XCTAssertGreaterThan(noHero.coverOpacity, 0.9)
        XCTAssertLessThan(noHero.surfaceScale, 1.0)
        XCTAssertGreaterThan(noHero.surfaceOffsetY, 0)
    }

    func testReduceMotionUsesPureFadeWithoutScaleOrOffset() {
        let p = PlayerPresentation(progress: 0.6, reduceMotion: true, useHeroCover: false,
                                   isTransitioning: false, isInteractiveDismiss: true)
        XCTAssertEqual(p.backgroundOpacity, 0.6, accuracy: 1e-6)
        XCTAssertEqual(p.chromeOpacity, 0.6, accuracy: 1e-6)
        XCTAssertEqual(p.coverOpacity, 0.6, accuracy: 1e-6)
        XCTAssertEqual(p.surfaceScale, 1, accuracy: 1e-6)
        XCTAssertEqual(p.surfaceOffsetY, 0, accuracy: 1e-6)
        XCTAssertEqual(p.surfaceCornerRadius, 0, accuracy: 1e-6)
        XCTAssertEqual(p.chromeOffsetY, 0, accuracy: 1e-6)

        // 展开首帧测量封面锚点时抑制表面缩放与位移，确保采集到真实静止坐标。
        let measure = PlayerPresentation(progress: 0.0, reduceMotion: false, useHeroCover: true,
                                         isTransitioning: true, isInteractiveDismiss: false,
                                         suppressSurfaceTransform: true)
        XCTAssertEqual(measure.backgroundOpacity, 0, accuracy: 1e-6)
        XCTAssertEqual(measure.coverOpacity, 0, accuracy: 1e-6)
        XCTAssertEqual(measure.surfaceScale, 1, accuracy: 1e-6)
        XCTAssertEqual(measure.surfaceOffsetY, 0, accuracy: 1e-6)
        XCTAssertEqual(measure.surfaceCornerRadius, 0, accuracy: 1e-6)
    }

    func testRightSwipeCommitJudgmentAndInteractiveMapping() {
        let width: CGFloat = 400 // denominator = max(220, 240) = 240
        // 保留松手判定阈值：位移进度 >= 0.32（76.8pt）或速度 > 450 pt/s。
        XCTAssertFalse(FullPlayerView.shouldCommitRightSwipe(dx: 76, velocity: 0, width: width))
        XCTAssertTrue(FullPlayerView.shouldCommitRightSwipe(dx: 77, velocity: 0, width: width))
        XCTAssertTrue(FullPlayerView.shouldCommitRightSwipe(dx: 10, velocity: 451, width: width))
        XCTAssertFalse(FullPlayerView.shouldCommitRightSwipe(dx: 10, velocity: 450, width: width))
        XCTAssertFalse(FullPlayerView.shouldCommitRightSwipe(dx: -50, velocity: 0, width: width))
        XCTAssertFalse(FullPlayerView.shouldCommitRightSwipe(dx: .nan, velocity: 1000, width: width))

        // 左往右滑位移平滑映射到向下缩小进度，负值/非有限值为 0，满屏滑动仍保留跟手附着感。
        XCTAssertEqual(FullPlayerView.interactiveDismissFraction(dx: 0, width: width), 0, accuracy: 1e-6)
        XCTAssertEqual(FullPlayerView.interactiveDismissFraction(dx: -30, width: width), 0, accuracy: 1e-6)
        XCTAssertEqual(FullPlayerView.interactiveDismissFraction(dx: .nan, width: width), 0, accuracy: 1e-6)
        let f1 = FullPlayerView.interactiveDismissFraction(dx: 40, width: width)
        let fThreshold = FullPlayerView.interactiveDismissFraction(dx: 77, width: width)
        let fFull = FullPlayerView.interactiveDismissFraction(dx: 240, width: width)
        XCTAssertGreaterThan(f1, 0)
        XCTAssertGreaterThan(fThreshold, f1)
        XCTAssertGreaterThan(fThreshold, 0.2)
        XCTAssertGreaterThan(fFull, fThreshold)
        XCTAssertLessThan(fFull, 0.7)
    }

    func testHeroCoverShrinksDownwardIntoMiniPlayer() {
        let mini = HeroCoverFrame(
            rect: CGRect(x: 24, y: 740, width: 44, height: 44),
            cornerRadius: 10, shadowOpacity: 0, shadowRadius: 0, shadowY: 0
        )
        let large = HeroCoverFrame(
            rect: CGRect(x: 36, y: 140, width: 320, height: 320),
            cornerRadius: 26, shadowOpacity: 0.38, shadowRadius: 28, shadowY: 14
        )
        let mid = mini.lerp(to: large, progress: 0.72)
        XCTAssertGreaterThan(mid.rect.midY, large.rect.midY)
        XCTAssertLessThan(mid.rect.midY, mini.rect.midY)
        XCTAssertLessThan(mid.rect.width, large.rect.width)
        XCTAssertGreaterThan(mid.rect.width, mini.rect.width)
        XCTAssertLessThan(mid.cornerRadius, large.cornerRadius)
        XCTAssertGreaterThan(mid.cornerRadius, mini.cornerRadius)
    }
}
