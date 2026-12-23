import SwiftUI
import MediaPlayer

@MainActor
struct FullPlayerView: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var player: AudioPlayerManager
    @EnvironmentObject private var library: LibraryStore
    @EnvironmentObject private var theme: ThemeManager

    @State private var isDraggingSlider = false
    @State private var sliderValue: TimeInterval = 0
    @State private var showLyricsOnly = false
    @State private var showQueueSheet = false

    @State private var editing: Song?
    @State private var together = false
    @State private var volume = false
    @State private var showTimer = false
    private var colors: PlatformPalette { theme.current.palette }

    var body: some View {
        GeometryReader { geometry in
            let compact = geometry.size.height < 510
            VStack(spacing: compact ? 4 : 12) {
                topBar
                if compact {
                    HStack(spacing: 18) {
                        cover(size: min(geometry.size.width * 0.3, max(64, geometry.size.height - 100)))
                        VStack(spacing: 4) {
                            identity
                            transport
                        }
                    }
                } else {
                    cover(size: min(geometry.size.width - 48, max(96, geometry.size.height - 400)))
                    identity
                    Spacer(minLength: 0)
                    Button { showLyricsOnly = true } label: {
                        Text(currentLine).font(.body.weight(.medium)).lineLimit(2)
                            .frame(maxWidth: .infinity, minHeight: 44)
                    }
                    Spacer(minLength: 0)
                    transport
                }
            }
            .padding(.horizontal, 24)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .foregroundStyle(colors.onSurface)
            .background(LinearGradient(colors: [colors.container, colors.background],
                                       startPoint: .top, endPoint: .bottom).ignoresSafeArea())
        }
        .fullScreenCover(isPresented: $showLyricsOnly) { LyricsView() }
        .sheet(isPresented: $showTimer) { SleepTimerSheet() }
        .sheet(item: $editing) { TrackEditor(song: $0) }
        .sheet(isPresented: $showQueueSheet) { PlayQueueSheet() }
        .sheet(isPresented: $together) { NavigationStack { PendingSettings(title: "一起听", fromPlayer: true) } }
        .sheet(isPresented: $volume) {
            SystemVolume().frame(height: 44).padding().presentationDetents([.height(100)])
        }
        .onChange(of: player.currentSong?.id) { _, _ in isDraggingSlider = false }
    }

    private var currentLine: String {
        if let index = player.currentLyricIndex, player.lyrics.indices.contains(index) {
            return player.lyrics[index].text
        }
        return player.lyrics.first?.text ?? "暂无歌词"
    }

    private var identity: some View {
        VStack(spacing: 4) {
            Text(player.currentSong.map { library.displaySong($0).title } ?? "").font(.title2.bold())
            Text(player.currentSong.map { library.displaySong($0).artist } ?? "").font(.subheadline).foregroundStyle(colors.onSurfaceVariant)
        }.lineLimit(1).frame(maxWidth: .infinity)
    }

    private var topBar: some View {
        HStack(spacing: 0) {
            Button {
                dismiss()
            } label: {
                Image(systemName: "chevron.down").frame(width: 44, height: 44)
            }.accessibilityLabel("返回")
            Spacer()
            if let song = player.currentSong {
                Button { library.toggleFavorite(song) } label: {
                    Image(systemName: library.isFavorite(song) ? "heart.fill" : "heart")
                        .foregroundStyle(library.isFavorite(song) ? colors.primary : colors.onSurface)
                        .frame(width: 44, height: 44)
                }.accessibilityLabel(library.isFavorite(song) ? "取消收藏" : "收藏")
                Button { showLyricsOnly = true } label: {
                    Image(systemName: "text.bubble").frame(width: 44, height: 44)
                }.accessibilityLabel("歌词")
                Menu {
                    SongActions(onEdit: { editing = song }, song: song)
                    Button("一起听") { together = true }
                    if let source = player.resolvedSourceName { Text(source) }
                } label: {
                    Image(systemName: "ellipsis").rotationEffect(.degrees(90)).frame(width: 44, height: 44)
                }.accessibilityLabel("更多选项")
            }
        }.font(.title3).buttonStyle(.plain)
    }

    private func cover(size: CGFloat) -> some View {
        SongArtworkView(url: player.currentSong?.coverURL, size: max(1, size), cornerRadius: 20)
            .shadow(color: .black.opacity(0.16), radius: 12, y: 6)
            .onTapGesture { showLyricsOnly = true }
            .gesture(DragGesture(minimumDistance: 28).onEnded { gesture in
                if gesture.translation.width < -48 { showLyricsOnly = true }
                else if gesture.translation.height > 80 { dismiss() }
            })
    }

    private var transport: some View {
        VStack(spacing: 8) {
            if let error = player.errorMessage {
                Text(error).font(.caption).foregroundStyle(.red).lineLimit(2)
            }
            progressSection
            controlsSection
            HStack {
                Button { showTimer = true } label: {
                    SleepTimerLabel().frame(minWidth: 44, minHeight: 44)
                }
                Spacer()
                Button { volume = true } label: {
                    Image(systemName: "speaker.wave.2").frame(width: 44, height: 44)
                }.accessibilityLabel("音量")
                Spacer()
                Menu {
                    ForEach(library.playlists) { list in
                        Button(list.name) {
                            if let song = player.currentSong { library.addSong(song, to: list.id) }
                        }
                    }
                } label: {
                    Image(systemName: "text.badge.plus").frame(width: 44, height: 44)
                }.disabled(library.playlists.isEmpty).accessibilityLabel("添加到歌单")
            }.font(.title3).padding(.horizontal, 24).echoGlassCapsule()
        }
    }

    private var progressSection: some View {
        let duration = max(player.duration, 1)
        let time = isDraggingSlider ? sliderValue : player.currentTime
        let fraction = CGFloat(max(0, min(1, time / duration)))
        return VStack(spacing: 0) {
            GeometryReader { geometry in
                let width = max(1, geometry.size.width)
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.secondary.opacity(0.22)).frame(height: 4)
                    Capsule().fill(LinearGradient(colors: [colors.primary.opacity(0.55), colors.primary],
                                                  startPoint: .leading, endPoint: .trailing))
                        .frame(width: width * fraction, height: 4)
                    Circle().fill(colors.primary).frame(width: 12, height: 12)
                        .offset(x: (width - 12) * fraction)
                }
                .frame(height: 32).contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 0)
                    .onChanged { gesture in
                        guard player.canSeek else { return }
                        isDraggingSlider = true
                        sliderValue = duration * Double(min(1, max(0, gesture.location.x / width)))
                    }
                    .onEnded { _ in
                        if isDraggingSlider && player.canSeek { player.seek(to: sliderValue) }
                        isDraggingSlider = false
                    })
            }
            .frame(height: 32)
            .accessibilityElement()
            .accessibilityLabel("播放进度")
            .accessibilityValue(formatTime(time))
            .accessibilityAdjustableAction { direction in
                guard player.canSeek else { return }
                player.seek(to: min(duration, max(0, time + (direction == .increment ? 10 : -10))))
            }
            HStack {
                Text(formatTime(time))
                Spacer()
                Text(formatTime(player.duration))
            }.font(.caption.monospacedDigit()).foregroundStyle(colors.onSurfaceVariant)
        }
    }

    private var controlsSection: some View {
        HStack {
            Button {
                player.playMode.cycle()
            } label: {
                Image(systemName: player.playMode.iconName)
                    .font(.title3)
                    .foregroundStyle(.secondary)
                    .frame(width: 44, height: 44)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(player.playMode.label)

            Spacer()

            Button {
                player.previous()
            } label: {
                Image(systemName: "backward.end.fill")
                    .font(.title2)
                    .frame(width: 48, height: 48)
            }
            .buttonStyle(.plain)

            Spacer()

            Button {
                player.togglePlayPause()
            } label: {
                ZStack {
                    Circle()
                        .fill(theme.current.accentColor)
                        .frame(width: 64, height: 64)
                    if player.isLoading {
                        ProgressView()
                            .tint(colors.onPrimary)
                    } else {
                        Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                            .font(.title2)
                            .foregroundStyle(colors.onPrimary)
                    }
                }
            }
            .buttonStyle(.plain)

            Spacer()

            Button {
                player.next()
            } label: {
                Image(systemName: "forward.end.fill")
                    .font(.title2)
                    .frame(width: 48, height: 48)
            }
            .buttonStyle(.plain)

            Spacer()

            Button {
                showQueueSheet = true
            } label: {
                Image(systemName: "music.note.list")
                    .font(.title3)
                    .foregroundStyle(.secondary)
                    .frame(width: 44, height: 44)
            }
            .buttonStyle(.plain)
        }
    }

    private func formatTime(_ seconds: TimeInterval) -> String {
        guard seconds.isFinite && seconds >= 0 else { return "00:00" }
        let total = Int(seconds)
        return String(format: "%02d:%02d", total / 60, total % 60)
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

private struct SystemVolume: UIViewRepresentable {
    func makeUIView(context: Context) -> MPVolumeView { MPVolumeView(frame: .zero) }
    func updateUIView(_ uiView: MPVolumeView, context: Context) {}
}
