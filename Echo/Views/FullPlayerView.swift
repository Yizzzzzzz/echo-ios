import SwiftUI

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

    var body: some View {
        ZStack {
            backgroundLayer

            VStack(spacing: 20) {
                topBar

                if showLyricsOnly {
                    lyricsView
                        .onTapGesture {
                            withAnimation(.easeInOut(duration: 0.2)) {
                                showLyricsOnly = false
                            }
                        }
                } else {
                    coverAndLyricsPreview
                }

                Spacer(minLength: 0)

                if let error = player.errorMessage {
                    Text(error)
                        .font(.caption)
                        .foregroundStyle(.red)
                        .lineLimit(2)
                        .padding(.horizontal)
                }

                progressSection
                controlsSection
            }
            .padding(.horizontal, 24)
            .padding(.top, 12)
            .padding(.bottom, 28)
        }
        .sheet(isPresented: $showQueueSheet) {
            PlayQueueSheet()
        }
        .onChange(of: player.currentTime) { _, newValue in
            if !isDraggingSlider {
                sliderValue = newValue
            }
        }
        .onChange(of: player.currentSong?.id) { _, _ in
            isDraggingSlider = false
            sliderValue = player.currentTime
        }
        .onAppear {
            sliderValue = player.currentTime
        }
    }

    private var backgroundLayer: some View {
        LinearGradient(
            colors: [
                theme.current.accentColor.opacity(0.28),
                Color(.systemBackground),
                Color(.systemBackground)
            ],
            startPoint: .topLeading,
            endPoint: .bottomTrailing
        )
        .ignoresSafeArea()
    }

    private var topBar: some View {
        HStack {
            Button {
                dismiss()
            } label: {
                Image(systemName: "chevron.down")
                    .font(.title3.weight(.semibold))
                    .frame(width: 36, height: 36)
            }
            .buttonStyle(.plain)

            Spacer()

            VStack(spacing: 2) {
                if let song = player.currentSong {
                    Text(song.title)
                        .font(.headline)
                        .lineLimit(1)
                    HStack(spacing: 6) {
                        Text(song.artist)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                        if let source = player.resolvedSourceName {
                            Text("· \(source)")
                                .font(.caption2)
                                .foregroundStyle(theme.current.accentColor)
                                .lineLimit(1)
                        }
                    }
                }
            }

            Spacer()

            if let song = player.currentSong {
                Button {
                    library.toggleFavorite(song)
                } label: {
                    Image(systemName: library.isFavorite(song) ? "heart.fill" : "heart")
                        .font(.title3)
                        .foregroundStyle(library.isFavorite(song) ? Color.red : Color.primary)
                        .frame(width: 36, height: 36)
                }
                .buttonStyle(.plain)
            } else {
                Color.clear.frame(width: 36, height: 36)
            }
        }
    }

    private var coverAndLyricsPreview: some View {
        VStack(spacing: 20) {
            SongArtworkView(
                url: player.currentSong?.coverURL,
                size: 260,
                cornerRadius: 20
            )
            .shadow(color: .black.opacity(0.2), radius: 18, y: 10)
            .onTapGesture {
                withAnimation(.easeInOut(duration: 0.2)) {
                    showLyricsOnly = true
                }
            }

            lyricsView
                .frame(height: 120)
                .onTapGesture {
                    withAnimation(.easeInOut(duration: 0.2)) {
                        showLyricsOnly = true
                    }
                }
        }
    }

    private var lyricsView: some View {
        Group {
            if player.lyrics.isEmpty {
                VStack {
                    Spacer()
                    Text("暂无歌词")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    Spacer()
                }
                .frame(maxWidth: .infinity)
            } else {
                ScrollViewReader { proxy in
                    ScrollView(showsIndicators: false) {
                        LazyVStack(spacing: 12) {
                            ForEach(player.lyrics) { line in
                                let isActive = player.currentLyricIndex == line.id
                                Text(line.text)
                                    .font(isActive ? .headline : .subheadline)
                                    .foregroundStyle(isActive ? theme.current.accentColor : .secondary)
                                    .multilineTextAlignment(.center)
                                    .scaleEffect(isActive ? 1.04 : 1.0)
                                    .animation(.easeInOut(duration: 0.2), value: isActive)
                                    .id(line.id)
                                    .onTapGesture {
                                        player.seek(to: line.time)
                                    }
                            }
                        }
                        .padding(.vertical, 16)
                    }
                    .onChange(of: player.currentLyricIndex) { _, newIdx in
                        guard let newIdx else { return }
                        withAnimation(.easeInOut(duration: 0.25)) {
                            proxy.scrollTo(newIdx, anchor: .center)
                        }
                    }
                }
            }
        }
    }

    private var progressSection: some View {
        VStack(spacing: 6) {
            Slider(
                value: $sliderValue,
                in: 0...max(player.duration, 1),
                onEditingChanged: { editing in
                    if !editing && isDraggingSlider {
                        player.seek(to: sliderValue)
                    }
                    isDraggingSlider = editing
                }
            )
            .disabled(!player.canSeek)
            .tint(theme.current.accentColor)

            HStack {
                Text(formatTime(isDraggingSlider ? sliderValue : player.currentTime))
                Spacer()
                Text(formatTime(player.duration))
            }
            .font(.caption.monospacedDigit())
            .foregroundStyle(.secondary)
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

            Spacer()

            Button {
                player.previous()
            } label: {
                Image(systemName: "backward.fill")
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
                            .tint(.white)
                    } else {
                        Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                            .font(.title2)
                            .foregroundStyle(.white)
                    }
                }
            }
            .buttonStyle(.plain)

            Spacer()

            Button {
                player.next()
            } label: {
                Image(systemName: "forward.fill")
                    .font(.title2)
                    .frame(width: 48, height: 48)
            }
            .buttonStyle(.plain)

            Spacer()

            Button {
                showQueueSheet = true
            } label: {
                Image(systemName: "list.bullet")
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
private struct PlayQueueSheet: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var player: AudioPlayerManager
    @EnvironmentObject private var theme: ThemeManager

    var body: some View {
        NavigationStack {
            List {
                ForEach(player.queue) { song in
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(song.title)
                                .font(.body)
                                .foregroundStyle(song.id == player.currentSong?.id ? theme.current.accentColor : .primary)
                                .lineLimit(1)
                            Text(song.artist)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                        Spacer()
                        if song.id == player.currentSong?.id {
                            Image(systemName: "waveform")
                                .foregroundStyle(theme.current.accentColor)
                        }
                    }
                    .contentShape(Rectangle())
                    .onTapGesture {
                        player.play(song: song)
                    }
                }
                .onDelete { offsets in
                    player.removeFromQueue(at: offsets)
                }
            }
            .navigationTitle("播放队列 (\(player.queue.count))")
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
