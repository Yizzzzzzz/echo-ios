import SwiftUI
import UIKit

@MainActor
struct SongRowView: View {
    let song: Song
    let isCurrent: Bool
    @EnvironmentObject private var library: LibraryStore
    @State private var editing: Song?
    let onTap: () -> Void
    @EnvironmentObject private var player: AudioPlayerManager
    @EnvironmentObject private var theme: ThemeManager

    var body: some View {
        let display = library.displaySong(song)
        HStack(spacing: 10) {
            Button(action: onTap) {
                HStack(spacing: 12) {
                    SongArtworkView(url: song.coverURL, size: 48, cornerRadius: 8)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(display.title)
                            .font(.body.weight(.medium))
                            .foregroundStyle(isCurrent ? theme.current.accentColor : .primary)
                        Text([display.artist, display.album ?? ""].filter { !$0.isEmpty }.joined(separator: " · "))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .lineLimit(1)
                    Spacer(minLength: 0)
                    if let duration = song.duration, duration.isFinite, duration > 0 {
                        Text(String(format: "%02d:%02d", Int(duration) / 60, Int(duration) % 60))
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                }
                .contentShape(Rectangle())
            }
            Menu {
                Button("播放（保留队列）") { player.play(song: song) }
                Button("接下来播放…") { player.enqueue(song, next: true) }
                Button("添加到当前播放列表") { player.enqueue(song, next: false) }
                SongActions(onEdit: { editing = song }, song: song)
            } label: {
                Image(systemName: "ellipsis")
                    .foregroundStyle(.secondary)
                    .frame(width: 32, height: 40)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel("更多操作")
        }
        .sheet(item: $editing) { TrackEditor(song: $0) }
        .buttonStyle(.plain)
    }
}

@MainActor
struct SongActions: View {
    var onEdit: (() -> Void)? = nil
    let song: Song
    @EnvironmentObject private var library: LibraryStore
    @EnvironmentObject private var downloads: DownloadStore

    var body: some View {
        Button(library.isFavorite(song) ? "取消收藏" : "收藏") { library.toggleFavorite(song) }
        Button(library.isDisliked(song) ? "取消不喜欢" : "不喜欢") { library.toggleDislike(song) }
        if let onEdit { Button("编辑歌曲信息", action: onEdit) }
        Menu("添加到歌单") {
            ForEach(library.playlists) { list in
                Button(list.name) { library.addSong(song, to: list.id) }
            }
        }.disabled(library.playlists.isEmpty)
        if let localURL = downloads.localFileURL(for: song.id) {
            ShareLink(item: localURL) {
                Label("导出已下载音频文件", systemImage: "square.and.arrow.up")
            }
        } else {
            Button("下载到本地") { downloads.enqueue(song) }
        }
        let display = library.displaySong(song)
        let sharePayload = SongShareHelper.shareText(for: song, displayTitle: display.title, displayArtist: display.artist)
        ShareLink(item: sharePayload) {
            Label("分享歌曲", systemImage: "square.and.arrow.up")
        }
        if let publicURL = SongShareHelper.publicURL(for: song) {
            Button("复制歌曲链接") {
                UIPasteboard.general.string = publicURL.absoluteString
            }
        }
        Button("复制歌曲信息") { UIPasteboard.general.string = "\(display.title) - \(display.artist)" }
    }
}

@MainActor
struct TrackEditor: View {
    let song: Song
    @EnvironmentObject private var library: LibraryStore
    @Environment(\.dismiss) private var dismiss
    @State private var title = ""
    @State private var artist = ""
    @State private var album = ""

    var body: some View {
        NavigationStack {
            Form {
                TextField("歌曲名", text: $title)
                TextField("歌手", text: $artist)
                TextField("专辑", text: $album)
                if library.overrides[song.id] != nil {
                    Button("恢复原始信息", role: .destructive) {
                        library.restore(song)
                        dismiss()
                    }
                }
            }
            .navigationTitle("编辑歌曲信息")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") {
                        library.edit(song, title: title, artist: artist, album: album)
                        dismiss()
                    }.disabled(title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
            .onAppear {
                let item = library.displaySong(song)
                title = item.title
                artist = item.artist
                album = item.album ?? ""
            }
        }
    }
}
