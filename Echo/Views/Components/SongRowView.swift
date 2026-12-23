import SwiftUI
import UIKit

@MainActor
struct SongRowView: View {
    let song: Song
    let isCurrent: Bool
    let onTap: () -> Void
    @EnvironmentObject private var player: AudioPlayerManager
    @EnvironmentObject private var theme: ThemeManager

    var body: some View {
        let colors = theme.current.palette
        HStack(spacing: 8) {
            Button(action: onTap) {
                HStack(spacing: 12) {
                    SongArtworkView(url: song.coverURL, size: 48)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(song.title).font(.body.weight(.medium))
                            .foregroundStyle(isCurrent ? colors.primary : colors.onSurface)
                        Text([song.artist, song.album ?? ""].filter { !$0.isEmpty }.joined(separator: " · "))
                            .font(.caption).foregroundStyle(colors.onSurfaceVariant)
                    }.lineLimit(1)
                    Spacer(minLength: 0)
                    if let duration = song.duration, duration.isFinite, duration > 0 {
                        Text(String(format: "%02d:%02d", Int(duration) / 60, Int(duration) % 60))
                            .font(.caption.monospacedDigit()).foregroundStyle(colors.onSurfaceVariant)
                    }
                }.contentShape(Rectangle())
            }
            Menu {
                Button("播放（保留队列）") { player.play(song: song) }
                Button("接下来播放…") { player.enqueue(song, next: true) }
                Button("添加到当前播放列表") { player.enqueue(song, next: false) }
                SongActions(song: song)
            } label: {
                Image(systemName: "ellipsis").rotationEffect(.degrees(90))
                    .frame(width: 36, height: 44).contentShape(Rectangle())
            }.accessibilityLabel("更多操作")
        }
        .buttonStyle(.plain)
        .listRowInsets(EdgeInsets(top: 12, leading: 16, bottom: 12, trailing: 16))
        .listRowBackground(Color.clear).listRowSeparator(.hidden)
    }
}

@MainActor
struct SongActions: View {
    let song: Song
    @EnvironmentObject private var library: LibraryStore

    var body: some View {
        Button(library.isFavorite(song) ? "取消收藏" : "收藏") { library.toggleFavorite(song) }
        Menu("添加到歌单") {
            ForEach(library.playlists) { list in
                Button(list.name) { library.addSong(song, to: list.id) }
            }
        }.disabled(library.playlists.isEmpty)
        Button("下载到本地") {}.disabled(true)
        Button("复制歌曲信息") { UIPasteboard.general.string = "\(song.title) - \(song.artist)" }
    }
}
