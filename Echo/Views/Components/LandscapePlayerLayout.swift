import SwiftUI

/// 全部坐标相对安全区左上角。普通横屏左右严格 50/50，沉浸横屏保持 44/56。
struct LandscapePlayerLayout {
    let leftWidth: CGFloat
    let immersiveLeftWidth: CGFloat
    let leftHeight: CGFloat
    let viewportHeight: CGFloat
    let lyrics: CGRect
    let immersiveLyrics: CGRect
    let navigation: CGRect
    let identity: CGRect
    let progress: CGRect
    let controls: CGRect
    let toolbar: CGRect
    let cover: HeroCoverFrame
    let focusedCover: HeroCoverFrame
    let sideBySide: Bool

    var expandButton: CGRect {
        CGRect(x: cover.rect.minX + 4, y: cover.rect.minY + 4, width: 44, height: 44)
    }

    init(size: CGSize, controlSize: PlayerControlSize) {
        let column = (size.width * 0.5).rounded(.down)
        let immersiveColumn = (size.width * 0.44).rounded(.down)
        leftWidth = column
        immersiveLeftWidth = immersiveColumn
        // 最矮一档为三行 44pt、进度 48pt、封面 52pt 和六段 3pt 间距。
        let h = max(250, size.height)
        leftHeight = h
        viewportHeight = size.height
        let gap: CGFloat = h < 340 ? 3 : (h < 480 ? 6 : 12)
        let inset = min(24, max(2, (column - 220) / 2), column * 0.05)
        let width = column - inset * 2
        let tight = h < 400 || width < 260
        let controlHeight: CGFloat = tight ? 44 : min(width - 176, controlSize.playButtonDiameter)
        let toolbarHeight: CGFloat = tight ? 44 : max(44, controlSize.toolbarButtonSize + 2)
        navigation = CGRect(x: inset, y: gap, width: width, height: 44)
        toolbar = CGRect(x: inset, y: h - gap - toolbarHeight, width: width, height: toolbarHeight)
        controls = CGRect(x: inset, y: toolbar.minY - gap - controlHeight, width: width, height: controlHeight)
        progress = CGRect(x: inset, y: controls.minY - gap - 48, width: width, height: 48)
        let rowTop = navigation.maxY + gap
        let rowHeight = max(52, progress.minY - gap - rowTop)
        let horizontal = rowHeight < 206
        sideBySide = horizontal
        let side = horizontal ? min(rowHeight, width * 0.48) : min(rowHeight - 60 - gap, width * 0.82)
        let x = horizontal ? inset : (column - side) / 2
        let y = rowTop + (rowHeight - side - (horizontal ? 0 : 60 + gap)) / 2
        cover = HeroCoverFrame(
            rect: CGRect(x: x, y: y, width: side, height: side),
            cornerRadius: min(22, side * 0.12), shadowOpacity: 0.28, shadowRadius: 12, shadowY: 6
        )
        identity = horizontal
            ? CGRect(x: inset + side + 10, y: rowTop, width: width - side - 10, height: rowHeight)
            : CGRect(x: inset, y: y + side + gap, width: width, height: 60)

        let focusInset = min(16, max(4, immersiveColumn * 0.04))
        let focusWidth = max(1, immersiveColumn - focusInset * 2)
        let focusSide = min(focusWidth, max(1, size.height - 56))
        focusedCover = HeroCoverFrame(
            rect: CGRect(x: (immersiveColumn - focusSide) / 2, y: (size.height - focusSide) / 2,
                         width: focusSide, height: focusSide),
            cornerRadius: 28, shadowOpacity: 0.38, shadowRadius: 28, shadowY: 14
        )
        let margin: CGFloat = size.width < 700 ? 12 : 20
        lyrics = CGRect(
            x: column + margin, y: gap,
            width: max(0, size.width - column - margin * 2),
            height: max(0, size.height - gap * 2)
        )
        immersiveLyrics = CGRect(
            x: immersiveColumn + margin, y: gap,
            width: max(0, size.width - immersiveColumn - margin * 2),
            height: max(0, size.height - gap * 2)
        )
    }

    func leftColumnWidth(immersive: Bool) -> CGFloat {
        immersive ? immersiveLeftWidth : leftWidth
    }

    func lyricsRect(immersive: Bool) -> CGRect {
        immersive ? immersiveLyrics : lyrics
    }

    func columnHeight(immersive: Bool) -> CGFloat {
        immersive ? viewportHeight : leftHeight
    }

    // The background's local origin is the top left of the right column.
    func lyricsColumnTarget(at point: CGPoint, immersive: Bool = false) -> ImmersiveTransition.TapTarget {
        let activeLeft = leftColumnWidth(immersive: immersive)
        let activeLyrics = lyricsRect(immersive: immersive)
        return activeLyrics.contains(CGPoint(x: point.x + activeLeft, y: point.y)) ? .lyrics : .blank
    }

    func canDismiss(from start: CGPoint, translation: CGSize) -> Bool {
        (navigation.contains(start) || (cover.rect.contains(start) && !expandButton.contains(start)))
            && translation.height > 90 && translation.height > abs(translation.width) * 1.2
    }
}

struct PlayerLyricsVisibility {
    let landscape: Bool
    let portraitShowing: Bool
    let portraitInteractive: Bool
    let overlaySettled: Bool

    var active: Bool { overlaySettled && (landscape || portraitShowing) }
    var interactive: Bool { landscape ? overlaySettled : portraitInteractive }
}

/// 独立于迷你播放器的 Hero。中断时立即采用目标端点，使旧动画的 completion 失效。
struct ImmersiveTransition {
    enum TapTarget { case artwork, blank, lyrics }

    private(set) var immersive = false
    private(set) var running = false
    private var generation = 0

    var progress: Double { immersive ? 1 : 0 }

    func publishesAnchor(collapsing: Bool) -> Bool {
        !running && !collapsing
    }

    func shouldExit(on target: TapTarget) -> Bool {
        immersive && !running && target != .lyrics
    }

    mutating func begin(_ target: Bool) -> Int? {
        guard !running, target != immersive else { return nil }
        generation += 1
        immersive = target
        running = true
        return generation
    }

    mutating func finish(_ request: Int) {
        guard request == generation else { return }
        running = false
    }

    mutating func interrupt() {
        generation += 1
        running = false
    }

    mutating func setPortrait(_ target: Bool) {
        interrupt()
        immersive = target
    }

    static func animation(reduceMotion: Bool) -> Animation {
        reduceMotion ? .easeInOut(duration: 0.2) : .spring(duration: 0.4, bounce: 0.06)
    }

    struct Presentation {
        let frame: HeroCoverFrame
        let opacity: Double
        let controlsOpacity: Double
        let hintOpacity: Double

        init(layout: LandscapePlayerLayout, progress: Double, reduceMotion: Bool) {
            let p = min(1, max(0, progress.isFinite ? progress : 0))
            if reduceMotion {
                frame = p < 0.5 ? layout.cover : layout.focusedCover
                opacity = abs(1 - 2 * p)
            } else {
                frame = layout.cover.lerp(to: layout.focusedCover, progress: p)
                opacity = 1
            }
            controlsOpacity = max(0, 1 - 2 * p)
            hintOpacity = max(0, 2 * p - 1)
        }
    }
}

extension View {
    func landscapeFrame(_ rect: CGRect) -> some View {
        frame(width: rect.width, height: rect.height)
            .position(x: rect.midX, y: rect.midY)
    }
}
