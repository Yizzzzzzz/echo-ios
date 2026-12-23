import SwiftUI

@MainActor
struct MiniPlayerBar: View {
    @State private var showQueue = false
    let onExpand: () -> Void
    @EnvironmentObject private var library: LibraryStore
    @EnvironmentObject private var player: AudioPlayerManager

    var body: some View {
        if let song = player.currentSong {
            GeometryReader { geometry in
                let wide = geometry.size.width >= 376
                HStack(spacing: 0) {
                    Button(action: onExpand) {
                        HStack(spacing: 12) {
                            SongArtworkView(url: song.coverURL, size: 40, cornerRadius: 8)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(library.displaySong(song).title)
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(.primary)
                                Text(library.displaySong(song).artist)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            .lineLimit(1)
                            Spacer(minLength: 10)
                        }
                        .contentShape(Rectangle())
                    }
                    if wide { control("backward.end.fill", "上一首", player.previous) }
                    control(player.isPlaying || player.isLoading ? "pause.fill" : "play.fill",
                            player.isPlaying || player.isLoading ? "暂停" : "播放", player.togglePlayPause)
                    if wide { control("forward.end.fill", "下一首", player.next) }
                    control("music.note.list", "播放列表") { showQueue = true }
                }
                .sheet(isPresented: $showQueue) { PlayQueueSheet() }
                .buttonStyle(.plain)
                .foregroundStyle(.primary)
                .padding(.horizontal, 12)
                .frame(height: 56)
                .echoGlass(cornerRadius: 16)
                .shadow(color: Color.black.opacity(0.08), radius: 8, x: 0, y: 3)
                .highPriorityGesture(DragGesture(minimumDistance: 20).onEnded { value in
                    let offset = value.translation
                    if abs(offset.width) > abs(offset.height) {
                        if offset.width < -72 { player.next() }
                        if offset.width > 72 { player.previous() }
                    } else if offset.height < -40 { onExpand() }
                })
            }
            .frame(height: 56)
            .padding(.horizontal, 16)
        }
    }

    private func control(_ icon: String, _ name: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.body.weight(.semibold))
                .frame(width: 44, height: 44)
        }
        .accessibilityLabel(name)
    }
}
