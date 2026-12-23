import SwiftUI

@MainActor
struct LocalMusicView: View {
    @EnvironmentObject private var localMusic: LocalMusicStore
    @EnvironmentObject private var player: AudioPlayerManager
    @EnvironmentObject private var theme: ThemeManager
    @State private var importing = false
    @State private var statusMessage = ""

    var body: some View {
        List {
            Section {
                Button {
                    importing = true
                } label: {
                    Label("导入本地音频文件", systemImage: "folder.badge.plus")
                }
                LabeledContent("本地歌曲", value: "\(localMusic.tracks.count) 首")
                LabeledContent("占用空间", value: ByteCountFormatter.string(fromByteCount: localMusic.totalSize, countStyle: .file))
                if !statusMessage.isEmpty {
                    Text(statusMessage).font(.caption).foregroundStyle(.secondary)
                }
            } footer: {
                Text("支持 MP3、M4A、FLAC、WAV、AAC，自动按文件内容与歌曲信息去重，并读取内嵌封面与歌词。")
            }

            Section("歌曲列表") {
                if localMusic.tracks.isEmpty {
                    Text("暂无本地歌曲").foregroundStyle(.secondary)
                }
                let songs = localMusic.songs
                ForEach(localMusic.tracks) { track in
                    SongRowView(song: track.song, isCurrent: player.currentSong?.id == track.song.id) {
                        player.play(song: track.song, in: songs)
                    }
                    .swipeActions {
                        Button("删除", role: .destructive) {
                            localMusic.delete(trackId: track.id)
                        }
                    }
                }
            }
        }
        .scrollContentBackground(.hidden)
        .background(theme.current.palette.background)
        .navigationTitle("本地音乐")
        .navigationBarTitleDisplayMode(.inline)
        .fileImporter(
            isPresented: $importing,
            allowedContentTypes: LocalMusicStore.supportedContentTypes,
            allowsMultipleSelection: true
        ) { result in
            switch result {
            case .success(let urls):
                Task {
                    let report = await localMusic.importFiles(urls)
                    statusMessage = "已导入 \(report.imported) 首，跳过重复 \(report.duplicates) 首" + (report.failed > 0 ? "，失败 \(report.failed) 首" : "")
                }
            case .failure(let error):
                statusMessage = "导入失败：\(error.localizedDescription)"
            }
        }
    }
}
