import SwiftUI
import UIKit

@MainActor
struct FullPlayerView: View {
    var presentation: PlayerPresentation = .settled
    var onCollapseAnchorChange: (HeroAnchorID) -> Void = { _ in }
    var onDismiss: (() -> Void)? = nil

    @Environment(\.dismiss) private var dismiss
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @EnvironmentObject private var player: AudioPlayerManager
    @EnvironmentObject private var library: LibraryStore
    @EnvironmentObject private var theme: ThemeManager
    @ObservedObject private var coverColor = CoverColorStore.shared

    @AppStorage(EchoPlayerStorageKeys.controlSize) private var controlSizeRaw = PlayerControlSize.medium.rawValue
    @AppStorage(EchoPlayerStorageKeys.toolbarPosition) private var toolbarPositionRaw = PlayerToolbarPosition.bottom.rawValue
    @AppStorage(EchoPlayerStorageKeys.keepScreenOn) private var keepScreenOn = false
    @AppStorage(EchoPlayerStorageKeys.coverLyricFontSize) private var coverLyricFontSize: Double = 16
    @AppStorage(QualitySettings.playQualityKey) private var playQualityRaw = AudioQuality.high.rawValue

    private enum LyricsPhase { case cover, enteringLyrics, lyrics, returningToCover, draggingReturn }

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isImmersive = false
    @State private var lyricsPhase: LyricsPhase = .cover
    @State private var lyricsProgress = 0.0
    @State private var lyricsToken = 0
    @State private var anchors: [HeroAnchorID: HeroCoverFrame] = [:]
    @State private var showQueueSheet = false
    @State private var showQualitySheet = false
    @State private var showSourceSwitchSheet = false
    @State private var showLyricsEditor = false
    @State private var showArtworkPreview = false
    @State private var editing: Song?
    @State private var addingToPlaylist: Song?
    @State private var together = false
    @State private var showTimer = false
    @State private var showArtistDetail = false
    @State private var showSongWiki = false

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
        if coverColor.isEnabled, let palette = coverColor.palette {
            return palette.backgroundGradientColors
        }
        return [Color(white: 0.16), Color(white: 0.06)]
    }
    private var controlSize: PlayerControlSize { PlayerControlSize(rawValue: controlSizeRaw) ?? .medium }
    private var toolbarPosition: PlayerToolbarPosition { PlayerToolbarPosition(rawValue: toolbarPositionRaw) ?? .bottom }

    private func closePlayer() {
        guard !presentation.isTransitioning, !lyricsTransitioning else { return }
        if let onDismiss {
            onDismiss()
        } else {
            dismiss()
        }
    }

    private func setShowingLyrics(_ show: Bool) {
        guard !isImmersive, !presentation.isTransitioning, !lyricsTransitioning,
              show != isShowingLyrics else { return }
        animateLyrics(show)
    }

    private func animateLyrics(_ show: Bool) {
        lyricsToken += 1
        let request = lyricsToken
        lyricsPhase = show ? .enteringLyrics : .returningToCover
        let animation: Animation = reduceMotion
            ? .easeInOut(duration: 0.2)
            : .spring(response: 0.4, dampingFraction: 0.88)
        withAnimation(animation, completionCriteria: .logicallyComplete) {
            lyricsProgress = show ? 1 : 0
        } completion: {
            guard request == lyricsToken else { return }
            lyricsPhase = show ? .lyrics : .cover
        }
    }

    private func returnProgress(dx: CGFloat, width: CGFloat) -> Double {
        Double(min(1, max(0, dx / max(220, width * 0.6))))
    }

    private func dragReturn(dx: CGFloat, width: CGFloat) {
        guard lyricsInteractive, !presentation.isTransitioning else { return }
        lyricsPhase = .draggingReturn
        lyricsProgress = 1 - returnProgress(dx: dx, width: width)
    }

    private func endReturn(dx: CGFloat, velocity: CGFloat, width: CGFloat) {
        guard lyricsPhase == .draggingReturn else { return }
        let commit = returnProgress(dx: dx, width: width) >= 0.32 || velocity > 450
        animateLyrics(!commit)
    }

    var body: some View {
        GeometryReader { geometry in
            let isCompact = geometry.size.height < 720
            let isLandscape = horizontalSizeClass == .regular
                || geometry.size.width > 700
                || (geometry.size.width > geometry.size.height && geometry.size.width >= 560)

            ZStack {
                ZStack {
                    PlayerCoverBackgroundLayer(
                        coverURL: displayedCoverURL,
                        fallbackColors: playerBackgroundColors
                    )
                    LinearGradient(
                        stops: [
                            .init(color: Color.black.opacity(0.28), location: 0.0),
                            .init(color: Color.black.opacity(0.48), location: 0.48),
                            .init(color: Color.black.opacity(0.76), location: 1.0)
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                    .ignoresSafeArea()
                }
                .opacity(presentation.backgroundOpacity)

                AnimatableProgressReader(progress: lyricsProgress) { interpolated in
                    // 弹簧逻辑完成后直接使用端点，避免接管时仍有残余透明度。
                    let p = lyricsTransitioning ? interpolated : lyricsProgress
                    if isImmersive {
                        immersiveLayout(size: geometry.size)
                            .transition(.opacity)
                    } else if isLandscape {
                        landscapeLayout(size: geometry.size, isCompact: isCompact, progress: p)
                    } else {
                        portraitPlayer(size: geometry.size, isCompact: isCompact, progress: p)
                    }
                }
            }
            .onPreferenceChange(HeroAnchorKey.self) { anchors = $0 }
            .onChange(of: isShowingLyrics && !isLandscape && !isImmersive, initial: true) { _, small in
                onCollapseAnchorChange(small ? .lyricsSmall : .large)
            }
            .foregroundStyle(playerForeground)
            .simultaneousGesture(
                DragGesture(minimumDistance: 32).onEnded { gesture in
                    guard lyricsPhase == .cover else { return }
                    let dx = gesture.translation.width
                    let dy = gesture.translation.height
                    if dy > 90 && dy > abs(dx) * 1.2 {
                        closePlayer()
                    }
                }
            )
        }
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
        .sheet(isPresented: $showLyricsEditor) { LyricsEditorSheet() }
        .sheet(isPresented: $together) { NavigationStack { ListenTogetherView(fromPlayer: true) } }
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
                    .toolbar {
                        ToolbarItem(placement: .topBarTrailing) {
                            Button("完成") { showArtistDetail = false }
                        }
                    }
                }
            }
        }
        .sheet(isPresented: $showSongWiki) {
            if let song = player.currentSong {
                SongWikiSheet(song: song)
            }
        }
        .onAppear {
            if keepScreenOn {
                UIApplication.shared.isIdleTimerDisabled = true
            }
        }
        .onChange(of: keepScreenOn) { _, newValue in
            UIApplication.shared.isIdleTimerDisabled = newValue
        }
        .onDisappear {
            UIApplication.shared.isIdleTimerDisabled = false
        }
    }

    // MARK: - Layouts

    private func portraitPlayer(size: CGSize, isCompact: Bool, progress p: Double) -> some View {
        let hero = lyricsTransitioning && !reduceMotion && anchors[.large] != nil && anchors[.lyricsSmall] != nil
        let coverChrome = reduceMotion ? 1 - p : max(0, 1 - p / 0.65)
        let lyricsChrome = reduceMotion ? p : max(0, (p - 0.35) / 0.65)
        // 进入时歌词稍晚淡入上升；返回/跟手时提前淡出，让封面成为焦点。
        let returning = lyricsPhase == .returningToCover || lyricsPhase == .draggingReturn
        let lyricsContent = reduceMotion ? p
            : returning ? min(1, p / 0.45)
            : max(0, (p - 0.15) / 0.85)
        return ZStack {
            portraitLayout(
                size: size, isCompact: isCompact,
                coverOpacity: hero ? 0 : (1 - p) * presentation.coverOpacity,
                chrome: coverChrome * presentation.chromeOpacity
            )
            .allowsHitTesting(lyricsPhase == .cover)
            .accessibilityHidden(lyricsPhase != .cover)

            lyricsLayout(
                size: size, isCompact: isCompact, landscape: false,
                coverOpacity: hero ? 0 : p * presentation.coverOpacity,
                chrome: lyricsChrome * presentation.chromeOpacity,
                content: lyricsContent * presentation.chromeOpacity,
                offset: reduceMotion ? 0 : 18 * CGFloat(1 - p)
            )

            if hero, let large = anchors[.large], let small = anchors[.lyricsSmall] {
                HeroCoverOverlay(url: displayedCoverURL, from: large, to: small, progress: p)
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
            contentOffsetY: offset + (landscape ? 0 : presentation.chromeOffsetY),
            bottomOpacity: chrome,
            bottomOffsetY: presentation.chromeOffsetY,
            showsHeader: !landscape,
            showsBottom: !landscape,
            isActive: isShowingLyrics,
            onReturnDragChanged: { dragReturn(dx: $0, width: size.width) },
            onReturnDragEnded: { endReturn(dx: $0, velocity: $1, width: size.width) },
            onBackToCover: { setShowingLyrics(false) },
            onDismissPlayer: closePlayer,
            onShowTimer: { showTimer = true },
            onShowSourceSwitch: { showSourceSwitchSheet = true },
            onShowAddToPlaylist: { addingToPlaylist = player.currentSong },
            onShowQueue: { showQueueSheet = true },
            onShowQuality: { showQualitySheet = true },
            onShowArtist: { showArtistDetail = true },
            onShowSongWiki: { showSongWiki = true },
            onShowTogether: { together = true },
            onShowArtwork: { showArtworkPreview = true },
            onEditSong: { editing = player.currentSong }
        )
        .allowsHitTesting(lyricsInteractive)
        .accessibilityHidden(!lyricsInteractive)
    }

    private func portraitLayout(size: CGSize, isCompact: Bool, coverOpacity: Double, chrome: Double) -> some View {
        let horizontalPad: CGFloat = isCompact ? 20 : 24
        let coverSize = min(
            size.width - (isCompact ? 64 : 48),
            max(160, size.height * (isCompact ? 0.34 : 0.42))
        )
        return VStack(spacing: isCompact ? 10 : 14) {
            topBar.opacity(chrome)
            Spacer(minLength: isCompact ? 4 : 8)
            coverView(size: coverSize, cornerRadius: isCompact ? 20 : 26, opacity: coverOpacity)
            if toolbarPosition == .belowCover {
                bottomGlassCapsule(isCompact: isCompact)
                    .opacity(chrome).offset(y: presentation.chromeOffsetY)
            }
            Spacer(minLength: isCompact ? 2 : 6)
            identitySection(isCompact: isCompact)
                .opacity(chrome).offset(y: presentation.chromeOffsetY)
            lyricPreviewButton(isCompact: isCompact)
                .opacity(chrome).offset(y: presentation.chromeOffsetY)
            transportSection(isCompact: isCompact)
                .opacity(chrome).offset(y: presentation.chromeOffsetY)
            if toolbarPosition == .bottom {
                bottomGlassCapsule(isCompact: isCompact)
                    .opacity(chrome).offset(y: presentation.chromeOffsetY)
            }
        }
        .padding(.horizontal, horizontalPad)
        .padding(.top, isCompact ? 4 : 8)
        .padding(.bottom, isCompact ? 10 : 16)
    }

    /// 003 / 041 横屏双栏布局（左封面、右信息与控制，无视频）
    private func landscapeLayout(size: CGSize, isCompact: Bool, progress p: Double) -> some View {
        let coverSize = min(size.height - 96, size.width * 0.36)
        return VStack(spacing: 8) {
            topBar.opacity(presentation.chromeOpacity)
                .allowsHitTesting(!lyricsTransitioning)
            HStack(spacing: 28) {
                VStack(spacing: 12) {
                    coverView(size: max(120, coverSize), cornerRadius: 22, opacity: presentation.coverOpacity)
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
                    transportSection(isCompact: isCompact)
                    bottomGlassCapsule(isCompact: isCompact)
                }
                .frame(maxWidth: .infinity)
                .opacity(presentation.chromeOpacity)
                .offset(y: presentation.chromeOffsetY)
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
            largeArtwork(size: max(160, coverSize), cornerRadius: 28, opacity: presentation.coverOpacity)
            Text(currentLine)
                .font(.system(size: coverLyricFontSize + 2, weight: .semibold))
                .multilineTextAlignment(.center)
                .lineLimit(3)
                .padding(.horizontal, 28)
                .opacity(presentation.chromeOpacity).offset(y: presentation.chromeOffsetY)
            Text("轻点任意处退出沉浸")
                .font(.caption)
                .foregroundStyle(playerSecondary)
                .opacity(presentation.chromeOpacity).offset(y: presentation.chromeOffsetY)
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

    private var topBar: some View {
        HStack(spacing: 10) {
            Button { closePlayer() } label: {
                Image(systemName: "chevron.down")
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 40, height: 40)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel("返回")

            Spacer()

            if let source = player.resolvedSourceName, !source.isEmpty {
                Button { showSourceSwitchSheet = true } label: {
                    Text(source)
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(playerSecondary)
                        .lineLimit(1)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .playerDarkLiquidGlassCapsule()
                }
                .accessibilityLabel("当前音源 \(source)，点击切换音源")
            }

            Spacer()

            if let song = player.currentSong {
                Button { library.toggleFavorite(song) } label: {
                    Image(systemName: library.isFavorite(song) ? "heart.fill" : "heart")
                        .font(.system(size: 18, weight: .semibold))
                        .foregroundStyle(library.isFavorite(song) ? Color.pink : .white)
                        .frame(width: 40, height: 40)
                        .contentShape(Rectangle())
                }
                .accessibilityLabel(library.isFavorite(song) ? "取消收藏" : "收藏")

                Menu {
                    SongActions(
                        onEdit: { editing = song },
                        onAddToPlaylist: { addingToPlaylist = song },
                        song: song
                    )
                    Divider()
                    Button { setShowingLyrics(!isShowingLyrics) } label: {
                        Label(isShowingLyrics ? "返回封面" : "查看歌词", systemImage: "quote.bubble")
                    }
                    Button { showLyricsEditor = true } label: {
                        Label("编辑与匹配歌词", systemImage: "square.and.pencil")
                    }
                    Button { showSourceSwitchSheet = true } label: {
                        Label("切换音源", systemImage: "arrow.triangle.2.circlepath")
                    }
                    Button { showQualitySheet = true } label: {
                        Label("音质与规格（\(AudioQuality.from(raw: playQualityRaw).rawValue.uppercased())）", systemImage: "hifispeaker")
                    }
                    Button { showArtworkPreview = true } label: {
                        Label("查看封面原图", systemImage: "photo")
                    }
                    Button {
                        withAnimation(.easeInOut(duration: 0.25)) {
                            isImmersive = true
                        }
                    } label: {
                        Label("沉浸模式", systemImage: "arrow.up.left.and.arrow.down.right")
                    }
                    .disabled(isShowingLyrics)
                    Divider()
                    Button { showSongWiki = true } label: {
                        Label("歌曲百科", systemImage: "book.pages")
                    }
                    Button { together = true } label: {
                        Label("一起听", systemImage: "person.2")
                    }
                } label: {
                    Image(systemName: "ellipsis")
                        .font(.system(size: 18, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(width: 40, height: 40)
                        .contentShape(Rectangle())
                }
                .accessibilityLabel("更多选项")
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

    private func coverView(size: CGFloat, cornerRadius: CGFloat, opacity: Double) -> some View {
        largeArtwork(size: size, cornerRadius: cornerRadius, opacity: opacity)
            .onTapGesture {
                setShowingLyrics(!isShowingLyrics)
            }
            .onLongPressGesture {
                showArtworkPreview = true
            }
            .simultaneousGesture(
                DragGesture(minimumDistance: 24).onEnded { gesture in
                    let dx = gesture.translation.width
                    let dy = gesture.translation.height
                    guard abs(dy) > abs(dx) else { return }
                    if dy < -44 {
                        setShowingLyrics(true)
                    } else if dy > 80 {
                        closePlayer()
                    }
                }
            )
            .accessibilityHint("轻点切换封面与歌词，上滑查看歌词，长按查看封面原图，下滑收起播放器")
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
                                    .foregroundStyle(playerSecondary.opacity(0.75))
                            }
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("查看歌手 \(artistText)")
                    }

                    Button { showQualitySheet = true } label: {
                        Text(AudioQuality.from(raw: playQualityRaw).rawValue.uppercased())
                            .font(.caption2.weight(.bold))
                            .foregroundStyle(Color.white.opacity(0.90))
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .playerDarkLiquidGlassCapsule()
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("切换音质")

                    if let moodTag = MoodChorusStore.moodTag(for: song.id, lyrics: player.lyrics) {
                        Text(moodTag)
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(playerSecondary)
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
        Button { setShowingLyrics(true) } label: {
            Text(currentLine)
                .font(.system(size: max(13, isCompact ? coverLyricFontSize - 1 : coverLyricFontSize), weight: .medium))
                .foregroundStyle(Color.white.opacity(player.lyrics.isEmpty ? 0.52 : 0.86))
                .lineLimit(isCompact ? 1 : 2)
                .multilineTextAlignment(.center)
                .frame(maxWidth: .infinity, minHeight: isCompact ? 24 : 34)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("打开歌词页，当前歌词：\(currentLine)")
    }

    private func transportSection(isCompact: Bool) -> some View {
        VStack(spacing: isCompact ? 12 : 18) {
            if let error = player.errorMessage {
                Text(error).font(.caption).foregroundStyle(.red).lineLimit(2)
            }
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
            controlsSection(isCompact: isCompact)
        }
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
            Button { player.playMode.cycle() } label: {
                Image(systemName: player.playMode.iconName)
                    .font(.system(size: isCompact ? 18 : 20, weight: .medium))
                    .foregroundStyle(Color.white.opacity(0.78))
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(player.playMode.label)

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
                    .foregroundStyle(Color.white.opacity(0.78))
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("播放队列")
        }
    }

    /// 定时、音源和添加到歌单
    private func bottomGlassCapsule(isCompact: Bool) -> some View {
        let iconSize: CGFloat = isCompact ? 17 : 19
        let minHeight = max(isCompact ? 42 : 48, controlSize.toolbarButtonSize + (isCompact ? 2 : 6))
        return EchoGlassContainer(spacing: 0) {
            HStack(spacing: 0) {
                Button { showTimer = true } label: {
                    SleepTimerLabel()
                        .font(.system(size: iconSize, weight: .medium))
                        .frame(maxWidth: .infinity, minHeight: minHeight)
                        .contentShape(Rectangle())
                }
                .accessibilityLabel("定时关闭")

                Button { showSourceSwitchSheet = true } label: {
                    Image(systemName: "waveform")
                        .font(.system(size: iconSize, weight: .medium))
                        .frame(maxWidth: .infinity, minHeight: minHeight)
                        .contentShape(Rectangle())
                }
                .accessibilityLabel("切换音源")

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
                .accessibilityLabel("添加到歌单")
            }
            .foregroundStyle(Color.white.opacity(0.92))
            .buttonStyle(.plain)
            .padding(.horizontal, 12)
            .playerDarkLiquidGlassCapsule()
        }
    }

    private var currentLine: String {
        if let index = player.currentLyricIndex, player.lyrics.indices.contains(index) {
            return player.lyrics[index].text
        }
        return player.lyrics.first?.text ?? "暂无歌词"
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
        .presentationDetents([.medium, .large])
    }
}

/// 052 手动/固定音源切换弹窗
@MainActor
private struct SourceSwitchSheet: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var player: AudioPlayerManager
    @EnvironmentObject private var theme: ThemeManager

    @State private var showCastingNotice = false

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

                Section("投屏") {
                    Button { showCastingNotice = true } label: {
                        Label("DLNA 投屏", systemImage: "tv")
                    }
                }
            }
            .alert("DLNA 投屏", isPresented: $showCastingNotice) {
                Button("知道了", role: .cancel) {}
            } message: {
                Text("DLNA 投屏以后做，当前版本暂不支持。")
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
        .presentationDetents([.medium, .large])
    }
}
