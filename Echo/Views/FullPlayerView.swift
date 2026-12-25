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

@MainActor
struct FullPlayerView: View {
    var presentation: PlayerPresentation = .settled
    var onCollapseAnchorChange: (HeroAnchorID?) -> Void = { _ in }
    var onInteractiveDismissChanged: ((Double) -> Void)? = nil
    var onInteractiveDismissEnded: ((Bool) -> Void)? = nil
    var onDismiss: (() -> Void)? = nil

    @Environment(\.dismiss) private var dismiss
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @EnvironmentObject private var player: AudioPlayerManager
    @EnvironmentObject private var library: LibraryStore
    @EnvironmentObject private var theme: ThemeManager

    @AppStorage(EchoPlayerStorageKeys.controlSize) private var controlSizeRaw = PlayerControlSize.medium.rawValue
    @AppStorage(EchoPlayerStorageKeys.toolbarPosition) private var toolbarPositionRaw = PlayerToolbarPosition.bottom.rawValue
    @AppStorage(EchoPlayerStorageKeys.keepScreenOn) private var keepScreenOn = false
    @AppStorage(EchoPlayerStorageKeys.coverLyricFontSize) private var coverLyricFontSize: Double = 16
    @AppStorage(EchoPlayerStorageKeys.lyricDisplayMode) private var lyricDisplayModeRaw = LyricDisplayMode.bilingual.rawValue
    @AppStorage(QualitySettings.playQualityKey) private var playQualityRaw = AudioQuality.high.rawValue

    private enum LyricsPhase { case cover, enteringLyrics, lyrics, returningToCover, draggingReturn, draggingEnter }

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

    private typealias CoverDragDirection = PlayerUpperSwipeClassifier.Direction
    private enum EdgeDragDirection { case undecided, exiting, returning, ignored }

    nonisolated static let horizontalCommitProgress: Double = 0.32
    nonisolated static let horizontalCommitVelocity: CGFloat = 450
    // 热区须小于紧凑布局 20pt 水平边距，避免与进度条左端拖动重叠同时触发 seek 与退出。
    private static let edgeSwipeHotZoneWidth: CGFloat = 16

    @GestureState private var coverDragActive = false
    @State private var coverDragDirection: CoverDragDirection = .undecided
    @State private var coverDragTracker = HorizontalDragTracker()

    @GestureState private var edgeDragActive = false
    @State private var edgeDragDirection: EdgeDragDirection = .undecided
    @State private var edgeDragTracker = HorizontalDragTracker()

    @State private var fallbackDismissProgress: Double = 0
    @State private var fallbackDismissing = false

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isImmersive = false
    @State private var lyricsPhase: LyricsPhase = .cover
    @State private var lyricsProgress = 0.0
    @State private var lyricsToken = 0
    @State private var anchors: [HeroAnchorID: HeroCoverFrame] = [:]
    @State private var showQueueSheet = false
    @State private var showQualitySheet = false
    @State private var showSourceSwitchSheet = false
    @State private var showDlnaCastSheet = false
    @State private var showLyricsEditor = false
    @State private var showLyricPreferences = false
    @State private var playModePopup = PlayModePopupTracker()
    @State private var playModeButtonFrame: CGRect?
    @State private var selectLinesRequest = 0
    @State private var lyricsSelectingLines = false
    @State private var playModeMenuCloseTask: Task<Void, Never>?
    @State private var showArtworkPreview = false
    @State private var editing: Song?
    @State private var addingToPlaylist: Song?
    @State private var together = false
    @State private var showTimer = false
    @State private var showArtistDetail = false
    @State private var showSongWiki = false
    @State private var exportingAudioFile: ExportedAudioFileItem?

    private var showPlayModeMenu: Bool { playModePopup.isPresented }

    private var isShowingLyrics: Bool {
        lyricsPhase == .lyrics || lyricsPhase == .enteringLyrics || lyricsPhase == .draggingReturn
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

    /// Returns whether the close actually started.
    @discardableResult
    private func closePlayer() -> Bool {
        guard !activePresentation.isTransitioning,
              !activePresentation.isInteractiveDismiss,
              !lyricsTransitioning else { return false }
        closePlayModeMenu()
        if let onDismiss {
            onDismiss()
        } else {
            dismiss()
        }
        return true
    }

    private func setShowingLyrics(_ show: Bool) {
        guard !isImmersive, !activePresentation.isTransitioning, !activePresentation.isInteractiveDismiss,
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
        guard lyricsInteractive, !activePresentation.isTransitioning else { return }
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
        guard !isImmersive, !activePresentation.isTransitioning else { return }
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
        edgeDragTracker.record(value)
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
        let velocity = edgeDragTracker.freshVelocity(at: value.time)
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
        edgeDragTracker.reset()
    }

    // MARK: - Upper-Area Drag (进度条以上全区：左滑进歌词 / 右滑收起 / 上下滑动)

    /// 进度条以上全区拖动（封面 + 歌名歌手 + 歌词预览 + 空白）：
    /// 20pt 左右边缘排除，方向锁定（横向须 > 纵向 1.4 倍）后左滑跟手进歌词、右滑跟手缩小收起；
    /// 纵向锁定为上滑进歌词 / 下滑收起，不抢顶部按钮、歌手/音质按钮与歌词预览点击。
    private func coverDragChanged(_ value: DragGesture.Value, width: CGFloat, horizontalEnabled: Bool) {
        guard !isImmersive, !activePresentation.isTransitioning else { return }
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
        coverDragTracker.record(value)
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
        let velocity = coverDragTracker.freshVelocity(at: value.time)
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
        coverDragTracker.reset()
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
            withAnimation(.easeOut(duration: 0.14)) {
                _ = playModePopup.autoClose(for: generation)
            }
        }
    }

    private func closePlayModeMenu() {
        playModeMenuCloseTask?.cancel()
        playModeMenuCloseTask = nil
        guard playModePopup.isPresented else { return }
        withAnimation(.easeOut(duration: 0.14)) {
            playModePopup.close()
        }
    }

    private func handlePlayModeButtonTap() {
        EchoHaptics.impact(.light)
        let outcome: (shouldCycle: Bool, generation: UInt64)
        if playModePopup.isPresented {
            outcome = playModePopup.tapButton()
        } else {
            var opened: (shouldCycle: Bool, generation: UInt64) = (false, 0)
            withAnimation(.easeOut(duration: 0.18)) {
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

    // GeometryReader 原点是安全区左上角。只有背景和裁剪面向外延伸，控件维持原坐标。
    nonisolated static func surfaceFrame(contentSize: CGSize, insets: EdgeInsets) -> CGRect {
        CGRect(
            x: -insets.leading, y: -insets.top,
            width: contentSize.width + insets.leading + insets.trailing,
            height: contentSize.height + insets.top + insets.bottom
        )
    }

    var body: some View {
        GeometryReader { geometry in
            let insets = geometry.safeAreaInsets
            let surface = Self.surfaceFrame(contentSize: geometry.size, insets: insets)
            let isCompact = geometry.size.height < 720
            let isLandscape = horizontalSizeClass == .regular
                || geometry.size.width > 700
                || (geometry.size.width > geometry.size.height && geometry.size.width >= 560)
            let currentPresentation = activePresentation
            let effectsSettled = !currentPresentation.isTransitioning && !currentPresentation.isInteractiveDismiss

            // 整屏卡片包含顶部/底部安全区，clipShape 位于整屏容器上，打开与收起均无顶部安全区空缺。
            ZStack {
                PlayerCoverBackgroundLayer(
                    coverURL: displayedCoverURL,
                    fallbackColors: playerBackgroundColors,
                    effectsSettled: effectsSettled
                )
                .frame(width: surface.width, height: surface.height)
                .opacity(currentPresentation.backgroundOpacity)

                ZStack {
                    AnimatableProgressReader(progress: lyricsProgress) { interpolated in
                        // 弹簧逻辑完成后直接使用端点，避免接管时仍有残余透明度。
                        let p = lyricsTransitioning ? interpolated : lyricsProgress
                        if isImmersive {
                            immersiveLayout(size: geometry.size)
                                .transition(.opacity)
                        } else if isLandscape {
                            landscapeLayout(size: geometry.size, isCompact: isCompact, progress: p, effectsSettled: effectsSettled)
                        } else {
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
                                VStack(alignment: .leading, spacing: 8) {
                                    playModePopupCard
                                        .transition(.scale(scale: 0.88, anchor: .bottomLeading).combined(with: .opacity))
                                    playModeButton(isCompact: isCompact)
                                }
                                .padding(.leading, max(12, min(btnFrame.minX, max(12, geometry.size.width - 180))))
                                .padding(.bottom, max(0, geometry.size.height - btnFrame.maxY))
                            }
                        }
                        .frame(width: geometry.size.width, height: geometry.size.height, alignment: .bottomLeading)
                        .zIndex(50)
                    }
                }
                .frame(width: geometry.size.width, height: geometry.size.height)
                .padding(.top, insets.top)
                .padding(.bottom, insets.bottom)
                .padding(.leading, insets.leading)
                .padding(.trailing, insets.trailing)
            }
            .frame(width: surface.width, height: surface.height)
            .clipShape(RoundedRectangle(cornerRadius: currentPresentation.surfaceCornerRadius, style: .continuous))
            .scaleEffect(currentPresentation.surfaceScale, anchor: .bottom)
            .offset(y: currentPresentation.surfaceOffsetY)
            .position(x: surface.midX, y: surface.midY)
            .contentShape(Rectangle())
            .onPreferenceChange(HeroAnchorKey.self) { updated in
                // 满屏展开时封面坐标已稳定。跟手缩放期间不能用变换后的值覆盖起点。
                if !currentPresentation.isInteractiveDismiss && currentPresentation.surfaceScale == 1 && !lyricsTransitioning {
                    anchors = updated
                }
            }
            .onPreferenceChange(PlayModeButtonFrameKey.self) { frame in
                if let frame, !frame.isEmpty {
                    playModeButtonFrame = frame
                }
            }
            .onChange(of: isShowingLyrics && !isLandscape && !isImmersive, initial: true) { _, inLyrics in
                // 59a8e7e 重设计后的歌词页顶栏无常驻小封面，直接收起播放器时走平滑整体缩小过渡，
                // 不从歌词标题处凭空弹出封面浮层。
                onCollapseAnchorChange(inLyrics ? nil : .large)
            }
            .foregroundStyle(playerForeground)
            .simultaneousGesture(
                DragGesture(minimumDistance: 12, coordinateSpace: .local)
                    .updating($edgeDragActive) { _, active, _ in active = true }
                    .onChanged { value in
                        guard !isLandscape else { return }
                        edgeDragChanged(value, width: geometry.size.width)
                    }
                    .onEnded { value in
                        edgeDragEnded(value, width: geometry.size.width)
                    }
            )
            .onChange(of: edgeDragActive) { _, active in
                if !active { edgeDragCancelled() }
            }
            .simultaneousGesture(
                DragGesture(minimumDistance: 32).onEnded { gesture in
                    // 竖屏上半区已由方向锁处理，避免全屏手势重复提交或抢进度条。
                    guard isLandscape || isImmersive, lyricsPhase == .cover,
                          edgeDragDirection != .exiting,
                          coverDragDirection == .undecided || coverDragDirection == .ignored,
                          !currentPresentation.isInteractiveDismiss else { return }
                    let dx = gesture.translation.width
                    let dy = gesture.translation.height
                    if dy > 90 && dy > abs(dx) * 1.2 {
                        closePlayer()
                    }
                }
            )
        }
        .coordinateSpace(name: "FullPlayerRoot")
        .fullScreenCover(isPresented: $showArtworkPreview) {
            ArtworkPreviewSheet(
                url: displayedCoverURL,
                title: player.currentSong.map { library.displaySong($0).title } ?? "专辑封面"
            )
        }
        .sheet(isPresented: $showTimer) { SleepTimerSheet() }
        .sheet(item: $editing) { TrackEditor(song: $0) }
        .sheet(item: $addingToPlaylist) { PlaylistInsertPreviewSheet(song: $0) }
        .sheet(isPresented: $showQueueSheet) { PlayQueueSheet() }
        .sheet(isPresented: $showQualitySheet) { QualityQuickSheet() }
        .sheet(isPresented: $showSourceSwitchSheet) { SourceSwitchSheet() }
        .sheet(isPresented: $showDlnaCastSheet) { DlnaCastView() }
        .sheet(isPresented: $showLyricsEditor) { LyricsEditorSheet() }
        .sheet(isPresented: $together) {
            NavigationStack { ListenTogetherView(fromPlayer: true) }
                .echoPresentedSemanticReset()
        }
        .sheet(item: $exportingAudioFile) { item in
            EchoFileExportSheet(url: item.url)
        }
        .sheet(isPresented: $showArtistDetail) {
            if let song = player.currentSong {
                let display = library.displaySong(song)
                NavigationStack {
                    ArtistDetailView(
                        platform: song.platform,
                        artistId: song.artistId,
                        name: display.artist,
                        initialSongs: [song]
                    )
                    .dismissOnSelection { showArtistDetail = false }
                    .toolbar {
                        ToolbarItem(placement: .topBarTrailing) {
                            Button("完成") { showArtistDetail = false }
                        }
                    }
                }
                .echoPresentedSemanticReset()
            }
        }
        .sheet(isPresented: $showSongWiki) {
            if let song = player.currentSong {
                SongWikiSheet(song: song)
                    .dismissOnSelection { showSongWiki = false }
            }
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
        .onChange(of: isImmersive) { _, immersive in
            if immersive { closePlayModeMenu() }
        }
        .onChange(of: keepScreenOn) { _, newValue in
            UIApplication.shared.isIdleTimerDisabled = newValue
        }
        .onDisappear {
            fallbackDismissProgress = 0
            fallbackDismissing = false
            resetCoverDrag()
            resetEdgeDrag()
            playModeMenuCloseTask?.cancel()
            playModeMenuCloseTask = nil
            playModePopup.close()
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
                coverOpacity: transition.coverOpacity * activePresentation.coverOpacity,
                chrome: transition.coverChromeOpacity * activePresentation.chromeOpacity,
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
                    chrome: transition.lyricsChromeOpacity * activePresentation.chromeOpacity,
                    content: transition.lyricsContentOpacity * activePresentation.chromeOpacity,
                    offset: transition.lyricsContentOffsetY
                )
            }

            if transition.useHeroCover, let large = largeAnchor, let small = lyricsTarget {
                HeroCoverOverlay(
                    url: displayedCoverURL,
                    from: large,
                    to: small,
                    progress: p,
                    opacity: transition.heroCoverOpacity * activePresentation.backgroundOpacity
                )
            }
        }
    }

    private func lyricsLayout(
        size: CGSize, isCompact: Bool, landscape: Bool, coverOpacity: Double,
        chrome: Double, content: Double, offset: CGFloat
    ) -> some View {
        LyricsView(
            embedded: true,
            isCompact: isCompact,
            coverOpacity: coverOpacity,
            headerOpacity: chrome,
            contentOpacity: content,
            contentOffsetY: offset + (landscape ? 0 : activePresentation.chromeOffsetY),
            bottomOpacity: chrome,
            bottomOffsetY: activePresentation.chromeOffsetY,
            showsHeader: !landscape,
            showsBottom: !landscape,
            isActive: isShowingLyrics,
            onReturnDragChanged: { dx in
                guard edgeDragDirection != .returning else { return }
                dragReturn(dx: dx, width: size.width)
            },
            onReturnDragEnded: { dx, velocity in
                guard edgeDragDirection != .returning else { return }
                endReturn(dx: dx, velocity: velocity, width: size.width)
            },
            selectLinesRequest: selectLinesRequest,
            onSelectingLinesChange: { lyricsSelectingLines = $0 },
            onBackToCover: { setShowingLyrics(false) },
            onDismissPlayer: { _ = closePlayer() },
            onShowTimer: { showTimer = true },
            onShowDlnaCast: { showDlnaCastSheet = true },
            onShowAddToPlaylist: { addingToPlaylist = player.currentSong },
            onShowQueue: { showQueueSheet = true },
            onShowQuality: { showQualitySheet = true },
            onShowArtist: { showArtistDetail = true },
            onShowSongWiki: { showSongWiki = true },
            onShowArtwork: { showArtworkPreview = true },
            onEditSong: { editing = player.currentSong },
            onShowSourceSwitch: { showSourceSwitchSheet = true },
            onImmersive: {
                withAnimation(.easeInOut(duration: 0.25)) { isImmersive = true }
            }
        )
        .allowsHitTesting(lyricsInteractive)
        .accessibilityHidden(!lyricsInteractive)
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
            size.width - (isCompact ? 64 : 48),
            max(160, size.height * (isCompact ? 0.34 : 0.42))
        )
        return VStack(spacing: isCompact ? 10 : 14) {
            topBar(effectsSettled: effectsSettled)
                .padding(.horizontal, horizontalPad)
                .opacity(chrome)

            // 拖动达到阈值后禁用子按钮，手势本身挂在禁用范围之外。
            // 进度条以上全区容器（封面 + 歌名歌手 + 歌词预览 + 左右/上下空白）统一承接滑动手势，
            // 排除左右 20pt 边缘，minimumDistance 20pt 不抢按钮与歌词预览点击。
            VStack(spacing: isCompact ? 10 : 14) {
                Spacer(minLength: isCompact ? 4 : 8)
                coverView(
                    size: coverSize,
                    cornerRadius: isCompact ? 20 : 26,
                    opacity: coverOpacity,
                    containerWidth: size.width,
                    attachGestureOnCover: false
                )
                .scaleEffect(coverScale)
                .offset(y: coverOffsetY)
                if toolbarPosition == .belowCover {
                    bottomGlassCapsule(isCompact: isCompact)
                        .padding(.horizontal, horizontalPad)
                        .opacity(chrome).offset(y: activePresentation.chromeOffsetY)
                }
                Spacer(minLength: isCompact ? 2 : 6)
                identitySection(isCompact: isCompact)
                    .padding(.horizontal, horizontalPad)
                    .opacity(chrome).offset(y: activePresentation.chromeOffsetY)
                lyricPreviewButton(isCompact: isCompact)
                    .padding(.horizontal, horizontalPad)
                    .opacity(chrome).offset(y: activePresentation.chromeOffsetY)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .contentShape(Rectangle())
            .disabled(coverDragActive)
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

            transportSection(isCompact: isCompact, progressVisible: chrome > 0)
                .padding(.horizontal, horizontalPad)
                .opacity(chrome).offset(y: activePresentation.chromeOffsetY)
            if toolbarPosition == .bottom {
                bottomGlassCapsule(isCompact: isCompact)
                    .padding(.horizontal, horizontalPad)
                    .opacity(chrome).offset(y: activePresentation.chromeOffsetY)
            }
        }
        .padding(.top, isCompact ? 4 : 8)
        .padding(.bottom, isCompact ? 10 : 16)
    }

    /// 003 / 041 横屏双栏布局（左封面、右信息与控制，无视频）
    private func landscapeLayout(size: CGSize, isCompact: Bool, progress p: Double, effectsSettled: Bool) -> some View {
        let coverSize = min(size.height - 96, size.width * 0.36)
        return VStack(spacing: 8) {
            topBar(effectsSettled: effectsSettled).opacity(activePresentation.chromeOpacity)
                .allowsHitTesting(!lyricsTransitioning)
            HStack(spacing: 28) {
                VStack(spacing: 12) {
                    coverView(
                        size: max(120, coverSize),
                        cornerRadius: 22,
                        opacity: activePresentation.coverOpacity,
                        containerWidth: size.width,
                        attachGestureOnCover: true
                    )
                }
                .frame(maxWidth: size.width * 0.42)
                .allowsHitTesting(!lyricsTransitioning)

                VStack(spacing: 12) {
                    ZStack(alignment: .top) {
                        VStack(spacing: 12) {
                            identitySection(isCompact: isCompact)
                            lyricPreviewButton(isCompact: isCompact)
                            Spacer(minLength: 0)
                        }
                        .opacity(1 - p)
                        .allowsHitTesting(lyricsPhase == .cover)
                        .accessibilityHidden(lyricsPhase != .cover)

                        if lyricsPhase != .cover || p > 0.001 {
                            HStack(alignment: .top, spacing: 8) {
                                Button { setShowingLyrics(false) } label: {
                                    Image(systemName: "chevron.left")
                                        .frame(width: 40, height: 40)
                                        .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel("返回封面")
                                .opacity(p)

                                GeometryReader { column in
                                    lyricsLayout(
                                        size: column.size, isCompact: isCompact, landscape: true,
                                        coverOpacity: 0, chrome: p, content: p, offset: 0
                                    )
                                }
                            }
                            .allowsHitTesting(lyricsInteractive)
                            .accessibilityHidden(!lyricsInteractive)
                        }
                    }
                    transportSection(isCompact: isCompact, progressVisible: activePresentation.chromeOpacity > 0)
                    bottomGlassCapsule(isCompact: isCompact, lyrics: isShowingLyrics)
                }
                .frame(maxWidth: .infinity)
                .opacity(activePresentation.chromeOpacity)
                .offset(y: activePresentation.chromeOffsetY)
            }
            .frame(maxHeight: .infinity)
        }
        .padding(.horizontal, 24)
        .padding(.bottom, 10)
    }

    /// 041 沉浸模式：隐藏控件，仅留封面与当前歌词预览，点击任意处恢复
    private func immersiveLayout(size: CGSize) -> some View {
        let coverSize = min(size.width - 64, size.height * 0.48)
        return VStack(spacing: 28) {
            Spacer()
            largeArtwork(size: max(160, coverSize), cornerRadius: 28, opacity: activePresentation.coverOpacity)
            CurrentLyricTextLeaf(lines: player.lyrics)
                .font(.system(size: coverLyricFontSize + 2, weight: .semibold))
                .multilineTextAlignment(.center)
                .lineLimit(3)
                .padding(.horizontal, 28)
                .opacity(activePresentation.chromeOpacity).offset(y: activePresentation.chromeOffsetY)
            Text("轻点任意处退出沉浸")
                .font(.caption)
                .foregroundStyle(playerSecondary)
                .opacity(activePresentation.chromeOpacity).offset(y: activePresentation.chromeOffsetY)
            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .contentShape(Rectangle())
        .onTapGesture {
            withAnimation(.easeInOut(duration: 0.25)) {
                isImmersive = false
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

    private func topBar(effectsSettled: Bool) -> some View {
        ZStack {
            HStack(spacing: 10) {
                Button { closePlayer() } label: {
                    Image(systemName: "chevron.down")
                        .font(.system(size: 18, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(width: 40, height: 40)
                        .contentShape(Rectangle())
                }
                .accessibilityLabel("返回")

                Spacer(minLength: 0)

                if let song = player.currentSong {
                    let isFavorite = library.isFavorite(song)
                    Button { library.toggleFavorite(song) } label: {
                        Image(systemName: isFavorite ? "heart.fill" : "heart")
                            .font(.system(size: 18, weight: .semibold))
                            .foregroundStyle(isFavorite ? Color.pink : .white)
                            .frame(width: 40, height: 40)
                            .contentShape(Rectangle())
                    }
                    .accessibilityLabel(isFavorite ? "取消收藏" : "收藏")

                    // 展开/收起过渡期间用视觉一致的轻量占位，过渡完成后再构建 Menu，避免首帧卡顿。
                    if effectsSettled {
                        // Equatable 叶子：与歌词态共用稳定快照，不订阅 DownloadStore/无易变字段，
                        // 异步歌词/音质/来源更新不重建打开中的菜单、不回顶。
                        let display = library.displaySong(song)
                        let menuState = PlayerMoreOptionsState(
                            songID: song.id,
                            isFavorite: isFavorite,
                            isDisliked: library.isDisliked(song),
                            hasPlaylists: !library.playlists.isEmpty,
                            downloadedURL: player.downloadedFileURL(for: song.id),
                            displayTitle: display.title,
                            displayArtist: display.artist,
                            publicURL: SongShareHelper.publicURL(for: song),
                            isShowingLyrics: isShowingLyrics,
                            lyricDisplayMode: LyricDisplayMode(rawValue: lyricDisplayModeRaw) ?? .bilingual,
                            buttonSize: 40,
                            accessibilityLabel: "更多选项"
                        )
                        let menuActions = PlayerMoreOptionsActions(
                            onToggleFavorite: { library.toggleFavorite(song) },
                            onToggleDislike: { library.toggleDislike(song) },
                            onShowArtist: { showArtistDetail = true },
                            onEditSong: { editing = song },
                            onAddToPlaylist: { addingToPlaylist = song },
                            onExportDownloaded: { exportingAudioFile = ExportedAudioFileItem(url: $0) },
                            onSelectDisplayMode: { lyricDisplayModeRaw = $0.rawValue },
                            onSelectLyricSource: { player.reloadLyrics(sourceOverride: $0) },
                            onShowLyricPreferences: { showLyricPreferences = true },
                            onStartSelectingLines: {
                                if player.lyrics.isEmpty { showLyricsEditor = true }
                                else { selectLinesRequest += 1 }
                            },
                            onEditLyrics: { showLyricsEditor = true },
                            onSwitchSource: { showSourceSwitchSheet = true },
                            onShowQuality: { showQualitySheet = true },
                            onShowArtwork: { showArtworkPreview = true },
                            onImmersive: {
                                withAnimation(.easeInOut(duration: 0.25)) { isImmersive = true }
                            },
                            onShowSongWiki: { showSongWiki = true }
                        )
                        PlayerMoreOptionsMenuLeaf(state: menuState, actions: menuActions)
                            .equatable()
                            .popover(isPresented: $showLyricPreferences, arrowEdge: .top) {
                                LyricQuickPreferencesPopover()
                                    .presentationCompactAdaptation(.popover)
                            }
                    } else {
                        Image(systemName: "ellipsis")
                            .font(.system(size: 18, weight: .semibold))
                            .foregroundStyle(.white)
                            .frame(width: 40, height: 40)
                            .accessibilityHidden(true)
                    }
                }
            }
        }
        .overlay(alignment: .center) {
            if let source = player.resolvedSourceName, !source.isEmpty {
                Button { showSourceSwitchSheet = true } label: {
                    Text(source)
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(Color.white.opacity(0.88))
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .playerDarkLiquidGlassCapsule()
                }
                .accessibilityLabel("当前音源 \(source)，点击切换音源")
                .padding(.horizontal, Self.topBarChipSideClearance)
            }
        }
        .buttonStyle(.plain)
    }

    private func largeArtwork(size: CGFloat, cornerRadius: CGFloat, opacity: Double) -> some View {
        SongArtworkView(url: displayedCoverURL, size: max(1, size), cornerRadius: cornerRadius)
            .shadow(color: .black.opacity(0.38), radius: 28, y: 14)
            .opacity(opacity)
            .transaction { $0.animation = nil }
            .heroAnchor(.large, cornerRadius: cornerRadius, shadowOpacity: 0.38, shadowRadius: 28, shadowY: 14)
    }

    @ViewBuilder
    private func coverView(
        size: CGFloat, cornerRadius: CGFloat, opacity: Double,
        containerWidth: CGFloat, attachGestureOnCover: Bool
    ) -> some View {
        let base = largeArtwork(size: size, cornerRadius: cornerRadius, opacity: opacity)
            .onTapGesture {
                setShowingLyrics(!isShowingLyrics)
            }
            .onLongPressGesture {
                showArtworkPreview = true
            }
            .accessibilityHint("轻点切换封面与歌词，左滑查看歌词，右滑收起播放器，上滑查看歌词，长按查看封面原图，下滑收起播放器")

        if attachGestureOnCover {
            // 横屏保留封面纵向手势，禁用横向滑动（与原设计一致）。
            base
                .simultaneousGesture(
                    DragGesture(minimumDistance: PlayerUpperSwipeClassifier.minimumDistance, coordinateSpace: .named("FullPlayerRoot"))
                        .updating($coverDragActive) { _, active, _ in active = true }
                        .onChanged { value in
                            coverDragChanged(value, width: containerWidth, horizontalEnabled: false)
                        }
                        .onEnded { value in
                            coverDragEnded(value, width: containerWidth)
                        }
                )
                .onChange(of: coverDragActive) { _, active in
                    if !active { coverDragCancelled() }
                }
        } else {
            base
        }
    }

    private func identitySection(isCompact: Bool) -> some View {
        VStack(spacing: isCompact ? 4 : 6) {
            MarqueeText(
                text: player.currentSong.map { library.displaySong($0).title } ?? "",
                font: isCompact ? .headline.bold() : .title3.bold(),
                alignment: .center
            )
            .foregroundStyle(.white)

            if let song = player.currentSong {
                let artistText = library.displaySong(song).artist
                HStack(spacing: 8) {
                    if !artistText.isEmpty {
                        Button {
                            showArtistDetail = true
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

    private func lyricPreviewButton(isCompact: Bool) -> some View {
        CoverLyricPreviewLeaf(
            lines: player.lyrics,
            fontSize: max(13, isCompact ? coverLyricFontSize - 1 : coverLyricFontSize),
            isCompact: isCompact
        ) { setShowingLyrics(true) }
    }

    private func transportSection(isCompact: Bool, progressVisible: Bool) -> some View {
        VStack(spacing: isCompact ? 12 : 18) {
            if let error = player.errorMessage {
                Text(error).font(.caption).foregroundStyle(.red).lineLimit(2)
            }
            PlayerProgressBarLeaf(isActive: progressVisible)
            controlsSection(isCompact: isCompact)
        }
        .zIndex(showPlayModeMenu ? 10 : 0)
    }

    private func controlsSection(isCompact: Bool) -> some View {
        let sizeFactor: CGFloat = {
            switch controlSize {
            case .small: return 0.88
            case .medium: return 1.0
            case .large: return 1.12
            }
        }()
        let playFontSize: CGFloat = (isCompact ? 38 : 44) * sizeFactor
        let skipFontSize: CGFloat = (isCompact ? 24 : 28) * sizeFactor
        let playFrame = controlSize.playButtonDiameter * (isCompact ? 0.90 : 1.0)
        let skipFrame = controlSize.skipButtonSize
        return HStack {
            playModeButton(isCompact: isCompact)
                .background {
                    GeometryReader { proxy in
                        Color.clear.preference(
                            key: PlayModeButtonFrameKey.self,
                            value: proxy.frame(in: .named("FullPlayerRoot"))
                        )
                    }
                }
                .opacity(showPlayModeMenu ? 0 : 1)
                .allowsHitTesting(!showPlayModeMenu)

            Spacer()

            Button { player.previous() } label: {
                Image(systemName: "backward.fill")
                    .font(.system(size: skipFontSize, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: skipFrame, height: skipFrame)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("上一首")

            Spacer()

            Button { player.togglePlayPause() } label: {
                Group {
                    if player.isLoading {
                        ProgressView().tint(.white)
                    } else {
                        Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                            .font(.system(size: playFontSize, weight: .bold))
                            .foregroundStyle(.white)
                    }
                }
                .frame(width: playFrame, height: playFrame)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(player.isPlaying ? "暂停" : "播放")

            Spacer()

            Button { player.next() } label: {
                Image(systemName: "forward.fill")
                    .font(.system(size: skipFontSize, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: skipFrame, height: skipFrame)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("下一首")

            Spacer()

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
        Button { handlePlayModeButtonTap() } label: {
            Image(systemName: player.playMode.iconName)
                .font(.system(size: isCompact ? 18 : 20, weight: .medium))
                .foregroundStyle(player.playMode == .sequence ? Color.white.opacity(0.88) : Color.white)
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(player.playMode.label)
    }

    private var playModePopupCard: some View {
        let orderedModes: [PlayMode] = [.shuffle, .sequence, .repeatOne]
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
                    .background(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .fill(selected ? Color.white.opacity(0.16) : Color.clear)
                    )
                    .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                }
                .buttonStyle(.plain)
            }
        }
        .padding(6)
        .frame(width: 168)
        .playerDarkLiquidGlass(cornerRadius: 14, interactive: false)
    }

    /// 封面页底栏玻璃胶囊：定时、DLNA 投屏、加入到歌单、一起听（音源切换在顶部音源 chip 与省略号菜单）
    private func bottomGlassCapsule(isCompact: Bool, lyrics: Bool = false) -> some View {
        let iconSize: CGFloat = isCompact ? 17 : 19
        let minHeight = max(isCompact ? 42 : 48, controlSize.toolbarButtonSize + (isCompact ? 2 : 6))
        return EchoGlassContainer(spacing: 0) {
            HStack(spacing: 0) {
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

                Button { showDlnaCastSheet = true } label: {
                    Image(systemName: "tv")
                        .font(.system(size: iconSize, weight: .medium))
                        .frame(maxWidth: .infinity, minHeight: minHeight)
                        .contentShape(Rectangle())
                }
                .accessibilityLabel("DLNA 投屏")

                if !lyrics {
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

                    Button { together = true } label: {
                        Image(systemName: "person.2")
                            .font(.system(size: iconSize, weight: .medium))
                            .frame(maxWidth: .infinity, minHeight: minHeight)
                            .contentShape(Rectangle())
                    }
                    .accessibilityLabel("一起听")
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

    var body: some View {
        NavigationStack {
            List {
                ForEach(player.queue) { song in
                    HStack {
                        Button { player.play(song: song) } label: {
                            HStack {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(library.displaySong(song).title)
                                        .foregroundStyle(song.id == player.currentSong?.id ? theme.accentColor : .primary)
                                    Text(library.displaySong(song).artist)
                                        .font(.caption).foregroundStyle(.secondary)
                                }.lineLimit(1)
                                Spacer()
                                if song.id == player.currentSong?.id {
                                    Image(systemName: "waveform").foregroundStyle(theme.accentColor)
                                }
                            }.contentShape(Rectangle())
                        }
                        Button { library.toggleFavorite(song) } label: {
                            Image(systemName: library.isFavorite(song) ? "heart.fill" : "heart")
                                .foregroundStyle(library.isFavorite(song) ? Color.pink : Color.secondary)
                                .frame(width: 44, height: 44)
                        }.accessibilityLabel(library.isFavorite(song) ? "取消收藏" : "收藏")
                    }.buttonStyle(.plain)
                }
                .onMove { player.moveQueue(from: $0, to: $1) }
                .onDelete { offsets in
                    player.removeFromQueue(at: offsets)
                }
            }
            .navigationTitle("播放列表 · \(player.queue.count)")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    EditButton()
                }
                ToolbarItem(placement: .bottomBar) {
                    Button("清空队列，保留当前歌曲", role: .destructive) {
                        player.clearQueueKeepingCurrent()
                    }.disabled(player.queue.count < 2)
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("完成") { dismiss() }
                }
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

                Section {
                    ForEach(FixedAudioSource.sheetOrder) { source in
                        Button {
                            guard let song = player.currentSong else { return }
                            FixedAudioSourceStore.set(source, for: song)
                            player.replayCurrentSong(bypassCache: true, preservePosition: true)
                            dismiss()
                        } label: {
                            HStack {
                                Text(source.displayName)
                                    .foregroundStyle(.primary)
                                Spacer()
                                if currentFixed == source {
                                    Image(systemName: "checkmark")
                                        .foregroundStyle(theme.accentColor)
                                }
                            }
                        }
                    }
                } header: {
                    Text("选择音源")
                } footer: {
                    Text("按歌名与歌手记住固定音源；“本平台直链”仅尝试原平台直链，指定其他平台解析失败时将自动回退至常规竞速。选择“自动竞速”可清除固定设置。")
                }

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
        .echoPresentedSemanticReset()
        .presentationDetents([.medium, .large])
    }
}

/// 当前歌词行文本叶视图：观察 progress 的 currentLyricIndex，
/// FullPlayerView 本体不随歌词行切换/进度失效。
@MainActor
private struct CurrentLyricTextLeaf: View {
    let lines: [LyricLine]
    @EnvironmentObject private var progress: PlaybackProgress

    static func text(lines: [LyricLine], index: Int?) -> String {
        if let index, lines.indices.contains(index) {
            return lines[index].text
        }
        return lines.first?.text ?? "暂无歌词"
    }

    var body: some View {
        Text(Self.text(lines: lines, index: progress.currentLyricIndex))
    }
}

/// 封面页当前歌词预览按钮叶视图（同上，含无障碍标签）。
@MainActor
private struct CoverLyricPreviewLeaf: View {
    let lines: [LyricLine]
    let fontSize: CGFloat
    let isCompact: Bool
    let onTap: () -> Void
    @EnvironmentObject private var progress: PlaybackProgress

    var body: some View {
        let currentLine = CurrentLyricTextLeaf.text(lines: lines, index: progress.currentLyricIndex)
        Button(action: onTap) {
            Text(currentLine)
                .font(.system(size: fontSize, weight: .medium))
                .foregroundStyle(Color.white.opacity(lines.isEmpty ? 0.52 : 0.86))
                .lineLimit(isCompact ? 1 : 2)
                .multilineTextAlignment(.center)
                .frame(maxWidth: .infinity, minHeight: isCompact ? 24 : 34)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("打开歌词页，当前歌词：\(currentLine)")
    }
}
