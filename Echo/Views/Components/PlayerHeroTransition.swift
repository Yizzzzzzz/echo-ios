import Foundation
import SwiftUI

enum HeroAnchorID: Hashable {
    case mini, large, lyricsSmall
}

struct HeroCoverFrame: Equatable {
    let rect: CGRect
    let cornerRadius: CGFloat
    let shadowOpacity: Double
    let shadowRadius: CGFloat
    let shadowY: CGFloat

    func lerp(to end: Self, progress: Double) -> Self {
        let p = min(1, max(0, progress))
        func mix(_ a: CGFloat, _ b: CGFloat) -> CGFloat {
            a + (b - a) * CGFloat(p)
        }
        return Self(
            rect: CGRect(
                x: mix(rect.minX, end.rect.minX), y: mix(rect.minY, end.rect.minY),
                width: mix(rect.width, end.rect.width), height: mix(rect.height, end.rect.height)
            ),
            cornerRadius: mix(cornerRadius, end.cornerRadius),
            shadowOpacity: shadowOpacity + (end.shadowOpacity - shadowOpacity) * p,
            shadowRadius: mix(shadowRadius, end.shadowRadius),
            shadowY: mix(shadowY, end.shadowY)
        )
    }
}

struct HeroAnchorKey: PreferenceKey {
    static let defaultValue: [HeroAnchorID: HeroCoverFrame] = [:]

    static func reduce(value: inout [HeroAnchorID: HeroCoverFrame], nextValue: () -> [HeroAnchorID: HeroCoverFrame]) {
        value.merge(nextValue(), uniquingKeysWith: { _, latest in latest })
    }
}

extension View {
    func heroAnchor(
        _ id: HeroAnchorID, cornerRadius: CGFloat, shadowOpacity: Double = 0,
        shadowRadius: CGFloat = 0, shadowY: CGFloat = 0, active: Bool = true
    ) -> some View {
        background {
            if active {
                GeometryReader { proxy in
                    let rect = proxy.frame(in: .global)
                    if !rect.isEmpty && !rect.isInfinite {
                        Color.clear.preference(key: HeroAnchorKey.self, value: [
                            id: HeroCoverFrame(
                                rect: rect, cornerRadius: cornerRadius, shadowOpacity: shadowOpacity,
                                shadowRadius: shadowRadius, shadowY: shadowY
                            )
                        ])
                    }
                }
            }
        }
    }
}

struct HeroCoverOverlay: View {
    let url: URL?
    let from: HeroCoverFrame
    let to: HeroCoverFrame
    let progress: Double
    var opacity: Double = 1

    var body: some View {
        GeometryReader { proxy in
            let origin = proxy.frame(in: .global).origin
            let frame = from.lerp(to: to, progress: progress)
            let alpha = min(1, max(0, opacity.isFinite ? opacity : 0))
            SongArtworkView(url: url, cornerRadius: frame.cornerRadius)
                .frame(width: frame.rect.width, height: frame.rect.height)
                .shadow(
                    color: .black.opacity(frame.shadowOpacity * alpha),
                    radius: frame.shadowRadius,
                    y: frame.shadowY
                )
                .opacity(alpha)
                .position(x: frame.rect.midX - origin.x, y: frame.rect.midY - origin.y)
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .transition(.identity)
        .transaction { $0.animation = nil }
    }
}

enum PlayerTransitionCurves {
    static func expand(reduceMotion: Bool) -> Animation {
        reduceMotion
            ? .easeInOut(duration: 0.22)
            : .spring(response: 0.48, dampingFraction: 0.90)
    }

    static func collapse(reduceMotion: Bool) -> Animation {
        reduceMotion
            ? .easeInOut(duration: 0.22)
            : .spring(response: 0.46, dampingFraction: 0.92)
    }

    static func restore(reduceMotion: Bool) -> Animation {
        reduceMotion
            ? .easeInOut(duration: 0.20)
            : .spring(response: 0.38, dampingFraction: 0.92)
    }

    static func lyrics(reduceMotion: Bool) -> Animation {
        reduceMotion
            ? .easeInOut(duration: 0.20)
            : .spring(response: 0.44, dampingFraction: 0.90)
    }
}

// 只对进度做插值，分段透明度需要在每一帧重新计算。
struct AnimatableProgressReader<Content: View>: View, Animatable {
    var progress: Double
    @ViewBuilder let content: (Double) -> Content

    var animatableData: Double {
        get { progress }
        set { progress = newValue }
    }

    var body: some View {
        content(min(1, max(0, progress)))
    }
}

struct PlayerPresentation: Equatable {
    let progress: Double
    let backgroundOpacity: Double
    let chromeOpacity: Double
    let chromeOffsetY: CGFloat
    let coverOpacity: Double
    let surfaceScale: CGFloat
    let surfaceOffsetY: CGFloat
    let surfaceCornerRadius: CGFloat
    /// 非交互式展开/收起/回弹动画进行中，用于阻断并发点击与手势。
    let isTransitioning: Bool
    /// 手势跟手退出进行中（允许当前 DragGesture 持续回调，但封面与表面已进入收起映射）。
    let isInteractiveDismiss: Bool

    static let settled = PlayerPresentation(
        progress: 1,
        reduceMotion: false,
        useHeroCover: false,
        isTransitioning: false,
        isInteractiveDismiss: false
    )

    init(
        progress: Double,
        reduceMotion: Bool,
        useHeroCover: Bool? = nil,
        isTransitioning: Bool = true,
        isInteractiveDismiss: Bool = false,
        suppressSurfaceTransform: Bool = false
    ) {
        let p = min(1, max(0, progress.isFinite ? progress : 0))
        let dismiss = 1 - p
        let heroCover = useHeroCover ?? (!reduceMotion && (isTransitioning || isInteractiveDismiss))
        let disableTransform = reduceMotion || suppressSurfaceTransform
        self.progress = p
        self.isTransitioning = isTransitioning
        self.isInteractiveDismiss = isInteractiveDismiss
        // 背景与控件同步连续淡出，避免控件提前消失而深色背景仍高不透明导致中段暗遮罩闪现。
        backgroundOpacity = reduceMotion ? p : pow(p, 1.5)
        chromeOpacity = reduceMotion ? p : max(0, (p - 0.25) / 0.75)
        chromeOffsetY = reduceMotion ? 0 : 16 * CGFloat(1 - chromeOpacity)
        coverOpacity = heroCover ? 0 : (reduceMotion ? p : backgroundOpacity)
        // 向下连续缩小收进迷你播放器：比例、下移与圆角在 0...1 全程平滑插值，无硬拐点。
        surfaceScale = disableTransform ? 1 : 1 - 0.24 * CGFloat(dismiss)
        surfaceOffsetY = disableTransform ? 0 : 92 * CGFloat(dismiss)
        surfaceCornerRadius = disableTransform ? 0 : 40 * CGFloat(1 - pow(p, 1.8))
    }

    /// 将左往右滑手势的原始进度 (0...1) 映射为向下缩小收进的跟手进度。
    /// 保留松手前的可见附着感，松手提交后再平滑收完剩余行程。
    static func interactiveDismissFraction(for rawProgress: Double) -> Double {
        guard rawProgress.isFinite, rawProgress > 0 else { return 0 }
        let clamped = min(1, max(0, rawProgress))
        return 0.68 * (1 - pow(1 - clamped, 1.35))
    }
}

struct LyricsTransitionPresentation: Equatable {
    let progress: Double
    /// 是否启用封面焦点 Hero 浮层（封面缩小上升至歌词页顶栏，无横向页面滑动）。
    let useHeroCover: Bool
    /// 封面页原始大封面透明度（Hero 启用时为 0，由 HeroCoverOverlay 接管）。
    let coverOpacity: Double
    /// 封面页控件（顶栏、歌名、歌词预览、进度条、播控、底栏）透明度。
    let coverChromeOpacity: Double
    /// Hero 浮层封面透明度：前段保持视觉焦点清晰，后段平滑融入无常驻小封面的新版歌词页顶栏。
    let heroCoverOpacity: Double
    /// 歌词页顶栏与底栏透明度。
    let lyricsChromeOpacity: Double
    /// 歌词主体内容透明度。
    let lyricsContentOpacity: Double
    /// 歌词主体垂直上升位移（无横向滑动）。
    let lyricsContentOffsetY: CGFloat
    /// 无 Hero 锚点且未开启减弱动效时的原地封面缩小/上移回退参数。
    let fallbackCoverScale: CGFloat
    let fallbackCoverOffsetY: CGFloat

    init(
        progress: Double,
        isTransitioning: Bool,
        reduceMotion: Bool,
        hasHeroAnchors: Bool
    ) {
        let p = min(1, max(0, progress.isFinite ? progress : 0))
        self.progress = p

        if reduceMotion {
            self.useHeroCover = false
            self.coverOpacity = 1 - p
            self.coverChromeOpacity = 1 - p
            self.heroCoverOpacity = 0
            self.lyricsChromeOpacity = p
            self.lyricsContentOpacity = p
            self.lyricsContentOffsetY = 0
            self.fallbackCoverScale = 1
            self.fallbackCoverOffsetY = 0
            return
        }

        let hero = isTransitioning && hasHeroAnchors
        let useFallbackMotion = isTransitioning && !hasHeroAnchors
        self.useHeroCover = hero
        let fadeT = min(1, max(0, (p - 0.42) / 0.54))
        let smoothFade = fadeT * fadeT * (3 - 2 * fadeT)
        self.heroCoverOpacity = hero ? (1 - smoothFade) : 0
        self.coverOpacity = hero ? 0 : (1 - p)
        self.coverChromeOpacity = max(0, 1 - p / 0.58)
        self.lyricsChromeOpacity = max(0, (p - 0.35) / 0.65)
        self.lyricsContentOpacity = max(0, (p - 0.24) / 0.76)
        self.lyricsContentOffsetY = 24 * CGFloat(1 - p)
        self.fallbackCoverScale = useFallbackMotion ? (1 - 0.22 * CGFloat(p)) : 1
        self.fallbackCoverOffsetY = useFallbackMotion ? (-42 * CGFloat(p)) : 0
    }

    /// 歌词顶栏锚点尚未完成首帧测量时的确定性回退目标，保证封面焦点缩小上升不失效。
    static func fallbackLyricsTarget(from large: HeroCoverFrame, isCompact: Bool) -> HeroCoverFrame {
        let side: CGFloat = isCompact ? 42 : 48
        let horizontalPad: CGFloat = isCompact ? 20 : 24
        let targetX = min(large.rect.minX, horizontalPad)
        let targetY = max(64, large.rect.minY - (isCompact ? 48 : 64))
        return HeroCoverFrame(
            rect: CGRect(x: targetX, y: targetY, width: side, height: side),
            cornerRadius: 10,
            shadowOpacity: 0.28,
            shadowRadius: 8,
            shadowY: 4
        )
    }
}

// 只供用户点播使用。播放队列同步更新后，沿用 MiniPlayer 的展开状态机。
struct PlaySelection {
    let expand: @MainActor () -> Void

    @MainActor
    func callAsFunction(_ player: AudioPlayerManager, song: Song, in songs: [Song]? = nil) {
        player.play(song: song, in: songs)
        expand()
    }
}

private enum PlaySelectionKey: EnvironmentKey {
    static let defaultValue = PlaySelection(expand: {})
}

extension EnvironmentValues {
    var playSelection: PlaySelection {
        get { self[PlaySelectionKey.self] }
        set { self[PlaySelectionKey.self] = newValue }
    }
}

extension View {
    func dismissOnSelection(_ dismiss: @escaping @MainActor () -> Void) -> some View {
        transformEnvironment(\.playSelection) { selection in
            let expand = selection.expand
            selection = PlaySelection {
                dismiss()
                expand()
            }
        }
    }
}
