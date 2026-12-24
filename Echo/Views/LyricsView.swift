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
    var isActive = true
    var onReturnDragChanged: ((CGFloat) -> Void)? = nil
    var onReturnDragEnded: ((CGFloat, CGFloat) -> Void)? = nil
    var onBackToCover: (() -> Void)? = nil
    var onDismissPlayer: (() -> Void)? = nil
    var onShowTimer: (() -> Void)? = nil
    var onShowSourceSwitch: (() -> Void)? = nil
    var onShowAddToPlaylist: (() -> Void)? = nil
    var onShowQueue: (() -> Void)? = nil
    var onShowQuality: (() -> Void)? = nil
    var onShowArtist: (() -> Void)? = nil
    var onShowSongWiki: (() -> Void)? = nil
    var onShowTogether: (() -> Void)? = nil
    var onShowArtwork: (() -> Void)? = nil
    var onEditSong: (() -> Void)? = nil

    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var player: AudioPlayerManager
    @EnvironmentObject private var library: LibraryStore
    @EnvironmentObject private var theme: ThemeManager

    @AppStorage(EchoPlayerStorageKeys.lyricDisplayMode) private var displayModeRaw = LyricDisplayMode.bilingual.rawValue
    @AppStorage(EchoPlayerStorageKeys.pageLyricFontSize) private var pageFontSize: Double = 24
    @AppStorage(EchoPlayerStorageKeys.translationFontSize) private var translationFontSize: Double = 15
    @AppStorage(EchoPlayerStorageKeys.inactiveLyricBlurEnabled) private var inactiveBlurEnabled = true
    @AppStorage(EchoPlayerStorageKeys.inactiveLyricBlurRadius) private var inactiveBlurRadius: Double = 1.6
    @AppStorage(EchoPlayerStorageKeys.lyricsHapticsEnabled) private var hapticsEnabled = true

    private enum DragDirection { case undecided, returning, ignored }
    @GestureState private var dragActive = false
    @State private var direction: DragDirection = .undecided
    @State private var lastSample: DragGesture.Value?
    @State private var velocityX: CGFloat = 0
    @State private var suppressLineTapUntil = Date.distantPast
    @State private var isSelectingLines = false
    @State private var selectedLineIds = Set<Int>()
    @State private var showShareSheet = false
    @State private var showEditorSheet = false
    @State private var showQuickPreferences = false
    @State private var showLocalTimerSheet = false
    @State private var showLocalQueueSheet = false
    @State private var localAddingToPlaylist: Song?

    private var displayMode: LyricDisplayMode {
        LyricDisplayMode(rawValue: displayModeRaw) ?? .bilingual
    }

    private var selectedLines: [LyricLine] {
        player.lyrics.filter { selectedLineIds.contains($0.id) }
    }

    private var effectiveFontSize: CGFloat {
        let base = max(20, CGFloat(pageFontSize))
        return isCompact ? max(18, base - 3) : base
    }

    private var effectiveTranslationSize: CGFloat {
        let base = max(13, CGFloat(translationFontSize))
        return isCompact ? max(12, base - 1) : base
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

    private func openAddToPlaylist() {
        if let onShowAddToPlaylist {
            onShowAddToPlaylist()
        } else if let song = player.currentSong {
            localAddingToPlaylist = song
        }
    }

    var body: some View {
        GeometryReader { geo in
            VStack(spacing: isCompact ? 10 : 14) {
                if showsHeader {
                    topHeader
                        .allowsHitTesting(direction != .returning)
                }

                // 手势区保持不动，内容完全淡出后仍能继续拖动和松手。
                ZStack {
                    Color.clear
                    Group {
                        if player.lyrics.isEmpty {
                            emptyLyricsView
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
                .onChange(of: dragActive) { _, active in
                    if !active { cancelDrag() }
                }
                .onDisappear { cancelDrag() }

                if showsBottom {
                    Group {
                        if isSelectingLines {
                            selectionBar
                        } else {
                            bottomSection
                        }
                    }
                    .opacity(bottomOpacity)
                    .offset(y: bottomOffsetY)
                    .allowsHitTesting(direction != .returning)
                }
            }
            .padding(.horizontal, showsHeader ? (isCompact ? 20 : 24) : 0)
            .padding(.top, showsHeader ? (isCompact ? 6 : 10) : 0)
            .padding(.bottom, showsBottom ? (isCompact ? 8 : 14) : 0)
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
            }
        }
        .onChange(of: showsHeader) { _, shows in
            // 横屏没有选行栏，旋转过去时退出选行，避免卡在选行状态。
            if !shows {
                isSelectingLines = false
                selectedLineIds.removeAll()
            }
        }
        .sheet(isPresented: $showEditorSheet) { LyricsEditorSheet() }
        .sheet(isPresented: $showLocalTimerSheet) { SleepTimerSheet() }
        .sheet(isPresented: $showLocalQueueSheet) { PlayQueueSheet() }
        .sheet(item: $localAddingToPlaylist) { PlaylistInsertPreviewSheet(song: $0) }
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
                guard !isSelectingLines, isActive, direction != .ignored else { return }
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

    // MARK: - Top Header (Small Cover + Title/Artist + Menu)

    private var topHeader: some View {
        HStack(spacing: 12) {
            if isSelectingLines {
                Button("取消") {
                    isSelectingLines = false
                    selectedLineIds.removeAll()
                }
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.white)
                .opacity(headerOpacity)
                Spacer()
            } else {
                Button { handleBack() } label: {
                    HStack(spacing: 12) {
                        SongArtworkView(
                            url: player.currentSong.map { library.displaySong($0).coverURL } ?? nil,
                            size: isCompact ? 40 : 46,
                            cornerRadius: 10
                        )
                        .shadow(color: .black.opacity(0.32), radius: 8, y: 4)
                        .opacity(coverOpacity)
                        .transaction { $0.animation = nil }
                        .heroAnchor(.lyricsSmall, cornerRadius: 10, shadowOpacity: 0.32, shadowRadius: 8, shadowY: 4)

                        VStack(alignment: .leading, spacing: 2) {
                            Text(player.currentSong.map { library.displaySong($0).title } ?? "")
                                .font(isCompact ? .subheadline.weight(.bold) : .headline.weight(.bold))
                                .foregroundStyle(.white)
                                .lineLimit(1)
                            Text(player.currentSong.map { library.displaySong($0).artist } ?? "")
                                .font(.caption)
                                .foregroundStyle(Color.white.opacity(0.72))
                                .lineLimit(1)
                        }
                        .opacity(headerOpacity)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("返回封面")

                Spacer(minLength: 8)

                if let song = player.currentSong {
                    Button { library.toggleFavorite(song) } label: {
                        Image(systemName: library.isFavorite(song) ? "heart.fill" : "heart")
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundStyle(library.isFavorite(song) ? Color.pink : .white)
                            .frame(width: 34, height: 34)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(library.isFavorite(song) ? "取消收藏" : "收藏")
                    .opacity(headerOpacity)
                }

                Button {
                    displayModeRaw = displayMode.next().rawValue
                } label: {
                    Text(displayMode.shortName)
                        .font(.caption.weight(.bold))
                        .foregroundStyle(.white)
                        .frame(width: 30, height: 30)
                        .playerDarkLiquidGlassCapsule()
                }
                .buttonStyle(.plain)
                .accessibilityLabel("切换歌词显示模式，当前\(displayMode.displayName)")
                .opacity(headerOpacity)

                Menu {
                    lyricsMenuContent
                } label: {
                    Image(systemName: "ellipsis")
                        .font(.body.weight(.semibold))
                        .foregroundStyle(.white)
                        .frame(width: 36, height: 36)
                        .contentShape(Rectangle())
                }
                .accessibilityLabel("歌词选项")
                .opacity(headerOpacity)
                .popover(isPresented: $showQuickPreferences, arrowEdge: .top) {
                    quickPreferencesPopover
                        .presentationCompactAdaptation(.popover)
                }
            }
        }
        .contentShape(Rectangle())
        .simultaneousGesture(
            DragGesture(minimumDistance: 24).onEnded { gesture in
                let dx = gesture.translation.width
                let dy = gesture.translation.height
                if !isSelectingLines && dy > 44 && dy > abs(dx) * 1.2 {
                    if dy > 110 {
                        handleDismissPlayer()
                    } else {
                        handleBack()
                    }
                }
            }
        )
    }

    @ViewBuilder
    private var lyricsMenuContent: some View {
        if onBackToCover != nil {
            Button { handleBack() } label: {
                Label("返回封面", systemImage: "chevron.left")
            }
        }
        Picker("显示模式", selection: $displayModeRaw) {
            ForEach(LyricDisplayMode.allCases) { mode in
                Text(mode.displayName).tag(mode.rawValue)
            }
        }

        Menu("切换歌词来源（\(player.lyricSourceLabel)）") {
            ForEach(LyricSourcePreference.allCases) { source in
                Button {
                    player.reloadLyrics(sourceOverride: source)
                } label: {
                    Text(source.isAvailable ? source.displayName : "\(source.displayName)（需镜像配置）")
                }
                .disabled(!source.isAvailable)
            }
        }

        Button {
            showQuickPreferences = true
        } label: {
            Label("字号与歌词偏移", systemImage: "textformat.size")
        }

        Button {
            isSelectingLines = true
            if let idx = player.currentLyricIndex {
                selectedLineIds = [idx]
            }
        } label: {
            Label("选行复制 / 分享卡", systemImage: "checkmark.circle")
        }
        .disabled(player.lyrics.isEmpty)

        Button { showEditorSheet = true } label: {
            Label("编辑与匹配歌词", systemImage: "square.and.pencil")
        }

        if let song = player.currentSong {
            Divider()
            Button { library.toggleFavorite(song) } label: {
                Label(
                    library.isFavorite(song) ? "取消收藏" : "收藏歌曲",
                    systemImage: library.isFavorite(song) ? "heart.fill" : "heart"
                )
            }
            if let onShowArtist {
                Button { onShowArtist() } label: {
                    Label("查看歌手", systemImage: "person")
                }
            }
            if let onShowQuality {
                Button { onShowQuality() } label: {
                    Label("音质与规格", systemImage: "hifispeaker")
                }
            }
            if let onShowArtwork {
                Button { onShowArtwork() } label: {
                    Label("查看封面原图", systemImage: "photo")
                }
            }
            if let onEditSong {
                Button { onEditSong() } label: {
                    Label("编辑歌曲信息", systemImage: "pencil")
                }
            }
            if let onShowSongWiki {
                Button { onShowSongWiki() } label: {
                    Label("歌曲百科", systemImage: "book.pages")
                }
            }
            if let onShowTogether {
                Button { onShowTogether() } label: {
                    Label("一起听", systemImage: "person.2")
                }
            }
            Button { openQueue() } label: {
                Label("播放队列", systemImage: "music.note.list")
            }
            if onDismissPlayer != nil {
                Divider()
                Button { handleDismissPlayer() } label: {
                    Label("收起播放器", systemImage: "chevron.down")
                }
            }
        }
    }

    // MARK: - Empty State

    private var emptyLyricsView: some View {
        ViewThatFits(in: .vertical) {
            emptyLyricsDetails
            Button("暂无歌词 · 编辑与匹配歌词") { showEditorSheet = true }
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.white)
        }
    }

    private var emptyLyricsDetails: some View {
        VStack(spacing: 14) {
            Spacer()
            Image(systemName: "text.bubble")
                .font(.system(size: 36))
                .foregroundStyle(Color.white.opacity(0.45))
            Text("暂无歌词")
                .font(.title3.weight(.semibold))
                .foregroundStyle(Color.white.opacity(0.85))
            Text(showsHeader ? "可点击右上角编辑或重新匹配歌词" : "可编辑或重新匹配歌词")
                .font(.subheadline)
                .foregroundStyle(Color.white.opacity(0.55))
            Button("编辑与匹配歌词") { showEditorSheet = true }
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.white)
                .padding(.horizontal, 18)
                .padding(.vertical, 10)
                .playerDarkLiquidGlassCapsule()
            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - Lines List (Large Left-Aligned, Current Bold White, Others Faded)

    private var linesList: some View {
        ScrollViewReader { proxy in
            ScrollView(showsIndicators: false) {
                LazyVStack(alignment: .leading, spacing: isCompact ? 18 : 24) {
                    ForEach(player.lyrics) { line in
                        let active = player.currentLyricIndex == line.id
                        let selected = selectedLineIds.contains(line.id)
                        Button {
                            guard direction != .returning, Date() >= suppressLineTapUntil else { return }
                            if isSelectingLines {
                                toggleSelection(line.id)
                            } else {
                                triggerSelectionHaptic()
                                player.seek(to: line.seekTime(offset: player.lyricOffset))
                            }
                        } label: {
                            HStack(alignment: .top, spacing: 12) {
                                if isSelectingLines {
                                    Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                                        .foregroundStyle(selected ? .white : Color.white.opacity(0.45))
                                        .font(.title3)
                                        .padding(.top, 2)
                                }
                                VStack(alignment: .leading, spacing: 6) {
                                    primaryLyricText(line, active: active)
                                        .font(.system(size: effectiveFontSize, weight: active ? .bold : .semibold))
                                        .multilineTextAlignment(.leading)
                                        .frame(maxWidth: .infinity, alignment: .leading)

                                    if let secondary = secondaryLineText(for: line), !secondary.isEmpty {
                                        Text(secondary)
                                            .font(.system(size: effectiveTranslationSize, weight: active ? .medium : .regular))
                                            .foregroundStyle(active ? Color.white.opacity(0.82) : Color.white.opacity(0.32))
                                            .multilineTextAlignment(.leading)
                                            .frame(maxWidth: .infinity, alignment: .leading)
                                    }
                                }
                            }
                            .scaleEffect(active && !isSelectingLines ? 1.02 : 1.0, anchor: .leading)
                            .opacity(active || isSelectingLines ? 1.0 : 0.42)
                            .blur(radius: (!active && !isSelectingLines && inactiveBlurEnabled) ? inactiveBlurRadius : 0)
                            .padding(.vertical, 4)
                            .padding(.horizontal, isSelectingLines ? 10 : 0)
                            .background(
                                RoundedRectangle(cornerRadius: 12, style: .continuous)
                                    .fill(selected ? Color.white.opacity(0.14) : .clear)
                            )
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .id(line.id)
                    }
                }
                .padding(.vertical, isCompact ? 28 : 44)
            }
            .mask(
                LinearGradient(
                    stops: [
                        .init(color: .clear, location: 0.0),
                        .init(color: .black, location: 0.08),
                        .init(color: .black, location: 0.90),
                        .init(color: .clear, location: 1.0)
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                )
            )
            .onChange(of: isActive) { _, active in
                if active {
                    withAnimation(nil) {
                        proxy.scrollTo(player.currentLyricIndex ?? 0, anchor: .center)
                    }
                }
            }
            .onChange(of: player.currentLyricIndex, initial: true) { oldIndex, newIndex in
                guard isActive, !isSelectingLines, direction != .returning else { return }
                if oldIndex != nil && oldIndex != newIndex {
                    triggerSelectionHaptic()
                }
                withAnimation(.easeInOut(duration: 0.28)) {
                    proxy.scrollTo(newIndex ?? 0, anchor: .center)
                }
            }
        }
    }

    private func primaryLyricText(_ line: LyricLine, active: Bool) -> Text {
        let primaryString: String
        switch displayMode {
        case .original, .bilingual:
            primaryString = line.text
        case .translation:
            primaryString = (line.translation?.isEmpty == false) ? line.translation! : line.text
        case .romanization:
            primaryString = (line.romanization?.isEmpty == false) ? line.romanization! : line.text
        }

        guard active else {
            return Text(primaryString).foregroundColor(Color.white.opacity(0.55))
        }
        guard (displayMode == .original || displayMode == .bilingual), !line.words.isEmpty else {
            return Text(primaryString).foregroundColor(.white)
        }
        let time = player.currentTime - player.lyricOffset
        return line.words.reduce(Text("")) { result, word in
            let progress = word.progress(at: time)
            let color = progress == 0 ? Color.white.opacity(0.42) : Color.white.opacity(0.45 + 0.55 * progress)
            return result + Text(verbatim: word.text).foregroundColor(color)
        }
    }

    private func secondaryLineText(for line: LyricLine) -> String? {
        switch displayMode {
        case .bilingual:
            if let trans = line.translation, !trans.isEmpty { return trans }
            if let roma = line.romanization, !roma.isEmpty { return roma }
            return nil
        case .original, .translation, .romanization:
            return nil
        }
    }

    // MARK: - Bottom Section (Thin Progress + Prev/Play/Next + 3 Plain White Icons No Capsule)

    private var bottomSection: some View {
        VStack(spacing: isCompact ? 10 : 14) {
            MoodWaveProgressBar(
                currentTime: player.currentTime,
                duration: player.duration,
                canSeek: player.canSeek,
                accentColor: .white,
                songId: player.currentSong?.id,
                lyrics: player.lyrics,
                lyricOffset: player.lyricOffset,
                onSeek: { player.seek(to: $0) }
            )

            HStack(spacing: isCompact ? 42 : 52) {
                Button(action: player.previous) {
                    Image(systemName: "backward.fill")
                        .font(.system(size: isCompact ? 22 : 26, weight: .semibold))
                        .frame(width: 44, height: 44)
                }
                .accessibilityLabel("上一首")

                Button(action: player.togglePlayPause) {
                    Group {
                        if player.isLoading {
                            ProgressView().tint(.white)
                        } else {
                            Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                                .font(.system(size: isCompact ? 34 : 40, weight: .bold))
                        }
                    }
                    .frame(width: 56, height: 56)
                }
                .accessibilityLabel(player.isPlaying ? "暂停" : "播放")

                Button(action: player.next) {
                    Image(systemName: "forward.fill")
                        .font(.system(size: isCompact ? 22 : 26, weight: .semibold))
                        .frame(width: 44, height: 44)
                }
                .accessibilityLabel("下一首")
            }
            .foregroundStyle(.white)
            .buttonStyle(.plain)

            // Bottom white icons, NO capsule
            HStack {
                Button {
                    openTimer()
                } label: {
                    SleepTimerLabel()
                        .font(.system(size: isCompact ? 17 : 19, weight: .medium))
                        .frame(width: 44, height: 40)
                        .contentShape(Rectangle())
                }
                .accessibilityLabel("定时关闭")

                Spacer()

                if let onShowSourceSwitch {
                    Button {
                        onShowSourceSwitch()
                    } label: {
                        Image(systemName: "waveform")
                            .font(.system(size: isCompact ? 17 : 19, weight: .medium))
                            .frame(width: 44, height: 40)
                            .contentShape(Rectangle())
                    }
                    .accessibilityLabel("切换音源")

                    Spacer()
                }

                Button {
                    openAddToPlaylist()
                } label: {
                    Image(systemName: "plus")
                        .font(.system(size: isCompact ? 18 : 20, weight: .medium))
                        .frame(width: 44, height: 40)
                        .contentShape(Rectangle())
                }
                .disabled(player.currentSong == nil)
                .accessibilityLabel("添加到歌单")
            }
            .foregroundStyle(Color.white.opacity(0.88))
            .buttonStyle(.plain)
            .padding(.horizontal, 20)
        }
    }

    private var selectionBar: some View {
        HStack(spacing: 10) {
            Text("已选 \(selectedLineIds.count) 行")
                .font(.subheadline.weight(.medium))
                .foregroundStyle(Color.white.opacity(0.78))
            Spacer()
            Button {
                let text = selectedLines.map(\.text).joined(separator: "\n")
                UIPasteboard.general.string = text
                isSelectingLines = false
                selectedLineIds.removeAll()
            } label: {
                Label("复制", systemImage: "doc.on.doc")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .background(Color.white.opacity(0.16), in: Capsule(style: .continuous))
                    .shadow(color: .black.opacity(0.18), radius: 6, y: 2)
            }
            .buttonStyle(.plain)
            .opacity(selectedLineIds.isEmpty ? 0.45 : 1.0)
            .disabled(selectedLineIds.isEmpty)

            Button {
                showShareSheet = true
            } label: {
                Label("分享卡", systemImage: "square.and.arrow.up")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .background(theme.accentColor, in: Capsule(style: .continuous))
                    .shadow(color: theme.accentColor.opacity(0.36), radius: 8, y: 3)
            }
            .buttonStyle(.plain)
            .opacity(selectedLineIds.isEmpty ? 0.45 : 1.0)
            .disabled(selectedLineIds.isEmpty)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .playerDarkLiquidGlassCapsule(interactive: false)
    }

    private var quickPreferencesPopover: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("歌词字号")
                        .font(.subheadline.weight(.medium))
                    Spacer()
                    Text("\(Int(pageFontSize)) pt")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }
                Slider(value: $pageFontSize, in: 16...34, step: 1)
            }

            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("翻译 / 音译字号")
                        .font(.subheadline.weight(.medium))
                    Spacer()
                    Text("\(Int(translationFontSize)) pt")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }
                Slider(value: $translationFontSize, in: 11...22, step: 1)
            }

            Divider()

            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("歌词偏移")
                        .font(.subheadline.weight(.medium))
                    Spacer()
                    Text(String(format: "%+.1f 秒", player.lyricOffset))
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                    if player.lyricOffsetSteps != 0 {
                        Button("重置") {
                            player.setLyricOffset(0)
                        }
                        .font(.caption.weight(.medium))
                    }
                }
                Stepper(
                    "微调 0.5 秒",
                    value: Binding(
                        get: { player.lyricOffsetSteps },
                        set: { player.setLyricOffset($0) }
                    ),
                    in: -600...600,
                    step: 5
                )
                .font(.subheadline)
            }
        }
        .padding(16)
        .frame(width: 280)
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
        guard hapticsEnabled else { return }
        let generator = UISelectionFeedbackGenerator()
        generator.selectionChanged()
    }
}
