import AVKit
import SwiftUI
import UIKit

@MainActor
struct FullPlayerView: View {
    var coverNamespace: Namespace.ID? = nil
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

    @State private var isImmersive = false
    @State private var showLyricsOnly = false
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

    private var colors: PlatformPalette { theme.activePalette }
    private var displayedCoverURL: URL? {
        player.currentSong.map { library.displaySong($0).coverURL } ?? nil
    }
    private var playerAccent: Color {
        if coverColor.isEnabled, let palette = coverColor.palette {
            return palette.primary
        }
        return theme.accentColor
    }
    private var coverColorActive: Bool { coverColor.isEnabled && coverColor.palette != nil }
    private var playerForeground: Color { coverColorActive ? .white : colors.onSurface }
    private var playerSecondary: Color { coverColorActive ? Color.white.opacity(0.75) : colors.onSurfaceVariant }
    private var playerBackgroundColors: [Color] {
        if coverColor.isEnabled, let palette = coverColor.palette {
            return palette.backgroundGradientColors
        }
        return [colors.container, colors.background]
    }
    private var controlSize: PlayerControlSize { PlayerControlSize(rawValue: controlSizeRaw) ?? .medium }
    private var toolbarPosition: PlayerToolbarPosition { PlayerToolbarPosition(rawValue: toolbarPositionRaw) ?? .bottom }

    private func closePlayer() {
        if let onDismiss {
            onDismiss()
        } else {
            dismiss()
        }
    }

    var body: some View {
        GeometryReader { geometry in
            let isLandscape = horizontalSizeClass == .regular
                || geometry.size.width > 700
                || (geometry.size.width > geometry.size.height && geometry.size.width >= 560)
            ZStack {
                PlayerCoverBackgroundLayer(
                    coverURL: displayedCoverURL,
                    fallbackColors: playerBackgroundColors
                )

                if isImmersive {
                    immersiveLayout(size: geometry.size)
                } else if isLandscape {
                    landscapeLayout(size: geometry.size)
                } else {
                    portraitLayout(size: geometry.size)
                }
            }
            .foregroundStyle(playerForeground)
            .gesture(
                DragGesture(minimumDistance: 32).onEnded { gesture in
                    if gesture.translation.height > 90 && abs(gesture.translation.width) < 80 {
                        closePlayer()
                    }
                }
            )
        }
        .fullScreenCover(isPresented: $showLyricsOnly) { LyricsView() }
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
            coverColor.update(coverURL: displayedCoverURL)
        }
        .onChange(of: displayedCoverURL) { _, newURL in
            coverColor.update(coverURL: newURL)
        }
        .onChange(of: keepScreenOn) { _, newValue in
            UIApplication.shared.isIdleTimerDisabled = newValue
        }
        .onDisappear {
            UIApplication.shared.isIdleTimerDisabled = false
        }
    }

    // MARK: - Layouts

    private func portraitLayout(size: CGSize) -> some View {
        let coverSize = min(size.width - 56, max(160, size.height * 0.36))
        return VStack(spacing: 14) {
            topBar
            Spacer(minLength: 4)
            coverView(size: coverSize)
            if toolbarPosition == .belowCover {
                actionToolbar
            }
            identitySection
            lyricPreviewButton
            Spacer(minLength: 4)
            transportSection
            if toolbarPosition == .bottom {
                actionToolbar
            }
        }
        .padding(.horizontal, 24)
        .padding(.bottom, 12)
    }

    /// 003 / 041 横屏双栏布局（左封面、右信息与控制，无视频）
    private func landscapeLayout(size: CGSize) -> some View {
        let coverSize = min(size.height - 96, size.width * 0.36)
        return VStack(spacing: 8) {
            topBar
            HStack(spacing: 28) {
                VStack(spacing: 12) {
                    coverView(size: max(120, coverSize))
                }
                .frame(maxWidth: size.width * 0.42)

                VStack(spacing: 12) {
                    identitySection
                    lyricPreviewButton
                    Spacer(minLength: 0)
                    transportSection
                    actionToolbar
                }
                .frame(maxWidth: .infinity)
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
            SongArtworkView(url: displayedCoverURL, size: max(160, coverSize), cornerRadius: 28)
                .shadow(color: .black.opacity(0.28), radius: 24, y: 12)
            Text(currentLine)
                .font(.system(size: coverLyricFontSize + 2, weight: .semibold))
                .multilineTextAlignment(.center)
                .lineLimit(3)
                .padding(.horizontal, 28)
            Text("轻点任意处退出沉浸")
                .font(.caption)
                .foregroundStyle(playerSecondary)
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
        HStack(spacing: 8) {
            Button { closePlayer() } label: {
                Image(systemName: "chevron.down")
                    .font(.body.weight(.semibold))
                    .frame(width: 38, height: 38)
                    .echoGlassCapsule()
            }
            .accessibilityLabel("返回")

            Spacer()

            if let source = player.resolvedSourceName, !source.isEmpty {
                Text(source)
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(playerSecondary)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .echoGlassCapsule()
            }

            Spacer()

            Button {
                withAnimation(.easeInOut(duration: 0.25)) {
                    isImmersive = true
                }
            } label: {
                Image(systemName: "arrow.up.left.and.arrow.down.right")
                    .font(.subheadline.weight(.semibold))
                    .frame(width: 38, height: 38)
                    .echoGlassCapsule()
            }
            .accessibilityLabel("沉浸模式")

            if let song = player.currentSong {
                Menu {
                    SongActions(
                        onEdit: { editing = song },
                        onAddToPlaylist: { addingToPlaylist = song },
                        song: song
                    )
                    Divider()
                    Button { showSourceSwitchSheet = true } label: {
                        Label("切换音源", systemImage: "arrow.triangle.2.circlepath")
                    }
                    Button { showArtworkPreview = true } label: {
                        Label("查看封面原图", systemImage: "photo")
                    }
                    Button { showLyricsEditor = true } label: {
                        Label("编辑与匹配歌词", systemImage: "square.and.pencil")
                    }
                    Button { showSongWiki = true } label: {
                        Label("歌曲百科", systemImage: "book.pages")
                    }
                    Button { together = true } label: {
                        Label("一起听", systemImage: "person.2")
                    }
                } label: {
                    Image(systemName: "ellipsis")
                        .font(.body.weight(.semibold))
                        .frame(width: 38, height: 38)
                        .echoGlassCapsule()
                }
                .accessibilityLabel("更多选项")
            }
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder
    private func matchedCoverArtwork(size: CGFloat) -> some View {
        if let ns = coverNamespace {
            SongArtworkView(url: displayedCoverURL, size: max(1, size), cornerRadius: 24)
                .matchedGeometryEffect(id: "sharedPlayerCover", in: ns)
        } else {
            SongArtworkView(url: displayedCoverURL, size: max(1, size), cornerRadius: 24)
        }
    }

    private func coverView(size: CGFloat) -> some View {
        matchedCoverArtwork(size: size)
            .shadow(color: .black.opacity(0.22), radius: 20, y: 10)
            .onTapGesture {
                withAnimation(.easeInOut(duration: 0.25)) {
                    isImmersive = true
                }
            }
            .onLongPressGesture {
                showArtworkPreview = true
            }
            .gesture(
                DragGesture(minimumDistance: 28).onEnded { gesture in
                    if gesture.translation.width < -48 {
                        showLyricsOnly = true
                    } else if gesture.translation.height > 80 {
                        closePlayer()
                    }
                }
            )
            .accessibilityHint("轻点进入沉浸模式，长按查看封面原图，左滑打开歌词")
    }

    private var identitySection: some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                MarqueeText(
                    text: player.currentSong.map { library.displaySong($0).title } ?? "",
                    font: .title3.bold(),
                    alignment: .leading
                )
                HStack(spacing: 8) {
                    if let song = player.currentSong {
                        let artistText = library.displaySong(song).artist
                        Button {
                            if !artistText.isEmpty { showArtistDetail = true }
                        } label: {
                            HStack(spacing: 3) {
                                Text(artistText)
                                    .font(.subheadline)
                                    .foregroundStyle(playerSecondary)
                                    .lineLimit(1)
                                if !artistText.isEmpty {
                                    Image(systemName: "chevron.right")
                                        .font(.caption2.weight(.semibold))
                                        .foregroundStyle(playerSecondary.opacity(0.8))
                                }
                            }
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("查看歌手 \(artistText)")
                    }
                    Button { showQualitySheet = true } label: {
                        Text(AudioQuality.from(raw: playQualityRaw).rawValue.uppercased())
                            .font(.caption2.weight(.bold))
                            .foregroundStyle(playerAccent)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(playerAccent.opacity(0.14), in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("切换音质")

                    if let song = player.currentSong,
                       let moodTag = MoodChorusStore.moodTag(for: song.id, lyrics: player.lyrics) {
                        Text(moodTag)
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(playerSecondary)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(playerForeground.opacity(0.12), in: Capsule())
                    }
                }
            }

            Spacer(minLength: 8)

            if let song = player.currentSong {
                Button { library.toggleFavorite(song) } label: {
                    Image(systemName: library.isFavorite(song) ? "heart.fill" : "heart")
                        .font(.title3)
                        .foregroundStyle(library.isFavorite(song) ? colors.primary : colors.onSurface)
                        .frame(width: 40, height: 40)
                        .echoGlassCapsule()
                }
                .buttonStyle(.plain)
                .accessibilityLabel(library.isFavorite(song) ? "取消收藏" : "收藏")
            }
        }
    }

    private var lyricPreviewButton: some View {
        Button { showLyricsOnly = true } label: {
            Text(currentLine)
                .font(.system(size: coverLyricFontSize, weight: .medium))
                .foregroundStyle(playerForeground.opacity(0.9))
                .lineLimit(2)
                .multilineTextAlignment(.center)
                .frame(maxWidth: .infinity, minHeight: 38)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("打开歌词页")
    }

    private var transportSection: some View {
        VStack(spacing: 10) {
            if let error = player.errorMessage {
                Text(error).font(.caption).foregroundStyle(.red).lineLimit(2)
            }
            MoodWaveProgressBar(
                currentTime: player.currentTime,
                duration: player.duration,
                canSeek: player.canSeek,
                accentColor: playerAccent,
                songId: player.currentSong?.id,
                lyrics: player.lyrics,
                lyricOffset: player.lyricOffset,
                onSeek: { player.seek(to: $0) }
            )
            controlsSection
        }
    }

    private var controlsSection: some View {
        let playSize = controlSize.playButtonDiameter
        let skipSize = controlSize.skipButtonSize
        return HStack {
            Button { player.playMode.cycle() } label: {
                Image(systemName: player.playMode.iconName)
                    .font(.title3)
                    .foregroundStyle(playerSecondary)
                    .frame(width: 44, height: 44)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(player.playMode.label)

            Spacer()

            Button { player.previous() } label: {
                Image(systemName: "backward.end.fill")
                    .font(.title2)
                    .frame(width: skipSize, height: skipSize)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("上一首")

            Spacer()

            Button { player.togglePlayPause() } label: {
                ZStack {
                    Circle()
                        .fill(playerAccent)
                        .frame(width: playSize, height: playSize)
                        .shadow(color: playerAccent.opacity(0.32), radius: 10, y: 4)
                    if player.isLoading {
                        ProgressView().tint(colors.onPrimary)
                    } else {
                        Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                            .font(.title2)
                            .foregroundStyle(colors.onPrimary)
                    }
                }
            }
            .buttonStyle(.plain)
            .accessibilityLabel(player.isPlaying ? "暂停" : "播放")

            Spacer()

            Button { player.next() } label: {
                Image(systemName: "forward.end.fill")
                    .font(.title2)
                    .frame(width: skipSize, height: skipSize)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("下一首")

            Spacer()

            Button { showQueueSheet = true } label: {
                Image(systemName: "music.note.list")
                    .font(.title3)
                    .foregroundStyle(playerSecondary)
                    .frame(width: 44, height: 44)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("播放队列")
        }
    }

    /// 042 播放页玻璃圆按钮工具栏（保留定时/音质/歌词/编辑/添加到歌单入口）
    private var actionToolbar: some View {
        let btnSize = controlSize.toolbarButtonSize
        return EchoGlassContainer(spacing: 10) {
            HStack(spacing: 12) {
                Button { showTimer = true } label: {
                    SleepTimerLabel()
                        .frame(minWidth: btnSize, minHeight: btnSize)
                        .padding(.horizontal, player.sleepTimer == nil ? 0 : 8)
                        .echoGlassCapsule()
                }
                .accessibilityLabel("定时关闭")

                Button { showQualitySheet = true } label: {
                    Image(systemName: "hifispeaker")
                        .frame(width: btnSize, height: btnSize)
                        .echoGlassCapsule()
                }
                .accessibilityLabel("音质与规格")

                Button { showLyricsOnly = true } label: {
                    Image(systemName: "quote.bubble")
                        .frame(width: btnSize, height: btnSize)
                        .echoGlassCapsule()
                }
                .accessibilityLabel("歌词页")

                Button { showLyricsEditor = true } label: {
                    Image(systemName: "square.and.pencil")
                        .frame(width: btnSize, height: btnSize)
                        .echoGlassCapsule()
                }
                .accessibilityLabel("编辑歌词")

                AudioRoutePickerButton(
                    tintColor: UIColor(playerForeground),
                    activeTintColor: UIColor(playerAccent)
                )
                .frame(width: btnSize, height: btnSize)
                .echoGlassCapsule()
                .accessibilityLabel("投屏与音频输出")

                Menu {
                    ForEach(library.playlists) { list in
                        Button(list.name) {
                            if let song = player.currentSong {
                                library.addSong(song, to: list.id)
                            }
                        }
                    }
                } label: {
                    Image(systemName: "text.badge.plus")
                        .frame(width: btnSize, height: btnSize)
                        .echoGlassCapsule()
                }
                .disabled(library.playlists.isEmpty)
                .accessibilityLabel("添加到歌单")
            }
            .font(.subheadline.weight(.medium))
            .buttonStyle(.plain)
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
                                        .foregroundStyle(song.id == player.currentSong?.id ? theme.current.accentColor : .primary)
                                    Text(library.displaySong(song).artist)
                                        .font(.caption).foregroundStyle(.secondary)
                                }.lineLimit(1)
                                Spacer()
                                if song.id == player.currentSong?.id {
                                    Image(systemName: "waveform").foregroundStyle(theme.current.accentColor)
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
                                        .foregroundStyle(theme.current.accentColor)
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
        .presentationDetents([.medium, .large])
    }
}

/// 069 系统音频输出路由选择器（AirPlay / 蓝牙设备）
private struct AudioRoutePickerButton: UIViewRepresentable {
    var tintColor: UIColor
    var activeTintColor: UIColor

    func makeUIView(context: Context) -> AVRoutePickerView {
        let view = AVRoutePickerView()
        view.prioritizesVideoDevices = false
        view.tintColor = tintColor
        view.activeTintColor = activeTintColor
        return view
    }

    func updateUIView(_ uiView: AVRoutePickerView, context: Context) {
        uiView.tintColor = tintColor
        uiView.activeTintColor = activeTintColor
    }
}
