import SwiftUI

@MainActor
struct LyricsView: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var player: AudioPlayerManager
    @EnvironmentObject private var library: LibraryStore
    @EnvironmentObject private var theme: ThemeManager

    var body: some View {
        NavigationStack {
            VStack {
                if player.lyrics.isEmpty {
                    ContentUnavailableView("暂无歌词", systemImage: "text.bubble")
                } else {
                    lines
                }
                Stepper(value: Binding(get: { player.lyricOffsetSteps }, set: { player.setLyricOffset($0) }),
                        in: -600...600) {
                    Text(String(format: "歌词延迟 %+.1f 秒", player.lyricOffset))
                        .monospacedDigit()
                }.padding(.horizontal)
                HStack(spacing: 40) {
                    Button(action: player.previous) { Image(systemName: "backward.end.fill") }
                    Button(action: player.togglePlayPause) {
                        Image(systemName: player.isPlaying || player.isLoading ? "pause.fill" : "play.fill")
                    }
                    Button(action: player.next) { Image(systemName: "forward.end.fill") }
                }.font(.title2).frame(height: 52)
            }
            .background(theme.current.palette.background)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button { dismiss() } label: { Image(systemName: "chevron.down") }.accessibilityLabel("返回")
                }
                if let song = player.currentSong {
                    ToolbarItem(placement: .principal) {
                        VStack {
                            Text(library.displaySong(song).title).font(.headline)
                            Text(library.displaySong(song).artist).font(.caption).foregroundStyle(.secondary)
                        }.lineLimit(1)
                    }
                    ToolbarItem(placement: .topBarTrailing) {
                        Button { library.toggleFavorite(song) } label: {
                            Image(systemName: library.isFavorite(song) ? "heart.fill" : "heart")
                        }.accessibilityLabel(library.isFavorite(song) ? "取消收藏" : "收藏")
                    }
                }
            }
        }
    }

    private var lines: some View {
        ScrollViewReader { proxy in
            ScrollView(showsIndicators: false) {
                LazyVStack(spacing: 24) {
                    ForEach(player.lyrics) { line in
                        let active = player.currentLyricIndex == line.id
                        Button {
                            player.seek(to: line.seekTime(offset: player.lyricOffset))
                        } label: {
                            lyricText(line, active: active)
                                .font(.title3.weight(active ? .bold : .regular))
                                .multilineTextAlignment(.center)
                                .frame(maxWidth: .infinity)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .id(line.id)
                    }
                }.padding(24)
            }
            .onChange(of: player.currentLyricIndex, initial: true) { _, index in
                withAnimation(.easeInOut(duration: 0.25)) {
                    proxy.scrollTo(index ?? 0, anchor: .center)
                }
            }
        }
    }

    private func lyricText(_ line: LyricLine, active: Bool) -> Text {
        guard active else { return Text(line.text).foregroundColor(.secondary) }
        let accent = theme.current.accentColor
        guard !line.words.isEmpty else { return Text(line.text).foregroundColor(accent) }
        let time = player.currentTime - player.lyricOffset
        return line.words.reduce(Text("")) { result, word in
            let progress = word.progress(at: time)
            let color = progress == 0 ? Color.secondary : accent.opacity(0.55 + 0.45 * progress)
            return result + Text(verbatim: word.text).foregroundColor(color)
        }
    }
}
