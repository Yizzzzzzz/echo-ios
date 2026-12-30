import QuartzCore
import SwiftUI
import UIKit

struct PlayModePopupTracker: Equatable, Sendable {
    private(set) var isPresented: Bool = false
    private(set) var generation: UInt64 = 0

    mutating func tapButton() -> (shouldCycle: Bool, generation: UInt64) {
        let shouldCycle = isPresented
        isPresented = true
        generation &+= 1
        return (shouldCycle, generation)
    }

    mutating func tapItem() -> UInt64 {
        isPresented = true
        generation &+= 1
        return generation
    }

    @discardableResult
    mutating func autoClose(for expectedGeneration: UInt64) -> Bool {
        guard isPresented, generation == expectedGeneration else { return false }
        isPresented = false
        generation &+= 1
        return true
    }

    mutating func close() {
        isPresented = false
        generation &+= 1
    }
}

private struct PlayModeButtonFrameKey: PreferenceKey {
    static let defaultValue: CGRect? = nil

    static func reduce(value: inout CGRect?, nextValue: () -> CGRect?) {
        if let next = nextValue() {
            value = next
        }
    }
}

/// 播放页进度条以上容器的滑动方向分类器（20pt 边缘排除、方向锁、横屏禁横向）。
enum PlayerUpperSwipeClassifier {
    static let minimumDistance: CGFloat = 20
    static let edgeExclusionWidth: CGFloat = 20

    enum Direction: Equatable, Sendable {
        case undecided
        case entering
        case exiting
        case vertical
        case ignored
    }

    static func classify(
        startX: CGFloat,
        dx: CGFloat,
        dy: CGFloat,
        containerWidth: CGFloat,
        horizontalEnabled: Bool
    ) -> Direction {
        guard startX.isFinite, dx.isFinite, dy.isFinite, containerWidth.isFinite, containerWidth > 0 else {
            return .ignored
        }
        if startX < edgeExclusionWidth || startX > containerWidth - edgeExclusionWidth {
            return .ignored
        }
        guard hypot(dx, dy) >= minimumDistance else { return .undecided }
        if horizontalEnabled && abs(dx) > abs(dy) * 1.4 {
            return dx < 0 ? .entering : .exiting
        }
        if abs(dy) > abs(dx) * 1.4 {
            return .vertical
        }
        return .undecided
    }
}

enum CoverBottomBarAction: Equatable, Identifiable, Sendable {
    case sleepTimer
    case dlnaCast
    case listenTogether
    case addToPlaylist

    var id: Self { self }

    static func order(forLyrics: Bool) -> [CoverBottomBarAction] {
        forLyrics
            ? [.sleepTimer, .dlnaCast]
            : [.sleepTimer, .dlnaCast, .listenTogether, .addToPlaylist]
    }
}

@MainActor
struct FullPlayerView: View {
    var presentation: PlayerPresentation = .settled
    var overlayPhase: PlayerOverlayPhase = .expanded
    var transitionDriver: PlayerTransitionDriver? = nil
    var onCollapseAnchorChange: (HeroAnchorID?) -> Void = { _ in }
    var onInteractiveDismissChanged: ((Double) -> Void)? = nil
    var onInteractiveDismissEnded: ((Bool) -> Void)? = nil
    var onDismiss: (() -> Void)? = nil

    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var player: AudioPlayerManager
    @EnvironmentObject private var library: LibraryStore
    @EnvironmentObject private var theme: ThemeManager

    @AppStorage(EchoPlayerStorageKeys.controlSize) private var controlSizeRaw = PlayerControlSize.medium.rawValue
    @AppStorage(EchoPlayerStorageKeys.toolbarPosition) private var toolbarPositionRaw = PlayerToolbarPosition.bottom.rawValue
    @AppStorage(EchoPlayerStorageKeys.keepScreenOn) private var keepScreenOn = false
    @AppStorage(EchoPlayerStorageKeys.coverLyricFontSize) private var coverLyricFontSize: Double = 16
    @AppStorage(EchoPlayerStorageKeys.lyricDisplayMode) private var lyricDisplayModeRaw = LyricDisplayMode.bilingual.rawValue
    @AppStorage(QualitySettings.playQualityKey) private var playQualityRaw = AudioQuality.high.rawValue

    enum LyricsPhase: Equatable {
        case cover, enteringLyrics, lyrics, returningToCover, draggingReturn, draggingEnter

        // 旋转时未提交的拖动回起始页，已提交的切页完成到目标页。
        var settledPage: Self {
            switch self {
            case .lyrics, .enteringLyrics, .draggingReturn: return .lyrics
            case .cover, .returningToCover, .draggingEnter: return .cover
            }
        }
    }

    private struct HorizontalDragTracker {
        var lastSample: DragGesture.Value?
        var velocityX: CGFloat = 0

        mutating func record(_ value: DragGesture.Value) {
            if let last = lastSample {
                let dt = value.time.timeIntervalSince(last.time)
                if dt > 0, dt <= 0.1 {
                    velocityX = (value.location.x - last.location.x) / CGFloat(dt)
                } else if dt > 0.1 {
                    // 停顿超过 100ms 清除过期速度，松手只按位移判定。
                    velocityX = 0
                }
            }
            lastSample = value
        }

        func freshVelocity(at endTime: Date) -> CGFloat {
            let isFresh = lastSample.map { endTime.timeIntervalSince($0.time) <= 0.1 } ?? false
            return isFresh ? velocityX : 0
        }

        mutating func reset() {
            lastSample = nil
            velocityX = 0
        }
    }

    private final class DragVelocityBox {
        var cover = HorizontalDragTracker()
        var edge = HorizontalDragTracker()
    }

    private typealias CoverDragDirection = PlayerUpperSwipeClassifier.Direction
    private enum EdgeDragDirection { case undecided, exiting, returning, ignored }

    nonisolated static let horizontalCommitProgress: Double = 0.32
    nonisolated static let horizontalCommitVelocity: CGFloat = 450
    // 热区须小于紧凑布局 20pt 水平边距，避免与进度条左端拖动重叠同时触发 seek 与退出。
    private static let edgeSwipeHotZoneWidth: CGFloat = 16

    @GestureState private var coverDragActive = false
    @State private var coverDragDirection: CoverDragDirection = .undecided

    @GestureState private var edgeDragActive = false
    @State private var edgeDragDirection: EdgeDragDirection = .undecided
    @State private var dragVelocity = DragVelocityBox()

    @State private var fallbackDismissProgress: Double = 0
    @State private var fallbackDismissing = false

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var immersion = ImmersiveTransition()
    private var isImmersive: Bool { immersion.immersive }
    @State private var lyricsPhase: LyricsPhase = .cover
    @State private var lyricsProgress = 0.0
    @State private var lyricsToken = 0
    @State private var anchors: [HeroAnchorID: HeroCoverFrame] = [:]
    @State private var showQueueSheet = false
    @State private var showQualitySheet = false
    @State private var showSourceSwitchSheet = false
    @State private var showDlnaCastSheet = false
    @State private var subtitleSong: Song?
    @State private var showLyricsEditor = false
    @State private var showLyricPreferences = false
    @State private var playModePopup = PlayModePopupTracker()
    @State private var playModeButtonFrame: CGRect?
    @State private var selectLinesRequest = 0
    @State private var lyricsSelectingLines = false
    @State private var playModeMenuCloseTask: Task<Void, Never>?
    @State private var playModeToast = PlayModeToastTracker()
    @State private var playModeToastDismissTask: Task<Void, Never>?
    @Namespace private var playModeSelectionNamespace
    @State private var showArtworkPreview = false
    @State private var editing: Song?
    @State private var addingToPlaylist: Song?
    @State private var together = false
    @State private var showTimer = false
    @State private var artistDetailSong: Song?
    @State private var songWikiTarget: Song?
    @State private var exportingAudioFile: ExportedAudioFileItem?

    private func openPreferences() {
        closePlayModeMenu()
        showLyricPreferences = true
    }

    private func closePreferences() { showLyricPreferences = false }

    private var showPlayModeMenu: Bool { playModePopup.isPresented }

    private var isShowingLyrics: Bool {
        lyricsPhase.settledPage == .lyrics
    }
    private var lyricsTransitioning: Bool { lyricsPhase != .cover && lyricsPhase != .lyrics }
    private var lyricsInteractive: Bool { lyricsPhase == .lyrics || lyricsPhase == .draggingReturn }

    private var displayedCoverURL: URL? {
        player.currentSong.map { library.displaySong($0).coverURL } ?? nil
    }
    private var playerForeground: Color { .white }
    private var playerSecondary: Color { Color.white.opacity(0.74) }
    private var playerBackgroundColors: [Color] {
        return [Color(white: 0.16), Color(white: 0.06)]
    }
    private var controlSize: PlayerControlSize { PlayerControlSize(rawValue: controlSizeRaw) ?? .medium }
    private var toolbarPosition: PlayerToolbarPosition { PlayerToolbarPosition(rawValue: toolbarPositionRaw) ?? .bottom }

    private var activePresentation: PlayerPresentation {
        if onInteractiveDismissChanged != nil || (!fallbackDismissing && fallbackDismissProgress == 0) {
            return presentation
        }
        return PlayerPresentation(
            progress: 1 - fallbackDismissProgress,
            reduceMotion: reduceMotion,
            useHeroCover: false,
            isTransitioning: false,
            isInteractiveDismiss: fallbackDismissing
        )
    }

    private var effectiveDriver: PlayerTransitionDriver {
        transitionDriver ?? .settledFallback
    }

    private var usesOverlayDriver: Bool {
        transitionDriver != nil
    }

    private var isOverlayTransitioning: Bool {
        usesOverlayDriver ? overlayPhase.isTransitioning : activePresentation.isTransitioning
    }

    private var isOverlayInteractiveDismiss: Bool {
        usesOverlayDriver ? overlayPhase.isInteractiveDismiss : activePresentation.isInteractiveDismiss
    }

    private var isOverlayEffectsSettled: Bool {
        usesOverlayDriver ? overlayPhase.effectsSettled : (!activePresentation.isTransitioning && !activePresentation.isInteractiveDismiss)
    }

    private var isCollapsingOrDragging: Bool {
        usesOverlayDriver
            ? overlayPhase.isCollapsingOrDragging
            : (activePresentation.isInteractiveDismiss || activePresentation.surfaceScale < 1)
    }

    /// Returns whether the close actually started.
    @discardableResult
    private func closePlayer() -> Bool {
        guard !immersion.running, !isOverlayTransitioning,
              !isOverlayInteractiveDismiss,
              !lyricsTransitioning else { return false }
        closePreferences()
        closePlayModeMenu()
        if let onDismiss {
            onDismiss()
        } else {
            dismiss()
        }
        return true
    }

    private func setShowingLyrics(_ show: Bool) {
        guard !isImmersive, !isOverlayTransitioning, !isOverlayInteractiveDismiss,
              !lyricsTransitioning, show != isShowingLyrics else { return }
        animateLyrics(show)
    }

    private func animateLyrics(_ show: Bool) {
        lyricsToken += 1
        let request = lyricsToken
        let target: Double = show ? 1 : 0
        if abs(lyricsProgress - target) < 0.0005 {
            lyricsProgress = target
            lyricsPhase = show ? .lyrics : .cover
            return
        }
        lyricsPhase = show ? .enteringLyrics : .returningToCover
        let animation = PlayerTransitionCurves.lyrics(reduceMotion: reduceMotion)
        withAnimation(animation, completionCriteria: .logicallyComplete) {
            lyricsProgress = target
        } completion: {
            guard request == lyricsToken else { return }
            lyricsPhase = show ? .lyrics : .cover
        }
    }

    nonisolated static func rightSwipeProgress(dx: CGFloat, width: CGFloat) -> Double {
        guard dx.isFinite, width.isFinite else { return 0 }
        return Double(min(1, max(0, dx / max(220, width * 0.6))))
    }

    nonisolated static func shouldCommitRightSwipe(dx: CGFloat, velocity: CGFloat, width: CGFloat) -> Bool {
        guard dx.isFinite, velocity.isFinite else { return false }
        return rightSwipeProgress(dx: dx, width: width) >= horizontalCommitProgress
            || velocity > horizontalCommitVelocity
    }

    nonisolated static func interactiveDismissFraction(dx: CGFloat, width: CGFloat) -> Double {
        PlayerPresentation.interactiveDismissFraction(for: rightSwipeProgress(dx: dx, width: width))
    }

    private func updateInteractiveDismiss(dx: CGFloat, width: CGFloat) {
        let fraction = Self.interactiveDismissFraction(dx: dx, width: width)
        if let onInteractiveDismissChanged {
            onInteractiveDismissChanged(fraction)
        } else {
            fallbackDismissing = true
            fallbackDismissProgress = fraction
        }
    }

    private func finishInteractiveDismiss(commit: Bool) {
        if let onInteractiveDismissEnded {
            onInteractiveDismissEnded(commit)
        } else {
            fallbackDismissing = false
            if commit {
                let animation = PlayerTransitionCurves.collapse(reduceMotion: reduceMotion)
                withAnimation(animation, completionCriteria: .logicallyComplete) {
                    fallbackDismissProgress = 1
                } completion: {
                    if let onDismiss {
                        onDismiss()
                    } else {
                        dismiss()
                    }
                }
            } else {
                let animation = PlayerTransitionCurves.restore(reduceMotion: reduceMotion)
                withAnimation(animation) {
                    fallbackDismissProgress = 0
                }
            }
        }
    }

    private func commitExitDrag(dx: CGFloat, velocity: CGFloat, width: CGFloat) {
        let commit = Self.shouldCommitRightSwipe(dx: dx, velocity: velocity, width: width)
        finishInteractiveDismiss(commit: commit)
    }

    private func commitReturnDrag(dx: CGFloat, velocity: CGFloat, width: CGFloat) {
        guard lyricsPhase == .draggingReturn else { return }
        let commit = Self.shouldCommitRightSwipe(dx: dx, velocity: velocity, width: width)
        animateLyrics(!commit)
    }

    private func dragReturn(dx: CGFloat, width: CGFloat) {
        guard lyricsInteractive, !isOverlayTransitioning else { return }
        if lyricsPhase != .draggingReturn {
            lyricsToken += 1
            lyricsPhase = .draggingReturn
        }
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) {
            lyricsProgress = 1 - Self.rightSwipeProgress(dx: dx, width: width)
        }
    }

    private func endReturn(dx: CGFloat, velocity: CGFloat, width: CGFloat) {
        commitReturnDrag(dx: dx, velocity: velocity, width: width)
    }

    // MARK: - Left-Edge Right Swipe (封面退出 / 歌词返回封面)

    /// 全页左边缘热区右滑：封面态映射为向下缩小收进迷你播放器，歌词态跟手返回封面。
    private func edgeDragChanged(_ value: DragGesture.Value, width: CGFloat) {
        guard !showLyricPreferences, !isImmersive, !isOverlayTransitioning else { return }
        guard edgeDragDirection != .ignored else { return }
        let dx = value.translation.width
        let dy = value.translation.height
        if edgeDragDirection == .undecided {
            guard value.startLocation.x <= Self.edgeSwipeHotZoneWidth,
                  !lyricsTransitioning,
                  coverDragDirection != .entering,
                  coverDragDirection != .exiting else {
                edgeDragDirection = .ignored
                return
            }
            if dx <= 0 || abs(dy) >= abs(dx) {
                edgeDragDirection = .ignored
                return
            }
            guard dx > abs(dy) * 1.4 else { return }
            if lyricsPhase == .cover {
                edgeDragDirection = .exiting
                closePlayModeMenu()
            } else if lyricsPhase == .lyrics, !lyricsSelectingLines {
                edgeDragDirection = .returning
            } else {
                edgeDragDirection = .ignored
                return
            }
        }
        dragVelocity.edge.record(value)
        switch edgeDragDirection {
        case .exiting:
            updateInteractiveDismiss(dx: dx, width: width)
        case .returning:
            dragReturn(dx: dx, width: width)
        case .undecided, .ignored:
            break
        }
    }

    private func edgeDragEnded(_ value: DragGesture.Value, width: CGFloat) {
        let direction = edgeDragDirection
        let velocity = dragVelocity.edge.freshVelocity(at: value.time)
        defer { resetEdgeDrag() }
        let dx = value.translation.width
        switch direction {
        case .exiting:
            commitExitDrag(dx: dx, velocity: velocity, width: width)
        case .returning:
            commitReturnDrag(dx: dx, velocity: velocity, width: width)
        case .undecided, .ignored:
            break
        }
    }

    private func edgeDragCancelled() {
        // 系统中断手势时不会调用 onEnded；延迟一个 runloop 避开正常松手的回调顺序。
        switch edgeDragDirection {
        case .exiting:
            DispatchQueue.main.async {
                guard edgeDragDirection == .exiting else { return }
                finishInteractiveDismiss(commit: false)
                resetEdgeDrag()
            }
        case .returning:
            DispatchQueue.main.async {
                guard edgeDragDirection == .returning else { return }
                commitReturnDrag(dx: 0, velocity: 0, width: 1)
                resetEdgeDrag()
            }
        case .undecided, .ignored:
            resetEdgeDrag()
        }
    }

    private func resetEdgeDrag() {
        edgeDragDirection = .undecided
        dragVelocity.edge.reset()
    }

    // MARK: - Upper-Area Drag (进度条以上全区：左滑进歌词 / 右滑收起 / 上下滑动)

    /// 进度条以上全区拖动（封面 + 歌名歌手 + 歌词预览 + 空白）：
    /// 20pt 左右边缘排除，方向锁定（横向须 > 纵向 1.4 倍）后左滑跟手进歌词、右滑跟手缩小收起；
    /// 纵向锁定为上滑进歌词 / 下滑收起，不抢顶部按钮、歌手/音质按钮与歌词预览点击。
    private func coverDragChanged(_ value: DragGesture.Value, width: CGFloat, horizontalEnabled: Bool) {
        guard !showLyricPreferences, !isImmersive, !isOverlayTransitioning else { return }
        // 左边缘手势已接管时让权，避免同一拖动双重提交。
        if edgeDragDirection == .exiting || edgeDragDirection == .returning {
            coverDragDirection = .ignored
            return
        }
        let dx = value.translation.width
        let dy = value.translation.height
        if coverDragDirection == .undecided {
            guard lyricsPhase == .cover else {
                coverDragDirection = .ignored
                return
            }
            let decided = PlayerUpperSwipeClassifier.classify(
                startX: value.startLocation.x,
                dx: dx,
                dy: dy,
                containerWidth: width,
                horizontalEnabled: horizontalEnabled
            )
            guard decided != .undecided else { return }
            coverDragDirection = decided
            if decided == .entering {
                lyricsToken += 1
                lyricsPhase = .draggingEnter
            } else if decided == .exiting {
                closePlayModeMenu()
            } else {
                return
            }
        }
        dragVelocity.cover.record(value)
        switch coverDragDirection {
        case .entering:
            var transaction = Transaction()
            transaction.disablesAnimations = true
            withTransaction(transaction) {
                lyricsProgress = Self.rightSwipeProgress(dx: -dx, width: width)
            }
        case .exiting:
            updateInteractiveDismiss(dx: dx, width: width)
        case .vertical, .undecided, .ignored:
            break
        }
    }

    private func coverDragEnded(_ value: DragGesture.Value, width: CGFloat) {
        let direction = coverDragDirection
        let velocity = dragVelocity.cover.freshVelocity(at: value.time)
        defer { resetCoverDrag() }
        guard edgeDragDirection != .exiting, edgeDragDirection != .returning else { return }
        let dx = value.translation.width
        let dy = value.translation.height
        switch direction {
        case .entering:
            let commit = Self.rightSwipeProgress(dx: -dx, width: width) >= Self.horizontalCommitProgress
                || velocity < -Self.horizontalCommitVelocity
            animateLyrics(commit)
        case .exiting:
            commitExitDrag(dx: dx, velocity: velocity, width: width)
        case .vertical:
            if dy < -44 {
                setShowingLyrics(true)
            } else if dy > 80 {
                closePlayer()
            }
        case .undecided, .ignored:
            break
        }
    }

    private func coverDragCancelled() {
        // 系统中断手势时不会调用 onEnded；延迟判定避开正常松手的回调顺序。
        switch coverDragDirection {
        case .entering:
            DispatchQueue.main.async {
                guard coverDragDirection == .entering else { return }
                animateLyrics(false)
                resetCoverDrag()
            }
        case .exiting:
            DispatchQueue.main.async {
                guard coverDragDirection == .exiting else { return }
                finishInteractiveDismiss(commit: false)
                resetCoverDrag()
            }
        case .vertical, .undecided, .ignored:
            resetCoverDrag()
        }
    }

    private func resetCoverDrag() {
        coverDragDirection = .undecided
        dragVelocity.cover.reset()
    }

    // MARK: - Play Mode Popup Menu

    private func schedulePlayModeMenuAutoClose(generation: UInt64) {
        playModeMenuCloseTask?.cancel()
        playModeMenuCloseTask = Task { @MainActor in
            do {
                try await Task.sleep(nanoseconds: 2_000_000_000)
            } catch {
                return
            }
            guard !Task.isCancelled else { return }
            let policy = PlayModeAnimationPolicy(reduceMotion: reduceMotion)
            withAnimation(policy.popupCloseAnimation) {
                _ = playModePopup.autoClose(for: generation)
            }
        }
    }

    private func closePlayModeMenu() {
        playModeMenuCloseTask?.cancel()
        playModeMenuCloseTask = nil
        guard playModePopup.isPresented else { return }
        let policy = PlayModeAnimationPolicy(reduceMotion: reduceMotion)
        withAnimation(policy.popupCloseAnimation) {
            playModePopup.close()
        }
    }

    private func handlePlayModeButtonTap() {
        closePreferences()
        EchoHaptics.impact(.light)
        let outcome: (shouldCycle: Bool, generation: UInt64)
        if playModePopup.isPresented {
            outcome = playModePopup.tapButton()
        } else {
            let policy = PlayModeAnimationPolicy(reduceMotion: reduceMotion)
            var opened: (shouldCycle: Bool, generation: UInt64) = (false, 0)
            withAnimation(policy.popupOpenAnimation) {
                opened = playModePopup.tapButton()
            }
            outcome = opened
        }
        if outcome.shouldCycle {
            player.playMode.cycle()
        }
        schedulePlayModeMenuAutoClose(generation: outcome.generation)
    }

    private func handlePlayModeItemTap(_ mode: PlayMode) {
        EchoHaptics.impact(.light)
        if player.playMode != mode { player.playMode = mode }
        let generation = playModePopup.tapItem()
        schedulePlayModeMenuAutoClose(generation: generation)
    }

    private func handleCommittedPlayModeChange(from oldValue: PlayMode, to newValue: PlayMode) {
        let policy = PlayModeAnimationPolicy(reduceMotion: reduceMotion)
        var committedGeneration: UInt64?
        withAnimation(policy.toastAppearAnimation) {
            committedGeneration = playModeToast.didCommitModeChange(from: oldValue, to: newValue)
        }
        guard let generation = committedGeneration else { return }
        playModeToastDismissTask?.cancel()
        playModeToastDismissTask = Task { @MainActor in
            do {
                try await Task.sleep(nanoseconds: PlayModeAnimationPolicy.toastDurationNanoseconds)
            } catch {
                return
            }
            guard !Task.isCancelled else { return }
            let dismissPolicy = PlayModeAnimationPolicy(reduceMotion: reduceMotion)
            withAnimation(dismissPolicy.toastDismissAnimation) {
                _ = playModeToast.autoDismiss(for: generation)
            }
        }
    }

    // GeometryReader 原点是安全区左上角。只有背景和裁剪面向外延伸，控件维持原坐标。
    nonisolated static func surfaceFrame(contentSize: CGSize, insets: EdgeInsets) -> CGRect {
        AdaptiveLayoutMetrics.surfaceFrame(contentSize: contentSize, insets: insets)
    }

    var body: some View {
        GeometryReader { geometry in
            let metrics = AdaptiveLayoutMetrics(geometry)
            let insets = geometry.safeAreaInsets
            let surface = metrics.surface
            let isCompact = geometry.size.height < 720
            let isLandscape = metrics.usesLandscapePlayer
            let effectsSettled = isOverlayEffectsSettled

            // 外层不施加缩放与位移，保证左边缘右滑手势坐标空间全程稳定、不因卡片缩小产生反馈震荡。
            ZStack {
                // 整屏卡片包含顶部/底部安全区，clipShape 位于整屏容器上，打开与收起均无顶部安全区空缺。
                ZStack {
                    PlayerCoverBackgroundLayer(
                        coverURL: displayedCoverURL,
                        fallbackColors: playerBackgroundColors,
                        effectsSettled: effectsSettled
                    )
                    .frame(width: surface.width, height: surface.height)
                    .modifier(PlayerBackgroundOpacityModifier(
                        driver: effectiveDriver,
                        fallback: activePresentation,
                        useDriver: usesOverlayDriver,
                        reduceMotion: reduceMotion
                    ))

                    ZStack {
                        if isLandscape {
                            landscapeLayout(size: geometry.size, effectsSettled: effectsSettled)
                        } else if isImmersive {
                            immersiveLayout(size: geometry.size, effectsSettled: effectsSettled)
                                .transition(.opacity)
                        } else {
                            AnimatableProgressReader(progress: lyricsProgress) { interpolated in
                                // 弹簧逻辑完成后直接使用端点，避免接管时仍有残余透明度。
                                let p = lyricsTransitioning ? interpolated : lyricsProgress
                                portraitPlayer(size: geometry.size, isCompact: isCompact, progress: p, effectsSettled: effectsSettled)
                            }
                        }

                        if showPlayModeMenu {
                            ZStack(alignment: .bottomLeading) {
                                Color.black.opacity(0.001)
                                    .ignoresSafeArea()
                                    .contentShape(Rectangle())
                                    .onTapGesture {
                                        closePlayModeMenu()
                                    }
                                    .accessibilityAddTraits(.isButton)
                                    .accessibilityLabel("关闭播放模式菜单")

                                if let btnFrame = playModeButtonFrame {
                                    let policy = PlayModeAnimationPolicy(reduceMotion: reduceMotion)
                                    VStack(alignment: .leading, spacing: 8) {
                                        playModePopupCard
                                            .transition(
                                                policy.usesSpring
                                                    ? .scale(scale: 0.88, anchor: .bottomLeading).combined(with: .opacity)
                                                    : .identity
                                            )
                                        playModeButton(isCompact: isCompact)
                                    }
                                    .padding(.leading, max(12, min(btnFrame.minX, max(12, geometry.size.width - 180))))
                                    .padding(.bottom, max(0, geometry.size.height - btnFrame.maxY))
                                }
                            }
                            .frame(width: geometry.size.width, height: geometry.size.height, alignment: .bottomLeading)
                            .zIndex(50)
                        }

                        if let toastMode = playModeToast.activeMode {
                            let policy = PlayModeAnimationPolicy(reduceMotion: reduceMotion)
                            VStack {
                                PlayModeToastCapsule(mode: toastMode)
                                    .padding(.top, isCompact ? 50 : 58)
                                    .transition(
                                        policy.usesToastMotionOffset
                                            ? .asymmetric(
                                                insertion: .move(edge: .top).combined(with: .opacity).combined(with: .scale(scale: 0.92)),
                                                removal: .opacity.combined(with: .scale(scale: 0.96))
                                            )
                                            : .identity
                                    )
                                Spacer(minLength: 0)
                            }
                            .frame(width: geometry.size.width, height: geometry.size.height, alignment: .top)
                            .allowsHitTesting(false)
                            .zIndex(60)
                        }
                    }
                    .frame(width: geometry.size.width, height: geometry.size.height)
                    .padding(.top, insets.top)
                    .padding(.bottom, insets.bottom)
                    .padding(.leading, insets.leading)
                    .padding(.trailing, insets.trailing)
                }
                .frame(width: surface.width, height: surface.height)
                .modifier(PlayerSurfaceTransformModifier(
                    driver: effectiveDriver,
                    fallback: activePresentation,
                    useDriver: usesOverlayDriver,
                    reduceMotion: reduceMotion
                ))
                .position(x: surface.midX, y: surface.midY)
            }
            .frame(width: geometry.size.width, height: geometry.size.height)
            .contentShape(Rectangle())
            .onPreferenceChange(HeroAnchorKey.self) { updated in
                // 满屏展开时封面坐标已稳定。跟手缩放或收起期间不能用变换后的值覆盖起点。
                if effectsSettled && !lyricsTransitioning {
                    anchors = updated
                }
            }
            .onPreferenceChange(PlayModeButtonFrameKey.self) { frame in
                if let frame, !frame.isEmpty {
                    playModeButtonFrame = frame
                }
            }
            .onChange(of: metrics) { previous, current in
                if immersion.running { immersion.interrupt() }
                closePlayModeMenu()
                closePreferences()
                guard previous.usesLandscapePlayer != current.usesLandscapePlayer else { return }
                lyricsSelectingLines = false
                if current.usesLandscapePlayer {
                    lyricsToken += 1
                    lyricsPhase = lyricsPhase.settledPage
                    lyricsProgress = isShowingLyrics ? 1 : 0
                    if isOverlayInteractiveDismiss { finishInteractiveDismiss(commit: false) }
                    resetCoverDrag()
                    resetEdgeDrag()
                } else {
                    // 横→竖清理沉浸态，确保竖屏回到正常左对齐歌词/封面态。
                    if immersion.immersive || immersion.running {
                        immersion.setPortrait(false)
                    }
                    lyricsToken += 1
                    lyricsPhase = lyricsPhase.settledPage
                    lyricsProgress = isShowingLyrics ? 1 : 0
                    resetCoverDrag()
                    resetEdgeDrag()
                }
            }
            .onChange(of: isShowingLyrics && !isLandscape && !isImmersive, initial: true) { _, inLyrics in
                // 59a8e7e 重设计后的歌词页顶栏无常驻小封面，直接收起播放器时走平滑整体缩小过渡，
                // 不从歌词标题处凭空弹出封面浮层。
                onCollapseAnchorChange(inLyrics ? nil : .large)
            }
            .foregroundStyle(playerForeground)
            .simultaneousGesture(
                DragGesture(minimumDistance: 12, coordinateSpace: .named("FullPlayerRoot"))
                    .updating($edgeDragActive) { _, active, _ in active = true }
                    .onChanged { value in
                        guard !isLandscape else { return }
                        edgeDragChanged(value, width: geometry.size.width)
                    }
                    .onEnded { value in
                        guard !isLandscape else { return }
                        edgeDragEnded(value, width: geometry.size.width)
                    },
                including: isLandscape || showLyricPreferences ? .subviews : .all
            )
            .onChange(of: edgeDragActive) { _, active in
                if !active { edgeDragCancelled() }
            }
            .simultaneousGesture(
                DragGesture(minimumDistance: 32, coordinateSpace: .named("FullPlayerRoot")).onEnded { gesture in
                    // 竖屏上半区已由方向锁处理，避免全屏手势重复提交或抢进度条。
                    guard !isLandscape, isImmersive, lyricsPhase == .cover,
                          edgeDragDirection != .exiting,
                          coverDragDirection == .undecided || coverDragDirection == .ignored,
                          !isOverlayInteractiveDismiss else { return }
                    let dx = gesture.translation.width
                    let dy = gesture.translation.height
                    if dy > 90 && dy > abs(dx) * 1.2 {
                        closePlayer()
                    }
                },
                including: isLandscape || showLyricPreferences ? .subviews : .all
            )
        }
        .coordinateSpace(name: "FullPlayerRoot")
        .fullScreenCover(isPresented: $showArtworkPreview) {
            ArtworkPreviewSheet(
                url: displayedCoverURL,
                title: player.currentSong.map { library.displaySong($0).title } ?? "专辑封面"
            )
        }
        .sheet(isPresented: $showLyricPreferences) { LyricPreferencesSheet() }
        .sheet(isPresented: $showTimer) { SleepTimerSheet() }
        .sheet(item: $editing) { TrackEditor(song: $0) }
        .sheet(item: $addingToPlaylist) { PlaylistInsertPreviewSheet(song: $0) }
        .sheet(isPresented: $showQueueSheet) { PlayQueueSheet() }
        .sheet(isPresented: $showQualitySheet) { QualityQuickSheet() }
        .sheet(isPresented: $showSourceSwitchSheet) { SourceSwitchSheet() }
        .sheet(isPresented: $showDlnaCastSheet) { DlnaCastView() }
        .sheet(item: $subtitleSong) { BiliSubtitlePicker(song: $0) }
        .sheet(isPresented: $showLyricsEditor) { LyricsEditorSheet() }
        .sheet(isPresented: $together) {
            NavigationStack { ListenTogetherView(fromPlayer: true) }
                .playerSheet()
        }
        .sheet(item: $exportingAudioFile) { item in
            EchoFileExportSheet(url: item.url)
        }
        .sheet(item: $artistDetailSong) { song in
            let display = library.displaySong(song)
            NavigationStack {
                if song.platform == .ximalaya,
                   let uid = (song.artistId ?? song.raw["anchorId"])?.trimmingCharacters(in: .whitespacesAndNewlines),
                   !uid.isEmpty {
                    XimalayaAnchorView(
                        uid: uid,
                        initialAnchor: XimalayaAnchorSummary(uid: uid, nickname: display.artist)
                    )
                    .toolbar {
                        ToolbarItem(placement: .topBarTrailing) {
                            Button("完成") { artistDetailSong = nil }
                        }
                    }
                } else {
                    ArtistDetailView(
                        platform: song.platform,
                        artistId: song.artistId,
                        name: display.artist,
                        initialSongs: [song]
                    )
                    .dismissOnSelection { artistDetailSong = nil }
                    .toolbar {
                        ToolbarItem(placement: .topBarTrailing) {
                            Button("完成") { artistDetailSong = nil }
                        }
                    }
                }
            }
            .echoPresentedSemanticReset()
        }
        .sheet(item: $songWikiTarget) { song in
            SongWikiSheet(song: song)
                .dismissOnSelection { songWikiTarget = nil }
        }
        .onAppear {
            fallbackDismissProgress = 0
            fallbackDismissing = false
            resetCoverDrag()
            resetEdgeDrag()
            if keepScreenOn {
                UIApplication.shared.isIdleTimerDisabled = true
            }
        }
        .onChange(of: isShowingLyrics) { _, showing in
            if showing { closePlayModeMenu() }
        }
        .onChange(of: player.currentSong?.id) { _, _ in
            if immersion.running { immersion.interrupt() }
        }
        .onChange(of: isOverlayEffectsSettled) { _, settled in
            if !settled && immersion.running { immersion.interrupt() }
        }
        .onChange(of: reduceMotion) { _, _ in
            if immersion.running { immersion.interrupt() }
        }
        .onChange(of: isImmersive) { _, immersive in
            if immersive { closePlayModeMenu() }
        }
        .onChange(of: keepScreenOn) { _, newValue in
            UIApplication.shared.isIdleTimerDisabled = newValue
        }
        .onChange(of: player.playMode, initial: false) { oldValue, newValue in
            handleCommittedPlayModeChange(from: oldValue, to: newValue)
        }
        .onDisappear {
            closePreferences()
            immersion.interrupt()
            fallbackDismissProgress = 0
            fallbackDismissing = false
            resetCoverDrag()
            resetEdgeDrag()
            playModeMenuCloseTask?.cancel()
            playModeMenuCloseTask = nil
            playModePopup.close()
            playModeToastDismissTask?.cancel()
            playModeToastDismissTask = nil
            playModeToast.clear()
            if UIApplication.shared.isIdleTimerDisabled {
                UIApplication.shared.isIdleTimerDisabled = false
            }
        }
    }

    // MARK: - Layouts

    private func portraitPlayer(size: CGSize, isCompact: Bool, progress p: Double, effectsSettled: Bool) -> some View {
        let largeAnchor = anchors[.large]
        let lyricsTarget = anchors[.lyricsSmall]
            ?? largeAnchor.map { LyricsTransitionPresentation.fallbackLyricsTarget(from: $0, isCompact: isCompact) }
        let transition = LyricsTransitionPresentation(
            progress: p,
            isTransitioning: lyricsTransitioning,
            reduceMotion: reduceMotion,
            hasHeroAnchors: largeAnchor != nil && lyricsTarget != nil
        )
        return ZStack {
            portraitLayout(
                size: size,
                isCompact: isCompact,
                coverOpacity: transition.coverOpacity,
                chrome: transition.coverChromeOpacity,
                effectsSettled: effectsSettled,
                coverScale: transition.fallbackCoverScale,
                coverOffsetY: transition.fallbackCoverOffsetY
            )
            .allowsHitTesting(lyricsPhase == .cover || lyricsPhase == .draggingEnter)
            .accessibilityHidden(lyricsPhase != .cover && lyricsPhase != .draggingEnter)

            // 封面态不预挂载歌词列表，避免播放器打开/关闭首帧构建与卸载 LyricsView 造成卡顿。
            if lyricsPhase != .cover || p > 0.001 {
                lyricsLayout(
                    size: size,
                    isCompact: isCompact,
                    landscape: false,
                    coverOpacity: 0,
                    chrome: transition.lyricsChromeOpacity,
                    content: transition.lyricsContentOpacity,
                    offset: transition.lyricsContentOffsetY
                )
                .modifier(PlayerChromeTransitionModifier(
                    driver: effectiveDriver,
                    fallback: activePresentation,
                    useDriver: usesOverlayDriver,
                    reduceMotion: reduceMotion,
                    applyOffset: true
                ))
            }

            if transition.useHeroCover, let large = largeAnchor, let small = lyricsTarget {
                HeroCoverOverlay(
                    url: displayedCoverURL,
                    from: large,
                    to: small,
                    progress: p,
                    opacity: transition.heroCoverOpacity
                )
                .modifier(PlayerBackgroundOpacityModifier(
                    driver: effectiveDriver,
                    fallback: activePresentation,
                    useDriver: usesOverlayDriver,
                    reduceMotion: reduceMotion
                ))
            }
        }
    }

    private func lyricsLayout(
        size: CGSize, isCompact: Bool, landscape: Bool, coverOpacity: Double,
        chrome: Double, content: Double, offset: CGFloat
    ) -> some View {
        let visibility = PlayerLyricsVisibility(
            landscape: landscape, portraitShowing: isShowingLyrics,
            portraitInteractive: lyricsInteractive, overlaySettled: isOverlayEffectsSettled
        )
        return LyricsView(
            embedded: true,
            isCompact: isCompact,
            coverOpacity: coverOpacity,
            headerOpacity: chrome,
            contentOpacity: content,
            contentOffsetY: offset,
            bottomOpacity: chrome,
            bottomOffsetY: 0,
            showsHeader: !landscape,
            showsBottom: !landscape,
            centered: landscape,
            isActive: visibility.active,
            onImmersiveBlankTap: landscape && isImmersive ? { exitImmersion(on: .blank) } : nil,
            onReturnDragChanged: { dx in
                guard !landscape, edgeDragDirection != .returning else { return }
                dragReturn(dx: dx, width: size.width)
            },
            onReturnDragEnded: { dx, velocity in
                guard !landscape, edgeDragDirection != .returning else { return }
                endReturn(dx: dx, velocity: velocity, width: size.width)
            },
            selectLinesRequest: selectLinesRequest,
            onSelectingLinesChange: { lyricsSelectingLines = $0 },
            onBackToCover: { if !landscape { setShowingLyrics(false) } },
            onDismissPlayer: { _ = closePlayer() },
            onShowTimer: { showTimer = true },
            onShowAddToPlaylist: { addingToPlaylist = $0 },
            onShowQueue: { showQueueSheet = true },
            onShowQuality: { showQualitySheet = true },
            onShowArtist: { artistDetailSong = $0 },
            onShowSongWiki: { songWikiTarget = $0 },
            onShowArtwork: { showArtworkPreview = true },
            onEditSong: { editing = $0 },
            onShowSourceSwitch: { showSourceSwitchSheet = true },
            preferencesOpen: showLyricPreferences,
            onShowLyricPreferences: openPreferences,
            onImmersive: {
                enterImmersion(landscape: landscape)
            }
        )
        .allowsHitTesting(visibility.interactive)
        .accessibilityHidden(!visibility.interactive)
    }

    private func portraitLayout(
        size: CGSize,
        isCompact: Bool,
        coverOpacity: Double,
        chrome: Double,
        effectsSettled: Bool,
        coverScale: CGFloat = 1,
        coverOffsetY: CGFloat = 0
    ) -> some View {
        let horizontalPad: CGFloat = isCompact ? 20 : 24
        let coverSize = min(
            size.width,
            size.width - (isCompact ? 64 : 48),
            max(160, size.height * (isCompact ? 0.34 : 0.42))
        )
        let chromeTransitionNoOffset = PlayerChromeTransitionModifier(
            driver: effectiveDriver,
            fallback: activePresentation,
            useDriver: usesOverlayDriver,
            reduceMotion: reduceMotion,
            applyOffset: false
        )
        let chromeTransition = PlayerChromeTransitionModifier(
            driver: effectiveDriver,
            fallback: activePresentation,
            useDriver: usesOverlayDriver,
            reduceMotion: reduceMotion,
            applyOffset: true
        )
        return VStack(spacing: isCompact ? 10 : 14) {
            topBar(effectsSettled: effectsSettled)
                .padding(.horizontal, horizontalPad)
                .opacity(chrome)
                .modifier(chromeTransitionNoOffset)

            // 进度条以上全区容器（封面 + 歌名歌手 + 歌词预览 + 左右/上下空白）统一承接滑动手势，
            // 排除左右 20pt 边缘，minimumDistance 20pt 不抢按钮与歌词预览点击。
            VStack(spacing: isCompact ? 10 : 14) {
                Spacer(minLength: isCompact ? 4 : 8)
                coverView(
                    size: coverSize,
                    cornerRadius: isCompact ? 20 : 26,
                    opacity: coverOpacity
                )
                .scaleEffect(coverScale)
                .offset(y: coverOffsetY)
                if toolbarPosition == .belowCover {
                    bottomGlassCapsule(isCompact: isCompact)
                        .padding(.horizontal, horizontalPad)
                        .opacity(chrome)
                        .modifier(chromeTransition)
                }
                Spacer(minLength: isCompact ? 2 : 6)
                identitySection(isCompact: isCompact, effectsSettled: effectsSettled)
                    .padding(.horizontal, horizontalPad)
                    .opacity(chrome)
                    .modifier(chromeTransition)
                lyricPreviewButton(isCompact: isCompact, effectsSettled: effectsSettled)
                    .padding(.horizontal, horizontalPad)
                    .opacity(chrome)
                    .modifier(chromeTransition)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .contentShape(Rectangle())
            .disabled(coverDragDirection == .entering || coverDragDirection == .exiting)
            .simultaneousGesture(
                DragGesture(minimumDistance: PlayerUpperSwipeClassifier.minimumDistance, coordinateSpace: .named("FullPlayerRoot"))
                    .updating($coverDragActive) { _, active, _ in active = true }
                    .onChanged { value in
                        coverDragChanged(value, width: size.width, horizontalEnabled: true)
                    }
                    .onEnded { value in
                        coverDragEnded(value, width: size.width)
                    }
            )
            .onChange(of: coverDragActive) { _, active in
                if !active { coverDragCancelled() }
            }

            transportSection(isCompact: isCompact, progressVisible: chrome > 0 && effectsSettled, effectsSettled: effectsSettled)
                .padding(.horizontal, horizontalPad)
                .opacity(chrome)
                .modifier(chromeTransition)

            if toolbarPosition == .bottom {
                bottomGlassCapsule(isCompact: isCompact)
                    .padding(.horizontal, horizontalPad)
                    .opacity(chrome)
                    .modifier(chromeTransition)
            }
        }
        .padding(.top, isCompact ? 4 : 8)
        .padding(.bottom, isCompact ? 10 : 16)
    }

    // MARK: - Landscape player

    private func enterImmersion(landscape: Bool) {
        guard isOverlayEffectsSettled, !isImmersive else { return }
        closePreferences()
        if landscape {
            animateImmersion(true)
        } else {
            withAnimation(.easeInOut(duration: 0.25)) { immersion.setPortrait(true) }
        }
    }

    private func exitImmersion(on target: ImmersiveTransition.TapTarget) {
        guard isOverlayEffectsSettled, immersion.shouldExit(on: target) else { return }
        animateImmersion(false)
    }

    private func animateImmersion(_ target: Bool) {
        var next = immersion
        guard let request = next.begin(target) else { return }
        closePlayModeMenu()
        withAnimation(ImmersiveTransition.animation(reduceMotion: reduceMotion), completionCriteria: .logicallyComplete) {
            immersion = next
        } completion: {
            immersion.finish(request)
        }
    }

    private func landscapeLayout(size: CGSize, effectsSettled: Bool) -> some View {
        let layout = LandscapePlayerLayout(size: size, controlSize: controlSize)
        let activeLeftWidth = layout.leftColumnWidth(immersive: isImmersive)
        let activeLyrics = layout.lyricsRect(immersive: isImmersive)
        let chrome = PlayerChromeTransitionModifier(
            driver: effectiveDriver, fallback: activePresentation, useDriver: usesOverlayDriver,
            reduceMotion: reduceMotion, applyOffset: false
        )
        return ZStack(alignment: .topLeading) {
            if isImmersive {
                // 背景只处理歌词栏外侧，避免行间点击穿透后退出沉浸。
                Color.clear.contentShape(Rectangle())
                    .frame(width: size.width - activeLeftWidth, height: size.height)
                    .onTapGesture { point in exitImmersion(on: layout.lyricsColumnTarget(at: point, immersive: true)) }
                    .offset(x: activeLeftWidth)
                    .accessibilityHidden(true)
            }

            // 歌词在动画读取器之外，普通横屏 50/50、沉浸横屏 44/56。
            lyricsLayout(
                size: activeLyrics.size, isCompact: size.height < 720, landscape: true,
                coverOpacity: 0, chrome: 1, content: 1, offset: 0
            )
            .modifier(chrome)
            .landscapeFrame(activeLyrics)

            let column = landscapeColumn(layout, chrome: chrome, effectsSettled: effectsSettled)
            if layout.leftHeight > size.height {
                ScrollView(showsIndicators: false) {
                    column
                }
                .scrollDisabled(isImmersive)
                .frame(width: activeLeftWidth, height: size.height)
            } else {
                column
            }
        }
        .frame(width: size.width, height: size.height, alignment: .topLeading)
        .allowsHitTesting(!immersion.running)
        .accessibilityHidden(immersion.running)
    }

    private func landscapeColumn(
        _ layout: LandscapePlayerLayout, chrome: PlayerChromeTransitionModifier, effectsSettled: Bool
    ) -> some View {
        let activeLeftWidth = layout.leftColumnWidth(immersive: isImmersive)
        return AnimatableProgressReader(progress: immersion.progress) { value in
            let presentation = ImmersiveTransition.Presentation(
                layout: layout, progress: immersion.running ? value : immersion.progress, reduceMotion: reduceMotion
            )
            ZStack(alignment: .topLeading) {
                if isImmersive {
                    Color.clear.contentShape(Rectangle())
                        .onTapGesture { exitImmersion(on: .blank) }
                        .accessibilityHidden(true)
                }

                landscapeControls(layout, effectsSettled: effectsSettled)
                    .modifier(chrome)
                    .opacity(presentation.controlsOpacity)
                    .allowsHitTesting(!isImmersive)
                    .accessibilityHidden(isImmersive)

                landscapeArtwork(presentation)
                    .simultaneousGesture(landscapeDismiss(layout))
                    .position(x: presentation.frame.rect.midX, y: presentation.frame.rect.midY)

                // 与封面同级，按钮手势不会冒泡到封面长按或拖动。
                Button { enterImmersion(landscape: true) } label: {
                    Image(systemName: "arrow.up.left.and.arrow.down.right")
                        .font(.system(size: 17, weight: .semibold))
                        .frame(width: 44, height: 44)
                        .playerDarkLiquidGlassCapsule()
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("进入沉浸模式")
                .landscapeFrame(layout.expandButton)
                .modifier(chrome)
                .opacity(presentation.controlsOpacity)
                .allowsHitTesting(!isImmersive)
                .accessibilityHidden(isImmersive)

                Text("轻点封面或空白处退出沉浸")
                    .font(.caption)
                    .foregroundStyle(playerSecondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                    .frame(width: layout.immersiveLeftWidth, height: 24)
                    .position(x: layout.immersiveLeftWidth / 2, y: layout.viewportHeight - 14)
                    .opacity(presentation.hintOpacity)
                    .allowsHitTesting(false)
                    .accessibilityHidden(!isImmersive)
            }
            .frame(width: activeLeftWidth, height: layout.columnHeight(immersive: isImmersive), alignment: .topLeading)
            .coordinateSpace(name: "LandscapeControls")
            .transaction { transaction in
                // 手动插值仅在沉浸动画期间接管，保留 Overlay Driver 的展开和收起动画。
                if immersion.running { transaction.animation = nil }
            }
        }
    }

    private func landscapeDismiss(_ layout: LandscapePlayerLayout) -> some Gesture {
        DragGesture(minimumDistance: 32, coordinateSpace: .named("LandscapeControls"))
            .onEnded { value in
                guard !immersion.running, !isImmersive, !showArtworkPreview,
                      layout.canDismiss(from: value.startLocation, translation: value.translation) else { return }
                closePlayer()
            }
    }

    private func landscapeArtwork(_ presentation: ImmersiveTransition.Presentation) -> some View {
        let frame = presentation.frame
        return SongArtworkView(url: displayedCoverURL, size: frame.rect.width, cornerRadius: frame.cornerRadius)
            .shadow(color: .black.opacity(frame.shadowOpacity), radius: frame.shadowRadius, y: frame.shadowY)
            .opacity(presentation.opacity)
            .modifier(PlayerCoverOpacityModifier(
                driver: effectiveDriver, fallback: activePresentation, useDriver: usesOverlayDriver, reduceMotion: reduceMotion
            ))
            .heroAnchor(
                .large, cornerRadius: frame.cornerRadius, shadowOpacity: frame.shadowOpacity,
                shadowRadius: frame.shadowRadius, shadowY: frame.shadowY,
                active: immersion.publishesAnchor(collapsing: isCollapsingOrDragging)
            )
            .contentShape(Rectangle())
            .onTapGesture { exitImmersion(on: .artwork) }
            .onLongPressGesture {
                if !isImmersive && !immersion.running { showArtworkPreview = true }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(isImmersive ? "退出沉浸模式" : "查看封面原图")
            .accessibilityAddTraits(.isButton)
            .accessibilityAction {
                if isImmersive { exitImmersion(on: .artwork) } else { showArtworkPreview = true }
            }
    }

    private func landscapeControls(_ layout: LandscapePlayerLayout, effectsSettled: Bool) -> some View {
        ZStack(alignment: .topLeading) {
            topBar(effectsSettled: effectsSettled, landscape: true)
                .contentShape(Rectangle())
                .simultaneousGesture(landscapeDismiss(layout))
                .landscapeFrame(layout.navigation)

            if let song = player.currentSong {
                let display = library.displaySong(song)
                VStack(spacing: 2) {
                    MarqueeText(text: display.title, font: .headline.bold(), alignment: .center,
                                isActive: effectsSettled && !isImmersive)
                    if !display.artist.isEmpty {
                        Button { artistDetailSong = song } label: {
                            Text(display.artist)
                                .font(.subheadline)
                                .lineLimit(1)
                                .foregroundStyle(playerSecondary)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("查看歌手 \(display.artist)")
                    }
                    if let error = player.errorMessage {
                        Text(error).font(.caption2).foregroundStyle(.red).lineLimit(1)
                    }
                }
                .dynamicTypeSize(...DynamicTypeSize.xLarge)
                .landscapeFrame(layout.identity)
            }

            PlayerProgressBarLeaf(isActive: effectsSettled && !isImmersive)
                .dynamicTypeSize(...DynamicTypeSize.xLarge)
                .landscapeFrame(layout.progress)
            controlsSection(isCompact: layout.sideBySide, effectsSettled: effectsSettled,
                            landscapeHeight: layout.controls.height)
                .landscapeFrame(layout.controls)
            bottomGlassCapsule(isCompact: layout.sideBySide, landscapeHeight: layout.toolbar.height)
                .landscapeFrame(layout.toolbar)
        }
    }

    /// 041 沉浸模式：隐藏控件，仅留封面与当前歌词预览，点击任意处恢复
    private func immersiveLayout(size: CGSize, effectsSettled: Bool) -> some View {
        let coverSize = min(size.width - 64, size.height * 0.48)
        let chromeTransition = PlayerChromeTransitionModifier(
            driver: effectiveDriver,
            fallback: activePresentation,
            useDriver: usesOverlayDriver,
            reduceMotion: reduceMotion,
            applyOffset: true
        )
        return VStack(spacing: 28) {
            Spacer()
            largeArtwork(size: max(160, coverSize), cornerRadius: 28, opacity: 1)
            CurrentLyricTextLeaf(
                lines: player.lyrics,
                displayMode: LyricDisplayMode(rawValue: lyricDisplayModeRaw) ?? .bilingual,
                fontSize: coverLyricFontSize + 2,
                isActive: isImmersive && effectsSettled,
                emptyPlaceholder: player.currentSong?.platform == .ximalaya ? "暂无文稿" : "暂无歌词"
            )
            .padding(.horizontal, 28)
            .modifier(chromeTransition)
            Text("轻点任意处退出沉浸")
                .font(.caption)
                .foregroundStyle(playerSecondary)
                .modifier(chromeTransition)
            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .contentShape(Rectangle())
        .onTapGesture {
            withAnimation(.easeInOut(duration: 0.25)) {
                immersion.setPortrait(false)
            }
        }
    }

    // MARK: - Subviews

    /// 顶部右侧为两枚 40pt 按钮 + 10pt 间距，两侧对称预留 100pt 安全区，
    /// 使音源 chip 严格与封面同轴居中，且小屏自动限宽截断不与两侧按钮重叠。
    nonisolated static let topBarChipSideClearance: CGFloat = 100

    nonisolated static func topBarSourceChipMaxWidth(barWidth: CGFloat) -> CGFloat {
        max(0, barWidth - topBarChipSideClearance * 2)
    }

    private func topBar(effectsSettled: Bool, landscape: Bool = false) -> some View {
        let button: CGFloat = landscape ? 44 : 40
        return ZStack {
            HStack(spacing: landscape ? 0 : 10) {
                Button { closePlayer() } label: {
                    Image(systemName: "chevron.down")
                        .font(.system(size: 18, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(width: button, height: button)
                        .contentShape(Rectangle())
                }
                .accessibilityLabel("返回")

                Spacer(minLength: 0)
                if landscape {
                    sourceButton(landscape: true)
                    Spacer(minLength: 0)
                }

                if let song = player.currentSong {
                    let isFavorite = library.isFavorite(song)
                    Button { library.toggleFavorite(song) } label: {
                        Image(systemName: isFavorite ? "heart.fill" : "heart")
                            .font(.system(size: 18, weight: .semibold))
                            .foregroundStyle(isFavorite ? Color.pink : .white)
                            .frame(width: button, height: button)
                            .contentShape(Rectangle())
                    }
                    .accessibilityLabel(isFavorite ? "取消收藏" : "收藏")

                    // 展开/收起过渡期间用视觉一致的轻量占位，过渡完成后再构建 UIKit 菜单按钮，避免首帧卡顿。
                    if effectsSettled {
                        moreOptionsMenu(
                            boundSong: song, isFavorite: isFavorite, landscape: landscape, button: button
                        )
                    } else {
                        Image(systemName: "ellipsis")
                            .font(.system(size: 18, weight: .semibold))
                            .foregroundStyle(.white)
                            .frame(width: button, height: button)
                            .accessibilityHidden(true)
                    }
                }
            }
        }
        .overlay(alignment: .center) {
            if !landscape {
                sourceButton(landscape: false)
                    .padding(.horizontal, Self.topBarChipSideClearance)
            }
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder
    private func moreOptionsMenu(
        boundSong: Song, isFavorite: Bool, landscape: Bool, button: CGFloat
    ) -> some View {
        let isXimalaya = boundSong.platform == .ximalaya
        let display = library.displaySong(boundSong)
        let menuState = moreOptionsState(
            boundSong: boundSong, isFavorite: isFavorite, landscape: landscape, button: button,
            isXimalaya: isXimalaya, displayTitle: display.title, displayArtist: display.artist
        )
        let menuActions = moreOptionsActions(
            boundSong: boundSong, isXimalaya: isXimalaya, landscape: landscape
        )
        PlayerMoreOptionsMenuLeaf(state: menuState, actions: menuActions)
            .equatable()
    }

    private func moreOptionsState(
        boundSong: Song, isFavorite: Bool, landscape: Bool, button: CGFloat,
        isXimalaya: Bool, displayTitle: String, displayArtist: String
    ) -> PlayerMoreOptionsState {
        return PlayerMoreOptionsState(
            songID: boundSong.id,
            isFavorite: isFavorite,
            isDisliked: library.isDisliked(boundSong),
            hasPlaylists: !library.playlists.isEmpty,
            downloadedURL: isXimalaya ? nil : player.downloadedFileURL(for: boundSong.id),
            displayTitle: displayTitle,
            displayArtist: displayArtist,
            publicURL: SongShareHelper.publicURL(for: boundSong),
            isShowingLyrics: PlayerMoreOptionsState.showsLyricsInMenu(
                landscape: landscape, portraitShowingLyrics: isShowingLyrics
            ),
            landscapePlayer: landscape,
            isXimalayaAudio: isXimalaya,
            lyricDisplayMode: LyricDisplayMode(rawValue: lyricDisplayModeRaw) ?? .bilingual,
            lyricSourceStatus: player.lyricSourceStatus,
            buttonSize: button,
            accessibilityLabel: "更多选项"
        )
    }

    private func moreOptionsActions(
        boundSong: Song, isXimalaya: Bool, landscape: Bool
    ) -> PlayerMoreOptionsActions {
        return PlayerMoreOptionsActions(
            onToggleFavorite: { library.toggleFavorite(boundSong) },
            onToggleDislike: { library.toggleDislike(boundSong) },
            onShowArtist: { artistDetailSong = boundSong },
            onEditSong: { editing = boundSong },
            onAddToPlaylist: { addingToPlaylist = boundSong },
            onExportDownloaded: isXimalaya ? nil : { exportingAudioFile = ExportedAudioFileItem(url: $0) },
            onSelectDisplayMode: isXimalaya ? nil : { lyricDisplayModeRaw = $0.rawValue },
            onSelectLyricSource: isXimalaya ? nil : {
                player.reloadLyrics(
                    sourceOverride: $0,
                    forSongID: boundSong.id,
                    userInitiated: true
                )
            },
            onShowBiliSubtitles: boundSong.isBiliSubtitleEligible ? { subtitleSong = boundSong } : nil,
            onShowLyricPreferences: isXimalaya ? nil : openPreferences,
            onStartSelectingLines: {
                if isXimalaya {
                    let fullText = player.lyrics.map(\.text).joined(separator: "\n\n")
                    if !fullText.isEmpty {
                        UIPasteboard.general.string = fullText
                        player.showPlayerToast("已复制声音文稿")
                    }
                    return
                }
                if player.lyrics.isEmpty { showLyricsEditor = true }
                else { selectLinesRequest += 1 }
            },
            onEditLyrics: isXimalaya ? nil : { showLyricsEditor = true },
            onSwitchSource: isXimalaya ? nil : { showSourceSwitchSheet = true },
            onShowQuality: { showQualitySheet = true },
            onShowArtwork: { showArtworkPreview = true },
            onImmersive: {
                enterImmersion(landscape: landscape)
            },
            onShowSongWiki: isXimalaya ? nil : { songWikiTarget = boundSong }
        )
    }

    @ViewBuilder
    private func sourceButton(landscape: Bool) -> some View {
        let resolved = player.resolvedSourceName ?? ""
        let source = resolved.isEmpty && landscape ? "音源" : resolved
        if !source.isEmpty {
            Button { showSourceSwitchSheet = true } label: {
                Text(source)
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(Color.white.opacity(0.88))
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .playerDarkLiquidGlassCapsule()
                    .frame(minWidth: landscape ? 44 : nil, minHeight: landscape ? 44 : nil)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel("当前音源 \(source)，点击切换音源")
        }
    }

    private func largeArtwork(size: CGFloat, cornerRadius: CGFloat, opacity: Double) -> some View {
        SongArtworkView(url: displayedCoverURL, size: max(1, size), cornerRadius: cornerRadius)
            .shadow(color: .black.opacity(0.38), radius: 28, y: 14)
            .opacity(opacity)
            .modifier(PlayerCoverOpacityModifier(
                driver: effectiveDriver,
                fallback: activePresentation,
                useDriver: usesOverlayDriver,
                reduceMotion: reduceMotion
            ))
            .transaction { $0.animation = nil }
            .heroAnchor(
                .large,
                cornerRadius: cornerRadius,
                shadowOpacity: 0.38,
                shadowRadius: 28,
                shadowY: 14,
                active: !isCollapsingOrDragging
            )
    }

    private func coverView(size: CGFloat, cornerRadius: CGFloat, opacity: Double) -> some View {
        largeArtwork(size: size, cornerRadius: cornerRadius, opacity: opacity)
            .onTapGesture {
                setShowingLyrics(!isShowingLyrics)
            }
            .onLongPressGesture {
                showArtworkPreview = true
            }
            .accessibilityHint("轻点切换封面与歌词，左滑查看歌词，右滑收起播放器，上滑查看歌词，长按查看封面原图，下滑收起播放器")
    }

    private func identitySection(isCompact: Bool, effectsSettled: Bool) -> some View {
        VStack(spacing: isCompact ? 4 : 6) {
            MarqueeText(
                text: player.currentSong.map { library.displaySong($0).title } ?? "",
                font: isCompact ? .headline.bold() : .title3.bold(),
                alignment: .center,
                isActive: effectsSettled
            )
            .foregroundStyle(.white)

            if let song = player.currentSong {
                let artistText = library.displaySong(song).artist
                HStack(spacing: 8) {
                    if !artistText.isEmpty {
                        Button {
                            artistDetailSong = song
                        } label: {
                            HStack(spacing: 3) {
                                Text(artistText)
                                    .font(isCompact ? .caption : .subheadline)
                                    .foregroundStyle(playerSecondary)
                                    .lineLimit(1)
                                Image(systemName: "chevron.right")
                                    .font(.caption2.weight(.semibold))
                                    .foregroundStyle(Color.white.opacity(0.76))
                            }
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("查看歌手 \(artistText)")
                    }

                    Button { showQualitySheet = true } label: {
                        Text(AudioQuality.from(raw: playQualityRaw).rawValue.uppercased())
                            .font(.caption2.weight(.bold))
                            .foregroundStyle(Color.white.opacity(0.92))
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .playerDarkLiquidGlassCapsule()
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("切换音质")

                    if let moodTag = MoodChorusStore.moodTag(for: song.id, lyrics: player.lyrics) {
                        Text(moodTag)
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(Color.white.opacity(0.86))
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .playerDarkLiquidGlassCapsule(interactive: false)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity)
    }

    private func lyricPreviewButton(isCompact: Bool, effectsSettled: Bool) -> some View {
        CoverLyricPreviewLeaf(
            lines: player.lyrics,
            fontSize: max(13, isCompact ? coverLyricFontSize - 1 : coverLyricFontSize),
            isCompact: isCompact,
            displayMode: LyricDisplayMode(rawValue: lyricDisplayModeRaw) ?? .bilingual,
            isActive: lyricsPhase == .cover && !isImmersive && effectsSettled,
            emptyPlaceholder: player.currentSong?.platform == .ximalaya ? "暂无文稿" : "暂无歌词"
        ) { setShowingLyrics(true) }
    }

    private func transportSection(isCompact: Bool, progressVisible: Bool, effectsSettled: Bool) -> some View {
        VStack(spacing: isCompact ? 12 : 18) {
            if let error = player.errorMessage {
                Text(error).font(.caption).foregroundStyle(.red).lineLimit(2)
            }
            PlayerProgressBarLeaf(isActive: progressVisible)
            controlsSection(isCompact: isCompact, effectsSettled: effectsSettled)
        }
        .zIndex(showPlayModeMenu ? 10 : 0)
    }

    private func controlsSection(isCompact: Bool, effectsSettled: Bool, landscapeHeight: CGFloat? = nil) -> some View {
        let sizeFactor: CGFloat = {
            switch controlSize {
            case .small: return 0.88
            case .medium: return 1.0
            case .large: return 1.12
            }
        }()
        let playFontSize: CGFloat = (isCompact ? 38 : 44) * sizeFactor
        let skipFontSize: CGFloat = (isCompact ? 24 : 28) * sizeFactor
        let playFrame = landscapeHeight ?? (controlSize.playButtonDiameter * (isCompact ? 0.90 : 1.0))
        let skipFrame: CGFloat = landscapeHeight == nil ? controlSize.skipButtonSize : 44
        return HStack(spacing: landscapeHeight == nil ? nil : 0) {
            playModeButton(isCompact: isCompact)
                .background {
                    if effectsSettled {
                        GeometryReader { proxy in
                            Color.clear.preference(
                                key: PlayModeButtonFrameKey.self,
                                value: proxy.frame(in: .named("FullPlayerRoot"))
                            )
                        }
                    }
                }
                .opacity(showPlayModeMenu ? 0 : 1)
                .allowsHitTesting(!showPlayModeMenu)

            Spacer(minLength: landscapeHeight == nil ? nil : 0)

            Button { player.previous() } label: {
                Image(systemName: "backward.fill")
                    .font(.system(size: skipFontSize, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: skipFrame, height: skipFrame)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("上一首")

            Spacer(minLength: landscapeHeight == nil ? nil : 0)

            Button { player.togglePlayPause() } label: {
                Group {
                    if player.isLoading {
                        ProgressView().tint(.white)
                    } else {
                        Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                            .font(.system(size: landscapeHeight == nil ? playFontSize : min(playFontSize, playFrame * 0.75), weight: .bold))
                            .foregroundStyle(.white)
                    }
                }
                .frame(width: playFrame, height: playFrame)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(player.isPlaying ? "暂停" : "播放")

            Spacer(minLength: landscapeHeight == nil ? nil : 0)

            Button { player.next() } label: {
                Image(systemName: "forward.fill")
                    .font(.system(size: skipFontSize, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: skipFrame, height: skipFrame)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("下一首")

            Spacer(minLength: landscapeHeight == nil ? nil : 0)

            Button { showQueueSheet = true } label: {
                Image(systemName: "music.note.list")
                    .font(.system(size: isCompact ? 18 : 20, weight: .medium))
                    .foregroundStyle(Color.white.opacity(0.88))
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("播放队列")
        }
    }

    private func playModeButton(isCompact: Bool) -> some View {
        PlayModeControlButton(
            mode: player.playMode,
            isCompact: isCompact,
            action: handlePlayModeButtonTap
        )
    }

    private var playModePopupCard: some View {
        let orderedModes: [PlayMode] = [.shuffle, .sequence, .repeatOne]
        let policy = PlayModeAnimationPolicy(reduceMotion: reduceMotion)
        return VStack(spacing: 2) {
            ForEach(orderedModes, id: \.self) { mode in
                let selected = player.playMode == mode
                Button {
                    handlePlayModeItemTap(mode)
                } label: {
                    HStack(spacing: 10) {
                        Image(systemName: mode.iconName)
                            .font(.system(size: 15, weight: selected ? .semibold : .regular))
                            .frame(width: 18)
                        Text(mode.label)
                            .font(.subheadline.weight(selected ? .semibold : .regular))
                            .lineLimit(1)
                        Spacer(minLength: 4)
                        if selected {
                            Image(systemName: "checkmark")
                                .font(.system(size: 13, weight: .semibold))
                        }
                    }
                    .foregroundStyle(selected ? Color.white : Color.white.opacity(0.82))
                    .padding(.horizontal, 10)
                    .frame(maxWidth: .infinity, minHeight: 38, maxHeight: 38)
                    .background {
                        if selected {
                            if policy.usesMatchedGeometrySelection {
                                RoundedRectangle(cornerRadius: 10, style: .continuous)
                                    .fill(Color.white.opacity(0.16))
                                    .matchedGeometryEffect(id: "playModeSelection", in: playModeSelectionNamespace)
                            } else {
                                RoundedRectangle(cornerRadius: 10, style: .continuous)
                                    .fill(Color.white.opacity(0.16))
                            }
                        }
                    }
                    .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                }
                .buttonStyle(.plain)
            }
        }
        .animation(policy.selectionCapsuleAnimation, value: player.playMode)
        .padding(6)
        .frame(width: 168)
        .playerDarkLiquidGlass(cornerRadius: 14, interactive: false)
    }

    /// 封面页底栏玻璃胶囊：定时、DLNA 投屏、一起听、加入到歌单（歌词页不含一起听）
    private func bottomGlassCapsule(isCompact: Bool, landscapeHeight: CGFloat? = nil) -> some View {
        let iconSize: CGFloat = isCompact ? 17 : 19
        let minHeight = landscapeHeight ?? max(isCompact ? 42 : 48, controlSize.toolbarButtonSize + (isCompact ? 2 : 6))
        return EchoGlassContainer(spacing: 0) {
            HStack(spacing: 0) {
                ForEach(CoverBottomBarAction.order(forLyrics: false)) { action in
                    switch action {
                    case .sleepTimer:
                        Button { showTimer = true } label: {
                            SleepTimerLabel()
                                .font(.system(size: iconSize, weight: .medium))
                                .lineLimit(1)
                                .minimumScaleFactor(0.72)
                                .padding(.horizontal, 4)
                                .frame(maxWidth: .infinity, minHeight: minHeight)
                                .contentShape(Rectangle())
                        }
                        .accessibilityLabel("定时关闭")

                    case .dlnaCast:
                        Button { showDlnaCastSheet = true } label: {
                            Image(systemName: "tv")
                                .font(.system(size: iconSize, weight: .medium))
                                .frame(maxWidth: .infinity, minHeight: minHeight)
                                .contentShape(Rectangle())
                        }
                        .accessibilityLabel("DLNA 投屏")

                    case .listenTogether:
                        Button { together = true } label: {
                            Image(systemName: "person.2")
                                .font(.system(size: iconSize, weight: .medium))
                                .frame(maxWidth: .infinity, minHeight: minHeight)
                                .contentShape(Rectangle())
                        }
                        .accessibilityLabel("一起听")

                    case .addToPlaylist:
                        Button {
                            if let song = player.currentSong {
                                addingToPlaylist = song
                            }
                        } label: {
                            Image(systemName: "plus")
                                .font(.system(size: iconSize + 1, weight: .medium))
                                .frame(maxWidth: .infinity, minHeight: minHeight)
                                .contentShape(Rectangle())
                        }
                        .disabled(player.currentSong == nil)
                        .accessibilityLabel("加入到歌单")
                    }
                }
            }
            .foregroundStyle(Color.white.opacity(0.92))
            .buttonStyle(.plain)
            .padding(.horizontal, 10)
            .playerDarkLiquidGlassCapsule()
        }
    }

}

@MainActor
struct PlayQueueSheet: View {
    @EnvironmentObject private var library: LibraryStore
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var player: AudioPlayerManager
    @EnvironmentObject private var theme: ThemeManager
    @State private var clearQueueConfirmation = DestructiveConfirmationState<Int>()

    var body: some View {
        NavigationStack {
            List {
                ForEach(songRows(player.queue)) { entry in
                    let song = entry.item
                    HStack {
                        Button { player.play(song: song) } label: {
                            HStack {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(library.displaySong(song).title)
                                        .foregroundStyle(entry.id.index == player.currentIndex ? theme.safeTintColor : .primary)
                                    Text(library.displaySong(song).artist)
                                        .font(.caption).foregroundStyle(.secondary)
                                }.lineLimit(1)
                                Spacer()
                                if entry.id.index == player.currentIndex {
                                    Image(systemName: "waveform").foregroundStyle(theme.safeTintColor)
                                }
                            }.contentShape(Rectangle())
                        }
                        Button { library.toggleFavorite(song) } label: {
                            Image(systemName: library.isFavorite(song) ? "heart.fill" : "heart")
                                .foregroundStyle(library.isFavorite(song) ? Color.pink : Color.primary.opacity(0.82))
                                .frame(width: 44, height: 44)
                        }.accessibilityLabel(library.isFavorite(song) ? "取消收藏" : "收藏")
                    }
                    .buttonStyle(.plain)
                    .id(entry.id)
                }
                .onMove { player.moveQueue(from: $0, to: $1) }
                .onDelete { offsets in
                    player.removeFromQueue(at: offsets)
                }
            }
            .playingSongLocator(in: player.queue, currentID: player.currentSong?.id, currentIndex: player.currentIndex)
            .navigationTitle("播放列表 · \(player.queue.count)")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    EditButton()
                }
                ToolbarItem(placement: .bottomBar) {
                    Button("清空队列，保留当前歌曲", role: .destructive) {
                        clearQueueConfirmation.request(max(0, player.queue.count - 1))
                    }.disabled(player.queue.count < 2)
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("完成") { dismiss() }
                }
            }
            .echoDestructiveConfirmation($clearQueueConfirmation) { removedCount in
                DestructiveConfirmationSpec(
                    title: "清空播放队列？",
                    message: "将移除除当前播放歌曲外的 \(removedCount) 首待播歌曲，队列顺序无法撤销恢复。",
                    confirmTitle: "清空队列"
                )
            } onConfirm: { _ in
                player.clearQueueKeepingCurrent()
            }
        }
        .echoPresentedSemanticReset()
        .presentationDetents([.medium, .large])
    }
}

/// 052 手动/固定音源切换弹窗
@MainActor
private struct SourceSwitchSheet: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var player: AudioPlayerManager
    @EnvironmentObject private var theme: ThemeManager

    private var currentFixed: FixedAudioSource {
        guard let song = player.currentSong else { return .auto }
        return FixedAudioSourceStore.source(for: song)
    }

    var body: some View {
        NavigationStack {
            List {
                Section("当前音源状态") {
                    LabeledContent("当前解析音源", value: player.resolvedSourceName ?? "未解析")
                    LabeledContent("固定音源设置", value: currentFixed.displayName)
                }
                .listRowBackground(PlayerSheetCard())

                Section {
                    ForEach(FixedAudioSource.sheetOrder) { source in
                        Button {
                            guard player.currentSong != nil else { return }
                            player.switchAudioSource(to: source)
                            dismiss()
                        } label: {
                            HStack {
                                Text(source.displayName)
                                    .foregroundStyle(.primary)
                                Spacer()
                                if currentFixed == source {
                                    Image(systemName: "checkmark")
                                        .foregroundStyle(theme.safeTintColor)
                                }
                            }
                        }
                    }
                } header: {
                    Text("选择音源")
                } footer: {
                    Text("切换后会立即清理旧缓存并按所选平台重新解析，同时保留当前播放位置与播放/暂停状态；“本平台直链”仅尝试原平台直链，指定其他平台解析失败时将自动回退并提示原因。选择“自动竞速”可清除固定设置。")
                }
                .listRowBackground(PlayerSheetCard())
            }
            .listStyle(.insetGrouped)
            .navigationTitle("切换音源")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("完成") { dismiss() }
                }
            }
        }
        .playerSheet()
    }
}

/// 当前歌词行文本叶视图：观察 progress 的 currentLyricIndex，
/// FullPlayerView 本体不随歌词行切换/进度失效。
@MainActor
private struct CurrentLyricTextLeaf: View {
    let lines: [LyricLine]
    let displayMode: LyricDisplayMode
    let fontSize: CGFloat
    let isActive: Bool
    var emptyPlaceholder: String = "暂无歌词"
    @EnvironmentObject private var progress: PlaybackProgress

    static func fallbackText(lines: [LyricLine], emptyPlaceholder: String = "暂无歌词") -> String {
        if lines.first?.isSubtitle == true { return "" }
        return lines.first?.text ?? emptyPlaceholder
    }

    var body: some View {
        if let index = progress.currentLyricIndex, lines.indices.contains(index) {
            let line = lines[index]
            let display = line.sweepDisplay(mode: displayMode)
            CurrentLineSweepLeaf(
                line: line,
                nextLineTime: index + 1 < lines.count ? lines[index + 1].time : nil,
                displayText: display.text,
                useWordTimings: display.useWordTimings,
                fontSize: fontSize,
                animationEnabled: isActive,
                centered: true,
                fontWeight: .semibold,
                maxLines: 3
            )
            .frame(maxWidth: .infinity)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(display.text)
        } else {
            Text(Self.fallbackText(lines: lines, emptyPlaceholder: emptyPlaceholder))
                .font(.system(size: fontSize, weight: .semibold))
                .multilineTextAlignment(.center)
                .lineLimit(3)
        }
    }
}

/// 封面页当前歌词预览按钮叶视图（同上，含无障碍标签）。
@MainActor
private struct CoverLyricPreviewLeaf: View {
    let lines: [LyricLine]
    let fontSize: CGFloat
    let isCompact: Bool
    let displayMode: LyricDisplayMode
    let isActive: Bool
    var emptyPlaceholder: String = "暂无歌词"
    let onTap: () -> Void
    @EnvironmentObject private var progress: PlaybackProgress

    var body: some View {
        let index = progress.currentLyricIndex.flatMap { lines.indices.contains($0) ? $0 : nil }
        let display = index.map { lines[$0].sweepDisplay(mode: displayMode) }
        let currentLine = display?.text ?? CurrentLyricTextLeaf.fallbackText(lines: lines, emptyPlaceholder: emptyPlaceholder)
        Button(action: onTap) {
            Group {
                if let index, let display {
                    CurrentLineSweepLeaf(
                        line: lines[index],
                        nextLineTime: index + 1 < lines.count ? lines[index + 1].time : nil,
                        displayText: display.text,
                        useWordTimings: display.useWordTimings,
                        fontSize: fontSize,
                        animationEnabled: isActive,
                        centered: true,
                        fontWeight: .medium,
                        maxLines: isCompact ? 1 : 2,
                        baseAlpha: 0.45,
                        highlightAlpha: 0.96
                    )
                    .accessibilityHidden(true)
                } else {
                    Text(currentLine)
                        .font(.system(size: fontSize, weight: .medium))
                        .foregroundStyle(Color.white.opacity(lines.isEmpty ? 0.52 : 0.86))
                        .lineLimit(isCompact ? 1 : 2)
                        .multilineTextAlignment(.center)
                }
            }
            .frame(maxWidth: .infinity, minHeight: isCompact ? 24 : 34)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("打开歌词页，当前歌词：\(currentLine)")
    }
}
