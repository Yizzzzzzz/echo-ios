import Foundation
import SwiftUI
import UIKit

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
    var cachedImage: UIImage? = nil
    let from: HeroCoverFrame
    let to: HeroCoverFrame
    let progress: Double
    var opacity: Double = 1

    var body: some View {
        GeometryReader { proxy in
            let origin = proxy.frame(in: .global).origin
            let frame = from.lerp(to: to, progress: progress)
            let alpha = min(1, max(0, opacity.isFinite ? opacity : 0))
            let resolvedImage = cachedImage ?? url.flatMap { CoverImageCache.shared.memoryImage(for: $0) }
            Group {
                if let resolvedImage {
                    Image(uiImage: resolvedImage)
                        .resizable()
                        .scaledToFill()
                        .frame(width: frame.rect.width, height: frame.rect.height)
                        .clipShape(RoundedRectangle(cornerRadius: frame.cornerRadius, style: .continuous))
                } else {
                    SongArtworkView(url: url, cornerRadius: frame.cornerRadius)
                        .frame(width: frame.rect.width, height: frame.rect.height)
                }
            }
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

enum PlayerOverlayPhase: Equatable, Sendable {
    case collapsed
    case expanding
    case expanded
    case draggingCollapse
    case collapsing
    case restoring

    var isPresented: Bool { self != .collapsed }
    var effectsSettled: Bool { self == .expanded }
    var isTransitioning: Bool { self == .expanding || self == .collapsing || self == .restoring }
    var isInteractiveDismiss: Bool { self == .draggingCollapse }
    var heroActive: Bool { self != .collapsed && self != .expanded }
    var isCollapsingOrDragging: Bool {
        self == .draggingCollapse || self == .collapsing || self == .restoring
    }
}

/// 高频播放器过渡进度驱动器：仅由轻量 GPU 变换修饰符、HeroCoverOverlay 和迷你条封面透明度观察，
/// 避免右滑跟手或展开/收起逐帧触发 MainTabView / FullPlayerView 全树重绘。
@MainActor
final class PlayerTransitionDriver: ObservableObject {
    static let settledFallback = PlayerTransitionDriver(initialPhase: .expanded, initialProgress: 1)

    @Published var progress: Double
    @Published var phase: PlayerOverlayPhase
    @Published var useHeroCover: Bool = false
    @Published var heroFrom: HeroCoverFrame?
    @Published var heroTo: HeroCoverFrame?
    @Published var heroCoverImage: UIImage?

    init(initialPhase: PlayerOverlayPhase = .collapsed, initialProgress: Double = 0) {
        self.phase = initialPhase
        self.progress = initialProgress
    }

    func presentation(at p: Double, reduceMotion: Bool) -> PlayerPresentation {
        guard phase.heroActive else { return .settled }
        return PlayerPresentation(
            progress: p,
            reduceMotion: reduceMotion,
            useHeroCover: useHeroCover,
            isTransitioning: phase.isTransitioning,
            isInteractiveDismiss: phase.isInteractiveDismiss,
            suppressSurfaceTransform: phase == .expanding
        )
    }
}

/// 低频播放器覆盖层协调器：仅在阶段切换时通知 MainTabView / FullPlayerView，
/// 拖动手势每帧仅写 `driver.progress`，彻底隔绝全应用重绘。
@MainActor
final class PlayerOverlayCoordinator: ObservableObject {
    @Published private(set) var phase: PlayerOverlayPhase = .collapsed
    let driver = PlayerTransitionDriver()

    private var token = 0
    private(set) var miniAnchor: HeroCoverFrame?
    private(set) var playerAnchors: [HeroAnchorID: HeroCoverFrame] = [:]
    private(set) var collapseAnchor: HeroAnchorID? = .large

    var isPresented: Bool { phase.isPresented }
    var effectsSettled: Bool { phase.effectsSettled }
    var isTransitioning: Bool { phase.isTransitioning }
    var isInteractiveDismiss: Bool { phase.isInteractiveDismiss }

    private func setPhase(_ next: PlayerOverlayPhase) {
        if driver.phase != next { driver.phase = next }
        if phase != next { phase = next }
    }

    private func clearHero() {
        driver.heroFrom = nil
        driver.heroTo = nil
        driver.useHeroCover = false
        driver.heroCoverImage = nil
    }

    func updateMiniAnchor(_ frame: HeroCoverFrame?) {
        miniAnchor = frame
    }

    func updateCollapseAnchor(_ anchor: HeroAnchorID?) {
        collapseAnchor = anchor
    }

    func handlePlayerAnchors(_ anchors: [HeroAnchorID: HeroCoverFrame], reduceMotion: Bool) {
        if phase == .expanded || phase == .expanding {
            playerAnchors = anchors
        }
        if phase == .expanding, driver.heroTo == nil, driver.useHeroCover, let large = anchors[.large] {
            startExpansion(destination: large, reduceMotion: reduceMotion)
        }
    }

    func expand(coverURL: URL?, hasSong: Bool, reduceMotion: Bool) {
        guard phase == .collapsed, hasSong else { return }
        token += 1
        let request = token
        driver.heroFrom = miniAnchor
        collapseAnchor = .large
        driver.useHeroCover = !reduceMotion && driver.heroFrom != nil
        driver.heroTo = nil
        driver.heroCoverImage = coverURL.flatMap { CoverImageCache.shared.memoryImage(for: $0) }
        driver.progress = 0
        setPhase(.expanding)

        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(50))
            guard let self, self.token == request else { return }
            self.startExpansion(destination: nil, reduceMotion: reduceMotion)
        }
    }

    func startExpansion(destination: HeroCoverFrame?, reduceMotion: Bool) {
        guard phase == .expanding, driver.progress == 0 else { return }
        driver.heroTo = destination
        driver.useHeroCover = driver.useHeroCover && destination != nil
        animatePlayer(expanding: true, reduceMotion: reduceMotion)
    }

    func collapse(coverURL: URL?, reduceMotion: Bool) {
        guard phase == .expanded else { return }
        token += 1
        driver.heroFrom = miniAnchor
        driver.heroTo = collapseAnchor.flatMap { playerAnchors[$0] }
        driver.useHeroCover = !reduceMotion && driver.heroFrom != nil && driver.heroTo != nil
        driver.heroCoverImage = coverURL.flatMap { CoverImageCache.shared.memoryImage(for: $0) }
        setPhase(.collapsing)
        animatePlayer(expanding: false, reduceMotion: reduceMotion)
    }

    func updateInteractiveCollapse(_ dismissProgress: Double, coverURL: URL?, hasSong: Bool, reduceMotion: Bool) {
        let clamped = dismissProgress.isFinite ? min(1, max(0, dismissProgress)) : 0
        if phase == .expanded {
            guard hasSong else { return }
            token += 1
            driver.heroFrom = miniAnchor
            driver.heroTo = collapseAnchor.flatMap { playerAnchors[$0] }
            driver.useHeroCover = !reduceMotion && driver.heroFrom != nil && driver.heroTo != nil
            driver.heroCoverImage = coverURL.flatMap { CoverImageCache.shared.memoryImage(for: $0) }
            setPhase(.draggingCollapse)
        }
        guard phase == .draggingCollapse else { return }
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) {
            driver.progress = 1 - clamped
        }
    }

    func finishInteractiveCollapse(commit: Bool, coverURL: URL?, reduceMotion: Bool) {
        if phase == .expanded {
            if commit { collapse(coverURL: coverURL, reduceMotion: reduceMotion) }
            return
        }
        guard phase == .draggingCollapse else { return }
        token += 1
        let request = token
        let target: Double = commit ? 0 : 1
        if abs(driver.progress - target) < 0.0005 {
            driver.progress = target
            setPhase(commit ? .collapsed : .expanded)
            clearHero()
            if commit { playerAnchors = [:] }
            return
        }
        setPhase(commit ? .collapsing : .restoring)
        let animation = commit
            ? PlayerTransitionCurves.collapse(reduceMotion: reduceMotion)
            : PlayerTransitionCurves.restore(reduceMotion: reduceMotion)
        withAnimation(animation, completionCriteria: .logicallyComplete) {
            driver.progress = target
        } completion: { [weak self] in
            guard let self, self.token == request else { return }
            self.setPhase(commit ? .collapsed : .expanded)
            self.clearHero()
            if commit { self.playerAnchors = [:] }
        }
    }

    func resetToCollapsed() {
        token += 1
        driver.progress = 0
        miniAnchor = nil
        playerAnchors = [:]
        collapseAnchor = .large
        clearHero()
        setPhase(.collapsed)
    }

    private func animatePlayer(expanding: Bool, reduceMotion: Bool) {
        let request = token
        let animation = expanding
            ? PlayerTransitionCurves.expand(reduceMotion: reduceMotion)
            : PlayerTransitionCurves.collapse(reduceMotion: reduceMotion)
        withAnimation(animation, completionCriteria: .logicallyComplete) {
            driver.progress = expanding ? 1 : 0
        } completion: { [weak self] in
            guard let self, self.token == request else { return }
            self.setPhase(expanding ? .expanded : .collapsed)
            self.clearHero()
            if !expanding { self.playerAnchors = [:] }
        }
    }
}

@MainActor
struct PlayerSurfaceTransformModifier: ViewModifier {
    @ObservedObject var driver: PlayerTransitionDriver
    let fallback: PlayerPresentation
    let useDriver: Bool
    let reduceMotion: Bool

    func body(content: Content) -> some View {
        if useDriver {
            AnimatableProgressReader(progress: driver.progress) { p in
                let pres = driver.presentation(at: p, reduceMotion: reduceMotion)
                content
                    .clipShape(RoundedRectangle(cornerRadius: pres.surfaceCornerRadius, style: .continuous))
                    .scaleEffect(pres.surfaceScale, anchor: .bottom)
                    .offset(y: pres.surfaceOffsetY)
            }
        } else {
            content
                .clipShape(RoundedRectangle(cornerRadius: fallback.surfaceCornerRadius, style: .continuous))
                .scaleEffect(fallback.surfaceScale, anchor: .bottom)
                .offset(y: fallback.surfaceOffsetY)
        }
    }
}

@MainActor
struct PlayerBackgroundOpacityModifier: ViewModifier {
    @ObservedObject var driver: PlayerTransitionDriver
    let fallback: PlayerPresentation
    let useDriver: Bool
    let reduceMotion: Bool

    func body(content: Content) -> some View {
        if useDriver {
            AnimatableProgressReader(progress: driver.progress) { p in
                let pres = driver.presentation(at: p, reduceMotion: reduceMotion)
                content.opacity(pres.backgroundOpacity)
            }
        } else {
            content.opacity(fallback.backgroundOpacity)
        }
    }
}

@MainActor
struct PlayerChromeTransitionModifier: ViewModifier {
    @ObservedObject var driver: PlayerTransitionDriver
    let fallback: PlayerPresentation
    let useDriver: Bool
    let reduceMotion: Bool
    let applyOffset: Bool

    func body(content: Content) -> some View {
        if useDriver {
            AnimatableProgressReader(progress: driver.progress) { p in
                let pres = driver.presentation(at: p, reduceMotion: reduceMotion)
                content
                    .opacity(pres.chromeOpacity)
                    .offset(y: applyOffset ? pres.chromeOffsetY : 0)
            }
        } else {
            content
                .opacity(fallback.chromeOpacity)
                .offset(y: applyOffset ? fallback.chromeOffsetY : 0)
        }
    }
}

@MainActor
struct PlayerCoverOpacityModifier: ViewModifier {
    @ObservedObject var driver: PlayerTransitionDriver
    let fallback: PlayerPresentation
    let useDriver: Bool
    let reduceMotion: Bool

    func body(content: Content) -> some View {
        if useDriver {
            AnimatableProgressReader(progress: driver.progress) { p in
                let pres = driver.presentation(at: p, reduceMotion: reduceMotion)
                content.opacity(pres.coverOpacity)
            }
        } else {
            content.opacity(fallback.coverOpacity)
        }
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
