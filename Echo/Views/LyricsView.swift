import CoreText
import QuartzCore
import SwiftUI
import UIKit

@MainActor
struct LyricsView: View {
    var embedded: Bool = false
    var isCompact: Bool = false
    var coverOpacity: Double = 1
    var headerOpacity: Double = 1
    var contentOpacity: Double = 1
    var contentOffsetY: CGFloat = 0
    var bottomOpacity: Double = 1
    var bottomOffsetY: CGFloat = 0
    var showsHeader = true
    var showsBottom = true
    var centered = false
    var isActive = true
    var onImmersiveBlankTap: (() -> Void)? = nil
    var onReturnDragChanged: ((CGFloat) -> Void)? = nil
    var onReturnDragEnded: ((CGFloat, CGFloat) -> Void)? = nil
    var selectLinesRequest: Int = 0
    var onSelectingLinesChange: ((Bool) -> Void)? = nil
    var onBackToCover: (() -> Void)? = nil
    var onDismissPlayer: (() -> Void)? = nil
    var onShowTimer: (() -> Void)? = nil
    var onShowAddToPlaylist: ((Song) -> Void)? = nil
    var onShowQueue: (() -> Void)? = nil
    var onShowQuality: (() -> Void)? = nil
    var onShowArtist: ((Song) -> Void)? = nil
    var onShowSongWiki: ((Song) -> Void)? = nil
    var onShowArtwork: (() -> Void)? = nil
    var onEditSong: ((Song) -> Void)? = nil
    var onShowSourceSwitch: (() -> Void)? = nil
    var preferencesOpen = false
    var onShowLyricPreferences: (() -> Void)? = nil
    var onImmersive: (() -> Void)? = nil

    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var player: AudioPlayerManager
    @EnvironmentObject private var library: LibraryStore
    @EnvironmentObject private var theme: ThemeManager

    @AppStorage(EchoPlayerStorageKeys.lyricDisplayMode) private var displayModeRaw = LyricDisplayMode.bilingual.rawValue
    @AppStorage(EchoPlayerStorageKeys.pageLyricFontSize) private var pageFontSize: Double = 24
    @AppStorage(EchoPlayerStorageKeys.translationFontSize) private var translationFontSize: Double = 15
    @AppStorage(EchoPlayerStorageKeys.inactiveLyricBlurEnabled) private var inactiveBlurEnabled = false
    @AppStorage(EchoPlayerStorageKeys.inactiveLyricBlurRadius) private var inactiveBlurRadius: Double = 1.6
    @AppStorage(EchoPlayerStorageKeys.lyricsHapticsEnabled) private var hapticsEnabled = true

    private enum DragDirection { case undecided, returning, ignored }
    @GestureState private var dragActive = false
    @GestureState private var verticalDragActive = false
    @State private var direction: DragDirection = .undecided
    @State private var lastSample: DragGesture.Value?
    @State private var velocityX: CGFloat = 0
    @State private var isManualDragging = false
    @State private var isManualScrolling = false
    @State private var manualHoldIndex: Int?
    @State private var manualScrollGraceTask: Task<Void, Never>?
    @State private var lastSelectionHaptic: TimeInterval?
    @State private var suppressLineTapUntil = Date.distantPast
    @State private var isSelectingLines = false
    @State private var selectedLineIds = Set<Int>()
    @State private var showShareSheet = false
    @State private var subtitleSong: Song?
    @State private var showEditorSheet = false
    @State private var showLocalLyricPreferences = false
    @State private var showLocalTimerSheet = false
    @State private var showLocalQueueSheet = false
    @State private var localAddingToPlaylist: Song?
    @State private var exportingAudioFile: ExportedAudioFileItem?

    private var isXimalayaAudio: Bool {
        player.currentSong?.platform == .ximalaya
    }

    private var displayMode: LyricDisplayMode {
        LyricDisplayMode(rawValue: displayModeRaw) ?? .bilingual
    }

    private var selectedLines: [LyricLine] {
        player.lyrics.filter { selectedLineIds.contains($0.id) }
    }

    private var typography: LyricsTypography {
        LyricsTypography(page: pageFontSize, translation: translationFontSize)
    }

    // 仅空歌词页和列表首尾留白响应退出，行间距留给滚动。
    @ViewBuilder private var immersiveBlank: some View {
        if let onImmersiveBlankTap {
            Color.clear.contentShape(Rectangle()).onTapGesture {
                if !isManualScrolling && !isManualDragging { onImmersiveBlankTap() }
            }
            .accessibilityHidden(true)
        }
    }

    private func handleBack() {
        if let onBackToCover {
            onBackToCover()
        } else {
            dismiss()
        }
    }

    private func handleDismissPlayer() {
        if let onDismissPlayer {
            onDismissPlayer()
        } else {
            handleBack()
        }
    }

    private func openLyricPreferences() {
        clearManualScrollState()
        if let onShowLyricPreferences {
            onShowLyricPreferences()
        } else {
            showLocalLyricPreferences = true
        }
    }

    private func openTimer() {
        if let onShowTimer {
            onShowTimer()
        } else {
            showLocalTimerSheet = true
        }
    }

    private func openQueue() {
        if let onShowQueue {
            onShowQueue()
        } else {
            showLocalQueueSheet = true
        }
    }

    private func openAddToPlaylist(for song: Song) {
        if let onShowAddToPlaylist {
            onShowAddToPlaylist(song)
        } else {
            localAddingToPlaylist = song
        }
    }

    var body: some View {
        GeometryReader { geo in
            VStack(spacing: isCompact ? 8 : 12) {
                if showsHeader {
                    topHeader
                        .allowsHitTesting(direction != .returning)
                }

                // 手势区保持不动，内容完全淡出后仍能继续拖动和松手。
                // 使用 safeAreaInset 承载底部控制区，确保最后一行歌词不被底部播放键遮挡。
                ZStack {
                    Color.clear
                    Group {
                        if player.lyrics.isEmpty {
                            emptyLyricsView
                                .background { immersiveBlank }
                        } else if isXimalayaAudio {
                            staticTranscriptView
                        } else {
                            linesList
                        }
                    }
                    .opacity(contentOpacity)
                    .offset(y: contentOffsetY)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .scrollDisabled(direction == .returning)
                .contentShape(Rectangle())
                .simultaneousGesture(returnGesture)
                .safeAreaInset(edge: .bottom, spacing: 0) {
                    if showsBottom || isSelectingLines {
                        Group {
                            if isSelectingLines {
                                if showsHeader {
                                    selectionBar
                                } else {
                                    selectionBar
                                        .labelStyle(.iconOnly)
                                        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                                }
                            } else {
                                bottomSection(widthCompact: geo.size.width < 410)
                            }
                        }
                        .padding(.top, isCompact ? 6 : 10)
                        .padding(.bottom, showsBottom ? (isCompact ? 8 : 14) : 4)
                        .opacity(bottomOpacity)
                        .offset(y: bottomOffsetY)
                        .allowsHitTesting(direction != .returning)
                    }
                }
                .onChange(of: dragActive) { _, active in
                    if !active { cancelDrag() }
                }
                .onDisappear {
                    cancelDrag()
                    clearManualScrollState()
                }
            }
            .padding(.horizontal, showsHeader ? (isCompact ? 20 : 24) : 0)
            .padding(.top, showsHeader ? (isCompact ? 4 : 8) : 0)
            .frame(width: geo.size.width, height: geo.size.height)
            .foregroundStyle(.white)
            .background {
                if !embedded {
                    Color.black.ignoresSafeArea()
                }
            }
        }
        .onChange(of: isActive) { _, active in
            if !active {
                isSelectingLines = false
                selectedLineIds.removeAll()
                clearManualScrollState()
            }
        }
        .onChange(of: player.currentSong?.id) { _, _ in
            isSelectingLines = false
            selectedLineIds.removeAll()
            clearManualScrollState()
        }
        .onChange(of: player.lyrics) { _, _ in
            // 换源后行号会复用，不能把旧选择应用到新歌词。
            clearManualScrollState()
            isSelectingLines = false
            selectedLineIds.removeAll()
        }
        .onChange(of: selectLinesRequest) { _, _ in
            guard isActive, !player.lyrics.isEmpty else { return }
            isSelectingLines = true
            if let idx = player.currentLyricIndex {
                selectedLineIds = [idx]
            }
        }
        .onChange(of: isSelectingLines) { _, selecting in
            onSelectingLinesChange?(selecting)
        }
        .onChange(of: onImmersiveBlankTap != nil) { _, immersive in
            if immersive {
                isSelectingLines = false
                selectedLineIds.removeAll()
            }
        }
        .sheet(item: $subtitleSong) { BiliSubtitlePicker(song: $0) }
        .sheet(isPresented: $showEditorSheet) { LyricsEditorSheet() }
        .sheet(isPresented: $showLocalLyricPreferences) { LyricPreferencesSheet() }
        .sheet(isPresented: $showLocalTimerSheet) { SleepTimerSheet() }
        .sheet(isPresented: $showLocalQueueSheet) { PlayQueueSheet() }
        .sheet(item: $localAddingToPlaylist) { PlaylistInsertPreviewSheet(song: $0) }
        .sheet(item: $exportingAudioFile) { item in
            EchoFileExportSheet(url: item.url)
        }
        .sheet(isPresented: $showShareSheet) {
            if let song = player.currentSong {
                let display = library.displaySong(song)
                LyricsShareSheet(
                    songTitle: display.title,
                    songArtist: display.artist,
                    coverURL: display.coverURL,
                    selectedLines: selectedLines,
                    accentColor: theme.accentColor
                )
            }
        }
    }

    // 用全局位移采样，歌词自身的上移不参与方向判定。
    private var returnGesture: some Gesture {
        DragGesture(minimumDistance: 12, coordinateSpace: .global)
            .updating($dragActive) { _, active, _ in active = true }
            .onChanged { value in
                guard showsHeader, !isSelectingLines, isActive, direction != .ignored else { return }
                let dx = value.translation.width
                let dy = abs(value.translation.height)
                if direction == .undecided {
                    // 纵向位移已明显但横向仍未占优时尽早放行给歌词滚动，
                    // 避免 ScrollView 已起滚后再中途抢占导致列表跳动。
                    if dy >= abs(dx) || dx < 0 || (dy > 24 && dx <= dy * 1.4) {
                        direction = .ignored
                        return
                    }
                    guard dx > dy * 1.4 else { return }
                    direction = .returning
                }
                if let lastSample {
                    let dt = value.time.timeIntervalSince(lastSample.time)
                    if dt > 0 {
                        velocityX = (value.location.x - lastSample.location.x) / CGFloat(dt)
                    }
                }
                lastSample = value
                onReturnDragChanged?(dx)
            }
            .onEnded { value in
                defer { resetDrag() }
                guard direction == .returning else { return }
                // 拖动松手可能顺带触发行按钮，短暂抑制点按 seek。
                suppressLineTapUntil = Date().addingTimeInterval(0.35)
                let dx = value.translation.width
                let recent = lastSample.map { value.time.timeIntervalSince($0.time) < 0.1 } ?? false
                let speed = recent ? velocityX : 0
                if let onReturnDragEnded {
                    onReturnDragEnded(dx, speed)
                } else if dx > 56 || speed > 450 {
                    handleBack()
                }
            }
    }

    private func cancelDrag() {
        // 系统中断手势时不会调用 onEnded，通知父视图回弹。
        // 延迟一个 runloop 再判定：正常松手时 onEnded 会先 resetDrag，
        // 避免 @GestureState 复位与 onEnded 的回调顺序差异误触发回弹。
        guard direction == .returning else {
            resetDrag()
            return
        }
        DispatchQueue.main.async {
            guard direction == .returning else { return }
            suppressLineTapUntil = Date().addingTimeInterval(0.35)
            onReturnDragEnded?(0, 0)
            resetDrag()
        }
    }

    private func resetDrag() {
        direction = .undecided
        lastSample = nil
        velocityX = 0
    }

    // 惯性滚动宽限时长：拖动结束后 0.6s 内仍视为用户交互中，避免惯性滑行中途被自动滚动拽回。
    private static let manualScrollGraceNanoseconds: UInt64 = 600_000_000

    private var manualScrollGesture: some Gesture {
        DragGesture(minimumDistance: 8, coordinateSpace: .global)
            .updating($verticalDragActive) { _, active, _ in active = true }
            .onChanged { value in
                guard isActive, !isSelectingLines, direction != .returning else { return }
                let dx = abs(value.translation.width)
                let dy = abs(value.translation.height)
                guard dy > dx else { return }
                if manualScrollGraceTask != nil {
                    manualScrollGraceTask?.cancel()
                    manualScrollGraceTask = nil
                }
                if !isManualDragging {
                    isManualDragging = true
                    isManualScrolling = true
                    manualHoldIndex = player.currentLyricIndex ?? -1
                }
            }
            .onEnded { _ in
                endManualDragIfNeeded()
            }
    }

    private func endManualDragIfNeeded() {
        guard isManualDragging else { return }
        isManualDragging = false
        manualScrollGraceTask?.cancel()
        manualScrollGraceTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: Self.manualScrollGraceNanoseconds)
            guard !Task.isCancelled else { return }
            isManualScrolling = false
            manualScrollGraceTask = nil
        }
    }

    private func clearManualScrollState() {
        manualScrollGraceTask?.cancel()
        manualScrollGraceTask = nil
        isManualDragging = false
        isManualScrolling = false
        manualHoldIndex = nil
    }

    private static func resolvedSeekTarget(_ rawTime: Double, duration: Double) -> Double? {
        guard rawTime.isFinite else { return nil }
        let clamped = max(0, rawTime)
        guard duration.isFinite, duration > 0 else { return clamped }
        return clamped < duration ? clamped : nil
    }

    private func handleLineTap(_ line: LyricLine) {
        guard direction != .returning, Date() >= suppressLineTapUntil else { return }
        if isSelectingLines {
            toggleSelection(line.id)
            return
        }
        clearManualScrollState()
        let playerDuration = player.duration.isFinite ? player.duration : 0
        let songDuration = player.currentSong?.duration.flatMap { $0.isFinite ? $0 : nil } ?? 0
        // 实际音频时长优先：元数据时长可能大于音源，取 max 会放行越界 seek 跳到末尾。
        let knownDuration = playerDuration > 0 ? playerDuration : songDuration
        let rawTarget = line.seekTime(offset: player.lyricOffset)
        guard let target = Self.resolvedSeekTarget(rawTarget, duration: knownDuration) else { return }
        triggerSelectionHaptic()
        player.seek(to: target)
    }

    private func edgeFadeStops(viewportHeight: CGFloat) -> [Gradient.Stop] {
        guard viewportHeight > 0 else {
            return [.init(color: .black, location: 0.0), .init(color: .black, location: 1.0)]
        }
        // FullPlayer 内嵌的竖屏歌词页是整页（showsHeader），按安卓整页 72pt；
        // 横屏右栏内嵌（无 header）按内嵌 16pt。
        let baseFadeHeight: CGFloat = showsHeader ? 72 : 16
        let fadeHeight: CGFloat = isCompact ? baseFadeHeight * 0.75 : baseFadeHeight
        let edge = min(max(fadeHeight / viewportHeight, 0), 0.44)
        let transparent = Color.black.opacity(0.0)
        let light = Color.black.opacity(0.12)
        let medium = Color.black.opacity(0.58)
        let nearOpaque = Color.black.opacity(0.90)
        return [
            .init(color: transparent, location: 0.0),
            .init(color: light, location: edge * 0.30),
            .init(color: medium, location: edge * 0.65),
            .init(color: nearOpaque, location: edge),
            .init(color: .black, location: edge * 1.12),
            .init(color: .black, location: 1.0 - edge * 1.12),
            .init(color: nearOpaque, location: 1.0 - edge),
            .init(color: medium, location: 1.0 - edge * 0.65),
            .init(color: light, location: 1.0 - edge * 0.30),
            .init(color: transparent, location: 1.0)
        ]
    }

    // MARK: - Top Header (Chevron Down + Page Indicator + Top-Right Icons, then Title/Artist + Red Heart)

    private var favoriteHeartColor: Color {
        Color(red: 0.95, green: 0.25, blue: 0.30)
    }

    private var topHeader: some View {
        VStack(alignment: .leading, spacing: isCompact ? 10 : 14) {
            if isSelectingLines {
                HStack {
                    Button("取消") {
                        isSelectingLines = false
                        selectedLineIds.removeAll()
                    }
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.white)
                    Spacer()
                    Text("选择歌词行")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(Color.white.opacity(0.82))
                    Spacer()
                    Color.clear.frame(width: 40, height: 1)
                }
                .opacity(headerOpacity)
            } else {
                // Row 1: Top-left down chevron, center page dots, top-right icons
                ZStack {
                    HStack(spacing: 6) {
                        Button { handleDismissPlayer() } label: {
                            Image(systemName: "chevron.down")
                                .font(.system(size: isCompact ? 17 : 19, weight: .semibold))
                                .foregroundStyle(.white)
                                .frame(width: 38, height: 38, alignment: .leading)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("收起播放器")

                        Spacer(minLength: 8)

                        if !isXimalayaAudio || !player.lyrics.isEmpty {
                            Button {
                                if isXimalayaAudio {
                                    let fullText = player.lyrics.map(\.text).joined(separator: "\n\n")
                                    if !fullText.isEmpty {
                                        UIPasteboard.general.string = fullText
                                        player.showPlayerToast("已复制声音文稿")
                                    }
                                } else if !player.lyrics.isEmpty {
                                    isSelectingLines = true
                                    if let idx = player.currentLyricIndex {
                                        selectedLineIds = [idx]
                                    }
                                } else {
                                    showEditorSheet = true
                                }
                            } label: {
                                Image(systemName: isXimalayaAudio ? "doc.on.doc" : "square.and.arrow.up")
                                    .font(.system(size: isCompact ? 16 : 18, weight: .medium))
                                    .foregroundStyle(.white)
                                    .frame(width: 36, height: 36)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(isXimalayaAudio ? "复制声音文稿" : (player.lyrics.isEmpty ? "编辑与匹配歌词" : "选行分享歌词"))
                        }

                        lyricsMoreOptionsMenu

                    }

                    Button { handleBack() } label: {
                        HStack(spacing: 5) {
                            Circle()
                                .fill(Color.white.opacity(0.38))
                                .frame(width: 5, height: 5)
                            Capsule()
                                .fill(Color.white.opacity(0.92))
                                .frame(width: 14, height: 5)
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("返回封面")
                }
                .opacity(headerOpacity)

                // Row 2: Left-aligned Title + Artist, right-aligned Red Heart
                if let song = player.currentSong {
                    let display = library.displaySong(song)
                    let isFavorite = library.isFavorite(song)
                    HStack(alignment: .center, spacing: 12) {
                        VStack(alignment: .leading, spacing: isCompact ? 3 : 5) {
                            Button { handleBack() } label: {
                                Text(display.title)
                                    .font(isCompact ? .title3.weight(.bold) : .title2.weight(.bold))
                                    .foregroundStyle(.white)
                                    .lineLimit(1)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("\(display.title)，返回封面")

                            if !display.artist.isEmpty {
                                if let onShowArtist {
                                    Button { onShowArtist(song) } label: {
                                        HStack(spacing: 3) {
                                            Text(display.artist)
                                                .font(isCompact ? .caption : .subheadline)
                                                .foregroundStyle(Color.white.opacity(0.78))
                                                .lineLimit(1)
                                            Image(systemName: "chevron.right")
                                                .font(.caption2.weight(.semibold))
                                                .foregroundStyle(Color.white.opacity(0.68))
                                        }
                                        .contentShape(Rectangle())
                                    }
                                    .buttonStyle(.plain)
                                    .accessibilityLabel("查看歌手 \(display.artist)")
                                } else {
                                    Text(display.artist)
                                        .font(isCompact ? .caption : .subheadline)
                                        .foregroundStyle(Color.white.opacity(0.78))
                                        .lineLimit(1)
                                }
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)

                        Button { library.toggleFavorite(song) } label: {
                            Image(systemName: isFavorite ? "heart.fill" : "heart")
                                .font(.system(size: isCompact ? 22 : 26, weight: .semibold))
                                .foregroundStyle(isFavorite ? favoriteHeartColor : Color.white.opacity(0.84))
                                .frame(width: 44, height: 44)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(isFavorite ? "取消收藏" : "收藏")
                    }
                    .opacity(headerOpacity)
                    .background(alignment: .leading) {
                        let anchorSide: CGFloat = isCompact ? 42 : 48
                        Color.clear
                            .frame(width: anchorSide, height: anchorSide)
                            .heroAnchor(
                                .lyricsSmall,
                                cornerRadius: 10,
                                shadowOpacity: 0.28,
                                shadowRadius: 8,
                                shadowY: 4,
                                active: showsHeader
                            )
                    }
                }
            }
        }
        .contentShape(Rectangle())
    }

    private var lyricsMoreOptionsMenu: some View {
        let song = player.currentSong
        let display = song.map { library.displaySong($0) }
        let displayTitle = display?.title ?? ""
        let displayArtist = display?.artist ?? ""
        let isXimalaya = song?.platform == .ximalaya
        let state = lyricsMoreOptionsState(
            song: song, isXimalaya: isXimalaya,
            displayTitle: displayTitle, displayArtist: displayArtist
        )
        let actions = lyricsMoreOptionsActions(song: song, isXimalaya: isXimalaya)
        return PlayerMoreOptionsMenuLeaf(state: state, actions: actions)
            .equatable()
    }

    private func lyricsMoreOptionsState(
        song: Song?, isXimalaya: Bool, displayTitle: String, displayArtist: String
    ) -> PlayerMoreOptionsState {
        return PlayerMoreOptionsState(
            songID: song?.id,
            isFavorite: song.map { library.isFavorite($0) } ?? false,
            isDisliked: song.map { library.isDisliked($0) } ?? false,
            hasPlaylists: !library.playlists.isEmpty,
            downloadedURL: isXimalaya ? nil : song.flatMap { player.downloadedFileURL(for: $0.id) },
            displayTitle: displayTitle,
            displayArtist: displayArtist,
            publicURL: song.flatMap { SongShareHelper.publicURL(for: $0) },
            // 只有竖屏歌词页的页头使用此菜单，横屏菜单由 FullPlayerView 提供。
            isShowingLyrics: PlayerMoreOptionsState.showsLyricsInMenu(
                landscape: false, portraitShowingLyrics: true
            ),
            isXimalayaAudio: isXimalaya,
            lyricDisplayMode: displayMode,
            lyricSourceStatus: player.lyricSourceStatus,
            buttonSize: 36,
            accessibilityLabel: "更多选项"
        )
    }

    private func lyricsMoreOptionsActions(song: Song?, isXimalaya: Bool) -> PlayerMoreOptionsActions {
        let toggleFavoriteAction: (() -> Void)? = song.map { s in { library.toggleFavorite(s) } }
        let toggleDislikeAction: (() -> Void)? = song.map { s in { library.toggleDislike(s) } }
        let showArtistAction: (() -> Void)? = song.flatMap { s in onShowArtist.map { handler in { handler(s) } } }
        let editSongAction: (() -> Void)? = song.flatMap { s in onEditSong.map { handler in { handler(s) } } }
        let addToPlaylistAction: (() -> Void)? = song.map { s in { openAddToPlaylist(for: s) } }
        let showSongWikiAction: (() -> Void)? = isXimalaya ? nil : song.flatMap { s in onShowSongWiki.map { handler in { handler(s) } } }
        return PlayerMoreOptionsActions(
            onToggleFavorite: toggleFavoriteAction,
            onToggleDislike: toggleDislikeAction,
            onShowArtist: showArtistAction,
            onEditSong: editSongAction,
            onAddToPlaylist: addToPlaylistAction,
            onExportDownloaded: isXimalaya ? nil : { exportingAudioFile = ExportedAudioFileItem(url: $0) },
            onSelectDisplayMode: isXimalaya ? nil : { displayModeRaw = $0.rawValue },
            onSelectLyricSource: isXimalaya ? nil : { source in
                player.reloadLyrics(
                    sourceOverride: source,
                    forSongID: song?.id,
                    userInitiated: true
                )
            },
            onShowBiliSubtitles: song?.isBiliSubtitleEligible == true ? { subtitleSong = song } : nil,
            onShowLyricPreferences: isXimalaya ? nil : openLyricPreferences,
            onStartSelectingLines: {
                if isXimalaya {
                    let fullText = player.lyrics.map(\.text).joined(separator: "\n\n")
                    if !fullText.isEmpty {
                        UIPasteboard.general.string = fullText
                        player.showPlayerToast("已复制声音文稿")
                    }
                    return
                }
                guard !player.lyrics.isEmpty else {
                    showEditorSheet = true
                    return
                }
                isSelectingLines = true
                if let idx = player.currentLyricIndex {
                    selectedLineIds = [idx]
                }
            },
            onEditLyrics: isXimalaya ? nil : { showEditorSheet = true },
            onSwitchSource: isXimalaya ? nil : onShowSourceSwitch,
            onShowQuality: onShowQuality,
            onShowArtwork: onShowArtwork,
            onImmersive: onImmersive,
            onShowSongWiki: showSongWikiAction
        )
    }

    // MARK: - Static Transcript View (喜马拉雅静态文稿，不假装同步滚动)

    private var staticTranscriptView: some View {
        ScrollView(showsIndicators: true) {
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 6) {
                    Image(systemName: "doc.text")
                        .font(.caption)
                    Text("声音文稿（静态阅读）")
                        .font(.caption.weight(.semibold))
                }
                .foregroundStyle(Color.white.opacity(0.68))

                ForEach(player.lyrics) { paragraph in
                    Text(paragraph.text)
                        .font(.system(size: max(16, min(22, typography.primary * 0.78)), weight: .regular))
                        .foregroundStyle(Color.white.opacity(0.92))
                        .lineSpacing(6)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .textSelection(.enabled)
                }
            }
            .padding(.vertical, 16)
            .padding(.horizontal, 4)
        }
    }

    // MARK: - Empty State

    private var emptyLyricsView: some View {
        ViewThatFits(in: .vertical) {
            emptyLyricsDetails
            if isXimalayaAudio {
                Text("暂无文稿")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Color.white.opacity(0.8))
            } else {
                Button("暂无歌词 · 编辑与匹配歌词") { showEditorSheet = true }
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.white)
            }
        }
    }

    private var emptyLyricsDetails: some View {
        VStack(spacing: 14) {
            Spacer()
            Image(systemName: isXimalayaAudio ? "doc.text" : "text.bubble")
                .font(.system(size: 36))
                .foregroundStyle(Color.white.opacity(0.65))
            Text(isXimalayaAudio ? "暂无文稿" : "暂无歌词")
                .font(.title3.weight(.semibold))
                .foregroundStyle(Color.white.opacity(0.90))
            if isXimalayaAudio {
                Text("当前喜马拉雅声音暂无可用文稿或简介")
                    .font(.subheadline)
                    .foregroundStyle(Color.white.opacity(0.72))
            } else {
                Text(showsHeader ? "可点击右上角编辑或重新匹配歌词" : "可编辑或重新匹配歌词")
                    .font(.subheadline)
                    .foregroundStyle(Color.white.opacity(0.72))
                Button("编辑与匹配歌词") { showEditorSheet = true }
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 18)
                    .padding(.vertical, 10)
                    .playerDarkLiquidGlassCapsule()
            }
            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - Lines List (Large Left-Aligned, Current Bold White, Others Faded)

    private var linesList: some View {
        GeometryReader { listGeo in
            // safeAreaInset 已为底栏留出空间，不能重复扣减底部安全区。
            let viewportHeight = listGeo.size.height
            let lineSpacing: CGFloat = isCompact ? 18 : 24
            // 行间距只在相邻行之间，首尾外侧没有；计入会使首尾留白不足无法居中。
            let estimatedLineHeight = typography.primary * 1.25 + 8
            let centerPadding = max(0, (viewportHeight - estimatedLineHeight) / 2)
            let clearText = isManualScrolling || manualHoldIndex != nil

            ScrollViewReader { proxy in
                ScrollView(showsIndicators: false) {
                    LazyVStack(alignment: centered ? .center : .leading, spacing: lineSpacing) {
                        ForEach(Array(player.lyrics.enumerated()), id: \.element.id) { index, line in
                            LyricLineRowLeaf(
                                line: line,
                                nextLineTime: index + 1 < player.lyrics.count ? player.lyrics[index + 1].time : nil,
                                selected: selectedLineIds.contains(line.id),
                                isSelectingLines: isSelectingLines,
                                displayMode: displayMode,
                                fontSize: typography.primary,
                                translationFontSize: typography.secondary,
                                inactiveBlurEnabled: inactiveBlurEnabled,
                                inactiveBlurRadius: inactiveBlurRadius,
                                clearText: clearText,
                                isActive: isActive,
                                centered: centered
                            ) {
                                handleLineTap(line)
                            }
                            .id(line.id)
                        }
                    }
                    .padding(.vertical, centerPadding)
                    .background(alignment: .top) { immersiveBlank.frame(height: centerPadding) }
                    .background(alignment: .bottom) { immersiveBlank.frame(height: centerPadding) }
                }
                .frame(width: listGeo.size.width, height: viewportHeight)
                .onChange(of: typography) { _, _ in
                    if preferencesOpen || showLocalLyricPreferences {
                        proxy.scrollTo(player.currentLyricIndex ?? 0, anchor: .center)
                    }
                }
                .simultaneousGesture(manualScrollGesture)
                .mask(
                    LinearGradient(
                        stops: edgeFadeStops(viewportHeight: viewportHeight),
                        startPoint: .top,
                        endPoint: .bottom
                    )
                )
                .background {
                    LyricsAutoScrollLeaf(
                        isSubtitle: player.lyricSourceKey == .bilibili,
                        proxy: proxy,
                        isActive: isActive,
                        isSelectingLines: isSelectingLines,
                        isReturning: direction == .returning,
                        isManualScrolling: isManualScrolling,
                        manualHoldIndex: manualHoldIndex,
                        onClearManualHold: { manualHoldIndex = nil },
                        onLineChange: { triggerSelectionHaptic() }
                    )
                }
            }
        }
        .onChange(of: verticalDragActive) { _, active in
            if !active {
                endManualDragIfNeeded()
            }
        }
    }

    // MARK: - Bottom Section (Small Outlined Icons Left + Large White Circular Play Button Bottom-Right, No Prev/Next)

    private func bottomSection(widthCompact: Bool) -> some View {
        let spec = LyricsBottomBarSpec(isCompact: isCompact, widthCompact: widthCompact)

        return HStack(alignment: .center, spacing: spec.spacing) {
            HStack(spacing: spec.spacing) {
                Button {
                    openTimer()
                } label: {
                    SleepTimerLabel()
                        .font(.system(size: spec.iconFontSize, weight: .regular))
                        .lineLimit(1)
                        .minimumScaleFactor(0.72)
                        .frame(minWidth: spec.iconFrame, minHeight: spec.iconFrame)
                        .contentShape(Rectangle())
                }
                .accessibilityLabel("定时关闭")

                if !isXimalayaAudio {
                    Button(action: openLyricPreferences) {
                        Image(systemName: LyricPreferencesAppearance.iconSystemName)
                            .font(.system(size: spec.iconFontSize, weight: .regular))
                            .frame(width: spec.iconFrame, height: spec.iconFrame)
                            .contentShape(Rectangle())
                    }
                    .accessibilityLabel("调整歌词行为")

                    Button {
                        displayModeRaw = displayMode.next().rawValue
                    } label: {
                        Text(displayMode.shortName)
                            .font(.system(size: isCompact ? 11 : 12, weight: .semibold))
                            .frame(width: spec.modeBadgeSize, height: spec.modeBadgeSize)
                            .overlay {
                                RoundedRectangle(cornerRadius: 6, style: .continuous)
                                    .strokeBorder(Color.white.opacity(0.84), lineWidth: 1.4)
                            }
                            .frame(width: spec.iconFrame, height: spec.iconFrame)
                            .contentShape(Rectangle())
                    }
                    .accessibilityLabel("切换歌词显示模式，当前\(displayMode.displayName)")
                }

                Button {
                    openQueue()
                } label: {
                    Image(systemName: "music.note.list")
                        .font(.system(size: spec.iconFontSize, weight: .regular))
                        .frame(width: spec.iconFrame, height: spec.iconFrame)
                        .contentShape(Rectangle())
                }
                .accessibilityLabel("播放列表")
            }
            .foregroundStyle(Color.white.opacity(0.90))
            .buttonStyle(.plain)

            Spacer(minLength: 0)

            Button(action: player.togglePlayPause) {
                ZStack {
                    Circle()
                        .fill(Color.white)
                        .shadow(color: .black.opacity(0.28), radius: 10, y: 4)
                    if player.isLoading {
                        ProgressView()
                            .tint(.black)
                    } else {
                        Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                            .font(.system(size: isCompact ? 20 : 23, weight: .bold))
                            .foregroundStyle(.black)
                            .offset(x: player.isPlaying ? 0 : 1.5)
                    }
                }
                .frame(width: spec.playDiameter, height: spec.playDiameter)
                .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(player.isPlaying ? "暂停" : "播放")
            .accessibilityAction(named: Text("上一首")) {
                player.previous()
            }
            .accessibilityAction(named: Text("下一首")) {
                player.next()
            }
        }
        .accessibilityAction(named: Text("上一首")) {
            player.previous()
        }
        .accessibilityAction(named: Text("下一首")) {
            player.next()
        }
    }

    private var selectionBar: some View {
        HStack(spacing: 8) {
            Text("已选 \(selectedLineIds.count) 行")
                .font(.subheadline.weight(.medium))
                .foregroundStyle(Color.white.opacity(0.86))
                .lineLimit(1)
                .minimumScaleFactor(0.78)
                .truncationMode(.tail)
                .layoutPriority(0)
            Spacer(minLength: 4)
            if !showsHeader {
                Button {
                    isSelectingLines = false
                    selectedLineIds.removeAll()
                } label: {
                    Text("取消")
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                        .foregroundStyle(.white)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                        .frame(minWidth: 44, minHeight: 44)
                        .background(Color.white.opacity(0.16), in: Capsule(style: .continuous))
                }
                .buttonStyle(.plain)
                .layoutPriority(1)
            }
            Button {
                let text = selectedLines.map(\.text).joined(separator: "\n")
                UIPasteboard.general.string = text
                isSelectingLines = false
                selectedLineIds.removeAll()
            } label: {
                Label("复制", systemImage: "doc.on.doc")
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
                    .foregroundStyle(.white)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .frame(minWidth: showsHeader ? nil : 44, minHeight: showsHeader ? nil : 44)
                    .background(Color.white.opacity(0.16), in: Capsule(style: .continuous))
                    .shadow(color: .black.opacity(0.18), radius: 6, y: 2)
            }
            .buttonStyle(.plain)
            .layoutPriority(2)
            .opacity(selectedLineIds.isEmpty ? 0.45 : 1.0)
            .disabled(selectedLineIds.isEmpty)

            Button {
                showShareSheet = true
            } label: {
                Label("分享卡", systemImage: "square.and.arrow.up")
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
                    .foregroundStyle(theme.onAccentColor)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .frame(minWidth: showsHeader ? nil : 44, minHeight: showsHeader ? nil : 44)
                    .background(theme.accentColor, in: Capsule(style: .continuous))
                    .shadow(color: theme.accentColor.opacity(0.36), radius: 8, y: 3)
            }
            .buttonStyle(.plain)
            .layoutPriority(2)
            .opacity(selectedLineIds.isEmpty ? 0.45 : 1.0)
            .disabled(selectedLineIds.isEmpty)
        }
        .padding(.horizontal, showsHeader ? 14 : 6)
        .padding(.vertical, 10)
        .playerDarkLiquidGlassCapsule(interactive: false)
    }

    private func toggleSelection(_ id: Int) {
        triggerSelectionHaptic()
        if selectedLineIds.contains(id) {
            selectedLineIds.remove(id)
        } else {
            selectedLineIds.insert(id)
        }
    }

    private func triggerSelectionHaptic() {
        let now = CACurrentMediaTime()
        guard hapticsEnabled, LyricScrollPolicy.shouldVibrate(after: lastSelectionHaptic, now: now) else { return }
        lastSelectionHaptic = now
        let generator = UISelectionFeedbackGenerator()
        generator.selectionChanged()
    }
}

/// 自动滚动叶视图：观察 progress.currentLyricIndex 做 scrollTo + 触感，
/// LyricsView 本体不读进度；结合手动滚动与 hold 状态按行变化恢复自动滚动。
@MainActor
private struct LyricsAutoScrollLeaf: View {
    let isSubtitle: Bool
    let proxy: ScrollViewProxy
    let isActive: Bool
    let isSelectingLines: Bool
    let isReturning: Bool
    let isManualScrolling: Bool
    let manualHoldIndex: Int?
    let onClearManualHold: () -> Void
    let onLineChange: () -> Void
    @EnvironmentObject private var progress: PlaybackProgress
    @State private var hasPerformedInitialScroll = false
    @State private var policy = LyricScrollPolicy()
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Color.clear
            .frame(width: 0, height: 0)
            .onChange(of: isActive) { _, active in
                if active, !isSelectingLines, !isReturning, !isManualScrolling, manualHoldIndex == nil {
                    hasPerformedInitialScroll = true
                    withAnimation(nil) {
                        proxy.scrollTo(progress.currentLyricIndex ?? 0, anchor: .center)
                    }
                }
            }
            .onChange(of: progress.currentLyricIndex, initial: true) { oldIndex, newIndex in
                if !hasPerformedInitialScroll {
                    guard isActive, !isSelectingLines, !isReturning,
                          LyricScrollPolicy.shouldFollow(index: newIndex, scrolling: isManualScrolling,
                                                        hold: manualHoldIndex) else { return }
                    if manualHoldIndex != nil { onClearManualHold() }
                    hasPerformedInitialScroll = true
                    withAnimation(nil) {
                        proxy.scrollTo(newIndex ?? 0, anchor: .center)
                    }
                    return
                }
                guard oldIndex != newIndex, !isSubtitle || newIndex != nil else { return }
                guard isActive, !isSelectingLines, !isReturning else { return }
                guard LyricScrollPolicy.shouldFollow(index: newIndex, scrolling: isManualScrolling,
                                                      hold: manualHoldIndex) else { return }
                if manualHoldIndex != nil { onClearManualHold() }
                let change = policy.transition(from: oldIndex, to: newIndex, now: CACurrentMediaTime())
                if change.haptic { onLineChange() }
                withAnimation(reduceMotion || change.duration == 0 ? nil : .easeOut(duration: change.duration)) {
                    proxy.scrollTo(newIndex ?? 0, anchor: .center)
                }
            }
            .onChange(of: isManualScrolling) { _, scrolling in
                guard !scrolling, isActive, !isSelectingLines, !isReturning else { return }
                let currentIndex = progress.currentLyricIndex ?? -1
                guard let holdIndex = manualHoldIndex, holdIndex != currentIndex else { return }
                onClearManualHold()
                guard !isSubtitle || progress.currentLyricIndex != nil else { return }
                let jump = abs(holdIndex - currentIndex) > 1
                withAnimation(reduceMotion || jump ? nil : .easeOut(duration: 0.20)) {
                    proxy.scrollTo(progress.currentLyricIndex ?? 0, anchor: .center)
                }
            }
    }
}

/// 歌词行叶容器：观察 progress 算 active，再交给 Equatable 行视图；
/// 2Hz tick 时 active 未变的行跳过 body 重算。
@MainActor
private struct LyricLineRowLeaf: View {
    let line: LyricLine
    let nextLineTime: Double?
    let selected: Bool
    let isSelectingLines: Bool
    let displayMode: LyricDisplayMode
    let fontSize: CGFloat
    let translationFontSize: CGFloat
    let inactiveBlurEnabled: Bool
    let inactiveBlurRadius: Double
    let clearText: Bool
    let isActive: Bool
    let centered: Bool
    let onTap: () -> Void
    @EnvironmentObject private var progress: PlaybackProgress

    var body: some View {
        LyricLineRow(
            line: line,
            nextLineTime: nextLineTime,
            active: progress.currentLyricIndex == line.id,
            selected: selected,
            isSelectingLines: isSelectingLines,
            displayMode: displayMode,
            fontSize: fontSize,
            translationFontSize: translationFontSize,
            inactiveBlurEnabled: inactiveBlurEnabled,
            inactiveBlurRadius: inactiveBlurRadius,
            clearText: clearText,
            isActive: isActive,
            centered: centered,
            onTap: onTap
        )
        .equatable()
    }
}

@MainActor
private struct LyricLineRow: View, Equatable {
    let line: LyricLine
    let nextLineTime: Double?
    let active: Bool
    let selected: Bool
    let isSelectingLines: Bool
    let displayMode: LyricDisplayMode
    let fontSize: CGFloat
    let translationFontSize: CGFloat
    let inactiveBlurEnabled: Bool
    let inactiveBlurRadius: Double
    let clearText: Bool
    let isActive: Bool
    let centered: Bool
    let onTap: () -> Void

    static func == (lhs: LyricLineRow, rhs: LyricLineRow) -> Bool {
        lhs.line == rhs.line
            && lhs.nextLineTime == rhs.nextLineTime
            && lhs.active == rhs.active
            && lhs.selected == rhs.selected
            && lhs.isSelectingLines == rhs.isSelectingLines
            && lhs.displayMode == rhs.displayMode
            && lhs.fontSize == rhs.fontSize
            && lhs.translationFontSize == rhs.translationFontSize
            && lhs.inactiveBlurEnabled == rhs.inactiveBlurEnabled
            && lhs.inactiveBlurRadius == rhs.inactiveBlurRadius
            && lhs.clearText == rhs.clearText
            && lhs.isActive == rhs.isActive
            && lhs.centered == rhs.centered
    }

    var body: some View {
        let horizontalAlignment: HorizontalAlignment = centered ? .center : .leading
        let textAlignment: TextAlignment = centered ? .center : .leading
        let frameAlignment: Alignment = centered ? .center : .leading
        let scaleAnchor: UnitPoint = centered ? .center : .leading
        Button(action: onTap) {
            HStack(alignment: .top, spacing: 12) {
                if isSelectingLines {
                    Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                        .foregroundStyle(selected ? .white : Color.white.opacity(0.65))
                        .font(.title3)
                        .padding(.top, 2)
                }
                VStack(alignment: horizontalAlignment, spacing: 6) {
                    if active {
                        let (displayText, useWordTimings) = line.sweepDisplay(mode: displayMode)
                        CurrentLineSweepLeaf(
                            line: line,
                            nextLineTime: nextLineTime,
                            displayText: displayText,
                            useWordTimings: useWordTimings,
                            fontSize: fontSize,
                            animationEnabled: isActive && !isSelectingLines,
                            centered: centered
                        )
                        .frame(maxWidth: .infinity, alignment: frameAlignment)
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel(displayText)
                    } else {
                        primaryLyricText
                            .font(.system(size: fontSize, weight: .semibold))
                            .multilineTextAlignment(textAlignment)
                            .frame(maxWidth: .infinity, alignment: frameAlignment)
                    }

                    if let secondary = secondaryLineText, !secondary.isEmpty {
                        Text(secondary)
                            .font(.system(size: translationFontSize, weight: active ? .medium : .regular))
                            .foregroundStyle(active ? Color.white.opacity(0.82) : Color.white.opacity(0.32))
                            .multilineTextAlignment(textAlignment)
                            .frame(maxWidth: .infinity, alignment: frameAlignment)
                    }
                }
            }
            .scaleEffect(active && !isSelectingLines ? 1.02 : 1.0, anchor: scaleAnchor)
            .opacity(active || isSelectingLines ? 1.0 : 0.42)
            .blur(radius: (!active && !isSelectingLines && !clearText && inactiveBlurEnabled) ? inactiveBlurRadius : 0)
            .padding(.vertical, 4)
            .padding(.horizontal, isSelectingLines ? 10 : 0)
            .background(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(selected ? Color.white.opacity(0.14) : .clear)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    /// 非当前行文本（当前行由 CurrentLineSweepLeaf 扫光渲染，不读 currentTime）。
    private var primaryLyricText: Text {
        let primaryString: String
        switch displayMode {
        case .original, .bilingual:
            primaryString = line.text
        case .translation:
            primaryString = (line.translation?.isEmpty == false) ? line.translation! : line.text
        case .romanization:
            primaryString = (line.romanization?.isEmpty == false) ? line.romanization! : line.text
        }
        return Text(primaryString).foregroundColor(Color.white.opacity(0.55))
    }

    private var secondaryLineText: String? {
        switch displayMode {
        case .bilingual:
            if let trans = line.translation, !trans.isEmpty { return trans }
            if let roma = line.romanization, !roma.isEmpty { return roma }
            return nil
        case .original, .translation, .romanization:
            return nil
        }
    }
}

// MARK: - Current Line Sweep Rendering

extension LyricLine {
    func sweepDisplay(mode: LyricDisplayMode) -> (text: String, useWordTimings: Bool) {
        switch mode {
        case .original, .bilingual:
            return words.isEmpty ? (text, false) : (words.map(\.text).joined(), true)
        case .translation:
            if let translation, !translation.isEmpty { return (translation, false) }
        case .romanization:
            if let romanization, !romanization.isEmpty { return (romanization, false) }
        }
        return (text, false)
    }
}

/// 仅当前行读取统一时钟。
@MainActor
struct CurrentLineSweepLeaf: View {
    let line: LyricLine
    let nextLineTime: Double?
    let displayText: String
    let useWordTimings: Bool
    let fontSize: CGFloat
    let animationEnabled: Bool
    let centered: Bool
    var fontWeight: UIFont.Weight = .bold
    var maxLines: Int? = nil
    var baseAlpha: CGFloat = 0.42
    var highlightAlpha: CGFloat = 1.0

    @EnvironmentObject private var player: AudioPlayerManager
    @EnvironmentObject private var progress: PlaybackProgress

    var body: some View {
        SweepingLyricLineView(
            line: line,
            nextLineTime: nextLineTime,
            displayText: displayText,
            useWordTimings: useWordTimings,
            fontSize: fontSize,
            animationEnabled: animationEnabled,
            centered: centered,
            isPlaying: player.isPlaying,
            clock: player.lyricClock,
            sampledTime: player.lyricClock.time(),
            duration: progress.duration,
            lyricOffset: player.lyricOffset,
            fontWeight: fontWeight, maxLines: maxLines,
            baseAlpha: baseAlpha, highlightAlpha: highlightAlpha
        )
    }
}

/// 当前歌词行逐字扫光视图：只接收值参数（不观察 player、不向共享对象发布状态），
/// 仅对当前行开启 30fps TimelineView 本地插值；暂停/非激活/减弱动态效果时静止。
@MainActor
struct SweepingLyricLineView: View {
    let line: LyricLine
    let nextLineTime: Double?
    let displayText: String
    let useWordTimings: Bool
    let fontSize: CGFloat
    let animationEnabled: Bool
    let centered: Bool
    let isPlaying: Bool
    let clock: LyricPlaybackClock
    let sampledTime: Double
    let duration: Double
    let lyricOffset: Double
    var fontWeight: UIFont.Weight = .bold
    var maxLines: Int? = nil
    var baseAlpha: CGFloat = 0.42
    var highlightAlpha: CGFloat = 1.0

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase

    private var animating: Bool {
        animationEnabled && isPlaying && !reduceMotion && scenePhase == .active
    }

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30.0, paused: !animating)) { _ in
            let revealed = revealedUTF16Units()
            let totalUnits = Double((displayText as NSString).length)
            let fraction = totalUnits > 0 ? min(1, max(0, revealed / totalUnits)) : 1
            // Feather tapers to 0 as the line completes so a fully sung
            // line is uniformly solid instead of trailing a soft edge.
            let baseFeather: CGFloat = useWordTimings ? 1.5 : 12.0
            let feather = fraction >= 1 ? 0 : baseFeather * CGFloat(min(1, (1 - fraction) * 20))
            SweepTextView(
                text: displayText,
                fontSize: fontSize,
                revealedUnits: revealed,
                feather: feather,
                centered: centered,
                fontWeight: fontWeight, maxLines: maxLines,
                baseAlpha: baseAlpha, highlightAlpha: highlightAlpha
            )
        }
    }

    private func revealedUTF16Units() -> Double {
        return LyricSweepCalculator.revealedUTF16Units(
            line: line,
            nextLineTime: nextLineTime,
            displayText: displayText,
            useWordTimings: useWordTimings,
            playbackTime: animating ? clock.time() : sampledTime,
            duration: duration,
            lyricOffset: lyricOffset
        )
    }
}

/// 纯函数逐字/逐行扫光进度计算（与 LyricLine.activeIndex 统一采用正值=歌词延迟语义）。
enum LyricSweepCalculator {
    static func revealedUTF16Units(
        line: LyricLine,
        nextLineTime: Double?,
        displayText: String,
        useWordTimings: Bool,
        playbackTime: Double,
        duration: Double,
        lyricOffset: Double
    ) -> Double {
        var t = max(0, playbackTime.isFinite ? playbackTime : 0)
        if duration.isFinite, duration > 0 {
            t = min(t, duration)
        }

        let lyricTime = LyricTimeline.lyricTime(at: t, offset: lyricOffset)
        if useWordTimings && !line.words.isEmpty {
            var revealed: Double = 0
            for word in line.words {
                let len = Double((word.text as NSString).length)
                revealed += len * word.progress(at: lyricTime)
            }
            return revealed
        } else {
            let totalUnits = Double((displayText as NSString).length)
            // Prefer the line's own endTime (sweep completes when the line
            // actually ends, not stretched across the gap to the next line);
            // cap at nextLineTime so an overlapping endTime cannot leave
            // the sweep unfinished when the next line takes over.
            let ownEnd = line.endTime.flatMap { $0.isFinite && $0 > line.time ? $0 : nil }
            var lineEnd = ownEnd.map { min($0, nextLineTime ?? $0) }
                ?? nextLineTime ?? max(
                    line.time + 0.1,
                    duration > 0 ? (duration - lyricOffset) : (line.time + 5.0)
                )
            if lineEnd <= line.time {
                lineEnd = line.time + 5.0
            }
            let rawFraction = (lyricTime - line.time) / (lineEnd - line.time)
            let fraction = min(max(rawFraction, 0), 1)
            return fraction * totalUnits
        }
    }
}

struct SweepTextView: UIViewRepresentable {
    let text: String
    let fontSize: CGFloat
    let revealedUnits: Double
    let feather: CGFloat
    let centered: Bool
    var fontWeight: UIFont.Weight = .bold
    var maxLines: Int? = nil
    var baseAlpha: CGFloat = 0.42
    var highlightAlpha: CGFloat = 1.0

    func makeUIView(context: Context) -> SweepTextUIView {
        let view = SweepTextUIView()
        updateUIView(view, context: context)
        return view
    }

    func updateUIView(_ uiView: SweepTextUIView, context: Context) {
        uiView.configure(
            text: text, fontSize: fontSize, revealedUnits: revealedUnits, feather: feather, centered: centered,
            fontWeight: fontWeight, maxLines: maxLines, baseAlpha: baseAlpha, highlightAlpha: highlightAlpha
        )
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: SweepTextUIView, context: Context) -> CGSize? {
        let width = proposal.width ?? 0
        if width <= 0 {
            return CGSize(width: 0, height: ceil(fontSize * 1.3))
        }
        let height = uiView.measuredHeight(forWidth: width)
        return CGSize(width: width, height: height)
    }
}

/// CoreText 逐字扫光渲染视图：底色暗白 + 按视觉行裁剪的亮白叠层与边缘羽化。
final class SweepTextUIView: UIView {
    private struct LayoutKey: Equatable {
        let text: String
        let width: CGFloat
        let fontSize: CGFloat
        let centered: Bool
        let weight: CGFloat
        let maxLines: Int?
    }

    private var text: String = ""
    private var fontSize: CGFloat = 24
    private var revealedUnits: Double = 0
    private var feather: CGFloat = 1.5
    private var centered: Bool = false
    private var fontWeight: UIFont.Weight = .bold
    private var maxLines: Int? = nil
    private var baseAlpha: CGFloat = 0.42
    private var highlightAlpha: CGFloat = 1.0
    private var originalRanges: [CFRange] = []
    private var truncatedVisibleUnits: Int?

    private var cachedKey: LayoutKey?
    private var cachedFrame: CTFrame?
    private var cachedLines: [CTLine] = []
    private var cachedOrigins: [CGPoint] = []
    private var cachedHeight: CGFloat = 0

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        isOpaque = false
        backgroundColor = .clear
        contentMode = .redraw
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func configure(
        text: String, fontSize: CGFloat, revealedUnits: Double, feather: CGFloat, centered: Bool,
        fontWeight: UIFont.Weight = .bold, maxLines: Int? = nil,
        baseAlpha: CGFloat = 0.42, highlightAlpha: CGFloat = 1.0
    ) {
        let layoutChanged = (self.text != text) || (self.fontSize != fontSize) || (self.centered != centered)
            || self.fontWeight != fontWeight || self.maxLines != maxLines
        let visualChanged = abs(self.revealedUnits - revealedUnits) > 0.001 || abs(self.feather - feather) > 0.001
            || self.baseAlpha != baseAlpha || self.highlightAlpha != highlightAlpha

        self.text = text
        self.fontSize = fontSize
        self.revealedUnits = revealedUnits
        self.feather = feather
        self.centered = centered
        self.fontWeight = fontWeight
        self.maxLines = maxLines
        self.baseAlpha = baseAlpha
        self.highlightAlpha = highlightAlpha

        if layoutChanged {
            cachedKey = nil
            cachedFrame = nil
            cachedLines = []
            cachedOrigins = []
            cachedHeight = 0
            originalRanges = []
            truncatedVisibleUnits = nil
            invalidateIntrinsicContentSize()
            setNeedsDisplay()
        } else if visualChanged {
            setNeedsDisplay()
        }
    }

    func measuredHeight(forWidth width: CGFloat) -> CGFloat {
        ensureLayout(forWidth: width)
        return cachedHeight
    }

    private func ensureLayout(forWidth width: CGFloat) {
        guard width > 0 else { return }
        let key = LayoutKey(text: text, width: width, fontSize: fontSize, centered: centered, weight: fontWeight.rawValue, maxLines: maxLines)
        if cachedKey == key, cachedFrame != nil {
            return
        }

        let font = UIFont.systemFont(ofSize: fontSize, weight: fontWeight)
        let paragraphStyle = NSMutableParagraphStyle()
        paragraphStyle.alignment = centered ? .center : .left
        let attributes: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: UIColor.white,
            .paragraphStyle: paragraphStyle
        ]
        let attrString = NSAttributedString(string: text, attributes: attributes)
        let framesetter = CTFramesetterCreateWithAttributedString(attrString as CFAttributedString)
        let suggested = CTFramesetterSuggestFrameSizeWithConstraints(
            framesetter,
            CFRange(location: 0, length: 0),
            nil,
            CGSize(width: width, height: .greatestFiniteMagnitude),
            nil
        )
        let height = suggested.height > 0 ? ceil(suggested.height) : ceil(fontSize * 1.3)
        let path = CGPath(rect: CGRect(x: 0, y: 0, width: width, height: height), transform: nil)
        let frame = CTFramesetterCreateFrame(framesetter, CFRange(location: 0, length: 0), path, nil)
        let cfLines = CTFrameGetLines(frame)
        let lines: [CTLine] = (0..<CFArrayGetCount(cfLines)).compactMap { index in
            guard let pointer = CFArrayGetValueAtIndex(cfLines, index) else { return nil }
            return Unmanaged<CTLine>.fromOpaque(pointer).takeUnretainedValue()
        }
        var origins = Array(repeating: CGPoint.zero, count: lines.count)
        if !lines.isEmpty {
            CTFrameGetLineOrigins(frame, CFRange(location: 0, length: 0), &origins)
        }

        cachedKey = key
        cachedFrame = frame
        cachedLines = lines
        cachedOrigins = origins
        cachedHeight = height
        truncatedVisibleUnits = nil
        if let maxLines, maxLines > 0, lines.count > maxLines {
            cachedLines = Array(lines.prefix(maxLines))
            cachedOrigins = Array(origins.prefix(maxLines))
        }
        originalRanges = cachedLines.map { CTLineGetStringRange($0) }
        guard cachedLines.count < lines.count else { return }

        let last = cachedLines.count - 1
        let range = originalRanges[last]
        let token = NSAttributedString(string: "…", attributes: attributes)
        let ellipsis = CTLineCreateWithAttributedString(token as CFAttributedString)
        // CTFrame 的行已适配宽度，直接截断可能原样返回。先附加省略号，
        // 使短行也能标明还有后文。新行的字符串索引从 0 开始。
        let source = (text as NSString).substring(with: NSRange(location: range.location, length: range.length))
            .trimmingCharacters(in: .newlines)
        let candidateText = NSAttributedString(string: source + "…", attributes: attributes)
        let candidate = CTLineCreateWithAttributedString(candidateText as CFAttributedString)
        let truncated = CTLineCreateTruncatedLine(candidate, Double(width), .end, ellipsis) ?? ellipsis
        cachedLines[last] = truncated
        // 截断后的 CTLine 可能仍报告源串范围，按实际绘制的 runs 统计 UTF-16 长度。
        let runs = CTLineGetGlyphRuns(truncated)
        let visibleLength = (0..<CFArrayGetCount(runs)).reduce(0) { total, index in
            let run = Unmanaged<CTRun>.fromOpaque(CFArrayGetValueAtIndex(runs, index)).takeUnretainedValue()
            return total + CTRunGetStringRange(run).length
        }
        truncatedVisibleUnits = max(0, visibleLength - 1)
        let lineWidth = CGFloat(CTLineGetTypographicBounds(truncated, nil, nil, nil))
        cachedOrigins[last].x = centered ? max(0, (width - lineWidth) / 2) : 0
        cachedHeight = ceil(cachedLines.reduce(CGFloat.zero) { total, line in
            var ascent: CGFloat = 0
            var descent: CGFloat = 0
            var leading: CGFloat = 0
            CTLineGetTypographicBounds(line, &ascent, &descent, &leading)
            return total + ascent + descent + leading
        })
        // CoreText 的基线从底部计，保持各行距顶部的距离。
        for index in cachedOrigins.indices {
            cachedOrigins[index].y += cachedHeight - height
        }
    }

    override func draw(_ rect: CGRect) {
        guard bounds.width > 0, bounds.height > 0, let ctx = UIGraphicsGetCurrentContext() else { return }
        ensureLayout(forWidth: bounds.width)
        guard let frame = cachedFrame else { return }

        ctx.saveGState()
        ctx.translateBy(x: 0, y: cachedHeight)
        ctx.scaleBy(x: 1, y: -1)
        ctx.textMatrix = .identity

        func drawText() {
            if truncatedVisibleUnits == nil {
                CTFrameDraw(frame, ctx)
                return
            }
            for (index, line) in cachedLines.enumerated() {
                ctx.textPosition = cachedOrigins[index]
                CTLineDraw(line, ctx)
            }
        }

        // 1. 暗色底层文本
        ctx.saveGState()
        ctx.setAlpha(baseAlpha)
        drawText()
        ctx.restoreGState()

        // 2. 按视觉行计算亮色裁剪区域与羽化区域
        var solidRects: [CGRect] = []
        var featherRects: [CGRect] = []

        for (index, line) in cachedLines.enumerated() {
            let range = originalRanges[index]
            let lineStart = Double(range.location)
            if revealedUnits <= lineStart { continue }

            let visible = index == cachedLines.count - 1 ? truncatedVisibleUnits : nil
            let limit = visible ?? range.length
            let local = min(revealedUnits - lineStart, Double(range.length))
            let lineCompleted = local >= Double(limit)
            let originX = cachedOrigins[index].x
            let revealX: CGFloat
            if visible != nil && lineCompleted {
                revealX = originX + CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil))
            } else {
                let start = visible == nil ? range.location : 0
                let lo = min(limit, Int(floor(local)))
                let hi = min(limit, Int(ceil(local)))
                let xLo = CTLineGetOffsetForStringIndex(line, start + lo, nil)
                let xHi = hi == lo ? xLo : CTLineGetOffsetForStringIndex(line, start + hi, nil)
                revealX = originX + xLo + (xHi - xLo) * CGFloat(local - Double(lo))
            }

            var ascent: CGFloat = 0
            var descent: CGFloat = 0
            var leading: CGFloat = 0
            CTLineGetTypographicBounds(line, &ascent, &descent, &leading)
            let lineY = cachedOrigins[index].y - descent
            let lineHeight = ascent + descent
            guard lineHeight > 0 else { continue }

            let lineFeather: CGFloat = lineCompleted ? 0 : feather
            let effectiveRevealX = lineCompleted ? max(revealX, ceil(revealX) + 1) : revealX
            let solidEndX = max(originX, effectiveRevealX - lineFeather)
            if solidEndX > originX {
                solidRects.append(CGRect(x: originX, y: lineY, width: solidEndX - originX, height: lineHeight))
            }
            if lineFeather > 0.5 && effectiveRevealX > solidEndX {
                featherRects.append(CGRect(x: solidEndX, y: lineY, width: effectiveRevealX - solidEndX, height: lineHeight))
            }
        }

        // 3. 亮色实心部分
        if !solidRects.isEmpty {
            ctx.saveGState()
            ctx.clip(to: solidRects)
            ctx.setAlpha(highlightAlpha)
            drawText()
            ctx.restoreGState()
        }

        // 4. 扫光边缘羽化条带
        if feather > 0.5 && !featherRects.isEmpty {
            let stripCount = 6
            for s in 0..<stripCount {
                let stripRects = featherRects.map { r -> CGRect in
                    let sliceWidth = r.width / CGFloat(stripCount)
                    return CGRect(
                        x: r.minX + sliceWidth * CGFloat(s),
                        y: r.minY,
                        width: sliceWidth,
                        height: r.height
                    )
                }
                let alpha = CGFloat(1.0 - (Double(s) + 0.5) / Double(stripCount))
                ctx.saveGState()
                ctx.clip(to: stripRects)
                ctx.setAlpha(alpha * highlightAlpha)
                drawText()
                ctx.restoreGState()
            }
        }

        ctx.restoreGState()
    }
}
